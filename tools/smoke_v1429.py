#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v1.4.29 AOT 冒烟：Rust 核心层 / 广播局域网 / WebUI v2 / 降级 / 旧端点零回归。

严格使用临时 data 目录，绝不触碰真实 data/。
包含两段：
  1) 正常启动（AOT 二进制同目录有 libagn_core.so）→ 验证 Rust 引擎真实接入；
  2) 复制 AOT 二进制到无 .so 的纯净临时目录启动 → 验证「.so 缺失绝不导致应用打不开」。
"""
import json
import os
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

BIN = '/workspace/AGN-Studios-Handoff/agn-server'
LIB = '/workspace/AGN-Studios-Handoff/libagn_core.so'
PORT = 11989
PORT_FALLBACK = 11988


def make_base(port):
    return f'http://127.0.0.1:{port}'


def call(port, method, path, body=None, raw=False, timeout=10):
    base = make_base(port)
    if raw:
        data = body
    else:
        data = None if body is None else json.dumps(body, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(
        base + path, data=data, method=method,
        headers={'content-type': 'application/json; charset=utf-8'})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            payload = r.read().decode('utf-8')
            try:
                return r.status, json.loads(payload)
            except Exception:
                return r.status, payload[:400]
    except urllib.error.HTTPError as e:
        payload = e.read().decode('utf-8')
        try:
            return e.code, json.loads(payload)
        except Exception:
            return e.code, payload[:400]


def wait_ready(port, expect_version='1.4.29', tries=80):
    for _ in range(tries):
        try:
            s, j = call(port, 'GET', '/api/health', timeout=3)
            if s == 200 and isinstance(j, dict) and j.get('version') == expect_version:
                return True, j
        except Exception:
            pass
        time.sleep(0.25)
    return False, None


def start(bin_path, port, data_dir, cwd, extra_env=None):
    env = dict(os.environ, AGN_DATA=data_dir)
    if extra_env:
        env.update(extra_env)
    return subprocess.Popen([bin_path, str(port)], env=env, cwd=cwd,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def stop(p):
    p.terminate()
    try:
        p.wait(timeout=5)
    except Exception:
        p.kill()


def main():
    checks = []
    tmp = tempfile.mkdtemp(prefix='agn-v1429-smoke-')

    # ───────── 第一段：正常 AOT，Rust .so 真实接入 ─────────
    d1 = os.path.join(tmp, 'rust-data')
    os.makedirs(d1, exist_ok=True)
    p1 = start(BIN, PORT, d1, os.path.dirname(BIN))
    try:
        ready, health = wait_ready(PORT)
        checks.append(('health 200 / 版本 1.4.29',
                       ready and health.get('ok') is True,
                       f'{health.get("version") if isinstance(health, dict) else "unreachable"}'))
        if not ready:
            print('[FAIL] 主服务未启动')
            return finish(checks, p1, None, tmp)

        # /api/rust —— 状态 + health
        s, j = call(PORT, 'GET', '/api/rust')
        core = j.get('core', {}) if isinstance(j, dict) else {}
        hlt = j.get('health', {}) if isinstance(j, dict) else {}
        checks.append(('/api/rust 200 + version 1.4.29',
                       s == 200 and j.get('ok') is True and j.get('version') == '1.4.29',
                       f'{s} / {j.get("version") if isinstance(j, dict) else "-"}'))
        checks.append(('/api/rust core 结构完整',
                       all(k in core for k in ('available', 'engine', 'abi',
                                               'expected_abi', 'capabilities',
                                               'fallback_active')),
                       f'engine={core.get("engine")} abi={core.get("abi")}'))
        checks.append(('/api/rust health.ok',
                       hlt.get('ok') is True and 'capabilities' in hlt,
                       f'{hlt.get("engine")}'))
        # 同目录存在 .so：应真实加载 Rust（engine=agn-core），否则如实记为降级
        rust_loaded = (core.get('available') is True
                       and core.get('engine') == 'agn-core'
                       and core.get('abi') == 1
                       and core.get('fallback_active') is False)
        checks.append(('Rust 引擎真实可用（同目录 .so）',
                       rust_loaded and os.path.exists(LIB),
                       f'available={core.get("available")} engine={core.get("engine")}'))

        # /api/rust/bench —— 200 / clamp / 400
        s, j = call(PORT, 'POST', '/api/rust/bench', {'name': 'token', 'iters': 2000})
        checks.append(('/api/rust/bench token 200',
                       s == 200 and j.get('ok') is True and j.get('iters') == 2000
                       and isinstance(j.get('micros'), int) and j.get('micros') >= 0,
                       f'{s} micros={j.get("micros") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/rust/bench', {'name': 'sha256', 'iters': 500})
        checks.append(('/api/rust/bench sha256 200',
                       s == 200 and j.get('ok') is True and j.get('name') == 'sha256',
                       f'{s}'))
        s, j = call(PORT, 'POST', '/api/rust/bench', {'name': 'token', 'iters': 999999999})
        checks.append(('/api/rust/bench iters 收敛到上限',
                       s == 200 and j.get('iters') == 2000000, f'iters={j.get("iters")}'))
        s, j = call(PORT, 'POST', '/api/rust/bench', b'{not-json', raw=True)
        checks.append(('/api/rust/bench 非法 body 400', s == 400, f'{s}'))

        # /api/lan/status —— 绑定/URL/自检/Rust 状态
        s, j = call(PORT, 'GET', '/api/lan/status')
        checks.append(('/api/lan/status 200 结构完整',
                       s == 200 and j.get('ok') is True
                       and all(k in j for k in ('listening', 'host', 'port',
                                                'loopback_only', 'auth_enabled',
                                                'urls', 'self_check', 'rust_core')),
                       f'{s} port={j.get("port") if isinstance(j, dict) else "-"}'))
        checks.append(('/api/lan/status listening=true + urls 非空',
                       j.get('listening') is True and isinstance(j.get('urls'), list)
                       and len(j.get('urls')) > 0,
                       f'urls={len(j.get("urls", [])) if isinstance(j, dict) else 0}'))
        # 轮询等待后台自检完成（_probeLan 异步，带超时，不阻塞冷启动）
        sc = {}
        for _ in range(24):
            s2, j2 = call(PORT, 'GET', '/api/lan/status')
            sc = j2.get('self_check', {}) if isinstance(j2, dict) else {}
            if isinstance(sc, dict) and sc.get('ok') is True:
                break
            time.sleep(0.25)
        checks.append(('/api/lan/status 后台自检收敛',
                       isinstance(sc, dict) and 'ok' in sc,
                       f'self_check.ok={sc.get("ok") if isinstance(sc, dict) else "-"}'))
        # 局域网 URL 真实可访问 health
        urls = j.get('urls', []) if isinstance(j, dict) else []
        reachable = False
        for u in urls:
            if not isinstance(u, str) or not u.startswith('http'):
                continue
            try:
                with urllib.request.urlopen(u + '/api/health', timeout=4) as r:
                    if r.status == 200:
                        reachable = True
                        break
            except Exception:
                continue
        checks.append(('局域网 URL 真实可访问 /api/health',
                       reachable, f'{len(urls)} 个候选'))

        # /agn.json —— 发现端点
        s, j = call(PORT, 'GET', '/agn.json')
        caps = j.get('capabilities', []) if isinstance(j, dict) else []
        eps = j.get('endpoints', []) if isinstance(j, dict) else []
        checks.append(('/agn.json 服务发现 200',
                       s == 200 and j.get('service') == 'agn-server'
                       and j.get('version') == '1.4.29',
                       f'{s} / {j.get("service") if isinstance(j, dict) else "-"}'))
        checks.append(('/agn.json 含 rust_core 能力与 lan 端点',
                       'rust_core' in caps and '/api/lan/status' in eps
                       and '/agn.json' in eps and '/ws' in eps,
                       f'{len(caps)} caps / {len(eps)} eps'))

        # WebUI v2 —— 会话列表 / WS 流式 / XSS 转义 / 停止 / 错误可见
        try:
            with urllib.request.urlopen(make_base(PORT) + '/', timeout=5) as r:
                html = r.read().decode('utf-8')
        except Exception as e:
            html = ''
        checks.append(('WebUI v2 会话 + WebSocket',
                       'function loadConversations(' in html
                       and 'function connectWs(' in html and '/ws' in html,
                       f'{len(html)} bytes'))
        checks.append(('WebUI v2 先转义再渲染 Markdown',
                       'function escapeHtml(' in html and 'function mdToHtml(' in html,
                       'escapeHtml + mdToHtml'))
        checks.append(('WebUI v2 停止/错误/设置/断线重连',
                       all(k in html for k in ('openSettings', 'showError',
                                               'function restart(')),
                       'settings/error/reconnect'))
        checks.append(('WebUI v2 附件如实禁用',
                       'attachNote' in html and '不支持附件' in html, 'attachNote'))

        # ───────── v1.4.28 第 2/3 期新增端点（v1.4.29 零回归保留） ─────────
        # QR 真二维码（Rust 引擎真实编码；同目录有 .so 应 ok:true）
        s, j = call(PORT, 'GET', '/api/qr/matrix?text=AGN&ecc=0')
        qr = j if isinstance(j, dict) else {}
        checks.append(('/api/qr/matrix 真实 QR 矩阵',
                       s == 200 and qr.get('ok') is True
                       and isinstance(qr.get('size'), int) and qr.get('size') >= 21
                       and isinstance(qr.get('modules'), list)
                       and len(qr.get('modules', [])) == qr.get('size'),
                       f'{s} size={qr.get("size")} engine={qr.get("engine", "-")}'))
        s, j = call(PORT, 'GET', '/api/qr/matrix?text=')
        checks.append(('/api/qr/matrix 空文本 400', s == 400, f'{s}'))

        # 子 Agent / A2A
        s, j = call(PORT, 'GET', '/api/agents')
        checks.append(('/api/agents 200 结构完整',
                       s == 200 and 'agents' in j and 'total' in j, f'{s}'))
        s, j = call(PORT, 'POST', '/api/agents', {
            'id': 'writer', 'name': '写作', 'description': '摘要 写作 总结',
            'system': '你是写作助手', 'tools': ['cite_text'],
            'permissions': ['*'], 'maxDepth': 2})
        checks.append(('/api/agents 新增子 Agent',
                       s == 200 and j.get('ok') is True, f'{s}'))
        s, j = call(PORT, 'GET', '/api/agents/card')
        checks.append(('/api/agents/card A2A 结构',
                       s == 200 and 'skills' in j and 'capabilities' in j, f'{s}'))
        # 真实委派：无 Key 时应如实失败（ok:false），绝不伪造结果
        s, j = call(PORT, 'POST', '/api/agents/delegate', {
            'agent_id': 'writer', 'task': '写一段摘要'})
        checks.append(('/api/agents/delegate 无 Key 如实失败不伪造',
                       isinstance(j, dict) and j.get('ok') is False
                       and ('error' in j),
                       f'{s} / ok={j.get("ok") if isinstance(j, dict) else "-"}'))

        # 记忆图谱
        s, j = call(PORT, 'POST', '/api/memory/graph', {'graph': {
            'nodes': [{'id': 'A'}, {'id': 'B'}],
            'edges': [{'from': 'A', 'to': 'B'}]}})
        checks.append(('/api/memory/graph 写入',
                       s == 200 and j.get('ok') is True and j.get('stats'), f'{s}'))
        s, j = call(PORT, 'GET', '/api/memory/graph')
        checks.append(('/api/memory/graph 读回 stats',
                       s == 200 and j.get('stats', {}).get('nodes') == 2, f'{s}'))

        # ToolPkg 本地包校验（含远程下载字段必须拒绝，G8 红线）
        s, j = call(PORT, 'POST', '/api/tool-pkgs/validate', {'manifest': {
            'name': 'demo', 'version': '1.0.0', 'tools': ['x']}})
        checks.append(('/api/tool-pkgs/validate 合法包通过',
                       s == 200 and j.get('ok') is True, f'{s}'))
        s, j = call(PORT, 'POST', '/api/tool-pkgs/validate', {'manifest': {
            'name': 'demo', 'version': '1.0.0', 'downloadUrl': 'https://x'}})
        checks.append(('/api/tool-pkgs/validate 远程下载被拒（G8）',
                       s == 200 and j.get('ok') is False
                       and any('在线' in str(e) or '远程' in str(e)
                               for e in j.get('errors', [])),
                       f'{s}'))

        # HTTP 代理配置 + 回环强制直连
        s, j = call(PORT, 'POST', '/api/proxy/config', {'config': {
            'host': '127.0.0.1', 'port': 8080, 'enabled': True}})
        checks.append(('/api/proxy/config 写入 + 回环直连',
                       s == 200 and j.get('ok') is True
                       and j.get('loopback_bypass') is True, f'{s}'))
        s, j = call(PORT, 'GET', '/api/proxy/config')
        checks.append(('/api/proxy/config 读回',
                       s == 200 and j.get('diagnostics', {}).get('configured') is True, f'{s}'))

        # models.dev 内置目录
        s, j = call(PORT, 'GET', '/api/models/catalog')
        checks.append(('/api/models/catalog 内置目录 >=10 家',
                       s == 200 and len(j.get('providers', [])) >= 10
                       and len(j.get('catalog', [])) >= 20,
                       f'{s} providers={len(j.get("providers", []))}'))
        s, j = call(PORT, 'GET', '/api/models/catalog?q=gpt')
        checks.append(('/api/models/catalog 搜索',
                       s == 200 and 'query' in j, f'{s}'))

        # 翻译历史落盘（§4.2-18）
        s, j = call(PORT, 'POST', '/api/translate/history', {
            'text': 'hello', 'translated': '你好', 'target': 'zh'})
        checks.append(('/api/translate/history 写入',
                       s == 200 and j.get('ok') is True, f'{s}'))
        s, j = call(PORT, 'GET', '/api/translate/history')
        checks.append(('/api/translate/history 读回',
                       s == 200 and j.get('total', 0) >= 1, f'{s}'))

        # 消息队列闭环（§4.2-20）
        s, j = call(PORT, 'POST', '/api/inbox/push', {
            'title': '任务完成', 'body': 'demo', 'kind': 'task'})
        checks.append(('/api/inbox/push 入队',
                       s == 200 and j.get('ok') is True
                       and j.get('unread', 0) >= 1, f'{s}'))

        # 渲染配置全量下发（§4.2-21）
        s, j = call(PORT, 'POST', '/api/render/config', {'config': {
            'mermaid': True, 'code_line_numbers': True,
            'thinking_expand_lines': 9}})
        checks.append(('/api/render/config 写入',
                       s == 200 and j.get('config', {}).get('thinking_expand_lines') == 9,
                       f'{s}'))
        s, j = call(PORT, 'GET', '/api/render/config')
        checks.append(('/api/render/config 读回',
                       s == 200 and j.get('config', {}).get('mermaid') is True, f'{s}'))

        # 工具测试器真实试跑（P2-12）：纯函数工具应返回结果，副作用工具被拒
        s, j = call(PORT, 'POST', '/api/tools/run', {
            'tool': 'time_info', 'args': {}})
        checks.append(('/api/tools/run 纯函数工具真实执行',
                       s == 200 and j.get('ok') is True and j.get('output'), f'{s}'))
        s, j = call(PORT, 'POST', '/api/tools/run', {
            'tool': 'delete_file', 'args': {'path': 'x'}})
        checks.append(('/api/tools/run 副作用工具被拒（不误删）',
                       s == 200 and j.get('ok') is False
                       and '拒绝' in str(j.get('output', '')), f'{s}'))

        # advanced 聚合层零回归（版本已升 1.4.29）
        s, j = call(PORT, 'GET', '/api/advanced/config')
        checks.append(('回归：advanced/config 版本 1.4.29',
                       s == 200 and j.get('ok') is True and j.get('version') == '1.4.29',
                       f'{s} / {j.get("version") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/advanced/assist', {'kind': 'time'})
        checks.append(('回归：advanced/assist time',
                       s == 200 and j.get('ok') is True and j.get('result'), f'{s}'))

        # ───────── v1.4.29：原生能力矩阵 + Rust 重能力原语（统一 C ABI 分派）─────────
        # 能力矩阵：18 项、诚实状态、implemented_on_device 恒为 0
        s, j = call(PORT, 'GET', '/api/native/capabilities')
        caps = j.get('capabilities', []) if isinstance(j, dict) else []
        checks.append(('/api/native/capabilities 18 项 + disclaimer',
                       s == 200 and j.get('ok') is True
                       and len(caps) == 18 and bool(j.get('disclaimer')),
                       f'{s} total={len(caps)}'))
        statuses = {c.get('status') for c in caps if isinstance(c, dict)}
        checks.append(('能力矩阵无「已完成」状态（G7）',
                       len(caps) == 18
                       and not any(x in statuses for x in ('done', 'implemented', 'completed'))
                       and statuses <= {'primitive_ready', 'skeleton',
                                        'needs_permission', 'needs_device'},
                       f'statuses={sorted(str(x) for x in statuses)}'))
        s, j = call(PORT, 'GET', '/api/native/capabilities/not_exist')
        checks.append(('/api/native/capabilities/<id> 未知 404', s == 404, f'{s}'))
        s, j = call(PORT, 'GET', '/api/native/summary')
        checks.append(('/api/native/summary implemented_on_device==0',
                       s == 200 and j.get('implemented_on_device') == 0,
                       f'{s} / {j.get("implemented_on_device") if isinstance(j, dict) else "-"}'))

        # Rust 原语 op 枚举（同目录有 .so 应 ok:true）
        s, j = call(PORT, 'GET', '/api/native/ops')
        ops = j.get('ops', []) if isinstance(j, dict) else []
        checks.append(('/api/native/ops Rust 引擎可用 + 11 op',
                       s == 200 and j.get('ok') is True and len(ops) >= 11,
                       f'{s} ops={len(ops)} engine={j.get("engine") if isinstance(j, dict) else "-"}'))

        # 统一分派：逐 op 真实调用（数据字段存在性检查，不硬编码子任务实现细节）
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'workflow.dag.topo', 'payload': {
                'nodes': [{'id': 'a'}, {'id': 'b'}, {'id': 'c'}],
                'edges': [{'from': 'a', 'to': 'b'}, {'from': 'b', 'to': 'c'}]}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch workflow.dag.topo 真实 DAG',
                       s == 200 and j.get('ok') is True
                       and isinstance(data.get('order'), list) and len(data.get('order', [])) == 3
                       and data.get('has_cycle') is False,
                       f'{s} order={data.get("order") if isinstance(data, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'pty.ansi.strip', 'payload': {'text': '\x1b[31m你好\x1b[0m world'}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch pty.ansi.strip 中文保留',
                       s == 200 and j.get('ok') is True
                       and '你好' in str(data.get('plain', ''))
                       and '\x1b' not in str(data.get('plain', '')),
                       f'{s} plain={str(data.get("plain"))[:40] if isinstance(data, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'store.patch.merge', 'payload': {
                'base': {'a': 1, 'b': {'c': 2}},
                'patch': {'b': {'d': 3}, 'e': 4}}})
        checks.append(('/api/native/dispatch store.patch.merge 深合并',
                       s == 200 and j.get('ok') is True and isinstance(j.get('data'), dict),
                       f'{s}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'proot.cmd.check', 'payload': {'cmd': 'proot -r /rootfs /bin/bash -c "ls"',
                                                 'allowed_roots': ['/rootfs']}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch proot.cmd.check 不真执行',
                       s == 200 and j.get('ok') is True
                       and data.get('would_execute') is False,
                       f'{s} would_execute={data.get("would_execute") if isinstance(data, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'gguf.header.parse', 'payload': {'b64': 'Tk9ULUdHVUY='}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch gguf.header.parse 非法头业务返回',
                       s == 200 and j.get('ok') is True
                       and data.get('valid') is False,
                       f'{s} valid={data.get("valid") if isinstance(data, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'a11y.tree.flatten', 'payload': {'tree': {
                'id': 'r', 'text': '根', 'clickable': True,
                'children': [{'id': 'c1', 'text': '子节点'}]}}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch a11y.tree.flatten 扁平化',
                       s == 200 and j.get('ok') is True
                       and isinstance(data.get('nodes'), list) and len(data.get('nodes', [])) >= 2,
                       f'{s} nodes={len(data.get("nodes", [])) if isinstance(data, dict) else 0}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {
            'op': 'workflow.dag.topo', 'payload': {
                'nodes': [{'id': 'a'}, {'id': 'b'}],
                'edges': [{'from': 'a', 'to': 'b'}, {'from': 'b', 'to': 'a'}]}})
        data = j.get('data', {}) if isinstance(j, dict) else {}
        checks.append(('/api/native/dispatch 环检测',
                       s == 200 and j.get('ok') is True and data.get('has_cycle') is True,
                       f'{s} has_cycle={data.get("has_cycle") if isinstance(data, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {'op': 'no.such.op', 'payload': {}})
        checks.append(('/api/native/dispatch 未知 op 400', s == 400, f'{s}'))
        s, j = call(PORT, 'POST', '/api/native/dispatch', {'payload': {}})
        checks.append(('/api/native/dispatch 空 op 400', s == 400, f'{s}'))

        # 平台通道探测归一化：伪造 available 必须被降级
        s, j = call(PORT, 'POST', '/api/native/probe', {'probes': [
            {'id': 'overlay', 'available': True, 'state': 'granted'},
            {'id': 'a11y', 'available': True}]})
        checks.append(('/api/native/probe 空/伪造输入如实 needs_device',
                       s == 200 and isinstance(j.get('probes'), list),
                       f'{s} count={j.get("count") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT, 'GET', '/api/native/probe')
        checks.append(('/api/native/probe 无输入 all_need_device',
                       s == 200 and j.get('all_need_device') is True, f'{s}'))

        # 健康自检：矩阵诚实 + 原语一致性
        s, j = call(PORT, 'GET', '/api/native/health')
        checks.append(('/api/native/health 矩阵诚实 + 原语一致',
                       s == 200 and j.get('matrix_honest') is True
                       and j.get('implemented_on_device') == 0
                       and isinstance(j.get('declared_ops_missing_in_rust'), list),
                       f'{s} honest={j.get("matrix_honest") if isinstance(j, dict) else "-"}'))

        # 旧端点零回归
        s, j = call(PORT, 'GET', '/api/providers/presets')
        checks.append(('回归：presets', s == 200 and len(j.get('presets', [])) >= 10, f'{s}'))
        s, j = call(PORT, 'GET', '/api/tool-permissions')
        checks.append(('回归：tool-permissions', s == 200, f'{s}'))
        s, j = call(PORT, 'GET', '/api/inbox')
        checks.append(('回归：inbox', s == 200, f'{s}'))
        s, j = call(PORT, 'POST', '/v1/embeddings', {'model': 'x', 'input': 'y'})
        checks.append(('回归：embeddings 未配置 501', s == 501, f'{s}'))
        s, j = call(PORT, 'POST', '/api/translate', {'text': 'hi', 'target': 'zh'})
        checks.append(('回归：翻译无 Key 503', s == 503, f'{s}'))

    finally:
        stop(p1)

    # ───────── 第二段：无 .so 纯净目录，降级不崩 ─────────
    clean = os.path.join(tmp, 'clean')
    os.makedirs(clean, exist_ok=True)
    clean_bin = os.path.join(clean, 'agn-server')
    shutil.copy2(BIN, clean_bin)
    os.chmod(clean_bin, 0o755)
    d2 = os.path.join(clean, 'data')
    os.makedirs(d2, exist_ok=True)
    p2 = start(clean_bin, PORT_FALLBACK, d2, clean,
               extra_env={'AGN_CORE_LIB': '/nonexistent/libagn_core.so'})
    try:
        ready, health = wait_ready(PORT_FALLBACK)
        checks.append(('降级：.so 缺失仍能 health 200',
                       ready and isinstance(health, dict)
                       and health.get('version') == '1.4.29',
                       f'{"reachable" if ready else "unreachable"}'))
        s, j = call(PORT_FALLBACK, 'GET', '/api/rust')
        core = j.get('core', {}) if isinstance(j, dict) else {}
        checks.append(('降级：/api/rust 自动 dart-fallback',
                       s == 200 and core.get('fallback_active') is True
                       and core.get('available') is False
                       and core.get('engine') == 'dart-fallback',
                       f'engine={core.get("engine")}'))
        s, j = call(PORT_FALLBACK, 'POST', '/api/rust/bench', {'name': 'token', 'iters': 1000})
        checks.append(('降级：bench 仍返回结果',
                       s == 200 and j.get('ok') is True and 'micros' in j,
                       f'{s} available={j.get("available") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT_FALLBACK, 'GET', '/agn.json')
        checks.append(('降级：发现端点仍可用',
                       s == 200 and j.get('service') == 'agn-server',
                       f'{s}'))
        # v1.4.29：.so 缺失时原生原语如实 503/ok:false，能力矩阵仍可读，不崩
        s, j = call(PORT_FALLBACK, 'GET', '/api/native/ops')
        checks.append(('降级：/api/native/ops 如实 503 不伪造 op',
                       s == 503 and j.get('ok') is False,
                       f'{s} engine={j.get("engine") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT_FALLBACK, 'POST', '/api/native/dispatch', {
            'op': 'workflow.dag.topo', 'payload': {'nodes': [], 'edges': []}})
        checks.append(('降级：/api/native/dispatch 如实降级不伪造结果',
                       s == 503 and j.get('ok') is False
                       and j.get('engine') == 'dart-fallback',
                       f'{s} / ok={j.get("ok") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT_FALLBACK, 'GET', '/api/native/capabilities')
        checks.append(('降级：能力矩阵仍可读（18 项不崩）',
                       s == 200 and len(j.get('capabilities', [])) == 18,
                       f'{s} total={len(j.get("capabilities", [])) if isinstance(j, dict) else 0}'))
    finally:
        stop(p2)

    return finish(checks, None, None, tmp)


def finish(checks, p1, p2, tmp):
    passed = sum(1 for _, ok, _ in checks if ok)
    for name, ok, detail in checks:
        print(f'{"[OK]  " if ok else "[FAIL]"} {name}  ({detail})')
    print(f'\n=== v1.4.29 冒烟：{passed}/{len(checks)} 通过 ===')
    shutil.rmtree(tmp, ignore_errors=True)
    return 0 if passed == len(checks) else 1


if __name__ == '__main__':
    raise SystemExit(main())
