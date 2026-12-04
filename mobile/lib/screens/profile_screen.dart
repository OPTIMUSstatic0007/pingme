import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../ui/avatar_images.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import '../services/blocks.dart';
import '../services/identity/identity.dart';
import 'security_code_screen.dart';

/// Someone else's profile: photo, name, username, about, and quick actions.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.user, required this.calls, this.onMessage});

  final PingMeUser user;
  final CallController calls;

  /// Back to the chat (null hides the button, e.g. opened from the chat).
  final VoidCallback? onMessage;

  Future<void> _block(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Block ${user.name}?'),
        content: const Text(
          "They won't be able to message you, call you or find you by username. They aren't told.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              minimumSize: const Size(0, 44),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _run(context, () => BlockList.instance.block(user), done: '${user.name} is blocked');
  }

  Future<void> _unblock(BuildContext context) =>
      _run(context, () => BlockList.instance.unblock(user.id), done: '${user.name} is unblocked');

  Future<void> _run(BuildContext context, Future<void> Function() action, {required String done}) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't reach PingMe. Try again.")));
    }
  }

  void _openPhoto(BuildContext context) {
    final url = user.avatarUrl;
    final bytes = url == null ? null : AvatarImages.instance.cached(url);
    if (bytes == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(user.name, style: const TextStyle(color: Colors.white)),
          ),
          body: Center(child: InteractiveViewer(child: Image.memory(bytes))),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final peer = CallPeer(id: user.id, name: user.name);

    Widget action(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xs),
            child: Material(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(Radii.md),
              child: InkWell(
                borderRadius: BorderRadius.circular(Radii.md),
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.lg),
                  child: Column(
                    children: [
                      Icon(icon, color: scheme.primary),
                      const SizedBox(height: Space.sm),
                      Text(label, style: theme.textTheme.labelLarge),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

    return Scaffold(
      appBar: AppBar(),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xxl),
        children: [
          Center(
            child: GestureDetector(
              onTap: () => _openPhoto(context),
              child: Avatar(name: user.name, size: 132, imageUrl: user.avatarUrl),
            ),
          ),
          const SizedBox(height: Space.lg),
          Text(user.name, textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
          const SizedBox(height: Space.xs),
          Text(
            '@${user.username}',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: Space.xl),
          Row(
            children: [
              if (onMessage != null) action(Icons.chat_bubble_outline_rounded, 'Message', onMessage!),
              action(Icons.call_outlined, 'Call', () => calls.start(peer)),
              action(Icons.videocam_outlined, 'Video', () => calls.start(peer, video: true)),
            ],
          ),
          const SizedBox(height: Space.xl),
          Card(
            child: ListTile(
              leading: Icon(Icons.info_outline_rounded, color: scheme.onSurfaceVariant),
              title: Text(
                user.about?.isNotEmpty == true ? user.about! : 'No status yet',
                style: user.about?.isNotEmpty == true
                    ? null
                    : TextStyle(color: scheme.onSurfaceVariant, fontStyle: FontStyle.italic),
              ),
              subtitle: const Text('About'),
            ),
          ),
          const SizedBox(height: Space.md),
          ListenableBuilder(
            listenable: Identity.instance,
            builder: (context, _) {
              final verified = Identity.instance.isVerified(user.id);
              return Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(
                    verified ? Icons.verified_user_rounded : Icons.lock_outline_rounded,
                    color: verified ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: const Text('Security code'),
                  subtitle: Text(verified ? 'Verified' : 'Messages are signed. Tap to compare codes.'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => SecurityCodeScreen(user: user)),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: Space.xl),
          ListenableBuilder(
            listenable: BlockList.instance,
            builder: (context, _) {
              final blocked = BlockList.instance.isBlocked(user.id);
              return Card(
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(blocked ? Icons.lock_open_rounded : Icons.block_rounded, color: scheme.error),
                  title: Text(
                    blocked ? 'Unblock ${user.name}' : 'Block ${user.name}',
                    style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600),
                  ),
                  subtitle: blocked ? const Text("They can't message, call or find you") : null,
                  onTap: () => blocked ? _unblock(context) : _block(context),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
