import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/manga_server/manga_server_models.dart';
import 'package:kazumi/pages/manga_server/manga_server_route_args.dart';
import 'package:kazumi/pages/settings/sync/sync_settings_widgets.dart';
import 'package:kazumi/services/manga_server/manga_server_service.dart';

/// Settings page listing all configured Komga / Kavita manga servers with
/// add, edit, delete, and direct library-browsing shortcuts.
class MangaServersSettingsPage extends StatelessWidget {
  const MangaServersSettingsPage({
    super.key,
    required this.mangaServerService,
  });

  final MangaServerService mangaServerService;

  void _openAddServer(BuildContext context) {
    context.pushNamed(
      '/settings/manga-servers/editor',
      arguments: const MangaServerEditorRouteArgs(),
    );
  }

  void _openEditServer(BuildContext context, MangaServerProfile profile) {
    context.pushNamed(
      '/settings/manga-servers/editor',
      arguments: MangaServerEditorRouteArgs(serverId: profile.id),
    );
  }

  void _openServerLibrary(BuildContext context, MangaServerProfile profile) {
    context.pushNamed(
      '/manga-servers/',
      arguments: MangaServerLibraryRouteArgs(initialServerId: profile.id),
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    MangaServerProfile profile,
  ) async {
    final confirmed = await KazumiDialog.show<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: Text('删除「${profile.displayName}」？'),
        content: const Text(
          '将移除本地保存的服务器地址与认证凭据，不会影响远程服务器上的漫画文件与进度。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await mangaServerService.deleteServer(profile.id);
    if (!context.mounted) return;
    KazumiDialog.showToast(
      context: context,
      message: '已删除「${profile.displayName}」',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: mangaServerService,
      builder: (context, _) {
        final profiles = mangaServerService.loadProfiles();
        return SettingsDetailScaffold(
          title: const Text('漫画服务器'),
          actions: [
            IconButton(
              tooltip: '添加漫画服务器',
              icon: const Icon(Icons.add_rounded),
              onPressed: () => _openAddServer(context),
            ),
          ],
          body: SyncPageBody(
            maxWidth: 680,
            children: [
              if (profiles.isEmpty)
                const SyncPageIntro(
                  icon: Icons.library_books_rounded,
                  title: '连接自建漫画服务器',
                  description:
                      '支持接入多台 Komga（Basic Auth / API Key）与 Kavita（API Key 换取 JWT）服务器，支持多地址优先级探测与自签证书开关；凭据加密存储于本地并遵循备份隐私规则。',
                ),
              for (final profile in profiles)
                _ServerCard(
                  profile: profile,
                  hasCredentials: mangaServerService
                      .getCredentials(profile.id)
                      .hasValidInputFor(profile.type, profile.authMode),
                  onOpenLibrary: () => _openServerLibrary(context, profile),
                  onEdit: () => _openEditServer(context, profile),
                  onDelete: () => _confirmDelete(context, profile),
                ),
              StateActionButton(
                onPressed: () => _openAddServer(context),
                text: profiles.isEmpty ? '添加漫画服务器' : '添加更多服务器',
                icon: Icons.add_rounded,
              ),
              if (profiles.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '提示：也可在底部「媒体库 → 远程漫画」中快速切换并浏览所有已配置的服务器。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ServerCard extends StatelessWidget {
  const _ServerCard({
    required this.profile,
    required this.hasCredentials,
    required this.onOpenLibrary,
    required this.onEdit,
    required this.onDelete,
  });

  final MangaServerProfile profile;
  final bool hasCredentials;
  final VoidCallback onOpenLibrary;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final authLabel = profile.type == MangaServerType.kavita
        ? 'API Key → JWT'
        : (profile.authMode == MangaServerAuthMode.apiKey
            ? 'X-API-Key'
            : 'Basic Auth');
    final activeUrl = profile.effectiveServerUrl.isNotEmpty
        ? profile.effectiveServerUrl
        : '未配置地址';
    final urlCount = profile.allCandidateServerUrls.length;

    return TonalCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Row(
            children: [
              Icon(
                profile.type == MangaServerType.komga
                    ? Icons.auto_stories_rounded
                    : Icons.menu_book_rounded,
                size: 22,
                color: colors.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  profile.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: profile.type == MangaServerType.komga
                      ? colors.primaryContainer
                      : colors.tertiaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  profile.type.displayName,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: profile.type == MangaServerType.komga
                        ? colors.onPrimaryContainer
                        : colors.onTertiaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              _InfoRow(
                icon: Icons.link_rounded,
                label: '当前地址',
                value: activeUrl,
              ),
              if (urlCount > 1)
                _InfoRow(
                  icon: Icons.alt_route_rounded,
                  label: '候选地址',
                  value: '共 $urlCount 个（按优先级自动切换）',
                ),
              _InfoRow(
                icon: Icons.key_rounded,
                label: '认证方式',
                value: profile.accountLabel.isNotEmpty
                    ? '$authLabel · ${profile.accountLabel}'
                    : (hasCredentials ? authLabel : '$authLabel（未填写凭据）'),
              ),
              if (profile.allowInsecureTls)
                _InfoRow(
                  icon: Icons.gpp_maybe_outlined,
                  label: 'TLS 校验',
                  value: '已允许不安全 TLS（自签证书）',
                  valueColor: colors.error,
                ),
            ],
          ),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: onDelete,
                style: TextButton.styleFrom(
                  foregroundColor: colors.error,
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('删除'),
              ),
              OutlinedButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('编辑'),
              ),
              FilledButton.tonalIcon(
                onPressed: onOpenLibrary,
                icon: const Icon(Icons.library_books_rounded, size: 18),
                label: const Text('打开书库'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: colors.onSurfaceVariant),
        ),
        const SizedBox(width: 8),
        Text(
          '$label：',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: valueColor ?? colors.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}
