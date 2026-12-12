import 'package:fjelia_core/models/chat_message.dart';
import 'package:fjelia_core/services/chat_history.dart';
import 'package:test/test.dart';

ChatMessage q(String t) => ChatMessage(text: t, isUser: true);
ChatMessage a(String t) => ChatMessage(text: t, isUser: false);

void main() {
  final answer =
      'Train easy today. Your HRV is 48 ms against an average of 55 ms. '
      '${'More detail about sleep and load follows here. ' * 20}';

  test('a short chat goes as written', () {
    final chat = [q('How am I?'), a(answer), q('And tomorrow?')];
    expect(compactChatHistory(chat).map((m) => m.text), [
      for (final m in chat) m.text,
    ]);
  });

  test('older answers keep their opening sentences', () {
    final chat = [
      for (var i = 0; i < 6; i++) ...[q('Question $i?'), a(answer)],
      q('Last question?'),
    ];
    final sent = compactChatHistory(chat);
    expect(sent.last.text, 'Last question?');
    // The six latest messages as written, the older answers cut.
    expect(sent[sent.length - 2].text, answer);
    final older = sent[1];
    expect(older.isUser, isFalse);
    expect(older.text, startsWith('Train easy today. Your HRV is 48 ms'));
    expect(older.text, endsWith('…'));
    expect(older.text.length, lessThanOrEqualTo(322));
  });

  test('lists and bold marks become one line', () {
    final chat = [
      q('Plan?'),
      a('**Rest today.**\n- Sleep early\n- Drink water\n${'x ' * 400}'),
      for (var i = 0; i < 3; i++) ...[q('More $i?'), a('Fine.')],
    ];
    final older = compactChatHistory(chat)[1].text;
    expect(older, startsWith('Rest today. Sleep early Drink water'));
    expect(older, isNot(contains('**')));
    expect(older, isNot(contains('\n')));
  });

  test(
    'beyond the limit the oldest go, and the chat starts with a question',
    () {
      final chat = [
        for (var i = 0; i < 40; i++) ...[q('Question $i?'), a(answer)],
        q('Now?'),
      ];
      final sent = compactChatHistory(chat, maxChars: 4000);
      final total = sent.fold<int>(0, (s, m) => s + m.text.length);
      expect(total, lessThanOrEqualTo(4000));
      expect(sent.first.isUser, isTrue);
      expect(sent.last.text, 'Now?');
    },
  );

  test('a latest message longer than the limit still goes', () {
    final long = 'Why? ' * 3000;
    expect(compactChatHistory([a(answer), q(long)]).single.text, long);
  });
}
