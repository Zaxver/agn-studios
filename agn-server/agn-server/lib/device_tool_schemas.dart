// v1.4.33 · P0-2 / P0-3 / P0-5：原生通道 + 浏览器 Agent 工具声明。
//
// 背景（Function-Phase-Task-Analysis.md P0-2/3/5）：Kotlin 侧 5 个
// MethodChannel 与 WebView 浏览器页均已是真实现，但 _toolSchemas() 里
// 一个都没注册 → Agent 工具链完全够不到。本文件只补「声明」，真执行由
// _runTool() 经 WS bridge 下发到前端 DeviceToolExecutor / BrowserBridge。
//
// 如实边界：这些工具在无障碍服务未开启 / MediaProjection 未授权 /
// 悬浮窗未授权 / QuickJS .so 未加载 / 没有活跃 WebView 页面时，一律由
// 前端如实返回 success:false，绝不伪造「已点击 / 已截屏 / 已渲染」。
library;

/// 新增的原生设备工具（tap / swipe / press_key 已在 llm.dart 里注册，不重复）。
const Set<String> kDeviceToolNames = <String>{
  'ui_tree_dump',
  'ui_click_text',
  'ui_scroll',
  'screenshot',
  'overlay_show',
  'overlay_hide',
  'overlay_update',
  'js_eval',
  // v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息工具族。
  'read_notifications',
  'app_usage',
  'calendar_query',
  'calendar_create',
  'exact_alarm',
  'secure_put',
  'secure_get',
};

/// 浏览器 Agent 工具（需前端有活跃的 WebView 页面，否则如实不可用）。
const Set<String> kBrowserToolNames = <String>{
  'browser_navigate',
  'browser_click',
  'browser_scroll',
  'browser_extract',
  'browser_screenshot',
};

Map<String, dynamic> _fn(String name, String desc, Map<String, dynamic> props,
        {List<String>? req}) =>
    <String, dynamic>{
      'type': 'function',
      'function': <String, dynamic>{
        'name': name,
        'description': desc,
        'parameters': <String, dynamic>{
          'type': 'object',
          'properties': props,
          if (req != null) 'required': req,
        },
      },
    };

/// 8 个原生设备工具声明。描述里明确「需要无障碍/授权」，不冒充默认可用。
List<Map<String, dynamic>> deviceToolSchemas() => <Map<String, dynamic>>[
      _fn('ui_tree_dump',
          '通过无障碍服务导出当前屏幕的扁平控件树（文字/资源ID/可点击/边界）。'
          '需要已在系统设置里开启 AGN 无障碍服务；未开启时如实失败。',
          <String, dynamic>{}),
      _fn('ui_click_text',
          '通过无障碍服务按控件文字点击（比坐标点击更稳）。'
          '需要已开启无障碍服务。',
          <String, dynamic>{
            'text': <String, dynamic>{
              'type': 'string',
              'description': '要点击的控件文字'
            },
            'partial': <String, dynamic>{
              'type': 'boolean',
              'description': '是否允许部分匹配，默认 false'
            },
          },
          req: <String>['text']),
      _fn('ui_scroll',
          '通过无障碍服务滚动当前可滚动容器。需要已开启无障碍服务。',
          <String, dynamic>{
            'direction': <String, dynamic>{
              'type': 'string',
              'description': 'up / down / left / right，默认 down'
            },
          }),
      _fn('screenshot',
          '通过 MediaProjection 截取当前屏幕并返回图像结果。'
          '首次调用会请求录屏授权；未授权或未开启时如实失败。',
          <String, dynamic>{}),
      _fn('overlay_show',
          '在其它应用之上显示一个悬浮文本窗（AI 状态/提示）。'
          '需要已授予「显示在其他应用上层」权限。',
          <String, dynamic>{
            'text': <String, dynamic>{'type': 'string', 'description': '显示文本'},
            'x': <String, dynamic>{'type': 'number', 'description': 'X 坐标，默认 0'},
            'y': <String, dynamic>{'type': 'number', 'description': 'Y 坐标，默认 0'},
            'w': <String, dynamic>{'type': 'number', 'description': '宽度，默认 400'},
            'h': <String, dynamic>{'type': 'number', 'description': '高度，默认 120'},
          },
          req: <String>['text']),
      _fn('overlay_hide', '隐藏/关闭当前悬浮文本窗。', <String, dynamic>{}),
      _fn('overlay_update',
          '更新当前悬浮文本窗内容（不重新创建窗口）。',
          <String, dynamic>{
            'text': <String, dynamic>{'type': 'string', 'description': '新文本'},
          },
          req: <String>['text']),
      _fn('js_eval',
          '在设备端 QuickJS 运行时里执行一段 JS 并返回结果。'
          '需要 QuickJS JNI 与 libquickjs.so 已在真机加载；未加载时如实失败。',
          <String, dynamic>{
            'code': <String, dynamic>{
              'type': 'string',
              'description': '要执行的 JS 源码（一次性执行，不残留 runtime）'
            },
          },
          req: <String>['code']),
      // ── v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息工具族 ──
      _fn('read_notifications',
          '读取设备最近的通知列表（应用/标题/内容/时间）。'
          '需要用户已在系统设置 → 通知访问 中开启 AGN；未授权时如实失败并给引导。',
          <String, dynamic>{
            'limit': <String, dynamic>{
              'type': 'number',
              'description': '最多返回条数，默认 20',
            },
          }),
      _fn('app_usage',
          '统计过去 N 小时内各应用的前台使用时长。'
          '需要系统设置 → 使用情况访问 授权；未授权时如实失败并给引导。',
          <String, dynamic>{
            'hours': <String, dynamic>{
              'type': 'number',
              'description': '统计窗口（小时），默认 24',
            },
          }),
      _fn('calendar_query',
          '查询日历中接下来 N 天的事件（标题/描述/起止时间）。'
          '需要 READ_CALENDAR 运行时权限。',
          <String, dynamic>{
            'days': <String, dynamic>{
              'type': 'number',
              'description': '查询天数，默认 7',
            },
          }),
      _fn('calendar_create',
          '在设备日历创建一个事件。需要 WRITE_CALENDAR 运行时权限。',
          <String, dynamic>{
            'title': <String, dynamic>{
              'type': 'string',
              'description': '事件标题',
            },
            'begin_ms': <String, dynamic>{
              'type': 'number',
              'description': '开始时间（Unix 毫秒）',
            },
            'end_ms': <String, dynamic>{
              'type': 'number',
              'description': '结束时间（Unix 毫秒），默认开始+1小时',
            },
            'description': <String, dynamic>{
              'type': 'string',
              'description': '事件描述',
            },
            'all_day': <String, dynamic>{
              'type': 'boolean',
              'description': '是否全天事件，默认 false',
            },
          },
          req: <String>['title', 'begin_ms']),
      _fn('exact_alarm',
          '设置一个精确闹钟（setExactAndAllowWhileIdle，Doze 下也准点）。'
          'Android 12+ 需用户在系统设置授权精确闹钟。',
          <String, dynamic>{
            'trigger_at_ms': <String, dynamic>{
              'type': 'number',
              'description': '触发时间（Unix 毫秒）',
            },
            'label': <String, dynamic>{
              'type': 'string',
              'description': '闹钟标签',
            },
          },
          req: <String>['trigger_at_ms']),
      _fn('secure_put',
          '把敏感键值对写入加密存储（AES-256-GCM，密钥常驻 AndroidKeyStore）。'
          '适合保存 API Key 等机密。',
          <String, dynamic>{
            'key': <String, dynamic>{'type': 'string', 'description': '键名'},
            'value': <String, dynamic>{'type': 'string', 'description': '机密值'},
          },
          req: <String>['key', 'value']),
      _fn('secure_get',
          '从加密存储读取机密值（不存在返回 missing）。'
          '写入用 secure_put。',
          <String, dynamic>{
            'key': <String, dynamic>{'type': 'string', 'description': '键名'},
          },
          req: <String>['key']),
    ];

/// 5 个浏览器 Agent 工具声明。全部经 /api/browser/* 校验后由前端 WebView 执行。
List<Map<String, dynamic>> browserToolSchemas() => <Map<String, dynamic>>[
      _fn('browser_navigate',
          '在当前浏览器 Agent 的 WebView 里打开 URL（先经服务端 URL 校验）。'
          '需要浏览器 Agent 页面处于活跃状态。',
          <String, dynamic>{
            'url': <String, dynamic>{'type': 'string', 'description': 'http(s) URL'},
          },
          req: <String>['url']),
      _fn('browser_click',
          '在浏览器 Agent 页面里点击匹配 CSS 选择器的元素。',
          <String, dynamic>{
            'selector': <String, dynamic>{
              'type': 'string',
              'description': 'CSS 选择器'
            },
          },
          req: <String>['selector']),
      _fn('browser_scroll',
          '在浏览器 Agent 页面里滚动。',
          <String, dynamic>{
            'direction': <String, dynamic>{
              'type': 'string',
              'description': 'up / down，默认 down'
            },
            'amount': <String, dynamic>{
              'type': 'integer',
              'description': '滚动像素，默认 600'
            },
          }),
      _fn('browser_extract',
          '抽取浏览器 Agent 当前页面的正文/标题/链接（最长 5000 字）。',
          <String, dynamic>{
            'kind': <String, dynamic>{
              'type': 'string',
              'description': 'text / title / links，默认 text'
            },
          }),
      _fn('browser_screenshot',
          '截取浏览器 Agent 当前 WebView 的画面。'
          'WebView 截图能力受平台实现约束，不可用时如实失败。',
          <String, dynamic>{}),
    ];

/// P0-2/3/5 新增工具全集（供接线回归测试断言，不含既有 tap/swipe/press_key）。
Set<String> allDeviceToolNames() =>
    <String>{...kDeviceToolNames, ...kBrowserToolNames};
