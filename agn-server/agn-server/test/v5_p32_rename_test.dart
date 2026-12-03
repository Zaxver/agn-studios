// v5 审计批：P2-32 引擎页「命令执行」命名修正。
//
// 审计判定：引擎页②区名「命令执行」名不副实——本区实际是工具测试器
// （POST /api/tools/run，19 个只读工具），不执行 shell 命令；后端
// /api/terminal（真 shell 执行）属于终端页域，未接引擎页。任务书二选一
// （接真执行通道 / 改命名），本批选择「改命名」：
//   ② 区标题 →「工具试跑（Agent 工具调用，只读工具集）」；
//   页面说明 → 引擎页（Agent 循环 / 工具试跑 / 引擎参数）；
//   保留 POST /api/tools/run 直连（真实端点，语义诚实）。
// 源码级断言（读 lib/web_ui_tab_engine.dart），与 batch108 模式一致。
library;
import 'dart:io';
import 'package:test/test.dart';

void main() {
  final src = File('lib/web_ui_tab_engine.dart').readAsStringSync();

  group('P2-32 命令执行改名工具试跑', () {
    test('② 区标题为「工具试跑」并注明只读工具集', () {
      expect(src.contains('② 工具试跑（Agent 工具调用，只读工具集）'),
          isTrue);
    });
    test('页面总说明不再称「命令执行」', () {
      expect(src.contains('引擎页（Agent 循环 / 工具试跑 / 引擎参数）'),
          isTrue);
      expect(src.contains('引擎页（Agent 循环 / 命令执行 / 引擎参数）'),
          isFalse);
    });
    test('执行按钮仍直连真实端点 /api/tools/run', () {
      expect(src.contains('POST /api/tools/run'), isTrue);
    });
    test('审计注释标注 P2-32 决策', () {
      expect(src.contains('P2-32'), isTrue);
      expect(src.contains('名不副实'), isTrue);
    });
  });
}