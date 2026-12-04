import 'package:flutter/material.dart';

import '../../services/local/local_mode.dart';
import '../../services/realtime/realtime_service.dart';
import '../../ui/theme.dart';

/// Thin strip shown while there is no live connection to the server.
///
/// In offline mode it says when contacts are reachable over the same Wi-Fi:
/// in a chat ([peerId] set) whether that person is, in the chat list how
/// many are.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.realtime, this.pending = 0, this.peerId, this.local});

  final RealtimeService realtime;
  final int pending;

  /// The other person, when shown inside a chat.
  final String? peerId;

  /// Injected in tests; the app uses [LocalMode.current].
  final LocalMode? local;

  @override
  Widget build(BuildContext context) {
    final local = this.local ?? LocalMode.current;
    return ListenableBuilder(
      listenable: Listenable.merge([realtime, if (local != null) local]),
      builder: (context, _) {
        final connected = realtime.isConnected;
        final connecting = realtime.status == RealtimeStatus.connecting;
        final scheme = Theme.of(context).colorScheme;

        final nearby = local == null
            ? 0
            : peerId != null
                ? (local.isConnected(peerId!) ? 1 : 0)
                : local.connectedPeers.length;
        final String text;
        final IconData icon;
        final Color background;
        final Color foreground;
        if (nearby > 0) {
          text = peerId != null
              ? 'No internet. Connected over Wi-Fi, messages go straight to their phone.'
              : 'No internet. Chatting over Wi-Fi with $nearby ${nearby == 1 ? 'person' : 'people'} nearby.';
          icon = Icons.wifi_tethering_rounded;
          background = scheme.primaryContainer;
          foreground = scheme.onPrimaryContainer;
        } else if (connecting) {
          text = 'Connecting…';
          icon = Icons.sync_rounded;
          background = scheme.secondaryContainer;
          foreground = scheme.onSecondaryContainer;
        } else {
          final waiting = pending > 0 ? ' $pending message(s) will send when it is back.' : '';
          text = 'Waiting for Wi-Fi…$waiting';
          icon = Icons.wifi_off_rounded;
          background = scheme.errorContainer;
          foreground = scheme.onErrorContainer;
        }

        return AnimatedSize(
          duration: Motion.medium,
          curve: Curves.easeOutCubic,
          child: connected
              ? const SizedBox(width: double.infinity)
              : Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.sm),
                  padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 10),
                  decoration: BoxDecoration(
                    color: background,
                    borderRadius: BorderRadius.circular(Radii.sm),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: connecting && nearby == 0
                            ? CircularProgressIndicator(strokeWidth: 2, color: foreground)
                            : Icon(icon, size: 16, color: foreground),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Text(
                          text,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: foreground,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}
