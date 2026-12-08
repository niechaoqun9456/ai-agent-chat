import 'package:equatable/equatable.dart';

class ChatSession extends Equatable {
  const ChatSession({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
  });

  factory ChatSession.fromJson(Map<String, dynamic> json) {
    return ChatSession(
      id: json['id'] as String,
      title: (json['title'] as String?) ?? 'New chat',
      createdAt: (json['created_at'] as String?) ?? '',
      updatedAt: (json['updated_at'] as String?) ?? '',
    );
  }

  final String id;
  final String title;
  final String createdAt;
  final String updatedAt;

  @override
  List<Object?> get props => [id, title, createdAt, updatedAt];
}
