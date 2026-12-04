import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/app_config.dart';

/// Error from the PingMe API with the server's `detail` message.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// Small JSON client for the PingMe REST API.
class ApiClient {
  ApiClient({http.Client? client, String? baseUrl})
      : _client = client ?? http.Client(),
        _fixedBaseUrl = baseUrl;

  final http.Client _client;
  final String? _fixedBaseUrl;

  /// Read on every request: the server address can change while the app
  /// runs (a restarted tunnel publishes a new one).
  String get _baseUrl => _fixedBaseUrl ?? AppConfig.apiBaseUrl;

  Future<dynamic> get(String path, {String? token, Map<String, String>? query}) =>
      _send('GET', path, token: token, query: query);

  Future<dynamic> post(String path, {Object? body, String? token}) =>
      _send('POST', path, body: body, token: token);

  Future<dynamic> patch(String path, {Object? body, String? token}) =>
      _send('PATCH', path, body: body, token: token);

  Future<dynamic> delete(String path, {String? token, Object? body}) =>
      _send('DELETE', path, token: token, body: body);

  Future<dynamic> put(String path, {String? token, Object? body}) => _send('PUT', path, token: token, body: body);

  /// PUT raw bytes (a photo); returns the JSON reply.
  Future<dynamic> putBytes(String path, Uint8List bytes, {String? token}) =>
      _send('PUT', path, bytes: bytes, token: token);

  /// POST raw bytes (a photo or PDF sent in a chat); returns the JSON reply.
  Future<dynamic> postBytes(String path, Uint8List bytes, {String? token, Map<String, String>? query}) =>
      _send('POST', path, bytes: bytes, token: token, query: query, timeout: const Duration(minutes: 3));

  /// GET raw bytes (a photo).
  Future<Uint8List> getBytes(String path, {String? token, Duration timeout = const Duration(seconds: 20)}) async {
    final request = http.Request('GET', Uri.parse('$_baseUrl$path'));
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    );
    if (response.statusCode >= 400) throw ApiException(response.statusCode, 'Request failed');
    return response.bodyBytes;
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Uint8List? bytes,
    String? token,
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.parse('$_baseUrl$path').replace(queryParameters: query);
    final request = http.Request(method, uri)
      ..headers['Content-Type'] = bytes != null ? 'application/octet-stream' : 'application/json';
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) request.body = jsonEncode(body);
    if (bytes != null) request.bodyBytes = bytes;

    final response = await http.Response.fromStream(
      await _client.send(request).timeout(timeout),
    );

    final decoded = response.body.isEmpty ? null : jsonDecode(response.body);
    if (response.statusCode >= 400) {
      throw ApiException(response.statusCode, readableDetail(decoded));
    }
    return decoded;
  }
}

/// The server's error as one readable sentence. FastAPI sends either a
/// string or, for invalid input, a list like [{"msg": "...", "loc": [...]}].
String readableDetail(Object? body) {
  final detail = body is Map ? body['detail'] : null;
  if (detail is String && detail.isNotEmpty) return detail;
  if (detail is List && detail.isNotEmpty && detail.first is Map) {
    final first = detail.first as Map;
    final field = first['loc'] is List && (first['loc'] as List).isNotEmpty
        ? (first['loc'] as List).last.toString()
        : null;
    var message = (first['msg'] ?? 'Invalid input').toString();
    message = message.replaceFirst(RegExp(r'^Value error, '), '');
    return field == null || field == 'body' ? message : '$field: $message';
  }
  return 'Request failed';
}
