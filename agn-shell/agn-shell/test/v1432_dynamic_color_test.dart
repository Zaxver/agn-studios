// v1.4.32 · Android 12+ 动态取色前端单测（注入 probe，不依赖真机）。
//
// 覆盖：真机取到色、真机取不到色、通道抛异常、非 Android、以及
// hct_exact 恒 false 的如实边界。真机上「换壁纸颜色是否真的变化」
// 不在本测试范围，见《待真机测试清单》。
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/dynamic_color_service.dart';

void main() {
  group('DynamicColorService', () {
    test('取到壁纸色：如实标注动态来源，scheme 由该 seed 组装', () async {
      final svc = DynamicColorService(
        probe: () async => <String, dynamic>{
          'available': true,
          'dynamic_from_wallpaper': true,
          'api_level': 34,
          'primary_hex': '#1B6EF3',
          'hct_exact': false,
        },
      );
      final r = await svc.resolve();
      expect(r['ok'], isTrue);
      expect(r['dynamic_from_wallpaper'], isTrue);
      expect(r['seed'], '#1B6EF3');
      expect(r['seed_source'], 'android.wallpaperColors');
      expect(r['hct_exact'], isFalse);
      final scheme = r['scheme'] as Map<String, dynamic>;
      expect(scheme['ok'], isTrue);
      expect((scheme['roles'] as Map).containsKey('primary'), isTrue);
    });

    test('取不到壁纸色：回落到静态 seed，绝不冒充动态取色', () async {
      final svc = DynamicColorService(
        probe: () async => <String, dynamic>{
          'available': false,
          'dynamic_from_wallpaper': false,
          'api_level': 34,
          'reason': 'wallpaper_colors_null',
        },
      );
      final r = await svc.resolve();
      expect(r['dynamic_from_wallpaper'], isFalse);
      expect(r['seed'], DynamicColorService.kFallbackSeed);
      expect(r['seed_source'], 'static_fallback');
      expect(r['reason'], 'wallpaper_colors_null');
      expect(r['hct_exact'], isFalse);
    });

    test('通道抛异常 / 返回 null：一律回落，不崩溃', () async {
      final a = DynamicColorService(probe: () async => throw StateError('x'));
      final b = DynamicColorService(probe: () async => null);
      for (final svc in <DynamicColorService>[a, b]) {
        final r = await svc.resolve();
        expect(r['dynamic_from_wallpaper'], isFalse);
        expect(r['seed'], DynamicColorService.kFallbackSeed);
        expect(r['ok'], isTrue);
        expect(r['hct_exact'], isFalse);
      }
    });

    test('dark 参数透传到 M3 角色组装', () async {
      final svc = DynamicColorService(probe: () async => null);
      final light = await svc.resolve(dark: false);
      final dark = await svc.resolve(dark: true);
      expect(light['dark'], isFalse);
      expect(dark['dark'], isTrue);
      final l = (light['scheme'] as Map)['roles'] as Map;
      final d = (dark['scheme'] as Map)['roles'] as Map;
      expect(l['primary'], isNot(d['primary']));
    });

    test('非法 seed 时 scheme 如实失败', () async {
      final svc = DynamicColorService(
        probe: () async => <String, dynamic>{
          'available': true,
          'primary_hex': 'not-a-color',
        },
      );
      final r = await svc.resolve();
      expect(r['ok'], isFalse);
      expect((r['scheme'] as Map)['ok'], isFalse);
    });
  });
}
