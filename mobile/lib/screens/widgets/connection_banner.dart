import 'package:flutter/material.dart';

import '../../services/realtime/realtime_service.dart';
import '../../ui/theme.dart';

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
        final connected = realtime.isConnected;
        final connecting = realtime.status == RealtimeStatus.connecting;
        final scheme = Theme.of(context).colorScheme;
        final waiting = pending > 0 ? ' $pending message(s) will send when it is back.' : '';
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
                    color: connecting ? scheme.secondaryContainer : scheme.errorContainer,
                    borderRadius: BorderRadius.circular(Radii.sm),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: connecting
                            ? CircularProgressIndicator(strokeWidth: 2, color: scheme.onSecondaryContainer)
                            : Icon(Icons.wifi_off_rounded, size: 16, color: scheme.onErrorContainer),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Text(
                          connecting ? 'Connecting…' : 'Waiting for Wi-Fi…$waiting',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: connecting ? scheme.onSecondaryContainer : scheme.onErrorContainer,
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
