/// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理。
///
/// 定位：Patch = 修改 AGN 应用**本体**（与 12-B 插件协议并行不合并——
/// 插件管应用内挂载，Patch 管应用本体修改）。
///
/// 本批为**纯框架**（当前无可用包、无公开渠道，不进插件市场不提供获取
/// 途径）：包格式定义 + 校验器 + 导入/激活/删除管理 + 执行引擎（断点
/// 续跑）+ 事件流。
///
/// ─── 包格式 spec ───
/// AGN patch 包 = ZIP 文件，内含一个 `manifest.json`：
/// ```json
/// {
///   "id": "demo-patch",
///   "name": "演示补丁",
///   "version": "1.0.0",
///   "description": "……",
///   "steps": [
///     {"id": "s1", "name": "第一步", "action": "noop", "target": ""}
///   ]
/// }
/// ```
/// - 必填：id / name / version / steps（steps 非空）；
/// - 每个 step 必填：id / name / action；action 枚举 v1 仅 'noop'
///   （占位——真实应用修改动作无可用包支撑，如实定义框架动作位，
///   未来版本在此枚举扩充，manifest 校验与执行引擎同步收紧）；
/// - target 可选字符串，描述动作作用对象（v1 noop 不消费）；
/// - 其余 zip 内文件（如 payload/）允许存在，v1 校验不展开（无动作
///   消费它们）；manifest 缺失 / 损坏 / 校验不过 → 导入明确报错。
///
/// ─── 存储 ───
/// 落盘 `dataDir/patches/<id>.zip`（原包保留，可重装/审计）+ 磁盘上每个包
/// 的 manifest 直接从 zip 读出（单一事实源，不另存冗余副本）。
///
/// ─── 断点续跑 ───
/// 执行状态落 `dataDir/patches/patch_state.json`（单一文件，多包串行执行
/// 语义）：{id, status, current_step, completed_steps, updated_at}。
/// 启动时发现有 status='running' 的未完成 patch → 续跑（从 current_step
/// 起继续，已完成步骤不再重跑）。退出/崩溃后下次启动继续直到完成——
/// 这就是防中断（断点续跑）机制。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ziparc;
import 'package:crypto/crypto.dart' as crypto;

import 'store.dart';

/// action 枚举 v1 白名单。
/// - noop：占位动作（成功执行且无副作用，单步进度即时 1.0）。
/// - write_file：把包内 payload 文件落盘到应用数据目录（真实副作用）。
///   target = 包内文件名（zip 条目名），content 字段可选直接内联内容；
///   v5 审计 P0-13：首个真实动作——此前整条流水线是带全套 UI 的空壳。
/// - delete_file：删除应用数据目录下既有文件。target = 数据目录内相对路径。
/// - restore_backup：回滚——把 write_file/delete_file 执行前的原文件
///   从备份恢复（undo 日志驱动）。manifest 正向步骤用不到它，预留给
///   回滚语义（P2-30 依赖）与运维包。
const List<String> kPatchActionsV1 = ['noop', 'write_file', 'delete_file', 'restore_backup'];

/// manifest 校验结果：ok=false 时 [error] 带明确错误信息（绝不模糊）。
class PatchManifestCheck {
  final bool ok;
  final String? error;
  const PatchManifestCheck._(this.ok, this.error);
  const PatchManifestCheck.valid() : this._(true, null);
  const PatchManifestCheck.invalid(String error) : this._(false, error);
}

/// manifest 纯函数校验器（不碰文件系统）。
PatchManifestCheck validatePatchManifest(dynamic manifest) {
  if (manifest is! Map) {
    return const PatchManifestCheck.invalid('manifest 不是 JSON 对象');
  }
  final m = manifest;
  for (final key in const ['id', 'name', 'version']) {
    final v = m[key];
    if (v is! String || v.trim().isEmpty) {
      return PatchManifestCheck.invalid(
          'manifest 缺少必填字段「$key」（或值为空字符串）');
    }
  }
  final id = (m['id'] as String).trim();
  if (id.contains('/') || id.contains('\\') || id.contains('..')) {
    return const PatchManifestCheck.invalid(
        'manifest.id 含非法路径字符（/ \\ ..）');
  }
  final steps = m['steps'];
  if (steps is! List || steps.isEmpty) {
    return const PatchManifestCheck.invalid(
        'manifest.steps 缺失或为空列表（至少 1 个步骤）');
  }
  for (var i = 0; i < steps.length; i++) {
    final s = steps[i];
    if (s is! Map) {
      return PatchManifestCheck.invalid('steps[$i] 不是 JSON 对象');
    }
    for (final key in const ['id', 'name']) {
      final v = s[key];
      if (v is! String || v.trim().isEmpty) {
        return PatchManifestCheck.invalid(
            'steps[$i].$key 缺失或为空字符串');
      }
    }
    final action = (s['action'] ?? '').toString();
    if (!kPatchActionsV1.contains(action)) {
      return PatchManifestCheck.invalid(
          'steps[$i].action「$action」未知（v1 仅支持：${kPatchActionsV1.join('/')}）');
    }
  }
  return const PatchManifestCheck.valid();
}

/// 从 zip 字节中解出 manifest（兼容包根 / 唯一顶层目录两种布局）。
/// zip 损坏 / 无 manifest.json / manifest 不是 JSON → null（由调用方
/// 转成明确错误，不伪造）。
Map<String, dynamic>? parsePatchZipManifest(Uint8List zipBytes) {
  late ziparc.Archive archive;
  try {
    archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
  } catch (_) {
    return null;
  }
  // 兼容「包根」与「唯一顶层目录/」两种布局：优先根 manifest.json，
  // 找不到再放宽到任意路径下唯一的 manifest.json。
  ziparc.ArchiveFile? root;
  ziparc.ArchiveFile? nested;
  for (final f in archive.files) {
    if (f.isFile != true) continue;
    final name = f.name.replaceAll('\\', '/');
    if (name == 'manifest.json') {
      root = f;
      break;
    }
    if (name.toLowerCase().endsWith('/manifest.json') ||
        name.toLowerCase().endsWith('manifest.json')) {
      nested ??= f;
    }
  }
  final f = root ?? nested;
  if (f == null) return null;
  try {
    final decoded = jsonDecode(utf8.decode(f.content as List<int>));
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// ─── 执行进度纯函数 ───
/// 总进度 = 完成 steps / 全部 steps（0.0~1.0）。
double patchTotalProgress(int completedSteps, int totalSteps) {
  if (totalSteps <= 0) return 0;
  if (completedSteps >= totalSteps) return 1;
  if (completedSteps <= 0) return 0;
  return completedSteps / totalSteps;
}

/// 单步进度：write/delete/restore 落盘即原子完成（无字节级中间进度，
/// 完成 1.0）；未知动作防御性 0（不会出现在已校验包中——导入时校验拦截）。
double patchStepProgress(String action, {int? bytesDone, int? bytesTotal}) {
  switch (action) {
    case 'noop':
    case 'write_file':
    case 'delete_file':
    case 'restore_backup':
      return 1.0;
    default:
      return 0;
  }
}

/// 执行事件流事件（onEvent 回调参数）。
/// - phase=start：一轮执行开始（可能是全新执行或断点续跑）
/// - phase=step：单步执行中/完成（progress 为单步进度）
/// - phase=done：全部步骤完成
/// - phase=resume：断点续跑（id 与 start 同帧发出，resumed=true）
class PatchEvent {
  final String phase; // start / step / done
  final String id;
  final int stepIndex; // 0-based
  final int totalSteps;
  final String stepName;
  final double progress; // 单步进度
  final bool resumed; // 本轮是否为断点续跑
  const PatchEvent({
    required this.phase,
    required this.id,
    required this.stepIndex,
    required this.totalSteps,
    required this.stepName,
    required this.progress,
    required this.resumed,
  });
  Map<String, dynamic> toJson() => {
        'phase': phase,
        'id': id,
        'step_index': stepIndex,
        'total_steps': totalSteps,
        'step_name': stepName,
        'progress': progress,
        'resumed': resumed,
        'total_progress': patchTotalProgress(stepIndex, totalSteps),
      };
}

/// 执行引擎输出摘要（REST 响应用）。
class PatchRunResult {
  final bool ok;
  final String id;
  final int executedSteps;
  final int totalSteps;
  final bool resumed;
  final String? error;
  const PatchRunResult({
    required this.ok,
    required this.id,
    required this.executedSteps,
    required this.totalSteps,
    required this.resumed,
    this.error,
  });
  Map<String, dynamic> toJson() => {
        'ok': ok,
        'id': id,
        'executed_steps': executedSteps,
        'total_steps': totalSteps,
        'resumed': resumed,
        if (error != null) 'error': error,
      };
}

/// 断点状态（patch_state.json 内容）。纯数据类 + 序列化 round-trip。
class PatchRunState {
  final String id; // 正在执行/已完成的包 id
  final String status; // running / done / failed / aborted
  final int currentStep; // 下一个待执行步骤（0-based）
  final List<String> completedSteps; // 已完成步骤 id（按完成顺序）
  final String updatedAt;
  const PatchRunState({
    required this.id,
    required this.status,
    required this.currentStep,
    required this.completedSteps,
    required this.updatedAt,
  });
  Map<String, dynamic> toJson() => {
        'id': id,
        'status': status,
        'current_step': currentStep,
        'completed_steps': completedSteps,
        'updated_at': updatedAt,
      };
  factory PatchRunState.fromJson(Map<String, dynamic> j) => PatchRunState(
        id: (j['id'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        currentStep: (j['current_step'] is int) ? j['current_step'] as int : 0,
        completedSteps: ((j['completed_steps'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        updatedAt: (j['updated_at'] ?? '').toString(),
      );
  PatchRunState copyWith({
    String? id,
    String? status,
    int? currentStep,
    List<String>? completedSteps,
    String? updatedAt,
  }) =>
      PatchRunState(
        id: id ?? this.id,
        status: status ?? this.status,
        currentStep: currentStep ?? this.currentStep,
        completedSteps: completedSteps ?? this.completedSteps,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// undo 记录（patches/undo/<id>.json 的元素）。
/// 一条记录 = 一次文件变更（write_file/delete_file），执行前备份。
class PatchUndoRecord {
  final String target; // 数据目录内相对路径
  final String backup; // 备份相对路径（existed=false 时为空）
  final bool existed; // 执行前原文件是否已存在
  final String action; // write_file / delete_file
  final String ts;
  const PatchUndoRecord({
    required this.target,
    required this.backup,
    required this.existed,
    required this.action,
    required this.ts,
  });
  Map<String, dynamic> toJson() => {
        'target': target,
        'backup': backup,
        'existed': existed,
        'action': action,
        'ts': ts,
      };
  factory PatchUndoRecord.fromJson(Map<String, dynamic> j) =>
      PatchUndoRecord(
        target: (j['target'] ?? '').toString(),
        backup: (j['backup'] ?? '').toString(),
        existed: j['existed'] == true,
        action: (j['action'] ?? '').toString(),
        ts: (j['ts'] ?? '').toString(),
      );
}
/// v5 审计 P2-31：完整性校验——manifest 可选 `integrity` 字段声明 zip
/// 字节的 sha256（对齐 dsh-go npm integrity 前置校验思路；AGN 场景为
/// 本地导入，hash 直接对 zip 原始字节计算）。有声明即强制比对，不匹配
/// → 导入明确失败（防传输/篡改）；未声明保持既有行为（可选字段，向后
/// 兼容——本批无公开渠道，已有包不带 integrity 不受影响）。
class PatchIntegrityCheck {
  /// 是否声明了 integrity 字段。
  final bool declared;
  /// 声明且匹配（未声明时为 true——可选语义）。
  final bool ok;
  final String? error;
  const PatchIntegrityCheck.notDeclared()
      : declared = false,
        ok = true,
        error = null;
  const PatchIntegrityCheck.matched()
      : declared = true,
        ok = true,
        error = null;
  const PatchIntegrityCheck.mismatch(this.error)
      : declared = true,
        ok = false;
}

/// 计算字节流的 sha256（hex 小写）。导入校验用；零依赖 crypto 包——
/// 手写 FIPS 180-4 实现保证纯函数可测。
String patchSha256Hex(List<int> bytes) {
  // Dart SDK 无内置 sha256；为避免新增依赖，此处用 crypto 包（已在
  // pubspec 依赖树内，api_extras.dart 同款 import）。
  return _patchSha256(bytes);
}

String _patchSha256(List<int> data) {
  final d = crypto.sha256.convert(data);
  return d.toString();
}

/// v5 审计 P2-31：manifest `integrity` 比对。
///
/// 语义：integrity 声明的是 zip 内 **payload 条目**（除 manifest.json 外
/// 全部文件，按条目名排序、逐条 hash 拼接）的 sha256——manifest 本身在
/// zip 内，若对 zip 整体 hash 会自引用永不匹配（对齐 dsh-go「dsh-go.json
/// 记录 vs npm 上报 integrity」的外部比对语义：声明在清单里、被校对象
/// 是载荷）。防的是传输损坏/中途篡改 payload；源头投毒归签名管。
///
/// 格式宽容：接受裸 hex（64 位小写/大写）与 `sha256-<hex>` 前缀两种
/// 写法（对齐 npm/dsh-go 习惯）。未声明 → notDeclared（可选语义，
/// 向后兼容）；声明且匹配 → matched；声明不匹配 → mismatch（error
/// 含双方 hash 便于排查）。
PatchIntegrityCheck checkPatchIntegrity(
    Map<String, dynamic> manifest, List<int> zipBytes) {
  final raw = manifest['integrity'];
  if (raw == null) return const PatchIntegrityCheck.notDeclared();
  var declared = raw.toString().trim().toLowerCase();
  if (declared.startsWith('sha256-')) {
    declared = declared.substring('sha256-'.length);
  }
  if (declared.isEmpty) return const PatchIntegrityCheck.notDeclared();
  final actual = _patchPayloadSha256(zipBytes);
  if (declared != actual) {
    return PatchIntegrityCheck.mismatch(
        'integrity 不匹配：manifest=$declared 实际=$actual');
  }
  return const PatchIntegrityCheck.matched();
}

/// payload 条目联合 hash：解 zip，排除 manifest.json（含顶层目录布局），
/// 按条目名排序，逐条「名+字节」hash 后拼接再总 hash。zip 损坏 → 空
/// payload hash（与任何声明不匹配，由导入前置的 manifest 解析先行拒绝）。
String _patchPayloadSha256(List<int> zipBytes) {
  ziparc.Archive archive;
  try {
    archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
  } catch (_) {
    return '';
  }
  final entries = <MapEntry<String, List<int>>>[];
  for (final f in archive.files) {
    if (f.isFile != true) continue;
    final name = f.name.replaceAll('\\', '/');
    // 排除 manifest（包根布局与顶层目录布局均覆盖）。
    final base = name.split('/').last.toLowerCase();
    if (base == 'manifest.json') continue;
    entries.add(MapEntry(name, f.content as List<int>));
  }
  entries.sort((a, b) => a.key.compareTo(b.key));
  final buf = StringBuffer();
  for (final e in entries) {
    buf.write(e.key);
    buf.write('\n');
    buf.write(patchSha256Hex(e.value));
    buf.write('\n');
  }
  return patchSha256Hex(utf8.encode(buf.toString()));
}

/// v5 审计 P1-17：激活确认闸——服务端强制确认参数（三重闸之一）。
///
/// 闸 1：`confirm` body 参数必须显式为 true（缺省/false → 403 拒绝）；
/// 闸 2：同一包 id 的激活请求 [kPatchActivateCooldownMs] 内只放行一次
/// （防脚本连点/重放）；
/// 闸 3：manifest 声明 `integrity` 时导入即校验（见上）。
///
/// 前端 3 秒倒计时对话框仍然保留（交互层防误触），但不再是唯一防线。
const int kPatchActivateCooldownMs = 3000;

/// 包条目视图（GET /api/patches 列表项）。
class PatchPkgInfo {
  final String id;
  final String name;
  final String version;
  final String description;
  final int stepCount;
  final String file;
  const PatchPkgInfo({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.stepCount,
    required this.file,
  });
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'version': version,
        'description': description,
        'steps': stepCount,
        'file': file,
      };
}

/// Patch 包管理器 + 执行引擎。
class PatchEngine {
  PatchEngine(this.store);
  final Store store;
  Directory get _root => Directory('${store.dataDir}/patches');
  File get _stateFile => File('${store.dataDir}/patches/patch_state.json');

  /// onEvent：执行事件流（总进度/当前步骤名/单步进度）。
  /// REST 层用它转 SSE/轮询；引擎内部不依赖它。
  void Function(PatchEvent event)? onEvent;

  // ---------------- 包管理 ----------------

  /// 导入 zip（base64 字节）。id 重复 → 覆盖（同 id 视为重装）。
  /// 返回导入后的包视图；任何失败抛 [PatchEngineException]（含明确错误）。
  /// v5 审计 P2-31：manifest 声明 integrity（sha256 hex）时强制比对 zip
  /// 原始字节，不匹配直接拒绝（防传输损坏/篡改；未声明可选兼容）。
  Future<PatchPkgInfo> importZip(Uint8List zipBytes) async {
    final manifest = parsePatchZipManifest(zipBytes);
    if (manifest == null) {
      throw const PatchEngineException(
          'zip 内未找到合法 manifest.json（或 zip 损坏）');
    }
    final check = validatePatchManifest(manifest);
    if (!check.ok) {
      throw PatchEngineException('manifest 校验失败：${check.error}');
    }
    final integrity = checkPatchIntegrity(manifest, zipBytes);
    if (integrity.declared && !integrity.ok) {
      throw PatchEngineException('integrity 校验失败：${integrity.error}');
    }
    final id = (manifest['id'] as String).trim();
    _root.createSync(recursive: true);
    final f = File('${_root.path}/$id.zip');
    await f.writeAsBytes(zipBytes, flush: true);
    return _infoFromManifest(id, manifest, f.path);
  }

  /// 已导入包列表（按 id 排序稳定输出）。
  List<PatchPkgInfo> list() {
    if (!_root.existsSync()) return const [];
    final out = <PatchPkgInfo>[];
    for (final ent in _root.listSync()) {
      if (ent is! File || !ent.path.endsWith('.zip')) continue;
      final bytes = ent.readAsBytesSync();
      final manifest = parsePatchZipManifest(bytes);
      if (manifest == null) {
        // 磁盘上的坏包如实列出（error 视图），不静默隐藏
        out.add(PatchPkgInfo(
          id: _idFromPath(ent.path),
          name: _idFromPath(ent.path),
          version: '',
          description: '',
          stepCount: 0,
          file: ent.path,
        ));
        continue;
      }
      out.add(_infoFromManifest(
          (manifest['id'] ?? '').toString(), manifest, ent.path));
    }
    out.sort((a, b) => a.id.compareTo(b.id));
    return out;
  }

  String _idFromPath(String p) =>
      p.split('/').last.replaceAll('.zip', '');

  PatchPkgInfo _infoFromManifest(
      String id, Map<String, dynamic> m, String path) {
    final steps = (m['steps'] as List?) ?? const [];
    return PatchPkgInfo(
      id: id,
      name: (m['name'] ?? '').toString(),
      version: (m['version'] ?? '').toString(),
      description: (m['description'] ?? '').toString(),
      stepCount: steps.length,
      file: path,
    );
  }

  /// 删除包。连带清除其激活态与未完成执行状态（下次启动不再续跑已删包）。
  Future<void> delete(String id) async {
    final f = File('${_root.path}/$id.zip');
    if (f.existsSync()) await f.delete();
    final state = readState();
    if (state != null && state.id == id) {
      writeState(state.copyWith(status: 'aborted'));
    }
  }

  // ---------------- 激活态 ----------------

  /// 激活（登记激活态；[confirm] 必须显式为 true）。
  /// v5 审计 P1-17：服务端确认闸——此前「3 秒确认由前端完成，后端不重复
  /// 设防」可被 curl 直接绕过。现在服务端两道闸：
  ///   1. confirm != true → 拒绝（缺省/false 均拒）；
  ///   2. 同一包 id 在 [kPatchActivateCooldownMs] 内重复激活 → 拒绝
  ///      （防脚本连点；正常用户路径是 3 秒倒计时后点确认，天然满足间隔）。
  /// 下次启动（[PatchEngine] 重建）时 [resumeIfPending] 发现激活且未执行
  /// → 执行。激活即置 pending 执行状态。
  final Map<String, int> _activateAt = <String, int>{};
  Future<void> activate(String id, {bool confirm = false}) async {
    if (!confirm) {
      throw const PatchEngineException(
          '激活需要显式确认（body confirm=true；3 秒倒计时完成后由前端携带）');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _activateAt[id] ?? 0;
    if (last > 0 && now - last < kPatchActivateCooldownMs) {
      throw const PatchEngineException('激活过于频繁（3 秒冷却中，请稍候）');
    }
    _activateAt[id] = now;
    final f = File('${_root.path}/$id.zip');
    if (!f.existsSync()) {
      throw PatchEngineException('包不存在：$id');
    }
    writeState(PatchRunState(
      id: id,
      status: 'pending',
      currentStep: 0,
      completedSteps: const [],
      updatedAt: _now(),
    ));
  }

  /// 是否已激活（pending/running/done 均算，供 UI 徽标）。
  bool isActivated(String id) {
    final s = readState();
    return s != null &&
        s.id == id &&
        const ['pending', 'running', 'done'].contains(s.status);
  }

  /// v5 审计 P2-30：公开回滚入口——按 undo 日志倒序恢复本包全部变更。
  ///
  /// 前置：包必须已导入（未导入 → 404 语义错误）；无 undo 日志 → 如实
  /// 成功（无可恢复即目标态）。回滚完成后清日志与备份，并把执行状态置
  /// aborted（与 delete 的状态语义对齐：不再续跑；区别是包文件保留，
  /// 可重新激活重放）。发 phase=rollback 事件供前端轮询展示。
  Future<void> rollback(String id) async {
    final f = File('${_root.path}/$id.zip');
    if (!f.existsSync()) {
      throw PatchEngineException('包不存在：$id');
    }
    _emit(PatchEvent(
      phase: 'rollback',
      id: id,
      stepIndex: 0,
      totalSteps: 0,
      stepName: '',
      progress: 0,
      resumed: false,
    ));
    await _execRestoreBackup(id);
    final state = readState();
    if (state != null && state.id == id) {
      writeState(state.copyWith(status: 'aborted', updatedAt: _now()));
    }
    _emit(PatchEvent(
      phase: 'rollback',
      id: id,
      stepIndex: 0,
      totalSteps: 0,
      stepName: '',
      progress: 1,
      resumed: false,
    ));
  }

  // ---------------- 执行引擎（断点续跑） ----------------

  /// 启动时发现未完成 patch（pending / running）→ 续跑直到完成。
  /// 返回 null = 无待执行任务。
  Future<PatchRunResult?> resumeIfPending() async {
    final state = readState();
    if (state == null) return null;
    if (state.status != 'pending' && state.status != 'running') {
      return null;
    }
    return run(state.id);
  }

  /// 执行（从断点状态续）。状态文件缺失 → 全新执行（第 0 步起）。
  Future<PatchRunResult> run(String id) async {
    final f = File('${_root.path}/$id.zip');
    if (!f.existsSync()) {
      writeState(PatchRunState(
          id: id,
          status: 'failed',
          currentStep: 0,
          completedSteps: const [],
          updatedAt: _now()));
      throw PatchEngineException('包不存在：$id');
    }
    final zipBytes = f.readAsBytesSync();
    final manifest = parsePatchZipManifest(zipBytes);
    if (manifest == null) {
      writeState(PatchRunState(
          id: id,
          status: 'failed',
          currentStep: 0,
          completedSteps: const [],
          updatedAt: _now()));
      throw const PatchEngineException('包损坏（manifest 不可解析）');
    }
    final steps = ((manifest['steps'] as List?) ?? const [])
        .cast<Map<String, dynamic>>();
    // 断点：读取既有状态（同 id 且非 done/aborted → 续跑；failed 为
    // 「执行中失败」也保留断点——重跑从失败步续，幂等动作保证安全）。
    final prior = readState();
    final resumed = prior != null &&
        prior.id == id &&
        const ['running', 'failed'].contains(prior.status) &&
        prior.currentStep > 0;
    var state = (prior != null && prior.id == id &&
            const ['pending', 'running', 'failed'].contains(prior.status))
        ? prior
        : PatchRunState(
            id: id,
            status: 'running',
            currentStep: 0,
            completedSteps: const [],
            updatedAt: _now());
    _emit(PatchEvent(
      phase: 'start',
      id: id,
      stepIndex: state.currentStep,
      totalSteps: steps.length,
      stepName: steps.isNotEmpty
          ? (steps[state.currentStep.clamp(0, steps.length - 1)]['name'] ?? '')
              .toString()
          : '',
      progress: 0,
      resumed: resumed,
    ));
    var executed = 0;
    for (var i = state.currentStep; i < steps.length; i++) {
      final step = steps[i];
      // 落盘断点：写 current_step=i → 执行 → 完成后推进。
      // 顺序保证：执行前先落「即将执行第 i 步」，崩溃恢复后从第 i 步重跑。
      // 幂等性：write_file 覆盖写天然幂等；delete_file 对不存在文件
      // 如实成功（已删即目标态）；restore_backup 由 undo 日志驱动。
      state = state.copyWith(
          status: 'running', currentStep: i, updatedAt: _now());
      writeState(state);
      try {
        // v5 审计 P0-13：真实动作分派——此前 v1 全 noop（带全套 UI 的空壳）。
        // 执行前先备份原文件 → undo 日志登记 → 执行动作。
        final undoRec = await _execStep(id, zipBytes, step);
        // undo 记录即时落盘（每步一追加）：断点重跑不丢记录；
        // 重跑 write_file 幂等覆盖，重复 undo 记录倒序恢复语义不变。
        if (undoRec != null) _appendUndo(id, undoRec);
      } on PatchEngineException catch (e) {
        // 失败收口：本轮标 failed（状态文件留断点，重跑从失败步续）。
        state = state.copyWith(status: 'failed', updatedAt: _now());
        writeState(state);
        throw PatchEngineException('步骤「${(step['name'] ?? '').toString()}」'
            '执行失败：${e.message}');
      }
      final completed = [...state.completedSteps, (step['id'] ?? '').toString()];
      state = state.copyWith(
          currentStep: i + 1, completedSteps: completed, updatedAt: _now());
      writeState(state);
      executed++;
      _emit(PatchEvent(
        phase: 'step',
        id: id,
        stepIndex: i,
        totalSteps: steps.length,
        stepName: (step['name'] ?? '').toString(),
        progress: 1.0, // 单步完成（write/delete 落盘即原子成功）
        resumed: resumed,
      ));
    }
    state = state.copyWith(status: 'done', updatedAt: _now());
    writeState(state);
    _emit(PatchEvent(
      phase: 'done',
      id: id,
      stepIndex: steps.length,
      totalSteps: steps.length,
      stepName: '',
      progress: 1,
      resumed: resumed,
    ));
    return PatchRunResult(
        ok: true,
        id: id,
        executedSteps: executed,
        totalSteps: steps.length,
        resumed: resumed);
  }

  /// 当前执行状态（无状态文件 → null）。
  PatchRunState? readState() {
    if (!_stateFile.existsSync()) return null;
    try {
      final j = jsonDecode(_stateFile.readAsStringSync());
      if (j is! Map) return null;
      return PatchRunState.fromJson(Map<String, dynamic>.from(j));
    } catch (_) {
      return null;
    }
  }

  void writeState(PatchRunState state) {
    _stateFile.parent.createSync(recursive: true);
    _stateFile.writeAsStringSync(jsonEncode(state.toJson()),
        flush: true);
  }
  // ---------------- v5 P0-13：真实动作执行 ----------------
  File _undoFile(String id) => File('${store.dataDir}/patches/undo/$id.json');
  /// undo 日志读取（文件不存在/损坏 → 空表，防御性）。
  List<PatchUndoRecord> _readUndoLog(String id) {
    final f = _undoFile(id);
    if (!f.existsSync()) return [];
    try {
      final j = jsonDecode(f.readAsStringSync());
      if (j is! List) return [];
      return j
          .whereType<Map>()
          .map((e) => PatchUndoRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }
  /// undo 记录追加落盘（每步一写：断点重跑不丢记录）。
  void _appendUndo(String id, PatchUndoRecord rec) {
    final list = [..._readUndoLog(id), rec];
    final f = _undoFile(id);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(
        jsonEncode(list.map((r) => r.toJson()).toList()),
        flush: true);
  }
  /// target 校验 + 解析：必须为数据目录内相对路径（禁绝对路径/`..` 逃逸）。
  String _targetOf(Map<String, dynamic> step, String action) {
    final t = (step['target'] ?? '').toString().trim();
    if (t.isEmpty) {
      throw PatchEngineException('$action 缺少 target（数据目录内相对路径）');
    }
    if (t.startsWith('/') || t.startsWith('\\') ||
        t.split(RegExp(r'[/\\]')).any((seg) => seg == '..')) {
      throw PatchEngineException('target 非法（禁止越出数据目录）：$t');
    }
    return t;
  }
  /// 执行前备份原文件（存在时）→ 返回备份相对路径；不存在 → null。
  String? _backupExisting(String id, String rel) {
    final src = File('${store.dataDir}/$rel');
    if (!src.existsSync()) return null;
    final seq = _readUndoLog(id).length + 1;
    final base = rel.split('/').last;
    final dstRel = 'patches/undo/$id/${seq.toString().padLeft(4, '0')}-$base';
    final dst = File('${store.dataDir}/$dstRel');
    dst.parent.createSync(recursive: true);
    src.copySync(dst.path);
    return dstRel;
  }
  /// zip 条目读取（精确名匹配；损坏/缺失 → 明确错误）。
  Uint8List _zipEntry(Uint8List zipBytes, String name) {
    late ziparc.Archive archive;
    try {
      archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
    } catch (_) {
      throw const PatchEngineException('包损坏（zip 不可解）');
    }
    for (final f in archive.files) {
      if (f.isFile != true) continue;
      if (f.name.replaceAll('\\', '/') == name) {
        return Uint8List.fromList(f.content as List<int>);
      }
    }
    throw PatchEngineException('包内未找到文件：$name');
  }
  /// 单步分派执行。返回 undo 记录（null = 无文件变更，无需回滚登记）。
  Future<PatchUndoRecord?> _execStep(
      String id, Uint8List zipBytes, Map<String, dynamic> step) async {
    switch ((step['action'] ?? '').toString()) {
      case 'noop':
        return null; // 占位动作：成功且无副作用
      case 'write_file':
        return await _execWriteFile(id, zipBytes, step);
      case 'delete_file':
        return await _execDeleteFile(id, step);
      case 'restore_backup':
        await _execRestoreBackup(id);
        return null; // 回滚本身回滚即重演，不再登记 undo
      default:
        // 导入校验已拦截未知动作；防御性兜底。
        throw PatchEngineException(
            '未知动作：${(step['action'] ?? '').toString()}');
    }
  }
  Future<PatchUndoRecord?> _execWriteFile(
      String id, Uint8List zipBytes, Map<String, dynamic> step) async {
    final target = _targetOf(step, 'write_file');
    final source = (step['source'] ?? '').toString().trim();
    final content = step['content'];
    final Uint8List bytes;
    if (source.isNotEmpty) {
      bytes = _zipEntry(zipBytes, source);
    } else if (content is String) {
      bytes = Uint8List.fromList(utf8.encode(content));
    } else {
      throw const PatchEngineException(
          'write_file 需要 source（包内文件名）或 content（内联内容）');
    }
    final dst = File('${store.dataDir}/$target');
    final backup = _backupExisting(id, target); // 备份在写入前
    dst.parent.createSync(recursive: true);
    await dst.writeAsBytes(bytes, flush: true); // 覆盖写（幂等）
    return PatchUndoRecord(
        target: target,
        backup: backup ?? '',
        existed: backup != null,
        action: 'write_file',
        ts: _now());
  }
  Future<PatchUndoRecord?> _execDeleteFile(
      String id, Map<String, dynamic> step) async {
    final target = _targetOf(step, 'delete_file');
    final f = File('${store.dataDir}/$target');
    if (!f.existsSync()) return null; // 已删即目标态：如实成功（幂等）
    final backup = _backupExisting(id, target); // 备份在删除前
    await f.delete();
    return PatchUndoRecord(
        target: target,
        backup: backup ?? '',
        existed: true,
        action: 'delete_file',
        ts: _now());
  }
  /// 回滚：按 undo 日志倒序恢复本包全部变更；完成后清日志与备份。
  Future<void> _execRestoreBackup(String id) async {
    final recs = _readUndoLog(id);
    if (recs.isEmpty) return; // 无记录 → 无可恢复（如实成功）
    for (final r in recs.reversed) {
      final f = File('${store.dataDir}/${r.target}');
      if (r.existed) {
        final b = File('${store.dataDir}/${r.backup}');
        if (!b.existsSync()) {
          throw PatchEngineException('回滚备份缺失：${r.backup}');
        }
        f.parent.createSync(recursive: true);
        b.copySync(f.path); // 恢复原文件内容
      } else {
        // 执行前原文件不存在 → 撤销写入 = 删除
        if (f.existsSync()) await f.delete();
      }
    }
    final uf = _undoFile(id);
    if (uf.existsSync()) uf.deleteSync();
    final dir = Directory('${store.dataDir}/patches/undo/$id');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
  void _emit(PatchEvent e) => onEvent?.call(e);

  static String _now() => DateTime.now().toIso8601String();
}

/// 明确错误（REST → 400/404/409 分派依据）。
class PatchEngineException implements Exception {
  final String message;
  const PatchEngineException(this.message);
  @override
  String toString() => message;
}
