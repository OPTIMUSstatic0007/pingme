import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Camera resolution for video calls, with a bitrate cap that matches it.
enum VideoQuality {
  p480(label: '480p', width: 854, height: 480, maxBitrate: 900000),
  p720(label: '720p', width: 1280, height: 720, maxBitrate: 1800000),
  p1080(label: '1080p', width: 1920, height: 1080, maxBitrate: 3500000);

  const VideoQuality({
    required this.label,
    required this.width,
    required this.height,
    required this.maxBitrate,
  });

  final String label;
  final int width;
  final int height;

  /// Bits per second the phone may send at most.
  final int maxBitrate;

  /// Rough data use for a minute of video, sending and receiving.
  String get perMinute => switch (this) {
        VideoQuality.p480 => 'about 10 MB a minute',
        VideoQuality.p720 => 'about 25 MB a minute',
        VideoQuality.p1080 => 'about 50 MB a minute',
      };

  /// getUserMedia constraints for this quality and camera.
  Map<String, dynamic> constraints({required bool front}) => {
        'audio': false,
        'video': {
          'facingMode': front ? 'user' : 'environment',
          'width': {'ideal': width},
          'height': {'ideal': height},
          'frameRate': {'ideal': 30, 'max': 30},
        },
      };
}

/// Call preferences, remembered on the phone.
class CallSettings extends ChangeNotifier {
  CallSettings._();
  static final instance = CallSettings._();

  static const _qualityKey = 'video_quality';
  VideoQuality _quality = VideoQuality.p720;
  VideoQuality get quality => _quality;

  Future<void> load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_qualityKey);
      _quality = VideoQuality.values.firstWhere((q) => q.name == saved, orElse: () => VideoQuality.p720);
      notifyListeners();
    } catch (e) {
      debugPrint('[CallSettings] could not read settings: $e');
    }
  }

  Future<void> setQuality(VideoQuality quality) async {
    if (quality == _quality) return;
    _quality = quality;
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_qualityKey, quality.name);
    } catch (e) {
      debugPrint('[CallSettings] could not save settings: $e');
    }
  }
}
