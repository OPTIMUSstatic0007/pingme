import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pingme/core/app_config.dart';
import 'package:pingme/services/api/api_client.dart';

void main() {
  test('a published https address switches API and WebSocket to it', () {
    expect(AppConfig.useServerUrl('https://lucy-sleep.trycloudflare.com'), isTrue);
    expect(AppConfig.apiBaseUrl, 'https://lucy-sleep.trycloudflare.com');
    expect(AppConfig.signalingServerUrl, 'wss://lucy-sleep.trycloudflare.com');
  });

  test('invalid addresses are ignored', () {
    AppConfig.useServerUrl('https://good.trycloudflare.com');
    for (final bad in ['', 'not a url', 'ftp://x.com', 'https://']) {
      expect(AppConfig.useServerUrl(bad), isFalse, reason: bad);
    }
    expect(AppConfig.apiBaseUrl, 'https://good.trycloudflare.com');
  });

  test('the API client follows a new address without being recreated', () async {
    final hosts = <String>[];
    final api = ApiClient(client: MockClient((request) async {
      hosts.add(request.url.host);
      return http.Response('{}', 200);
    }));

    AppConfig.useServerUrl('https://first.trycloudflare.com');
    await api.get('/health');
    AppConfig.useServerUrl('https://second.trycloudflare.com');
    await api.get('/health');

    expect(hosts, ['first.trycloudflare.com', 'second.trycloudflare.com']);
  });
}
