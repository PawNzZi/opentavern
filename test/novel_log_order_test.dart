import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/core/novel/log_order.dart';

void main() {
  test('日志按章节/块号排序，开始与成稿日志保持前后位置', () {
    final logs = [
      '开始读取并切章：book.txt',
      '✓ c2-p0 第三章 人物3 设定2',
      '· c1-p1 空片，跳过',
      '✓ c1-p0 第二章 人物2 设定1',
      '✗ c2-p1 失败：timeout',
      '归并后：4 个人物 · 3 条设定',
      '✓ 角色卡「美母」',
      '✓ 世界书 6 条',
    ];
    final sorted = orderNovelLogs(logs);
    expect(sorted, [
      '开始读取并切章：book.txt',
      '✓ c1-p0 第二章 人物2 设定1',
      '· c1-p1 空片，跳过',
      '✓ c2-p0 第三章 人物3 设定2',
      '✗ c2-p1 失败：timeout',
      '归并后：4 个人物 · 3 条设定',
      '✓ 角色卡「美母」',
      '✓ 世界书 6 条',
    ]);
  });

  test('没有块日志时保持原顺序', () {
    final logs = ['a', 'b', 'c'];
    expect(orderNovelLogs(logs), logs);
  });
}
