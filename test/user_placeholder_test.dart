import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/models.dart';
import 'package:tavern_app/core/prompt.dart';
import 'package:tavern_app/data/demo.dart';

DemoCharacter _character() => DemoCharacter(
      name: '占位角色',
      initial: '占',
      title: '',
      tagline: '',
      creator: '',
      version: '',
      description: '',
      greeting: '',
      tags: const [],
      lorebook: '',
      preset: '',
      chats: 0,
      tokens: '',
      colors: const [],
    );

/// 构造一条用户消息，返回它进入 prompt 后的文本。
String _promptTextFor(String userText) {
  final character = _character();
  final session = ChatSession(
    id: 'roleplay-session',
    characterName: character.name,
    title: 't',
    messages: [ChatMessage(id: 'm1', text: userText, isUser: true)],
  );
  final built = PromptBuilder.build(
    character: character,
    session: session,
    settings: const AppSettings(),
  );
  return built.messages.map((m) => '${m['content']}').join('\n');
}

void main() {
  test('全角引号与全角括号变成分段标签', () {
    final text = _promptTextFor('“你好”（站在门口）');
    expect(text, contains('[用户发言] 你好'));
    expect(text, contains('[用户环境/动作] 站在门口'));
  });

  test('半角括号同样识别为环境/动作（输入框按钮插入的就是半角）', () {
    final text = _promptTextFor('“你好”(站在门口)');
    expect(text, contains('[用户发言] 你好'));
    expect(text, contains('[用户环境/动作] 站在门口'));
  });

  test('半角与全角混用都能识别', () {
    final text = _promptTextFor('“来了”（点头）然后又坐下(喝水)');
    expect(text, contains('[用户发言] 来了'));
    expect(text, contains('[用户环境/动作] 点头'));
    expect(text, contains('[用户环境/动作] 喝水'));
  });

  test('空括号不会插入空的环境标签', () {
    final text = _promptTextFor('“你好”()（ ）');
    expect(text.contains('[用户环境/动作]\n'), false);
    expect(text, contains('()'));
  });
}
