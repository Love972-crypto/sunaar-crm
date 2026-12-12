import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/social_inbox_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter({this.body = '{}'});

  final String body;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      body,
      200,
      headers: const {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('social mutations serialize bounded message targets', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;
    final api = SocialInboxApi(client);

    await api.markRead(
      'thread-1',
      throughMessageId: 'message-9',
      readVersion: '12',
    );
    await api.reply(
      'thread-1',
      '  Thanks  ',
      idempotencyKey: 'reply-key',
      targetMessageId: 'message-7',
    );
    await api.like(
      'thread-1',
      idempotencyKey: 'reaction-key',
      targetMessageId: 'message-6',
    );

    expect(adapter.requests, hasLength(3));
    expect(adapter.requests[0].path, '/v1/social/inbox/thread-1/read');
    expect(adapter.requests[0].data, {
      'through_message_id': 'message-9',
      'read_version': '12',
    });
    expect(adapter.requests[1].data, {
      'text': 'Thanks',
      'target_message_id': 'message-7',
    });
    expect(adapter.requests[1].headers['Idempotency-Key'], 'reply-key');
    expect(adapter.requests[2].data, {'target_message_id': 'message-6'});
    expect(adapter.requests[2].headers['Idempotency-Key'], 'reaction-key');
  });

  test('optional action target is omitted instead of sent as null', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;
    final api = SocialInboxApi(client);

    await api.like('thread-2', idempotencyKey: 'reaction-key');

    expect(adapter.requests.single.data, isEmpty);
  });

  test('message pages parse the versioned read snapshot', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter(
      body:
          '{"messages":[{"id":"message-4","platform":"instagram",'
          '"external_message_id":"ig-4","direction":"inbound",'
          '"message_type":"text","delivery_status":"received",'
          '"occurred_at":"2026-07-11T10:00:00.000Z"}],'
          '"read_snapshot":{"through_message_id":"message-4",'
          '"read_version":"4002"}}',
    );
    client.dio.httpClientAdapter = adapter;

    final page = await SocialInboxApi(client).messages('thread-4');

    expect(page.readThroughMessageId, 'message-4');
    expect(page.readVersion, '4002');
  });
}
