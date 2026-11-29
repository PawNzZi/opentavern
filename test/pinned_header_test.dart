import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/design/settings_kit.dart';
import 'package:tavern_app/design/theme.dart';

Widget _app(Widget child) => MaterialApp(
      theme: buildTavernTheme(dark: true),
      home: Scaffold(body: child),
    );

/// 用手机尺寸的视口跑，避免默认测试窗口把固定区的高度算错。
void _usePhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('DetailPage keeps the header pinned while the body scrolls',
      (tester) async {
    _usePhoneViewport(tester);
    const title = '固定标题';
    await tester.pumpWidget(_app(DetailPage(
      eyebrow: 'PINNED',
      title: title,
      subtitle: '标题栏常驻，只有内容滚动。',
      children: [
        for (var i = 0; i < 60; i++)
          SizedBox(height: 80, child: Text('内容 $i')),
      ],
    )));
    await tester.pumpAndSettle();

    final headerBefore = tester.getRect(find.text(title));
    final backFinder = find.byIcon(Icons.arrow_back_ios_new_rounded);
    expect(backFinder, findsOneWidget);
    final backBefore = tester.getRect(backFinder);
    final contentBefore = tester.getRect(find.text('内容 5'));

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();

    // 标题仍然存在，且位置没有跟着内容移动。
    expect(find.text(title), findsOneWidget);
    final headerAfter = tester.getRect(find.text(title));
    expect((headerAfter.top - headerBefore.top).abs(), lessThanOrEqualTo(1.0));
    expect((headerAfter.left - headerBefore.left).abs(), lessThanOrEqualTo(1.0));

    // 返回按钮也固定可见。
    expect(backFinder, findsOneWidget);
    final backAfter = tester.getRect(backFinder);
    expect((backAfter.top - backBefore.top).abs(), lessThanOrEqualTo(1.0));

    // 内容确实滚动了：滚动偏移为正，且同一段内容整体上移。
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, greaterThan(0));
    expect(find.text('内容 5'), findsOneWidget);
    final contentAfter = tester.getRect(find.text('内容 5'));
    expect(contentAfter.top, lessThan(contentBefore.top - 200));

    expect(tester.takeException(), isNull);
  });

  testWidgets('DetailPage fixed header survives a 30-character title',
      (tester) async {
    _usePhoneViewport(tester);
    final title = List.filled(30, '长').join();
    await tester.pumpWidget(_app(DetailPage(
      eyebrow: 'LONG TITLE',
      title: title,
      subtitle: '三十个汉字的标题也不能把固定区撑爆。',
      children: [
        for (var i = 0; i < 30; i++)
          SizedBox(height: 80, child: Text('条目 $i')),
      ],
    )));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text(title), findsOneWidget);

    final headerBefore = tester.getTopLeft(find.text(title));
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();

    expect(find.text(title), findsOneWidget);
    final headerAfter = tester.getTopLeft(find.text(title));
    expect((headerAfter.dy - headerBefore.dy).abs(), lessThanOrEqualTo(1.0));
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
