/// v4 审计批（第 106 批）：被杀恢复——中断检测 + 启动目的地 + last_conv_id
/// 本地记录。全部走纯 Dart（不依赖 Flutter widget 树）。
///
/// 覆盖：
/// - 中断判定三态（正常完成 / 最后一条 user 无回复 / 流式中断标记）
///   + 工具循环中断 + 无锚点回落正常
/// - 启动目的地判定（设置 + last_conv_id 两输入 → 首页 / 指定会话）
/// - ResumeStore 读写 round-trip（注入临时目录）
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/resume_service.dart';

Map<String, dynamic> msg(String role,
        {String content = 'x', bool interrupted = false, bool withTool = false}) =>
    <String, dynamic>{
      'role': role,
      'content': content,
      if (interrupted) 'interrupted': true,
      if (withTool) 'has_tool_calls': true,
    };

void main() {
  group('中断判定（正常完成 / 最后 user 无回复 / 流式中断）', () {
    test('T1: 正常完成（最后一条 assistant 无 interrupted 标记）→ 不中断', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: '你好'),
        msg('assistant', content: '你好，有什么可以帮你'),
      ]);
      expect(r.interrupted, isFalse);
      expect(r.reason, '');
      expect(r.anchorIndex, -1);
    });

    test('T2: 最后一条是 user（assistant 还没落库）→ 中断，锚点即该 user', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: '第一问'),
        msg('assistant', content: '第一答'),
        msg('user', content: '第二问'),
      ]);
      expect(r.interrupted, isTrue);
      expect(r.reason, 'pending_user');
      expect(r.anchorIndex, 2);
      expect(r.anchorText, '第二问');
    });

    test('T3: 最后一条 assistant 带 interrupted 标记 → 中断，锚点回退到其前 user', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: '写个函数'),
        msg('assistant', content: '半成品', interrupted: true),
      ]);
      expect(r.interrupted, isTrue);
      expect(r.reason, 'interrupted_assistant');
      expect(r.anchorIndex, 0);
      expect(r.anchorText, '写个函数');
    });

    test('T4: 工具循环中断（assistant 后跟 tool，无收尾）→ 中断', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: '查天气'),
        msg('assistant', content: ''),
        msg('tool', content: '{"temp":20}'),
      ]);
      expect(r.interrupted, isTrue);
      expect(r.reason, 'interrupted_assistant');
      expect(r.anchorIndex, 0);
    });

    test('T5: 空列表 → 不中断（没什么可续的）', () {
      final r = ResumeUi.detectInterrupt(const []);
      expect(r.interrupted, isFalse);
    });

    test('T6: 只有 assistant、前面无 user → 中断但无锚点，回落不打扰', () {
      final r = ResumeUi.detectInterrupt([
        msg('assistant', content: '孤立回复', interrupted: true),
      ]);
      expect(r.interrupted, isFalse);
      expect(r.anchorIndex, -1);
    });

    test('T7: 只有 tool 消息且无 user → 不中断', () {
      final r = ResumeUi.detectInterrupt([msg('tool', content: 'x')]);
      expect(r.interrupted, isFalse);
    });

    test('T8: role 缺失/异常 → 不臆测为中断', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: 'hi'),
        <String, dynamic>{'content': 'no-role'},
      ]);
      expect(r.interrupted, isFalse);
    });

    test('T9: 最后一个 user 是空内容 → 仍判定中断（由 UI 侧按空文案拦下弹窗）', () {
      final r = ResumeUi.detectInterrupt([msg('user', content: '')]);
      expect(r.interrupted, isTrue);
      expect(r.anchorText, '');
    });

    test('T10: 多轮对话中仅最后一轮中断 → 锚点取最后一个 user', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: 'A'),
        msg('assistant', content: 'a'),
        msg('user', content: 'B'),
        msg('assistant', content: 'b', interrupted: true),
      ]);
      expect(r.interrupted, isTrue);
      expect(r.anchorText, 'B');
      expect(r.anchorIndex, 2);
    });
  });

  group('启动目的地判定（设置 + last_conv_id → 首页 / 指定会话）', () {
    const ids = ['c-new', 'c-mid', 'c-old'];

    test('D1: 设置 home（缺省）→ 首页 = 列表首个（最近会话）', () {
      expect(ResumeUi.resolveStartupConv(null, 'c-mid', ids), 'c-new');
      expect(ResumeUi.resolveStartupConv('home', 'c-mid', ids), 'c-new');
    });

    test('D2: 设置 last + 记录命中 → 指定会话', () {
      expect(ResumeUi.resolveStartupConv('last', 'c-mid', ids), 'c-mid');
    });

    test('D3: 设置 last + 记录已删除/不存在 → 回落首页', () {
      expect(ResumeUi.resolveStartupConv('last', 'c-gone', ids), 'c-new');
    });

    test('D4: 设置 last + 记录为空 → 回落首页', () {
      expect(ResumeUi.resolveStartupConv('last', '', ids), 'c-new');
      expect(ResumeUi.resolveStartupConv('last', null, ids), 'c-new');
    });

    test('D5: 会话列表为空 → 空串（调用方保持新建态）', () {
      expect(ResumeUi.resolveStartupConv('last', 'c-mid', const []), '');
      expect(ResumeUi.resolveStartupConv('home', null, const []), '');
    });

    test('D6: 设置值乱写/大小写/空白 → 归一为 home（空白仍 trim 后识别 last）', () {
      expect(ResumeUi.resolveStartupConv('LAST', 'c-mid', ids), 'c-new');
      expect(ResumeUi.resolveStartupConv('  last  ', 'c-mid', ids), 'c-mid');
      expect(ResumeUi.resolveStartupConv('乱码', 'c-mid', ids), 'c-new');
      expect(ResumeUi.normalizeStartup(''), ResumeUi.home);
      expect(ResumeUi.normalizeStartup('last'), ResumeUi.lastSession);
    });

    test('D7: home / last 常量与设置写入值一致', () {
      expect(ResumeUi.home, 'home');
      expect(ResumeUi.lastSession, 'last');
    });
  });

  group('ResumeStore last_conv_id 读写（注入临时目录）', () {
    test('S1: save → load round-trip + 文件落盘', () async {
      final tmp = await Directory.systemTemp.createTemp('agn106_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });

      await ResumeStore.saveLastConvId('conv-abc');
      final f = File('${tmp.path}/agn_shell_resume.json');
      expect(f.existsSync(), isTrue);
      expect(f.readAsStringSync(), contains('conv-abc'));

      // 清缓存后重新读盘（真实启动路径）
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), 'conv-abc');
    });

    test('S2: 无文件 → 空串（不抛异常）', () async {
      final tmp = await Directory.systemTemp.createTemp('agn106b_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });
      expect(await ResumeStore.loadLastConvId(), '');
    });

    test('S3: 覆盖写入 + 空串清除记录', () async {
      final tmp = await Directory.systemTemp.createTemp('agn106c_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });

      await ResumeStore.saveLastConvId('c1');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), 'c1');

      await ResumeStore.saveLastConvId('c2');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), 'c2');

      await ResumeStore.saveLastConvId('');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), '');
    });

    test('S4: 文件内容损坏 → 空串（不抛异常）', () async {
      final tmp = await Directory.systemTemp.createTemp('agn106d_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });
      File('${tmp.path}/agn_shell_resume.json').writeAsStringSync('{not-json');
      expect(await ResumeStore.loadLastConvId(), '');
    });

    test('S5: id 带首尾空白 → 写入前 trim', () async {
      final tmp = await Directory.systemTemp.createTemp('agn106e_');
      addTearDown(() => tmp.delete(recursive: true));
      ResumeStore.debugResetCache();
      ResumeStore.docDirProvider = () => tmp.path;
      addTearDown(() {
        ResumeStore.docDirProvider = null;
        ResumeStore.debugResetCache();
      });
      await ResumeStore.saveLastConvId('  conv-x  ');
      ResumeStore.debugResetCache();
      expect(await ResumeStore.loadLastConvId(), 'conv-x');
    });
  });

  group('端到端组合：中断判定 → 续发锚点可用于 resend', () {
    test('E1: 中断锚点内容与消息列表中的 user 内容一致', () {
      final list = [
        msg('user', content: '生成一篇总结'),
        msg('assistant', content: '', interrupted: true),
      ];
      final r = ResumeUi.detectInterrupt(list);
      expect(r.interrupted, isTrue);
      expect(list[r.anchorIndex]['content'], r.anchorText);
      expect(r.anchorText.trim().isNotEmpty, isTrue);
    });

    test('E2: 启动目的地与中断判定互相独立（无中断时按设置进、不弹窗）', () {
      final r = ResumeUi.detectInterrupt([
        msg('user', content: 'q'),
        msg('assistant', content: 'a'),
      ]);
      expect(r.interrupted, isFalse);
      // 同一份设置仍生效
      expect(ResumeUi.resolveStartupConv('last', 'c-mid', ['c-new', 'c-mid']),
          'c-mid');
    });
  });
}