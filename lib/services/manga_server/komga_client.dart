import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_network_utils.dart';

/// Komga REST API v1/v2 client supporting both HTTP Basic Auth and `X-API-Key`.
class KomgaClient {
  const KomgaClient();

  static const Set<String> _mediaTypesRequiringPngConvert = <String>{
    'image/tiff',
    'image/jxl',
    'image/heic',
    'image/heif',
    'image/bmp',
    'image/x-ms-bmp',
    'application/pdf',
  };

  /// Builds Komga authentication headers for either [MangaServerAuthMode.basic]
  /// or [MangaServerAuthMode.apiKey].
  static Map<String, String> buildAuthHeaders({
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
  }) {
    if (authMode == MangaServerAuthMode.apiKey) {
      final apiKey = credentials.apiKey.trim();
      if (apiKey.isEmpty) {
        return const <String, String>{};
      }
      return <String, String>{'X-API-Key': apiKey};
    }

    final username = credentials.username.trim();
    final password = credentials.password;
    if (username.isEmpty) {
      return const <String, String>{};
    }
    final encoded = base64Encode(utf8.encode('$username:$password'));
    return <String, String>{'Authorization': 'Basic $encoded'};
  }

  /// Builds the Komga series thumbnail URL (`GET /api/v1/series/{id}/thumbnail`).
  static String buildSeriesThumbnailUrl(String baseUrl, String seriesId) {
    return joinMangaServerUrl(
      baseUrl,
      '/api/v1/series/${Uri.encodeComponent(seriesId.trim())}/thumbnail',
    );
  }

  /// Builds the Komga book thumbnail URL (`GET /api/v1/books/{id}/thumbnail`).
  static String buildBookThumbnailUrl(String baseUrl, String bookId) {
    return joinMangaServerUrl(
      baseUrl,
      '/api/v1/books/${Uri.encodeComponent(bookId.trim())}/thumbnail',
    );
  }

  /// Builds a Komga single-page image URL
  /// (`GET /api/v1/books/{id}/pages/{pageNumber}`, 1-indexed).
  ///
  /// Appends `?convert=png` automatically for formats Flutter cannot natively
  /// decode (e.g. TIFF, JPEG XL, HEIC).
  static String buildPageImageUrl(
    String baseUrl,
    String bookId,
    int pageNumber, {
    String? mediaType,
  }) {
    final normalizedType = mediaType?.trim().toLowerCase() ?? '';
    final convertPng = _mediaTypesRequiringPngConvert.contains(normalizedType);
    return joinMangaServerUrl(
      baseUrl,
      '/api/v1/books/${Uri.encodeComponent(bookId.trim())}/pages/$pageNumber',
      queryParameters: convertPng ? const <String, String>{'convert': 'png'} : null,
    );
  }

  /// Verifies credentials via `GET /api/v2/users/me` (with fallback to
  /// `GET /api/v1/libraries`) and returns connection metadata.
  Future<MangaServerConnectionResult> verifyConnection({
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
  }) async {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    if (headers.isEmpty) {
      throw const MangaServerException(
        '请输入有效的 Komga 认证凭据',
        kind: MangaServerErrorKind.unauthorized,
      );
    }

    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      String accountLabel = authMode == MangaServerAuthMode.apiKey
          ? 'API Key'
          : credentials.username.trim();

      final userResponse = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/v2/users/me'),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final userStatus = userResponse.statusCode ?? 0;
      if (userStatus == 200) {
        final map = _tryDecodeMap(userResponse.data);
        final email = _asString(map?['email']).trim();
        if (email.isNotEmpty) {
          accountLabel = email;
        }
      } else if (userStatus == 401 || userStatus == 403) {
        throw _httpStatusException(userStatus);
      } else if (userStatus != 404) {
        throw _httpStatusException(userStatus);
      }

      final libsResponse = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/v1/libraries'),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final libsStatus = libsResponse.statusCode ?? 0;
      if (libsStatus != 200) {
        throw _httpStatusException(libsStatus);
      }
      final libs = parseLibrariesResponse(
        libsResponse.data,
        serverId: '',
      );

      return MangaServerConnectionResult(
        serverType: MangaServerType.komga,
        activeServerUrl: baseUrl,
        accountLabel: accountLabel,
        libraryCount: libs.length,
      );
    });
  }

  /// Lists all accessible libraries (`GET /api/v1/libraries`).
  Future<List<MangaServerLibrary>> fetchLibraries({
    required String serverId,
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/v1/libraries'),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parseLibrariesResponse(response.data, serverId: serverId);
    });
  }

  /// Fetches a page of series (`GET /api/v1/series`, falling back to
  /// `POST /api/v1/series/list` if the GET endpoint is removed).
  Future<MangaServerSeriesPage> fetchSeries({
    required String serverId,
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    String? libraryId,
    String? searchQuery,
    MangaServerSortOrder sortOrder = MangaServerSortOrder.recentlyUpdated,
    int page = 0,
    int size = 40,
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    final trimmedLib = libraryId?.trim() ?? '';
    final trimmedSearch = searchQuery?.trim() ?? '';
    final sortParam = switch (sortOrder) {
      MangaServerSortOrder.recentlyUpdated => 'lastModified,desc',
      MangaServerSortOrder.nameAsc => 'metadata.titleSort,asc',
    };

    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final queryParams = <String, dynamic>{
        'page': page,
        'size': size,
        'sort': sortParam,
        if (trimmedLib.isNotEmpty) 'library_id': trimmedLib,
        if (trimmedSearch.isNotEmpty) 'search': trimmedSearch,
      };
      var response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(baseUrl, '/api/v1/series'),
          queryParameters: queryParams,
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );

      if (response.statusCode == 404 || response.statusCode == 405) {
        final conditions = <Map<String, dynamic>>[
          if (trimmedLib.isNotEmpty)
            <String, dynamic>{
              'libraryId': <String, dynamic>{
                'operator': 'is',
                'value': trimmedLib,
              },
            },
        ];
        final body = <String, dynamic>{
          if (trimmedSearch.isNotEmpty) 'fullTextSearch': trimmedSearch,
          if (conditions.isNotEmpty)
            'condition': conditions.length == 1
                ? conditions.first
                : <String, dynamic>{'allOf': conditions},
        };
        response = await _send(
          () => dio.post<dynamic>(
            joinMangaServerUrl(baseUrl, '/api/v1/series/list'),
            queryParameters: <String, dynamic>{
              'page': page,
              'size': size,
              'sort': sortParam,
            },
            data: body,
            options: Options(
              headers: <String, String>{
                ...headers,
                'Content-Type': 'application/json',
              },
            ),
          ),
          allowInsecureTls: allowInsecureTls,
        );
      }

      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parseSeriesPageResponse(
        response.data,
        serverId: serverId,
        requestedPage: page,
        requestedSize: size,
      );
    });
  }

  /// Fetches all books belonging to [seriesId]
  /// (`GET /api/v1/series/{seriesId}/books`).
  Future<List<MangaServerChapter>> fetchSeriesBooks({
    required String serverId,
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    required String seriesId,
    String libraryId = '',
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(
            baseUrl,
            '/api/v1/series/${Uri.encodeComponent(seriesId.trim())}/books',
          ),
          queryParameters: const <String, dynamic>{
            'unpaged': true,
            'sort': 'metadata.numberSort,asc',
          },
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parseBooksResponse(
        response.data,
        serverId: serverId,
        seriesId: seriesId,
        fallbackLibraryId: libraryId,
      );
    });
  }

  /// Fetches a single book's details (including latest `readProgress`) via
  /// `GET /api/v1/books/{bookId}`.
  Future<MangaServerChapter?> fetchBookDetails({
    required String serverId,
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    required String bookId,
    required String seriesId,
    String libraryId = '',
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(
            baseUrl,
            '/api/v1/books/${Uri.encodeComponent(bookId.trim())}',
          ),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status == 404) return null;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      final map = _tryDecodeMap(response.data);
      if (map == null) return null;
      return parseBookJson(
        map,
        serverId: serverId,
        seriesId: seriesId,
        fallbackLibraryId: libraryId,
      );
    });
  }

  /// Fetches the exact page list for [bookId] via
  /// `GET /api/v1/books/{bookId}/pages`.
  Future<List<MangaServerPage>> fetchBookPages({
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    required String bookId,
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.get<dynamic>(
          joinMangaServerUrl(
            baseUrl,
            '/api/v1/books/${Uri.encodeComponent(bookId.trim())}/pages',
          ),
          options: Options(headers: headers),
        ),
        allowInsecureTls: allowInsecureTls,
      );
      final status = response.statusCode ?? 0;
      if (status != 200) {
        throw _httpStatusException(status);
      }
      return parsePagesResponse(
        response.data,
        baseUrl: baseUrl,
        bookId: bookId,
      );
    });
  }

  /// Syncs reading progress for [bookId] via
  /// `PATCH /api/v1/books/{bookId}/read-progress`.
  ///
  /// Converts Kazumi's 0-based [pageIndex] to Komga's 1-based `page`.
  Future<void> updateReadProgress({
    required String baseUrl,
    required MangaServerAuthMode authMode,
    required MangaServerCredentials credentials,
    required bool allowInsecureTls,
    required String bookId,
    required int pageIndex,
    required bool completed,
  }) {
    final headers = buildAuthHeaders(
      authMode: authMode,
      credentials: credentials,
    );
    final komgaPage = pageIndex < 0 ? 1 : pageIndex + 1;
    return _withDio(baseUrl, allowInsecureTls: allowInsecureTls, (dio) async {
      final response = await _send(
        () => dio.patch<dynamic>(
          joinMangaServerUrl(
            baseUrl,
            '/api/v1/books/${Uri.encodeComponent(bookId.trim())}/read-progress',
          ),
          data: <String, dynamic>{
            'page': komgaPage,
            'completed': completed,
          },
          options: Options(
            headers: <String, String>{
              ...headers,
              'Content-Type': 'application/json',
            },
          ),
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

  static List<MangaServerLibrary> parseLibrariesResponse(
    Object? raw, {
    required String serverId,
  }) {
    final list = _tryDecodeList(raw);
    if (list == null) {
      throw const MangaServerException(
        'Komga 书库列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }
    final libraries = <MangaServerLibrary>[];
    for (final entry in list) {
      final map = _asMap(entry);
      if (map == null) continue;
      final id = _asString(map['id']).trim();
      final name = _asString(map['name']).trim();
      if (id.isEmpty) continue;
      libraries.add(
        MangaServerLibrary(
          id: id,
          name: name.isNotEmpty ? name : '书库 $id',
          serverId: serverId,
          serverType: MangaServerType.komga,
          unavailable: map['unavailable'] == true,
        ),
      );
    }
    return List<MangaServerLibrary>.unmodifiable(libraries);
  }

  static MangaServerSeriesPage parseSeriesPageResponse(
    Object? raw, {
    required String serverId,
    int requestedPage = 0,
    int requestedSize = 40,
  }) {
    final map = _tryDecodeMap(raw);
    final List<dynamic>? content;
    int currentPage = requestedPage;
    bool hasMore = false;
    int? totalElements;

    if (map != null) {
      content = _tryDecodeList(map['content']);
      currentPage = _asInt(map['number'], fallback: requestedPage);
      final totalPages = _asNullableInt(map['totalPages']);
      totalElements = _asNullableInt(map['totalElements']);
      final last = map['last'];
      if (last is bool) {
        hasMore = !last;
      } else if (totalPages != null) {
        hasMore = currentPage + 1 < totalPages;
      } else {
        hasMore = (content?.length ?? 0) >= requestedSize;
      }
    } else {
      content = _tryDecodeList(raw);
      hasMore = (content?.length ?? 0) >= requestedSize;
    }

    if (content == null) {
      throw const MangaServerException(
        'Komga 系列列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }

    final items = <MangaServerSeries>[];
    for (final entry in content) {
      final itemMap = _asMap(entry);
      if (itemMap == null) continue;
      final parsed = parseSeriesJson(itemMap, serverId: serverId);
      if (parsed != null) {
        items.add(parsed);
      }
    }

    return MangaServerSeriesPage(
      items: List<MangaServerSeries>.unmodifiable(items),
      page: currentPage,
      hasMore: hasMore,
      totalElements: totalElements,
    );
  }

  static MangaServerSeries? parseSeriesJson(
    Map<String, dynamic> json, {
    required String serverId,
  }) {
    final id = _asString(json['id']).trim();
    if (id.isEmpty) return null;

    final metadata = _asMap(json['metadata']);
    final booksMetadata = _asMap(json['booksMetadata']);

    final metaTitle = _asString(metadata?['title']).trim();
    final fallbackName = _asString(json['name']).trim();
    final title = metaTitle.isNotEmpty ? metaTitle : fallbackName;

    final titleSort = _asString(metadata?['titleSort']).trim();
    final summary = _asString(metadata?['summary']).trim().isNotEmpty
        ? _asString(metadata?['summary']).trim()
        : _asString(booksMetadata?['summary']).trim();

    final tags = <String>[];
    final rawTags = metadata?['tags'];
    if (rawTags is List) {
      for (final tag in rawTags) {
        final text = _asString(tag).trim();
        if (text.isNotEmpty) tags.add(text);
      }
    }

    final authors = <String>[];
    final rawAuthors = booksMetadata?['authors'];
    if (rawAuthors is List) {
      final seen = <String>{};
      for (final author in rawAuthors) {
        final authorMap = _asMap(author);
        final name = _asString(authorMap?['name']).trim();
        if (name.isNotEmpty && seen.add(name)) {
          authors.add(name);
        }
      }
    }

    final lastUpdated = _parseDateTime(json['lastModified']) ??
        _parseDateTime(booksMetadata?['lastModified']) ??
        _parseDateTime(json['fileLastModified']) ??
        _parseDateTime(json['created']);

    return MangaServerSeries(
      id: id,
      serverId: serverId,
      serverType: MangaServerType.komga,
      libraryId: _asString(json['libraryId']).trim(),
      title: title.isNotEmpty ? title : '未命名系列',
      sortTitle: titleSort.isNotEmpty ? titleSort : title,
      summary: summary,
      status: _asString(metadata?['status']).trim(),
      booksCount: _asNonNegativeInt(json['booksCount']),
      booksReadCount: _asNonNegativeInt(json['booksReadCount']),
      booksUnreadCount: _asNonNegativeInt(json['booksUnreadCount']),
      booksInProgressCount: _asNonNegativeInt(json['booksInProgressCount']),
      lastUpdatedAt: lastUpdated,
      tags: tags,
      authors: authors,
    );
  }

  static List<MangaServerChapter> parseBooksResponse(
    Object? raw, {
    required String serverId,
    required String seriesId,
    String fallbackLibraryId = '',
  }) {
    final map = _tryDecodeMap(raw);
    final List<dynamic>? content =
        map != null ? _tryDecodeList(map['content']) : _tryDecodeList(raw);
    if (content == null) {
      throw const MangaServerException(
        'Komga 书籍列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }
    final chapters = <MangaServerChapter>[];
    for (final entry in content) {
      final itemMap = _asMap(entry);
      if (itemMap == null) continue;
      final parsed = parseBookJson(
        itemMap,
        serverId: serverId,
        seriesId: seriesId,
        fallbackLibraryId: fallbackLibraryId,
      );
      if (parsed != null) {
        chapters.add(parsed);
      }
    }
    return List<MangaServerChapter>.unmodifiable(chapters);
  }

  static MangaServerChapter? parseBookJson(
    Map<String, dynamic> json, {
    required String serverId,
    required String seriesId,
    String fallbackLibraryId = '',
  }) {
    final id = _asString(json['id']).trim();
    if (id.isEmpty) return null;

    final metadata = _asMap(json['metadata']);
    final media = _asMap(json['media']);
    final readProgress = _asMap(json['readProgress']);

    final metaTitle = _asString(metadata?['title']).trim();
    final fallbackName = _asString(json['name']).trim();
    final title = metaTitle.isNotEmpty ? metaTitle : fallbackName;

    final numberLabel = _asString(metadata?['number']).trim().isNotEmpty
        ? _asString(metadata?['number']).trim()
        : _asString(json['number']).trim();
    final sortOrder = _asDouble(
      metadata?['numberSort'] ?? json['number'],
      fallback: 0.0,
    );

    final pagesCount = _asNonNegativeInt(media?['pagesCount']);
    final mediaProfile = _asString(media?['mediaProfile']).trim().toUpperCase();
    final mediaStatus = _asString(media?['status']).trim().toUpperCase();
    final epubDivina = media?['epubDivinaCompatible'] == true;
    final isEpubNonImage = mediaProfile == 'EPUB' && !epubDivina;
    final isReadable = !isEpubNonImage &&
        mediaStatus != 'ERROR' &&
        mediaStatus != 'UNSUPPORTED';

    int readPageIndex = -1;
    bool completed = false;
    DateTime? progressUpdatedAt;
    if (readProgress != null) {
      completed = readProgress['completed'] == true;
      final komgaPage = _asNonNegativeInt(readProgress['page']);
      if (komgaPage > 0) {
        readPageIndex = komgaPage - 1;
        if (pagesCount > 0 && readPageIndex >= pagesCount) {
          readPageIndex = pagesCount - 1;
        }
      } else if (completed && pagesCount > 0) {
        readPageIndex = pagesCount - 1;
      }
      progressUpdatedAt = _parseDateTime(readProgress['lastModified']) ??
          _parseDateTime(readProgress['readDate']) ??
          _parseDateTime(readProgress['created']);
    }

    final resolvedSeriesId = _asString(json['seriesId']).trim().isNotEmpty
        ? _asString(json['seriesId']).trim()
        : seriesId;
    final resolvedLibraryId = _asString(json['libraryId']).trim().isNotEmpty
        ? _asString(json['libraryId']).trim()
        : fallbackLibraryId;

    return MangaServerChapter(
      id: id,
      serverId: serverId,
      serverType: MangaServerType.komga,
      seriesId: resolvedSeriesId,
      libraryId: resolvedLibraryId,
      title: title.isNotEmpty ? title : '书籍 $id',
      numberLabel: numberLabel,
      sortOrder: sortOrder,
      pagesCount: pagesCount,
      sizeLabel: _asString(json['size']).trim(),
      mediaProfile: mediaProfile,
      isReadableAsImages: isReadable,
      remoteReadPageIndex: readPageIndex,
      remoteCompleted: completed,
      remoteReadProgressUpdatedAt: progressUpdatedAt,
      lastUpdatedAt: _parseDateTime(json['lastModified']) ??
          _parseDateTime(json['created']),
    );
  }

  static List<MangaServerPage> parsePagesResponse(
    Object? raw, {
    required String baseUrl,
    required String bookId,
  }) {
    final list = _tryDecodeList(raw);
    if (list == null) {
      throw const MangaServerException(
        'Komga 页面列表响应格式无效',
        kind: MangaServerErrorKind.invalidResponse,
      );
    }

    final pages = <MangaServerPage>[];
    for (var i = 0; i < list.length; i++) {
      final map = _asMap(list[i]);
      if (map == null) continue;
      final number = _asInt(map['number'], fallback: i + 1);
      final mediaType = _asString(map['mediaType']).trim();
      final fileName = _asString(map['fileName']).trim();
      pages.add(
        MangaServerPage(
          index: pages.length,
          serverPageNumber: number,
          imageUrl: buildPageImageUrl(
            baseUrl,
            bookId,
            number,
            mediaType: mediaType,
          ),
          fileName: fileName,
          mediaType: mediaType,
          width: _asNullableInt(map['width']),
          height: _asNullableInt(map['height']),
        ),
      );
    }
    return List<MangaServerPage>.unmodifiable(pages);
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
        serverType: MangaServerType.komga,
        allowInsecureTls: allowInsecureTls,
      );
    } on MangaServerException {
      rethrow;
    } catch (e) {
      throw MangaServerException(
        '请求 Komga 服务器失败，请检查网络连接',
        kind: MangaServerErrorKind.unknown,
        cause: e,
      );
    }
  }

  static MangaServerException _httpStatusException(int statusCode) {
    if (statusCode == 401) {
      return const MangaServerException(
        'Komga 认证失败：账号密码或 API Key 无效（HTTP 401）',
        kind: MangaServerErrorKind.unauthorized,
        statusCode: 401,
      );
    }
    if (statusCode == 403) {
      return const MangaServerException(
        'Komga 拒绝访问：当前账号无权访问该资源（HTTP 403）',
        kind: MangaServerErrorKind.forbidden,
        statusCode: 403,
      );
    }
    if (statusCode == 404) {
      return const MangaServerException(
        '未找到请求的 Komga 接口或资源（HTTP 404），请确认服务器地址是否正确',
        kind: MangaServerErrorKind.notFound,
        statusCode: 404,
      );
    }
    if (statusCode >= 500) {
      return MangaServerException(
        'Komga 服务器内部错误（HTTP $statusCode）',
        kind: MangaServerErrorKind.serverError,
        statusCode: statusCode,
      );
    }
    return MangaServerException(
      'Komga 服务器返回异常状态（HTTP $statusCode）',
      kind: MangaServerErrorKind.serverError,
      statusCode: statusCode,
    );
  }
}

/// Shared DioException -> [MangaServerException] mapper for Komga and Kavita.
MangaServerException mapMangaServerDioException(
  DioException error, {
  required MangaServerType serverType,
  required bool allowInsecureTls,
}) {
  final label = serverType.displayName;
  switch (error.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.transformTimeout:
      return MangaServerException(
        '连接 $label 服务器超时，请检查网络或服务器状态',
        kind: MangaServerErrorKind.timeout,
        cause: error,
      );
    case DioExceptionType.badCertificate:
      return MangaServerException(
        allowInsecureTls
            ? '$label TLS 握手失败，请检查 HTTPS 配置'
            : '$label TLS 证书校验失败（如使用自签证书，可在服务器设置中开启「允许不安全 TLS」）',
        kind: MangaServerErrorKind.tlsCertificate,
        cause: error,
      );
    case DioExceptionType.badResponse:
      final status = error.response?.statusCode ?? 0;
      if (status == 401) {
        return MangaServerException(
          '$label 认证失败，请检查凭据是否有效（HTTP 401）',
          kind: MangaServerErrorKind.unauthorized,
          statusCode: status,
          cause: error,
        );
      }
      if (status == 403) {
        return MangaServerException(
          '$label 拒绝访问（HTTP 403）',
          kind: MangaServerErrorKind.forbidden,
          statusCode: status,
          cause: error,
        );
      }
      return MangaServerException(
        '$label 服务器响应异常（HTTP $status）',
        kind: MangaServerErrorKind.serverError,
        statusCode: status,
        cause: error,
      );
    case DioExceptionType.cancel:
      return MangaServerException(
        '$label 请求已取消',
        kind: MangaServerErrorKind.network,
        cause: error,
      );
    case DioExceptionType.connectionError:
    case DioExceptionType.unknown:
      final inner = error.error;
      if (inner is HandshakeException ||
          inner is TlsException ||
          inner is CertificateException) {
        return MangaServerException(
          allowInsecureTls
              ? '$label TLS 握手失败，请检查 HTTPS 配置'
              : '$label TLS 证书校验失败（如使用自签证书，可在服务器设置中开启「允许不安全 TLS」）',
          kind: MangaServerErrorKind.tlsCertificate,
          cause: inner,
        );
      }
      if (inner is SocketException) {
        final combined =
            '${inner.message} ${inner.osError?.message ?? ''}'.toLowerCase();
        if (combined.contains('refused') || combined.contains('拒绝')) {
          return MangaServerException(
            '无法连接 $label 服务器（连接被拒绝），请确认服务已启动且端口正确',
            kind: MangaServerErrorKind.network,
            cause: inner,
          );
        }
        if (combined.contains('failed host lookup') ||
            combined.contains('no address associated') ||
            combined.contains('name or service not known')) {
          return MangaServerException(
            '无法解析 $label 服务器域名，请检查地址与网络连接',
            kind: MangaServerErrorKind.network,
            cause: inner,
          );
        }
        return MangaServerException(
          '网络不可达，无法连接到 $label 服务器',
          kind: MangaServerErrorKind.network,
          cause: inner,
        );
      }
      final text = (error.message ?? inner?.toString() ?? '').toLowerCase();
      if (text.contains('certificate') ||
          text.contains('handshake') ||
          text.contains('tls')) {
        return MangaServerException(
          allowInsecureTls
              ? '$label TLS 握手失败，请检查 HTTPS 配置'
              : '$label TLS 证书校验失败（如使用自签证书，可在服务器设置中开启「允许不安全 TLS」）',
          kind: MangaServerErrorKind.tlsCertificate,
          cause: error,
        );
      }
      return MangaServerException(
        '无法连接到 $label 服务器，请检查网络与服务器地址',
        kind: MangaServerErrorKind.network,
        cause: error,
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
