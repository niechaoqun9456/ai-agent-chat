import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/config/app_config.dart';
import 'package:ai_chat_app/data/chat_repository.dart';
import 'package:ai_chat_app/ui/chat/chat_page.dart';
import 'package:ai_chat_app/ui/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

void main() {
  final repository = HttpChatRepository(baseUrl: AppConfig.defaultBaseUrl);
  runApp(AiChatApp(repository: repository));
}

class AiChatApp extends StatelessWidget {
  const AiChatApp({
    required this.repository,
    this.loadInitialSessions = true,
    this.enableSync,
    super.key,
  });

  final ChatRepository repository;
  final bool loadInitialSessions;

  /// Defaults to [loadInitialSessions] so live app runs connect `/api/events`
  /// automatically while isolated widget tests that omit sync mocks stay quiet.
  final bool? enableSync;

  @override
  Widget build(BuildContext context) {
    final shouldSync = enableSync ?? loadInitialSessions;
    return RepositoryProvider<ChatRepository>.value(
      value: repository,
      child: BlocProvider<ChatBloc>(
        create: (_) {
          final bloc = ChatBloc(repository: repository);
          if (loadInitialSessions) {
            bloc.add(const ChatSessionsLoaded());
          }
          if (shouldSync) {
            bloc.add(const ChatSyncStarted());
          }
          return bloc;
        },
        child: MaterialApp(
          title: 'AI Agent Chat',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: ThemeMode.system,
          home: const ChatPage(),
        ),
      ),
    );
  }
}
