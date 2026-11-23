/// AGN WebUI v2 —— 组装层（H1 模块化拆分，第五十三批）。
/// 原 1,013 行单常量拆为 head/style/body/js 四模块 + 本组装层，
/// 对外导出 miniWebUiV2 与 __AGN_VERSION__ 占位符替换契约完全不变
/// （bootstrap.dart 消费点零改动）。
library;

import 'web_ui_head.dart';
import 'web_ui_style.dart';
import 'web_ui_body.dart';
import 'web_ui_js.dart';

/// 完整页面（与拆分前逐字节一致）。
const String miniWebUiV2 = webUiHeadBlock
    + webUiStyleBlock
    + '\n</head>\n'
    + webUiBodyBlock
    + '<script>'
    + webUiJsBlock
    + '</script>\n</body></html>\n';

