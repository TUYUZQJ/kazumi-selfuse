// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/services/jellyfin/jellyfin_exception.dart';
import 'package:kazumi/services/neosekai/neosekai_exception.dart';

/// Which product surface reports a failure. Only the hint copy changes.
enum NetworkFailureScope { jellyfin, neosekai, bili, generic }

/// The four user-facing failure states plus a fallback bucket.
///
/// These are the states the UI has to tell apart; they are intentionally
/// coarser than [NetworkFailureKind] because users can only act on four
/// different things (check the phone, check the server, fix credentials,
/// or accept that there is simply no content).
enum NetworkFailureState { offline, serverUnreachable, unauthorized, empty, other }

/// Groups a fine-grained [NetworkFailureKind] into one of the four states.
///
/// Pure function, covered by `test/network_failure_state_test.dart`.
NetworkFailureState networkFailureStateOf(NetworkFailureKind kind) {
  if (kind.isOfflineLike) {
    return NetworkFailureState.offline;
  }
  if (kind.isUnauthorized) {
    return NetworkFailureState.unauthorized;
  }
  if (kind.isServerUnreachable) {
    return NetworkFailureState.serverUnreachable;
  }
  return NetworkFailureState.other;
}

/// Ready-to-render copy for one failure: title, actionable hint, icon and the
/// label of the retry button.
class NetworkFailureCopy {
  const NetworkFailureCopy({
    required this.state,
    required this.title,
    required this.hint,
    required this.icon,
    this.retryLabel = '重试',
    this.detail = '',
  });

  final NetworkFailureState state;
  final String title;

  /// What the user can do about it. Always names a concrete action.
  final String hint;
  final IconData icon;
  final String retryLabel;

  /// Raw message from the transport/domain layer, kept for troubleshooting.
  final String detail;

  /// Body text of the full-page state: hint first, raw detail second.
  String get body {
    final trimmedDetail = detail.trim();
    if (trimmedDetail.isEmpty || trimmedDetail == hint) {
      return hint;
    }
    return '$hint\n$trimmedDetail';
  }
}

/// Maps a [JellyfinErrorKind] onto the shared failure vocabulary.
NetworkFailureKind networkFailureKindOfJellyfin(JellyfinErrorKind kind) {
  switch (kind) {
    case JellyfinErrorKind.network:
      return NetworkFailureKind.refused;
    case JellyfinErrorKind.timeout:
      return NetworkFailureKind.connectTimeout;
    case JellyfinErrorKind.unauthorized:
      return NetworkFailureKind.unauthorized;
    case JellyfinErrorKind.forbidden:
      return NetworkFailureKind.forbidden;
    case JellyfinErrorKind.notFound:
      return NetworkFailureKind.notFound;
    case JellyfinErrorKind.serverError:
      return NetworkFailureKind.serverError;
    case JellyfinErrorKind.invalidResponse:
      return NetworkFailureKind.parseError;
    case JellyfinErrorKind.unconfigured:
    case JellyfinErrorKind.invalidUrl:
    case JellyfinErrorKind.unknown:
      return NetworkFailureKind.unknown;
  }
}

/// Maps a [NeoSekaiErrorKind] onto the shared failure vocabulary.
NetworkFailureKind networkFailureKindOfNeoSekai(NeoSekaiErrorKind kind) {
  switch (kind) {
    case NeoSekaiErrorKind.network:
      return NetworkFailureKind.refused;
    case NeoSekaiErrorKind.timeout:
      return NetworkFailureKind.connectTimeout;
    case NeoSekaiErrorKind.blocked403:
      return NetworkFailureKind.forbidden;
    case NeoSekaiErrorKind.notFound404:
      return NetworkFailureKind.notFound;
    case NeoSekaiErrorKind.urlExpired:
      return NetworkFailureKind.notFound;
    case NeoSekaiErrorKind.rateLimited:
      return NetworkFailureKind.rateLimited;
    case NeoSekaiErrorKind.serverError:
      return NetworkFailureKind.serverError;
    case NeoSekaiErrorKind.invalidResponse:
      return NetworkFailureKind.parseError;
    case NeoSekaiErrorKind.disabled:
    case NeoSekaiErrorKind.unknown:
      return NetworkFailureKind.unknown;
  }
}

const String _lanHint =
    '若服务器在本机或同一局域网，可以改用局域网地址（例如 http://192.168.1.10:8096）。';

/// Builds the copy for one failure. Pure function.
NetworkFailureCopy networkFailureCopy(
  NetworkFailure failure, {
  NetworkFailureScope scope = NetworkFailureScope.generic,
}) {
  final kind = failure.kind;
  final isJellyfin = scope == NetworkFailureScope.jellyfin;
  final isBili = scope == NetworkFailureScope.bili;

  switch (kind) {
    case NetworkFailureKind.offline:
      return NetworkFailureCopy(
        state: NetworkFailureState.offline,
        title: '当前无网络',
        hint: '检查手机网络：打开 Wi-Fi 或移动数据后重新加载。',
        icon: Icons.wifi_off_rounded,
        retryLabel: '重新检测',
        detail: failure.message,
      );
    case NetworkFailureKind.dnsFailure:
      return NetworkFailureCopy(
        state: NetworkFailureState.offline,
        title: '域名解析失败',
        hint: isJellyfin
            ? '检查手机网络；同时确认服务器地址写对了。$_lanHint'
            : '检查手机网络；域名无法解析时也请确认服务器地址是否写对。',
        icon: Icons.dns_outlined,
        retryLabel: '重新检测',
        detail: failure.message,
      );
    case NetworkFailureKind.connectTimeout:
      return NetworkFailureCopy(
        state: NetworkFailureState.offline,
        title: isBili ? '网络连接超时' : '连接超时',
        hint: isBili
            ? '连接 B 站超时，请检查当前网络或代理设置后重试。'
            : (isJellyfin
                ? '检查手机网络；服务器没有响应时确认地址与端口。$_lanHint'
                : '检查手机网络，确认服务地址可以访问后重试。'),
        icon: Icons.timer_off_outlined,
        retryLabel: '重新检测',
        detail: failure.message,
      );
    case NetworkFailureKind.refused:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: '服务器不可达',
        hint: isJellyfin
            ? '检查服务器是否正在运行、地址与端口是否正确。$_lanHint'
            : '检查服务器是否正在运行、地址是否正确。',
        icon: Icons.cloud_off_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.serverError:
    case NetworkFailureKind.badResponse:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: '服务器故障',
        hint: isJellyfin
            ? '服务器返回了错误响应：检查服务器是否正常运行、地址是否指向 Jellyfin。$_lanHint'
            : '服务器返回了错误响应：检查服务器是否正常运行、地址是否正确。',
        icon: Icons.cloud_off_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.receiveTimeout:
    case NetworkFailureKind.sendTimeout:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: isBili ? '请求响应超时' : '服务器响应超时',
        hint: isBili
            ? 'B 站服务器响应超时，请稍后重试或检查网络代理。'
            : (isJellyfin
                ? '服务器连上了但没有按时响应：检查服务器负载与地址是否正确。$_lanHint'
                : '服务器连上了但没有按时响应：检查服务器是否正在运行。'),
        icon: Icons.timer_off_outlined,
        detail: failure.message,
      );
    case NetworkFailureKind.badCertificate:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: '证书无效',
        hint: '检查服务器地址与证书；自签名证书请确认是否信任该服务器。',
        icon: Icons.gpp_bad_outlined,
        detail: failure.message,
      );
    case NetworkFailureKind.unauthorized:
      return NetworkFailureCopy(
        state: NetworkFailureState.unauthorized,
        title: isBili ? '需要登录 B 站账号' : '未授权（401）',
        hint: isBili
            ? '当前内容需要登录 B 站账号或登录已过期，请扫码登录后重试。'
            : '账号或密码/API Key 失效，去设置里更新后重试。',
        icon: Icons.lock_outline_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.forbidden:
      return NetworkFailureCopy(
        state: NetworkFailureState.unauthorized,
        title: isBili ? '访问受限或触发风控（403）' : '无访问权限（403）',
        hint: isBili
            ? '请求被 B 站拒绝（403），可能是风控拦截或权限不足，请稍后重试、切换网络或扫码登录。'
            : '账号或密码/API Key 失效，去设置里更新；若被风控拦截可切换网络后重试。',
        icon: isBili ? Icons.gpp_maybe_outlined : Icons.lock_outline_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.notFound:
      return NetworkFailureCopy(
        state: NetworkFailureState.other,
        title: '内容不存在',
        hint: '刷新后重试；服务器上可能已删除该内容，或地址指向了别的服务。',
        icon: Icons.search_off_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.rateLimited:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: isBili ? '触发 B 站风控限制' : '请求过于频繁',
        hint: isBili
            ? '请求过于频繁或触发 B 站风控校验，请稍后重试、切换网络或扫码登录。'
            : '稍后重试；频繁出现时检查服务器是否被限流。',
        icon: isBili ? Icons.shield_outlined : Icons.hourglass_disabled_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.parseError:
      return NetworkFailureCopy(
        state: NetworkFailureState.serverUnreachable,
        title: '响应无法解析',
        hint: '检查地址是否指向正确的服务（返回内容格式不匹配）。',
        icon: Icons.report_gmailerrorred_rounded,
        detail: failure.message,
      );
    case NetworkFailureKind.cancelled:
      return NetworkFailureCopy(
        state: NetworkFailureState.other,
        title: '请求已取消',
        hint: '重新加载即可。',
        icon: Icons.cancel_outlined,
        detail: failure.message,
      );
    case NetworkFailureKind.unknown:
      return NetworkFailureCopy(
        state: NetworkFailureState.other,
        title: '加载失败',
        hint: '检查手机网络与服务器地址后重试。',
        icon: Icons.error_outline_rounded,
        detail: failure.message,
      );
  }
}

/// Applies the copy for [failure]; shared by both error surfaces.
NetworkFailureCopy networkFailureCopyFor(
  NetworkFailure failure,
  NetworkFailureScope scope,
) =>
    networkFailureCopy(failure, scope: scope);

/// Full-surface error state: title, actionable hint, raw detail, retry.
///
/// Wraps the existing [GeneralErrorWidget] so all pages keep one look.
class NetworkFailureView extends StatelessWidget {
  const NetworkFailureView({
    super.key,
    required this.failure,
    this.scope = NetworkFailureScope.generic,
    this.onRetry,
    this.retryText,
    this.actions = const [],
    this.compact = false,
  });

  final NetworkFailure failure;
  final NetworkFailureScope scope;
  final VoidCallback? onRetry;
  final String? retryText;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final copy = networkFailureCopyFor(failure, scope);
    return GeneralErrorWidget(
      title: copy.title,
      errMsg: copy.body,
      icon: copy.icon,
      retryText: retryText ?? copy.retryLabel,
      onRetry: onRetry,
      actions: actions,
      compact: compact,
    );
  }
}

/// Stale-data banner: keeps the last successful list on screen and shows the
/// failure above it. Same visual shell as [NetworkFailureView] (icon + title +
/// hint + retry) so both surfaces read as one system.
class NetworkFailureBanner extends StatelessWidget {
  const NetworkFailureBanner({
    super.key,
    required this.failure,
    this.scope = NetworkFailureScope.generic,
    this.onRetry,
    this.enabled = true,
    this.maxLines = 3,
  });

  final NetworkFailure failure;
  final NetworkFailureScope scope;
  final VoidCallback? onRetry;
  final bool enabled;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final copy = networkFailureCopyFor(failure, scope);

    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Icon(copy.icon, size: 20, color: colors.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    copy.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    copy.hint,
                    maxLines: maxLines,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: enabled ? onRetry : null,
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
              ),
              child: Text(copy.retryLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// Empty-but-successful state (no error involved), kept visually distinct from
/// [NetworkFailureView] so users can tell "nothing to show" apart from
/// "something failed".
class NetworkEmptyState extends StatelessWidget {
  const NetworkEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
    this.actions = const [],
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String? hint;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final trimmedHint = hint?.trim() ?? '';

    if (trimmedHint.isEmpty) {
      return GeneralEmptyState(
        icon: icon,
        title: title,
        actions: actions,
        compact: compact,
      );
    }

    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: compact
            ? const EdgeInsets.all(16)
            : const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              StateIconBadge(
                icon: icon,
                size: compact ? 56 : 88,
                iconSize: compact ? 28 : 36,
                backgroundColor: colors.surfaceContainerHigh,
                foregroundColor: colors.onSurfaceVariant,
              ),
              SizedBox(height: compact ? 16 : 24),
              Semantics(
                header: true,
                liveRegion: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: (compact
                          ? theme.textTheme.titleMedium
                          : theme.textTheme.titleLarge)
                      ?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                trimmedHint,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (actions.isNotEmpty) ...[
                SizedBox(height: compact ? 16 : 24),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: actions,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
