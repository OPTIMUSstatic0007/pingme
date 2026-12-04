import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:path_provider/path_provider.dart';

import 'core/call_settings.dart';
import 'core/server_discovery.dart';
import 'screens/call_screen.dart';
import 'screens/widgets/ongoing_call_bar.dart';
import 'services/call/call_presence.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/identity/identity.dart';
import 'services/local/local_call_relay.dart';
import 'services/local/nearby_mode.dart';
import 'services/local/local_mode.dart';
import 'services/auth/auth_service.dart';
import 'services/call/call_controller.dart';
import 'services/call/call_media.dart';
import 'services/chat/chat_api.dart';
import 'services/chat/chat_cache.dart';
import 'services/blocks.dart';
import 'services/chat/chat_store.dart';
import 'services/push/push_service.dart';
import 'services/realtime/realtime_service.dart';
import 'ui/avatar_images.dart';
import 'ui/people.dart';
import 'ui/theme.dart';
import 'ui/theme_controller.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ThemeController.instance.load();
  await CallSettings.instance.load();
  try {
    // Needs android/app/google-services.json; without it the app runs with
    // push turned off.
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
    await FlutterCallkitIncoming.onBackgroundMessage(callkitBackgroundHandler);
    // Public server address published by go_live.py (Tailscale Funnel).
    await ServerDiscovery.resolve();
  } catch (e) {
    debugPrint('[main] Firebase not configured, push off: $e');
  }
  runApp(const PingMeApp());
}

class PingMeApp extends StatelessWidget {
  const PingMeApp({super.key});

  @override
  Widget build(BuildContext context) {
    final themes = ThemeController.instance;
    return ListenableBuilder(
      listenable: themes,
      builder: (context, _) => MaterialApp(
        title: 'PingMe',
        navigatorKey: navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: themes.mode,
        // "Tap to return to call" above every screen while a call is minimized.
        builder: (context, child) => OngoingCallBar(child: child ?? const SizedBox.shrink()),
        home: const AuthGate(),
      ),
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
      return const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2.5)));
    }
    if (!_auth.isSignedIn) return LoginScreen(auth: _auth);
    // Keyed by user so a different account gets fresh chat state.
    return SignedInShell(key: ValueKey(_auth.user!.id), auth: _auth);
  }
}

/// Lives while a user is signed in: owns the shared connection, chat state
/// and the call controller.
class SignedInShell extends StatefulWidget {
  const SignedInShell({
    super.key,
    required this.auth,
    this.chatApi,
    this.realtime,
    this.createMedia,
    this.chatCache,
  });

  final AuthService auth;

  /// Injected in tests; the app stores chats in a file on the phone.
  final ChatCache? chatCache;

  /// Injected in tests.
  final ChatApi? chatApi;
  final RealtimeService? realtime;
  final CallMedia Function()? createMedia;

  @override
  State<SignedInShell> createState() => _SignedInShellState();
}

class _SignedInShellState extends State<SignedInShell> with WidgetsBindingObserver {
  late final RealtimeService _realtime = widget.realtime ?? RealtimeService(auth: widget.auth);
  late final ChatStore _store = ChatStore(
    api: widget.chatApi ?? RestChatApi(widget.auth),
    myId: widget.auth.user!.id,
    sendFrame: _realtime.sendFrame,
  );
  late final CallController _calls = CallController(
    send: (to, type, payload) async {
      // Offline mode: calls with a contact on the same Wi-Fi.
      final local = _localCalls;
      if (local != null && local.routes(to, serverUp: _realtime.isConnected) && local.send(to, type, payload)) return;
      await _realtime.signaling.send(recipientId: to, type: type, payload: payload);
    },
    createMedia: widget.createMedia ?? WebRtcCallMedia.new,
    iceConfiguration: () async {
      // On the same Wi-Fi the phones reach each other directly: no STUN or
      // TURN servers (which need internet) are wanted.
      final peer = _calls.peer?.id;
      final local = _localCalls;
      if (local != null && peer != null && local.routes(peer, serverUp: _realtime.isConnected)) {
        return {'iceServers': <Map<String, dynamic>>[]};
      }
      return iceConfigurationFrom(await widget.auth.authorizedGet('/calls/ice-servers') as Map<String, dynamic>);
    },
    onCallUiShouldClose: PushService.endCallUi,
  );
  late final LocalMode? _local = widget.realtime == null ? LocalMode(identity: Identity.instance) : null;

  /// Bluetooth / Wi-Fi Direct to contacts nearby, for when there is no
  /// network at all. Chat only; calls need the same Wi-Fi.
  late final NearbyMode? _nearby = widget.realtime == null ? NearbyMode(identity: Identity.instance) : null;
  late final LocalCallRelay? _localCalls = _local == null
      ? null
      : LocalCallRelay(
          local: _local,
          myName: () => widget.auth.user?.name ?? 'PingMe',
          isFree: () => _calls.isFree,
          ringing: () => const {CallPhase.outgoing, CallPhase.incoming, CallPhase.connecting}.contains(_calls.phase),
          deliver: _calls.handleMessage,
        );
  Timer? _offlineTimer;
  bool _foreground = true;
  PushService? _push;
  bool _callScreenOpen = false;
  late final CallScreenGuard _screenGuard;

  @override
  void initState() {
    super.initState();
    AvatarImages.instance.fetch = widget.auth.authorizedBytes;
    BlockList.instance.attach(widget.auth);
    if (widget.realtime == null) BlockList.instance.load();
    _realtime.chatHandler = _store.handleEvent;
    _realtime.callHandler = _calls.handleMessage;
    _realtime.onConnected = () {
      _store.flushOutbox();
      Identity.instance.publish(widget.auth); // in case it failed earlier
    };
    _calls.addListener(_showCallScreenWhenNeeded);
    _screenGuard = CallScreenGuard(_calls);
    // After this frame: the bar listening to it sits above this widget,
    // and must not be told to rebuild in the middle of a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      CallPresence.controller.value = _calls;
      CallPresence.openScreen = _openCallScreen;
    });
    WidgetsBinding.instance.addObserver(this);
    _startLocalMode();
    if (widget.realtime == null) _startIdentity();
    _startChats();
    _realtime.start();
    // A restarted tunnel publishes a new address: follow it straight away.
    if (widget.realtime == null) ServerDiscovery.listen(_realtime.reconnectNow);
    if (widget.realtime == null && PushService.available) {
      _push = PushService(widget.auth)..onCallAccepted = _acceptFromLockScreen;
      _push!.start().catchError((Object e) => debugPrint('[Shell] push start failed: $e'));
    }
  }

  /// Load or create this phone's identity key, then publish its public half.
  Future<void> _startIdentity() async {
    try {
      await Identity.instance.attach(widget.auth.user!.id);
      await Identity.instance.publish(widget.auth);
    } catch (e) {
      debugPrint('[Shell] identity key unavailable: $e');
    }
  }

  /// Offline mode: talk to contacts on the same Wi-Fi while the server
  /// can't be reached (after a few seconds, so a quick reconnect doesn't
  /// start it) and the app is open.
  Future<void> _startLocalMode() async {
    final local = _local;
    if (local == null) return;
    LocalMode.current = local;
    final localCalls = _localCalls!;
    local
      ..onFrame = (peer, frame) {
        if (frame['type'] == 'local.call') {
          localCalls.handleFrame(peer, (frame['payload'] as Map? ?? const {}).cast<String, dynamic>());
        } else {
          _store.handleLocal(peer, frame);
        }
      }
      ..onPeerConnected = _store.localPeerConnected
      ..onPeerLost = localCalls.peerLost;
    // A call over Wi-Fi keeps offline mode running until it ends, even if
    // the server comes back or the app goes to the background.
    _calls.addListener(() {
      if (_calls.isFree) localCalls.callEnded();
    });
    localCalls.addListener(_updateLocalMode);
    final nearby = _nearby!;
    NearbyMode.current = nearby;
    nearby
      ..onFrame = (peer, frame) {
        if (frame['type'] != 'local.call') _store.handleLocal(peer, frame);
      }
      ..onPeerConnected = _store.localPeerConnected;
    _store.attachLocal(LocalLinks([local, nearby]));
    await local.load();
    await nearby.load();
    _realtime.addListener(_updateLocalMode);
    _updateLocalMode();
  }

  void _updateLocalMode() {
    final local = _local;
    if (local == null) return;
    final inLocalCall = _localCalls?.active ?? false;
    final offline = (!_realtime.isConnected && _foreground) || inLocalCall;
    if (inLocalCall) {
      _offlineTimer?.cancel();
      _offlineTimer = null;
      local.want(true);
    } else if (!offline) {
      _offlineTimer?.cancel();
      _offlineTimer = null;
      local.want(false);
    } else {
      _offlineTimer ??= Timer(const Duration(seconds: 4), () {
        _offlineTimer = null;
        if (!_realtime.isConnected && _foreground) local.want(true);
      });
    }
    _updateNearby();
  }

  Timer? _nearbyTimer;

  /// Nearby runs on the same rule: server unreachable and app open.
  void _updateNearby() {
    final nearby = _nearby;
    if (nearby == null) return;
    if (_realtime.isConnected || !_foreground) {
      _nearbyTimer?.cancel();
      _nearbyTimer = null;
      nearby.want(false);
    } else {
      _nearbyTimer ??= Timer(const Duration(seconds: 4), () {
        _nearbyTimer = null;
        if (!_realtime.isConnected && _foreground) nearby.want(true);
      });
    }
  }

  /// Saved chats first (instant, works offline), then the server's.
  Future<void> _startChats() async {
    try {
      final cache = widget.chatCache ??
          FileChatCache(await getApplicationDocumentsDirectory(), widget.auth.user!.id);
      _store.attachCache(cache);
      await _store.restore();
    } catch (e) {
      debugPrint('[Shell] chat cache unavailable: $e');
    }
    if (mounted) await _store.loadConversations();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android may kill a backgrounded app without warning: save first.
    if (state == AppLifecycleState.paused) _store.saveNow();
    _foreground = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    _updateLocalMode();
  }

  /// Open the call screen for any new call, wherever the user is in the app.
  void _showCallScreenWhenNeeded() {
    final ringing = _calls.phase == CallPhase.outgoing || _calls.phase == CallPhase.incoming;
    if (ringing) _openCallScreen();
  }

  /// Show the call screen (a new call, or back from the bar at the top).
  void _openCallScreen() {
    if (_callScreenOpen || !_calls.isActive) return;
    final navigator = navigatorKey.currentState;
    if (navigator == null) {
      debugPrint('[Call] no navigator yet; call screen not opened');
      return;
    }
    _callScreenOpen = true;
    CallPresence.screenOpen.value = true;
    navigator.push(MaterialPageRoute(builder: (_) => CallScreen(controller: _calls))).whenComplete(() {
      _callScreenOpen = false;
      CallPresence.screenOpen.value = false;
    });
  }

  /// Accept was tapped on the phone's incoming-call screen.
  void _acceptFromLockScreen(String callId) {
    _calls.expectAcceptedCall(callId);
    _realtime.ensureConnected();
  }

  Future<void> _signOut() async {
    await _store.clearCache(); // no messages left on the phone after sign-out
    await AvatarImages.instance.clear();
    People.instance.clear();
    BlockList.instance.attach(null);
    Identity.instance.detach();
    await _local?.want(false);
    await _nearby?.want(false);
    await _realtime.stop();
    await widget.auth.signOut(deviceToken: _push?.token);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _realtime.removeListener(_updateLocalMode);
    _offlineTimer?.cancel();
    if (LocalMode.current == _local) LocalMode.current = null;
    if (NearbyMode.current == _nearby) NearbyMode.current = null;
    _nearbyTimer?.cancel();
    _nearby?.dispose();
    _localCalls?.dispose();
    _local?.dispose();
    _calls.removeListener(_showCallScreenWhenNeeded);
    _screenGuard.dispose();
    if (CallPresence.controller.value == _calls) {
      CallPresence.controller.value = null;
      CallPresence.openScreen = null;
    }
    _calls.dispose();
    _push?.dispose();
    _realtime.dispose();
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HomeScreen(
        auth: widget.auth,
        realtime: _realtime,
        store: _store,
        calls: _calls,
        onSignOut: _signOut,
      );
}
