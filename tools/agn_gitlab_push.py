#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""AGN Studios —— GitLab 自动发布工具（v1.4.21 起，每版交付末尾自动执行）

用法：
  # 1) 只上传 APK（可后台批量预热，幂等跳过已上传的）
  python3 agn_gitlab_push.py upload 1.4.13 1.4.14 ...
  # 2) 同步源码到 main 并 push（施工后）
  python3 agn_gitlab_push.py sync
  # 3) 为指定版本建 tag + Release（APK 未上传会自动先传）
  python3 agn_gitlab_push.py release 1.4.13 1.4.14 ...
  # 4) 一键：sync + 单版本 release（以后每版交付用这个）
  python3 agn_gitlab_push.py publish 1.4.21 --notes "本版变更…"

凭据（不落盘、不写进任何交付物）：
  环境变量 AGN_GITLAB_TOKEN，或 ~/.agn_gitlab_token 文件。
设计约束：
  · 幂等：tag / Release / package file 已存在则跳过，可反复重跑。
  · 断点续跑：进度写 state 文件（默认 /tmp/agn_gitlab_push_state.json）。
  · 一版一 Release（沿用 v1.1.0~v1.4.12 的历史约定），资产走项目通用包仓库。
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://gitlab.com/api/v4"
PROJECT = "87869674"                 # gitlab.com/tshe3806/agn-studios
NS_PATH = "tshe3806/agn-studios"
PKG = "agn-release-assets"           # 通用包仓库名
HANDOFF = "/workspace/AGN-Studios-Handoff"
SRC = os.path.join(HANDOFF, "src")
REPO = os.environ.get("AGN_GITLAB_REPO",
                      "/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d57-618d392a8000/repo")
STATE = os.environ.get("AGN_GITLAB_STATE", "/tmp/agn_gitlab_push_state.json")
REMOTE = "https://gitlab.com/tshe3806/agn-studios.git"

# v1.4.13~v1.4.20 的变更摘要（从 AGN-交接说明.md 提炼；新版本用 --notes 传入）
NOTES = {
    "1.4.13": "网关 e2e 断言更新；移除导入/导出；Key 页与提供商页瘦身；禁用余额查询；最近图片部分授权可用；Toast 2 秒与进度条同步。",
    "1.4.14": "十三轮反馈 7 项：导入 Key 后自动刷新、樱花网关设置瘦身、移除导入导出、提供商页精简、关闭余额显示、最近图片 Android 14 部分授权修复、Toast 2 秒。",
    "1.4.15": "模型禁用真实生效（主聊天/网关/模型组/后台任务四处过滤）；修复网关 _json 忽略状态码恒 200；Toast 进度条改 Ticker 逐帧渐动。",
    "1.4.16": "English 本地化补全（776+ 处文案包 tr、153 处 trParams、字典 903×2）；新增日语本地化与 ja→en→zh 回退链。",
    "1.4.17": "冷却体系修复（21 亿秒钳制 + 到期不解除 + 一键解除冷却按钮）；无可用 Key 等待重试（可设置，网络异常才中断）；生成失败保留已生成内容。",
    "1.4.18": "失败吞内容根修（前端 parts 的 call 未转 ToolCall + ToolCall 缺 toJson）；思考/正文/工具按生成顺序穿插渲染；修复等待恢复后未重新赋值 Key 的 bug。",
    "1.4.19": "终止不重载不吞内容；IP 限流冷却后无限自动重试并显示已重试次数；冷却超限运行期自愈 + 前端 ipLimitedLeft 单位错位修复；思考卡流式尾部五行；生成中 toast 转内联提示。",
    "1.4.20": "网关 API Key 状态自动刷新（周期性主动重取，修复到期必须重进页面）；新增《深度思考与分期 Todolist》规划文件（差距报告诚实评估）。",
}


def token():
    t = os.environ.get("AGN_GITLAB_TOKEN", "").strip()
    if not t:
        p = os.path.expanduser("~/.agn_gitlab_token")
        if os.path.exists(p):
            t = open(p).read().strip()
    if not t:
        sys.exit("缺少凭据：请设置环境变量 AGN_GITLAB_TOKEN 或 ~/.agn_gitlab_token")
    return t


def pver(ver):
    """通用包仓库的版本号约定：带 v 前缀（历史 v1.1.0~v1.4.12 均如此）。"""
    return ver if ver.startswith("v") else f"v{ver}"


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def api(method, path, data=None, timeout=120, retries=3):
    url = BASE + path
    headers = {"PRIVATE-TOKEN": token()}
    body = None
    if data is not None:
        body = json.dumps(data, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"
    for attempt in range(1, retries + 1):
        try:
            req = urllib.request.Request(url, data=body, headers=headers, method=method)
            with urllib.request.urlopen(req, timeout=timeout) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if raw else {})
        except urllib.error.HTTPError as e:
            txt = e.read().decode(errors="replace")
            if e.code in (429, 500, 502, 503, 504) and attempt < retries:
                log(f"  HTTP {e.code}，{20 * attempt}s 后重试 ({attempt}/{retries})")
                time.sleep(20 * attempt)
                continue
            return e.code, txt
        except Exception as e:
            if attempt < retries:
                log(f"  网络异常 {e}，{15 * attempt}s 后重试")
                time.sleep(15 * attempt)
                continue
            return -1, str(e)
    return -1, "retries exhausted"


def load_state():
    if os.path.exists(STATE):
        try:
            return json.load(open(STATE))
        except Exception:
            return {}
    return {}


def save_state(st):
    json.dump(st, open(STATE, "w"), ensure_ascii=False, indent=2)


# ---------------- 资产上传（通用包仓库） ----------------
def upload_asset(ver, filename):
    path = os.path.join(HANDOFF, filename)
    if not os.path.exists(path):
        log(f"  ✗ 文件不存在：{path}")
        return False
    url = f"{BASE}/projects/{PROJECT}/packages/generic/{PKG}/{pver(ver)}/{filename}"
    size = os.path.getsize(path)
    log(f"  上传 {filename} ({size / 1024 / 1024:.1f} MB) …")
    cmd = ["curl", "-sS", "--max-time", "900", "-X", "PUT",
           "-H", f"PRIVATE-TOKEN: {token()}", "--data-binary", f"@{path}",
           "-o", os.devnull, "-w", "%{http_code}", url]
    p = subprocess.run(cmd, capture_output=True, text=True)
    code = (p.stdout or "").strip()
    if code in ("200", "201"):
        log("  ✓ 上传成功")
        return True
    log(f"  ✗ 上传失败 HTTP={code} {p.stderr[:200]}")
    return False


def find_package(ver):
    st, d = api("GET", f"/projects/{PROJECT}/packages?package_name={PKG}&per_page=100")
    if st == 200 and isinstance(d, list):
        for p in d:
            if p.get("version") == ver:
                return p["id"]
    return None


def find_file_id(pkg_id, filename):
    st, d = api("GET", f"/projects/{PROJECT}/packages/{pkg_id}/package_files")
    if st == 200 and isinstance(d, list):
        for f in d:
            if f.get("file_name") == filename:
                return f["id"]
    return None


def ensure_assets(ver, st):
    """返回 {filename: file_id}，幂等。"""
    key = f"assets:{ver}"
    if st.get(key, {}).get("done"):
        return st[key]["ids"]
    apk = f"agn-shell-v{ver}.apk"
    zipf = f"AGN-source-v{ver}.zip"
    ids = {}
    for fn in (apk, zipf):
        pkg_id = find_package(pver(ver))
        time.sleep(1)
        if pkg_id:
            fid = find_file_id(pkg_id, fn)
            time.sleep(1)
        else:
            fid = None
        if not fid:
            if not upload_asset(ver, fn):
                st[key] = {"done": False}
                save_state(st)
                return None
            time.sleep(2)
            pkg_id = find_package(pver(ver))
            time.sleep(1)
            fid = find_file_id(pkg_id, fn) if pkg_id else None
            time.sleep(1)
        if fid:
            ids[fn] = fid
        else:
            log(f"  ✗ 未找到已上传资产 {fn}")
            st[key] = {"done": False}
            save_state(st)
            return None
    st[key] = {"done": True, "ids": ids}
    save_state(st)
    return ids


# ---------------- 源码同步 ----------------
def _commit_and_push():
    """git add -A → commit（有变化才提交）→ push main。
    v1.4.33：版本号优先从 REPO 读（施工基线即 REPO），回落旧 SRC。"""
    subprocess.run(["git", "add", "-A"], cwd=REPO, check=True)
    diff = subprocess.run(["git", "diff", "--cached", "--quiet"], cwd=REPO)
    ver = "?"
    for cand in (
        os.path.join(REPO, "agn-shell/agn-shell/pubspec.yaml"),
        os.path.join(SRC, "agn-shell/agn-shell/pubspec.yaml"),
    ):
        try:
            for line in open(cand):
                if line.startswith("version:"):
                    ver = line.split(":", 1)[1].strip().split("+")[0]
                    break
        except Exception:
            pass
        if ver != "?":
            break
    if diff.returncode == 0:
        log("源码无变化，跳过 commit")
        return True
    msg = f"feat: 源码同步 v{ver}（自动推送）"
    subprocess.run(["git", "commit", "-m", msg], cwd=REPO, check=True)
    # push 用带 token 的临时 URL，不写入 .git/config（token 不落盘）
    push_url = f"https://oauth2:{urllib.parse.quote(token(), safe='')}@{REMOTE.split('https://')[1]}"
    p = subprocess.run(["git", "push", push_url, "main:main"],
                       cwd=REPO, capture_output=True, text=True)
    out = (p.stdout + p.stderr).replace(token(), "<hidden>")
    if p.returncode != 0:
        log(f"  ✗ push 失败：{out[:600]}")
        return False
    log(f"  ✓ main 已推送（v{ver}）: {out.strip()[:200]}")
    return True


def sync_source():
    """把工作副本源码同步到 git repo 并 push main。

    v1.4.33：施工基线就是 REPO（用户在远端 main 上推了新代码，本轮直接在
    REPO 改动）。此时 HANDOFF 是旧版，单向复制会覆盖最新源码 —— 用环境变量
    AGN_SYNC_SKIP_COPY=1 跳过复制，只 commit/push REPO 当前状态。
    """
    import shutil
    if os.environ.get("AGN_SYNC_SKIP_COPY") == "1":
        log("  [skip-copy] 施工基线=REPO，跳过 Handoff 单向复制")
        return _commit_and_push()
    if not os.path.isdir(os.path.join(REPO, ".git")):
        sys.exit(f"git 仓库不存在：{REPO}")
    pairs = [
        (os.path.join(SRC, "agn-shell"), os.path.join(REPO, "agn-shell")),
        (os.path.join(SRC, "agn-server"), os.path.join(REPO, "agn-server")),
        # v1.4.27 方案 B：Rust 核心层源码（agn-core/）也进仓库，target/ 构建产物排除。
        (os.path.join(HANDOFF, "agn-core"), os.path.join(REPO, "agn-core")),
    ]
    excludes = {"build", ".dart_tool", ".gradle", ".idea", ".git",
                "ios", "macos", "windows", "linux", "web",
                # v1.4.27：Rust 构建产物（target/ 内含两个平台的 .so，体积大且不属源码）
                "target",
                "local.properties", ".flutter-plugins", ".flutter-plugins-dependencies"}
    for src_root, dst_root in pairs:
        if not os.path.isdir(src_root):
            continue
        for root, dirs, files in os.walk(src_root):
            dirs[:] = [d for d in dirs if d not in excludes]
            rel = os.path.relpath(root, src_root)
            dst = os.path.join(dst_root, rel) if rel != "." else dst_root
            os.makedirs(dst, exist_ok=True)
            for f in files:
                if f in excludes or f.endswith(".iml"):
                    continue
                shutil.copy2(os.path.join(root, f), os.path.join(dst, f))
    # docs + 交付文档（仓库内 docs/）
    docs = os.path.join(REPO, "docs")
    os.makedirs(docs, exist_ok=True)
    for name in ("AGN-交接说明.md", "AGN-下一步规划-深度思考与Todolist.md",
                 "AGN-AI自动测试提示词.md", "AGN-Mock服务端-使用说明.md",
                 "AGN-路线转向-完整待办清单.md",
                 "AGN-C6-Operit-当前版复比.md", "AGN-待真机测试清单.md"):
        p = os.path.join(HANDOFF, name)
        if os.path.exists(p):
            shutil.copy2(p, os.path.join(docs, name))
    # workspace 顶层文档（发布清单 / 路线清单）→ 仓库 docs/
    for name in ("AGN-Studios-GitLab-发布清单.md", "AGN-路线转向-完整待办清单.md"):
        p = os.path.join("/workspace", name)
        if os.path.exists(p):
            shutil.copy2(p, os.path.join(docs, name))
    # 根 README（技术栈已改为 rust + flutter 方案 B）
    readme = os.path.join(HANDOFF, "README.md")
    if not os.path.exists(readme):
        readme = os.path.join(REPO, "README.md")  # 已在仓库就地更新的情形
    if os.path.exists(readme) and os.path.abspath(readme) != os.path.abspath(os.path.join(REPO, "README.md")):
        shutil.copy2(readme, os.path.join(REPO, "README.md"))
    # 工具脚本自身 + Mock 服务端 + 每版 AOT 冒烟脚本进仓库
    tools = os.path.join(REPO, "tools")
    os.makedirs(tools, exist_ok=True)
    shutil.copy2(os.path.abspath(__file__), os.path.join(tools, "agn_gitlab_push.py"))
    # v1.4.28：自动同步 tools/ 下全部 .py（Mock 服务端 / 每版 AOT 冒烟 / 源码打包脚本），
    # 不再逐版手工维护名单，避免漏推 smoke_v1428.py / pack_source_v1428.py 等新脚本。
    for name in sorted(os.listdir(os.path.join(HANDOFF, "tools"))):
        if name.endswith(".py"):
            p = os.path.join(HANDOFF, "tools", name)
            if os.path.isfile(p):
                shutil.copy2(p, os.path.join(tools, name))

    return _commit_and_push()


# ---------------- tag + Release ----------------
def ensure_tag(ver, ref="main"):
    tag = f"v{ver}"
    st_code, _ = api("GET", f"/projects/{PROJECT}/repository/tags/{urllib.parse.quote(tag, safe='')}")
    if st_code == 200:
        return True
    st_code, d = api("POST", f"/projects/{PROJECT}/repository/tags",
                     {"tag_name": tag, "ref": ref, "message": f"AGN Studios {tag}"})
    if st_code in (200, 201):
        return True
    log(f"  ✗ 建 tag 失败 HTTP={st_code} {str(d)[:200]}")
    return False


def release(ver, ids, notes, ref="main"):
    tag = f"v{ver}"
    st_code, _ = api("GET", f"/projects/{PROJECT}/releases/{urllib.parse.quote(tag, safe='')}")
    if st_code == 200:
        log(f"  Release {tag} 已存在，跳过")
        return True
    links = []
    for fn, fid in ids.items():
        ui = f"https://gitlab.com/{NS_PATH}/-/package_files/{fid}/download"
        apiurl = f"{BASE}/projects/{PROJECT}/packages/generic/{PKG}/{pver(ver)}/{fn}"
        links.append({"name": fn, "url": ui, "link_type": "package"})
        links.append({"name": f"{fn} (API / 命令行)", "url": apiurl, "link_type": "other"})
    desc = (
        f"AGN Studios {tag} · Android (arm64) 单 APK（内含 agn-server 后端，免依赖自给自足）\n\n"
        f"**安装包**：`agn-shell-v{ver}.apk` ｜ **源码**：`AGN-source-v{ver}.zip`（见下方 Assets）\n"
        f"**完整变更记录**：仓库 `docs/AGN-交接说明.md`\n\n"
        f"## 本版变更\n\n{notes}\n\n---\n\n**Assets**\n\n"
        + "\n".join(f"- [{l['name']}]({l['url']})" for l in links) + "\n"
    )
    body = {"name": f"AGN Studios {tag}", "tag_name": tag,
            "description": desc, "assets": {"links": links}}
    st_code, d = api("POST", f"/projects/{PROJECT}/releases", body)
    if st_code in (200, 201):
        log(f"  ✓ Release {tag} 创建成功")
        return True
    log(f"  ✗ Release 创建失败 HTTP={st_code} {str(d)[:300]}")
    return False


def cmd_upload(versions, st):
    for v in versions:
        log(f"===== 上传资产 v{v} =====")
        ensure_assets(v, st)


def cmd_release(versions, st, notes_override=None, ref="main"):
    for i, v in enumerate(versions, 1):
        log(f"[{i}/{len(versions)}] ===== v{v} =====")
        key = f"release:{v}"
        if st.get(key, {}).get("done"):
            log("  已完成，跳过")
            continue
        ids = ensure_assets(v, st)
        if not ids:
            log(f"  v{v} 资产失败，稍后重跑脚本自动续传")
            continue
        if not ensure_tag(v, ref):
            continue
        time.sleep(1)
        notes = notes_override or NOTES.get(v, "详见仓库 docs/AGN-交接说明.md。")
        if not release(v, ids, notes, ref):
            continue
        st[key] = {"done": True}
        save_state(st)
        if i < len(versions):
            time.sleep(8)  # 慢速节流，避免 GitLab 限流


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["upload", "sync", "release", "publish"])
    ap.add_argument("versions", nargs="*")
    ap.add_argument("--notes", default=None)
    ap.add_argument("--ref", default="main")
    a = ap.parse_args()
    st = load_state()
    if a.cmd == "sync":
        ok = sync_source()
        sys.exit(0 if ok else 1)
    if a.cmd == "publish":
        if len(a.versions) != 1:
            sys.exit("publish 需要且只需要一个版本号")
        if not sync_source():
            sys.exit(1)
        cmd_release([a.versions[0]], st, a.notes, a.ref)
    elif a.cmd == "upload":
        cmd_upload(a.versions, st)
    elif a.cmd == "release":
        cmd_release(a.versions, st, a.notes if len(a.versions) == 1 else None, a.ref)
    done = sum(1 for k, v in st.items() if k.startswith("release:") and v.get("done"))
    log(f"状态：{done} 个 Release 已完成（state={STATE}）")


if __name__ == "__main__":
    main()
