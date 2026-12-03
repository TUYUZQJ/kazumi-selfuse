import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/pages/manga/manga_reader_page.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/pages/neosekai/neosekai_route_args.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_image_provider.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_paginator.dart';
import 'package:kazumi/services/neosekai/neosekai_manga_reader_repository.dart';
import 'package:kazumi/services/neosekai/neosekai_service.dart';

/// Bridge page (`/neosekai/manga`) that prepares a lazily paginated NeoSekai
/// manga session (fetching only a single chunk of items upfront) and renders
/// the chapter inside Kazumi's unmodified [MangaReaderPage].
class NeoSekaiMangaReaderPage extends StatefulWidget {
  const NeoSekaiMangaReaderPage({
    super.key,
    required this.args,
    required this.service,
    required this.localMangaRepository,
    required this.archiveService,
    this.enableImmersiveBars = true,
  });

  final NeoSekaiMangaReaderRouteArgs args;
  final NeoSekaiService service;
  final IMangaRepository localMangaRepository;
  final MangaArchiveService archiveService;
  final bool enableImmersiveBars;

  @override
  State<NeoSekaiMangaReaderPage> createState() =>
      _NeoSekaiMangaReaderPageState();
}

class _NeoSekaiMangaReaderPageState extends State<NeoSekaiMangaReaderPage> {
  static const Color _canvasBackgroundColor = Color(0xFF0B0B0E);

  bool _loading = true;
  IconData _errorIcon = Icons.cloud_off_rounded;
  String? _errorTitle;
  String? _errorMessage;

  MangaItem? _mangaItem;
  int _initialChapterIndex = 0;
  int _initialPageIndex = 0;
  NeoSekaiMangaImageCacheScope? _cacheScope;
  NeoSekaiMangaReaderRepository? _readerRepository;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_prepareReader(isInitial: true));
  }

  @override
  void dispose() {
    _loadGeneration++;
    _cacheScope?.releaseAll();
    _cacheScope = null;
    _readerRepository = null;
    super.dispose();
  }

  Future<void> _prepareReader({bool isInitial = false}) async {
    final generation = ++_loadGeneration;
    if (!isInitial) {
      setState(() {
        _loading = true;
        _errorIcon = Icons.cloud_off_rounded;
        _errorTitle = null;
        _errorMessage = null;
      });
    }

    final units = widget.args.units;
    if (units.isEmpty) {
      void setEmptyUnitsError() {
        _loading = false;
        _errorIcon = Icons.menu_book_outlined;
        _errorTitle = '暂无可阅读章节';
        _errorMessage = '当前作品暂无可阅读的漫画章节';
      }

      if (isInitial) {
        setEmptyUnitsError();
      } else if (mounted) {
        setState(setEmptyUnitsError);
      }
      return;
    }

    final targetIndex = widget.args.initialUnitIndex.clamp(0, units.length - 1);
    final targetUnit = units[targetIndex];

    var resumePage = 0;
    if (!widget.args.startFromBeginning) {
      final saved = widget.service.getMangaProgress(widget.args.work.id);
      if (saved != null && saved.unitId == targetUnit.id) {
        resumePage = saved.pageIndex < 0 ? 0 : saved.pageIndex;
        if (targetUnit.itemCount > 0 && resumePage >= targetUnit.itemCount) {
          resumePage = targetUnit.itemCount - 1;
        }
      }
    }

    final paginator = NeoSekaiUnitItemPaginator(
      unitId: targetUnit.id,
      service: widget.service,
      initialTotal: targetUnit.itemCount,
    );

    try {
      final total = await paginator.loadInitialChunk(startPage: resumePage);
      if (!mounted || generation != _loadGeneration) {
        paginator.clear();
        return;
      }

      if (total <= 0) {
        paginator.clear();
        setState(() {
          _loading = false;
          _errorIcon = Icons.image_not_supported_outlined;
          _errorTitle = '章节暂无页面';
          _errorMessage = '当前章节暂无可阅读的图片页面';
        });
        return;
      }

      final initialPage = resumePage.clamp(0, total - 1);
      final pageDescriptors = <String, ({int unitId, int pageIndex})>{};
      final mangaChapters = <MangaChapter>[];

      for (var i = 0; i < units.length; i++) {
        final unit = units[i];
        final count = i == targetIndex
            ? total
            : (unit.itemCount > 0 ? unit.itemCount : 1);
        final pageSources = List<MangaPageSource>.generate(
          count,
          (int idx) {
            final pageId = 'neosekai:${unit.id}:$idx';
            pageDescriptors[pageId] = (unitId: unit.id, pageIndex: idx);
            return MangaPageSource(
              id: pageId,
              displayName: '第 ${idx + 1} 页',
              filePath: 'neosekai://${unit.id}/$idx',
            );
          },
          growable: false,
        );

        final unitTitle = unit.title.trim().isNotEmpty
            ? unit.title.trim()
            : '第 ${i + 1} 话';

        mangaChapters.add(
          MangaChapter(
            id: '${unit.id}',
            title: unitTitle,
            index: i,
            sourceType: MangaSourceType.folder,
            pages: pageSources,
          ),
        );
      }

      final workTitle = widget.args.work.title.trim().isNotEmpty
          ? widget.args.work.title.trim()
          : 'NeoSekai #${widget.args.work.id}';
      final pathKey = 'neosekai/work/${widget.args.work.id}';
      final mangaItem = MangaItem(
        id: pathKey,
        title: workTitle,
        path: pathKey,
        sourceType: MangaSourceType.folder,
        chapters: mangaChapters,
      );

      final repo = NeoSekaiMangaReaderRepository(
        workId: widget.args.work.id,
        units: units,
        service: widget.service,
        delegate: widget.localMangaRepository,
      );
      final scope = NeoSekaiMangaImageCacheScope(
        service: widget.service,
        pageDescriptors: pageDescriptors,
        initialPaginators: <int, NeoSekaiUnitItemPaginator>{
          targetUnit.id: paginator,
        },
      );

      _cacheScope?.releaseAll();

      setState(() {
        _mangaItem = mangaItem;
        _initialChapterIndex = targetIndex;
        _initialPageIndex = initialPage;
        _readerRepository = repo;
        _cacheScope = scope;
        _loading = false;
        _errorTitle = null;
        _errorMessage = null;
      });
    } catch (e) {
      paginator.clear();
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      final described = _describeError(e);
      setState(() {
        _loading = false;
        _errorIcon = described.icon;
        _errorTitle = described.title;
        _errorMessage = described.message;
      });
    }
  }

  ({IconData icon, String title, String message}) _describeError(Object error) {
    if (error is NeoSekaiException) {
      switch (error.kind) {
        case NeoSekaiErrorKind.blocked403:
          return (
            icon: Icons.shield_outlined,
            title: '访问被 Cloudflare 拦截',
            message: error.message,
          );
        case NeoSekaiErrorKind.notFound404:
          return (
            icon: Icons.find_in_page_outlined,
            title: '章节不存在或已被删除',
            message: error.message,
          );
        case NeoSekaiErrorKind.timeout:
          return (
            icon: Icons.timer_off_outlined,
            title: '网络请求超时',
            message: error.message,
          );
        case NeoSekaiErrorKind.network:
          return (
            icon: Icons.wifi_off_rounded,
            title: '网络连接失败',
            message: error.message,
          );
        case NeoSekaiErrorKind.rateLimited:
          return (
            icon: Icons.speed_rounded,
            title: '请求过于频繁',
            message: error.message,
          );
        case NeoSekaiErrorKind.serverError:
          return (
            icon: Icons.dns_outlined,
            title: 'NeoSekai 服务暂时不可用',
            message: error.message,
          );
        case NeoSekaiErrorKind.urlExpired:
        case NeoSekaiErrorKind.invalidResponse:
        case NeoSekaiErrorKind.disabled:
        case NeoSekaiErrorKind.unknown:
          return (
            icon: Icons.cloud_off_rounded,
            title: '无法打开阅读器',
            message: error.message,
          );
      }
    }

    return (
      icon: Icons.cloud_off_rounded,
      title: '无法打开阅读器',
      message: '加载章节页面失败，请检查网络连接后重试',
    );
  }

  @override
  Widget build(BuildContext context) {
    final manga = _mangaItem;
    final repo = _readerRepository;
    final scope = _cacheScope;

    if (!_loading &&
        _errorMessage == null &&
        manga != null &&
        repo != null &&
        scope != null) {
      return MangaReaderPage(
        args: MangaReaderRouteArgs(
          manga: manga,
          initialChapterIndex: _initialChapterIndex,
          initialPageIndex: _initialPageIndex,
          startFromBeginning: false,
        ),
        repository: repo,
        archiveService: widget.archiveService,
        cacheScope: scope,
        enableImmersiveBars: widget.enableImmersiveBars,
      );
    }

    final theme = Theme.of(context);
    final headerTitle = widget.args.work.title.trim().isNotEmpty
        ? widget.args.work.title.trim()
        : '漫画阅读器';

    return Scaffold(
      backgroundColor: _canvasBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: Colors.black.withValues(alpha: 0.78),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: '返回',
                      icon: const Icon(
                        Icons.arrow_back_rounded,
                        color: Colors.white,
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        headerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: _loading
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: Colors.white),
                          const SizedBox(height: 16),
                          Text(
                            '正在加载章节页面…',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.white.withValues(alpha: 0.82),
                            ),
                          ),
                        ],
                      )
                    : ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 380),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _errorIcon,
                              size: 48,
                              color: theme.colorScheme.error,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _errorTitle ?? '无法打开阅读器',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _errorMessage ?? '加载失败',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: Colors.white.withValues(alpha: 0.74),
                              ),
                            ),
                            const SizedBox(height: 20),
                            Wrap(
                              spacing: 12,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: _prepareReader,
                                  icon: const Icon(
                                    Icons.refresh_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('重试'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: () => Navigator.of(context).pop(),
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('返回'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
