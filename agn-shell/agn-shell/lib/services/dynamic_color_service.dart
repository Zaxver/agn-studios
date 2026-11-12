// v1.4.32 · Android 12+ 壁纸动态取色（前端侧，待真机测试）。
//
// 本文件只负责「取 seed + 组装 M3 角色」，不引入 webview_flutter 或任何
// 新依赖。真机行为（换壁纸后颜色是否变化）需用户在 Android 12+ 设备上测试；
// 构建环境能完整验证的是：回落路径、失败路径、hct_exact 如实标注、以及
// 与 v1.4.31 纯 Dart tonal palette 的接线。
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'package:agn_server/creation_software.dart' show buildM3ColorScheme;

class DynamicColorService {
  DynamicColorService({Future<Map<String, dynamic>?> Function()? probe})
      : _probe = probe ?? _platformProbe;

  static const MethodChannel _ch = MethodChannel('agn/dynamic_color');
  static const String kFallbackSeed = '#6750A4';

  final Future<Map<String, dynamic>?> Function() _probe;

  /// 返回结构化结果。`dynamic_from_wallpaper` 恒如实；取色失败一律回落，
  /// 绝不把回落结果标注成「已动态取色」。
  Future<Map<String, dynamic>> resolve({
    bool dark = false,
    String fallbackSeed = kFallbackSeed,
  }) async {
    Map<String, dynamic>? raw;
    String? probeError;
    try {
      raw = await _probe();
    } catch (e) {
      probeError = e.runtimeType.toString();
    }

    final r = raw;
    final primary = r?['primary_hex'];
    final available = r != null && r['available'] == true;
    final seed = available && primary is String ? primary : fallbackSeed;
    final scheme = buildM3ColorScheme(seed, dark: dark);

    return <String, dynamic>{
      'ok': scheme['ok'] == true,
      'dynamic_from_wallpaper': available,
      'hct_exact': false, // 纯 Dart HSL 近似，不是 Material HCT
      'seed': seed,
      'seed_source': available ? 'android.wallpaperColors' : 'static_fallback',
      'scheme': scheme,
      'dark': dark,
      'api_level': raw?['api_level'],
      'platform': Platform.isAndroid ? 'android' : 'other',
      'reason': available
          ? null
          : (raw?['reason'] ?? probeError ?? 'wallpaper_seed_unavailable'),
      'note': available
          ? '真机换壁纸后需重新调用 resolve()；未注册 OnColorsChangedListener'
          : '未取得壁纸色，已回落到静态 seed 的纯 Dart tonal palette',
    };
  }

  static Future<Map<String, dynamic>?> _platformProbe() async {
    if (!Platform.isAndroid) return null;
    final r = await _ch.invokeMethod<dynamic>('getWallpaperSeed');
    if (r is Map) return Map<String, dynamic>.from(r);
    return null;
  }
}
