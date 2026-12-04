import 'package:flutter/material.dart';

import '../services/contacts/contact_code.dart';
import '../services/contacts/nearby_finder.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Both people open this screen; each sees the other and taps their name.
/// Closes with the chosen username.
class AddNearbyScreen extends StatefulWidget {
  const AddNearbyScreen({super.key, required this.me, this.finder});

  final NearbyCard me;

  /// Injected in tests; the app uses Bluetooth.
  final NearbyFinder? finder;

  @override
  State<AddNearbyScreen> createState() => _AddNearbyScreenState();
}

class _AddNearbyScreenState extends State<AddNearbyScreen> {
  late final NearbyPeople _people = NearbyPeople(widget.finder ?? PluginNearbyFinder());

  @override
  void initState() {
    super.initState();
    _people.start(widget.me);
  }

  @override
  void dispose() {
    _people.dispose(); // stops announcing as soon as you leave
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: const Text('Add nearby')),
      body: ListenableBuilder(
        listenable: _people,
        builder: (context, _) {
          if (_people.needsPermission) {
            return _Message(
              icon: Icons.bluetooth_searching_rounded,
              text: 'PingMe uses Bluetooth to find people next to you. Android asks for '
                  '"Nearby devices" and location for this; PingMe never reads your location.',
              action: FilledButton(onPressed: () => _people.askPermission(widget.me), child: const Text('Allow')),
            );
          }
          if (_people.failed) {
            return const _Message(
              icon: Icons.bluetooth_disabled_rounded,
              text: 'Bluetooth could not start. Turn on Bluetooth and location, then open this screen again.',
            );
          }
          final people = _people.people;
          return ListView(
            padding: const EdgeInsets.all(Space.lg),
            children: [
              Row(
                children: [
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      'Looking for people who also opened Add nearby. They see you as '
                      '${widget.me.name} (@${widget.me.username}) while this screen is open.',
                      style: muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Space.lg),
              if (people.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: Space.xxl),
                  child: Text(
                    'Nobody yet. Ask your friend to tap New chat, then Add nearby.',
                    textAlign: TextAlign.center,
                    style: muted,
                  ),
                ),
              for (final person in people)
                Card(
                  child: ListTile(
                    leading: Avatar(name: person.name, size: 44),
                    title: Text(person.name),
                    subtitle: Text('@${person.username}'),
                    trailing: const Icon(Icons.chat_bubble_outline_rounded),
                    onTap: () => Navigator.of(context).pop(person.username),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.primary),
            const SizedBox(height: Space.lg),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: Space.lg), action!],
          ],
        ),
      ),
    );
  }
}
