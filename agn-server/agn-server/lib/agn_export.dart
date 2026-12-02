// v4 需求清单八章（第 104 批）：数据导出与导入——AGN 自有格式（.agn.json）。
//
// 断点：AGN 此前的「导出」链路有三条且各有残缺——
//  ① POST /api/migrate/export（R2 批）：只导会话，且只导 RikkaHub/Operit 两家；
//  ② 前端 AgnApi.exportAllData：前端自己拼（拉 config+conversations 再裁剪），
//     且走 GET /api/config 会把 config 原样全量带走（含云同步凭据明文！）；
//  ③ /api/sync/run 云备份：format 'agn-backup'，但只在同步目标可达时产生。
// 本批落地 AGN 自有格式的**服务端权威导出/导入**：单 JSON 文件（.agn.json），
// 数据范围 = 会话（含消息/元数据 meta/goal_state/group）+ 记忆 + 非敏感配置。
//
// 敏感过滤（铁律）：导出前必须剔除——
//  - config['extras'].sync / config['extras'].backup：云同步目标含
//    username/password/secretKey 明文（SyncTarget.toSecretMap 形态落库）；
//  - config['gateway'].auth_token：网关鉴权令牌；
//  - store.keys / vault：API Key 池与加密盐**根本不在导出范围内**
//    （本函数不触碰这两个数据源，配置树内亦无引用）。
//
// 纯 Dart、零 IO 依赖；REST 接线在 api_extras.dart（GET /api/export +
// POST /api/import），可离线完整验证。
library;

/// AGN 自有导出格式标识。
const String kAgnExportFormat = 'agn-export';

/// AGN 自有导出格式版本（schema 变更时递增；导入方拒绝更高版本）。
const int kAgnExportVersion = 1;

/// 导出文件默认扩展名（前端保存文件名用）。
const String kAgnExportExt = 'agn.json';

/// 深拷贝 JSON 可序列化结构（导出/导入均不改原 Store 内存）。
dynamic _deepCopy(dynamic v) {
  if (v is Map) {
    final out = <String, dynamic>{};
    v.forEach((k, val) => out[k.toString()] = _deepCopy(val));
    return out;
  }
  if (v is List) return v.map(_deepCopy).toList();
  return v;
}

/// 敏感配置键黑名单：命中即整段剔除（不做「保留结构但置空」——置空串仍是
/// 结构漂移，且留空键容易诱导用户误以为已迁移凭据）。
///
/// - extras.sync / extras.backup：云同步目标与备份计划（SyncTarget 明文凭据）
/// - gateway.auth_token：网关鉴权令牌
const Map<String, List<String>> kSensitiveConfigPaths = {
  'extras': ['sync', 'backup'],
  'gateway': ['auth_token'],
};

/// 导出前过滤敏感配置段（返回**深拷贝**，原 store.config 不动）。
Map<String, dynamic> sanitizeConfigForExport(Map<String, dynamic> config) {
  final out = _deepCopy(config) as Map<String, dynamic>;
  for (final e in kSensitiveConfigPaths.entries) {
    final section = out[e.key];
    if (section is! Map) continue;
    for (final k in e.value) {
      section.remove(k);
    }
    // 空段不保留（extras 只剩空壳时整体删去，避免误导）
    if (section.isEmpty) out.remove(e.key);
  }
  return out;
}

/// 检测导出产物中是否残留敏感键（测试断言 + REST 自检用；返回命中路径）。
List<String> findSensitiveLeaks(Map<String, dynamic> export) {
  final leaks = <String>[];
  final cfg = export['config'];
  if (cfg is Map) {
    for (final e in kSensitiveConfigPaths.entries) {
      final section = cfg[e.key];
      if (section is! Map) continue;
      for (final k in e.value) {
        if (section.containsKey(k)) leaks.add('config.${e.key}.$k');
      }
    }
  }
  if (export['keys'] != null) leaks.add('keys');
  if (export['vault'] != null) leaks.add('vault');
  return leaks;
}

/// 导出会话条目白名单字段：AGN 会话是开放 Map（fork/附件/分支快照等
/// 运行时字段随消息走），整体拷贝即忠实；这里只做**顶层结构保障**——
/// id/title/messages 缺失的残缺会话跳过（不伪造骨架），其余字段全量保留
/// （meta/goal_state/group/attachments 等按现有数据结构如实导出）。
Map<String, dynamic>? exportConversation(Map<String, dynamic> conv) {
  final id = (conv['id'] ?? '').toString();
  final msgs = conv['messages'];
  if (id.isEmpty || msgs is! List) return null;
  return _deepCopy(conv) as Map<String, dynamic>;
}

/// AGN 自有格式导出（服务端权威全量导出）。
///
/// 入参直接取 Store 内存态（conversations/memories/config）；
/// keys/vault 绝不触碰（不导 API Key 明文，也不导加密盐——导入端
/// Key 池由用户自行重建，盐随各端数据文件各自生成）。
Map<String, dynamic> buildAgnExport({
  required List<Map<String, dynamic>> conversations,
  required List<Map<String, dynamic>> memories,
  required Map<String, dynamic> config,
  List<Map<String, dynamic>> personas = const [],
  String? nowIso,
}) {
  final exportedConvs = <Map<String, dynamic>>[];
  var skipped = 0;
  for (final c in conversations) {
    final e = exportConversation(c);
    if (e == null) {
      skipped++;
      continue;
    }
    exportedConvs.add(e);
  }
  return <String, dynamic>{
    'format': kAgnExportFormat,
    'version': kAgnExportVersion,
    'exported_at': nowIso ?? DateTime.now().toIso8601String(),
    'conversations': exportedConvs,
    'memories': _deepCopy(memories),
    // v5 P1-26：角色卡段（此前缺失——设置页有勾选框但导出实体里没有）。
    'personas': _deepCopy(personas),
    'config': sanitizeConfigForExport(config),
    if (skipped > 0) 'skipped_conversations': skipped,
    // 明示敏感数据边界（恢复端与用户可读）
    'note': '不含 API Key / vault / 云同步凭据 / 网关鉴权令牌；'
        '恢复后请在设置中重新配置凭据',
  };
}

/// AGN 自有格式导入结果。
class AgnImportResult {
  final bool ok;
  final String? error;
  final int conversationsImported;
  final int conversationsSkipped;
  final int memoriesImported;
  final int personasImported;
  final int personasSkipped;
  final bool configMerged;
  const AgnImportResult({
    required this.ok,
    this.error,
    this.conversationsImported = 0,
    this.conversationsSkipped = 0,
    this.memoriesImported = 0,
    this.personasImported = 0,
    this.personasSkipped = 0,
    this.configMerged = false,
  });
}

/// 校验 AGN 自有格式头部：format / version。
/// 失败返回中文错误（REST 直接 400 回显；不伪造成功）。
String? validateAgnExport(Map<String, dynamic> data) {
  final format = (data['format'] ?? '').toString();
  if (format != kAgnExportFormat) {
    return "format != 'agn-export'（不认识的导出格式：'$format'）";
  }
  final v = data['version'];
  if (v is! int || v < 1) {
    return 'version 非法（须为正整数，实际为 ${data['version'].runtimeType}）';
  }
  if (v > kAgnExportVersion) {
    return '导出文件版本 v$v 高于当前支持的 v$kAgnExportVersion（请升级应用）';
  }
  return null;
}

/// AGN 自有格式导入（校验 → 会话按 id 去重跳过 → 记忆/配置合并）。
///
/// **事务式语义**（与 _restoreLocalBackup 快照回滚先例同构）：入参回调
/// [commit] 由 REST 层传入真正的落库函数；本函数先把全部待写入数据解析/
/// 去重/校验完毕，**只在最后一步**调用 commit 一次性写入——commit 之前的
/// 任何校验失败（格式错/结构错）都不会产生部分写入。commit 自身抛异常时
/// 由调用方回滚（快照在 REST 层打，纯函数层不碰 Store）。
///
/// 去重策略（汇报口径：跳过已存在）：同 id 会话跳过不合并——合并历史消息
/// 需逐条 diff 语义（时间戳/分支快照冲突无权威解），跳过是最不破坏数据的
/// 选择；skipped 计数如实上报。
AgnImportResult importAgnExport(
  Map<String, dynamic> data, {
  required void Function({
    required List<Map<String, dynamic>> conversations,
    required List<Map<String, dynamic>> memories,
    required Map<String, dynamic> config,
    List<Map<String, dynamic>> personas,
  }) commit,
  Iterable<String> existingConversationIds = const [],
  Iterable<String> existingPersonaIds0 = const [],
}) {
  final err = validateAgnExport(data);
  if (err != null) return AgnImportResult(ok: false, error: err);

  // —— 会话段：逐条校验 + 按 id 去重（跳过已存在）——
  final existing =
      existingConversationIds.whereType<String>().toSet();
  final rawConvs = data['conversations'];
  if (rawConvs is! List) {
    return AgnImportResult(ok: false, error: 'conversations 应为数组，实际为 ${rawConvs.runtimeType}');
  }
  final convs = <Map<String, dynamic>>[];
  var skipped = 0;
  for (var i = 0; i < rawConvs.length; i++) {
    final rc = rawConvs[i];
    if (rc is! Map) {
      return AgnImportResult(
          ok: false, error: 'conversations[$i] 应为对象，实际为 ${rc.runtimeType}');
    }
    final id = (rc['id'] ?? '').toString();
    final msgs = rc['messages'];
    if (id.isEmpty || msgs is! List) {
      return AgnImportResult(
          ok: false,
          error: 'conversations[$i]（id=$id）缺少 id / messages 字段');
    }
    if (existing.contains(id)) {
      skipped++;
      continue;
    }
    existing.add(id); // 同一文件内重复 id 也按去重处理
    convs.add(_deepCopy(rc) as Map<String, dynamic>);
  }

  // —— 记忆段 ——
  final rawMemories = data['memories'];
  if (rawMemories is! List) {
    return AgnImportResult(ok: false, error: 'memories 应为数组，实际为 ${rawMemories.runtimeType}');
  }
  final memories = <Map<String, dynamic>>[];
  for (var i = 0; i < rawMemories.length; i++) {
    final rm = rawMemories[i];
    if (rm is! Map) {
      return AgnImportResult(
          ok: false, error: 'memories[$i] 应为对象，实际为 ${rm.runtimeType}');
    }
    memories.add(_deepCopy(rm) as Map<String, dynamic>);
  }
  // —— 角色卡段（v5 P1-26；旧版导出文件无此段 → 空列表，零回归）——
  /// 既有角色卡 id 集（按 id 去重——同 id 不重复导入）。
  final existingPersonaIds = existingPersonaIds0.toSet();
  final rawPersonas = data['personas'];
  if (rawPersonas != null && rawPersonas is! List) {
    return AgnImportResult(ok: false, error: 'personas 应为数组，实际为 ${rawPersonas.runtimeType}');
  }
  final personas = <Map<String, dynamic>>[];
  var personasSkipped = 0;
  if (rawPersonas is List) {
    for (var i = 0; i < rawPersonas.length; i++) {
      final rp = rawPersonas[i];
      if (rp is! Map) {
        return AgnImportResult(
            ok: false, error: 'personas[$i] 应为对象，实际为 ${rp.runtimeType}');
      }
      final pid = (rp['id'] ?? '').toString();
      if (existingPersonaIds.contains(pid)) {
        personasSkipped++;
        continue;
      }
      existingPersonaIds.add(pid); // 同一文件内重复 id 也按去重处理
      personas.add(_deepCopy(rp) as Map<String, dynamic>);
    }
  }

  // —— 配置段：深合并（导入配置只覆盖导出文件中出现的键）——
  final rawConfig = data['config'];
  if (rawConfig != null && rawConfig is! Map) {
    return AgnImportResult(ok: false, error: 'config 应为对象，实际为 ${rawConfig.runtimeType}');
  }
  final config =
      rawConfig == null ? <String, dynamic>{} : _deepCopy(rawConfig) as Map<String, dynamic>;

  // —— 全部校验通过，一次性提交（事务式：无部分写入）——
  commit(conversations: convs, memories: memories, config: config, personas: personas);
  return AgnImportResult(
    ok: true,
    conversationsImported: convs.length,
    conversationsSkipped: skipped,
    memoriesImported: memories.length,
    personasImported: personas.length,
    personasSkipped: personasSkipped,
    configMerged: config.isNotEmpty,
  );
}

/// 配置深合并（与 Api._mergeInto / _applyThemePreset 同构：只覆盖同名键、
/// 保留未提及子键）——供 REST 层 commit 回调用。
void mergeConfigInto(Map<String, dynamic> base, Map<String, dynamic> patch) {
  patch.forEach((k, v) {
    if (v is Map && base[k] is Map) {
      mergeConfigInto(base[k] as Map<String, dynamic>, Map<String, dynamic>.from(v));
    } else {
      base[k] = v;
    }
  });
}
