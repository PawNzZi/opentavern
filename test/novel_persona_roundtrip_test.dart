// 角色级 {{user}} 人格（user 预设）随角色卡导出/导入的回归测试。
//
// 覆盖三条写入通道（data.extensions / 顶层 extensions / data.novel_user）、
// PNG 往返（不带书、带书）、JSON 文本往返、publish 链路往返、旧卡兼容，以及
// 导入后 `{{user}}` 是否真的按该预设生效。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/card_import.dart';
import 'package:tavern_app/core/character_png.dart';
import 'package:tavern_app/core/models.dart';
import 'package:tavern_app/core/novel/novel_types.dart';
import 'package:tavern_app/core/novel/publish.dart';
import 'package:tavern_app/core/png_card_export.dart';
import 'package:tavern_app/core/store.dart';
import 'package:tavern_app/data/demo.dart';

const _personaName = '姐夫';
const _personaDescription = '你是{{user}}，小姨子的姐夫，油滑但讲义气。';

DemoCharacter _char({
  String name = '秦芷柔',
  String lorebook = '未绑定',
  String personaName = _personaName,
  String personaDescription = _personaDescription,
}) =>
    DemoCharacter(
      name: name,
      initial: '秦',
      title: '旧城酒馆的老板娘',
      tagline: '她总能看穿谎言。',
      creator: '小说生成',
      version: '1.0',
      description: '旧城酒馆的老板娘，{{char}}知道每个客人的秘密。',
      greeting: '“来了？坐。”',
      tags: const ['言情', '都市'],
      lorebook: lorebook,
      preset: '默认',
      chats: 0,
      tokens: '42',
      colors: const [Color(0xFF6B4E3D), Color(0xFFC99A5B)],
      personality: '精明，嘴硬心软',
      scenario: '旧城酒馆',
      exampleDialogue: '<START>\n{{user}}: 你好\n{{char}}: 坐吧。',
      personaNameOverride: personaName,
      personaDescriptionOverride: personaDescription,
    );

Lorebook _book() => Lorebook(
      id: 'persona-test-book',
      name: '旧城世界书',
      entries: [
        LoreEntry(
          id: 'p-e0',
          name: '酒馆',
          keys: const ['酒馆', '旧城酒馆'],
          content: '旧城酒馆在城西，招牌是一块褪色的木牌。',
          order: 7,
        ),
        LoreEntry(
          id: 'p-e1',
          name: '常驻世界观',
          content: '这个世界没有魔法，只有人情世故。',
          constant: true,
          position: 'after',
        ),
      ],
    );

/// 手工构造一张卡，只放指定通道，用来验证读取优先级/旧卡兼容。
Map<String, dynamic> _rawCard({
  Map<String, dynamic>? dataExtensions,
  Map<String, dynamic>? rootExtensions,
  Map<String, dynamic>? novelUser,
}) =>
    <String, dynamic>{
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'name': '秦芷柔',
      'description': '旧城酒馆的老板娘。',
      'first_mes': '“来了？”',
      if (rootExtensions != null)
        'extensions': <String, dynamic>{
          'novel_user_name': rootExtensions['novel_user_name'],
          if (rootExtensions.containsKey('novel_user_description'))
            'novel_user_description': rootExtensions['novel_user_description'],
        },
      'data': <String, dynamic>{
        'name': '秦芷柔',
        'description': '旧城酒馆的老板娘。',
        'first_mes': '“来了？”',
        if (dataExtensions != null)
          'extensions': <String, dynamic>{
            'world': '',
            if (dataExtensions.containsKey('novel_user_name'))
              'novel_user_name': dataExtensions['novel_user_name'],
            if (dataExtensions.containsKey('novel_user_description'))
              'novel_user_description':
                  dataExtensions['novel_user_description'],
          },
        if (novelUser != null)
          'novel_user': Map<String, dynamic>.from(novelUser),
      },
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('toCardJson 三通道写入', () {
    test('data.extensions / 顶层 extensions / data.novel_user 都写入正确值',
        () {
      final json = _char().toCardJson();
      final data = json['data'] as Map<String, dynamic>;

      // 通道 1：data.extensions（历史格式，必须保留给旧版本读）。
      final dataExt = data['extensions'] as Map<String, dynamic>;
      expect(dataExt['novel_user_name'], _personaName);
      expect(dataExt['novel_user_description'], _personaDescription);

      // 通道 2：顶层 extensions（V2 允许根级 extensions）。
      final rootExt = json['extensions'] as Map<String, dynamic>;
      expect(rootExt['novel_user_name'], _personaName);
      expect(rootExt['novel_user_description'], _personaDescription);

      // 通道 3：data.novel_user 结构化块。
      final novelUser = data['novel_user'] as Map<String, dynamic>;
      expect(novelUser['name'], _personaName);
      expect(novelUser['description'], _personaDescription);

      // 既有字段完全兼容：V2 头、world 等仍在。
      expect(json['spec'], 'chara_card_v2');
      expect(json['spec_version'], '2.0');
      expect(dataExt['world'], '');
      expect(data['name'], '秦芷柔');
      expect(data['first_mes'], '“来了？坐。”');
      expect(data.containsKey('character_book'), isFalse);
    });

    test('空 persona 时三条通道都不写（不产生空键）', () {
      for (final c in [
        _char(personaName: '', personaDescription: ''),
        _char(personaName: '  ', personaDescription: '\n\t '),
      ]) {
        final json = c.toCardJson();
        final data = json['data'] as Map<String, dynamic>;
        final dataExt = data['extensions'] as Map<String, dynamic>;
        expect(dataExt.containsKey('novel_user_name'), isFalse);
        expect(dataExt.containsKey('novel_user_description'), isFalse);
        expect(json.containsKey('extensions'), isFalse);
        expect(data.containsKey('novel_user'), isFalse);
      }
    });

    test('只有名字 / 只有描述时各通道也只写存在的那一项', () {
      final nameOnly =
          _char(personaName: '姐夫', personaDescription: '').toCardJson();
      final nameOnlyData = nameOnly['data'] as Map<String, dynamic>;
      expect(
        (nameOnlyData['extensions'] as Map)['novel_user_name'],
        '姐夫',
      );
      expect(
        (nameOnlyData['extensions'] as Map)
            .containsKey('novel_user_description'),
        isFalse,
      );
      expect(
        (nameOnly['extensions'] as Map).containsKey('novel_user_description'),
        isFalse,
      );
      final nameOnlyBlock = nameOnlyData['novel_user'] as Map<String, dynamic>;
      expect(nameOnlyBlock['name'], '姐夫');
      expect(nameOnlyBlock.containsKey('description'), isFalse);

      final descOnly = _char(
        personaName: '',
        personaDescription: '只改描述',
      ).toCardJson();
      final descOnlyData = descOnly['data'] as Map<String, dynamic>;
      expect(
        (descOnlyData['extensions'] as Map)
            .containsKey('novel_user_name'),
        isFalse,
      );
      expect(
        (descOnlyData['extensions'] as Map)['novel_user_description'],
        '只改描述',
      );
      expect(
        ((descOnlyData['novel_user'] as Map)['description']),
        '只改描述',
      );
    });
  });

  group('PNG 往返', () {
    test('不带世界书：buildCharacterCardPng → parseCharacterCard', () async {
      final bytes = await buildCharacterCardPng(_char());
      final back = parseCharacterCard(bytes, 'persona.png');
      expect(back, isNotNull);
      expect(back!.name, '秦芷柔');
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, _personaDescription);
    });

    test('带世界书：persona 与世界书条目都完好', () async {
      final book = _book();
      final bytes = await buildCharacterCardPng(
        _char(lorebook: book.name),
        book: book,
      );
      final back = parseCharacterCard(bytes, 'persona-book.png');
      expect(back, isNotNull);
      expect(back!.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, _personaDescription);
      expect(back.lorebook, book.name);

      final parsedBook = parseCharacterBook(back.rawJson, linked: back.name);
      expect(parsedBook, isNotNull);
      expect(parsedBook!.entries.length, 2);
      expect(parsedBook.entries[0].name, '酒馆');
      expect(parsedBook.entries[0].keys, ['酒馆', '旧城酒馆']);
      expect(parsedBook.entries[0].content, '旧城酒馆在城西，招牌是一块褪色的木牌。');
      expect(parsedBook.entries[1].constant, isTrue);

      // persona 不能塞进世界书条目里（会污染世界书），只应出现在卡元数据中。
      for (final e in parsedBook.entries) {
        expect(e.content.contains(_personaName), isFalse);
        expect(e.content.contains(_personaDescription), isFalse);
      }
    });
  });

  group('JSON 文本往返', () {
    test('toCardJson → UTF-8 字节 → parseCharacterCard(.json)', () {
      final json = _char().toCardJson();
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(json)));
      final back = parseCharacterCard(bytes, 'persona.json');
      expect(back, isNotNull);
      expect(back!.name, '秦芷柔');
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, _personaDescription);
    });
  });

  group('publish 链路往返', () {
    test('DraftCard → draftToCharacter → toCardJson → embedCardInPng → 解析',
        () async {
      const draft = DraftCard(
        name: '秦芷柔',
        description: '旧城酒馆的老板娘。',
        firstMes: '“来了？坐。”',
        userName: _personaName,
        userDescription: _personaDescription,
      );
      final character = await draftToCharacter(draft);
      expect(character.personaNameOverride, _personaName);
      expect(character.personaDescriptionOverride, _personaDescription);

      // 与真实导出路径一致：先有底图 PNG，再把 toCardJson 写入 tEXt。
      final basePng = await buildCharacterCardPng(character);
      final embedded = embedCardInPng(basePng, character.toCardJson());
      final back = parseCharacterCard(embedded, 'publish.png');
      expect(back, isNotNull);
      expect(back!.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, _personaDescription);
    });
  });

  group('旧卡兼容 / 读取优先级', () {
    test('old 格式：只有 data.extensions.novel_user_* 也能读', () {
      final back = DemoCharacter.fromCardJson(
        _rawCard(dataExtensions: {
          'novel_user_name': _personaName,
          'novel_user_description': '你是{{user}}，旧格式。',
        }),
      );
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, '你是{{user}}，旧格式。');
    });

    test('new 格式：只有 data.novel_user 也能读', () {
      final back = DemoCharacter.fromCardJson(
        _rawCard(novelUser: {
          'name': _personaName,
          'description': '你是{{user}}，新格式。',
        }),
      );
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, '你是{{user}}，新格式。');
    });

    test('只有顶层 extensions 也能读', () {
      final back = DemoCharacter.fromCardJson(
        _rawCard(rootExtensions: {
          'novel_user_name': _personaName,
          'novel_user_description': '你是{{user}}，根级。',
        }),
      );
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, '你是{{user}}，根级。');
    });

    test('name/description 各自独立回退（可来自不同通道）', () {
      final json = _rawCard(
        rootExtensions: {'novel_user_name': _personaName},
        novelUser: {'description': '描述来自结构化块'},
      );
      final back = DemoCharacter.fromCardJson(json);
      expect(back.personaNameOverride, _personaName);
      expect(back.personaDescriptionOverride, '描述来自结构化块');

      // 扁平变体 data.novel_user_name 也能兜底。
      final flat = _rawCard();
      (flat['data'] as Map<String, dynamic>)['novel_user_name'] = '扁平名';
      (flat['data'] as Map<String, dynamic>)['novel_user_description'] = '扁平描述';
      final flatBack = DemoCharacter.fromCardJson(flat);
      expect(flatBack.personaNameOverride, '扁平名');
      expect(flatBack.personaDescriptionOverride, '扁平描述');
    });
  });

  group('导入后角色级 {{user}} 生效', () {
    test('parseCharacterCard 读回后 settingsForCharacter 使用预设名/描述',
        () async {
      final store = AppStore.instance;
      store.settings = const AppSettings(
        userName: '旅人',
        personaName: '旅人',
        personaDescription: '全局描述',
      );

      final bytes = await buildCharacterCardPng(_char());
      final back = parseCharacterCard(bytes, 'persona.png');
      expect(back, isNotNull);

      final eff = store.settingsForCharacter(back!);
      expect(eff.userName, _personaName);
      expect(eff.personaName, _personaName);
      expect(eff.personaDescription, _personaDescription);

      // 纯函数版本同样生效（PromptBuilder 用的是调用方传入的 settings）。
      final applied = applyCharacterPersona(const AppSettings(), back);
      expect(applied.userName, _personaName);
      expect(applied.personaDescription, _personaDescription);
    });
  });
}
