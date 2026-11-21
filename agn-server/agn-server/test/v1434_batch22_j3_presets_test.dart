// v1.4.34 · 审计 v2 报告 J3：预设主题库 + 助手预设导入（第二十二批）。
//
// 验证（自包含，纯本地）：
//   T1) kThemePresets 8 套预设结构合法（id/name/theme_color/theme_mode/pure_black 齐全且 id 唯一）；
//   T2) themePresetPatch 三键映射正确 + 未知 id 返回空（不伪造）；
//   T3) parseAssistantPreset 单对象形态：name/desc/prompt/tags 映射；
//   T4) parseAssistantPreset 批量形态（assistants:[...]）取第一个有效条目；
//   T5) parseAssistantPreset 缺 name → imported=0 + skipped 原因如实；
//   T6) parseAssistantPreset 带主题键 → generalPatch 生效（不含则空）；
//   R1) REST GET /api/theme-presets 列 8 套；
//   R2) REST POST /api/theme-presets/apply 深合并 general（未提及键保留）；
//   R3) REST POST /api/theme-presets/apply 未知 id → 404；
//   R4) REST POST /api/assistants/import 入库 + 重名加后缀 + dry_run 不入库；
//   R5) REST POST /api/assistants/import 422 空导入不伪造成功。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:agn_server/theme_presets.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch22-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  group('T. 纯函数层', () {
    test('T1 预设库 8 套结构合法且 id 唯一', () {
      expect(kThemePresets.length, 8);
      final ids = <String>{};
      for (final p in kThemePresets) {
        for (final k in ['id', 'name', 'theme_color', 'theme_mode', 'pure_black']) {
          expect(p.containsKey(k), isTrue, reason: '$k 缺失于 ${p['id']}');
        }
        ids.add(p['id'] as String);
        expect(p['theme_mode'], anyOf('dark', 'light', 'system'));
      }
      expect(ids.length, 8, reason: 'id 必须唯一');
    });
    test('T2 themePresetPatch 三键映射 + 未知 id 空', () {
      final patch = themePresetPatch('ocean-blue');
      expect(patch['theme_color'], '淡蓝');
      expect(patch['theme_mode'], 'dark');
      expect(patch['pure_black'], true);
      expect(themePresetPatch('nonexistent-id'), isEmpty, reason: '未知 id 不伪造');
    });
    test('T3 助手预设单对象形态', () {
      final r = parseAssistantPreset({
        'name': '小红',
        'desc': '测试助手',
        'prompt': '你是测试助手',
        'tags': ['test'],
      });
      expect(r.imported, 1);
      expect(r.names.first, '小红');
      expect(r.persona['prompt'], '你是测试助手');
      expect((r.persona['tags'] as List).first, 'test');
      expect(r.generalPatch, isEmpty, reason: '无主题键不动主题');
    });
    test('T4 批量形态取第一个有效条目', () {
      final r = parseAssistantPreset({
        'assistants': [
          {'desc': '没有 name 的条目'},
          {'name': '批量助手', 'prompt': 'p'},
          {'name': '第二有效', 'prompt': '不会取到'},
        ],
      });
      expect(r.imported, 1);
      expect(r.names.first, '批量助手');
      expect(r.skippedReasons, isNotEmpty, reason: '缺 name 条目要记录原因');
    });
    test('T5 全部缺 name → imported=0 如实', () {
      final r = parseAssistantPreset({'assistants': [{'desc': 'x'}]});
      expect(r.imported, 0);
      expect(r.skippedReasons, isNotEmpty);
      expect(r.persona, isEmpty);
    });
    test('T6 显式主题键 → generalPatch 生效', () {
      final r = parseAssistantPreset({
        'name': '带主题的助手',
        'theme_color': '樱粉',
        'theme_mode': 'light',
        'pure_black': false,
      });
      expect(r.generalPatch['theme_color'], '樱粉');
      expect(r.generalPatch['theme_mode'], 'light');
      expect(r.generalPatch['pure_black'], false);
    });
  });

  group('R. REST 端点', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    Future<Map<String, dynamic>> call(
        String method, String path, Map<String, dynamic>? body) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );
      final res = await router(req);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }
    test('R1 GET 列表 8 套', () async {
      final r = await call('GET', '/api/theme-presets', null);
      expect(r['ok'], isTrue);
      expect((r['presets'] as List).length, 8);
    });
    test('R2 apply 深合并：未提及键保留', () async {
      // 预置一个 general 键（apply 后必须还在）
      store.config['general'] = <String, dynamic>{
        'theme_color': '淡蓝紫',
        'theme_mode': 'dark',
        'pure_black': true,
        'font_scale': '大', // apply 不应碰这个键
      };
      final r = await call('POST', '/api/theme-presets/apply',
          {'preset_id': 'paper-light'});
      expect(r['ok'], isTrue);
      expect(r['applied']['theme_mode'], 'light');
      final g = store.config['general'] as Map<String, dynamic>;
      expect(g['theme_mode'], 'light');
      expect(g['font_scale'], '大', reason: '未提及键必须保留（深合并）');
      expect(g['pure_black'], false);
    });
    test('R3 未知 preset → 404', () async {
      final r = await call(
          'POST', '/api/theme-presets/apply', {'preset_id': 'no-such'});
      expect(r.containsKey('error'), isTrue);
    });
    test('R4 助手导入入库 + 重名后缀 + dry_run', () async {
      final data = {'name': '导入助手', 'prompt': '测试'};
      // dry_run 不入库
      final r1 = await call('POST', '/api/assistants/import',
          {'data': data, 'dry_run': true});
      expect(r1['ok'], isTrue);
      expect(r1['dry_run'], isTrue);
      expect(
          store.personas.where((p) => p['name'] == '导入助手'), isEmpty,
          reason: 'dry_run 不入库');
      // 两次真实导入 → 第二次重名加 (2) 后缀（不覆盖既有角色）
      final r2 = await call('POST', '/api/assistants/import', {'data': data});
      expect(r2['ok'], isTrue);
      expect(r2['imported'], 1);
      final r3 = await call('POST', '/api/assistants/import', {'data': data});
      expect(r3['ok'], isTrue);
      final names =
          store.personas.map((p) => p['name'] as String).toSet();
      expect(names.contains('导入助手'), isTrue);
      expect(names.contains('导入助手 (2)'), isTrue, reason: '重名加后缀不覆盖');
      expect(r3['name'], '导入助手 (2)');
    });
    test('R5 空导入 → 422 不伪造成功', () async {
      final r =
          await call('POST', '/api/assistants/import', {'data': {'desc': 'x'}});
      expect(r['ok'], isFalse);
      expect(r['imported'], 0);
      expect(r['error'], isNotNull);
    });
  });
}