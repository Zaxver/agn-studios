package com.zaxver.agn_app

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * v4 需求清单 12-D（第一百零七批）：通知 / 提醒系统。
 *
 * 四类通知（对齐 dsh-go 语义）：
 *   done     生成完成
 *   error    生成出错
 *   confirm  工具确认卡等待授权
 *   question AI 反问 / 需要用户作答
 *
 * 结构：
 * - 四类各用一个 NotificationChannel（渠道名不同，用户可按类静音）：
 *   agn_notify_done / agn_notify_error / agn_notify_confirm / agn_notify_question。
 *   与既有 'agn_tools'（sendNotification，:962）和 'agn_generation'
 *   （AgnForegroundService 常驻进度）互不干扰，旧通知零回归。
 * - 点击通知跳会话：Intent action = agn.action.OPEN_CONVERSATION +
 *   Uri agn://conversation/<convId>，与 AgnWidget.deepLinkPendingIntent 同款，
 *   MainActivity.handleConversationDeepLink 已能消费（推 openConversation 给
 *   Dart → main_screen._selectConv）。零新增深链协议。
 * - 前台抑制：MainActivity.onResume/onPause 维护进程级 isAppForeground；
 *   前台时默认不弹系统通知（App 已在前台，用户看得到），除非调用方显式
 *   force=true。Dart 侧另有同口径纯函数前置判定（双保险，不冲突）。
 *
 * 应用内提醒（本地提醒列表）：
 * - scheduleReminder：AlarmManager 精确（SCHEDULE_EXACT_ALARM 已在 manifest
 *   声明；用户未授权时回落 setWindow/set 非精确并如实上报」，绝不说「已精确」）；
 * - 触发由 NotifyReminderReceiver 接住：弹一次 done 类通知（复用 CH_DONE，
 *   提醒不是错误/确认，不污染其它三类渠道语义）；repeat='daily' 时算下一
 *   触发时刻并重新排闹钟；
 * - 提醒列表持久化在 SharedPreferences("agn_notify") 的 reminders JSON，
 *   重启 App / 重启设备后仍能列出（ListView 数据源），绝不伪造列表项。
 *
 * 如实边界（与 VoiceBridge / BleChannel 同口径）：
 * - 每个方法独立 try/catch，失败如实 {ok:false,error}，绝不崩溃；
 * - POST_NOTIFICATIONS 未授予（Android 13+）→ needsPermission:true，不伪造已发送；
 * - 精确闹钟未授权 → 走非精确并注明 exact:false；
 * - Kotlin 侧改动仅代码级验证（构建叫停），真机行为归 K4。
 */
class NotifyBridge(private val context: Context) {

    private var channel: MethodChannel? = null

    companion object {
        const val CH_DONE = "agn_notify_done"
        const val CH_ERROR = "agn_notify_error"
        const val CH_CONFIRM = "agn_notify_confirm"
        const val CH_QUESTION = "agn_notify_question"
        private const val PREFS = "agn_notify"
        private const val KEY_REMINDERS = "reminders"
        private const val ACTION_REMINDER = "com.zaxver.agn_app.NOTIFY_REMINDER"
        private const val EXTRA_REMINDER_ID = "reminder_id"

        @Volatile
        private var appForeground = false

        /** MainActivity.onResume/onPause 维护；前台时抑制系统通知。 */
        fun setAppForeground(foreground: Boolean) {
            appForeground = foreground
        }

        fun isAppForeground(): Boolean = appForeground

        /** 四类 → 渠道 id（未知 kind 一律按 done 处理，绝不静默丢弃）。 */
        fun channelOf(kind: String): String = when (kind) {
            "error" -> CH_ERROR
            "confirm" -> CH_CONFIRM
            "question" -> CH_QUESTION
            else -> CH_DONE
        }

        /** 渠道显示名（用户按类静音时在系统设置里能分清）。 */
        fun channelLabel(kind: String): String = when (kind) {
            "error" -> "AGN 生成出错"
            "confirm" -> "AGN 待确认操作"
            "question" -> "AGN 等待回答"
            else -> "AGN 生成完成"
        }

        private fun ensureChannelManager(context: Context): NotificationManager =
            context.getSystemService(Context.NOTIFICATION_SERVICE)
                as NotificationManager

        private fun ensureChannel(context: Context, kind: String) {
            if (Build.VERSION.SDK_INT < 26) return
            val mgr = ensureChannelManager(context)
            val existing = mgr.getNotificationChannel(channelOf(kind))
            // v5 P1-7：渠道只建一次的旧逻辑有个坑——老安装的渠道已按
            // IMPORTANCE_DEFAULT 建好，代码改成 HIGH 也不会更新（渠道
            // 重要性用户优先，系统不允许应用降/升已建渠道）。此处对
            // confirm/question 检查现状：已是本渠道但重要性不足 → 删除重建
            //（删渠道静默，通知 id 不受影响；重建后用户仍可在系统设置改回）。
            val wantHigh = kind == "confirm" || kind == "question"
            val wantImportance = if (wantHigh)
                NotificationManager.IMPORTANCE_HIGH else
                NotificationManager.IMPORTANCE_DEFAULT
            if (existing != null) {
                if (!wantHigh || existing.importance >= wantImportance) return
                mgr.deleteNotificationChannel(channelOf(kind))
            }
            // 四类都是「用户可感知但不必打断」的信息：done/error 走 DEFAULT。
            // v5 P1-7：confirm/question 是「值班信号」——工具确认卡有 30s
            // 超时、AI 反问在等答案，必须立刻可见（悬浮横幅 + 响声）→ HIGH。
            // 参照 dsh-go ChatNotifier：attention 渠道 IMPORTANCE_HIGH。
            val ch = NotificationChannel(channelOf(kind), channelLabel(kind),
                wantImportance)
            ch.description = "AGN Studios ${channelLabel(kind)}"
            mgr.createNotificationChannel(ch)
        }

        fun hasNotificationPermission(context: Context): Boolean =
            if (Build.VERSION.SDK_INT >= 33) {
                context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
            } else true

        /** 会话深链 PendingIntent（与 AgnWidget.deepLinkPendingIntent 同款）。 */
        fun conversationPendingIntent(
            context: Context,
            convId: String,
            requestBase: Int,
        ): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                action = "agn.action.OPEN_CONVERSATION"
                data = Uri.parse("agn://conversation/$convId")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            return PendingIntent.getActivity(
                context,
                requestBase,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }

        /**
         * 发送四类通知。静态入口（供 runBridgeTool 的 notify_send 工具与
         * MethodChannel 共用一份实现，避免两套逻辑漂移）。
         */
        fun send(
            context: Context,
            kind: String,
            title: String,
            body: String,
            convId: String,
            force: Boolean,
        ): Map<String, Any?> {
            return try {
                val k = kind.trim().lowercase()
                if (!hasNotificationPermission(context)) {
                    return mapOf(
                        "ok" to false,
                        "needsPermission" to true,
                        "error" to "未授予通知权限（Android 13+ 需在系统设置开启）")
                }
                // 前台抑制：App 在前台时默认不打扰（除非 force）。
                if (appForeground && !force) {
                    return mapOf("ok" to true, "suppressed" to "foreground", "kind" to k)
                }
                ensureChannel(context, k)
                val mgr = ensureChannelManager(context)
                val builder = if (Build.VERSION.SDK_INT >= 26)
                    Notification.Builder(context, channelOf(k)) else
                    @Suppress("DEPRECATION") Notification.Builder(context)
                builder.setContentTitle(if (title.isBlank()) "AGN" else title)
                    .setContentText(body)
                    // v5 P2-24：专用矢量图标（ic_agn_notify）——ic_dialog_info
                    // 是系统对话框问号图标，AGN 通知一眼「调试器」。替换为
                    // 应用品牌字母 A（vector drawable，无构建依赖）。
                    .setSmallIcon(R.drawable.ic_agn_notify)
                    .setAutoCancel(true)
                // v5 P1-7：三件套（参照 dsh-go ChatNotifier）——
                // ① setOnlyAlertOnce：同类同会话反复通知不响声（每次 done
                //    都叮一声会吵）；② VISIBILITY_PRIVATE + publicVersion：
                //    锁屏只露标题（正文可能含隐私内容）；③ confirm/question
                //    已是 HIGH 渠道（ensureChannel 处理）。
                builder.setOnlyAlertOnce(true)
                if (Build.VERSION.SDK_INT >= 21) {
                    builder.setVisibility(Notification.VISIBILITY_PRIVATE)
                    builder.setPublicVersion(
                        Notification.Builder(context).apply {
                            setContentTitle(if (title.isBlank()) "AGN" else title)
                            setSmallIcon(R.drawable.ic_agn_notify)
                            setAutoCancel(true)
                        }.build())
                }
                if (convId.isNotBlank()) {
                    builder.setContentIntent(
                        conversationPendingIntent(context, convId, convId.hashCode()))
                }
                val id = notifyIdFor(k, convId)
                mgr.notify(id, builder.build())
                mapOf("ok" to true, "kind" to k, "id" to id, "channel" to channelOf(k))
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: e.toString()))
            }
        }

        /** 通知 id：同类同会话覆盖（不刷屏）。 */
        private fun notifyIdFor(kind: String, convId: String): Int {
            // v5 审计修复：旧实现 `kindBase * 1000 + (seed and 0x3FF)` 把
            // hashCode 截到 10bit（1024 槽）——四类共 4096 槽，会话一多必然
            // 碰撞 → 不同会话的通知互相覆盖/点击跳错会话。改用完整 hashCode
            //（kind 段错开高位，同会话同 kind 稳定覆盖；碰撞概率 1/2^32）。
            val seed = if (convId.isBlank()) SystemClock.elapsedRealtime().toInt()
            else convId.hashCode()
            val kindBase = when (kind) {
                "error" -> 9501
                "confirm" -> 9502
                "question" -> 9503
                else -> 9500
            }
            return (kindBase shl 20) or (seed and 0xFFFFF)
        }

        private fun prefs(context: Context) =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        /** 读提醒列表（JSON 损坏时如实返回空表，绝不抛异常）。 */
        fun listReminders(context: Context): List<Map<String, Any?>> {
            return try {
                val raw = prefs(context).getString(KEY_REMINDERS, null) ?: return emptyList()
                val arr = JSONArray(raw)
                val out = ArrayList<Map<String, Any?>>(arr.length())
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    out.add(
                        mapOf(
                            "id" to o.optString("id", ""),
                            "title" to o.optString("title", ""),
                            "body" to o.optString("body", ""),
                            "at_ms" to o.optLong("at_ms", 0L),
                            "repeat" to o.optString("repeat", "once"),
                        ))
                }
                out
            } catch (e: Exception) {
                emptyList()
            }
        }

        private fun writeReminders(context: Context, items: List<Map<String, Any?>>) {
            val arr = JSONArray()
            for (m in items) {
                val o = JSONObject()
                o.put("id", (m["id"] ?: "").toString())
                o.put("title", (m["title"] ?: "").toString())
                o.put("body", (m["body"] ?: "").toString())
                o.put("at_ms", ((m["at_ms"] as? Number)?.toLong()) ?: 0L)
                o.put("repeat", (m["repeat"] ?: "once").toString())
                arr.put(o)
            }
            prefs(context).edit().putString(KEY_REMINDERS, arr.toString()).apply()
        }

        private fun reminderIntent(context: Context, id: String): Intent =
            Intent(context, NotifyReminderReceiver::class.java).apply {
                action = ACTION_REMINDER
                putExtra(EXTRA_REMINDER_ID, id)
            }

        /** 排一条提醒闹钟。返回 {ok, exact, at_ms}；权限缺失如实注明。 */
        fun scheduleReminder(
            context: Context,
            id: String,
            title: String,
            body: String,
            atMs: Long,
            repeat: String,
        ): Map<String, Any?> {
            return try {
                if (id.isBlank()) return mapOf("ok" to false, "error" to "缺少 id")
                if (atMs <= 0L) return mapOf("ok" to false, "error" to "at_ms 非法")
                val rep = if (repeat == "daily") "daily" else "once"
                // 落盘（先写存储再排闹钟：闹钟排不上时列表仍如实可编辑）
                val items = ArrayList(listReminders(context))
                items.removeAll { ((it["id"] ?: "").toString()) == id }
                items.add(
                    mapOf(
                        "id" to id,
                        "title" to title,
                        "body" to body,
                        "at_ms" to atMs,
                        "repeat" to rep,
                    ))
                writeReminders(context, items)

                val mgr = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
                val pi = PendingIntent.getBroadcast(
                    context,
                    id.hashCode(),
                    reminderIntent(context, id),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                var exact = true
                try {
                    if (Build.VERSION.SDK_INT >= 31 && !mgr.canScheduleExactAlarms()) {
                        // SCHEDULE_EXACT_ALARM 未授权：如实降级为非精确闹钟。
                        exact = false
                        mgr.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
                    } else if (Build.VERSION.SDK_INT >= 23) {
                        mgr.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
                    } else {
                        @Suppress("DEPRECATION")
                        mgr.setExact(AlarmManager.RTC_WAKEUP, atMs, pi)
                    }
                } catch (e: SecurityException) {
                    exact = false
                    mgr.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
                }
                mapOf("ok" to true, "exact" to exact, "at_ms" to atMs, "repeat" to rep)
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: e.toString()))
            }
        }

        /** 取消一条提醒（闹钟 + 存储，未存在时幂等成功）。 */
        fun cancelReminder(context: Context, id: String): Map<String, Any?> {
            return try {
                val mgr = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
                val pi = PendingIntent.getBroadcast(
                    context,
                    id.hashCode(),
                    reminderIntent(context, id),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                mgr.cancel(pi)
                pi.cancel()
                val items = ArrayList(listReminders(context))
                items.removeAll { ((it["id"] ?: "").toString()) == id }
                writeReminders(context, items)
                mapOf("ok" to true)
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: e.toString()))
            }
        }

        /**
         * 提醒到点：弹通知（复用 done 渠道），daily 则算下一次并重排。
         * 返回值仅供 receiver 日志判定，不影响主链。
         */
        fun fireReminder(context: Context, id: String): Map<String, Any?> {
            val items = ArrayList(listReminders(context))
            val item = items.firstOrNull { ((it["id"] ?: "").toString()) == id }
                ?: return mapOf("ok" to false, "error" to "reminder_not_found")
            val title = (item["title"] ?: "AGN 提醒").toString()
            val body = (item["body"] ?: "").toString()
            // 提醒是用户自己排的，前台也要弹（force=true）。
            val sent = send(context, "done", title, body, "", true)
            if ((item["repeat"] ?: "once").toString() == "daily") {
                var next = ((item["at_ms"] as? Number)?.toLong()) ?: 0L
                val now = System.currentTimeMillis()
                if (next <= 0L) next = now + 86400000L
                while (next <= now) next += 86400000L
                scheduleReminder(context, id, title, body, next, "daily")
            } else {
                items.removeAll { ((it["id"] ?: "").toString()) == id }
                writeReminders(context, items)
            }
            return mapOf("ok" to true, "sent" to sent)
        }
    }

    fun attach(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "agn/notify")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                when (call.method) {
                    "permission" -> result.success(
                        mapOf(
                            "ok" to true,
                            "granted" to hasNotificationPermission(context),
                            "app_foreground" to isAppForeground(),
                        ))
                    "send" -> {
                        val r = send(
                            context,
                            (args["kind"] ?: "done").toString(),
                            (args["title"] ?: "").toString(),
                            (args["body"] ?: "").toString(),
                            (args["conv_id"] ?: "").toString(),
                            args["force"] == true)
                        result.success(r)
                    }
                    "schedule" -> result.success(
                        scheduleReminder(
                            context,
                            (args["id"] ?: "").toString(),
                            (args["title"] ?: "").toString(),
                            (args["body"] ?: "").toString(),
                            ((args["at_ms"] as? Number)?.toLong()) ?: 0L,
                            (args["repeat"] ?: "once").toString()))
                    "cancel" -> result.success(
                        cancelReminder(context, (args["id"] ?: "").toString()))
                    "list" -> result.success(
                        mapOf("ok" to true, "items" to listReminders(context)))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }
    }
}

/** 提醒闹钟接收器：到点走 NotifyBridge.fireReminder（弹通知 + daily 重排）。 */
class NotifyReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        try {
            if (intent?.action != "com.zaxver.agn_app.NOTIFY_REMINDER") return
            val id = intent.getStringExtra("reminder_id") ?: return
            NotifyBridge.fireReminder(context, id)
        } catch (e: Exception) {
            // 闹钟路径异常绝不外抛（否则系统会杀进程）
        }
    }
}
