package com.zaxver.agn_app

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import java.io.File
import com.rosan.dhizuku.api.Dhizuku
import com.rosan.dhizuku.api.DhizukuRequestPermissionListener
import rikka.shizuku.Shizuku
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.zaxver.agn_app.NativeCapabilities

/// v1.3.0：调试器页面原生通道（权限 / Root / Shizuku / Dhizuku / 电池优化 /
/// 自启动厂商适配 / Termux）。所有方法幂等、不崩溃（未知设备一律回退兜底页）。
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    // v4 审计 P0（第九十批）：防起火装置——onTrimMemory 熔断时需要向
    // Flutter 发 fireguard_kill 事件，这里缓存引擎引用（configureFlutterEngine
    // 赋值；Activity 重建会重新走 configureFlutterEngine，引用随之刷新）。
    private var _flutterEngine: FlutterEngine? = null
    // v1.4.32 · DEV-05
    private var screenCaptureChannel: ScreenCaptureChannel? = null
    private var overlayChannel: OverlayChannel? = null
    // v1.4.34 审计 H3（第四十一批）：悬浮聊天通道
    private var floatingChatChannel: FloatingChatChannel? = null
    // v1.4.34 审计 I5（第四十二批）：崩溃通道（Dart 上报/查询）
    private var crashChannel: CrashChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        _flutterEngine = flutterEngine
        // v1.4.34 审计 M1：冷启动分享——configureFlutterEngine 时 intent
        // 已就绪（Flutter 引擎刚 attach，channel 尚需 setMethodCallHandler
        // 之后才通；文本先存 pendingShareText，Dart 侧启动后拉取）。
        try { handleShareIntent(intent) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 H2：冷启动深链（小组件会话）同样先存 pendingConvId。
        try { handleConversationDeepLink(intent) } catch (e: Exception) { /* no-op */ }
        try { NativeCapabilities(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* 探测通道注册失败绝不影响主流程 */ }
        // v1.4.32：Android 12+ 壁纸动态取色（只读取 seed，失败如实回落；
        // 注册失败同样不影响主流程，真机行为待用户测试）。
        try { DynamicColorChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.32：QuickJS-JNI 引擎（真机 JS 求值，后台线程执行不卡 UI）
        // v3 第七十批：tools 沙箱工作区兜底用 appCtx（后端 workspaceDir
        // 透传优先，context.filesDir/workspace 仅最后回退）。
        try {
            QuickJsRuntime.appCtx = this
            QuickJsRuntime().attach(flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Exception) { /* no-op */ }
        // v1.4.32 · DEV-05：无障碍服务通道（真实节点树/点击/手势）
        try { AgnAccessibilityService.attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.32 · DEV-05：MediaProjection 截屏通道
        screenCaptureChannel = ScreenCaptureChannel(this)
        try { screenCaptureChannel?.attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.32 · DEV-05：悬浮窗通道
        overlayChannel = OverlayChannel(this)
        try { overlayChannel?.attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 H3（第四十一批）：悬浮聊天通道（拖动+输入+会话切换）
        floatingChatChannel = FloatingChatChannel(this)
        try { floatingChatChannel?.attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 I5（第四十二批）：崩溃通道（Dart 上报/查询/清空）
        crashChannel = CrashChannel(this)
        try { crashChannel?.attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 M2（第四十四批）：生成中前台服务通道
        try { AgnForegroundService.attachChannel(this, flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息通道
        try { AndroidInfoChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 I1：外部触发通道（Tasker/Intent/开机广播 → Dart 补交）
        try { ExternalTriggerChannel.attach(flutterEngine) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族通道
        try { BleChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 H2（第三十六批）：桌面小组件通道（最近会话 push + 刷新）
        try { WidgetChannel.attach(this, flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v1.4.34 审计 B12（第四十六批）：圈选识屏通道（全屏遮罩手绘选区）
        try { ScreenPickChannel(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v4 需求清单 12-A（第九十二批）：语音 ASR/TTS 通道（系统引擎方案）
        try { VoiceBridge(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v5 审计 P0-4：云语音 Provider 通道（HTTP TTS 下载+播放执行层）
        try { CloudVoiceBridge(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        // v4 需求清单 12-D（第一百零七批）：通知 / 提醒通道（四类通知 + 本地提醒）
        try { NotifyBridge(this).attach(flutterEngine.dartExecutor.binaryMessenger) } catch (e: Exception) { /* no-op */ }
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "agn/system")
        channel?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "isAppInstalled" -> result.success(
                        isAppInstalled(call.arguments<String>() ?: ""))
                    "openApp" -> result.success(openApp(call.arguments<String>() ?: ""))
                    "hasRoot" -> result.success(hasRoot())
                    "rootManagerType" -> result.success(rootManagerType())
                    "isDeviceOwner" -> result.success(isDeviceOwner())
                    "shizukuServerRunning" -> result.success(shizukuServerRunning())
                    // v1.4.6：授权状态检测（修复授权成功后仍显示"未授权"）
                    "shizukuPermissionGranted" ->
                        result.success(shizukuPermissionGranted())
                    "dhizukuServerRunning" -> result.success(dhizukuServerRunning())
                    "dhizukuPermissionGranted" ->
                        result.success(dhizukuPermissionGranted())
                    // v1.4.4：真正调起 Shizuku/Dhizuku 授权弹窗（异步等用户选择）
                    "requestShizukuPermission" ->
                        requestShizukuPermission(result)
                    "requestDhizukuPermission" ->
                        requestDhizukuPermission(result)
                    "canDrawOverlays" -> result.success(Settings.canDrawOverlays(this))
                    "requestOverlayPermission" -> {
                        requestOverlayPermission()
                        result.success(true)
                    }
                    "isIgnoringBatteryOptimizations" ->
                        result.success(isIgnoringBatteryOptimizations())
                    "requestIgnoreBatteryOptimizations" -> {
                        requestIgnoreBatteryOptimizations()
                        result.success(true)
                    }
                    "openAutostartSettings" -> result.success(openAutostartSettings())
                    "openAppDetailsSettings" -> {
                        openAppDetails()
                        result.success(true)
                    }
                    "sendTermuxCommand" -> {
                        result.success(sendTermuxCommand(call.arguments<String>() ?: ""))
                    }
                    "runSuCommand" -> result.success(
                        runSuCommand(call.arguments<String>() ?: ""))
                    // v3 审计报告 7.8（第七十五批）：特权通道四态检测——
                    // Shizuku / Sui / Root / 自连 ADB（页面标出建议通道，
                    // 不替用户选；Android 14+ 才展示，低版本如实隐藏）。
                    "channel_status" -> result.success(privilegeChannels())
                    // v1.4.0：AI 工具调用桥接（后端 → 前端原生执行 → 回传）
                    "bridgeTool" -> {
                        val m = call.arguments as? Map<*, *>
                        val tool = m?.get("tool") as? String ?: ""
                        val args = m?.get("args") as? Map<*, *> ?: emptyMap<Any, Any>()
                        runBridgeTool(tool, args, result)
                    }
                    // v1.4.0：Dhizuku 式 Device Owner 激活（root 执行 dpm）
                    "activateDeviceOwner" -> result.success(activateDeviceOwner())
                    // v1.4.0：运行时权限申请（后台线程等待用户选择，避免 ANR）
                    "requestPermission" -> {
                        val name = call.arguments<String>() ?: ""
                        Thread {
                            val granted = requestPermission(name)
                            runOnUiThread { result.success(granted) }
                        }.start()
                    }
                    // v1.4.34 审计 M1：Dart 侧拉取冷启动分享文本（一次性）
                    "getPendingShareText" -> result.success(consumePendingShareText())
                    // v1.4.34 审计 H2：小组件深链会话拉取（一次性消费）
                    "getPendingConversation" -> result.success(consumePendingConversation())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(false) // 检测类调用一律不崩
            }
        }
    }

    // ---------- v1.4.32 · DEV-05：MediaProjection onActivityResult ----------
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        screenCaptureChannel?.onActivityResult(requestCode, resultCode, data)
    }
    // ---------- v1.4.34 审计 M1：系统分享接入（ACTION_SEND / PROCESS_TEXT） ----------
    // 冷启动（onCreate 路径）与热启动（onNewIntent）统一：提取分享文本 →
    // 事件经 "agn/system" 通道发给 Dart（Dart 侧订阅后预填输入框）。
    private var pendingShareText: String? = null
    // ---------- v4 需求清单 12-D（第一百零七批）：前台状态维护 ----------
    // 通知抑制判定用：App 在前台时不弹系统通知（用户就在看屏幕），
    // 由 NotifyBridge.send 内 isAppForeground 读取。onResume/onPause 是
    // FlutterActivity 既有生命周期，此处只做一行状态同步，不干预主流程。
    override fun onResume() {
        super.onResume()
        try { NotifyBridge.setAppForeground(true) } catch (e: Exception) { /* no-op */ }
    }
    override fun onPause() {
        try {
            NotifyBridge.setAppForeground(false)
        } catch (e: Exception) {
            /* no-op */
        }
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // FlutterActivity 默认不转发 onNewIntent，这里手动处理（热启动分享）
        handleShareIntent(intent)
        // v1.4.34 审计 H2：小组件会话深链（agn.action.OPEN_CONVERSATION
        // + agn://conversation/<id>）→ 经 "agn/system" 推给 Dart 切会话。
        handleConversationDeepLink(intent)
    }

    private var pendingConvId: String? = null

    private fun handleConversationDeepLink(intent: Intent?): String? {
        if (intent == null) return null
        if (intent.action != "agn.action.OPEN_CONVERSATION") return null
        val uri = intent.data ?: return null
        if (uri.scheme != "agn" || uri.host != "conversation") return null
        val convId = uri.lastPathSegment ?: return null
        if (convId.isBlank()) return null
        pendingConvId = convId
        // 引擎 ready 时即时推送；未 ready 由 Dart 侧 getPendingConversation 拉取
        try {
            channel?.invokeMethod("openConversation", mapOf("conversation_id" to convId))
        } catch (e: Exception) { /* 引擎未就绪：Dart 稍后拉取 */ }
        return convId
    }

    /** Dart 侧主动拉取冷启动时的深链会话（一次性消费）。 */
    private fun consumePendingConversation(): String? {
        val id = pendingConvId
        pendingConvId = null
        return id
    }
    private fun handleShareIntent(intent: Intent?): String? {
        if (intent == null) return null
        val action = intent.action ?: return null
        val text: String? = when (action) {
            Intent.ACTION_SEND, Intent.ACTION_PROCESS_TEXT -> {
                if (intent.type == "text/plain" || intent.type == null) {
                    @Suppress("DEPRECATION")
                    intent.getStringExtra(Intent.EXTRA_TEXT)
                        ?: intent.getStringExtra(Intent.EXTRA_PROCESS_TEXT)
                } else null
            }
            else -> null
        }
        if (text.isNullOrBlank()) return null
        pendingShareText = text
        // Flutter 引擎可能尚未 ready（冷启动）——Dart 侧通过
        // getPendingShareText 拉取；引擎 ready 时即时推送。
        try {
            channel?.invokeMethod("sharedText", mapOf("text" to text))
        } catch (e: Exception) { /* 引擎未就绪：Dart 稍后拉取 */ }
        return text
    }
    /** Dart 侧主动拉取冷启动时的分享文本（一次性消费）。 */
    private fun consumePendingShareText(): String? {
        val t = pendingShareText
        pendingShareText = null
        return t
    }
    // ---------- 包检测 ----------
    private fun isAppInstalled(pkg: String): Boolean = try {
        packageManager.getPackageInfo(pkg, 0) != null
    } catch (e: Exception) {
        false
    }

    private fun openApp(pkg: String): Boolean = try {
        val i = packageManager.getLaunchIntentForPackage(pkg)
        if (i != null) {
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } else false
    } catch (e: Exception) {
        false
    }

    // ---------- Root ----------
    private fun hasRoot(): Boolean =
        rootManagerType() != null || runSuCommand("id")?.contains("uid=0") == true

    private fun rootManagerType(): String? {
        // Magisk / KernelSU / APatch 包名探测（对应「✓ Magisk类/KernelSU类 已授权」）
        val managers = mapOf(
            "com.topjohnwu.magisk" to "magisk",
            "me.weishu.kernelsu" to "kernelsu",
            "me.bmax.apatch" to "apatch",
        )
        for ((pkg, type) in managers) if (isAppInstalled(pkg)) return type
        return null
    }

    private fun runSuCommand(cmd: String): String? = try {
        // v1.4.34 审计 B7（第四十九批）：三级执行链——Shizuku binder 优先
        // （已授权时设备工具无需 root），su 次之，全失败返回 null。
        runViaShizuku(cmd) ?: runViaSu(cmd)
    } catch (e: Exception) {
        null
    }
    /// v1.4.34 审计 B7：Shizuku binder 通道执行（adb shell 级别，无需 root）。
    /// 未授权/未运行时返回 null（回退 su）。
    private fun runViaShizuku(cmd: String): String? = try {
        if (!Shizuku.pingBinder() ||
            Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED
        ) null
        else {
            // Shizuku.newProcess 在 shizuku-api 13.x 中为 private（公开 SDK 视角
            // 不可直调）→ 反射调用（运行时存在，ShizukuRemoteProcess 继承 Process）
            val m = Shizuku::class.java.getDeclaredMethod(
                "newProcess",
                Array<String>::class.java,
                Array<String>::class.java,
                String::class.java,
            )
            m.isAccessible = true
            val process = m.invoke(null, arrayOf("sh", "-c", cmd), null, null) as Process
            val out = process.inputStream.bufferedReader().readText()
            process.waitFor()
            out.ifBlank { null }
        }
    } catch (e: Exception) {
        null
    }
    /// v1.4.34 审计 B7：传统 su 路径（root 设备）。
    private fun runViaSu(cmd: String): String? = try {
        val process = ProcessBuilder("su", "-c", cmd)
            .redirectErrorStream(true)
            .start()
        val out = process.inputStream.bufferedReader().readText()
        process.waitFor()
        out.ifBlank { null }
    } catch (e: Exception) {
        null
    }

    // ---------- Device Owner / Dhizuku ----------
    private fun isDeviceOwner(): Boolean = try {
        val dpm = getSystemService(Context.DEVICE_POLICY_SERVICE) as android.app.admin.DevicePolicyManager
        dpm.isDeviceOwnerApp(packageName)
    } catch (e: Exception) {
        false
    }

    // ---------- Shizuku / Dhizuku server ----------
    // v1.4.6 修复：旧实现用反射调 ServiceManager.getService（hidden API，
    // targetSdk 33+ 被系统拦截 → 永远 false → 授权成功也永远显示"未授权"）。
    // 现改用官方 SDK：binder 由 ShizukuProvider/DhizukuProvider 在进程启动时
    // 自动绑定，pingBinder/isPermissionGranted 反映真实状态。
    private fun shizukuServerRunning(): Boolean = try {
        Shizuku.pingBinder()
    } catch (e: Exception) {
        false
    }

    /// binder 存活且本应用已被授予 Shizuku 权限
    private fun shizukuPermissionGranted(): Boolean = try {
        Shizuku.pingBinder() &&
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
    } catch (e: Exception) {
        false
    }

    /// Dhizuku provider 是否可用（init 成功 = 与 Dhizuku 服务的 binder 通道就绪）
    private fun dhizukuServerRunning(): Boolean = try {
        Dhizuku.init(this)
    } catch (e: Exception) {
        false
    }

    /// Dhizuku 是否已授权
    private fun dhizukuPermissionGranted(): Boolean = try {
        Dhizuku.init(this) && Dhizuku.isPermissionGranted()
    } catch (e: Exception) {
        false
    }
    // ---------- v3 审计报告 7.8（第七十五批）：特权通道四态检测 ----------
    // 四通道：Shizuku / Sui / Root / 自连 ADB。返回 Map（键小写）：
    //   shizuku: Shizuku binder 存活且本应用已授权（免 root 提权）。
    //   sui: Sui 是 KernelSU/APatch 的附加模块（uid 2000 壳进程）。检测 =
    //     提权通道执行 ls /data/adb/sui 非空（Sui 安装目录特征）。
    //   root: rootManagerType() 非 null（Magisk/KernelSU/APatch 已安装）
    //     且 runSuCommand("id") 含 uid=0。
    //   adb: 本机 5555 端口可连（无线调试自连 adb —— adb shell 级别）。
    // 页面据此标出建议通道（标出但不替用户选）。
    private fun privilegeChannels(): Map<String, Any> {
        val rootMgr = rootManagerType()
        val shizuku = shizukuPermissionGranted()
        val root = hasRoot()
        // Sui：经任一提权通道探测安装目录（无通道时如实 false——
        // Sui 本身需要 KernelSU/APatch 环境，检测不到即不可用）。
        val sui = try {
            val out = runSuCommand("ls /data/adb/sui 2>/dev/null")
            out != null && out.isNotBlank() &&
                rootMgr != null // Sui 依赖 KernelSU/APatch 宿主
        } catch (e: Exception) {
            false
        }
        // 自连 ADB：127.0.0.1:5555 可达（无线调试配对后 adb connect
        // 的典型端口）。200ms 短超时探测，不可达如实 false。
        val adb = try {
            java.net.Socket().use { s ->
                s.connect(java.net.InetSocketAddress("127.0.0.1", 5555), 200)
                true
            }
        } catch (e: Exception) {
            false
        }
        return mapOf(
            "shizuku" to shizuku,
            "sui" to sui,
            "root" to root,
            "adb" to adb,
            "root_manager" to (rootMgr != null),
            // v3 7.8：Android 14+ 门槛（SDK 34）。低版本如实告知不可用，
            // 前端据此隐藏「不打扰模式」区（不冒充支持）。
            "sdk_int" to android.os.Build.VERSION.SDK_INT,
            "android_14_plus" to (android.os.Build.VERSION.SDK_INT >= 34),
        )
    }
    // ---------- v1.4.4：Shizuku / Dhizuku 授权弹窗 ----------
    // 调 Shizuku.requestPermission → Shizuku 弹"是否允许 xxx 使用 Shizuku"
    // 系统对话框 → 监听用户选择回传 Dart。回调只投递一次，防止重复 reply。

    private var shizukuListener: Shizuku.OnRequestPermissionResultListener? = null
    private var dhizukuListener: DhizukuRequestPermissionListener? = null

    private fun requestShizukuPermission(result: MethodChannel.Result) {
        try {
            if (!Shizuku.pingBinder()) {
                result.success("server_not_running")
                return
            }
            if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                result.success("granted")
                return
            }
            val code = 9753
            var replied = false
            val listener = Shizuku.OnRequestPermissionResultListener { rc, grantResult ->
                if (rc == code && !replied) {
                    replied = true
                    shizukuListener?.let { Shizuku.removeRequestPermissionResultListener(it) }
                    shizukuListener = null
                    runOnUiThread {
                        result.success(
                            if (grantResult == PackageManager.PERMISSION_GRANTED) "granted"
                            else "denied")
                    }
                }
            }
            shizukuListener = listener
            Shizuku.addRequestPermissionResultListener(listener)
            Shizuku.requestPermission(code)
        } catch (e: Exception) {
            // server 未运行/旧版 API/binder 异常——交给 Dart 端提示引导
            result.success("unavailable")
        }
    }

    private fun requestDhizukuPermission(result: MethodChannel.Result) {
        try {
            if (!Dhizuku.init(this)) {
                result.success("unavailable")
                return
            }
            if (Dhizuku.isPermissionGranted()) {
                result.success("granted")
                return
            }
            var replied = false
            val listener = object : DhizukuRequestPermissionListener() {
                override fun onRequestPermission(grantResult: Int) {
                    if (!replied) {
                        replied = true
                        dhizukuListener = null
                        runOnUiThread {
                            result.success(
                                if (grantResult == PackageManager.PERMISSION_GRANTED) "granted"
                                else "denied")
                        }
                    }
                }
            }
            dhizukuListener = listener
            Dhizuku.requestPermission(listener)
        } catch (e: Exception) {
            result.success("unavailable")
        }
    }

    // ---------- 悬浮窗 ----------
    private fun requestOverlayPermission() {
        val i = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
            Uri.parse("package:$packageName"))
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(i)
    }

    // ---------- 电池优化 ----------
    private fun isIgnoringBatteryOptimizations(): Boolean = try {
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        pm.isIgnoringBatteryOptimizations(packageName)
    } catch (e: Exception) {
        false
    }

    private fun requestIgnoreBatteryOptimizations() {
        try {
            val i = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName"))
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
        } catch (e: Exception) {
            openAppDetails()
        }
    }

    // ---------- 自启动（厂商适配：逐个 component 尝试，失败回退应用详情） ----------
    private fun openAutostartSettings(): Boolean {
        val candidates = listOf(
            // 小米 MIUI
            ComponentName("com.miui.securitycenter",
                "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            // 华为 EMUI
            ComponentName("com.huawei.systemmanager",
                "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            ComponentName("com.huawei.systemmanager",
                "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"),
            // OPPO ColorOS
            ComponentName("com.coloros.safecenter",
                "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.oppo.safe",
                "com.oppo.safe.permission.startup.StartupAppListActivity"),
            // vivo FuntouchOS / iQOO
            ComponentName("com.vivo.permissionmanager",
                "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
            ComponentName("com.iqoo.secure",
                "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"),
            // 三星
            ComponentName("com.samsung.android.lool",
                "com.samsung.android.sm.battery.ui.BatteryActivity"),
            // 一加
            ComponentName("com.oneplus.security",
                "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"),
        )
        for (cn in candidates) {
            try {
                val i = Intent().setComponent(cn)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(i)
                return true
            } catch (e: ActivityNotFoundException) {
                continue
            } catch (e: Exception) {
                continue
            }
        }
        openAppDetails()
        return false
    }

    private fun openAppDetails() {
        val i = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:$packageName"))
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(i)
    }

    // ---------- Termux（RUN_COMMAND 协议） ----------
    // v1.4.12：返回 null=成功，否则返回具体失败原因（此前只返回 false，
    // "未安装"和"权限被拒"混在一起，无法定位）
    // v1.4.24：RUN_COMMAND 不回传 stdout，改为把输出重定向到公共下载目录的
    // 共享文件，由 termux_read 轮询读回。前置条件：
    //  - Termux 需先执行过 termux-setup-storage 才能写 /sdcard/Download；
    //  - AGN 需存储读取权限（READ_EXTERNAL_STORAGE / READ_MEDIA_IMAGES）。
    // 若写失败，AGN 侧轮询会一直 PENDING 并最终超时给出明确提示，
    // 绝不伪装成「已拿到输出」。返回 null 仅表示「已成功转发」，不代表命令执行完。
    // token 给默认空串，仅为兼容 setMethodCallHandler 旧的单参调用（文件其它部分不改）。
    private fun sendTermuxCommand(cmd: String, token: String = ""): String? = try {
        if (!isAppInstalled("com.termux")) {
            "Termux 未安装：请先下载安装 Termux"
        } else {
            val outDir = File(Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS), "agn_termux")
            outDir.mkdirs()
            val outFile = File(outDir, "$token.out")
            val doneFile = File(outDir, "$token.done")
            if (outFile.exists()) outFile.delete()
            if (doneFile.exists()) doneFile.delete()
            val wrapped = "$cmd > '${outFile.absolutePath}' 2>&1; " +
                "printf '%s' \"${'$'}?\" > '${doneFile.absolutePath}'"
            val i = Intent("com.termux.RUN_COMMAND")
            i.setComponent(ComponentName("com.termux",
                "com.termux.app.RunCommandService"))
            i.putExtra("com.termux.RUN_COMMAND_PATH", "/data/data/com.termux/files/usr/bin/bash")
            i.putExtra("com.termux.RUN_COMMAND_ARGUMENTS", arrayOf("-c", wrapped))
            i.putExtra("com.termux.RUN_COMMAND_WORKDIR", "/data/data/com.termux/files/home")
            i.putExtra("com.termux.RUN_COMMAND_BACKGROUND", false)
            startService(i)
            null
        }
    } catch (e: SecurityException) {
        "被系统拒绝（SecurityException）：请确认 AGN 拥有 com.termux.permission.RUN_COMMAND " +
            "权限，且 Termux 端已开启 allow-external-apps"
    } catch (e: Exception) {
        "转发失败：${e.javaClass.simpleName}: ${e.message}"
    }

    // ================= v1.4.0：AI 工具调用桥接 =================

    /// 桥接工具执行：把后端 AI 的原生能力请求映射到 Android API。
    /// 返回 map {output: String, success: Boolean}。
    private fun runBridgeTool(
        tool: String,
        args: Map<*, *>,
        result: MethodChannel.Result,
    ) {
        // 部分工具涉及 IO/通知，放后台线程
        Thread {
            val out: Pair<String, Boolean> = try {
                when (tool) {
                    "device_info" -> {
                        val b = android.os.Build.BRAND
                        val m = android.os.Build.MODEL
                        val sdk = android.os.Build.VERSION.SDK_INT
                        val rel = android.os.Build.VERSION.RELEASE
                        Pair("$b $m · Android $rel (SDK $sdk)", true)
                    }
                    "battery_status" -> {
                        val bm = getSystemService(Context.BATTERY_SERVICE) as android.os.BatteryManager
                        val level = bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
                        val status = bm.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_STATUS)
                        val charging = status == android.os.BatteryManager.BATTERY_STATUS_CHARGING
                        Pair("$level%${if (charging) "（充电中）" else ""}", true)
                    }
                    "clipboard_read" -> {
                        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                        val t = cm.primaryClip?.getItemAt(0)?.text?.toString() ?: ""
                        Pair(t, true)
                    }
                    "clipboard_write" -> {
                        val text = args["text"]?.toString() ?: ""
                        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                        cm.setPrimaryClip(android.content.ClipData.newPlainText("agn", text))
                        Pair("已写入剪贴板", true)
                    }
                    "show_toast" -> {
                        val text = args["text"]?.toString() ?: ""
                        runOnUiThread {
                            android.widget.Toast.makeText(this, text,
                                android.widget.Toast.LENGTH_SHORT).show()
                        }
                        Pair("Toast 已显示: $text", true)
                    }
                    "notify" -> {
                        sendNotification(
                            args["title"]?.toString() ?: "AGN",
                            args["body"]?.toString() ?: "")
                    }
                    // v4 需求清单 12-D（第一百零七批）：Agent 可发四类通知。
                    // kind: done/error/confirm/question；conv_id 用于点击深链跳会话。
                    // 前台抑制与权限检查复用 NotifyBridge 同一份实现（不复制逻辑）。
                    "notify_send" -> {
                        val r = NotifyBridge.send(
                            this,
                            args["kind"]?.toString() ?: "done",
                            args["title"]?.toString() ?: "AGN",
                            args["body"]?.toString() ?: "",
                            args["conv_id"]?.toString() ?: "",
                            args["force"] == true)
                        if (r["ok"] == true) {
                            if (r["suppressed"] != null)
                                Pair("已抑制（App 在前台，无需系统通知）", true)
                            else Pair("通知已发送（${r["kind"]}）", true)
                        } else {
                            Pair(r["error"]?.toString() ?: "通知失败", false)
                        }
                    }
                    "press_key" -> {
                        val key = args["key"]?.toString() ?: ""
                        // input 命令需要 shell/root；无 root 时如实报错
                        val r = runSuCommand("input keyevent $key")
                        if (r != null) Pair("已发送按键 $key", true)
                        else Pair("按键注入需要 Root/无障碍权限", false)
                    }
                    "tap" -> {
                        val x = args["x"]?.toString() ?: "0"
                        val y = args["y"]?.toString() ?: "0"
                        val r = runSuCommand("input tap $x $y")
                        if (r != null) Pair("已点击 ($x,$y)", true)
                        else Pair("点击注入需要 Root/无障碍权限", false)
                    }
                    "swipe" -> {
                        val cmd = "input swipe ${args["x1"]} ${args["y1"]} ${args["x2"]} ${args["y2"]}"
                        val r = runSuCommand(cmd)
                        if (r != null) Pair("已滑动", true)
                        else Pair("滑动注入需要 Root/无障碍权限", false)
                    }
                    "input_text" -> {
                        val text = args["text"]?.toString() ?: ""
                        val r = runSuCommand("input text '$text'")
                        if (r != null) Pair("已输入文本", true)
                        else Pair("文本注入需要 Root/无障碍权限", false)
                    }
                    "open_app" -> {
                        val p = args["package"]?.toString() ?: ""
                        val ok = if (p.contains('.')) openApp(p)
                        else findAppByName(p)
                        Pair(if (ok) "已启动 $p" else "未找到应用 $p", ok)
                    }
                    // v1.4.24：RUN_COMMAND 不回传 stdout —— 改为「输出写共享文件 + 轮询读回」。
                    // termux_exec 只负责转发并返回 token；主 agent 用该 token 轮询 termux_read。
                    "termux_exec" -> {
                        val cmd = args["command"]?.toString() ?: ""
                        if (cmd.isEmpty()) Pair("缺少 command", false)
                        else {
                            val token = "t" + System.currentTimeMillis().toString() +
                                "_" + (java.util.Random().nextInt(9000) + 1000).toString()
                            val err = sendTermuxCommand(cmd, token)
                            if (err == null) Pair(token, true)
                            else Pair("Termux 转发失败：$err", false)
                        }
                    }
                    "termux_read" -> {
                        val tk = args["token"]?.toString() ?: ""
                        if (tk.isEmpty()) Pair("缺少 token", false)
                        else {
                            try {
                                val outDir = File(Environment.getExternalStoragePublicDirectory(
                                    Environment.DIRECTORY_DOWNLOADS), "agn_termux")
                                val doneFile = File(outDir, "$tk.done")
                                val outFile = File(outDir, "$tk.out")
                                if (doneFile.exists()) {
                                    val code = doneFile.readText().trim()
                                    val output = if (outFile.exists()) outFile.readText() else ""
                                    Pair("exit=$code\n$output", true)
                                } else Pair("__PENDING__", true)
                            } catch (e: Exception) {
                                Pair("读取输出失败: ${e.message}", false)
                            }
                        }
                    }
                    // v3 审计报告 7.7（第七十五批）：A11yKeeper 无障碍自愈——
                    // 查询/恢复无障碍服务绑定（对标 dsh-go A11yKeeper）。
                    // action: "status"（默认，查连接态）| "heal"
                    //（断连时经 Shizuku/su 写 secure.enabled_accessibility_services
                    //  重新启用；remove 1 秒后 add 的语义 = 先移除再追加）。
                    "a11y_keep" -> {
                        val action = args["action"]?.toString() ?: "status"
                        val connected = AgnAccessibilityService.isConnected
                        when (action) {
                            "status" -> Pair(
                                if (connected) "无障碍服务已连接" else "无障碍服务未连接",
                                connected)
                            "heal" -> {
                                if (connected) Pair("无障碍服务已连接，无需自愈", true)
                                else {
                                    // 本服务的 ComponentName flatten：包名/类名。
                                    val cn = "com.zaxver.agn_app/" +
                                        "com.zaxver.agn_app.AgnAccessibilityService"
                                    // 现值读取（settings get secure）。
                                    val cur = runSuCommand(
                                        "settings get secure enabled_accessibility_services")
                                        ?.trim() ?: ""
                                    // remove 1 秒后 add：先从列表移除（幂等），再追加。
                                    val removed = cur.replace(cn, "").replace("::", ":")
                                        .trim(':').trim()
                                    runSuCommand(
                                        "settings put secure enabled_accessibility_services " +
                                            "'$removed'")
                                    Thread.sleep(1000)
                                    val newv = if (removed.isBlank()) cn else "$removed:$cn"
                                    val esc = newv.replace("'", "'\\''")
                                    val out = runSuCommand(
                                        "settings put secure enabled_accessibility_services " +
                                            "'$esc'")
                                    if (out != null) Pair(
                                        "已写入自愈命令（约 1 秒生效）；若仍断连请手动检查无障碍开关", true)
                                    else Pair(
                                        "自愈失败：需要 Shizuku（已授权）或 root 通道", false)
                                }
                            }
                            else -> Pair("action 需为 status/heal", false)
                        }
                    }
                    "list_installed_apps" -> {
                        val pm = packageManager
                        val apps = pm.getInstalledApplications(0)
                            .filter { pm.getLaunchIntentForPackage(it.packageName) != null }
                            .take(100)
                            .joinToString("\n") { "${it.packageName} · ${pm.getApplicationLabel(it)}" }
                        Pair(apps.ifBlank { "(无)" }, true)
                    }
                    // v1.4.34 审计 I6（第四十三批）：系统设置写入（Settings.Global/
                    // Settings.System 按前缀路由；Secure 只读不写）。需用户先授予
                    // WRITE_SETTINGS（无法修改系统安全设置，如实报错）。
                    "system_setting_put" -> {
                        val key = args["key"]?.toString() ?: ""
                        val value = args["value"]?.toString() ?: ""
                        if (key.isBlank()) Pair("缺少 key", false)
                        else if (!key.startsWith("global.") && !key.startsWith("system.") &&
                            !key.startsWith("secure.")) Pair("key 需带 global./system./secure. 前缀", false)
                        // v3 审计报告 7.7（第七十五批）：secure. 前缀经
                        // Shizuku/su 通道写（WRITE_SECURE_SETTINGS 是签名级
                        // 权限，普通 App 无法直接获得——如实走特权通道）。
                        else if (key.startsWith("secure.")) {
                            val sk = key.removePrefix("secure.")
                            // 值中的空格/引号 shell 转义（settings put 三段式）。
                            val escVal = value.replace("'", "'\\''")
                            val cmd = "settings put secure $sk '$escVal'"
                            val out = runSuCommand(cmd)
                            if (out != null) Pair("已写入 $key（Shizuku/su 通道）", true)
                            else Pair(
                                "secure. 写入需要 Shizuku（已授权）或 root：请先在调试页连接 Shizuku", false)
                        }
                        else if (!Settings.System.canWrite(this)) Pair(
                            "未授予「修改系统设置」权限：请到 设置→应用→AGN Studios→"
                                + "修改系统设置 打开开关", false)
                        else try {
                            if (key.startsWith("global.")) {
                                Settings.Global.putString(contentResolver,
                                    key.removePrefix("global."), value)
                            } else {
                                Settings.System.putString(contentResolver,
                                    key.removePrefix("system."), value)
                            }
                            Pair("已写入 $key = $value", true)
                        } catch (e: Exception) {
                            Pair("写入失败: ${e.message}", false)
                        }
                    }
                    // v1.4.34 审计 I6（第四十三批）：系统设置读取（含 secure. 前缀只读）。
                    "system_setting_get" -> {
                        val key = args["key"]?.toString() ?: ""
                        if (key.isBlank()) Pair("缺少 key", false)
                        else try {
                            val v = when {
                                key.startsWith("global.") ->
                                    Settings.Global.getString(contentResolver,
                                        key.removePrefix("global."))
                                key.startsWith("system.") ->
                                    Settings.System.getString(contentResolver,
                                        key.removePrefix("system."))
                                key.startsWith("secure.") ->
                                    Settings.Secure.getString(contentResolver,
                                        key.removePrefix("secure."))
                                else -> null
                            }
                            Pair(v ?: "(null)", v != null)
                        } catch (e: Exception) {
                            Pair("读取失败: ${e.message}", false)
                        }
                    }
                    // v1.4.34 审计 I6（第四十三批）：发送广播（action 白名单防滥用；
                    // 自定义 action 拒绝，避免第三方应用被恶意诱导执行）。
                    "send_broadcast" -> {
                        val action = args["action"]?.toString() ?: ""
                        if (action.isBlank()) Pair("缺少 action", false)
                        else if (action !in BROADCAST_WHITELIST) {
                            Pair("action 不在白名单（防滥用）：${BROADCAST_WHITELIST.joinToString(", ")}", false)
                        } else try {
                            val i = Intent(action)
                            args["extras"]?.let { ex ->
                                (ex as? Map<*, *>)?.forEach { (k, v) ->
                                    i.putExtra(k.toString(), v.toString())
                                }
                            }
                            sendBroadcast(i)
                            Pair("已发送广播 $action", true)
                        } catch (e: Exception) {
                            Pair("发送失败: ${e.message}", false)
                        }
                    }
                    // v1.4.34 审计 M3（第四十五批）：后台 Shell 工具族
                    //（device_tool_router default 路由到 agn/system.bridgeTool）
                    "shell_background" -> {
                        val cmd = args["command"]?.toString() ?: ""
                        val wd = args["workdir"]?.toString()
                        val r = BackgroundShellManager.start(this, cmd, wd)
                        Pair(
                            if (r["ok"] == true) "已启动后台任务 id=${r["id"]}"
                            else "启动失败: ${r["error"]}",
                            r["ok"] == true)
                    }
                    // v1.4.34 审计 C1 部分（第五十一批）：交互式 stdin 写入
                    //（shell_background 启动 repl/持续会话后，逐行喂入命令文本）
                    "shell_input" -> {
                        val id = args["id"]?.toString() ?: ""
                        val text = args["text"]?.toString() ?: ""
                        when {
                            id.isBlank() -> Pair("缺少 id（shell 会话标识）", false)
                            text.isBlank() -> Pair("缺少 text（要写入 stdin 的文本）", false)
                            else -> {
                                val r = BackgroundShellManager.input(id, text)
                                Pair(
                                    if (r["ok"] == true) "已写入 stdin：$text"
                                    else "写入失败: ${r["error"]}",
                                    r["ok"] == true)
                            }
                        }
                    }
                    "shell_output" -> {
                        val id = args["id"]?.toString() ?: ""
                        val cursor = (args["cursor"] as? Number)?.toLong()
                        val r = BackgroundShellManager.output(this, id, cursor)
                        if (r["ok"] != true) {
                            Pair("读取失败: ${r["error"]}", false)
                        } else {
                            val running = r["running"] == true
                            val exit = r["exit"] as? Int ?: -1
                            val out = r["output"]?.toString() ?: ""
                            val head = if (running) "[运行中]" else "[已结束 exit=$exit]"
                            Pair(
                                "$head cursor=${r["cursor"]}${
                                    if (out.isNotEmpty()) "\n$out" else ""}",
                                true)
                        }
                    }
                    "shell_kill" -> {
                        val id = args["id"]?.toString() ?: ""
                        val r = BackgroundShellManager.kill(this, id)
                        Pair(
                            if (r["ok"] == true) "已终止 $id"
                            else "终止失败: ${r["error"]}",
                            r["ok"] == true)
                    }
                    // v1.4.34 审计 K3（第四十七批）：本地 OCR 引擎
                    //（device_tool_router default 路由到 agn/system.bridgeTool）。
                    // 后端已读 uploads 文件并转 b64 传过来，这里只做 MLKit 识别。
                    "ocr_local" -> {
                        val b64 = args["b64"]?.toString() ?: ""
                        if (b64.isBlank()) {
                            Pair("缺少 b64（图片数据）", false)
                        } else {
                            val r = MlKitOcr.recognize(b64)
                            if (r["ok"] == true) {
                                Pair((r["text"] as? String) ?: "", true)
                            } else {
                                Pair("本地 OCR 失败: ${r["error"]}" +
                                    (r["hint"]?.let { "\n${it}" } ?: ""), false)
                            }
                        }
                    }
                    // v3 审计报告（第六十二批）：音乐播放控制工具族
                    //（music_status/play/pause/seek/queue/volume，MediaSession）。
                    "music_status", "music_play", "music_pause",
                    "music_seek", "music_queue", "music_volume" -> {
                        val r = MusicChannel.dispatch(tool, args)
                        Pair(
                            if (r["ok"] == true)
                                buildString {
                                    append(r["state_text"] ?: "")
                                    r["error"]?.let { append(it) }
                                    r["sessions"]?.let { s ->
                                        append("活跃媒体会话 ${ (s as? List<*>)?.size ?: 0 } 个")
                                    }
                                    r["title"]?.let { append(" · $it") }
                                }
                            else "音乐控制失败: ${r["error"]}",
                            r["ok"] == true)
                    }
                    // v3 审计报告不完整#24（第六十八批）：本地 QR/条码扫描
                    //（b64 图片 → 码内容列表；MLKit barcode-scanning 全链反射）。
                    "qr_scan_local" -> {
                        val b64 = args["b64"]?.toString() ?: ""
                        if (b64.isBlank()) {
                            Pair("缺少 b64（图片数据）", false)
                        } else {
                            val r = MlKitQr.scan(b64)
                            when {
                                r["ok"] != true -> Pair(
                                    "QR 扫描失败: ${r["error"]}" +
                                        (r["hint"]?.let { "\n${it}" } ?: ""), false)
                                r["found"] == true -> {
                                    // 码内容 JSON 编进 output（前端解析 codes）。
                                    // Android 内置 org.json（无第三方依赖）。
                                    val codes = (r["codes"] as? List<*>) ?: emptyList<Any>()
                                    val arr = org.json.JSONArray()
                                    for (c in codes) {
                                        if (c is Map<*, *>) {
                                            val o = org.json.JSONObject()
                                            for ((k, v) in c) {
                                                o.put(k.toString(), v as? Any ?: "")
                                            }
                                            arr.put(o)
                                        }
                                    }
                                    Pair(arr.toString(), true)
                                }
                                else -> Pair("图中未发现二维码/条码", false)
                            }
                        }
                    }
                    else -> Pair("未知桥接工具: $tool", false)
                }
            } catch (e: Exception) {
                Pair("桥接执行失败: ${e.message}", false)
            }
            runOnUiThread {
                result.success(mapOf("output" to out.first, "success" to out.second))
            }
        }.start()
    }

    private fun findAppByName(name: String): Boolean = try {
        val pm = packageManager
        for (ai in pm.getInstalledApplications(0)) {
            if (pm.getApplicationLabel(ai).toString().contains(name, ignoreCase = true)) {
                return openApp(ai.packageName)
            }
        }
        false
    } catch (e: Exception) {
        false
    }

    private fun sendNotification(title: String, body: String): Pair<String, Boolean> = try {
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
        if (android.os.Build.VERSION.SDK_INT >= 26) {
            val ch = android.app.NotificationChannel("agn_tools", "AGN 工具通知",
                android.app.NotificationManager.IMPORTANCE_DEFAULT)
            mgr.createNotificationChannel(ch)
        }
        val b = if (android.os.Build.VERSION.SDK_INT >= 26)
            android.app.Notification.Builder(this, "agn_tools")
        else
            @Suppress("DEPRECATION") android.app.Notification.Builder(this)
        b.setContentTitle(title).setContentText(body).setSmallIcon(android.R.drawable.ic_dialog_info)
        if (android.os.Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            return Pair("未授予通知权限（OOBE/设置中开启）", false)
        }
        mgr.notify(System.currentTimeMillis().toInt() % 100000, b.build())
        Pair("通知已发送: $title", true)
    } catch (e: Exception) {
        Pair("通知失败: ${e.message}", false)
    }

    // ---------- v1.4.0：Device Owner 激活（Dhizuku 同款路径） ----------
    /// 用 root 执行 dpm set-device-owner 把本 app 设为设备管理员。
    /// （Shizuku 激活路径由前端引导：先授权 Shizuku，再由 Shizuku 的 adb shell 执行）
    private fun activateDeviceOwner(): String? {
        if (isDeviceOwner()) return null // 已是 owner
        val admin = ComponentName(this, DebugDeviceAdmin::class.java)
        val cmd = "dpm set-device-owner $packageName/${admin.className}"
        val out = runSuCommand(cmd)
        return if (out != null && out.contains("Success")) null
        else out ?: "激活失败：需要 Root（或先授权 Shizuku 后由其执行 adb dpm 命令）"
    }

    // ---------- v1.4.0：运行时权限申请（须在后台线程调用） ----------
    private fun requestPermission(name: String): Boolean = try {
        val perm = when (name) {
            "通知", "notification" ->
                if (android.os.Build.VERSION.SDK_INT >= 33)
                    android.Manifest.permission.POST_NOTIFICATIONS else null
            "相机", "camera" -> android.Manifest.permission.CAMERA
            "存储", "storage" ->
                if (android.os.Build.VERSION.SDK_INT >= 33)
                    android.Manifest.permission.READ_MEDIA_IMAGES
                else android.Manifest.permission.READ_EXTERNAL_STORAGE
            "位置", "location" -> android.Manifest.permission.ACCESS_FINE_LOCATION
            "麦克风", "microphone" -> android.Manifest.permission.RECORD_AUDIO
            else -> null
        } ?: return true // 无需运行时授权的权限视为成功
        if (android.os.Build.VERSION.SDK_INT >= 23) {
            runOnUiThread {
                requestPermissions(arrayOf(perm), 9001)
            }
            // 轮询授权状态（最多 60s；用户拒绝则超时返回 false）
            for (i in 0 until 300) {
                Thread.sleep(200)
                if (checkSelfPermission(perm) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED) {
                    return true
                }
            }
            false
        } else true
    } catch (e: Exception) {
        false
    }

    // v4 审计 P0（第九十批）：防起火装置——内存 OOM 任务熔断。
    // onTrimMemory 由系统在低内存时回调（level 达 RUNNING_CRITICAL 或
    // MemoryInfo.lowMemory 双通道判定在 MemoryFireguard 内），触发后按
    // 任务权重从大到小终止后台 shell；绝不杀会话/重启 App/动前台服务。
    // Flutter 引擎引用经 configureFlutterEngine 缓存（见 _flutterEngine）。
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        try {
            MemoryFireguard.onTrim(this, _flutterEngine, level)
        } catch (e: Exception) { /* 熔断链自身异常绝不外抛 */ }
    }
}

/// v1.4.34 审计 I6（第四十三批）：send_broadcast 白名单（防滥用——拒绝
/// 自定义 action，避免 AI 幻觉 action 诱导第三方应用执行意外行为）。
/// 均为公开/系统常用维护类广播，与 Operit 常用集合对齐。
private val BROADCAST_WHITELIST = setOf(
    "android.intent.action.MEDIA_SCANNER_SCAN_FILE", // 触发媒体库扫描
    "android.intent.action.MEDIA_MOUNTED",           // 模拟媒体挂载（媒体库刷新）
    "android.media.AUDIO_BECOMING_NOISY",           // 音频外拔提醒（演示用）
    "android.intent.action.ACTION_POWER_CONNECTED",  // 充电状态广播
    "android.intent.action.ACTION_POWER_DISCONNECTED",
    "android.net.wifi.WIFI_STATE_CHANGED",           // Wi-Fi 状态变化
    "android.intent.action.TIME_SET",                // 时区/时间变更后广播
    "android.intent.action.TIMEZONE_CHANGED",
    "android.intent.action.BOOT_COMPLETED",         // 开机完成（需权限，失败如实）
    "android.intent.action.LOCALE_CHANGED",          // 语言变更广播
)
