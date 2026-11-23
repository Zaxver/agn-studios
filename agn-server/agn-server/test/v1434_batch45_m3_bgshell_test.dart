// v1.4.34 审计 M3（第四十五批）：后台 Shell 测试。
//
// M1：3 个新工具 schema 注册（deviceToolSchemas 含 shell_background/
//     shell_output/shell_kill，required 字段齐备）
// M2：描述含并发上限/轮询语义引导（AI 知道何时用后台 shell、
//     用 shell_output 轮询）
// M3：工具名全局唯一、shell_ 前缀族隔离（不与既有工具冲突）
library;
import 'package:agn_server/device_tool_schemas.dart';
import 'package:test/test.dart';

void main() {
  final schemas = deviceToolSchemas();

  test('M1 三个新工具 schema 注册', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names,
        containsAll(['shell_background', 'shell_output', 'shell_kill']));
    // required 字段齐备
    final bg = schemas
        .firstWhere((s) => s['function']['name'] == 'shell_background');
    expect(bg['function']['parameters']['required'], ['command']);
    // workdir 可选（不在 required 里）
    expect(bg['function']['parameters']['required'],
        isNot(contains('workdir')));
    expect(
        bg['function']['parameters']['properties'].containsKey('workdir'),
        isTrue,
        reason: 'workdir 应作为可选参数存在');

    final out = schemas
        .firstWhere((s) => s['function']['name'] == 'shell_output');
    expect(out['function']['parameters']['required'], ['id']);
    // cursor 可选
    expect(out['function']['parameters']['required'],
        isNot(contains('cursor')));

    final kill =
        schemas.firstWhere((s) => s['function']['name'] == 'shell_kill');
    expect(kill['function']['parameters']['required'], ['id']);
  });

  test('M2 工具描述含长任务/轮询语义引导', () {
    final bg = schemas
        .firstWhere((s) => s['function']['name'] == 'shell_background');
    final desc = bg['function']['description'] as String;
    expect(desc.contains('不阻塞'), isTrue, reason: '应说明立即返回不阻塞');
    expect(desc.contains('shell_output'), isTrue, reason: '应引导轮询输出');
    expect(desc.contains('4 个并发'), isTrue, reason: '应说明并发上限');

    final out = schemas
        .firstWhere((s) => s['function']['name'] == 'shell_output');
    final outDesc = out['function']['description'] as String;
    expect(outDesc.contains('cursor'), isTrue, reason: '应说明增量游标语义');
    expect(outDesc.contains('running'), isTrue, reason: '应说明 running 状态');

    final kill =
        schemas.firstWhere((s) => s['function']['name'] == 'shell_kill');
    expect((kill['function']['description'] as String).contains('终止'), isTrue,
        reason: '应说明终止语义');
  });

  test('M3 工具名唯一 + shell_ 前缀族隔离', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names.toSet().length, names.length,
        reason: 'deviceToolSchemas 内不重复');
    // shell_ 前缀族恰好 4 个（M3 三件套 + C1 部分 shell_input，第五十一批）
    expect(names.where((n) => n.startsWith('shell_')).length, 4);
    // terminal 是 llm.dart 独立注册的既有同步工具（不走 deviceToolSchemas），
    // shell_ 前缀族与它命名空间天然隔离，不存在冲突
    expect(names.where((n) => n == 'terminal').length, 0,
        reason: 'terminal 不在 deviceToolSchemas（llm.dart 独立注册）');
  });
}
