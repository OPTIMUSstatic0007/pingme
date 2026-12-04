import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../services/call/call_controller.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import '../ui/people.dart';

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

  // Video renderers, created only once the call has video.
  RTCVideoRenderer? _localView;
  RTCVideoRenderer? _remoteView;
  bool _renderersReady = false;
  bool _controlsVisible = true;
  bool _swapped = false; // your camera big, theirs small
  Offset _pipOffset = const Offset(16, 96);

  @override
  void initState() {
    super.initState();
    _call.addListener(_onChange);
    _syncPulse();
    _syncVideo();
  }

  Future<void> _syncVideo() async {
    if (!_call.video) return;
    if (_localView == null) {
      _localView = RTCVideoRenderer();
      _remoteView = RTCVideoRenderer();
      try {
        await _localView!.initialize();
        await _remoteView!.initialize();
        _renderersReady = true;
      } catch (e) {
        debugPrint('[CallScreen] video renderers unavailable: $e');
        return;
      }
    }
    if (!_renderersReady || !mounted) return;
    if (_localView!.srcObject != _call.localVideo) _localView!.srcObject = _call.localVideo;
    if (_remoteView!.srcObject != _call.remoteStream) _remoteView!.srcObject = _call.remoteStream;
    setState(() {});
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
    _syncVideo();
    setState(() {});
  }

  /// Leave the call screen without hanging up (back does the same).
  Widget _minimizeButton() {
    final live = _call.phase != CallPhase.idle && _call.phase != CallPhase.ended;
    return SizedBox(
      width: 48,
      height: 48,
      child: live
          ? IconButton(
              tooltip: 'Back to chats (call continues)',
              icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white, size: 30),
              onPressed: () => Navigator.of(context).maybePop(),
            )
          : null,
    );
  }

  @override
  void dispose() {
    _call.removeListener(_onChange);
    _pulse.dispose();
    _localView?.srcObject = null;
    _remoteView?.srcObject = null;
    _localView?.dispose();
    _remoteView?.dispose();
    super.dispose();
  }

  String get _status => switch (_call.phase) {
        CallPhase.outgoing => 'Calling…',
        CallPhase.incoming => _call.video ? 'Incoming video call' : 'Incoming PingMe call',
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

    if (_call.video && _call.phase != CallPhase.incoming && _renderersReady) {
      return _videoLayout(context, name);
    }

    return PopScope(
      // Back leaves the screen and keeps the call going; a bar at the top
      // of the app leads back here.
      canPop: true,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xFF06140F),
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF0F4A3F), Color(0xFF0A2B25), Color(0xFF06140F)],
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
                        children: [
                          _minimizeButton(),
                          Expanded(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.lock_outline_rounded, size: 14, color: Colors.white.withValues(alpha: 0.6)),
                                const SizedBox(width: 6),
                                Text(
                                  _call.video ? 'PingMe video call' : 'PingMe voice call',
                                  style:
                                      theme.textTheme.labelMedium?.copyWith(color: Colors.white.withValues(alpha: 0.6)),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 48), // balances the button, keeps the label centred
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
                                for (final offset in const [0.0, 0.5]) _Ring(progress: (_pulse.value + offset) % 1),
                              child!,
                            ],
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 2),
                            ),
                            child: Avatar(
                              name: name.isEmpty ? '?' : name,
                              size: 128,
                              imageUrl: People.instance.byId(_call.peer?.id)?.avatarUrl,
                            ),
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
                              icon: Icons.videocam_rounded,
                              label: 'Video',
                              onTap: _call.toggleCamera,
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
                              icon: _call.video ? Icons.videocam_rounded : Icons.call_rounded,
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

  /// Full-screen video: the other person big, you small (tap to swap).
  Widget _videoLayout(BuildContext context, String name) {
    final theme = Theme.of(context);
    final connected = _call.phase == CallPhase.connected;
    final remoteLive = connected && _call.remoteCameraOn && _call.remoteStream != null;
    final localLive = _call.cameraOn && _call.localVideo != null;
    // While it rings, or when their camera is off, your own camera fills the screen.
    final showRemoteBig = remoteLive && (!_swapped || !localLive);
    final showLocalBig = !showRemoteBig && localLive;
    final pipIsRemote = showLocalBig && remoteLive;
    final pipIsLocal = showRemoteBig && localLive;
    final ended = _call.phase == CallPhase.ended;

    Widget local() => RTCVideoView(
          _localView!,
          mirror: _call.frontCamera,
          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
        );
    Widget remote() => RTCVideoView(
          _remoteView!,
          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
        );

    final size = MediaQuery.sizeOf(context);
    const pipW = 112.0, pipH = 168.0;

    return PopScope(
      canPop: true, // back keeps the call going (see above)
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xFF06140F),
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _controlsVisible = !_controlsVisible),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Big view.
                if (showRemoteBig)
                  remote()
                else if (showLocalBig)
                  local()
                else
                  _NoVideo(
                    name: name,
                    pulse: _pulse,
                    waiting: _waiting,
                    imageUrl: People.instance.byId(_call.peer?.id)?.avatarUrl,
                  ),
                if (!remoteLive && connected)
                  Align(
                    alignment: const Alignment(0, 0.45),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(Radii.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.videocam_off_rounded, size: 16, color: Colors.white70),
                          const SizedBox(width: 6),
                          Text("$name's camera is off", style: const TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                // Top scrim with name and status.
                AnimatedOpacity(
                  opacity: _controlsVisible || !connected ? 1 : 0,
                  duration: Motion.fast,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Container(
                      width: double.infinity,
                      padding:
                          EdgeInsets.fromLTRB(Space.xl, MediaQuery.paddingOf(context).top + Space.lg, Space.xl, 40),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xAA000000), Color(0x00000000)],
                        ),
                      ),
                      child: Column(
                        children: [
                          Align(alignment: Alignment.centerLeft, child: _minimizeButton()),
                          Text(name, style: theme.textTheme.headlineSmall?.copyWith(color: Colors.white)),
                          const SizedBox(height: Space.xs),
                          Text(
                            _status,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: ended ? const Color(0xFFFCA5A5) : Colors.white.withValues(alpha: 0.8),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Small draggable view.
                if (pipIsRemote || pipIsLocal)
                  Positioned(
                    right: _pipOffset.dx,
                    top: _pipOffset.dy,
                    width: pipW,
                    height: pipH,
                    child: GestureDetector(
                      onTap: () => setState(() => _swapped = !_swapped),
                      onPanUpdate: (d) => setState(() {
                        _pipOffset = Offset(
                          (_pipOffset.dx - d.delta.dx).clamp(8, size.width - pipW - 8),
                          (_pipOffset.dy + d.delta.dy).clamp(48, size.height - pipH - 160),
                        );
                      }),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Radii.md),
                          border: Border.all(color: Colors.white.withValues(alpha: 0.4), width: 1.5),
                          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16)],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: pipIsRemote ? remote() : local(),
                      ),
                    ),
                  ),
                // Controls (gone once the call has ended).
                if (!ended)
                  AnimatedSlide(
                    offset: _controlsVisible || !connected ? Offset.zero : const Offset(0, 1.2),
                    duration: Motion.medium,
                    curve: Curves.easeOutCubic,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        margin:
                            EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, MediaQuery.paddingOf(context).bottom + Space.lg),
                        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.md),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(Radii.pill),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _SmallButton(
                              icon: _call.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
                              tooltip: _call.muted ? 'Unmute' : 'Mute',
                              selected: _call.muted,
                              onTap: _call.toggleMute,
                            ),
                            _SmallButton(
                              icon: _call.cameraOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
                              tooltip: _call.cameraOn ? 'Turn camera off' : 'Turn camera on',
                              selected: !_call.cameraOn,
                              onTap: _call.toggleCamera,
                            ),
                            _SmallButton(
                              icon: Icons.cameraswitch_rounded,
                              tooltip: 'Switch camera',
                              onTap: _call.cameraOn ? _call.switchCamera : null,
                            ),
                            _SmallButton(
                              icon: _call.speaker ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded,
                              tooltip: _call.speaker ? 'Speaker' : 'Earpiece',
                              selected: !_call.speaker,
                              onTap: _call.toggleSpeaker,
                            ),
                            _SmallButton(
                              icon: Icons.call_end_rounded,
                              tooltip: _call.phase == CallPhase.outgoing ? 'Cancel' : 'End call',
                              color: Brand.red,
                              onTap: _call.hangUp,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Avatar on the call gradient, used when there is no video to show.
class _NoVideo extends StatelessWidget {
  const _NoVideo({required this.name, required this.pulse, required this.waiting, this.imageUrl});

  final String name;
  final String? imageUrl;
  final AnimationController pulse;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0F4A3F), Color(0xFF0A2B25), Color(0xFF06140F)],
          stops: [0, 0.45, 1],
        ),
      ),
      child: Center(
        child: SizedBox(
          width: 220,
          height: 220,
          child: AnimatedBuilder(
            animation: pulse,
            builder: (context, child) => Stack(
              alignment: Alignment.center,
              children: [
                if (waiting)
                  for (final offset in const [0.0, 0.5]) _Ring(progress: (pulse.value + offset) % 1),
                child!,
              ],
            ),
            child: Avatar(name: name.isEmpty ? '?' : name, size: 128, imageUrl: imageUrl),
          ),
        ),
      ),
    );
  }
}

/// Compact round control for the video call bar.
class _SmallButton extends StatelessWidget {
  const _SmallButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.color,
    this.selected = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final background = color ?? (selected ? Colors.white : Colors.white.withValues(alpha: 0.16));
    final foreground = color != null ? Colors.white : (selected ? const Color(0xFF0A2B25) : Colors.white);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: onTap == null ? Colors.white.withValues(alpha: 0.06) : background,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          child: SizedBox(
            width: 52,
            height: 52,
            child: Icon(icon, color: onTap == null ? Colors.white38 : foreground, size: 24),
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
          color: Brand.lime.withValues(alpha: 0.28 * (1 - progress)),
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
    final foreground = color != null ? Colors.white : (selected ? const Color(0xFF0A2B25) : Colors.white);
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
