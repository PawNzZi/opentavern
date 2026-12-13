import 'dart:async';

import 'package:flutter/material.dart';

import '../core/llm.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../design/glass.dart';
import '../design/scaffold.dart';
import '../design/settings_kit.dart';
import '../design/theme.dart';
import '../design/toast.dart';

class ConnectionPage extends StatefulWidget {
  const ConnectionPage({super.key});

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

class _ConnectionPageState extends State<ConnectionPage> {
  static const _presets = <String, (String, String)>{
    'Claude': ('https://api.anthropic.com', 'claude-sonnet-4-5'),
    'OpenAI': ('https://api.openai.com/v1', 'gpt-4o-mini'),
    'Gemini': (
      'https://generativelanguage.googleapis.com/v1beta',
      'gemini-2.5-flash',
    ),
    'DeepSeek': ('https://api.deepseek.com/v1', 'deepseek-chat'),
    'OpenRouter': ('https://openrouter.ai/api/v1', 'openrouter/auto'),
    '随想': ('https://www.sui-xiang.net', ''),
    '自定义': ('', ''),
  };

  late final TextEditingController _base;
  late final TextEditingController _key;
  late final TextEditingController _model;
  late String _provider;
  late Map<String, ProviderProfile> _profiles;
  Timer? _fetchDebounce;
  List<String> _models = const [];
  bool _loadingModels = false;
  String? _modelError;

  /// 切换服务商时程序化填充输入框，期间不触发自动获取。
  bool _switching = false;

  @override
  void initState() {
    super.initState();
    final api = AppStore.instance.settings.api;
    _profiles = Map<String, ProviderProfile>.from(api.profiles);
    _provider = _labelFor(api.provider);
    // 当前服务商优先用自己的独立档案；没有档案时回退到活动配置。
    final profile = _profiles[_providerKey(_provider)];
    _base = TextEditingController(
      text: profile != null && profile.baseUrl.isNotEmpty
          ? profile.baseUrl
          : api.baseUrl,
    );
    _key = TextEditingController(
      text: profile != null ? profile.apiKey : api.apiKey,
    );
    _model = TextEditingController(
      text: profile != null && profile.model.isNotEmpty
          ? profile.model
          : api.model,
    );
    _base.addListener(_onEndpointChanged);
    _key.addListener(_onEndpointChanged);
    // 不在进入页面时自动获取模型：只在填写密钥后（防抖）与手动点箭头时获取。
  }

  @override
  void dispose() {
    _fetchDebounce?.cancel();
    _base.removeListener(_onEndpointChanged);
    _key.removeListener(_onEndpointChanged);
    _base.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  void _onEndpointChanged() {
    if (_switching) return;
    _fetchDebounce?.cancel();
    _fetchDebounce = Timer(const Duration(milliseconds: 700), () {
      if (mounted) _fetchModels();
    });
  }

  String _labelFor(String provider) {
    switch (provider) {
      case 'anthropic':
        return 'Claude';
      case 'gemini':
        return 'Gemini';
      case 'deepseek':
        return 'DeepSeek';
      case 'openrouter':
        return 'OpenRouter';
      case 'suixiang':
        return '随想';
      case 'openai':
        return 'OpenAI';
      default:
        return '自定义';
    }
  }

  String _providerKey(String label) {
    switch (label) {
      case 'Claude':
        return 'anthropic';
      case 'Gemini':
        return 'gemini';
      case 'DeepSeek':
        return 'deepseek';
      case 'OpenRouter':
        return 'openrouter';
      case '随想':
        return 'suixiang';
      case 'OpenAI':
        return 'openai';
      default:
        return 'custom';
    }
  }

  bool get _needsKey => _providerKey(_provider) != 'custom';

  /// 把当前输入框的内容存回当前服务商的独立档案（切换 / 保存前调用）。
  void _stashCurrent() {
    _profiles[_providerKey(_provider)] = ProviderProfile(
      baseUrl: _base.text.trim(),
      apiKey: _key.text.trim(),
      model: _model.text.trim(),
    );
  }

  Future<void> _fetchModels() async {
    if (_loadingModels) return;
    if (_needsKey && _key.text.trim().isEmpty) {
      if (!mounted) return;
      setState(() {
        _models = const [];
        _modelError = '填写密钥后自动获取可用模型';
      });
      return;
    }
    final api = AppStore.instance.settings.api.copyWith(
      provider: _providerKey(_provider),
      baseUrl: _base.text.trim(),
      apiKey: _key.text.trim(),
      model: _model.text.trim(),
    );
    setState(() {
      _loadingModels = true;
      _modelError = null;
    });
    try {
      final models = await LLMClient().fetchModels(api);
      if (!mounted) return;
      final unique = models.toSet().toList()..sort();
      String? autoSelected;
      if (unique.isNotEmpty &&
          (_model.text.trim().isEmpty || !unique.contains(_model.text.trim()))) {
        final preferred = _presets[_provider]?.$2;
        autoSelected = unique.contains(preferred) ? preferred : unique.first;
      }
      setState(() {
        _models = unique;
        _loadingModels = false;
        _modelError = unique.isEmpty ? '服务商没有返回可用模型' : null;
        if (autoSelected != null) _model.text = autoSelected;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingModels = false;
        _models = const [];
        _modelError = error is LLMException ? error.message : '$error';
      });
    }
  }

  /// 点击模型下拉箭头：先手动获取一次模型列表，再打开选择面板。
  Future<void> _openModelPicker() async {
    await _fetchModels();
    if (!mounted) return;
    final selected = await showTavernSheet<String>(
      context,
      title: '选择模型',
      subtitle: _models.isEmpty
          ? (_modelError ?? '没有可用模型')
          : '${_models.length} 个可用模型',
      heightFactor: .68,
      child: _ModelSheet(
        models: _models,
        current: _model.text,
        error: _modelError,
      ),
    );
    if (selected != null && mounted) {
      setState(() => _model.text = selected);
    }
  }

  void _selectProvider(String label) {
    if (label == _provider) return;
    // 先保存当前服务商的输入，再载入目标服务商自己的档案 —— 密钥绝不串用。
    _stashCurrent();
    final incoming = _profiles[_providerKey(label)];
    final preset = _presets[label];
    _switching = true;
    setState(() {
      _provider = label;
      if (incoming != null && !incoming.isEmpty) {
        _base.text = incoming.baseUrl;
        _key.text = incoming.apiKey;
        _model.text = incoming.model;
      } else {
        _base.text = preset?.$1 ?? '';
        _model.text = preset?.$2 ?? '';
        _key.text = '';
      }
      _models = const [];
      _modelError = null;
    });
    _switching = false;
    // 切换服务商不自动获取模型；由用户填密钥或点箭头触发。
    _fetchDebounce?.cancel();
  }

  Future<void> _save() async {
    if (_model.text.trim().isEmpty) {
      showTavernToast(context, '请先选择模型');
      return;
    }
    _stashCurrent();
    final settings = AppStore.instance.settings;
    final previousProvider = settings.api.provider;
    final nextProvider = _providerKey(_provider);
    AppStore.instance.settings = settings.copyWith(
      api: settings.api.copyWith(
        provider: nextProvider,
        baseUrl: _base.text.trim(),
        apiKey: _key.text.trim(),
        model: _model.text.trim(),
        profiles: Map<String, ProviderProfile>.from(_profiles),
      ),
    );
    await AppStore.instance.saveSettings();
    // 换了服务商：清掉各角色「来源未知」的角色级模型（旧数据没记录属于哪个
    // 服务商），否则聊天会继续用上一个供应商的模型名，对新服务商是无效的。
    if (previousProvider != nextProvider) {
      final stale = [
        for (final character in List.of(AppStore.instance.characters))
          if (character.modelOverride.trim().isNotEmpty &&
              character.modelProviderOverride.trim().isEmpty)
            character,
      ];
      for (final character in stale) {
        await AppStore.instance.addCharacter(
          character.copyWith(modelOverride: '', modelProviderOverride: ''),
        );
      }
    }
    if (!mounted) return;
    showTavernToast(context, '连接配置已保存');
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return DetailPage(
      eyebrow: 'CONNECTION',
      title: 'API 连接',
      subtitle: '密钥只保存在本机，不会上传。',
      resizeToAvoidBottomInset: true,
      footer: GlassPrimaryButton(
        label: '保存连接',
        icon: Icons.check_rounded,
        onTap: _save,
      ),
      children: [
        const SizedBox(height: 4),
        SettingsGroup(
          title: '服务商',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                alignment: WrapAlignment.start,
                crossAxisAlignment: WrapCrossAlignment.start,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final label in _presets.keys)
                    GlassPill(
                      label: label,
                      selected: _provider == label,
                      onTap: () => _selectProvider(label),
                    ),
                ],
              ),
              ),
            ),
          ],
        ),
        SettingsGroup(
          title: '凭据',
          children: [
            _ConnectionField(
              label: 'API 地址',
              controller: _base,
              hint: 'https://api.openai.com/v1',
              icon: Icons.link_rounded,
            ),
            const Hairline(indent: 56),
            _ConnectionField(
              label: '密钥',
              controller: _key,
              hint: 'sk-...',
              icon: Icons.key_rounded,
              obscure: true,
            ),
            const Hairline(indent: 56),
            _ModelPicker(
              models: _models,
              value: _model.text,
              loading: _loadingModels,
              error: _modelError,
              onTap: _openModelPicker,
            ),
          ],
        ),
        SettingsGroup(
          title: '说明',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Text(
                '支持 OpenAI 兼容、Claude、Gemini、DeepSeek、OpenRouter 与随想中转。'
                '每个服务商的地址、密钥与模型独立保存，切换服务商不会串用密钥。'
                '填完密钥会自动获取一次模型列表，也可点击模型的下拉箭头手动获取；'
                '修改后点击底部「保存连接」生效。',
                style: appText(
                  11.5,
                  FontWeight.w400,
                  AppPalette.of(context).textTertiary,
                  height: 1.6,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ModelPicker extends StatelessWidget {
  const _ModelPicker({
    required this.models,
    required this.value,
    required this.loading,
    required this.error,
    required this.onTap,
  });

  final List<String> models;
  final String value;
  final bool loading;
  final String? error;
  final Future<void> Function() onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 17,
              color: p.textTertiary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // 点击下拉箭头（整行）：手动获取一次模型并打开选择面板。
              onTap: () => onTap(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '模型',
                    style: appText(11, FontWeight.w400, p.textTertiary),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          value.trim().isEmpty ? '选择模型' : value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: appText(
                            13.5,
                            FontWeight.w500,
                            value.trim().isEmpty
                                ? p.textTertiary
                                : p.textPrimary,
                          ),
                        ),
                      ),
                      // 加载指示与下拉箭头在同一水平线上，取代原来错位的刷新按钮。
                      if (loading)
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: p.textSecondary,
                          ),
                        )
                      else
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 19,
                          color: p.textSecondary,
                        ),
                    ],
                  ),
                  if (loading)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '正在获取可用模型…',
                        style: appText(10.5, FontWeight.w400, p.textTertiary),
                      ),
                    )
                  else if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: appText(10.5, FontWeight.w400, p.textTertiary),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModelSheet extends StatefulWidget {
  const _ModelSheet({
    required this.models,
    required this.current,
    required this.error,
  });

  final List<String> models;
  final String current;
  final String? error;

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// 本地模糊搜索：按空白拆词，每个词都要（不区分大小写）命中模型名。
  List<String> get _filtered {
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) return widget.models;
    final tokens = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
    return widget.models.where((m) {
      final lower = m.toLowerCase();
      return tokens.every((t) => lower.contains(t));
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    if (widget.models.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(6, 16, 6, 20),
        child: Column(
          children: [
            Icon(Icons.cloud_off_rounded, size: 24, color: p.textTertiary),
            const SizedBox(height: 8),
            Text(
              widget.error ?? '没有获取到可用模型',
              textAlign: TextAlign.center,
              style: appText(12.5, FontWeight.w400, p.textSecondary),
            ),
            const SizedBox(height: 4),
            Text(
              '关闭后点模型下拉箭头重试',
              style: appText(10.5, FontWeight.w400, p.textTertiary),
            ),
          ],
        ),
      );
    }
    final filtered = _filtered;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .46,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: p.textPrimary.withValues(alpha: .06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 16, color: p.textTertiary),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _query,
                    onChanged: (_) => setState(() {}),
                    style: appText(13, FontWeight.w400, p.textPrimary),
                    cursorColor: p.amber,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索模型…',
                      hintStyle: appText(12.5, FontWeight.w400, p.textTertiary),
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
                if (_query.text.isNotEmpty)
                  GestureDetector(
                    onTap: () {
                      _query.clear();
                      setState(() {});
                    },
                    child: Icon(Icons.close_rounded, size: 16, color: p.textTertiary),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      '没有匹配的模型',
                      style: appText(12, FontWeight.w400, p.textTertiary),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.zero,
                    physics: const BouncingScrollPhysics(),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final model = filtered[i];
                      final selected = model == widget.current;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).pop(model),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: p.divider, width: .6),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  model,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: appText(
                                    13.5,
                                    selected ? FontWeight.w600 : FontWeight.w400,
                                    selected ? p.amber : p.textPrimary,
                                  ),
                                ),
                              ),
                              if (selected)
                                Icon(Icons.check_rounded, size: 18, color: p.amber),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionField extends StatefulWidget {
  const _ConnectionField({
    required this.label,
    required this.controller,
    required this.hint,
    required this.icon,
    this.obscure = false,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final bool obscure;

  @override
  State<_ConnectionField> createState() => _ConnectionFieldState();
}

class _ConnectionFieldState extends State<_ConnectionField> {
  late bool _hidden = widget.obscure;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final hasText = widget.controller.text.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
      child: Row(
        children: [
          Icon(widget.icon, size: 17, color: p.textTertiary),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: widget.controller,
              obscureText: widget.obscure && _hidden,
              autocorrect: false,
              enableSuggestions: false,
              style: appText(13.5, FontWeight.w500, p.textPrimary),
              cursorColor: p.amber,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                labelText: widget.label,
                labelStyle: appText(11, FontWeight.w400, p.textTertiary),
                hintText: widget.hint,
                hintStyle: appText(12, FontWeight.w400, p.textTertiary),
              ),
            ),
          ),
          if (widget.obscure) ...[
            if (hasText)
              GestureDetector(
                onTap: () {
                  widget.controller.clear();
                  setState(() {});
                },
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.cancel_rounded,
                    size: 16,
                    color: p.textTertiary,
                  ),
                ),
              ),
            GestureDetector(
              onTap: () => setState(() => _hidden = !_hidden),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  _hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 17,
                  color: p.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
