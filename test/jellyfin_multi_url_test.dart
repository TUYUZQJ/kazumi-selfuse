import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/services/jellyfin/jellyfin_network_utils.dart';
import 'package:kazumi/services/jellyfin/jellyfin_probe.dart';
import 'package:kazumi/services/storage/settings_keys.dart';

void main() {
  group('Jellyfin LAN & Tailscale proxy bypass', () {
    test('bypasses RFC1918, Tailscale CGNAT, loopback and local hostnames', () {
      // 10.0.0.0/8
      expect(isPrivateOrLoopbackHost('10.0.0.1'), isTrue);
      expect(isPrivateOrLoopbackHost('10.255.255.254'), isTrue);
      expect(isPrivateOrLoopbackHost('9.255.255.255'), isFalse);
      expect(isPrivateOrLoopbackHost('11.0.0.1'), isFalse);

      // 172.16.0.0/12
      expect(isPrivateOrLoopbackHost('172.16.0.1'), isTrue);
      expect(isPrivateOrLoopbackHost('172.31.255.254'), isTrue);
      expect(isPrivateOrLoopbackHost('172.15.255.255'), isFalse);
      expect(isPrivateOrLoopbackHost('172.32.0.1'), isFalse);

      // 192.168.0.0/16
      expect(isPrivateOrLoopbackHost('192.168.0.1'), isTrue);
      expect(isPrivateOrLoopbackHost('192.168.255.254'), isTrue);
      expect(isPrivateOrLoopbackHost('192.167.0.1'), isFalse);
      expect(isPrivateOrLoopbackHost('192.169.0.1'), isFalse);

      // 100.64.0.0/10 (RFC 6598 CGNAT / Tailscale)
      expect(isPrivateOrLoopbackHost('100.64.0.0'), isTrue);
      expect(isPrivateOrLoopbackHost('100.64.0.1'), isTrue);
      expect(isPrivateOrLoopbackHost('100.100.100.100'), isTrue);
      expect(isPrivateOrLoopbackHost('100.127.255.255'), isTrue);
      expect(isPrivateOrLoopbackHost('100.63.255.255'), isFalse);
      expect(isPrivateOrLoopbackHost('100.128.0.0'), isFalse);

      // Loopback & local/tailnet names & IPv6
      expect(isPrivateOrLoopbackHost('127.0.0.1'), isTrue);
      expect(isPrivateOrLoopbackHost('127.0.0.2'), isTrue);
      expect(isPrivateOrLoopbackHost('localhost'), isTrue);
      expect(isPrivateOrLoopbackHost('nas.local'), isTrue);
      expect(isPrivateOrLoopbackHost('media.lan'), isTrue);
      expect(isPrivateOrLoopbackHost('media.tailnet.ts.net'), isTrue);
      expect(isPrivateOrLoopbackHost('::1'), isTrue);
      expect(isPrivateOrLoopbackHost('[::1]'), isTrue);
      expect(isPrivateOrLoopbackHost('::ffff:100.64.10.20'), isTrue);
      expect(isPrivateOrLoopbackHost('fd7a:115c:a1e0::1'), isTrue);

      // Public addresses do not bypass
      expect(isPrivateOrLoopbackHost('8.8.8.8'), isFalse);
      expect(isPrivateOrLoopbackHost('1.1.1.1'), isFalse);
      expect(isPrivateOrLoopbackHost('media.example.com'), isFalse);

      expect(
        shouldBypassJellyfinProxy(Uri.parse('http://100.64.10.20:8096')),
        isTrue,
      );
      expect(
        shouldBypassJellyfinProxy(Uri.parse('https://media.example.com')),
        isFalse,
      );
    });
  });

  group('Jellyfin multi-URL storage & backward compatibility', () {
    test('new storage keys belong to SettingGroup.jellyfin and are registered', () {
      expect(SettingsKeys.jellyfinServerUrls.group, SettingGroup.jellyfin);
      expect(SettingsKeys.jellyfinActiveServerUrl.group, SettingGroup.jellyfin);
      expect(SettingsKeys.all, contains(SettingsKeys.jellyfinServerUrls));
      expect(SettingsKeys.all, contains(SettingsKeys.jellyfinActiveServerUrl));
      expect(
        SettingsKeys.jellyfinServerUrls.name,
        isNot(SettingsKeys.jellyfinServerUrl.name),
      );
      expect(
        SettingsKeys.jellyfinActiveServerUrl.name,
        isNot(SettingsKeys.jellyfinServerUrl.name),
      );
    });

    test('migrates legacy single URL smoothly when multi-URL key is empty', () {
      final parsed = parseStoredJellyfinServerUrls(
        '',
        fallbackSingleUrl: 'http://192.168.0.2:8096/',
      );
      expect(parsed, <String>['http://192.168.0.2:8096']);

      const legacyConfig = JellyfinConfig(
        serverUrl: 'http://192.168.0.2:8096/',
        username: 'demo',
      );
      expect(legacyConfig.isConfigured, isTrue);
      expect(legacyConfig.candidateServerUrls, <String>[
        'http://192.168.0.2:8096/',
      ]);
      expect(legacyConfig.normalizedBaseUrl, 'http://192.168.0.2:8096');
    });

    test('encodes, deduplicates, and preserves priority order of candidates', () {
      final encoded = encodeJellyfinServerUrls(<String>[
        'http://192.168.0.2:8096/',
        'http://100.64.1.2:8096/',
        'http://192.168.0.2:8096',
        'https://media.example.com///',
        '   ',
      ]);
      final decoded = parseStoredJellyfinServerUrls(encoded);
      expect(decoded, <String>[
        'http://192.168.0.2:8096',
        'http://100.64.1.2:8096',
        'https://media.example.com',
      ]);
    });

    test('effectiveServerUrl prefers activeServerUrl when still a candidate', () {
      const config = JellyfinConfig(
        serverUrl: 'http://192.168.0.2:8096',
        serverUrls: <String>[
          'http://192.168.0.2:8096',
          'http://100.64.1.2:8096',
          'https://media.example.com',
        ],
        activeServerUrl: 'http://100.64.1.2:8096',
        username: 'demo',
      );
      expect(config.effectiveServerUrl, 'http://100.64.1.2:8096');
      expect(config.primaryServerUrl, 'http://192.168.0.2:8096');

      final removedActive = config.copyWith(
        serverUrls: const <String>[
          'http://192.168.0.2:8096',
          'https://media.example.com',
        ],
      );
      expect(removedActive.effectiveServerUrl, 'http://192.168.0.2:8096');
    });
  });

  group('JellyfinEndpointProber', () {
    test('uses 3-second default probe timeout', () {
      expect(jellyfinProbeTimeout, const Duration(seconds: 3));
    });

    test('triggers slow retry for timed-out candidate even when LAN refuses fast', () async {
      const lanUrl = 'http://192.168.0.2:8096';
      const tsUrl = 'http://100.64.1.2:8096';
      final attempts = <String, List<Duration>>{};

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          attempts.putIfAbsent(url, () => <Duration>[]).add(timeout);
          if (url == lanUrl) {
            return const JellyfinEndpointProbeResult(
              url: lanUrl,
              status: JellyfinEndpointStatus.connectionRefused,
              reason: '拒绝连接',
            );
          }
          if (timeout == jellyfinProbeTimeout) {
            return const JellyfinEndpointProbeResult(
              url: tsUrl,
              status: JellyfinEndpointStatus.timeout,
              reason: '超时',
            );
          }
          return const JellyfinEndpointProbeResult(
            url: tsUrl,
            status: JellyfinEndpointStatus.reachable,
            statusCode: 200,
            reason: '可连接',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[lanUrl, tsUrl],
        useCacheFirst: false,
        waitForAll: false,
      );
      expect(report.selectedUrl, tsUrl);
      expect(attempts[lanUrl], <Duration>[jellyfinProbeTimeout]);
      expect(attempts[tsUrl], <Duration>[
        jellyfinProbeTimeout,
        jellyfinSlowProbeTimeout,
      ]);
      expect(report.resultFor(lanUrl)?.status, JellyfinEndpointStatus.connectionRefused);
      expect(report.resultFor(tsUrl)?.status, JellyfinEndpointStatus.reachable);
    });

    test('slow retry selects first reachable candidate without waiting for dead LAN', () async {
      const lanUrl = 'http://192.168.0.2:8096';
      const tsUrl = 'http://100.64.1.2:8096';
      var lanSlowCancelled = false;

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          if (timeout == jellyfinProbeTimeout) {
            return JellyfinEndpointProbeResult(
              url: url,
              status: JellyfinEndpointStatus.timeout,
              reason: '超时',
            );
          }
          if (url == lanUrl) {
            final completer = Completer<JellyfinEndpointProbeResult>();
            cancelToken?.whenCancel.then((_) {
              lanSlowCancelled = true;
              if (!completer.isCompleted) {
                completer.complete(
                  const JellyfinEndpointProbeResult(
                    url: lanUrl,
                    status: JellyfinEndpointStatus.unknownError,
                    reason: '已取消',
                  ),
                );
              }
            });
            return completer.future;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return const JellyfinEndpointProbeResult(
            url: tsUrl,
            status: JellyfinEndpointStatus.reachable,
            statusCode: 200,
            reason: '可连接',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[lanUrl, tsUrl],
        useCacheFirst: false,
        waitForAll: false,
      );
      expect(report.selectedUrl, tsUrl);
      expect(lanSlowCancelled, isTrue);
    });

    test('selects highest-priority reachable candidate even if slower', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      const url2 = 'https://media.example.com';

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          if (url == url0) {
            await Future<void>.delayed(const Duration(milliseconds: 80));
            return const JellyfinEndpointProbeResult(
              url: url0,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          if (url == url1) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return const JellyfinEndpointProbeResult(
              url: url1,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return const JellyfinEndpointProbeResult(
            url: url2,
            status: JellyfinEndpointStatus.timeout,
            reason: '超时',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1, url2],
        useCacheFirst: false,
        waitForAll: false,
      );
      expect(report.selectedUrl, url0);
      expect(report.usedCachedUrl, isFalse);
    });

    test('falls back to second candidate when primary fails', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      const url2 = 'https://media.example.com';

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          if (url == url0) {
            return const JellyfinEndpointProbeResult(
              url: url0,
              status: JellyfinEndpointStatus.connectionRefused,
              reason: '拒绝连接',
            );
          }
          if (url == url1) {
            return const JellyfinEndpointProbeResult(
              url: url1,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          return const JellyfinEndpointProbeResult(
            url: url2,
            status: JellyfinEndpointStatus.certificateError,
            reason: '证书错误',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1, url2],
        useCacheFirst: false,
        waitForAll: true,
      );
      expect(report.selectedUrl, url1);
      expect(report.results.length, 3);
      expect(report.results[0].status, JellyfinEndpointStatus.connectionRefused);
      expect(report.results[1].status, JellyfinEndpointStatus.reachable);
      expect(report.results[2].status, JellyfinEndpointStatus.certificateError);
    });

    test('cache-first hit returns cached address without probing others', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      final probed = <String>[];

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          probed.add(url);
          return JellyfinEndpointProbeResult(
            url: url,
            status: JellyfinEndpointStatus.reachable,
            statusCode: 200,
            reason: '可连接',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1],
        preferredCachedUrl: url1,
        useCacheFirst: true,
        waitForAll: false,
      );
      // 缓存是 Tailscale 地址、但候选里存在局域网地址时，局域网优先，
      // 因此不会走缓存，而是命中 url0（LAN）。
      expect(report.selectedUrl, url0);
      expect(report.usedCachedUrl, isFalse);
      expect(probed.first, url0);
    });

    test('cache-first 命中局域网缓存时直接复用', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      final probed = <String>[];

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          probed.add(url);
          return JellyfinEndpointProbeResult(
            url: url,
            status: JellyfinEndpointStatus.reachable,
            statusCode: 200,
            reason: '可连接',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1],
        preferredCachedUrl: url0,
        useCacheFirst: true,
        waitForAll: false,
      );
      expect(report.selectedUrl, url0);
      expect(report.usedCachedUrl, isTrue);
      expect(probed, <String>[url0]);
    });

    test('cache-first miss falls back to remaining candidates without re-probing failed cache', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      const url2 = 'https://media.example.com';
      final probed = <String>[];

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          probed.add(url);
          if (url == url1) {
            return const JellyfinEndpointProbeResult(
              url: url1,
              status: JellyfinEndpointStatus.timeout,
              reason: '超时',
            );
          }
          if (url == url0) {
            return const JellyfinEndpointProbeResult(
              url: url0,
              status: JellyfinEndpointStatus.reachable,
              statusCode: 200,
              reason: '可连接',
            );
          }
          return const JellyfinEndpointProbeResult(
            url: url2,
            status: JellyfinEndpointStatus.certificateError,
            reason: '证书错误',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1, url2],
        preferredCachedUrl: url1,
        useCacheFirst: true,
        waitForAll: false,
      );
      expect(report.selectedUrl, url0);
      expect(report.usedCachedUrl, isFalse);
      expect(probed.where((u) => u == url1).length, 1);
      expect(probed, contains(url0));
    });

    test('formats clear per-address failure message when all candidates fail', () async {
      const url0 = 'http://192.168.0.2:8096';
      const url1 = 'http://100.64.1.2:8096';
      const url2 = 'https://media.example.com';

      final prober = JellyfinEndpointProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          if (url == url0) {
            return const JellyfinEndpointProbeResult(
              url: url0,
              status: JellyfinEndpointStatus.timeout,
              reason: '超时',
            );
          }
          if (url == url1) {
            return const JellyfinEndpointProbeResult(
              url: url1,
              status: JellyfinEndpointStatus.connectionRefused,
              reason: '拒绝连接',
            );
          }
          return const JellyfinEndpointProbeResult(
            url: url2,
            status: JellyfinEndpointStatus.certificateError,
            reason: '证书错误',
          );
        },
      );

      final report = await prober.probeCandidates(
        const <String>[url0, url1, url2],
        useCacheFirst: false,
        waitForAll: true,
      );
      expect(report.hasReachable, isFalse);
      final msg = report.formatFailureMessage();
      expect(msg, contains(url0));
      expect(msg, contains('超时'));
      expect(msg, contains(url1));
      expect(msg, contains('拒绝连接'));
      expect(msg, contains(url2));
      expect(msg, contains('证书错误'));
    });

    test('real loopback HTTP probe distinguishes 200, 500, timeout and connection refused', () async {
      final okServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      okServer.listen((request) {
        if (request.uri.path == '/System/Info/Public') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(<String, dynamic>{
              'ServerName': 'MockJellyfin',
              'Version': '10.10.0',
            }));
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        unawaited(request.response.close());
      });

      final errServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      errServer.listen((request) {
        request.response.statusCode = HttpStatus.internalServerError;
        unawaited(request.response.close());
      });

      final slowServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final slowCompleter = Completer<void>();
      slowServer.listen((request) async {
        await slowCompleter.future;
        try {
          request.response.statusCode = HttpStatus.ok;
          await request.response.close();
        } catch (_) {}
      });

      final closedServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = closedServer.port;
      await closedServer.close(force: true);

      try {
        final prober = JellyfinEndpointProber();
        final okUrl = 'http://127.0.0.1:${okServer.port}';
        final errUrl = 'http://127.0.0.1:${errServer.port}';
        final slowUrl = 'http://127.0.0.1:${slowServer.port}';
        final refusedUrl = 'http://127.0.0.1:$closedPort';

        final report = await prober.probeCandidates(
          <String>[refusedUrl, errUrl, slowUrl, okUrl],
          useCacheFirst: false,
          waitForAll: true,
          timeout: const Duration(milliseconds: 400),
        );

        expect(report.selectedUrl, okUrl);
        expect(report.results.length, 4);

        final refusedResult = report.resultFor(refusedUrl)!;
        expect(
          refusedResult.status,
          anyOf(<Object>[
            JellyfinEndpointStatus.connectionRefused,
            // Windows loopback TCP SYN retries can exceed 400ms before WSAECONNREFUSED.
            if (Platform.isWindows) JellyfinEndpointStatus.timeout,
          ]),
        );

        final errResult = report.resultFor(errUrl)!;
        expect(errResult.status, JellyfinEndpointStatus.httpError);
        expect(errResult.statusCode, 500);

        final slowResult = report.resultFor(slowUrl)!;
        expect(slowResult.status, JellyfinEndpointStatus.timeout);
        expect(slowResult.statusLabel, '超时');

        final okResult = report.resultFor(okUrl)!;
        expect(okResult.status, JellyfinEndpointStatus.reachable);
        expect(okResult.statusLabel, '可连接');
        expect(okResult.serverName, 'MockJellyfin');
        expect(okResult.serverVersion, '10.10.0');
      } finally {
        slowCompleter.complete();
        await okServer.close(force: true);
        await errServer.close(force: true);
        await slowServer.close(force: true);
      }
    });
  });
}
