import 'package:flutter/material.dart';

import '../core/call_settings.dart';
import '../services/auth/auth_service.dart';
import '../services/realtime/realtime_service.dart';
import '../ui/theme.dart';
import '../ui/theme_controller.dart';
import '../ui/widgets.dart';
import 'edit_profile_screen.dart';

/// Your account, appearance and sign-out.
class YouScreen extends StatelessWidget {
  const YouScreen({super.key, required this.auth, required this.realtime, required this.onSignOut});

  final AuthService auth;
  final RealtimeService realtime;
  final Future<void> Function() onSignOut;

  Future<void> _confirmSignOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text('Chats saved on this phone are removed. They come back when you sign in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              minimumSize: const Size(0, 44),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (ok == true) await onSignOut();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Text('You', style: theme.textTheme.headlineMedium),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: Space.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
            child: ListenableBuilder(
              listenable: auth,
              builder: (context, _) {
                final user = auth.user;
                final name = user?.name ?? '';
                final about = user?.about;
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => EditProfileScreen(auth: auth)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Row(
                        children: [
                          Avatar(name: name, size: 68, imageUrl: user?.avatarUrl),
                          const SizedBox(width: Space.lg),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(name,
                                    style: theme.textTheme.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
                                const SizedBox(height: 2),
                                Text(
                                  '@${user?.username ?? ''}',
                                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                                const SizedBox(height: Space.xs),
                                Text(
                                  about?.isNotEmpty == true ? about! : 'Add a status',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: about?.isNotEmpty == true ? scheme.onSurface : scheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(Icons.edit_outlined, color: scheme.onSurfaceVariant),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SectionLabel('Appearance'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: ListenableBuilder(
              listenable: ThemeController.instance,
              builder: (context, _) => SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                      value: ThemeMode.system, icon: Icon(Icons.brightness_auto_outlined), label: Text('System')),
                  ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
                  ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
                ],
                selected: {ThemeController.instance.mode},
                onSelectionChanged: (s) => ThemeController.instance.setMode(s.first),
              ),
            ),
          ),
          const SectionLabel('Video calls'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: ListenableBuilder(
              listenable: CallSettings.instance,
              builder: (context, _) {
                final quality = CallSettings.instance.quality;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<VideoQuality>(
                      showSelectedIcon: false,
                      segments: [
                        for (final q in VideoQuality.values) ButtonSegment(value: q, label: Text(q.label)),
                      ],
                      selected: {quality},
                      onSelectionChanged: (s) => CallSettings.instance.setQuality(s.first),
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      'Camera quality you send: ${quality.perMinute} on mobile data. '
                      'Lower it if video freezes.',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                );
              },
            ),
          ),
          const SectionLabel('Connection'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: Card(
              child: ListenableBuilder(
                listenable: realtime,
                builder: (context, _) {
                  final (label, color) = realtime.isConnected
                      ? ('Connected to PingMe', Brand.green)
                      : realtime.status == RealtimeStatus.connecting
                          ? ('Connecting…', Colors.amber)
                          : ('Offline. Messages wait and send later.', scheme.error);
                  return ListTile(
                    leading: Icon(Icons.circle, size: 12, color: color),
                    minLeadingWidth: 12,
                    title: Text(label),
                  );
                },
              ),
            ),
          ),
          const SectionLabel('Account'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: Card(
              child: ListTile(
                leading: Icon(Icons.logout_rounded, color: scheme.error),
                title: Text('Sign out', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)),
                onTap: () => _confirmSignOut(context),
              ),
            ),
          ),
          const SizedBox(height: Space.xl),
          Center(
            child: Text(
              'PingMe · calls and messages over Wi-Fi',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
