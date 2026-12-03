import '../models/chat_message.dart';

/// What a cloud model gets of a chat. The latest [keepRecent] messages go as
/// written. Older answers are cut to their opening sentences: the coach starts
/// with the answer, the rest is evidence the model can find again in the
/// health context. Older questions keep up to [olderQuestionChars]. Beyond
/// [maxChars] in all, the oldest messages are left out; the latest message
/// always goes.
List<ChatMessage> compactChatHistory(
  List<ChatMessage> messages, {
  int keepRecent = 6,
  int olderAnswerChars = 320,
  int olderQuestionChars = 600,
  int maxChars = 12000,
}) {
  if (messages.isEmpty) return messages;
  final recentFrom = messages.length - keepRecent;
  final shaped = [
    for (final (i, m) in messages.indexed)
      i >= recentFrom
          ? m
          : ChatMessage(
              text: _opening(
                m.text,
                m.isUser ? olderQuestionChars : olderAnswerChars,
              ),
              isUser: m.isUser,
              source: m.source,
            ),
  ];
  final kept = <ChatMessage>[shaped.last];
  var size = shaped.last.text.length;
  for (final m in shaped.reversed.skip(1)) {
    if (size + m.text.length > maxChars) break;
    kept.insert(0, m);
    size += m.text.length;
  }
  // A chat sent to a model starts with a question.
  while (kept.length > 1 && !kept.first.isUser) {
    kept.removeAt(0);
  }
  return kept;
}

/// The opening of [text] within [limit] characters, on one line, marked with
/// an ellipsis where it was cut.
String _opening(String text, int limit) {
  final flat = text
      .replaceAll(RegExp(r'^\s*([-*•]|#+|\d+\.)\s+', multiLine: true), '')
      .replaceAll(RegExp(r'\*\*|__'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (flat.length <= limit) return flat;
  final sentences = RegExp(r'[^.!?]+[.!?]+(\s|$)|[^.!?]+$').allMatches(flat);
  var end = 0;
  for (final s in sentences) {
    if (s.end > limit) break;
    end = s.end;
  }
  // Whole sentences, unless that leaves much of the room unused: then the
  // next sentence is cut at a word.
  if (end > limit * 2 ~/ 3) return '${flat.substring(0, end).trim()} …';
  final cut = flat.substring(0, limit);
  final space = cut.lastIndexOf(' ');
  return '${space > end ? cut.substring(0, space) : cut} …';
}
