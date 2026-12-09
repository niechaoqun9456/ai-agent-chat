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

    test('converts malformed JSON data into ErrorSseEvent without crashing', () async {
      final rawBytes = utf8.encode('event: token\ndata: {not-valid-json\n\n');
      final events = await parseSseByteStream(Stream.value(rawBytes)).toList();

      expect(events.length, 1);
      expect(events.first, isA<ErrorSseEvent>());
      expect((events.first as ErrorSseEvent).code, 'invalid_sse_json');
    });
  });
}
