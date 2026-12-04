import 'package:flutter/material.dart';

import '../../services/call/call_controller.dart';
import '../../services/call/call_presence.dart';

/// A green bar across the top of the app while a call goes on behind the
/// screens (after back or the ⌄ button on the call screen). Tap it to return.
class OngoingCallBar extends StatelessWidget {
  const OngoingCallBar({super.key, required this.child, this.call, this.screenOpen});

  final Widget child;

  /// Injected in tests; the app uses [CallPresence].
  final CallController? call;
  final ValueNotifier<bool>? screenOpen;

  static const color = Color(0xFF0E7C5A);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CallController?>(
      valueListenable: CallPresence.controller,
      builder: (context, present, _) {
        final call = this.call ?? present;
        final open = screenOpen ?? CallPresence.screenOpen;
        if (call == null) return child;
        return ListenableBuilder(
          listenable: Listenable.merge([call, open]),
          builder: (context, _) {
            final live = call.phase != CallPhase.idle && call.phase != CallPhase.ended;
            if (!live || open.value) return child;
            return Column(
              children: [
                _Bar(call: call),
                // The screens below no longer sit under the status bar.
                Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: child)),
              ],
            );
          },
        );
      },
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.call});
  final CallController call;

  @override
  Widget build(BuildContext context) {
    final name = call.peer?.name ?? '';
    final status = switch (call.phase) {
      CallPhase.incoming => 'Incoming call from $name · Tap to answer',
      CallPhase.outgoing => 'Calling $name… · Tap to return',
      CallPhase.connecting => 'Connecting to $name… · Tap to return',
      _ => '$name · ${call.duration} · Tap to return to call',
    };
    return Material(
      color: OngoingCallBar.color,
      child: InkWell(
        onTap: CallPresence.openScreen,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(call.video ? Icons.videocam_rounded : Icons.call_rounded, color: Colors.white, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (call.muted) const Icon(Icons.mic_off_rounded, color: Colors.white70, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
