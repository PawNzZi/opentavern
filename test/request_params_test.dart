import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/models.dart';
import 'package:tavern_app/core/prompt.dart';
import 'package:tavern_app/core/store.dart';
import 'package:tavern_app/data/demo.dart';

DemoCharacter _char({String preset = ''}) => DemoCharacter(
      name: '测试角色',
      initial: '测',
      title: '',
      tagline: '',
      creator: '',
      version: '1',
      description: '',
      greeting: '',
      tags: const [],
      lorebook: '未绑定',
      preset: preset,
      chats: 0,
      tokens: '0',
      colors: const [Color(0xFF6B4E3D)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('settingsForChat：预设优先，0 跟随全局', () {
    late List<PromptPreset> snapshot;
    setUp(() {
      snapshot = List.of(AppStore.instance.presets);
      AppStore.instance.presets.clear();
      AppStore.instance.settings = const AppSettings(
        api: APISettings(
          provider: 'openai',
          baseUrl: 'https://example.invalid/v1',
          apiKey: 'k',
          model: 'm',
          temperature: 0.5,
          maxTokens: 3000,
        ),
      );
    });
    tearDown(() {
      AppStore.instance.presets
        ..clear()
        ..addAll(snapshot);
    });

    test('预设 maxTokens > 0：覆盖全局', () {
      AppStore.instance.presets.add(
        PromptPreset(id: 'p1', name: '我的预设', temperature: 1.2, maxTokens: 800),
      );
      final settings = AppStore.instance.settingsForChat(_char(preset: '我的预设'));
      expect(settings.api.temperature, 1.2);
      expect(settings.api.maxTokens, 800);
    });

    test('预设 maxTokens = 0：最大回复长度跟随全局', () {
      AppStore.instance.presets.add(
        PromptPreset(id: 'p2', name: '跟随', temperature: 0.9, maxTokens: 0),
      );
      final settings = AppStore.instance.settingsForChat(_char(preset: '跟随'));
      expect(settings.api.maxTokens, 3000);
      expect(settings.api.temperature, 0.9);
    });

    test('没有预设：全部跟随全局', () {
      AppStore.instance.presets.clear();
      final settings = AppStore.instance.settingsForChat(_char());
      expect(settings.api.maxTokens, 3000);
      expect(settings.api.temperature, 0.5);
    });

    test('预设标记「温度跟随全局」时，温度不被预设覆盖', () {
      AppStore.instance.presets.add(
        PromptPreset(
          id: 'p3',
          name: '继承温度',
          temperature: 1.8,
          maxTokens: 900,
          inheritTemperature: true,
        ),
      );
      final settings = AppStore.instance.settingsForChat(_char(preset: '继承温度'));
      // 温度跟随全局（0.5），最大回复仍可用预设值（900）。
      expect(settings.api.temperature, 0.5);
      expect(settings.api.maxTokens, 900);
    });
  });

  group('PromptPreset.inheritTemperature 兼容性', () {
    test('JSON 往返保留标记', () {
      final preset = PromptPreset(
        id: 'p',
        name: 'n',
        temperature: 1.1,
        inheritTemperature: true,
      );
      final back = PromptPreset.fromJson(preset.toJson());
      expect(back.inheritTemperature, true);
      expect(back.temperature, 1.1);
    });

    test('老数据没有该字段 → false（保持原覆盖行为）', () {
      final back = PromptPreset.fromJson({
        'id': 'old',
        'name': '旧预设',
        'temperature': 0.7,
        'maxTokens': 512,
      });
      expect(back.inheritTemperature, false);
      expect(back.temperature, 0.7);
    });
  });

  group('ChatMessage 记录实际请求参数', () {
    test('maxTokensSent / temperatureSent / finishReason 可持久化', () {
      final message = ChatMessage(
        id: 'm1',
        text: '短回复',
        maxTokensSent: 800,
        temperatureSent: 1.2,
        finishReason: 'length',
      );
      final back = ChatMessage.fromJson(message.toJson());
      expect(back.maxTokensSent, 800);
      expect(back.temperatureSent, 1.2);
      expect(back.finishReason, 'length');
      expect(back.truncatedByMaxTokens, true);
    });

    test('只有 length / max_tokens / max_output_tokens 算截断', () {
      ChatMessage withReason(String? r) =>
          ChatMessage(id: 'm', text: 'x', finishReason: r);
      expect(withReason('length').truncatedByMaxTokens, true);
      expect(withReason('max_tokens').truncatedByMaxTokens, true);
      expect(withReason('MAX_OUTPUT_TOKENS').truncatedByMaxTokens, true);
      expect(withReason('stop').truncatedByMaxTokens, false);
      expect(withReason(null).truncatedByMaxTokens, false);
    });
  });

  group('PromptBuilder 上下文预算：最新消息不会被整条丢掉', () {
    test('连最新一条都放不下时，保留截断后的这一条', () {
      final character = _char();
      final huge = '啊' * 3000; // 约 3000 tokens
      final session = ChatSession(
        id: 's1',
        characterName: character.name,
        title: 't',
        messages: [ChatMessage(id: 'm1', text: huge, isUser: true)],
      );
      final built = PromptBuilder.build(
        character: character,
        session: session,
        settings: const AppSettings(
          mainPrompt: '',
          promptOrder: [],
          api: APISettings(
            provider: 'openai',
            baseUrl: 'https://example.invalid/v1',
            apiKey: 'k',
            model: 'm',
            temperature: 0.8,
            maxTokens: 100,
          ),
          maxContext: 400,
          tokenPadding: 44,
        ),
      );
      final userMessages =
          built.messages.where((m) => m['role'] == 'user').toList();
      expect(userMessages, isNotEmpty,
          reason: '即使超预算，也必须保留用户最新一句话，否则模型没有输入');
      final content = userMessages.last['content'].toString();
      expect(content.isEmpty, false);
      expect(content.length, lessThan(huge.length));
    });
  });
}
