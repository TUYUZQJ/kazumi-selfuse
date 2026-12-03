import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/manga_server/manga_server_cover_image.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/services/manga_server/manga_server_exception.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Reusable manga server library browser embedded both in `MediaLibraryPage`
/// (under the「远程漫画」segment) and in standalone `MangaServerLibraryPage`.
///
/// Supports multiple Komga/Kavita servers, library filtering, server-side
/// search, sorting by recently updated (default) or title, cover grid with
/// pagination, and clear offline / auth / TLS error recovery UI.
class LibraryMangaServerView extends StatefulWidget {
  const LibraryMangaServerView({
    super.key,
    required this.mangaServerService,
    this.initialServerId,
    this.isActive = true,
    this.onLoadingChanged,
  });

  final MangaServerService mangaServerService;
  final String? initialServerId;
  final bool isActive;
  final ValueChanged<bool>? onLoadingChanged;

  @override
  State<LibraryMangaServerView> createState() => LibraryMangaServerViewState();
}

class LibraryMangaServerViewState extends State<LibraryMangaServerView> {
  static const int _pageSize = 40;
  static const Duration _searchDebounce = Duration(milliseconds: 350);

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  String? _selectedServerId;
  String? _selectedLibraryId;
  MangaServerSortOrder _sortOrder = MangaServerSortOrder.recentlyUpdated;
  String _activeSearchQuery = '';

  List<MangaServerLibrary> _libraries = const <MangaServerLibrary>[];
  List<MangaServerSeries> _series = const <MangaServerSeries>[];
  bool _hasMore = false;
  int _nextPage = 0;

  bool _loading = false;
  bool _loadingMore = false;
  String? _errorMessage;
  MangaServerErrorKind? _errorKind;
  bool _hasLoadedForCurrentServer = false;

  int _requestGeneration = 0;
  Timer? _searchTimer;
  String _lastProfileSignature = '';

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    widget.mangaServerService.addListener(_onServiceChanged);
    widget.mangaServerService.progressRevision.addListener(_onProgressChanged);
    _syncSelectedServer();
    _lastProfileSignature = _computeSelectedServerSignature();
    if (widget.isActive && _selectedServerId != null) {
      unawaited(refresh(force: true));
    }
  }

  @override
  void didUpdateWidget(covariant LibraryMangaServerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mangaServerService != widget.mangaServerService) {
      oldWidget.mangaServerService.removeListener(_onServiceChanged);
      oldWidget.mangaServerService.progressRevision.removeListener(
        _onProgressChanged,
      );
      widget.mangaServerService.addListener(_onServiceChanged);
      widget.mangaServerService.progressRevision.addListener(
        _onProgressChanged,
      );
      _syncSelectedServer();
      _lastProfileSignature = _computeSelectedServerSignature();
    }
    if (widget.initialServerId != oldWidget.initialServerId &&
        widget.initialServerId != null &&
        widget.initialServerId!.isNotEmpty) {
      _selectServer(widget.initialServerId!);
    } else if (widget.isActive &&
        !oldWidget.isActive &&
        !_hasLoadedForCurrentServer &&
        _selectedServerId != null) {
      unawaited(refresh(force: true));
    }
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    widget.mangaServerService.removeListener(_onServiceChanged);
    widget.mangaServerService.progressRevision.removeListener(
      _onProgressChanged,
    );
    super.dispose();
  }

  void openSettings() {
    unawaited(context.pushNamed('/settings/manga-servers'));
  }

  void openAddServer() {
    unawaited(
      context.pushNamed(
        '/settings/manga-servers/editor',
        arguments: const MangaServerEditorRouteArgs(),
      ),
    );
  }

  void _openEditSelectedServer() {
    final id = _selectedServerId;
    if (id == null || id.isEmpty) {
      openSettings();
      return;
    }
    unawaited(
      context.pushNamed(
        '/settings/manga-servers/editor',
        arguments: MangaServerEditorRouteArgs(serverId: id),
      ),
    );
  }

  void _syncSelectedServer() {
    final profiles = widget.mangaServerService.loadProfiles();
    if (profiles.isEmpty) {
      _selectedServerId = null;
      return;
    }
    final requested = widget.initialServerId?.trim();
    if (_selectedServerId == null &&
        requested != null &&
        requested.isNotEmpty &&
        profiles.any((p) => p.id == requested)) {
      _selectedServerId = requested;
      return;
    }
    if (_selectedServerId == null ||
        !profiles.any((p) => p.id == _selectedServerId)) {
      _selectedServerId = profiles.first.id;
    }
  }

  String _computeSelectedServerSignature() {
    final id = _selectedServerId;
    if (id == null) return '';
    final config = widget.mangaServerService.getConfig(id);
    if (config == null) return '';
    return '${config.profile.id}|${config.profile.type.storageValue}|'
        '${config.profile.serverUrls.join(",")}|'
        '${config.profile.authMode.storageValue}|'
        '${config.profile.allowInsecureTls}|'
        '${config.credentials.username}|${config.credentials.password.length}|'
        '${config.credentials.apiKey.length}';
  }

  void _onServiceChanged() {
    if (!mounted) return;
    final previousId = _selectedServerId;
    _syncSelectedServer();
    final nextSignature = _computeSelectedServerSignature();
    final changed =
        previousId != _selectedServerId || nextSignature != _lastProfileSignature;
    _lastProfileSignature = nextSignature;

    if (_selectedServerId == null) {
      _requestGeneration++;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _errorMessage = null;
        _errorKind = null;
        _libraries = const <MangaServerLibrary>[];
        _series = const <MangaServerSeries>[];
        _selectedLibraryId = null;
        _hasMore = false;
        _nextPage = 0;
        _hasLoadedForCurrentServer = false;
      });
      widget.onLoadingChanged?.call(false);
      return;
    }

    if (changed && widget.isActive) {
      setState(() {
        _selectedLibraryId = null;
        _series = const <MangaServerSeries>[];
        _libraries = const <MangaServerLibrary>[];
        _hasLoadedForCurrentServer = false;
      });
      unawaited(refresh(force: true));
    } else {
      setState(() {});
    }
  }

  void _onProgressChanged() {
    if (!mounted || !widget.isActive || _selectedServerId == null) return;
    if (_series.isEmpty || _loading) return;
    unawaited(_loadSeriesPage(reset: true, silent: true));
  }

  void _selectServer(String serverId) {
    if (_selectedServerId == serverId) return;
    setState(() {
      _selectedServerId = serverId;
      _selectedLibraryId = null;
      _libraries = const <MangaServerLibrary>[];
      _series = const <MangaServerSeries>[];
      _errorMessage = null;
      _errorKind = null;
      _hasMore = false;
      _nextPage = 0;
      _hasLoadedForCurrentServer = false;
    });
    _lastProfileSignature = _computeSelectedServerSignature();
    unawaited(refresh(force: true));
  }

  void _setLoading(bool value) {
    if (_loading == value) return;
    _loading = value;
    widget.onLoadingChanged?.call(value);
  }

  Future<void> refresh({bool force = false}) async {
    final serverId = _selectedServerId;
    if (serverId == null) return;
    if (_loading && !force) return;

    final generation = ++_requestGeneration;
    setState(() {
      _setLoading(true);
      _loadingMore = false;
      if (_series.isEmpty) {
        _errorMessage = null;
        _errorKind = null;
      }
    });

    try {
      final libraries = await widget.mangaServerService.fetchLibraries(
        serverId,
        probeFirst: true,
      );
      if (!mounted || generation != _requestGeneration) return;

      final validLibrary = _selectedLibraryId != null &&
          libraries.any((l) => l.id == _selectedLibraryId);
      final targetLibraryId = validLibrary ? _selectedLibraryId : null;

      final pageResult = await widget.mangaServerService.fetchSeries(
        serverId,
        libraryId: targetLibraryId,
        searchQuery: _activeSearchQuery,
        sortOrder: _sortOrder,
        page: 0,
        size: _pageSize,
      );
      if (!mounted || generation != _requestGeneration) return;

      setState(() {
        _libraries = libraries;
        _selectedLibraryId = targetLibraryId;
        _series = pageResult.items;
        _hasMore = pageResult.hasMore;
        _nextPage = 1;
        _errorMessage = null;
        _errorKind = null;
        _hasLoadedForCurrentServer = true;
        _setLoading(false);
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      final kind = e is MangaServerException
          ? e.kind
          : MangaServerErrorKind.unknown;
      final message = e is MangaServerException
          ? e.message
          : '加载漫画书库失败，请检查网络连接或服务器状态';
      setState(() {
        _errorMessage = message;
        _errorKind = kind;
        _hasLoadedForCurrentServer = true;
        _setLoading(false);
      });
    }
  }

  Future<void> _loadSeriesPage({
    required bool reset,
    bool silent = false,
  }) async {
    final serverId = _selectedServerId;
    if (serverId == null) return;
    if (!reset && (_loading || _loadingMore || !_hasMore)) return;

    final generation = reset ? ++_requestGeneration : _requestGeneration;
    final pageToFetch = reset ? 0 : _nextPage;

    if (reset) {
      if (!silent) {
        setState(() {
          _setLoading(true);
          _loadingMore = false;
          _errorMessage = null;
          _errorKind = null;
        });
      }
    } else {
      setState(() {
        _loadingMore = true;
      });
    }

    try {
      final pageResult = await widget.mangaServerService.fetchSeries(
        serverId,
        libraryId: _selectedLibraryId,
        searchQuery: _activeSearchQuery,
        sortOrder: _sortOrder,
        page: pageToFetch,
        size: _pageSize,
      );
      if (!mounted || generation != _requestGeneration) return;

      final merged = reset
          ? pageResult.items
          : <MangaServerSeries>[..._series, ...pageResult.items];
      setState(() {
        _series = List<MangaServerSeries>.unmodifiable(merged);
        _hasMore = pageResult.hasMore;
        _nextPage = pageToFetch + 1;
        _errorMessage = null;
        _errorKind = null;
        _loadingMore = false;
        _setLoading(false);
      });
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      final kind = e is MangaServerException
          ? e.kind
          : MangaServerErrorKind.unknown;
      final message = e is MangaServerException
          ? e.message
          : '加载系列列表失败，请检查网络连接或服务器状态';
      setState(() {
        _errorMessage = message;
        _errorKind = kind;
        _loadingMore = false;
        _setLoading(false);
      });
    }
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore) return;
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 360) {
      unawaited(_loadSeriesPage(reset: false));
    }
  }

  void _onSearchChanged(String raw) {
    _searchTimer?.cancel();
    _searchTimer = Timer(_searchDebounce, () {
      if (!mounted) return;
      final trimmed = raw.trim();
      if (trimmed == _activeSearchQuery) return;
      setState(() => _activeSearchQuery = trimmed);
      unawaited(_loadSeriesPage(reset: true));
    });
  }

  void _submitSearch(String raw) {
    _searchTimer?.cancel();
    final trimmed = raw.trim();
    if (trimmed == _activeSearchQuery && _series.isNotEmpty) return;
    setState(() => _activeSearchQuery = trimmed);
    unawaited(_loadSeriesPage(reset: true));
  }

  void _clearSearch() {
    _searchTimer?.cancel();
    _searchController.clear();
    if (_activeSearchQuery.isEmpty) return;
    setState(() => _activeSearchQuery = '');
    unawaited(_loadSeriesPage(reset: true));
  }

  void _toggleSortOrder(MangaServerSortOrder next) {
    if (_sortOrder == next) return;
    setState(() => _sortOrder = next);
    unawaited(_loadSeriesPage(reset: true));
  }

  void _selectLibrary(String? libraryId) {
    if (_selectedLibraryId == libraryId) return;
    setState(() => _selectedLibraryId = libraryId);
    unawaited(_loadSeriesPage(reset: true));
  }

  Future<void> _openSeries(MangaServerSeries series) async {
    final serverId = _selectedServerId;
    if (serverId == null) return;
    await context.pushNamed(
      '/manga-servers/series',
      arguments: MangaServerSeriesRouteArgs(
        serverId: serverId,
        series: series,
      ),
    );
    if (!mounted) return;
    unawaited(_loadSeriesPage(reset: true, silent: true));
  }

  @override
  Widget build(BuildContext context) {
    final profiles = widget.mangaServerService.loadProfiles();
    if (profiles.isEmpty) {
      return SafeArea(
        top: false,
        child: GeneralEmptyState(
          icon: Icons.library_books_outlined,
          title: '尚未添加漫画服务器',
          actions: [
            StateActionButton(
              text: '添加漫画服务器',
              icon: Icons.add_rounded,
              onPressed: openAddServer,
            ),
            StateActionButton.tonal(
              text: '服务器管理',
              icon: Icons.settings_outlined,
              onPressed: openSettings,
            ),
          ],
        ),
      );
    }

    final selectedProfile = _selectedServerId != null
        ? widget.mangaServerService.getProfileById(_selectedServerId!)
        : profiles.first;
    final activeProfile = selectedProfile ?? profiles.first;
    final imageHeaders =
        widget.mangaServerService.buildImageHeaders(activeProfile.id);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 600;
        final horizontalInset = isCompact ? 12.0 : 20.0;
        final contentWidth = math.max(
          0.0,
          constraints.maxWidth - horizontalInset * 2,
        );
        final int crossAxisCount;
        if (constraints.maxWidth < 600) {
          crossAxisCount = 3;
        } else if (constraints.maxWidth < 840) {
          crossAxisCount = (contentWidth / 156).floor().clamp(4, 5);
        } else {
          crossAxisCount = (contentWidth / 160).floor().clamp(5, 7);
        }
        final crossAxisSpacing = isCompact ? 10.0 : 12.0;
        final mainAxisSpacing = isCompact ? 12.0 : 14.0;
        final tileWidth = math.max(
          1.0,
          (contentWidth - crossAxisSpacing * (crossAxisCount - 1)) /
              crossAxisCount,
        );
        final textScaler = MediaQuery.textScalerOf(context);
        final mainAxisExtent =
            tileWidth / (2 / 3) + 17.0 + textScaler.scale(52.0);
        final bottomInset = 24 + MediaQuery.paddingOf(context).bottom;

        return RefreshIndicator(
          onRefresh: () => refresh(force: true),
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalInset,
                  6,
                  horizontalInset,
                  8,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      if (profiles.length > 1)
                        _buildServerSwitcher(context, profiles, activeProfile),
                      _buildSearchAndSortBar(context, activeProfile),
                      if (_libraries.length > 1)
                        _buildLibraryChipBar(context),
                      if (_errorMessage != null && _series.isNotEmpty)
                        _buildStaleErrorBanner(context, _errorMessage!),
                    ],
                  ),
                ),
              ),
              if (_loading && _series.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const LoadingIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          '正在连接「${activeProfile.displayName}」…',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_errorMessage != null && _series.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _buildFullErrorState(context, activeProfile),
                )
              else if (_series.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: GeneralEmptyState(
                    icon: _activeSearchQuery.isNotEmpty
                        ? Icons.search_off_rounded
                        : Icons.menu_book_outlined,
                    title: _activeSearchQuery.isNotEmpty
                        ? '未找到匹配「$_activeSearchQuery」的漫画'
                        : '该书库暂无可展示的漫画系列',
                    actions: [
                      if (_activeSearchQuery.isNotEmpty)
                        StateActionButton(
                          text: '清除搜索',
                          icon: Icons.clear_rounded,
                          onPressed: _clearSearch,
                        )
                      else
                        StateActionButton(
                          text: '重新刷新',
                          icon: Icons.refresh_rounded,
                          onPressed: () => refresh(force: true),
                        ),
                    ],
                  ),
                )
              else ...[
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalInset),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: mainAxisSpacing,
                      crossAxisSpacing: crossAxisSpacing,
                      mainAxisExtent: mainAxisExtent,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _buildSeriesCard(
                        context,
                        series: _series[index],
                        profile: activeProfile,
                        headers: imageHeaders,
                        tileWidth: tileWidth,
                      ),
                      childCount: _series.length,
                    ),
                  ),
                ),
                if (_loadingMore)
                  const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      ),
                    ),
                  )
                else if (_hasMore)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Center(
                        child: TextButton.icon(
                          onPressed: () => _loadSeriesPage(reset: false),
                          icon: const Icon(Icons.expand_more_rounded),
                          label: const Text('加载更多'),
                        ),
                      ),
                    ),
                  ),
              ],
              SliverToBoxAdapter(child: SizedBox(height: bottomInset)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildServerSwitcher(
    BuildContext context,
    List<MangaServerProfile> profiles,
    MangaServerProfile active,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          for (final profile in profiles)
            ChoiceChip(
              avatar: Icon(
                profile.type == MangaServerType.komga
                    ? Icons.auto_stories_rounded
                    : Icons.menu_book_rounded,
                size: 16,
              ),
              label: Text('${profile.displayName} (${profile.type.displayName})'),
              selected: profile.id == active.id,
              onSelected: (selected) {
                if (selected) _selectServer(profile.id);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildSearchAndSortBar(
    BuildContext context,
    MangaServerProfile activeProfile,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final endpointHost =
        Uri.tryParse(activeProfile.effectiveServerUrl)?.authority ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onChanged: _onSearchChanged,
                onSubmitted: _submitSearch,
                decoration: InputDecoration(
                  hintText: '搜索「${activeProfile.displayName}」中的漫画…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _searchController.text.isNotEmpty ||
                          _activeSearchQuery.isNotEmpty
                      ? IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: _clearSearch,
                        )
                      : null,
                  isDense: true,
                  filled: true,
                  fillColor: colors.surfaceContainerLow,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<MangaServerSortOrder>(
              tooltip: '排序方式',
              initialValue: _sortOrder,
              onSelected: _toggleSortOrder,
              itemBuilder: (context) => [
                for (final order in MangaServerSortOrder.values)
                  PopupMenuItem<MangaServerSortOrder>(
                    value: order,
                    child: Row(
                      children: [
                        Icon(
                          order == _sortOrder
                              ? Icons.check_rounded
                              : Icons.sort_rounded,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Text(order.label),
                      ],
                    ),
                  ),
              ],
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.sort_rounded,
                      size: 18,
                      color: colors.onSecondaryContainer,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _sortOrder.label,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.dns_outlined, size: 14, color: colors.primary),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        <String>[
                          activeProfile.type.displayName,
                          if (endpointHost.isNotEmpty) endpointHost,
                          if (activeProfile.allowInsecureTls) '不安全 TLS',
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLibraryChipBar(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        spacing: 8,
        children: [
          ChoiceChip(
            label: const Text('全部书库'),
            selected: _selectedLibraryId == null,
            onSelected: (selected) {
              if (selected) _selectLibrary(null);
            },
          ),
          for (final lib in _libraries)
            ChoiceChip(
              label: Text(lib.name),
              selected: _selectedLibraryId == lib.id,
              onSelected: (selected) {
                if (selected) _selectLibrary(lib.id);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildFullErrorState(
    BuildContext context,
    MangaServerProfile activeProfile,
  ) {
    final isAuth = _errorKind == MangaServerErrorKind.unauthorized ||
        _errorKind == MangaServerErrorKind.forbidden;
    final isTls = _errorKind == MangaServerErrorKind.tlsCertificate;

    return GeneralErrorWidget(
      title: isAuth
          ? '认证失败或凭据已过期'
          : isTls
              ? 'TLS 证书校验失败'
              : '无法连接「${activeProfile.displayName}」',
      errMsg: _errorMessage!,
      icon: isAuth
          ? Icons.lock_outline_rounded
          : isTls
              ? Icons.gpp_bad_outlined
              : Icons.cloud_off_rounded,
      onRetry: () => refresh(force: true),
      actions: [
        StateActionButton.tonal(
          text: isAuth
              ? '修改凭据'
              : isTls
                  ? '编辑 TLS 设置'
                  : '服务器设置',
          icon: Icons.settings_outlined,
          onPressed: _openEditSelectedServer,
        ),
      ],
    );
  }

  Widget _buildStaleErrorBanner(BuildContext context, String message) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              size: 20,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: _loading ? null : () => refresh(force: true),
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSeriesCard(
    BuildContext context, {
    required MangaServerSeries series,
    required MangaServerProfile profile,
    required Map<String, String> headers,
    required double tileWidth,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final coverUrl =
        widget.mangaServerService.buildSeriesCoverUrl(profile.id, series);
    final countBadge = series.countBadgeLabel;
    final progressRatio = series.readProgressRatio;
    final updatedLabel = _formatUpdatedDate(series.lastUpdatedAt);

    return Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSeries(series),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  MangaServerCoverImage(
                    imageUrl: coverUrl,
                    headers: headers,
                    allowInsecureTls: profile.allowInsecureTls,
                    fallbackTitle: series.title,
                    fallbackIcon: Icons.menu_book_rounded,
                    cacheWidth: tileWidth,
                    cacheHeight: tileWidth * 1.5,
                    clipBehavior: Clip.none,
                  ),
                  if (countBadge.isNotEmpty)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          countBadge,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  if (series.isCompleted)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.check_rounded,
                          size: 13,
                          color: colors.onPrimary,
                        ),
                      ),
                    )
                  else if (series.serverType == MangaServerType.komga &&
                      series.booksUnreadCount > 0)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 22),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${series.booksUnreadCount}',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  if (progressRatio > 0 && progressRatio < 1.0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: progressRatio,
                        minHeight: 3,
                        backgroundColor: Colors.black.withValues(alpha: 0.35),
                        color: colors.primary,
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      series.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.22,
                      ),
                    ),
                    if (updatedLabel.isNotEmpty)
                      Text(
                        updatedLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatUpdatedDate(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
