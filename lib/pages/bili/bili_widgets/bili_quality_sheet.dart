// B 站清晰度选择弹窗（标注需要登录 / 需要大会员，点击受限档位明确提示原因）。

import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/pages/bili/bili_playback_adapter.dart';
import 'package:kazumi/services/bili/bili_models.dart';

/// 弹出 B 站视频清晰度选择底部弹窗，返回用户选择的 `qn`（取消返回 `null`）。
Future<int?> showBiliQualitySheet({
  required BuildContext context,
  required List<BiliQualityOption> options,
  required int currentQn,
  required bool isLoggedIn,
  required bool isVip,
  int? maxQualitySetting,
  VoidCallback? onOpenLogin,
}) {
  return showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      return BiliQualitySheet(
        options: options,
        currentQn: currentQn,
        isLoggedIn: isLoggedIn,
        isVip: isVip,
        maxQualitySetting: maxQualitySetting,
        onSelected: (qn) => Navigator.of(sheetContext).pop(qn),
        onOpenLogin: onOpenLogin == null
            ? null
            : () {
                Navigator.of(sheetContext).pop();
                onOpenLogin();
              },
      );
    },
  );
}

/// 清晰度选择列表组件（可嵌入 BottomSheet 或独立单测渲染）。
class BiliQualitySheet extends StatefulWidget {
  const BiliQualitySheet({
    super.key,
    required this.options,
    required this.currentQn,
    required this.isLoggedIn,
    required this.isVip,
    required this.onSelected,
    this.maxQualitySetting,
    this.onOpenLogin,
  });

  final List<BiliQualityOption> options;
  final int currentQn;
  final bool isLoggedIn;
  final bool isVip;
  final int? maxQualitySetting;
  final ValueChanged<int> onSelected;
  final VoidCallback? onOpenLogin;

  @override
  State<BiliQualitySheet> createState() => _BiliQualitySheetState();
}

class _BiliQualitySheetState extends State<BiliQualitySheet> {
  String? _blockedReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final choices = BiliQualityFilter.annotateOptions(
      widget.options,
      isLoggedIn: widget.isLoggedIn,
      isVip: widget.isVip,
      maxQualitySetting: widget.maxQualitySetting,
    );

    final cap = (widget.maxQualitySetting != null &&
            widget.maxQualitySetting! > 0)
        ? widget.maxQualitySetting!
        : null;
    final capSuffix = cap == null
        ? ''
        : '（当前清晰度上限：${BiliQualityOption.forQn(cap).description}）';
    final statusSummary = (!widget.isLoggedIn
            ? '当前为游客模式，最高支持 480P；扫码登录可解锁 1080P。'
            : (widget.isVip
                ? '当前为大会员账号，可选择全部可用清晰度。'
                : '当前为普通登录账号，最高支持 1080P；更高档位需要大会员。')) +
        capSuffix;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择清晰度',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (!widget.isLoggedIn && widget.onOpenLogin != null)
                    TextButton.icon(
                      key: const ValueKey<String>('bili_quality_login_btn'),
                      onPressed: widget.onOpenLogin,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                      label: const Text('扫码登录'),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                statusSummary,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            if (_blockedReason != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Material(
                  key: const ValueKey<String>('bili_quality_blocked_notice'),
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          size: 16,
                          color: colors.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _blockedReason!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onErrorContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: choices.length,
                itemBuilder: (context, index) {
                  final choice = choices[index];
                  final option = choice.option;
                  final isCurrent = option.qn == widget.currentQn;
                  final reqLabel = choice.requirementLabel;

                  return ListTile(
                    key: ValueKey<String>('bili_quality_item_${option.qn}'),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    selected: isCurrent,
                    leading: Icon(
                      isCurrent
                          ? Icons.radio_button_checked_rounded
                          : (choice.available
                              ? Icons.radio_button_unchecked_rounded
                              : Icons.lock_outline_rounded),
                      color: choice.available
                          ? (isCurrent
                              ? colors.primary
                              : colors.onSurfaceVariant)
                          : colors.outline,
                    ),
                    title: Text(
                      option.description,
                      style: TextStyle(
                        fontWeight:
                            isCurrent ? FontWeight.w700 : FontWeight.w500,
                        color: choice.available
                            ? colors.onSurface
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    trailing: reqLabel == null
                        ? null
                        : Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: choice.available
                                  ? colors.secondaryContainer
                                  : colors.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              reqLabel,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: choice.available
                                    ? colors.onSecondaryContainer
                                    : colors.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                    onTap: () {
                      if (!choice.available) {
                        final reason =
                            choice.unavailableReason ?? '当前账号暂不支持该清晰度';
                        setState(() {
                          _blockedReason = reason;
                        });
                        KazumiDialog.showToast(
                          context: context,
                          message: reason,
                        );
                        return;
                      }
                      widget.onSelected(option.qn);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出直播间画质选择弹窗。
Future<int?> showBiliLiveQualitySheet({
  required BuildContext context,
  required List<int> acceptQn,
  required Map<int, String> qnDescriptions,
  required int currentQn,
}) {
  return showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      final colors = theme.colorScheme;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text(
                '直播画质',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final qn in acceptQn)
              ListTile(
                key: ValueKey<String>('bili_live_quality_$qn'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                selected: qn == currentQn,
                leading: Icon(
                  qn == currentQn
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: qn == currentQn
                      ? colors.primary
                      : colors.onSurfaceVariant,
                ),
                title: Text(qnDescriptions[qn] ?? '画质 $qn'),
                onTap: () => Navigator.of(sheetContext).pop(qn),
              ),
          ],
        ),
      );
    },
  );
}
