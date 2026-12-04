package com.zaxver.agn_app

import android.Manifest
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.provider.CalendarContract
import android.app.usage.UsageStatsManager
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.BinaryMessenger

/**
 * v1.4.34 审计 B2/B3/B4/I2/I3（第十九批）：Android 信息通道——
 * 通知读取、应用用量、日历读写、精确闹钟、Keystore 加密存储。
 *
 * 每个方法独立 try/catch（失败如实返回 ok:false + error，绝不崩溃）；
 * 通道注册失败不影响主流程（MainActivity 外层 try/catch 同既有通道）。
 */
class AndroidInfoChannel(private val context: Context) {

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "agn/android_info").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    // B2：通知读取（最近 N 条）
                    "readNotifications" -> result.success(readNotifications(
                        (call.arguments as? Map<*, *>)?.get("limit") as? Int ?: 20))
                    // B3：应用用量（时段内 per-app 前台时长）
                    "queryAppUsage" -> result.success(queryAppUsage(
                        (call.arguments as? Map<*, *>)?.get("hours") as? Int ?: 24))
                    // B4：日历查询（接下来 N 天事件）
                    "queryCalendar" -> result.success(queryCalendar(
                        (call.arguments as? Map<*, *>)?.get("days") as? Int ?: 7))
                    // B4：日历创建
                    "createCalendarEvent" -> {
                        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                        result.success(createCalendarEvent(args))
                    }
                    // I2：精确闹钟（setExactAndAllowWhileIdle）
                    "scheduleExactAlarm" -> {
                        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                        result.success(scheduleExactAlarm(args))
                    }
                    // I3：Keystore 加密写入
                    "securePut" -> {
                        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                        result.success(securePut(args))
                    }
                    // I3：Keystore 加密读取
                    "secureGet" -> {
                        val key = (call.arguments as? Map<*, *>)?.get("key") as? String ?: ""
                        result.success(secureGet(key))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }
    }

    // ───────── B2：通知读取（NotificationListenerService 需要用户在系统设置授权） ─────────

    private fun readNotifications(limit: Int): Map<String, Any> {
        // NotificationListenerService 的实现需要 Service 声明 + 用户授权，
        // 与无障碍服务同级别的系统级开关。通道返回授权引导状态，
        // 真正的读取由 AgnNotificationListener（同包）经静态缓冲供此方法拉取。
        val granted = AgnNotificationListener.isGranted()
        if (!granted) {
            return mapOf(
                "ok" to false,
                "error" to "通知读取未授权：请在系统设置 → 通知访问 中开启 AGN",
                "needsPermission" to true
            )
        }
        val items = AgnNotificationListener.recent(limit)
        return mapOf("ok" to true, "notifications" to items)
    }

    // ───────── B3：应用用量统计 ─────────

    private fun queryAppUsage(hours: Int): Map<String, Any> {
        if (context.checkSelfPermission(Manifest.permission.PACKAGE_USAGE_STATS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "ok" to false,
                "error" to "用量统计未授权：请在系统设置 → 特殊应用访问 → 使用情况访问 中开启",
                "needsPermission" to true
            )
        }
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val now = System.currentTimeMillis()
        val begin = now - hours * 3600_000L
        val stats = usm.queryAndAggregateUsageStats(begin, now)
        val out = ArrayList<Map<String, Any>>()
        val pm = context.packageManager
        for ((pkg, s) in stats) {
            val fg = s.totalTimeInForeground
            if (fg <= 0) continue
            val label = try {
                pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
            } catch (e: Exception) {
                pkg
            }
            out.add(mapOf(
                "package" to pkg,
                "label" to label,
                "foreground_ms" to fg,
                "last_used" to s.lastTimeUsed
            ))
        }
        out.sortByDescending { it["foreground_ms"] as Long }
        return mapOf("ok" to true, "usage" to out.take(50), "hours" to hours)
    }

    // ───────── B4：日历读写（CalendarContract） ─────────

    private fun queryCalendar(days: Int): Map<String, Any> {
        val perm = if (Build.VERSION.SDK_INT >= 34) {
            Manifest.permission.READ_CALENDAR
        } else {
            Manifest.permission.READ_CALENDAR
        }
        if (context.checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            return mapOf(
                "ok" to false,
                "error" to "日历读取未授权（需要 READ_CALENDAR 运行时权限）",
                "needsPermission" to true
            )
        }
        val now = System.currentTimeMillis()
        val end = now + days * 86400_000L
        val events = ArrayList<Map<String, Any>>()
        try {
            context.contentResolver.query(
                CalendarContract.Instances.CONTENT_URI.buildUpon()
                    .appendPath(now.toString())
                    .appendPath(end.toString())
                    .build(),
                arrayOf(
                    CalendarContract.Instances.TITLE,
                    CalendarContract.Instances.DESCRIPTION,
                    CalendarContract.Instances.BEGIN,
                    CalendarContract.Instances.END,
                    CalendarContract.Instances.ALL_DAY,
                    CalendarContract.Instances.CALENDAR_DISPLAY_NAME
                ),
                null, null,
                "${CalendarContract.Instances.BEGIN} ASC"
            )?.use { c: Cursor ->
                while (c.moveToNext() && events.size < 100) {
                    events.add(mapOf(
                        "title" to (c.getString(0) ?: ""),
                        "description" to (c.getString(1) ?: ""),
                        "begin" to c.getLong(2),
                        "end" to c.getLong(3),
                        "all_day" to (c.getInt(4) == 1),
                        "calendar" to (c.getString(5) ?: "")
                    ))
                }
            }
        } catch (e: SecurityException) {
            return mapOf("ok" to false, "error" to "日历权限被拒绝：${e.message}")
        }
        return mapOf("ok" to true, "events" to events, "days" to days)
    }

    private fun createCalendarEvent(args: Map<*, *>): Map<String, Any> {
        if (context.checkSelfPermission(Manifest.permission.WRITE_CALENDAR)
            != PackageManager.PERMISSION_GRANTED
        ) {
            return mapOf(
                "ok" to false,
                "error" to "日历写入未授权（需要 WRITE_CALENDAR 运行时权限）",
                "needsPermission" to true
            )
        }
        val title = args["title"] as? String ?: ""
        if (title.isBlank()) return mapOf("ok" to false, "error" to "title is required")
        val description = args["description"] as? String ?: ""
        val beginMs = (args["begin_ms"] as? Number)?.toLong()
            ?: return mapOf("ok" to false, "error" to "begin_ms is required")
        val endMs = (args["end_ms"] as? Number)?.toLong() ?: (beginMs + 3600_000)
        val allDay = args["all_day"] as? Boolean ?: false
        val calId = pickDefaultCalendarId()
            ?: return mapOf("ok" to false, "error" to "无可用日历账户（设备上没有同步的日历）")
        val values = android.content.ContentValues().apply {
            put(CalendarContract.Events.CALENDAR_ID, calId)
            put(CalendarContract.Events.TITLE, title)
            put(CalendarContract.Events.DESCRIPTION, description)
            put(CalendarContract.Events.DTSTART, beginMs)
            put(CalendarContract.Events.DTEND, endMs)
            put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
            put(CalendarContract.Events.EVENT_TIMEZONE, java.util.TimeZone.getDefault().id)
        }
        return try {
            val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
            if (uri != null) mapOf("ok" to true, "event_id" to uri.lastPathSegment!!)
            else mapOf("ok" to false, "error" to "插入日历事件失败（返回 null）")
        } catch (e: SecurityException) {
            mapOf("ok" to false, "error" to "日历写入被拒绝：${e.message}")
        }
    }

    private fun pickDefaultCalendarId(): Long? {
        var id: Long? = null
        try {
            context.contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.IS_PRIMARY),
                "${CalendarContract.Calendars.VISIBLE}=1",
                null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    val thisId = c.getLong(0)
                    if (c.getInt(1) == 1) { // IS_PRIMARY
                        id = thisId
                        break
                    }
                    if (id == null) id = thisId
                }
            }
        } catch (_: Exception) {
        }
        return id
    }

    // ───────── I2：精确闹钟（AlarmManager.setExactAndAllowWhileIdle） ─────────

    private fun scheduleExactAlarm(args: Map<*, *>): Map<String, Any> {
        val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        if (Build.VERSION.SDK_INT >= 31) {
            try {
                if (!am.canScheduleExactAlarms()) {
                    return mapOf(
                        "ok" to false,
                        "error" to "精确闹钟未授权：请在系统设置 → 应用 → AGN → 闹钟和提醒 中允许",
                        "needsPermission" to true
                    )
                }
            } catch (e: Exception) {
                return mapOf("ok" to false, "error" to "闹钟权限检测失败：${e.message}")
            }
        }
        val triggerAtMs = (args["trigger_at_ms"] as? Number)?.toLong()
            ?: return mapOf("ok" to false, "error" to "trigger_at_ms is required")
        val id = (args["id"] as? Number)?.toInt() ?: (System.currentTimeMillis() % 100000).toInt()
        val label = args["label"] as? String ?: "AGN 定时任务"
        val pi = PendingIntent.getBroadcast(
            context, id,
            Intent("com.zaxver.agn_app.EXACT_ALARM").putExtra("label", label),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
        return mapOf("ok" to true, "alarm_id" to id, "trigger_at_ms" to triggerAtMs)
    }

    // ───────── I3：Keystore 加密存储（EncryptedSharedPreferences 由 AndroidX 安全库提供；
    //      不引入 AndroidX security 依赖的做法：AES 密钥存 AndroidKeyStore，值本地加密文件） ─────────

    private fun securePut(args: Map<*, *>): Map<String, Any> {
        val key = args["key"] as? String ?: return mapOf("ok" to false, "error" to "key is required")
        val value = args["value"] as? String ?: return mapOf("ok" to false, "error" to "value is required")
        return try {
            SecureStore.put(context, key, value)
            mapOf("ok" to true)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "加密写入失败：${e.message}")
        }
    }

    private fun secureGet(key: String): Map<String, Any?> {
        return try {
            val v = SecureStore.get(context, key)
            if (v != null) mapOf("ok" to true, "value" to v)
            else mapOf("ok" to true, "value" to null, "missing" to true)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "加密读取失败：${e.message}")
        }
    }
}