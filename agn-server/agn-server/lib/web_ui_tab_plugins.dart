/// AGN WebUI v2 —— 插件管理 tab JS 模块（v5 P2-13/P1-13/P1-27/P2-12）。
///
/// 与第 76 批 web_ui_tab_admin.dart / 第 108 批 web_ui_tab_engine.dart 同构：
/// 纯 JS 字符串模块，只做既有 REST 端点的消费方，不新建任何后端逻辑。
/// 消费端点（api_v1428.dart 全部已实现）：
///   - GET /api/tool-pkgs：已安装插件列表（{installed: [...]}）
///   - POST /api/tool-pkgs/install-dsh：npm（dsh）八步安装链
///   - POST /api/tool-pkgs/install：本地 AGNP manifest 直装
///   - DELETE /api/tool-pkgs/<name>：卸载（同步清理脚本/设置/views + 工具循环）
///   - GET /api/plugins/msgmenu：插件消息菜单注册表（P1-27）
///   - GET /api/plugins/<name>/views：dsh 插件 view JSON（P2-12 渲染位）
///
/// P2-12 前端渲染：view JSON 组件树 → 基础 HTML 渲染（panel/row/text/
/// metric/list 等固定组件目录的简化呈现，绑定 `{"$":"data.path"}` 以
/// 路径文本如实展示——WebUI 侧不做数据绑定求值，绑定路径原样可见）。
library;

/// 插件管理 tab 的 JS 逻辑块（拼进 webUiJsBlock，共享 fetchJSON / esc /
/// setBody / pre / settingsErr / TAB_DATA 等既有工具函数）。
const String webUiTabPluginsJs = r'''
/* ===== 插件管理 tab（v5 P2-13/P1-13/P1-27/P2-12）===== */
function tabPlugins(){
  TAB_DATA.plugins=[];
  TAB_DATA.msgmenu=[];
  Promise.all([fetchJSON("/api/tool-pkgs"), fetchJSON("/api/plugins/msgmenu").catch(function(e){return {entries:[]};})])
    .then(function(r){
      TAB_DATA.plugins=(r[0]&&r[0].installed)||[];
      TAB_DATA.msgmenu=(r[1]&&r[1].entries)||[];
      renderPlugins();
    }).catch(function(e){ settingsErr("GET /api/tool-pkgs", e); });
}
function renderPlugins(){
  var pkgs=TAB_DATA.plugins||[];
  var rows=pkgs.map(function(p,i){
    var m=(p&&p.manifest)||{};
    return "<div class='tool'><b>"+esc(p.name)+"</b> <span class='hint'>v"+esc(p.version||"?")+"</span>"
      +" <span class='hint'>"+esc(m.description||"")+"</span>"
      +(m.tools&&m.tools.length?" <span class='hint'>tools: "+esc(m.tools.join(", "))+"</span>":"")
      +(m.mounts&&m.mounts.length?" <span class='hint'>mounts: "+esc(m.mounts.join(", "))+"</span>":"")
      +" <button class='mini' onclick='showPluginViews(\""+encodeURIComponent(String(p.name))+"\")'>views</button>"
      +" <button class='mini danger' onclick='uninstallPlugin(\""+encodeURIComponent(String(p.name))+"\")'>卸载</button></div>";
  }).join("");
  var mm=TAB_DATA.msgmenu||[];
  var mmRows=mm.map(function(e){
    return "<div class='tool'><b>"+esc(e.label)+"</b> <span class='hint'>"+esc(e.pkg)+" / "+esc(e.id)+" · kind: "+esc(e.kind)+"</span></div>";
  }).join("");
  setBody("<div class='hint'>插件管理（GET/POST/DELETE /api/tool-pkgs* · GET /api/plugins/msgmenu）</div>"
    +"<h3 class='mtab-h'>npm 安装（dsh 插件，POST /api/tool-pkgs/install-dsh）</h3>"
    +"<div class='field'><label>npm 包名</label><input id='plgName' placeholder='例如：some-dsh-plugin'></div>"
    +"<div class='field'><label>版本</label><input id='plgVer' value='latest'></div>"
    +"<div class='btns'><button class='primary' onclick='installDshPkg()'>npm 安装</button></div>"
    +"<div id='plgDshOut'></div>"
    +"<h3 class='mtab-h'>本地 manifest 安装（AGNP v1，POST /api/tool-pkgs/install）</h3>"
    +"<div class='field'><label>manifest JSON</label><textarea id='plgManifest' style='width:100%;min-height:80px' placeholder='粘贴 AGNP v1 manifest JSON'></textarea></div>"
    +"<div class='btns'><button class='primary' onclick='installLocalPkg()'>安装</button></div>"
    +"<div id='plgLocalOut'></div>"
    +"<h3 class='mtab-h'>已安装（"+pkgs.length+"）</h3>"+(rows||"<div class='hint'>（暂无已安装插件）</div>")
    +"<h3 class='mtab-h'>插件消息菜单注册表（"+mm.length+"）</h3>"+(mmRows||"<div class='hint'>（无 msgmenu 贡献项）</div>"));
}
function plgOut(id, html){ var o=document.getElementById(id); if(o) o.innerHTML=html; }
function installDshPkg(){
  var n=(document.getElementById("plgName").value||"").trim();
  var v=(document.getElementById("plgVer").value||"").trim();
  if(!n||!v){ plgOut("plgDshOut","<div class='errbox'>npm 包名与版本不能为空</div>"); return; }
  plgOut("plgDshOut","<div class='hint'>安装中…（registry → 下载 → 校验 → 安装）</div>");
  fetchJSON("/api/tool-pkgs/install-dsh",{method:"POST",body:JSON.stringify({name:n,version:v})})
    .then(function(d){
      plgOut("plgDshOut","<div class='hint'>安装成功："+esc(n)+"@"+esc(v)+"（registry: "+esc(d.registry||"?")+"）</div>");
      tabPlugins();
    }).catch(function(e){
      plgOut("plgDshOut","<div class='errbox'>"+esc("install-dsh："+((e&&e.message)||e))+"</div>");
    });
}
function installLocalPkg(){
  var raw=(document.getElementById("plgManifest").value||"").trim();
  if(!raw){ plgOut("plgLocalOut","<div class='errbox'>manifest JSON 不能为空</div>"); return; }
  var m;
  try{ m=JSON.parse(raw); }catch(err){ plgOut("plgLocalOut","<div class='errbox'>manifest JSON 解析失败："+esc(err)+"</div>"); return; }
  plgOut("plgLocalOut","<div class='hint'>安装中…</div>");
  fetchJSON("/api/tool-pkgs/install",{method:"POST",body:JSON.stringify({manifest:m})})
    .then(function(d){
      plgOut("plgLocalOut","<div class='hint'>安装成功："+esc((d&&d.name)||"")+"</div>");
      tabPlugins();
    }).catch(function(e){
      plgOut("plgLocalOut","<div class='errbox'>"+esc("install："+((e&&e.message)||e))+"</div>");
    });
}
function uninstallPlugin(enc){
  var name=decodeURIComponent(enc);
  if(!confirm("卸载插件「"+name+"」？")) return;
  fetchJSON("/api/tool-pkgs/"+enc,{method:"DELETE"})
    .then(function(d){ setStatus("已卸载："+name,"good"); tabPlugins(); })
    .catch(function(e){ settingsErr("DELETE /api/tool-pkgs/"+enc, e); });
}
/* P2-12：插件 view JSON 渲染（GET /api/plugins/<name>/views）。
   固定组件目录的简化 HTML 呈现；绑定 {"$":"data.path"} 以路径文本如实
   展示（WebUI 侧不求值——插件数据面在客户端，服务端无绑定上下文）。 */
function showPluginViews(enc){
  var name=decodeURIComponent(enc);
  fetchJSON("/api/plugins/"+enc+"/views")
    .then(function(d){
      var views=(d&&d.views)||{};
      var ks=Object.keys(views);
      var html="";
      for(var i=0;i<ks.length;i++){
        html+="<h3 class='mtab-h'>面板 "+esc(ks[i])+"</h3>"+renderViewNode(views[ks[i]],0);
      }
      setBody("<div class='btns'><button onclick='tabPlugins()'>返回插件管理</button></div>"
        +"<div class='hint'>插件「"+esc(name)+"」view JSON（GET /api/plugins/"+enc+"/views；"
        +"绑定路径原样展示，WebUI 端不求值）</div>"
        +(html||"<div class='hint'>（该插件无 view JSON）</div>"));
    }).catch(function(e){ settingsErr("GET /api/plugins/"+enc+"/views", e); });
}
function renderViewNode(node, depth){
  if(!node||typeof node!=="object") return "";
  var t=String(node.type||"node");
  var label=node.label||node.title||"";
  var text=node.text||node.value||"";
  var bind=null;
  if(text&&typeof text==="object"&&text.$){ bind=String(text.$); text=""; }
  else if(label&&typeof label==="object"&&label.$){ bind=String(label.$); label=""; }
  var inner="<div class='tool'><b>"+esc(t)+"</b>"
    +(label?" <span class='hint'>"+esc(label)+"</span>":"")
    +(text?" "+esc(text):"")
    +(bind?" <span class='hint'>@{"+esc(bind)+"}</span>":"")
    +"</div>";
  var kids=node.children||node.items||node.rows||node.columns||[];
  if(Array.isArray(kids)){
    for(var i=0;i<kids.length;i++){
      inner+=renderViewNode(kids[i],depth+1);
    }
  }
  return inner;
}
''';