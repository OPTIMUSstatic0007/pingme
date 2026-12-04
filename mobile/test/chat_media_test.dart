import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/api/api_client.dart';
import 'no_group_api.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'package:pingme/services/chat/media_files.dart';
import 'package:pingme/services/identity/identity_crypto.dart';

const me = 'me-id';
const bob = 'bob-id';
const conv = 'conv-1';

final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, ...List.filled(200, 7)]);
final pdf = Uint8List.fromList([...'%PDF-1.7\n'.codeUnits, ...List.filled(200, 9)]);

/// Files in memory instead of on disk.
class MemoryFiles implements MediaFiles {
  final Map<String, Uint8List> files = {};
  final Map<String, Uint8List> picked = {};

  @override
  Future<LocalMedia> import(String sourcePath) async {
    final bytes = picked[sourcePath]!;
    if (bytes.length > maxMediaBytes) throw MediaFileError('That file is larger than 16 MB.');
    final type = sniffMedia(bytes.take(16).toList());
    if (type == null) throw MediaFileError('You can send photos (JPEG, PNG, WebP) and PDFs.');
    final path = 'app/sent-${sha256Hex(bytes)}';
    files[path] = bytes;
    return LocalMedia(path: path, kind: type.$1, contentType: type.$2, size: bytes.length, sha256: sha256Hex(bytes));
  }

  @override
  Future<Uint8List> read(String path) async => files[path]!;

  @override
  Future<String> save(String mediaId, String kind, Uint8List bytes) async {
    files['app/$mediaId'] = bytes;
    return 'app/$mediaId';
  }

  @override
  Future<bool> exists(String path) async => files.containsKey(path);

  @override
  Future<void> delete(String path) async => files.remove(path);
}

class MediaApi with NoGroupApi implements ChatApi {
  final uploads = <(String, Uint8List, String?)>[];
  final Map<String, Uint8List> server = {};
  Object? uploadError;
  Object? downloadError;
  int nextId = 1;

  @override
  Future<List<ConversationSummary>> conversations() async => [
        ConversationSummary(id: conv, otherUser: PingMeUser(id: bob, username: 'bob'), updatedAt: DateTime(2026)),
      ];

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async => [];

  @override
  Future<String> startConversation(String username) async => conv;

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}

  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) async {
    if (uploadError != null) throw uploadError!;
    uploads.add((conversationId, bytes, name));
    final id = 'media-${nextId++}';
    server[id] = bytes;
    final type = sniffMedia(bytes.take(16).toList())!;
    return MediaInfo(
      id: id,
      kind: type.$1,
      contentType: type.$2,
      size: bytes.length,
      sha256: sha256Hex(bytes),
      name: name,
      expiresAt: DateTime.now().add(const Duration(hours: 48)),
    );
  }

  @override
  Future<Uint8List> downloadMedia(String mediaId) async {
    if (downloadError != null) throw downloadError!;
    return server[mediaId]!;
  }
}

Map<String, dynamic> incomingPhoto(String id, String mediaId, Uint8List bytes, {bool available = true}) => {
      'id': id,
      'conversation_id': conv,
      'sender_id': bob,
      'content': '',
      'client_id': 'c-$id',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'media': {
        'id': mediaId,
        'kind': 'image',
        'content_type': 'image/jpeg',
        'size': bytes.length,
        'sha256': sha256Hex(bytes),
        'expires_at': DateTime.now().add(const Duration(hours: 48)).toUtc().toIso8601String(),
        'available': available,
      },
    };

void main() {
  late MediaApi api;
  late MemoryFiles files;
  late List<Map<String, dynamic>> frames;
  late bool online;
  late ChatStore store;

  setUp(() async {
    api = MediaApi();
    files = MemoryFiles();
    frames = [];
    online = true;
    store = ChatStore(
      api: api,
      myId: me,
      mediaFiles: files,
      sendFrame: (frame) {
        if (!online) return false;
        frames.add(frame);
        return true;
      },
    );
    await store.loadConversations();
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);
  Iterable<Map<String, dynamic>> sends() => frames.where((f) => f['type'] == 'chat.send');

  test('a photo uploads first, then the message is sent with its id and caption', () async {
    files.picked['/picked/a.jpg'] = jpeg;
    await store.sendMedia(conv, '/picked/a.jpg', caption: ' Look ');
    await settle();

    expect(api.uploads.single.$2, jpeg);
    final payload = sends().single['payload'] as Map;
    expect(payload['media_id'], 'media-1');
    expect(payload['content'], 'Look');

    final message = store.messagesFor(conv).single;
    expect(message.media!.localPath, isNotNull, reason: 'the sender keeps its own copy');
    expect(store.conversation(conv)!.lastMessage!.preview, 'Look');
  });

  test('a PDF keeps its name and the chat list says what it is', () async {
    files.picked['/picked/doc'] = pdf;
    await store.sendMedia(conv, '/picked/doc', name: 'Rent.pdf');
    await settle();
    expect(api.uploads.single.$3, 'Rent.pdf');
    expect(store.conversation(conv)!.lastMessage!.preview, '📄 Rent.pdf');
  });

  test('anything but a photo or PDF is refused before uploading', () async {
    files.picked['/picked/app.exe'] = Uint8List.fromList('MZ not a photo'.codeUnits);
    expect(() => store.sendMedia(conv, '/picked/app.exe'), throwsA(isA<MediaFileError>()));
    expect(api.uploads, isEmpty);
  });

  test('offline: the photo waits and uploads once the connection is back', () async {
    api.uploadError = Exception('no connection');
    files.picked['/p.jpg'] = jpeg;
    await store.sendMedia(conv, '/p.jpg');
    await settle();
    expect(sends(), isEmpty);
    expect(store.pendingCount, 1);

    api.uploadError = null;
    store.flushOutbox();
    await settle();
    expect((sends().single['payload'] as Map)['media_id'], 'media-1');
  });

  test('the server refusing the file marks the message failed', () async {
    api.uploadError = ApiException(413, 'File is larger than 16 MB');
    files.picked['/p.jpg'] = jpeg;
    await store.sendMedia(conv, '/p.jpg');
    await settle();
    final message = store.messagesFor(conv).single;
    expect(message.failed, isTrue);
    expect(message.error, 'File is larger than 16 MB');
    expect(store.pendingCount, 0);
  });

  test('photos are not sent over the Wi-Fi link (they wait for the server)', () async {
    online = false;
    files.picked['/p.jpg'] = jpeg;
    await store.sendMedia(conv, '/p.jpg');
    await settle();
    expect(frames, isEmpty);
  });

  test('the signature covers the file hash', () {
    final a = messageSigningBytes(conversationId: conv, senderId: me, clientId: 'c', content: '', mediaSha256: 'aa');
    final b = messageSigningBytes(conversationId: conv, senderId: me, clientId: 'c', content: '', mediaSha256: 'bb');
    final text = messageSigningBytes(conversationId: conv, senderId: me, clientId: 'c', content: '');
    expect(a, isNot(b));
    expect(String.fromCharCodes(text), startsWith('pingme-msg-v1'));
    expect(String.fromCharCodes(a), startsWith('pingme-msg-v2'));
  });

  test('an incoming photo is downloaded, checked and kept', () async {
    api.server['media-9'] = jpeg;
    await store.open(conv);
    store.handleEvent({'type': 'chat.message', 'payload': {'message': incomingPhoto('m1', 'media-9', jpeg)}});
    final message = store.messagesFor(conv).single;
    final path = await store.mediaPath(message);
    expect(path, 'app/media-9');
    expect(files.files[path], jpeg);
    expect(message.media!.localPath, path);
    expect(store.conversation(conv)!.lastMessage!.preview, '📷 Photo');
  });

  test('a file that does not match the signed hash is not saved', () async {
    api.server['media-9'] = Uint8List.fromList([0xff, 0xd8, 0xff, 1, 2, 3]); // swapped on the way
    await store.open(conv);
    store.handleEvent({'type': 'chat.message', 'payload': {'message': incomingPhoto('m1', 'media-9', jpeg)}});
    final message = store.messagesFor(conv).single;
    expect(await store.mediaPath(message), isNull);
    expect(store.mediaError(message), contains('changed on the way'));
    expect(files.files, isEmpty);
  });

  test('after 48 hours the chat says the file is gone from the server', () async {
    api.downloadError = ApiException(410, 'This file is no longer on the server');
    await store.open(conv);
    store.handleEvent({'type': 'chat.message', 'payload': {'message': incomingPhoto('m1', 'media-9', jpeg)}});
    final message = store.messagesFor(conv).single;
    expect(await store.mediaPath(message), isNull);
    expect(store.mediaError(message), contains('48 hours'));
    expect(message.media!.available, isFalse);
  });

  test('deleted for everyone: this phone drops its copy too', () async {
    api.server['media-9'] = jpeg;
    await store.open(conv);
    store.handleEvent({'type': 'chat.message', 'payload': {'message': incomingPhoto('m1', 'media-9', jpeg)}});
    final message = store.messagesFor(conv).single;
    await store.mediaPath(message);
    expect(files.files, isNotEmpty);

    store.handleEvent({
      'type': 'chat.deleted',
      'payload': {'conversation_id': conv, 'message_id': 'm1', 'deleted_at': DateTime.now().toUtc().toIso8601String()},
    });
    await settle();
    expect(files.files, isEmpty);
    expect(message.media, isNull);
  });

  test('media survives the on-phone cache round trip', () async {
    files.picked['/p.jpg'] = jpeg;
    api.uploadError = Exception('offline');
    await store.sendMedia(conv, '/p.jpg', caption: 'hi');
    await settle();
    final json = store.messagesFor(conv).single.toJson();
    final back = ChatMessage.fromCache(json);
    expect(back.media!.sha256, sha256Hex(jpeg));
    expect(back.media!.localPath, isNotNull);
    expect(back.media!.id, isNull);
  });

  group('photo metadata', () {
    // SOI, APP0 JFIF, APP1 EXIF (orientation 6 + a fake GPS blob), COM, SOS, pixels, EOI.
    List<int> segment(int marker, List<int> body) => [0xff, marker, (body.length + 2) >> 8, (body.length + 2) & 0xff, ...body];
    final exif = [
      ...'Exif'.codeUnits, 0, 0,
      0x49, 0x49, 0x2a, 0x00, 0x08, 0x00, 0x00, 0x00, // little-endian TIFF
      0x02, 0x00, // two entries
      0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, // Orientation = 6
      0x25, 0x88, 0x04, 0x00, 0x01, 0x00, 0x00, 0x00, 0x99, 0x00, 0x00, 0x00, // GPS IFD pointer
      0x00, 0x00, 0x00, 0x00,
      ...'GPS 19.07N 72.87E'.codeUnits,
    ];
    final photo = Uint8List.fromList([
      0xff, 0xd8,
      ...segment(0xe0, [...'JFIF'.codeUnits, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0]),
      ...segment(0xe1, exif),
      ...segment(0xfe, 'Taken on a Moto G34'.codeUnits),
      ...segment(0xda, [1, 2, 3]),
      9, 9, 9, 9,
      0xff, 0xd9,
    ]);

    test('GPS and comments are removed, rotation is kept', () {
      final clean = stripJpegMetadata(photo);
      final text = String.fromCharCodes(clean);
      expect(text, isNot(contains('GPS')));
      expect(text, isNot(contains('Moto')));
      expect(text, contains('JFIF'));
      expect(text, contains('Exif'), reason: 'a minimal EXIF with only the rotation');
      expect(clean.sublist(clean.length - 6), [9, 9, 9, 9, 0xff, 0xd9], reason: 'pixels untouched');
      // Orientation 6 survives in the new segment.
      final at = text.indexOf('Exif') + 6 + 8 + 2;
      expect([clean[at], clean[at + 1]], [0x01, 0x12]);
      expect(clean[at + 9], 6);
    });

    test('a photo with no rotation gets no EXIF at all', () {
      final upright = Uint8List.fromList(photo);
      final at = String.fromCharCodes(upright).indexOf('Exif') + 6 + 8 + 2 + 8;
      upright[at] = 1; // orientation 1 = upright
      expect(String.fromCharCodes(stripJpegMetadata(upright)), isNot(contains('Exif')));
    });

    test('something that is not a JPEG is left alone', () {
      expect(stripJpegMetadata(pdf), same(pdf));
      final broken = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe1, 0xff, 0xff]);
      expect(stripJpegMetadata(broken), same(broken));
    });
  });
}
