// v1.4.29 · 第 1 期原生能力平台通道骨架 + Rust 重能力渐进的统一 REST 聚合层。
// v1.4.33 P0-1：能力矩阵契约升级（代码接线 + 真机证据回填）。
//
// 设计原则（G7「不冒充完成」/ G4「别修坏」/ G2「不卡顿」）：
//  - 18 项系统级能力（P1 第二层 8 项 + B 类 10 项）以**诚实能力矩阵**呈现：
//    状态只有 primitive_ready / skeleton / needs_permission / needs_device；
//    implemented_on_device 默认为 0，仅在收到带合法 source 的真机执行证据后
//    按内存 ledger 如实回填。系统级真执行需真机 + 用户授权，绝不冒充完成。
//  - Rust 侧 11 个可离线完整验证的纯计算原语（PTY/ANSI、工作流 DAG、增量写、
//    proot 校验、GGUF 头、无障碍树、帧 RLE/差分）通过统一 C ABI 真实调用；
//    `.so` 缺失 / ABI 不匹配 / 异常一律优雅降级并如实报错，绝不伪造结果。
//  - 精确路由注册在 bootstrap 的 `/api/` 通配 mount 之前。
//  - 无联网在线市场（G8：在线市场属永久排除项，2026-11-24 终局批示后仍生效）；
//    音频/语音能力红线已按同一批示解除（v4 需求清单 12-A：全量移植、P0），
//    实现归语音批，本批未新增任何语音功能。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'agn_ffi.dart' show agnNativeDispatch, agnNativeOps;
import 'native_capabilities.dart'
    show
        allChannelMethods,
        allRustOps,
        capabilitiesByGroup,
        capabilitySummary,
        deviceImplementationLedger,
        findCapability,
        isHonestMatrix,
        kCodeWiredCapabilities,
        kCodeWiredMethods,
        kDeviceEvidenceSources,
        kNativeCapabilities,
        validateProbeResult;
import 'version.dart';

/// v1.4.29 全部新增 REST 端点的注册器。
class ApiV1429 {
  ApiV1429();

  static const Set<String> _declaredOps = <String>{
    'a11y.tree.flatten',
    'a11y.tree.find',
    'screen.frame.rle',
    'screen.frame.diff',
    'pty.ansi.strip',
    'pty.line.feed',
    'workflow.dag.topo',
    'workflow.dag.validate',
    'store.patch.merge',
    'proot.cmd.check',
    'gguf.header.parse',
  };

  void register(Router root) {
    // —— 诚实能力矩阵 ——
    root.get('/api/native/capabilities', _getCapabilities);
    root.get('/api/native/capabilities/<id>', _getCapability);
    root.get('/api/native/summary', _getSummary);
    // v1.4.33 P0-1：代码接线概况 + 真机执行证据回填 / 撤销。
    root.get('/api/native/wiring', _getWiring);
    root.post('/api/native/evidence', _postEvidence);
    root.post('/api/native/evidence/revoke', _postEvidenceRevoke);
    // —— Rust 原生原语（统一分派 C ABI）——
    root.get('/api/native/ops', _getOps);
    root.post('/api/native/dispatch', _dispatch);
    // —— Kotlin 平台通道探测结果聚合（后端不持有真机，如实归一化）——
    root.post('/api/native/probe', _postProbe);
    root.get('/api/native/probe', _getProbe);
    // —— 健康自检（矩阵诚实性 + 原语一致性）——
    root.get('/api/native/health', _health);
  }

  Response _json(Object? obj, [int status = 200]) => Response(
        status,
        body: jsonEncode(obj),
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final s = await req.readAsString();
      if (s.trim().isEmpty) return <String, dynamic>{};
      final v = jsonDecode(s);
      return v is Map<String, dynamic> ? v : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  // ---------------- 能力矩阵 ----------------

  Response _getCapabilities(Request req) {
    final group = req.url.queryParameters['group']?.trim() ?? '';
    final list = (group == 'P1' || group == 'B')
        ? capabilitiesByGroup(group)
        : kNativeCapabilities;
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'total': list.length,
      'capabilities': list.map((c) => c.toJson()).toList(),
      'disclaimer': capabilitySummary()['disclaimer'],
    });
  }

  Response _getCapability(Request req, String id) {
    final c = findCapability(id);
    if (c == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '未知能力 id：$id',
      }, 404);
    }
    return _json(<String, dynamic>{'ok': true, 'capability': c.toJson()});
  }

  Response _getSummary(Request req) => _json(capabilitySummary());

  /// v1.4.33 P0-1：代码接线概况（纯代码事实，不等于真机已验证）。
  Response _getWiring(Request req) => _json(<String, dynamic>{
        'ok': true,
        'code_wired_count': kCodeWiredCapabilities.length,
        'code_wired_ids': kCodeWiredCapabilities.toList()..sort(),
        'methods': kCodeWiredMethods,
        'implemented_on_device': deviceImplementationLedger.count,
        'matrix_honest': isHonestMatrix(),
        'disclaimer': capabilitySummary()['disclaimer'],
        'note': '本表只列代码接线事实；真机授权 / 真执行状态一律以 '
            '/api/native/summary 的 device_evidence 为准，未登记即为未验证',
      });

  /// 真机执行证据回填：只登记外部声明，服务端不校验真伪、不改静态矩阵状态。
  Future<Response> _postEvidence(Request req) async {
    final b = await _body(req);
    final id = (b['id'] ?? '').toString();
    final source = (b['source'] ?? '').toString();
    if (!kCodeWiredCapabilities.contains(id)) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '能力 $id 不在代码接线清单内，拒绝登记',
        'allowed': kCodeWiredCapabilities.toList()..sort(),
      }, 400);
    }
    if (!kDeviceEvidenceSources.contains(source.trim())) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'source 必须是合法真机证据来源',
        'allowed': kDeviceEvidenceSources.toList()..sort(),
      }, 400);
    }
    final stored = deviceImplementationLedger.record(id,
        source: source, detail: (b['detail'] ?? '').toString());
    return _json(<String, dynamic>{
      'ok': stored,
      'stored': stored,
      'implemented_on_device': deviceImplementationLedger.count,
      'matrix_honest': isHonestMatrix(),
      'server_verified': false,
      'static_status_changed': false,
      'disclaimer': capabilitySummary()['disclaimer'],
      'note': '服务端仅记录外部声明的真机证据，不校验真伪；静态矩阵状态不变',
    });
  }

  Future<Response> _postEvidenceRevoke(Request req) async {
    final b = await _body(req);
    final id = (b['id'] ?? '').toString();
    return _json(<String, dynamic>{
      'ok': true,
      'revoked': deviceImplementationLedger.revoke(id),
      'implemented_on_device': deviceImplementationLedger.count,
      'matrix_honest': isHonestMatrix(),
    });
  }

  // ---------------- Rust 原生原语 ----------------

  Response _getOps(Request req) {
    final r = agnNativeOps();
    return _json(<String, dynamic>{
      'ok': r['ok'] == true,
      'engine': r['engine'] ?? 'unknown',
      'ops': r['ops'] ?? const <String>[],
      'count': r['count'] ?? 0,
      // 契约声明的 op（矩阵依赖），与 Rust 实际注册逐一比对。
      'declared': _declaredOps.toList()..sort(),
      'declared_count': _declaredOps.length,
      'error': r['error'],
    }, r['ok'] == true ? 200 : 503);
  }

  Future<Response> _dispatch(Request req) async {
    final body = await _body(req);
    final op = (body['op'] ?? '').toString().trim();
    if (op.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'op is required'},
          400);
    }
    if (!_declaredOps.contains(op)) {
      return _json(<String, dynamic>{
        'ok': false,
        'op': op,
        'error': 'unknown native op',
        'available': _declaredOps.toList()..sort(),
      }, 400);
    }
    final payload = body['payload'];
    final Map<String, dynamic> p = payload is Map<String, dynamic>
        ? payload
        : (payload is Map
            ? Map<String, dynamic>.from(payload)
            : <String, dynamic>{});
    final r = agnNativeDispatch(op, p);
    final ok = r['ok'] == true;
    // 降级 / Rust 报错一律 503，绝不把失败伪装成成功（G7）。
    return _json(r, ok ? 200 : 503);
  }

  // ---------------- 平台通道探测（后端聚合，需前端注入真机结果）----------------

  /// 后端进程不持有 Android 平台通道（真机探测在 Flutter 侧）。
  /// 这里只做**如实归一化**：缺省结果一律 needs_device，绝不补 available:true。
  /// 对输入格式宽容：优先取 `probes` 列表，其次整个 body，再次原始值。
  Map<String, dynamic> _probe(String? rawText) {
    dynamic raw;
    if (rawText != null && rawText.trim().isNotEmpty) {
      try {
        raw = jsonDecode(rawText);
      } catch (_) {
        raw = null;
      }
    }
    dynamic arg = raw;
    if (raw is Map && raw.containsKey('probes')) {
      arg = raw['probes'];
    }
    return validateProbeResult(arg);
  }

  Response _getProbe(Request req) => _json(_probe(null));

  Future<Response> _postProbe(Request req) async {
    final raw = await req.readAsString();
    return _json(_probe(raw));
  }

  // ---------------- 健康自检 ----------------

  Response _health(Request req) {
    final ops = agnNativeOps();
    final rustOk = ops['ok'] == true;
    final rustOps = (ops['ops'] is List)
        ? (ops['ops'] as List).map((e) => e.toString()).toSet()
        : <String>{};
    final missing = _declaredOps.difference(rustOps);
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'matrix_honest': isHonestMatrix(),
      'capabilities': kNativeCapabilities.length,
      'implemented_on_device': capabilitySummary()['implemented_on_device'],
      'code_wired_count': kCodeWiredCapabilities.length,
      'rust_engine': rustOk ? 'agn-core' : 'dart-fallback',
      'rust_ops_total': rustOps.length,
      'declared_ops': _declaredOps.length,
      'declared_ops_missing_in_rust': missing.toList()..sort(),
      'all_rust_ops': allRustOps(),
      'all_channel_methods': allChannelMethods(),
      'disclaimer': capabilitySummary()['disclaimer'],
    });
  }
}
