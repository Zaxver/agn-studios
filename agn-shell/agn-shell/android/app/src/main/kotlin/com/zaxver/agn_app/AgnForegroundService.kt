package com.zaxver.agn_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import io.flutter.plugin.common.MethodChannel

/**
 * v1.4.34 审计 M2（第四十四批）：生成中前台服务。
 *
 * - 生成开始时 start（dataSync 型前台服务 + 常驻通知「正在生成…」），
 *   切后台/熄屏继续生成不被冻结/杀掉；
 * - 流式期间 update 实时刷新通知文本（状态 + 已收字符数等进度）；
 * - done/error 时 stop；通知随即消失。
 * - 全部幂等：未启动时 update 静默忽略；重复 start 仅刷新文本。
 * - Android 13 通知权限未授予时服务仍照常启动（无通知可见，用户
 *   可在设置开启；如实上报给 Dart 侧）。
 */
class AgnForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "agn_generation"
        const val NOTIFICATION_ID = 9401
        // v5 P2-26：巡检间隔 30s（低频兜底，不追求实时——事件通道仍是主）。
        private const val PATROL_INTERVAL_MS = 30_000L
        private const val ACTION_START = "com.zaxver.agn_app.fgservice.START"
        private const val EXTRA_TITLE = "title"

        /** Dart 侧统一入口：agn/fgservice MethodChannel。 */
        fun attachChannel(context: Context, messenger: io.flutter.plugin.common.BinaryMessenger) {
            val appContext = context.applicationContext
            MethodChannel(messenger, "agn/fgservice").setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "start" -> {
                            val i = Intent(appContext, AgnForegroundService::class.java)
                                .setAction(ACTION_START)
                                .putExtra(EXTRA_TITLE, call.argument<String>("title") ?: "AGN")
                            start(appContext, i)
                            result.success(true)
                        }
                        "update" -> {
                            // 不经过 onStartCommand（避免 startForegroundService
                            // 路径上未调 startForeground 的 5s ANR）：直接刷通知
                            updateNotification(appContext,
                                call.argument<String>("text") ?: "")
                            result.success(true)
                        }
                        "stop" -> {
                            updateNotification(appContext, null) // 清通知
                            appContext.stopService(
                                Intent(appContext, AgnForegroundService::class.java))
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("FGSERVICE", e.message, null)
                }
            }
        }

        /** 直接刷通知（服务未启动时静默忽略——update 只在有通知时生效）。 */
        private fun updateNotification(context: Context, text: String?) {
            try {
                val mgr = context.getSystemService(Context.NOTIFICATION_SERVICE)
                    as NotificationManager
                if (text == null) {
                    mgr.cancel(NOTIFICATION_ID)
                } else {
                    mgr.notify(NOTIFICATION_ID, build(context, "AGN", text))
                }
            } catch (e: Exception) {
                android.util.Log.w("AgnFGS", "update failed: ${e.message}")
            }
        }

        private fun start(context: Context, i: Intent) {
            try {
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i)
                else context.startService(i)
            } catch (e: Exception) {
                // 后台启动限制等：如实吞在日志（前台调用路径不受限）
                android.util.Log.w("AgnFGS", "start failed: ${e.message}")
            }
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= 26) {
                val mgr = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                mgr.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "AGN 生成中",
                        NotificationManager.IMPORTANCE_LOW))
            }
        }

        private fun build(context: Context, title: String, text: String): Notification {
            ensureChannel(context)
            val b = if (Build.VERSION.SDK_INT >= 26)
                Notification.Builder(context, CHANNEL_ID)
            else
                @Suppress("DEPRECATION") Notification.Builder(context)
            return b.setContentTitle(title)
                .setContentText(text)
                // v5 P2-24：专用图标（与 NotifyBridge 同款，品牌辨识）。
                .setSmallIcon(R.drawable.ic_agn_notify)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build()
        }
    }

    private var started = false
    // v5 P2-26：低频巡检——部分 ROM 省电策略长期不回调 onTrimMemory/
    // onLowMemory（纯事件驱动熔断永不触发）。前台服务存活期间 30s 低频
    // isLowMemory 真查询作第三通道（真查询 + 事件 + 巡检三通道冗余）。
    private val patrolHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val patrolRunnable = object : Runnable {
        override fun run() {
            try {
                // 不直接 firefight（巡检只是触发面，动手判据仍以
                // isLowMemory 为准——firefight 入口自查，误报零风险）。
                MemoryFireguard.patrol(this@AgnForegroundService)
            } catch (e: Exception) {
                android.util.Log.w("AgnFGS", "patrol: ${e.message}")
            }
            if (started) {
                patrolHandler.postDelayed(this, PATROL_INTERVAL_MS)
            }
        }
    }
    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "AGN"
        val n = build(this, title, "正在生成…")
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
        started = true
        // v5 P2-26：启动低频巡检（已在跑则幂等——post 相同 runnable 不叠加）
        patrolHandler.removeCallbacks(patrolRunnable)
        patrolHandler.postDelayed(patrolRunnable, PATROL_INTERVAL_MS)
        return START_NOT_STICKY
    }
    override fun onDestroy() {
        started = false
        patrolHandler.removeCallbacks(patrolRunnable)
        super.onDestroy()
    }
}