import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/jellyfin/jellyfin_models.dart';
import 'package:kazumi/modules/player/playback_memory_models.dart';
import 'package:kazumi/pages/player/controller/player_audio_preference.dart';
import 'package:kazumi/pages/player/controller/player_decode_mode.dart';
import 'package:kazumi/pages/player/controller/player_subtitle_style.dart';
import 'package:kazumi/repositories/playback_memory_repository.dart';
import 'package:kazumi/services/jellyfin/jellyfin_service.dart';
import 'package:media_kit/media_kit.dart';

void main() {
  group('PlayerSubtitleStyle defaults & positioning', () {
    test('defaults match readable portrait/landscape targets', () {
      final style = PlayerSubtitleStyle.defaults();
      expect(style.useLibass, isTrue);
      expect(style.fontScale, 1.0);
      expect(style.bottomMarginPortrait, 32.0);
      expect(style.bottomMarginLandscape, 48.0);
      expect(style.outlineWidth, 2.0);
      expect(style.shadowEnabled, isTrue);
      expect(style.backgroundOpacity, 0.35);
    });

    test('Flutter SubtitleViewConfiguration uses 22sp portrait & height-proportional landscape', () {
      final style = PlayerSubtitleStyle.defaults();

      const portraitViewport = SubtitleViewportMetrics(
        isLandscape: false,
        viewportWidth: 400,
        viewportHeight: 800,
        safeBottomInset: 0,
        controlsVisible: false,
        fillsWindow: true,
        compactControls: true,
      );
      final portraitConfig = style.toSubtitleViewConfiguration(
        effectiveLibass: false,
        viewport: portraitViewport,
      );
      expect(portraitConfig.visible, isTrue);
      expect(portraitConfig.textScaler, TextScaler.noScaling);
      expect(portraitConfig.style.fontSize, closeTo(22.0, 0.01));
      expect(portraitConfig.padding.bottom, closeTo(32.0, 0.01));
      expect(portraitConfig.style.shadows, isNotEmpty);
      expect(portraitConfig.style.backgroundColor, isNot(Colors.transparent));

      const landscapeViewport = SubtitleViewportMetrics(
        isLandscape: true,
        viewportWidth: 915,
        viewportHeight: 412,
        safeBottomInset: 16,
        controlsVisible: false,
        fillsWindow: true,
        compactControls: false,
      );
      final landscapeConfig = style.toSubtitleViewConfiguration(
        effectiveLibass: false,
        viewport: landscapeViewport,
      );
      expect(landscapeConfig.style.fontSize, closeTo(412 * 0.06, 0.01));
      expect(landscapeConfig.padding.bottom, closeTo(48.0 + 16.0, 0.01));

      // When controls are visible, padding clears the transport bar without
      // pushing subtitles into the middle.
      final landscapeWithControls = style.toSubtitleViewConfiguration(
        effectiveLibass: false,
        viewport: const SubtitleViewportMetrics(
          isLandscape: true,
          viewportWidth: 915,
          viewportHeight: 412,
          safeBottomInset: 16,
          controlsVisible: true,
          fillsWindow: true,
          compactControls: false,
        ),
      );
      expect(landscapeWithControls.padding.bottom, greaterThanOrEqualTo(88.0 + 16.0));
      expect(landscapeWithControls.padding.bottom, lessThanOrEqualTo(412 * 0.35));
    });

    test('libass mode hides Flutter overlay and emits MarginV + sub-pos=100', () {
      final style = PlayerSubtitleStyle.defaults();
      const landscapeViewport = SubtitleViewportMetrics(
        isLandscape: true,
        viewportWidth: 915,
        viewportHeight: 412,
        safeBottomInset: 16,
      );
      final overlay = style.toSubtitleViewConfiguration(
        effectiveLibass: true,
        viewport: landscapeViewport,
      );
      expect(overlay.visible, isFalse);

      final mpvProps = style.toMpvProperties(
        viewport: landscapeViewport,
        delaySeconds: 0.5,
      );
      expect(mpvProps['sub-pos'], '100');
      expect(mpvProps['sub-ass-force-style'], 'MarginV=64');
      expect(mpvProps['sub-ass-style-overrides'], 'MarginV=64');
      expect(mpvProps['sub-delay'], '0.50');
      expect(mpvProps['sub-border-size'], '2.0');
      expect(mpvProps['sub-shadow-offset'], '1.5');
      expect(mpvProps['sub-border-style'], 'background-box');
      expect(int.parse(mpvProps['sub-margin-y']!), greaterThan(0));
    });
  });

  group('PlaybackMemoryRepository priority & persistence', () {
    late Directory tempDir;
    late Box<String> box;
    var nowMs = 1000;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('kazumi_playback_mem_');
      Hive.init(tempDir.path);
      box = await Hive.openBox<String>('testPlaybackMemory');
      nowMs = 1000;
    });

    tearDown(() async {
      await box.close();
      await Hive.deleteBoxFromDisk('testPlaybackMemory');
      await Hive.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resolves single video > series > global default and strips api_key', () async {
      final repo = PlaybackMemoryRepository(
        box: box,
        isPrivateMode: () => false,
        nowMillis: () => nowMs += 100,
      );

      final ep1 = PlaybackMemoryContext.forJellyfin(
        itemId: 'item-ep1',
        seriesId: 'series-frieren',
        seriesTitle: 'Frieren',
      );
      final ep2 = PlaybackMemoryContext.forJellyfin(
        itemId: 'item-ep2',
        seriesId: 'series-frieren',
        seriesTitle: 'Frieren',
      );

      // Save Ep1 subtitle (including sensitive api_key), delay, fontScale, audio.
      await repo.saveSubtitleSelection(
        ep1,
        selection: const SubtitleMemoryRecord(
          disabled: false,
          externalPath:
              'http://192.168.1.2:8096/Videos/item-ep1/src/Subtitles/3/0/Stream.ass?api_key=SECRET_TOKEN',
          externalTitle: '简体中文 (ASS)',
          externalStreamIndex: 3,
          trackLanguage: 'chi',
          trackCodec: 'ass',
        ),
      );
      await repo.saveSubtitleDelay(ep1, delaySeconds: 0.7);
      await repo.saveSubtitleFontScale(ep1, fontScale: 1.3);
      await repo.saveAudioSelection(
        ep1,
        selection: const AudioMemoryRecord(
          trackId: '2',
          trackLanguage: 'jpn',
          trackTitle: 'Japanese 5.1',
          trackCodec: 'flac',
          jellyfinStreamIndex: 2,
        ),
      );

      // Ep1 restores everything, and api_key was stripped while pointing to the same resource.
      final resolvedEp1 = repo.resolve(ep1);
      const expectedSanitizedUrl =
          'http://192.168.1.2:8096/Videos/item-ep1/src/Subtitles/3/0/Stream.ass';
      expect(resolvedEp1.videoSubtitle?.externalPath, expectedSanitizedUrl);
      expect(resolvedEp1.videoSubtitle?.externalPath, isNot(contains('SECRET_TOKEN')));
      expect(box.get(ep1.videoKey), isNot(contains('SECRET_TOKEN')));
      final originalUri = Uri.parse(
        'http://192.168.1.2:8096/Videos/item-ep1/src/Subtitles/3/0/Stream.ass?api_key=SECRET_TOKEN',
      );
      final sanitizedUri = Uri.parse(resolvedEp1.videoSubtitle!.externalPath!);
      expect(sanitizedUri.scheme, originalUri.scheme);
      expect(sanitizedUri.host, originalUri.host);
      expect(sanitizedUri.port, originalUri.port);
      expect(sanitizedUri.path, originalUri.path);
      expect(sanitizedUri.hasQuery, isFalse);
      expect(resolvedEp1.videoSubtitle?.externalStreamIndex, 3);
      expect(resolvedEp1.effectiveDelaySeconds, 0.7);
      expect(resolvedEp1.effectiveFontScale, 1.3);
      expect(resolvedEp1.videoAudio?.trackLanguage, 'jpn');

      // Ep2 inherits series audio, subtitle language/title, and fontScale,
      // but NOT Ep1's literal externalPath or Ep1's file-specific delay.
      final resolvedEp2 = repo.resolve(ep2);
      expect(resolvedEp2.videoRecord, isNull);
      expect(resolvedEp2.seriesSubtitle?.externalPath, isNull);
      expect(resolvedEp2.seriesSubtitle?.externalTitle, '简体中文 (ASS)');
      expect(resolvedEp2.seriesSubtitle?.trackLanguage, 'chi');
      expect(resolvedEp2.effectiveFontScale, 1.3);
      expect(resolvedEp2.effectiveDelaySeconds, 0.0);
      expect(resolvedEp2.seriesAudio?.trackLanguage, 'jpn');

      // Override Ep2 audio & fontScale -> Ep2 beats series, Ep1 still keeps its own video memory.
      await repo.saveAudioSelection(
        ep2,
        selection: const AudioMemoryRecord(
          trackId: '1',
          trackLanguage: 'chi',
          trackTitle: '国语配音',
        ),
      );
      await repo.saveSubtitleFontScale(ep2, fontScale: 0.9);

      final recheckedEp1 = repo.resolve(ep1);
      expect(recheckedEp1.videoAudio?.trackLanguage, 'jpn');
      expect(recheckedEp1.effectiveFontScale, 1.3);

      final recheckedEp2 = repo.resolve(ep2);
      expect(recheckedEp2.videoAudio?.trackLanguage, 'chi');
      expect(recheckedEp2.effectiveFontScale, 0.9);
    });

    test(
      'strips sensitive subtitle query params on write & legacy read while preserving path and other query params',
      () async {
        final repo = PlaybackMemoryRepository(
          box: box,
          isPrivateMode: () => false,
          nowMillis: () => nowMs += 100,
        );

        final ctx = PlaybackMemoryContext.forJellyfin(
          itemId: 'item-ep-sensitive',
          seriesId: 'series-demo',
          seriesTitle: 'Demo',
        );

        const rawWithMixedQuery =
            'https://jf.example.com:8443/Videos/item-ep-sensitive/src1/Subtitles/4/0/Stream.ass'
            '?static=true'
            '&api_key=SECRET_1'
            '&ApiKey=SECRET_2'
            '&X-Emby-Token=SECRET_3'
            '&access_token=SECRET_4'
            '&token=SECRET_5'
            '&mediaSourceId=src1';

        await repo.saveSubtitleSelection(
          ctx,
          selection: const SubtitleMemoryRecord(
            disabled: false,
            externalPath: rawWithMixedQuery,
            externalTitle: '繁中 (ASS)',
            externalStreamIndex: 4,
            trackLanguage: 'chi',
            trackCodec: 'ass',
          ),
        );

        final rawStored = box.get(ctx.videoKey);
        expect(rawStored, isNotNull);
        for (final secret in const [
          'SECRET_1',
          'SECRET_2',
          'SECRET_3',
          'SECRET_4',
          'SECRET_5',
        ]) {
          expect(rawStored, isNot(contains(secret)));
        }

        final resolved = repo.resolve(ctx);
        final sanitizedUrl = resolved.videoSubtitle?.externalPath;
        expect(sanitizedUrl, isNotNull);
        final originalUri = Uri.parse(rawWithMixedQuery);
        final sanitizedUri = Uri.parse(sanitizedUrl!);
        expect(sanitizedUri.scheme, originalUri.scheme);
        expect(sanitizedUri.host, originalUri.host);
        expect(sanitizedUri.port, originalUri.port);
        expect(sanitizedUri.path, originalUri.path);
        expect(
          sanitizedUri.queryParameters,
          const <String, String>{
            'static': 'true',
            'mediaSourceId': 'src1',
          },
        );

        // Matching against freshly signed Jellyfin subtitle URLs uses the
        // sanitized resource identity and returns the newly signed URL without
        // attempting to reconstruct any persisted token.
        const freshSignedUrl =
            'https://jf.example.com:8443/Videos/item-ep-sensitive/src1/Subtitles/4/0/Stream.ass'
            '?static=true&mediaSourceId=src1&api_key=FRESH_SESSION_TOKEN';
        final matchedFresh = SubtitleTrackSelector.matchExternalSubtitlePath(
          const [
            'https://jf.example.com:8443/Videos/item-ep-sensitive/src1/Subtitles/5/0/Stream.srt?api_key=FRESH_SESSION_TOKEN',
            freshSignedUrl,
          ],
          resolved.videoSubtitle!.copyWith(clearExternalStreamIndex: true),
          allowExactPath: true,
        );
        expect(matchedFresh, freshSignedUrl);

        // Legacy data already persisted in Hive with tokens must be stripped
        // in memory on read before use.
        final legacyCtx = PlaybackMemoryContext.forJellyfin(
          itemId: 'item-legacy',
          seriesId: 'series-demo',
        );
        await box.put(
          legacyCtx.videoKey,
          '{"version":1,"updatedAtMs":1234,"subtitle":{"disabled":false,'
          '"externalPath":"http://192.168.1.2:8096/Videos/item-legacy/src/Subtitles/2/0/Stream.srt'
          '?static=true&api_key=LEGACY_SECRET&access_token=LEGACY_ACCESS&X-Emby-Token=LEGACY_EMBY"}}',
        );
        final legacyResolved = repo.resolve(legacyCtx);
        final legacyPath = legacyResolved.videoSubtitle?.externalPath;
        expect(legacyPath, isNotNull);
        expect(legacyPath, isNot(contains('LEGACY_SECRET')));
        expect(legacyPath, isNot(contains('LEGACY_ACCESS')));
        expect(legacyPath, isNot(contains('LEGACY_EMBY')));
        final legacyUri = Uri.parse(legacyPath!);
        expect(
          legacyUri.path,
          '/Videos/item-legacy/src/Subtitles/2/0/Stream.srt',
        );
        expect(legacyUri.queryParameters, const <String, String>{
          'static': 'true',
        });

        // Non-HTTP local file paths remain untouched.
        expect(
          SubtitleMemoryRecord.sanitizeExternalSubtitleRef(
            '/storage/emulated/0/Videos/ep01.ass',
          ),
          '/storage/emulated/0/Videos/ep01.ass',
        );
      },
    );

    test('respects private mode and prunes LRU entries', () async {
      var privateMode = true;
      final repo = PlaybackMemoryRepository(
        box: box,
        isPrivateMode: () => privateMode,
        nowMillis: () => nowMs += 10,
        maxVideoEntries: 2,
        maxSeriesEntries: 1,
      );

      final ctx1 = PlaybackMemoryContext.forLocalFile(
        uri: '/videos/show/ep01.mkv',
        filePath: '/videos/show/ep01.mkv',
      );
      await repo.saveSubtitleDelay(ctx1, delaySeconds: 1.0);
      expect(repo.resolve(ctx1).videoRecord, isNull);

      privateMode = false;
      final ctx2 = PlaybackMemoryContext.forLocalFile(
        uri: '/videos/show/ep02.mkv',
        filePath: '/videos/show/ep02.mkv',
      );
      final ctx3 = PlaybackMemoryContext.forLocalFile(
        uri: '/videos/show/ep03.mkv',
        filePath: '/videos/show/ep03.mkv',
      );
      await repo.saveSubtitleDelay(ctx1, delaySeconds: 0.5);
      await repo.saveSubtitleDelay(ctx2, delaySeconds: 0.6);
      await repo.saveSubtitleDelay(ctx3, delaySeconds: 0.7);

      expect(repo.getByKey(ctx1.videoKey), isNull);
      expect(repo.getByKey(ctx2.videoKey)?.subtitle?.delaySeconds, 0.6);
      expect(repo.getByKey(ctx3.videoKey)?.subtitle?.delaySeconds, 0.7);
    });
  });

  group('AudioTrackSelector & SubtitleTrackSelector', () {
    test('parses, encodes, and prioritizes audio languages across local & Jellyfin hints', () {
      final prefs = [
        const AudioLanguagePreference(group: AudioLanguageGroup.ja, enabled: true),
        const AudioLanguagePreference(group: AudioLanguageGroup.zh, enabled: true),
        const AudioLanguagePreference(group: AudioLanguageGroup.en, enabled: false),
        const AudioLanguagePreference(group: AudioLanguageGroup.orig, enabled: true),
        const AudioLanguagePreference(group: AudioLanguageGroup.other, enabled: true),
      ];
      final roundTrip =
          parseAudioLanguagePreferences(encodeAudioLanguagePreferences(prefs));
      expect(roundTrip, prefs);

      // Jellyfin direct play where MPV track has no language, supplemented by hints.
      final tracks = [
        AudioTrack.auto(),
        const AudioTrack('1', null, 'und', codec: 'aac'),
        const AudioTrack('2', null, 'und', codec: 'flac'),
        const AudioTrack('3', 'Director Commentary', 'jpn', codec: 'aac'),
        AudioTrack.no(),
      ];
      const hints = [
        PlayerAudioTrackHint(
          orderIndex: 0,
          streamIndex: 1,
          language: 'eng',
          title: 'English 5.1',
          isDefault: true,
        ),
        PlayerAudioTrackHint(
          orderIndex: 1,
          streamIndex: 2,
          language: 'jpn',
          title: 'Japanese FLAC',
          codec: 'flac',
        ),
      ];

      final candidates = AudioTrackSelector.buildCandidates(
        tracks,
        hints: hints,
      );

      // Language preference picks non-commentary Japanese track 2.
      final byPref = AudioTrackSelector.select(
        candidates: candidates,
        mode: AudioSelectionMode.languagePriority,
        preferences: prefs,
      );
      expect(byPref?.track.id, '2');
      expect(byPref?.source, AudioSelectionSource.languagePreference);

      // Series memory overrides language preference.
      final bySeries = AudioTrackSelector.select(
        candidates: candidates,
        mode: AudioSelectionMode.languagePriority,
        preferences: prefs,
        memory: const ResolvedPlaybackMemory(
          seriesRecord: PlaybackMemoryRecord(
            updatedAtMs: 1,
            audio: AudioMemoryRecord(trackLanguage: 'eng', trackTitle: 'English'),
          ),
        ),
      );
      expect(bySeries?.track.id, '1');
      expect(bySeries?.source, AudioSelectionSource.seriesMemory);

      // Video memory beats series memory.
      final byVideo = AudioTrackSelector.select(
        candidates: candidates,
        mode: AudioSelectionMode.languagePriority,
        preferences: prefs,
        memory: const ResolvedPlaybackMemory(
          videoRecord: PlaybackMemoryRecord(
            updatedAtMs: 2,
            audio: AudioMemoryRecord(jellyfinStreamIndex: 2),
          ),
          seriesRecord: PlaybackMemoryRecord(
            updatedAtMs: 1,
            audio: AudioMemoryRecord(trackLanguage: 'eng'),
          ),
        ),
      );
      expect(byVideo?.track.id, '2');
      expect(byVideo?.source, AudioSelectionSource.videoMemory);
    });

    test('returns null cleanly when no audio preference matches', () {
      final tracks = [
        AudioTrack.auto(),
        const AudioTrack('1', 'French', 'fra'),
        AudioTrack.no(),
      ];
      final candidates = AudioTrackSelector.buildCandidates(tracks);
      final decision = AudioTrackSelector.select(
        candidates: candidates,
        mode: AudioSelectionMode.languagePriority,
        preferences: const [
          AudioLanguagePreference(group: AudioLanguageGroup.zh, enabled: true),
          AudioLanguagePreference(group: AudioLanguageGroup.ja, enabled: true),
          AudioLanguagePreference(group: AudioLanguageGroup.en, enabled: false),
          AudioLanguagePreference(group: AudioLanguageGroup.orig, enabled: false),
          AudioLanguagePreference(group: AudioLanguageGroup.other, enabled: false),
        ],
      );
      expect(decision, isNull);
    });

    test('default mode is originalFirst and legacy preferredAudioLanguages does not downgrade mode', () {
      expect(parseAudioSelectionMode(''), AudioSelectionMode.originalFirst);
      expect(parseAudioSelectionMode(null), AudioSelectionMode.originalFirst);
      expect(
        parseAudioSelectionMode('unknown'),
        AudioSelectionMode.originalFirst,
      );
      expect(
        parseAudioSelectionMode('languagePriority'),
        AudioSelectionMode.languagePriority,
      );
      expect(
        parseAudioSelectionMode('originalFirst'),
        AudioSelectionMode.originalFirst,
      );
      // Even when a legacy preferredAudioLanguages string exists, mode stays
      // originalFirst unless explicitly set to languagePriority.
      final legacyPrefs = parseAudioLanguagePreferences(
        '[{"id":"zh","enabled":true},{"id":"ja","enabled":true}]',
      );
      expect(legacyPrefs.first.group, AudioLanguageGroup.zh);
      expect(
        summarizeAudioSelectionStrategy(
          mode: parseAudioSelectionMode(''),
          preferences: legacyPrefs,
        ),
        '原声优先（自动跳过配音轨）',
      );
    });

    test('Verification 1: MKV with English default + 5 Russian dubs + 1 Chinese dub selects English', () {
      const mpvTrackListJson = '''
      [
        {"id": 1, "type": "audio", "title": "English 5.1", "lang": "eng", "default": true},
        {"id": 2, "type": "audio", "title": "俄语配音 1 (LostFilm Dub)", "lang": "rus", "default": false},
        {"id": 3, "type": "audio", "title": "俄语配音 2 (HDRezka Dub)", "lang": "rus", "default": false},
        {"id": 4, "type": "audio", "title": "俄语配音 3 (AniDUB)", "lang": "rus", "default": false},
        {"id": 5, "type": "audio", "title": "俄语配音 4 (MVO)", "lang": "rus", "default": false},
        {"id": 6, "type": "audio", "title": "俄语配音 5 (Дубляж)", "lang": "rus", "default": false},
        {"id": 7, "type": "audio", "title": "中文配音", "lang": "chi", "default": false}
      ]
      ''';
      final dispositions = AudioTrackSelector.parseMpvTrackListDispositions(
        mpvTrackListJson,
      );
      expect(dispositions['1']?.isDefault, isTrue);
      expect(dispositions['7']?.isDefault, isFalse);

      final tracks = [
        AudioTrack.auto(),
        const AudioTrack('1', 'English 5.1', 'eng', codec: 'ac3'),
        const AudioTrack('2', '俄语配音 1 (LostFilm Dub)', 'rus', codec: 'ac3'),
        const AudioTrack('3', '俄语配音 2 (HDRezka Dub)', 'rus', codec: 'ac3'),
        const AudioTrack('4', '俄语配音 3 (AniDUB)', 'rus', codec: 'ac3'),
        const AudioTrack('5', '俄语配音 4 (MVO)', 'rus', codec: 'ac3'),
        const AudioTrack('6', '俄语配音 5 (Дубляж)', 'rus', codec: 'ac3'),
        const AudioTrack('7', '中文配音', 'chi', codec: 'aac'),
        AudioTrack.no(),
      ];
      final candidates = AudioTrackSelector.buildCandidates(
        tracks,
        mpvDispositions: dispositions,
      );

      final decision = AudioTrackSelector.select(candidates: candidates);
      expect(decision?.track.id, '1');
      expect(decision?.source, AudioSelectionSource.originalFirst);
    });

    test('Verification 2: Jellyfin series with OriginalLanguage=zh and only Chinese track selects Chinese', () {
      final item = JellyfinMediaItem.fromJson(<String, dynamic>{
        'Id': 'jf-ep-zh-1',
        'Name': '第 1 集',
        'Type': 'Episode',
        'SeriesId': 'jf-series-zh',
        'OriginalLanguage': 'zh',
        'MediaStreams': <Map<String, dynamic>>[
          <String, dynamic>{
            'Index': 1,
            'Type': 'Audio',
            'Language': 'chi',
            'DisplayTitle': '中文 · AAC · Stereo',
            'Title': '普通话',
            'Codec': 'aac',
            'IsDefault': false,
          },
        ],
      });
      expect(item.originalLanguage, 'zh');

      final tracks = [
        AudioTrack.auto(),
        const AudioTrack('1', null, 'und', codec: 'aac'),
        AudioTrack.no(),
      ];
      final hints = [
        PlayerAudioTrackHint(
          orderIndex: 0,
          streamIndex: item.mediaStreams.first.index,
          language: item.mediaStreams.first.language,
          title: item.mediaStreams.first.displayTitle,
          rawTitle: item.mediaStreams.first.rawTitle,
          codec: item.mediaStreams.first.codec,
          isDefault: item.mediaStreams.first.isDefault,
        ),
      ];
      final candidates = AudioTrackSelector.buildCandidates(
        tracks,
        hints: hints,
      );

      final decision = AudioTrackSelector.select(
        candidates: candidates,
        originalLanguage: item.originalLanguage,
      );
      expect(decision?.track.id, '1');
      expect(decision?.source, AudioSelectionSource.originalFirst);
    });

    test('Verification 3: Spanish + Russian dub with no default marker selects Spanish (first non-dub)', () {
      final tracks = [
        AudioTrack.auto(),
        const AudioTrack('1', '俄语配音', 'rus', codec: 'ac3'),
        const AudioTrack('2', 'Español', 'spa', codec: 'ac3'),
        AudioTrack.no(),
      ];
      final candidates = AudioTrackSelector.buildCandidates(tracks);

      final decision = AudioTrackSelector.select(candidates: candidates);
      expect(decision?.track.id, '2');
      expect(decision?.source, AudioSelectionSource.originalFirst);

      // Also verify when Spanish comes first and Russian dub second.
      final tracksEsFirst = [
        AudioTrack.auto(),
        const AudioTrack('1', 'Español', 'spa', codec: 'ac3'),
        const AudioTrack('2', 'Russian Dub', 'rus', codec: 'ac3'),
        AudioTrack.no(),
      ];
      final decisionEsFirst = AudioTrackSelector.select(
        candidates: AudioTrackSelector.buildCandidates(tracksEsFirst),
      );
      expect(decisionEsFirst?.track.id, '1');
      expect(decisionEsFirst?.source, AudioSelectionSource.originalFirst);
    });

    test('originalFirst excludes dub tracks in every step even when marked default, and prefers OriginalLanguage over mismatched IsDefault', () {
      // 1) Dub track flagged default=true must still be excluded in favor of non-dub track.
      final dubDefaultTracks = [
        AudioTrack.auto(),
        const AudioTrack('1', '中文配音', 'chi', codec: 'aac'),
        const AudioTrack('2', '日本語', 'jpn', codec: 'flac'),
        AudioTrack.no(),
      ];
      final dubDefaultCandidates = AudioTrackSelector.buildCandidates(
        dubDefaultTracks,
        mpvDefaultTrackIds: const {'1'},
      );
      final pickedNonDub = AudioTrackSelector.select(
        candidates: dubDefaultCandidates,
      );
      expect(pickedNonDub?.track.id, '2');
      expect(pickedNonDub?.source, AudioSelectionSource.originalFirst);

      // 2) Jellyfin anime (OriginalLanguage=ja) with Chinese track flagged IsDefault=true
      // (without dub label) must pick Japanese track via Step 2.
      final jfMismatchTracks = [
        AudioTrack.auto(),
        const AudioTrack('1', '国语', 'chi', codec: 'aac'),
        const AudioTrack('2', '日本語', 'jpn', codec: 'flac'),
        AudioTrack.no(),
      ];
      final jfMismatchCandidates = AudioTrackSelector.buildCandidates(
        jfMismatchTracks,
        hints: const [
          PlayerAudioTrackHint(
            orderIndex: 0,
            streamIndex: 1,
            language: 'chi',
            title: '国语',
            isDefault: true,
          ),
          PlayerAudioTrackHint(
            orderIndex: 1,
            streamIndex: 2,
            language: 'jpn',
            title: '日本語',
            isDefault: false,
          ),
        ],
      );
      final pickedOrigLang = AudioTrackSelector.select(
        candidates: jfMismatchCandidates,
        originalLanguage: 'ja',
      );
      expect(pickedOrigLang?.track.id, '2');
      expect(pickedOrigLang?.source, AudioSelectionSource.originalFirst);

      // 3) When every track is a dub whose language conflicts with OriginalLanguage,
      // none may be auto-selected (returns null).
      final allDubTracks = [
        AudioTrack.auto(),
        const AudioTrack('1', 'English Dub', 'eng', codec: 'aac'),
        const AudioTrack('2', '中文配音', 'chi', codec: 'aac'),
        AudioTrack.no(),
      ];
      final allDubCandidates = AudioTrackSelector.buildCandidates(
        allDubTracks,
        mpvDefaultTrackIds: const {'1'},
      );
      final blocked = AudioTrackSelector.select(
        candidates: allDubCandidates,
        originalLanguage: 'ja',
      );
      expect(blocked, isNull);
    });

    test('Verification 4 & 5: manual selection of track 3 persists per-video and inherits to Ep 2 of same series, unless rememberManualSelection is off', () async {
      final tempDir = await Directory.systemTemp.createTemp('kazumi_audio_mem_');
      Box<String>? memBox;
      var now = 2000;
      try {
        Hive.init(tempDir.path);
        memBox = await Hive.openBox<String>('testAudioSelectionMemory');
        final repo = PlaybackMemoryRepository(
          box: memBox,
          isPrivateMode: () => false,
          nowMillis: () => now += 100,
        );

        final ep1Ctx = PlaybackMemoryContext.forJellyfin(
          itemId: 'jf-ep-1',
          seriesId: 'jf-series-100',
          seriesTitle: 'Demo Series',
        );
        final ep2Ctx = PlaybackMemoryContext.forJellyfin(
          itemId: 'jf-ep-2',
          seriesId: 'jf-series-100',
          seriesTitle: 'Demo Series',
        );

        final ep1Tracks = [
          AudioTrack.auto(),
          const AudioTrack('1', 'English 5.1', 'eng', codec: 'ac3'),
          const AudioTrack('2', '俄语配音 1', 'rus', codec: 'ac3'),
          const AudioTrack('3', '中文配音', 'chi', codec: 'aac'),
          AudioTrack.no(),
        ];
        final ep1Candidates = AudioTrackSelector.buildCandidates(
          ep1Tracks,
          mpvDefaultTrackIds: const {'1'},
        );

        // Before manual selection: originalFirst selects track 1 (English).
        final initial = AudioTrackSelector.select(
          candidates: ep1Candidates,
          memory: repo.resolve(ep1Ctx),
        );
        expect(initial?.track.id, '1');
        expect(initial?.source, AudioSelectionSource.originalFirst);

        // User manually selects track 3 -> saved to video & series memory.
        await repo.saveAudioSelection(
          ep1Ctx,
          selection: const AudioMemoryRecord(
            trackId: '3',
            trackLanguage: 'chi',
            trackTitle: '中文配音',
            trackCodec: 'aac',
          ),
        );

        // Verification 4: reopening Ep 1 restores track 3 via videoMemory.
        final reopenedEp1 = AudioTrackSelector.select(
          candidates: ep1Candidates,
          memory: repo.resolve(ep1Ctx),
        );
        expect(reopenedEp1?.track.id, '3');
        expect(reopenedEp1?.source, AudioSelectionSource.videoMemory);

        // Verification 5: Ep 2 has no per-video memory -> inherits Ep 1's choice via seriesMemory.
        final ep2Tracks = [
          AudioTrack.auto(),
          const AudioTrack('1', 'English 5.1', 'eng', codec: 'ac3'),
          const AudioTrack('2', '俄语配音 1', 'rus', codec: 'ac3'),
          const AudioTrack('3', '中文配音', 'chi', codec: 'aac'),
          AudioTrack.no(),
        ];
        final ep2Candidates = AudioTrackSelector.buildCandidates(
          ep2Tracks,
          mpvDefaultTrackIds: const {'1'},
        );
        final resolvedEp2 = repo.resolve(ep2Ctx);
        expect(resolvedEp2.videoRecord, isNull);
        expect(resolvedEp2.seriesAudio, isNotNull);

        final openedEp2 = AudioTrackSelector.select(
          candidates: ep2Candidates,
          memory: resolvedEp2,
        );
        expect(openedEp2?.track.id, '3');
        expect(openedEp2?.source, AudioSelectionSource.seriesMemory);

        // Turning off "记住手动选择" ignores memory and falls back to originalFirst.
        final memoryDisabled = AudioTrackSelector.select(
          candidates: ep1Candidates,
          memory: repo.resolve(ep1Ctx),
          rememberManualSelection: false,
        );
        expect(memoryDisabled?.track.id, '1');
        expect(memoryDisabled?.source, AudioSelectionSource.originalFirst);
      } finally {
        if (memBox != null && memBox.isOpen) {
          await memBox.close();
        }
        await Hive.deleteBoxFromDisk('testAudioSelectionMemory');
        await Hive.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('matches embedded and external subtitle memory across episodes', () {
      final tracks = [
        SubtitleTrack.auto(),
        const SubtitleTrack('1', 'English', 'eng', codec: 'srt'),
        const SubtitleTrack('2', '简体中文', 'chi', codec: 'ass'),
        SubtitleTrack.no(),
      ];

      final matched = SubtitleTrackSelector.matchTrack(
        tracks,
        const SubtitleMemoryRecord(
          trackLanguage: 'chi',
          trackTitle: '简体中文',
          trackCodec: 'ass',
        ),
        allowExactTrackId: false,
      );
      expect(matched?.id, '2');

      final disabled = SubtitleTrackSelector.matchTrack(
        tracks,
        const SubtitleMemoryRecord(disabled: true),
        allowExactTrackId: true,
      );
      expect(disabled?.id, 'no');
    });
  });

  group('PlayerDecodeMode & Jellyfin transcode PlaybackInfo', () {
    test('resolves hwdec values and formats actual decoder labels', () {
      expect(
        PlayerDecodeMode.resolveMpvHwdec(
          PlayerDecodeMode.auto,
          isAndroid: true,
        ),
        'auto-safe',
      );
      expect(
        PlayerDecodeMode.resolveMpvHwdec(
          PlayerDecodeMode.hardware,
          isAndroid: true,
          isWindows: false,
          isMacOS: false,
          isIOS: false,
          isLinux: false,
        ),
        'mediacodec,mediacodec-copy',
      );
      expect(
        PlayerDecodeMode.resolveMpvHwdec(PlayerDecodeMode.software),
        'no',
      );

      expect(
        formatActualDecoderLabel(
          hwdecCurrent: 'mediacodec',
          videoCodec: 'hevc',
        ),
        'hardware · mediacodec',
      );
      expect(
        formatActualDecoderLabel(
          hwdecCurrent: 'no',
          videoCodec: 'h264',
        ),
        'software · h264',
      );
      expect(
        formatActualDecoderLabel(
          hwdecCurrent: '',
          videoCodec: '',
          hasVideoFrame: false,
        ),
        '检测中…',
      );
    });

    test('builds Jellyfin PlaybackInfo body for direct play vs forced transcode tier', () {
      final directBody = JellyfinService.buildPlaybackInfoRequestBody('user-1');
      expect(directBody['EnableDirectPlay'], isNull);
      final directProfile = directBody['DeviceProfile'] as Map<String, dynamic>;
      expect(directProfile['DirectPlayProfiles'], isNotEmpty);

      final transcodeBody = JellyfinService.buildPlaybackInfoRequestBody(
        'user-1',
        maxStreamingBitrate: JellyfinTranscodeQuality.p720.maxBitrate,
        maxVideoHeight: JellyfinTranscodeQuality.p720.maxHeight,
        forceTranscode: true,
      );
      expect(transcodeBody['EnableDirectPlay'], isFalse);
      expect(transcodeBody['EnableDirectStream'], isFalse);
      expect(transcodeBody['MaxStreamingBitrate'], 4000000);
      final transcodeProfile =
          transcodeBody['DeviceProfile'] as Map<String, dynamic>;
      expect(transcodeProfile['DirectPlayProfiles'], isNull);
      expect(transcodeProfile['MaxStreamingBitrate'], 4000000);
      expect(transcodeProfile['CodecProfiles'], isNotEmpty);
    });
  });
}
