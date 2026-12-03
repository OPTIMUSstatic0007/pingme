import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../ui/avatar_images.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Someone else's profile: photo, name, username, about, and quick actions.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.user, required this.calls, this.onMessage});

  final PingMeUser user;
  final CallController calls;

  /// Back to the chat (null hides the button, e.g. opened from the chat).
  final VoidCallback? onMessage;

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
        ],
      ),
    );
  }
}
