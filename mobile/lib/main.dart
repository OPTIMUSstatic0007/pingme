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
// Temporary test screen — Sprint 6.1
// Remove once voice-call UI is implemented.
// ---------------------------------------------------------------------------
class MicTestScreen extends StatefulWidget {
  const MicTestScreen({super.key});

  @override
  State<MicTestScreen> createState() => _MicTestScreenState();
}

class _MicTestScreenState extends State<MicTestScreen> {
  final WebRTCService _webrtc = WebRTCService();
  String _status = 'Tap the button to request microphone access.';
  bool _loading = false;
  bool _initialized = false;

  Future<void> _initMic() async {
    setState(() {
      _loading = true;
      _status = 'Requesting microphone…';
    });

    try {
      await _webrtc.initialize();

      final stream = _webrtc.localStream;

      setState(() {
        _status = 'Microphone initialized successfully';
        _initialized = true;
      });
    } catch (e) {
      setState(() {
        _status = 'Microphone permission denied';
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
      appBar: AppBar(title: const Text('Sprint 6.1 — Mic Test')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _initialized ? Icons.mic : Icons.mic_none,
                size: 64,
                color: _initialized
                    ? Colors.greenAccent
                    : Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 24),
              Text(
                _status,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 32),
              FilledButton.icon(
                onPressed: _loading || _initialized ? null : _initMic,
                icon: _loading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white70,
                        ),
                      )
                    : const Icon(Icons.mic),
                label: const Text('Initialize Microphone'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
