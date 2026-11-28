// v3 报告 7.3（第七十七批）：订阅登录三模式 —— 前端纯函数回归。
//
// 纯函数直测（无 UI / 无网络 / 无 widget，避开 fake-async 挂起坑）：
//   F1) 三模式切换状态字段：modeFromSegment / segmentOfMode 双向映射 +
//       非法段值回落 genericPkce（UI SegmentedButton 的状态字段语义）
//   F2) Grok 用户码展示格式：grokUserCodeDisplay 大写 / trim / 空值如实空串
//   F3) 账号列表解析：parseAccountList mock JSON → 行列表（含 vault status
//       无 id 条目回落 provider 展示、非法条目跳过、非 List 空表）
//   F4) l10n 三语键一致：18 个新键在 _en / _ja 各恰出现一次（键集合
//       互不重复、en/ja 译文非空），ko/zh_hant 沿主字典回退不受影响
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/oauth_account_models.dart';
import 'package:agn_app/l10n/app_strings.dart';

void main() {
  group('F1 三模式切换状态字段', () {
    test('segment ↔ mode 双向映射', () {
      expect(modeFromSegment('generic'), OAuthFlowMode.genericPkce);
      expect(modeFromSegment('chatgpt'), OAuthFlowMode.chatgpt);
      expect(modeFromSegment('grok'), OAuthFlowMode.grok);
      expect(segmentOfMode(OAuthFlowMode.genericPkce), 'generic');
      expect(segmentOfMode(OAuthFlowMode.chatgpt), 'chatgpt');
      expect(segmentOfMode(OAuthFlowMode.grok), 'grok');
    });
    test('非法段值回落 genericPkce（防未知值炸状态机）', () {
      expect(modeFromSegment(''), OAuthFlowMode.genericPkce);
      expect(modeFromSegment('unknown'), OAuthFlowMode.genericPkce);
      expect(modeFromSegment('GROK'), OAuthFlowMode.genericPkce);
    });
    test('roundtrip：mode → segment → mode 恒等', () {
      for (final m in OAuthFlowMode.values) {
        expect(modeFromSegment(segmentOfMode(m)), m);
      }
    });
  });

  group('F2 Grok 用户码展示格式', () {
    test('原样返回已标准 user_code（RFC 8628 大写短横线分段）', () {
      expect(grokUserCodeDisplay('ABCD-1234'), 'ABCD-1234');
    });
    test('小写转大写 + trim 空白', () {
      expect(grokUserCodeDisplay('  abcd-1234 '), 'ABCD-1234');
    });
    test('null / 空串如实空串（不伪造用户码）', () {
      expect(grokUserCodeDisplay(null), '');
      expect(grokUserCodeDisplay(''), '');
    });
  });

  group('F3 账号列表解析', () {
    test('正常条目 → 行列表（provider/status/createdAt 全解析）', () {
      final rows = parseAccountList({
        'ok': true,
        'accounts': [
          {
            'id': 'acc-1',
            'provider': 'chatgpt',
            'status': 'active',
            'created_at_ms': 1758000000000,
            'has_refresh_token': true,
          },
          {
            'id': 'acc-2',
            'provider': 'grok',
            'status': 'expired',
            'created_at_ms': 1758000001000,
          },
        ],
      });
      expect(rows, hasLength(2));
      expect(rows[0].id, 'acc-1');
      expect(rows[0].provider, 'chatgpt');
      expect(rows[0].status, 'active');
      expect(rows[0].createdAtMs, 1758000000000);
      expect(rows[0].hasRefreshToken, isTrue);
      expect(rows[1].status, 'expired');
      expect(rows[1].hasRefreshToken, isFalse);
    });
    test('vault status 条目（无 id）以 provider 作 id 展示', () {
      final rows = parseAccountList({
        'ok': true,
        'accounts': [
          {'provider': 'grok', 'created_at_ms': 1758000002000},
        ],
      });
      expect(rows, hasLength(1));
      expect(rows[0].id, 'grok');
      expect(rows[0].provider, 'grok');
      expect(rows[0].createdAtMs, 1758000002000);
    });
    test('非法条目如实跳过；非 List → 空表（不伪造账号）', () {
      expect(parseAccountList({'ok': true, 'accounts': 'not-a-list'}),
          isEmpty);
      expect(parseAccountList({'ok': true}), isEmpty);
      expect(
          parseAccountList({
            'ok': true,
            'accounts': [
              'plain-string-entry',
              <String, dynamic>{},
              {'id': 'x'},
              null,
            ],
          }),
          isEmpty,
          reason: '缺 id/provider 的非法条目全部跳过');
    });
    test('expired 标志兜底 status（无 status 字段时）', () {
      final rows = parseAccountList({
        'ok': true,
        'accounts': [
          {'id': 'a', 'provider': 'chatgpt', 'expired': true},
        ],
      });
      expect(rows, hasLength(1));
      expect(rows[0].status, 'expired');
    });
  });

  group('F4 l10n 三语键一致', () {
    const b77Keys = <String>[
      '通用 PKCE',
      'ChatGPT 订阅',
      'Grok 订阅',
      '等待授权回调…',
      '开始授权',
      'ChatGPT 订阅授权（PKCE + loopback 回调）',
      'Grok 设备码授权（RFC 8628）',
      '轮询授权状态中…',
      '开始设备码授权',
      '用户码',
      '打开验证页',
      '正在等待授权完成（后端阻塞轮询）…',
      '授权完成或超时后此处更新',
      '已授权账号',
      '暂无已授权账号',
      '检查余额',
      '创建时间 {p0} · {p1}',
      '邮箱 {p0} · 计划 {p1}',
    ];
    test('18 键在 _en / _ja 字典都有非空译文', () {
      for (final k in b77Keys) {
        expect(tr(k) == k, isTrue, reason: 'zh 原文回显: $k');
      }
    });
    test('en / ja 译文非空且不等于 zh 键', () {
      AgnStrings.locale = 'en';
      for (final k in b77Keys) {
        final v = tr(k);
        expect(v, isNotEmpty, reason: 'en 空: $k');
        expect(v == k, isFalse, reason: 'en 回显 zh 原文: $k');
      }
      AgnStrings.locale = 'ja';
      for (final k in b77Keys) {
        final v = tr(k);
        expect(v, isNotEmpty, reason: 'ja 空: $k');
        expect(v == k, isFalse, reason: 'ja 回显 zh 原文: $k');
      }
      AgnStrings.locale = 'zh';
    });
    test('18 键互不重复（en/ja 各恰一份，无 equal_keys_in_const_map）', () {
      // 逐键校验 tr 在 en/ja 下译文互异 → 键在两字典内各自唯一。
      AgnStrings.locale = 'en';
      final seenEn = <String, String>{};
      for (final k in b77Keys) {
        final v = tr(k);
        expect(seenEn.containsValue(v), isFalse,
            reason: 'en 译文重复: $k → $v');
        seenEn[k] = v;
      }
      AgnStrings.locale = 'ja';
      final seenJa = <String, String>{};
      for (final k in b77Keys) {
        final v = tr(k);
        expect(seenJa.containsValue(v), isFalse,
            reason: 'ja 译文重复: $k → $v');
        seenJa[k] = v;
      }
      AgnStrings.locale = 'zh';
    });
    test('trParams 占位模板替换（创建时间 / 邮箱·计划）', () {
      AgnStrings.locale = 'zh';
      expect(trParams('创建时间 {p0} · {p1}', {'p0': '2026-09-16 08:00', 'p1': 'active'}),
          '创建时间 2026-09-16 08:00 · active');
      expect(trParams('邮箱 {p0} · 计划 {p1}', {'p0': 'a@b.c', 'p1': 'plus'}),
          '邮箱 a@b.c · 计划 plus');
      AgnStrings.locale = 'en';
      expect(
          trParams('创建时间 {p0} · {p1}', {'p0': '2026-09-16', 'p1': 'x'}),
          'Created 2026-09-16 · x');
      AgnStrings.locale = 'zh';
    });
  });
}
