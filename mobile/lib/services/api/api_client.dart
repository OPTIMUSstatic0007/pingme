import 'dart:convert';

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

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    String? token,
    Map<String, String>? query,
  }) async {
    final uri = Uri.parse('$_baseUrl$path').replace(queryParameters: query);
    final request = http.Request(method, uri)
      ..headers['Content-Type'] = 'application/json';
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) request.body = jsonEncode(body);

    final response = await http.Response.fromStream(
      await _client.send(request).timeout(const Duration(seconds: 15)),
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
