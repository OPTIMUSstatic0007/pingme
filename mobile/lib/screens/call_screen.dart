import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/call/call_controller.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Full-screen call UI. Follows the controller and closes itself when the
/// call is over.
class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.controller});

  final CallController controller;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with SingleTickerProviderStateMixin {
  CallController get _call => widget.controller;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void initState() {
    super.initState();
    _call.addListener(_onChange);
    _syncPulse();
  }

  bool get _waiting =>
      _call.phase == CallPhase.outgoing || _call.phase == CallPhase.incoming || _call.phase == CallPhase.connecting;

  void _syncPulse() {
    if (_waiting && Motion.loops) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse.stop();
    }
  }

  void _onChange() {
    if (!mounted) return;
    if (_call.phase == CallPhase.idle) {
      Navigator.of(context).maybePop();
      return;
    }
    if (_call.phase == CallPhase.connected) HapticFeedback.mediumImpact();
    _syncPulse();
    setState(() {});
  }

  @override
  void dispose() {
    _call.removeListener(_onChange);
    _pulse.dispose();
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
    final theme = Theme.of(context);
    final name = _call.peer?.name ?? '';
    final inCall = _call.phase == CallPhase.connecting || _call.phase == CallPhase.connected;

    return PopScope(
      // Leaving the screen does not end the call by accident.
      canPop: _call.phase == CallPhase.idle || _call.phase == CallPhase.ended,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xFF0B0B1A),
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF2A2470), Color(0xFF14123A), Color(0xFF0B0B1A)],
                stops: [0, 0.45, 1],
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.xxl),
                child: SizedBox(
                  width: double.infinity, // centre everything horizontally
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.lock_outline_rounded, size: 14, color: Colors.white.withValues(alpha: 0.6)),
                          const SizedBox(width: 6),
                          Text(
                            'PingMe voice call',
                            style: theme.textTheme.labelMedium?.copyWith(color: Colors.white.withValues(alpha: 0.6)),
                          ),
                        ],
                      ),
                      const Spacer(),
                      SizedBox(
                        width: 220,
                        height: 220,
                        child: AnimatedBuilder(
                          animation: _pulse,
                          builder: (context, child) => Stack(
                            alignment: Alignment.center,
                            children: [
                              if (_waiting)
                                for (final offset in const [0.0, 0.5])
                                  _Ring(progress: (_pulse.value + offset) % 1),
                              child!,
                            ],
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 2),
                            ),
                            child: Avatar(name: name.isEmpty ? '?' : name, size: 128),
                          ),
                        ),
                      ),
                      const SizedBox(height: Space.xl),
                      Text(
                        name,
                        style: theme.textTheme.headlineMedium?.copyWith(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: Space.sm),
                      AnimatedSwitcher(
                        duration: Motion.fast,
                        child: Text(
                          _status,
                          key: ValueKey(_call.phase),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: _call.phase == CallPhase.ended
                                ? const Color(0xFFFCA5A5)
                                : Colors.white.withValues(alpha: 0.75),
                            fontWeight: FontWeight.w500,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const Spacer(flex: 2),
                      if (inCall)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _RoundButton(
                              icon: _call.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                              label: _call.muted ? 'Unmute' : 'Mute',
                              selected: _call.muted,
                              onTap: _call.toggleMute,
                            ),
                            _RoundButton(
                              icon: _call.speaker ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded,
                              label: _call.speaker ? 'Speaker' : 'Earpiece',
                              selected: _call.speaker,
                              onTap: _call.toggleSpeaker,
                            ),
                          ],
                        ),
                      const SizedBox(height: Space.xxl),
                      if (_call.phase == CallPhase.incoming)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _RoundButton(
                              icon: Icons.call_end_rounded,
                              label: 'Decline',
                              color: Brand.red,
                              onTap: _call.decline,
                            ),
                            _RoundButton(
                              icon: Icons.call_rounded,
                              label: 'Accept',
                              color: Brand.green,
                              onTap: _call.accept,
                            ),
                          ],
                        )
                      else if (_call.phase != CallPhase.ended && _call.phase != CallPhase.idle)
                        _RoundButton(
                          icon: Icons.call_end_rounded,
                          label: _call.phase == CallPhase.outgoing ? 'Cancel' : 'End call',
                          color: Brand.red,
                          onTap: _call.hangUp,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One expanding, fading ring around the avatar while the call rings.
class _Ring extends StatelessWidget {
  const _Ring({required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final size = 140 + 80 * progress;
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Brand.violet.withValues(alpha: 0.28 * (1 - progress)),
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
    final background = color ?? (selected ? Colors.white : Colors.white.withValues(alpha: 0.14));
    final foreground = color != null ? Colors.white : (selected ? const Color(0xFF14123A) : Colors.white);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: background,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: SizedBox(
              width: 72,
              height: 72,
              child: Icon(icon, color: foreground, size: 30, semanticLabel: label),
            ),
          ),
        ),
        const SizedBox(height: Space.sm),
        Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontWeight: FontWeight.w500)),
      ],
    );
  }
}
