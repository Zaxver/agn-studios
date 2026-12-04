// v5 P2-19 前端侧：软压缩三参数 UI（soft_threshold_pct 滑条 +
// compress_model 模型下拉 + summary_max_tokens 滑条）回归。
// 全链路打真实 agn-server（TestBackend）：设置页导航进「上下文和总结」
// 子页 → 三控件渲染 → patch 真实落库回读。
// 测试模式与 shell_e2e_test.dart / v5_s6_annual_report_ui_test.dart 一致。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/screens/settings_screen.dart';
import 'helpers/test_backend.dart';

/// 等真实 IO（本地回环 HTTP）完成：runAsync 跳出 FakeAsync 消耗真实时间。
Future<void> settleReal(WidgetTester t, [int ms = 400]) async {
  await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await t.pumpAndSettle();
  for (var i = 0; i < 3; i++) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)));
    await t.pumpAndSettle();
  }
}

void main() {
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  group('P2-19 配置真实落库（API 契约）', () {
    test('A1 soft_threshold_pct / compress_model / summary_max_tokens 落库回读', () async {
      final api = AgnApi();
      // 三参数一并 patch（与 UI patch 调用同构）
      final ok = await api.patchConfig({
        'agent': {
          'auto_compress': {
            'soft_threshold_pct': 45,
            'compress_model': 'test-sum-model',
            'summary_max_tokens': 1024,
          }
        }
      });
      expect(ok, isTrue);
      final cfg = await api.getConfig();
      final agent = (cfg['agent'] ?? <String, dynamic>{}) as Map;
      final ac =
          (agent['auto_compress'] ?? <String, dynamic>{}) as Map;
      expect(ac['soft_threshold_pct'], 45, reason: '软阈值应真实落库');
      expect(ac['compress_model'], 'test-sum-model', reason: '摘要模型应真实落库');
      expect(ac['summary_max_tokens'], 1024, reason: '摘要最大长度应真实落库');
      // compress_model 清空 = 恢复默认（随当前对话模型）
      final ok2 = await api.patchConfig({
        'agent': {
          'auto_compress': {'compress_model': ''}
        }
      });
      expect(ok2, isTrue);
      final cfg2 = await api.getConfig();
      final ac2 = (((cfg2['agent'] ?? {}) as Map)['auto_compress'] ?? {})
          as Map;
      expect((ac2['compress_model'] ?? '').toString(), '',
          reason: '清空后应回空串（默认）');
      // 清理：恢复默认值，避免污染后续测试
      await api.patchConfig({
        'agent': {
          'auto_compress': {
            'soft_threshold_pct': 50,
            'summary_max_tokens': 700,
          }
        }
      });
    });
  });

  group('P2-19 设置页 UI（真实后端）', () {
    testWidgets('W1 上下文和总结页：三参数控件渲染', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SettingsScreen(api: api),
      ));
      await settleReal(t);
      // Agent tab → 上下文和总结
      await t.tap(find.text('Agent'));
      await settleReal(t);
      await t.tap(find.text('上下文和总结'));
      await settleReal(t);
      // v5 P2-19：软压缩三参数控件全部渲染（摘要最大长度在列表更深处，
      // 懒加载下需滚动到可视区）
      expect(find.text('软压缩阈值（占模型上下文）'), findsOneWidget,
          reason: '软压缩阈值滑条标签缺失');
      expect(find.text('压缩摘要模型'), findsOneWidget,
          reason: '压缩摘要模型下拉标签缺失');
      await t.scrollUntilVisible(find.text('摘要最大长度'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('摘要最大长度'), findsOneWidget,
          reason: '摘要最大长度滑条标签缺失');
      // 默认选项存在（空 = 随当前对话模型）
      expect(find.text('默认（随当前对话模型）'), findsWidgets,
          reason: '模型下拉默认选项缺失');
      // 软压缩说明文案存在
      expect(find.textContaining('超过软阈值先用 AI 生成摘要'), findsOneWidget,
          reason: '软压缩说明缺失');
      // 既有滑条零回归（压缩阈值/保留最近仍在）
      expect(find.text('压缩时保留最近'), findsOneWidget);
    });

    testWidgets('W2 自定义 compress_model 时下拉附加展示', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      // 预置一个不在模型列表里的自定义值
      await api.patchConfig({
        'agent': {
          'auto_compress': {'compress_model': 'p219-custom-model'}
        }
      });
      await t.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SettingsScreen(api: api),
      ));
      await settleReal(t);
      await t.tap(find.text('Agent'));
      await settleReal(t);
      await t.tap(find.text('上下文和总结'));
      await settleReal(t);
      // 当前值不在模型列表 → 附加展示，下拉初始应显示自定义值
      // （DropdownButtonFormField initialValue = current；先滚到下拉区）
      await t.scrollUntilVisible(find.text('压缩摘要模型'), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('p219-custom-model'), findsWidgets,
          reason: '自定义模型值应附加展示为选中项');
      // 清理：恢复默认
      await api.patchConfig({
        'agent': {
          'auto_compress': {'compress_model': ''}
        }
      });
    });
  });
}
