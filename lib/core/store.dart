import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/demo.dart';
import 'card_import.dart';
import 'lore_io.dart';
import 'models.dart';

/// 在给定基础设置上叠加角色的自定义人格（纯函数，便于在「传入 settings」的
/// 场景复用，例如 PromptBuilder 用的是调用方给的 settings 而非全局单例）。
///
/// 自定义人格名同时作为该角色的 {{user}} 身份：本 App 里人格名就是可编辑的
/// {{user}}，因此人格描述/提示词里的 {{user}} 会被替换成它。
AppSettings applyCharacterPersona(AppSettings base, DemoCharacter character) {
  final name = character.personaNameOverride.trim();
  final desc = character.personaDescriptionOverride.trim();
  if (name.isEmpty && desc.isEmpty) return base;
  var eff = base.copyWith(
    personaDescription: desc.isNotEmpty ? desc : base.personaDescription,
  );
  if (name.isNotEmpty) {
    eff = eff.copyWith(userName: name, personaName: name);
  }
  return eff;
}

/// Small local-first persistence layer. Everything lives in one folder under
/// the app documents directory; no server is involved.
class AppStore extends ChangeNotifier {
  AppStore._();

  static final AppStore instance = AppStore._();

  final List<DemoCharacter> characters = [];
  final List<ChatSession> sessions = [];
  final List<Lorebook> lorebooks = [];
  final List<QuickReplySet> quickReplySets = [];
  final List<PromptPreset> presets = [];
  final List<RegexScript> regexScripts = [];
  String activePresetId = '';
  String activeQuickSetId = '';
  AppSettings settings = const AppSettings();

  Directory? _dir;
  bool _ready = false;

  bool get isReady => _ready;

  /// 本地存储根目录。后台 isolate 不能用 platform channel，所以由主 isolate
  /// 取好路径再传进去（小说生成任务的 checkpoint 就落在这下面）。
  String? get storagePath => _dir?.path;

  Future<void> init() async {
    if (_ready) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      _dir = Directory('${docs.path}/tavern');
      if (!await _dir!.exists()) await _dir!.create(recursive: true);
    } catch (e) {
      debugPrint('Local storage unavailable, using memory: $e');
      _dir = null;
    }

    await _load();
    await _purgeDemoDataOnce();
    await _seedMissingQuickReplies();
    _ready = true;
    notifyListeners();
  }

  Future<void> _purgeDemoDataOnce() async {
    if (_dir == null) return;
    final marker = File('${_dir!.path}/.demo_purged');
    if (await marker.exists()) return;
    final demoNames = demoCharacters.map((c) => c.name).toSet();
    characters.removeWhere(
      (c) => c.rawJson == null && demoNames.contains(c.name),
    );
    sessions.removeWhere((s) => s.id.startsWith('seed-'));
    lorebooks.removeWhere((b) => b.id.startsWith('seed-'));
    quickReplySets.removeWhere((q) => q.id.startsWith('seed-'));
    presets.removeWhere(
      (p) => p.id == 'preset-default' || p.id.startsWith('seed-'),
    );
    regexScripts.removeWhere((r) => r.id.startsWith('seed-'));
    if (settings.personaName == '旅人' &&
        settings.personaDescription == '一个在各地旅行的记录者，习惯先观察再开口。') {
      settings = settings.copyWith(
        userName: '',
        personaName: '',
        personaDescription: '',
      );
      await saveSettings();
    }
    if (!presets.any((p) => p.id == activePresetId)) activePresetId = '';
    if (!quickReplySets.any((q) => q.id == activeQuickSetId)) {
      activeQuickSetId = '';
    }
    await saveCharacters();
    await saveSessions();
    await saveLorebooks();
    await saveQuickReplies();
    await savePresets();
    await saveRegexes();
    await marker.writeAsString(DateTime.now().toIso8601String());
  }

  /// Removes all user content while keeping API and UI preferences.
  Future<void> clearAllContent() async {
    characters.clear();
    sessions.clear();
    lorebooks.clear();
    quickReplySets.clear();
    presets.clear();
    regexScripts.clear();
    activePresetId = '';
    activeQuickSetId = '';
    await saveCharacters();
    await saveSessions();
    await saveLorebooks();
    await saveQuickReplies();
    await savePresets();
    await saveRegexes();
    notifyListeners();
  }

  Future<void> _load() async {
    final chars = await _readJson('characters.json');
    if (chars is List) {
      for (final item in chars.whereType<Map>()) {
        characters.add(
          DemoCharacter.fromJson(Map<String, dynamic>.from(item)),
        );
      }
    }
    final chats = await _readJson('chats.json');
    if (chats is List) {
      for (final item in chats.whereType<Map>()) {
        sessions.add(ChatSession.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    final lore = await _readJson('lorebooks.json');
    if (lore is List) {
      for (final item in lore.whereType<Map>()) {
        lorebooks.add(Lorebook.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    final qr = await _readJson('quickreplies.json');
    if (qr is Map) {
      activeQuickSetId = (qr['active'] ?? '').toString();
      for (final item in (qr['sets'] as List? ?? []).whereType<Map>()) {
        quickReplySets.add(
          QuickReplySet.fromJson(Map<String, dynamic>.from(item)),
        );
      }
    }
    final rx = await _readJson('regex.json');
    if (rx is List) {
      for (final item in rx.whereType<Map>()) {
        regexScripts.add(
          RegexScript.fromJson(Map<String, dynamic>.from(item)),
        );
      }
    }
    final pp = await _readJson('presets.json');
    if (pp is Map) {
      activePresetId = (pp['active'] ?? '').toString();
      for (final item in (pp['presets'] as List? ?? []).whereType<Map>()) {
        presets.add(
          PromptPreset.fromJson(Map<String, dynamic>.from(item)),
        );
      }
      // 迁移：旧版默认预设把 maxTokens 写死成 512，会悄悄覆盖全局「最大回复
      // 长度」，导致长回复（例如世界书要求结尾的心理描写）被截断。512 正是旧
      // 默认值，将其改为 0（跟随全局生成参数），用户仍可在预设里单独设值。
      var migrated = false;
      for (final preset in presets) {
        if (preset.maxTokens == 512) {
          preset.maxTokens = 0;
          migrated = true;
        }
      }
      if (migrated) await savePresets();
    }
    final cfg = await _readJson('settings.json');
    if (cfg is Map) {
      settings = AppSettings.fromJson(Map<String, dynamic>.from(cfg));
    }
  }

  Future<void> _seedMissingQuickReplies() async {
    var added = false;
    for (final set in demoQuickSets) {
      if (quickReplySets.any((q) => q.name == set.name)) continue;
      added = true;
      quickReplySets.add(
        QuickReplySet(
          id: 'seed-qr-${set.name}',
          name: set.name,
          replies: [
            for (final label in set.buttons)
              QuickReply(
                id: 'seed-qr-${set.name}-$label',
                label: label,
                message: label,
              ),
          ],
        ),
      );
    }
    if (quickReplySets.isNotEmpty && activeQuickSetId.isEmpty) {
      activeQuickSetId = quickReplySets.first.id;
    }
    if (added) await saveQuickReplies();
  }

  Future<void> addPreset(PromptPreset preset) async {
    presets.add(preset);
    activePresetId = preset.id;
    await savePresets();
    notifyListeners();
  }

  Future<void> setActivePreset(String id) async {
    activePresetId = id;
    await savePresets();
    notifyListeners();
  }

  Future<void> saveRegexes() async {
    await _writeJson(
      'regex.json',
      regexScripts.map((r) => r.toJson()).toList(),
    );
    notifyListeners();
  }

  /// 按名字取最新的角色对象（角色卡可能被编辑/重新导入）。
  DemoCharacter? characterByName(String name) {
    for (final c in characters) {
      if (c.name == name) return c;
    }
    return null;
  }

  /// 某角色实际使用的 API 配置：角色指定的服务商/模型优先，否则跟随全局。
  APISettings apiForCharacter(DemoCharacter? character) {
    final global = settings.api;
    if (character == null) return global;
    final provider = character.providerOverride.trim();
    if (provider.isEmpty) {
      // 跟随全局，但角色可单独覆盖模型。
      final model = character.modelOverride.trim();
      if (model.isEmpty) return global;
      // 角色级模型若绑定在别的服务商上（换过供应商），旧模型名对新服务商无效，
      // 必须忽略，否则会一直用上一个供应商的模型。
      final pinned = character.modelProviderOverride.trim();
      if (pinned.isNotEmpty && pinned != global.provider) return global;
      return global.copyWith(model: model);
    }
    final profile = global.profiles[provider];
    final defaults = kProviderDefaults[provider];
    var result = global.copyWith(
      provider: provider,
      baseUrl: (profile != null && profile.baseUrl.trim().isNotEmpty)
          ? profile.baseUrl
          : (defaults != null ? defaults.$1 : global.baseUrl),
      apiKey: profile != null ? profile.apiKey : '',
      model: (profile != null && profile.model.trim().isNotEmpty)
          ? profile.model
          : (defaults != null ? defaults.$2 : global.model),
    );
    final model = character.modelOverride.trim();
    final pinned = character.modelProviderOverride.trim();
    if (model.isNotEmpty && (pinned.isEmpty || pinned == provider)) {
      result = result.copyWith(model: model);
    }
    return result;
  }

  /// 按服务商 id 取一份可用的 API 配置（档案优先，缺省用内置默认地址/模型）。
  /// 小说生成这类「临时指定服务商」的场景用它，不影响全局设置。
  APISettings apiForProvider(String providerId, {String model = ''}) {
    final global = settings.api;
    final id = providerId.trim();
    if (id.isEmpty) {
      final m = model.trim();
      return m.isEmpty ? global : global.copyWith(model: m);
    }
    final profile = global.profiles[id];
    final defaults = kProviderDefaults[id];
    var result = global.copyWith(
      provider: id,
      baseUrl: (profile != null && profile.baseUrl.trim().isNotEmpty)
          ? profile.baseUrl
          : (defaults != null ? defaults.$1 : global.baseUrl),
      apiKey: profile != null ? profile.apiKey : '',
      model: (profile != null && profile.model.trim().isNotEmpty)
          ? profile.model
          : (defaults != null ? defaults.$2 : global.model),
    );
    final m = model.trim();
    if (m.isNotEmpty) result = result.copyWith(model: m);
    return result;
  }

  /// 某角色实际使用的人格设置：角色自定义人格优先，否则跟随全局。
  ///
  /// 自定义人格名同时作为该角色的 {{user}}（本 App 里人格名即可编辑的
  /// {{user}} 身份），因此人格文本/提示词里的 {{user}} 会被正确替换成它。
  AppSettings settingsForCharacter(DemoCharacter character) =>
      applyCharacterPersona(settings, character);

  /// 聊天实际使用的完整设置：角色级服务商/模型 + 预设温度/最大回复长度。
  ///
  /// 这是**唯一**的生效口径——聊天请求、提示词预览、请求参数面板都必须走它，
  /// 否则展示值和真正发出去的 body 会不一致（预设 maxTokens>0 时会覆盖全局）。
  AppSettings settingsForChat(DemoCharacter character) {
    var api = apiForCharacter(character);
    final preset = presetForCharacter(character);
    if (preset != null) {
      api = api.copyWith(
        // 预设可标记「温度跟随全局」；老的预设没有该标记时保持覆盖行为。
        temperature:
            preset.inheritTemperature ? api.temperature : preset.temperature,
        // 预设 maxTokens<=0 表示跟随全局。
        maxTokens: preset.maxTokens > 0 ? preset.maxTokens : api.maxTokens,
      );
    }
    return settings.copyWith(api: api);
  }

  PromptPreset? presetForCharacter(DemoCharacter character) {
    if (character.preset.trim().isNotEmpty) {
      for (final preset in presets) {
        if (preset.name == character.preset || preset.id == character.preset) {
          return preset;
        }
      }
    }
    return activePreset;
  }

  /// 角色绑定的世界书：按正向绑定（character.lorebook = 书名/ID）优先，
  /// 找不到再按反向绑定（book.linked == 角色名）兜底。未绑定返回 null。
  Lorebook? lorebookForCharacter(DemoCharacter character) {
    final key = character.lorebook.trim();
    if (key.isNotEmpty && key != '未绑定') {
      for (final b in lorebooks) {
        if (b.name == key || b.id == key) return b;
      }
    }
    for (final b in lorebooks) {
      if (b.linked == character.name && b.entries.isNotEmpty) return b;
    }
    return null;
  }

  PromptPreset? get activePreset {
    for (final preset in presets) {
      if (preset.id == activePresetId) return preset;
    }
    return presets.isEmpty ? null : presets.first;
  }


  Future<void> savePresets() async {
    await _writeJson('presets.json', {
      'active': activePresetId,
      'presets': presets.map((p) => p.toJson()).toList(),
      'regexes': regexScripts.map((r) => r.toJson()).toList(),
    });
    notifyListeners();
  }

  QuickReplySet? get activeQuickSet {
    for (final set in quickReplySets) {
      if (set.id == activeQuickSetId) return set;
    }
    return quickReplySets.isEmpty ? null : quickReplySets.first;
  }

  Future<void> saveQuickReplies() async {
    await _writeJson('quickreplies.json', {
      'active': activeQuickSetId,
      'sets': quickReplySets.map((s) => s.toJson()).toList(),
    });
    notifyListeners();
  }

  Future<void> deleteLorebook(String id) async {
    lorebooks.removeWhere((b) => b.id == id);
    await saveLorebooks();
    notifyListeners();
  }

  Future<void> addLorebook(Lorebook book) async {
    final index = lorebooks.indexWhere((b) => b.id == book.id);
    if (index >= 0) {
      lorebooks[index] = book;
    } else {
      lorebooks.add(book);
    }
    await saveLorebooks();
    notifyListeners();
  }

  Future<void> saveLorebooks() async {
    await _writeJson(
      'lorebooks.json',
      lorebooks.map((b) => b.toJson()).toList(),
    );
    notifyListeners();
  }

  ChatSession? sessionById(String? id) {
    if (id == null) return null;
    for (final session in sessions) {
      if (session.id == id) return session;
    }
    return null;
  }

  ChatSession sessionFor(DemoCharacter character) {
    ChatSession? latest;
    for (final session in sessions) {
      if (session.characterName != character.name) continue;
      if (latest == null || session.updatedAt > latest.updatedAt) {
        latest = session;
      }
    }
    if (latest != null) return latest;
    final session = ChatSession(
      id: 'chat-${DateTime.now().microsecondsSinceEpoch}',
      characterName: character.name,
      title: '${character.name} · 新对话',
      messages: [
        if (character.greeting.trim().isNotEmpty)
          ChatMessage(
            id: 'greet-${DateTime.now().microsecondsSinceEpoch}',
            text: character.greeting,
            time: _timeLabel(),
          ),
      ],
    );
    sessions.add(session);
    saveSessions();
    return session;
  }

  ChatSession createSession(
    DemoCharacter character, {
    String? title,
    String? greeting,
    List<ChatMessage>? messages,
  }) {
    final session = ChatSession(
      id: 'chat-${DateTime.now().microsecondsSinceEpoch}',
      characterName: character.name,
      title: title ?? '${character.name} · 新对话',
      messages: messages ??
          [
            if ((greeting ?? character.greeting).trim().isNotEmpty)
              ChatMessage(
                id: 'greet-${DateTime.now().microsecondsSinceEpoch}',
                text: greeting ?? character.greeting,
                time: _timeLabel(),
              ),
          ],
    );
    sessions.add(session);
    saveSessions();
    return session;
  }

  ChatSession branchSession(
    ChatSession source, {
    required int throughIndex,
    String? title,
  }) {
    final cut = source.messages.isEmpty
        ? -1
        : throughIndex.clamp(0, source.messages.length - 1);
    final copied = cut < 0
        ? <ChatMessage>[]
        : source.messages
            .take(cut + 1)
            .map((m) => m.copyWith())
            .toList();
    final session = ChatSession(
      id: 'branch-${DateTime.now().microsecondsSinceEpoch}',
      characterName: source.characterName,
      title: title ?? '${source.title} · 分支',
      messages: copied,
      parentId: source.id,
      mainChatId: source.mainChatId ?? source.id,
      summary: source.summary,
      summaryUpTo: source.summaryUpTo,
      authorNote: source.authorNote,
      authorNoteOverride: source.authorNoteOverride,
    );
    sessions.add(session);
    saveSessions();
    return session;
  }

  Future<void> deleteSession(String id) async {
    sessions.removeWhere((s) => s.id == id);
    await saveSessions();
  }

  String exportChatJsonl(ChatSession session) {
    final header = jsonEncode({
      'user_name': settings.userName,
      'character_name': session.characterName,
      'create_date': DateTime.fromMillisecondsSinceEpoch(
        session.updatedAt,
      ).toIso8601String(),
      'chat_metadata': {
        'integrity': session.id,
        'variables': session.variables,
        'summary': session.summary,
      },
    });
    final lines = <String>[header];
    for (final m in session.messages) {
      lines.add(jsonEncode({
        'name': m.isUser ? settings.userName : session.characterName,
        'is_user': m.isUser,
        'is_system': m.isSystem,
        'send_date': DateTime.fromMillisecondsSinceEpoch(m.createdAt).toIso8601String(),
        'mes': m.text,
        'extra': {
          'bookmarked': m.bookmarked,
          'hidden': m.hidden,
          'model': m.model,
          'apiProvider': m.apiProvider,
          'promptTokens': m.promptTokens,
          'completionTokens': m.completionTokens,
          'durationMs': m.durationMs,
        },
        'swipes': m.swipes,
        'swipe_id': m.swipeIndex,
      }));
    }
    return lines.join('\n');
  }

  Future<ChatSession?> importChatText(
    String characterName,
    String raw, {
    bool jsonl = true,
  }) async {
    final messages = <ChatMessage>[];
    String summary = '';
    Map<String, String> variables = {};
    if (jsonl) {
      for (final line in raw.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is! Map) continue;
          final map = Map<String, dynamic>.from(decoded);
          if (map['chat_metadata'] is Map) {
            final metadata = Map<String, dynamic>.from(map['chat_metadata'] as Map);
            summary = (metadata['summary'] ?? '').toString();
            if (metadata['variables'] is Map) {
              variables = (metadata['variables'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              );
            }
          }
          if (map.containsKey('mes')) {
            messages.add(ChatMessage(
              id: 'import-${messages.length}-${DateTime.now().microsecondsSinceEpoch}',
              text: (map['mes'] ?? '').toString(),
              isUser: map['is_user'] == true,
              isSystem: map['is_system'] == true,
              swipes: (map['swipes'] as List?)?.map((e) => e.toString()).toList(),
              swipeIndex: (map['swipe_id'] as num?)?.toInt() ?? 0,
              bookmarked: (map['extra'] is Map && map['extra']['bookmarked'] == true),
              hidden: (map['extra'] is Map && map['extra']['hidden'] == true),
              createdAt: DateTime.tryParse(
                    (map['send_date'] ?? map['createdAt'] ?? '').toString(),
                  )?.millisecondsSinceEpoch ??
                  DateTime.now().millisecondsSinceEpoch,
              model: map['extra'] is Map
                  ? map['extra']['model']?.toString()
                  : null,
              apiProvider: map['extra'] is Map
                  ? map['extra']['apiProvider']?.toString()
                  : null,
              promptTokens: map['extra'] is Map
                  ? (map['extra']['promptTokens'] as num?)?.toInt()
                  : null,
              completionTokens: map['extra'] is Map
                  ? (map['extra']['completionTokens'] as num?)?.toInt()
                  : null,
              durationMs: map['extra'] is Map
                  ? (map['extra']['durationMs'] as num?)?.toInt()
                  : null,
            ));
          }
        } catch (_) {}
      }
    } else {
      for (final line in raw.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final split = trimmed.indexOf(': ');
        if (split <= 0) {
          messages.add(ChatMessage(
            id: 'import-txt-${messages.length}',
            text: trimmed,
          ));
          continue;
        }
        final speaker = trimmed.substring(0, split).trim();
        final text = trimmed.substring(split + 2).trim();
        if (text.isEmpty) continue;
        messages.add(ChatMessage(
          id: 'import-txt-${messages.length}',
          text: text,
          isUser: speaker ==
              (settings.userName.trim().isEmpty
                  ? 'User'
                  : settings.userName),
        ));
      }
    }
    if (messages.isEmpty) return null;
    final session = ChatSession(
      id: 'import-${DateTime.now().microsecondsSinceEpoch}',
      characterName: characterName,
      title: '$characterName · 导入',
      messages: messages,
      summary: summary,
      summaryUpTo: messages.length,
      variables: variables,
    );
    sessions.add(session);
    await saveSessions();
    notifyListeners();
    return session;
  }

  Future<void> deletePreset(String id) async {
    presets.removeWhere((p) => p.id == id);
    if (activePresetId == id) {
      activePresetId = presets.isEmpty ? '' : presets.first.id;
    }
    await savePresets();
    notifyListeners();
  }

  Future<void> recordSearch(String query) async {
    final value = query.trim();
    if (value.isEmpty) return;
    final next = [value, ...settings.recentSearches.where((e) => e != value)]
        .take(8)
        .toList();
    settings = settings.copyWith(recentSearches: next);
    await saveSettings();
  }

  Future<void> clearSearches() async {
    settings = settings.copyWith(recentSearches: const []);
    await saveSettings();
  }

  String exportChatTxt(ChatSession session) {
    final buffer = StringBuffer();
    for (final m in session.messages) {
      if (m.isSystem || m.hidden) continue;
      final userName = settings.userName.trim().isEmpty
          ? 'User'
          : settings.userName;
      buffer.writeln('${m.isUser ? userName : session.characterName}: ${m.text}');
      buffer.writeln();
    }
    return buffer.toString();
  }

  String exportBackup() {
    return jsonEncode({
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'characters': characters.map((c) => c.toJson()).toList(),
      'sessions': sessions.map((s) => s.toJson()).toList(),
      'settings': settings.toJson(),
      'lorebooks': lorebooks.map((b) => b.toJson()).toList(),
      'quickReplySets': quickReplySets.map((q) => q.toJson()).toList(),
      'activeQuickSetId': activeQuickSetId,
      'presets': presets.map((p) => p.toJson()).toList(),
      'activePresetId': activePresetId,
      'regexes': regexScripts.map((r) => r.toJson()).toList(),
    });
  }

  Future<bool> importBackup(String raw) async {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return false;
      final data = Map<String, dynamic>.from(decoded);
      if (data['characters'] is List) {
        characters
          ..clear()
          ..addAll(
            (data['characters'] as List)
                .whereType<Map>()
                .map((e) => DemoCharacter.fromJson(Map<String, dynamic>.from(e))),
          );
      }
      if (data['sessions'] is List) {
        sessions
          ..clear()
          ..addAll(
            (data['sessions'] as List)
                .whereType<Map>()
                .map((e) => ChatSession.fromJson(Map<String, dynamic>.from(e))),
          );
      }
      if (data['settings'] is Map) {
        settings = AppSettings.fromJson(Map<String, dynamic>.from(data['settings'] as Map));
      }
      if (data['lorebooks'] is List) {
        lorebooks
          ..clear()
          ..addAll(
            (data['lorebooks'] as List)
                .whereType<Map>()
                .map((e) => Lorebook.fromJson(Map<String, dynamic>.from(e))),
          );
      }
      if (data['quickReplySets'] is List) {
        quickReplySets
          ..clear()
          ..addAll(
            (data['quickReplySets'] as List)
                .whereType<Map>()
                .map((e) => QuickReplySet.fromJson(Map<String, dynamic>.from(e))),
          );
        activeQuickSetId = (data['activeQuickSetId'] ?? '').toString();
      }
      if (data['regexes'] is List) {
        regexScripts
          ..clear()
          ..addAll(
            (data['regexes'] as List)
                .whereType<Map>()
                .map((e) => RegexScript.fromJson(Map<String, dynamic>.from(e))),
          );
      }
      if (data['presets'] is List) {
        presets
          ..clear()
          ..addAll(
            (data['presets'] as List)
                .whereType<Map>()
                .map((e) => PromptPreset.fromJson(Map<String, dynamic>.from(e))),
          );
        activePresetId = (data['activePresetId'] ?? '').toString();
      }
      await saveCharacters();
      await saveSessions();
      await saveSettings();
      await saveLorebooks();
      await saveQuickReplies();
      await savePresets();
      await saveRegexes();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> deleteCharacter(
    DemoCharacter character, {
    bool deleteChats = false,
  }) async {
    characters.removeWhere((c) => c.name == character.name);
    if (deleteChats) {
      sessions.removeWhere((s) => s.characterName == character.name);
      await saveSessions();
    }
    await saveCharacters();
    notifyListeners();
  }

  Future<void> replaceCharacter(
    DemoCharacter character, {
    required String previousName,
  }) async {
    final index = characters.indexWhere((c) => c.name == previousName);
    if (index >= 0) {
      characters[index] = character;
    } else {
      final fallback = characters.indexWhere((c) => c.name == character.name);
      if (fallback >= 0) {
        characters[fallback] = character;
      } else {
        characters.add(character);
      }
    }
    if (previousName != character.name) {
      for (final session in sessions) {
        if (session.characterName == previousName) {
          session.characterName = character.name;
        }
      }
      for (final book in lorebooks) {
        if (book.linked == previousName) {
          book.linked = character.name;
        }
      }
      await saveSessions();
      await saveLorebooks();
    }
    await saveCharacters();
    notifyListeners();
  }

  Future<void> addCharacter(DemoCharacter character) async {
    final index = characters.indexWhere((c) => c.name == character.name);
    if (index >= 0) {
      characters[index] = character;
    } else {
      characters.add(character);
    }
    await saveCharacters();
    notifyListeners();
  }

  Future<Lorebook?> importLorebook(
    Uint8List bytes,
    String fileName,
  ) async {
    final book = parseWorldInfo(bytes, fileName);
    if (book == null) return null;
    await addLorebook(book);
    return book;
  }

  String exportLorebookJson(Lorebook book) =>
      const JsonEncoder.withIndent('  ').convert(lorebookToWorldJson(book));

  Future<DemoCharacter?> importCard(Uint8List bytes, String fileName) async {
    var card = parseCharacterCard(bytes, fileName);
    if (card == null) return null;
    final embedded = parseCharacterBook(card.rawJson, linked: card.name);
    if (embedded != null) {
      await addLorebook(embedded);
      card = card.copyWith(lorebook: embedded.name);
    }
    await addCharacter(card);
    return card;
  }

  Future<void> saveCharacters() async {
    await _writeJson(
      'characters.json',
      characters.map((c) => c.toJson()).toList(),
    );
  }

  Future<void> saveSessions() async {
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    await _writeJson('chats.json', sessions.map((s) => s.toJson()).toList());
    notifyListeners();
  }

  Future<void> saveSettings() async {
    await _writeJson('settings.json', settings.toJson());
    notifyListeners();
  }

  Future<Object?> _readJson(String name) async {
    if (_dir == null) return null;
    final file = File('${_dir!.path}/$name');
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString());
    } catch (e) {
      debugPrint('read $name failed: $e');
      return null;
    }
  }

  Future<void> logImportFailures(
    List<String> failures, {
    String source = 'import',
  }) async {
    if (_dir == null || failures.isEmpty) return;
    final file = File('${_dir!.path}/import_failures.log');
    final stamp = DateTime.now().toIso8601String();
    await file.writeAsString(
      '$stamp [$source]\n${failures.join('\n')}\n\n',
      mode: FileMode.append,
    );
  }

  Future<String> readImportFailures() async {
    if (_dir == null) return '';
    final file = File('${_dir!.path}/import_failures.log');
    if (!await file.exists()) return '';
    return file.readAsString();
  }

  Future<void> _writeJson(String name, Object value) async {
    if (_dir == null) return;
    final file = File('${_dir!.path}/$name');
    final temp = File('${file.path}.tmp');
    try {
      await temp.writeAsString(jsonEncode(value), flush: true);
      if (await file.exists()) await file.delete();
      await temp.rename(file.path);
    } catch (e) {
      debugPrint('write $name failed: $e');
    }
  }

  String _timeLabel() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }
}
