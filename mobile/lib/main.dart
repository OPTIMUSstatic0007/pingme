import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'core/app_config.dart';
import 'core/call_state.dart';
import 'core/call_timer.dart';
import 'screens/chat_list_screen.dart';
import 'screens/login_screen.dart';
import 'services/auth/auth_service.dart';
import 'services/chat/chat_api.dart';
import 'services/chat/chat_store.dart';
import 'services/push/push_service.dart';
import 'services/realtime/realtime_service.dart';
import 'services/signaling/signaling_service.dart';
import 'services/webrtc/webrtc_service.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    // Needs android/app/google-services.json; without it the app runs with
    // push turned off.
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
    await FlutterCallkitIncoming.onBackgroundMessage(callkitBackgroundHandler);
  } catch (e) {
    debugPrint('[main] Firebase not configured, push off: $e');
  }
  runApp(const PingMeApp());
}

class PingMeApp extends StatelessWidget {
  const PingMeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PingMe',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF6366F1),
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const AuthGate(),
    );
  }
}

/// Shows the login screen until there is a signed-in account.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key, this.auth});

  /// Injected in tests; the app creates its own.
  final AuthService? auth;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final AuthService _auth = widget.auth ?? AuthService();
  bool _restoring = true;

  @override
  void initState() {
    super.initState();
    _auth.addListener(_onAuthChanged);
    _auth.restoreSession().whenComplete(() {
      if (mounted) setState(() => _restoring = false);
    });
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_auth.isSignedIn) return LoginScreen(auth: _auth);
    // Keyed by user so a different account gets fresh chat state.
    return SignedInShell(key: ValueKey(_auth.user!.id), auth: _auth);
  }
}

/// Lives while a user is signed in: owns the shared connection and chat state.
class SignedInShell extends StatefulWidget {
  const SignedInShell({super.key, required this.auth, this.chatApi, this.realtime});

  final AuthService auth;

  /// Injected in tests.
  final ChatApi? chatApi;
  final RealtimeService? realtime;

  @override
  State<SignedInShell> createState() => _SignedInShellState();
}

class _SignedInShellState extends State<SignedInShell> {
  late final RealtimeService _realtime = widget.realtime ?? RealtimeService(auth: widget.auth);
  late final ChatStore _store = ChatStore(
    api: widget.chatApi ?? RestChatApi(widget.auth),
    myId: widget.auth.user!.id,
    sendFrame: _realtime.sendFrame,
  );
  PushService? _push;

  @override
  void initState() {
    super.initState();
    _realtime.chatHandler = _store.handleEvent;
    _realtime.onConnected = _store.flushOutbox;
    _store.loadConversations();
    _realtime.start();
    if (widget.realtime == null && PushService.available) {
      _push = PushService(widget.auth)..onCallAccepted = _openAcceptedCall;
      _push!.start().catchError((Object e) => debugPrint('[Shell] push start failed: $e'));
    }
  }

  /// Accept was tapped on the incoming-call screen: open the call screen,
  /// which accepts the call once the server hands it over.
  void _openAcceptedCall(String callId) {
    navigatorKey.currentState?.push(
      MaterialPageRoute(
        builder: (_) => SignalingTestScreen(
          auth: widget.auth,
          realtime: _realtime,
          autoAcceptCallId: callId,
        ),
      ),
    );
  }

  Future<void> _signOut() async {
    await _realtime.stop();
    await widget.auth.signOut(deviceToken: _push?.token);
  }

  @override
  void dispose() {
    _push?.dispose();
    _realtime.dispose();
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatListScreen(
        auth: widget.auth,
        realtime: _realtime,
        store: _store,
        onSignOut: _signOut,
      );
}

// ---------------------------------------------------------------------------
// Temporary test screen — Sprint 6.4
// Tests SDP Offer/Answer negotiation + ICE Candidate exchange over the
// existing WebSocket signaling server. Remove once voice-call UI is
// implemented.
// ---------------------------------------------------------------------------

/// Default signaling server URL — configured in [AppConfig].


class SignalingTestScreen extends StatefulWidget {
  const SignalingTestScreen({
    super.key,
    required this.auth,
    required this.realtime,
    this.autoAcceptCallId,
  });

  final AuthService auth;

  /// Set when the call was accepted on the phone's incoming-call screen.
  final String? autoAcceptCallId;

  /// The app's shared connection (chat and calls use the same one).
  final RealtimeService realtime;

  @override
  State<SignalingTestScreen> createState() => _SignalingTestScreenState();
}

class _SignalingTestScreenState extends State<SignalingTestScreen> {
  final WebRTCService _webrtc = WebRTCService();
  SignalingService get _signaling => widget.realtime.signaling;
  final CallTimer _callTimer = CallTimer();

  // UI state
  bool _loading = false;
  bool _initialized = false;
  bool _connected = false;
  String _status = 'Tap Initialize to start.';
  final List<String> _log = [];

  // Sprint 7.1 / 7.3 — Call state
  CallState _callState = CallState.idle;
  String? _remoteCallerId;

  // Sprint 7.3 — In-call control state
  bool _localMuted = false;
  bool _isSpeakerOn = false;
  String _callDuration = '00:00';

  // User IDs for testing
  /// Username of the person to call; resolved to [_targetUserId] on Call.
  final _targetIdController = TextEditingController();
  String? _targetUserId;

  /// The other person in the current call: the caller when we received the
  /// call, otherwise the person we called.
  String? get _peerId => _remoteCallerId ?? _targetUserId;

  PingMeUser get _me => widget.auth.user!;

  @override
  void initState() {
    super.initState();
    if (widget.autoAcceptCallId != null) _prepareAcceptedCall();
  }

  /// Get mic + connection ready; the server then hands over the waiting
  /// call and [_handleSignalingMessage] accepts it.
  Future<void> _prepareAcceptedCall() async {
    _addLog('▶ Call accepted on the lock screen, connecting…');
    await _initialize();
    await _connectSignaling();
  }

  // ---------------------------------------------------------------------------
  // Step 1 — Initialize mic + PeerConnection
  // ---------------------------------------------------------------------------
  Future<void> _initialize() async {
    setState(() {
      _loading = true;
      _status = 'Initializing…';
    });

    try {
      await _webrtc.initialize();
      _addLog('✓ Microphone initialized');

      await _webrtc.initializePeerConnection();
      _addLog('✓ PeerConnection created');
      _addLog('✓ Audio track attached');

      // Sprint 6.4 — Log the PeerConnection configuration for verification.
      // Both peers MUST use the same _iceServers config. Since both
      // instantiate WebRTCService (which uses a single static const),
      // they are guaranteed identical. We log it here for traceability.
      final config = WebRTCService.iceServers;
      print(
        '[main] PeerConnection config verification: '
        'iceServers=${config['iceServers']}',
      );
      _addLog('✓ PeerConnection config verified');

      // Wire up WebRTC callbacks (ICE + remote track).
      _wireWebrtcCallbacks();

      setState(() {
        _initialized = true;
        _status = 'Ready. Connect to signaling server.';
      });
    } catch (e) {
      _addLog('✗ Init failed: $e');
      setState(() => _status = 'Initialization failed: $e');
    } finally {
      setState(() => _loading = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Step 2 — Connect to signaling server
  // ---------------------------------------------------------------------------
  Future<void> _connectSignaling() async {
    setState(() {
      _loading = true;
      _status = 'Connecting to signaling server…';
    });

    try {
      // Use the app's shared connection; just listen for call messages.
      widget.realtime.callHandler = _handleSignalingMessage;
      await widget.realtime.ensureConnected();
      if (!widget.realtime.isConnected) {
        throw StateError('Server not reachable (${AppConfig.signalingServerUrl})');
      }

      _addLog('✓ Connected as "@${_me.username}"');

      setState(() {
        _connected = true;
        _status = 'Connected. Ready to call.';
      });
    } catch (e) {
      _addLog('✗ Signaling connection failed: $e');
      setState(() => _status = 'Connection failed: $e');
    } finally {
      setState(() => _loading = false);
    }
  }

  // ---------------------------------------------------------------------------
  // WebRTC callback wiring (extracted for re-use after cleanup)
  // ---------------------------------------------------------------------------

  /// Wire up [onIceCandidate], [onRemoteTrack], and [onPeerConnectionState]
  /// callbacks on [WebRTCService]. Called once during [_initialize] and again
  /// after [_endCall] re-creates the PeerConnection.
  void _wireWebrtcCallbacks() {
    // Sprint 6.4 — Wire up ICE candidate emission.
    // Every locally generated candidate is serialized and sent to the
    // target peer via the existing signaling channel.
    _webrtc.onIceCandidate = (RTCIceCandidate candidate) {
      final target = _peerId;
      if (target == null) return;

      // Serialize all available fields for the remote peer.
      final payload = <String, dynamic>{
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      };

      print(
        '[main] Outbound ICE candidate payload: '
        'candidate=${candidate.candidate}, '
        'sdpMid=${candidate.sdpMid}, '
        'sdpMLineIndex=${candidate.sdpMLineIndex}, '
        'to=$target',
      );

      _signaling.send(
        recipientId: target,
        type: 'ice-candidate',
        payload: payload,
      ).then((_) {
        _addLog('✓ ICE candidate sent to "$target"');
      }).catchError((Object error, StackTrace stackTrace) {
        _addLog('✗ ICE candidate send failed: $error');
        print('[main] ICE candidate send failed: $error');
        print('[main] ICE candidate send stack trace: $stackTrace');
      });
    };

    // Sprint 6.4 verification — Wire up remote track callback.
    // Sprint 7.2 — Route audio to earpiece when remote audio arrives.
    _webrtc.onRemoteTrack = (RTCTrackEvent event) {
      final track = event.track;
      _addLog('← Remote track: kind=${track.kind} '
          'enabled=${track.enabled} muted=${track.muted}');
      if (track.kind == 'audio') {
        // Sprint 7.2 — Route audio to earpiece.
        _webrtc.setAudioRouteToEarpiece().then((_) {
          _addLog('✓ Audio routed to earpiece');
        }).catchError((Object e) {
          _addLog('✗ Earpiece routing failed: $e');
        });
      }
    };

    // Sprint 7.3 — Wire up PeerConnection state callback.
    // This is the single source of truth for detecting media-connected state.
    // Timer starts here; all timer lifecycle is managed from this callback
    // and _endCall only.
    _webrtc.onPeerConnectionState = (RTCPeerConnectionState state) {
      print('[main] onPeerConnectionState: $state');

      if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        // Guard: only transition if we're in the connecting state.
        if (_callState == CallState.connecting) {
          if (mounted) {
            setState(() {
              _callState = CallState.connected;
              _status = 'Connected';
            });
          }
          // Start timer — single orchestration path.
          _callTimer.start();
          _addLog('✓ Call connected — timer started');
        }
      }
    };

    // Sprint 7.3 — Wire up timer tick for UI updates.
    _callTimer.onTick = (formatted) {
      if (mounted) {
        setState(() => _callDuration = formatted);
      }
    };
  }

  // ---------------------------------------------------------------------------
  // Sprint 7.1 — Call invitation helpers
  // ---------------------------------------------------------------------------

  /// Reset all call-invitation state back to [CallState.idle].
  ///
  /// Centralised cleanup avoids duplicated reset logic across accept, reject,
  /// cancel, and error paths.
  void _resetCallState() {
    PushService.endCallUi(); // close the phone's incoming-call screen, if any
    if (!mounted) return;
    setState(() {
      _callState = CallState.idle;
      _remoteCallerId = null;
      _status = 'Connected. Ready to call.';
    });
  }

  /// Caller: send a `call` invitation to the target user.
  Future<void> _sendCallInvitation() async {
    final username = _targetIdController.text.trim();
    if (username.isEmpty) {
      _addLog('✗ Type the username of the person to call');
      return;
    }

    try {
      final person = await widget.auth.lookupUser(username);
      _targetUserId = person.id;
    } on AuthFailure catch (e) {
      _addLog('✗ @$username: ${e.message}');
      setState(() => _status = 'Cannot call @$username: ${e.message}');
      return;
    }

    final target = _targetUserId!;
    print('[main] Sending CALL invitation to "$target"');
    _addLog('▶ Sending call invitation to "@$username"…');

    try {
      await _signaling.send(
        recipientId: target,
        type: 'call',
        payload: <String, dynamic>{},
      );
      print('[main] Sent CALL to "$target"');
      _addLog('✓ Call invitation sent to "$target"');

      setState(() {
        _callState = CallState.calling;
        _status = 'Calling "@$username"…';
      });
    } catch (e) {
      _addLog('✗ Failed to send call invitation: $e');
      print('[main] Failed to send CALL: $e');
    }
  }

  /// Receiver: accept an incoming call invitation.
  Future<void> _acceptCall() async {
    final caller = _remoteCallerId;
    if (caller == null) return;

    print('[main] Sending ACCEPT to "$caller"');
    _addLog('▶ Accepting call from "$caller"…');

    try {
      await _signaling.send(
        recipientId: caller,
        type: 'accept',
        payload: <String, dynamic>{},
      );
      print('[main] Sent ACCEPT to "$caller"');
      _addLog('✓ Call accepted — sent to "$caller"');

      setState(() {
        _callState = CallState.connecting;
        _status = 'Connecting…';
      });
    } catch (e) {
      _addLog('✗ Failed to send accept: $e');
      print('[main] Failed to send ACCEPT: $e');
    }
  }

  /// Receiver: reject an incoming call invitation.
  Future<void> _rejectCall() async {
    final caller = _remoteCallerId;
    if (caller == null) return;

    print('[main] Sending REJECT to "$caller"');
    _addLog('▶ Rejecting call from "$caller"…');

    try {
      await _signaling.send(
        recipientId: caller,
        type: 'reject',
        payload: <String, dynamic>{},
      );
      print('[main] Sent REJECT to "$caller"');
      _addLog('✓ Call rejected — sent to "$caller"');
    } catch (e) {
      _addLog('✗ Failed to send reject: $e');
      print('[main] Failed to send REJECT: $e');
    }

    _resetCallState();
  }

  /// Caller: cancel an outgoing call before the receiver answers.
  Future<void> _cancelCall() async {
    final target = _targetUserId;
    if (target == null) return;
    print('[main] Sending CANCEL to "$target"');
    _addLog('▶ Cancelling call to "$target"…');

    try {
      await _signaling.send(
        recipientId: target,
        type: 'cancel',
        payload: <String, dynamic>{},
      );
      print('[main] Sent CANCEL to "$target"');
      _addLog('✓ Call cancelled — sent to "$target"');
    } catch (e) {
      _addLog('✗ Failed to send cancel: $e');
      print('[main] Failed to send CANCEL: $e');
    }

    _resetCallState();
  }

  // ---------------------------------------------------------------------------
  // Sprint 7.2 — Call termination
  // ---------------------------------------------------------------------------

  /// End the current call, clean up WebRTC resources, re-create the
  /// PeerConnection, and return to [CallState.idle].
  ///
  /// This is the **single cleanup entry-point** for all end-of-call paths:
  /// local hang-up, remote hang-up, and future timeout/busy/failure.
  ///
  /// Set [sendHangup] to `true` when the local user initiates the hang-up
  /// (so the remote peer is notified). Set to `false` when responding to an
  /// incoming `hangup` message (no need to echo it back).
  Future<void> _endCall({required bool sendHangup}) async {
    PushService.endCallUi();
    print('[main] _endCall() — sendHangup=$sendHangup');
    _addLog('▶ Ending call…');

    // 1. Stop timer — single orchestration path (start in
    //    onPeerConnectionState, stop + reset here only).
    _callTimer.stop();

    // 2. Notify remote peer if this is a local hang-up.
    final target = _peerId;
    if (sendHangup && target != null) {
      print('[main] Sending HANGUP to "$target"');
      try {
        await _signaling.send(
          recipientId: target,
          type: 'hangup',
          payload: <String, dynamic>{},
        );
        print('[main] Sent HANGUP to "$target"');
        _addLog('✓ Hangup sent to "$target"');
      } catch (e) {
        _addLog('✗ Failed to send hangup: $e');
        print('[main] Failed to send HANGUP: $e');
      }
    }

    // 3. Tear down WebRTC (PeerConnection, audio route, callbacks).
    //    endCall() resets _localMuted, _isSpeakerOn, and restores earpiece.
    _addLog('▶ Closing PeerConnection…');
    await _webrtc.endCall();
    _addLog('✓ PeerConnection closed');

    // 4. Re-create PeerConnection so user can call again immediately.
    try {
      _addLog('▶ Re-creating PeerConnection…');
      await _webrtc.initializePeerConnection();
      _addLog('✓ PeerConnection re-created');

      // 5. Re-wire callbacks for the new PeerConnection.
      _wireWebrtcCallbacks();
      _addLog('✓ Callbacks re-wired');
    } catch (e) {
      _addLog('✗ PeerConnection re-creation failed: $e');
      print('[main] PeerConnection re-creation failed: $e');
      // Graceful degradation: user will need to press Initialize.
      if (mounted) {
        setState(() => _initialized = false);
      }
    }

    // 6. Reset call state + Sprint 7.3 UI state → idle.
    _callTimer.reset();
    if (mounted) {
      setState(() {
        _callState = CallState.idle;
        _remoteCallerId = null;
        _localMuted = false;
        _isSpeakerOn = false;
        _callDuration = '00:00';
        _status = 'Connected. Ready to call.';
      });
    }
    _addLog('✓ Cleanup complete. Ready for next call.');
    print('[main] _endCall() complete. State=idle.');
  }

  // ---------------------------------------------------------------------------
  // Step 3 — Caller: create offer and send
  // ---------------------------------------------------------------------------
  Future<void> _callUser() async {
    setState(() {
      _loading = true;
      _status = 'Creating offer…';
    });

    try {
      final offer = await _webrtc.createOffer();
      _addLog('✓ Offer created');
      _addLog('  signalingState: ${_webrtc.peerConnection?.signalingState}');

      final target = _peerId;
      if (target == null) throw StateError('No one to send the offer to');
      await _signaling.send(
        recipientId: target,
        type: 'offer',
        payload: offer,
      );
      _addLog('✓ Offer sent');

      setState(() => _status = 'Offer sent. Waiting for answer…');
    } catch (e) {
      _addLog('✗ Call failed: $e');
      setState(() => _status = 'Call failed: $e');
    } finally {
      setState(() => _loading = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Handle incoming signaling messages
  // ---------------------------------------------------------------------------
  Future<void> _handleSignalingMessage(Map<String, dynamic> message) async {
    final type = message['type'] as String;
    final from = message['from'] as String;
    final payload = message['payload'] as Map<String, dynamic>;

    if (type == 'offer') {
      _addLog('← Offer received from "$from"');

      try {
        // 1. Set remote description (the offer).
        await _webrtc.setRemoteDescription(payload);
        _addLog('✓ Remote description set (offer)');

        // 2. Create an answer.
        final answer = await _webrtc.createAnswer();
        _addLog('✓ Answer created');
        _addLog('  signalingState: ${_webrtc.peerConnection?.signalingState}');

        // 3. Send the answer back.
        await _signaling.send(
          recipientId: from,
          type: 'answer',
          payload: answer,
        );
        _addLog('✓ Answer sent to "$from"');

        setState(() => _status = 'Answer sent. SDP negotiation complete.');
      } catch (e) {
        _addLog('✗ Failed to handle offer: $e');
        setState(() => _status = 'Failed to handle offer: $e');
      }
    } else if (type == 'answer') {
      _addLog('← Answer received from "$from"');

      try {
        await _webrtc.setRemoteDescription(payload);
        _addLog('✓ Remote description set (answer)');
        _addLog('  signalingState: ${_webrtc.peerConnection?.signalingState}');

        setState(() => _status = 'SDP negotiation complete!');
      } catch (e) {
        _addLog('✗ Failed to handle answer: $e');
        setState(() => _status = 'Failed to handle answer: $e');
      }
    } else if (type == 'ice-candidate') {
      // Sprint 6.4 — Receive and add remote ICE candidate.
      _addLog('← ICE candidate from "$from"');

      // Log inbound payload for debugging serialization round-trip.
      print(
        '[main] Inbound ICE candidate payload: '
        'from=$from, '
        'candidate=${payload['candidate']}, '
        'sdpMid=${payload['sdpMid']}, '
        'sdpMLineIndex=${payload['sdpMLineIndex']}',
      );

      try {
        final candidate = RTCIceCandidate(
          payload['candidate'] as String?,
          payload['sdpMid'] as String?,
          payload['sdpMLineIndex'] as int?,
        );

        await _webrtc.addIceCandidate(candidate);
        _addLog('✓ ICE candidate added');
      } catch (e) {
        _addLog('✗ Failed to add ICE candidate: $e');
        print('[main] Failed to add ICE candidate from $from: $e');
      }
    }

    // -----------------------------------------------------------------------
    // Sprint 7.1 — Call invitation messages
    // -----------------------------------------------------------------------
    else if (type == 'call' &&
        widget.autoAcceptCallId != null &&
        payload['call_id'] == widget.autoAcceptCallId) {
      _remoteCallerId = from;
      _addLog('← Waiting call from "$from" (accepted on the lock screen)');
      setState(() => _callState = CallState.incoming);
      await _acceptCall();
    } else if (type == 'call') {
      print('[main] Received CALL from "$from"');
      _addLog('← Call invitation from "$from"');

      setState(() {
        _callState = CallState.incoming;
        _remoteCallerId = from;
        _status = 'Incoming call from "$from"…';
      });
    } else if (type == 'accept') {
      print('[main] Received ACCEPT from "$from"');
      _addLog('← Call accepted by "$from"');

      setState(() {
        _callState = CallState.connecting;
        _status = 'Connecting…';
      });

      // The caller now initiates the existing offer/answer flow.
      await _callUser();
    } else if (type == 'reject') {
      print('[main] Received REJECT from "$from"');
      _addLog('← Call rejected by "$from"');

      _resetCallState();
      _addLog('ℹ Call rejected. Returned to idle.');
    } else if (type == 'cancel') {
      print('[main] Received CANCEL from "$from"');
      _addLog('← Call cancelled by "$from"');

      _resetCallState();
      _addLog('ℹ Call cancelled by caller. Returned to idle.');
    }

    // -----------------------------------------------------------------------
    // Sprint 7.2 — Call termination
    // -----------------------------------------------------------------------
    else if (type == 'hangup') {
      print('[main] Received HANGUP from "$from"');
      _addLog('← Hang up from "$from"');

      await _endCall(sendHangup: false);
      _addLog('ℹ Call ended by remote. Returned to idle.');
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------
  void _addLog(String entry) {
    setState(() => _log.add(entry));
  }

  // ---------------------------------------------------------------------------
  // Sprint 7.3 — Mute / Speaker toggle handlers
  // ---------------------------------------------------------------------------

  /// Toggle local microphone mute. Purely local — no signaling.
  void _toggleMute() {
    final newState = _webrtc.toggleMute();
    setState(() {
      _localMuted = newState;
    });
    _addLog(newState ? '🔇 Microphone muted' : '🔊 Microphone unmuted');
  }

  /// Toggle between earpiece and loudspeaker.
  Future<void> _toggleSpeaker() async {
    final newState = await _webrtc.toggleSpeaker();
    setState(() {
      _isSpeakerOn = newState;
    });
    _addLog(newState ? '🔈 Speaker ON' : '🔈 Earpiece');
  }

  @override
  void dispose() {
    _callTimer.dispose();
    widget.realtime.callHandler = null;  // the shared connection stays open
    _webrtc.dispose();
    _targetIdController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Call test · @${_me.username}')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // --- User ID fields ---
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _targetIdController,
                    decoration: const InputDecoration(
                      labelText: 'Username to call',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // --- Status ---
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _status,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            const SizedBox(height: 16),

            // --- Action buttons ---
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                // Initialize
                FilledButton.icon(
                  onPressed: _loading || _initialized ? null : _initialize,
                  icon: Icon(_initialized ? Icons.check : Icons.mic),
                  label: const Text('Initialize'),
                ),
                // Connect
                FilledButton.icon(
                  onPressed: _loading || !_initialized || _connected
                      ? null
                      : _connectSignaling,
                  icon: Icon(_connected ? Icons.check : Icons.wifi),
                  label: const Text('Connect'),
                ),
                // Call — Sprint 7.1: sends invitation instead of raw offer
                FilledButton.icon(
                  onPressed: _loading || !_connected ||
                      _callState != CallState.idle
                      ? null
                      : _sendCallInvitation,
                  icon: const Icon(Icons.call),
                  label: const Text('Call'),
                ),
                // Diagnose — manually trigger getStats() dump
                FilledButton.icon(
                  onPressed: !_initialized ? null : () async {
                    _addLog('▶ Running ICE diagnostics...');
                    await _webrtc.printDiagnostics(trigger: 'manual-button');
                    _addLog('✓ Diagnostics printed to console');
                  },
                  icon: const Icon(Icons.bug_report),
                  label: const Text('Diagnose'),
                ),
              ],
            ),

            // --- Sprint 7.3: Calling banner (was "outgoing" in 7.1) ---
            if (_callState == CallState.calling)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade900,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.indigoAccent.withValues(alpha: 0.5)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.call_made, color: Colors.indigoAccent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Calling "${_targetIdController.text}"…',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 14),
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _cancelCall,
                      icon: const Icon(Icons.call_end, color: Colors.redAccent),
                      label: const Text('Cancel'),
                    ),
                  ],
                ),
              ),

            // --- Sprint 7.1: Incoming call banner ---
            if (_callState == CallState.incoming)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.green.shade900,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.greenAccent.withValues(alpha: 0.5)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.call_received,
                        color: Colors.greenAccent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Incoming call from "${_remoteCallerId ?? '?'}"',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 14),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: _rejectCall,
                      icon: const Icon(Icons.call_end, color: Colors.redAccent),
                      label: const Text('Reject'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _acceptCall,
                      icon: const Icon(Icons.call, color: Colors.white),
                      label: const Text('Accept'),
                    ),
                  ],
                ),
              ),

            // --- Sprint 7.3: Connecting banner ---
            if (_callState == CallState.connecting)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.indigo.shade900,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.indigoAccent.withValues(alpha: 0.5)),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16, height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.indigoAccent),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text('Connecting…',
                          style: TextStyle(
                              color: Colors.white, fontSize: 14)),
                    ),
                    FilledButton.icon(
                      onPressed: () => _endCall(sendHangup: true),
                      icon: const Icon(Icons.call_end, color: Colors.white),
                      label: const Text('Cancel'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                      ),
                    ),
                  ],
                ),
              ),

            // --- Sprint 7.3: Connected banner with mute, speaker, timer ---
            if (_callState == CallState.connected)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.green.shade900,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.greenAccent.withValues(alpha: 0.5)),
                ),
                child: Column(
                  children: [
                    // Timer display
                    Text(
                      _callDuration,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 18,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        // Mute button
                        IconButton(
                          onPressed: _toggleMute,
                          icon: Icon(
                            _localMuted ? Icons.mic_off : Icons.mic,
                            color: _localMuted
                                ? Colors.redAccent
                                : Colors.white,
                          ),
                          tooltip: _localMuted ? 'Unmute' : 'Mute',
                        ),
                        // Speaker button
                        IconButton(
                          onPressed: _toggleSpeaker,
                          icon: Icon(
                            _isSpeakerOn
                                ? Icons.volume_up
                                : Icons.hearing,
                            color: _isSpeakerOn
                                ? Colors.amberAccent
                                : Colors.white,
                          ),
                          tooltip: _isSpeakerOn ? 'Earpiece' : 'Speaker',
                        ),
                        // End call button
                        FilledButton.icon(
                          onPressed: () => _endCall(sendHangup: true),
                          icon: const Icon(
                              Icons.call_end, color: Colors.white),
                          label: const Text('End Call'),
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.redAccent,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 16),

            // --- Log output ---
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: _log.isEmpty
                    ? Text(
                        'Logs will appear here…',
                        style: TextStyle(
                          color: Colors.grey.shade600,
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      )
                    : ListView.builder(
                        itemCount: _log.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text(
                            _log[index],
                            style: TextStyle(
                              color: _log[index].startsWith('✗')
                                  ? Colors.redAccent
                                  : _log[index].startsWith('✓')
                                      ? Colors.greenAccent
                                      : _log[index].startsWith('←')
                                          ? Colors.amberAccent
                                          : Colors.white70,
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
