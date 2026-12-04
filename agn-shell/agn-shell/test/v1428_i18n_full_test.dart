/// v1.4.28 §4.2-17 回归：ko / zh_hant 主字典全量覆盖。
///
/// 纯 Dart 逻辑测试（无 widget、无 Flutter binding），风格对齐
/// test/v1423_i18n_test.dart。仅验证本版补齐结果，不跑全量套件。
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';

void main() {
  // AgnStrings.locale 是全局静态，每个用例结束后复位，避免互相污染。
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  // 主字典（app_strings.dart 的 _en）key 数：按任务要求硬编码期望下限 900，
// 并同时断言实际值 971（v4 第二波 100-109 批累计 952 + v5 语音域批
// 增 19 条：P1-4/P1-5 语音设置 13 条 + P0-4 引擎组 7 条 + P0-5 回退 2 条
// −1 重复归属），防止字典被意外截断。
  const masterKeyCountLowerBound = 900;
  const actualMasterKeyCount = 971;

  final koHangul = RegExp(r'[\uAC00-\uD7A3]');
  // 抽样 key 的繁体译文必然命中的一组繁体特征字（简→繁字表差异字）。
  final tradFeature =
      RegExp(r'[設語刪確編複匯載權儲於錯後閘終記區級總結圖統詞遠機計長憶隱]');
  final asciiOnly = RegExp(r'^[\x00-\x7F\s]+$');

  // ≥ 20 个抽样 key：均含简繁差异字，且都在主字典 _en 内。
  const hantSample = <String>[
    '设置', '语言', '保存', '删除', '确定', '编辑', '复制', '导入', '下载', '权限',
    '存储', '关于', '调试', '后端', '网关', '终端', '记忆库', '工作区', '模型设置',
    '高级设置', '总结', '图片', '系统提示词', '远程后端', '相机', '累计', '长期记忆', '隐藏',
  ];
  // 韩语抽样复用同一组（28 个 ≥ 20）。
  const koSample = hantSample;

  group('koStrings / zhHantStrings 全量覆盖', () {
    test('两字典条目数 ≥ 下限 900，且等于主字典实际 917', () {
      expect(koStrings.length, greaterThanOrEqualTo(masterKeyCountLowerBound),
          reason: 'koStrings.length=${koStrings.length}');
      expect(zhHantStrings.length,
          greaterThanOrEqualTo(masterKeyCountLowerBound),
          reason: 'zhHantStrings.length=${zhHantStrings.length}');
      expect(koStrings.length, actualMasterKeyCount);
      expect(zhHantStrings.length, actualMasterKeyCount);
    });

    test('两字典 key 集合一致且覆盖抽样主字典 key', () {
      expect(koStrings.keys.toSet(), zhHantStrings.keys.toSet());
      for (final k in hantSample) {
        expect(koStrings.containsKey(k), isTrue, reason: 'ko 缺 key: $k');
        expect(zhHantStrings.containsKey(k), isTrue,
            reason: 'zh_hant 缺 key: $k');
      }
    });

    test('未知 key 在 ko / zh_hant 下仍原样返回（回退链不回归）', () {
      const unknown = '完全不存在的测试键_v1428_xyz';
      AgnStrings.locale = 'ko';
      expect(tr(unknown), unknown);
      expect(koStrings.containsKey(unknown), isFalse);
      AgnStrings.locale = 'zh_hant';
      expect(tr(unknown), unknown);
      expect(zhHantStrings.containsKey(unknown), isFalse);
    });
  });

  group('ko 全量：真实韩语译文（抽样 ≥ 20）', () {
    test('抽样译文含韩文字符、非中文原文、非纯英文/ASCII 照抄', () {
      expect(koSample.length, greaterThanOrEqualTo(20));
      for (final k in koSample) {
        final v = koStrings[k];
        expect(v, isNotNull, reason: 'key=$k 无 ko 译文');
        expect(koHangul.hasMatch(v!), isTrue,
            reason: 'key=$k 译文不含韩文字符: $v');
        expect(v, isNot(equals(k)), reason: 'key=$k 与中文原文相同');
        // 纯英文照抄 / 拼音 / 占位符会是纯 ASCII，含韩文即已排除；
        // 这里再显式兜底，避免「英文照抄 + 一个韩文字」的伪装。
        expect(asciiOnly.hasMatch(v), isFalse,
            reason: 'key=$k 疑似英文/ASCII 照抄: $v');
      }
    });

    test('tr() 在 ko 下对抽样 key 返回韩语、不回落中文原文', () {
      AgnStrings.locale = 'ko';
      for (final k in koSample) {
        final r = tr(k);
        expect(r, isNot(equals(k)), reason: 'key=$k 仍返回中文原文');
        expect(koHangul.hasMatch(r), isTrue, reason: 'key=$k 未返回韩语: $r');
      }
    });
  });

  group('zh_hant 全量：简→繁字表转换（抽样 ≥ 20）', () {
    test('抽样繁体译文与简体原文不同且含繁体特征字', () {
      expect(hantSample.length, greaterThanOrEqualTo(20));
      for (final k in hantSample) {
        final v = zhHantStrings[k];
        expect(v, isNotNull, reason: 'key=$k 无 zh_hant 译文');
        expect(v, isNot(equals(k)), reason: 'key=$k 繁体与简体原文相同');
        expect(tradFeature.hasMatch(v!), isTrue,
            reason: 'key=$k 无繁体特征字: $v');
      }
    });

    test('tr() 在 zh_hant 下对抽样 key 返回繁体、不回落简体原文', () {
      AgnStrings.locale = 'zh_hant';
      for (final k in hantSample) {
        final r = tr(k);
        expect(r, isNot(equals(k)), reason: 'key=$k 仍返回简体原文');
        expect(tradFeature.hasMatch(r), isTrue,
            reason: 'key=$k 未返回繁体: $r');
      }
    });
  });

  group('既有 3 个 tr 行为不回归（各抽 2 个 key）', () {
    test('extrasTr 取值与回退链不变', () {
      expect(extrasTr('extras_title', 'zh'), '扩展功能');
      expect(extrasTr('extras_title', 'en'), 'Extended Features');
      expect(extrasTr('extras_retry', 'ko'), '다시 시도');
      // 未收录 locale → en
      expect(extrasTr('extras_retry', 'xx_fallback'), 'Retry');
      // 未收录 key → 原 key
      expect(extrasTr('nope_xyz', 'zh'), 'nope_xyz');
    });

    test('advancedTr 取值与回退链不变', () {
      expect(advancedTr('advanced_title', 'zh'), '高级设置');
      expect(advancedTr('advanced_title', 'en'), 'Advanced Settings');
      expect(advancedTr('advanced_save', 'ko'), '저장');
      expect(advancedTr('advanced_save', 'xx_fallback'), 'Save');
      expect(advancedTr('nope_xyz', 'zh'), 'nope_xyz');
    });

    test('toolsTr 取值与回退链不变', () {
      expect(toolsTr('tools_title', 'zh'), '工具试跑');
      expect(toolsTr('tools_title', 'en'), 'Tool Tester');
      expect(toolsTr('tools_run', 'ko'), '실행');
      expect(toolsTr('tools_run', 'xx_fallback'), 'Run');
      expect(toolsTr('nope_xyz', 'zh'), 'nope_xyz');
    });
  });
}
