/// AGN Studios 品牌资产 —— 跟随主题色。
///
/// v1.4.9：全部改为 getter 跟随 AgnTheme.accent/accent2——此前 primary/
/// primaryGradient 等是 const 硬编码淡蓝紫（87 处引用），设置页切换樱粉/
/// 淡蓝后这些主要强调色纹丝不动，表现为"主题色切换无效"。
/// 主色 #A5B4FC（默认淡蓝紫）；深一档用于按下态/强调。
library;

import 'agn_theme.dart';
import 'package:flutter/material.dart';

class Brand {
  /// 主品牌色（跟随设置页主题色）
  static Color get primary => AgnTheme.accent;

  /// 深一档主色（按下态 / 强调）——主色乘 0.8 亮度
  static Color get primaryDeep => Color.fromARGB(
        255,
        (AgnTheme.accent.r * 255 * 0.8).round(),
        (AgnTheme.accent.g * 255 * 0.8).round(),
        (AgnTheme.accent.b * 255 * 0.8).round(),
      );

  /// 辅助色（次级主题色，渐变第二色）
  static Color get secondary => AgnTheme.accent2;

  /// 辅助色：淡蓝（链接/强调可读色，随亮暗切换）
  static Color get blue => AppC.link;

  /// Logo 渐变（主色 → 辅助色）
  static LinearGradient get logoGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [blue, secondary],
      );

  /// 主按钮 / 发送钮渐变
  static LinearGradient get primaryGradient => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [primary, secondary],
      );
}
