// v1.4.31 · 第 3 期第 2 批「软件侧收口」：A-9 角色卡真上游生成 +
// A-16 Material 3 取色算法（纯 Dart、零新增依赖）。
//
// G7 边界：角色卡生成**真的调用注入的上游 completer**，无 Key / 上游空响应 /
// 输出不可解析一律如实失败，绝不伪造卡片内容；M3 取色为**纯 Dart 近似算法**
// （非 Google HCT 精确实现），系统壁纸动态取色需 Android 12+ 平台通道 + 真机。
library;

import 'dart:math' as math;

import 'card_generator.dart'
    show buildCardGenPrompt, parseCardDraft, validateCard;
import 'version.dart';

const String kCreationVersion = agnSoftwareVersion;

/// 上游一次性补全函数；返回 null 表示无可用 Key / 上游失败（绝不伪造）。
typedef CardCompleter = Future<String?> Function(
    List<Map<String, dynamic>> messages, int maxTokens);

/// 角色卡真上游生成：prompt → 上游 → 解析 → 校验，全链路如实。
/// 与 v1.4.31 的 `card_generator.dart` 纯结构化层不同，本函数**真的发起上游调用**。
Future<Map<String, dynamic>> generateCardWithUpstream(
  String idea, {
  String lang = 'zh',
  int maxTokens = 1024,
  int retries = 0,
  required CardCompleter complete,
}) async {
  if (idea.trim().isEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': 'idea is required',
      'upstream_called': false,
    };
  }
  final prompt = buildCardGenPrompt(idea, lang: lang);
  final messages = <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': prompt['system']},
    <String, dynamic>{'role': 'user', 'content': prompt['user']},
  ];
  var attempts = 0;
  String? raw;
  final rounds = 1 + retries.clamp(0, 2);
  for (var i = 0; i < rounds; i++) {
    attempts++;
    try {
      raw = await complete(messages, maxTokens);
    } catch (e) {
      return <String, dynamic>{
        'ok': false,
        'error': 'upstream exception: $e',
        'upstream_called': true,
        'attempts': attempts,
      };
    }
    if (raw != null && raw.trim().isNotEmpty) break;
  }
  if (raw == null || raw.trim().isEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': 'no upstream key / empty upstream response',
      'upstream_called': true,
      'attempts': attempts,
      'disclaimer': '绝不伪造卡片内容（G7）',
    };
  }
  final parsed = parseCardDraft(raw);
  if (parsed['ok'] != true) {
    return <String, dynamic>{
      'ok': false,
      'error': 'unparseable upstream output: ${parsed['error']}',
      'upstream_called': true,
      'attempts': attempts,
      'raw_preview': raw.length > 120 ? raw.substring(0, 120) : raw,
    };
  }
  final validation =
      validateCard(Map<String, dynamic>.from(parsed['card'] as Map));
  if (validation['ok'] != true) {
    return <String, dynamic>{
      'ok': false,
      'error': 'invalid card: ${(validation['errors'] as List).join('; ')}',
      'upstream_called': true,
      'attempts': attempts,
    };
  }
  return <String, dynamic>{
    'ok': true,
    'version': kCreationVersion,
    'upstream_called': true,
    'attempts': attempts,
    'card': validation['normalized'],
    'warnings': <String>[
      ...(parsed['warnings'] as List).cast<String>(),
      ...(validation['warnings'] as List).cast<String>(),
    ],
    'schema': prompt['schema'],
    'lang': lang,
  };
}

// ==================== A-16 Material 3 取色（纯算法层） ====================

/// `#RGB` / `#RRGGBB` → HSL（h 角度 0..360，s/l 0..1）。非法输入抛 FormatException。
Map<String, double> hexToHsl(String hex) {
  var s = hex.trim().replaceFirst('#', '');
  if (s.length == 3) {
    s = s.split('').map((c) => '$c$c').join();
  }
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(s)) {
    throw const FormatException('invalid hex color');
  }
  final r = int.parse(s.substring(0, 2), radix: 16) / 255.0;
  final g = int.parse(s.substring(2, 4), radix: 16) / 255.0;
  final b = int.parse(s.substring(4, 6), radix: 16) / 255.0;
  final mx = math.max(r, math.max(g, b));
  final mn = math.min(r, math.min(g, b));
  final l = (mx + mn) / 2.0;
  final d = mx - mn;
  var h = 0.0;
  var sat = 0.0;
  if (d > 0) {
    sat = l > 0.5 ? d / (2.0 - mx - mn) : d / (mx + mn);
    if (mx == r) {
      h = (g - b) / d + (g < b ? 6 : 0);
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h *= 60;
  }
  return <String, double>{'h': h, 's': sat, 'l': l};
}

String _two(int v) => v.clamp(0, 255).toRadixString(16).padLeft(2, '0');

/// HSL → `#RRGGBB`（大写）。
String hslToHex(double h, double s, double l) {
  final sat = s.clamp(0.0, 1.0);
  final light = l.clamp(0.0, 1.0);
  if (sat == 0) {
    final v = (light * 255).round();
    return '#${_two(v)}${_two(v)}${_two(v)}'.toUpperCase();
  }
  final q = light < 0.5 ? light * (1 + sat) : light + sat - light * sat;
  final p = 2 * light - q;
  double hue(double t) {
    var x = t;
    if (x < 0) x += 1;
    if (x > 1) x -= 1;
    if (x < 1 / 6) return p + (q - p) * 6 * x;
    if (x < 1 / 2) return q;
    if (x < 2 / 3) return p + (q - p) * (2 / 3 - x) * 6;
    return p;
  }

  final hk = (h % 360) / 360.0;
  final r = (hue(hk + 1 / 3) * 255).round();
  final g = (hue(hk) * 255).round();
  final b = (hue(hk - 1 / 3) * 255).round();
  return '#${_two(r)}${_two(g)}${_two(b)}'.toUpperCase();
}

const List<int> kM3Tones = <int>[
  0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 99, 100,
];

/// 从种子色生成 13 档 tonal palette（确定性、纯 Dart 近似 HCT tone 映射）。
/// 如实标注：非 Google HCT 精确实现；系统壁纸动态取色需 Android 12+ 平台通道 + 真机。
Map<String, dynamic> buildTonalPalette(String seedHex) {
  Map<String, double> hsl;
  try {
    hsl = hexToHsl(seedHex);
  } catch (_) {
    return <String, dynamic>{'ok': false, 'error': 'invalid seed color'};
  }
  final tones = <String, String>{};
  for (final t in kM3Tones) {
    final light = t / 100.0;
    // 保留色相，饱和度随极端亮度略收敛，避免纯黑/纯白仍带高饱和。
    final sat = (hsl['s']! * (1.0 - 0.25 * (1 - light).abs()))
        .clamp(0.0, 1.0);
    tones['$t'] = hslToHex(hsl['h']!, sat, light);
  }
  return <String, dynamic>{
    'ok': true,
    'version': kCreationVersion,
    'seed': seedHex.toUpperCase(),
    'tones': tones,
    'tone_count': tones.length,
    'algorithm': 'hsl_tone_approximation',
    'hct_exact': false,
    'dynamic_from_wallpaper': false,
    'disclaimer':
        '纯 Dart 近似算法，非 Google HCT 精确实现；系统壁纸动态取色需 Android 12+ 平台通道 + 真机，本版不冒充已取色',
  };
}

/// 由 tonal palette 组装 Material 3 关键色角色（明/暗两套）。
Map<String, dynamic> buildM3ColorScheme(String seedHex, {bool dark = false}) {
  final palette = buildTonalPalette(seedHex);
  if (palette['ok'] != true) return palette;
  final t = palette['tones'] as Map<String, String>;
  return <String, dynamic>{
    'ok': true,
    'version': kCreationVersion,
    'seed': palette['seed'],
    'dark': dark,
    'roles': <String, String>{
      'primary': dark ? t['80']! : t['40']!,
      'onPrimary': dark ? t['20']! : t['100']!,
      'primaryContainer': dark ? t['30']! : t['90']!,
      'onPrimaryContainer': dark ? t['90']! : t['10']!,
      'surface': dark ? t['10']! : t['99']!,
      'onSurface': dark ? t['90']! : t['10']!,
    },
    'hct_exact': false,
    'dynamic_from_wallpaper': false,
  };
}
