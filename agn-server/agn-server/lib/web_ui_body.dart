/// AGN WebUI v2 —— HTML 结构模块（H1 模块化拆分，第五十三批）。
library;

/// 完整页面片段（原样保留既有 Dart 转义）。
const String webUiBodyBlock = '''<body>
<header>
  <h1>AGN WebUI · v__AGN_VERSION__ · 简要版</h1>
  <div id="statusBar">未连接</div>
  <button onclick="manualRetry()">重试 / 重连</button>
  <button onclick="openConnSettings()">连接设置</button>
  <button onclick="openSettings()">设置面板</button>
</header>
<div id="layout">
  <aside id="sidebar">
    <div class="row">
      <button class="primary" onclick="newConversation()">新建会话</button>
      <button onclick="loadConversations()">刷新</button>
    </div>
    <input id="convSearch" placeholder="搜索会话…（Ctrl/⌘+K）" oninput="renderConvList()">
    <div class="row">
      <button onclick="exportConversation('md')">导出 MD</button>
      <button onclick="exportConversation('json')">导出 JSON</button>
    </div>
    <div class="hint">会话（点击切换 / 改名 / 置顶 / 删除）</div>
    <div id="convList"></div>
    <div class="foot">AGN WebUI v__AGN_VERSION__ · 本版能力：并行会话流式隔离 / 会话搜索与置顶 / 消息导出 / 快捷键（Ctrl⌘+K 聚焦搜索 · Esc 关闭弹窗）· 思考尾部折叠 · 断线指数退避重连</div>
  </aside>
  <main>
    <div class="bar">
      <label>模型</label>
      <select id="modelSelect" onchange="onModelChange()"></select>
      <button onclick="loadModels()">刷新模型</button>
      <label>effort</label>
      <select id="effortSelect"></select>
      <label>系统提示</label>
      <select id="sysPromptSelect"></select>
      <label>流式</label><input type="checkbox" id="streamToggle" checked>
      <label>思考尾部</label><input type="number" id="thinkTailN" min="0" max="20" value="5" style="width:56px" onchange="setThinkTailN(this.value)">
      <span id="paramNote" class="hint">参数读取中…</span>
      <label>后端</label><span id="versionTag" class="hint">—</span>
    </div>
    <div id="errorBanner"><span id="errorText"></span><button id="retryBtn" onclick="manualRetry()">重试 / 重连</button></div>
    <div id="messages"><div id="empty">加载中…</div></div>
    <div class="composer">
      <textarea id="input" placeholder="输入消息…（Enter 发送 / Shift+Enter 换行）"></textarea>
      <div class="acts">
        <input type="file" id="fileInput" multiple disabled onchange="handleFileSelect(event)">
        <button id="clearAttachBtn" onclick="clearAttachments()">清除附件</button>
        <span id="attachNote" class="warn">当前入口不支持附件：/ws 的 attachments 仅为服务端 workspace/uploads 已存在的文件名，浏览器无法上传文件。</span>
        <span style="flex:1"></span>
        <button id="stopBtn" class="danger" onclick="stopGeneration()" disabled>停止</button>
        <button id="sendBtn" class="primary" onclick="sendMessage()">发送</button>
      </div>
    </div>
  </main>
</div>
<footer id="pageFoot"><b>AGN WebUI v__AGN_VERSION__</b> · 本版新增：并行会话流式隔离 / 会话搜索·重命名·置顶 / 模型·effort·流式·系统提示 / 消息导出（Markdown·JSON）/ 快捷键（Enter 发送·Shift+Enter 换行·Ctrl⌘+K 聚焦搜索·Esc 关闭弹窗）/ 思考块尾部折叠 / 断线指数退避重连 / 附件上传如实禁用（/ws 仅支持服务端已存在文件名） / 管理四 tab：渠道/模型·Key 管理（双入口拉模型+测试连接）、人格/技能（仓库安装+GitHub/Markdown 导入）、记忆库（搜索+分页+巩固）、使用统计（按日/渠道聚合柱状图+逐次记录）</footer>

<div id="connModal" class="modal">
  <div class="card">
    <h2>连接设置</h2>
    <div class="field"><label>后端地址（默认同源 / location.origin；留空即相对路径，不硬编码外部域名）</label><input id="cfgBase" placeholder="留空 = 同源相对路径"></div>
    <div class="field"><label>访问令牌 Token（X-AGN-Token / Authorization: Bearer / ?token=，可留空）</label><input id="cfgToken" type="password" placeholder="未开启鉴权时留空"></div>
    <div class="hint">同源相对路径；WebSocket 通过 ?token= 携带令牌。保存后持久化到 localStorage。</div>
    <div class="btns">
      <button onclick="closeConnSettings()">取消</button>
      <button onclick="testConnection()">测试连接（/api/health）</button>
      <button class="primary" onclick="saveConnSettings()">保存并连接</button>
    </div>
    <pre id="connResult"></pre>
  </div>
</div>

<div id="settingsModal" class="modal">
  <div class="card">
    <h2>设置面板（只读 / 可编辑入口，直连真实端点）</h2>
    <div class="tabs" id="settingsTabs">
      <button class="active" data-tab="perm" onclick="switchTab('perm')">工具权限</button>
      <button data-tab="adv" onclick="switchTab('adv')">高级配置</button>
      <button data-tab="stats" onclick="switchTab('stats')">统计/任务板</button>
      <button data-tab="trig" onclick="switchTab('trig')">定时触发</button>
      <button data-tab="phrase" onclick="switchTab('phrase')">快捷消息</button>
      <button data-tab="inbox" onclick="switchTab('inbox')">收件箱</button>
      <button data-tab="search" onclick="switchTab('search')">消息搜索</button>
      <button data-tab="translate" onclick="switchTab('translate')">翻译</button>
      <button data-tab="prov" onclick="switchTab('prov')">渠道/模型</button>
      <button data-tab="psn" onclick="switchTab('psn')">人格/技能</button>
      <button data-tab="mem" onclick="switchTab('mem')">记忆库</button>
      <button data-tab="usage" onclick="switchTab('usage')">使用统计</button>
      <button data-tab="engine" onclick="switchTab('engine')">引擎</button>
      <button data-tab="plugins" onclick="switchTab('plugins')">插件</button>
    </div>
    <div id="settingsBody"><pre>加载中…</pre></div>
    <div class="btns"><button onclick="closeSettings()">关闭</button></div>
  </div>
</div>

''';
