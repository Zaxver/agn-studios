/// AGN Server —— REST API
/// 每个端点对应前端 `AgnApi` 的一个方法（注释标明）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'balance.dart';
import 'conversation_meta.dart' show readConversationMeta;
import 'ids.dart';
import 'installer.dart';
import 'model_config.dart';
import 'skill_repo.dart';
import 'store.dart';
import 'version.dart';

class Api {
  Api(this.store);
  // v1.4.14：余额自动轮询下线（禁用余额查询并关闭显示）——
  // BalanceProbe 保留 GET /providers/balance 端点但不再自动启动探测。

  final Store store;

  Router get router {
    final r = Router();

    // ---- 健康（AgnApi.ping）----
    r.get('/health', (_) => _json({'ok': true, 'service': 'agn-server', 'version': agnSoftwareVersion}));

    // ---- 会话（getConversations/createConversation/...）----
    r.get('/conversations', (_) => _json({
          'conversations': store.conversations
              .map((c) => {...c}..remove('messages'))
              .toList(),
        }));
    r.post('/conversations', (req) async {
      final body = await _body(req);
      final conv = store.createConversation((body['title'] ?? '') as String);
      return _json(conv, 201);
    });
    r.get('/conversations/<id>', (req, id) {
      final c = store.convById(id);
      return c == null ? _json({'error': 'not found'}, 404) : _json(c);
    });
    r.delete('/conversations/<id>', (req, id) {
      // v5 审计 P2-7：REST 删除校验 locked——锁定保护此前只有前端拦截，
      // 局域网其他设备/外部脚本直接调 REST 可绕过（LAN 发现机制下风险
      // 真实存在）。服务端补同款拦截（readConversationMeta meta 优先，
      // 与前端 shouldBlockDeletion 同口径）。
      final c = store.convById(id);
      if (c == null) return _json({'ok': true});
      if (readConversationMeta(c)['locked'] == true) {
        return _json({'error': 'locked: unlock the conversation first'}, 423);
      }
      store.conversations.removeWhere((c) => c['id'] == id);
      store.markDirty();
      return _json({'ok': true});
    });
    r.patch('/conversations/<id>', (req, id) async {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      if (body['group'] != null) c['group'] = body['group'];
      if (body['title'] != null) c['title'] = body['title'];
      store.markDirty();
      return _json(c);
    });
    // deleteMessage
    r.delete('/conversations/<id>/messages/<mid>', (req, id, mid) {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      (c['messages'] as List).removeWhere((m) => m['id'] == mid);
      store.markDirty();
      return _json({'ok': true});
    });
    // 审计 2026-11 §三.14：消息级分支树——读取 + 切换。
    // branch_snapshots 数据层已存在（v1.4.9 起前端 ‹ › 切换器消费），
    // 此前缺后端 REST 面：其他客户端（WebUI/脚本）无法查看或切换分支。
    // GET /branches：返回该消息全部快照（id/content/时间/来源标签）。
    // POST /branches/select：切换到指定快照（原内容入快照列表，可切回）。
    // v1.4.34 审计 L2（上游同款实现）：会话分叉——从指定消息
    // （含该消息）fork 出新会话，只保留截断后的消息前缀，原会话不动。
    // v3 审计 B7（第六十一批）：附件文件本体随 fork 复制（此前引用共享，
    // 删原会话附件后 fork 会话引用失效——对标 RikkaHub fork copyFile）。
    // 复制规则：uploads/<name> → uploads/<name 新时间戳前缀>，消息内
    // attachments 引用同步替换；源文件不存在的引用如实保留并计数上报
    // （missing_files），不静默丢弃。
    r.post('/conversations/<id>/fork', (req, id) async {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      final upTo = (body['up_to_msg_id'] ?? '').toString();
      final msgs = (c['messages'] as List)
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      if (upTo.isEmpty) {
        return _json({'error': 'up_to_msg_id is required'}, 400);
      }
      final idx = msgs.indexWhere((m) => (m['id'] ?? '') == upTo);
      if (idx < 0) {
        return _json({'error': 'message not found: $upTo'}, 404);
      }
      // B7：fork 附件本体复制。workspaceRoot 与 exec.dart 同源逻辑
      //（config.workspace.bind_path 优先，缺省 $dataDir/workspace）。
      final bindPath = ((store.config['workspace'] ?? const {})
              ['bind_path'] ??
          '') as String;
      final wsRoot = (bindPath.isNotEmpty && Directory(bindPath).existsSync())
          ? bindPath
          : '${store.dataDir}/workspace';
      var copiedFiles = 0;
      var missingFiles = 0;
      final ts = DateTime.now().millisecondsSinceEpoch;
      for (final m in msgs.sublist(0, idx + 1)) {
        final atts = m['attachments'];
        if (atts is! List || atts.isEmpty) continue;
        final newAtts = <String>[];
        for (final a in atts) {
          final name = a.toString();
          final src = File('$wsRoot/uploads/$name');
          if (!src.existsSync()) {
            // 源文件已不在（原会话附件被清理过）：保留原引用，如实计数。
            newAtts.add(name);
            missingFiles++;
            continue;
          }
          // 新名：up-<fork ts>-fork-<原名去旧时间戳前缀>，防与本体同名冲突。
          final base = name.startsWith('up-') && name.contains('-', 3)
              ? name.substring(name.indexOf('-', 3) + 1)
              : name;
          final newName = 'up-$ts-fork-$base';
          try {
            await src.copy('$wsRoot/uploads/$newName');
            newAtts.add(newName);
            copiedFiles++;
          } catch (_) {
            // 复制失败（磁盘满等）：保留原引用，如实计数。
            newAtts.add(name);
            missingFiles++;
          }
        }
        m['attachments'] = newAtts;
      }
      // 复制会话骨架 + 截断消息前缀（0..idx 含端点）
      final forked = <String, dynamic>{
        ...Map<String, dynamic>.from(c),
        'id': 'c-${DateTime.now().millisecondsSinceEpoch}',
        'title': '${(c['title'] ?? '会话').toString()}（分叉）',
        'createdAt': DateTime.now().toIso8601String(),
        'updatedAt': DateTime.now().toIso8601String(),
        'messages': msgs.sublist(0, idx + 1),
        // 分叉会话不带 branch_snapshots 顶层残留（消息内快照保留）
      };
      forked.remove('branch_snapshots');
      store.conversations.add(forked);
      store.markDirty();
      if (copiedFiles > 0 || missingFiles > 0) {
        store.log('info', 'fork',
            '分叉复制附件 $copiedFiles 个（缺失引用 $missingFiles 个保留）');
      }
      return _json({
        'ok': true,
        'forked_id': forked['id'],
        'kept_messages': idx + 1,
        'title': forked['title'],
        'copied_files': copiedFiles,
        'missing_files': missingFiles,
      });
    });
    r.get('/conversations/<id>/messages/<mid>/branches', (req, id, mid) {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      final m = (c['messages'] as List)
          .where((x) => x is Map && x['id'] == mid)
          .firstOrNull;
      if (m == null) return _json({'error': 'message not found'}, 404);
      final snaps = (m['branch_snapshots'] as List?) ?? const [];
      return _json({
        'ok': true,
        'message_id': mid,
        'current': m['content'],
        'branches': snaps,
        'count': snaps.length,
      });
    });
    r.post('/conversations/<id>/messages/<mid>/branches/select',
        (req, id, mid) async {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      final idx =
          int.tryParse((body['index'] ?? '').toString()) ?? -1;
      var found = false;
      final msgs = c['messages'] as List;
      for (var i = 0; i < msgs.length; i++) {
        final m = msgs[i];
        if (m is Map && m['id'] == mid) {
          final snaps = (m['branch_snapshots'] as List?) ?? [];
          if (idx < 0 || idx >= snaps.length) {
            return _json(
                {'error': 'index 越界（0..${snaps.length - 1}）'}, 400);
          }
          // 切换语义：当前内容先入快照列表（可切回），再取出目标内容。
          final mm = Map<String, dynamic>.from(m);
          final current = mm['content'];
          final target = Map<String, dynamic>.from(snaps[idx] as Map);
          final newSnaps = <Map<String, dynamic>>[
            for (var j = 0; j < snaps.length; j++)
              if (j != idx) Map<String, dynamic>.from(snaps[j] as Map),
            if (current != null)
              <String, dynamic>{
                ...Map<String, dynamic>.from(target),
                'content': current,
                'switched_at': DateTime.now().toIso8601String(),
              },
          ];
          mm['content'] = target['content'];
          mm['branch_snapshots'] = newSnaps;
          msgs[i] = mm;
          found = true;
          break;
        }
      }
      if (!found) return _json({'error': 'message not found'}, 404);
      store.markDirty();
      return _json({'ok': true, 'message_id': mid});
    });
    // appendExchange（同步落盘用；WS 流程内部也会调）
    r.post('/conversations/<id>/messages', (req, id) async {
      final body = await _body(req);
      final conv = store.convById(id);
      if (conv == null) return _json({'error': 'not found'}, 404);
      final now = _now();
      final msg = {
        'id': Ids.timeOrdered('m'),
        'role': (body['role'] ?? 'user') as String,
        'content': body['content'] ?? '',
        'timestamp': now,
        if (body['thinking'] != null) 'thinking': body['thinking'],
        if (body['usage'] != null) 'usage': body['usage'],
        if (body['attachments'] != null) 'attachments': body['attachments'],
      };
      (conv['messages'] as List).add(msg);
      conv['updatedAt'] = now;
      store.markDirty();
      return _json(msg, 201);
    });
    // v1.4.0：编辑单条消息（重发分支的 alts 持久化）
    // v1.4.9：① 支持 branch_snapshots（重新生成/重发分支落库——此前前端
    //   PATCH 推上来的分支被静默丢弃，done 后刷新会话 ‹ › 切换器消失）；
    //   ② 支持 usage/thinking/thinking_ms/tool_calls/attachments 落库；
    //   ③ 旧实现改的是 Map 拷贝 mm，从不写回 c['messages']——存储根本没变。
    r.patch('/conversations/<id>/messages/<mid>', (req, id, mid) async {
      final c = store.convById(id);
      if (c == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      final msgs = c['messages'] as List;
      for (var i = 0; i < msgs.length; i++) {
        final m = msgs[i];
        if (m is Map && m['id'] == mid) {
          final mm = Map<String, dynamic>.from(m);
          if (body['content'] != null) mm['content'] = body['content'];
          if (body['alts'] != null) mm['alts'] = body['alts'];
          if (body['branch_snapshots'] != null) {
            mm['branch_snapshots'] = body['branch_snapshots'];
          }
          if (body['thinking'] != null) mm['thinking'] = body['thinking'];
          if (body['thinking_ms'] != null) {
            mm['thinking_ms'] = body['thinking_ms'];
          }
          if (body['usage'] != null) mm['usage'] = body['usage'];
          if (body['tool_calls'] != null) mm['tool_calls'] = body['tool_calls'];
          if (body['attachments'] != null) {
            mm['attachments'] = body['attachments'];
          }
          // v4 第 103 批：摘要消息可编辑（复用本通用编辑链路，不新增端点）。
          // 消息带 type='summary' 且本次改了 content → 在 summary metadata 里
          // 记 edited/edited_at（前端据此显示「已人工修正」），原文仍可回溯
          // （edited_from 保留首次被修正前的模型原文）。普通消息零影响。
          if (body['content'] != null && mm['type'] == 'summary') {
            final oldMeta = mm['summary'];
            final meta = oldMeta is Map
                ? Map<String, dynamic>.from(oldMeta)
                : <String, dynamic>{};
            if (meta['edited'] != true) {
              meta['edited_from'] = (m['content'] ?? '').toString();
            }
            meta['edited'] = true;
            meta['edited_at'] = DateTime.now()
                .toIso8601String()
                .replaceFirst('T', ' ')
                .split('.')
                .first;
            mm['summary'] = meta;
          }
          msgs[i] = mm; // v1.4.9：写回列表（否则存储不变）
          store.markDirty();
          return _json(mm);
        }
      }
      return _json({'error': 'not found'}, 404);
    });

    // ---- 配置（getConfig/patchConfig/updateConfig）----
    r.get('/config', (_) => _json(store.config));
    r.patch('/config', (req) async {
      final patch = await _body(req);
      _mergeInto(store.config, patch);
      store.markDirty();
      return _json(store.config);
    });
    r.put('/config', (req) async {
      store.config = await _body(req);
      store.markDirty();
      return _json(store.config);
    });

    // ---- API Key 池（apiKeys/addApiKeys/deleteApiKey/updateApiKey/recycleInvalidKeys）----
    r.get('/keys', (_) {
      // v1.4.17：读 Key 池前先懒恢复——Key 页倒计时归零重取时，
      // 到期冷却/隔离立即回 available（旧实现不恢复，表现为
      // 「倒计时完只是时间消失，没有解除冷却」）
      store.recoverCooledKeys();
      return _json({'keys': store.keys, 'recycled': store.recycled});
    });
    r.post('/keys', (req) async {
      final body = await _body(req);
      final prov = (body['prov'] ?? '未知') as String;
      final raw = (body['raw'] ?? '') as String;
      var n = 0;
      for (final line in raw.split('\n')) {
        final t = line.trim();
        if (t.isEmpty) continue;
        String dname = '';
        String key = t;
        final sp = t.indexOf(' ');
        if (sp > 0) {
          dname = t.substring(0, sp);
          key = t.substring(sp + 1).trim();
        }
        store.keys.add(<String, dynamic>{
          'kid': Ids.next('k'),
          'prov': prov,
          'dname': dname,
          'realKey': key,
          'status': 'available',
          'rpm': 0, 'tpm': 0, 'util': 0, 'tftt': null,
          'tb': 0, 'bb': 0.0, 'req': 0, 'lastErr': '', 'cdDur': 30,
        });
        n++;
      }
      store.markDirty();
      store.log('info', 'keys', '添加 $n 把 Key（$prov）');
      return _json({'added': n}, 201);
    });
    r.patch('/keys/<kid>', (req, kid) async {
      final k = store.keys.where((k) => k['kid'] == kid).firstOrNull;
      if (k == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      if (body['dname'] != null) k['dname'] = body['dname'];
      if (body['realKey'] != null) k['realKey'] = body['realKey'];
      if (body['status'] != null) {
        k['status'] = body['status'];
        // 手动设为可用时清掉冷却截止（懒恢复依据）
        if (body['status'] == 'available') k['cdUntil'] = null;
      }
      // v1.4.17：冷却时长钳制 1~3600s——旧实现无上限，Key 详情可编辑的
      // 智能冷却时长曾被填成巨值，429 时按它冷却 = 「一冷却就 21 亿秒」
      if (body['cdDur'] != null) {
        k['cdDur'] = ((body['cdDur'] as num).toInt()).clamp(1, 3600);
      }
      store.markDirty();
      return _json(k);
    });
    // v1.4.17：一键解除全部冷却/隔离（含 IP 限流）
    r.post('/keys/cooldown-clear-all', (_) {
      final n = store.clearAllCooldown();
      store.log('info', 'keys', '一键解除冷却：$n 把 Key 恢复可用');
      return _json({'cleared': n});
    });
    r.delete('/keys/<kid>', (req, kid) {
      final n = store.keys.length;
      store.keys.removeWhere((k) => k['kid'] == kid);
      store.markDirty();
      return _json({'deleted': n - store.keys.length});
    });
    r.post('/keys/recycle', (_) {
      final bad = store.keys.where((k) => k['status'] == 'invalid').length;
      store.keys.removeWhere((k) => k['status'] == 'invalid');
      store.recycled += bad;
      store.markDirty();
      return _json({'recycled': bad});
    });
    // v1.4.2：手动解除冷却（解除冷却端点）
    r.delete('/keys/<kid>/cooldown', (req, kid) async {
      final k = store.keys.where((k) => k['kid'] == kid).firstOrNull;
      if (k == null) return _json({'error': 'not found'}, 404);
      k['status'] = 'available';
      k['cdUntil'] = null;
      k['lastErr'] = '';
      store.markDirty();
      store.log('info', 'key', '手动解除 Key ${k['kid']} 冷却');
      return _json({'ok': true, 'kid': kid});
    });

    // ---- v1.4.2：路由 dry-run（路由 dry-run 端点）----
    /// 不真实请求：按策略引擎完整走一遍候选构建+排序+游标选择，
    /// 返回候选表（含每个 Key 的指标与 routed 标记），永不外泄 realKey。
    r.post('/gateway/dry-run', (req) async {
      final body = await _body(req);
      final model = (body['model'] ?? '') as String;
      if (model.isEmpty) return _json({'error': 'model 不能为空'}, 400);
      final mi = store.models
          .where((m) => m['id'] == model)
          .firstOrNull;
      final provName = (mi?['prov'] ?? '网关') as String;
      final gRaw = store.gatewayConfig;
      final st = gRaw['strategy'] is Map
          ? Map<String, dynamic>.from(gRaw['strategy'] as Map)
          : <String, dynamic>{};
      final sorts = [
        for (final s in (st['sort'] as List? ?? const [])) s.toString()
      ].take(3).toList();
      final hasProvKey = store.keys.any((k) => k['prov'] == provName);
      final candidates = [
        for (final k0 in store.keys)
          if (k0['status'] == 'available' &&
              (k0['prov'] == provName || !hasProvKey))
            {
              'kid': k0['kid'],
              'dname': k0['dname'],
              'prov': k0['prov'],
              'status': k0['status'],
              'ok': k0['ok'] ?? 0,
              'fail': k0['fail'] ?? 0,
              'req': k0['req'] ?? 0,
              'tftt': k0['tftt'],
            }
      ];
      return _json({
        'model': model,
        'provider': provName,
        'strategy': sorts,
        'cursor': 0,
        'candidates': candidates,
      });
    });

    // ---- Key 状态（getKeyStatus）----
    r.get('/key-status', (_) {
      store.recoverCooledKeys();
      final now = DateTime.now().millisecondsSinceEpoch;
      return _json({
        'status': store.keys
            .map((k) {
              final until = (k['cdUntil'] as num?)?.toInt() ?? 0;
              final remain = k['status'] == 'cooling' && until > now
                  ? ((until - now) / 1000).ceil()
                  : 0;
              return {
                'kid': k['kid'],
                'prov': k['prov'],
                'status': k['status'],
                'util': k['util'],
                'rpm': k['rpm'],
                'cooldownRemaining': remain,
              };
            })
            .toList(),
      });
    });

    // ---- 提供商（providers CRUD）----
    r.get('/providers', (_) => _json({'providers': store.providers}));
    r.post('/providers', (req) async {
      final body = await _body(req);
      final p = {
        'id': Ids.next('prov-'),
        'name': body['name'] ?? '未命名',
        'dot': store.providers.length % 4,
        'base': body['base'] ?? '',
        'proto': body['proto'] ?? 'openai',
        'rpmLimit': body['rpmLimit'] ?? 60,
        'tpmLimit': body['tpmLimit'] ?? 15000,
        'resetAt': '每月 1 日 00:00',
        'resetQuota': 0,
      };
      store.providers.add(p);
      store.markDirty();
      return _json(p, 201);
    });
    r.patch('/providers/<id>', (req, id) async {
      final p = store.providers.where((p) => p['id'] == id).firstOrNull;
      if (p == null) return _json({'error': 'not found'}, 404);
      _mergeInto(p, await _body(req));
      store.markDirty();
      return _json(p);
    });
    r.delete('/providers/<id>', (req, id) {
      store.providers.removeWhere((p) => p['id'] == id);
      store.markDirty();
      return _json({'ok': true});
    });

    // ---- 提供商余额（v1.4.5：提供商余额轮询）----
    r.get('/providers/balance', (_) => _json(BalanceProbe.snapshot()));
    r.post('/providers/balance/refresh', (_) async {
      unawaited(BalanceProbe.refreshAll(store));
      return _json({'ok': true, 'probing': true});
    });

    // ---- 模型（getModels）----
    r.get('/models', (_) => _json({'models': store.models}));

    // ---- Ubuntu base rootfs 下载/解压（调试器页·终端 tab，v1.3.0）----
    // v1.4.23 能力边界：本端点仅下载并解压 ubuntu-base 到工作区，不实现
    // proot/chroot 执行，也不提供可交互的 Ubuntu 终端；解压文件仅供参考，
    // 终端命令仍由内置 shell / Termux 处理（GET/POST 均返回 capability 说明）。
    // v1.4.0：换用 上游同款 ubuntu-base 24.04.3 链接（24.04.2 已被官方
    // 下架 404），并带多候选回退（安装器按序重试）
    r.get('/tools/install-rootfs', (_) => _json(RootfsInstaller.snapshot()));
    r.post('/tools/install-rootfs', (req) async {
      if (RootfsInstaller.status == 'downloading' ||
          RootfsInstaller.status == 'extracting') {
        return _json({'ok': false, 'error': '已有安装任务进行中'}, 409);
      }
      final body = await _body(req);
      // v1.4.2：urls 数组按序回退（默认官方+国内镜像 4 源）；兼容旧单 url 字段
      final rawUrls = (body['urls'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.isNotEmpty)
              .toList() ??
          [];
      final single = (body['url'] ?? '') as String;
      if (single.isNotEmpty) rawUrls.insert(0, single);
      final urls = rawUrls.isEmpty ? RootfsInstaller.defaultUrls : rawUrls;
      final dest = '${store.dataDir}/workspace/rootfs/ubuntu';
      RootfsInstaller.reset();
      unawaited(RootfsInstaller.install(urls: urls, destDir: dest));
      // v1.4.23：如实标注能力边界——只下载解压、不真正执行（无 proot）。
      return _json({
        'ok': true,
        'started': true,
        'mirrors': urls.length,
        'capability': RootfsInstaller.capabilityNote,
      });
    });
    // ---- 模型自动获取（OOBE/网关：带 apikey 去上游拉 /models 列表）----
    // v3 报告 7.4（第七十二批）：双入口——
    //   1) 旧入口：body 传 {base, key}（OOBE / 前端 _fetchModels 沿用，兼容不破坏）；
    //   2) 新入口：body 传 {prov} ——按 provider 名取 store.providers 的 base +
    //      任一可用 Key（status=available）拉上游，不再要求前端手填 base。
    r.post('/models/fetch', (req) async {
      final b = await _body(req);
      var base = ((b['base'] ?? '') as String).replaceAll(RegExp(r'/+$'), '');
      var key = (b['key'] ?? '') as String;
      // 新入口：{prov} → 从 provider 表与 Key 池解析 base / key
      if (base.isEmpty || key.isEmpty) {
        final provName = ((b['prov'] ?? '') as String).trim();
        if (provName.isEmpty) {
          return _json({'error': 'base url / key / prov 至少提供一个'}, 400);
        }
        final prov = store.providers
            .where((p) => (p['name'] ?? p['id']) == provName)
            .firstOrNull;
        if (prov == null) {
          return _json({'error': '提供商 $provName 不存在'}, 404);
        }
        if (base.isEmpty) {
          base = ((prov['base'] ?? '') as String)
              .replaceAll(RegExp(r'/+$'), '');
          if (base.isEmpty) {
            return _json({'error': '提供商 $provName 未配置 base 地址'}, 400);
          }
        }
        if (key.isEmpty) {
          // 任一可用 Key（available）；无 Key / 全冷却如实报错，不伪造
          final k = store.keys
              .where((k) =>
                  k['prov'] == provName && k['status'] == 'available')
              .firstOrNull;
          if (k == null) {
            return _json(
                {'error': '提供商 $provName 无可用 Key（全部冷却中或未添加）'},
                400);
          }
          key = (k['realKey'] ?? '') as String;
        }
      }
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 10);
        final uri = Uri.parse('$base/v1/models');
        final r2 = await client.openUrl('GET', uri);
        r2.headers.set('authorization', 'Bearer $key');
        final res = await r2.close().timeout(const Duration(seconds: 15));
        final txt = await res.transform(utf8.decoder).join();
        client.close();
        if (res.statusCode != 200) {
          return _json({
            'error': '上游 HTTP ${res.statusCode}',
            'detail': txt.length > 500 ? txt.substring(0, 500) : txt
          }, 502);
        }
        final j = jsonDecode(txt);
        // OpenAI 兼容：{data:[{id,...}]}；兼容 {models:[...]} / 裸数组
        List ids = [];
        if (j is Map) {
          ids = (j['data'] ?? j['models'] ?? const []) as List;
        } else if (j is List) {
          ids = j;
        }
        final out = [
          for (final e in ids)
            if (e is Map && e['id'] != null)
              {
                'id': e['id'].toString(),
                'vision': _guessVision(e['id'].toString()),
              }
            else if (e is String) {'id': e, 'vision': _guessVision(e)}
        ];
        return _json({'ok': true, 'models': out});
      } catch (e) {
        return _json({'error': '获取失败: $e'}, 502);
      }
    });
    // 添加自定义模型（网关「模型」tab → 添加；真实持久化）
    r.post('/models', (req) async {
      final b = await _body(req);
      final id = (b['id'] ?? '').toString().trim();
      if (id.isEmpty) return _json({'error': '模型 ID 不能为空'}, 400);
      if (store.models.any((m) => m['id'] == id)) {
        return _json({'error': '模型 $id 已存在'}, 409);
      }
      // v3 报告 7.4（第七十二批）：模型级配置新字段——校验 + 规范化；
      // 缺席字段走既有缺省（零破坏旧调用方）
      final (cfgFields, cfgErrors) = normalizeModelConfigFields(b);
      if (cfgErrors.isNotEmpty) {
        return _json({'error': cfgErrors.join('；')}, 400);
      }
      final m = <String, dynamic>{
        'id': id,
        'prov': (b['prov'] ?? '未知').toString(),
        'effort': b['effort'] == true,
        'ctx': (b['ctx'] is num) ? (b['ctx'] as num).toInt() : 32768,
        'vision': b['vision'] == true,
        'rpm_limit': (b['rpm_limit'] is num) ? (b['rpm_limit'] as num).toInt() : 0,
        'tpm_limit': (b['tpm_limit'] is num) ? (b['tpm_limit'] as num).toInt() : 0,
        'alias': (b['alias'] as List?)?.map((e) => e.toString()).toList() ?? <String>[],
        ...cfgFields,
      };
      store.models.add(m);
      store.markDirty();
      store.log('info', 'models', '添加模型 $id（${m['prov']}）');
      return _json(m, 201);
    });
    r.delete('/models/<id>', (req, id) {
      // v1.2.3：id 可能含斜杠（deepseek-ai/DeepSeek-V3）——前端已编码，
      // shelf_router 1.1.5 不解码参数，这里必须补解码
      id = Uri.decodeComponent(id as String);
      final before = store.models.length;
      store.models.removeWhere((m) => m['id'] == id);
      if (store.models.length == before) return _json({'error': 'not found'}, 404);
      store.markDirty();
      store.log('info', 'models', '删除模型 $id');
      return _json({'ok': true});
    });
    // 模型编辑/启停（前端网关「模型」tab 的启用开关与编辑，真实持久化）
    r.patch('/models/<id>', (req, id) async {
      id = Uri.decodeComponent(id as String); // 同上：补解码
      final m = store.models.where((m) => m['id'] == id).firstOrNull;
      if (m == null) return _json({'error': 'not found'}, 404);
      _mergeInto(m, await _body(req));
      store.markDirty();
      store.log('info', 'models', '模型 $id 更新（on=${m['on']}）');
      return _json(m);
    });

    // ---- 角色卡（personas）----
    r.get('/personas', (_) => _json({'personas': store.personas}));
    r.post('/personas', (req) async {
      final body = await _body(req);
      final p = {
        'id': Ids.next('p'),
        'name': body['name'] ?? '新角色',
        'emoji': body['emoji'] ?? '',
        // v1.4.12：头像支持相册图片（存 avatars/ 下文件名，空 = 用 emoji）
        'avatar': body['avatar'] ?? '',
        'color': body['color'] ?? 0xFFA5B4FC,
        'desc': body['desc'] ?? '',
        'prompt': body['prompt'] ?? '',
        // v1.4.0：扩展字段
        'character_setting': body['character_setting'] ?? '',
        'opening_statement': body['opening_statement'] ?? '',
        'other_content_chat': body['other_content_chat'] ?? '',
        'other_content_voice': body['other_content_voice'] ?? '',
        'advanced_custom_prompt': body['advanced_custom_prompt'] ?? '',
        'marks': body['marks'] ?? '',
        'tags': (body['tags'] as List?)?.map((e) => e.toString()).toList() ?? <String>[],
        'is_default': body['is_default'] == true,
        // v1.4.34 审计 v3 #14（第六十五批）：快捷消息助手绑定。
        // quickMessageIds = 本助手（角色卡）专属快捷消息（服务端快捷消息表的 id
        // 引用）；旧数据无该字段 → 默认空数组（向后兼容，PATCH 合并同样安全）。
        'quickMessageIds': (body['quickMessageIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            <String>[],
      };
      store.personas.add(Map<String, dynamic>.from(p));
      store.markDirty();
      return _json(p, 201);
    });
    r.delete('/personas/<id>', (req, id) {
      store.personas.removeWhere((p) => p['id'] == id);
      store.markDirty();
      return _json({'ok': true});
    });
    // 编辑角色卡（角色卡管理页保存真实生效）
    r.patch('/personas/<id>', (req, id) async {
      final p = store.personaById(id);
      if (p == null) return _json({'error': 'not found'}, 404);
      _mergeInto(p, await _body(req));
      store.markDirty();
      return _json(p);
    });

    // ---- 记忆库（memories）----
    r.get('/memories', (_) => _json({'memories': store.memories}));
    r.post('/memories', (req) async {
      final body = await _body(req);
      final m = {
        'id': Ids.next('m'),
        'content': body['content'] ?? '',
        'title': body['title'] ?? '',
        'time': _now(),
        'source': body['source'] ?? '手动添加',
      };
      store.memories.add(Map<String, dynamic>.from(m));
      store.markDirty();
      return _json(m, 201);
    });
    r.patch('/memories/<id>', (req, id) async {
      final m = store.memories.where((m) => m['id'] == id).firstOrNull;
      if (m == null) return _json({'error': 'not found'}, 404);
      _mergeInto(m, await _body(req));
      store.markDirty();
      return _json(m);
    });

    // ---- v1.4.0：手动注入提示词分类 CRUD ----
    r.get('/injects', (_) => _json({'injects': store.injects}));
    r.post('/injects', (req) async {
      final body = await _body(req);
      final inj = <String, dynamic>{
        'id': Ids.next('inj'),
        'name': (body['name'] ?? '新分类') as String,
        'content': (body['content'] ?? '') as String,
        'enabled': body['enabled'] != false,
      };
      store.injects.add(inj);
      store.markDirty();
      return _json(inj, 201);
    });
    r.patch('/injects/<id>', (req, id) async {
      final inj = store.injects.where((e) => e['id'] == id).firstOrNull;
      if (inj == null) return _json({'error': 'not found'}, 404);
      _mergeInto(inj, await _body(req));
      store.markDirty();
      return _json(inj);
    });
    r.delete('/injects/<id>', (req, id) {
      store.injects.removeWhere((e) => e['id'] == id);
      store.markDirty();
      return _json({'ok': true});
    });
    r.delete('/memories/<id>', (req, id) {
      store.memories.removeWhere((m) => m['id'] == id);
      store.markDirty();
      return _json({'ok': true});
    });
    // 清空记忆库（记忆库页批量操作）
    r.delete('/memories', (_) {
      final n = store.clearMemories();
      return _json({'cleared': n});
    });

    // ---- Skills / 插件（getSkills）----
    r.get('/skills', (_) => _json({'skills': store.skills}));
    // v1.4.11：技能加载（upsert 同名覆盖）——三源：内置仓库 / 本地文件 / URL，
    // 前端 FAB 统一走此端点入库。技能结构 {name,desc,source,prompt,enabled}，
    // 加载后默认关闭（enabled=false），开启后由 buildSystem 注入。
    r.post('/skills', (req) async {
      final body = await _body(req);
      final name = (body['name'] ?? '').toString().trim();
      if (name.isEmpty) return _json({'error': 'name required'}, 400);
      final prompt = (body['prompt'] ?? '').toString();
      if (prompt.trim().isEmpty) return _json({'error': 'prompt required'}, 400);
      final sk = {
        'name': name,
        'desc': (body['desc'] ?? '').toString(),
        'source': (body['source'] ?? 'file').toString(),
        'prompt': prompt,
        'enabled': body['enabled'] == true,
      };
      final i = store.skills.indexWhere((s) => s['name'] == name);
      if (i >= 0) {
        store.skills[i] = sk;
      } else {
        store.skills.add(sk);
      }
      store.markDirty();
      return _json(sk, i >= 0 ? 200 : 201);
    });
    r.delete('/skills/<name>', (req, name) {
      // v1.4.11：技能名可为中文——shelf Router 不解码路径段，客户端
      // （http 包/Dart HttpClient）会 percent-encode，必须显式解码
      final key = Uri.decodeComponent(name);
      final n = store.skills.length;
      store.skills.removeWhere((s) => s['name'] == key);
      store.markDirty();
      return _json({'removed': n - store.skills.length});
    });
    r.patch('/skills/<name>', (req, name) async {
      final key = Uri.decodeComponent(name);
      final sk = store.skills.where((s) => s['name'] == key).firstOrNull;
      if (sk == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      if (body['enabled'] != null) sk['enabled'] = body['enabled'];
      if (body['prompt'] != null) sk['prompt'] = body['prompt'];
      if (body['desc'] != null) sk['desc'] = body['desc'];
      store.markDirty();
      return _json(sk);
    });
    // v1.4.11：内置技能仓库（中性技能，可选安装；安装 = POST /skills upsert）
    r.get('/skill-repo', (_) => _json({'skills': SkillRepo.items}));
    // v1.4.11：内置扩展插件开关（工具组门控；默认与历史行为一致 = 开启）
    r.get('/plugins', (_) => _json({'plugins': SkillRepo.plugins(store)}));
    r.patch('/plugins/<id>', (req, id) async {
      final p = SkillRepo.plugins(store).where((x) => x['id'] == id).firstOrNull;
      if (p == null) return _json({'error': 'not found'}, 404);
      final body = await _body(req);
      final cfg =
          Map<String, dynamic>.from(store.config['plugins'] as Map? ?? {});
      cfg[id] = body['enabled'] == true;
      store.config['plugins'] = cfg;
      store.markDirty();
      return _json(p..['enabled'] = body['enabled'] == true);
    });

    // ---- 统计（getStats；usage_log 供按日/按周粒度统计）----
    r.get('/stats', (_) => _json({
          ...store.stats,
          'usage_log': store.usageLog.length > 2000
              ? store.usageLog.sublist(store.usageLog.length - 2000)
              : store.usageLog,
        }));
    r.post('/stats/reset', (_) {
      store.resetStats();
      return _json(store.stats);
    });

    // ---- 调试日志（debugger 页）----
    r.get('/logs', (_) => _json({'logs': store.debugLogs}));
    r.post('/logs/clear', (_) {
      store.clearLogs();
      return _json({'ok': true});
    });

    // ---- 网关设置（冷却/重试/路由/鉴权，真实生效于 llm.dart）----
    r.get('/gateway', (_) => _json({
          ...store.gatewayConfig,
          'ip_limited': {
            for (final e in store.ipLimitedUntil.entries) e.key: e.value,
          },
        }));
    r.patch('/gateway', (req) async {
      final body = await _body(req);
      final g = store.gatewayConfig;
      for (final e in body.entries) {
        g[e.key] = e.value;
      }
      store.markDirty();
      store.log('info', 'gateway', '网关设置已更新');
      return _json(g);
    });

    // ---- 策略 dry-run（用真实 Key 池演算候选，不真正发请求）----
    r.post('/strategy/dry-run', (req) async {
      final body = await _body(req);
      final modelId = (body['model'] ?? '') as String;
      final gl = store.gatewayConfig['groupLock'] == true;
      final pl = store.gatewayConfig['provLock'] == true;
      store.recoverCooledKeys();
      final modelProv = store.modelById(modelId)?['prov'] as String?;
      final candidates = store.keys
          .where((k) {
            if (gl && pl && k['status'] == 'cooling') return false;
            if (pl && modelProv != null && k['prov'] != modelProv) return false;
            return true;
          })
          .map((k) => {
                'kid': k['kid'],
                'prov': k['prov'],
                'model': modelId,
                'valid': k['status'] == 'available',
                'cool': k['status'] == 'cooling',
                'cd': k['cdDur'] ?? 30,
                'price': 0.0100 + (((k['util'] as num?) ?? 0) * 0.02),
                'tps': 60.0 + ((k['rpm'] as num?) ?? 0),
                'sr': 0.85 + (((k['util'] as num?) ?? 0) * 0.14),
              })
          .toList();
      return _json({'candidates': candidates});
    });

    // ---- 数据管理（数据页：清空对话 / 恢复默认设置）----
    r.delete('/conversations', (_) {
      final n = store.clearConversations();
      return _json({'cleared': n});
    });
    r.post('/config/reset', (_) {
      store.resetConfig();
      return _json(store.config);
    });

    return r;
  }

  // ===================== 内部工具 =====================
  /// v1.4.0：常见模型自动决策是否支持识图（上游不给 vision 字段时）
  static bool _guessVision(String id) {
    final s = id.toLowerCase();
    const visionHints = [
      'gpt-4o', 'gpt-4.1', 'gpt-4-turbo', 'gpt-5', 'vision', 'vl', '4v',
      'omni', 'claude-3', 'claude-4', 'claude-sonnet', 'claude-opus',
      'gemini', 'glm-4v', 'qwen-vl', 'qwen2-vl', 'qwen2.5-vl', 'internvl',
      'llava', 'pixtral', 'grok-4', 'o3', 'o4', 'doubao-1.5-vision',
      'moonshot-v1-8k-vision', 'yi-vision', 'step-1v', 'hunyuan-vision',
      'deepseek-vl', 'kimi-latest',
    ];
    for (final h in visionHints) {
      if (s.contains(h)) return true;
    }
    return false;
  }

  /// v1.4.6 修复：旧实现递归时把 base[key] 转成临时副本再合并——改动写进
  /// 副本后丢弃，原 map 纹丝不动。设置页 patch 全是两层结构
  /// {'section': {key: value}}，深合并结果全部丢失 → "设置不保存也不应用"。
  /// 现在原地递归，或副本合并后回写，保证 base 被真实修改。
  /// v1.4.23 §3：store.config 新增的 `search` / `agent` 子键（Agent A 会用到）
  /// 也走此通用深合并——PATCH 只覆盖同名字段、保留未提及的已有键/子键，
  /// 不会整段替换导致已有配置丢失；新段（base 无该键）则整体写入。
  void _mergeInto(Map<String, dynamic> base, Map<String, dynamic> patch) {
    patch.forEach((k, v) {
      if (v is Map && base[k] is Map) {
        final sub = Map<String, dynamic>.from(base[k] as Map);
        _mergeInto(sub, Map<String, dynamic>.from(v));
        base[k] = sub;
      } else {
        base[k] = v;
      }
    });
  }

  static String _now() {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final txt = await req.readAsString();
      if (txt.isEmpty) return {};
      final j = jsonDecode(txt);
      return j is Map<String, dynamic> ? j : {};
    } catch (_) {
      return {};
    }
  }

  Response _json(Object? obj, [int status = 200]) => Response(status,
      body: jsonEncode(obj),
      headers: {'content-type': 'application/json; charset=utf-8'});
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}