import 'dart:async';

import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/main.dart';
import 'package:ai_chat_app/models/chat_message.dart';
import 'package:ai_chat_app/models/chat_sse_event.dart';
import 'package:ai_chat_app/models/reasoning_effort.dart';
import 'package:ai_chat_app/ui/chat/chat_page.dart';
import 'package:ai_chat_app/ui/chat/widgets/message_bubble.dart';
import 'package:ai_chat_app/ui/chat/widgets/session_sidebar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockChatRepository extends Mock implements ChatRepository {}

void main() {
  late MockChatRepository repository;

  setUp(() {
    repository = MockChatRepository();
    when(() => repository.baseUrl).thenReturn('http://127.0.0.1:8000');
    when(() => repository.listSessions()).thenAnswer((_) async => const []);
  });

  testWidgets('streams tool calls, typewriter tokens, and done state', (
    tester,
  ) async {
    final controller = StreamController<ChatSseEvent>();
    addTearDown(() => unawaited(controller.close()));

    when(
      () => repository.streamChat(
        message: "What's the weather in Beijing?",
        sessionId: any(named: 'sessionId'),
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer((_) => controller.stream);

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      "What's the weather in Beijing?",
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();

    expect(find.text("What's the weather in Beijing?"), findsOneWidget);
    expect(find.text('Thinking…'), findsOneWidget);

    controller.add(
      const ToolCallSseEvent(
        id: 'tc_1',
        name: 'get_weather',
        arguments: '{"city":"Beijing"}',
      ),
    );
    await tester.pump();
    expect(find.text('Calling get_weather…'), findsOneWidget);

    controller.add(
      const ToolResultSseEvent(
        id: 'tc_1',
        name: 'get_weather',
        result: '{"city":"Beijing","temperature":6}',
        isError: false,
      ),
    );
    await tester.pump();
    expect(find.text('Called get_weather'), findsOneWidget);

    controller.add(const TokenSseEvent(delta: 'Beijing is currently '));
    await tester.pump();
    expect(find.text('Beijing is currently ▍'), findsOneWidget);

    controller.add(const TokenSseEvent(delta: '6°C and clear.'));
    await tester.pump();
    expect(find.text('Beijing is currently 6°C and clear.▍'), findsOneWidget);

    controller.add(
      const DoneSseEvent(sessionId: 's1', finishReason: 'stop', iterations: 2),
    );
    unawaited(controller.close());
    await tester.pump();
    expect(find.text('Beijing is currently 6°C and clear.'), findsOneWidget);
  });

  testWidgets('auto-scrolls to bottom when streaming in a long thread', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final controller = StreamController<ChatSseEvent>();

    when(() => repository.getSessionMessages('long_session')).thenAnswer(
      (_) async => ChatHistoryPage(
        messages: List<ChatMessage>.generate(
          18,
          (i) => i.isEven
              ? ChatMessage.user(
                  id: 'seed_$i',
                  content:
                      'History message #$i — fills the viewport for scroll test',
                )
              : ChatMessage.assistant(
                  id: 'seed_$i',
                  content:
                      'History message #$i — fills the viewport for scroll test',
                ),
        ),
        hasMore: false,
      ),
    );
    when(
      () => repository.streamChat(
        message: 'Latest question',
        sessionId: 'long_session',
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer((_) => controller.stream);

    final bloc = ChatBloc(repository: repository)
      ..add(const ChatSessionSelected('long_session'));
    addTearDown(bloc.close);
    addTearDown(() => unawaited(controller.close()));

    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ChatBloc>.value(
          value: bloc,
          child: const ChatPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final listFinder = find.byKey(const Key('chat_message_list'));
    final listView = tester.widget<ListView>(listFinder);
    final scrollController = listView.controller!;

    // Reverse ListView: offset 0 is the bottom; maxScrollExtent is the top.
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    expect(
      scrollController.offset,
      closeTo(scrollController.position.maxScrollExtent, 1.0),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      'Latest question',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(scrollController.offset, closeTo(0, 1.0));

    controller.add(
      const TokenSseEvent(
        delta:
            'Long streaming reply to keep the list pinned at the bottom.\n'
            'Line two\n'
            'Line three',
      ),
    );
    controller.add(
      const DoneSseEvent(
        sessionId: 'long_session',
        finishReason: 'stop',
        iterations: 1,
      ),
    );
    unawaited(controller.close());
    await tester.pumpAndSettle();

    expect(scrollController.offset, closeTo(0, 1.0));
    expect(find.textContaining('Line three'), findsOneWidget);
  });

  testWidgets(
    'scrolling to the top loads one older page, shows a spinner, and preserves the anchor',
    (tester) async {
      tester.view.physicalSize = const Size(420, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final olderCompleter = Completer<ChatHistoryPage>();
      var olderRequests = 0;
      final recentMessages = List<ChatMessage>.generate(
        14,
        (i) => i.isEven
            ? ChatMessage.user(
                id: 'recent_$i',
                content:
                    'Recent history message #$i — fills the viewport for paging.',
              )
            : ChatMessage.assistant(
                id: 'recent_$i',
                content:
                    'Recent history message #$i — fills the viewport for paging.',
              ),
      );
      final olderMessages = List<ChatMessage>.generate(
        6,
        (i) => i.isEven
            ? ChatMessage.user(
                id: 'older_$i',
                content:
                    'Older history message #$i — inserted above the viewport.',
              )
            : ChatMessage.assistant(
                id: 'older_$i',
                content:
                    'Older history message #$i — inserted above the viewport.',
              ),
      );
      when(() => repository.getSessionMessages('paged_session')).thenAnswer(
        (_) async => ChatHistoryPage(
          messages: recentMessages,
          hasMore: true,
          nextCursor: 50,
        ),
      );
      when(() => repository.getSessionMessages('paged_session', before: 50))
          .thenAnswer((_) {
            olderRequests++;
            return olderCompleter.future;
          });

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);

      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<ChatBloc>.value(
            value: bloc,
            child: const ChatPage(),
          ),
        ),
      );
      bloc.add(const ChatSessionSelected('paged_session'));
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const Key('chat_message_list'));
      final scrollController = tester.widget<ListView>(listFinder).controller!;
      expect(scrollController.offset, closeTo(0, 1.0));

      final offsetAtTop = scrollController.position.maxScrollExtent;
      expect(offsetAtTop, greaterThan(0));
      scrollController.jumpTo(offsetAtTop);
      await tester.pump();
      await tester.pump();

      expect(bloc.state.isLoadingOlder, isTrue);
      expect(
        find.byKey(const Key('history_loading_indicator')),
        findsOneWidget,
      );

      // A second top-scroll while the request is in flight is ignored.
      scrollController.jumpTo(offsetAtTop);
      await tester.pump();
      expect(olderRequests, 1);

      olderCompleter.complete(
        ChatHistoryPage(messages: olderMessages, hasMore: false),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('history_loading_indicator')), findsNothing);
      expect(bloc.state.messages.take(6).map((m) => m.id).toList(), [
        'older_0',
        'older_1',
        'older_2',
        'older_3',
        'older_4',
        'older_5',
      ]);
      expect(bloc.state.messages[6].id, 'recent_0');
      expect(bloc.state.hasOlderMessages, isFalse);
      expect(bloc.state.isLoadingOlder, isFalse);

      // Reverse ListView keeps the old top offset while maxScrollExtent grows,
      // so the anchor message stays in place instead of jumping.
      expect(scrollController.offset, closeTo(offsetAtTop, 1.0));
      expect(
        scrollController.offset,
        lessThan(scrollController.position.maxScrollExtent),
      );
      expect(find.textContaining('Recent history message #0'), findsOneWidget);

      // No more older pages: scrolling to the top again does not refetch.
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(olderRequests, 1);
    },
  );

  testWidgets(
    'failed older load waits until the user scrolls away from top before retrying',
    (tester) async {
      tester.view.physicalSize = const Size(420, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final recentMessages = List<ChatMessage>.generate(
        14,
        (i) => i.isEven
            ? ChatMessage.user(
                id: 'recent_$i',
                content: 'Recent history message #$i — fills the viewport.',
              )
            : ChatMessage.assistant(
                id: 'recent_$i',
                content: 'Recent history message #$i — fills the viewport.',
              ),
      );
      final olderMessages = List<ChatMessage>.generate(
        4,
        (i) => i.isEven
            ? ChatMessage.user(
                id: 'older_$i',
                content: 'Older history message #$i — retried after failure.',
              )
            : ChatMessage.assistant(
                id: 'older_$i',
                content: 'Older history message #$i — retried after failure.',
              ),
      );
      var olderRequests = 0;
      when(() => repository.getSessionMessages('retry_session')).thenAnswer(
        (_) async => ChatHistoryPage(
          messages: recentMessages,
          hasMore: true,
          nextCursor: 50,
        ),
      );
      when(() => repository.getSessionMessages('retry_session', before: 50))
          .thenAnswer((_) async {
            olderRequests++;
            if (olderRequests == 1) {
              throw ChatApiException('offline');
            }
            return ChatHistoryPage(messages: olderMessages, hasMore: false);
          });

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<ChatBloc>.value(
            value: bloc,
            child: const ChatPage(),
          ),
        ),
      );
      bloc.add(const ChatSessionSelected('retry_session'));
      await tester.pumpAndSettle();

      final scrollController = tester
          .widget<ListView>(find.byKey(const Key('chat_message_list')))
          .controller!;
      final top = scrollController.position.maxScrollExtent;

      scrollController.jumpTo(top);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(olderRequests, 1);
      expect(bloc.state.status, ChatStatus.error);

      // Still within the top threshold: no automatic retry storm.
      scrollController.jumpTo(top - 100);
      await tester.pump();
      scrollController.jumpTo(top);
      await tester.pump();
      expect(olderRequests, 1);

      // Leave the threshold and come back to retry explicitly.
      scrollController.jumpTo(top - 260);
      await tester.pump();
      scrollController.jumpTo(top);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(olderRequests, 2);
      expect(bloc.state.status, ChatStatus.done);
      expect(bloc.state.messages.first.id, 'older_0');
      expect(bloc.state.hasOlderMessages, isFalse);
    },
  );

  testWidgets(
    'streaming growth at bottom keeps the visible anchor when scrolled up',
    (tester) async {
      tester.view.physicalSize = const Size(420, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = StreamController<ChatSseEvent>();
      when(() => repository.getSessionMessages('stream_anchor')).thenAnswer(
        (_) async => ChatHistoryPage(
          messages: List<ChatMessage>.generate(
            18,
            (i) => i.isEven
                ? ChatMessage.user(
                    id: 'recent_$i',
                    content:
                        'History message #$i — long enough to occupy two lines in the list.',
                  )
                : ChatMessage.assistant(
                    id: 'recent_$i',
                    content:
                        'History message #$i — long enough to occupy two lines in the list.',
                  ),
          ),
          hasMore: false,
        ),
      );
      when(
        () => repository.streamChat(
          message: 'stream test',
          sessionId: 'stream_anchor',
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).thenAnswer((_) => controller.stream);

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<ChatBloc>.value(
            value: bloc,
            child: const ChatPage(),
          ),
        ),
      );
      bloc.add(const ChatSessionSelected('stream_anchor'));
      await tester.pumpAndSettle();

      final scrollController = tester
          .widget<ListView>(find.byKey(const Key('chat_message_list')))
          .controller!;
      await tester.enterText(
        find.byKey(const Key('chat_input_field')),
        'stream test',
      );
      await tester.tap(find.byKey(const Key('chat_send_button')));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      scrollController.jumpTo(200);
      await tester.pump();
      Finder findBubble(String id) => find.byWidgetPredicate(
        (widget) => widget is MessageBubble && widget.message.id == id,
      );
      final visibleSeed = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .firstWhere((b) {
            if (!b.message.id.startsWith('recent_')) return false;
            final finder = findBubble(b.message.id);
            if (!tester.any(finder)) return false;
            final rect = tester.getRect(finder);
            return rect.top > 60 && rect.top < 380;
          });
      final anchorFinder = findBubble(visibleSeed.message.id);
      final anchorTopBefore = tester.getTopLeft(anchorFinder).dy;
      final offsetBefore = scrollController.offset;

      controller.add(
        const TokenSseEvent(
          delta:
              'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6\nLine 7\nLine 8',
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(scrollController.offset, greaterThan(offsetBefore));
      expect(tester.getTopLeft(anchorFinder).dy, closeTo(anchorTopBefore, 2.0));
      unawaited(controller.close());
      await tester.pump();
    },
  );

  testWidgets(
    'short history auto-loads older page and retry works without scrolling',
    (tester) async {
      tester.view.physicalSize = const Size(420, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var olderRequests = 0;
      when(() => repository.getSessionMessages('short_session')).thenAnswer(
        (_) async => ChatHistoryPage(
          messages: [
            ChatMessage.user(id: 'recent_0', content: 'Hi 1'),
            ChatMessage.assistant(id: 'recent_1', content: 'Reply 1'),
            ChatMessage.user(id: 'recent_2', content: 'Hi 2'),
            ChatMessage.assistant(id: 'recent_3', content: 'Reply 2'),
          ],
          hasMore: true,
          nextCursor: 50,
        ),
      );
      when(() => repository.getSessionMessages('short_session', before: 50))
          .thenAnswer((_) async {
            olderRequests++;
            if (olderRequests == 1) {
              throw ChatApiException('offline');
            }
            return ChatHistoryPage(
              messages: [
                ChatMessage.user(id: 'older_0', content: 'Old 1'),
                ChatMessage.assistant(id: 'older_1', content: 'Old reply 1'),
              ],
              hasMore: false,
            );
          });

      final bloc = ChatBloc(repository: repository);
      addTearDown(bloc.close);
      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<ChatBloc>.value(
            value: bloc,
            child: const ChatPage(),
          ),
        ),
      );
      bloc.add(const ChatSessionSelected('short_session'));
      await tester.pumpAndSettle();

      expect(olderRequests, 1);
      expect(find.byKey(const Key('chat_error_retry')), findsOneWidget);

      await tester.tap(find.byKey(const Key('chat_error_retry')));
      await tester.pumpAndSettle();

      expect(olderRequests, 2);
      expect(find.byKey(const Key('chat_error_retry')), findsNothing);
      expect(bloc.state.messages.first.id, 'older_0');
      expect(bloc.state.status, ChatStatus.done);
      expect(bloc.state.hasOlderMessages, isFalse);
    },
  );

  testWidgets('a send error does not block later older-history loading', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var olderRequests = 0;
    when(() => repository.getSessionMessages('error_session')).thenAnswer(
      (_) async => ChatHistoryPage(
        messages: List<ChatMessage>.generate(
          14,
          (i) => i.isEven
              ? ChatMessage.user(
                  id: 'recent_$i',
                  content:
                      'Recent history message #$i — fills the viewport for paging.',
                )
              : ChatMessage.assistant(
                  id: 'recent_$i',
                  content:
                      'Recent history message #$i — fills the viewport for paging.',
                ),
        ),
        hasMore: true,
        nextCursor: 50,
      ),
    );
    when(() => repository.getSessionMessages('error_session', before: 50))
        .thenAnswer((_) async {
          olderRequests++;
          return ChatHistoryPage(
            messages: [
              ChatMessage.user(id: 'older_0', content: 'Older question'),
              ChatMessage.assistant(id: 'older_1', content: 'Older answer'),
            ],
            hasMore: false,
          );
        });
    when(
      () => repository.streamChat(
        message: 'trigger send error',
        sessionId: 'error_session',
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer(
      (_) => Stream<ChatSseEvent>.fromIterable(const [
        ErrorSseEvent(code: 'send_failed', message: 'send boom'),
      ]),
    );

    final bloc = ChatBloc(repository: repository);
    addTearDown(bloc.close);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ChatBloc>.value(
          value: bloc,
          child: const ChatPage(),
        ),
      ),
    );
    bloc.add(const ChatSessionSelected('error_session'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      'trigger send error',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pumpAndSettle();
    expect(bloc.state.status, ChatStatus.error);

    final scrollController = tester
        .widget<ListView>(find.byKey(const Key('chat_message_list')))
        .controller!;
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(olderRequests, 1);
    expect(bloc.state.messages.first.id, 'older_0');
  });

  testWidgets('shows dismissible error banner on SSE error', (tester) async {
    when(
      () => repository.streamChat(
        message: 'trigger error',
        sessionId: any(named: 'sessionId'),
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer(
      (_) => Stream<ChatSseEvent>.fromIterable(const [
        ErrorSseEvent(
          code: 'missing_api_key',
          message: 'DEEPSEEK_API_KEY is not set',
        ),
      ]),
    );

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      'trigger error',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('chat_error_banner')), findsOneWidget);
    expect(find.text('DEEPSEEK_API_KEY is not set'), findsOneWidget);

    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat_error_banner')), findsNothing);
  });

  testWidgets('settings dialog cancel closes without crash', (tester) async {
    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.tap(find.byTooltip('API settings'));
    await tester.pumpAndSettle();
    expect(find.text('Backend API URL'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Backend API URL'), findsNothing);
  });

  testWidgets('settings dialog save updates bloc baseUrl', (tester) async {
    final httpRepository = HttpChatRepository(baseUrl: 'http://127.0.0.1:8000');
    await tester.pumpWidget(
      AiChatApp(repository: httpRepository, loadInitialSessions: false),
    );

    await tester.tap(find.byTooltip('API settings'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'API Base URL'),
      'http://10.0.2.2:8000',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Backend API URL'), findsNothing);
    expect(find.textContaining('http://10.0.2.2:8000'), findsOneWidget);
  });

  testWidgets('wide layout sidebar and expandable tool call details', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    when(
      () => repository.streamChat(
        message: "What's the weather in Beijing today?",
        sessionId: any(named: 'sessionId'),
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer(
      (_) => Stream<ChatSseEvent>.fromIterable(const [
        SessionSseEvent(sessionId: 's_wide'),
        ToolCallSseEvent(
          id: 'tc_wide',
          name: 'get_weather',
          arguments: '{"city":"Beijing"}',
        ),
        ToolResultSseEvent(
          id: 'tc_wide',
          name: 'get_weather',
          result: '{"city":"Beijing","temperature":6,"condition":"Clear"}',
          isError: false,
        ),
        TokenSseEvent(delta: 'Beijing is currently **6°C**, clear.'),
        DoneSseEvent(sessionId: 's_wide', finishReason: 'stop', iterations: 2),
      ]),
    );

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );
    await tester.pumpAndSettle();

    expect(find.text('History'), findsOneWidget);
    expect(find.byTooltip('API settings'), findsOneWidget);
    expect(find.byTooltip('New chat'), findsOneWidget);

    await tester.tap(find.text("What's the weather in Beijing today?"));
    await tester.pumpAndSettle();

    expect(find.text('Called get_weather'), findsOneWidget);
    await tester.tap(find.text('Called get_weather'));
    await tester.pumpAndSettle();
    expect(find.text('Arguments'), findsOneWidget);
    expect(find.text('Result'), findsOneWidget);
  });

  testWidgets('markdown streaming: code fence, list, quote, table', (
    tester,
  ) async {
    final controller = StreamController<ChatSseEvent>();
    addTearDown(() => unawaited(controller.close()));

    when(
      () => repository.streamChat(
        message: 'Show a temperature conversion example',
        sessionId: any(named: 'sessionId'),
        abortTrigger: any(named: 'abortTrigger'),
      ),
    ).thenAnswer((_) => controller.stream);

    await tester.pumpWidget(
      AiChatApp(repository: repository, loadInitialSessions: false),
    );

    await tester.enterText(
      find.byKey(const Key('chat_input_field')),
      'Show a temperature conversion example',
    );
    await tester.tap(find.byKey(const Key('chat_send_button')));
    await tester.pump();

    controller.add(
      const TokenSseEvent(
        delta: '## Temperature conversion\n\n```python\ndef c_to_f(c):\n    return c * 9 / 5 + 32',
      ),
    );
    await tester.pump();
    expect(find.text('Temperature conversion'), findsOneWidget);
    expect(find.text('python'), findsOneWidget);
    expect(find.byTooltip('Copy code'), findsOneWidget);
    expect(find.textContaining('def c_to_f'), findsOneWidget);
    expect(find.textContaining('9 / 5 + 32'), findsOneWidget);

    controller.add(
      const TokenSseEvent(
        delta:
            '\n```\n\n'
            '- **Beijing**: 6°C\n'
            '- **Shanghai**: 14°C\n\n'
            '1. Call `get_weather` first\n'
            '2. Then convert\n\n'
            '> Tip: round to one decimal.\n\n'
            '| City | Fahrenheit |\n'
            '| --- | --- |\n'
            '| Shanghai | 57.2°F |',
      ),
    );
    controller.add(
      const DoneSseEvent(
        sessionId: 's_md',
        finishReason: 'stop',
        iterations: 1,
      ),
    );
    unawaited(controller.close());
    await tester.pumpAndSettle();

    expect(find.text('python'), findsOneWidget);
    expect(find.textContaining('def c_to_f'), findsOneWidget);
    expect(find.textContaining('9 / 5 + 32'), findsOneWidget);
    expect(find.text('Then convert'), findsOneWidget);
    expect(find.textContaining('Then convert'), findsOneWidget);
    expect(find.text('Tip: round to one decimal.'), findsOneWidget);
    expect(find.text('City'), findsOneWidget);
    expect(find.text('57.2°F'), findsOneWidget);
  });

  testWidgets(
    'interleaved thinking timeline auto-expands, auto-collapses, and toggles',
    (tester) async {
      final controller = StreamController<ChatSseEvent>();
      addTearDown(() => unawaited(controller.close()));

      when(
        () => repository.streamChat(
          message: 'Shanghai vs Tokyo temp diff?',
          sessionId: any(named: 'sessionId'),
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).thenAnswer((_) => controller.stream);

      await tester.pumpWidget(
        AiChatApp(repository: repository, loadInitialSessions: false),
      );

      await tester.enterText(
        find.byKey(const Key('chat_input_field')),
        'Shanghai vs Tokyo temp diff?',
      );
      await tester.tap(find.byKey(const Key('chat_send_button')));
      await tester.pump();

      // Step 1: First thinking block streams and is expanded by default
      controller.add(
        const ThinkingSseEvent(delta: 'Query Shanghai and Tokyo first.'),
      );
      await tester.pump();
      expect(find.text('Query Shanghai and Tokyo first.▍'), findsOneWidget);

      // Step 2: Tool call starts -> first thinking block stops streaming and auto-collapses
      controller.add(
        const ToolCallSseEvent(
          id: 'tc_sh',
          name: 'get_weather',
          arguments: '{"city":"Shanghai"}',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Calling get_weather…'), findsOneWidget);

      controller.add(
        const ToolResultSseEvent(
          id: 'tc_sh',
          name: 'get_weather',
          result: '{"city":"Shanghai","temperature":22,"condition":"Sunny"}',
          isError: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Called get_weather'), findsOneWidget);

      // Step 3: Second thinking block streams interleaved after tool result.
      // Scoped BlocSelector rebuilds settle on the following frame.
      controller.add(
        const ThinkingSseEvent(delta: 'Compute Fahrenheit delta without +32.'),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Compute Fahrenheit delta without +32.▍'),
        findsOneWidget,
      );

      // Step 4: Final answer arrives -> second thinking block collapses, answer shows below divider
      controller.add(
        const TokenSseEvent(delta: 'The temperature gap is 6°C (10.8°F).'),
      );
      controller.add(
        const DoneSseEvent(
          sessionId: 's_tl',
          finishReason: 'stop',
          iterations: 2,
        ),
      );
      unawaited(controller.close());
      await tester.pumpAndSettle();

      expect(find.text('The temperature gap is 6°C (10.8°F).'), findsOneWidget);
      expect(find.textContaining('Thought ·'), findsNWidgets(2));

      // Tap the first collapsed thinking header to expand and inspect full reasoning text
      await tester.tap(find.textContaining('Thought ·').first);
      await tester.pumpAndSettle();
      expect(find.text('Query Shanghai and Tokyo first.'), findsWidgets);
    },
  );

  testWidgets(
    'composer reasoning effort pill switches effort and sends selected level',
    (tester) async {
      when(
        () => repository.streamChat(
          message: 'Quick ping',
          sessionId: any(named: 'sessionId'),
          reasoningEffort: ReasoningEffort.off,
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).thenAnswer(
        (_) => Stream<ChatSseEvent>.fromIterable(const [
          TokenSseEvent(delta: 'Pong!'),
          DoneSseEvent(sessionId: 's_off', finishReason: 'stop', iterations: 1),
        ]),
      );

      await tester.pumpWidget(
        AiChatApp(repository: repository, loadInitialSessions: false),
      );
      await tester.pumpAndSettle();

      expect(find.text('Think · High'), findsOneWidget);

      await tester.tap(find.byKey(const Key('reasoning_effort_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reasoning_effort_menu')), findsOneWidget);
      expect(find.byKey(const Key('reasoning_effort_off')), findsOneWidget);
      expect(find.byKey(const Key('reasoning_effort_max')), findsOneWidget);

      // Popup menu must open cleanly above the Think pill without overlapping it.
      final pillRect = tester.getRect(
        find.byKey(const Key('reasoning_effort_button')),
      );
      final menuRect = tester.getRect(
        find.byKey(const Key('reasoning_effort_menu')),
      );
      expect(menuRect.bottom, lessThanOrEqualTo(pillRect.top - 8));

      await tester.tap(find.byKey(const Key('reasoning_effort_off')));
      await tester.pumpAndSettle();
      expect(find.text('Thinking: Off'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('chat_input_field')),
        'Quick ping',
      );
      await tester.tap(find.byKey(const Key('chat_send_button')));
      await tester.pumpAndSettle();

      expect(find.text('Pong!'), findsOneWidget);
      verify(
        () => repository.streamChat(
          message: 'Quick ping',
          sessionId: null,
          reasoningEffort: ReasoningEffort.off,
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).called(1);
    },
  );

  testWidgets(
    'token streaming rebuilds only the message list, not the sidebar',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = StreamController<ChatSseEvent>();
      addTearDown(() => unawaited(controller.close()));

      when(
        () => repository.streamChat(
          message: 'Explain SSE',
          sessionId: any(named: 'sessionId'),
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).thenAnswer((_) => controller.stream);

      await tester.pumpWidget(
        AiChatApp(repository: repository, loadInitialSessions: false),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('chat_input_field')),
        'Explain SSE',
      );
      await tester.tap(find.byKey(const Key('chat_send_button')));
      await tester.pump();

      final sidebarBefore = tester.widget<SessionSidebar>(
        find.byType(SessionSidebar),
      );
      final bubbleBefore = tester.widget<MessageBubble>(
        find.byType(MessageBubble).last,
      );

      controller.add(const TokenSseEvent(delta: 'Server-Sent '));
      await tester.pump();
      await tester.pump();

      final sidebarAfter = tester.widget<SessionSidebar>(
        find.byType(SessionSidebar),
      );
      final bubbleAfter = tester.widget<MessageBubble>(
        find.byType(MessageBubble).last,
      );

      // Sidebar element was never updated: its widget instance is identical.
      expect(identical(sidebarBefore, sidebarAfter), isTrue);
      // Message list did rebuild with the streamed token.
      expect(identical(bubbleBefore, bubbleAfter), isFalse);
      expect(find.text('Server-Sent ▍'), findsOneWidget);
    },
  );

  testWidgets(
    'stop button cancels streaming and preserves partial text without error banner',
    (tester) async {
      final controller = StreamController<ChatSseEvent>();
      addTearDown(() => unawaited(controller.close()));
      var aborted = false;

      when(
        () => repository.streamChat(
          message: 'Write a long essay',
          sessionId: any(named: 'sessionId'),
          abortTrigger: any(named: 'abortTrigger'),
        ),
      ).thenAnswer((invocation) {
        final trigger =
            invocation.namedArguments[#abortTrigger] as Future<void>?;
        // Mirror HttpChatRepository: aborting closes the response stream.
        trigger?.whenComplete(() {
          aborted = true;
          unawaited(controller.close());
        });
        return controller.stream;
      });

      await tester.pumpWidget(
        AiChatApp(repository: repository, loadInitialSessions: false),
      );

      await tester.enterText(
        find.byKey(const Key('chat_input_field')),
        'Write a long essay',
      );
      await tester.tap(find.byKey(const Key('chat_send_button')));
      await tester.pump();

      expect(find.byKey(const Key('chat_stop_button')), findsOneWidget);
      expect(find.byKey(const Key('chat_send_button')), findsNothing);

      controller.add(const TokenSseEvent(delta: 'First paragraph'));
      await tester.pump();
      expect(find.text('First paragraph▍'), findsOneWidget);

      await tester.tap(find.byKey(const Key('chat_stop_button')));
      await tester.pumpAndSettle();

      expect(aborted, isTrue);
      expect(find.text('First paragraph'), findsOneWidget);
      expect(find.byKey(const Key('chat_cancelled_badge')), findsOneWidget);
      expect(find.text('Stopped'), findsOneWidget);
      expect(find.byKey(const Key('chat_send_button')), findsOneWidget);
      expect(find.byKey(const Key('chat_error_banner')), findsNothing);
    },
  );
}
