#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v1.4.27 AOT 冒烟：Rust 核心层 / 广播局域网 / WebUI v2 / 降级 / 旧端点零回归。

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
PORT = 11999
PORT_FALLBACK = 11998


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


def wait_ready(port, expect_version='1.4.27', tries=80):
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
    tmp = tempfile.mkdtemp(prefix='agn-v1427-smoke-')

    # ───────── 第一段：正常 AOT，Rust .so 真实接入 ─────────
    d1 = os.path.join(tmp, 'rust-data')
    os.makedirs(d1, exist_ok=True)
    p1 = start(BIN, PORT, d1, os.path.dirname(BIN))
    try:
        ready, health = wait_ready(PORT)
        checks.append(('health 200 / 版本 1.4.27',
                       ready and health.get('ok') is True,
                       f'{health.get("version") if isinstance(health, dict) else "unreachable"}'))
        if not ready:
            print('[FAIL] 主服务未启动')
            return finish(checks, p1, None, tmp)

        # /api/rust —— 状态 + health
        s, j = call(PORT, 'GET', '/api/rust')
        core = j.get('core', {}) if isinstance(j, dict) else {}
        hlt = j.get('health', {}) if isinstance(j, dict) else {}
        checks.append(('/api/rust 200 + version 1.4.27',
                       s == 200 and j.get('ok') is True and j.get('version') == '1.4.27',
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
                       and j.get('version') == '1.4.27',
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

        # advanced 聚合层零回归（版本已升 1.4.27）
        s, j = call(PORT, 'GET', '/api/advanced/config')
        checks.append(('回归：advanced/config 版本 1.4.27',
                       s == 200 and j.get('ok') is True and j.get('version') == '1.4.27',
                       f'{s} / {j.get("version") if isinstance(j, dict) else "-"}'))
        s, j = call(PORT, 'POST', '/api/advanced/assist', {'kind': 'time'})
        checks.append(('回归：advanced/assist time',
                       s == 200 and j.get('ok') is True and j.get('result'), f'{s}'))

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
                       and health.get('version') == '1.4.27',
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
    finally:
        stop(p2)

    return finish(checks, None, None, tmp)


def finish(checks, p1, p2, tmp):
    passed = sum(1 for _, ok, _ in checks if ok)
    for name, ok, detail in checks:
        print(f'{"[OK]  " if ok else "[FAIL]"} {name}  ({detail})')
    print(f'\n=== v1.4.27 冒烟：{passed}/{len(checks)} 通过 ===')
    shutil.rmtree(tmp, ignore_errors=True)
    return 0 if passed == len(checks) else 1


if __name__ == '__main__':
    raise SystemExit(main())
