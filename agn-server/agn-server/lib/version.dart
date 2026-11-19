/// AGN Server 全局版本常量——审计 2026-11 bug #8/#9 版本漂移修复。
///
/// 此前源码内 1.4.30~1.4.34 五种字面量散落：
/// - bootstrap.dart:213 启动日志写死 v1.4.31；
/// - web_ui_v2.dart title/header/footer 写 v1.4.31；
/// - /api/health、/agn.json、各 API 版本字段为 '1.4.33'。
///
/// 修复：全部收敛为本常量（单一真源，改动版本时只改这里），
/// 消除「日志/监控显示错误版本」的误导。
const String agnSoftwareVersion = '1.4.33';
