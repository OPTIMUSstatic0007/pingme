import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// Largest file the server accepts.
const maxMediaBytes = 16 * 1024 * 1024;

class MediaFileError implements Exception {
  MediaFileError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// A photo or PDF copied into the app's own storage, ready to send.
class LocalMedia {
  const LocalMedia({
    required this.path,
    required this.kind,
    required this.contentType,
    required this.size,
    required this.sha256,
  });

  final String path;
  final String kind; // "image" or "pdf"
  final String contentType;
  final int size;
  final String sha256;
}

/// (kind, content type) from a file's first bytes; the same rule as the
/// server. Null for anything that isn't a photo or PDF.
(String, String)? sniffMedia(List<int> head) {
  bool starts(List<int> sig) => head.length >= sig.length && Iterable<int>.generate(sig.length).every((i) => head[i] == sig[i]);
  if (starts([0xff, 0xd8, 0xff])) return ('image', 'image/jpeg');
  if (starts([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) return ('image', 'image/png');
  if (head.length >= 12 &&
      String.fromCharCodes(head.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(head.sublist(8, 12)) == 'WEBP') {
    return ('image', 'image/webp');
  }
  if (starts('%PDF-'.codeUnits)) return ('pdf', 'application/pdf');
  return null;
}

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// A JPEG without its metadata (EXIF, XMP, comments), which can hold the
/// GPS position where the photo was taken, the phone model and more. Only
/// the rotation is kept, so the photo still shows the right way up. Bytes
/// that aren't a well-formed JPEG are returned unchanged.
Uint8List stripJpegMetadata(Uint8List jpeg) {
  if (jpeg.length < 4 || jpeg[0] != 0xff || jpeg[1] != 0xd8) return jpeg;
  final out = BytesBuilder(copy: false)..add([0xff, 0xd8]);
  int? orientation;
  final kept = <List<int>>[];
  var i = 2;
  while (i + 4 <= jpeg.length) {
    if (jpeg[i] != 0xff) return jpeg; // not a marker: leave the file alone
    final marker = jpeg[i + 1];
    if (marker == 0xff) {
      i++; // fill byte
      continue;
    }
    if (marker == 0xda) break; // start of the image data: the rest is pixels
    final length = (jpeg[i + 2] << 8) | jpeg[i + 3];
    if (length < 2 || i + 2 + length > jpeg.length) return jpeg;
    final segment = Uint8List.sublistView(jpeg, i, i + 2 + length);
    final isApp1 = marker == 0xe1;
    // APP1 (EXIF / XMP), APP2-APP15 except ICC colour (APP2 "ICC_PROFILE"),
    // and comments are dropped; JFIF (APP0) and the image tables are kept.
    final isIcc = marker == 0xe2 && _startsWith(segment, 4, 'ICC_PROFILE');
    final dropped = isApp1 || (marker >= 0xe2 && marker <= 0xef && !isIcc) || marker == 0xfe;
    if (isApp1 && orientation == null) orientation = _exifOrientation(segment);
    if (!dropped) kept.add(segment);
    i += 2 + length;
  }
  if (i + 2 > jpeg.length || jpeg[i + 1] != 0xda) return jpeg;
  if (orientation != null && orientation != 1) out.add(_orientationApp1(orientation));
  for (final segment in kept) {
    out.add(segment);
  }
  out.add(Uint8List.sublistView(jpeg, i));
  return out.takeBytes();
}

bool _startsWith(Uint8List bytes, int at, String text) =>
    bytes.length >= at + text.length && Iterable<int>.generate(text.length).every((k) => bytes[at + k] == text.codeUnitAt(k));

/// The Orientation tag (1-8) from an APP1 EXIF segment, if present.
int? _exifOrientation(Uint8List segment) {
  if (!_startsWith(segment, 4, 'Exif\u0000\u0000')) return null;
  final tiff = Uint8List.sublistView(segment, 10);
  if (tiff.length < 8) return null;
  final little = tiff[0] == 0x49; // "II"
  int u16(int o) => little ? tiff[o] | (tiff[o + 1] << 8) : (tiff[o] << 8) | tiff[o + 1];
  int u32(int o) => little
      ? tiff[o] | (tiff[o + 1] << 8) | (tiff[o + 2] << 16) | (tiff[o + 3] << 24)
      : (tiff[o] << 24) | (tiff[o + 1] << 16) | (tiff[o + 2] << 8) | tiff[o + 3];
  final ifd = u32(4);
  if (ifd + 2 > tiff.length) return null;
  final count = u16(ifd);
  for (var e = 0; e < count; e++) {
    final at = ifd + 2 + e * 12;
    if (at + 12 > tiff.length) return null;
    if (u16(at) == 0x0112) {
      final value = u16(at + 8);
      return value >= 1 && value <= 8 ? value : null;
    }
  }
  return null;
}

/// A minimal APP1 EXIF segment holding only the Orientation tag.
List<int> _orientationApp1(int orientation) => [
      0xff, 0xe1, 0x00, 0x22, // APP1, length 34
      ...'Exif'.codeUnits, 0, 0,
      0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08, // big-endian TIFF, IFD0 at 8
      0x00, 0x01, // one entry
      0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, orientation, 0x00, 0x00, // Orientation SHORT
      0x00, 0x00, 0x00, 0x00, // no next IFD
    ];

/// Where chat photos and PDFs live on the phone. An interface so ChatStore
/// can be tested without a file system.
abstract class MediaFiles {
  /// Copy a picked file into the app's storage. Throws [MediaFileError].
  Future<LocalMedia> import(String sourcePath);
  Future<Uint8List> read(String path);

  /// Save a downloaded file; returns its path.
  Future<String> save(String mediaId, String kind, Uint8List bytes);
  Future<bool> exists(String path);
  Future<void> delete(String path);
}

class AppMediaFiles implements MediaFiles {
  Directory? _dir;

  Future<Directory> _folder() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    return _dir = await Directory('${base.path}/media').create(recursive: true);
  }

  static String _ext(String kind, String contentType) => switch (contentType) {
        'image/png' => 'png',
        'image/webp' => 'webp',
        'application/pdf' => 'pdf',
        _ => 'jpg',
      };

  @override
  Future<LocalMedia> import(String sourcePath) async {
    final source = File(sourcePath);
    final size = await source.length();
    if (size > maxMediaBytes) throw MediaFileError('That file is larger than 16 MB.');
    var bytes = await source.readAsBytes();
    final type = sniffMedia(bytes.take(16).toList());
    if (type == null) throw MediaFileError('You can send photos (JPEG, PNG, WebP) and PDFs.');
    // No location or camera details leave the phone.
    if (type.$2 == 'image/jpeg') bytes = stripJpegMetadata(bytes);
    final hash = sha256Hex(bytes);
    final folder = await _folder();
    final path = '${folder.path}/sent-$hash.${_ext(type.$1, type.$2)}';
    await File(path).writeAsBytes(bytes, flush: true);
    return LocalMedia(path: path, kind: type.$1, contentType: type.$2, size: bytes.length, sha256: hash);
  }

  @override
  Future<Uint8List> read(String path) => File(path).readAsBytes();

  @override
  Future<String> save(String mediaId, String kind, Uint8List bytes) async {
    final type = sniffMedia(bytes.take(16).toList());
    final folder = await _folder();
    final path = '${folder.path}/$mediaId.${_ext(kind, type?.$2 ?? '')}';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  @override
  Future<bool> exists(String path) => File(path).exists();

  @override
  Future<void> delete(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // already gone
    }
  }
}
