// v5 审计批：P2-37 'last' 新对话模型策略真记忆。
//
// 审计判定：general.new_chat_model = 'last'（缺省）时冷启动
// _selectedModel 为空 → 一律 models.first（首个启用模型），「沿上次」
// 名不副实——没有任何「上次模型」数据源。
// 本批接线：
//   ResumeStore 加 last_model_id 字段（与 last_conv_id 同文件、
//   读合并/写合并——旧 saveLastConvId 整 map 覆盖，两字段会互相清零，
//   一并修为 _persist 双字段合并写）；
//   main_screen _loadData：'last' 分支回读 loadLastModelId，命中则用
//   上次模型（模型已删/无记录 → models.first 零回归）；
//   选模型点按处 saveLastModelId 记录。
// 真单测：docDirProvider 注入临时目录做读写 round-trip。
@Timeout(Duration(seconds: 240))
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/resume_service.dart';

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-p37-');
    ResumeStore.docDirProvider = () => tmp.path;
    ResumeStore.debugResetCache();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
    ResumeStore.docDirProvider = null;
    ResumeStore.debugResetCache();
  });

  group('P2-37 ResumeStore last_model_id', () {
    test('无记录 → 空串', () async {
      expect(await ResumeStore.loadLastModelId(), '');
    });
    test('save → load round-trip', () async {
      await ResumeStore.saveLastModelId('kimi-k2');
      expect(await ResumeStore.loadLastModelId(), 'kimi-k2');
    });
    test('跨缓存重读盘（debugResetCache 后从文件恢复）', () async {
      await ResumeStore.saveLastModelId('glm-4.6');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastModelId(), 'glm-4.6');
    });
    test('两字段共存：写 last_model_id 不清 last_conv_id（合并持久化）',
        () async {
      await ResumeStore.saveLastConvId('conv-1');
      await ResumeStore.saveLastModelId('m-1');
      // 模拟重启：清缓存重读盘
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), 'conv-1');
      expect(await ResumeStore.loadLastModelId(), 'm-1');
      // 再写会话 id 不清模型 id
      await ResumeStore.saveLastConvId('conv-2');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastModelId(), 'm-1');
    });
    test('空串清除记录', () async {
      await ResumeStore.saveLastModelId('m-1');
      await ResumeStore.saveLastModelId('');
      expect(await ResumeStore.loadLastModelId(), '');
    });
    test('历史文件（只有 last_conv_id）读取零回归', () async {
      File('${tmp.path}/agn_shell_resume.json')
          .writeAsStringSync('{"last_conv_id": "conv-old"}');
      expect(await ResumeStore.loadLastConvId(), 'conv-old');
      expect(await ResumeStore.loadLastModelId(), '');
    });
  });

  group('P2-37 main_screen 接线（源码断言）', () {
    test("_loadData 'last' 分支回读 loadLastModelId", () {
      final src = File('lib/screens/main_screen.dart').readAsStringSync();
      expect(src.contains('ResumeStore.loadLastModelId()'), isTrue);
      expect(src.contains('ResumeStore.saveLastModelId('), isTrue);
    });
  });
}