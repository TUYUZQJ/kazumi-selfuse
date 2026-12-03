import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kazumi/modules/manga/manga_models.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/manga/manga_reader_page.dart';
import 'package:kazumi/pages/manga/manga_route_args.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/repositories/manga_repository.dart';
import 'package:kazumi/services/manga/manga_archive_service.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';
import 'package:kazumi/services/manga_server/remote_manga_image_provider.dart';
import 'package:kazumi/services/manga_server/remote_manga_reader_repository.dart';

/// Bridge page (`/manga-servers/reader`) that fetches Komga `/pages` or
/// Kavita page descriptors, reconciles local vs remote reading progress, and
/// renders the book/chapter inside Kazumi's unmodified `MangaReaderPage`.
class MangaServerReaderPage extends StatefulWidget {
  const MangaServerReaderPage({
    super.key,
    required this.args,
    required this.mangaServerService,
    required this.localMangaRepository,
    required this.archiveService,
  });

  final MangaServerReaderRouteArgs args;
  final MangaServerService mangaServerService;
  final IMangaRepository localMangaRepository;
  final MangaArchiveService archiveService;

  @override
  State<MangaServerReaderPage> createState() => _MangaServerReaderPageState();
}

class _MangaServerReaderPageState extends State<MangaServerReaderPage> {
  static const Color _canvasBackgroundColor = Color(0xFF0B0B0E);

  bool _loading = true;
  String? _errorMessage;

  MangaItem? _mangaItem;
  int _initialChapterIndex = 0;
  int _initialPageIndex = 0;
  RemoteMangaImageCacheScope? _cacheScope;
  RemoteMangaReaderRepository? _remoteRepository;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_prepareReader());
  }

  @override
  void dispose() {
    _remoteRepository?.dispose();
    _remoteRepository = null;
    _cacheScope?.releaseAll();
    _cacheScope = null;
    super.dispose();
  }

  Future<void> _prepareReader() async {
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    final chapters = widget.args.chapters;
    if (chapters.isEmpty) {
      setState(() {
        _loading = false;
        _errorMessage = '当前系列暂无可阅读章节';
      });
      return;
    }

    final targetIndex = widget.args.initialChapterIndex.clamp(
      0,
      chapters.length - 1,
    );
    final targetChapter = chapters[targetIndex];
    final config = widget.mangaServerService.getConfig(widget.args.serverId);
    if (config == null) {
      setState(() {
        _loading = false;
        _errorMessage = '漫画服务器配置不存在，请返回检查设置';
      });
      return;
    }

    try {
      final fetched = await widget.mangaServerService.fetchChapterPages(
        widget.args.serverId,
        targetChapter,
      );
      if (!mounted || generation != _loadGeneration) return;

      if (fetched.pages.isEmpty) {
        setState(() {
          _loading = false;
          _errorMessage = '当前章节没有可渲染的图片页面（可能为空或非图片格式）';
        });
        return;
      }

      final updatedChapters = List<MangaServerChapter>.of(chapters);
      updatedChapters[targetIndex] = fetched.latestChapter;

      int initialPage = 0;
      if (!widget.args.startFromBeginning) {
        final resolution =
            await widget.mangaServerService.reconcileChapterProgress(
          widget.args.serverId,
          fetched.latestChapter,
        );
        if (!mounted || generation != _loadGeneration) return;
        // If already marked completed and user re-opens, start at page 0 so
        // they can re-read naturally; otherwise resume from reconciled page.
        initialPage = resolution.completed &&
                resolution.pageIndex >= fetched.pages.length - 1
            ? 0
            : resolution.pageIndex.clamp(0, fetched.pages.length - 1);
      }

      final pageUrlById = <String, String>{};
      final mangaChapters = <MangaChapter>[];

      for (var i = 0; i < updatedChapters.length; i++) {
        final ch = updatedChapters[i];
        final pages = i == targetIndex
            ? fetched.pages
            : widget.mangaServerService.buildSiblingChapterPages(
                widget.args.serverId,
                ch,
              );
        final pageSources = <MangaPageSource>[];
        for (final page in pages) {
          final pageId = 'remote:${widget.args.serverId}:${ch.id}:${page.index}';
          pageUrlById[pageId] = page.imageUrl;
          pageSources.add(
            MangaPageSource(
              id: pageId,
              displayName: page.displayName,
              filePath: page.imageUrl,
            ),
          );
        }
        mangaChapters.add(
          MangaChapter(
            id: ch.id,
            title: ch.title,
            index: i,
            sourceType: MangaSourceType.folder,
            pages: pageSources,
          ),
        );
      }

      final remotePathKey =
          'remote_manga/${widget.args.serverId}/${widget.args.series.id}';
      final mangaItem = MangaItem(
        id: remotePathKey,
        title: widget.args.series.title,
        path: remotePathKey,
        sourceType: MangaSourceType.folder,
        chapters: mangaChapters,
      );

      _remoteRepository?.dispose();
      _cacheScope?.releaseAll();

      final remoteRepo = RemoteMangaReaderRepository(
        serverId: widget.args.serverId,
        chapters: updatedChapters,
        service: widget.mangaServerService,
        delegate: widget.localMangaRepository,
      );
      final cacheScope = RemoteMangaImageCacheScope(
        serverId: widget.args.serverId,
        allowInsecureTls: config.allowInsecureTls,
        service: widget.mangaServerService,
        pageUrlById: pageUrlById,
      );

      setState(() {
        _mangaItem = mangaItem;
        _initialChapterIndex = targetIndex;
        _initialPageIndex = initialPage;
        _remoteRepository = remoteRepo;
        _cacheScope = cacheScope;
        _loading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _errorMessage = e is MangaServerException
            ? e.message
            : '获取页面列表失败，请检查网络连接后重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final manga = _mangaItem;
    final repo = _remoteRepository;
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
          startFromBeginning: widget.args.startFromBeginning,
        ),
        repository: repo,
        archiveService: widget.archiveService,
        cacheScope: scope,
      );
    }

    final theme = Theme.of(context);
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
                        widget.args.series.title,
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
                            '正在加载漫画页面…',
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
                              Icons.cloud_off_rounded,
                              size: 48,
                              color: theme.colorScheme.error,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '无法打开阅读器',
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
