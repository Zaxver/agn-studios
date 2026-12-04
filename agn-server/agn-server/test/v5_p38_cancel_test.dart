// v5 审计批：P2-38 引擎页取消按钮。
//
// 审计判定：Agent 循环区只能看不能停——活动生成任务无取消入口，
// 后端 POST /api/parallel/cancel {conversation_id}（api_v1430.dart）
// 现成未接。本批接线：活动会话每行加「取消」按钮 → cancelEngineTask()
// → POST /api/parallel/cancel → 成功刷新循环状态 / 失败如实提示。
// 源码级断言（读 lib/web_ui_tab_engine.dart），与 batch108 模式一致。
library;
import 'dart:io';
import 'package:test/test.dart';

void main() {
  final src = File('lib/web_ui_tab_engine.dart').readAsStringSync();

  group('P2-38 取消按钮接线', () {
    test('活动会话行含取消按钮（cancelEngineTask onclick）', () {
      expect(src.contains('cancelEngineTask('), isTrue);
      expect(src.contains('>取消</button>'), isTrue);
    });
    test('cancelEngineTask 调 POST /api/parallel/cancel', () {
      expect(src.contains('"/api/parallel/cancel"'), isTrue);
      expect(src.contains('conversation_id:cid'), isTrue);
    });
    test('取消成功后刷新循环状态（loadEngineAgentLoop）', () {
      expect(
          src.contains('if((d&&d.ok)===true){ loadEngineAgentLoop(); }'),
          isTrue);
    });
    test('失败路径如实提示（不吞错误）', () {
      expect(src.contains('取消失败'), isTrue);
      expect(src.contains('catch(function(e){ alert('), isTrue);
    });
    test('审计注释标注 P2-38', () {
      expect(src.contains('P2-38'), isTrue);
    });
  });
}