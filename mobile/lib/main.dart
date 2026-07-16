import 'package:flutter/material.dart';

import 'services/signaling/signaling_service.dart';
import 'services/webrtc/webrtc_service.dart';

void main() {
  runApp(const PingMeApp());
}

class PingMeApp extends StatelessWidget {
  const PingMeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PingMe',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF6366F1),
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const SignalingTestScreen(),
    );
  }
}

// ---------------------------------------------------------------------------
// Temporary test screen — Sprint 6.3
// Tests SDP Offer/Answer negotiation over the existing WebSocket signaling
// server. Remove once voice-call UI is implemented.
// ---------------------------------------------------------------------------

/// Default signaling server URL.
/// Android emulator uses 10.0.2.2 to reach host localhost.
const _kDefaultServerUrl = 'ws://10.0.2.2:8000';


class SignalingTestScreen extends StatefulWidget {
  const SignalingTestScreen({super.key});

  @override
  State<SignalingTestScreen> createState() => _SignalingTestScreenState();
}

class _SignalingTestScreenState extends State<SignalingTestScreen> {
  final WebRTCService _webrtc = WebRTCService();
  final SignalingService _signaling = SignalingService();

  // UI state
  bool _loading = false;
  bool _initialized = false;
  bool _connected = false;
  String _status = 'Tap Initialize to start.';
  final List<String> _log = [];

  // User IDs for testing
  final _userIdController = TextEditingController(text: 'user1');
  final _targetIdController = TextEditingController(text: 'user2');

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
      // Listen for incoming signaling messages.
      _signaling.onMessage = _handleSignalingMessage;

      await _signaling.connect(
        userId: _userIdController.text,
        serverUrl: _kDefaultServerUrl,
      );

      _addLog('✓ Connected as "${_userIdController.text}"');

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

      await _signaling.send(
        recipientId: _targetIdController.text,
        type: 'offer',
        payload: offer,
      );
      _addLog('✓ Offer sent to "${_targetIdController.text}"');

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
    }
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------
  void _addLog(String entry) {
    setState(() => _log.add(entry));
  }

  @override
  void dispose() {
    _signaling.disconnect();
    _webrtc.dispose();
    _userIdController.dispose();
    _targetIdController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sprint 6.3 — SDP Test')),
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
                    controller: _userIdController,
                    decoration: const InputDecoration(
                      labelText: 'My User ID',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    enabled: !_connected,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _targetIdController,
                    decoration: const InputDecoration(
                      labelText: 'Target User ID',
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
                // Call
                FilledButton.icon(
                  onPressed: _loading || !_connected ? null : _callUser,
                  icon: const Icon(Icons.call),
                  label: const Text('Call User'),
                ),
              ],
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
