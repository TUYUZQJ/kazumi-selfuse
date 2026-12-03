import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/pages/info/info_comments_view.dart';
import 'package:kazumi/bean/card/character_card.dart';
import 'package:kazumi/bean/card/staff_card.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:skeletonizer/skeletonizer.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_relation.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/modules/characters/character_item.dart';
import 'package:kazumi/modules/staff/staff_item.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/utils/device.dart';

class InfoTabView extends StatefulWidget {
  const InfoTabView({
    super.key,
    required this.commentsQueryTimeout,
    required this.commentsHasLoaded,
    this.commentsErrorMessage,
    required this.charactersQueryTimeout,
    required this.charactersIsEmpty,
    required this.staffQueryTimeout,
    required this.staffIsEmpty,
    required this.relationsQueryTimeout,
    required this.relationsIsLoading,
    required this.relationsHasLoaded,
    required this.tabController,
    required this.loadMoreComments,
    required this.loadCharacters,
    required this.loadStaff,
    required this.loadRelations,
    required this.bangumiItem,
    required this.commentsList,
    required this.commentsIsLoading,
    required this.onWriteReview,
    required this.characterList,
    required this.staffList,
    required this.relationList,
    required this.isLoading,
  });

  final bool commentsQueryTimeout;
  final bool commentsHasLoaded;
  final String? commentsErrorMessage;
  final bool commentsIsLoading;
  final VoidCallback onWriteReview;
  final bool charactersQueryTimeout;
  final bool charactersIsEmpty;
  final bool staffQueryTimeout;
  final bool staffIsEmpty;
  final bool relationsQueryTimeout;
  final bool relationsIsLoading;
  final bool relationsHasLoaded;
  final TabController tabController;
  final Future<void> Function({bool loadMore}) loadMoreComments;
  final Future<void> Function() loadCharacters;
  final Future<void> Function() loadStaff;
  final Future<void> Function() loadRelations;
  final BangumiItem bangumiItem;
  final List<CommentItem> commentsList;
  final List<CharacterItem> characterList;
  final List<StaffFullItem> staffList;
  final List<BangumiRelation> relationList;
  final bool isLoading;

  @override
  State<InfoTabView> createState() => _InfoTabViewState();
}

class _InfoTabViewState extends State<InfoTabView> {
  final maxWidth = 950.0;
  bool fullIntro = false;
  bool fullTag = false;

  double _bottomClearance(BuildContext context) =>
      88 + MediaQuery.paddingOf(context).bottom;

  Widget _buildCenteredBody({
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(horizontal: 16.0),
  }) {
    return Padding(
      padding: padding,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: SizedBox(
            width: double.infinity,
            child: child,
          ),
        ),
      ),
    );
  }

  Widget get infoBody {
    return _buildCenteredBody(
      padding: EdgeInsets.fromLTRB(16, 16, 16, _bottomClearance(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('简介', style: TextStyle(fontSize: 18)),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, constraints) {
            final tp = TextPainter(
              text: TextSpan(
                text: widget.bangumiItem.summary,
                style: DefaultTextStyle.of(context).style,
              ),
              maxLines: 6,
              textDirection: TextDirection.ltr,
              textScaler: MediaQuery.textScalerOf(context),
            );
            tp.layout(maxWidth: constraints.maxWidth);
            final exceeded = tp.didExceedMaxLines;
            tp.dispose();

            final summaryText = SelectionArea(
              child: Text(
                widget.bangumiItem.summary,
                maxLines: fullIntro ? null : 6,
                overflow:
                    fullIntro ? TextOverflow.visible : TextOverflow.ellipsis,
              ),
            );

            if (!exceeded) {
              return summaryText;
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                summaryText,
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () {
                      setState(() {
                        fullIntro = !fullIntro;
                      });
                    },
                    child: Text(fullIntro ? '收起' : '展开'),
                  ),
                ),
              ],
            );
          }),
          const SizedBox(height: 16),
          const Text('标签', style: TextStyle(fontSize: 18)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8.0,
            runSpacing: isDesktop() ? 8 : 0,
            children: List<Widget>.generate(
                fullTag || widget.bangumiItem.tags.length < 13
                    ? widget.bangumiItem.tags.length
                    : 13, (int index) {
              if (!fullTag && index == 12) {
                return ActionChip(
                  label: Text(
                    '更多 +',
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.primary),
                  ),
                  onPressed: () {
                    setState(() {
                      fullTag = !fullTag;
                    });
                  },
                );
              }
              return ActionChip(
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${widget.bangumiItem.tags[index].name} '),
                    Text(
                      '${widget.bangumiItem.tags[index].count}',
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.primary),
                    ),
                  ],
                ),
                onPressed: () {
                  final tagName =
                      Uri.encodeComponent(widget.bangumiItem.tags[index].name);
                  context.pushNamed('/search/$tagName');
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget get relationsListBody {
    return SafeArea(
      top: false,
      bottom: false,
      child: Builder(
        builder: (BuildContext context) {
          return CustomScrollView(
            scrollBehavior: const ScrollBehavior().copyWith(
              scrollbars: false,
            ),
            key: const PageStorageKey<String>('关联'),
            slivers: <Widget>[
              SliverOverlapInjector(
                handle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
              SliverLayoutBuilder(
                builder: (context, constraints) {
                  if (widget.relationsQueryTimeout) {
                    return SliverFillRemaining(
                      hasScrollBody: false,
                      child: GeneralErrorWidget(
                        title: '关联条目加载失败',
                        errMsg: '请检查网络连接后重试。',
                        onRetry: widget.loadRelations,
                      ),
                    );
                  }
                  if (widget.relationsHasLoaded &&
                      widget.relationList.isEmpty) {
                    return const SliverFillRemaining(
                      hasScrollBody: false,
                      child: GeneralEmptyState(
                        icon: Icons.account_tree_rounded,
                        title: '暂无关联条目',
                      ),
                    );
                  }

                  final horizontalPadding =
                      ((constraints.crossAxisExtent - maxWidth) / 2)
                          .clamp(16.0, double.infinity)
                          .toDouble();
                  final contentWidth =
                      constraints.crossAxisExtent - horizontalPadding * 2;
                  final crossAxisCount = contentWidth >= 840
                      ? 3
                      : contentWidth >= 560
                          ? 2
                          : 1;
                  final showSkeleton =
                      !widget.relationsHasLoaded || widget.relationsIsLoading;
                  final itemCount = showSkeleton
                      ? crossAxisCount
                      : widget.relationList.length;

                  return SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      16,
                      horizontalPadding,
                      _bottomClearance(context),
                    ),
                    sliver: SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: StyleString.cardSpace,
                        crossAxisSpacing: StyleString.cardSpace,
                        mainAxisExtent: _RelatedBangumiCardH.cardHeight,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          if (showSkeleton) {
                            return LayoutBuilder(
                              builder: (context, constraints) {
                                return Skeletonizer.zone(
                                  child: Bone(
                                    width: constraints.maxWidth,
                                    height: _RelatedBangumiCardH.cardHeight,
                                    uniRadius: 14,
                                  ),
                                );
                              },
                            );
                          }
                          return _RelatedBangumiCardH(
                            relation: widget.relationList[index],
                          );
                        },
                        childCount: itemCount,
                      ),
                    ),
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Widget get infoBodyBone {
    return _buildCenteredBody(
      padding: EdgeInsets.fromLTRB(16, 16, 16, _bottomClearance(context)),
      child: Skeletonizer.zone(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Bone.text(fontSize: 18, width: 50),
            const SizedBox(height: 8),
            const Bone.multiText(lines: 6),
            const SizedBox(height: 16),
            const Bone.text(fontSize: 18, width: 50),
            const SizedBox(height: 8),
            if (widget.isLoading)
              Wrap(
                spacing: 8.0,
                runSpacing: 8.0,
                children: List.generate(
                    4, (_) => const Bone.button(uniRadius: 8, height: 32)),
              ),
          ],
        ),
      ),
    );
  }

  Widget get staffListBody {
    return SafeArea(
      top: false,
      bottom: false,
      child: Builder(
        builder: (BuildContext context) {
          return CustomScrollView(
            scrollBehavior: const ScrollBehavior().copyWith(
              scrollbars: false,
            ),
            key: const PageStorageKey<String>('制作人员'),
            slivers: <Widget>[
              SliverOverlapInjector(
                handle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
              SliverLayoutBuilder(builder: (context, _) {
                if (widget.staffList.isNotEmpty) {
                  return SliverPadding(
                    padding: EdgeInsets.only(bottom: _bottomClearance(context)),
                    sliver: SliverList.builder(
                      itemCount: widget.staffList.length,
                      itemBuilder: (context, index) {
                        return _buildCenteredBody(
                          child: StaffCard(
                            staffFullItem: widget.staffList[index],
                          ),
                        );
                      },
                    ),
                  );
                }
                if (widget.staffQueryTimeout) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralErrorWidget(
                      title: '制作人员加载失败',
                      errMsg: '请检查网络连接后重试。',
                      onRetry: widget.loadStaff,
                    ),
                  );
                }
                if (widget.staffIsEmpty) {
                  return const SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralEmptyState(
                      icon: Icons.groups_rounded,
                      title: '暂无制作人员信息',
                    ),
                  );
                }
                return SliverPadding(
                  padding: EdgeInsets.only(bottom: _bottomClearance(context)),
                  sliver: SliverList.builder(
                    itemCount: 8,
                    itemBuilder: (context, _) {
                      return _buildCenteredBody(
                        child: const Skeletonizer.zone(
                          child: ListTile(
                            leading: Bone.circle(size: 36),
                            title: Bone.text(width: 100),
                            subtitle: Bone.text(width: 80),
                          ),
                        ),
                      );
                    },
                  ),
                );
              }),
            ],
          );
        },
      ),
    );
  }

  Widget get charactersListBody {
    return SafeArea(
      top: false,
      bottom: false,
      child: Builder(
        builder: (BuildContext context) {
          return CustomScrollView(
            scrollBehavior: const ScrollBehavior().copyWith(
              scrollbars: false,
            ),
            key: const PageStorageKey<String>('角色'),
            slivers: <Widget>[
              SliverOverlapInjector(
                handle:
                    NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              ),
              SliverLayoutBuilder(builder: (context, _) {
                if (widget.characterList.isNotEmpty) {
                  return SliverPadding(
                    padding: EdgeInsets.only(bottom: _bottomClearance(context)),
                    sliver: SliverList.builder(
                      itemCount: widget.characterList.length,
                      itemBuilder: (context, index) {
                        return _buildCenteredBody(
                          child: CharacterCard(
                            characterItem: widget.characterList[index],
                          ),
                        );
                      },
                    ),
                  );
                }
                if (widget.charactersQueryTimeout) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralErrorWidget(
                      title: '角色列表加载失败',
                      errMsg: '请检查网络连接后重试。',
                      onRetry: widget.loadCharacters,
                    ),
                  );
                }
                if (widget.charactersIsEmpty) {
                  return const SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralEmptyState(
                      icon: Icons.people_alt_rounded,
                      title: '暂无角色信息',
                    ),
                  );
                }
                return SliverPadding(
                  padding: EdgeInsets.only(bottom: _bottomClearance(context)),
                  sliver: SliverList.builder(
                    itemCount: 4,
                    itemBuilder: (context, _) {
                      return _buildCenteredBody(
                        child: const Skeletonizer.zone(
                          child: ListTile(
                            leading: Bone.circle(size: 36),
                            title: Bone.text(width: 100),
                            subtitle: Bone.text(width: 80),
                          ),
                        ),
                      );
                    },
                  ),
                );
              }),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return TabBarView(
      controller: widget.tabController,
      children: [
        Builder(
          // Resolve the overlap handle inside the NestedScrollView.
          builder: (BuildContext context) {
            return CustomScrollView(
              scrollBehavior: const ScrollBehavior().copyWith(
                scrollbars: false,
              ),
              key: PageStorageKey<String>('概览'),
              slivers: <Widget>[
                SliverOverlapInjector(
                  handle:
                      NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                ),
                SliverToBoxAdapter(
                  child: SafeArea(
                    top: false,
                    bottom: false,
                    child: widget.isLoading ? infoBodyBone : infoBody,
                  ),
                ),
              ],
            );
          },
        ),
        InfoCommentsView(
          interest: widget.bangumiItem.interest,
          comments: widget.commentsList,
          isLoading: widget.commentsIsLoading,
          hasLoaded: widget.commentsHasLoaded,
          hasError: widget.commentsQueryTimeout,
          errorMessage: widget.commentsErrorMessage,
          onReviewTap: widget.onWriteReview,
          onRetry: () => widget.loadMoreComments(loadMore: false),
          onLoadMore: () => widget.loadMoreComments(loadMore: true),
        ),
        charactersListBody,
        relationsListBody,
        staffListBody,
      ],
    );
  }
}

class _RelatedBangumiCardH extends StatelessWidget {
  const _RelatedBangumiCardH({required this.relation});

  static const double cardHeight = 114;
  static const double imageWidth = 64;
  static const double imageHeight = 98;
  static const double posterAspectRatio = 0.65;

  final BangumiRelation relation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textScaler =
        MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.1);
    final relationLabel = relation.relation.isEmpty ? '关联' : relation.relation;
    final bangumiItem = relation.toBangumiItem();
    final title = bangumiItem.nameCn.isEmpty
        ? bangumiItem.name.trim()
        : bangumiItem.nameCn.trim();

    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        onTap: () {
          context.pushNamed('/info/', arguments: bangumiItem);
        },
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              NetworkImgLayer(
                src: bangumiItem.images['large'] ?? '',
                width: imageWidth,
                height: imageHeight,
                origAspectRatio: posterAspectRatio,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textScaler: textScaler,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      relationLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textScaler: textScaler,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
