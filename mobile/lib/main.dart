import 'package:flutter/material.dart';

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
      home: const MicTestScreen(),
    );
  }
}

// ---------------------------------------------------------------------------
// Temporary test screen — Sprint 6.1 / 6.2
// Remove once voice-call UI is implemented.
// ---------------------------------------------------------------------------
class MicTestScreen extends StatefulWidget {
  const MicTestScreen({super.key});

  @override
  State<MicTestScreen> createState() => _MicTestScreenState();
}

class _MicTestScreenState extends State<MicTestScreen> {
  final WebRTCService _webrtc = WebRTCService();

  bool _loading = false;
  bool _micInitialized = false;
  bool _pcInitialized = false;
  String _status = 'Tap the button to request microphone access.';

  // Step 1 — Initialize microphone.
  Future<void> _initMic() async {
    setState(() {
      _loading = true;
      _status = 'Requesting microphone…';
    });

    try {
      await _webrtc.initialize();
      setState(() {
        _micInitialized = true;
        _status = '✓ Microphone initialized\n\nNow initialize PeerConnection.';
      });
    } catch (e) {
      setState(() {
        _status = 'Microphone permission denied';
      });
    } finally {
      setState(() => _loading = false);
    }
  }

  // Step 2 — Initialize PeerConnection.
  Future<void> _initPeerConnection() async {
    setState(() {
      _loading = true;
      _status = 'Creating PeerConnection…';
    });

    try {
      await _webrtc.initializePeerConnection();
      setState(() {
        _pcInitialized = true;
        _status = '✓ Microphone initialized\n'
            '✓ PeerConnection created\n'
            '✓ Audio track attached';
      });
    } catch (e) {
      setState(() {
        _status = 'PeerConnection failed: $e';
      });
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _webrtc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sprint 6.2 — WebRTC Test')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _pcInitialized
                    ? Icons.phone_in_talk
                    : _micInitialized
                        ? Icons.mic
                        : Icons.mic_none,
                size: 64,
                color: _pcInitialized
                    ? Colors.greenAccent
                    : _micInitialized
                        ? Colors.amberAccent
                        : Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 24),
              Text(
                _status,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 32),

              // Step 1 button — Initialize Microphone
              FilledButton.icon(
                onPressed:
                    _loading || _micInitialized ? null : _initMic,
                icon: _loading && !_micInitialized
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white70,
                        ),
                      )
                    : Icon(
                        _micInitialized ? Icons.check : Icons.mic,
                      ),
                label: const Text('Initialize Microphone'),
              ),
              const SizedBox(height: 16),

              // Step 2 button — Initialize PeerConnection
              FilledButton.icon(
                onPressed: _loading || !_micInitialized || _pcInitialized
                    ? null
                    : _initPeerConnection,
                icon: _loading && _micInitialized && !_pcInitialized
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white70,
                        ),
                      )
                    : Icon(
                        _pcInitialized ? Icons.check : Icons.phone_in_talk,
                      ),
                label: const Text('Initialize PeerConnection'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
