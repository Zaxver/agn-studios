/// v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1 回归。
/// 覆盖：挂载位白名单/风险分级/设置四型 schema/PluginSettingsGate
/// 必填门/PluginScriptStore 存取与摘要核对/pluginInvoke 七步执行链
/// （权限门→设置门→脚本定位→摘要核对→注入→jsEval→归一化）。
/// 全部为纯逻辑 + 注入式桩测试，不依赖网络、不写文件。
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:agn_server/plugin_runtime.dart';

Map<String, dynamic> _manifest({
  String name = 'demo_pkg',
  List<String> tools = const ['hello'],
  List<String> permissions = const [],
  Map<String, dynamic>? settings,
  List<String> mounts = const ['panel'],
  String risk = 'low',
  Map<String, String>? scripts,
}) {
  return <String, dynamic>{
    'name': name,
    'version': '1.0.0',
    'tools': tools,
    if (permissions.isNotEmpty) 'permissions': permissions,
    if (settings != null) 'settings': settings,
    if (mounts.isNotEmpty) 'mounts': mounts,
    'risk': risk,
    if (scripts != null)
      'scripts': <String, dynamic>{for (final e in scripts.entries) e.key: e.value},
  };
}

Map<String, dynamic> _settingItem(
  String key, {
  String type = 'text',
  bool required = false,
  String? label,
  List<String>? options,
  dynamic defaultValue,
}) {
  return <String, dynamic>{
    'key': key,
    'type': type,
    if (required) 'required': true,
    if (label != null) 'label': label,
    if (options != null) 'options': options,
    if (defaultValue != null) 'default': defaultValue,
  };
}

void main() {
  // -------------------------------------------------------------------------
  group('normalizePluginMounts / normalizePluginRisk', () {
    test('T1 挂载位白名单：合法保留、非法剔除', () {
      final r = normalizePluginMounts(
          ['panel', 'capsule', 'not_a_mount', 'statusbar']);
      final items = r['mounts'] as List;
      expect(items.length, 3);
      expect(items, containsAll(['panel', 'capsule', 'statusbar']));
      expect(r['pending'], <String>['capsule', 'statusbar']);
    });

    test('T2 挂载位非字符串元素剔除', () {
      final r = normalizePluginMounts(['panel', 42, null, true]);
      final items = r['mounts'] as List;
      expect(items, ['panel']);
    });

    test('T3 风险分级：缺省 medium、非法值回落 medium', () {
      expect(normalizePluginRisk('low'), 'low');
      expect(normalizePluginRisk('high'), 'high');
      expect(normalizePluginRisk(<String, dynamic>{}), 'medium');
      expect(normalizePluginRisk('extreme'), 'medium');
      expect(normalizePluginRisk(null), 'medium');
    });
  });

  // -------------------------------------------------------------------------
  group('parsePluginSettings / PluginSettingsGate', () {
    test('T4 四型设置合法解析（toggle/select/text/number）', () {
      final r = parsePluginSettings([
        
          _settingItem('a', type: 'toggle', defaultValue: false),
          _settingItem('b', type: 'select',
              options: ['x', 'y'], defaultValue: 'x'),
          _settingItem('c', type: 'text', label: '文本'),
          _settingItem('d', type: 'number', defaultValue: 42),
        ],
      );
      final items = r['items'] as List<PluginSettingItem>;
      expect(items.length, 4);
      expect(items[0].type, 'toggle');
      expect(items[1].options, ['x', 'y']);
      expect(items[2].label, '文本');
      expect(items[3].def, 42);
      expect(r['warnings'], isEmpty);
    });

    test('T5 非法设置类型剔除、select 空选项剔除、required 门', () {
      final r = parsePluginSettings([
        
          _settingItem('a', type: 'textarea'), // 非法类型
          _settingItem('b', type: 'select', options: []), // 空 options 剔除
          _settingItem('c', type: 'text', required: true),
        ],
      );
      final items = r['items'] as List<PluginSettingItem>;
      expect(items.length, 1);
      expect(items[0].key, 'c');
      final warnings = r['warnings'] as List;
      expect(warnings.length, 2);
      final gate = PluginSettingsGate(items);
      final notCfg = gate.checkConfigured(<String, dynamic>{});
      expect(notCfg['ok'], false);
      expect(notCfg['missing'], ['c']);
      final ok = gate.checkConfigured(<String, dynamic>{'c': '值'});
      expect(ok['ok'], true);
    });

    test('T6 normalizeValues 类型归一化 + 白名单校验', () {
      final List<PluginSettingItem> items = [
        const PluginSettingItem(key: 'a', type: 'toggle', required: false, def: true),
        const PluginSettingItem(key: 'b', type: 'number', required: false),
        const PluginSettingItem(key: 'c', type: 'select', required: false, options: ['x', 'y']),
      ];
      final gate = PluginSettingsGate(items);
      final r = gate.normalizeValues(<String, dynamic>{
        'a': 'true',           // 字符串 'true' → bool true
        'b': '12',             // 字符串数字 → num 12
        'c': 'z',              // 不在 options → 剔除 + 报错
        'd': '未知键',          // 不在 items → 跳过（不报错）
      });
      final vals = r['values'] as Map<String, dynamic>;
      final errs = r['errors'] as List;
      expect(vals['a'], isTrue);
      expect(vals['b'], 12);
      expect(vals.containsKey('c'), isFalse);
      expect(vals.containsKey('d'), isFalse);
      expect(errs.length, 1);
      expect((errs[0] as String).contains('c'), isTrue);
    });

    test('T7 normalizeValues 不回填 default（缺省只进 schema 展示层）', () {
      final List<PluginSettingItem> items = [
        const PluginSettingItem(key: 'a', type: 'toggle', required: false, def: true),
      ];
      final gate = PluginSettingsGate(items);
      final r = gate.normalizeValues(<String, dynamic>{});
      expect((r['values'] as Map).isEmpty, isTrue);
      expect(r['errors'], isEmpty);
      // def 只在 toJson 展示层出现，保存时不注入。
      expect(items[0].toJson()['default'], isTrue);
    });
  });

  // -------------------------------------------------------------------------
  group('PluginScriptStore', () {
    test('T8 putPackage / scriptOf / verifyIntegrity 往返', () {
      var extras = <String, dynamic>{};
      extras = PluginScriptStore.putPackage(
          extras, 'p', <String, String>{'hello': 'return "hi";'});
      expect(PluginScriptStore.scriptOf(extras, 'p', 'hello'), 'return "hi";');
      expect(PluginScriptStore.verifyIntegrity(extras, 'p', 'hello', 'return "hi";'), isTrue);
      // 篡改源码 → 摘要不一致
      expect(PluginScriptStore.verifyIntegrity(extras, 'p', 'hello', 'return "pwned";'), isFalse);
      expect(PluginScriptStore.scriptOf(extras, 'p', 'nope'), isNull);
    });

    test('T9 removePackage 清理', () {
      var extras = <String, dynamic>{};
      extras = PluginScriptStore.putPackage(
          extras, 'p', <String, String>{'hello': '1'});
      extras = PluginScriptStore.removePackage(extras, 'p');
      expect(PluginScriptStore.scriptOf(extras, 'p', 'hello'), isNull);
    });
  });

  // -------------------------------------------------------------------------
  group('pluginInvoke 执行链', () {
    // 桩 jsEval：断言注入形态并回传 {success, output}。
    Map<String, dynamic> _stub(Map<String, dynamic> args) {
      return <String, dynamic>{'success': true, 'output': 'ok'};
    }

    Future<Map<String, dynamic>> _invoke(
      Map<String, dynamic> extras, {
      Set<String> granted = const {},
      Set<String> requiredPerms = const {},
      List<PluginSettingItem> settingsItems = const [],
      required PluginJsEvalBridge jsEval,
      String tool = 'hello',
    }) {
      return pluginInvoke(
        pkg: 'demo_pkg',
        tool: tool,
        args: <String, dynamic>{'who': 'world'},
        extras: extras,
        granted: granted,
        requiredPerms: requiredPerms,
        settingsItems: settingsItems,
        jsEval: jsEval,
      );
    }

    test('T10 全链成功：jsEval 收到注入后的 code（settings/args 全局预置）', () async {
      final List<PluginSettingItem> items = [
        const PluginSettingItem(key: 'greeting', type: 'text', required: true),
      ];
      final extras = PluginScriptStore.putPackage(<String, dynamic>{},
          'demo_pkg', <String, String>{'hello': 'return __pluginSettings.greeting;'});
      extras['plugin_settings'] = <String, dynamic>{
        'demo_pkg': <String, dynamic>{'greeting': '你好'},
      };
      Map<String, dynamic>? seen;
      final r = await _invoke(extras,
          settingsItems: items,
          jsEval: (a) async {
            seen = a;
            return <String, dynamic>{'success': true, 'output': '你好'};
          });
      expect(r['ok'], isTrue);
      expect(r['result'], '你好');
      expect(r['stage'], 'done');
      expect(r['package'], 'demo_pkg');
      expect(r['tool'], 'hello');
      final code = seen!['code'] as String;
      expect(code.contains('var __pluginSettings = '), isTrue);
      expect(code.contains('"greeting":"你好"'), isTrue);
      expect(code.contains('var __pluginArgs = '), isTrue);
      expect(code.contains('"who":"world"'), isTrue);
      expect(seen!['sandbox'], 'tools');
      expect(code.endsWith('return __pluginSettings.greeting;'), isTrue);
    });

    test('T11 权限门：声明权限未授予 → permission_gate 拒绝', () async {
      var called = false;
      final r = await _invoke(<String, dynamic>{},
          requiredPerms: {'file_read'},
          granted: {},
          jsEval: (a) async {
            called = true;
            return <String, dynamic>{'success': true, 'output': ''};
          });
      expect(r['ok'], isFalse);
      expect(r['stage'], 'permission_gate');
      expect(called, isFalse);
    });

    test('T12 设置门：required 未配置 → settings_gate 拒绝', () async {
      var called = false;
      final List<PluginSettingItem> items = [
        const PluginSettingItem(key: 'token', type: 'text', required: true),
      ];
      final r = await _invoke(<String, dynamic>{},
          settingsItems: items,
          jsEval: (a) async {
            called = true;
            return <String, dynamic>{'success': true, 'output': ''};
          });
      expect(r['ok'], isFalse);
      expect(r['stage'], 'settings_gate');
      expect((r['error'] as String).contains('token'), isTrue);
      expect(called, isFalse);
    });

    test('T13 脚本定位失败 → script_lookup', () async {
      var called = false;
      final r = await _invoke(<String, dynamic>{},
          jsEval: (a) async {
            called = true;
            return <String, dynamic>{'success': true, 'output': ''};
          });
      expect(r['ok'], isFalse);
      expect(r['stage'], 'script_lookup');
      expect(called, false);
    });

    test('T14 摘要核对失败（篡改）→ integrity_check', () async {
      var called = false;
      final extras = PluginScriptStore.putPackage(<String, dynamic>{},
          'demo_pkg', <String, String>{'hello': 'return "a";'});
      // 篡改已登记脚本
      (extras['plugin_scripts']['demo_pkg']['hello']
              as Map<String, dynamic>)['source'] = 'return "b";';
      final r = await _invoke(extras,
          jsEval: (a) async {
            called = true;
            return <String, dynamic>{'success': true, 'output': ''};
          });
      expect(r['ok'], isFalse);
      expect(r['stage'], 'integrity_check');
      expect(called, false);
    });

    test('T15 jsEval 桥失败（前端未连接）→ js_eval 如实失败', () async {
      final extras = PluginScriptStore.putPackage(<String, dynamic>{},
          'demo_pkg', <String, String>{'hello': 'return "a";'});
      final r = await _invoke(extras,
          jsEval: (a) async =>
              <String, dynamic>{'success': false, 'output': '原生桥接不可用'},
          );
      expect(r['ok'], isFalse);
      expect(r['stage'], 'js_eval');
      expect(r['error'], '原生桥接不可用');
    });

    test('T16 jsEval 桥异常 → 插件执行桥异常', () async {
      final extras = PluginScriptStore.putPackage(<String, dynamic>{},
          'demo_pkg', <String, String>{'hello': 'return "a";'});
      final r = await _invoke(extras, jsEval: (a) async {
        throw Exception('桥炸了');
      });
      expect(r['ok'], isFalse);
      expect(r['stage'], 'js_eval');
      expect((r['error'] as String).contains('桥炸了'), isTrue);
    });

    test('T17 settings 值注入与参数注入同时生效', () async {
      final List<PluginSettingItem> items = [
        const PluginSettingItem(key: 'name', type: 'text', required: true),
      ];
      final extras = PluginScriptStore.putPackage(<String, dynamic>{},
          'demo_pkg', <String, String>{'hello': 'return __pluginArgs.who;'});
      extras['plugin_settings'] = <String, dynamic>{
        'demo_pkg': <String, dynamic>{'name': 'Atri'},
      };
      final r = await _invoke(extras,
          settingsItems: items,
          jsEval: (a) async {
            final code = a['code'] as String;
            // 桩：校验 settings 与 args 两组注入同时出现在同一 code。
            final hasSettings = code.contains('"name":"Atri"');
            final hasArgs = code.contains('"who":"world"');
            return <String, dynamic>{
              'success': hasSettings && hasArgs,
              'output': hasSettings && hasArgs ? '双注入OK' : '注入缺失',
            };
          });
      expect(r['ok'], isTrue);
      expect(r['result'], '双注入OK');
    });
  });
}
