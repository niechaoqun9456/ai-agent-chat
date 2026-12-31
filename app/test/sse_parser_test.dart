import 'dart:convert';

import 'package:ai_chat_app/data/sse_parser.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseSseByteStream', () {
    test('handles arbitrary TCP chunk splits including multi-byte UTF-8', () async {
      const raw = ': keep-alive\n\n'
          'event: session\n'
          'data: {"session_id":"s1"}\n\n'
          'event: thinking\n'
          'data: {"delta":"先查北京天气"}\n\n'
          'event: tool_call\n'
          'data: {"id":"tc_1","name":"get_weather","arguments":"{\\"city\\":\\"Beijing\\"}"}\n\n'
          'event: tool_result\n'
          'data: {"id":"tc_1","name":"get_weather","result":"{\\"temp\\":6}","is_error":false}\n\n'
          'event: token\n'
          'data: {"delta":"Beijing is clear"}\n\n'
          'event: done\n'
          'data: {"session_id":"s1","finish_reason":"stop","iterations":2}\n\n';

      // Feed 3-byte chunks so event/data lines split across chunk boundaries
      final bytes = utf8.encode(raw);
      final chunks = <List<int>>[];
      for (var i = 0; i < bytes.length; i += 3) {
        final end = (i + 3 < bytes.length) ? i + 3 : bytes.length;
        chunks.add(bytes.sublist(i, end));
      }

      final events = await parseSseByteStream(Stream.fromIterable(chunks)).toList();

      expect(events, const [
        SessionSseEvent(sessionId: 's1'),
        ThinkingSseEvent(delta: '先查北京天气'),
        ToolCallSseEvent(
          id: 'tc_1',
          name: 'get_weather',
          arguments: '{"city":"Beijing"}',
        ),
        ToolResultSseEvent(
          id: 'tc_1',
          name: 'get_weather',
          result: '{"temp":6}',
          isError: false,
        ),
        TokenSseEvent(delta: 'Beijing is clear'),
        DoneSseEvent(sessionId: 's1', finishReason: 'stop', iterations: 2),
      ]);
    });

    test('parses multi-device sync events with sequence ids', () async {
      const raw =
          'event: sync_ready\n'
          'data: {"latest_seq":12,"resync_required":false,"active_sessions":["s1"]}\n\n'
          'id: 13\n'
          'event: session_created\n'
          'data: {"session":{"id":"s2","title":"Mobile","created_at":"t1","updated_at":"t1"}}\n\n'
          'id: 14\n'
          'event: turn_started\n'
          'data: {"session_id":"s2","turn_id":"turn_1","assistant_message_id":"assistant_turn_1","client_message_id":"c1","user_message":{"id":"msg_1","role":"user","blocks":[{"type":"text","id":"text_1","content":"Hello"}]}}\n\n'
          'id: 15\n'
          'event: token\n'
          'data: {"session_id":"s2","turn_id":"turn_1","assistant_message_id":"assistant_turn_1","delta":"World"}\n\n'
          'id: 16\n'
          'event: cancelled\n'
          'data: {"session_id":"s2","turn_id":"turn_1","assistant_message_id":"assistant_turn_1"}\n\n'
          'id: 17\n'
          'event: session_deleted\n'
          'data: {"session_id":"s2"}\n\n';

      final events = await parseSseByteStream(
        Stream.value(utf8.encode(raw)),
      ).toList();

      expect(events.length, 6);
      expect(
        events[0],
        const SyncReadySseEvent(
          latestSeq: 12,
          resyncRequired: false,
          activeSessions: ['s1'],
        ),
      );
      expect(events[1], isA<SessionCreatedSseEvent>().having((e) => e.seq, 'seq', 13));
      expect(
        events[2],
        isA<TurnStartedSseEvent>()
            .having((e) => e.seq, 'seq', 14)
            .having((e) => e.sessionId, 'sessionId', 's2')
            .having((e) => e.userMessage.content, 'user content', 'Hello')
            .having((e) => e.clientMessageId, 'clientMessageId', 'c1'),
      );
      expect(
        events[3],
        const TokenSseEvent(
          seq: 15,
          sessionId: 's2',
          turnId: 'turn_1',
          assistantMessageId: 'assistant_turn_1',
          delta: 'World',
        ),
      );
      expect(
        events[4],
        const CancelledSseEvent(
          seq: 16,
          sessionId: 's2',
          turnId: 'turn_1',
          assistantMessageId: 'assistant_turn_1',
        ),
      );
      expect(
        events[5],
        const SessionDeletedSseEvent(seq: 17, sessionId: 's2'),
      );
    });

    test('converts malformed JSON data into ErrorSseEvent without crashing', () async {
      final rawBytes = utf8.encode('event: token\ndata: {not-valid-json\n\n');
      final events = await parseSseByteStream(Stream.value(rawBytes)).toList();

      expect(events.length, 1);
      expect(events.first, isA<ErrorSseEvent>());
      expect((events.first as ErrorSseEvent).code, 'invalid_sse_json');
    });
  });
}
