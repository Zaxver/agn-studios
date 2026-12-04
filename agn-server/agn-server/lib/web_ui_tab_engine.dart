/// AGN WebUI v2 —— 「引擎」tab JS 模块（v4 审计批，第 108 批）。
///
/// 移植 Operit 引擎页三区（Agent 循环 / 工具试跑 / 引擎参数），纯 JS 字符串、
/// 零 Dart 运行时依赖，共享 web_ui_js.dart 里的 fetchJSON / escapeHtml /
/// setBody / pre / settingsErr / setStatus / TAB_DATA 等既有工具函数。
///
/// 三个区全部直连**既有真实端点**，不新建任何前端持久化、不伪造结果：
///   - Agent 循环状态：GET /api/engine/agent-loop（并行任务表 + 会话表纯推导）
///     + 刷新按钮轮询；错误经 settingsErr 如实展示。
///   - 命令执行：GET /api/engine/tools 拿可试跑工具名 → POST /api/tools/run
///     （第 77 批工具测试器的真实后端）→ 结果 JSON 展示。
///   - 引擎参数：GET/POST /api/engine/params，每项带后端真实范围与说明；
///     400 校验失败原样显示后端错误文本，不在前端做二次夹逼。
///
/// 模块边界（与第 76 批 web_ui_tab_admin.dart 同构）：
///   body 加按钮（web_ui_body.dart）、js 加 switchTab 分支与本模块拼装
///   （web_ui_js.dart）、style 只补新组件样式（web_ui_style.dart）。
library;

/// 引擎 tab 的 JS 逻辑块（拼进 webUiJsBlock 末尾）。
const String webUiTabEngineJs = r'''

/* ===== 引擎页（v4 审计批，第 108 批）=====
   三区：Agent 循环状态 / 命令执行 / 引擎参数设置。
   数据全部来自真实端点：/api/engine/agent-loop、/api/tools/run、
   /api/engine/params、/api/engine/tools。失败一律如实显示，不伪造。 */
var ENGINE_POLL = null;

function tabEngine(){
  setBody("<div class='hint'>加载引擎状态…</div>");
  renderEnginePage();
  loadEngineAgentLoop();
  loadEngineTools();
  loadEngineParams();
}
function renderEnginePage(){
  setBody("<div class='hint'>引擎页（Agent 循环 / 工具试跑 / 引擎参数）· 全部直连真实端点</div>"
    +"<h3 class='mtab-h'>① Agent 循环状态</h3>"
    +"<div class='btns'><button class='primary' onclick='loadEngineAgentLoop()'>刷新</button>"
    +"<button onclick='toggleEnginePoll()' id='enginePollBtn'>开始轮询（3s）</button></div>"
    +"<div id='engineLoopOut'><div class='hint'>读取中…</div></div>"
    // v5 审计 P2-32：「命令执行」名不副实——本区是工具测试器
    // （POST /api/tools/run，19 个只读工具），不是 shell 终端。改名
    // 「工具试跑」消除歧义；shell 终端请用终端页（POST /api/terminal）。
    +"<h3 class='mtab-h'>② 工具试跑（Agent 工具调用，只读工具集）</h3>"
    +"<div class='field'><label>工具名（下拉为可试跑工具；也可手填）</label><input id='engTool' list='engToolList' placeholder='例如：time_info'></div>"
    +"<datalist id='engToolList'></datalist>"
    +"<div class='field'><label>参数 args（JSON 对象，留空即 {}）</label><textarea id='engArgs' style='width:100%;min-height:70px' placeholder='{}</textarea></div>"
    +"<div class='btns'><button class='primary' onclick='runEngineTool()'>执行（POST /api/tools/run）</button></div>"
    +"<div id='engineRunOut'></div>"
    +"<h3 class='mtab-h'>③ 引擎参数设置</h3>"
    +"<div id='engineParamsOut'><div class='hint'>读取中…</div></div>");
}

/* ---- ① Agent 循环状态 ---- */
function loadEngineAgentLoop(){
  var out=document.getElementById("engineLoopOut");
  if(out) out.innerHTML="<div class='hint'>读取中…（GET /api/engine/agent-loop）</div>";
  return fetchJSON("/api/engine/agent-loop").then(function(d){
    var el=document.getElementById("engineLoopOut"); if(!el) return;
    var act=(d&&d.active)||[];
    var gen=(d&&d.generating)||[];
    var done=(d&&d.recent_done)||[];
    function row(r){
    // v5 审计 P2-38：活动会话行内取消按钮——POST /api/parallel/cancel
    // （第 1430 批既有端点，此前引擎页未接）。取消后刷新循环状态。
    var cid=(r.conversation_id||"");
    return "<div class='tool'><b>"+esc(r.title||r.conversation_id)+"</b>"
      +" <span class='hint'>state: "+esc(r.state||"?")
      +" · 模型: "+esc(r.model||"-")
      +" · 消息: "+esc(String(r.messages==null?"?":r.messages))
      +" · 已运行: "+esc(String(r.age_ms||0))+"ms</span>"
      +" <button class='btn' onclick=\"cancelEngineTask('"+esc(cid)+"')\">取消</button></div>";
  }
    var html="<div class='hint'>GET /api/engine/agent-loop · 活动 "+act.length
      +" 个 / 正在生成 "+gen.length+" 个 / 任务总数 "+((d&&d.task_total)||0)
      +" / 会话总数 "+((d&&d.conversation_total)||0)+"</div>"
      +(d&&d.note?("<div class='hint'>"+esc(d.note)+"</div>"):"")
      +"<div class='mtab-h'>活动会话（"+(act.length)+"）</div>"
      +(act.length?act.map(row).join(""):"<div class='hint'>（当前没有活动生成任务）</div>")
      +"<div class='mtab-h'>最近完成（"+(done.length)+"）</div>"
      +(done.length?done.map(row).join(""):"<div class='hint'>（本进程暂无完成任务记录）</div>");
    el.innerHTML=html;
  }).catch(function(e){
    var el2=document.getElementById("engineLoopOut");
    if(el2) el2.innerHTML="<div class='errbox'>"+esc("GET /api/engine/agent-loop："+((e&&e.message)||e))+"</div>";
  });
}
function toggleEnginePoll(){
  var btn=document.getElementById("enginePollBtn");
  if(ENGINE_POLL){ clearInterval(ENGINE_POLL); ENGINE_POLL=null; if(btn) btn.textContent="开始轮询（3s）"; return; }
  ENGINE_POLL=setInterval(function(){
    /* 离开引擎页即自动停表，避免后台无意义请求 */
    if(!document.getElementById("engineLoopOut")){ clearInterval(ENGINE_POLL); ENGINE_POLL=null; return; }
    loadEngineAgentLoop();
  }, 3000);
  if(btn) btn.textContent="停止轮询";
}

/* ---- ② 工具试跑（P2-32 改名：原「命令执行」名不副实） ---- */
function loadEngineTools(){
  return fetchJSON("/api/engine/tools").then(function(d){
    var list=(d&&d.tools)||[];
    TAB_DATA.engineTools=list;
    var dl=document.getElementById("engToolList"); if(!dl) return;
    dl.innerHTML=list.map(function(n){ return "<option value='"+esc(n)+"'></option>"; }).join("");
  }).catch(function(e){
    var out=document.getElementById("engineRunOut");
    if(out) out.innerHTML="<div class='errbox'>"+esc("GET /api/engine/tools："+((e&&e.message)||e))+"</div>";
  });
}
/* v5 审计 P2-38：取消活动生成任务（POST /api/parallel/cancel，
   第 1430 批既有端点；取消成功后刷新 Agent 循环状态）。 */
function cancelEngineTask(cid){
  if(!cid) return;
  fetchJSON("/api/parallel/cancel", {method:"POST", body:JSON.stringify({conversation_id:cid})})
    .then(function(d){
      var note=(d&&d.note)?(" · "+d.note):"";
      if((d&&d.ok)===true){ loadEngineAgentLoop(); }
      else { alert("取消失败："+((d&&d.state)||"unknown")+note); }
    })
    .catch(function(e){ alert("POST /api/parallel/cancel 失败："+((e&&e.message)||e)); });
}
function runEngineTool(){
  var nameEl=document.getElementById("engTool");
  var argsEl=document.getElementById("engArgs");
  var out=document.getElementById("engineRunOut");
  var name=((nameEl&&nameEl.value)||"").trim();
  if(!name){ out.innerHTML="<div class='errbox'>请填写工具名</div>"; return; }
  var raw=((argsEl&&argsEl.value)||"").trim();
  var args={};
  if(raw){
    try{ args=JSON.parse(raw); }catch(e){ out.innerHTML="<div class='errbox'>"+esc("args 不是合法 JSON："+e.message)+"</div>"; return; }
    if(!args || typeof args!=="object" || Array.isArray(args)){ out.innerHTML="<div class='errbox'>args 必须是 JSON 对象</div>"; return; }
  }
  out.innerHTML="<div class='hint'>执行中…（POST /api/tools/run）</div>";
  fetchJSON("/api/tools/run", {method:"POST", body:JSON.stringify({tool:name, args:args})})
    .then(function(d){
      var ok=(d&&d.ok)===true;
      out.innerHTML="<div class='hint'>"+(ok?"执行成功":"执行返回失败")
        +" · POST /api/tools/run · tool="+esc(name)+"</div>"
        +pre(JSON.stringify(d,null,2));
    }).catch(function(e){
      out.innerHTML="<div class='errbox'>"+esc("POST /api/tools/run："+((e&&e.message)||e))+"</div>";
    });
}

/* ---- ③ 引擎参数设置 ---- */
function loadEngineParams(){
  return fetchJSON("/api/engine/params").then(function(d){
    TAB_DATA.engineParams=(d&&d.params)||[];
    TAB_DATA.engineModels=(d&&d.models)||[];
    renderEngineParams();
  }).catch(function(e){
    var out=document.getElementById("engineParamsOut");
    if(out) out.innerHTML="<div class='errbox'>"+esc("GET /api/engine/params："+((e&&e.message)||e))+"</div>";
  });
}
function renderEngineParams(){
  var ps=TAB_DATA.engineParams||[];
  var models=TAB_DATA.engineModels||[];
  if(!ps.length){ setEngineParamsBody("<div class='hint'>（后端未返回任何引擎参数）</div>"); return; }
  var rows=ps.map(function(p,i){
    var id="engP_"+i;
    var input="";
    if(p.type==="bool"){
      input="<select id='"+id+"'><option value='true'"+(p.value===true?" selected":"")+">true</option>"
        +"<option value='false'"+(p.value===false?" selected":"")+">false</option></select>";
    }else if(p.type==="model"){
      var opts=["auto"].concat(models.filter(function(m){ return m!=="auto"; }));
      if(opts.indexOf(String(p.value))<0 && p.value!=null) opts.unshift(String(p.value));
      input="<select id='"+id+"'>"+opts.map(function(m){
        return "<option value='"+esc(m)+"'"+(String(p.value)===String(m)?" selected":"")+">"+esc(m)+"</option>";
      }).join("")+"</select>";
    }else{
      var step=(p.type==="int")?"1":"0.1";
      input="<input id='"+id+"' type='number' step='"+step+"'"
        +(p.min!=null?(" min='"+esc(String(p.min))+"'"):"")
        +(p.max!=null?(" max='"+esc(String(p.max))+"'"):"")
        +" value='"+esc(String(p.value==null?"":p.value))+"'>";
    }
    return "<div class='tool'><b>"+esc(p.label||p.key)+"</b>"
      +" <span class='hint'>"+esc(p.key)+"</span>"
      +"<div class='eng-range'>合法范围："+esc(p.range||"—")
      +" · 当前值："+esc(String(p.value==null?"null":p.value))+"</div>"
      +(p.note?("<div class='hint'>"+esc(p.note)+"</div>"):"")
      +"<div class='field'>"+input+"</div></div>";
  }).join("");
  setEngineParamsBody("<div class='hint'>GET /api/engine/params · 共 "+ps.length
    +" 项 · 保存走 POST /api/engine/params（越界值后端如实 400，前端不做二次夹逼）</div>"
    +rows
    +"<div class='btns'><button class='primary' onclick='saveEngineParams()'>保存全部参数</button>"
    +"<button onclick='loadEngineParams()'>重新读取</button></div><div id='engineSaveOut'></div>");
}
function setEngineParamsBody(html){
  var out=document.getElementById("engineParamsOut");
  if(out) out.innerHTML=html;
}
function saveEngineParams(){
  var ps=TAB_DATA.engineParams||[];
  var patch={};
  for(var i=0;i<ps.length;i++){
    var el=document.getElementById("engP_"+i);
    if(!el) continue;
    var v=el.value;
    if(ps[i].type==="bool") patch[ps[i].key]=(v==="true");
    else if(ps[i].type==="model") patch[ps[i].key]=v;
    else patch[ps[i].key]=v; /* 数值交给后端校验（字符串也能解析） */
  }
  var out=document.getElementById("engineSaveOut");
  if(out) out.innerHTML="<div class='hint'>保存中…（POST /api/engine/params）</div>";
  fetchJSON("/api/engine/params", {method:"POST", body:JSON.stringify({params:patch})})
    .then(function(d){
      TAB_DATA.engineParams=(d&&d.params)||TAB_DATA.engineParams;
      renderEngineParams();
      setStatus("引擎参数已保存（"+(Object.keys((d&&d.applied)||{}).length)+" 项）", "good");
    }).catch(function(e){
      /* 400 校验失败：原样展示后端错误文本，不掩盖 */
      var o=document.getElementById("engineSaveOut");
      if(o) o.innerHTML="<div class='errbox'>"+esc("POST /api/engine/params："+((e&&e.message)||e))+"</div>";
    });
}
''';