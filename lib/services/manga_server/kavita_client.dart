import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/manga_server/komga_client.dart'
    show mapMangaServerDioException;
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';

/// Authenticated Kavita session returned by `POST /api/Plugin/authenticate`.
class KavitaAuthSession {
  const KavitaAuthSession({
    required this.token,
    this.username = '',
    this.kavitaVersion = '',
    this.refreshToken = '',
  });

  final String token;
  final String username;
  final String kavitaVersion;
  final String refreshToken;
}

/// Kavita REST API client implementing `POST /api/Plugin/authenticate`
/// (API Key -> JWT) followed by `Authorization: Bearer <jwt>` requests.
class KavitaClient {
  const KavitaClient();

  static const String pluginName = 'Kazumi';

  // Kavita FilterV2Dto enum values (Kareadita/Kavita).
  static const int _filterFieldSeriesName = 1;
  static const int _filterFieldLibraries = 19;
  static const int _filterComparisonEqual = 0;
  static const int _filterComparisonMatches = 7;
  static const int _sortFieldSortName = 1;
  static const int _sortFieldLastChapterAdded = 4;

  // Kavita MangaFormat enum: 0=Image, 1=Archive, 2=Unknown, 3=Epub, 4=Pdf.
  static const int _mangaFormatEpub = 3;

  // Kavita special volume sentinel numbers.
  static const int _looseLeafVolumeNumber = -100000;
  static const int _specialsVolumeNumber = 100000;

  /// Builds `Authorization: Bearer <jwt>` headers for authenticated Kavita calls.
  static Map<String, String> buildBearerHeaders(String jwtToken) {
    final clean = jwtToken.trim();
    if (clean.isEmpty) return const <String, String>{};
    return <String, String>{'Authorization': 'Bearer $clean'};
  }

  /// Builds the Kavita series cover URL
  /// (`GET /api/Image/series-cover?seriesId={id}&apiKey={apiKey}`).
  static String buildSeriesCoverUrl(
    String baseUrl,
    String seriesId, {
    String? apiKey,
  }) {
    final cleanKey = apiKey?.trim() ?? '';
    return joinMangaServerUrl(
      baseUrl,
      '/api/Image/series-cover',
      queryParameters: <String, String>{
        'seriesId': seriesId.trim(),
        if (cleanKey.isNotEmpty) 'apiKey': cleanKey,
      },
    );
  }

  /// Builds the Kavita chapter cover URL
  /// (`GET /api/Image/chapter-cover?chapterId={id}&apiKey={apiKey}`).
  static String buildChapterCoverUrl(
    String baseUrl,
    String chapterId, {
    String? apiKey,
  }) {
    final cleanKey = apiKey?.trim() ?? '';
    return joinMangaServerUrl(
      baseUrl,
      '/api/Image/chapter-cover',
      queryParameters: <String, String>{
        'chapterId': chapterId.trim(),
        if (cleanKey.isNotEmpty) 'apiKey': cleanKey,
      },
    );
  }

  /// Builds a Kavita single-page image URL
  /// (`GET /api/Reader/image?chapterId={id}&page={0-based}&apiKey={apiKey}&extractPdf=true`).
  static String buildPageImageUrl(
    String baseUrl,
    String chapterId,
    int pageIndex, {
    String? apiKey,
  }) {
    final cleanKey = apiKey?.trim() ?? '';
    final safePage = pageIndex < 0 ? 0 : pageIndex;
    return joinMangaServerUrl(
      baseUrl,
      '/api/Reader/image',
      queryParameters: <String, String>{
        'chapterId': chapterId.trim(),
        'page': '$safePage',
        if (cleanKey.isNotEmpty) 'apiKey': cleanKey,
        'extractPdf': 'true',
      },
    );
  }

  /// Builds the ordered 0-based [MangaServerPage] list for a Kavita chapter.
  static List<MangaServerPage> buildPagesForChapter({
    required String baseUrl,
    required String chapterId,
    required int pagesCount,
    String? apiKey,
  }) {
    if (pagesCount <= 0) return const <MangaServerPage>[];
    return List<MangaServerPage>.unmodifiable(
      List<MangaServerPage>.generate(
        pagesCount,
        (index) => MangaServerPage(
          index: index,
          serverPageNumber: index,
          imageUrl: buildPageImageUrl(
            baseUrl,
            chapterId,
            index,
            apiKey: apiKey,
          ),
          fileName: '第 ${index + 1} 页',
        ),
      ),
    );
  }

  /// Exchanges a Kavita API Key for a JWT token via
  /// `POST /api/Plugin/authenticate`.
  Future<KavitaAuthSession> authenticate({
    required String baseUrl,
    required String apiKey,
    required bool allowInsecureTls,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      throw const MangaServerException(
        '请输入 Kavita API Key',
        kind: MangaServerErrorKind.unauthorized,
      );
    }

    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.post<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Plugin/authenticate'),
          queryParameters: <String, dynamic>{
            'apiKey': cleanKey,
            'pluginName': pluginName,
          },
          options: Options(
            headers: <String, String>{
              'x-api-key': cleanKey,
              'Accept': 'application/json',
            },
          ),
        ),
        allowInsecureTls: allowInsecureTls,
      );

      final status = response.statusCode ?? 0;
      if (status == 401 || status == 403) {
        throw MangaServerException(
          'Kavita 认证失败：API Key 无效或已失效（HTTP $status）',
          kind: status == 401
              ? MangaServerErrorKind.unauthorized
              : MangaServerErrorKind.forbidden,
          statusCode: status,
        );
      }
      if (status != 200) {
        throw _httpStatusException(status);
      }

      return parseAuthResponse(response.data);
    });
  }

  /// Lists all Kavita libraries (`GET /api/Library/libraries`, fallback
  /// `GET /api/Library`).
  Future<List<MangaServerLibrary>> fetchLibraries({
    required String serverId,
    required String baseUrl,
    required String jwtToken,
    required bool allowInsecureTls,
  }) {
    final headers = buildBearerHeaders(jwtToken);
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      var response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Library/libraries'),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      if (response.statusCode == 404) {
        response = await _send(
          () => dio.get<dynamic>(
            joinMangaServerUrl(baseUrl, '/api/Library'),
            options: Options(headers: headers),
          ),
          allowInsecureTls: allowInsecureTls,
        );
      }
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parseLibrariesResponse(response.data, serverId: serverId);
    });
  }

  /// Fetches a page of series via `POST /api/Series/all-v2` (with graceful
  /// fallback to `POST /api/Series/all` for older Kavita versions).
  Future<MangaServerSeriesPage> fetchSeries({
    required String serverId,
    required String baseUrl,
    required String jwtToken,
    required bool allowInsecureTls,
    String? libraryId,
    String? searchQuery,
    MangaServerSortOrder sortOrder = MangaServerSortOrder.recentlyUpdated,
    int page = 0,
    int size = 40,
  }) {
    final headers = <String, String>{
      ...buildBearerHeaders(jwtToken),
      'Content-Type': 'application/json',
    };
    final trimmedLib = libraryId?.trim() ?? '';
    final trimmedSearch = searchQuery?.trim() ?? '';
    final statements = <Map<String, dynamic>>[
      if (trimmedLib.isNotEmpty)
        <String, dynamic>{
          'field': _filterFieldLibraries,
          'comparison': _filterComparisonEqual,
          'value': trimmedLib,
        },
      if (trimmedSearch.isNotEmpty)
        <String, dynamic>{
          'field': _filterFieldSeriesName,
          'comparison': _filterComparisonMatches,
          'value': trimmedSearch,
        },
    ];
    final body = <String, dynamic>{
      'combination': 0,
      'statements': statements,
      'sortOptions': <String, dynamic>{
        'sortField': sortOrder == MangaServerSortOrder.recentlyUpdated
            ? _sortFieldLastChapterAdded
            : _sortFieldSortName,
        'isAscending': sortOrder == MangaServerSortOrder.nameAsc,
      },
      'limitTo': 0,
    };

    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      var response = await _send(
        () => dio.post<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Series/all-v2'),
          queryParameters: <String, dynamic>{
            'pageNumber': page + 1,
            'pageSize': size,
          },
          data: body,
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );

      var usedLegacyFallback = false;
      if (response.statusCode == 404 || response.statusCode == 405) {
        usedLegacyFallback = true;
        response = await _send(
          () => dio.post<dynamic>(
            joinMangaServerUrl(baseUrl, '/api/Series/all'),
            queryParameters: <String, dynamic>{
              if (trimmedLib.isNotEmpty) 'libraryId': trimmedLib,
              'pageNumber': page + 1,
              'pageSize': size,
            },
            data: const <String, dynamic>{},
            options: Options(headers: headers),
          ),
          allowInsecureTls: allowInsecureTls,
        );
      }

      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }

      final paginationHeader = response.headers.value('pagination') ??
          response.headers.value('Pagination');
      var parsedPage = parseSeriesListResponse(
        response.data,
        serverId: serverId,
        requestedPage: page,
        requestedSize: size,
        paginationHeader: paginationHeader,
      );

      if (usedLegacyFallback) {
        var filtered = parsedPage.items;
        if (trimmedSearch.isNotEmpty) {
          final lower = trimmedSearch.toLowerCase();
          filtered = filtered
              .where((s) => s.title.toLowerCase().contains(lower))
              .toList(growable: false);
        }
        final sorted = List<MangaServerSeries>.of(filtered);
        if (sortOrder == MangaServerSortOrder.recentlyUpdated) {
          sorted.sort((a, b) {
            final ta = a.lastUpdatedAt?.millisecondsSinceEpoch ?? 0;
            final tb = b.lastUpdatedAt?.millisecondsSinceEpoch ?? 0;
            return tb.compareTo(ta);
          });
        } else {
          sorted.sort(
            (a, b) => a.sortTitle.toLowerCase().compareTo(
              b.sortTitle.toLowerCase(),
            ),
          );
        }
        parsedPage = MangaServerSeriesPage(
          items: List<MangaServerSeries>.unmodifiable(sorted),
          page: parsedPage.page,
          hasMore: parsedPage.hasMore,
          totalElements: parsedPage.totalElements,
        );
      }

      return parsedPage;
    });
  }

  /// Fetches all volumes and chapters for [seriesId]
  /// (`GET /api/Series/volumes?seriesId={seriesId}`).
  Future<List<MangaServerChapter>> fetchSeriesChapters({
    required String serverId,
    required String baseUrl,
    required String jwtToken,
    required bool allowInsecureTls,
    required String seriesId,
    String libraryId = '',
  }) {
    final headers = buildBearerHeaders(jwtToken);
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Series/volumes'),
          queryParameters: <String, dynamic>{'seriesId': seriesId.trim()},
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parseVolumesChaptersResponse(
        response.data,
        serverId: serverId,
        seriesId: seriesId,
        libraryId: libraryId,
      );
    });
  }

  /// Fetches single chapter details (`GET /api/Series/chapter?chapterId={id}`)
  /// as a fallback when `pagesCount` was not populated.
  Future<int> fetchChapterPageCount({
    required String baseUrl,
    required String jwtToken,
    required bool allowInsecureTls,
    required String chapterId,
  }) {
    final headers = buildBearerHeaders(jwtToken);
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Series/chapter'),
          queryParameters: <String, dynamic>{'chapterId': chapterId.trim()},
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      final map = _tryDecodeMap(response.data);
      return _asNonNegativeInt(map?['pages']);
    });
  }

  /// Syncs chapter reading progress to Kavita (`POST /api/Reader/progress`).
  Future<void> updateReadProgress({
    required String baseUrl,
    required String jwtToken,
    required bool allowInsecureTls,
    required String libraryId,
    required String seriesId,
    required String volumeId,
    required String chapterId,
    required int pageIndex,
    required int totalPages,
    required bool completed,
  }) {
    final parsedLibraryId = int.tryParse(libraryId.trim());
    final parsedSeriesId = int.tryParse(seriesId.trim());
    final parsedVolumeId = int.tryParse(volumeId.trim());
    final parsedChapterId = int.tryParse(chapterId.trim());
    if (parsedSeriesId == null || parsedChapterId == null) {
      return Future<void>.value();
    }

    final pageNum = completed && totalPages > 0
        ? totalPages
        : (pageIndex < 0 ? 0 : pageIndex);
    final headers = <String, String>{
      ...buildBearerHeaders(jwtToken),
      'Content-Type': 'application/json',
    };

    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.post<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/Reader/progress'),
          data: <String, dynamic>{
            'libraryId': parsedLibraryId ?? 0,
            'seriesId': parsedSeriesId,
            'volumeId': parsedVolumeId ?? 0,
            'chapterId': parsedChapterId,
            'pageNum': pageNum,
          },
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200 && status != 204) {
        throw _httpStatusException(status);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Pure response parsers (directly unit-testable)
  // ---------------------------------------------------------------------------

  static KavitaAuthSession parseAuthResponse(Object? raw) {
    final map = _tryDecodeMap(raw);
    if (map == null) {
      throw const MangaServerException(
        'Kavita 认证响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }
    final token = _asString(map['token'] ?? map['Token']).trim();
    if (token.isEmpty) {
      throw const MangaServerException(
        'Kavita 认证成功但未返回 JWT 令牌',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }
    return KavitaAuthSession(
      token: token,
      username: _asString(map['username'] ?? map['Username']).trim(),
      kavitaVersion:
          _asString(map['kavitaVersion'] ?? map['KavitaVersion']).trim(),
      refreshToken:
          _asString(map['refreshToken'] ?? map['RefreshToken']).trim(),
    );
  }

  static List<MangaServerLibrary> parseLibrariesResponse(
    Object? raw, {
    required String serverId,
  }) {
    final list = _tryDecodeList(raw);
    if (list == null) {
      throw const MangaServerException(
        'Kavita 书库列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }
    final result = <MangaServerLibrary>[];
    for (final entry in list) {
      final map = _asMap(entry);
      if (map == null) continue;
      final id = _asString(map['id'] ?? map['Id']).trim();
      final name = _asString(map['name'] ?? map['Name']).trim();
      if (id.isEmpty) continue;
      result.add(
        MangaServerLibrary(
          id: id,
          name: name.isNotEmpty ? name : '书库 $id',
          serverId: serverId,
          serverType: MangaServerType.kavita,
        ),
      );
    }
    return List<MangaServerLibrary>.unmodifiable(result);
  }

  static MangaServerSeriesPage parseSeriesListResponse(
    Object? raw, {
    required String serverId,
    int requestedPage = 0,
    int requestedSize = 40,
    String? paginationHeader,
  }) {
    final list = _tryDecodeList(raw);
    if (list == null) {
      throw const MangaServerException(
        'Kavita 系列列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }

    final items = <MangaServerSeries>[];
    for (final entry in list) {
      final map = _asMap(entry);
      if (map == null) continue;
      final id = _asString(map['id'] ?? map['Id']).trim();
      if (id.isEmpty) continue;
      final localized = _asString(map['localizedName']).trim();
      final rawName = _asString(map['name'] ?? map['Name']).trim();
      final title = rawName.isNotEmpty
          ? rawName
          : (localized.isNotEmpty ? localized : '未命名系列');
      final sortName = _asString(map['sortName']).trim();
      final lastUpdated = _parseDateTime(map['lastChapterAddedUtc']) ??
          _parseDateTime(map['lastChapterAdded']) ??
          _parseDateTime(map['lastModifiedUtc']) ??
          _parseDateTime(map['lastModified']) ??
          _parseDateTime(map['createdUtc']) ??
          _parseDateTime(map['created']);

      items.add(
        MangaServerSeries(
          id: id,
          serverId: serverId,
          serverType: MangaServerType.kavita,
          libraryId: _asString(map['libraryId'] ?? map['LibraryId']).trim(),
          title: title,
          sortTitle: sortName.isNotEmpty ? sortName : title,
          summary: _asString(map['summary']).trim(),
          pagesCount: _asNonNegativeInt(map['pages']),
          pagesReadCount: _asNonNegativeInt(map['pagesRead']),
          lastUpdatedAt: lastUpdated,
        ),
      );
    }

    bool hasMore = items.length >= requestedSize;
    int? totalElements;
    if (paginationHeader != null && paginationHeader.trim().isNotEmpty) {
      final pg = _tryDecodeMap(paginationHeader);
      if (pg != null) {
        final currentPage = _asNullableInt(pg['currentPage']);
        final totalPages = _asNullableInt(pg['totalPages']);
        totalElements = _asNullableInt(pg['totalItems']);
        if (currentPage != null && totalPages != null) {
          hasMore = currentPage < totalPages;
        }
      }
    }

    return MangaServerSeriesPage(
      items: List<MangaServerSeries>.unmodifiable(items),
      page: requestedPage,
      hasMore: hasMore,
      totalElements: totalElements,
    );
  }

  static List<MangaServerChapter> parseVolumesChaptersResponse(
    Object? raw, {
    required String serverId,
    required String seriesId,
    String libraryId = '',
  }) {
    final list = _tryDecodeList(raw);
    if (list == null) {
      throw const MangaServerException(
        'Kavita 卷/章节列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }

    final volumeEntries = <({int groupRank, double sortNumber, List<MangaServerChapter> chapters})>[];

    for (final volEntry in list) {
      final volMap = _asMap(volEntry);
      if (volMap == null) continue;

      final volId = _asString(volMap['id']).trim();
      final volNumber = _asInt(volMap['number'], fallback: 0);
      final volMinNumber = _asDouble(
        volMap['minNumber'] ?? volMap['number'],
        fallback: volNumber.toDouble(),
      );
      final volName = _asString(volMap['name']).trim();

      final String volumeLabel;
      final int groupRank;
      if (volNumber == _looseLeafVolumeNumber ||
          volMinNumber == _looseLeafVolumeNumber.toDouble()) {
        volumeLabel = '连载章节';
        groupRank = 1;
      } else if (volNumber == _specialsVolumeNumber ||
          volMinNumber == _specialsVolumeNumber.toDouble()) {
        volumeLabel = '番外篇';
        groupRank = 2;
      } else if (volName.isNotEmpty) {
        volumeLabel = RegExp(r'^\d+(\.\d+)?$').hasMatch(volName)
            ? '第 $volName 卷'
            : volName;
        groupRank = 0;
      } else {
        volumeLabel = '第 $volNumber 卷';
        groupRank = 0;
      }

      final rawChapters = _tryDecodeList(volMap['chapters']) ?? const <dynamic>[];
      final volChapters = <MangaServerChapter>[];

      for (final chEntry in rawChapters) {
        final chMap = _asMap(chEntry);
        if (chMap == null) continue;
        final chapterId = _asString(chMap['id']).trim();
        if (chapterId.isEmpty) continue;

        final range = _asString(chMap['range']).trim();
        final number = _asString(chMap['number']).trim();
        final titleName = _asString(chMap['titleName']).trim();
        final rawTitle = _asString(chMap['title']).trim();
        final isSpecial = chMap['isSpecial'] == true;

        final String displayTitle;
        if (titleName.isNotEmpty) {
          displayTitle = titleName;
        } else if (rawTitle.isNotEmpty) {
          displayTitle = rawTitle;
        } else if (isSpecial && range.isNotEmpty) {
          displayTitle = range;
        } else if (number.isNotEmpty &&
            number != '$_looseLeafVolumeNumber' &&
            number != '$_specialsVolumeNumber') {
          displayTitle = '第 $number 话';
        } else if (range.isNotEmpty) {
          displayTitle = range;
        } else {
          displayTitle = volumeLabel;
        }

        final pagesCount = _asNonNegativeInt(chMap['pages']);
        final pagesRead = _asNonNegativeInt(chMap['pagesRead']);
        final completed = pagesCount > 0 && pagesRead >= pagesCount;
        final int readPageIndex;
        if (completed) {
          readPageIndex = pagesCount - 1;
        } else if (pagesRead > 0) {
          readPageIndex = pagesCount > 0
              ? pagesRead.clamp(0, pagesCount - 1)
              : pagesRead;
        } else {
          readPageIndex = -1;
        }

        // Check if files contain EPUB format.
        var isReadable = true;
        var mediaProfile = '';
        final files = _tryDecodeList(chMap['files']);
        if (files != null && files.isNotEmpty) {
          final firstFile = _asMap(files.first);
          final fmt = _asNullableInt(firstFile?['format']);
          if (fmt == _mangaFormatEpub) {
            isReadable = false;
            mediaProfile = 'EPUB';
          } else if (fmt == 4) {
            mediaProfile = 'PDF';
          } else if (fmt == 1) {
            mediaProfile = 'ARCHIVE';
          } else if (fmt == 0) {
            mediaProfile = 'IMAGE';
          }
        }

        final sortOrder = _asDouble(
          chMap['sortOrder'] ?? chMap['minNumber'] ?? chMap['number'],
          fallback: 0.0,
        );

        volChapters.add(
          MangaServerChapter(
            id: chapterId,
            serverId: serverId,
            serverType: MangaServerType.kavita,
            seriesId: seriesId,
            libraryId: libraryId,
            title: displayTitle,
            volumeId: _asString(chMap['volumeId']).trim().isNotEmpty
                ? _asString(chMap['volumeId']).trim()
                : volId,
            volumeLabel: volumeLabel,
            numberLabel: number,
            sortOrder: sortOrder,
            pagesCount: pagesCount,
            mediaProfile: mediaProfile,
            isReadableAsImages: isReadable,
            remoteReadPageIndex: readPageIndex,
            remoteCompleted: completed,
            remoteReadProgressUpdatedAt:
                _parseDateTime(chMap['lastReadingProgressUtc']) ??
                    _parseDateTime(chMap['lastReadingProgress']),
            lastUpdatedAt: _parseDateTime(chMap['lastModifiedUtc']) ??
                _parseDateTime(chMap['createdUtc']),
          ),
        );
      }

      volChapters.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
      volumeEntries.add(
        (
          groupRank: groupRank,
          sortNumber: volMinNumber,
          chapters: volChapters,
        ),
      );
    }

    volumeEntries.sort((a, b) {
      final rankCmp = a.groupRank.compareTo(b.groupRank);
      if (rankCmp != 0) return rankCmp;
      return a.sortNumber.compareTo(b.sortNumber);
    });

    final flattened = <MangaServerChapter>[
      for (final vol in volumeEntries) ...vol.chapters,
    ];
    return List<MangaServerChapter>.unmodifiable(flattened);
  }

  // ---------------------------------------------------------------------------
  // Internal Dio helpers
  // ---------------------------------------------------------------------------

  Future<T> _withDio<T>(
    String baseUrl,
    Future<T> Function(Dio dio) action, {
    required bool allowInsecureTls,
  }) async {
    final dio = createMangaServerDio(
      baseUrl,
      allowInsecureTls: allowInsecureTls,
    );
    try {
      return await action(dio);
    } finally {
      dio.close(force: true);
    }
  }

  Future<Response<dynamic>> _send(
    Future<Response<dynamic>> Function() request, {
    required bool allowInsecureTls,
  }) async {
    try {
      return await request();
    } on DioException catch (e) {
      throw mapMangaServerDioException(
        e,
        serverType: MangaServerType.kavita,
        allowInsecureTls: allowInsecureTls,
      );
    } on MangaServerException {
      rethrow;
    } catch (e) {
      throw MangaServerException(
        '请求 Kavita 服务器失败，请检查网络连接',
        kind: MangaServerErrorKind.unknown,
        cause: e,
      );
    }
  }

  static MangaServerException _httpStatusException(int statusCode) {
    if (statusCode == 401) {
      return const MangaServerException(
        'Kavita 认证失败或会话已过期（HTTP 401）',
        kind: MangaServerErrorKind.unauthorized,
        statusCode: 401,
      );
    }
    if (statusCode == 403) {
      return const MangaServerException(
        'Kavita 拒绝访问：当前账号无权访问该资源（HTTP 403）',
        kind: MangaServerErrorKind.forbidden,
        statusCode: 403,
      );
    }
    if (statusCode == 404) {
      return const MangaServerException(
        '未找到请求的 Kavita 接口或资源（HTTP 404），请确认服务器地址是否正确',
        kind: MangaServerErrorKind.notFound,
        statusCode: 404,
      );
    }
    if (statusCode >= 500) {
      return MangaServerException(
        'Kavita 服务器内部错误（HTTP $statusCode）',
        kind: MangaServerErrorKind.serverError,
        statusCode: statusCode,
      );
    }
    return MangaServerException(
      'Kavita 服务器返回异常状态（HTTP $statusCode）',
      kind: MangaServerErrorKind.serverError,
      statusCode: statusCode,
    );
  }
}

Map<String, dynamic>? _asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return null;
}

Map<String, dynamic>? _tryDecodeMap(Object? value) {
  final direct = _asMap(value);
  if (direct != null) return direct;
  if (value is String && value.trim().isNotEmpty) {
    try {
      return _asMap(jsonDecode(value));
    } catch (_) {
      return null;
    }
  }
  return null;
}

List<dynamic>? _tryDecodeList(Object? value) {
  if (value is List) return value;
  if (value is String && value.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is List) return decoded;
    } catch (_) {
      return null;
    }
  }
  return null;
}

String _asString(Object? value) {
  if (value is String) return value;
  if (value == null) return '';
  return value.toString();
}

int _asInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

int? _asNullableInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

int _asNonNegativeInt(Object? value) {
  final parsed = _asInt(value);
  return parsed < 0 ? 0 : parsed;
}

double _asDouble(Object? value, {double fallback = 0.0}) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim()) ?? fallback;
  return fallback;
}

DateTime? _parseDateTime(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim());
  }
  return null;
}
