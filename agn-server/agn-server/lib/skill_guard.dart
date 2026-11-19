// v1.4.33 · P1-10：活跃 Skill 的执行期门控（进程内存态）。
//
// 断点（Latest-check.md §3.5）：skill_md.dart 解析了 `allowed-tools`，
// 但 llm.dart 全文没有消费——「解析了没人用」。load_skill 只返回一段正文
// 字符串，没有工具裁剪、没有角色绑定、没有 scripts 声明的状态。
//
// 本文件提供：加载时角色绑定校验、执行期 allowed-tools 裁剪、脱敏状态。
// 铁律：
//  - 默认未激活 → 既有全量工具行为逐字不变（G4 别修坏）；
//  - 裁剪只收紧、绝不放大；被裁剪的工具如实返回未执行说明，不静默失败；
//  - scripts/ 只登记声明，真执行需 QuickJS JNI / 真机（P1-11 边界），
//    本层恒标注 scripts_executed:false，绝不冒充已运行。
library;

import 'skill_md.dart'
    show
        SkillDoc,
        parseSkillAllowedTools,
        parseSkillRoles,
        parseSkillScripts,
        skillAllowsTool,
        skillMatchesRole;

class ActiveSkillGuard {
  SkillDoc? _doc;
  String? _role;
  bool _active = false;

  bool get isActive => _active;
  SkillDoc? get doc => _doc;

  /// 激活技能。角色绑定不匹配时如实拒绝，且不改变现有激活状态。
  Map<String, dynamic> activate(SkillDoc doc, {String? role}) {
    if (!skillMatchesRole(doc, role)) {
      return <String, dynamic>{
        'ok': false,
        'bound': false,
        'reason': '角色绑定不匹配：技能限定 '
            '${parseSkillRoles(doc).join(' / ')}，当前角色为 ${role ?? '(未指定)'}',
      };
    }
    _doc = doc;
    _role = role;
    _active = true;
    _scriptsExecuted = false;
    return <String, dynamic>{
      'ok': true,
      'bound': true,
      'name': doc.name,
      'allowed_tools': parseSkillAllowedTools(doc),
      'roles': parseSkillRoles(doc),
      'scripts': parseSkillScripts(doc),
      'scripts_executed': false,
      'role': _role,
    };
  }

  void clear() {
    _doc = null;
    _role = null;
    _active = false;
    _scriptsExecuted = false;
  }

  /// 审计 2026-11 §二.2：run_skill_script 成功执行后翻转状态
  ///（status() / load_skill 端如实回显 scripts_executed:true）。
  bool _scriptsExecuted = false;
  bool get scriptsExecuted => _scriptsExecuted;
  void markScriptExecuted() => _scriptsExecuted = true;

  /// 工具执行前门控；返回 null 表示放行，非 null 为如实拒绝结果。
  /// `load_skill` / `unload_skill` / `run_skill_script` 恒放行
  ///（否则技能无法切换 / 卸载 / 执行自己的脚本）。
  Map<String, dynamic>? denial(String tool) {
    if (!_active) return null;
    final d = _doc;
    if (d == null) return null;
    if (tool == 'load_skill' ||
        tool == 'unload_skill' ||
        tool == 'run_skill_script') {
      return null;
    }
    if (skillAllowsTool(d, tool)) return null;
    return <String, dynamic>{
      'success': false,
      'output': '工具「$tool」不在已加载技能「${d.name}」的 allowed-tools '
          '白名单内，本次执行被裁剪（未执行）。请在 SKILL.md 的 '
          'allowed-tools 中声明该工具，或调用 unload_skill 卸载后再试。',
      'skill_guard': true,
    };
  }

  /// 脱敏状态（只回显声明，不含正文；scripts_executed 如实反映）。
  Map<String, dynamic> status() {
    final d = _doc;
    return <String, dynamic>{
      'active': _active,
      'name': d?.name ?? '',
      'role': _role,
      'allowed_tools': d == null
          ? <String>[]
          : parseSkillAllowedTools(d),
      'roles': d == null ? <String>[] : parseSkillRoles(d),
      'scripts': d == null ? <String>[] : parseSkillScripts(d),
      'scripts_executed': _scriptsExecuted,
      'note': _scriptsExecuted
          ? 'scripts/ 已通过 run_skill_script 受控执行'
          : 'scripts/ 仅登记声明；未执行（可用 run_skill_script 受控执行）',
    };
  }
}

/// 全局单例：load_skill 写入、_runTool 读取，同一 AOT isolate 共享。
final ActiveSkillGuard activeSkillGuard = ActiveSkillGuard();
