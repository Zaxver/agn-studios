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

import 'store.dart';

/// action 枚举 v1 白名单。仅 'noop'（占位动作：成功执行且无副作用，
/// 单步进度即时 1.0）。真实应用修改动作待有真实包后在此扩充。
const List<String> kPatchActionsV1 = ['noop'];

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

/// 单步进度 = noop 即时 1.0（无副作用的占位动作，启动即完成）。
/// 未来真实动作（如下载/替换文件）在此按动作类型分派真实进度。
double patchStepProgress(String action, {int? bytesDone, int? bytesTotal}) {
  switch (action) {
    case 'noop':
      return 1.0;
    default:
      // 未知动作不会出现在已校验包中（导入时校验拦截）；防御性返回 0。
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

  /// 激活（登记激活态；3 秒确认由前端完成，后端不重复设防）。
  /// 下次启动（[PatchEngine] 重建）时 [resumeIfPending] 发现激活且未执行
  /// → 执行。激活即置 pending 执行状态。
  Future<void> activate(String id) async {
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
    final manifest = parsePatchZipManifest(f.readAsBytesSync());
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
    // 断点：读取既有状态（同 id 且非 done/aborted → 续跑）
    final prior = readState();
    final resumed = prior != null &&
        prior.id == id &&
        prior.status == 'running' &&
        prior.currentStep > 0;
    var state = (prior != null && prior.id == id &&
            const ['pending', 'running'].contains(prior.status))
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
      final action = (step['action'] ?? '').toString();
      final sp = patchStepProgress(action);
      // 落盘断点：写 current_step=i → 执行 → 完成后推进。
      // 顺序保证：执行前先落「即将执行第 i 步」，崩溃恢复后从第 i 步重跑
      //（noop 幂等；真实动作场景由动作本身保证幂等或后续版本补事务化）。
      state = state.copyWith(
          status: 'running', currentStep: i, updatedAt: _now());
      writeState(state);
      _emit(PatchEvent(
        phase: 'step',
        id: id,
        stepIndex: i,
        totalSteps: steps.length,
        stepName: (step['name'] ?? '').toString(),
        progress: sp,
        resumed: resumed,
      ));
      // v1 动作分派：noop 无副作用直接完成。真实动作（文件替换/配置改写
      // 等）待真实包出现时在 kPatchActionsV1 扩充后接入此处。
      final completed = [...state.completedSteps, (step['id'] ?? '').toString()];
      state = state.copyWith(
          currentStep: i + 1, completedSteps: completed, updatedAt: _now());
      writeState(state);
      executed++;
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
