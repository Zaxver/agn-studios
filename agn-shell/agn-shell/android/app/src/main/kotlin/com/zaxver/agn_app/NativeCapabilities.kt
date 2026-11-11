package com.zaxver.agn_app

import android.app.AppOpsManager
import android.app.NotificationManager
import android.app.admin.DevicePolicyManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * v1.4.29：原生能力探测通道（agn/native）。
 *
 * 设计红线：
 *  - 本类只做「真实权限 / 硬件 / 设置状态探测」与「安全的系统设置跳转」。
 *  - 系统级真执行（无障碍点击、截屏、ADB、Device Owner 等）一律需真机 + 用户授权，
 *    本版不实现；probeAll 的 available 恒为 false，绝不冒充已完成。
 *  - 每个探测独立 try/catch，任何异常都回退为可解析的 Map，绝不抛到 Flutter 引擎。
 *  - 不注册任何 Manifest 组件，不引入新 Gradle 依赖，仅用框架 API。
 */
class NativeCapabilities(private val activity: FlutterActivity) {

    companion object {
        const val CHANNEL = "agn/native"
        const val CAVEAT = "仅权限状态，不代表能力已接线执行"
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "probeAll" -> result.success(probeAll())
                    "openAccessibilitySettings" ->
                        result.success(openSettings(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                    "openNotificationAccessSettings" ->
                        result.success(openSettings(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    "openUsageAccessSettings" ->
                        result.success(openSettings(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                    "openBatterySettings" -> result.success(openBatterySettings())
                    "openOverlaySettings" ->
                        result.success(openSettings(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:${activity.packageName}")))
                    "openDeveloperOptions" ->
                        result.success(openSettings(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS))
                    "pickDocumentTree" -> result.success(pickDocumentTree())
                    "requestPermission" ->
                        requestPermission(call.arguments<String>() ?: "", result)
                    "deviceInfo" -> result.success(deviceInfo())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // 兜底：任何异常都不崩，回一个可解析的 false
                try { result.success(false) } catch (ignored: Exception) { }
            }
        }
    }

    // ---------- 能力探测（每项独立 try/catch，available 恒为 false） ----------

    private fun probeAll(): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()

        out.add(probe("overlay") {
            val granted = Settings.canDrawOverlays(activity)
            if (granted) "granted" to "悬浮窗(SYSTEM_ALERT_WINDOW)已授予；$CAVEAT"
            else "needs_permission" to "未授予悬浮窗权限；可在系统设置中开启，$CAVEAT"
        })

        out.add(probe("battery") {
            val pm = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
            val ignored = pm.isIgnoringBatteryOptimizations(activity.packageName)
            if (ignored) "granted" to "已忽略电池优化(加入白名单)；$CAVEAT"
            else "needs_permission" to "未加入电池优化白名单；$CAVEAT"
        })

        out.add(probe("notifications") {
            // 如实注明：用框架 NotificationManager.areNotificationsEnabled +
            // POST_NOTIFICATIONS 近似探测，非 NotificationListener 解析能力。
            val nm = activity.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val enabled = nm.areNotificationsEnabled()
            val runtimeGranted = if (Build.VERSION.SDK_INT >= 33) {
                activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) ==
                    PackageManager.PERMISSION_GRANTED
            } else true
            if (enabled && runtimeGranted)
                "granted" to "通知已启用(框架 API 近似探测)；$CAVEAT"
            else
                "needs_permission" to "通知未启用或 POST_NOTIFICATIONS 未授予(框架 API 近似)；$CAVEAT"
        })

        out.add(probe("accessibility") {
            val enabled = Settings.Secure.getString(
                activity.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
            val has = enabled?.contains(activity.packageName) == true
            if (has) "granted" to "ENABLED_ACCESSIBILITY_SERVICES 含本包名；$CAVEAT"
            else "needs_device" to
                "ENABLED_ACCESSIBILITY_SERVICES 未含本包名(本版未注册无障碍服务组件)；系统级点击需真机授权，未接线"
        })

        out.add(probe("usage_access", errorState = "denied") {
            val appOps = activity.getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = appOps.checkOpNoThrow(
                AppOpsManager.OPSTR_GET_USAGE_STATS,
                android.os.Process.myUid(),
                activity.packageName)
            if (mode == AppOpsManager.MODE_ALLOWED)
                "granted" to "AppOps GET_USAGE_STATS = MODE_ALLOWED；$CAVEAT"
            else
                "denied" to "AppOps GET_USAGE_STATS 未授权(mode=$mode)；需引导至使用情况访问设置"
        })

        out.add(probe("bluetooth") {
            val has = activity.packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH)
            if (has)
                "granted" to "检测到 FEATURE_BLUETOOTH 硬件特性；$CAVEAT，BLUETOOTH_CONNECT/SCAN 运行时权限需另行申请"
            else
                "unsupported" to "设备无 FEATURE_BLUETOOTH 硬件特性"
        })

        out.add(probe("camera") {
            val granted = activity.checkSelfPermission(android.Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED
            if (granted) "granted" to "CAMERA 权限已授予；$CAVEAT"
            else "needs_permission" to "CAMERA 未授予；需运行时申请，$CAVEAT"
        })

        out.add(probe("location") {
            val granted = activity.checkSelfPermission(
                android.Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
            if (granted) "granted" to "ACCESS_FINE_LOCATION 权限已授予；$CAVEAT"
            else "needs_permission" to "ACCESS_FINE_LOCATION 未授予；需运行时申请，$CAVEAT"
        })

        out.add(probe("shizuku") {
            // 简单静态判断：仅看配套 app 是否被检测到，不调用任何 SDK，
            // 绝不代表 Shizuku ADB 能力已接线。
            val detected = try {
                activity.packageManager.getPackageInfo("moe.shizuku.privileged.api", 0)
                true
            } catch (e: Exception) {
                false
            }
            val status = if (detected) "已检测到" else "未检测到"
            "needs_device" to
                "配套 Shizuku app $status；系统级 ADB 执行需真机授权 + binder 接线，本版未实现"
        })

        out.add(probe("device_admin") {
            val dpm = activity.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
            val owner = dpm.isDeviceOwnerApp(activity.packageName)
            if (owner) "granted" to "本应用为 Device Owner；$CAVEAT"
            else "needs_device" to "本应用非 Device Owner；激活需真机 dpm/adb，本版未实现"
        })

        return out
    }

    /** 每个探测独立 try/catch；available 恒为 false，绝不冒充系统级能力已实现。 */
    private fun probe(
        id: String,
        errorState: String = "needs_device",
        block: () -> Pair<String, String>,
    ): Map<String, Any> = try {
        val (state, detail) = block()
        probeResult(id, state, detail)
    } catch (e: Exception) {
        probeResult(id, errorState,
            "探测异常(${e.javaClass.simpleName})，如实回退为 $errorState")
    }

    private fun probeResult(id: String, state: String, detail: String): Map<String, Any> =
        mapOf<String, Any>(
            "id" to id,
            "available" to false,
            "state" to state,
            "detail" to detail,
        )

    // ---------- 系统设置跳转（真实 Intent + NEW_TASK） ----------

    private fun openSettings(action: String, data: Uri? = null): Boolean = try {
        val intent = Intent(action)
        if (data != null) intent.data = data
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: Exception) {
        false
    }

    private fun openBatterySettings(): Boolean = try {
        val ignore = Intent(
            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
            Uri.parse("package:${activity.packageName}"))
        ignore.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(ignore)
        true
    } catch (e: Exception) {
        // 部分 OEM 无该页面，回退到应用详情
        try {
            val detail = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${activity.packageName}"))
            detail.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            activity.startActivity(detail)
            true
        } catch (e2: Exception) {
            false
        }
    }

    // ---------- SAF 文档树 ----------

    private fun pickDocumentTree(): Map<String, Any?> = try {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(intent)
        mapOf<String, Any?>(
            "launched" to true,
            "uri" to null,
            "note" to "已拉起文档树选择器；需真机交互选择目录，返回 URI 由后续版本接入(onActivityResult 未在本版接线)",
        )
    } catch (e: Exception) {
        mapOf<String, Any?>(
            "launched" to false,
            "uri" to null,
            "note" to "无法拉起文档树选择器：${e.javaClass.simpleName}",
        )
    }

    // ---------- 运行时权限申请（后台线程，避免 ANR） ----------

    private fun requestPermission(name: String, result: MethodChannel.Result) {
        Thread {
            val granted = try {
                val perm = mapRuntimePermission(name)
                when {
                    perm == null -> true // 无需运行时授权的权限视为已满足
                    activity.checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED -> true
                    else -> {
                        activity.runOnUiThread {
                            try {
                                activity.requestPermissions(arrayOf(perm), 9002)
                            } catch (e: Exception) {
                                // 系统弹窗不可用时忽略，轮询会超时返回 false
                            }
                        }
                        var ok = false
                        for (i in 0 until 150) { // 后台线程最多约 30s，不阻塞 UI
                            Thread.sleep(200)
                            if (activity.checkSelfPermission(perm) ==
                                PackageManager.PERMISSION_GRANTED) {
                                ok = true
                                break
                            }
                        }
                        ok
                    }
                }
            } catch (e: Exception) {
                false
            }
            activity.runOnUiThread {
                try { result.success(granted) } catch (ignored: Exception) { }
            }
        }.start()
    }

    private fun mapRuntimePermission(name: String): String? = when (name) {
        "通知", "notification" ->
            if (Build.VERSION.SDK_INT >= 33)
                android.Manifest.permission.POST_NOTIFICATIONS else null
        "相机", "camera" -> android.Manifest.permission.CAMERA
        "位置", "location" -> android.Manifest.permission.ACCESS_FINE_LOCATION
        "麦克风", "microphone" -> android.Manifest.permission.RECORD_AUDIO
        "存储", "storage" ->
            if (Build.VERSION.SDK_INT >= 33)
                android.Manifest.permission.READ_MEDIA_IMAGES
            else android.Manifest.permission.READ_EXTERNAL_STORAGE
        else -> null
    }

    // ---------- 设备静态信息 ----------

    private fun deviceInfo(): Map<String, Any> = try {
        val pm = activity.packageManager
        mapOf<String, Any>(
            "brand" to Build.BRAND,
            "model" to Build.MODEL,
            "sdk_int" to Build.VERSION.SDK_INT,
            "release" to Build.VERSION.RELEASE,
            "has_bluetooth" to pm.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH),
            "has_camera" to pm.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY),
            "has_location" to pm.hasSystemFeature(PackageManager.FEATURE_LOCATION),
            "package_name" to activity.packageName,
        )
    } catch (e: Exception) {
        mapOf<String, Any>("error" to "deviceInfo 探测失败：${e.javaClass.simpleName}")
    }
}
