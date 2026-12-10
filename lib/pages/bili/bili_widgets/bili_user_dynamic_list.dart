// B 站指定用户的空间动态列表组件（支持游标分页、去重、触底自动加载与四态展示）。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_dynamic_card.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_video_card.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:kazumi/services/bili/bili_user_dynamic.dart';

/// 嵌入用户主页「动态」标签页（也可独立展示）的 B 站用户动态列表。
class BiliUserDynamicList extends StatefulWidget {
  const BiliUserDynamicList({
    super.key,
    required this.hostMid,
    this.dynamicService,
    this.isLoggedIn = true,
    this.onOpenLogin,
    this.onOpenVideo,
    this.onOpenUser,
    this.autoLoad = true,
    this.refreshSignal = 0,
  });

  final int hostMid;
  final BiliUserDynamicService? dynamicService;
  final bool isLoggedIn;
  final VoidCallback? onOpenLogin;
  final ValueChanged<BiliVideoSummary>? onOpenVideo;
  final BiliDynamicAuthorTapCallback? onOpenUser;
  final bool autoLoad;

  /// 外部刷新信号（递增时触发重新拉取第一页）。
  final int refreshSignal;

  @override
  State<BiliUserDynamicList> createState() => _BiliUserDynamicListState();
}

class _BiliUserDynamicListState extends State<BiliUserDynamicList>
    with AutomaticKeepAliveClientMixin {
  static const int _maxConsecutiveDuplicatePages = 2;

  @override
  bool get wantKeepAlive => true;

  final ScrollController _scrollController = ScrollController();
  final List<BiliDynamicEntry> _items = <BiliDynamicEntry>[];
  final Set<String> _seenIds = <String>{};
  final Set<String> _usedOffsets = <String>{};

  BiliUserDynamicService? _resolvedService;
  CancelToken? _cancelToken;
  String? _nextOffset;
  bool _hasMore = false;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _autoLoadPaused = false;
  NetworkFailure? _error;
  NetworkFailure? _loadMoreError;

  static T? _tryInject<T extends Object>() {
    try {
      return inject<T>();
    } catch (_) {
      return null;
    }
  }

  BiliUserDynamicService? _resolveService() {
    if (widget.dynamicService != null) {
      return widget.dynamicService;
    }
    if (_resolvedService != null) {
      return _resolvedService;
    }
    final direct = _tryInject<BiliUserDynamicService>();
    if (direct != null) {
      _resolvedService = direct;
      return direct;
    }
    final client = _tryInject<BiliClient>();
    if (client != null) {
      final created = BiliUserDynamicService(client);
      _resolvedService = created;
      return created;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.autoLoad) {
      _isLoading = true;
      unawaited(_fetchPage(refresh: true, fromInitState: true));
    }
  }

  @override
  void didUpdateWidget(covariant BiliUserDynamicList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final serviceChanged = oldWidget.dynamicService != widget.dynamicService;
    if (serviceChanged) {
      _resolvedService = null;
    }
    if (oldWidget.hostMid != widget.hostMid || serviceChanged) {
      _resetAndReload();
      return;
    }
    if (oldWidget.refreshSignal != widget.refreshSignal ||
        (!oldWidget.isLoggedIn && widget.isLoggedIn && _error != null)) {
      unawaited(_fetchPage(refresh: true, force: true));
    }
  }

  @override
  void dispose() {
    _cancelRequest();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _cancelRequest() {
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel('superseded');
    }
    _cancelToken = null;
  }

  void _resetAndReload() {
    _cancelRequest();
    setState(() {
      _items.clear();
      _seenIds.clear();
      _usedOffsets.clear();
      _nextOffset = null;
      _hasMore = false;
      _isLoading = false;
      _isLoadingMore = false;
      _autoLoadPaused = false;
      _error = null;
      _loadMoreError = null;
    });
    if (widget.autoLoad) {
      unawaited(_fetchPage(refresh: true, force: true));
    }
  }

  void _onScroll() {
    if (_autoLoadPaused || !_scrollController.hasClients) {
      return;
    }
    if (!_hasMore || _isLoading || _isLoadingMore) {
      return;
    }
    if (_scrollController.position.extentAfter <= 240) {
      unawaited(_fetchPage(refresh: false));
    }
  }

  Future<void> _fetchPage({
    required bool refresh,
    bool force = false,
    bool fromInitState = false,
  }) async {
    if (refresh && _isLoading && !force && !fromInitState) {
      return;
    }
    if (!refresh && (_isLoading || _isLoadingMore || !_hasMore)) {
      return;
    }

    if (refresh) {
      _cancelRequest();
    }
    final token = CancelToken();
    _cancelToken = token;

    if (!fromInitState) {
      setState(() {
        if (refresh) {
          _isLoading = true;
          _isLoadingMore = false;
          _error = null;
          _loadMoreError = null;
          _autoLoadPaused = false;
        } else {
          _isLoadingMore = true;
          _loadMoreError = null;
        }
      });
    }

    final service = _resolveService();
    if (service == null) {
      if (fromInitState) {
        await Future<void>.value();
      }
      if (!mounted || token.isCancelled || !identical(_cancelToken, token)) {
        return;
      }
      const failure = NetworkFailure(
        kind: NetworkFailureKind.unknown,
        message: 'B 站动态服务未初始化',
      );
      setState(() {
        _isLoading = false;
        _isLoadingMore = false;
        if (refresh) {
          _error = failure;
        } else {
          _loadMoreError = failure;
          _autoLoadPaused = true;
        }
      });
      return;
    }

    try {
      final appendedItems = <BiliDynamicEntry>[];
      final seenIds = refresh ? <String>{} : Set<String>.of(_seenIds);
      final usedOffsets = refresh ? <String>{} : Set<String>.of(_usedOffsets);
      var cursor = refresh ? null : _nextOffset;
      String? nextCursor;
      var hasMore = false;
      var skippedDuplicatePages = 0;

      while (true) {
        final page = await service.fetchUserDynamics(
          hostMid: widget.hostMid,
          offset: cursor,
          cancelToken: token,
        );
        if (!mounted || token.isCancelled || !identical(_cancelToken, token)) {
          return;
        }

        var addedThisPage = 0;
        for (final entry in page.items) {
          if (entry.id.isEmpty || seenIds.add(entry.id)) {
            appendedItems.add(entry);
            addedThisPage++;
          }
        }

        final candidate = page.next;
        final canAdvance =
            candidate != null &&
            candidate.isNotEmpty &&
            usedOffsets.add(candidate);
        if (canAdvance) {
          nextCursor = candidate;
          hasMore = true;
        } else {
          nextCursor = null;
          hasMore = false;
        }

        // 若单页全为重复条目且游标可推进，则继续尝试下一页，防止用户点击「加载更多」无变化。
        if (!refresh &&
            addedThisPage == 0 &&
            canAdvance &&
            skippedDuplicatePages < _maxConsecutiveDuplicatePages) {
          skippedDuplicatePages++;
          cursor = candidate;
          continue;
        }
        break;
      }

      if (!mounted || token.isCancelled || !identical(_cancelToken, token)) {
        return;
      }

      setState(() {
        if (refresh) {
          _items
            ..clear()
            ..addAll(appendedItems);
          _seenIds
            ..clear()
            ..addAll(seenIds);
          _usedOffsets
            ..clear()
            ..addAll(usedOffsets);
        } else {
          _items.addAll(appendedItems);
          _seenIds.addAll(seenIds);
          _usedOffsets.addAll(usedOffsets);
        }
        _nextOffset = nextCursor;
        _hasMore = hasMore;
        _isLoading = false;
        _isLoadingMore = false;
        _autoLoadPaused = false;
        _error = null;
        _loadMoreError = null;
      });
    } catch (error) {
      if (!mounted || token.isCancelled || !identical(_cancelToken, token)) {
        return;
      }
      if (error is BiliException && error.kind == BiliErrorKind.cancelled) {
        return;
      }
      final failure = biliErrorToNetworkFailure(error);
      if (failure.kind == NetworkFailureKind.cancelled) {
        return;
      }
      setState(() {
        _isLoading = false;
        _isLoadingMore = false;
        if (refresh) {
          _error = failure;
        } else {
          _loadMoreError = failure;
          _autoLoadPaused = true;
        }
      });
    }
  }

  bool _shouldSuggestLogin(NetworkFailure failure) {
    return !widget.isLoggedIn &&
        (failure.kind == NetworkFailureKind.unauthorized ||
            failure.kind == NetworkFailureKind.forbidden ||
            failure.kind == NetworkFailureKind.rateLimited);
  }

  void _handleOpenLogin() {
    final callback = widget.onOpenLogin;
    if (callback != null) {
      callback();
      return;
    }
    try {
      context.pushNamed('/bili/login');
    } catch (_) {}
  }

  Widget _buildFooter(BuildContext context) {
    if (_isLoadingMore) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
        child: NetworkFailureBanner(
          failure: _loadMoreError!,
          scope: NetworkFailureScope.bili,
          onRetry: () {
            _autoLoadPaused = false;
            unawaited(_fetchPage(refresh: false));
          },
        ),
      );
    }
    if (_hasMore) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: TextButton(
            key: const ValueKey<String>('bili_user_dynamic_load_more'),
            onPressed: () => unawaited(_fetchPage(refresh: false)),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          '没有更多动态了',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (_isLoading && _items.isEmpty) {
      return const BiliListSkeleton(
        key: ValueKey<String>('bili_user_dynamic_skeleton'),
      );
    }

    if (_error != null && _items.isEmpty) {
      return NetworkFailureView(
        key: const ValueKey<String>('bili_user_dynamic_error'),
        failure: _error!,
        scope: NetworkFailureScope.bili,
        onRetry: () => unawaited(_fetchPage(refresh: true, force: true)),
        actions: [
          if (_shouldSuggestLogin(_error!))
            StateActionButton.tonal(
              key: const ValueKey<String>('bili_user_dynamic_login_btn'),
              onPressed: _handleOpenLogin,
              text: '扫码登录',
              icon: Icons.qr_code_scanner_rounded,
            ),
        ],
      );
    }

    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _fetchPage(refresh: true),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final minHeight =
                constraints.maxHeight.isFinite && constraints.maxHeight > 0
                ? constraints.maxHeight
                : MediaQuery.sizeOf(context).height * 0.5;
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: minHeight,
                  child: NetworkEmptyState(
                    key: const ValueKey<String>('bili_user_dynamic_empty'),
                    icon: Icons.dynamic_feed_outlined,
                    title: '暂无动态',
                    hint: '该用户暂时还没有公开动态，下拉或点击刷新试试。',
                    actions: [
                      StateActionButton(
                        onPressed: () => unawaited(_fetchPage(refresh: true)),
                        text: '刷新',
                        icon: Icons.refresh_rounded,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    final hasRefreshBanner = _error != null;
    final itemCount = (hasRefreshBanner ? 1 : 0) + _items.length + 1;

    return RefreshIndicator(
      onRefresh: () => _fetchPage(refresh: true),
      child: ListView.builder(
        key: const ValueKey<String>('bili_user_dynamic_list_view'),
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(top: 4, bottom: 20),
        itemCount: itemCount,
        itemBuilder: (context, index) {
          if (hasRefreshBanner && index == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: NetworkFailureBanner(
                failure: _error!,
                scope: NetworkFailureScope.bili,
                onRetry: () => unawaited(_fetchPage(refresh: true, force: true)),
              ),
            );
          }
          final itemIndex = hasRefreshBanner ? index - 1 : index;
          if (itemIndex == _items.length) {
            return _buildFooter(context);
          }
          final entry = _items[itemIndex];
          return BiliDynamicCard(
            entry: entry,
            onAuthorTap: widget.onOpenUser,
            onVideoTap: widget.onOpenVideo,
          );
        },
      ),
    );
  }
}
