import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/lore_io.dart';
import '../core/models.dart';
import '../core/novel/generator.dart';
import '../core/novel/job_store.dart';
import '../core/novel/log_order.dart';
import '../core/novel/novel_controller.dart';
import '../core/novel/novel_types.dart';
import '../core/novel/publish.dart';
import '../core/novel/stats.dart';
import '../core/novel/text_stream.dart';
import '../core/store.dart';
import '../design/glass.dart';
import '../design/scaffold.dart';
import '../design/settings_kit.dart';
import '../design/theme.dart';
import '../design/toast.dart';
import 'model_picker.dart';
import 'provider_picker.dart';

/// 「小说/文档 → 角色卡 + 世界书」向导。
///
/// 三段式界面：配置 → 进度 → 结果预览。任务跑在 worker isolate，控制器是单例，
/// 所以离开本页去逛角色库时任务继续，回来还能看到进度。
class NovelImportPage extends StatefulWidget {
  const NovelImportPage({super.key});

  @override
  State<NovelImportPage> createState() => _NovelImportPageState();
}

class _NovelImportPageState extends State<NovelImportPage> {
  final _gen = NovelGenController.instance;
  final _extra = TextEditingController();

  String _filePath = '';
  String _fileName = '';
  int _fileSize = 0;
  List<String> _avatars = [];

  /// 选料预览：探测到的编码与估算字数（docx/pdf 转换前未知）。
  String _fileEncoding = '';
  int _estChars = 0;

  /// 手动指定编码（空 = 自动）。短 GBK 文件探测的确定性兜底。
  String _encodingOverride = '';

  /// token 预算上限，0 = 不限。达到后停止抽取、用已有块成稿。
  int _tokenBudget = 0;

  ScanMode _mode = ScanMode.smart;
  int _maxBlocks = 120;
  int _maxLore = 40;
  int _supportingLimit = 30;
  NovelDetail _detail = NovelDetail.detailed;
  int _concurrency = 2;
  String _provider = '';
  String _model = '';

  /// 角色定位（单卡）：可手动改选，留空 = 生成时自动判断。
  String _castChar = '';
  String _castUser = '';
  String _castUserDescription = '';
  CastResolution? _castPreview;
  List<String> _castCandidates = const [];
  bool _casting = false;

  /// 只有用户手动改选才作为强约束传给 worker；预检结果只是建议，
  /// 避免预检判断错误时把错误角色锁死。
  bool _castCharManual = false;
  bool _castUserManual = false;

  List<NovelJobSummary> _jobs = const [];
  bool _saving = false;
  final _logScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _gen.addListener(_onGen);
    _loadJobs();
  }

  @override
  void dispose() {
    _gen.removeListener(_onGen);
    _extra.dispose();
    _logScroll.dispose();
    super.dispose();
  }

  void _onGen() {
    if (!mounted) return;
    setState(() {});
    // 日志改成按章节排序后，最新进度在底部；自动跟到底部。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_logScroll.hasClients) return;
      _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
    });
  }

  Future<void> _loadJobs() async {
    final jobs = await _gen.jobs();
    if (!mounted) return;
    setState(() => _jobs = jobs);
  }

  // ------------------------------------------------------------ 选料

  Future<void> _pickFile() async {
    final file = await FilePickerPlatform.instance.pickFile();
    if (file == null) return;
    var path = file.path;
    // 少数平台只给字节不给路径：落一份临时文件，后续仍是流式读取。
    if (path == null || path.isEmpty) {
      final bytes = await file.readAsBytes();
      final dir = await Directory.systemTemp.createTemp('novel-');
      final tmp = File('${dir.path}/${file.name}');
      await tmp.writeAsBytes(bytes, flush: true);
      path = tmp.path;
    }
    final ext = file.name.split('.').last.toLowerCase();
    const supported = {'txt', 'md', 'markdown', 'text', 'docx', 'pdf'};
    if (!supported.contains(ext)) {
      if (!mounted) return;
      showTavernToast(context, '暂不支持 .$ext，请用 txt / md / docx / pdf');
      return;
    }
    final size = await File(path).length();
    // 选料预览：探测编码 + 估算字数（纯本地，不花 token）。
    String encoding = '';
    var estChars = 0;
    if (ext == 'txt' || ext == 'md' || ext == 'markdown' || ext == 'text') {
      try {
        final detected = await NovelTextStream.detectEncoding(path);
        encoding = detected.label;
        // 粗估：UTF-8 中文 ≈3 字节/字；GBK ≈2；UTF-16 恒 2。
        final perChar = detected.isWide
            ? 2
            : (detected == NovelEncoding.gb18030 ? 2 : 3);
        estChars = size ~/ perChar;
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _filePath = path!;
      _fileName = file.name;
      _fileSize = size;
      _fileEncoding = encoding;
      _estChars = estChars;
      // 换文件后旧的预判结果失效。
      _castPreview = null;
      _castCandidates = const [];
      _castChar = '';
      _castUser = '';
      _castUserDescription = '';
      _castCharManual = false;
      _castUserManual = false;
    });
  }

  Future<void> _pickAvatars() async {
    final files = await FilePickerPlatform.instance.pickFiles(
      dialogTitle: '选择角色立绘（可多选）',
    );
    if (files.isEmpty) return;
    final paths = <String>[];
    for (final f in files) {
      final p = f.path;
      if (p != null && p.isNotEmpty) paths.add(p);
    }
    if (!mounted) return;
    setState(() => _avatars = paths);
    showTavernToast(context, '已选 ${paths.length} 张立绘，按顺序分配给角色');
  }

  Future<void> _pickProvider() async {
    final api = AppStore.instance.settings.api;
    bool configured(String id) =>
        (api.profiles[id]?.apiKey.trim().isNotEmpty ?? false) ||
        (id == api.provider && api.apiKey.trim().isNotEmpty);
    final picked = await showProviderPicker(
      context,
      providers: kProviderOrder,
      configured: configured,
      current: _provider,
      globalProvider: api.provider,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _provider = picked;
      _model = '';
    });
  }

  Future<void> _pickModel() async {
    final api = AppStore.instance.apiForProvider(_provider, model: _model);
    final picked = await showModelPicker(
      context,
      api: api,
      current: api.model.trim(),
      subtitle: '${kProviderLabels[api.provider] ?? api.provider} · 选择模型',
    );
    if (picked == null || !mounted) return;
    setState(() => _model = picked);
  }

  // ------------------------------------------------------------ 角色定位

  String get _castCharLabel {
    if (_castChar.trim().isEmpty) return '自动判断';
    return _castCharManual ? _castChar : '建议：$_castChar';
  }

  String get _castUserLabel {
    if (_castUser.trim().isEmpty) return '自动判断';
    return _castUserManual ? _castUser : '建议：$_castUser';
  }

  /// 预检：只读文件开头 + 本地人名候选，调一次 AI 定位。
  ///
  /// 不预检也能直接开始——worker 会在抽取完成后自动定位；这里只是让用户在
  /// 花钱抽全书之前就能确认「谁是角色卡、谁是 {{user}}」。
  Future<void> _detectCast() async {
    if (_filePath.isEmpty) {
      showTavernToast(context, '请先选择小说或文档文件');
      return;
    }
    if (_casting) return;
    final api = AppStore.instance.apiForProvider(_provider, model: _model);
    if (!api.configured) {
      showTavernToast(context, '该服务商还没配置密钥，请先去「API 连接」填写');
      return;
    }
    setState(() => _casting = true);
    String textPath = _filePath;
    var tempPath = false;
    try {
      textPath = await NovelTextStream.prepareTextFile(_filePath);
      tempPath = textPath != _filePath;
      final prefix = await NovelTextStream.readPrefix(textPath);
      final counts = NovelSampler.nameCandidateCountsFromText(prefix);
      final generator = NovelGenerator(
        settings: AppStore.instance.settings.copyWith(api: api),
      );
      final cast = await generator.resolveCast(
        title: _fileName,
        openingExcerpt: prefix,
        candidates: [
          for (final entry in counts.entries)
            CastCandidate(name: entry.key, mentions: entry.value),
        ],
        charOverride: _castCharManual ? _castChar : '',
        userOverride: _castUserManual ? _castUser : '',
        userDescriptionOverride:
            _castUserManual ? _castUserDescription : '',
      );
      if (!mounted) return;
      setState(() {
        _castPreview = cast;
        _castCandidates = counts.keys.toList();
        _castChar = cast.character.name;
        _castUser = cast.user.name;
        _castUserDescription = cast.user.description;
      });
      showTavernToast(
        context,
        '角色卡：${cast.character.name} · {{user}}：${cast.user.name}',
      );
    } catch (e) {
      if (!mounted) return;
      showTavernToast(context, '角色识别失败：$e');
    } finally {
      if (tempPath) {
        try {
          await File(textPath).parent.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) setState(() => _casting = false);
    }
  }

  Future<void> _pickCastChar() async {
    if (_castCandidates.isEmpty) {
      showTavernToast(context, '先点「识别角色」得到候选，或直接开始自动判断');
      return;
    }
    final picked = await _pickCastName(
      title: '角色卡对象（{{char}}）',
      subtitle: '只生成这一张卡，其余角色写进世界书',
      current: _castChar,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _castChar = picked;
      _castCharManual = picked.trim().isNotEmpty;
    });
  }

  Future<void> _pickCastUser() async {
    if (_castCandidates.isEmpty) {
      showTavernToast(context, '先点「识别角色」得到候选，或直接开始自动判断');
      return;
    }
    final picked = await _pickCastName(
      title: '{{user}} 是谁',
      subtitle: '第一人称默认「我」，也可以选小说里的名字',
      current: _castUser,
      includeMe: true,
    );
    if (picked == null || !mounted) return;
    if (picked == '__custom__') {
      await _customCastUser();
      return;
    }
    setState(() {
      _castUser = picked;
      _castUserManual = picked.trim().isNotEmpty;
      _castUserDescription = _castPreview?.user.name == picked && picked.isNotEmpty
          ? _castPreview!.user.description
          : '';
    });
  }

  Future<void> _customCastUser() async {
    final controller = TextEditingController(text: _castUser);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义 {{user}}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '例如：我 / 小杰 / 儿子',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.isEmpty || !mounted) return;
    setState(() {
      _castUser = value;
      _castUserManual = true;
      _castUserDescription = _castPreview?.user.name == value
          ? _castPreview!.user.description
          : '';
    });
  }

  Future<String?> _pickCastName({
    required String title,
    required String subtitle,
    required String current,
    bool includeMe = false,
  }) {
    final options = <String>{
      if (includeMe) '我',
      ..._castCandidates,
    }.where((e) => e.isNotEmpty).toList();
    return showTavernSheet<String>(
      context,
      title: title,
      subtitle: subtitle,
      heightFactor: .78,
      child: StatefulBuilder(
        builder: (sheetContext, setSheet) {
          final p = AppPalette.of(sheetContext);
          return Glass(
            radius: 22,
            blur: 22,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                SettingRow(
                  icon: Icons.auto_awesome_rounded,
                  title: '自动判断',
                  subtitle: '生成时按书名、第一人称与戏份决定',
                  chevron: false,
                  iconColor: current.isEmpty ? p.amber : p.textTertiary,
                  trailing: current.isEmpty
                      ? Icon(Icons.check_rounded, size: 17, color: p.amber)
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(''),
                ),
                for (final name in options.where((e) => e.isNotEmpty)) ...[
                  const Hairline(indent: 56),
                  SettingRow(
                    icon: name == '我'
                        ? Icons.person_outline_rounded
                        : Icons.badge_outlined,
                    title: name,
                    chevron: false,
                    iconColor:
                        current == name ? p.amber : p.textTertiary,
                    trailing: current == name
                        ? Icon(Icons.check_rounded, size: 17, color: p.amber)
                        : null,
                    onTap: () => Navigator.of(sheetContext).pop(name),
                  ),
                ],
                if (includeMe) ...[
                  const Hairline(indent: 56),
                  SettingRow(
                    icon: Icons.edit_outlined,
                    title: '自定义输入…',
                    chevron: false,
                    onTap: () =>
                        Navigator.of(sheetContext).pop('__custom__'),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------ 启动

  NovelJobConfig get _config => NovelJobConfig(
        filePath: _filePath,
        fileName: _fileName,
        scanMode: _mode,
        maxBlocks: _maxBlocks,
        maxLoreEntries: _maxLore,
        concurrency: _concurrency,
        providerOverride: _provider,
        modelOverride: _model,
        avatarPaths: _avatars,
        extraInstruction: _extra.text.trim(),
        tokenBudget: _tokenBudget,
        encodingOverride: _encodingOverride,
        cardCharacter: _castCharManual ? _castChar : '',
        cardUser: _castUserManual ? _castUser : '',
        cardUserDescription: _castUserManual ? _castUserDescription : '',
        detail: _detail,
        supportingLimit: _supportingLimit,
      );

  Future<void> _start() async {
    if (_filePath.isEmpty) {
      showTavernToast(context, '请先选择小说或文档文件');
      return;
    }
    final api = AppStore.instance.apiForProvider(_provider, model: _model);
    if (!api.configured) {
      showTavernToast(context, '该服务商还没配置密钥，请先去「API 连接」填写');
      return;
    }
    if (_mode == ScanMode.full) {
      final ok = await _confirmFullScan();
      if (ok != true) return;
    } else if (_tokenBudget <= 0 && _estChars > 3000000) {
      // 超大文件不设预算也要提醒一下，避免误触发大账单。
      final ok = await _confirmNoBudget();
      if (ok != true) return;
    }
    await _gen.start(_config);
  }

  Future<bool?> _confirmNoBudget() => showTavernSheet<bool>(
        context,
        title: '建议设置 token 预算',
        subtitle: '这份文件非常大',
        heightFactor: .4,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            HintCard(
              text: '文件约 ${(_estChars / 10000).toStringAsFixed(0)} 万字，'
                  '即使智能采样也可能消耗大量 token。建议在「生成」里设置'
                  'token 预算上限，烧完自动用已有内容成稿。',
              icon: Icons.payments_outlined,
            ),
            const SizedBox(height: 12),
            GlassPrimaryButton(
              label: '仍要继续',
              icon: Icons.play_arrow_rounded,
              onTap: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
      );

  Future<bool?> _confirmFullScan() {
    final mb = _fileSize / 1024 / 1024;
    // 粗估：1MB 中文约 35 万字 ≈ 42 万 token，按 6000 字/块。
    final estBlocks = (mb * 350000 / 6000).round();
    final estHours = (estBlocks * 8 / _concurrency / 3600).toStringAsFixed(1);
    return showTavernSheet<bool>(
      context,
      title: '全书精读确认',
      subtitle: '这会非常慢且消耗大量 token',
      heightFactor: .46,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HintCard(
            text: '文件约 ${mb.toStringAsFixed(1)} MB，估计需要抽取 $estBlocks 块，'
                '按当前并发 $_concurrency 预计耗时 $estHours 小时以上，'
                'token 消耗巨大。建议改用「智能采样」。',
            icon: Icons.warning_amber_rounded,
            color: AppPalette.of(context).danger,
          ),
          const SizedBox(height: 14),
          GlassPrimaryButton(
            label: '我了解，仍要全书精读',
            icon: Icons.play_arrow_rounded,
            onTap: () => Navigator.of(context).pop(true),
          ),
          const SizedBox(height: 8),
          GlassPill(
            label: '改用智能采样',
            icon: Icons.auto_awesome_rounded,
            height: 38,
            onTap: () {
              setState(() => _mode = ScanMode.smart);
              Navigator.of(context).pop(false);
            },
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 保存/导出

  Future<void> _save() async {
    final result = _gen.result;
    if (result == null || _saving) return;
    final cards = result.cards.where((c) => c.selected).length;
    final lore = result.lore.where((l) => l.selected).length;
    if (cards == 0 && lore == 0) {
      showTavernToast(context, '请至少勾选一张角色卡或一条世界书');
      return;
    }
    setState(() => _saving = true);
    try {
      final outcome = await publishGenerated(result, bookName: result.bookName);
      if (!mounted) return;
      final replaced = outcome.replacedNames.isEmpty
          ? ''
          : '（已覆盖同名：${outcome.replacedNames.join('、')}）';
      showTavernToast(
        context,
        '已入库 ${outcome.characters.length} 张角色卡'
        '${outcome.book == null ? '' : ' + 世界书'}$replaced',
      );
      _gen.clear();
      await _loadJobs();
    } catch (e) {
      if (!mounted) return;
      showTavernToast(context, '入库失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _exportAll() async {
    final result = _gen.result;
    if (result == null) return;
    final selected = result.cards.where((c) => c.selected).toList();
    if (selected.isEmpty) {
      showTavernToast(context, '请先勾选要导出的角色卡');
      return;
    }
    final book = draftToLorebook(
      result,
      linkedCharacterName: selected.first.name,
    );
    var ok = 0;
    for (final draft in selected) {
      final character = await draftToCharacter(draft, bookName: book.name);
      final bytes = await buildCardPng(character, book: book);
      final uri = await FilePickerPlatform.instance.saveFile(
        fileName: '${character.name}.png',
        bytes: bytes,
        mimeType: 'image/png',
        dialogTitle: '导出角色卡（含世界书）',
      );
      if (uri != null) ok++;
    }
    if (!mounted) return;
    showTavernToast(
      context,
      ok == 0 ? '已取消导出' : '已导出 $ok 张 PNG（角色卡 + 世界书）',
    );
  }

  /// 多卡一次性打包成 zip（一张卡一张 PNG，都内嵌同一本世界书）。
  Future<void> _exportZip() async {
    final result = _gen.result;
    if (result == null) return;
    final selected = result.cards.where((c) => c.selected).toList();
    if (selected.isEmpty) {
      showTavernToast(context, '请先勾选要导出的角色卡');
      return;
    }
    final book = draftToLorebook(
      result,
      linkedCharacterName: selected.first.name,
    );
    final archive = Archive();
    for (final draft in selected) {
      final character = await draftToCharacter(draft, bookName: book.name);
      final bytes = await buildCardPng(character, book: book);
      final safe = character.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      archive.addFile(ArchiveFile('角色卡-$safe.png', bytes.length, bytes));
    }
    // 顺手把世界书 JSON 一起放进去，方便单独导入到别的工具。
    final json = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(lorebookToWorldJson(book)),
    );
    final safeBook = book.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    archive.addFile(ArchiveFile('世界书-$safeBook.json', json.length, json));

    final zipped = ZipEncoder().encode(archive);
    if (zipped == null) {
      if (!mounted) return;
      showTavernToast(context, '打包失败');
      return;
    }
    final uri = await FilePickerPlatform.instance.saveFile(
      fileName: '${_gen.runningConfig?.fileName.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '') ?? 'novel'}-cards.zip',
      bytes: Uint8List.fromList(zipped),
      mimeType: 'application/zip',
      dialogTitle: '打包导出（角色卡 + 世界书）',
    );
    if (!mounted) return;
    showTavernToast(
      context,
      uri == null ? '已取消导出' : '已打包 ${selected.length} 张角色卡 + 世界书',
    );
  }

  /// 单独导出世界书 JSON（SillyTavern `worlds/*.json` 兼容）。
  Future<void> _exportLoreJson() async {
    final result = _gen.result;
    if (result == null) return;
    final book = draftToLorebook(
      result,
      linkedCharacterName: _firstSelectedCardName(result),
    );
    if (book.entries.isEmpty) {
      showTavernToast(context, '没有勾选任何世界书条目');
      return;
    }
    final bytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(lorebookToWorldJson(book)),
    );
    final safe = book.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final uri = await FilePickerPlatform.instance.saveFile(
      fileName: '$safe.json',
      bytes: Uint8List.fromList(bytes),
      mimeType: 'application/json',
      dialogTitle: '导出世界书 JSON',
    );
    if (!mounted) return;
    showTavernToast(
      context,
      uri == null ? '已取消导出' : '已导出世界书（${book.entries.length} 条）',
    );
  }

  // ------------------------------------------------------------ 构建

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final busy = _gen.busy;
    final result = _gen.result;

    return DetailPage(
      eyebrow: '角色库',
      title: '小说生成',
      subtitle: busy
          ? '后台生成中 · ${_gen.progress.percent.toStringAsFixed(1)}%'
          : result != null
              ? '预览并入库'
              : '导入小说/文档，生成角色卡与世界书',
      footer: busy
          ? null
          : result != null
              ? Column(
                  children: [
                    GlassPrimaryButton(
                      label: _saving ? '入库中…' : '保存入库',
                      icon: Icons.check_rounded,
                      onTap: _saving ? null : _save,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: GlassPill(
                            label: '导出 PNG',
                            icon: Icons.image_outlined,
                            height: 40,
                            onTap: _exportAll,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: GlassPill(
                            label: '打包 zip',
                            icon: Icons.folder_zip_outlined,
                            height: 40,
                            onTap: _exportZip,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GlassPill(
                      label: '导出世界书 JSON',
                      icon: Icons.data_object_rounded,
                      height: 40,
                      onTap: _exportLoreJson,
                    ),
                  ],
                )
              : GlassPrimaryButton(
                  label: '开始生成',
                  icon: Icons.auto_awesome_rounded,
                  onTap: _start,
                ),
      children: busy
          ? _progressSection(p)
          : result != null
              ? _resultSection(p, result)
              : _configSection(p),
    );
  }

  // ------------------------------------------------------ 配置阶段

  List<Widget> _configSection(AppPalette p) {
    return [
      SettingsGroup(
        title: '素材',
        children: [
          SettingRow(
            icon: Icons.description_outlined,
            title: '小说 / 文档',
            subtitle: _materialPreview(),
            value: _fileName.isEmpty ? '未选择' : _fileName,
            iconColor: p.amber,
            onTap: _pickFile,
          ),
          const Hairline(indent: 56),
          SettingRow(
            icon: Icons.image_outlined,
            title: '角色立绘',
            subtitle: '单卡模式只用第一张立绘，可留空',
            value: _avatars.isEmpty ? '未选择' : '${_avatars.length} 张',
            iconColor: p.violet,
            onTap: _pickAvatars,
          ),
          if (_fileEncoding.isNotEmpty) ...[
            const Hairline(indent: 56),
            SettingRow(
              icon: Icons.translate_rounded,
              title: '编码',
              subtitle: _fileEncoding,
              value: _encodingOverride.isEmpty
                  ? '自动'
                  : _encodingOverrideLabel(_encodingOverride),
              iconColor: p.sage,
              onTap: _pickEncoding,
            ),
          ],
        ],
      ),
      const SizedBox(height: 12),
      const HintCard(
        text: '几百 MB 的文件不会整本读进内存，也不会整本发给模型：'
            '先本地流式切章与词频统计（不花 token），再挑信息密度最高的片段送 AI。'
            '生成期间请保持应用前台，中断后可续跑。',
      ),
      const SizedBox(height: 14),
      SettingsGroup(
        title: '角色定位（单卡）',
        footnote: '只生成 1 张角色卡，其余人物自动写进世界书。'
            '可以先「识别」再确认，也可以跳过、生成时自动判断。',
        children: [
          SettingRow(
            icon: Icons.auto_awesome_rounded,
            title: 'AI 预判角色卡与 {{user}}',
            subtitle: _castPreview == null
                ? '读取文件开头，调 1 次 AI 预判（不抽全书）'
                : '已预判：${_castPreview!.source == 'ai' ? 'AI' : '本地规则'} · '
                    '置信度 ${(_castPreview!.confidence * 100).round()}%',
            value: _casting ? '识别中…' : '识别',
            iconColor: _casting ? p.textTertiary : p.amber,
            onTap: _casting ? null : _detectCast,
          ),
          const Hairline(indent: 56),
          SettingRow(
            icon: Icons.badge_outlined,
            title: '角色卡对象（{{char}}）',
            subtitle: '只生成这一张卡，其余角色入世界书',
            value: _castCharLabel,
            iconColor: p.violet,
            onTap: _pickCastChar,
          ),
          const Hairline(indent: 56),
          SettingRow(
            icon: Icons.person_outline_rounded,
            title: '{{user}} 身份',
            subtitle: '默认「我」，可改成小说里的名字',
            value: _castUserLabel,
            iconColor: p.sage,
            onTap: _pickCastUser,
          ),
        ],
      ),
      if (_castPreview != null) ...[
        const SizedBox(height: 8),
        HintCard(
          text: '预判结果：{{char}} = ${_castPreview!.character.name}，'
              '{{user}} = ${_castPreview!.user.name}。'
              '${_castPreview!.reason.trim().isEmpty ? '' : _castPreview!.reason}',
          icon: Icons.auto_awesome_rounded,
          color: p.sage,
        ),
      ],
      const SizedBox(height: 14),
      SettingsGroup(
        title: '生成',
        footnote: '标准/详尽的世界书条目都在 1000 字以上；详尽可到 1500 字，'
            'token 消耗更高。人物条目超出上限时按重要度截断。',
        children: [
          SegmentLine(
            title: '扫描模式',
            options: const ['智能采样', '全书精读', '仅开头'],
            index: _mode.index,
            onChanged: (i) => setState(() => _mode = ScanMode.values[i]),
          ),
          if (_mode == ScanMode.smart) ...[
            const Hairline(indent: 14),
            StepperRow(
              title: '抽取块数上限',
              subtitle: '越多越完整，也越慢越贵',
              value: '$_maxBlocks',
              onMinus: () => setState(
                  () => _maxBlocks = (_maxBlocks - 20).clamp(20, 600)),
              onPlus: () => setState(
                  () => _maxBlocks = (_maxBlocks + 20).clamp(20, 600)),
            ),
          ],
          const Hairline(indent: 14),
          SegmentLine(
            title: '世界书详细度',
            options: const ['标准', '详尽'],
            index: _detail.index,
            onChanged: (i) => setState(
              () => _detail = NovelDetail.values[i],
            ),
          ),
          const Hairline(indent: 14),
          StepperRow(
            title: '人物条目上限',
            subtitle: '上限不是目标：只写重要配角，不够不补',
            value: '$_supportingLimit',
            onMinus: () => setState(
                () => _supportingLimit = (_supportingLimit - 5).clamp(5, 60)),
            onPlus: () => setState(
                () => _supportingLimit = (_supportingLimit + 5).clamp(5, 60)),
          ),
          const Hairline(indent: 14),
          StepperRow(
            title: '世界设定条目上限',
            subtitle: '上限不是目标：重复/空泛条目会被丢弃',
            value: '$_maxLore',
            onMinus: () =>
                setState(() => _maxLore = (_maxLore - 10).clamp(5, 200)),
            onPlus: () =>
                setState(() => _maxLore = (_maxLore + 10).clamp(5, 200)),
          ),
          const Hairline(indent: 14),
          StepperRow(
            title: '并发请求',
            subtitle: '过高可能触发服务商限流',
            value: '$_concurrency',
            onMinus: () =>
                setState(() => _concurrency = (_concurrency - 1).clamp(1, 4)),
            onPlus: () =>
                setState(() => _concurrency = (_concurrency + 1).clamp(1, 4)),
          ),
          const Hairline(indent: 14),
          StepperRow(
            title: 'token 预算',
            subtitle: '烧完即停止抽取，用已有块成稿',
            value: _tokenBudgetLabel(),
            onMinus: () => setState(
                () => _tokenBudget = (_tokenBudget - 100000).clamp(0, 5000000)),
            onPlus: () => setState(
                () => _tokenBudget = (_tokenBudget + 100000).clamp(0, 5000000)),
          ),
        ],
      ),
      const SizedBox(height: 14),
      SettingsGroup(
        title: 'AI',
        children: [
          SettingRow(
            icon: Icons.hub_outlined,
            title: '服务商',
            subtitle: '仅本次生成使用，不改全局',
            value: _provider.isEmpty
                ? '跟随全局'
                : (kProviderLabels[_provider] ?? _provider),
            iconColor: p.amber,
            onTap: _pickProvider,
          ),
          const Hairline(indent: 56),
          SettingRow(
            icon: Icons.auto_awesome_rounded,
            title: '模型',
            subtitle: '建议用长上下文、擅长中文的模型',
            value: _effectiveModelLabel(),
            iconColor: p.sage,
            onTap: _pickModel,
          ),
        ],
      ),
      const SizedBox(height: 14),
      _extraField(p),
      if (_jobs.isNotEmpty) ...[
        const SizedBox(height: 14),
        SettingsGroup(
          title: '历史任务',
          children: [
            for (var i = 0; i < _jobs.length; i++) ...[
              if (i > 0) const Hairline(indent: 56),
              _jobTile(p, _jobs[i]),
            ],
          ],
        ),
      ],
    ];
  }

  String _tokenBudgetLabel() => _budgetLabel(_tokenBudget);

  static String _budgetLabel(int budget) => budget <= 0
      ? '不限'
      : budget >= 1000000
          ? '${(budget / 1000000).toStringAsFixed(1)}M'
          : '${budget ~/ 1000}k';

  /// 单个历史任务：主体行按状态给「查看结果 / 续跑 / 重试失败块」，
  /// 旁边给删除。已完成有结果的回看是纯本地读取，不花 token。
  Widget _jobTile(AppPalette p, NovelJobSummary job) {
    final Widget trailing;
    if (job.hasResult) {
      trailing = GlassPill(
        label: '查看',
        icon: Icons.visibility_outlined,
        height: 30,
        onTap: () async {
          final ok = await _gen.openJob(job.id);
          if (!mounted) return;
          if (!ok) showTavernToast(context, '该任务没有可回看的结果');
        },
      );
    } else if (job.resumable) {
      trailing = GlassPill(
        label: '续跑',
        icon: Icons.play_arrow_rounded,
        height: 30,
        onTap: () => _gen.resumeJob(job.id, overrides: _config),
      );
    } else if (job.retryable) {
      trailing = GlassPill(
        label: '重试失败块',
        icon: Icons.refresh_rounded,
        height: 30,
        onTap: () =>
            _gen.resumeJob(job.id, retryFinished: true, overrides: _config),
      );
    } else {
      trailing = const SizedBox.shrink();
    }
    final status = job.finished
        ? (job.failedBlocks > 0 ? '已完成 · ${job.failedBlocks} 块失败' : '已完成')
        : '中断于 ${job.doneBlocks}/${job.totalBlocks} 块'
            '${job.failedBlocks > 0 ? ' · ${job.failedBlocks} 块失败' : ''}';
    return Column(
      children: [
        SettingRow(
          icon: Icons.history_rounded,
          title: job.fileName,
          subtitle: status,
          iconColor: job.finished ? p.sage : p.amber,
          onTap: job.hasResult
              ? () async {
                  final ok = await _gen.openJob(job.id);
                  if (!mounted) return;
                  if (!ok) showTavernToast(context, '该任务没有可回看的结果');
                }
              : job.resumable
                  ? () => _gen.resumeJob(job.id, overrides: _config)
                  : job.retryable
                      ? () => _gen.resumeJob(job.id,
                          retryFinished: true, overrides: _config)
                      : null,
        ),
        SizedBox(
          height: 34,
          child: Row(
            children: [
              const Spacer(),
              trailing,
              const SizedBox(width: 8),
              GlassCircleButton(
                icon: Icons.delete_outline_rounded,
                size: 30,
                iconSize: 15,
                blur: 0,
                onTap: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('删除历史任务'),
                      content: Text('确定删除「${job.fileName}」的生成记录？'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('取消'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(true),
                          child: const Text('删除'),
                        ),
                      ],
                    ),
                  );
                  if (ok != true) return;
                  await _gen.deleteJob(job.id);
                  await _loadJobs();
                },
              ),
              const SizedBox(width: 14),
            ],
          ),
        ),
      ],
    );
  }

  String _materialPreview() {
    if (_filePath.isEmpty) return '支持 txt / md / docx / pdf，大文件流式读取';
    final mb = (_fileSize / 1024 / 1024).toStringAsFixed(1);
    if (_fileEncoding.isEmpty) {
      return '$mb MB · 字数转换后统计';
    }
    final chars = _estChars >= 10000
        ? '${(_estChars / 10000).toStringAsFixed(1)} 万字'
        : '$_estChars 字';
    return '$mb MB · $_fileEncoding · 约 $chars';
  }

  Future<void> _pickEncoding() async {
    final p = AppPalette.of(context);
    final options = <(String, String)>[
      ('', '自动探测'),
      (NovelEncoding.utf8.name, 'UTF-8'),
      (NovelEncoding.gb18030.name, 'GBK / GB18030'),
      (NovelEncoding.utf16le.name, 'UTF-16 LE'),
      (NovelEncoding.utf16be.name, 'UTF-16 BE'),
      (NovelEncoding.latin1.name, 'Latin-1'),
    ];
    final picked = await showTavernSheet<String>(
      context,
      title: '文件编码',
      subtitle: '自动探测失败或结果不对时手动指定',
      heightFactor: .5,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, label) in options)
            _encodingOption(p, id, label),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _encodingOverride = picked);
  }

  Widget _encodingOption(AppPalette p, String id, String label) {
    final selected = _encodingOverride == id;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).pop(id),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: p.divider, width: .6),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.translate_rounded,
              size: 18,
              color: selected ? p.amber : p.textTertiary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: appText(
                  14,
                  selected ? FontWeight.w600 : FontWeight.w500,
                  selected ? p.amber : p.textPrimary,
                ),
              ),
            ),
            if (selected) Icon(Icons.check_rounded, size: 18, color: p.amber),
          ],
        ),
      ),
    );
  }

  String _encodingOverrideLabel(String name) {
    for (final e in NovelEncoding.values) {
      if (e.name == name) return e.label;
    }
    return name;
  }

  String _effectiveModelLabel() {
    final api = AppStore.instance.apiForProvider(_provider, model: _model);
    final m = api.model.trim();
    return m.isEmpty ? '未配置' : m;
  }

  Widget _extraField(AppPalette p) => Glass(
        radius: 20,
        blur: 20,
        shadow: false,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '附加要求（可选）',
              style: appText(10.5, FontWeight.w500, p.textTertiary),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _extra,
              maxLines: 3,
              style: appText(13, FontWeight.w400, p.textPrimary, height: 1.5),
              cursorColor: p.amber,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: '例如：只生成女性角色；开场白要日常轻松',
                hintStyle: appText(12.5, FontWeight.w400, p.textTertiary),
              ),
            ),
          ],
        ),
      );

  // ------------------------------------------------------ 进度阶段

  List<Widget> _progressSection(AppPalette p) {
    final pr = _gen.progress;
    final paused = pr.state == GenState.paused;
    return [
      Glass(
        radius: 22,
        blur: 22,
        shadow: false,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  pr.percent.toStringAsFixed(1),
                  style: appText(34, FontWeight.w700, p.amber, letterSpacing: -1),
                ),
                const SizedBox(width: 3),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text('%',
                      style: appText(14, FontWeight.w600, p.amber)),
                ),
                const Spacer(),
                Text(
                  paused ? '已暂停' : pr.phase.label,
                  style: appText(12, FontWeight.w600, p.textSecondary),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ProgressLine(value: pr.percent / 100, height: 8),
            const SizedBox(height: 10),
            Text(
              pr.currentLabel.isEmpty ? _gen.fileName : pr.currentLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: appText(11.5, FontWeight.w400, p.textTertiary),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                MiniStat(
                  value: '${pr.doneBlocks}/${pr.totalBlocks}',
                  label: '已抽取块',
                ),
                const SizedBox(width: 22),
                MiniStat(
                  value: _compact(pr.tokensUsed) +
                      ((_gen.runningConfig?.tokenBudget ?? 0) > 0
                          ? ' / ${_budgetLabel(_gen.runningConfig!.tokenBudget)}'
                          : ''),
                  label: 'tokens',
                ),
                const SizedBox(width: 22),
                MiniStat(
                  value: pr.etaMs > 0 ? _duration(pr.etaMs) : '估算中',
                  label: '预计剩余',
                ),
              ],
            ),
            if (pr.failedBlocks > 0) ...[
              const SizedBox(height: 10),
              Text(
                '${pr.failedBlocks} 块失败（已跳过，不影响整体）',
                style: appText(11, FontWeight.w500, p.danger),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(
            child: GlassPill(
              label: paused ? '继续' : '暂停',
              icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              height: 42,
              onTap: paused ? _gen.resume : _gen.pause,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GlassPill(
              label: '取消',
              icon: Icons.stop_rounded,
              height: 42,
              onTap: _gen.cancel,
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      const HintCard(
        text: '任务在后台线程执行，界面不会卡。iOS 退到后台会被系统挂起，'
            '请保持应用前台（已自动防锁屏）。每块结果都已落盘，'
            '被中断后回到本页可「继续上次生成」，已完成的块不会重复消耗。',
      ),
      const SizedBox(height: 14),
      SectionLabel('运行日志'),
      const SizedBox(height: 8),
      Glass(
        radius: 18,
        blur: 18,
        shadow: false,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: SizedBox(
          height: 168,
          child: pr.logs.isEmpty
              ? Center(
                  child: Text('等待输出…',
                      style: appText(11.5, FontWeight.w400, p.textTertiary)),
                )
              : Builder(
                  builder: (_) {
                    final logs = orderNovelLogs(pr.logs);
                    return ListView.builder(
                      controller: _logScroll,
                      padding: EdgeInsets.zero,
                      physics: const BouncingScrollPhysics(),
                      itemCount: logs.length,
                      itemBuilder: (_, i) {
                        final line = logs[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            line,
                            style: appText(
                              10.5,
                              FontWeight.w400,
                              line.startsWith('✗')
                                  ? p.danger
                                  : p.textSecondary,
                              height: 1.45,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
        ),
      ),
    ];
  }

  // ------------------------------------------------------ 结果阶段

  List<Widget> _resultSection(AppPalette p, GenResult result) {
    return [
      Glass(
        radius: 22,
        blur: 22,
        shadow: false,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          children: [
            MiniStat(value: '${result.cards.length}', label: '角色卡'),
            const SizedBox(width: 24),
            MiniStat(value: '${result.lore.length}', label: '世界书条目'),
            const SizedBox(width: 24),
            MiniStat(value: _compact(result.tokensUsed), label: 'tokens'),
          ],
        ),
      ),
      if (result.cast != null) ...[
        const SizedBox(height: 10),
        HintCard(
          text: '单卡定位：{{char}} = ${result.cast!.character.name}，'
              '{{user}} = ${result.cast!.user.name}（仅对本卡生效）。'
              '其余 ${result.cast!.supporting.length} 人已写入世界书。'
              '${result.cast!.source == 'fallback' ? '本次是本地规则兜底，建议核对。' : ''}',
          icon: Icons.badge_outlined,
          color: result.cast!.source == 'fallback' ? p.amber : p.sage,
        ),
      ],
      if (result.failedBlocks.isNotEmpty) ...[
        const SizedBox(height: 10),
        HintCard(
          text: '${result.failedBlocks.length} 块抽取失败已跳过，设定可能不完整。'
              '回到配置页，在「历史任务」里点「重试失败块」即可只补跑这几块'
              '（已完成的块不会重复消耗）。',
          icon: Icons.info_outline_rounded,
          color: p.danger,
        ),
      ],
      const SizedBox(height: 14),
      const SectionLabel('角色卡（单卡）'),
      const SizedBox(height: 8),
      for (var i = 0; i < result.cards.length; i++) ...[
        _cardTile(p, result, i),
        const SizedBox(height: 10),
      ],
      const SizedBox(height: 6),
      SectionLabel(
        '世界书 · ${result.bookName}',
        trailing: Text(
          '${result.lore.length} 条'
          '${result.lore.length < 6 ? '（按质量取舍，未凑数）' : ''}',
          style: appText(10.5, FontWeight.w400, p.textTertiary),
        ),
      ),
      const SizedBox(height: 8),
      // 按类别分组显示：不同类型分开，避免一长串看不出结构。
      ..._groupedLoreWidgets(p, result),
    ];
  }

  /// 把条目按「类别」分组渲染：每组一个小标题，组内按原顺序。
  List<Widget> _groupedLoreWidgets(AppPalette p, GenResult result) {
    final order = <String>[];
    final buckets = <String, List<int>>{};
    for (var i = 0; i < result.lore.length; i++) {
      final raw = result.lore[i].category.trim();
      final key = raw.isEmpty ? '其他' : _categoryBucket(raw);
      if (!buckets.containsKey(key)) {
        buckets[key] = [];
        order.add(key);
      }
      buckets[key]!.add(i);
    }
    // 常见类别的固定顺序，其余按出现顺序排在后面。
    const preferred = ['人物', '地点', '组织', '物品', '规则', '时间线', '其他'];
    order.sort((a, b) {
      final ai = preferred.indexOf(a);
      final bi = preferred.indexOf(b);
      return (ai < 0 ? 99 : ai).compareTo(bi < 0 ? 99 : bi);
    });
    return [
      for (final key in order) ...[
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 6, left: 2),
          child: Row(
            children: [
              Container(
                width: 3,
                height: 12,
                decoration: BoxDecoration(
                  color: p.amber.withValues(alpha: .7),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                key,
                style: appText(11.5, FontWeight.w600, p.textSecondary),
              ),
              const SizedBox(width: 6),
              Text(
                '${buckets[key]!.length} 条',
                style: appText(9.5, FontWeight.w400, p.textTertiary),
              ),
            ],
          ),
        ),
        for (final i in buckets[key]!) ...[
          _loreTile(p, result, i),
          const SizedBox(height: 8),
        ],
      ],
    ];
  }

  /// 类别归一到少量桶，和生成侧保持一致。
  static String _categoryBucket(String raw) {
    const groups = <String, List<String>>{
      '地点': ['地点', '场景', '地方', '地理', '位置', '区域', '城市'],
      '组织': ['组织', '势力', '门派', '集团', '公司', '机构', '家族'],
      '物品': ['物品', '道具', '装备', '法宝', '武器'],
      '规则': ['规则', '设定', '体系', '制度', '能力', '法术'],
      '时间线': ['时间线', '时间', '事件', '历史', '纪年'],
      '人物': ['人物', '角色', '关系'],
    };
    for (final entry in groups.entries) {
      for (final word in entry.value) {
        if (raw.contains(word)) return entry.key;
      }
    }
    return '其他';
  }

  Widget _cardTile(AppPalette p, GenResult result, int index) {
    final card = result.cards[index];
    return Glass(
      radius: 20,
      blur: 20,
      shadow: false,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _check(p, card.selected, () {
                final cards = [...result.cards];
                cards[index] = card.copyWith(selected: !card.selected);
                _gen.updateResult(GenResult(
                  bookName: result.bookName,
                  cards: cards,
                  lore: result.lore,
                  tokensUsed: result.tokensUsed,
                  failedBlocks: result.failedBlocks,
                  scannedBlocks: result.scannedBlocks,
                  totalBlocks: result.totalBlocks,
                ));
              }),
              const SizedBox(width: 10),
              // 立绘缩略图：点它可以直接给这张卡换立绘。
              Pressable(
                onTap: () => _assignAvatar(result, index),
                child: SizedBox(
                  width: 34,
                  height: 34,
                  child: Portrait(
                    initial: card.name.isEmpty
                        ? '?'
                        : card.name.characters.first,
                    colors: [
                      p.amber.withValues(alpha: .55),
                      p.violet.withValues(alpha: .55),
                    ],
                    avatarBase64: _avatarBase64Of(card.avatarPath),
                    radius: 10,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      card.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: appText(14.5, FontWeight.w600, p.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      card.userName.trim().isEmpty
                          ? '{{user}}：跟随全局人格'
                          : '{{user}}：${card.userName}'
                              '${card.avatarPath.isEmpty ? '' : ' · 已指定立绘'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: appText(9.5, FontWeight.w400, p.textTertiary),
                    ),
                  ],
                ),
              ),
              GlassPill(
                label: '编辑',
                icon: Icons.edit_outlined,
                height: 30,
                onTap: () => _editCard(result, index),
              ),
            ],
          ),
          if (card.description.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              card.description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: appText(11.5, FontWeight.w400, p.textSecondary, height: 1.5),
            ),
          ],
          if (card.speechStyle.trim().isNotEmpty ||
              card.speechExamples.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '说话方式：${card.speechStyle.trim().isEmpty ? '（见示例）' : card.speechStyle.trim()}'
              '${card.speechExamples.isEmpty ? '' : '\n示例：${card.speechExamples.take(3).map((q) => '「$q」').join(' ')}'}',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: appText(10.5, FontWeight.w400, p.textTertiary, height: 1.5),
            ),
          ],
          if (card.tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final t in card.tags.take(5)) TagBadge(t)],
            ),
          ],
        ],
      ),
    );
  }

  /// 缩略图缓存：同一路径只读一次。
  final Map<String, String?> _avatarCache = {};

  /// 缩略图用：读立绘文件的 base64。只在文件较小（<600KB）时才真读，
  /// 否则退回占位图——预览缩略图不值得在大图上同步 IO 卡 UI。
  String? _avatarBase64Of(String path) {
    if (path.isEmpty) return null;
    if (_avatarCache.containsKey(path)) return _avatarCache[path];
    String? out;
    try {
      final file = File(path);
      if (file.existsSync() && file.lengthSync() <= 600 * 1024) {
        out = base64Encode(file.readAsBytesSync());
      }
    } catch (_) {
      out = null;
    }
    _avatarCache[path] = out;
    return out;
  }

  /// 给单张卡指定/更换立绘。
  Future<void> _assignAvatar(GenResult result, int index) async {
    final file = await FilePickerPlatform.instance.pickFile();
    if (file == null || file.path == null || !mounted) return;
    final cards = [...result.cards];
    cards[index] = cards[index].copyWith(avatarPath: file.path!);
    _avatarCache.remove(file.path);
    _gen.updateResult(_copyResult(result, cards: cards));
    setState(() {});
  }

  GenResult _copyResult(
    GenResult result, {
    List<DraftCard>? cards,
    List<DraftLoreEntry>? lore,
    String? bookName,
    CastResolution? cast,
  }) =>
      GenResult(
        bookName: bookName ?? result.bookName,
        cards: cards ?? result.cards,
        lore: lore ?? result.lore,
        tokensUsed: result.tokensUsed,
        failedBlocks: result.failedBlocks,
        scannedBlocks: result.scannedBlocks,
        totalBlocks: result.totalBlocks,
        cast: cast ?? result.cast,
      );

  Widget _loreTile(AppPalette p, GenResult result, int index) {
    final entry = result.lore[index];
    return Glass(
      radius: 18,
      blur: 18,
      shadow: false,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _check(p, entry.selected, () {
            final lore = [...result.lore];
            lore[index] = entry.copyWith(selected: !entry.selected);
            _gen.updateResult(GenResult(
              bookName: result.bookName,
              cards: result.cards,
              lore: lore,
              tokensUsed: result.tokensUsed,
              failedBlocks: result.failedBlocks,
              scannedBlocks: result.scannedBlocks,
              totalBlocks: result.totalBlocks,
            ));
          }),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appText(13, FontWeight.w600, p.textPrimary),
                      ),
                    ),
                    if (entry.category.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: TagBadge(
                          _categoryBucket(entry.category),
                          color: p.sage,
                        ),
                      ),
                    if (entry.constant)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: TagBadge('常驻', color: p.amber),
                      ),
                  ],
                ),
                if (entry.keys.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    entry.keys.take(6).join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: appText(10, FontWeight.w400, p.textTertiary),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  entry.content,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: appText(
                      11, FontWeight.w400, p.textSecondary, height: 1.45),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Pressable(
            onTap: () => _editLore(result, index),
            child: Icon(Icons.edit_outlined, size: 16, color: p.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _check(AppPalette p, bool on, VoidCallback onTap) => Pressable(
        onTap: onTap,
        child: Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: on ? p.amber : Colors.transparent,
            border: Border.all(
              color: on ? p.amber : p.textTertiary.withValues(alpha: .5),
              width: 1.4,
            ),
            borderRadius: BorderRadius.circular(7),
          ),
          child: on
              ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
              : null,
        ),
      );

  Future<void> _editCard(GenResult result, int index) async {
    final card = result.cards[index];
    final name = TextEditingController(text: card.name);
    final desc = TextEditingController(text: card.description);
    final personality = TextEditingController(text: card.personality);
    final scenario = TextEditingController(text: card.scenario);
    final greeting = TextEditingController(text: card.firstMes);
    final example = TextEditingController(text: card.mesExample);
    final alts = TextEditingController(
      text: card.alternateGreetings.join(_altSeparator),
    );
    final system = TextEditingController(text: card.systemPrompt);
    final tags = TextEditingController(text: card.tags.join('、'));
    final userName = TextEditingController(text: card.userName);
    final userDesc =
        TextEditingController(text: card.userDescription);
    final speechStyle = TextEditingController(text: card.speechStyle);
    final speechExamples = TextEditingController(
      text: card.speechExamples.join('\n'),
    );
    final saved = await showTavernSheet<bool>(
      context,
      title: '编辑角色卡',
      subtitle: card.name,
      heightFactor: .92,
      child: Column(
        children: [
          _editField('名字', name),
          _editField('{{user}} 名字（角色级人格，仅本卡生效）', userName),
          _editField('{{user}} 人格描述', userDesc, lines: 4),
          _editField('角色设定', desc, lines: 6),
          _editField('性格', personality, lines: 3),
          _editField('习惯的说话方式', speechStyle, lines: 3),
          _editField('说话示例（每行一条）', speechExamples, lines: 4),
          _editField('场景', scenario, lines: 2),
          _editField('开场白', greeting, lines: 6),
          _editField('对话示例（可用 <START> 分组）', example, lines: 6),
          _editField('备选开场白（用 --- 分隔多条）', alts, lines: 5),
          _editField('系统提示词（可留空）', system, lines: 4),
          _editField('标签（用、或, 分隔）', tags),
          const SizedBox(height: 12),
          GlassPrimaryButton(
            label: '保存修改',
            icon: Icons.check_rounded,
            onTap: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (saved == true) {
      final cards = [...result.cards];
      cards[index] = card.copyWith(
        name: name.text.trim(),
        description: desc.text,
        personality: personality.text,
        scenario: scenario.text,
        firstMes: greeting.text,
        mesExample: example.text,
        alternateGreetings: alts.text
            .split(RegExp(r'\n\s*-{3,}\s*\n'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
        systemPrompt: system.text,
        tags: tags.text
            .split(RegExp(r'[、,，]'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
        userName: userName.text.trim(),
        userDescription: userDesc.text.trim(),
        speechStyle: speechStyle.text.trim(),
        speechExamples: speechExamples.text
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
      );
      final currentCast = result.cast;
      final cast = currentCast?.copyWith(
        user: currentCast.user.copyWith(
          name: userName.text.trim(),
          description: userDesc.text.trim(),
        ),
      );
      _gen.updateResult(_copyResult(result, cards: cards, cast: cast));
    }
    name.dispose();
    desc.dispose();
    personality.dispose();
    scenario.dispose();
    greeting.dispose();
    example.dispose();
    alts.dispose();
    system.dispose();
    tags.dispose();
    userName.dispose();
    userDesc.dispose();
    speechStyle.dispose();
    speechExamples.dispose();
  }

  static const _altSeparator = '\n---\n';

  Future<void> _editLore(GenResult result, int index) async {
    final entry = result.lore[index];
    final name = TextEditingController(text: entry.name);
    final keys = TextEditingController(text: entry.keys.join(', '));
    final secondary = TextEditingController(text: entry.secondaryKeys.join(', '));
    final content = TextEditingController(text: entry.content);
    var constant = entry.constant;
    var position = entry.position;
    var order = entry.order;
    var depth = entry.depth;
    var category = entry.category.trim().isEmpty
        ? _categoryBucket('')
        : _categoryBucket(entry.category);
    const categoryOptions = ['人物', '地点', '组织', '物品', '规则', '时间线', '其他'];
    final saved = await showTavernSheet<bool>(
      context,
      title: '编辑世界书条目',
      subtitle: entry.name,
      heightFactor: .9,
      child: StatefulBuilder(
        builder: (context, setSheet) => Column(
          children: [
            _editField('条目名', name),
            SegmentLine(
              title: '类别（只写一类设定）',
              options: categoryOptions,
              index: categoryOptions.indexOf(category).clamp(0, 6),
              onChanged: (i) =>
                  setSheet(() => category = categoryOptions[i]),
            ),
            _editField('触发关键词（逗号分隔）', keys, lines: 2),
            _editField('次要关键词（可选，逗号分隔）', secondary, lines: 2),
            _editField('正文', content, lines: 6),
            SwitchLine(
              title: '常驻条目',
              subtitle: '不依赖关键词，始终注入',
              value: constant,
              onChanged: (v) => setSheet(() => constant = v),
            ),
            SegmentLine(
              title: '插入位置',
              options: const ['角色前', '角色后', '按深度'],
              index: position == 'after'
                  ? 1
                  : position == 'at_depth'
                      ? 2
                      : 0,
              onChanged: (i) => setSheet(() => position = const [
                    'before',
                    'after',
                    'at_depth',
                  ][i]),
            ),
            StepperRow(
              title: '插入顺序',
              subtitle: '数值越小越靠前',
              value: '$order',
              onMinus: () => setSheet(() => order = (order - 10).clamp(0, 1000)),
              onPlus: () => setSheet(() => order = (order + 10).clamp(0, 1000)),
            ),
            if (position == 'at_depth')
              StepperRow(
                title: '插入深度',
                value: '$depth',
                onMinus: () =>
                    setSheet(() => depth = (depth - 1).clamp(0, 20)),
                onPlus: () => setSheet(() => depth = (depth + 1).clamp(0, 20)),
              ),
            const SizedBox(height: 12),
            GlassPrimaryButton(
              label: '保存修改',
              icon: Icons.check_rounded,
              onTap: () => Navigator.of(context).pop(true),
            ),
          ],
        ),
      ),
    );
    if (saved == true) {
      final lore = [...result.lore];
      lore[index] = entry.copyWith(
        name: name.text.trim(),
        keys: _splitList(keys.text),
        secondaryKeys: _splitList(secondary.text),
        content: content.text,
        constant: constant,
        position: position,
        order: order,
        depth: depth,
        category: category,
      );
      _gen.updateResult(_copyResult(result, lore: lore));
    }
    name.dispose();
    keys.dispose();
    secondary.dispose();
    content.dispose();
  }

  static List<String> _splitList(String raw) => raw
      .split(RegExp(r'[,，、]'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  Widget _editField(String label, TextEditingController c, {int lines = 1}) {
    final p = AppPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: appText(10.5, FontWeight.w500, p.textTertiary)),
          const SizedBox(height: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: p.textPrimary.withValues(alpha: .06),
              borderRadius: BorderRadius.circular(12),
            ),
            child: TextField(
              controller: c,
              maxLines: lines,
              style: appText(13, FontWeight.w400, p.textPrimary, height: 1.5),
              cursorColor: p.amber,
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _firstSelectedCardName(GenResult result) {
    for (final c in result.cards) {
      if (c.selected) return c.name;
    }
    return result.cards.isEmpty ? '' : result.cards.first.name;
  }

  static String _compact(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  static String _duration(int ms) {
    final s = ms ~/ 1000;
    if (s < 60) return '${s}s';
    final m = s ~/ 60;
    if (m < 60) return '$m 分';
    return '${(m / 60).toStringAsFixed(1)} 时';
  }
}
