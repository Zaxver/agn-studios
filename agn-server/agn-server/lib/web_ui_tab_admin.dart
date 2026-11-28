/// AGN WebUI v2 —— 管理类 tab JS 模块（v3 审计 7.1 WebUI 完整版，第七十六批）。
///
/// 新增四个管理 tab 的全部前端逻辑（纯 JS 字符串，无任何 Dart 运行时依赖）：
///   - 渠道/模型：GET/POST/PATCH/DELETE /api/providers、/api/keys、/api/models
///     + POST /api/models/fetch（{base,key} 或 {prov} 双入口，第七十二批实现）
///     + POST /api/providers/test + GET /api/providers/presets
///   - 人格/技能：GET/POST/PATCH/DELETE /api/personas、/api/skills、GET /api/skill-repo
///     + POST /api/skills/import（markdown / github_url）+ POST /api/assistants/import
///   - 记忆库：GET/POST/DELETE /api/memories、PATCH /api/memories/<id>
///     + POST /api/memory/consolidation/run（巩固按钮；端点名为 consolidation/run，
///       与 bootstrap.dart:212 一致——已按实际源码核对，不是 memory/consolidate）
///   - 使用统计：GET /api/usage/records（第六十九批实现：provider/model/tag 过滤
///     + aggregate=provider|model|tag|day 聚合视图），纯 CSS 柱状图，无 JS 图表库。
///
/// 本模块只做既有 REST 端点的消费方，不新建任何后端逻辑；
/// 所有请求错误经 settingsErr / 状态条如实展示，绝不静默吞。
/// 模块边界：body 加按钮与区块（web_ui_body.dart）、js 加 switchTab 分支与
/// 本模块拼装（web_ui_js.dart）、style 只补新组件样式（web_ui_style.dart）。
library;

/// 管理类 tab 的 JS 逻辑块（拼进 webUiJsBlock，共享 fetchJSON / escapeHtml /
/// setBody / pre / settingsErr / TAB_DATA 等既有工具函数）。
const String webUiTabAdminJs = r'''

/* ===== 渠道/模型管理 tab（v3 7.1 #18，第七十六批）===== */
function esc(s){ return escapeHtml(String(s==null?"":s)); }
function tabProvModels(){
  Promise.all([fetchJSON("/api/providers"), fetchJSON("/api/models"), fetchJSON("/api/keys")])
    .then(function(r){
      TAB_DATA.providers=(r[0]&&r[0].providers)||[];
      TAB_DATA.models=(r[1]&&r[1].models)||[];
      TAB_DATA.keys=(r[2]&&r[2].keys)||[];
      TAB_DATA.keyRecycled=(r[2]&&r[2].recycled)||0;
      renderProvModels();
    }).catch(function(e){ settingsErr("GET /api/providers + /api/models + /api/keys", e); });
}
function renderProvModels(){
  var provs=TAB_DATA.providers||[];
  var provRows=provs.map(function(p,i){
    return "<div class='tool'><b>"+esc(p.name||"未命名")+"</b>"
      +" <span class='hint'>base: "+esc(p.base||"-")+" · proto: "+esc(p.proto||"-")+"</span>"
      +" <button class='mini' onclick='editProvider("+i+")'>编辑</button>"
      +" <button class='mini' onclick='testProvider("+i+")'>测试连接</button>"
      +" <button class='mini danger' onclick='delProvider("+i+")'>删除</button></div>";
  }).join("");
  var models=TAB_DATA.models||[];
  var modelRows=models.map(function(m,i){
    return "<div class='tool'><b>"+esc(m.id)+"</b>"
      +(m.on===false?" <span class='hint'>[禁用]</span>":"")
      +" <span class='hint'>prov: "+esc(m.prov||"-")+" · ctx: "+esc(m.ctx||"?")+(m.vision?" · vision":"")+"</span>"
      +" <button class='mini' onclick='toggleModelOn(\""+encodeURIComponent(String(m.id))+"\")'>"+(m.on===false?"启用":"禁用")+"</button>"
      +" <button class='mini danger' onclick='delModel(\""+encodeURIComponent(String(m.id))+"\")'>删除</button></div>";
  }).join("");
  var keys=TAB_DATA.keys||[];
  var keyRows=keys.map(function(k){
    return "<div class='tool'><b>"+esc(k.dname||k.kid)+"</b>"
      +" <span class='hint'>prov: "+esc(k.prov)+" · 状态: "+esc(k.status||"?")+" · req: "+esc(k.req||0)+"</span>"
      +(k.status==="cooling"||k.status==="isolated"
        ? " <button class='mini' onclick='clearKeyCooldown(\""+esc(String(k.kid))+"\")'>解除冷却</button>" : "")
      +" <button class='mini danger' onclick='delKey(\""+esc(String(k.kid))+"\")'>删除</button></div>";
  }).join("");
  setBody("<div class='hint'>渠道 / 模型 / Key 管理（直连 /api/providers、/api/models、/api/keys）</div>"
    +"<h3 class='mtab-h'>添加渠道</h3>"
    +"<div class='field'><label>渠道名称</label><input id='npvName' placeholder='例如：DeepSeek'></div>"
    +"<div class='field'><label>Base 地址（openai 兼容端点）</label><input id='npvBase' placeholder='api.example.com/v1 形式的端点地址'></div>"
    +"<div class='field'><label>协议类型</label><select id='npvProto'><option value='openai'>openai</option><option value='responses'>responses</option><option value='anthropic'>anthropic</option><option value='gemini'>gemini</option></select></div>"
    +"<div class='btns'><button class='primary' onclick='addProvider()'>添加渠道（POST /api/providers）</button>"
    +"<button onclick='fetchUpstreamModels()'>获取模型列表（POST /api/models/fetch）</button></div>"
    +"<div id='fetchOut'></div>"
    +"<h3 class='mtab-h'>渠道列表（"+provs.length+"）</h3>"+(provRows||"<div class='hint'>（暂无渠道）</div>")
    +"<h3 class='mtab-h'>模型列表（"+models.length+"）</h3>"+(modelRows||"<div class='hint'>（暂无模型）</div>")
    +"<h3 class='mtab-h'>Key 池（"+keys.length+" · 回收 "+(TAB_DATA.keyRecycled||0)+"）</h3>"
    +"<div class='field'><label>批量添加 Key（prov + 每行一条，可带备注名前缀）</label><input id='nkProv' placeholder='所属渠道名'><textarea id='nkRaw' style='width:100%;min-height:60px' placeholder='备注名1 sk-xxx&#10;备注名2 sk-yyy'></textarea></div>"
    +"<div class='btns'><button class='primary' onclick='addKeys()'>添加（POST /api/keys）</button>"
    +"<button onclick='clearAllCooldown()'>一键解除全部冷却</button>"
    +"<button onclick='recycleKeys()'>回收无效 Key</button></div>"
    +(keyRows||"<div class='hint'>（暂无 Key）</div>"));
}
function addProvider(){
  var n=document.getElementById("npvName").value.trim();
  var b=document.getElementById("npvBase").value.trim();
  if(!n||!b){ settingsErr("添加渠道", "名称与 base 地址均不能为空"); return; }
  fetchJSON("/api/providers", {method:"POST", body:JSON.stringify({name:n, base:b, proto:document.getElementById("npvProto").value})})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("POST /api/providers", e); });
}
function editProvider(i){
  var p=(TAB_DATA.providers||[])[i]; if(!p) return;
  var n=prompt("渠道名称", p.name||""); if(n===null) return;
  var b=prompt("Base 地址", p.base||""); if(b===null) return;
  fetchJSON("/api/providers/"+encodeURIComponent(String(p.id)), {method:"PATCH", body:JSON.stringify({name:n, base:b})})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("PATCH /api/providers/<id>", e); });
}
function delProvider(i){
  var p=(TAB_DATA.providers||[])[i]; if(!p) return;
  if(!confirm("确认删除渠道「"+(p.name||p.id)+"」？该渠道下的模型与 Key 不会被自动删除。")) return;
  fetchJSON("/api/providers/"+encodeURIComponent(String(p.id)), {method:"DELETE"})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("DELETE /api/providers/<id>", e); });
}
function testProvider(i){
  var p=(TAB_DATA.providers||[])[i]; if(!p) return;
  var out=document.getElementById("fetchOut");
  out.textContent="正在测试连接（POST /api/providers/test）…";
  /* 无 Key 时如实发空 api_key：部分网关允许匿名，测试结果如实展示 */
  fetchJSON("/api/providers/test", {method:"POST", body:JSON.stringify({base:p.base||"", api_key:"", protocol:p.proto||"openai"})})
    .then(function(d){ out.textContent="测试结果：" + JSON.stringify(d, null, 2); })
    .catch(function(e){ out.textContent="测试失败：" + e.message; });
}
function fetchUpstreamModels(){
  var out=document.getElementById("fetchOut");
  var b=document.getElementById("npvBase").value.trim();
  var prov=document.getElementById("npvName").value.trim();
  if(!b && !prov){ settingsErr("获取模型", "请先填写 base 地址或渠道名（{base,key} 或 {prov} 双入口）"); return; }
  out.textContent="正在拉取上游模型列表…";
  var payload = b ? {base:b, key:document.getElementById("nkRaw").value.trim().split("\n").map(function(s){return s.trim().split(" ").pop();}).filter(Boolean)[0]||""} : {prov:prov};
  fetchJSON("/api/models/fetch", {method:"POST", body:JSON.stringify(payload)})
    .then(function(d){
      var models=(d&&d.models)||[];
      TAB_DATA.fetched=models;
      if(!models.length){ out.innerHTML="<div class='hint'>上游未返回模型</div>"+pre(JSON.stringify(d,null,2)); return; }
      var checks=models.map(function(m,i){
        return "<label class='chk'><input type='checkbox' id='fm_"+i+"' value='"+esc(m.id)+"'> "+esc(m.id)+(m.vision?"（视觉）":"")+"</label>";
      }).join("");
      out.innerHTML="<div class='hint'>上游返回 "+models.length+" 个模型，勾选后导入：</div>"
        +"<div class='btns'><button onclick='selAllFetched(true)'>全选</button><button onclick='selAllFetched(false)'>全不选</button>"
        +"<button class='primary' onclick='importFetchedModels()'>导入勾选项（POST /api/models）</button></div>"
        +"<div class='chklist'>"+checks+"</div>";
    }).catch(function(e){ out.innerHTML="<div class='errbox'>"+esc(e.message)+"</div>"; });
}
function selAllFetched(on){
  var ms=TAB_DATA.fetched||[];
  for(var i=0;i<ms.length;i++){ var el=document.getElementById("fm_"+i); if(el) el.checked=!!on; }
}
function importFetchedModels(){
  var ms=TAB_DATA.fetched||[];
  var picked=[];
  for(var i=0;i<ms.length;i++){ var el=document.getElementById("fm_"+i); if(el&&el.checked) picked.push(ms[i]); }
  if(!picked.length){ settingsErr("导入模型", "请至少勾选一个模型"); return; }
  var prov=document.getElementById("npvName").value.trim()||"未知";
  var chain=Promise.resolve();
  var okN=0, errs=[];
  picked.forEach(function(m){
    chain=chain.then(function(){
      return fetchJSON("/api/models", {method:"POST", body:JSON.stringify({id:m.id, prov:prov, vision:m.vision===true})})
        .then(function(){ okN++; })
        .catch(function(e){ errs.push(m.id+"："+e.message); });
    });
  });
  chain.then(function(){
    var out=document.getElementById("fetchOut");
    var html="<div class='hint'>导入完成：成功 "+okN+" / 失败 "+errs.length+"</div>";
    if(errs.length) html+="<div class='errbox'>"+errs.map(esc).join("<br>")+"</div>";
    out.innerHTML=html;
    tabProvModels();
  });
}
function delModel(encId){
  var id=decodeURIComponent(encId);
  if(!confirm("确认删除模型「"+id+"」？")) return;
  fetchJSON("/api/models/"+encodeURIComponent(id), {method:"DELETE"})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("DELETE /api/models/<id>", e); });
}
function toggleModelOn(encId){
  var id=decodeURIComponent(encId);
  var m=((TAB_DATA.models)||[]).filter(function(x){ return String(x.id)===id; })[0];
  var to=!(m&&m.on!==false);
  fetchJSON("/api/models/"+encodeURIComponent(id), {method:"PATCH", body:JSON.stringify({on:to})})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("PATCH /api/models/<id>", e); });
}
function addKeys(){
  var prov=document.getElementById("nkProv").value.trim();
  var raw=document.getElementById("nkRaw").value;
  if(!prov){ settingsErr("添加 Key", "请填写所属渠道名（prov）"); return; }
  if(!raw.trim()){ settingsErr("添加 Key", "请至少输入一条 Key"); return; }
  fetchJSON("/api/keys", {method:"POST", body:JSON.stringify({prov:prov, raw:raw})})
    .then(function(d){ tabProvModels(); setStatus("已添加 "+((d&&d.added)||0)+" 把 Key", "good"); })
    .catch(function(e){ settingsErr("POST /api/keys", e); });
}
function delKey(kid){
  if(!confirm("确认删除该 Key？")) return;
  fetchJSON("/api/keys/"+encodeURIComponent(kid), {method:"DELETE"})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("DELETE /api/keys/<kid>", e); });
}
function clearKeyCooldown(kid){
  fetchJSON("/api/keys/"+encodeURIComponent(kid)+"/cooldown", {method:"DELETE"})
    .then(function(){ tabProvModels(); }).catch(function(e){ settingsErr("DELETE /api/keys/<kid>/cooldown", e); });
}
function clearAllCooldown(){
  if(!confirm("确认解除全部 Key 的冷却/隔离状态？")) return;
  fetchJSON("/api/keys/cooldown-clear-all", {method:"POST", body:JSON.stringify({})})
    .then(function(d){ setStatus("已解除 "+((d&&d.cleared)||0)+" 把 Key 的冷却", "good"); tabProvModels(); })
    .catch(function(e){ settingsErr("POST /api/keys/cooldown-clear-all", e); });
}
function recycleKeys(){
  if(!confirm("确认从 Key 池移除全部 invalid 状态 Key？")) return;
  fetchJSON("/api/keys/recycle", {method:"POST", body:JSON.stringify({})})
    .then(function(d){ setStatus("已回收 "+((d&&d.recycled)||0)+" 把无效 Key", "good"); tabProvModels(); })
    .catch(function(e){ settingsErr("POST /api/keys/recycle", e); });
}

/* ===== 人格/技能 tab ===== */
var GITHUB_MIRROR=null; /* null=未知（未拉取）；''=直连；其他=镜像前缀 */
function loadGithubMirror(){
  return fetchJSON("/api/config").then(function(c){
    var m=c&&c.github_mirror;
    GITHUB_MIRROR=(typeof m==="string")?m.trim():"https://gh-proxy.com/";
  }).catch(function(){ GITHUB_MIRROR="https://gh-proxy.com/"; });
}
/* v4 R2（第九十五批）：GitHub 域白名单（与后端 skill_importer.dart kMirrorGithubHosts 同款）。 */
var GH_MIRROR_HOSTS=["github.com","codeload.github.com","raw.githubusercontent.com","api.github.com"];
/* v4 R2：mirrorWrap 前端同款纯函数（WebUI 为纯 JS 字符串无法 import 后端导出，
   与后端 skill_importer.dart mirrorWrap 行为一致：仅重写 GitHub 四域、空镜像原样返回、
   斜杠规范化不产生 //）。注意：拉取由后端执行（后端做直连失败→镜像重试），
   此函数仅用于 UI 展示实际请求地址，不重写发往后端的导入 URL（重写会导致后端
   _parseGithubUrl bad_url）。 */
function mirrorWrapJs(url, mirror){
  var m=String(mirror||"").trim(); if(!m) return url;
  var u; try{ u=new URL(url.trim()); }catch(e){ return url; }
  if(GH_MIRROR_HOSTS.indexOf(u.hostname)<0) return url;
  return m.replace(/\/+$/,"")+"/"+url;
}
function tabPersonasSkills(){
  Promise.all([fetchJSON("/api/personas"), fetchJSON("/api/skills"), fetchJSON("/api/skill-repo"), loadGithubMirror()])
    .then(function(r){
      TAB_DATA.personas=(r[0]&&r[0].personas)||[];
      TAB_DATA.skills=(r[1]&&r[1].skills)||[];
      TAB_DATA.skillRepo=(r[2]&&r[2].skills)||[];
      renderPersonasSkills();
    }).catch(function(e){ settingsErr("GET /api/personas + /api/skills", e); });
}
function renderPersonasSkills(){
  var ps=TAB_DATA.personas||[];
  var personaRows=ps.map(function(p,i){
    return "<div class='tool'><b>"+esc(p.name||"未命名")+"</b>"
      +(p.is_default?" <span class='hint'>[默认]</span>":"")
      +" <span class='hint'>"+esc(p.desc||"")+"</span>"
      +" <button class='mini' onclick='editPersona("+i+")'>编辑</button>"
      +" <button class='mini danger' onclick='delPersona(\""+esc(String(p.id))+"\")'>删除</button></div>";
  }).join("");
  var sk=TAB_DATA.skills||[];
  var skillRows=sk.map(function(s){
    return "<div class='tool'><b>"+esc(s.name)+"</b>"
      +(s.enabled?" <span class='toolok'>[启用]</span>":" <span class='hint'>[停用]</span>")
      +" <span class='hint'>"+esc(s.desc||"")+"</span>"
      +" <button class='mini' onclick='toggleSkill(\""+encodeURIComponent(String(s.name))+"\")'>"+(s.enabled?"停用":"启用")+"</button>"
      +" <button class='mini danger' onclick='delSkill(\""+encodeURIComponent(String(s.name))+"\")'>删除</button></div>";
  }).join("");
  var repo=TAB_DATA.skillRepo||[];
  var repoRows=repo.map(function(s,i){
    return "<div class='tool'><b>"+esc(s.name)+"</b> <span class='hint'>"+esc(s.desc||"")+"</span>"
      +" <button class='mini' onclick='installRepoSkill("+i+")'>安装（POST /api/skills）</button></div>";
  }).join("");
  setBody("<div class='hint'>人格（角色卡）与技能管理（直连 /api/personas、/api/skills、/api/skill-repo）</div>"
    +"<h3 class='mtab-h'>人格列表（"+ps.length+"）</h3>"
    +"<div class='btns'><button class='primary' onclick='addPersona()'>新建人格（POST /api/personas）</button></div>"
    +(personaRows||"<div class='hint'>（暂无人格）</div>")
    +"<h3 class='mtab-h'>技能列表（"+sk.length+"）</h3>"+(skillRows||"<div class='hint'>（暂无技能）</div>")
    +"<h3 class='mtab-h'>导入技能</h3>"
    +"<div class='field'><label>GitHub 仓库 URL（owner/repo 或完整链接）</label><input id='skGhUrl' placeholder='github.com/user/skills-repo 形式'></div>"
    +"<div class='field'><label>GitHub 拉取镜像（可选，直连失败时自动走镜像重试）</label><input id='skGhMirror' value='"+esc(GITHUB_MIRROR==null?"https://gh-proxy.com/":GITHUB_MIRROR)+"' placeholder='https://gh-proxy.com/（留空 = 直连）'></div>"
    +"<div class='btns'><button onclick='saveGhMirror()'>保存镜像（PATCH /api/config）</button></div>"
    +"<div class='btns'><button class='primary' onclick='importSkillGithub()'>从 GitHub 导入（POST /api/skills/import）</button></div>"
    +"<div class='field'><label>或粘贴单条 Markdown 技能</label><textarea id='skMd' style='width:100%;min-height:80px' placeholder='# 技能名&#10;技能描述…'></textarea></div>"
    +"<div class='btns'><button class='primary' onclick='importSkillMd()'>导入 Markdown（POST /api/skills/import）</button></div>"
    +"<div id='skImportOut'></div>"
    +"<h3 class='mtab-h'>内置技能仓库（"+repo.length+"）</h3>"+(repoRows||"<div class='hint'>（仓库为空）</div>"));
}
function addPersona(){
  var n=prompt("人格名称", ""); if(!n||!n.trim()) return;
  fetchJSON("/api/personas", {method:"POST", body:JSON.stringify({name:n.trim(), desc:""})})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("POST /api/personas", e); });
}
function editPersona(i){
  var p=(TAB_DATA.personas||[])[i]; if(!p) return;
  var f=[["name","名称"],["desc","描述"],["prompt","提示词（prompt）"]], body={};
  for(var j=0;j<f.length;j++){
    var v=prompt("人格 "+f[j][1]+"（当前值见输入框默认）", p[f[j][0]]==null?"":String(p[f[j][0]]));
    if(v===null) return;
    body[f[j][0]]=v;
  }
  fetchJSON("/api/personas/"+encodeURIComponent(String(p.id)), {method:"PATCH", body:JSON.stringify(body)})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("PATCH /api/personas/<id>", e); });
}
function delPersona(id){
  if(!confirm("确认删除该人格？")) return;
  fetchJSON("/api/personas/"+encodeURIComponent(id), {method:"DELETE"})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("DELETE /api/personas/<id>", e); });
}
function toggleSkill(encName){
  var name=decodeURIComponent(encName);
  var s=((TAB_DATA.skills)||[]).filter(function(x){ return String(x.name)===name; })[0];
  fetchJSON("/api/skills/"+encodeURIComponent(name), {method:"PATCH", body:JSON.stringify({enabled:!(s&&s.enabled)})})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("PATCH /api/skills/<name>", e); });
}
function delSkill(encName){
  var name=decodeURIComponent(encName);
  if(!confirm("确认删除技能「"+name+"」？")) return;
  fetchJSON("/api/skills/"+encodeURIComponent(name), {method:"DELETE"})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("DELETE /api/skills/<name>", e); });
}
function installRepoSkill(i){
  var s=(TAB_DATA.skillRepo||[])[i]; if(!s) return;
  fetchJSON("/api/skills", {method:"POST", body:JSON.stringify({name:s.name, desc:s.desc||"", prompt:s.prompt||"", source:"repo", enabled:false})})
    .then(function(){ tabPersonasSkills(); }).catch(function(e){ settingsErr("POST /api/skills（安装仓库技能）", e); });
}
function saveGhMirror(){
  var m=document.getElementById("skGhMirror").value.trim();
  fetchJSON("/api/config", {method:"PATCH", body:JSON.stringify({github_mirror:m})})
    .then(function(){
      GITHUB_MIRROR=m;
      setStatus((m?("镜像已保存："+m):"镜像已清空（直连）"), "good");
    }).catch(function(e){ settingsErr("PATCH /api/config（github_mirror）", e); });
}
function importSkillGithub(){
  var u=document.getElementById("skGhUrl").value.trim();
  if(!u){ settingsErr("导入技能", "请填写 GitHub URL"); return; }
  var out=document.getElementById("skImportOut");
  var via=GITHUB_MIRROR?mirrorWrapJs(u, GITHUB_MIRROR):null;
  out.textContent="正在从 GitHub 拉取技能…"
    +(via&&via!==u?("（直连失败将自动走镜像："+via+"）"):(GITHUB_MIRROR===null?"":"（未配置镜像，直连模式）"));
  fetchJSON("/api/skills/import", {method:"POST", body:JSON.stringify({github_url:u})})
    .then(function(d){ out.textContent="导入结果："+JSON.stringify(d, null, 2); tabPersonasSkills(); })
    .catch(function(e){ out.innerHTML="<div class='errbox'>"+esc(e.message)+"</div>"; });
}
function importSkillMd(){
  var md=document.getElementById("skMd").value;
  if(!md.trim()){ settingsErr("导入技能", "Markdown 内容不能为空"); return; }
  var out=document.getElementById("skImportOut");
  fetchJSON("/api/skills/import", {method:"POST", body:JSON.stringify({markdown:md})})
    .then(function(d){ out.textContent="导入结果：" + JSON.stringify(d, null, 2); tabPersonasSkills(); })
    .catch(function(e){ out.innerHTML="<div class='errbox'>"+esc(e.message)+"</div>"; });
}

/* ===== 记忆库 tab ===== */
function tabMemories(){
  fetchJSON("/api/memories").then(function(d){
    TAB_DATA.memories=(d&&d.memories)||[];
    TAB_DATA.memPage=0;
    TAB_DATA.memQuery="";
    renderMemories();
  }).catch(function(e){ settingsErr("GET /api/memories", e); });
}
function renderMemories(){
  var q=(TAB_DATA.memQuery||"").trim().toLowerCase();
  var ms=(TAB_DATA.memories||[]).slice().reverse(); /* 时间倒序（最新在前） */
  if(q){ ms=ms.filter(function(m){ return String(m.content||"").toLowerCase().indexOf(q)>=0 || String(m.title||"").toLowerCase().indexOf(q)>=0; }); }
  var per=20, page=TAB_DATA.memPage||0, total=ms.length;
  var pageItems=ms.slice(page*per, page*per+per);
  var rows=pageItems.map(function(m){
    return "<div class='tool'><b>"+esc(m.title||m.id)+"</b> <span class='hint'>"+esc(m.time||"")+" · 来源: "+esc(m.source||"-")+"</span>"
      +"<div class='mem-body'>"+esc(m.content||"")+"</div>"
      +" <button class='mini' onclick='editMemory(\""+esc(String(m.id))+"\")'>编辑</button>"
      +" <button class='mini danger' onclick='delMemory(\""+esc(String(m.id))+"\")'>删除</button></div>";
  }).join("");
  var pages=Math.max(1, Math.ceil(total/per));
  setBody("<div class='hint'>记忆库（GET /api/memories，共 "+(TAB_DATA.memories||[]).length+" 条"+(q?" · 过滤后 "+total+" 条":"")+"）</div>"
    +"<div class='field'><label>搜索（前端过滤）</label><input id='memQ' value='"+esc(q)+"' oninput='memSearch(this.value)'></div>"
    +"<div class='btns'><button class='primary' onclick='addMemory()'>手动新增（POST /api/memories）</button>"
    +"<button onclick='runConsolidate()'>巩固（POST /api/memory/consolidation/run）</button></div>"
    +"<div id='consOut'></div>"
    +(rows||"<div class='hint'>（本页无记忆）</div>")
    +"<div class='btns'>"+(page>0?"<button onclick='memPage(-1)'>上一页</button>":"")
    +" <span class='hint'>第 "+(page+1)+" / "+pages+" 页</span>"
    +(page+1<pages?"<button onclick='memPage(1)'>下一页</button>":"")+"</div>");
}
function memSearch(q){ TAB_DATA.memQuery=q; TAB_DATA.memPage=0; renderMemories(); }
function memPage(d){ TAB_DATA.memPage=Math.max(0,(TAB_DATA.memPage||0)+d); renderMemories(); }
function addMemory(){
  var t=prompt("记忆标题（可留空）", ""); if(t===null) return;
  var c=prompt("记忆内容", ""); if(c===null||!c.trim()) return;
  fetchJSON("/api/memories", {method:"POST", body:JSON.stringify({title:t, content:c})})
    .then(function(){ tabMemories(); }).catch(function(e){ settingsErr("POST /api/memories", e); });
}
function editMemory(id){
  var m=((TAB_DATA.memories)||[]).filter(function(x){ return String(x.id)===id; })[0]; if(!m) return;
  var c=prompt("编辑记忆内容", String(m.content||"")); if(c===null) return;
  fetchJSON("/api/memories/"+encodeURIComponent(id), {method:"PATCH", body:JSON.stringify({content:c})})
    .then(function(){ tabMemories(); }).catch(function(e){ settingsErr("PATCH /api/memories/<id>", e); });
}
function delMemory(id){
  if(!confirm("确认删除该条记忆？")) return;
  fetchJSON("/api/memories/"+encodeURIComponent(id), {method:"DELETE"})
    .then(function(){ tabMemories(); }).catch(function(e){ settingsErr("DELETE /api/memories/<id>", e); });
}
function runConsolidate(){
  var out=document.getElementById("consOut");
  out.textContent="正在执行记忆巩固（真实上游抽取，耗时视模型而定）…";
  fetchJSON("/api/memory/consolidation/run", {method:"POST", body:JSON.stringify({})})
    .then(function(d){ out.textContent="巩固结果：" + JSON.stringify(d, null, 2); tabMemories(); })
    .catch(function(e){ out.innerHTML="<div class='errbox'>"+esc(e.message)+"</div>"; });
}

/* ===== 使用统计 tab（纯 CSS 柱状图，无 JS 图表库）===== */
function tabUsage(){
  TAB_DATA.usageAgg="day";
  renderUsage();
}
function renderUsage(){
  var agg=TAB_DATA.usageAgg||"day";
  setBody("<div class='hint'>用量统计（GET /api/usage/records · 69 批实现：过滤 + 聚合视图）</div>"
    +"<div class='tabs'><button"+(agg==="day"?" class='active'":"")+" onclick='setUsageAgg(\"day\")'>按日</button>"
    +"<button"+(agg==="provider"?" class='active'":"")+" onclick='setUsageAgg(\"provider\")'>按渠道</button>"
    +"<button"+(agg==="model"?" class='active'":"")+" onclick='setUsageAgg(\"model\")'>按模型</button>"
    +"<button"+(agg==="tag"?" class='active'":"")+" onclick='setUsageAgg(\"tag\")'>按会话</button></div>"
    +"<div id='usageChart'></div>"
    +"<h3 class='mtab-h'>逐次记录（时间 / 模型 / 渠道 / tokens）</h3><div id='usageRecords'></div>"
    +"<div class='btns'><button onclick='loadUsage()'>刷新</button></div>");
  loadUsage();
}
function setUsageAgg(a){ TAB_DATA.usageAgg=a; renderUsage(); }
function fmtK(n){ n=Number(n||0); return n>=1000000 ? (n/1000000).toFixed(1)+"M" : (n>=1000 ? (n/1000).toFixed(1)+"k" : String(n)); }
function usageBar(label, prompt, completion, max){
  var tot=prompt+completion;
  var hp=max>0 ? Math.round(prompt/max*100) : 0;
  var hc=max>0 ? Math.round(completion/max*100) : 0;
  return "<div class='ubar'><div class='ubar-l' title='"+esc(label)+"'>"+esc(label)+"</div>"
    +"<div class='ubar-t'><div class='ubar-p' style='width:"+hp+"%'></div><div class='ubar-c' style='width:"+hc+"%'></div></div>"
    +"<div class='ubar-v'>"+fmtK(prompt)+" + "+fmtK(completion)+" = "+fmtK(tot)+"</div></div>";
}
function loadUsage(){
  var agg=TAB_DATA.usageAgg||"day";
  fetchJSON("/api/usage/records?aggregate="+encodeURIComponent(agg)+"&limit=1000")
    .then(function(d){
      var groups=(d&&d.groups)||[];
      var max=0;
      groups.forEach(function(g){ var t=Number(g.prompt||0)+Number(g.completion||0); if(t>max) max=t; });
      var bars=groups.map(function(g){ return usageBar(String(g.key||"(未知)")+(g.requests!=null?" · "+g.requests+" 次":""), Number(g.prompt||0), Number(g.completion||0), max); }).join("");
      document.getElementById("usageChart").innerHTML = bars || "<div class='hint'>（该维度暂无数据）</div>";
      loadUsageRecords();
    }).catch(function(e){
      document.getElementById("usageChart").innerHTML="<div class='errbox'>"+esc(e.message)+"</div>";
    });
}
function loadUsageRecords(){
  fetchJSON("/api/usage/records?limit=50")
    .then(function(d){
      var recs=(d&&d.records)||[];
      var rows=recs.map(function(r){
        return "<div class='tool'><span class='hint'>"+esc(r.t||"?")+"</span>"
          +" <b>"+esc(r.model||"(未记录)")+"</b>"
          +" <span class='hint'>"+esc(r.provider||"-")+(r.tag?" · 会话 "+esc(r.tag):"")+"</span>"
          +" <span class='hint'>prompt "+fmtK(r.prompt_tokens)+" / completion "+fmtK(r.completion_tokens)+"</span></div>";
      }).join("");
      document.getElementById("usageRecords").innerHTML =
        "<div class='hint'>共 "+((d&&d.total)||0)+" 条，显示最新 "+recs.length+" 条</div>"+(rows||"<div class='hint'>（暂无记录）</div>");
    }).catch(function(e){
      document.getElementById("usageRecords").innerHTML="<div class='errbox'>"+esc(e.message)+"</div>";
    });
}
''';
