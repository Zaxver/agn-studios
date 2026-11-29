/// AGN WebUI v2 —— CSS 样式模块（H1 模块化拆分，第五十三批）。
library;

/// 完整页面片段（原样保留既有 Dart 转义）。
const String webUiStyleBlock = '''<style>
:root{--bg:#0f1115;--panel:#171a21;--panel2:#1e222b;--border:#2a2f3a;--text:#e6e8ee;--muted:#8b93a5;--accent:#8ea2ff;--user:#2a3350;--ai:#1c2029;--err:#ff6b6b;--ok:#5fd08a;--code:#0b0d12}
@media (prefers-color-scheme: light){:root{--bg:#f5f6f9;--panel:#fff;--panel2:#eef0f5;--border:#d8dce6;--text:#1b2030;--muted:#6a7186;--accent:#3b52d0;--user:#dfe6ff;--ai:#fff;--err:#c62828;--ok:#1a7f45;--code:#f0f2f7}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font-family:system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;font-size:14px;height:100vh;display:flex;flex-direction:column}
header{display:flex;align-items:center;gap:12px;padding:10px 16px;border-bottom:1px solid var(--border);background:var(--panel);flex-wrap:wrap}
header h1{font-size:15px;margin:0;color:var(--accent);font-weight:700}
#statusBar{font-size:12px;color:var(--muted);flex:1;min-width:180px}
#statusBar.bad{color:var(--err)}#statusBar.good{color:var(--ok)}
button{font:inherit;border:1px solid var(--border);background:var(--panel2);color:var(--text);border-radius:8px;padding:6px 12px;cursor:pointer}
button:hover{border-color:var(--accent)}
button.primary{background:var(--accent);color:#fff;border-color:transparent;font-weight:700}
button:disabled{opacity:.5;cursor:not-allowed}
button.danger{color:var(--err)}
input,select,textarea{font:inherit;color:var(--text);background:var(--panel2);border:1px solid var(--border);border-radius:8px;padding:8px}
#layout{display:flex;flex:1;min-height:0}
#sidebar{width:240px;border-right:1px solid var(--border);background:var(--panel);display:flex;flex-direction:column;padding:10px;gap:8px}
#sidebar .row{display:flex;gap:6px}#sidebar .row button{flex:1}
#convList{overflow:auto;flex:1;display:flex;flex-direction:column;gap:4px}
.conv{display:flex;align-items:center;gap:4px;padding:8px;border-radius:8px;cursor:pointer;border:1px solid transparent}
.conv:hover{background:var(--panel2)}.conv.active{background:var(--panel2);border-color:var(--accent)}
.conv .t{flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.conv .mini{padding:2px 6px;font-size:11px}
main{flex:1;display:flex;flex-direction:column;min-width:0}
.bar{display:flex;gap:8px;align-items:center;padding:8px 14px;border-bottom:1px solid var(--border);flex-wrap:wrap}
.bar label{font-size:12px;color:var(--muted)}
#messages{flex:1;overflow:auto;padding:14px;display:flex;flex-direction:column;gap:10px}
.msg{max-width:88%;padding:10px 12px;border-radius:12px;line-height:1.6;overflow-wrap:anywhere}
.msg.user{align-self:flex-end;background:var(--user)}.msg.ai{align-self:flex-start;background:var(--ai);border:1px solid var(--border)}
.msg .role{font-size:11px;color:var(--muted);margin-bottom:4px}
.msg h1,.msg h2,.msg h3{font-size:1.05em;margin:6px 0}
.msg code{background:var(--code);padding:1px 5px;border-radius:4px;font-size:.9em}
.msg pre{background:var(--code);padding:10px;border-radius:8px;overflow-x:auto}
.msg pre code{background:none;padding:0}
.msg a{color:var(--accent)}
.msg blockquote{border-left:3px solid var(--border);padding-left:10px;color:var(--muted);margin:6px 0}
.msg ul,.msg ol{padding-left:20px;margin:6px 0}
.msg .li{padding-left:10px}
.think{margin:6px 0}.think summary{cursor:pointer;color:var(--muted);font-size:12px}
.think .body{white-space:pre-wrap;color:var(--muted);font-size:12px;padding:6px;max-height:260px;overflow:auto}
.tool{border:1px dashed var(--border);border-radius:8px;padding:8px;margin:6px 0;font-size:12px;font-family:ui-monospace,monospace}
.tool .name{color:var(--accent);font-weight:700}
.tool pre{white-space:pre-wrap;max-height:200px;overflow:auto;background:var(--code);padding:8px;border-radius:6px}
.errbox{background:#3a1414;border:1px solid var(--err);color:#ffd9d9;padding:10px;border-radius:8px;margin:6px 0}
@media (prefers-color-scheme: light){.errbox{background:#fdecec;color:#7a1010}}
#empty{color:var(--muted);text-align:center;margin:auto}
#errorBanner{display:none;background:var(--err);color:#fff;padding:8px 14px;font-size:12px;white-space:pre-wrap}
.composer{border-top:1px solid var(--border);padding:10px 14px;display:flex;flex-direction:column;gap:8px;background:var(--panel)}
#input{width:100%;resize:vertical;min-height:60px;max-height:200px}
.acts{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
#attachNote{font-size:11px;color:var(--muted)}#attachNote.warn{color:var(--err)}
.modal{display:none;position:fixed;inset:0;background:#0008;z-index:20;align-items:center;justify-content:center;padding:16px}
.modal.show{display:flex}
.card{background:var(--panel);border:1px solid var(--border);border-radius:14px;padding:18px;width:min(620px,100%);max-height:88vh;overflow:auto}
.card h2{margin:0 0 12px;font-size:16px;color:var(--accent)}
.card .field{margin:10px 0;display:flex;flex-direction:column;gap:4px}
.card .field label{font-size:12px;color:var(--muted)}
.card .field input,.card .field select,.card .field textarea{width:100%}
.card .btns{display:flex;gap:8px;justify-content:flex-end;margin-top:12px;flex-wrap:wrap}
.card pre{background:var(--code);padding:10px;border-radius:8px;overflow:auto;max-height:300px;white-space:pre-wrap;font-size:12px}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin-bottom:12px}
.tabs button.active{background:var(--accent);color:#fff}
.hint{font-size:11px;color:var(--muted)}
.note{font-size:11px;color:var(--muted);margin-top:8px}
#convSearch{width:100%}
.conv.pin{background:var(--panel2)}
.conv .mini.pin{color:var(--ok)}
#paramNote{max-width:300px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
#paramNote.good{color:var(--ok)}#paramNote.bad{color:var(--err)}
.think .preview{white-space:pre-wrap;color:var(--muted);font-size:12px;padding:6px;max-height:160px;overflow:auto;background:var(--code);border-radius:6px}
.thinkmore summary{cursor:pointer;color:var(--muted);font-size:12px;margin-top:4px}
.toolok{color:var(--ok)}.toolbad{color:var(--err)}
.toolmore summary{cursor:pointer;color:var(--muted);font-size:11px}
.toolprev{max-height:120px}
#retryBtn{display:none;margin-left:10px}
.foot{margin-top:auto;font-size:11px;color:var(--muted);border-top:1px solid var(--border);padding-top:8px;line-height:1.5}
#pageFoot{flex:none;border-top:1px solid var(--border);background:var(--panel);color:var(--muted);font-size:11px;padding:6px 16px;line-height:1.5}
#pageFoot b{color:var(--accent)}
/* ===== 管理类 tab 新组件（v3 7.1 #18，第七十六批）：复用既有 CSS 变量 ===== */
.mtab-h{font-size:13px;color:var(--accent);margin:14px 0 6px;font-weight:700}
.chklist{display:flex;flex-direction:column;gap:4px;max-height:240px;overflow:auto;margin:8px 0}
.chk{display:flex;align-items:center;gap:6px;font-size:12px;cursor:pointer;word-break:break-all}
.mem-body{white-space:pre-wrap;font-size:12px;color:var(--muted);margin:4px 0;max-height:120px;overflow:auto}
.ubar{display:flex;align-items:center;gap:8px;margin:4px 0}
.ubar-l{width:120px;flex:none;font-size:11px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:var(--muted)}
.ubar-t{flex:1;display:flex;gap:2px;height:14px;border-radius:4px;overflow:hidden;background:var(--panel2);min-width:60px}
.ubar-p{background:var(--accent);height:100%}
.ubar-c{background:var(--ok);height:100%}
.ubar-v{width:150px;flex:none;font-size:11px;color:var(--muted);text-align:right;white-space:nowrap}
/* ===== 引擎 tab 新组件（v4 审计批，第 108 批）：复用既有 CSS 变量 ===== */
.eng-range{font-size:11px;color:var(--muted);margin:4px 0 2px}
/* 手机布局适配（v3 7.1 #18，第七十六批）：照抄既有 @media 一行式风格 */
@media (max-width:720px){#sidebar{width:170px}.ubar-l{width:78px}.ubar-v{width:104px;font-size:10px}.chklist{max-height:180px}.card{padding:12px}header{gap:8px}}
</style>''';
