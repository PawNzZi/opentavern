import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 统一状态栏/导航栏图标亮度。
///
/// iOS 的 `statusBarBrightness` 表示**背景**亮度，与图标亮度相反；只依赖
/// `SystemUiOverlayStyle.light` 在部分 iOS/原生 TabBar 组合下会不生效，
/// 所以这里把图标亮度显式写出来。
SystemUiOverlayStyle tavernSystemUiStyle(bool dark) {
  return (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
      .copyWith(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}

/// 直接下发给原生层；用于页面根部兜底，避免只靠 AnnotatedRegion 时失效。
void applyTavernSystemUi(bool dark) {
  SystemChrome.setSystemUIOverlayStyle(tavernSystemUiStyle(dark));
}
