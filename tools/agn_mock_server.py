#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
AGN Mock Server —— 本地伪造服务端（客户端全链路测试用）
====================================================

用途：
  在电脑上运行本脚本，AGN Studios App「设置 → 后端 → 连接外部设备」填入
  电脑 IP + 端口后，聊天流量全部打到本 Mock。浏览器打开 http://<IP>:<端口>/
  是控制台：一键切换预设场景（正常回复 / 思考+正文 / 思考+工具穿插 / 卡住 /
  快速输出 / 部分输出后失败 / 报错 / 重试风暴 / 长输出 / 原生桥接 / 自定义脚本），
  参数可调（chunk 大小、间隔、卡住秒数、正文与思考文本、工具名/参数/结果）。

协议对齐（与 agn-server v1.4.23 源码逐字段核对）：
  REST   GET /api/health|config|conversations|keys|providers|models|gateway|
              key-status|personas|memories|injects|logs|stats|skills|skill-repo|
              plugins|files/raw
         POST /api/files/upload?name=<存储名>（原始字节 body）
         POST /api/keys/cooldown-clear-all、/api/gateway/dry-run、其余 CRUD 200
         /api/config 必须返回 server.start_local=false，否则客户端会覆盖远程模式
  WS     /ws：下发 hello；收 chat/cancel/ping/bridge_result；
         事件 hello/status/reasoning/text_chunk/tool_call/tool_result/bridge/
         terminal_log/file_write/memory_changed/done/error，全部带 conversation_id
         done{content,message_id,thinking,usage,tool_calls,parts,cancelled?}
         parts=[{kind:text|thinking,text},{kind:tool,call:{id,name,arguments,at,output,success}}]
         error 前把已生成 partial 写入会话（对齐真实后端 persistFailure，
         前端 error 后会 _selectConv 重取，看不到落库内容就会"吞消息"）
         cancel → 已发内容收尾 done{cancelled:true}（对齐真实后端 _finish）

运行：
  python3 agn_mock_server.py                # 默认端口 11828，监听 0.0.0.0
  python3 agn_mock_server.py --port 18930
  python3 agn_mock_server.py --selftest     # 内嵌 WS 客户端全场景自测

安全提示：本工具无鉴权（方便手机直连），仅限局域网自用，勿暴露公网。
仅用 Python 标准库（手写 RFC6455 WebSocket），Windows / macOS / Linux 通用。
"""

import argparse
import base64
import hashlib
import json
import socket
import struct
import sys
import threading
import time
from collections import deque
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MOCK_VERSION_TAG = "mock"


def now_iso():
    return datetime.now().strftime("%Y-%m-%d %H:%M:%S")


# ======================================================================
# 全局状态
# ======================================================================

class State:
    def __init__(self):
        self.lock = threading.RLock()
        self.version = "1.4.23"
        self.port = 11828
        self.logs = deque(maxlen=400)
        self.log_seq = 0
        self.ws_clients = 0
        self.cancel_by_conv = {}
        self.bridge_results = {}       # call_id -> {'output','success'}
        self.bridge_waiters = {}       # call_id -> threading.Event
        self.uploads = {}              # 存储名 -> bytes
        self.conversations = []        # 与真实落库同形
        self.scenario = "think_tool_text"
        self.params = dict(DEFAULT_PARAMS)
        # 演示 Key 池（available，不触发客户端轮询；仅供网关页有内容可看）
        self.keys = [
            {"kid": "mock-1", "dname": "Mock Key 1", "realKey": "sk-mock-****1111",
             "prov": "Mock 提供商", "status": "available", "cdDur": 60,
             "rpm": 0, "tpm": 0, "util": 0.0, "tftt": 120, "tb": 0.0, "bb": 0.0,
             "req": 3, "lastErr": "", "cdUntil": 0, "ok": 3, "fail": 0},
            {"kid": "mock-2", "dname": "Mock Key 2", "realKey": "sk-mock-****2222",
             "prov": "Mock 提供商", "status": "available", "cdDur": 60,
             "rpm": 0, "tpm": 0, "util": 0.0, "tftt": 95, "tb": 0.0, "bb": 0.0,
             "req": 5, "lastErr": "", "cdUntil": 0, "ok": 5, "fail": 0},
        ]

    # ---------- 日志 ----------
    def log(self, kind, msg):
        with self.lock:
            self.log_seq += 1
            self.logs.append({"n": self.log_seq, "t": now_iso(),
                              "kind": kind, "msg": msg})
        print(f"[{now_iso()}] [{kind}] {msg}", flush=True)

    def logs_since(self, since):
        with self.lock:
            return [e for e in self.logs if e["n"] > since]

    # ---------- 会话（真实落库同形） ----------
    def find_conv(self, cid):
        for c in self.conversations:
            if c["id"] == cid:
                return c
        return None

    def ensure_conv(self, cid, title=""):
        with self.lock:
            c = self.find_conv(cid) if cid else None
            if c is None:
                cid = cid or f"c{int(time.time() * 1000)}"
                c = {"id": cid, "title": title or "新对话", "group": "",
                     "createdAt": now_iso(), "updatedAt": now_iso(),
                     "messages": []}
                self.conversations.append(c)
            return c

    def append_msg(self, cid, msg, title=""):
        with self.lock:
            c = self.ensure_conv(cid, title)
            c["messages"].append(msg)
            c["updatedAt"] = now_iso()
            if title and c["title"] in ("新对话", ""):
                c["title"] = title
            return c["id"]

    def user_msg(self, text, attachments=None):
        m = {"id": f"m{int(time.time()*1000)}u", "role": "user",
             "content": text, "timestamp": now_iso()}
        if attachments:
            m["attachments"] = attachments
        return m

    def ai_msg(self, msg_id, text, thinking=None, usage=None,
               tool_calls=None, parts=None):
        m = {"id": msg_id, "role": "assistant", "content": text,
             "timestamp": now_iso()}
        if thinking:
            m["thinking"] = thinking
        if usage:
            m["usage"] = usage
        if tool_calls:
            m["tool_calls"] = tool_calls
        if parts:
            m["parts"] = parts
        return m

    def is_cancelled(self, conv_id):
        with self.lock:
            return self.cancel_by_conv.get(conv_id, False)


# ======================================================================
# 默认 config（形状对齐 store.defaultConfig；start_local 必须 false——
# 客户端 getConfig 后 applyServerConfig，若为 true 会覆盖远程地址起内嵌后端）
# ======================================================================

def default_config():
    return {
        "general": {"language": "中文（简体）", "theme_mode": "dark",
                    "theme_color": "淡蓝紫", "pure_black": True,
                    "font_scale": "标准", "bubble_style": "圆角",
                    "show_timestamp": True, "msg_animation": True,
                    "waifu": False, "enter_to_send": True, "stream": True},
        "waifu": {"appearance_desc": "", "custom_prompt": "",
                  "emoticons": True, "selfie": False,
                  "typing_speed": 60, "strip_punctuation": False},
        "server": {"start_local": False, "remote_addr": "", "remote_port": 11828,
                   "broadcast_lan": False, "auto_connect": True,
                   "timeout": 10, "heartbeat": 15,
                   "webui_enabled": True, "webui_port": 11828},
        "agent": {"selected_model": "mock-chat", "temperature": 0.7,
                  "top_p": 0.9, "max_tokens": 8192, "summary_model": "auto",
                  "title_model": "auto", "system_prompt": ""},
        "debugger": {"level": "normal"},
        "usage_warn": {"threshold": 100000},
    }


# ======================================================================
# 场景定义
# ======================================================================

DEFAULT_PARAMS = {
    "text": ("收到！我是 **Mock 上游** 模型，这是一条预设回复。\n\n"
             "- 列表项一\n- 列表项二\n\n"
             "```dart\nprint('代码块渲染测试');\n```\n\n"
             "还可以测试 **加粗**、*斜体*、`行内代码` 与表格：\n\n"
             "| 参数 | 值 |\n|---|---|\n| 场景 | normal |\n| 来源 | Mock |\n\n"
             "在右侧控制台改这段文本，或切换其他场景。"),
    "thinking": ("用户发来了一条消息，我先分析意图……\n"
                 "这是 Mock 生成的思考内容，用来测试思考卡片的流式渲染、"
                 "「已思考 x 秒」计时与尾部五行自动展开。"),
    "chunk": 3,
    "interval": 30,
    "preface_delay": 0,
    "stall": 5,
    "retry_times": 3,
    "paragraphs": 30,
    "fail_after": 8,
    "tool_name": "web_search",
    "tool_args": "{\"query\": \"AGN Studios\"}",
    "tool_output": "搜索完成：AGN Studios 是一个 Flutter + Dart/shelf 的 "
                   "本地 AI 助手项目（Mock 预设结果）。",
    "tool_ok": True,
    "bridge_tool": "get_battery",
    "bridge_args": "{}",
    "error_message": ("上游调用失败：HTTP 429 Too Many Requests（Mock 模拟错误）。"
                      "已保留 AI 已生成的内容；请检查 API Key 与提供商 base 地址，"
                      "或稍后重试。"),
    "custom": json.dumps([
        {"t": "status", "state": "generating", "msg": "正在生成回复..."},
        {"t": "sleep", "sec": 0.5},
        {"t": "text", "text": "自定义脚本：第一步。"},
        {"t": "terminal", "cmd": "echo hello", "out": "hello"},
        {"t": "text", "text": "第二步完成。"},
        {"t": "memory"},
    ], ensure_ascii=False, indent=1),
}

# 每个场景在控制台展示的参数项
SCENARIOS = {
    "normal": {"label": "正常回复", "desc": "文本逐块流式输出，测基础渲染",
               "uses": ["text", "chunk", "interval", "preface_delay"]},
    "think_reply": {"label": "思考 → 正文", "desc": "reasoning 先出、正文后出",
                    "uses": ["thinking", "text", "chunk", "interval"]},
    "think_tool_text": {"label": "思考+工具穿插", "desc": "思考-正文-工具-正文按序穿插",
                        "uses": ["thinking", "text", "chunk", "interval",
                                 "tool_name", "tool_args", "tool_output", "tool_ok"]},
    "stall_start": {"label": "开始前卡住", "desc": "延迟 N 秒才出首字（测等待/终止）",
                    "uses": ["stall", "text"]},
    "stall_mid": {"label": "中途卡住", "desc": "输出一半停 N 秒再继续",
                  "uses": ["text", "stall"]},
    "burst": {"label": "快速输出", "desc": "整段一次性发出（测渲染性能）",
              "uses": ["text"]},
    "partial_fail": {"label": "部分输出后失败", "desc": "先流几块再报错（测不吞内容）",
                     "uses": ["text", "chunk", "interval", "fail_after",
                              "error_message"]},
    "error": {"label": "直接报错", "desc": "不发内容直接 error 红框",
              "uses": ["error_message"]},
    "retry_storm": {"label": "重试风暴", "desc": "连续 N 次重试状态条再成功",
                    "uses": ["retry_times", "text"]},
    "long_output": {"label": "长输出", "desc": "生成 N 段长文（测滚动/性能）",
                    "uses": ["paragraphs", "chunk", "interval"]},
    "bridge": {"label": "原生桥接", "desc": "下发 bridge 等前端 MethodChannel 回传",
               "uses": ["text", "bridge_tool", "bridge_args"]},
    "custom": {"label": "自定义脚本", "desc": "手写事件序列 JSON，完全自由",
               "uses": ["custom"]},
}

CUSTOM_STEP_TYPES = {"status", "sleep", "text", "reasoning", "tool",
                     "bridge", "terminal", "memory", "error", "file_write"}


# ======================================================================
# 全局单例（须在 DEFAULT_PARAMS / SCENARIOS 之后实例化）
# ======================================================================

STATE = State()
STATE.config = default_config()


def build_steps(scenario, p, req):
    """把场景 + 参数编译成事件步骤序列。chunk 切分由 Runner 统一处理。"""
    s = []
    st = {"t": "status", "state": "generating", "msg": "正在生成回复..."}
    text = p["text"]
    half = max(1, len(text) // 2)
    if req.get("search"):
        s.append({"t": "status", "state": "searching", "msg": "正在联网搜索…"})
    s.append(st)
    if p.get("preface_delay", 0):
        s.append({"t": "sleep", "sec": float(p["preface_delay"])})

    if scenario == "normal":
        s.append({"t": "text", "text": text})
    elif scenario == "think_reply":
        s.append({"t": "reasoning", "text": p["thinking"]})
        s.append({"t": "text", "text": text})
    elif scenario == "think_tool_text":
        if p["thinking"]:
            s.append({"t": "reasoning", "text": p["thinking"]})
        s.append({"t": "text", "text": text[:half]})
        s.append({"t": "tool", "name": p["tool_name"],
                  "args": _safe_json(p["tool_args"]),
                  "output": p["tool_output"], "ok": bool(p["tool_ok"])})
        s.append({"t": "text", "text": text[half:]})
    elif scenario == "stall_start":
        s.append({"t": "sleep", "sec": float(p["stall"])})
        s.append({"t": "text", "text": text})
    elif scenario == "stall_mid":
        s.append({"t": "text", "text": text[:half]})
        s.append({"t": "sleep", "sec": float(p["stall"])})
        s.append({"t": "text", "text": text[half:]})
    elif scenario == "burst":
        s.append({"t": "text", "text": text, "burst": True})
    elif scenario == "partial_fail":
        cut = min(len(text), max(1, int(p["fail_after"]) * max(1, int(p["chunk"]))))
        s.append({"t": "text", "text": text[:cut]})
        s.append({"t": "error", "msg": p["error_message"]})
    elif scenario == "error":
        s.append({"t": "error", "msg": p["error_message"]})
    elif scenario == "retry_storm":
        n = max(1, int(p["retry_times"]))
        for i in range(1, n + 1):
            s.append({"t": "sleep", "sec": 1.2})
            s.append({"t": "status", "state": "retrying",
                      "msg": f"重试中…[{i}/{n}]（已重试 {i} 次）",
                      "retry": {"i": i, "total": n, "kind": "key",
                                "tried": i, "keys": max(i, 1)}})
        s.append({"t": "text", "text": text})
    elif scenario == "long_output":
        n = max(1, int(p["paragraphs"]))
        para = ("这是第 %d 段长文输出，用于测试长内容下的列表渲染性能、"
                "滚动跟随与内存占用。Mock 上游持续逐块发送文本，观察是否掉帧、"
                "是否漏块、终止按钮是否随时可用。\n\n")
        s.append({"t": "text", "text": "".join(para % (i + 1) for i in range(n))})
    elif scenario == "bridge":
        s.append({"t": "text", "text": "我先读取你的设备信息…"})
        s.append({"t": "bridge", "tool": p["bridge_tool"],
                  "args": _safe_json(p["bridge_args"])})
        s.append({"t": "text", "text": "设备信息已通过原生桥接获取完毕。"})
    elif scenario == "custom":
        try:
            steps = json.loads(p["custom"])
            for stp in steps:
                if isinstance(stp, dict) and stp.get("t") in CUSTOM_STEP_TYPES:
                    s.append(dict(stp))
        except (ValueError, TypeError):
            s.append({"t": "error", "msg": "自定义脚本 JSON 解析失败（见控制台）"})
    s.append({"t": "__end__"})
    return s


def _safe_json(v):
    if isinstance(v, dict):
        return v
    try:
        return json.loads(v)
    except (ValueError, TypeError):
        return {"raw": str(v)}


def chunkify(text, size, burst=False):
    if burst or not text:
        return [text] if text else []
    size = max(1, int(size))
    return [text[i:i + size] for i in range(0, len(text), size)]


# ======================================================================
# WebSocket 帧编解码（RFC6455，服务端不 mask、客户端必 mask）
# ======================================================================

def ws_accept(key):
    digest = hashlib.sha1((key + WS_GUID).encode()).digest()
    return base64.b64encode(digest).decode()


def ws_encode_text(payload: bytes) -> bytes:
    n = len(payload)
    if n < 126:
        head = struct.pack("!BB", 0x81, n)
    elif n < 65536:
        head = struct.pack("!BBH", 0x81, 126, n)
    else:
        head = struct.pack("!BBQ", 0x81, 127, n)
    return head + payload


def _read_exact(rfile, n):
    buf = b""
    while len(buf) < n:
        chunk = rfile.read(n - len(buf))
        if not chunk:
            raise ConnectionError("ws 连接中断")
        buf += chunk
    return buf


def ws_read_frame(rfile):
    """返回 (fin, opcode, payload)。"""
    b1, b2 = _read_exact(rfile, 2)
    fin = bool(b1 & 0x80)
    opcode = b1 & 0x0F
    masked = bool(b2 & 0x80)
    ln = b2 & 0x7F
    if ln == 126:
        (ln,) = struct.unpack("!H", _read_exact(rfile, 2))
    elif ln == 127:
        (ln,) = struct.unpack("!Q", _read_exact(rfile, 8))
    mask = _read_exact(rfile, 4) if masked else None
    payload = _read_exact(rfile, ln) if ln else b""
    if mask:
        payload = bytes(c ^ mask[i % 4] for i, c in enumerate(payload))
    return fin, opcode, payload


# ======================================================================
# 聊天场景执行器（对齐 chat.dart + llm.dart 事件流）
# ======================================================================

class ChatRunner(threading.Thread):
    def __init__(self, send_fn, req):
        super().__init__(daemon=True)
        self.send = send_fn
        self.req = req
        self.conv_id = str(req.get("conversation_id") or "")
        self.text = ""
        self.thinking = ""
        self.parts = []
        self.tool_calls = []
        self.cancelled = False
        self.failed = False

    # ---- 事件发射（全部带 conversation_id，对齐 chat.dart emit）----
    def emit(self, ev):
        ev = dict(ev)
        ev.setdefault("conversation_id", self.conv_id)
        STATE.log("ws>", json.dumps(ev, ensure_ascii=False)[:300])
        try:
            self.send(json.dumps(ev, ensure_ascii=False))
        except OSError:
            pass

    def append_part(self, kind, delta):
        if not delta:
            return
        if self.parts and self.parts[-1]["kind"] == kind:
            self.parts[-1]["text"] += delta
        else:
            self.parts.append({"kind": kind, "text": delta})

    def run(self):
        p = dict(STATE.params)
        steps = build_steps(STATE.scenario, p, self.req)
        STATE.log("chat", f"会话 {self.conv_id or '(新)'} 开始 · "
                          f"场景={STATE.scenario} · "
                          f"内容={str(self.req.get('content',''))[:40]!r}")
        # 用户消息落库（attachments 存储名透传；conv 为空时生成新 id）
        attachments = self.req.get("attachments") or None
        content = str(self.req.get("content") or "")
        self.conv_id = STATE.append_msg(self.conv_id,
                                        STATE.user_msg(content, attachments),
                                        title=content[:12])
        try:
            for step in steps:
                if STATE.is_cancelled(self.conv_id):
                    return self.finish_cancel()
                t = step["t"]
                if t == "__end__":
                    break
                elif t == "status":
                    ev = {"type": "status", "state": step.get("state", "generating"),
                          "message": step.get("msg", "")}
                    if step.get("retry"):
                        ev["retry"] = step["retry"]
                    self.emit(ev)
                elif t == "sleep":
                    self._sleep(step.get("sec", 1))
                elif t == "reasoning":
                    for c in chunkify(step["text"],
                                      1 if step.get("burst") else int(p["chunk"]),
                                      step.get("burst", False)):
                        if STATE.is_cancelled(self.conv_id):
                            return self.finish_cancel()
                        self.emit({"type": "reasoning", "content": c})
                        self.thinking += c
                        self.append_part("thinking", c)
                        self._pace(p, step)
                elif t == "text":
                    for c in chunkify(step["text"],
                                      1 if step.get("burst") else int(p["chunk"]),
                                      step.get("burst", False)):
                        if STATE.is_cancelled(self.conv_id):
                            return self.finish_cancel()
                        self.emit({"type": "text_chunk", "content": c})
                        self.text += c
                        self.append_part("text", c)
                        self._pace(p, step)
                elif t == "tool":
                    self.run_tool(step)
                elif t == "bridge":
                    self._bridge(step)
                elif t == "terminal":
                    self.emit({"type": "terminal_log", "cmd": step.get("cmd", ""),
                               "output": step.get("out", "")})
                elif t == "memory":
                    self.emit({"type": "memory_changed"})
                elif t == "file_write":
                    self.emit({"type": "file_write", "info": step.get("info", "")})
                elif t == "error":
                    self.failed = True
                    self.emit({"type": "error", "message": step.get("msg", "Mock 错误")})
                    break
        except (OSError, ValueError) as e:
            STATE.log("warn", f"场景执行异常: {e}")
        if self.failed:
            self.persist_partial()
            return
        self.finish_done()

    # ---- 工具：call 后立即 result（对齐 tool_call→tool_result 事件对）----
    def run_tool(self, step):
        call_id = f"call_{int(time.time() * 1000)}"
        at = len(self.text)
        self.emit({"type": "tool_call", "name": step["name"],
                   "arguments": step["args"], "id": call_id, "at": at})
        ok = bool(step.get("ok", True))
        output = step.get("output", "")
        self.tool_calls.append({"id": call_id, "name": step["name"],
                                "arguments": step["args"],
                                "output": output, "success": ok, "at": at})
        self.parts.append({"kind": "tool",
                           "call": {"id": call_id, "name": step["name"],
                                    "arguments": step["args"], "at": at,
                                    "output": output, "success": ok}})
        self.emit({"type": "tool_result", "id": call_id, "name": step["name"],
                   "success": ok, "output": output, "at": at})

    def _bridge(self, step):
        call_id = f"br{int(time.time() * 1000)}"
        ev = threading.Event()
        with STATE.lock:
            STATE.bridge_waiters[call_id] = ev
        self.emit({"type": "bridge", "call_id": call_id,
                   "tool": step.get("tool", ""), "args": step.get("args", {})})
        STATE.log("bridge", f"下发原生桥接 {step.get('tool')}（等前端回传，最长 12s）")
        got = ev.wait(timeout=12)
        with STATE.lock:
            STATE.bridge_waiters.pop(call_id, None)
            res = STATE.bridge_results.pop(call_id, None)
        at = len(self.text)
        if got and res:
            ok, output = bool(res.get("success")), res.get("output", "")
        else:
            ok, output = False, "桥接超时（前端未响应，Mock 模拟）"
        self.tool_calls.append({"id": call_id, "name": step.get("tool", ""),
                                "arguments": step.get("args", {}),
                                "output": output, "success": ok, "at": at})
        self.parts.append({"kind": "tool",
                           "call": {"id": call_id, "name": step.get("tool", ""),
                                    "arguments": step.get("args", {}), "at": at,
                                    "output": output, "success": ok}})
        self.emit({"type": "tool_result", "id": call_id,
                   "name": step.get("tool", ""), "success": ok,
                   "output": output, "at": at})

    # ---- 节奏 ----
    def _pace(self, p, step):
        if not step.get("burst"):
            interval = float(p.get("interval", 30))
            if interval > 0:
                self._sleep(interval / 1000.0)

    def _sleep(self, sec):
        end = time.time() + max(0.0, float(sec))
        while time.time() < end:
            if STATE.is_cancelled(self.conv_id):
                return
            time.sleep(min(0.05, max(0.0, end - time.time())))

    # ---- 收尾（对齐 llm.dart _finish / persistFailure / cancel 路径）----
    def usage(self):
        prompt = len(str(self.req.get("content") or "")) + 18
        return {"prompt_tokens": prompt,
                "completion_tokens": len(self.text),
                "total_tokens": prompt + len(self.text)}

    def finish_done(self):
        msg_id = f"m{int(time.time() * 1000)}a"
        usage = self.usage()
        STATE.append_msg(self.conv_id,
                         STATE.ai_msg(msg_id, self.text,
                                      thinking=self.thinking or None,
                                      usage=usage,
                                      tool_calls=self.tool_calls or None,
                                      parts=self.parts or None))
        STATE.log("chat", f"会话 {self.conv_id} 完成 · 正文 {len(self.text)} 字 · "
                          f"思考 {len(self.thinking)} 字 · 工具 "
                          f"{len(self.tool_calls)} 次")
        ev = {"type": "done", "content": self.text, "message_id": msg_id,
              "thinking": self.thinking or None, "usage": usage,
              "tool_calls": self.tool_calls,
              "conversation_id": self.conv_id}
        if self.parts:
            ev["parts"] = self.parts
        self.emit(ev)

    def finish_cancel(self):
        self.cancelled = True
        if self.text or self.thinking or self.parts:
            self.persist_partial()
            ev = {"type": "done", "content": self.text, "cancelled": True,
                  "usage": self.usage(), "tool_calls": self.tool_calls,
                  "conversation_id": self.conv_id}
            if self.parts:
                ev["parts"] = self.parts
        else:
            ev = {"type": "done", "content": "", "cancelled": True,
                  "conversation_id": self.conv_id}
        STATE.log("chat", f"会话 {self.conv_id} 已取消")
        self.emit(ev)
        with STATE.lock:
            STATE.cancel_by_conv.pop(self.conv_id, None)

    def persist_partial(self):
        """error 前落库 partial（对齐 persistFailure：前端 error 后会重取）。"""
        if not (self.text or self.thinking or self.parts):
            return
        STATE.append_msg(self.conv_id,
                         STATE.ai_msg(f"m{int(time.time()*1000)}f", self.text,
                                      thinking=self.thinking or None,
                                      tool_calls=self.tool_calls or None,
                                      parts=self.parts or None))
        STATE.log("chat", f"会话 {self.conv_id} 失败前已保留 {len(self.text)} 字")


# ======================================================================
# HTTP Handler（REST + WS 升级 + 控制台）
# ======================================================================

class MockHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "AGN-Mock/1.0"

    # ---------- 基础 ----------
    def log_message(self, fmt, *args):  # 静默默认访问日志（走 STATE.log）
        pass

    def _json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _body_json(self):
        raw = self._body()
        if not raw:
            return {}
        try:
            return json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return {}

    # ---------- 路由 ----------
    def do_GET(self):
        self._route("GET")

    def do_POST(self):
        self._route("POST")

    def do_PUT(self):
        self._route("PUT")

    def do_PATCH(self):
        self._route("PATCH")

    def do_DELETE(self):
        self._route("DELETE")

    def do_OPTIONS(self):
        self.send_response(200)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods",
                         "GET, POST, PUT, PATCH, DELETE, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _route(self, method):
        try:
            url = urlparse(self.path)
            path = url.path
            qs = {k: v[0] for k, v in parse_qs(url.query).items()}

            # --- WebSocket 升级 ---
            if path == "/ws" and method == "GET":
                if (self.headers.get("Upgrade") or "").lower() == "websocket":
                    return self._ws_session()
                return self._json({"error": "expected websocket upgrade"}, 400)

            # --- 控制台 ---
            if method == "GET" and path in ("/", "/console", "/index.html"):
                return self._console_page()
            if path.startswith("/console/api/"):
                return self._console_api(method, path, qs)

            if path.startswith("/api/"):
                return self._api(method, path, qs)

            return self._json({"error": "not found", "path": path}, 404)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # 任何异常不让线程崩
            try:
                self._json({"error": f"{type(e).__name__}: {e}"}, 500)
            except OSError:
                pass
            STATE.log("error", f"{method} {self.path} -> {e}")

    # ---------- WebSocket ----------
    def _ws_session(self):
        key = self.headers.get("Sec-WebSocket-Key", "")
        accept = ws_accept(key)
        resp = ("HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n")
        self.wfile.write(resp.encode())
        self.wfile.flush()
        self.close_connection = True
        wlock = threading.Lock()

        def send(text):
            with wlock:
                self.wfile.write(ws_encode_text(text.encode("utf-8")))
                self.wfile.flush()

        with STATE.lock:
            STATE.ws_clients += 1
        STATE.log("ws", f"客户端接入（在线 {STATE.ws_clients}）")
        send(json.dumps({"type": "hello",
                         "message": "AGN Mock Server 已连接（测试上游）"},
                        ensure_ascii=False))
        frag = ""
        try:
            while True:
                fin, op, payload = ws_read_frame(self.rfile)
                if op == 8:  # close
                    break
                if op == 9:  # ping → pong
                    with wlock:
                        self.wfile.write(b"\x8a\x00")
                        self.wfile.flush()
                    continue
                if op == 10:  # pong
                    continue
                if op in (1, 2, 0):
                    frag += payload.decode("utf-8", errors="replace")
                    if not fin:
                        continue
                    msg, frag = frag, ""
                    self._ws_message(msg, send)
        except (ConnectionError, OSError, ValueError):
            pass
        finally:
            with STATE.lock:
                STATE.ws_clients = max(0, STATE.ws_clients - 1)
            STATE.log("ws", f"客户端断开（在线 {STATE.ws_clients}）")
        try:
            self.wfile.write(b"\x88\x00")  # close 帧
            self.wfile.flush()
        except OSError:
            pass

    def _ws_message(self, msg, send):
        STATE.log("ws<", msg[:300])
        try:
            req = json.loads(msg)
        except ValueError:
            return
        if not isinstance(req, dict):
            return
        rtype = req.get("type")
        if rtype == "chat":
            conv_id = str(req.get("conversation_id") or "")
            with STATE.lock:
                STATE.cancel_by_conv.pop(conv_id, None)
            runner = ChatRunner(send, req)
            runner.start()
        elif rtype == "cancel":
            conv_id = str(req.get("conversation_id") or "")
            with STATE.lock:
                if conv_id:
                    STATE.cancel_by_conv[conv_id] = True
                else:
                    for k in list(STATE.cancel_by_conv):
                        STATE.cancel_by_conv[k] = True
            STATE.log("chat", f"收到取消请求（conversation_id={conv_id}）")
        elif rtype == "ping":
            send(json.dumps({"type": "pong"}))
        elif rtype == "bridge_result":
            call_id = str(req.get("call_id") or "")
            with STATE.lock:
                STATE.bridge_results[call_id] = {
                    "output": str(req.get("output") or ""),
                    "success": req.get("success") is True,
                }
                w = STATE.bridge_waiters.get(call_id)
                if w:
                    w.set()
            STATE.log("bridge", f"收到 bridge_result（{call_id}）")

    # ---------- REST /api ----------
    def _api(self, method, path, qs):
        STATE.log("http", f"{method} {path}")
        cfg = STATE.config
        seg = path[len("/api/"):]

        if seg == "health":
            return self._json({"ok": True, "service": "agn-server",
                               "version": STATE.version,
                               "mock": True})

        if seg == "config":
            if method == "GET":
                return self._json(cfg)
            body = self._body_json()
            with STATE.lock:
                for k, v in body.items():
                    if isinstance(v, dict) and isinstance(cfg.get(k), dict):
                        cfg[k].update(v)
                    else:
                        cfg[k] = v
            return self._json(cfg)

        if seg == "conversations":
            if method == "GET":
                return self._json({"conversations": STATE.conversations})
            if method == "POST":
                body = self._body_json()
                conv = {"id": f"c{int(time.time() * 1000)}",
                        "title": str(body.get("title") or "新对话"),
                        "group": "", "createdAt": now_iso(),
                        "updatedAt": now_iso(), "messages": []}
                with STATE.lock:
                    STATE.conversations.append(conv)
                return self._json(conv)
            return self._json({"ok": True})

        if seg.startswith("conversations/"):
            parts = seg.split("/")
            conv = STATE.find_conv(parts[1])
            if conv is None and len(parts) >= 2:
                return self._json({"error": "conversation not found"}, 404)
            if len(parts) == 2 and method == "GET":
                return self._json(conv)
            if len(parts) == 2 and method == "PATCH":
                body = self._body_json()
                with STATE.lock:
                    if "title" in body:
                        conv["title"] = str(body["title"])
                    if "group" in body:
                        conv["group"] = str(body["group"])
                return self._json(conv)
            if len(parts) == 2 and method == "DELETE":
                with STATE.lock:
                    STATE.conversations = [c for c in STATE.conversations
                                           if c["id"] != parts[1]]
                return self._json({"ok": True})
            if len(parts) == 4 and method == "DELETE":
                with STATE.lock:
                    conv["messages"] = [m for m in conv["messages"]
                                        if m.get("id") != parts[3]]
                return self._json({"ok": True})
            if len(parts) >= 4 and method in ("POST", "PATCH"):
                body = self._body_json()
                if method == "POST" and isinstance(body.get("message"), dict):
                    m = dict(body["message"])
                    m.setdefault("id", f"m{int(time.time()*1000)}")
                    m.setdefault("timestamp", now_iso())
                    with STATE.lock:
                        conv["messages"].append(m)
                        conv["updatedAt"] = now_iso()
                    return self._json(m)
                return self._json({"ok": True})
            return self._json({"ok": True})

        if seg == "keys":
            if method == "GET":
                return self._json({"keys": STATE.keys, "recycled": 0})
            return self._json({"ok": True})

        if seg == "keys/cooldown-clear-all":
            return self._json({"cleared": 0})
        if seg == "keys/recycle":
            return self._json({"recycled": []})
        if seg.startswith("keys/"):
            if seg.endswith("/cooldown"):
                return self._json({"ok": True})
            return self._json({"ok": True})

        if seg == "key-status":
            return self._json({"status": [
                {"kid": k["kid"], "prov": k["prov"], "status": k["status"],
                 "util": k["util"], "rpm": k["rpm"], "cooldownRemaining": 0}
                for k in STATE.keys]})

        if seg == "gateway/dry-run":
            body = self._body_json()
            return self._json({"model": str(body.get("model") or ""),
                               "provider": "Mock 提供商", "strategy": [],
                               "cursor": 0,
                               "candidates": [
                                   {"kid": k["kid"], "dname": k["dname"],
                                    "prov": k["prov"], "status": k["status"],
                                    "ok": k["ok"], "fail": 0, "req": k["req"],
                                    "tftt": k["tftt"]} for k in STATE.keys]})
        if seg == "gateway":
            if method == "GET":
                return self._json({
                    "strategy": {"sort": [], "hold": 0, "max_retry": 5,
                                 "cooldown": 30},
                    "rotation": {}, "model_groups": [], "recycled": [],
                    "ip_limited": {}})
            body = self._body_json()
            return self._json(body if isinstance(body, dict) else {})

        if seg == "providers":
            if method == "GET":
                return self._json({"providers": [
                    {"id": "mock-prov", "name": "Mock 提供商",
                     "base": "http://mock.local", "proto": "openai",
                     "rpmLimit": 60, "tpmLimit": 15000, "balance": None,
                     "showBalance": False}]})
            return self._json({"ok": True})
        if seg == "providers/balance":
            return self._json({})
        if seg == "providers/balance/refresh":
            return self._json({"ok": False, "disabled": True})
        if seg.startswith("providers/"):
            return self._json({"ok": True})

        if seg == "models":
            if method == "GET":
                return self._json({"models": [
                    {"id": "mock-chat", "name": "Mock 对话模型",
                     "prov": "Mock 提供商", "on": True,
                     "ctx": 128000, "free": True}]})
            return self._json({"ok": True})
        if seg == "models/fetch":
            return self._json({"models": []})
        if seg.startswith("models/"):
            return self._json({"ok": True})

        for name in ("personas", "memories", "injects", "skills",
                     "skill-repo", "plugins"):
            if seg == name:
                return self._json({name.replace("-", "_"): []})
            if seg.startswith(name + "/"):
                return self._json({"ok": True})

        if seg == "logs":
            if method == "GET":
                return self._json({"logs": [
                    {"t": now_iso(), "level": "info", "tag": "mock",
                     "msg": "Mock 服务端运行中"},
                    {"t": now_iso(), "level": "info", "tag": "mock",
                     "msg": f"当前场景：{STATE.scenario}"}]})
            return self._json({"ok": True})
        if seg == "logs/clear":
            return self._json({"ok": True})

        if seg == "stats":
            return self._json({"sessions": len(STATE.conversations),
                               "messages": sum(len(c["messages"]) for c in
                                               STATE.conversations),
                               "promptTokens": 0, "completionTokens": 0,
                               "rotations": 0})
        if seg == "stats/reset":
            return self._json({"ok": True})

        if seg == "tools/install-rootfs":
            return self._json({"installed": False, "running": False,
                               "progress": 0, "error": "Mock 不支持 rootfs 安装"})

        if seg == "files/upload" and method == "POST":
            name = qs.get("name") or f"up-{int(time.time()*1000)}"
            data = self._body()
            with STATE.lock:
                STATE.uploads[name] = data
            STATE.log("file", f"附件上传 {name}（{len(data)} bytes）")
            return self._json({"ok": True, "path": f"uploads/{name}",
                               "size": len(data)})

        if seg == "files/raw" and method == "GET":
            rel = qs.get("path") or ""
            if not rel.startswith("uploads/"):
                return self._json({"error": "only uploads/ allowed"}, 403)
            name = rel[len("uploads/"):]
            data = STATE.uploads.get(name)
            if data is None:
                return self._json({"error": "not found"}, 404)
            self.send_response(200)
            self.send_header("Content-Type",
                             "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        if seg == "ping":
            return self._json({"ok": True})

        # 兜底：任何未知 /api/* 都返回 200 空（避免客户端报错中断）
        return self._json({"ok": True, "mock_unhandled": path})

    # ---------- 控制台 API ----------
    def _console_api(self, method, path, qs):
        if path == "/console/api/state" and method == "GET":
            with STATE.lock:
                return self._json({
                    "scenario": STATE.scenario,
                    "params": STATE.params,
                    "scenarios": {k: {"label": v["label"], "desc": v["desc"],
                                      "uses": v["uses"]}
                                  for k, v in SCENARIOS.items()},
                    "clients": STATE.ws_clients,
                    "version": STATE.version,
                    "port": STATE.port,
                    "uploads": sorted(STATE.uploads.keys()),
                    "conversations": len(STATE.conversations),
                })
        if path == "/console/api/apply" and method == "POST":
            body = self._body_json()
            sc = body.get("scenario")
            with STATE.lock:
                if sc in SCENARIOS:
                    STATE.scenario = sc
                if isinstance(body.get("params"), dict):
                    for k, v in body["params"].items():
                        if k in DEFAULT_PARAMS:
                            STATE.params[k] = v
                cur = STATE.scenario
            STATE.log("console", f"场景已切换 → {cur}")
            return self._json({"ok": True, "scenario": cur})
        if path == "/console/api/log" and method == "GET":
            since = int(qs.get("since") or 0)
            evs = STATE.logs_since(since)
            nxt = evs[-1]["n"] if evs else since
            return self._json({"events": evs, "next": nxt})
        if path == "/console/api/log/clear" and method == "POST":
            with STATE.lock:
                STATE.logs.clear()
            return self._json({"ok": True})
        return self._json({"error": "not found"}, 404)

    # ---------- 控制台页面 ----------
    def _console_page(self):
        html = CONSOLE_HTML.replace("__VERSION__", STATE.version)
        body = html.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


# ======================================================================
# 控制台页面
# ======================================================================

CONSOLE_HTML = r"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>AGN Mock Server 控制台</title>
<style>
  :root { --bg:#101318; --card:#171b23; --line:#262c37; --fg:#dbe2ee;
          --dim:#8b94a6; --acc:#7aa2ff; --ok:#5dd39e; --warn:#e8b34b;
          --err:#e86a6a; }
  * { box-sizing:border-box; margin:0; padding:0; }
  body { background:var(--bg); color:var(--fg);
         font:14px/1.6 -apple-system,'Segoe UI','Microsoft YaHei',sans-serif;
         display:flex; height:100vh; }
  h1 { font-size:17px; margin-bottom:2px; }
  .sub { color:var(--dim); font-size:12px; margin-bottom:14px; }
  #left { width:340px; min-width:300px; border-right:1px solid var(--line);
          padding:18px; overflow-y:auto; }
  #right { flex:1; display:flex; flex-direction:column; padding:18px; }
  .scn { display:block; width:100%; text-align:left; background:var(--card);
         border:1px solid var(--line); color:var(--fg); border-radius:10px;
         padding:10px 12px; margin-bottom:8px; cursor:pointer; }
  .scn:hover { border-color:var(--acc); }
  .scn.on { border-color:var(--acc); background:#1a2233; }
  .scn b { font-size:14px; }
  .scn span { display:block; color:var(--dim); font-size:12px; }
  .card { background:var(--card); border:1px solid var(--line);
          border-radius:12px; padding:14px; margin-bottom:14px; }
  label { display:block; color:var(--dim); font-size:12px; margin:10px 0 4px; }
  input, textarea, select { width:100%; background:#0d1015; color:var(--fg);
         border:1px solid var(--line); border-radius:8px; padding:7px 9px;
         font:13px/1.5 ui-monospace,Consolas,monospace; }
  textarea { min-height:90px; resize:vertical; }
  button.pri { background:var(--acc); border:0; color:#0b1020; font-weight:700;
         border-radius:8px; padding:9px 16px; cursor:pointer; }
  button.ghost { background:transparent; border:1px solid var(--line);
         color:var(--dim); border-radius:8px; padding:7px 12px;
         cursor:pointer; }
  #log { flex:1; overflow-y:auto; background:#0b0e13; border:1px solid var(--line);
         border-radius:12px; padding:10px; font:12px/1.55 ui-monospace,Consolas,
         monospace; white-space:pre-wrap; word-break:break-all; }
  .lg-kind { color:var(--acc); }
  .lg-http { color:#9db4d6; } .lg-chat { color:var(--ok); }
  .lg-warn,.lg-error { color:var(--err); }
  .row { display:flex; gap:8px; align-items:center; }
  .grid2 { display:grid; grid-template-columns:1fr 1fr; gap:0 12px; }
  .stat { color:var(--dim); font-size:12px; }
  .pill { display:inline-block; background:#1a2233; border:1px solid var(--line);
          border-radius:99px; padding:2px 10px; font-size:12px; color:var(--acc);
          margin-right:6px; }
</style>
</head>
<body>
<div id="left">
  <h1>AGN Mock Server <span class="pill">v__VERSION__</span></h1>
  <div class="sub">伪造服务端 · 手机填本机 IP 与端口即可连接</div>
  <div class="card">
    <div class="stat" id="stat">加载中…</div>
  </div>
  <div id="scenarios"></div>
</div>
<div id="right">
  <div class="card">
    <b id="scnTitle">—</b>
    <div class="sub" id="scnDesc"></div>
    <div id="params" class="grid2"></div>
    <div class="row" style="margin-top:12px">
      <button class="pri" onclick="apply()">应用到下一次对话</button>
      <span class="stat" id="applyTip"></span>
    </div>
  </div>
  <div class="row" style="margin-bottom:8px">
    <b style="flex:1">事件日志</b>
    <button class="ghost" onclick="clearLog()">清空</button>
  </div>
  <div id="log"></div>
</div>
<script>
let S = null, since = 0;
const FIELDS = {
  text:{label:'正文文本', type:'textarea', span:2},
  thinking:{label:'思考文本', type:'textarea', span:2},
  custom:{label:'事件序列 JSON', type:'textarea', span:2},
  chunk:{label:'每块字符数', type:'number'},
  interval:{label:'每块间隔 (ms)', type:'number'},
  preface_delay:{label:'开始前延迟 (s)', type:'number'},
  stall:{label:'卡住秒数 (s)', type:'number'},
  retry_times:{label:'重试次数', type:'number'},
  paragraphs:{label:'段落数', type:'number'},
  fail_after:{label:'失败前块数', type:'number'},
  tool_name:{label:'工具名', type:'text'},
  tool_args:{label:'工具参数 (JSON)', type:'text'},
  tool_output:{label:'工具结果', type:'textarea', span:2},
  tool_ok:{label:'工具成功', type:'check'},
  bridge_tool:{label:'桥接工具名', type:'text'},
  bridge_args:{label:'桥接参数 (JSON)', type:'text'},
  error_message:{label:'错误信息', type:'textarea', span:2},
};
async function boot() {
  S = await (await fetch('/console/api/state')).json();
  render();
  pollLog(); setInterval(pollStat, 3000);
}
function render() {
  document.getElementById('scenarios').innerHTML = '';
  for (const [k, v] of Object.entries(S.scenarios)) {
    const b = document.createElement('button');
    b.className = 'scn' + (k === S.scenario ? ' on' : '');
    b.innerHTML = `<b>${v.label}</b><span>${v.desc}</span>`;
    b.onclick = () => { S.scenario = k; render(); };
    document.getElementById('scenarios').appendChild(b);
  }
  const sc = S.scenarios[S.scenario];
  document.getElementById('scnTitle').textContent = sc.label;
  document.getElementById('scnDesc').textContent = sc.desc;
  const box = document.getElementById('params');
  box.innerHTML = '';
  for (const key of sc.uses) {
    const f = FIELDS[key] || {label:key, type:'text'};
    const wrap = document.createElement('div');
    wrap.style.gridColumn = f.span === 2 ? 'span 2' : '';
    let ctrl;
    if (f.type === 'textarea') {
      ctrl = `<textarea id="p_${key}">${esc(S.params[key])}</textarea>`;
    } else if (f.type === 'check') {
      ctrl = `<select id="p_${key}">
        <option value="true"${S.params[key] ? ' selected' : ''}>成功</option>
        <option value="false"${S.params[key] ? '' : ' selected'}>失败</option></select>`;
    } else {
      ctrl = `<input id="p_${key}" type="${f.type}"
        value="${esc(String(S.params[key]))}">`;
    }
    wrap.innerHTML = `<label>${f.label} <span style="opacity:.5">${key}</span></label>${ctrl}`;
    box.appendChild(wrap);
  }
  document.getElementById('stat').textContent =
    `WS 客户端在线 ${S.clients} · 会话 ${S.conversations} · 附件 ${S.uploads.length} 个 · 端口 ${S.port}`;
}
function esc(s) { return String(s).replace(/&/g,'&amp;')
  .replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;'); }
async function apply() {
  const params = {};
  for (const key of S.scenarios[S.scenario].uses) {
    const el = document.getElementById('p_' + key);
    if (!el) continue;
    if (['chunk','interval','preface_delay','stall','retry_times',
         'paragraphs','fail_after'].includes(key)) params[key] = Number(el.value);
    else if (key === 'tool_ok') params[key] = el.value === 'true';
    else params[key] = el.value;
  }
  const r = await (await fetch('/console/api/apply', {
    method:'POST', headers:{'Content-Type':'application/json'},
    body: JSON.stringify({scenario:S.scenario, params})})).json();
  document.getElementById('applyTip').textContent =
    '已应用 ✓ 场景：' + r.scenario;
  setTimeout(() => document.getElementById('applyTip').textContent = '', 2500);
  boot();
}
async function pollStat() {
  S = await (await fetch('/console/api/state')).json();
  document.getElementById('stat').textContent =
    `WS 客户端在线 ${S.clients} · 会话 ${S.conversations} · 附件 ${S.uploads.length} 个 · 端口 ${S.port}`;
}
async function pollLog() {
  try {
    const r = await (await fetch('/console/api/log?since=' + since)).json();
    if (r.events.length) {
      const box = document.getElementById('log');
      const stick = box.scrollTop + box.clientHeight >= box.scrollHeight - 40;
      for (const e of r.events) {
        const d = document.createElement('div');
        d.innerHTML = `<span class="lg-kind">${e.t}</span> ` +
          `<span class="lg-${e.kind}">[${e.kind}]</span> ${esc(e.msg)}`;
        box.appendChild(d);
      }
      since = r.next;
      while (box.childNodes.length > 800) box.removeChild(box.firstChild);
      if (stick) box.scrollTop = box.scrollHeight;
    }
  } catch (e) {}
  setTimeout(pollLog, 1000);
}
async function clearLog() {
  await fetch('/console/api/log/clear', {method:'POST'});
  document.getElementById('log').innerHTML = ''; since = 0;
}
boot();
</script>
</body>
</html>
"""


# ======================================================================
# selftest —— 内嵌 WebSocket 客户端，跑通全部关键协议
# ======================================================================

class MiniWs:
    """极简 WS 客户端（selftest 专用）。"""

    def __init__(self, host, port):
        import os
        self.sock = socket.create_connection((host, port), timeout=15)
        key = base64.b64encode(os.urandom(16)).decode()
        req = (f"GET /ws HTTP/1.1\r\nHost: {host}:{port}\r\n"
               "Upgrade: websocket\r\nConnection: Upgrade\r\n"
               f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n")
        self.sock.sendall(req.encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("握手失败")
            buf += chunk
        head, _, rest = buf.partition(b"\r\n\r\n")
        if b"101" not in head.split(b"\r\n")[0]:
            raise ConnectionError(f"非 101 响应: {head[:60]!r}")
        self._buf = rest

    def send_text(self, text):
        data = text.encode("utf-8")
        mask = b"\x11\x22\x33\x44"
        n = len(data)
        if n < 126:
            head = struct.pack("!BB", 0x81, 0x80 | n)
        elif n < 65536:
            head = struct.pack("!BBH", 0x81, 0x80 | 126, n)
        else:
            head = struct.pack("!BBQ", 0x81, 0x80 | 127, n)
        masked = bytes(c ^ mask[i % 4] for i, c in enumerate(data))
        self.sock.sendall(head + mask + masked)

    def _read_exact(self, n):
        while len(self._buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("连接中断")
            self._buf += chunk
        out, self._buf = self._buf[:n], self._buf[n:]
        return out

    def recv_text(self, timeout=15):
        """收一条文本帧；close 返回 None。"""
        self.sock.settimeout(timeout)
        while True:
            b1, b2 = self._read_exact(2)
            op = b1 & 0x0F
            ln = b2 & 0x7F
            if ln == 126:
                (ln,) = struct.unpack("!H", self._read_exact(2))
            elif ln == 127:
                (ln,) = struct.unpack("!Q", self._read_exact(8))
            payload = self._read_exact(ln) if ln else b""
            if op == 8:
                return None
            if op == 9:      # ping → 忽略（不回 pong 也可）
                continue
            if op in (1, 2):
                return payload.decode("utf-8", errors="replace")

    def close(self):
        try:
            self.sock.sendall(b"\x88\x00")
            self.sock.close()
        except OSError:
            pass


def _http(method, path, body=None, raw=False, port=0):
    import http.client
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    payload = body if isinstance(body, (bytes, type(None))) else \
        json.dumps(body).encode()
    headers = {}
    if body is not None and not raw:
        headers["Content-Type"] = "application/json"
    conn.request(method, path, body=payload, headers=headers)
    r = conn.getresponse()
    data = r.read()
    conn.close()
    if raw:
        return r.status, data
    try:
        return r.status, json.loads(data.decode("utf-8"))
    except ValueError:
        return r.status, {}


def collect(ws, timeout=20, conv=None):
    """收事件直到 done/error 或超时。"""
    events = []
    end = time.time() + timeout
    while time.time() < end:
        try:
            raw = ws.recv_text(timeout=max(0.2, end - time.time()))
        except (socket.timeout, TimeoutError):
            break
        if raw is None:
            break
        ev = json.loads(raw)
        events.append(ev)
        if ev.get("type") in ("done", "error"):
            if conv is None or ev.get("conversation_id") in ("", conv):
                break
    return events


def selftest(port):
    ok_count = 0
    total = 0

    def check(name, cond, detail=""):
        nonlocal ok_count, total
        total += 1
        mark = "PASS" if cond else "FAIL"
        if cond:
            ok_count += 1
        print(f"  [{mark}] {name}" + (f" —— {detail}" if detail and not cond else ""))
        return cond

    print(f"=== AGN Mock Server 自测（端口 {port}）===")

    # 1. health
    st, d = _http("GET", "/api/health", port=port)
    check("health 200 + ok/service/version",
          st == 200 and d.get("ok") is True and d.get("service") == "agn-server"
          and d.get("version"), str(d))

    # 2. config 必须关 start_local
    st, d = _http("GET", "/api/config", port=port)
    check("config server.start_local=false（防覆盖远程模式）",
          st == 200 and d.get("server", {}).get("start_local") is False)

    # 3. conversations
    st, d = _http("GET", "/api/conversations", port=port)
    check("conversations 列表结构", st == 200 and isinstance(
        d.get("conversations"), list))

    # 4-8. WS 场景
    ws = MiniWs("127.0.0.1", port)
    hello = json.loads(ws.recv_text())
    check("WS hello 事件", hello.get("type") == "hello")

    def apply(sc, **params):
        st_, _d = _http("POST", "/console/api/apply",
                        {"scenario": sc, "params": params}, port=port)
        assert st_ == 200, f"apply {sc} 失败"

    # 场景：正常回复
    apply("normal", text="你好Mock测试正文", chunk=2, interval=1)
    ws.send_text(json.dumps({"type": "chat", "conversation_id": "",
                             "content": "测试一"}))
    evs = collect(ws)
    chunks = [e["content"] for e in evs if e["type"] == "text_chunk"]
    done = next((e for e in evs if e["type"] == "done"), None)
    conv1 = done.get("conversation_id") if done else ""
    check("normal：text_chunk>0 且拼接完整",
          bool(chunks) and "".join(chunks) == "你好Mock测试正文")
    check("normal：done.content 与 usage",
          done is not None and done.get("content") == "你好Mock测试正文"
          and done.get("usage", {}).get("completion_tokens") == len("你好Mock测试正文"))
    check("normal：done.parts 含 text 块 + conversation_id 贯穿",
          done is not None and any(p.get("kind") == "text" for p in
                                   done.get("parts", []))
          and all(e.get("conversation_id") == conv1 for e in evs))

    # 场景：思考 → 正文
    apply("think_reply", thinking="思考一二三", text="正文四五六",
          chunk=2, interval=1)
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试二"}))
    evs = collect(ws)
    kinds = [e["type"] for e in evs]
    done = next((e for e in evs if e["type"] == "done"), None)
    parts = (done or {}).get("parts", [])
    check("think_reply：reasoning 先于 text_chunk",
          "reasoning" in kinds and kinds.index("reasoning") <
          kinds.index("text_chunk"))
    check("think_reply：parts[0] 是 thinking、done.thinking 完整",
          parts and parts[0]["kind"] == "thinking"
          and done.get("thinking") == "思考一二三")

    # 场景：思考+工具穿插
    apply("think_tool_text", thinking="", text="前半后半", chunk=2, interval=1,
          tool_name="web_search", tool_args='{"query":"x"}',
          tool_output="结果OK", tool_ok=True)
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试三"}))
    evs = collect(ws)
    done = next((e for e in evs if e["type"] == "done"), None)
    seq = [e["type"] for e in evs]
    tc = next((e for e in evs if e["type"] == "tool_call"), None)
    tr = next((e for e in evs if e["type"] == "tool_result"), None)
    parts = (done or {}).get("parts", [])
    tool_part = next((p for p in parts if p.get("kind") == "tool"), None)
    check("tool：tool_call→tool_result 成对",
          tc is not None and tr is not None and tr.get("id") == tc.get("id"))
    check("tool：success/output/at 对齐",
          tr is not None and tr.get("success") is True
          and tr.get("output") == "结果OK")
    check("tool：done.parts 含 tool 块（call.output/success）",
          tool_part is not None
          and tool_part["call"].get("output") == "结果OK"
          and tool_part["call"].get("success") is True)
    check("tool：穿插顺序 text→tool→text",
          seq.count("text_chunk") >= 2 and seq.index("tool_call") >
          seq.index("text_chunk") and seq.index("tool_result") <
          [i for i, t in enumerate(seq) if t == "text_chunk"][-1])

    # 场景：部分输出后失败（对齐 persistFailure）
    apply("partial_fail", text="ABCDEFGHIJKLMNOPQRSTUVWXYZ", chunk=2,
          interval=1, fail_after=4, error_message="模拟上游 429")
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试四"}))
    evs = collect(ws)
    err = next((e for e in evs if e["type"] == "error"), None)
    partial = "".join(e["content"] for e in evs if e["type"] == "text_chunk")
    check("partial_fail：先流内容后 error",
          err is not None and partial == "ABCDEFGH")
    st, d = _http("GET", f"/api/conversations/{conv1}", port=port)
    last_ai = [m for m in d.get("messages", []) if m.get("role") == "assistant"]
    check("partial_fail：partial 已落库（前端 error 后重取可见）",
          st == 200 and last_ai and last_ai[-1].get("content") == "ABCDEFGH")

    # 场景：cancel（开始前卡住 → 取消）
    apply("stall_start", stall=4, text="被取消的内容")
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试五"}))
    time.sleep(0.6)
    ws.send_text(json.dumps({"type": "cancel", "conversation_id": conv1}))
    evs = collect(ws, timeout=8)
    done = next((e for e in evs if e["type"] == "done"), None)
    check("cancel：done.cancelled=true 且无内容",
          done is not None and done.get("cancelled") is True
          and not done.get("content"))

    # ping/pong
    ws.send_text(json.dumps({"type": "ping"}))
    pong = json.loads(ws.recv_text(timeout=5))
    check("ping→pong", pong.get("type") == "pong")

    # 附件上传 + 原始字节回读
    st, d = _http("POST", "/api/files/upload?name=up-test.bin",
                  body=b"\x89PNG-DATA-123", raw=True, port=port)
    st2, data = _http("GET", "/api/files/raw?path=uploads/up-test.bin",
                      raw=True, port=port)
    check("files/upload + files/raw 字节一致",
          st == 200 and st2 == 200 and data == b"\x89PNG-DATA-123")

    # files/raw 越界拒绝
    st, d = _http("GET", "/api/files/raw?path=agn_data.json", port=port)
    check("files/raw 拒绝 uploads/ 之外（403）", st == 403)

    # 场景：直接报错
    apply("error", error_message="Mock 直接报错")
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试六"}))
    evs = collect(ws)
    check("error：error 事件 message 非空",
          any(e["type"] == "error" and e.get("message") for e in evs))

    # 场景：burst 快速输出
    apply("burst", text="快速输出整段内容")
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试七"}))
    evs = collect(ws)
    chunks = [e for e in evs if e["type"] == "text_chunk"]
    done = next((e for e in evs if e["type"] == "done"), None)
    check("burst：单块全量 + done 完整",
          len(chunks) == 1 and done is not None
          and done.get("content") == "快速输出整段内容")

    # 重试风暴（收 status retrying）
    apply("retry_storm", retry_times=2, text="重试后成功")
    ws.send_text(json.dumps({"type": "chat", "conversation_id": conv1,
                             "content": "测试八"}))
    evs = collect(ws, timeout=15)
    retries = [e for e in evs if e["type"] == "status"
               and e.get("state") == "retrying"]
    check("retry_storm：status retrying 带已重试次数后成功",
          len(retries) == 2 and "已重试 2 次" in retries[-1].get("message", "")
          and any(e["type"] == "done" for e in evs))

    ws.close()

    print(f"=== 自测结果：{ok_count}/{total} 通过 ===")
    return ok_count == total


# ======================================================================
# 入口
# ======================================================================

def local_ips():
    """枚举本机私有网 IPv4（给用户直接抄到手机上）。"""
    ips = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None,
                                       socket.AF_INET):
            ip = info[4][0]
            if ip.startswith(("192.168.", "10.", "172.")):
                ips.add(ip)
    except OSError:
        pass
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ips.add(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    return sorted(ips)


def main():
    if sys.stdout and hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass
    ap = argparse.ArgumentParser(description="AGN Mock Server（伪造服务端）")
    ap.add_argument("--port", type=int, default=11828)
    ap.add_argument("--version", dest="app_version", default="1.4.23",
                    help="health 返回的版本串（测试版本对齐用）")
    ap.add_argument("--selftest", action="store_true",
                    help="运行内嵌全场景自测后退出")
    args = ap.parse_args()

    STATE.version = args.app_version
    STATE.port = args.port

    if args.selftest:
        srv = ThreadingHTTPServer(("127.0.0.1", args.port), MockHandler)
        srv.daemon_threads = True
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            good = selftest(args.port)
        finally:
            srv.shutdown()
        sys.exit(0 if good else 1)

    STATE.log("boot", f"AGN Mock Server v{STATE.version} 已启动 · "
                      f"端口 {args.port} · 控制台 http://127.0.0.1:{args.port}/")
    for ip in local_ips():
        print(f"    手机上填 → 地址 {ip}   端口 {args.port}", flush=True)
    print("    控制台   → http://<上述IP>:%d/  （本机也可用 127.0.0.1）" % args.port,
          flush=True)
    print("    Ctrl+C 停止。仅限局域网自用，勿暴露公网。", flush=True)

    srv = ThreadingHTTPServer(("0.0.0.0", args.port), MockHandler)
    srv.daemon_threads = True
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止。")


if __name__ == "__main__":
    main()
