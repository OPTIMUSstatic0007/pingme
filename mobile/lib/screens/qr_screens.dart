import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/contacts/contact_code.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Your QR code: friends scan it to start a chat with you, no typing.
class MyQrScreen extends StatelessWidget {
  const MyQrScreen({super.key, required this.name, required this.username, this.publicKey, this.imageUrl});

  final String name;
  final String username;
  final String? publicKey;
  final String? imageUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = ContactCode(username: username, publicKey: publicKey).encode();
    return Scaffold(
      appBar: AppBar(title: const Text('My QR code')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(Space.xl),
                  child: Column(
                    children: [
                      Avatar(name: name, size: 64, imageUrl: imageUrl),
                      const SizedBox(height: Space.md),
                      Text(name, style: theme.textTheme.titleLarge),
                      Text('@$username', style: theme.textTheme.bodyMedium),
                      const SizedBox(height: Space.lg),
                      // Always dark on white: scanners read that best, in dark mode too.
                      Container(
                        padding: const EdgeInsets.all(Space.md),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(Radii.md)),
                        child: QrImageView(
                          data: code,
                          size: 240,
                          eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Brand.ink),
                          dataModuleStyle:
                              const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Brand.ink),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: Space.lg),
              Text(
                'Friends tap New chat, then Scan QR code. Scanning it also checks your '
                'security code, so they see you as verified.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Camera view that closes with the first PingMe code it sees.
class ScanQrScreen extends StatefulWidget {
  const ScanQrScreen({super.key});

  @override
  State<ScanQrScreen> createState() => _ScanQrScreenState();
}

class _ScanQrScreenState extends State<ScanQrScreen> {
  final _scanner = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _done = false;
  bool _wrongCode = false;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      final code = ContactCode.parse(barcode.rawValue ?? '');
      if (code != null) {
        _done = true;
        HapticFeedback.mediumImpact();
        Navigator.of(context).pop(code);
        return;
      }
    }
    if (!_wrongCode && mounted) setState(() => _wrongCode = true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Scan QR code', style: TextStyle(color: Colors.white)),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _scanner,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(Space.xl),
                child: Text(
                  error.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'PingMe needs the camera to scan codes. Allow it in Android settings.'
                      : 'The camera could not start.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
          Center(
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(Radii.lg),
              ),
            ),
          ),
          Align(
            alignment: const Alignment(0, 0.75),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xl),
              child: Text(
                _wrongCode
                    ? "That's not a PingMe code. Ask your friend to open You, then My QR code."
                    : "Point the camera at your friend's PingMe QR code",
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
