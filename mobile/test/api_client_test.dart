import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/api/api_client.dart';

void main() {
  test('plain string detail is shown as is', () {
    expect(readableDetail({'detail': 'Username already taken'}), 'Username already taken');
  });

  test('validation errors become one readable line', () {
    final body = {
      'detail': [
        {
          'type': 'value_error',
          'loc': ['body', 'email'],
          'msg': 'value is not a valid email address: An email address must have an @-sign.',
        },
      ],
    };
    expect(
      readableDetail(body),
      'email: value is not a valid email address: An email address must have an @-sign.',
    );
  });

  test('custom validator messages drop the "Value error" prefix', () {
    final body = {
      'detail': [
        {'loc': ['body', 'content'], 'msg': 'Value error, Message cannot be empty'},
      ],
    };
    expect(readableDetail(body), 'content: Message cannot be empty');
  });

  test('anything else falls back to a generic message', () {
    expect(readableDetail(null), 'Request failed');
    expect(readableDetail({'detail': []}), 'Request failed');
  });
}
