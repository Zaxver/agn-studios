// v1.4.31 · 第 3 期第 2 批「软件侧收口」统一 REST 聚合层。
//
// 本版把 v1.4.31 之后**无需真机、可离线完整验证**的剩余项收口：
//  - A-2 OAuth2 账号态（PKCE / token 生命周期 / 状态机，纯软件层）
//  - A-5 SSH/SFTP 工作区（目标解析 / 路径穿越防护 / 命令白名单 / 状态机）
//  - A-7 内置浏览器 Agent 数据层（URL 规范化 / 元数据静态抽取 / 动作校验）
//  - A-9 角色卡**真上游生成**（真的调用 LlmService，无 Key 如实失败、绝不伪造）
//  - A-15 自定义 JS 搜索（Rust agn-core 3 个 JS 子集原语，统一 C ABI）
//  - A-16 Material 3 取色（纯 Dart tonal palette / 角色组装近似算法）
//
// G7 如实边界（v1.4.32 口径修正）：WebView 真授权页、浏览器真渲染/交互、
// QuickJS-JNI 完整引擎、Android 12+ 壁纸动态取色仍需设备 / 平台通道；
// 「真实 SSH/SFTP 传输」与「token 端点真交换」经复核**不需要 Android 真机**
// （agn-server 跑在 linux-x64 AOT），已由 v1.4.32 的 ssh_transport.dart /
// oauth_exchange.dart 真跑通。本版本身仍只交付数据层 / 算法层 / 状态机。
// 精确路由注册在 bootstrap 的 `/api/` 通配 mount 之前，不改变任何旧端点。
library;

import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
// v1.4.34 审计 A1：官方账号直连（ChatGPT PKCE+loopback / Grok 设备码 /
// Vertex JWT / Claude TTL 档位）。
import 'account_auth.dart'
    show
        buildChatGptAuthRequest,
        exchangeChatGptCode,
        buildVertexServiceAccountJwt,
        GrokDeviceFlowService,
        kChatGptScopes;
// v3 报告 7.3（第七十七批）：订阅账号 usage 余额查询（对标 Operit
// CodexUsageClient，Bearer 取自 vault）。
import 'account_usage.dart' show AccountUsageService;
// v1.4.34 审计 A1：OAuthTokenExchange（ChatGPT code 换 token 真交换）。
import 'oauth_exchange.dart' show OAuthTokenExchange;
import 'oauth_token_vault.dart' show oauthTokenVault;
import 'account_workspace.dart'
    show
        OAuthAccountRegistry,
        SshWorkspaceRegistry,
        buildAuthorizationRequest,
        extractPageMetadata,
        isValidHostKeyFingerprint,
        kAllowedSshCommands,
        kBrowserActionTypes,
        makePkceVerifier,
        normalizeAgentUrl,
        normalizeRemotePath,
        parseSshTarget,
        parseTokenResponse,
        pkceS256Challenge,
        publicTokenResponse,
        validateBrowserAction,
        validateSshCommand;
import 'agn_ffi.dart' show agnNativeDispatch, agnNativeOps;
// v1.4.33 P0-1：能力矩阵 implemented_on_device 不再写死，读取真实回填计数。
import 'native_capabilities.dart' show capabilitySummary;
import 'creation_software.dart'
    show
        buildM3ColorScheme,
        buildTonalPalette,
        generateCardWithUpstream,
        hslToHex,
        kM3Tones;
import 'llm.dart' show LlmService;
import 'version.dart';

/// v1.4.31 全部新增 REST 端点的注册器（内存态，不写真实 data/）。
class ApiV1431 {
  ApiV1431({this.llm});

  final LlmService? llm;
  final OAuthAccountRegistry _oauth = OAuthAccountRegistry();
  // v1.4.34 审计 A1：token 交换（ChatGPT code 换 token）+ Grok 设备码流程。
  // v3 报告 B1 修复：v1.4.31 构造时未注入 vault（对比 api_v1432.dart:28 已注入）
  // → 换到的 token 只回 JSON 不落 oauthTokenVault，llm.dart _effectiveApiKey
  // 拿不到 token，官方账号直连整体断链。此处补注入对齐 v1432。
  final OAuthTokenExchange _tokenExchange = OAuthTokenExchange(vault: oauthTokenVault);
  final GrokDeviceFlowService _grokDevice = GrokDeviceFlowService();
  // v3 报告 7.3（第七十七批）：订阅账号 usage 余额查询（Bearer 取 vault）。
  final AccountUsageService _accountUsage = AccountUsageService();
  final SshWorkspaceRegistry _ssh = SshWorkspaceRegistry();

  /// 测试可见包装：离线单测把 usage 上游端点指向本地 mock。
  AccountUsageService get accountUsageForTest => _accountUsage;

  static const String _version = agnSoftwareVersion;

  static const Set<String> _jsOps = <String>{
    'js.expr.eval',
    'js.query.path',
    'js.search.text',
  };

  void register(Router root) {
    root.get('/api/v1431/health', _health);

    // A-2 OAuth2 账号态
    root.post('/api/oauth/pkce', _oauthPkce);
    root.post('/api/oauth/authorize', _oauthAuthorize);
    root.post('/api/oauth/token', _oauthToken);
    root.get('/api/oauth/accounts', _oauthList);
    root.get('/api/oauth/accounts/<id>', _oauthGet);
    root.post('/api/oauth/accounts/<id>/consume', _oauthConsume);
    root.post('/api/oauth/accounts/<id>/revoke', _oauthRevoke);

    // v1.4.34 审计 A1：官方账号直连（ChatGPT PKCE+loopback / Grok 设备码 /
    // Vertex JWT / Claude TTL 档位）。
    root.post('/api/account/chatgpt/auth', _chatgptAuth);
    root.post('/api/account/chatgpt/exchange', _chatgptExchange);
    root.post('/api/account/grok/device/start', _grokDeviceStart);
    root.post('/api/account/grok/device/poll', _grokDevicePoll);
    root.post('/api/account/vertex/jwt', _vertexJwt);
    // v3 报告 7.3（第七十七批）：订阅账号 usage 余额查询。
    root.get('/api/account/<id>/usage', _accountUsageGet);

    // A-5 SSH/SFTP 工作区数据层
    root.post('/api/workspace/ssh', _sshRegister);
    root.get('/api/workspace/ssh', _sshList);
    root.get('/api/workspace/ssh/<id>', _sshGet);
    root.post('/api/workspace/ssh/<id>/connect', _sshConnect);
    root.post('/api/workspace/ssh/parse', _sshParse);
    root.post('/api/workspace/ssh/path', _sshPath);
    root.post('/api/workspace/ssh/command', _sshCommand);
    root.post('/api/workspace/ssh/fingerprint', _sshFingerprint);

    // A-7 浏览器 Agent 数据层
    root.post('/api/browser/url', _browserUrl);
    root.post('/api/browser/metadata', _browserMetadata);
    root.post('/api/browser/action', _browserAction);

    // A-9 角色卡真上游生成
    root.post('/api/card/generate', _cardGenerate);

    // A-16 Material 3 取色
    root.get('/api/m3/palette', _m3Palette);
    root.get('/api/m3/scheme', _m3Scheme);

    // A-15 Rust JS 子集原语（统一 C ABI；.so 缺失如实降级）
    root.post('/api/v1431/js/eval', _jsEval);
    root.post('/api/v1431/js/query', _jsQuery);
    root.post('/api/v1431/js/search', _jsSearch);
  }

  // ---------------- helpers ----------------

  Response _json(Map<String, dynamic> body, [int status = 200]) => Response(
        status,
        body: jsonEncode(body),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8'
        },
      );

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final raw = await req.readAsString();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final v = jsonDecode(raw);
      return v is Map
          ? Map<String, dynamic>.from(v)
          : <String, dynamic>{'__invalid_body__': true};
    } catch (_) {
      return <String, dynamic>{'__invalid_body__': true};
    }
  }

  bool _bad(Map<String, dynamic> b) => b['__invalid_body__'] == true;

  Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  int _intField(Map<String, dynamic> b, String key, int fallback) {
    final v = b[key];
    return v is num ? v.toInt().clamp(0, 100000) : fallback;
  }

  // ---------------- 聚合自检 ----------------

  Response _health(Request req) {
    final ops = agnNativeOps();
    final rustOps = (ops['ops'] is List)
        ? (ops['ops'] as List).map((e) => e.toString()).toSet()
        : <String>{};
    return _json(<String, dynamic>{
      'ok': true,
      'version': _version,
      'rust_engine': ops['ok'] == true,
      'js_ops': _jsOps.toList()..sort(),
      'js_ops_in_rust': (_jsOps.where(rustOps.contains).toList())..sort(),
      'js_ops_missing_in_rust': (_jsOps.difference(rustOps).toList())..sort(),
      'oauth': _oauth.summary(),
      'ssh_workspaces': _ssh.summary(),
      'ssh_allowed_commands': kAllowedSshCommands.toList()..sort(),
      'browser_action_types': kBrowserActionTypes.toList()..sort(),
      'm3_tones': kM3Tones,
      'card_upstream_available': llm != null,
      'implemented_on_device': capabilitySummary()['implemented_on_device'],
      'disclaimer':
          '本版只交付无需真机、可离线完整验证的软件侧能力（数据层/状态机/算法层/Rust 原语）；'
              'WebView 真授权、真 SSH 传输、浏览器真渲染、QuickJS-JNI、Android 12+ 壁纸动态取色仍需设备/网络/新依赖，绝不冒充完成',
    });
  }

  // ---------------- A-2 OAuth2 账号态 ----------------

  /// 生成一组 PKCE verifier / S256 challenge（供离线验证算法正确性）。
  /// verifier 由调用方本地保存，服务端不留存、不代替客户端状态管理。
  Response _oauthPkce(Request req) {
    final verifier = makePkceVerifier();
    final challenge = pkceS256Challenge(verifier);
    return _json(<String, dynamic>{
      'ok': true,
      'version': _version,
      'verifier': verifier,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
      'verifier_length': verifier.length,
      'note': '客户端自行保存 verifier；本端点只验证 S256 计算，不联网、不回显任何 token',
    });
  }

  Future<Response> _oauthAuthorize(Request req) async {
    final b = await _body(req);
    if (_bad(b)) return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    final auth = buildAuthorizationRequest(
      endpoint: (b['endpoint'] ?? '').toString(),
      clientId: (b['client_id'] ?? '').toString(),
      redirectUri: (b['redirect_uri'] ?? '').toString(),
      scopes: (b['scopes'] is List)
          ? (b['scopes'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      useS256: b['use_s256'] != false,
      state: b['state']?.toString(),
      verifier: b['verifier']?.toString(),
    );
    if (auth['ok'] != true) {
      return _json(auth, 400);
    }
    final provider = (b['provider'] ?? 'generic').toString().trim().isEmpty
        ? 'generic'
        : b['provider'].toString().trim();
    final created = _oauth.create(provider, auth);
    // 绝不回显 verifier / state / challenge 之外的敏感原文。
    return _json(<String, dynamic>{
      'ok': true,
      'version': _version,
      'account': created['account'],
      'url': auth['url'],
      'code_challenge': auth['code_challenge'],
      'code_challenge_method': auth['code_challenge_method'],
      'verifier_returned': false,
      'transport_used': false,
      'webview_authorization_available': false,
    });
  }

  Future<Response> _oauthToken(Request req) async {
    final b = await _body(req);
    if (_bad(b)) return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    final parsed = parseTokenResponse(b);
    return _json(<String, dynamic>{
      'ok': parsed['ok'] == true,
      'version': _version,
      'result': publicTokenResponse(parsed),
      'note': '仅解析 token 响应、不联网交换；明文 token 从不回显',
    }, parsed['ok'] == true ? 200 : 422);
  }

  Response _oauthList(Request req) => _json(_oauth.list());

  Response _oauthGet(Request req, String id) {
    final a = _oauth.get(id);
    return a == null
        ? _json(<String, dynamic>{'ok': false, 'error': 'unknown account'}, 404)
        : _json(<String, dynamic>{'ok': true, 'account': a.publicJson()});
  }

  Future<Response> _oauthConsume(Request req, String id) async {
    final b = await _body(req);
    if (_bad(b)) return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    final token = _map(b['token']);
    final r = _oauth.consumeCode(id, (b['state'] ?? '').toString(), token);
    return _json(r, (r['status_code'] as int?) ?? (r['ok'] == true ? 200 : 400));
  }
  Response _oauthRevoke(Request req, String id) {
    final r = _oauth.revoke(id);
    return _json(r, r['ok'] == true ? 200 : 404);
  }

  // ---------------- v1.4.34 审计 A1：官方账号直连 ----------------

  /// POST /api/account/chatgpt/auth —— ChatGPT PKCE + loopback 授权请求构造。
  /// 返回授权 URL + verifier + state（v3 第七十七批修正：verifier 必须回到
  /// 发起授权的同一前端会话，否则前端无法调 /exchange 换 token——
  /// verifier 是本流程的 PKCE 原语而非 token，不违反 vault「token 明文
  /// 不回显」铁律；loopback 端口由前端在本机持有）。
  Response _chatgptAuth(Request req) {
    final r = buildChatGptAuthRequest();
    return _json(<String, dynamic>{
      'ok': true,
      'url': r['url'],
      'redirect_uri': r['redirect_uri'],
      'verifier': r['verifier'],
      'code_challenge': r['code_challenge'],
      'scopes': kChatGptScopes,
      'note': 'verifier 返回给发起授权的前端会话本地保存，'
          'loopback 收到 code 后随 /exchange 一起回传；'
          'token 明文不回显（vault 铁律）',
    });
  }

  /// POST /api/account/chatgpt/exchange —— loopback 收到的 code + verifier
  /// 换 token（401 自动刷新由 withChatGptAuthRetry 在调用侧实现）。
  Future<Response> _chatgptExchange(Request req) async {
    final b = await _body(req);
    if (_bad(b)) {
      return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    }
    final code = (b['code'] ?? '').toString();
    final verifier = (b['verifier'] ?? '').toString();
    if (code.isEmpty || verifier.isEmpty) {
      return _json(
          <String, dynamic>{'ok': false, 'error': 'code / verifier required'},
          400);
    }
    final r = await exchangeChatGptCode(
      code: code,
      verifier: verifier,
      exchange: ({
        required tokenEndpoint,
        required clientId,
        required code,
        required codeVerifier,
        required redirectUri,
        String? provider,
      }) =>
          _tokenExchange.exchangeAuthorizationCode(
        tokenEndpoint: tokenEndpoint,
        clientId: clientId,
        code: code,
        codeVerifier: codeVerifier,
        redirectUri: redirectUri,
        provider: provider,
      ),
    );
    return _json(r);
  }

  /// POST /api/account/grok/device/start —— Grok 设备码授权启动。
  Future<Response> _grokDeviceStart(Request req) async {
    final b = await _body(req);
    final r = await _grokDevice.startDeviceFlow(
      tokenEndpoint: b['device_endpoint']?.toString(),
      clientId: b['client_id']?.toString(),
    );
    return _json(r, r['ok'] == true ? 200 : 502);
  }

  /// POST /api/account/grok/device/poll —— 设备码 token 轮询（阻塞到完成/失败/超限）。
  Future<Response> _grokDevicePoll(Request req) async {
    final b = await _body(req);
    if (_bad(b)) {
      return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    }
    final deviceCode = (b['device_code'] ?? '').toString();
    if (deviceCode.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'device_code required'}, 400);
    }
    final r = await _grokDevice.pollForToken(
      deviceCode: deviceCode,
      intervalSeconds: b['interval'] is num ? (b['interval'] as num).toInt() : null,
      maxAttempts: b['max_attempts'] is num ? (b['max_attempts'] as num).toInt() : 120,
      tokenEndpoint: b['token_endpoint']?.toString(),
    );
    // v3 第七十七批修正：成功拿到 access_token 后经 OAuthTokenExchange 的
    // 同一解析/落库路径写入进程内存态 vault（provider: grok），供 llm.dart
    // _effectiveApiKey 取用；明文 token 从不进入 REST 返回值（vault 铁律）。
    if (r['ok'] == true) {
      final stored = oauthTokenVault.storeFromParsed(
        'grok',
        <String, dynamic>{
          'ok': true,
          '_access': r['access_token'],
          if (r['refresh_token'] is String) '_refresh': r['refresh_token'],
          'token_type': r['token_type'] ?? 'Bearer',
        },
        <String, dynamic>{
          'token_endpoint':
              b['token_endpoint']?.toString() ?? kGrokTokenEndpointUsed,
          'client_id': kGrokClientIdUsed,
        },
      );
      final out = Map<String, dynamic>.from(r)
        ..remove('access_token')
        ..remove('refresh_token');
      out['vault_bound'] = stored['stored'] == true;
      out['token_plaintext_returned'] = false;
      return _json(out, 200);
    }
    return _json(r, 422);
  }

  /// Grok 设备码流程的落库 meta（与 GrokDeviceFlowService 默认端点一致）。
  static const String kGrokTokenEndpointUsed =
      'https://accounts.x.ai/oauth/token';
  static const String kGrokClientIdUsed = 'agn-grok-device-flow';

  /// POST /api/account/vertex/jwt —— service account JWT 构造
  /// （RS256 签名边界如实标注：纯 Dart 无原生 RSA，签名需注入）。
  Future<Response> _vertexJwt(Request req) async {
    final b = await _body(req);
    if (_bad(b)) {
      return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    }
    final email = (b['client_email'] ?? '').toString();
    final keyId = (b['private_key_id'] ?? '').toString();
    final scope = (b['scope'] ?? '').toString();
    if (email.isEmpty || keyId.isEmpty || scope.isEmpty) {
      return _json(
          <String, dynamic>{
            'ok': false,
            'error': 'client_email / private_key_id / scope required',
          },
          400);
    }
    final r = buildVertexServiceAccountJwt(
      clientEmail: email,
      privateKeyId: keyId,
      scope: scope,
      tokenLifetimeSeconds:
          b['lifetime_seconds'] is num ? (b['lifetime_seconds'] as num).toInt() : 3600,
    );
    return _json(r);
  }


  /// GET /api/account/<id>/usage —— 订阅账号 usage 余额查询
  ///（v3 报告 7.3，第七十七批；对标 Operit CodexUsageClient）。
  ///
  /// <id> 为 provider 名（chatgpt / grok）或 vault 账号 id；Bearer 取自
  /// 进程内存态 vault，token 失效如实报「请重新授权」，绝不伪造余额。
  Future<Response> _accountUsageGet(Request req, String id) async {
    final provider = id.trim().toLowerCase();
    final r = await _accountUsage.fetchUsage(provider);
    return _json(r, r['ok'] == true ? 200 : (r['status_code'] as int? ?? 400));
  }

  // ---------------- A-5 SSH/SFTP 工作区 ----------------

  Future<Response> _sshRegister(Request req) async {
    final b = await _body(req);
    if (_bad(b)) return _json(<String, dynamic>{'ok': false, 'error': 'invalid json'}, 400);
    final r = _ssh.register((b['target'] ?? '').toString(),
        fingerprint: b['fingerprint']?.toString());
    return _json(r, r['ok'] == true ? 200 : 422);
  }

  Response _sshList(Request req) => _json(_ssh.list());

  Response _sshGet(Request req, String id) {
    final r = _ssh.get(id);
    return _json(r, (r['status_code'] as int?) ?? 200);
  }

  Response _sshConnect(Request req, String id) {
    final r = _ssh.connect(id);
    // 如实 503：本版没有 SSH 传输层，绝不返回「已连接」。
    return _json(r, (r['status_code'] as int?) ?? 503);
  }

  Future<Response> _sshParse(Request req) async {
    final b = await _body(req);
    return _json(parseSshTarget((b['target'] ?? '').toString()));
  }

  Future<Response> _sshPath(Request req) async {
    final b = await _body(req);
    return _json(normalizeRemotePath(
        (b['base'] ?? '/').toString(), (b['path'] ?? '').toString()));
  }

  Future<Response> _sshCommand(Request req) async {
    final b = await _body(req);
    return _json(validateSshCommand((b['command'] ?? '').toString()));
  }

  Future<Response> _sshFingerprint(Request req) async {
    final b = await _body(req);
    final fp = (b['fingerprint'] ?? '').toString();
    return _json(<String, dynamic>{
      'ok': isValidHostKeyFingerprint(fp),
      'valid': isValidHostKeyFingerprint(fp),
      'formats': const <String>['SHA256:<base64>', 'MD5:<16 hex bytes>'],
    });
  }

  // ---------------- A-7 浏览器 Agent 数据层 ----------------

  Future<Response> _browserUrl(Request req) async {
    final b = await _body(req);
    return _json(normalizeAgentUrl((b['url'] ?? '').toString()));
  }

  Future<Response> _browserMetadata(Request req) async {
    final b = await _body(req);
    return _json(extractPageMetadata((b['html'] ?? '').toString()));
  }

  Future<Response> _browserAction(Request req) async {
    final b = await _body(req);
    return _json(validateBrowserAction(b));
  }

  // ---------------- A-9 角色卡真上游生成 ----------------

  Future<Response> _cardGenerate(Request req) async {
    final b = await _body(req);
    if (_bad(b)) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'invalid json',
        'upstream_called': false
      }, 400);
    }
    final idea = (b['idea'] ?? '').toString();
    if (idea.trim().isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'idea is required',
        'upstream_called': false
      }, 400);
    }
    final upstream = llm;
    if (upstream == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'llm service unavailable',
        'upstream_called': false,
        'disclaimer': '绝不伪造卡片内容'
      }, 503);
    }
    final r = await generateCardWithUpstream(
      idea,
      lang: (b['lang'] ?? 'zh').toString(),
      maxTokens: _intField(b, 'max_tokens', 1024),
      retries: _intField(b, 'retries', 0),
      complete: (List<Map<String, dynamic>> messages, int maxTokens) =>
          upstream.completeOnce(messages, maxTokens),
    );
    return _json(<String, dynamic>{
      ...r,
      'version': _version,
      'note': r['ok'] == true
          ? '卡片内容来自真实上游输出并经结构化解析/校验'
          : '无 Key / 上游失败 / 输出不合规格一律如实失败，绝不伪造内容',
    }, r['ok'] == true ? 200 : 422);
  }

  // ---------------- A-16 Material 3 取色 ----------------

  Response _m3Palette(Request req) {
    final seed = (req.url.queryParameters['seed'] ?? '#6750A4').toString();
    return _json(buildTonalPalette(seed));
  }

  Response _m3Scheme(Request req) {
    final seed = (req.url.queryParameters['seed'] ?? '#6750A4').toString();
    final dark = req.url.queryParameters['dark'] == 'true';
    final r = buildM3ColorScheme(seed, dark: dark);
    // 附带一个确定性样例，便于前端/冒烟验证转换闭环。
    if (r['ok'] == true) {
      r['hsl_sample'] = hslToHex(260, 0.5, 0.5);
    }
    return _json(r);
  }

  // ---------------- A-15 Rust JS 子集原语 ----------------

  Future<Response> _jsRun(Request req, String op) async {
    final b = await _body(req);
    if (_bad(b)) {
      return _json(<String, dynamic>{
        'ok': false,
        'op': op,
        'error': 'invalid json',
        'engine': 'dart-fallback'
      }, 400);
    }
    final payload = Map<String, dynamic>.from(b)..remove('op');
    final r = agnNativeDispatch(op, payload);
    final ok = r['ok'] == true;
    return _json(<String, dynamic>{
      'ok': ok,
      'op': op,
      'version': _version,
      'engine': r['engine'] ?? (ok ? 'agn-core' : 'dart-fallback'),
      'result': r,
      'disclaimer':
          'Rust JS 子集原语（非完整 JS 引擎）；.so 缺失 / 原语报错一律如实降级，不伪造结果',
    }, ok ? 200 : 503);
  }

  Future<Response> _jsEval(Request req) => _jsRun(req, 'js.expr.eval');

  Future<Response> _jsQuery(Request req) => _jsRun(req, 'js.query.path');

  Future<Response> _jsSearch(Request req) => _jsRun(req, 'js.search.text');
}
