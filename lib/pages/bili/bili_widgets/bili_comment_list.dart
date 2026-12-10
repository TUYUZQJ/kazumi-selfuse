// B 站评论列表组件：主评论游标分页、排序切换、二级回复折叠按需展开与安全富文本渲染。
//
// 评论区展示结构参考 guozhigq/pilipala（GPL-3.0）与 Kazumi 现有设计体系。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/network_failure_state.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/pages/bili/bili_user_page.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_formatters.dart';
import 'package:kazumi/pages/bili/bili_widgets/bili_image_grid.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/bili/bili_client.dart';
import 'package:kazumi/services/bili/bili_comment.dart';
import 'package:kazumi/services/bili/bili_models.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// 评论文本中的片段类型（纯文本 / `[表情]` / `@提及`）。
enum BiliCommentTokenKind { text, emote, mention }

class BiliCommentToken {
  const BiliCommentToken(this.kind, this.text);

  final BiliCommentTokenKind kind;
  final String text;
}

final RegExp _biliCommentTokenPattern = RegExp(
  r'(\[[^\[\]\r\n]{1,32}\]|@[^\s@:：,，。!！?？\r\n]{1,32})',
);

/// 安全拆解评论文本中的 B 站 `[表情]` 与 `@用户` 片段，任何异常输入均保证不崩溃。
List<BiliCommentToken> parseBiliCommentTokens(String message) {
  if (message.isEmpty) {
    return const <BiliCommentToken>[];
  }
  final tokens = <BiliCommentToken>[];
  var cursor = 0;
  for (final match in _biliCommentTokenPattern.allMatches(message)) {
    if (match.start > cursor) {
      tokens.add(
        BiliCommentToken(
          BiliCommentTokenKind.text,
          message.substring(cursor, match.start),
        ),
      );
    }
    final segment = match.group(0) ?? '';
    if (segment.startsWith('[') && segment.endsWith(']')) {
      tokens.add(BiliCommentToken(BiliCommentTokenKind.emote, segment));
    } else if (segment.startsWith('@')) {
      tokens.add(BiliCommentToken(BiliCommentTokenKind.mention, segment));
    } else if (segment.isNotEmpty) {
      tokens.add(BiliCommentToken(BiliCommentTokenKind.text, segment));
    }
    cursor = match.end;
  }
  if (cursor < message.length) {
    tokens.add(
      BiliCommentToken(BiliCommentTokenKind.text, message.substring(cursor)),
    );
  }
  return tokens;
}

/// 格式化评论时间戳（秒级 Unix 时间戳 → 可读相对或日期文本）。
String formatBiliCommentTime(int ctimeSeconds, {DateTime? now}) {
  if (ctimeSeconds <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ctimeSeconds * 1000);
  final current = now ?? DateTime.now();
  final diff = current.difference(dt);
  if (diff.inSeconds < 60 && !diff.isNegative) {
    return '刚刚';
  }
  if (diff.inMinutes < 60 && !diff.isNegative) {
    return '${diff.inMinutes}分钟前';
  }
  if (diff.inHours < 24 && !diff.isNegative) {
    return '${diff.inHours}小时前';
  }
  if (diff.inDays < 7 && !diff.isNegative) {
    return '${diff.inDays}天前';
  }
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  if (dt.year == current.year) {
    return '$mm-$dd';
  }
  return '${dt.year}-$mm-$dd';
}

/// 单条主评论下的二级回复折叠/展开状态。
class _SubReplyState {
  bool expanded = false;
  bool loading = false;
  bool loadingMore = false;
  bool hasLoaded = false;
  bool hasMore = false;
  int page = 0;
  int totalCount = 0;
  NetworkFailure? error;
  final List<BiliCommentItem> items = <BiliCommentItem>[];
}

/// B 站评论区列表组件：支持游标分页（点击或触底加载更多）、按热度/时间排序、二级回复折叠按需拉取。
class BiliCommentList extends StatefulWidget {
  const BiliCommentList({
    super.key,
    required this.oid,
    required this.commentService,
    this.type = BiliCommentService.typeVideo,
    this.initialMode = BiliCommentService.modeHot,
    this.autoLoad = true,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 24),
    this.isLoggedIn = true,
    this.onOpenLogin,
    this.onOpenUser,
  });

  final int oid;
  final BiliCommentService commentService;
  final int type;
  final int initialMode;
  final bool autoLoad;
  final EdgeInsetsGeometry padding;
  final bool isLoggedIn;
  final VoidCallback? onOpenLogin;
  final void Function(int mid, String name, String avatar)? onOpenUser;

  @override
  State<BiliCommentList> createState() => _BiliCommentListState();
}

class _BiliCommentListState extends State<BiliCommentList>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final ScrollController _scrollController = ScrollController();
  final List<BiliCommentItem> _items = <BiliCommentItem>[];
  final Map<int, _SubReplyState> _subReplyStates = <int, _SubReplyState>{};

  static const int _maxConsecutiveDuplicatePages = 2;

  late int _mode;
  int _totalCount = 0;
  int _nextCursor = 0;
  String _nextOffset = '';
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _hasLoadedOnce = false;
  bool _hasMore = false;
  bool _autoLoadPaused = false;
  bool _commentsDisabled = false;
  NetworkFailure? _error;
  NetworkFailure? _loadMoreError;
  CancelToken? _mainCancelToken;
  final Map<int, CancelToken> _subCancelTokens = <int, CancelToken>{};

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _scrollController.addListener(_onScroll);
    if (widget.autoLoad && widget.oid > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_fetchMain(refresh: true));
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant BiliCommentList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.oid != widget.oid || oldWidget.type != widget.type) {
      _resetAndReload();
    }
  }

  @override
  void dispose() {
    _cancelAllRequests();
    _scrollController.dispose();
    super.dispose();
  }

  void _cancelAllRequests() {
    if (_mainCancelToken != null && !_mainCancelToken!.isCancelled) {
      _mainCancelToken!.cancel('disposed');
    }
    for (final token in _subCancelTokens.values) {
      if (!token.isCancelled) {
        token.cancel('disposed');
      }
    }
    _subCancelTokens.clear();
  }

  void _resetAndReload() {
    _cancelAllRequests();
    setState(() {
      _items.clear();
      _subReplyStates.clear();
      _totalCount = 0;
      _nextCursor = 0;
      _nextOffset = '';
      _isLoading = false;
      _isLoadingMore = false;
      _hasLoadedOnce = false;
      _hasMore = false;
      _autoLoadPaused = false;
      _commentsDisabled = false;
      _error = null;
      _loadMoreError = null;
    });
    if (widget.autoLoad && widget.oid > 0) {
      unawaited(_fetchMain(refresh: true));
    }
  }

  void _onScroll() {
    if (_autoLoadPaused || !_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter <= 220) {
      unawaited(_fetchMain(refresh: false));
    }
  }

  void _switchMode(int nextMode) {
    if (_mode == nextMode) return;
    _cancelAllRequests();
    setState(() {
      _mode = nextMode;
      _items.clear();
      _subReplyStates.clear();
      _nextCursor = 0;
      _nextOffset = '';
      _isLoading = false;
      _isLoadingMore = false;
      _hasMore = false;
      _error = null;
      _loadMoreError = null;
    });
    unawaited(_fetchMain(refresh: true, force: true));
  }

  Future<void> _fetchMain({required bool refresh, bool force = false}) async {
    if (widget.oid <= 0) return;
    if (refresh && _isLoading && !force) return;
    if (!refresh && (_isLoading || _isLoadingMore || !_hasMore)) return;

    if (refresh) {
      if (_mainCancelToken != null && !_mainCancelToken!.isCancelled) {
        _mainCancelToken!.cancel('superseded');
      }
      for (final subToken in _subCancelTokens.values) {
        if (!subToken.isCancelled) {
          subToken.cancel('superseded');
        }
      }
      _subCancelTokens.clear();
    }
    final token = CancelToken();
    _mainCancelToken = token;
    final requestMode = _mode;
    var cursorToFetch = refresh ? 0 : _nextCursor;
    var offsetToFetch = refresh ? '' : _nextOffset;

    setState(() {
      if (refresh) {
        _isLoading = true;
        _isLoadingMore = false;
        _error = null;
        _loadMoreError = null;
        _commentsDisabled = false;
        _autoLoadPaused = false;
      } else {
        _isLoadingMore = true;
        _loadMoreError = null;
      }
    });

    try {
      if (refresh) {
        final page = await widget.commentService.fetchComments(
          oid: widget.oid,
          type: widget.type,
          mode: requestMode,
          nextCursor: 0,
          nextOffset: '',
          cancelToken: token,
        );
        if (!mounted || token.isCancelled || _mode != requestMode) return;

        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
          _hasLoadedOnce = true;
          _error = null;
          _loadMoreError = null;
          if (page.totalCount > 0) {
            _totalCount = page.totalCount;
          }
          _nextCursor = page.nextCursor;
          _nextOffset = page.nextOffset;
          _hasMore = page.hasMore;
          _items.clear();
          _subReplyStates.clear();
          final seen = <int>{};
          for (final top in page.topReplies) {
            if (seen.add(top.rpid)) {
              _items.add(top);
            }
          }
          for (final item in page.replies) {
            if (seen.add(item.rpid)) {
              _items.add(item);
            }
          }
        });
        return;
      }

      // 同一游标可能返回不同评论，按 rpid 去重。
      // 游标未变且整页重复，或连续多页无新增时暂停自动加载。
      final seen = _items.map((e) => e.rpid).toSet();
      final newlyAdded = <BiliCommentItem>[];
      var latestTotalCount = _totalCount;
      var latestHasMore = _hasMore;

      for (var attempt = 0; attempt < _maxConsecutiveDuplicatePages; attempt++) {
        final page = await widget.commentService.fetchComments(
          oid: widget.oid,
          type: widget.type,
          mode: requestMode,
          nextCursor: cursorToFetch,
          nextOffset: offsetToFetch,
          cancelToken: token,
        );
        if (!mounted || token.isCancelled || _mode != requestMode) return;

        if (page.totalCount > 0) {
          latestTotalCount = page.totalCount;
        }
        final cursorUnchanged =
            page.nextCursor == cursorToFetch && page.nextOffset == offsetToFetch;
        cursorToFetch = page.nextCursor;
        offsetToFetch = page.nextOffset;
        latestHasMore = page.hasMore;

        for (final item in page.replies) {
          if (seen.add(item.rpid)) {
            newlyAdded.add(item);
          }
        }

        if (newlyAdded.isNotEmpty || !latestHasMore || cursorUnchanged) break;
      }

      if (!mounted || token.isCancelled || _mode != requestMode) return;
      setState(() {
        _isLoading = false;
        _isLoadingMore = false;
        _hasLoadedOnce = true;
        _error = null;
        _loadMoreError = null;
        _totalCount = latestTotalCount;
        _nextCursor = cursorToFetch;
        _nextOffset = offsetToFetch;
        _hasMore = latestHasMore;
        _autoLoadPaused = latestHasMore && newlyAdded.isEmpty;
        _items.addAll(newlyAdded);
      });
    } catch (e) {
      if (!mounted || token.isCancelled || _mode != requestMode) return;
      if (e is BiliException && e.kind == BiliErrorKind.commentsDisabled) {
        setState(() {
          _isLoading = false;
          _isLoadingMore = false;
          _hasLoadedOnce = true;
          _commentsDisabled = true;
          _hasMore = false;
          _error = null;
        });
        return;
      }
      final failure = biliErrorToNetworkFailure(e);
      setState(() {
        _hasLoadedOnce = true;
        if (refresh) {
          _isLoading = false;
          _isLoadingMore = false;
          _error = failure;
        } else {
          _isLoadingMore = false;
          _nextCursor = cursorToFetch;
          _nextOffset = offsetToFetch;
          _loadMoreError = failure;
        }
      });
    }
  }

  _SubReplyState _subStateFor(BiliCommentItem comment) {
    return _subReplyStates.putIfAbsent(
      comment.rpid,
      () => _SubReplyState()..totalCount = comment.rcount,
    );
  }

  void _toggleSubReplies(BiliCommentItem comment) {
    final state = _subStateFor(comment);
    if (state.expanded) {
      setState(() {
        state.expanded = false;
      });
      return;
    }
    setState(() {
      state.expanded = true;
    });
    if (!state.hasLoaded && !state.loading) {
      unawaited(_fetchSubReplies(comment, nextPage: 1));
    }
  }

  Future<void> _fetchSubReplies(
    BiliCommentItem comment, {
    required int nextPage,
  }) async {
    final state = _subStateFor(comment);
    if (nextPage == 1 && state.loading) return;
    if (nextPage > 1 && (state.loading || state.loadingMore || !state.hasMore)) {
      return;
    }

    final prev = _subCancelTokens[comment.rpid];
    if (nextPage == 1 && prev != null && !prev.isCancelled) {
      prev.cancel('superseded');
    }
    final token = CancelToken();
    _subCancelTokens[comment.rpid] = token;

    setState(() {
      if (nextPage == 1) {
        state.loading = true;
        state.error = null;
      } else {
        state.loadingMore = true;
        state.error = null;
      }
    });

    try {
      final subPage = await widget.commentService.fetchSubReplies(
        oid: widget.oid,
        rootRpid: comment.rpid,
        type: widget.type,
        page: nextPage,
        pageSize: 10,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;

      setState(() {
        state.loading = false;
        state.loadingMore = false;
        state.hasLoaded = true;
        state.error = null;
        state.page = subPage.page >= nextPage ? subPage.page : nextPage;
        if (subPage.totalCount > 0) {
          state.totalCount = subPage.totalCount;
        }

        if (nextPage == 1) {
          state.items
            ..clear()
            ..addAll(subPage.replies);
          state.hasMore = subPage.hasMore && subPage.replies.isNotEmpty;
        } else {
          final seen = state.items.map((e) => e.rpid).toSet();
          var added = 0;
          for (final reply in subPage.replies) {
            if (seen.add(reply.rpid)) {
              state.items.add(reply);
              added++;
            }
          }
          state.hasMore = subPage.hasMore && added > 0;
        }
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      final failure = biliErrorToNetworkFailure(e);
      setState(() {
        state.loading = false;
        state.loadingMore = false;
        state.error = failure;
      });
    }
  }

  bool _shouldSuggestLogin(NetworkFailure failure) {
    return !widget.isLoggedIn &&
        widget.onOpenLogin != null &&
        (failure.kind == NetworkFailureKind.unauthorized ||
            failure.kind == NetworkFailureKind.forbidden ||
            failure.kind == NetworkFailureKind.rateLimited);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_isLoading && _items.isEmpty) {
      return _buildSkeleton();
    }

    if (_commentsDisabled) {
      return const NetworkEmptyState(
        key: ValueKey<String>('bili_comment_disabled'),
        icon: Icons.comments_disabled_outlined,
        title: '评论区已关闭',
        hint: '该视频未开放评论功能。',
      );
    }

    if (_error != null && _items.isEmpty) {
      return NetworkFailureView(
        key: const ValueKey<String>('bili_comment_error'),
        failure: _error!,
        scope: NetworkFailureScope.bili,
        onRetry: () => _fetchMain(refresh: true, force: true),
        actions: [
          if (_shouldSuggestLogin(_error!))
            StateActionButton.tonal(
              key: const ValueKey<String>('bili_comment_login_btn'),
              onPressed: widget.onOpenLogin!,
              text: '扫码登录',
              icon: Icons.qr_code_scanner_rounded,
            ),
        ],
      );
    }

    if (_hasLoadedOnce && _items.isEmpty && !_hasMore) {
      return NetworkEmptyState(
        key: const ValueKey<String>('bili_comment_empty'),
        icon: Icons.chat_bubble_outline_rounded,
        title: '暂无评论',
        hint: '还没有评论内容，下拉或点击刷新试试。',
        actions: [
          StateActionButton(
            onPressed: () => _fetchMain(refresh: true),
            text: '刷新',
            icon: Icons.refresh_rounded,
          ),
        ],
      );
    }

    // 列表结构：索引 0 为头部排序栏，1..items.length 为主评论，最后 1 项为分页底栏。
    final totalCount = _items.length + 2;

    return RefreshIndicator(
      onRefresh: () => _fetchMain(refresh: true),
      child: ListView.builder(
        key: const ValueKey<String>('bili_comment_list_view'),
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: widget.padding,
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: NetworkFailureBanner(
                      failure: _error!,
                      scope: NetworkFailureScope.bili,
                      onRetry: () => _fetchMain(refresh: true, force: true),
                    ),
                  ),
              ],
            );
          }
          if (index > _items.length) {
            return _buildFooter(context);
          }
          final comment = _items[index - 1];
          final subState = _subReplyStates[comment.rpid];
          return _BiliCommentCard(
            key: ValueKey<String>('bili_comment_${comment.rpid}'),
            comment: comment,
            subState: subState,
            onOpenUser: (member) {
              if (member.mid <= 0) return;
              if (widget.onOpenUser != null) {
                widget.onOpenUser!(member.mid, member.uname, member.avatar);
                return;
              }
              context.pushNamed(
                '/bili/user',
                arguments: BiliUserRouteArgs(
                  mid: member.mid,
                  initialName: member.uname,
                  initialFace: member.avatar,
                ),
              );
            },
            onToggleSubReplies: () => _toggleSubReplies(comment),
            onLoadMoreSubReplies: () {
              final st = _subStateFor(comment);
              unawaited(_fetchSubReplies(comment, nextPage: st.page + 1));
            },
            onRetrySubReplies: () {
              final st = _subStateFor(comment);
              unawaited(
                _fetchSubReplies(
                  comment,
                  nextPage: st.page <= 0 ? 1 : st.page + 1,
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final countText = _totalCount > 0 ? '评论（${formatBiliCount(_totalCount)}）' : '评论';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(
            countText,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          ChoiceChip(
            key: const ValueKey<String>('bili_comment_sort_hot'),
            label: const Text('按热度'),
            selected: _mode == BiliCommentService.modeHot,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            selectedColor: colors.secondaryContainer,
            onSelected: (_) => _switchMode(BiliCommentService.modeHot),
          ),
          const SizedBox(width: 6),
          ChoiceChip(
            key: const ValueKey<String>('bili_comment_sort_latest'),
            label: const Text('按时间'),
            selected: _mode == BiliCommentService.modeLatest,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            selectedColor: colors.secondaryContainer,
            onSelected: (_) => _switchMode(BiliCommentService.modeLatest),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    if (_isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }

    if (_loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NetworkFailureBanner(
              failure: _loadMoreError!,
              scope: NetworkFailureScope.bili,
              onRetry: () => _fetchMain(refresh: false),
            ),
            if (_shouldSuggestLogin(_loadMoreError!)) ...[
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                key: const ValueKey<String>('bili_comment_load_more_login_btn'),
                onPressed: widget.onOpenLogin,
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('扫码登录查看更多评论'),
              ),
            ],
          ],
        ),
      );
    }

    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            if (_autoLoadPaused)
              const Text(
                '暂未加载到新评论',
                key: ValueKey<String>('bili_comment_pagination_notice'),
              ),
            OutlinedButton.icon(
              key: const ValueKey<String>('bili_comment_load_more'),
              onPressed: () => _fetchMain(refresh: false),
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              label: Text(_autoLoadPaused ? '继续加载评论' : '加载更多评论'),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Text(
          '没有更多评论了',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildSkeleton() {
    return ListView.separated(
      key: const ValueKey<String>('bili_comment_skeleton'),
      padding: widget.padding,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 5,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        return const Skeletonizer.zone(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Bone.circle(size: 36),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(words: 2),
                    SizedBox(height: 8),
                    Bone.text(words: 6),
                    SizedBox(height: 6),
                    Bone.text(words: 4),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BiliCommentCard extends StatelessWidget {
  const _BiliCommentCard({
    super.key,
    required this.comment,
    required this.subState,
    required this.onOpenUser,
    required this.onToggleSubReplies,
    required this.onLoadMoreSubReplies,
    required this.onRetrySubReplies,
  });

  final BiliCommentItem comment;
  final _SubReplyState? subState;
  final ValueChanged<BiliCommentMember> onOpenUser;
  final VoidCallback onToggleSubReplies;
  final VoidCallback onLoadMoreSubReplies;
  final VoidCallback onRetrySubReplies;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final expanded = subState?.expanded ?? false;
    final subCount =
        (subState?.totalCount ?? 0) > comment.rcount
            ? subState!.totalCount
            : comment.rcount;
    final hasSubReplies = subCount > 0 || comment.previewReplies.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                key: ValueKey<String>('bili_comment_avatar_${comment.rpid}'),
                borderRadius: BorderRadius.circular(18),
                onTap: comment.member.mid > 0
                    ? () => onOpenUser(comment.member)
                    : null,
                child: NetworkImgLayer(
                  src: comment.member.avatar,
                  width: 36,
                  height: 36,
                  type: 'avatar',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (comment.isTop) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: colors.primaryContainer,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '置顶',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: InkWell(
                            key: ValueKey<String>(
                              'bili_comment_user_${comment.rpid}',
                            ),
                            borderRadius: BorderRadius.circular(4),
                            onTap: comment.member.mid > 0
                                ? () => onOpenUser(comment.member)
                                : null,
                            child: Text(
                              comment.member.uname.isNotEmpty
                                  ? comment.member.uname
                                  : 'B 站用户',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: comment.member.isVip
                                    ? colors.primary
                                    : colors.onSurface,
                              ),
                            ),
                          ),
                        ),
                        if (comment.member.level > 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            'LV${comment.member.level}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    _CommentContent(comment),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(
                          formatBiliCommentTime(comment.ctime),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        if (comment.location.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              comment.location,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        Icon(
                          Icons.thumb_up_outlined,
                          size: 13,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          formatBiliCount(comment.like),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (hasSubReplies) ...[
                      const SizedBox(height: 8),
                      _buildSubReplyBox(context, expanded, subCount),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.35),
          ),
        ],
      ),
    );
  }

  Widget _buildSubReplyBox(
    BuildContext context,
    bool expanded,
    int subCount,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelCount = subCount > 0 ? subCount : comment.previewReplies.length;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!expanded) ...[
            // 折叠态仅展示最多 2 条轻量预览（如接口随主评论下发），不触发二级回复请求。
            for (final preview in comment.previewReplies.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${preview.member.uname}：${preview.message}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            InkWell(
              key: ValueKey<String>('bili_sub_reply_toggle_${comment.rpid}'),
              onTap: onToggleSubReplies,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '展开全部 $labelCount 条回复',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 16,
                      color: colors.primary,
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            if (subState?.loading == true && (subState?.items.isEmpty ?? true))
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (subState?.error != null &&
                (subState?.items.isEmpty ?? true))
              Row(
                children: [
                  Expanded(
                    child: Text(
                      subState!.error!.message,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
                  TextButton(
                    key: ValueKey<String>('bili_sub_reply_retry_${comment.rpid}'),
                    onPressed: onRetrySubReplies,
                    child: const Text('重试'),
                  ),
                ],
              )
            else if (subState != null && subState!.items.isEmpty)
              Text(
                '暂无更多二级回复',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              )
            else if (subState != null) ...[
              for (final reply in subState!.items)
                Padding(
                  key: ValueKey<String>('bili_sub_reply_item_${reply.rpid}'),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InkWell(
                        key: ValueKey<String>(
                          'bili_sub_reply_avatar_${reply.rpid}',
                        ),
                        borderRadius: BorderRadius.circular(12),
                        onTap: reply.member.mid > 0
                            ? () => onOpenUser(reply.member)
                            : null,
                        child: NetworkImgLayer(
                          src: reply.member.avatar,
                          width: 24,
                          height: 24,
                          type: 'avatar',
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InkWell(
                              key: ValueKey<String>(
                                'bili_sub_reply_user_${reply.rpid}',
                              ),
                              borderRadius: BorderRadius.circular(4),
                              onTap: reply.member.mid > 0
                                  ? () => onOpenUser(reply.member)
                                  : null,
                              child: Text(
                                reply.member.uname.isNotEmpty
                                    ? reply.member.uname
                                    : 'B 站用户',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(height: 2),
                            _CommentContent(
                              reply,
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${formatBiliCommentTime(reply.ctime)} · 赞 ${formatBiliCount(reply.like)}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              if (subState!.loadingMore)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              else if (subState!.error != null)
                TextButton(
                  onPressed: onRetrySubReplies,
                  child: const Text('加载失败，点击重试'),
                )
              else if (subState!.hasMore)
                TextButton(
                  key: ValueKey<String>('bili_sub_reply_more_${comment.rpid}'),
                  onPressed: onLoadMoreSubReplies,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
                  child: const Text('加载更多回复'),
                ),
            ],
            const SizedBox(height: 2),
            InkWell(
              key: ValueKey<String>('bili_sub_reply_toggle_${comment.rpid}'),
              onTap: onToggleSubReplies,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '收起回复',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.keyboard_arrow_up_rounded,
                      size: 16,
                      color: colors.primary,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CommentContent extends StatelessWidget {
  const _CommentContent(this.comment, {this.style});

  final BiliCommentItem comment;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (comment.message.isNotEmpty)
          BiliCommentRichText(
            message: comment.message,
            emoteUrls: comment.emoteUrls,
            style: style,
          ),
        if (comment.imageUrls.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: comment.message.isEmpty ? 0 : 6),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: BiliImageGrid(images: comment.imageUrls),
            ),
          ),
      ],
    );
  }
}

/// 评论富文本：高亮提及，表情缺少图片或加载失败时保留原文字。
class BiliCommentRichText extends StatelessWidget {
  const BiliCommentRichText({
    super.key,
    required this.message,
    this.emoteUrls = const {},
    this.style,
  });

  final String message;
  final Map<String, String> emoteUrls;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final baseStyle = style ??
        theme.textTheme.bodyMedium?.copyWith(
          height: 1.4,
        );
    final tokens = parseBiliCommentTokens(message);
    if (tokens.isEmpty) {
      return Text('', style: baseStyle);
    }
    return Text.rich(
      TextSpan(
        style: baseStyle,
        children: [
          for (final token in tokens)
            switch (token.kind) {
              BiliCommentTokenKind.text => TextSpan(text: token.text),
              BiliCommentTokenKind.mention => TextSpan(
                text: token.text,
                style: baseStyle?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              BiliCommentTokenKind.emote => _emoteSpan(
                token.text,
                baseStyle?.copyWith(
                  color: colors.tertiary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            },
        ],
      ),
    );
  }

  InlineSpan _emoteSpan(String label, TextStyle? style) {
    final url = emoteUrls[label];
    if (url == null) return TextSpan(text: label, style: style);

    final fallback = Text(label, style: style);
    final size = (style?.fontSize ?? 14) * 1.4;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Image.network(
        url,
        width: size,
        height: size,
        semanticLabel: label,
        frameBuilder: (context, child, frame, _) =>
            frame == null ? fallback : child,
        errorBuilder: (context, error, stackTrace) => fallback,
      ),
    );
  }
}
