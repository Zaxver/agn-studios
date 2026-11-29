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
  // v1.4.34 审计 I6（第四十三批）：系统设置读写 / 广播。
  'system_setting_put',
  'system_setting_get',
  'send_broadcast',
  // v1.4.34 审计 M3（第四十五批）：后台 Shell 工具族。
  'shell_background',
  'shell_input',
  'shell_output',
  'shell_kill',
  // v1.4.34 审计 B12（第四十六批）：圈选识屏工具族。
  'screen_pick',
  'screen_ocr',
  // v1.4.34 审计 K3（第四十七批）：本地 OCR 引擎。
  'ocr_local',
  // v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族。
  'ble_scan',
  'ble_status',
  'ble_connect',
  'ble_disconnect',
  'ble_discover',
  'ble_read',
  'ble_write',
  'ble_subscribe',
  'ble_unsubscribe',
  'ble_notifications',
  // v3 审计报告（第六十二批）：音乐播放控制工具族（MediaSession）。
  'music_status',
  'music_play',
  'music_pause',
  'music_seek',
  'music_queue',
  'music_volume',
  // v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈。
  'a11y_keep',
  // v4 需求清单 12-A（第九十二批）：语音 ASR/TTS（系统引擎方案）。
  'speech_transcribe',
  'speech_speak',
  // v4 需求清单 12-D（第一百零七批）：通知桥接工具（Agent 可发通知）。
  'notify_send',
};

/// 浏览器 Agent 工具（需前端有活跃的 WebView 页面，否则如实不可用）。
const Set<String> kBrowserToolNames = <String>{
  'browser_navigate',
  'browser_click',
  'browser_scroll',
  'browser_extract',
  'browser_screenshot',
  // v1.4.34 审计 B10：浏览器深度工具（evaluate/type/hover/drag/
  // console/network/dialog）。
  'browser_evaluate',
  'browser_type',
  'browser_hover',
  'browser_drag',
  'browser_console',
  'browser_network',
  'browser_dialog',
  // v3 审计报告不完整#2（第六十六批）：对标 Operit WebSession 补 8 工具
  // （fill_form/select_option/file_upload/run_code/wait_for/resize/
  // network_requests/tabs）。
  'browser_fill_form',
  'browser_select_option',
  'browser_file_upload',
  'browser_run_code',
  'browser_wait_for',
  'browser_resize',
  'browser_network_requests',
  'browser_tabs',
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
          '需要 QuickJS JNI 与 libquickjs.so 已在真机加载；未加载时如实失败。'
          'sandbox=\'tools\' 时注入 fetch(url, options)（仅 http/https，超时 10s，'
          '响应文本截断 256KB，网络失败返回 {ok:false,error} 不抛异常）与 '
          'Tools.Files（read/write/list，路径限定后端工作区根目录内，防 ../ 穿越，'
          '写操作单文件 ≤1MB）；默认 \'pure\' 纯计算零注入。',
          <String, dynamic>{
            'code': <String, dynamic>{
              'type': 'string',
              'description': '要执行的 JS 源码（一次性执行，不残留 runtime）'
            },
            // v3 审计报告不完整#3（第七十批）：sandbox 参数透传。
            'sandbox': <String, dynamic>{
              'type': 'string',
              'enum': <String>['pure', 'tools'],
              'description': 'pure=纯计算（默认，零注入）；'
                  'tools=注入 fetch + Tools.Files',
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
      // ── v1.4.34 审计 I6（第四十三批）：系统设置读写 / 广播 ──
      _fn('system_setting_put',
          '修改系统设置（Android Settings.Global / Settings.System）。'
          'key 必须带 global. 或 system. 前缀（如 global.airplane_mode_on）；'
          'secure. 设置只读不支持写入。需要用户先在 设置→应用→AGN Studios→'
          '修改系统设置 授予权限。',
          <String, dynamic>{
            'key': <String, dynamic>{'type': 'string', 'description': '设置键（global./system. 前缀）'},
            'value': <String, dynamic>{'type': 'string', 'description': '新值（字符串形式，数字也转字符串）'},
          },
          req: <String>['key', 'value']),
      _fn('system_setting_get',
          '读取系统设置值（global./system./secure. 前缀；secure. 只读但可查询）。',
          <String, dynamic>{
            'key': <String, dynamic>{'type': 'string', 'description': '设置键（含前缀）'},
          },
          req: <String>['key']),
      _fn('send_broadcast',
          '发送系统广播（action 必须在白名单内：媒体扫描/电源/Wi-Fi/时间等'
          '公开系统广播；自定义 action 会被拒绝以防滥用）。',
          <String, dynamic>{
            'action': <String, dynamic>{'type': 'string', 'description': '广播 action（白名单内）'},
            'extras': <String, dynamic>{
              'type': 'object',
              'description': '附加数据（可选，键值都按字符串）',
            },
          },
          req: <String>['action']),
      // ── v1.4.34 审计 M3（第四十五批）：后台 Shell 工具族 ──
      _fn('shell_background',
          '启动后台 shell 长任务（编译/下载等），立即返回 shell_id 不阻塞。'
          '任务在独立进程执行，输出落缓冲区；用 shell_output 轮询增量输出，'
          'shell_kill 终止。最多 4 个并发。适合超过终端 60s 上限的任务。',
          <String, dynamic>{
            'command': <String, dynamic>{'type': 'string', 'description': 'shell 命令（sh -c 执行）'},
            'workdir': <String, dynamic>{'type': 'string', 'description': '工作目录（可选）'},
          },
          req: <String>['command']),
      // v1.4.34 审计 C1 部分（第五十一批）：交互式 stdin 写入。
      _fn('shell_input',
          '向后台 shell 的 stdin 写入一行文本（自动补换行符），触发命令执行。'
          '先 shell_background 启动交互式会话（如 sh/python/node repl），'
          '再逐行 shell_input 喂入命令，shell_output 轮询增量输出——'
          '由此实现「会话保持 + 交互写入 + 输出轮询」的会话式使用。',
          <String, dynamic>{
            'id': <String, dynamic>{'type': 'string', 'description': 'shell_background 返回的 shell_id'},
            'text': <String, dynamic>{'type': 'string', 'description': '要写入 stdin 的文本（自动补换行）'},
          },
          req: <String>['id', 'text']),
      _fn('shell_output',
          '读取后台 shell 的增量输出。cursor 从上次返回值取（首次传 0 或不传）。'
          '返回 running（是否还在跑）/ exit（退出码）/ cursor（下次游标）。',
          <String, dynamic>{
            'id': <String, dynamic>{'type': 'string', 'description': 'shell_background 返回的 shell_id'},
            'cursor': <String, dynamic>{'type': 'number', 'description': '上次游标（首次 0/不传）'},
          },
          req: <String>['id']),
      _fn('shell_kill',
          '终止后台 shell 任务。',
          <String, dynamic>{
            'id': <String, dynamic>{'type': 'string', 'description': 'shell_id'},
          },
          req: <String>['id']),
      // ── v1.4.34 审计 B12（第四十六批）：圈选识屏工具族 ──
      _fn('screen_pick',
          '让用户在全屏遮罩上手绘圈选一块屏幕区域，返回 {x,y,w,h}。'
          '适合在用户配合下选取「这一块屏幕」交给 screen_ocr 识别，'
          '或把坐标交给 ui_* / tap 等工具使用。'
          '需要悬浮窗权限（显示在其他应用上层）。用户取消或超时返回失败。',
          <String, dynamic>{
            'timeout_ms': <String, dynamic>{
              'type': 'integer',
              'description': '等待用户圈选的超时毫秒数，默认 60000'
            },
          }),
      _fn('screen_ocr',
          '截取屏幕指定区域（x/y/w/h）并调用视觉模型 OCR，返回识别文本。'
          '典型用法：先 screen_pick 让用户圈选，把返回的 x/y/w/h 原样传入。'
          '需要 MediaProjection 录屏授权 + 已启用视觉模型。'
          '不传坐标时默认全屏。',
          <String, dynamic>{
            'x': <String, dynamic>{'type': 'number', 'description': '区域左上角 X（默认 0）'},
            'y': <String, dynamic>{'type': 'number', 'description': '区域左上角 Y（默认 0）'},
            'w': <String, dynamic>{'type': 'number', 'description': '区域宽（默认 0=全屏）'},
            'h': <String, dynamic>{'type': 'number', 'description': '区域高（默认 0=全屏）'},
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '额外的转录要求（可留空）'
            },
          }),
      // ── v1.4.34 审计 K3（第四十七批）：本地 OCR 引擎 ──
      _fn('ocr_local',
          '用本地 MLKit 引擎识别图片中的文字（零网络零 Key，速度快）。'
          '适合扫描件/截图的快速转录；识别不出或依赖未就绪时'
          '自动回退说明会提示改用 ocr_image（视觉模型 OCR）。',
          <String, dynamic>{
            'name': <String, dynamic>{
              'type': 'string',
              'description': 'uploads 目录下的图片文件名'
            },
          },
          req: <String>['name']),
      // ── v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族 ──
      _fn('ble_scan',
          '扫描 BLE 低功耗蓝牙设备（按名称子串/地址过滤，默认 8 秒）。'
          '返回设备列表（address/name/rssi/广播服务 UUID）。'
          '需要系统蓝牙已开启且已授予附近设备权限。', <String, dynamic>{
        'name': <String, dynamic>{'type': 'string', 'description': '名称过滤（子串，不区分大小写，可选）'},
        'address': <String, dynamic>{'type': 'string', 'description': 'MAC 地址过滤（可选）'},
        'duration_ms': <String, dynamic>{'type': 'integer', 'description': '扫描时长毫秒（1000-30000，默认 8000）'},
      }),
      _fn('ble_status',
          '查询蓝牙适配器与连接状态（enabled/disabled/no_adapter、'
          '正在扫描的设备数、当前 GATT 连接列表）。', <String, dynamic>{}),
      _fn('ble_connect',
          '与 BLE 设备建立 GATT 连接（device_id = 扫描结果的 address）。'
          '连接异步建立，15 秒超时如实报错。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址（如 AA:BB:CC:DD:EE:FF）'},
      }, req: <String>['device_id']),
      _fn('ble_disconnect',
          '断开 BLE 设备的 GATT 连接（未连接时幂等成功）。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
      }, req: <String>['device_id']),
      _fn('ble_discover',
          '发现已连接 BLE 设备的 GATT 服务/特征树'
          '（服务 UUID → 特征 UUID → 属性 read/write/notify）。'
          '读/写/订阅前必须先发现。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
      }, req: <String>['device_id']),
      _fn('ble_read',
          '读取 BLE 特征值（返回 hex 与文本）。需要先 connect + discover，'
          '且特征具备 read 属性。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
        'service_uuid': <String, dynamic>{'type': 'string', 'description': '服务 UUID'},
        'characteristic_uuid': <String, dynamic>{'type': 'string', 'description': '特征 UUID'},
      }, req: <String>['device_id', 'service_uuid', 'characteristic_uuid']),
      _fn('ble_write',
          '向 BLE 特征写入 hex 值（如 "0100"）。需要先 connect + discover，'
          '且特征具备 write 属性。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
        'service_uuid': <String, dynamic>{'type': 'string', 'description': '服务 UUID'},
        'characteristic_uuid': <String, dynamic>{'type': 'string', 'description': '特征 UUID'},
        'value_hex': <String, dynamic>{'type': 'string', 'description': '要写入的 hex 值（偶数长度）'},
      }, req: <String>['device_id', 'service_uuid', 'characteristic_uuid', 'value_hex']),
      _fn('ble_subscribe',
          '订阅 BLE 特征通知（notify/indicate，自动写 CCCD 0x2902）。'
          '通知值进入缓冲（上限 100 条），用 ble_notifications 取回。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
        'service_uuid': <String, dynamic>{'type': 'string', 'description': '服务 UUID'},
        'characteristic_uuid': <String, dynamic>{'type': 'string', 'description': '特征 UUID'},
      }, req: <String>['device_id', 'service_uuid', 'characteristic_uuid']),
      _fn('ble_unsubscribe',
          '取消 BLE 特征通知订阅。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
        'service_uuid': <String, dynamic>{'type': 'string', 'description': '服务 UUID'},
        'characteristic_uuid': <String, dynamic>{'type': 'string', 'description': '特征 UUID'},
      }, req: <String>['device_id', 'service_uuid', 'characteristic_uuid']),
      _fn('ble_notifications',
          '取回 BLE 订阅特征的通知缓冲（不消费，重复读同值；'
          '断开时清空）。用 ble_subscribe 开始订阅。', <String, dynamic>{
        'device_id': <String, dynamic>{'type': 'string', 'description': '设备地址'},
      }, req: <String>['device_id']),
      // ── v3 审计报告（第六十二批）：音乐播放控制工具族（MediaSession）──
      _fn('music_status',
          '查询当前活跃的媒体会话（全部或指定 App）：播放状态/曲目/专辑/'
          '进度。不指定 package 返回全部活跃会话。', <String, dynamic>{
        'package': <String, dynamic>{'type': 'string', 'description': '目标 App 包名（可选，缺省返回全部）'},
      }),
      _fn('music_play',
          '恢复媒体播放（对目标 App 的媒体会话发送 play）。', <String, dynamic>{
        'package': <String, dynamic>{'type': 'string', 'description': '目标 App 包名（可选，缺省取正在播放/第一个会话）'},
      }),
      _fn('music_pause',
          '暂停媒体播放（对目标 App 的媒体会话发送 pause）。', <String, dynamic>{
        'package': <String, dynamic>{'type': 'string', 'description': '目标 App 包名（可选）'},
      }),
      _fn('music_seek',
          '跳转到指定播放位置（毫秒）。', <String, dynamic>{
        'package': <String, dynamic>{'type': 'string', 'description': '目标 App 包名（可选）'},
        'position_ms': <String, dynamic>{'type': 'integer', 'description': '目标位置（毫秒）'},
      }, req: <String>['position_ms']),
      _fn('music_queue',
          '读取目标会话的播放队列（曲目列表，部分 App 不暴露队列）。', <String, dynamic>{
        'package': <String, dynamic>{'type': 'string', 'description': '目标 App 包名（可选）'},
      }),
      _fn('music_volume',
          '查询或设置系统媒体音量（STREAM_MUSIC）。不传 set 查询；'
          '传 set 设置（自动夹取 0..max）。', <String, dynamic>{
        'set': <String, dynamic>{'type': 'integer', 'description': '目标音量（可选，缺省查询）'},
      }),
      // v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈——查询/
      // 恢复无障碍服务绑定。status 查连接态；heal 经 Shizuku/su 写
      // secure.enabled_accessibility_services（remove 1 秒后 add 重绑）。
      _fn('a11y_keep',
          'A11yKeeper 无障碍自愈：查询或恢复无障碍服务绑定。'
          'action=status（默认）查连接态；action=heal 在断连时经 Shizuku/su '
          '写 secure.enabled_accessibility_services 重新启用'
          '（remove 1 秒后 add 重绑语义）。无特权通道时如实报错。', <String, dynamic>{
        'action': <String, dynamic>{
          'type': 'string',
          'description': 'status（查连接态，默认）/ heal（断连自愈重绑）'
        },
      }),
      // ── v4 需求清单 12-A（第九十二批）：语音 ASR/TTS（系统引擎） ──
      _fn('speech_transcribe',
          '语音转文字（ASR）：长按说话风格的一次性识别。'
          '开始后监听麦克风并返回最终识别文本'
          '（开始后通常需要几秒钟的说话时间）。'
          '设备无识别引擎或未授予麦克风权限时如实返回失败'
          '（unavailable / needsPermission），不伪造识别结果。',
          <String, dynamic>{
            'lang': <String, dynamic>{
              'type': 'string',
              'description': '识别语言 BCP-47（默认 zh-CN）'
            },
          }),
      _fn('speech_speak',
          '文字转语音（TTS）：用系统内置引擎朗读一段文本。'
          '朗读立即开始（不阻塞会话）；朗读中可用 speech_speak(''stop'') 或'
          '用户手动停止。设备无 TTS 引擎/语言数据时如实返回失败'
          '（unavailable）。'
          '语速/音调默认 1.0。',
          <String, dynamic>{
            'text': <String, dynamic>{
              'type': 'string',
              'description': '要朗读的文本'
            },
            'lang': <String, dynamic>{
              'type': 'string',
              'description': '朗读语言 BCP-47（默认 zh-CN）'
            },
            'rate': <String, dynamic>{
              'type': 'number',
              'description': '语速 0.1-3.0（默认 1.0）'
            },
            'pitch': <String, dynamic>{
              'type': 'number',
              'description': '音调 0.1-3.0（默认 1.0）'
            },
          }, req: <String>['text']),
      // ── v4 需求清单 12-D（第一百零七批）：通知桥接工具 ──
      _fn('notify_send',
          '向用户发送一条系统通知（对齐 dsh-go 四类通知语义）。'
          'kind 取 done/error/confirm/question（完成/出错/待确认/提问），'
          '各走独立通知渠道（用户可在系统设置按类静音）。'
          'App 在前台时默认抑制（用户看得到屏幕）；'
          '通知权限未授予时如实返回失败。'
          'conv_id 提供后点击通知可跳回对应会话。',
          <String, dynamic>{
            'kind': <String, dynamic>{
              'type': 'string',
              'description': '通知类型：done/error/confirm/question（默认 done）'
            },
            'title': <String, dynamic>{'type': 'string', 'description': '通知标题'},
            'body': <String, dynamic>{'type': 'string', 'description': '通知正文'},
            'conv_id': <String, dynamic>{
              'type': 'string',
              'description': '点击通知要跳转的会话 id（可选）'
            },
          }, req: <String>['title']),
    ];

/// 12 个浏览器 Agent 工具声明。全部经 /api/browser/* 校验后由前端 WebView 执行。
/// v1.4.34 审计 B10：新增 evaluate/type/hover/drag/console/network/dialog 深度工具。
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
      _fn('browser_evaluate',
          '在浏览器 Agent 当前页面里执行任意 JavaScript 并返回结果。'
          '用于复杂页面逻辑（读取/计算/DOM 操作），结果截断 4000 字符。',
          <String, dynamic>{
            'js': <String, dynamic>{
              'type': 'string',
              'description': 'JavaScript 表达式或语句块（IIFE）'
            },
          },
          req: <String>['js']),
      _fn('browser_type',
          '在匹配 CSS 选择器的输入框里填入文本（触发 input/change 事件，'
          '兼容 React/Vue 受控组件），可先清空原值。',
          <String, dynamic>{
            'selector': <String, dynamic>{
              'type': 'string',
              'description': 'CSS 选择器（input/textarea）'
            },
            'text': <String, dynamic>{
              'type': 'string',
              'description': '要输入的文本'
            },
            'clear': <String, dynamic>{
              'type': 'boolean',
              'description': '是否先清空原值，默认 true'
            },
          },
          req: <String>['selector', 'text']),
      _fn('browser_hover',
          '把鼠标悬停效果施加到匹配 CSS 选择器的元素上（触发 '
          'mouseover/mouseenter/mousemove 事件序列）。',
          <String, dynamic>{
            'selector': <String, dynamic>{
              'type': 'string',
              'description': 'CSS 选择器'
            },
          },
          req: <String>['selector']),
      _fn('browser_drag',
          '把一个元素拖拽到另一个元素上（按中心坐标模拟完整 '
          'pointer/mouse 事件序列 down→move→up）。',
          <String, dynamic>{
            'from_selector': <String, dynamic>{
              'type': 'string',
              'description': '拖拽起点元素的 CSS 选择器'
            },
            'to_selector': <String, dynamic>{
              'type': 'string',
              'description': '拖拽终点元素的 CSS 选择器'
            },
          },
          req: <String>['from_selector', 'to_selector']),
      _fn('browser_console',
          '读取浏览器 Agent 页面捕获的 console 输出（log/warn/error）。'
          '首次调用自动注入拦截器开始捕获，clear 参数可清空缓冲。',
          <String, dynamic>{
            'clear': <String, dynamic>{
              'type': 'boolean',
              'description': '读取后清空缓冲，默认 true'
            },
          }),
      _fn('browser_network',
          '读取浏览器 Agent 页面捕获的网络请求（fetch/XHR 拦截）。'
          '首次调用自动注入拦截器开始捕获，clear 参数可清空缓冲。',
          <String, dynamic>{
            'clear': <String, dynamic>{
              'type': 'boolean',
              'description': '读取后清空缓冲，默认 true'
            },
          }),
      _fn('browser_dialog',
          '设置浏览器 Agent 页面对 JS 对话框（alert/confirm/prompt）的自动'
          '处理策略：none（不处理，默认）/ accept（自动确认）/ dismiss'
          '（自动取消），prompt_text 为 accept 策略下 prompt 的回填文本。',
          <String, dynamic>{
            'strategy': <String, dynamic>{
              'type': 'string',
              'description': 'none / accept / dismiss，默认 accept'
            },
            'prompt_text': <String, dynamic>{
              'type': 'string',
              'description': 'accept 策略下 prompt 的回填文本，默认空串'
            },
          }),
      // v3 审计报告不完整#2（第六十六批）：对标 Operit WebSession 补 8 工具。
      _fn('browser_fill_form',
          '一次性向多个输入框填值（每项 = setValue + input/change 事件，'
          '兼容 React/Vue 受控组件）。fields 为 JSON 数组字符串，'
          '形如 [{"selector":"#user","value":"alice"},...]，'
          'value 省略时仅选择器命中即清空。', <String, dynamic>{
        'fields': <String, dynamic>{
          'type': 'string',
          'description': r'JSON 数组：[{"selector":"...","value":"..."}]'
        },
      }, req: <String>['fields']),
      _fn('browser_select_option',
          '选中下拉框选项（设 value 后派发 change 事件）。'
          'label=true 时按可见文本匹配 option，值匹配优先。',
          <String, dynamic>{
            'selector': <String, dynamic>{
              'type': 'string',
              'description': 'CSS 选择器（select）'
            },
            'value': <String, dynamic>{
              'type': 'string',
              'description': '目标选项的 value（或文本，见 label）'
            },
            'label': <String, dynamic>{
              'type': 'boolean',
              'description': '按 option 可见文本匹配，默认 false'
            },
          }, req: <String>['selector', 'value']),
      _fn('browser_file_upload',
          '向文件选择控件上传本地文件。WebView 无法程序化触发系统文件'
          '选择器（安全限制，不可绕过），本工具如实返回 needs_manual：'
          '提示用户手动点击 input[type=file]，不伪造上传成功。',
          <String, dynamic>{
            'selector': <String, dynamic>{
              'type': 'string',
              'description': 'CSS 选择器（input[type=file]）'
            },
            'file_path': <String, dynamic>{
              'type': 'string',
              'description': '本地文件路径（Android 路径）'
            },
          }, req: <String>['selector']),
      _fn('browser_run_code',
          '在当前页面上下文执行一段用户 JavaScript（语句块）并返回末值。'
          '与 evaluate 等价的自由代码入口，结果截断 4000 字符。',
          <String, dynamic>{
            'code': <String, dynamic>{
              'type': 'string',
              'description': 'JavaScript 语句块（最后一个表达式的值为返回值）'
            },
          }, req: <String>['code']),
      _fn('browser_wait_for',
          '轮询等待页面条件满足：condition 为 JS 表达式（真值即满足）。'
          'timeout 秒后仍未满足则如实超时失败（默认 10s，上限 60s）。',
          <String, dynamic>{
            'condition': <String, dynamic>{
              'type': 'string',
              'description': '返回真值的 JS 表达式'
            },
            'timeout': <String, dynamic>{
              'type': 'integer',
              'description': '超时秒数，默认 10，上限 60'
            },
          }, req: <String>['condition']),
      _fn('browser_resize',
          '读取或调整浏览器 Agent 页面 WebView 的视口尺寸（逻辑像素）。'
          '不传 width/height 时仅读取当前值。', <String, dynamic>{
        'width': <String, dynamic>{
          'type': 'integer',
          'description': '目标宽度（逻辑像素，可选）'
        },
        'height': <String, dynamic>{
          'type': 'integer',
          'description': '目标高度（逻辑像素，可选）'
        },
      }),
      _fn('browser_network_requests',
          '读取当前页面的 Performance API resource 条目'
          '（URL / 类型 / 传输大小 / 耗时），不注入拦截器，'
          '最多返回 50 条。', <String, dynamic>{}),
      _fn('browser_tabs',
          '浏览器 Agent 标签列表管理（页面栈）。action=list 查看全部，'
          'switch 切换到 tab_index，new 打开 URL，close 关闭 tab_index。'
          '单 WebView 顺序导航自动入栈。', <String, dynamic>{
        'action': <String, dynamic>{
          'type': 'string',
          'description': 'list / switch / new / close，默认 list'
        },
        'tab_index': <String, dynamic>{
          'type': 'integer',
          'description': '目标标签下标（switch/close 需要，new 可选为插入位置）'
        },
        'url': <String, dynamic>{
          'type': 'string',
          'description': 'action=new 时要打开的 URL'
        },
      }),
    ];

/// P0-2/3/5 新增工具全集（供接线回归测试断言，不含既有 tap/swipe/press_key）。
Set<String> allDeviceToolNames() =>
    <String>{...kDeviceToolNames, ...kBrowserToolNames};
