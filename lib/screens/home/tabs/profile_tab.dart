import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/store/user_store.dart';
import '../../../utils/toast_util.dart';

/// 「我的」页（010-profile-page）：展示本地 userInfo 与常用菜单入口。
///
/// 数据全部来自 [UserStore]（`context.watch` 响应式，登录态变化自动重建）；
/// 登出成功后 `_AppEntry` 依 isLoggedIn 自动切回登录页，本页不做导航。
/// 菜单项对应的其他 tab 尚未实现，点击仅提示「开发中」。
class ProfileTab extends StatelessWidget {
  const ProfileTab({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserStore>().user;
    if (user == null) {
      return const Center(child: Text('未登录'));
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(user),
          const SizedBox(height: 16),
          _buildInfoCard(user),
          const SizedBox(height: 16),
          _buildMenuCard(context),
          const SizedBox(height: 24),
          _buildLogoutButton(context),
        ],
      ),
    );
  }

  // ---- 头部：头像 + 昵称 + 性别 + 账号 ----
  Widget _buildHeader(UserInfo user) {
    final hasAvatar = user.avatar?.isNotEmpty ?? false;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(
          children: [
            CircleAvatar(
              radius: 40,
              backgroundColor: Colors.grey.shade200,
              child: hasAvatar
                  ? ClipOval(
                      child: Image.network(
                        user.avatar!,
                        width: 80,
                        height: 80,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) {
                          return const Icon(Icons.person, size: 40);
                        },
                      ),
                    )
                  : const Icon(Icons.person, size: 40),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  user.nickname,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (user.gender.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Chip(
                    label: Text(
                      user.gender,
                      style: const TextStyle(fontSize: 12),
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Text(
              user.account,
              style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  // ---- 用户信息卡：邮箱 / 手机号 / ID ----
  Widget _buildInfoCard(UserInfo user) {
    return Card(
      child: Column(
        children: [
          _infoTile(Icons.email_outlined, '邮箱', user.email),
          _infoTile(Icons.phone_outlined, '手机号', user.phoneNumber),
          _infoTile(Icons.tag_outlined, '用户 ID', '${user.id}'),
        ],
      ),
    );
  }

  Widget _infoTile(IconData icon, String label, String? value) {
    final shown = (value?.isNotEmpty ?? false) ? value! : '-';
    return ListTile(
      leading: Icon(icon),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      trailing: Text(
        shown,
        style: TextStyle(fontSize: 14, color: Colors.grey.shade700),
      ),
    );
  }

  // ---- 菜单入口（对应 tab 未实现，点击提示开发中） ----
  Widget _buildMenuCard(BuildContext context) {
    const menuItems = [
      (Icons.note_outlined, '我的笔记'),
      (Icons.folder_outlined, '我的文件'),
      (Icons.checklist_outlined, '待办事项'),
      (Icons.settings_outlined, '设置'),
    ];
    return Card(
      child: Column(
        children: [
          for (final (icon, label) in menuItems)
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => ToastUtil.info(context, title: '「$label」功能开发中'),
            ),
        ],
      ),
    );
  }

  // ---- 退出登录 ----
  Widget _buildLogoutButton(BuildContext context) {
    return FilledButton.tonalIcon(
      style: FilledButton.styleFrom(
        foregroundColor: Colors.red.shade600,
        backgroundColor: Colors.red.shade50,
        padding: const EdgeInsets.symmetric(vertical: 14),
      ),
      onPressed: () => _confirmLogout(context),
      icon: const Icon(Icons.logout),
      label: const Text('退出登录'),
    );
  }

  /// 弹确认框，确认后调 [UserStore.logout]（后端尽力销毁 + 清本地凭证）；
  /// 随后 _AppEntry 依 isLoggedIn 自动切回登录页。
  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('确定要退出当前账号吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await context.read<UserStore>().logout();
    }
  }
}
