import 'package:flutter/material.dart';

import '../services/call/call_controller.dart';

/// Full-screen call UI. Follows the controller and closes itself when the
/// call is over.
class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.controller});

  final CallController controller;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  CallController get _call => widget.controller;

  @override
  void initState() {
    super.initState();
    _call.addListener(_onChange);
  }

  void _onChange() {
    if (_call.phase == CallPhase.idle && mounted) {
      Navigator.of(context).maybePop();
    } else if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _call.removeListener(_onChange);
    super.dispose();
  }

  String get _status => switch (_call.phase) {
        CallPhase.outgoing => 'Calling…',
        CallPhase.incoming => 'Incoming PingMe call',
        CallPhase.connecting => 'Connecting…',
        CallPhase.connected => _call.duration,
        CallPhase.ended => _call.endReason ?? 'Call ended',
        CallPhase.idle => '',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = _call.peer?.name ?? '';
    final inCall = _call.phase == CallPhase.connecting ||
        _call.phase == CallPhase.connected;

    return PopScope(
      // Leaving the screen does not end the call by accident.
      canPop: _call.phase == CallPhase.idle || _call.phase == CallPhase.ended,
      child: Scaffold(
        backgroundColor: scheme.surfaceContainerLowest,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: SizedBox(
              width: double.infinity, // centre everything horizontally
              child: Column(
                children: [
                  const Spacer(),
                  CircleAvatar(
                    radius: 56,
                    backgroundColor: scheme.primaryContainer,
                    child: Text(
                      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                      style: TextStyle(
                          fontSize: 48, color: scheme.onPrimaryContainer),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(name, style: Theme.of(context).textTheme.headlineMedium),
                  const SizedBox(height: 8),
                  Text(
                    _status,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: _call.phase == CallPhase.ended
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(flex: 2),
                  if (inCall)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _RoundButton(
                          icon: _call.muted ? Icons.mic_off : Icons.mic,
                          label: _call.muted ? 'Unmute' : 'Mute',
                          selected: _call.muted,
                          onTap: _call.toggleMute,
                        ),
                        _RoundButton(
                          icon: _call.speaker
                              ? Icons.volume_up
                              : Icons.phone_in_talk,
                          label: _call.speaker ? 'Speaker' : 'Earpiece',
                          selected: _call.speaker,
                          onTap: _call.toggleSpeaker,
                        ),
                      ],
                    ),
                  const SizedBox(height: 32),
                  if (_call.phase == CallPhase.incoming)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _RoundButton(
                          icon: Icons.call_end,
                          label: 'Decline',
                          color: Colors.red,
                          onTap: _call.decline,
                        ),
                        _RoundButton(
                          icon: Icons.call,
                          label: 'Accept',
                          color: Colors.green,
                          onTap: _call.accept,
                        ),
                      ],
                    )
                  else if (_call.phase != CallPhase.ended &&
                      _call.phase != CallPhase.idle)
                    _RoundButton(
                      icon: Icons.call_end,
                      label: _call.phase == CallPhase.outgoing
                          ? 'Cancel'
                          : 'End call',
                      color: Colors.red,
                      onTap: _call.hangUp,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background =
        color ?? (selected ? scheme.primary : scheme.surfaceContainerHighest);
    final foreground =
        color != null || selected ? Colors.white : scheme.onSurface;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 72,
              height: 72,
              child:
                  Icon(icon, color: foreground, size: 32, semanticLabel: label),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(label),
      ],
    );
  }
}
