import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/bean/dialog/update_available_dialog.dart';
import 'package:kazumi/pages/about/about_page.dart';
import 'package:kazumi/pages/my/my_controller.dart';
import 'package:kazumi/pages/settings/update_settings.dart';
import 'package:kazumi/repositories/danmaku_shield_repository.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/repositories/history_repository.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/services/update/android_apk_installer.dart';
import 'package:kazumi/services/update/auto_updater.dart';
import 'package:kazumi/services/update/startup_update_check.dart';
import 'package:kazumi/services/update/update_downloader.dart';
import 'package:kazumi/services/update/update_http_client.dart';
import 'package:kazumi/services/update/update_manifest.dart';
import 'package:kazumi/services/update/update_source_prober.dart';
import 'package:kazumi/utils/format.dart';
import 'package:kazumi/utils/version.dart';

/// Restores direct `dart:io` sockets for real loopback [HttpServer] tests even
/// if `TestWidgetsFlutterBinding` has installed a test [HttpOverrides].
class _DirectHttpOverrides extends HttpOverrides {}

Future<T> _runWithDirectHttp<T>(Future<T> Function() action) {
  return HttpOverrides.runWithHttpOverrides(action, _DirectHttpOverrides());
}

const String _validSha256 =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Map<String, dynamic> _buildManifestJson({
  Object? schemaVersion = 1,
  bool includeSchemaVersion = true,
  Object? versionName = '2.4.8',
  Object? buildNumber = 20408,
  Object? apkUrl = 'kazumi-2.4.8.apk',
  Object? sha256 = _validSha256,
  Object? fileSize = 44564480,
  Object? changelog = '- 修复播放稳定性\n- 支持自建更新源',
  Object? minSupportedVersion = '2.4.0',
  Object? publishedAt = '2026-06-01T12:00:00Z',
  bool includePublishedAt = true,
  Object? downloadPageUrl = 'https://dl.example.com/releases/2.4.8',
  bool includeDownloadPageUrl = true,
}) {
  return <String, dynamic>{
    if (includeSchemaVersion) 'schemaVersion': schemaVersion,
    'versionName': versionName,
    'buildNumber': buildNumber,
    'apkUrl': apkUrl,
    'sha256': sha256,
    'fileSize': fileSize,
    'changelog': changelog,
    'minSupportedVersion': minSupportedVersion,
    if (includePublishedAt) 'publishedAt': publishedAt,
    if (includeDownloadPageUrl) 'downloadPageUrl': downloadPageUrl,
  };
}

Uint8List _generatePayloadBytes(int length) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = (i * 31 + 17) & 0xFF;
  }
  return bytes;
}

void main() {
  group('内置默认更新源', () {
    const primary = 'http://192.168.1.10:8899';
    const mirror = 'https://mirror.test';

    test('空配置或全无效时按注入顺序使用默认源并去重', () {
      final updater = AutoUpdater.forTest(
        sourceUrlsLoader: () => const [],
        defaultUpdateSourcesRaw:
            '$primary/; $mirror |无效地址|'
            '$primary/update.json;$mirror/',
      );
      expect(updater.getConfiguredSourceUrls(), isEmpty);
      expect(updater.getEffectiveSourceUrls(), [primary, mirror]);
      expect(updater.getEffectiveSourceUrls(overrideUrls: ['无效地址']), [
        primary,
        mirror,
      ]);
    });

    test('手动列表覆盖默认列表，重合地址只探测一次', () async {
      const manual = 'https://manual.test';
      final calls = <String>[];
      final updater = AutoUpdater.forTest(
        sourceUrlsLoader: () => const [manual, primary, '$primary/'],
        defaultUpdateSourcesRaw: '$primary;$mirror',
        prober: UpdateSourceProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            calls.add(url);
            return UpdateSourceProbeResult(
              sourceUrl: url,
              manifestUrl: resolveManifestUri(url).toString(),
              status: UpdateSourceProbeStatus.httpError,
              statusCode: 403,
              reason: '更新源拒绝访问',
            );
          },
        ),
      );
      expect(updater.getFallbackSourceUrls(), isEmpty);
      await updater.probeConfiguredSources();
      expect(calls, [manual, primary]);
    });

    test('未注入默认源时空配置仍返回未配置', () async {
      final updater = AutoUpdater.forTest(sourceUrlsLoader: () => const []);
      final outcome = await updater.checkForUpdatesDetailed(
        recordResult: false,
      );
      expect(updater.getEffectiveSourceUrls(), isEmpty);
      expect(outcome.status, UpdateCheckStatus.unconfigured);
    });

    test('新装时启动检查实际请求内置源', () async {
      final calls = <String>[];
      final updater = AutoUpdater.forTest(
        sourceUrlsLoader: () => const [],
        defaultUpdateSourcesRaw: '$primary;$mirror',
        currentVersionProvider: () => AppVersion.parse('2.4.8+20408'),
        autoUpdateEnabledProvider: () => true,
        wifiOnlyEnabledProvider: () => false,
        prober: UpdateSourceProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            calls.add(url);
            return UpdateSourceProbeResult(
              sourceUrl: url,
              manifestUrl: resolveManifestUri(url).toString(),
              status: UpdateSourceProbeStatus.reachable,
              reason: '可连接',
              manifest: UpdateManifest.fromJson(_buildManifestJson()),
            );
          },
        ),
      );
      await updater.autoCheckForUpdates();
      expect(calls, [primary, mirror]);
      expect(updater.status.status, UpdateCheckStatus.upToDate);
    });
  });

  group('1. Version Comparison (AppVersion & needUpdate)', () {
    test('higher buildNumber wins regardless of versionName', () {
      // Same versionName, higher buildNumber
      expect(needUpdate('2.4.7+20407', '2.4.7+20408'), isTrue);
      expect(
        AppVersion.parse('2.4.7+20408')
            .isNewerThan(AppVersion.parse('2.4.7+20407')),
        isTrue,
      );

      // Lower versionName, higher buildNumber: buildNumber still wins
      expect(needUpdate('2.4.8+20407', '2.4.7+20408'), isTrue);
      expect(
        AppVersion.parse('2.4.7+20408')
            .compareTo(AppVersion.parse('2.4.8+20407')),
        greaterThan(0),
      );
    });

    test('same buildNumber falls back to versionName comparison', () {
      expect(needUpdate('2.4.7+20407', '2.4.8+20407'), isTrue);
      expect(needUpdate('2.4.8+20407', '2.4.7+20407'), isFalse);
    });

    test('equal versions and downgrades report no update needed', () {
      final v1 = AppVersion.parse('2.4.7+20407');
      final v2 = AppVersion.parse('2.4.7+20407');
      expect(v1 == v2, isTrue);
      expect(v1.hashCode, v2.hashCode);
      expect(v1.compareTo(v2), 0);
      expect(v1.isNewerThan(v2), isFalse);
      expect(v1.isOlderThan(v2), isFalse);
      expect(needUpdate('2.4.7+20407', '2.4.7+20407'), isFalse);

      // Downgrade
      expect(needUpdate('2.4.7+20408', '2.4.7+20407'), isFalse);
      expect(
        AppVersion.parse('2.4.7+20407')
            .isOlderThan(AppVersion.parse('2.4.7+20408')),
        isTrue,
      );
    });

    test('supports v prefix, differing segment lengths, and prerelease tags',
        () {
      final prefixed = AppVersion.parse('v2.4.8+20408');
      expect(prefixed.versionName, '2.4.8');
      expect(prefixed.numericParts, const <int>[2, 4, 8]);
      expect(prefixed.buildNumber, 20408);
      expect(prefixed.displayString, '2.4.8+20408');
      expect(needUpdate('2.4.7+20407', 'v2.4.8+20408'), isTrue);

      // Different segment lengths: 2.4 == 2.4.0
      final shortVer = AppVersion.parse('2.4');
      final longVer = AppVersion.parse('2.4.0');
      expect(shortVer.compareTo(longVer), 0);
      expect(needUpdate('2.4', '2.4.0'), isFalse);
      expect(needUpdate('2.4.0', '2.4'), isFalse);
      expect(needUpdate('2.4', '2.4.1'), isTrue);

      // Prerelease tag with build number
      final pre = AppVersion.parse('2.4.8-beta.1+20408');
      expect(pre.versionName, '2.4.8-beta.1');
      expect(pre.preRelease, 'beta.1');
      expect(pre.buildNumber, 20408);
      expect(pre.numericParts, const <int>[2, 4, 8]);
      expect(pre.displayString, '2.4.8-beta.1+20408');
      expect(needUpdate('2.4.7+20407', '2.4.8-beta.1+20408'), isTrue);

      // AppVersion.fromParts
      final fromParts = AppVersion.fromParts('v2.4.8', buildNumber: 20408);
      expect(fromParts, prefixed);
    });

    test('remains compatible with plain plugin semver strings', () {
      expect(needUpdate('1.0.2', '1.0.10'), isTrue);
      expect(needUpdate('1.0.10', '1.0.2'), isFalse);
      expect(needUpdate('1.0.2', '1.0.2'), isFalse);
    });

    test('minSupportedVersion comparisons handle optional build numbers', () {
      // 2.4.7+20407 vs 2.4.7 -> NOT older (only one side has buildNumber)
      expect(
        AppVersion.parse('2.4.7+20407').isOlderThan(AppVersion.parse('2.4.7')),
        isFalse,
      );
      // 2.4.6+20406 vs 2.4.7 -> IS older
      expect(
        AppVersion.parse('2.4.6+20406').isOlderThan(AppVersion.parse('2.4.7')),
        isTrue,
      );
      // 2.4.7+20406 vs 2.4.7+20407 -> IS older (buildNumber comparison)
      expect(
        AppVersion.parse('2.4.7+20406')
            .isOlderThan(AppVersion.parse('2.4.7+20407')),
        isTrue,
      );
    });

    test('invalid version formats throw FormatException and fail tryParse', () {
      const invalidInputs = <String>[
        '',
        '   ',
        'v',
        'abc',
        '2.4.7+',
        '2.4.7+abc',
        '2.4.7+-1',
        '2.4.7+1+2',
        '2.4.',
        '.2.4',
        '2.4.7-',
        '2.4.7-beta 1',
      ];

      for (final raw in invalidInputs) {
        expect(
          () => AppVersion.parse(raw),
          throwsFormatException,
          reason: 'Expected FormatException for "$raw"',
        );
        expect(
          AppVersion.tryParse(raw),
          isNull,
          reason: 'Expected tryParse("$raw") to return null',
        );
      }
    });
  });

  group('2. Manifest Parsing (UpdateManifest)', () {
    test('parses valid full JSON and round-trips via toJson()', () {
      final raw = jsonEncode(_buildManifestJson());
      final manifest = UpdateManifest.fromJsonString(raw);

      expect(manifest.schemaVersion, 1);
      expect(manifest.versionName, '2.4.8');
      expect(manifest.buildNumber, 20408);
      expect(manifest.appVersion, AppVersion.parse('2.4.8+20408'));
      expect(manifest.apkUrl, 'kazumi-2.4.8.apk');
      expect(manifest.sha256, _validSha256);
      expect(manifest.fileSize, 44564480);
      expect(manifest.changelog, '- 修复播放稳定性\n- 支持自建更新源');
      expect(manifest.minSupportedVersionRaw, '2.4.0');
      expect(manifest.minSupportedVersion, AppVersion.parse('2.4.0'));
      expect(manifest.publishedAt, '2026-06-01T12:00:00Z');
      expect(manifest.downloadPageUrl, 'https://dl.example.com/releases/2.4.8');

      final roundTripped = UpdateManifest.fromJson(manifest.toJson());
      expect(roundTripped, manifest);
      expect(roundTripped.hashCode, manifest.hashCode);
      expect(manifest.isNewerThan(AppVersion.parse('2.4.7+20407')), isTrue);
      expect(
        manifest.isLocalBelowMinSupported(AppVersion.parse('2.3.9+20309')),
        isTrue,
      );
      expect(
        manifest.isLocalBelowMinSupported(AppVersion.parse('2.4.0+20400')),
        isFalse,
      );
    });

    test('optional fields default cleanly when omitted', () {
      final manifest = UpdateManifest.fromJson(
        _buildManifestJson(
          includeSchemaVersion: false,
          includePublishedAt: false,
          includeDownloadPageUrl: false,
        ),
      );

      expect(manifest.schemaVersion, UpdateManifest.currentSchemaVersion);
      expect(manifest.publishedAt, isEmpty);
      expect(manifest.downloadPageUrl, isNull);
    });

    test('resolves relative apkUrl against LAN and Tailscale manifest URIs',
        () {
      final manifest = UpdateManifest.fromJson(
        _buildManifestJson(apkUrl: 'kazumi-2.4.8.apk'),
      );

      final lanManifestUri = Uri.parse('http://192.168.1.10:8080/update.json');
      final tsManifestUri =
          Uri.parse('http://100.64.1.10:8080/apk/update.json');

      expect(
        manifest.resolveApkUri(lanManifestUri).toString(),
        'http://192.168.1.10:8080/kazumi-2.4.8.apk',
      );
      expect(
        manifest.resolveApkUri(tsManifestUri).toString(),
        'http://100.64.1.10:8080/apk/kazumi-2.4.8.apk',
      );

      final nestedManifest = UpdateManifest.fromJson(
        _buildManifestJson(apkUrl: './releases/kazumi-2.4.8.apk'),
      );
      expect(
        nestedManifest.resolveApkUri(tsManifestUri).toString(),
        'http://100.64.1.10:8080/apk/releases/kazumi-2.4.8.apk',
      );
    });

    test('preserves absolute apkUrl as-is', () {
      const absoluteApk = 'https://cdn.example.com/builds/kazumi-2.4.8.apk';
      final manifest = UpdateManifest.fromJson(
        _buildManifestJson(apkUrl: absoluteApk),
      );

      expect(
        manifest
            .resolveApkUri(Uri.parse('http://192.168.1.10:8080/update.json'))
            .toString(),
        absoluteApk,
      );
    });

    test('resolves downloadPageUrl when omitted, relative, or absolute', () {
      final lanUri = Uri.parse('http://192.168.1.10:8080/update.json');
      final tsUri = Uri.parse('http://100.64.1.10:8080/apk/update.json');

      // Omitted -> manifest directory (./)
      final omitted = UpdateManifest.fromJson(
        _buildManifestJson(includeDownloadPageUrl: false),
      );
      expect(
        omitted.resolveDownloadPageUri(lanUri).toString(),
        'http://192.168.1.10:8080/',
      );
      expect(
        omitted.resolveDownloadPageUri(tsUri).toString(),
        'http://100.64.1.10:8080/apk/',
      );

      // Relative
      final relative = UpdateManifest.fromJson(
        _buildManifestJson(downloadPageUrl: 'downloads/index.html'),
      );
      expect(
        relative.resolveDownloadPageUri(tsUri).toString(),
        'http://100.64.1.10:8080/apk/downloads/index.html',
      );

      // Absolute
      final absolute = UpdateManifest.fromJson(
        _buildManifestJson(
          downloadPageUrl: 'https://releases.example.com/v2.4.8',
        ),
      );
      expect(
        absolute.resolveDownloadPageUri(tsUri).toString(),
        'https://releases.example.com/v2.4.8',
      );
    });

    test('normalizes uppercase sha256 and tolerates optional sha256: prefix',
        () {
      final uppercase = _validSha256.toUpperCase();
      final m1 = UpdateManifest.fromJson(_buildManifestJson(sha256: uppercase));
      expect(m1.sha256, _validSha256);

      final m2 = UpdateManifest.fromJson(
        _buildManifestJson(sha256: 'SHA256: $uppercase'),
      );
      expect(m2.sha256, _validSha256);

      final m3 = UpdateManifest.fromJson(
        _buildManifestJson(sha256: 'sha256:$_validSha256'),
      );
      expect(m3.sha256, _validSha256);
    });

    test('throws UpdateManifestException on invalid JSON or non-object root',
        () {
      expect(
        () => UpdateManifest.fromJsonString(''),
        throwsA(isA<UpdateManifestException>()),
      );
      expect(
        () => UpdateManifest.fromJsonString('{not valid json'),
        throwsA(isA<UpdateManifestException>()),
      );
      expect(
        () => UpdateManifest.fromJsonString('[1, 2, 3]'),
        throwsA(isA<UpdateManifestException>()),
      );
      expect(
        () => UpdateManifest.fromJsonString('"just a string"'),
        throwsA(isA<UpdateManifestException>()),
      );
    });

    test('throws UpdateManifestException on invalid manifest fields', () {
      final invalidCases = <String, Map<String, dynamic>>{
        'schemaVersion=0': _buildManifestJson(schemaVersion: 0),
        'schemaVersion=2': _buildManifestJson(schemaVersion: 2),
        'schemaVersion non-int': _buildManifestJson(schemaVersion: '1'),
        'missing versionName': _buildManifestJson(versionName: null),
        'empty versionName': _buildManifestJson(versionName: '   '),
        'versionName with +': _buildManifestJson(versionName: '2.4.8+20408'),
        'buildNumber=0': _buildManifestJson(buildNumber: 0),
        'buildNumber=-5': _buildManifestJson(buildNumber: -5),
        'buildNumber string': _buildManifestJson(buildNumber: '20408'),
        'buildNumber double': _buildManifestJson(buildNumber: 20408.5),
        'missing sha256': _buildManifestJson(sha256: null),
        'short sha256': _buildManifestJson(sha256: 'abcd1234'),
        'non-hex sha256': _buildManifestJson(sha256: 'g' * 64),
        'fileSize=0': _buildManifestJson(fileSize: 0),
        'fileSize=-1': _buildManifestJson(fileSize: -1),
        'fileSize non-int': _buildManifestJson(fileSize: '44564480'),
        'missing changelog': _buildManifestJson(changelog: null),
        'non-string changelog': _buildManifestJson(changelog: <String>['a']),
        'missing minSupportedVersion':
            _buildManifestJson(minSupportedVersion: null),
        'empty minSupportedVersion':
            _buildManifestJson(minSupportedVersion: ''),
        'invalid minSupportedVersion':
            _buildManifestJson(minSupportedVersion: 'not-a-version'),
        'disallowed apkUrl file scheme':
            _buildManifestJson(apkUrl: 'file:///etc/passwd'),
        'disallowed apkUrl javascript scheme':
            _buildManifestJson(apkUrl: 'javascript:alert(1)'),
        'disallowed apkUrl scheme-relative':
            _buildManifestJson(apkUrl: '//host/a.apk'),
        'missing apkUrl': _buildManifestJson(apkUrl: null),
        'empty apkUrl': _buildManifestJson(apkUrl: ''),
      };

      invalidCases.forEach((label, jsonMap) {
        expect(
          () => UpdateManifest.fromJson(jsonMap),
          throwsA(isA<UpdateManifestException>()),
          reason: 'Expected UpdateManifestException for case: $label',
        );
      });
    });
  });

  group('3. Multi-Source Probing & URL Normalization', () {
    test('normalizes update source URLs and resolves manifest URIs', () {
      expect(
        normalizeUpdateSourceUrl('http://192.168.1.10:8080'),
        'http://192.168.1.10:8080',
      );
      expect(
        normalizeUpdateSourceUrl('http://192.168.1.10:8080///'),
        'http://192.168.1.10:8080',
      );
      expect(
        resolveManifestUri('http://192.168.1.10:8080').toString(),
        'http://192.168.1.10:8080/update.json',
      );

      // Subdirectory base URL
      expect(
        normalizeUpdateSourceUrl('http://100.64.1.10:8080/apk/'),
        'http://100.64.1.10:8080/apk',
      );
      expect(
        resolveManifestUri('http://100.64.1.10:8080/apk/').toString(),
        'http://100.64.1.10:8080/apk/update.json',
      );

      // Direct .json URL preserved as-is
      expect(
        normalizeUpdateSourceUrl('https://nas.example.com/custom/latest.json'),
        'https://nas.example.com/custom/latest.json',
      );
      expect(
        resolveManifestUri('https://nas.example.com/custom/latest.json')
            .toString(),
        'https://nas.example.com/custom/latest.json',
      );

      // Invalid URLs rejected
      const invalidUrls = <String>[
        '',
        '   ',
        'not-a-url',
        'ftp://192.168.1.10/update.json',
        'file:///tmp/update.json',
        'http://192.168.1.10:8080/#fragment',
        'http://192.168.1.10:8080/has space',
        'http:///no-host',
      ];
      for (final raw in invalidUrls) {
        expect(
          normalizeUpdateSourceUrl(raw),
          isNull,
          reason: 'Expected null for "$raw"',
        );
        expect(
          () => resolveManifestUri(raw),
          throwsFormatException,
          reason: 'Expected FormatException for "$raw"',
        );
      }
    });

    test('encodeUpdateSourceUrls and parseStoredUpdateSourceUrls deduplicate '
        'while preserving priority order', () {
      final encoded = encodeUpdateSourceUrls(const <String>[
        'http://192.168.1.10:8080/',
        'http://100.64.1.10:8080/apk/',
        'http://192.168.1.10:8080',
        'https://nas.example.com/update.json',
        '   ',
        'ftp://invalid.example.com',
      ]);

      final decoded = parseStoredUpdateSourceUrls(encoded);
      expect(decoded, const <String>[
        'http://192.168.1.10:8080',
        'http://100.64.1.10:8080/apk',
        'https://nas.example.com/update.json',
      ]);

      expect(encodeUpdateSourceUrls(const <String>[]), isEmpty);
      expect(parseStoredUpdateSourceUrls(''), isEmpty);

      // Newline / comma fallback parsing
      final fallback = parseStoredUpdateSourceUrls(
        'http://192.168.1.10:8080/\nhttp://100.64.1.10:8080/apk/,http://192.168.1.10:8080',
      );
      expect(fallback, const <String>[
        'http://192.168.1.10:8080',
        'http://100.64.1.10:8080/apk',
      ]);
    });

    test('isUpdatePrivateOrLoopbackHost bypasses LAN, Tailscale, and loopback '
        'but not public hosts', () {
      // RFC1918 LAN
      expect(isUpdatePrivateOrLoopbackHost('192.168.0.1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('192.168.255.254'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('192.167.0.1'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('10.0.0.1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('10.255.255.254'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('11.0.0.1'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('172.16.0.1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('172.31.255.254'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('172.15.255.255'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('172.32.0.1'), isFalse);

      // Tailscale CGNAT (100.64.0.0/10)
      expect(isUpdatePrivateOrLoopbackHost('100.64.0.0'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('100.64.1.10'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('100.100.100.100'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('100.127.255.255'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('100.63.255.255'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('100.128.0.0'), isFalse);

      // Tailscale IPv6 ULA & *.ts.net
      expect(isUpdatePrivateOrLoopbackHost('fd7a:115c:a1e0::1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('[fd7a:115c:a1e0::1]'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('nas.tail1234.ts.net'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('ts.net'), isFalse);

      // Loopback & local
      expect(isUpdatePrivateOrLoopbackHost('localhost'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('127.0.0.1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('::1'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('[::1]'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('server.local'), isTrue);
      expect(isUpdatePrivateOrLoopbackHost('server.lan'), isTrue);

      // Public IPs and domains do not bypass
      expect(isUpdatePrivateOrLoopbackHost('8.8.8.8'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('1.1.1.1'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('203.0.113.10'), isFalse);
      expect(isUpdatePrivateOrLoopbackHost('updates.example.com'), isFalse);

      expect(
        shouldBypassUpdateProxy(Uri.parse('http://100.64.1.10:8080/apk')),
        isTrue,
      );
      expect(
        shouldBypassUpdateProxy(Uri.parse('https://updates.example.com')),
        isFalse,
      );
    });

    test('sequential probing compares up to 3 reachable sources and preserves '
        'priority on equal version', () async {
      const lanUrl = 'http://192.168.1.10:8080';
      const tsUrl = 'http://100.64.1.10:8080/apk';
      final manifest = UpdateManifest.fromJson(_buildManifestJson());
      final probedUrls = <String>[];

      final prober = UpdateSourceProber(
        probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
          probedUrls.add(sourceUrl);
          return UpdateSourceProbeResult(
            sourceUrl: sourceUrl,
            manifestUrl: resolveManifestUri(sourceUrl).toString(),
            status: UpdateSourceProbeStatus.reachable,
            statusCode: 200,
            latency: const Duration(milliseconds: 12),
            reason: '可连接',
            manifest: manifest,
          );
        },
      );

      // 同等版本时仍选中优先级更高的 Source #1（LAN）
      final report = await prober.probeSources(
        const <String>[lanUrl, tsUrl],
        probeAll: false,
      );

      expect(report.hasMatch, isTrue);
      expect(report.selectedResult!.sourceUrl, lanUrl);
      expect(probedUrls, const <String>[lanUrl, tsUrl]);
      expect(report.results.length, 2);
    });

    test('P0-2: older reachable Source A does not block newer update from Source B',
        () async {
      const sourceA = 'http://192.168.1.10:8899';
      const sourceB = 'https://github.com/owner/repo';
      final olderManifest = UpdateManifest.fromJson(
        _buildManifestJson(versionName: '2.9.6', buildNumber: 20906),
      );
      final newerManifest = UpdateManifest.fromJson(
        _buildManifestJson(versionName: '2.9.8', buildNumber: 20908),
      );

      final prober = UpdateSourceProber(
        probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
          final manifest =
              sourceUrl == sourceA ? olderManifest : newerManifest;
          return UpdateSourceProbeResult(
            sourceUrl: sourceUrl,
            manifestUrl: resolveManifestUri(sourceUrl).toString(),
            status: UpdateSourceProbeStatus.reachable,
            statusCode: 200,
            latency: const Duration(milliseconds: 10),
            reason: '可连接',
            manifest: manifest,
          );
        },
      );

      final updater = AutoUpdater.forTest(
        prober: prober,
        currentVersionProvider: () => AppVersion.parse('2.9.6+20906'),
        sourceUrlsLoader: () => const <String>[sourceA, sourceB],
        sourceUrlsSaver: (_) async {},
      );

      final outcome = await updater.checkForUpdatesDetailed(recordResult: false);
      expect(outcome.status, UpdateCheckStatus.updateAvailable);
      expect(outcome.hasUpdate, isTrue);
      expect(outcome.updateInfo!.sourceUrl, sourceB);
      expect(outcome.updateInfo!.manifest.buildNumber, 20908);

      // 当全部源都无更新时才判定「已是最新」
      final upToDateUpdater = AutoUpdater.forTest(
        prober: prober,
        currentVersionProvider: () => AppVersion.parse('2.9.8+20908'),
        sourceUrlsLoader: () => const <String>[sourceA, sourceB],
        sourceUrlsSaver: (_) async {},
      );
      final upToDateOutcome =
          await upToDateUpdater.checkForUpdatesDetailed(recordResult: false);
      expect(upToDateOutcome.status, UpdateCheckStatus.upToDate);
      expect(upToDateOutcome.hasUpdate, isFalse);
    });

    test('P0-2: 检查更新比较版本，诊断探测优先选中首个可用源', () async {
      const s1 = 'http://192.168.1.10:8899';
      const s2 = 'http://100.64.1.2:8899';
      const s3 = 'https://mirror1.example.com';
      const s4 = 'https://mirror2.example.com';
      final manifests = <String, UpdateManifest>{
        s1: UpdateManifest.fromJson(
          _buildManifestJson(versionName: '2.9.6', buildNumber: 20906),
        ),
        s2: UpdateManifest.fromJson(
          _buildManifestJson(versionName: '2.9.7', buildNumber: 20907),
        ),
        s3: UpdateManifest.fromJson(
          _buildManifestJson(versionName: '2.9.8', buildNumber: 20908),
        ),
        s4: UpdateManifest.fromJson(
          _buildManifestJson(versionName: '2.9.9', buildNumber: 20909),
        ),
      };

      final calledSeq = <String>[];
      final prober = UpdateSourceProber(
        probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
          calledSeq.add(sourceUrl);
          return UpdateSourceProbeResult(
            sourceUrl: sourceUrl,
            manifestUrl: resolveManifestUri(sourceUrl).toString(),
            status: UpdateSourceProbeStatus.reachable,
            statusCode: 200,
            reason: '可连接',
            manifest: manifests[sourceUrl],
          );
        },
      );

      // 默认最多核对 3 个有效可达源：在 s3 处停止，不请求 s4，取 buildNumber 最大的 s3
      final seqReport = await prober.probeSources(const <String>[
        s1,
        s2,
        s3,
        s4,
      ], probeAll: false);
      expect(calledSeq, const <String>[s1, s2, s3]);
      expect(seqReport.selectedResult!.sourceUrl, s3);
      expect(seqReport.selectedResult!.manifest!.buildNumber, 20908);

      // 诊断模式探测所有源，按配置优先级选中首个可用源。
      final allReport = await prober.probeSources(const <String>[
        s1,
        s2,
        s3,
        s4,
      ], probeAll: true);
      expect(allReport.results.map((result) => result.sourceUrl), [
        s1,
        s2,
        s3,
        s4,
      ]);
      expect(allReport.selectedResult!.sourceUrl, s1);

      // 自审回归：前 3 个自建源均可达但为旧版（<= 当前版本），第 4 个兜底源（如 GitHub）有新版时，
      // AutoUpdater 不得在 3 个旧源处提前停下，必须继续核对到第 4 个源并报告可更新！
      final staleSelfHosted = UpdateManifest.fromJson(
        _buildManifestJson(versionName: '2.9.6', buildNumber: 20906),
      );
      final freshGithub = UpdateManifest.fromJson(
        _buildManifestJson(versionName: '2.9.8', buildNumber: 20908),
      );
      final stale3Prober = UpdateSourceProber(
        probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
          return UpdateSourceProbeResult(
            sourceUrl: sourceUrl,
            manifestUrl: resolveManifestUri(sourceUrl).toString(),
            status: UpdateSourceProbeStatus.reachable,
            statusCode: 200,
            reason: '可连接',
            manifest: sourceUrl == s4 ? freshGithub : staleSelfHosted,
          );
        },
      );
      final stale3Updater = AutoUpdater.forTest(
        prober: stale3Prober,
        currentVersionProvider: () => AppVersion.parse('2.9.6+20906'),
        sourceUrlsLoader: () => const <String>[s1, s2, s3, s4],
        sourceUrlsSaver: (_) async {},
      );
      final stale3Outcome = await stale3Updater.checkForUpdatesDetailed(
        recordResult: false,
      );
      expect(stale3Outcome.status, UpdateCheckStatus.updateAvailable);
      expect(stale3Outcome.updateInfo!.sourceUrl, s4);
      expect(stale3Outcome.updateInfo!.manifest.buildNumber, 20908);
    });

    test('sequential probing falls back to Source #2 on HTTP 500, invalid '
        'manifest, or timeout', () async {
      const source1 = 'http://192.168.1.10:8080';
      const source2 = 'http://100.64.1.10:8080/apk';
      final manifest = UpdateManifest.fromJson(_buildManifestJson());

      final failureModes = <UpdateSourceProbeResult>[
        const UpdateSourceProbeResult(
          sourceUrl: source1,
          manifestUrl: '$source1/update.json',
          status: UpdateSourceProbeStatus.httpError,
          statusCode: 500,
          reason: 'HTTP 500',
        ),
        const UpdateSourceProbeResult(
          sourceUrl: source1,
          manifestUrl: '$source1/update.json',
          status: UpdateSourceProbeStatus.invalidManifest,
          statusCode: 200,
          reason: '更新清单 JSON 解析失败',
        ),
        const UpdateSourceProbeResult(
          sourceUrl: source1,
          manifestUrl: '$source1/update.json',
          status: UpdateSourceProbeStatus.timeout,
          reason: '超时',
        ),
      ];

      for (final failure in failureModes) {
        final called = <String>[];
        final prober = UpdateSourceProber(
          probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
            called.add(sourceUrl);
            if (sourceUrl == source1) {
              return failure;
            }
            return UpdateSourceProbeResult(
              sourceUrl: sourceUrl,
              manifestUrl: resolveManifestUri(sourceUrl).toString(),
              status: UpdateSourceProbeStatus.reachable,
              statusCode: 200,
              latency: const Duration(milliseconds: 25),
              reason: '可连接',
              manifest: manifest,
            );
          },
        );

        final report = await prober.probeSources(
          const <String>[source1, source2],
          probeAll: false,
        );

        expect(report.hasMatch, isTrue);
        expect(report.selectedResult!.sourceUrl, source2);
        expect(called, [
          source1,
          if (failure.status == UpdateSourceProbeStatus.timeout) source1,
          source2,
        ]);
        expect(report.results.first.status, failure.status);
      }
    });

    test('when all sources fail, formatFailureMessage lists every source and '
        'reason', () async {
      const source1 = 'http://192.168.1.10:8080';
      const source2 = 'http://100.64.1.10:8080/apk';
      const source3 = 'https://nas.example.com';

      final prober = UpdateSourceProber(
        probeOverride: (sourceUrl, {required timeout, cancelToken}) async {
          if (sourceUrl == source1) {
            return const UpdateSourceProbeResult(
              sourceUrl: source1,
              manifestUrl: '$source1/update.json',
              status: UpdateSourceProbeStatus.timeout,
              reason: '超时',
            );
          }
          if (sourceUrl == source2) {
            return const UpdateSourceProbeResult(
              sourceUrl: source2,
              manifestUrl: '$source2/update.json',
              status: UpdateSourceProbeStatus.httpError,
              statusCode: 500,
              reason: 'HTTP 500',
            );
          }
          return const UpdateSourceProbeResult(
            sourceUrl: source3,
            manifestUrl: '$source3/update.json',
            status: UpdateSourceProbeStatus.invalidManifest,
            statusCode: 200,
            reason: '更新清单字段 sha256 无效',
          );
        },
      );

      final report = await prober.probeSources(
        const <String>[source1, source2, source3],
        probeAll: false,
      );

      expect(report.hasMatch, isFalse);
      expect(report.selectedResult, isNull);
      final message = report.formatFailureMessage();
      expect(message, contains(source1));
      expect(message, contains('超时'));
      expect(message, contains(source2));
      expect(message, contains('HTTP 500'));
      expect(message, contains(source3));
      expect(message, contains('sha256'));
    });

    test('real loopback HttpServer multi-source probing classifies all statuses '
        'in sequential and probeAll modes', () async {
      await _runWithDirectHttp(() async {
        final manifestJson = jsonEncode(_buildManifestJson());

        // 1. HTTP 500 server
        final errServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        errServer.listen((request) {
          request.response.statusCode = HttpStatus.internalServerError;
          unawaited(request.response.close());
        });

        // 2. Invalid manifest JSON server
        final badJsonServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        badJsonServer.listen((request) {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write('{"versionName": "2.4.8", "broken": true}');
          unawaited(request.response.close());
        });

        // 3. Slow timeout server
        final slowServer =
            await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final slowGate = Completer<void>();
        var slowHits = 0;
        slowServer.listen((request) async {
          slowHits++;
          await slowGate.future;
          try {
            request.response.statusCode = HttpStatus.ok;
            await request.response.close();
          } catch (_) {}
        });

        // 4. Valid manifest server
        final okServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        okServer.listen((request) {
          if (request.uri.path == '/apk/update.json' ||
              request.uri.path == '/update.json') {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(manifestJson);
          } else {
            request.response.statusCode = HttpStatus.notFound;
          }
          unawaited(request.response.close());
        });

        try {
          final errUrl = 'http://127.0.0.1:${errServer.port}';
          final badJsonUrl = 'http://127.0.0.1:${badJsonServer.port}';
          final slowUrl = 'http://127.0.0.1:${slowServer.port}';
          final okUrl = 'http://127.0.0.1:${okServer.port}/apk';
          final prober = UpdateSourceProber();

          // Explicit maxReachableSources: 1 short-circuits without touching slowServer
          final shortCircuitReport = await prober.probeSources(
            <String>[okUrl, slowUrl],
            probeAll: false,
            maxReachableSources: 1,
            timeout: const Duration(milliseconds: 350),
          );
          expect(shortCircuitReport.hasMatch, isTrue);
          expect(shortCircuitReport.selectedResult!.sourceUrl, okUrl);
          expect(slowHits, 0);

          // Sequential fallback across 500 -> invalid JSON -> timeout -> valid
          final seqReport = await prober.probeSources(
            <String>[errUrl, badJsonUrl, slowUrl, okUrl],
            probeAll: false,
            timeout: const Duration(milliseconds: 350),
          );
          expect(seqReport.hasMatch, isTrue);
          expect(seqReport.selectedResult!.sourceUrl, okUrl);
          expect(seqReport.results.length, 4);
          expect(
            seqReport.resultFor(errUrl)!.status,
            UpdateSourceProbeStatus.httpError,
          );
          expect(seqReport.resultFor(errUrl)!.statusCode, 500);
          expect(
            seqReport.resultFor(badJsonUrl)!.status,
            UpdateSourceProbeStatus.invalidManifest,
          );
          expect(
            seqReport.resultFor(slowUrl)!.status,
            UpdateSourceProbeStatus.timeout,
          );
          expect(
            seqReport.resultFor(okUrl)!.status,
            UpdateSourceProbeStatus.reachable,
          );
          expect(
            seqReport.resultFor(okUrl)!.manifest!.appVersion,
            AppVersion.parse('2.4.8+20408'),
          );

          // Concurrent probeAll: true classifies every source accurately
          final allReport = await prober.probeSources(
            <String>[errUrl, badJsonUrl, slowUrl, okUrl],
            probeAll: true,
            timeout: const Duration(milliseconds: 350),
          );
          expect(allReport.hasMatch, isTrue);
          expect(allReport.selectedResult!.sourceUrl, okUrl);
          expect(allReport.results.length, 4);
          expect(
            allReport.resultFor(errUrl)!.status,
            UpdateSourceProbeStatus.httpError,
          );
          expect(
            allReport.resultFor(badJsonUrl)!.status,
            UpdateSourceProbeStatus.invalidManifest,
          );
          expect(
            allReport.resultFor(slowUrl)!.status,
            UpdateSourceProbeStatus.timeout,
          );
          expect(
            allReport.resultFor(okUrl)!.status,
            UpdateSourceProbeStatus.reachable,
          );
        } finally {
          slowGate.complete();
          await errServer.close(force: true);
          await badJsonServer.close(force: true);
          await slowServer.close(force: true);
          await okServer.close(force: true);
        }
      });
    });
  });

  group('更新源弱网探测', () {
    test('各源并行等待，超时后间隔 800ms 重试且按列表优先级选中', () async {
      const first = 'https://first.test';
      const second = 'https://second.test';
      const third = 'https://third.test';
      const shortTimeout = Duration(milliseconds: 150);
      final stopwatch = Stopwatch()..start();
      final attempts = <String, int>{};
      final firstTimeouts = <String, Duration>{};
      final prober = UpdateSourceProber(
        probeOverride: (url, {required timeout, cancelToken}) async {
          final attempt = attempts.update(
            url,
            (value) => value + 1,
            ifAbsent: () => 1,
          );
          if (attempt == 2) {
            expect(
              stopwatch.elapsed - firstTimeouts[url]!,
              greaterThanOrEqualTo(const Duration(milliseconds: 800)),
            );
          }
          final timesOut = url == third || (url == first && attempt == 1);
          await Future<void>.delayed(
            timesOut ? timeout : const Duration(milliseconds: 20),
          );
          if (timesOut && attempt == 1) firstTimeouts[url] = stopwatch.elapsed;
          return UpdateSourceProbeResult(
            sourceUrl: url,
            manifestUrl: resolveManifestUri(url).toString(),
            status: timesOut
                ? UpdateSourceProbeStatus.timeout
                : UpdateSourceProbeStatus.reachable,
            reason: timesOut ? '超时' : '可连接',
            manifest: timesOut
                ? null
                : UpdateManifest.fromJson(_buildManifestJson()),
          );
        },
      );

      expect(defaultUpdateProbeTimeout, const Duration(seconds: 10));
      final pending = prober.probeSources(
        [first, second, third],
        probeAll: true,
        timeout: shortTimeout,
      );
      expect(attempts, {first: 1, second: 1, third: 1});
      final result = await pending;
      expect(attempts, {first: 2, second: 1, third: 2});
      expect(
        stopwatch.elapsed,
        lessThan(shortTimeout * 2 + updateProbeRetryDelay + const Duration(milliseconds: 600)),
      );
      expect(result.results.map((item) => item.sourceUrl), [
        first,
        second,
        third,
      ]);
      expect(result.selectedResult?.sourceUrl, first);
      expect(result.resultFor(first)?.attempts, 2);
      expect(result.resultFor(second)?.attempts, 1);
      expect(result.resultFor(third)?.attempts, 2);
      expect(result.resultFor(third)?.status, UpdateSourceProbeStatus.timeout);
    });

    test('真实 HTTP 首次超时后重试成功，手动重试复用已暖连接', () async {
      await _runWithDirectHttp(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final manifestJson = jsonEncode(_buildManifestJson());
        final source = 'http://127.0.0.1:${server.port}';
        final ports = <int>[];
        server.listen((request) async {
          ports.add(request.connectionInfo!.remotePort);
          if (ports.length == 1) return; // 首次停在响应头前，等待探测主动中止。
          request.response.write(manifestJson);
          await request.response.close();
        });
        final prober = UpdateSourceProber();
        try {
          final warmed = await prober.probeUrl(
            source,
            timeout: const Duration(milliseconds: 350),
          );
          expect(warmed.isReachable, isTrue);
          expect(warmed.attempts, 2);
          expect(warmed.statusCode, 200);
          final checkedAgain = await prober.probeUrl(source);
          expect(checkedAgain.isReachable, isTrue);
          expect(ports, hasLength(3));
          expect(ports[2], ports[1]);
        } finally {
          prober.closeIdleConnections();
          await server.close(force: true);
        }
      });
    });
  });

  group('4. Resumable Downloader, Cancellation & Mandatory SHA256 Verification',
      () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kazumi_update_dl_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('full download verifies SHA256, promotes .part, and reports stages',
        () async {
      await _runWithDirectHttp(() async {
        final payload = _generatePayloadBytes(64 * 1024);
        final expectedHash = sha256.convert(payload).toString();
        var requestCount = 0;

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          requestCount++;
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = payload.length
            ..add(payload);
          unawaited(request.response.close());
        });

        try {
          final filePath = '${tempDir.path}/kazumi-2.4.8.apk';
          final progressEvents = <UpdateDownloadProgress>[];
          final receiveEvents = <(int, int)>[];

          final resultPath = await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/kazumi-2.4.8.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
            onProgress: progressEvents.add,
            onReceiveProgress: (received, total) =>
                receiveEvents.add((received, total)),
          );

          expect(resultPath, filePath);
          expect(requestCount, 1);
          expect(await File(filePath).exists(), isTrue);
          expect(await File('$filePath.part').exists(), isFalse);
          expect(await File(filePath).readAsBytes(), payload);

          // Stage ordering: downloading -> verifying -> completed
          final stages = progressEvents.map((e) => e.stage).toList();
          expect(stages, contains(UpdateDownloadStage.downloading));
          expect(stages, contains(UpdateDownloadStage.verifying));
          expect(stages.last, UpdateDownloadStage.completed);
          expect(
            stages.indexOf(UpdateDownloadStage.downloading),
            lessThan(stages.indexOf(UpdateDownloadStage.verifying)),
          );
          expect(
            stages.indexOf(UpdateDownloadStage.verifying),
            lessThan(stages.indexOf(UpdateDownloadStage.completed)),
          );
          expect(
            progressEvents.every((e) => e.bytesPerSecond >= 0),
            isTrue,
          );
          expect(progressEvents.last.receivedBytes, payload.length);
          expect(progressEvents.last.totalBytes, payload.length);
          expect(progressEvents.last.fraction, 1.0);
          expect(receiveEvents.last, (payload.length, payload.length));

          // Verified cache reuse: second call performs zero HTTP requests
          final cacheStages = <UpdateDownloadStage>[];
          final cachedPath = await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/kazumi-2.4.8.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
            onProgress: (p) => cacheStages.add(p.stage),
          );
          expect(cachedPath, filePath);
          expect(requestCount, 1);
          expect(cacheStages, const <UpdateDownloadStage>[
            UpdateDownloadStage.verifying,
            UpdateDownloadStage.completed,
          ]);
        } finally {
          await server.close(force: true);
        }
      });
    });

    test('SHA256 mismatch throws UpdateIntegrityException and deletes BOTH '
        'target and .part files', () async {
      await _runWithDirectHttp(() async {
        final originalPayload = _generatePayloadBytes(32 * 1024);
        final expectedHash = sha256.convert(originalPayload).toString();
        final tamperedPayload = Uint8List.fromList(originalPayload);
        tamperedPayload[1024] ^= 0xFF;
        final tamperedHash = sha256.convert(tamperedPayload).toString();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = tamperedPayload.length
            ..add(tamperedPayload);
          unawaited(request.response.close());
        });

        try {
          final filePath = '${tempDir.path}/tampered.apk';
          await expectLater(
            downloadUpdateFile(
              url: 'http://127.0.0.1:${server.port}/tampered.apk',
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: originalPayload.length,
              cancelToken: CancelToken(),
            ),
            throwsA(
              isA<UpdateIntegrityException>()
                  .having((e) => e.expected, 'expected', expectedHash)
                  .having((e) => e.actual, 'actual', tamperedHash),
            ),
          );

          // Strict integrity invariant: neither final APK nor .part remains
          expect(await File(filePath).exists(), isFalse);
          expect(await File('$filePath.part').exists(), isFalse);
        } finally {
          await server.close(force: true);
        }
      });
    });

    test('HTTP Range 206 Partial Content resumes from .part and passes SHA256',
        () async {
      await _runWithDirectHttp(() async {
        final payload = _generatePayloadBytes(64 * 1024);
        final expectedHash = sha256.convert(payload).toString();
        const resumeOffset = 20 * 1024;
        final recordedRanges = <String?>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
          recordedRanges.add(rangeHeader);
          if (rangeHeader == 'bytes=$resumeOffset-') {
            final remaining = payload.sublist(resumeOffset);
            request.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $resumeOffset-${payload.length - 1}/${payload.length}',
              )
              ..headers.contentLength = remaining.length
              ..add(remaining);
          } else {
            request.response.statusCode = HttpStatus.badRequest;
          }
          unawaited(request.response.close());
        });

        try {
          final filePath = '${tempDir.path}/resumed.apk';
          final partFile = File('$filePath.part');
          await partFile.writeAsBytes(payload.sublist(0, resumeOffset));

          final events = <UpdateDownloadProgress>[];
          final resultPath = await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/resumed.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
            onProgress: events.add,
          );

          expect(resultPath, filePath);
          expect(recordedRanges, const <String?>['bytes=$resumeOffset-']);
          expect(events.any((e) => e.resumed), isTrue);
          expect(events.last.resumed, isTrue);
          expect(events.last.stage, UpdateDownloadStage.completed);
          expect(await partFile.exists(), isFalse);
          expect(await File(filePath).readAsBytes(), payload);
        } finally {
          await server.close(force: true);
        }
      });
    });

    test('server ignoring Range with 200 OK cleanly overwrites from byte 0',
        () async {
      await _runWithDirectHttp(() async {
        final payload = _generatePayloadBytes(32 * 1024);
        final expectedHash = sha256.convert(payload).toString();
        final recordedRanges = <String?>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          recordedRanges.add(request.headers.value(HttpHeaders.rangeHeader));
          // Deliberately ignore Range and respond with full 200 OK
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = payload.length
            ..add(payload);
          unawaited(request.response.close());
        });

        try {
          final filePath = '${tempDir.path}/overwrite-200.apk';
          final partFile = File('$filePath.part');
          // Pre-seed stale bytes that would fail SHA256 if mistakenly appended
          await partFile.writeAsBytes(Uint8List(4096));

          final events = <UpdateDownloadProgress>[];
          await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/overwrite-200.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
            onProgress: events.add,
          );

          expect(recordedRanges, const <String?>['bytes=4096-']);
          expect(events.every((e) => !e.resumed), isTrue);
          expect(await partFile.exists(), isFalse);
          expect(await File(filePath).readAsBytes(), payload);
        } finally {
          await server.close(force: true);
        }
      });
    });

    test('server replying 416 deletes stale .part and retries from byte 0',
        () async {
      await _runWithDirectHttp(() async {
        final payload = _generatePayloadBytes(32 * 1024);
        final expectedHash = sha256.convert(payload).toString();
        final recordedRanges = <String?>[];

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
          recordedRanges.add(rangeHeader);
          if (rangeHeader != null) {
            request.response.statusCode =
                HttpStatus.requestedRangeNotSatisfiable;
          } else {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = payload.length
              ..add(payload);
          }
          unawaited(request.response.close());
        });

        try {
          final filePath = '${tempDir.path}/retry-416.apk';
          final partFile = File('$filePath.part');
          await partFile.writeAsBytes(Uint8List(8192));

          await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/retry-416.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
          );

          expect(recordedRanges, const <String?>['bytes=8192-', null]);
          expect(await partFile.exists(), isFalse);
          expect(await File(filePath).readAsBytes(), payload);
        } finally {
          await server.close(force: true);
        }
      });
    });

    test('cancellation throws UpdateDownloadCancelledException and preserves '
        '.part for subsequent resume', () async {
      await _runWithDirectHttp(() async {
        final payload = _generatePayloadBytes(64 * 1024);
        final expectedHash = sha256.convert(payload).toString();
        const firstChunkSize = 16 * 1024;
        final holdGate = Completer<void>();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
          if (rangeHeader == null) {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = payload.length
              ..add(payload.sublist(0, firstChunkSize));
            await request.response.flush();
            await holdGate.future;
            try {
              request.response.add(payload.sublist(firstChunkSize));
              await request.response.close();
            } catch (_) {}
          } else {
            final match = RegExp(r'^bytes=(\d+)-$').firstMatch(rangeHeader)!;
            final offset = int.parse(match.group(1)!);
            final remaining = payload.sublist(offset);
            request.response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $offset-${payload.length - 1}/${payload.length}',
              )
              ..headers.contentLength = remaining.length
              ..add(remaining);
            await request.response.close();
          }
        });

        try {
          final filePath = '${tempDir.path}/cancel-resume.apk';
          final partFile = File('$filePath.part');
          final cancelToken = CancelToken();

          await expectLater(
            downloadUpdateFile(
              url: 'http://127.0.0.1:${server.port}/cancel-resume.apk',
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: payload.length,
              cancelToken: cancelToken,
              onProgress: (progress) {
                if (progress.receivedBytes > 0 && !cancelToken.isCancelled) {
                  cancelToken.cancel('user_cancelled');
                }
              },
            ),
            throwsA(isA<UpdateDownloadCancelledException>()),
          );

          // Final APK must not exist, while partial bytes are preserved on disk
          expect(await File(filePath).exists(), isFalse);
          expect(await partFile.exists(), isTrue);
          expect(await partFile.length(), greaterThan(0));
          expect(await partFile.length(), lessThan(payload.length));

          // Resuming with a fresh CancelToken completes using HTTP Range 206
          final resumeEvents = <UpdateDownloadProgress>[];
          await downloadUpdateFile(
            url: 'http://127.0.0.1:${server.port}/cancel-resume.apk',
            filePath: filePath,
            expectedHash: expectedHash,
            expectedFileSize: payload.length,
            cancelToken: CancelToken(),
            onProgress: resumeEvents.add,
          );
          expect(resumeEvents.any((e) => e.resumed), isTrue);
          expect(await partFile.exists(), isFalse);
          expect(await File(filePath).readAsBytes(), payload);
        } finally {
          if (!holdGate.isCompleted) {
            holdGate.complete();
          }
          await server.close(force: true);
        }
      });
    });

    test('cleanupStaleUpdateFiles removes old .apk/.part while keeping active '
        'target and unrelated files', () async {
      final oldApk = File('${tempDir.path}/kazumi-2.4.6.apk');
      final oldPart = File('${tempDir.path}/kazumi-2.4.6.apk.part');
      final activeApk = File('${tempDir.path}/kazumi-2.4.8.apk');
      final activePart = File('${tempDir.path}/kazumi-2.4.8.apk.part');
      final unrelated = File('${tempDir.path}/readme.txt');

      await oldApk.writeAsString('old');
      await oldPart.writeAsString('old-part');
      await activeApk.writeAsString('active');
      await activePart.writeAsString('active-part');
      await unrelated.writeAsString('keep');

      await cleanupStaleUpdateFiles(tempDir, keepFileName: 'kazumi-2.4.8.apk');

      expect(await oldApk.exists(), isFalse);
      expect(await oldPart.exists(), isFalse);
      expect(await activeApk.exists(), isTrue);
      expect(await activePart.exists(), isTrue);
      expect(await unrelated.exists(), isTrue);
    });
  });

  group('5. Wi-Fi Startup Check Gate & Independent Storage Keys', () {
    test('isWifiAllowedForAutoUpdate evaluates connectivity combinations '
        'correctly', () {
      // Allowed transports
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[ConnectivityResult.wifi],
          isDesktopOverride: false,
        ),
        isTrue,
      );
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[
            ConnectivityResult.wifi,
            ConnectivityResult.vpn,
          ],
          isDesktopOverride: false,
        ),
        isTrue,
      );
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[ConnectivityResult.ethernet],
          isDesktopOverride: false,
        ),
        isTrue,
      );

      // Blocked cellular and offline states
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[ConnectivityResult.mobile],
          isDesktopOverride: false,
        ),
        isFalse,
      );
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[
            ConnectivityResult.mobile,
            ConnectivityResult.vpn,
          ],
          isDesktopOverride: false,
        ),
        isFalse,
      );
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[ConnectivityResult.none],
          isDesktopOverride: false,
        ),
        isFalse,
      );
      expect(
        isWifiAllowedForAutoUpdate(
          const <ConnectivityResult>[],
          isDesktopOverride: false,
        ),
        isFalse,
      );
    });

    test('checkWifiAllowedForAutoUpdate respects custom checker and fallback',
        () async {
      expect(
        await checkWifiAllowedForAutoUpdate(
          connectivityChecker: () async => const <ConnectivityResult>[
            ConnectivityResult.mobile,
            ConnectivityResult.vpn,
          ],
          isDesktopOverride: false,
        ),
        isFalse,
      );
      expect(
        await checkWifiAllowedForAutoUpdate(
          connectivityChecker: () async => throw StateError('plugin error'),
          isDesktopOverride: false,
        ),
        isFalse,
      );
      expect(
        await checkWifiAllowedForAutoUpdate(
          connectivityChecker: () async => throw StateError('plugin error'),
          isDesktopOverride: true,
        ),
        isTrue,
      );
    });

    test('SettingsKeys registers all 6 update keys in SettingGroup.update with '
        'expected defaults', () {
      const updateKeys = <SettingKey<Object?>>[
        SettingsKeys.updateManifestUrls,
        SettingsKeys.updateActiveSourceUrl,
        SettingsKeys.autoUpdateWifiOnly,
        SettingsKeys.lastUpdateCheckAt,
        SettingsKeys.lastUpdateCheckStatus,
        SettingsKeys.lastUpdateCheckResult,
      ];

      final groupKeys = SettingsKeys.byGroup(SettingGroup.update);
      final seenNames = <String>{};

      for (final key in updateKeys) {
        expect(key.group, SettingGroup.update);
        expect(SettingsKeys.all, contains(key));
        expect(groupKeys, contains(key));
        expect(seenNames.add(key.name), isTrue);
      }

      expect(SettingsKeys.autoUpdate.group, SettingGroup.update);
      expect(SettingsKeys.autoUpdate.defaultValue, isTrue);
      expect(SettingsKeys.autoUpdateWifiOnly.defaultValue, isTrue);
    });
  });

  group('6. AutoUpdater.forTest, AndroidApkInstaller & UpdateAvailableDialog',
      () {
    group('AutoUpdater.forTest', () {
      test('returns unconfigured when no update sources are configured',
          () async {
        final fixedNow = DateTime.utc(2026, 6, 1, 8, 0, 0);
        final updater = AutoUpdater.forTest(
          sourceUrlsLoader: () => const <String>[],
          currentVersionProvider: () => AppVersion.parse('2.4.7+20407'),
          nowProvider: () => fixedNow,
        );

        final outcome = await updater.checkForUpdatesDetailed();

        expect(outcome.status, UpdateCheckStatus.unconfigured);
        expect(outcome.hasUpdate, isFalse);
        expect(outcome.updateInfo, isNull);
        expect(outcome.checkedAt, fixedNow);
        expect(updater.status.status, UpdateCheckStatus.unconfigured);
      });

      test('returns updateAvailable with resolved apkDownloadUrl and '
          'downloadPageUrl when remote is newer', () async {
        const sourceUrl = 'http://100.64.1.10:8080/apk';
        const manifestUrl = 'http://100.64.1.10:8080/apk/update.json';
        final manifest = UpdateManifest.fromJson(
          _buildManifestJson(
            versionName: '2.4.8',
            buildNumber: 20408,
            apkUrl: 'kazumi-2.4.8.apk',
            includeDownloadPageUrl: false,
          ),
        );

        final prober = UpdateSourceProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            return UpdateSourceProbeResult(
              sourceUrl: url,
              manifestUrl: manifestUrl,
              status: UpdateSourceProbeStatus.reachable,
              statusCode: 200,
              latency: const Duration(milliseconds: 18),
              reason: '可连接',
              manifest: manifest,
            );
          },
        );

        final updater = AutoUpdater.forTest(
          prober: prober,
          sourceUrlsLoader: () => const <String>[sourceUrl],
          currentVersionProvider: () => AppVersion.parse('2.4.7+20407'),
        );

        final outcome = await updater.checkForUpdatesDetailed();

        expect(outcome.status, UpdateCheckStatus.updateAvailable);
        expect(outcome.hasUpdate, isTrue);
        final info = outcome.updateInfo!;
        expect(info.versionDisplay, '2.4.8+20408');
        expect(
          info.apkDownloadUrl,
          'http://100.64.1.10:8080/apk/kazumi-2.4.8.apk',
        );
        expect(info.downloadPageUrl, 'http://100.64.1.10:8080/apk/');
        expect(info.sourceUrl, sourceUrl);
        expect(updater.status.activeSourceUrl, sourceUrl);
        expect(updater.status.availableUpdate, info);
      });

      test('returns upToDate when remote version is equal or older', () async {
        const sourceUrl = 'http://192.168.1.10:8080';

        for (final remote in const <(String, int)>[
          ('2.4.7', 20407),
          ('2.4.6', 20406),
          ('2.4.7', 20406),
        ]) {
          final manifest = UpdateManifest.fromJson(
            _buildManifestJson(
              versionName: remote.$1,
              buildNumber: remote.$2,
            ),
          );
          final prober = UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              return UpdateSourceProbeResult(
                sourceUrl: url,
                manifestUrl: '$url/update.json',
                status: UpdateSourceProbeStatus.reachable,
                statusCode: 200,
                reason: '可连接',
                manifest: manifest,
              );
            },
          );

          final updater = AutoUpdater.forTest(
            prober: prober,
            sourceUrlsLoader: () => const <String>[sourceUrl],
            currentVersionProvider: () => AppVersion.parse('2.4.7+20407'),
          );

          final outcome = await updater.checkForUpdatesDetailed();
          expect(
            outcome.status,
            UpdateCheckStatus.upToDate,
            reason: 'Expected upToDate for remote ${remote.$1}+${remote.$2}',
          );
          expect(outcome.hasUpdate, isFalse);
          expect(outcome.updateInfo, isNull);
        }
      });

      test('autoCheckForUpdates skips network call when wifiOnly is enabled '
          'and device is on mobile + VPN', () async {
        var probeCallCount = 0;
        final prober = UpdateSourceProber(
          probeOverride: (url, {required timeout, cancelToken}) async {
            probeCallCount++;
            return UpdateSourceProbeResult(
              sourceUrl: url,
              manifestUrl: '$url/update.json',
              status: UpdateSourceProbeStatus.reachable,
              statusCode: 200,
              reason: '可连接',
              manifest: UpdateManifest.fromJson(_buildManifestJson()),
            );
          },
        );

        final updater = AutoUpdater.forTest(
          prober: prober,
          sourceUrlsLoader: () => const <String>['http://100.64.1.10:8080'],
          autoUpdateEnabledProvider: () => true,
          wifiOnlyEnabledProvider: () => true,
          isAndroidOverride: () => true,
          isWindowsOverride: () => false,
          connectivityChecker: () async => const <ConnectivityResult>[
            ConnectivityResult.mobile,
            ConnectivityResult.vpn,
          ],
        );

        await updater.autoCheckForUpdates();

        expect(probeCallCount, 0);
        expect(updater.status.status, UpdateCheckStatus.skippedNotWifi);
      });

      test('openDownloadPage invokes URL launcher with resolved downloadPageUrl'
          ' (Windows desktop flow)', () async {
        final launchedUris = <Uri>[];
        final updater = AutoUpdater.forTest(
          isAndroidOverride: () => false,
          isWindowsOverride: () => true,
          urlLauncherOverride: (uri) async {
            launchedUris.add(uri);
            return true;
          },
        );

        final manifest = UpdateManifest.fromJson(
          _buildManifestJson(downloadPageUrl: 'downloads/index.html'),
        );
        final manifestUri =
            Uri.parse('http://192.168.1.10:8080/kazumi/update.json');
        final info = UpdateInfo(
          manifest: manifest,
          currentVersion: AppVersion.parse('2.4.7+20407'),
          sourceUrl: 'http://192.168.1.10:8080/kazumi',
          manifestUrl: manifestUri.toString(),
          apkDownloadUrl: manifest.resolveApkUri(manifestUri).toString(),
          downloadPageUrl:
              manifest.resolveDownloadPageUri(manifestUri).toString(),
        );

        await updater.openDownloadPage(info);

        expect(launchedUris, <Uri>[
          Uri.parse('http://192.168.1.10:8080/kazumi/downloads/index.html'),
        ]);
      });
    });

    group('AndroidApkInstaller (mocked MethodChannel)', () {
      const testChannel = MethodChannel(AndroidApkInstaller.channelName);

      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(testChannel, null);
      });

      test('canRequestPackageInstalls returns channel result on Android and '
          'false on non-Android', () async {
        var channelValue = true;
        var calls = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(testChannel, (call) async {
          calls++;
          if (call.method == 'canRequestPackageInstalls') {
            return channelValue;
          }
          return null;
        });

        final androidInstaller = AndroidApkInstaller(
          channel: testChannel,
          isAndroidOverride: () => true,
        );
        expect(await androidInstaller.canRequestPackageInstalls(), isTrue);
        channelValue = false;
        expect(await androidInstaller.canRequestPackageInstalls(), isFalse);
        expect(calls, 2);

        final desktopInstaller = AndroidApkInstaller(
          channel: testChannel,
          isAndroidOverride: () => false,
        );
        expect(await desktopInstaller.canRequestPackageInstalls(), isFalse);
        expect(calls, 2);
      });

      test('openUnknownSourcesSettings invokes channel and returns updated '
          'permission state', () async {
        var granted = false;
        final invokedMethods = <String>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(testChannel, (call) async {
          invokedMethods.add(call.method);
          if (call.method == 'openUnknownSourcesSettings') {
            return granted;
          }
          return null;
        });

        final installer = AndroidApkInstaller(
          channel: testChannel,
          isAndroidOverride: () => true,
        );

        expect(await installer.openUnknownSourcesSettings(), isFalse);
        granted = true;
        expect(await installer.openUnknownSourcesSettings(), isTrue);
        expect(invokedMethods, const <String>[
          'openUnknownSourcesSettings',
          'openUnknownSourcesSettings',
        ]);
      });

      test('installApk maps success, platform errors, and non-Android platform',
          () async {
        Object? mockBehavior = true;
        Map<Object?, Object?>? lastArgs;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(testChannel, (call) async {
          if (call.method == 'installApk') {
            lastArgs = call.arguments as Map<Object?, Object?>?;
            if (mockBehavior is PlatformException) {
              throw mockBehavior;
            }
            return mockBehavior;
          }
          return null;
        });

        final androidInstaller = AndroidApkInstaller(
          channel: testChannel,
          isAndroidOverride: () => true,
        );

        // Success -> launched
        final launched =
            await androidInstaller.installApk('/data/local/tmp/kazumi.apk');
        expect(launched.status, ApkInstallStatus.launched);
        expect(launched.isSuccess, isTrue);
        expect(lastArgs, const <String, dynamic>{
          'filePath': '/data/local/tmp/kazumi.apk',
        });

        // PERMISSION_REQUIRED -> permissionRequired
        mockBehavior = PlatformException(code: 'PERMISSION_REQUIRED');
        final permRequired =
            await androidInstaller.installApk('/data/local/tmp/kazumi.apk');
        expect(permRequired.status, ApkInstallStatus.permissionRequired);
        expect(permRequired.isSuccess, isFalse);

        // FILE_NOT_FOUND -> fileNotFound
        mockBehavior = PlatformException(code: 'FILE_NOT_FOUND');
        final notFound =
            await androidInstaller.installApk('/data/local/tmp/missing.apk');
        expect(notFound.status, ApkInstallStatus.fileNotFound);

        // NO_INSTALLER -> noInstaller
        mockBehavior = PlatformException(code: 'NO_INSTALLER');
        final noInstaller =
            await androidInstaller.installApk('/data/local/tmp/kazumi.apk');
        expect(noInstaller.status, ApkInstallStatus.noInstaller);

        // Non-Android -> unsupportedPlatform
        final nonAndroidInstaller = AndroidApkInstaller(
          channel: testChannel,
          isAndroidOverride: () => false,
        );
        final unsupported =
            await nonAndroidInstaller.installApk('/tmp/kazumi.apk');
        expect(unsupported.status, ApkInstallStatus.unsupportedPlatform);
      });
    });

    group('UpdateAvailableDialog widget tests', () {
      UpdateInfo buildSampleUpdateInfo({
        String minSupportedVersion = '2.4.8',
      }) {
        final manifest = UpdateManifest.fromJson(
          _buildManifestJson(
            versionName: '2.4.8',
            buildNumber: 20408,
            fileSize: 44564480, // 42.5 MB
            changelog: '- 修复已知问题\n- 优化局域网下载速度',
            minSupportedVersion: minSupportedVersion,
            publishedAt: '2026-06-01T12:00:00Z',
          ),
        );
        return UpdateInfo(
          manifest: manifest,
          currentVersion: AppVersion.parse('2.4.7+20407'),
          sourceUrl: 'http://192.168.1.10:8080',
          manifestUrl: 'http://192.168.1.10:8080/update.json',
          apkDownloadUrl: 'http://192.168.1.10:8080/kazumi-2.4.8.apk',
          downloadPageUrl: 'http://192.168.1.10:8080/',
          sourceLatency: const Duration(milliseconds: 24),
        );
      }

      testWidgets('Android renders metadata, minSupportedVersion warning, and '
          'pops true when tapping 下载更新', (tester) async {
        final info = buildSampleUpdateInfo(minSupportedVersion: '2.4.8');
        bool? dialogResult;
        bool? disableAutoUpdateValue;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showDialog<bool>(
                      context: context,
                      builder: (_) => UpdateAvailableDialog(
                        updateInfo: info,
                        isAndroidOverride: true,
                        onDisableAutoUpdateChanged: (value) {
                          disableAutoUpdateValue = value;
                        },
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.text('发现新版本'), findsOneWidget);
        expect(find.text('2.4.8+20408'), findsOneWidget);
        expect(find.text('当前 2.4.7+20407'), findsOneWidget);
        expect(find.text(formatBytes(info.fileSize)), findsOneWidget);
        expect(find.text('- 修复已知问题\n- 优化局域网下载速度'), findsOneWidget);
        expect(find.text('更新源：192.168.1.10:8080 (24 ms)'), findsOneWidget);
        expect(
          find.text('当前版本低于最低支持版本 2.4.8，建议尽快更新'),
          findsOneWidget,
        );
        expect(find.text('下载更新'), findsOneWidget);
        expect(find.text('打开下载页'), findsNothing);
        expect(find.text('桌面端将打开浏览器下载页面，请手动下载并更新'), findsNothing);

        // Toggle auto-update opt-out checkbox
        await tester.tap(find.text('不再自动检查'));
        await tester.pumpAndSettle();
        expect(disableAutoUpdateValue, isTrue);

        // Tap primary action -> pops true
        await tester.tap(find.text('下载更新'));
        await tester.pumpAndSettle();
        expect(dialogResult, isTrue);
      });

      testWidgets('Windows renders 打开下载页 button and desktop hint instead of '
          '下载更新', (tester) async {
        final info = buildSampleUpdateInfo(minSupportedVersion: '2.4.0');
        bool? dialogResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showDialog<bool>(
                      context: context,
                      builder: (_) => UpdateAvailableDialog(
                        updateInfo: info,
                        isAndroidOverride: false,
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.text('2.4.8+20408'), findsOneWidget);
        expect(find.text('当前 2.4.7+20407'), findsOneWidget);
        expect(find.text('打开下载页'), findsOneWidget);
        expect(find.text('下载更新'), findsNothing);
        expect(find.text('桌面端将打开浏览器下载页面，请手动下载并更新'), findsOneWidget);
        // Local version meets minSupportedVersion -> warning banner hidden
        expect(
          find.textContaining('当前版本低于最低支持版本'),
          findsNothing,
        );

        await tester.tap(find.text('打开下载页'));
        await tester.pumpAndSettle();
        expect(dialogResult, isTrue);

        // Re-open and tap 稍后 -> pops false
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('稍后'));
        await tester.pumpAndSettle();
        expect(dialogResult, isFalse);
      });
    });

    group('UpdateSettingsPage widget test', () {
      late Directory hiveDir;
      late PathProviderPlatform originalPaths;

      setUpAll(() async {
        hiveDir = await Directory.systemTemp.createTemp('kazumi_update_ui_');
        originalPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _TestUpdatePaths(hiveDir.path);
        Hive.init(hiveDir.path);
        await GStorage.init();
      });

      tearDownAll(() async {
        await Hive.close();
        PathProviderPlatform.instance = originalPaths;
        for (var attempt = 0; attempt < 5; attempt++) {
          if (!await hiveDir.exists()) break;
          try {
            await hiveDir.delete(recursive: true);
            break;
          } on FileSystemException {
            if (attempt == 4) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      });

      testWidgets('默认源显示逐条失败诊断并可重试', (tester) async {
        tester.view.physicalSize = const Size(900, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const forbidden = 'https://blocked.test';
        const invalid = 'https://invalid.test';
        const slow = 'https://slow.test';
        final updater = AutoUpdater.forTest(
          sourceUrlsLoader: () => const [],
          defaultUpdateSourcesRaw: '$forbidden;$invalid;$slow',
          prober: UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              final (status, code, reason) = switch (url) {
                forbidden => (
                  UpdateSourceProbeStatus.httpError,
                  403,
                  '更新源拒绝访问',
                ),
                invalid => (
                  UpdateSourceProbeStatus.invalidManifest,
                  200,
                  '更新清单 JSON 解析失败',
                ),
                _ => (UpdateSourceProbeStatus.timeout, null, '超时'),
              };
              return UpdateSourceProbeResult(
                sourceUrl: url,
                manifestUrl: resolveManifestUri(url).toString(),
                status: status,
                statusCode: code,
                latency: const Duration(milliseconds: 42),
                reason: reason,
              );
            },
          ),
        );
        await tester.pumpWidget(
          MaterialApp(home: UpdateSettingsPage(updater: updater)),
        );
        expect(find.text('已使用内置默认更新源（3 个），可在下方添加/调整'), findsOneWidget);
        expect(find.textContaining('超时表示未在时限内完成请求'), findsOneWidget);

        await tester.tap(find.text('探测更新源'));
        await tester.pumpAndSettle();
        expect(find.text('HTTP 403 · 42 ms · 更新源拒绝访问'), findsOneWidget);
        expect(find.text('HTTP 200 · 42 ms · 更新清单 JSON 解析失败'), findsOneWidget);
        expect(find.textContaining('已重试 1 次 · 超时'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
      });

      testWidgets(
        'renders 软件更新 section, version, source list, and auto-check toggles',
        (tester) async {
          tester.view.physicalSize = const Size(900, 1400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

        var savedUrls = <String>[
          'http://192.168.1.10:8080/update.json',
          'https://raw.githubusercontent.com/owner/kazumi-selfuse/main/update.json',
        ];
        final updater = AutoUpdater.forTest(
          currentVersionProvider: () => AppVersion.parse('2.4.7+20407'),
          sourceUrlsLoader: () => savedUrls,
          sourceUrlsSaver: (urls) async {
            savedUrls = urls;
          },
          prober: UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              return UpdateSourceProbeResult(
                sourceUrl: url,
                manifestUrl: url,
                status: UpdateSourceProbeStatus.reachable,
                statusCode: 200,
                latency: const Duration(milliseconds: 12),
                reason: '可连接',
                manifest: UpdateManifest.fromJson(
                  _buildManifestJson(versionName: '2.4.7', buildNumber: 20407),
                ),
              );
            },
          ),
        );

        await tester.pumpWidget(
          MaterialApp(home: UpdateSettingsPage(updater: updater)),
        );
        await tester.pumpAndSettle();

        expect(find.text('软件更新'), findsOneWidget);
        expect(find.text('当前版本'), findsOneWidget);
        expect(find.textContaining('2.4.7+20407'), findsOneWidget);
        expect(find.text('上次检查时间'), findsOneWidget);
        expect(find.text('从未检查'), findsOneWidget);
        expect(find.text('检查结果'), findsOneWidget);
        expect(find.text('检查更新'), findsOneWidget);
        expect(find.text('更新源配置'), findsOneWidget);
        expect(find.text('探测更新源'), findsOneWidget);
        expect(find.text('自建源'), findsOneWidget);
        expect(find.text('GitHub 源'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('启动时自动检查应用更新'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('启动时自动检查应用更新'), findsOneWidget);
        expect(find.text('仅在 Wi-Fi 下自动检查'), findsOneWidget);
        expect(find.text('启动时检查规则更新'), findsOneWidget);
        expect(GStorage.getSetting(SettingsKeys.autoUpdate), isTrue);
        expect(GStorage.getSetting(SettingsKeys.autoUpdateWifiOnly), isTrue);
        expect(tester.takeException(), isNull);
      });
    });

    group('7. Self-Use Update Consolidation, GitHub Fallback & Error Categories',
        () {
      late Directory tempDir;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('kazumi_upd_v2_test_');
      });

      tearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      test('resolveManifestUri and isGitHubUpdateSourceUrl handle GitHub repo, '
          'raw, query strings, .GIT, proxy prefix, and self-hosted sources', () {
        expect(
          resolveManifestUri('https://github.com/owner/repo').toString(),
          'https://raw.githubusercontent.com/owner/repo/main/update.json',
        );
        expect(
          resolveManifestUri(
            'https://github.com/owner/repo.GIT?tab=readme-ov-file',
          ).toString(),
          'https://raw.githubusercontent.com/owner/repo/main/update.json',
        );
        expect(
          resolveManifestUri(
            'https://github.com/owner/repo/blob/main/update.json?raw=true',
          ).toString(),
          'https://raw.githubusercontent.com/owner/repo/main/update.json',
        );
        expect(
          resolveManifestUri(
            'https://github.com/owner/repo/raw/main/update.json',
          ).toString(),
          'https://raw.githubusercontent.com/owner/repo/main/update.json',
        );
        expect(
          resolveManifestUri(
            'https://github.com/owner/repo/tree/main/dist?ref=1',
          ).toString(),
          'https://raw.githubusercontent.com/owner/repo/main/dist/update.json',
        );
        expect(
          resolveManifestUri(
            'https://gh-proxy.org/https://github.com/owner/repo/blob/main/update.json',
          ).toString(),
          'https://gh-proxy.org/https://raw.githubusercontent.com/owner/repo/main/update.json',
        );
        expect(
          resolveManifestUri(
            'https://github.com/owner/repo/releases/latest/download',
          ).toString(),
          'https://github.com/owner/repo/releases/latest/download/update.json',
        );

        expect(
          isGitHubUpdateSourceUrl(
            'https://raw.githubusercontent.com/owner/repo/main/update.json',
          ),
          isTrue,
        );
        expect(
          isGitHubUpdateSourceUrl(
            'https://gh-proxy.org/https://raw.githubusercontent.com/owner/repo/main/update.json',
          ),
          isTrue,
        );
        expect(
          isGitHubUpdateSourceUrl('http://192.168.1.10:8899/update.json'),
          isFalse,
        );
        expect(
          isGitHubUpdateSourceUrl('http://100.64.1.10:8899'),
          isFalse,
        );
      });

      test('resolveApkCandidateUris derives GitHub Release +->. fallbacks for '
          'raw, proxied raw, and %2B filenames while preserving self-hosted URL',
          () {
        final manifest = UpdateManifest.fromJson(
          _buildManifestJson(
            versionName: '2.9.5',
            buildNumber: 20905,
            apkUrl: 'Kazumi-2.9.5+20905-arm64.apk',
            downloadPageUrl: './',
          ),
        );

        // GitHub raw 清单：主地址之后自动附带 Release 改名（+ → .）直链，下载页指向 Release tag
        final rawManifestUri = Uri.parse(
          'https://raw.githubusercontent.com/owner/kazumi-selfuse/main/update.json',
        );
        final rawCandidates =
            manifest.resolveApkCandidateUris(rawManifestUri);
        expect(
          rawCandidates.first.toString(),
          'https://raw.githubusercontent.com/owner/kazumi-selfuse/main/Kazumi-2.9.5+20905-arm64.apk',
        );
        expect(
          rawCandidates.map((u) => u.toString()),
          contains(
            'https://github.com/owner/kazumi-selfuse/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
          ),
        );
        expect(
          manifest.resolveDownloadPageUri(rawManifestUri).toString(),
          'https://github.com/owner/kazumi-selfuse/releases/tag/v2.9.5',
        );

        // 带代理前缀的 GitHub raw 清单：同样保留代理前缀并推导 Release 资产直链
        final proxiedRawUri = Uri.parse(
          'https://gh-proxy.org/https://raw.githubusercontent.com/owner/kazumi-selfuse/main/update.json',
        );
        final proxiedCandidates =
            manifest.resolveApkCandidateUris(proxiedRawUri);
        expect(
          proxiedCandidates.map((u) => u.toString()),
          contains(
            'https://gh-proxy.org/https://github.com/owner/kazumi-selfuse/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
          ),
        );

        // URL 编码 %2B 文件名也能正常改写为 .
        final encodedPlus = buildSanitizedPlusApkUri(
          Uri.parse(
            'https://github.com/owner/repo/releases/download/v2.9.5/Kazumi-2.9.5%2B20905-arm64.apk',
          ),
        );
        expect(
          encodedPlus?.toString(),
          'https://github.com/owner/repo/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
        );

        // 既有局域网自建源：首项保持原样，不改变下载页行为
        final lanManifestUri = Uri.parse('http://192.168.1.10:8899/update.json');
        final lanCandidates = manifest.resolveApkCandidateUris(lanManifestUri);
        expect(
          lanCandidates.first.toString(),
          'http://192.168.1.10:8899/Kazumi-2.9.5+20905-arm64.apk',
        );
        expect(
          lanCandidates[1].toString(),
          'http://192.168.1.10:8899/Kazumi-2.9.5.20905-arm64.apk',
        );
        expect(
          manifest.resolveDownloadPageUri(lanManifestUri).toString(),
          'http://192.168.1.10:8899/',
        );
      });

      test('AutoUpdater.checkForUpdatesDetailed populates '
          'fallbackApkDownloadUrls for GitHub raw manifest', () async {
        const sourceUrl =
            'https://raw.githubusercontent.com/owner/kazumi-selfuse/main/update.json';
        final manifest = UpdateManifest.fromJson(
          _buildManifestJson(
            versionName: '2.9.5',
            buildNumber: 20905,
            apkUrl: 'Kazumi-2.9.5+20905-arm64.apk',
            downloadPageUrl: './',
          ),
        );

        final updater = AutoUpdater.forTest(
          sourceUrlsLoader: () => const <String>[sourceUrl],
          currentVersionProvider: () => AppVersion.parse('2.9.4+20904'),
          prober: UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              return UpdateSourceProbeResult(
                sourceUrl: url,
                manifestUrl: sourceUrl,
                status: UpdateSourceProbeStatus.reachable,
                statusCode: 200,
                reason: '可连接',
                manifest: manifest,
              );
            },
          ),
        );

        final outcome = await updater.checkForUpdatesDetailed();
        expect(outcome.hasUpdate, isTrue);
        expect(
          outcome.updateInfo!.fallbackApkDownloadUrls,
          contains(
            'https://github.com/owner/kazumi-selfuse/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
          ),
        );
        expect(
          outcome.updateInfo!.downloadPageUrl,
          'https://github.com/owner/kazumi-selfuse/releases/tag/v2.9.5',
        );
      });

      test('downloadUpdateFile refreshes partial bytes before trying fallback '
          'candidate after 416->404 on primary', () async {
        await _runWithDirectHttp(() async {
          final payload = _generatePayloadBytes(16 * 1024);
          final expectedHash = sha256.convert(payload).toString();
          final recordedRequests = <(String, String?)>[];

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) {
            final range = request.headers.value(HttpHeaders.rangeHeader);
            recordedRequests.add((request.uri.path, range));
            if (request.uri.path == '/Kazumi-2.9.5+20905-arm64.apk') {
              request.response.statusCode = range != null
                  ? HttpStatus.requestedRangeNotSatisfiable
                  : HttpStatus.notFound;
            } else if (request.uri.path == '/Kazumi-2.9.5.20905-arm64.apk' &&
                range == null) {
              request.response
                ..statusCode = HttpStatus.ok
                ..headers.contentLength = payload.length
                ..add(payload);
            } else {
              request.response.statusCode = HttpStatus.badRequest;
            }
            unawaited(request.response.close());
          });

          try {
            final filePath = '${tempDir.path}/416-then-fallback.apk';
            await File('$filePath.part').writeAsBytes(Uint8List(4096));

            await downloadUpdateFile(
              url:
                  'http://127.0.0.1:${server.port}/Kazumi-2.9.5+20905-arm64.apk',
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: payload.length,
              cancelToken: CancelToken(),
            );

            expect(recordedRequests, const <(String, String?)>[
              ('/Kazumi-2.9.5+20905-arm64.apk', 'bytes=4096-'),
              ('/Kazumi-2.9.5+20905-arm64.apk', null),
              ('/Kazumi-2.9.5.20905-arm64.apk', null),
            ]);
            expect(await File(filePath).readAsBytes(), payload);
          } finally {
            await server.close(force: true);
          }
        });
      });

      test('404 error copy distinguishes LAN filename retry vs GitHub Release '
          'fallback', () {
        final lan404 = UpdateHttpStatusException(
          404,
          Uri.parse('http://192.168.1.10:8899/Kazumi-2.9.5+20905-arm64.apk'),
          attemptedUris: <Uri>[
            Uri.parse('http://192.168.1.10:8899/Kazumi-2.9.5+20905-arm64.apk'),
            Uri.parse('http://192.168.1.10:8899/Kazumi-2.9.5.20905-arm64.apk'),
          ],
        );
        final lanMsg = getUpdateDownloadErrorMessage(lan404);
        expect(lanMsg, contains('兼容文件名'));
        expect(lanMsg, isNot(contains('Release')));

        final gh404 = UpdateHttpStatusException(
          404,
          Uri.parse(
            'https://raw.githubusercontent.com/owner/repo/main/Kazumi-2.9.5+20905-arm64.apk',
          ),
          attemptedUris: <Uri>[
            Uri.parse(
              'https://raw.githubusercontent.com/owner/repo/main/Kazumi-2.9.5+20905-arm64.apk',
            ),
            Uri.parse(
              'https://github.com/owner/repo/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
            ),
          ],
        );
        expect(getUpdateDownloadErrorMessage(gh404), contains('Release'));
      });

      test('downloadUpdateFile retries + -> . filename on HTTP 404 (GitHub '
          'asset naming) and succeeds with SHA256 verification', () async {
        await _runWithDirectHttp(() async {
          final payload = _generatePayloadBytes(32 * 1024);
          final expectedHash = sha256.convert(payload).toString();
          final requestedPaths = <String>[];

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) {
            requestedPaths.add(request.uri.path);
            if (request.uri.path == '/Kazumi-2.9.5.20905-arm64.apk') {
              request.response
                ..statusCode = HttpStatus.ok
                ..headers.contentLength = payload.length
                ..add(payload);
            } else {
              request.response.statusCode = HttpStatus.notFound;
            }
            unawaited(request.response.close());
          });

          try {
            final filePath = '${tempDir.path}/github-renamed.apk';
            final savedPath = await downloadUpdateFile(
              url:
                  'http://127.0.0.1:${server.port}/Kazumi-2.9.5+20905-arm64.apk',
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: payload.length,
              cancelToken: CancelToken(),
            );

            expect(savedPath, filePath);
            expect(requestedPaths, const <String>[
              '/Kazumi-2.9.5+20905-arm64.apk',
              '/Kazumi-2.9.5.20905-arm64.apk',
            ]);
            expect(await File(filePath).readAsBytes(), payload);
          } finally {
            await server.close(force: true);
          }
        });
      });

      test('downloadUpdateFile hits self-hosted + filename on first request '
          'without triggering fallback requests', () async {
        await _runWithDirectHttp(() async {
          final payload = _generatePayloadBytes(16 * 1024);
          final expectedHash = sha256.convert(payload).toString();
          final requestedPaths = <String>[];

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) {
            requestedPaths.add(request.uri.path);
            if (request.uri.path == '/Kazumi-2.9.5+20905-arm64.apk') {
              request.response
                ..statusCode = HttpStatus.ok
                ..headers.contentLength = payload.length
                ..add(payload);
            } else {
              request.response.statusCode = HttpStatus.notFound;
            }
            unawaited(request.response.close());
          });

          try {
            final filePath = '${tempDir.path}/lan-direct.apk';
            await downloadUpdateFile(
              url:
                  'http://127.0.0.1:${server.port}/Kazumi-2.9.5+20905-arm64.apk',
              fallbackUrls: <String>[
                'http://127.0.0.1:${server.port}/releases/Kazumi-2.9.5.20905-arm64.apk',
              ],
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: payload.length,
              cancelToken: CancelToken(),
            );

            expect(requestedPaths, const <String>[
              '/Kazumi-2.9.5+20905-arm64.apk',
            ]);
          } finally {
            await server.close(force: true);
          }
        });
      });

      test('downloadUpdateFile falls back to fallbackUrls when primary returns '
          '404 (raw repo manifest -> release asset)', () async {
        await _runWithDirectHttp(() async {
          final payload = _generatePayloadBytes(24 * 1024);
          final expectedHash = sha256.convert(payload).toString();
          final requestedPaths = <String>[];

          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) {
            requestedPaths.add(request.uri.path);
            if (request.uri.path ==
                '/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk') {
              request.response
                ..statusCode = HttpStatus.ok
                ..headers.contentLength = payload.length
                ..add(payload);
            } else {
              request.response.statusCode = HttpStatus.notFound;
            }
            unawaited(request.response.close());
          });

          try {
            final filePath = '${tempDir.path}/raw-to-release.apk';
            await downloadUpdateFile(
              url:
                  'http://127.0.0.1:${server.port}/main/Kazumi-2.9.5+20905-arm64.apk',
              fallbackUrls: <String>[
                'http://127.0.0.1:${server.port}/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
              ],
              filePath: filePath,
              expectedHash: expectedHash,
              expectedFileSize: payload.length,
              cancelToken: CancelToken(),
            );

            expect(requestedPaths, const <String>[
              '/main/Kazumi-2.9.5+20905-arm64.apk',
              '/releases/download/v2.9.5/Kazumi-2.9.5.20905-arm64.apk',
            ]);
            expect(await File(filePath).readAsBytes(), payload);
          } finally {
            await server.close(force: true);
          }
        });
      });

      test('distinguishes all four error categories cleanly without leaking '
          'FileNotFoundException', () async {
        await _runWithDirectHttp(() async {
          // 1) 清单拿不到 (manifest HTTP 404)
          final missingManifestServer =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          missingManifestServer.listen((request) {
            request.response.statusCode = HttpStatus.notFound;
            unawaited(request.response.close());
          });

          // 2) 清单里 apkUrl 不对 (HTTP 200, invalid apkUrl field)
          final badApkUrlServer =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          badApkUrlServer.listen((request) {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(_buildManifestJson(apkUrl: 'file:///bad.apk')),
              );
            unawaited(request.response.close());
          });

          // 3) APK 404 (manifest valid, APK missing)
          final missingApkServer =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          missingApkServer.listen((request) {
            request.response.statusCode = HttpStatus.notFound;
            unawaited(request.response.close());
          });

          try {
            // 类 1：清单拿不到
            final updater1 = AutoUpdater.forTest(
              sourceUrlsLoader: () => <String>[
                'http://127.0.0.1:${missingManifestServer.port}',
              ],
              currentVersionProvider: () => AppVersion.parse('2.9.4+20904'),
            );
            final outcome1 = await updater1.checkForUpdatesDetailed();
            expect(outcome1.status, UpdateCheckStatus.error);
            expect(
              outcome1.errorCategory,
              UpdateErrorCategory.manifestUnreachable,
            );
            expect(outcome1.message, contains('无法获取更新清单'));
            expect(outcome1.message, contains('HTTP 404'));
            expect(outcome1.message, isNot(contains('FileNotFoundException')));

            // 类 2：清单里 apkUrl 不对
            final updater2 = AutoUpdater.forTest(
              sourceUrlsLoader: () => <String>[
                'http://127.0.0.1:${badApkUrlServer.port}',
              ],
              currentVersionProvider: () => AppVersion.parse('2.9.4+20904'),
            );
            final outcome2 = await updater2.checkForUpdatesDetailed();
            expect(outcome2.status, UpdateCheckStatus.error);
            expect(outcome2.errorCategory, UpdateErrorCategory.invalidApkUrl);
            expect(outcome2.message, contains('apkUrl'));

            // 下载器直接收到非法 apkUrl 时同样归入 invalidApkUrl
            Object? invalidUrlErr;
            try {
              await downloadUpdateFile(
                url: 'not-a-valid-url',
                filePath: '${tempDir.path}/bad-url.apk',
                expectedHash: _validSha256,
                cancelToken: CancelToken(),
              );
            } catch (e) {
              invalidUrlErr = e;
            }
            expect(invalidUrlErr, isA<UpdateInvalidApkUrlException>());
            expect(
              classifyUpdateDownloadError(invalidUrlErr!),
              UpdateErrorCategory.invalidApkUrl,
            );
            expect(
              getUpdateDownloadErrorMessage(invalidUrlErr),
              contains('apkUrl'),
            );

            // 类 3：APK 404（不崩溃、归类准确、不暴露 FileNotFoundException）
            Object? apk404Err;
            try {
              await downloadUpdateFile(
                url:
                    'http://127.0.0.1:${missingApkServer.port}/nonexistent.apk',
                filePath: '${tempDir.path}/missing.apk',
                expectedHash: _validSha256,
                cancelToken: CancelToken(),
              );
            } catch (e) {
              apk404Err = e;
            }
            expect(apk404Err, isA<UpdateHttpStatusException>());
            expect((apk404Err as UpdateHttpStatusException).statusCode, 404);
            expect(
              classifyUpdateDownloadError(apk404Err),
              UpdateErrorCategory.apkNotFound,
            );
            final apk404Msg = getUpdateDownloadErrorMessage(apk404Err);
            expect(apk404Msg, contains('HTTP 404'));
            expect(apk404Msg, contains('安装包不存在'));
            expect(apk404Msg, isNot(contains('FileNotFoundException')));

            // 类 4：SHA256 校验失败
            const integrityErr = UpdateIntegrityException('expected', 'actual');
            expect(
              classifyUpdateDownloadError(integrityErr),
              UpdateErrorCategory.integrityFailed,
            );
            expect(
              getUpdateDownloadErrorMessage(integrityErr),
              contains('SHA256 校验失败'),
            );
          } finally {
            await missingManifestServer.close(force: true);
            await badApkUrlServer.close(force: true);
            await missingApkServer.close(force: true);
          }
        });
      });

      test('autoCheckForUpdates silently skips without network calls when '
          'sources are empty', () async {
        var probed = 0;
        final updater = AutoUpdater.forTest(
          sourceUrlsLoader: () => const <String>[],
          autoUpdateEnabledProvider: () => true,
          wifiOnlyEnabledProvider: () => false,
          prober: UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              probed++;
              throw StateError('should not probe when unconfigured');
            },
          ),
        );

        await updater.autoCheckForUpdates();
        expect(probed, 0);
      });

      test('MyController.checkUpdate hits self-hosted AutoUpdater over real '
          'loopback HTTP and never contacts api.github.com', () async {
        await _runWithDirectHttp(() async {
          final contactedHosts = <String>[];
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((request) {
            contactedHosts.add(request.headers.host ?? '127.0.0.1');
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(
                  _buildManifestJson(versionName: '2.9.5', buildNumber: 20905),
                ),
              );
            unawaited(request.response.close());
          });

          try {
            final myController = MyController(
              HistoryRepository(),
              DownloadRepository(),
              DanmakuShieldRepository(),
            );
            final updater = AutoUpdater.forTest(
              sourceUrlsLoader: () => <String>[
                'http://127.0.0.1:${server.port}/update.json',
              ],
              currentVersionProvider: () => AppVersion.parse('2.9.5+20905'),
              httpClientFactory: (uri) {
                expect(
                  uri.host.toLowerCase(),
                  isNot('api.github.com'),
                  reason: '自建更新禁止触达上游 api.github.com',
                );
                return _DirectHttpOverrides().createHttpClient(null);
              },
            );

            final manualOk = await myController.checkUpdate(
              type: 'manual',
              updater: updater,
            );
            expect(manualOk, isTrue);
            expect(contactedHosts, isNotEmpty);
            expect(
              contactedHosts.any((h) => h.contains('api.github.com')),
              isFalse,
            );
            expect(updater.status.status, UpdateCheckStatus.upToDate);

            // 错误场景下 MyController.checkUpdate(type: 'manual') 返回 false
            final failingUpdater = AutoUpdater.forTest(
              sourceUrlsLoader: () =>
                  const <String>['http://192.168.1.10:8899'],
              prober: UpdateSourceProber(
                probeOverride: (url, {required timeout, cancelToken}) async =>
                    UpdateSourceProbeResult(
                  sourceUrl: url,
                  manifestUrl: '$url/update.json',
                  status: UpdateSourceProbeStatus.httpError,
                  statusCode: 404,
                  reason: '未找到更新清单 (HTTP 404)',
                ),
              ),
            );
            final failResult = await myController.checkUpdate(
              type: 'manual',
              updater: failingUpdater,
            );
            expect(failResult, isFalse);

            // 自动检查路径通过 MyController.checkUpdate(type: 'auto') 走自建 AutoUpdater
            final autoResult = await myController.checkUpdate(
              type: 'auto',
              updater: AutoUpdater.forTest(
                sourceUrlsLoader: () => const <String>[],
                autoUpdateEnabledProvider: () => true,
              ),
            );
            expect(autoResult, isTrue);
          } finally {
            await server.close(force: true);
          }
        });
      });

      testWidgets('AboutPage wired to MyController.checkUpdate only hits '
          'self-hosted AutoUpdater, never touches api.github.com, and '
          'navigates to 更新设置 instead of upstream releases', (tester) async {
        final contactedHosts = <String>[];
        var openUpdateSettingsCalled = 0;

        final myController = MyController(
          HistoryRepository(),
          DownloadRepository(),
          DanmakuShieldRepository(),
        );
        final updater = AutoUpdater.forTest(
          sourceUrlsLoader: () => const <String>[
            'http://192.168.1.10:8899/update.json',
          ],
          currentVersionProvider: () => AppVersion.parse('2.9.5+20905'),
          prober: UpdateSourceProber(
            probeOverride: (url, {required timeout, cancelToken}) async {
              final host = Uri.parse(url).host.toLowerCase();
              expect(host, isNot('api.github.com'));
              contactedHosts.add(host);
              return UpdateSourceProbeResult(
                sourceUrl: url,
                manifestUrl: url,
                status: UpdateSourceProbeStatus.reachable,
                statusCode: 200,
                latency: const Duration(milliseconds: 5),
                reason: '可连接',
                manifest: UpdateManifest.fromJson(
                  _buildManifestJson(versionName: '2.9.5', buildNumber: 20905),
                ),
              );
            },
          ),
        );

        bool? manualResult;
        await tester.pumpWidget(
          MaterialApp(
            home: AboutPage(
              onCheckUpdate: () async {
                manualResult = await myController.checkUpdate(
                  type: 'manual',
                  updater: updater,
                );
                return manualResult!;
              },
              onOpenUpdateSettings: () {
                openUpdateSettingsCalled++;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 上游 Releases「更新日志」按钮已移除，替换为自建「更新设置」入口
        expect(find.text('更新日志'), findsNothing);
        expect(find.text('更新设置'), findsOneWidget);
        expect(find.text('检查更新'), findsOneWidget);

        await tester.tap(find.text('检查更新'));
        await tester.pumpAndSettle();

        expect(manualResult, isTrue);
        expect(contactedHosts, const <String>['192.168.1.10']);
        expect(updater.status.status, UpdateCheckStatus.upToDate);

        await tester.tap(find.text('更新设置'));
        await tester.pumpAndSettle();
        expect(openUpdateSettingsCalled, 1);
      });
    });
  });
}

class _TestUpdatePaths extends PathProviderPlatform {
  _TestUpdatePaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}
