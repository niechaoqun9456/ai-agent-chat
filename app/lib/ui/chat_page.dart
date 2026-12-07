import 'package:ai_chat_app/bloc/chat_bloc.dart';
import 'package:ai_chat_app/ui/widgets/message_bubble.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 每次新消息落入或流式 token 追加后，在帧渲染完毕时自动滚到底部。
  /// ListView.builder 对视口外条目会先估算高度，滚到底部并渲染出真实条目后，
  /// maxScrollExtent 可能微调，因此必要时再补齐一次滚到真实底部。
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final firstTarget = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(firstTarget);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        final settledTarget = _scrollController.position.maxScrollExtent;
        if ((_scrollController.offset - settledTarget).abs() > 1) {
          _scrollController.jumpTo(settledTarget);
        }
      });
    });
  }

  void _sendCurrentInput() {
    final text = _inputController.text.trim();
    if (text.isEmpty) return;
    _inputController.clear();
    context.read<ChatBloc>().add(ChatMessageSent(text));
  }

  Future<void> _showBaseUrlDialog(BuildContext context, String currentUrl) async {
    final updated = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _BaseUrlDialog(currentUrl: currentUrl),
    );
    if (updated != null && context.mounted) {
      context.read<ChatBloc>().add(ChatBaseUrlUpdated(updated));
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<ChatBloc, ChatState>(
      listenWhen: (previous, current) {
        if (previous.messages.length != current.messages.length) return true;
        if (current.messages.isEmpty) return false;
        return previous.messages.last != current.messages.last;
      },
      listener: (context, state) => _scrollToBottom(),
      child: BlocBuilder<ChatBloc, ChatState>(
        builder: (context, state) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('AI Agent Chat'),
              actions: [
                IconButton(
                  tooltip: '新建对话',
                  icon: const Icon(Icons.add_comment_outlined),
                  onPressed: state.isBusy
                      ? null
                      : () => context
                          .read<ChatBloc>()
                          .add(const ChatNewSessionStarted()),
                ),
                IconButton(
                  tooltip: '设置 API 地址',
                  icon: const Icon(Icons.tune),
                  onPressed: () => _showBaseUrlDialog(context, state.baseUrl),
                ),
              ],
            ),
            drawer: _SessionDrawer(state: state),
            body: SafeArea(
              child: Column(
                children: [
                  if (state.status == ChatStatus.error &&
                      state.errorMessage != null)
                    _ErrorBanner(
                      message: state.errorMessage!,
                      onDismiss: () => context
                          .read<ChatBloc>()
                          .add(const ChatErrorDismissed()),
                    ),
                  Expanded(
                    child: state.messages.isEmpty
                        ? _EmptyChatHint(
                            baseUrl: state.baseUrl,
                            onPromptTap: state.isBusy
                                ? null
                                : (prompt) => context
                                    .read<ChatBloc>()
                                    .add(ChatMessageSent(prompt)),
                          )
                        : ListView.builder(
                            key: const Key('chat_message_list'),
                            controller: _scrollController,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            itemCount: state.messages.length,
                            itemBuilder: (context, index) {
                              return MessageBubble(
                                message: state.messages[index],
                              );
                            },
                          ),
                  ),
                  _InputBar(
                    controller: _inputController,
                    isBusy: state.isBusy,
                    onSend: _sendCurrentInput,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _BaseUrlDialog extends StatefulWidget {
  const _BaseUrlDialog({required this.currentUrl});

  final String currentUrl;

  @override
  State<_BaseUrlDialog> createState() => _BaseUrlDialogState();
}

class _BaseUrlDialogState extends State<_BaseUrlDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('后端 API 地址'),
      content: TextField(
        controller: _controller,
        decoration: const InputDecoration(
          labelText: 'API Base URL',
          hintText: 'http://127.0.0.1:8000',
          helperText: '开发期连本机，部署后可改成云端 Box 域名',
          border: OutlineInputBorder(),
        ),
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _SessionDrawer extends StatelessWidget {
  const _SessionDrawer({required this.state});

  final ChatState state;

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              title: const Text(
                '历史会话',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                state.baseUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: IconButton(
                tooltip: '刷新会话列表',
                icon: const Icon(Icons.refresh),
                onPressed: () =>
                    context.read<ChatBloc>().add(const ChatSessionsLoaded()),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: state.sessions.isEmpty
                  ? const Center(child: Text('暂无历史会话'))
                  : ListView.builder(
                      itemCount: state.sessions.length,
                      itemBuilder: (context, index) {
                        final session = state.sessions[index];
                        final selected = session.id == state.currentSessionId;
                        return ListTile(
                          selected: selected,
                          leading: const Icon(Icons.chat_bubble_outline),
                          title: Text(
                            session.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: '删除会话',
                            icon: const Icon(Icons.delete_outline, size: 20),
                            onPressed: () => context
                                .read<ChatBloc>()
                                .add(ChatSessionDeleted(session.id)),
                          ),
                          onTap: () {
                            Navigator.of(context).pop();
                            context
                                .read<ChatBloc>()
                                .add(ChatSessionSelected(session.id));
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.onDismiss,
  });

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      key: const Key('chat_error_banner'),
      color: colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: colorScheme.onErrorContainer),
              ),
            ),
            IconButton(
              tooltip: '关闭',
              icon: Icon(Icons.close, color: colorScheme.onErrorContainer),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyChatHint extends StatelessWidget {
  const _EmptyChatHint({
    required this.baseUrl,
    required this.onPromptTap,
  });

  final String baseUrl;
  final ValueChanged<String>? onPromptTap;

  static const _samplePrompts = [
    '北京今天天气怎么样？',
    '帮我算一下 (128 + 372) * 15',
    '同时查上海天气，再算 14 * 9 / 5 + 32',
  ];

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.smart_toy_outlined,
              size: 48,
              color: colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              '手写 Agent Loop + SSE 流式对话',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              '当前后端：$baseUrl',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final prompt in _samplePrompts)
                  ActionChip(
                    label: Text(prompt),
                    onPressed:
                        onPromptTap == null ? null : () => onPromptTap!(prompt),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.controller,
    required this.isBusy,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool isBusy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(top: BorderSide(color: colorScheme.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('chat_input_field'),
              controller: controller,
              enabled: !isBusy,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSend(),
              decoration: InputDecoration(
                hintText: isBusy ? '正在回复中…' : '输入消息，按回车或点击发送',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const Key('chat_send_button'),
            onPressed: isBusy ? null : onSend,
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              padding: const EdgeInsets.all(14),
            ),
            child: isBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send),
          ),
        ],
      ),
    );
  }
}
