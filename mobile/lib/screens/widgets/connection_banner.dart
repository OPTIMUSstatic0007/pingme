import 'package:flutter/material.dart';

import '../../services/realtime/realtime_service.dart';

/// Thin strip shown while there is no live connection to the server.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.realtime, this.pending = 0});

  final RealtimeService realtime;
  final int pending;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: realtime,
      builder: (context, _) {
        if (realtime.isConnected) return const SizedBox.shrink();
        final connecting = realtime.status == RealtimeStatus.connecting;
        final scheme = Theme.of(context).colorScheme;
        final waiting = pending > 0 ? ' $pending message(s) will send when it is back.' : '';
        return Material(
          color: connecting ? scheme.secondaryContainer : scheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: connecting
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : const Icon(Icons.wifi_off, size: 16),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    connecting ? 'Connecting…' : 'Waiting for Wi-Fi…$waiting',
                    style: Theme.of(context).textTheme.bodySmall,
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
