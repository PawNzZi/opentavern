/// 把小说生成 worker 的日志按章节/块顺序排列，方便用户对照原文查看。
///
/// 抽取阶段是并发的，日志按“完成时间”追加；这里只对带 `c<章>-p<块>` 的
/// 条目做稳定排序，开始日志保持在最前，归并/成稿日志保持在最后。
library;

final RegExp _blockIdPattern = RegExp(r'c(\d+)-p(\d+)');

List<String> orderNovelLogs(List<String> logs) {
  if (logs.length < 2) return List<String>.from(logs);

  var firstBlock = -1;
  var lastBlock = -1;
  final blocks = <({int chapter, int piece, int index, String line})>[];
  for (var i = 0; i < logs.length; i++) {
    final match = _blockIdPattern.firstMatch(logs[i]);
    if (match == null) continue;
    // 只把抽取块的 ✓/✗/跳过 日志当块日志；其他文本里偶然出现 c1-p0 不算。
    final line = logs[i];
    if (!(line.startsWith('✓') ||
        line.startsWith('✗') ||
        line.contains('跳过'))) {
      continue;
    }
    blocks.add((
      chapter: int.tryParse(match.group(1) ?? '') ?? 0,
      piece: int.tryParse(match.group(2) ?? '') ?? 0,
      index: i,
      line: line,
    ));
    if (firstBlock < 0) firstBlock = i;
    lastBlock = i;
  }

  if (blocks.isEmpty) return List<String>.from(logs);

  blocks.sort((a, b) {
    final c = a.chapter.compareTo(b.chapter);
    if (c != 0) return c;
    final p = a.piece.compareTo(b.piece);
    if (p != 0) return p;
    return a.index.compareTo(b.index);
  });

  final prefix = logs.sublist(0, firstBlock);
  final suffix = <String>[
    for (var i = firstBlock; i < logs.length; i++)
      if (i > lastBlock || _isNotBlockLog(logs[i])) logs[i],
  ];
  return [...prefix, ...blocks.map((b) => b.line), ...suffix];
}

bool _isNotBlockLog(String line) {
  if (_blockIdPattern.firstMatch(line) == null) return true;
  return !(line.startsWith('✓') ||
      line.startsWith('✗') ||
      line.contains('跳过'));
}
