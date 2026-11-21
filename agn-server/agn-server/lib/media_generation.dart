// v1.4.34 · 审计 G1/G2：图像/视频生成 provider（纯 HTTP 适配）。
//
// 对标 RikkaHub mediagen ×5（OpenAI/Aliyun/MiniMax/OpenRouter/Volcengine）：
//   · G1 图像生成：OpenAI /v1/images/generations + OpenAI 兼容方
//     （OpenRouter/Aliyun/Volcengine，b64_json 统一归一化）；
//   · G2 视频生成：异步任务提交 + 轮询型 API（提交 → task_id →
//     轮询状态 → 完成取 URL/b64），MiniMax/Volcengine 风格。
//
// 设计原则（与全库一致）：
//   1. 纯函数层零 IO（请求构造/响应归一化/轮询判定），可离线完整验证；
//   2. 服务层 HTTP 经注入的 HttpClient 执行（生产用真 client，测试注
//      mock）；
//   3. 失败路径全部如实返回 ok:false + error 详情，绝不伪造图片/任务。
library;

import 'dart:convert';
import 'dart:io';
import 'store.dart';

// ---------------- 纯函数层 ----------------

/// 媒体生成方式（图像同步返回 / 视频异步任务轮询）。
enum MediaGenMode { image, video }

/// 从 provider 配置解析生成方式（未配置默认 image）。
MediaGenMode resolveMediaGenMode(Map<String, dynamic>? prov) {
  final v = (prov?['mediagen_mode'] ?? '').toString().toLowerCase();
  return v == 'video' ? MediaGenMode.video : MediaGenMode.image;
}

/// 图像生成请求体构造（OpenAI /v1/images/generations 格式）。
Map<String, dynamic> buildImageGenRequest({
  required String prompt,
  required String model,
  String? size,
  int? n,
}) =>
    <String, dynamic>{
      'model': model,
      'prompt': prompt,
      'response_format': 'b64_json',
      if (size != null && size.isNotEmpty) 'size': size,
      if (n != null && n > 0) 'n': n,
    };

/// 图像响应归一化：抽 b64_json / url 双形态，返回 b64 列表。
///
/// 兼容 OpenAI（data[].b64_json/data[].url）、Volcengine/Aliyun
/// （data[].binary_base64 / data[].url）等变体。任何形态都缺 → 空列表。
List<String> parseImageGenResponse(Map<String, dynamic> body) {
  final data = body['data'];
  if (data is! List) return const [];
  final out = <String>[];
  for (final d in data) {
    if (d is! Map) continue;
    for (final k in const ['b64_json', 'binary_base64']) {
      final v = d[k];
      if (v is String && v.isNotEmpty) {
        out.add(v);
        break;
      }
    }
    // url 形态：留待前端拉取，此处仅登记（不下载）。
  }
  return out;
}

/// 判断响应是否只含 URL（无 b64）形态 —— 前端需自行拉取。
List<String> parseImageGenUrls(Map<String, dynamic> body) {
  final data = body['data'];
  if (data is! List) return const [];
  final out = <String>[];
  for (final d in data) {
    if (d is! Map) continue;
    final u = d['url'];
    if (u is String && u.isNotEmpty) out.add(u);
  }
  return out;
}

/// 视频任务提交响应解析：抽 task_id（兼容 task_id/taskId/id/taskId 多键）。
String? parseVideoTaskId(Map<String, dynamic> body) {
  for (final k in const [
    'task_id', 'taskId', 'id', 'taskId', 'request_id', 'requestId'
  ]) {
    final v = body[k];
    if (v is String && v.isNotEmpty) return v;
    if (v is num) return v.toString();
  }
  // 嵌套 data 层（MiniMax 风格 data.task_id）。
  final d = body['data'];
  if (d is Map) {
    for (final k in const ['task_id', 'taskId', 'id']) {
      final v = d[k];
      if (v is String && v.isNotEmpty) return v;
      if (v is num) return v.toString();
    }
  }
  return null;
}

/// 视频任务轮询状态判定：返回 'running' | 'done' | 'failed'。
///
/// 兼容 MiniMax（status: Queuing/Preparing/Processing/Success/Fail）、
/// Volcengine（status: queued/running/succeeded/failed）、
/// 通用（status/task_status/state: pending/processing/COMPLETED等）。
String parseVideoTaskStatus(Map<String, dynamic> body) {
  String? s;
  for (final k in const ['status', 'task_status', 'state']) {
    final v = body[k];
    if (v is String && v.isNotEmpty) {
      s = v.toLowerCase();
      break;
    }
  }
  s ??= (body['data'] is Map)
      ? (((body['data'] as Map)['status'])?.toString().toLowerCase())
      : null;
  if (s == null || s.isEmpty) {
    // 无状态字段：有视频 URL 即完成，否则视为进行中（不强判失败）。
    return parseVideoTaskUrls(body).isNotEmpty ? 'done' : 'running';
  }
  if (const ['success', 'succeeded', 'completed', 'complete', 'done', 'ok']
      .contains(s)) {
    return 'done';
  }
  if (const [
        'fail', 'failed', 'error', 'cancelled', 'canceled', 'expired'
      ].contains(s) ||
      (s.startsWith('fail') || s.startsWith('error'))) {
    return 'failed';
  }
  return 'running';
}

/// 视频完成 URL 抽取（兼容顶层/嵌套 × 单/多形态）。
List<String> parseVideoTaskUrls(Map<String, dynamic> body) {
  final out = <String>[];
  void scan(Map m) {
    for (final k in const [
      'video_url', 'videoUrl', 'url', 'download_url', 'downloadUrl'
    ]) {
      final v = m[k];
      if (v is String && v.isNotEmpty && !out.contains(v)) out.add(v);
      if (v is List) {
        for (final e in v) {
          if (e is Map) {
            final u = e['url'];
            if (u is String && u.isNotEmpty && !out.contains(u)) out.add(u);
          }
        }
      }
    }
  }

  scan(body);
  final d = body['data'];
  if (d is Map) scan(d);
  // 嵌套 outputs（部分供应商嵌套 video_url / outputs[].url）。
  if (d is Map && d['outputs'] is List) {
    for (final e in d['outputs'] as List) {
      if (e is Map) {
        final u = e['url'] ?? e['video_url'];
        if (u is String && u.isNotEmpty && !out.contains(u)) out.add(u);
      }
    }
  }
  return out;
}

// ---------------- 服务层 ----------------

/// 媒体生成服务：图像同步 / 视频异步任务轮询。
class MediaGenService {
  MediaGenService(this.store, {HttpClient Function()? clientFactory})
      : _clientFactory = clientFactory ?? HttpClient.new;

  final Store store;
  final HttpClient Function() _clientFactory;
  HttpClient? _client;

  HttpClient get _http => _client ??= _clientFactory();

  /// 轮询间隔（G2 视频任务），默认 10 秒。
  Duration pollInterval = const Duration(seconds: 10);

  /// 最大轮询次数（防死循环），默认 60 次（10 分钟）。
  int maxPolls = 60;

  /// 选媒体生成供应商：mediagen 配置优先，否则第一个可用 provider。
  Map<String, dynamic>? _pickProvider() {
    for (final p in store.providers) {
      if (p['mediagen'] == true && (p['on'] ?? true) != false) return p;
    }
    for (final p in store.providers) {
      if ((p['on'] ?? true) != false) return p;
    }
    return null;
  }

  Map<String, dynamic>? _providerOf(String name) {
    for (final p in store.providers) {
      if ((p['name'] ?? '').toString() == name) return p;
    }
    return null;
  }

  String? _pickKey(String provName) {
    for (final k in store.keys) {
      if ((k['prov'] ?? '') == provName &&
          ((k['status'] ?? '') == 'available' || k['status'] == null)) {
        return (k['realKey'] ?? '').toString();
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _postJson(String url, String apiKey,
      Map<String, dynamic> body) async {
    final u = Uri.parse(url);
    final rq = await _http.postUrl(u);
    rq.headers.set('Content-Type', 'application/json');
    rq.headers.set('Authorization', 'Bearer $apiKey');
    rq.add(utf8.encode(jsonEncode(body)));
    final rs = await rq.close().timeout(const Duration(seconds: 120));
    final raw = await rs.transform(utf8.decoder).join();
    if (rs.statusCode != 200 && rs.statusCode != 201) {
      return <String, dynamic>{
        'ok': false,
        'error': 'HTTP ${rs.statusCode}: ${raw.length > 300 ? raw.substring(0, 300) : raw}',
      };
    }
    try {
      final j = jsonDecode(raw);
      if (j is Map<String, dynamic>) return j;
      return <String, dynamic>{'ok': false, 'error': '非对象响应'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': 'JSON 解析失败: $e'};
    }
  }

  Future<Map<String, dynamic>> _getJson(String url, String apiKey) async {
    final u = Uri.parse(url);
    final rq = await _http.getUrl(u);
    rq.headers.set('Authorization', 'Bearer $apiKey');
    final rs = await rq.close().timeout(const Duration(seconds: 60));
    final raw = await rs.transform(utf8.decoder).join();
    if (rs.statusCode != 200) {
      return <String, dynamic>{
        'ok': false,
        'error': 'HTTP ${rs.statusCode}: ${raw.length > 300 ? raw.substring(0, 300) : raw}',
      };
    }
    try {
      final j = jsonDecode(raw);
      if (j is Map<String, dynamic>) return j;
      return <String, dynamic>{'ok': false, 'error': '非对象响应'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': 'JSON 解析失败: $e'};
    }
  }

  /// G1：图像生成（同步返回 b64 列表或 url 列表）。
  Future<Map<String, dynamic>> generateImage({
    required String prompt,
    String? model,
    String? size,
    int? n,
    String? providerName,
  }) async {
    final prov = providerName != null
        ? _providerOf(providerName)
        : _pickProvider();
    if (prov == null) {
      return <String, dynamic>{'ok': false, 'error': '无可用媒体生成供应商'};
    }
    final name = (prov['name'] ?? '').toString();
    final base = (prov['base'] ?? '').toString().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '供应商 $name base 为空'};
    }
    final key = _pickKey(name);
    if (key == null || key.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '供应商 $name 无可用 Key'};
    }
    // mediagen_model 未配置 → 如实报错（绝不本地伪造图片）。
    final modelId = (model ??
            (prov['mediagen_model'] ?? prov['image_model'] ?? ''))
        .toString();
    if (modelId.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '供应商 $name 未配置 mediagen_model（图像生成模型 id）',
      };
    }
    final endpoint = (prov['image_endpoint'] ??
            prov['mediagen_endpoint'] ??
            '/v1/images/generations')
        .toString();
    final body = buildImageGenRequest(
        prompt: prompt, model: modelId, size: size, n: n);
    store.log('info', 'mediagen',
        'G1 图像生成 $name/$modelId prompt=${prompt.length} 字');
    final r = await _postJson('$base$endpoint', key, body);
    if (r['ok'] == false) return r;
    final b64 = parseImageGenResponse(r);
    final urls = parseImageGenUrls(r);
    if (b64.isEmpty && urls.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '响应无 b64_json/url 数据',
        'raw': jsonEncode(r).length > 400
            ? '${jsonEncode(r).substring(0, 400)}…'
            : jsonEncode(r),
      };
    }
    return <String, dynamic>{
      'ok': true,
      'provider': name,
      'model': modelId,
      'b64_images': b64,
      'urls': urls,
    };
  }

  /// G2：视频生成（提交任务 + 内置轮询到完成或超限）。
  Future<Map<String, dynamic>> generateVideo({
    required String prompt,
    String? model,
    String? providerName,
    Duration? timeout,
  }) async {
    final prov = providerName != null
        ? _providerOf(providerName)
        : _pickProvider();
    if (prov == null) {
      return <String, dynamic>{'ok': false, 'error': '无可用媒体生成供应商'};
    }
    final name = (prov['name'] ?? '').toString();
    final base = (prov['base'] ?? '').toString().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '供应商 $name base 为空'};
    }
    final key = _pickKey(name);
    if (key == null || key.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': '供应商 $name 无可用 Key'};
    }
    final modelId = (model ??
            (prov['mediagen_model'] ?? prov['video_model'] ?? ''))
        .toString();
    if (modelId.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '供应商 $name 未配置 mediagen_model（视频生成模型 id）',
      };
    }
    final submitEndpoint = (prov['video_endpoint'] ??
            prov['mediagen_video_endpoint'] ??
            '/v1/videos')
        .toString();
    final pollEndpoint = (prov['video_poll_endpoint'] ??
            prov['mediagen_video_poll'] ??
            '$submitEndpoint/')
        .toString();
    store.log('info', 'mediagen',
        'G2 视频生成 $name/$modelId prompt=${prompt.length} 字');
    // 1. 提交任务。
    final submit = await _postJson('$base$submitEndpoint', key,
        <String, dynamic>{'model': modelId, 'prompt': prompt});
    if (submit['ok'] == false) return submit;
    final taskId = parseVideoTaskId(submit);
    if (taskId == null) {
      return <String, dynamic>{
        'ok': false,
        'error': '提交成功但未返回 task_id（异步任务协议不匹配）',
        'raw': jsonEncode(submit).length > 400
            ? '${jsonEncode(submit).substring(0, 400)}…'
            : jsonEncode(submit),
      };
    }
    // 2. 轮询直到 done/failed/超限。
    var polled = 0;
    var status = 'running';
    Map<String, dynamic>? lastBody;
    while (polled < maxPolls) {
      await Future<void>.delayed(pollInterval);
      polled++;
      final body = await _getJson('$base$pollEndpoint$taskId', key);
      if (body['ok'] == false) {
        // 网络抖动不终止轮询，计入尝试。
        if (polled >= maxPolls) return body;
        continue;
      }
      lastBody = body;
      status = parseVideoTaskStatus(body);
      if (status == 'done' || status == 'failed') break;
    }
    final urls = lastBody == null ? const <String>[] : parseVideoTaskUrls(lastBody);
    if (status == 'failed') {
      return <String, dynamic>{
        'ok': false,
        'error': '视频任务失败（状态: failed）',
        'task_id': taskId,
        if (lastBody != null)
          'raw': jsonEncode(lastBody).length > 400
              ? '${jsonEncode(lastBody).substring(0, 400)}…'
              : jsonEncode(lastBody),
      };
    }
    if (urls.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '视频任务未在 ${maxPolls} 次轮询内完成',
        'task_id': taskId,
        'status': status,
      };
    }
    return <String, dynamic>{
      'ok': true,
      'provider': name,
      'model': modelId,
      'task_id': taskId,
      'polls': polled,
      'urls': urls,
    };
  }
}
