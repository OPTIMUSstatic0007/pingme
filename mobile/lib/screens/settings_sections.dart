import 'package:flutter/material.dart';

import '../services/auth/auth_service.dart';
import '../services/blocks.dart';
import '../services/local/local_mode.dart';
import '../services/local/nearby_mode.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Privacy, notifications, blocked people and account actions (You tab).
class SettingsSections extends StatelessWidget {
  const SettingsSections({super.key, required this.auth, required this.onSignOut});

  final AuthService auth;

  /// Local sign-out (clears this phone); used after the account actions too.
  final Future<void> Function() onSignOut;

  Future<void> _change(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } on AuthFailure catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    final ok = await _confirm(
      context,
      title: 'Sign out?',
      message: 'Chats saved on this phone are removed. They come back when you sign in again.',
      action: 'Sign out',
    );
    if (ok) await onSignOut();
  }

  Future<void> _signOutEverywhere(BuildContext context) async {
    final ok = await _confirm(
      context,
      title: 'Sign out on all phones?',
      message: 'Every phone signed in to your account, including this one, is signed out. '
          'Use this if you lost a phone.',
      action: 'Sign out everywhere',
    );
    if (!ok || !context.mounted) return;
    await _change(context, () async {
      await auth.signOutEverywhere();
      await onSignOut();
    });
  }

  Future<void> _deleteAccount(BuildContext context) async {
    final username = auth.user?.username ?? '';
    final typed = await showDialog<String>(
      context: context,
      builder: (context) => _DeleteDialog(username: username),
    );
    if (typed == null || !context.mounted) return;
    await _change(context, () async {
      await auth.deleteAccount(typed);
      await onSignOut();
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: auth,
      builder: (context, _) {
        final me = auth.user;
        final receipts = me?.readReceipts ?? true;
        final photo = me?.photoVisibility ?? 'everyone';
        final notify = me?.notifyMessages ?? true;
        final lastSeen = me?.showLastSeen ?? true;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionLabel('Privacy'),
            _Group(children: [
              SwitchListTile(
                secondary: const Icon(Icons.done_all_rounded),
                title: const Text('Read receipts'),
                subtitle: const Text("Off: others don't see when you read their messages, and you don't see theirs."),
                value: receipts,
                onChanged: (v) => _change(context, () => auth.updateSettings(readReceipts: v)),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.schedule_rounded),
                title: const Text('Last seen & online'),
                subtitle: const Text("Off: others don't see when you're online or were last seen, and you don't see theirs."),
                value: lastSeen,
                onChanged: (v) => _change(context, () => auth.updateSettings(showLastSeen: v)),
              ),
              ListTile(
                leading: const Icon(Icons.account_circle_outlined),
                title: const Text('Who can see my photo'),
                trailing: SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: 'everyone', label: Text('Everyone')),
                    ButtonSegment(value: 'nobody', label: Text('Nobody')),
                  ],
                  selected: {photo},
                  onSelectionChanged: (s) => _change(context, () => auth.updateSettings(photoVisibility: s.first)),
                ),
              ),
              ListenableBuilder(
                listenable: BlockList.instance,
                builder: (context, _) {
                  final count = BlockList.instance.users.length;
                  return ListTile(
                    leading: const Icon(Icons.block_rounded),
                    title: const Text('Blocked people'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (count > 0) Text('$count', style: TextStyle(color: scheme.onSurfaceVariant)),
                        const Icon(Icons.chevron_right_rounded),
                      ],
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const BlockedScreen()),
                    ),
                  );
                },
              ),
            ]),
            const SectionLabel('Notifications'),
            _Group(children: [
              SwitchListTile(
                secondary: const Icon(Icons.notifications_outlined),
                title: const Text('Message notifications'),
                subtitle: const Text('When the app is closed. Calls always ring.'),
                value: notify,
                onChanged: (v) => _change(context, () => auth.updateSettings(notifyMessages: v)),
              ),
            ]),
            if (LocalMode.current case final local?) ...[
              const SectionLabel('Without internet'),
              _Group(children: [
                ListenableBuilder(
                  listenable: local,
                  builder: (context, _) => SwitchListTile(
                    secondary: const Icon(Icons.wifi_tethering_rounded),
                    title: const Text('Chat on the same Wi-Fi'),
                    subtitle: const Text(
                      "When PingMe can't reach the internet, message contacts on the same Wi-Fi or "
                      "hotspot directly. Only people you've chatted with before, and encrypted.",
                    ),
                    value: local.enabled,
                    onChanged: local.setEnabled,
                  ),
                ),
                if (NearbyMode.current case final nearby?)
                  ListenableBuilder(
                    listenable: nearby,
                    builder: (context, _) => SwitchListTile(
                      secondary: const Icon(Icons.bluetooth_rounded),
                      title: const Text('Chat with people nearby'),
                      subtitle: Text(
                        nearby.needsPermission && nearby.enabled
                            ? 'PingMe needs the Nearby devices and location permissions for this (Android asks for '
                                'location for Bluetooth; PingMe never reads it). Turn it off and on to ask again.'
                            : 'With no internet and no shared Wi-Fi, message contacts within about 100 m over '
                                'Bluetooth. Text only; calls need the same Wi-Fi.',
                      ),
                      value: nearby.enabled,
                      onChanged: nearby.setEnabled,
                    ),
                  ),
              ]),
            ],
            const SectionLabel('Account'),
            _Group(children: [
              ListTile(
                leading: const Icon(Icons.logout_rounded),
                title: const Text('Sign out'),
                onTap: () => _confirmSignOut(context),
              ),
              ListTile(
                leading: const Icon(Icons.devices_other_rounded),
                title: const Text('Sign out on all phones'),
                onTap: () => _signOutEverywhere(context),
              ),
              ListTile(
                leading: Icon(Icons.delete_forever_outlined, color: scheme.error),
                title: Text('Delete account', style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600)),
                onTap: () => _deleteAccount(context),
              ),
            ]),
          ],
        );
      },
    );
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            minimumSize: const Size(0, 44),
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Rounded card holding a group of settings rows, with dividers.
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const Divider(indent: 56),
                children[i],
              ],
            ],
          ),
        ),
      );
}

/// Type your username to delete the account.
class _DeleteDialog extends StatefulWidget {
  const _DeleteDialog({required this.username});
  final String username;

  @override
  State<_DeleteDialog> createState() => _DeleteDialogState();
}

class _DeleteDialogState extends State<_DeleteDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final matches = _controller.text.trim() == widget.username;
    return AlertDialog(
      title: const Text('Delete your account?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Your profile, photo, chats, call history and sessions are deleted from the server. '
            'Your chats also disappear for the people you talked to. This cannot be undone.',
          ),
          const SizedBox(height: Space.lg),
          Text('Type ${widget.username} to confirm:', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _controller,
            autocorrect: false,
            decoration: InputDecoration(hintText: widget.username),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: scheme.error, minimumSize: const Size(0, 44)),
          onPressed: matches ? () => Navigator.pop(context, _controller.text.trim()) : null,
          child: const Text('Delete forever'),
        ),
      ],
    );
  }
}

/// People you blocked, with Unblock.
class BlockedScreen extends StatelessWidget {
  const BlockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final blocks = BlockList.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked people')),
      body: ListenableBuilder(
        listenable: blocks,
        builder: (context, _) {
          final users = blocks.users;
          if (users.isEmpty) {
            return const Center(
              child: EmptyState(
                icon: Icons.block_rounded,
                title: 'Nobody blocked',
                message: "Blocked people can't message you, call you or find you by username.",
              ),
            );
          }
          return ListView.builder(
            itemCount: users.length,
            itemBuilder: (context, i) {
              final user = users[i];
              return ListTile(
                leading: Avatar(name: user.name, size: 44, imageUrl: user.avatarUrl),
                title: Text(user.name),
                subtitle: Text('@${user.username}'),
                trailing: OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
                  onPressed: () => blocks.unblock(user.id),
                  child: const Text('Unblock'),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
