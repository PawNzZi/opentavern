import 'dart:convert';

class ChatAttachment {
  ChatAttachment({
    required this.id,
    required this.name,
    required this.mime,
    this.base64 = '',
    this.text = '',
  });

  final String id;
  final String name;
  final String mime;
  final String base64;
  final String text;

  bool get isImage => mime.startsWith('image/');

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mime': mime,
        'base64': base64,
        'text': text,
      };

  factory ChatAttachment.fromJson(Map<String, dynamic> json) {
    return ChatAttachment(
      id: (json['id'] ?? 'a${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? 'image').toString(),
      mime: (json['mime'] ?? 'image/png').toString(),
      base64: (json['base64'] ?? '').toString(),
      text: (json['text'] ?? '').toString(),
    );
  }
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.text,
    this.isUser = false,
    this.isSystem = false,
    this.time,
    this.reasoning,
    this.model,
    this.apiProvider,
    this.promptTokens,
    this.completionTokens,
    this.durationMs,
    List<String>? swipes,
    this.swipeIndex = 0,
    this.hidden = false,
    this.bookmarked = false,
    int? createdAt,
    List<ChatAttachment>? attachments,
    this.maxTokensSent,
    this.temperatureSent,
    this.finishReason,
  })  : swipes = swipes ?? [text],
        attachments = attachments ?? [],
        createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String text;
  final bool isUser;
  bool isSystem;
  String? time;
  String? reasoning;
  String? model;
  String? apiProvider;
  int? promptTokens;
  int? completionTokens;
  int? durationMs;
  List<String> swipes;
  int swipeIndex;
  bool hidden;
  bool bookmarked;
  final int createdAt;
  final List<ChatAttachment> attachments;

  /// 本次请求真正发给服务商的 `max_tokens`（预设可能覆盖全局，必须记录实际值）。
  int? maxTokensSent;

  /// 本次请求真正使用的温度。
  double? temperatureSent;

  /// 服务商返回的结束原因：`stop` / `length` / `max_tokens` / `content_filter` …
  /// `length`/`max_tokens` 表示回复被最大回复长度截断。
  String? finishReason;

  /// 是否因为 max_tokens 被截断（不同厂商用词不同）。
  bool get truncatedByMaxTokens {
    final r = (finishReason ?? '').toLowerCase();
    return r == 'length' || r == 'max_tokens' || r == 'max_output_tokens';
  }

  bool get hasSwipes => swipes.length > 1;

  String get currentSwipe =>
      swipes.isEmpty ? text : swipes[swipeIndex.clamp(0, swipes.length - 1)];

  ChatMessage copyWith({
    String? text,
    String? time,
    String? reasoning,
    String? model,
    String? apiProvider,
    int? promptTokens,
    int? completionTokens,
    int? durationMs,
    List<String>? swipes,
    int? swipeIndex,
    bool? hidden,
    bool? bookmarked,
    List<ChatAttachment>? attachments,
    int? maxTokensSent,
    double? temperatureSent,
    String? finishReason,
  }) {
    return ChatMessage(
      id: id,
      text: text ?? this.text,
      isUser: isUser,
      isSystem: isSystem,
      time: time ?? this.time,
      reasoning: reasoning ?? this.reasoning,
      model: model ?? this.model,
      apiProvider: apiProvider ?? this.apiProvider,
      promptTokens: promptTokens ?? this.promptTokens,
      completionTokens: completionTokens ?? this.completionTokens,
      durationMs: durationMs ?? this.durationMs,
      maxTokensSent: maxTokensSent ?? this.maxTokensSent,
      temperatureSent: temperatureSent ?? this.temperatureSent,
      finishReason: finishReason ?? this.finishReason,
      swipes: swipes ?? List.of(this.swipes),
      swipeIndex: swipeIndex ?? this.swipeIndex,
      hidden: hidden ?? this.hidden,
      bookmarked: bookmarked ?? this.bookmarked,
      attachments: attachments ?? List.of(this.attachments),
      createdAt: this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'isUser': isUser,
        'isSystem': isSystem,
        'time': time,
        'reasoning': reasoning,
        'model': model,
        'apiProvider': apiProvider,
        'promptTokens': promptTokens,
        'completionTokens': completionTokens,
        'durationMs': durationMs,
        'maxTokensSent': maxTokensSent,
        'temperatureSent': temperatureSent,
        'finishReason': finishReason,
        'swipes': swipes,
        'swipeIndex': swipeIndex,
        'hidden': hidden,
        'bookmarked': bookmarked,
        'createdAt': createdAt,
        'attachments': attachments.map((a) => a.toJson()).toList(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: (json['id'] ?? 'm${DateTime.now().microsecondsSinceEpoch}').toString(),
      text: (json['text'] ?? json['mes'] ?? '').toString(),
      isUser: json['isUser'] == true || json['is_user'] == true,
      isSystem: json['isSystem'] == true || json['is_system'] == true,
      time: json['time']?.toString() ?? json['send_date']?.toString(),
      reasoning: json['reasoning']?.toString(),
      model: json['model']?.toString(),
      apiProvider: json['apiProvider']?.toString(),
      promptTokens: (json['promptTokens'] as num?)?.toInt(),
      completionTokens: (json['completionTokens'] as num?)?.toInt(),
      durationMs: (json['durationMs'] as num?)?.toInt(),
      maxTokensSent: (json['maxTokensSent'] as num?)?.toInt(),
      temperatureSent: (json['temperatureSent'] as num?)?.toDouble(),
      finishReason: json['finishReason']?.toString(),
      swipes: (json['swipes'] as List?)?.map((e) => e.toString()).toList(),
      swipeIndex: (json['swipeIndex'] as num?)?.toInt() ??
          (json['swipe_id'] as num?)?.toInt() ??
          0,
      hidden: json['hidden'] == true,
      bookmarked: json['bookmarked'] == true,
      createdAt: (json['createdAt'] as num?)?.toInt(),
      attachments: (json['attachments'] as List?)
              ?.whereType<Map>()
              .map((e) => ChatAttachment.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          [],
    );
  }
}

class ChatSession {
  ChatSession({
    required this.id,
    required this.characterName,
    required this.title,
    List<ChatMessage>? messages,
    this.pinned = false,
    int? updatedAt,
    Map<String, String>? variables,
    this.summary = '',
    this.summaryUpTo = 0,
    this.authorNote = '',
    this.authorNoteOverride = false,
    this.parentId,
    this.mainChatId,
    Map<String, dynamic>? statData,
  })  : messages = messages ?? [],
        variables = variables ?? {},
        statData = statData ?? {},
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String characterName;
  String title;
  final List<ChatMessage> messages;
  bool pinned;
  int updatedAt;
  final Map<String, String> variables;

  /// 世界书状态栏的嵌套变量树（MVU stat_data），随回复中的 JSONPatch 更新。
  Map<String, dynamic> statData;
  String summary;
  int summaryUpTo;
  String authorNote;
  bool authorNoteOverride;
  String? parentId;
  String? mainChatId;

  ChatMessage? get lastMessage {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].text.trim().isNotEmpty) return messages[i];
    }
    return null;
  }

  String get snippet {
    final m = lastMessage;
    if (m == null) return '还没有消息';
    final text = m.text.replaceAll('\n', ' ').trim();
    return text.length > 42 ? '${text.substring(0, 42)}…' : text;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'characterName': characterName,
        'title': title,
        'pinned': pinned,
        'updatedAt': updatedAt,
        'variables': variables,
        'statData': statData,
        'summary': summary,
        'summaryUpTo': summaryUpTo,
        'authorNote': authorNote,
        'authorNoteOverride': authorNoteOverride,
        'parentId': parentId,
        'mainChatId': mainChatId,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory ChatSession.fromJson(Map<String, dynamic> json) {
    return ChatSession(
      id: (json['id'] ?? 'c${DateTime.now().microsecondsSinceEpoch}').toString(),
      characterName: (json['characterName'] ?? '').toString(),
      title: (json['title'] ?? '新对话').toString(),
      pinned: json['pinned'] == true,
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
      variables: (json['variables'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          ) ??
          {},
      statData: (json['statData'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v),
          ) ??
          {},
      summary: (json['summary'] ?? '').toString(),
      summaryUpTo: (json['summaryUpTo'] as num?)?.toInt() ?? 0,
      authorNote: (json['authorNote'] ?? '').toString(),
      authorNoteOverride: json['authorNoteOverride'] == true,
      parentId: json['parentId']?.toString(),
      mainChatId: json['mainChatId']?.toString(),
      messages: (json['messages'] as List?)
              ?.whereType<Map>()
              .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          [],
    );
  }
}

/// 单个服务商的独立连接档案：地址 / 密钥 / 模型各自保存，切换服务商时
/// 互不串用（尤其是密钥）。
class ProviderProfile {
  const ProviderProfile({
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
  });

  final String baseUrl;
  final String apiKey;
  final String model;

  bool get isEmpty =>
      baseUrl.trim().isEmpty && apiKey.trim().isEmpty && model.trim().isEmpty;

  ProviderProfile copyWith({String? baseUrl, String? apiKey, String? model}) {
    return ProviderProfile(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
    );
  }

  Map<String, dynamic> toJson() => {
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
      };

  factory ProviderProfile.fromJson(Map<String, dynamic> json) {
    return ProviderProfile(
      baseUrl: (json['baseUrl'] ?? '').toString(),
      apiKey: (json['apiKey'] ?? '').toString(),
      model: (json['model'] ?? '').toString(),
    );
  }
}

class APISettings {
  const APISettings({
    this.provider = 'openai',
    this.baseUrl = 'https://api.openai.com/v1',
    this.apiKey = '',
    this.model = 'gpt-4o-mini',
    this.temperature = .85,
    this.maxTokens = 512,
    this.streaming = true,
    this.profiles = const {},
  });

  final String provider;
  final String baseUrl;
  final String apiKey;
  final String model;
  final double temperature;
  final int maxTokens;
  final bool streaming;

  /// 每个服务商独立的连接档案（provider id → 地址/密钥/模型）。
  final Map<String, ProviderProfile> profiles;

  bool get configured {
    if (baseUrl.trim().isEmpty || model.trim().isEmpty) return false;
    if (provider == 'custom') return true;
    return apiKey.trim().isNotEmpty;
  }

  APISettings copyWith({
    String? provider,
    String? baseUrl,
    String? apiKey,
    String? model,
    double? temperature,
    int? maxTokens,
    bool? streaming,
    Map<String, ProviderProfile>? profiles,
  }) {
    return APISettings(
      provider: provider ?? this.provider,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model ?? this.model,
      temperature: temperature ?? this.temperature,
      maxTokens: maxTokens ?? this.maxTokens,
      streaming: streaming ?? this.streaming,
      profiles: profiles ?? this.profiles,
    );
  }

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'model': model,
        'temperature': temperature,
        'maxTokens': maxTokens,
        'streaming': streaming,
        'profiles': profiles.map((k, v) => MapEntry(k, v.toJson())),
      };

  factory APISettings.fromJson(Map<String, dynamic> json) {
    final provider = (json['provider'] ?? 'openai').toString();
    final baseUrl = (json['baseUrl'] ?? 'https://api.openai.com/v1').toString();
    final apiKey = (json['apiKey'] ?? '').toString();
    final model = (json['model'] ?? 'gpt-4o-mini').toString();
    var profiles = <String, ProviderProfile>{};
    final rawProfiles = json['profiles'];
    if (rawProfiles is Map) {
      rawProfiles.forEach((k, v) {
        if (v is Map) {
          profiles[k.toString()] =
              ProviderProfile.fromJson(Map<String, dynamic>.from(v));
        }
      });
    }
    // 旧版本只有单一 apiKey：把它迁移成当前服务商的独立档案，避免升级后丢密钥。
    if (!profiles.containsKey(provider) &&
        (apiKey.trim().isNotEmpty || baseUrl.trim().isNotEmpty)) {
      profiles[provider] = ProviderProfile(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
      );
    }
    return APISettings(
      provider: provider,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      temperature: (json['temperature'] as num?)?.toDouble() ?? .85,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 512,
      streaming: json['streaming'] != false,
      profiles: profiles,
    );
  }
}

/// 服务商标识 → 显示名。
const Map<String, String> kProviderLabels = {
  'anthropic': 'Claude',
  'openai': 'OpenAI',
  'gemini': 'Gemini',
  'deepseek': 'DeepSeek',
  'openrouter': 'OpenRouter',
  'suixiang': '随想',
  'custom': '自定义',
};

/// 服务商标识的稳定展示顺序。
const List<String> kProviderOrder = [
  'anthropic',
  'openai',
  'gemini',
  'deepseek',
  'openrouter',
  'suixiang',
  'custom',
];

/// 各服务商的默认地址与默认模型（未配置密钥时兜底用）。
const Map<String, (String, String)> kProviderDefaults = {
  'anthropic': ('https://api.anthropic.com', 'claude-sonnet-4-5'),
  'openai': ('https://api.openai.com/v1', 'gpt-4o-mini'),
  'gemini': (
    'https://generativelanguage.googleapis.com/v1beta',
    'gemini-2.5-flash'
  ),
  'deepseek': ('https://api.deepseek.com/v1', 'deepseek-chat'),
  'openrouter': ('https://openrouter.ai/api/v1', 'openrouter/auto'),
  'suixiang': ('https://www.sui-xiang.net', ''),
  'custom': ('', ''),
};

/// 默认的系统段落顺序，贴近 SillyTavern 的 prompt 顺序。
///
/// [PromptBuilder] 按这个顺序把非空段落拼进第一条 system 消息；其中
/// `jailbreak`（角色卡 post_history_instructions / PHI）保留在顺序表里，
/// 但发送时固定放在历史消息之后，见 `lib/core/prompt.dart`。
const List<String> kDefaultPromptOrder = [
  'main',
  'worldInfoBefore',
  'personaDescription',
  'charDescription',
  'charPersonality',
  'scenario',
  'charSystemPrompt',
  'worldInfoAfter',
  'dialogueExamples',
  'summary',
  'authorsNote',
  'jailbreak',
];

class AppSettings {
  const AppSettings({
    this.api = const APISettings(),
    this.userName = '',
    this.personaName = '',
    this.personaDescription = '',
    this.mainPrompt =
        '你正在扮演 {{char}}。请始终以 {{char}} 的身份、语气和视角回复，'
        '不要替 {{user}} 说话，不要跳出角色。用自然、具体、有画面感的叙述推进场景。',
    this.authorNote = '',
    this.maxContext = 8192,
    this.tokenPadding = 64,
    this.loreMaxTokens = 0,
    this.summaryPosition = 'in_prompt',
    this.summaryRole = 'system',
    this.summaryDepth = 4,
    this.recentSearches = const [],
    this.memoryEnabled = true,
    this.summaryInterval = 20,
    this.summaryPrompt =
        '请用简洁的中文总结以下角色对话的剧情、人物关系、当前场景与未解决的线索。只输出摘要，不要续写对话。',
    this.promptOrder = kDefaultPromptOrder,
    this.themeMode = 'dark',
    this.accent = 'amber',
    this.chatFontSize = 15,
    this.showAvatar = true,
    this.showTimestamp = true,
  });

  final APISettings api;
  final String userName;
  final String personaName;
  final String personaDescription;
  final String mainPrompt;
  final String authorNote;
  final int maxContext;
  final int tokenPadding;
  final int loreMaxTokens;
  final String summaryPosition;
  final String summaryRole;
  final int summaryDepth;
  final List<String> recentSearches;
  final bool memoryEnabled;
  final int summaryInterval;
  final String summaryPrompt;
  final List<String> promptOrder;

  /// 外观与显示：主题（dark / light / system）、强调色（amber / rose / sage /
  /// violet）、聊天字号、是否显示角色头像与消息时间。
  final String themeMode;
  final String accent;
  final double chatFontSize;
  final bool showAvatar;
  final bool showTimestamp;

  AppSettings copyWith({
    APISettings? api,
    String? userName,
    String? personaName,
    String? personaDescription,
    String? mainPrompt,
    String? authorNote,
    int? maxContext,
    int? tokenPadding,
    int? loreMaxTokens,
    String? summaryPosition,
    String? summaryRole,
    int? summaryDepth,
    List<String>? recentSearches,
    bool? memoryEnabled,
    int? summaryInterval,
    String? summaryPrompt,
    List<String>? promptOrder,
    String? themeMode,
    String? accent,
    double? chatFontSize,
    bool? showAvatar,
    bool? showTimestamp,
  }) {
    return AppSettings(
      api: api ?? this.api,
      userName: userName ?? this.userName,
      personaName: personaName ?? this.personaName,
      personaDescription: personaDescription ?? this.personaDescription,
      mainPrompt: mainPrompt ?? this.mainPrompt,
      authorNote: authorNote ?? this.authorNote,
      maxContext: maxContext ?? this.maxContext,
      tokenPadding: tokenPadding ?? this.tokenPadding,
      loreMaxTokens: loreMaxTokens ?? this.loreMaxTokens,
      summaryPosition: summaryPosition ?? this.summaryPosition,
      summaryRole: summaryRole ?? this.summaryRole,
      summaryDepth: summaryDepth ?? this.summaryDepth,
      recentSearches: recentSearches ?? List.of(this.recentSearches),
      memoryEnabled: memoryEnabled ?? this.memoryEnabled,
      summaryInterval: summaryInterval ?? this.summaryInterval,
      summaryPrompt: summaryPrompt ?? this.summaryPrompt,
      promptOrder: promptOrder ?? List.of(this.promptOrder),
      themeMode: themeMode ?? this.themeMode,
      accent: accent ?? this.accent,
      chatFontSize: chatFontSize ?? this.chatFontSize,
      showAvatar: showAvatar ?? this.showAvatar,
      showTimestamp: showTimestamp ?? this.showTimestamp,
    );
  }

  Map<String, dynamic> toJson() => {
        'api': api.toJson(),
        'userName': userName,
        'personaName': personaName,
        'personaDescription': personaDescription,
        'mainPrompt': mainPrompt,
        'authorNote': authorNote,
        'maxContext': maxContext,
        'tokenPadding': tokenPadding,
        'loreMaxTokens': loreMaxTokens,
        'summaryPosition': summaryPosition,
        'summaryRole': summaryRole,
        'summaryDepth': summaryDepth,
        'recentSearches': recentSearches,
        'memoryEnabled': memoryEnabled,
        'summaryInterval': summaryInterval,
        'summaryPrompt': summaryPrompt,
        'promptOrder': promptOrder,
        'themeMode': themeMode,
        'accent': accent,
        'chatFontSize': chatFontSize,
        'showAvatar': showAvatar,
        'showTimestamp': showTimestamp,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final storedOrder = (json['promptOrder'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];
    return AppSettings(
      api: APISettings.fromJson(
        json['api'] is Map
            ? Map<String, dynamic>.from(json['api'] as Map)
            : const {},
      ),
      userName: (json['userName'] ?? '').toString(),
      personaName: (json['personaName'] ?? '').toString(),
      personaDescription: (json['personaDescription'] ?? '').toString(),
      mainPrompt: (json['mainPrompt'] ??
              '你正在扮演 {{char}}。请始终以 {{char}} 的身份、语气和视角回复。')
          .toString(),
      authorNote: (json['authorNote'] ?? '').toString(),
      maxContext: (json['maxContext'] as num?)?.toInt() ?? 8192,
      tokenPadding: (json['tokenPadding'] as num?)?.toInt() ?? 64,
      loreMaxTokens: (json['loreMaxTokens'] as num?)?.toInt() ?? 0,
      summaryPosition: (json['summaryPosition'] ?? 'in_prompt').toString(),
      summaryRole: (json['summaryRole'] ?? 'system').toString(),
      summaryDepth: (json['summaryDepth'] as num?)?.toInt() ?? 4,
      recentSearches: (json['recentSearches'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      memoryEnabled: json['memoryEnabled'] != false,
      summaryInterval: (json['summaryInterval'] as num?)?.toInt() ?? 20,
      summaryPrompt: (json['summaryPrompt'] ??
              '请用简洁的中文总结以下角色对话的剧情、人物关系、当前场景与未解决的线索。只输出摘要，不要续写对话。')
          .toString(),
      promptOrder: storedOrder.contains('charDescription')
          ? storedOrder
          : kDefaultPromptOrder,
      themeMode: _normTheme((json['themeMode'] ?? 'dark').toString()),
      accent: _normAccent((json['accent'] ?? 'amber').toString()),
      chatFontSize:
          ((json['chatFontSize'] as num?)?.toDouble() ?? 15).clamp(12, 20),
      showAvatar: json['showAvatar'] != false,
      showTimestamp: json['showTimestamp'] != false,
    );
  }

  static String _normTheme(String v) =>
      (v == 'light' || v == 'system') ? v : 'dark';

  static String _normAccent(String v) =>
      (v == 'rose' || v == 'sage' || v == 'violet') ? v : 'amber';

  String toJsonString() => jsonEncode(toJson());
}

class LoreEntry {
  LoreEntry({
    required this.id,
    this.name = '',
    this.keys = const [],
    this.secondaryKeys = const [],
    this.content = '',
    this.enabled = true,
    this.constant = false,
    this.selective = false,
    this.order = 100,
    this.position = 'before',
    this.depth = 4,
    this.role = 'system',
    this.comment = '',
    this.probability = 100,
    this.group = '',
    this.groupWeight = 100,
    this.sticky = 0,
    this.cooldown = 0,
    this.delay = 0,
    this.caseSensitive = false,
    this.matchWholeWords = false,
    this.selectiveLogic = 'AND_ANY',
    this.excludeRecursion = false,
    this.preventRecursion = false,
  });

  final String id;
  String name;
  List<String> keys;
  List<String> secondaryKeys;
  String content;
  bool enabled;
  bool constant;
  bool selective;
  int order;
  String position;
  int depth;
  String role;
  String comment;
  int probability;
  String group;
  int groupWeight;
  int sticky;
  int cooldown;
  int delay;
  bool caseSensitive;
  bool matchWholeWords;
  String selectiveLogic;
  bool excludeRecursion;
  bool preventRecursion;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'keys': keys,
        'secondaryKeys': secondaryKeys,
        'content': content,
        'enabled': enabled,
        'constant': constant,
        'selective': selective,
        'order': order,
        'position': position,
        'depth': depth,
        'role': role,
        'comment': comment,
        'probability': probability,
        'group': group,
        'groupWeight': groupWeight,
        'sticky': sticky,
        'cooldown': cooldown,
        'delay': delay,
        'caseSensitive': caseSensitive,
        'matchWholeWords': matchWholeWords,
        'selectiveLogic': selectiveLogic,
        'excludeRecursion': excludeRecursion,
        'preventRecursion': preventRecursion,
      };

  factory LoreEntry.fromJson(Map<String, dynamic> json) {
    return LoreEntry(
      id: (json['id'] ?? 'l${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '').toString(),
      keys: (json['keys'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      secondaryKeys: (json['secondaryKeys'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      content: (json['content'] ?? '').toString(),
      enabled: json['enabled'] != false,
      constant: json['constant'] == true,
      selective: json['selective'] == true,
      order: (json['order'] as num?)?.toInt() ?? 100,
      position: (json['position'] ?? 'before').toString(),
      depth: (json['depth'] as num?)?.toInt() ?? 4,
      role: (json['role'] ?? 'system').toString(),
      comment: (json['comment'] ?? '').toString(),
      probability: (json['probability'] as num?)?.toInt() ?? 100,
      group: (json['group'] ?? '').toString(),
      groupWeight: (json['groupWeight'] as num?)?.toInt() ?? 100,
      sticky: (json['sticky'] as num?)?.toInt() ?? 0,
      cooldown: (json['cooldown'] as num?)?.toInt() ?? 0,
      delay: (json['delay'] as num?)?.toInt() ?? 0,
      caseSensitive: json['caseSensitive'] == true,
      matchWholeWords: json['matchWholeWords'] == true,
      selectiveLogic: (json['selectiveLogic'] ?? 'AND_ANY').toString(),
      excludeRecursion: json['excludeRecursion'] == true,
      preventRecursion: json['preventRecursion'] == true,
    );
  }
}

class Lorebook {
  Lorebook({
    required this.id,
    required this.name,
    List<LoreEntry>? entries,
    this.enabled = true,
    this.isGlobal = false,
    this.linked,
    int? updatedAt,
  })  : entries = entries ?? [],
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  String name;
  final List<LoreEntry> entries;
  bool enabled;
  bool isGlobal;
  String? linked;
  int updatedAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'enabled': enabled,
        'isGlobal': isGlobal,
        'linked': linked,
        'updatedAt': updatedAt,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory Lorebook.fromJson(Map<String, dynamic> json) {
    return Lorebook(
      id: (json['id'] ?? 'b${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '未命名世界书').toString(),
      enabled: json['enabled'] != false,
      isGlobal: json['isGlobal'] == true,
      linked: json['linked']?.toString(),
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
      entries: (json['entries'] as List?)
              ?.whereType<Map>()
              .map((e) => LoreEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          [],
    );
  }
}

class QuickReply {
  QuickReply({
    required this.id,
    required this.label,
    this.message = '',
    this.enabled = true,
  });

  final String id;
  String label;
  String message;
  bool enabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'message': message,
        'enabled': enabled,
      };

  factory QuickReply.fromJson(Map<String, dynamic> json) {
    return QuickReply(
      id: (json['id'] ?? 'q${DateTime.now().microsecondsSinceEpoch}').toString(),
      label: (json['label'] ?? '').toString(),
      message: (json['message'] ?? '').toString(),
      enabled: json['enabled'] != false,
    );
  }
}

class QuickReplySet {
  QuickReplySet({
    required this.id,
    required this.name,
    List<QuickReply>? replies,
    this.enabled = true,
  }) : replies = replies ?? [];

  final String id;
  String name;
  final List<QuickReply> replies;
  bool enabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'enabled': enabled,
        'replies': replies.map((e) => e.toJson()).toList(),
      };

  factory QuickReplySet.fromJson(Map<String, dynamic> json) {
    return QuickReplySet(
      id: (json['id'] ?? 'qs${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '快捷回复').toString(),
      enabled: json['enabled'] != false,
      replies: (json['replies'] as List?)
              ?.whereType<Map>()
              .map((e) => QuickReply.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          [],
    );
  }
}

class PromptEntry {
  PromptEntry({
    required this.id,
    required this.name,
    this.content = '',
    this.role = 'system',
    this.enabled = true,
    this.order = 100,
  });

  final String id;
  String name;
  String content;
  String role;
  bool enabled;
  int order;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'content': content,
        'role': role,
        'enabled': enabled,
        'order': order,
      };

  factory PromptEntry.fromJson(Map<String, dynamic> json) {
    return PromptEntry(
      id: (json['id'] ?? 'p${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      role: (json['role'] ?? 'system').toString(),
      enabled: json['enabled'] != false,
      order: (json['order'] as num?)?.toInt() ?? 100,
    );
  }
}

class PromptPreset {
  PromptPreset({
    required this.id,
    required this.name,
    this.mainPrompt = '',
    List<PromptEntry>? entries,
    this.temperature = .85,
    this.maxTokens = 0,
    this.inheritTemperature = false,
  }) : entries = entries ?? [];

  final String id;
  String name;
  String mainPrompt;
  final List<PromptEntry> entries;
  double temperature;
  int maxTokens;

  /// 温度是否跟随全局设置。
  ///
  /// 老数据/导入的预设没有这个字段 → false（保持原来的「预设覆盖温度」行为）；
  /// 新建预设默认 true，避免「设了预设之后全局温度就失效」的困惑。
  bool inheritTemperature;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mainPrompt': mainPrompt,
        'temperature': temperature,
        'maxTokens': maxTokens,
        'inheritTemperature': inheritTemperature,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory PromptPreset.fromJson(Map<String, dynamic> json) {
    return PromptPreset(
      id: (json['id'] ?? 'pp${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '默认预设').toString(),
      mainPrompt: (json['mainPrompt'] ?? '').toString(),
      temperature: (json['temperature'] as num?)?.toDouble() ?? .85,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 0,
      // 缺失时保持「预设覆盖温度」，避免升级后已有预设行为变化。
      inheritTemperature: json['inheritTemperature'] == true,
      entries: (json['entries'] as List?)
              ?.whereType<Map>()
              .map((e) => PromptEntry.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          [],
    );
  }
}

class RegexScript {
  RegexScript({
    required this.id,
    required this.name,
    required this.find,
    required this.replace,
    this.enabled = true,
    this.placement = 'display',
    this.scope = '全局',
    this.caseSensitive = false,
  });

  final String id;
  String name;
  String find;
  String replace;
  bool enabled;
  String placement;
  String scope;
  bool caseSensitive;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'find': find,
        'replace': replace,
        'enabled': enabled,
        'placement': placement,
        'scope': scope,
        'caseSensitive': caseSensitive,
      };

  factory RegexScript.fromJson(Map<String, dynamic> json) {
    return RegexScript(
      id: (json['id'] ?? 'r${DateTime.now().microsecondsSinceEpoch}').toString(),
      name: (json['name'] ?? '').toString(),
      find: (json['find'] ?? '').toString(),
      replace: (json['replace'] ?? '').toString(),
      enabled: json['enabled'] != false,
      placement: (json['placement'] ?? 'display').toString(),
      scope: (json['scope'] ?? '全局').toString(),
      caseSensitive: json['caseSensitive'] == true,
    );
  }
}
