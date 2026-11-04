/// AGN theme — v1.4.0 全局主题统一。
///
/// - 深色（默认）：OLED 纯黑开关生效；浅色：完整配色。
/// - [AppC] 提供主题感知的语义色：硬编码色值经脚本统一替换为
///   AppC.*（深浅色各自取值），主题色/模式切换全 app 即时生效。
/// - 网关页共用 [AgC]（随全局亮暗切换）。
library;

import 'package:flutter/material.dart';

class AgnTheme {
  /// 当前生效的亮暗模式（main.dart build 时同步；AppC/AgC 读取）
  static bool isLight = false;
  /// 当前主题色（main.dart build 时同步）
  static Color accent = const Color(0xFFA5B4FC);
  /// v1.4.9：次级主题色（渐变/hover 用；Brand.secondary 跟随此值——
  /// 此前 Brand.secondary 是 const 硬编码淡紫，主题色切换后不变）
  static Color accent2 = const Color(0xFF8B7CF6);

  /// 从 config.general 构建主题（theme_color / pure_black / theme_mode）
  static ThemeData fromConfig(Map<String, dynamic> general) {
    final colorName = (general['theme_color'] ?? '淡蓝紫') as String;
    final mode = (general['theme_mode'] ?? 'dark') as String;
    final pureBlack = (general['pure_black'] ?? true) as bool;
    final (Color p, Color s) = switch (colorName) {
      '淡蓝' => (const Color(0xFF93C5FD), const Color(0xFF60A5FA)),
      '淡紫' => (const Color(0xFFB9A8F9), const Color(0xFF8B7CF6)),
      '樱粉' => (const Color(0xFFF9A8C9), const Color(0xFFF472B6)),
      _ => (const Color(0xFFA5B4FC), const Color(0xFF8B7CF6)), // 淡蓝紫
    };
    isLight = mode == 'light' ||
        (mode == 'system' &&
            WidgetsBinding
                .instance.platformDispatcher.platformBrightness ==
                Brightness.light);
    accent = p;
    accent2 = s;
    if (isLight) {
      return ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        colorScheme: ColorScheme.light(
          primary: p,
          onPrimary: Colors.white,
          secondary: s,
          surface: Colors.white,
          surfaceContainerLow: const Color(0xFFF7F7F9),
          surfaceContainer: const Color(0xFFF1F1F4),
          surfaceContainerHigh: const Color(0xFFEAEAEF),
          surfaceContainerHighest: const Color(0xFFE2E2E8),
          outline: const Color(0xFFD4D4DC),
          outlineVariant: const Color(0xFFE2E2E8),
        ),
        scaffoldBackgroundColor: const Color(0xFFF6F6F8),
        canvasColor: const Color(0xFFF6F6F8),
        appBarTheme: AppBarTheme(
          backgroundColor: const Color(0xFFF6F6F8),
          foregroundColor: const Color(0xFF1A1A22),
          elevation: 0,
        ),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: Colors.transparent,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFFE2E2E8),
          thickness: 0.5,
        ),
      );
    }
    return dark(primary: p, secondary: s, pureBlack: pureBlack);
  }

  static ThemeData dark(
      {Color primary = const Color(0xFFA5B4FC),
      Color secondary = const Color(0xFF8B7CF6),
      bool pureBlack = true}) =>
      ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.dark(
      primary: primary,
      onPrimary: Colors.black,
      secondary: secondary,
      onSecondary: Colors.black,
      surface: Color(pureBlack ? 0xFF111111 : 0xFF1A1A1E),
      onSurface: const Color(0xFFE0E0E0),
      surfaceContainerLow: Color(pureBlack ? 0xFF1A1A1A : 0xFF1E1E22),
      surfaceContainer: Color(pureBlack ? 0xFF1E1E1E : 0xFF232327),
      surfaceContainerHigh: Color(pureBlack ? 0xFF242424 : 0xFF28282C),
      surfaceContainerHighest: Color(pureBlack ? 0xFF2A2A2A : 0xFF2E2E33),
      outline: const Color(0xFF3A3A3A),
      outlineVariant: const Color(0xFF2A2A2A),
    ),
    scaffoldBackgroundColor: pureBlack ? Colors.black : const Color(0xFF141416),
    canvasColor: pureBlack ? Colors.black : const Color(0xFF141416),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      elevation: 0,
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: Colors.transparent,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
    ),
    dividerTheme: const DividerThemeData(
      color: Color(0xFF2A2A2A),
      thickness: 0.5,
    ),
  );

  static ThemeData oled() => dark();

  static ThemeData light() => fromConfig({
        'theme_mode': 'light',
        'theme_color': '淡蓝紫',
        'pure_black': false,
      });

  static ThemeData get(String name) {
    switch (name) {
      case 'light':
        return light();
      default:
        return dark();
    }
  }
}

/// v1.4.0：主题感知语义色（原硬编码色值的统一出口）。
/// 用法：`TextStyle(color: AppC.fg)`；跟随 AgnTheme.isLight 即时切换。
class AppC {
  static bool get _l => AgnTheme.isLight;

  /// 主文字（原 0xFFE0E0E0 / 0xFFD0D0D0）
  static Color get fg => _l ? const Color(0xFF26262E) : const Color(0xFFE0E0E0);
  static Color get fgSoft =>
      _l ? const Color(0xFF44444E) : const Color(0xFFD0D0D0);
  static Color get fgMono =>
      _l ? const Color(0xFF33333C) : const Color(0xFFC8C8C8);
  /// 次级文字（原 0xFF9298A8 / 0xFF9A9A9A / 0xFFB0B0B0）
  static Color get fg2 =>
      _l ? const Color(0xFF6B6B78) : const Color(0xFF9A9A9A);
  /// 弱文字（原 grey[600] 类）
  static Color get fg3 =>
      _l ? const Color(0xFF8A8A96) : const Color(0xFF6E6E76);
  /// 卡片背景（原 0xFF1E1E1E / 0xFF161616 / 0xFF141414）
  static Color get card => _l ? Colors.white : const Color(0xFF1E1E1E);
  static Color get card2 => _l ? const Color(0xFFFBFBFD) : const Color(0xFF161616);
  /// 悬浮层（菜单/对话框，原 0xFF232326 / 0xFF1A1A1A）
  static Color get sheet => _l ? Colors.white : const Color(0xFF232326);
  static Color get sheet2 => _l ? Colors.white : const Color(0xFF1A1A1A);
  /// 边框（原 0xFF2E2E33 / 0xFF262936 / 0xFF2A2A2A）
  static Color get border => _l ? const Color(0xFFDCDCE4) : const Color(0xFF2E2E33);
  /// 输入底色（原 0xFF161618 / 0xFF101012）
  static Color get field => _l ? const Color(0xFFF0F0F4) : const Color(0xFF161618);
  /// 强调可读蓝（原 0xFF93C5FD）
  static Color get link => _l ? const Color(0xFF4C6EF5) : const Color(0xFF93C5FD);
  /// 状态色（浅色下加深保证对比）
  static Color get ok => _l ? const Color(0xFF188038) : const Color(0xFF86EFAC);
  static Color get okStrong => _l ? const Color(0xFF2FA455) : const Color(0xFF4ADE80);
  static Color get warn => _l ? const Color(0xFFB45309) : const Color(0xFFFCD34D);
  static Color get err => _l ? const Color(0xFFC0392B) : const Color(0xFFFCA5A5);
  static Color get errStrong => _l ? const Color(0xFFD93025) : const Color(0xFFF87171);
}

/// 网关语义色（原 原主题常量 常量 → 亮暗自适应）
class AgC {
  static bool get _l => AgnTheme.isLight;
  static Color get bg => _l ? const Color(0xFFF6F6F8) : const Color(0xFF0D0E13);
  static Color get card => _l ? Colors.white : const Color(0xFF15161D);
  static Color get raised => _l ? const Color(0xFFFBFBFD) : const Color(0xFF1A1C25);
  static Color get border => _l ? const Color(0xFFE2E2E8) : const Color(0xFF262936);
  static Color get textPrimary =>
      _l ? const Color(0xFF26262E) : const Color(0xFFE9E7E4);
  static Color get textSecondary =>
      _l ? const Color(0xFF6B6B78) : const Color(0xFF9298A8);
  static Color get textTertiary =>
      _l ? const Color(0xFF8A8A96) : const Color(0xFF818B9A);
  static Color get pink => AgnTheme.accent;
  static Color get pinkHover => _l ? AgnTheme.accent : AgnTheme.accent2;
  static Color get okBg => _l ? const Color(0xFFE5F5EA) : const Color(0xFF0F3D2A);
  static Color get okText => _l ? const Color(0xFF188038) : const Color(0xFF86EFAC);
  static Color get warnBg => _l ? const Color(0xFFFCF3E0) : const Color(0xFF451A03);
  static Color get warnText => _l ? const Color(0xFFB45309) : const Color(0xFFFCD34D);
  static Color get errBg => _l ? const Color(0xFFFBEBEA) : const Color(0xFF450A0A);
  static Color get errText => _l ? const Color(0xFFC0392B) : const Color(0xFFFCA5A5);
  static Color get okChart => _l ? const Color(0xFF2FA455) : const Color(0xFF4ADE80);
  static Color get errChart => _l ? const Color(0xFFD93025) : const Color(0xFFF87171);
  static Color get tokChart => AgnTheme.accent;
  static const provDots = [
    Color(0xFF60A5FA), Color(0xFFA78BFA), Color(0xFF34D399),
    Color(0xFFFBBF24), Color(0xFFF472B6),
  ];
  static Color get statOk => okText;
  static Color get statErr => errText;
  static Color get statWarn => warnText;
}

class StatusColors {
  static const green = Color(0xFF4CAF50);
  static const yellow = Color(0xFFFFC107);
  static const red = Color(0xFFF44336);
}
