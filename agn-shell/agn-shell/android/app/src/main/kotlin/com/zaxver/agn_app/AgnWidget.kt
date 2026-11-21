package com.zaxver.agn_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * v1.4.34 审计 H2（第三十六批）：桌面小组件——最近会话 + 快捷入口。
 *
 * 架构（对标 Operit 桌面小组件，但不引 home_widget 插件——构建叫停期
 * 无法验证原生插件，自写 AppWidgetProvider 与既有 7 通道模式一致）：
 *   - WidgetChannel（agn/widget）：Dart 侧会话变化时 push 最近会话列表
 *     （JSON 缓存 SharedPreferences）+ 主动请求刷新。
 *   - AgnWidgetProvider：AppWidgetProvider，onUpdate 渲染 RemoteViews
 *     （最近 3 个会话标题 + 「新对话」快捷入口）。
 *   - 点击行为：会话行 → MainActivity 深链（agn.action.OPEN_CONVERSATION
 *     + agn://conversation/<id>，经 onNewIntent 提取）；「新对话」→ 主界面。
 *
 * 如实边界：
 *   - 小组件仅在桌面已添加时可见；数据由 Dart 侧主动 push（app 内会话
 *     变化时），app 未启动时显示缓存（无缓存时显示占位行）。
 *   - Kotlin 侧仅代码级验证（构建叫停），真机桌面行为归 K4 验证项。
 */
object WidgetChannel {
    private const val PREFS = "agn_widget"
    private const val KEY_SESSIONS = "sessions_json"
    private var appContext: Context? = null

    /** Dart push 最近会话列表（JSON 数组：[{id,title,updatedAt}]）。 */
    fun saveSessions(context: Context, sessionsJson: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_SESSIONS, sessionsJson).apply()
    }

    /** 读取缓存（无缓存返回空数组；解析失败也如实降级为空数组）。 */
    fun loadSessions(context: Context): JSONArray = try {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_SESSIONS, null)
        if (raw.isNullOrBlank()) JSONArray() else JSONArray(raw)
    } catch (e: Exception) {
        JSONArray()
    }

    /** 通知所有已添加小组件刷新（数据变化时调用）。 */
    fun refreshAll(context: Context) {
        try {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(
                ComponentName(context, AgnWidgetProvider::class.java))
            if (ids.isNotEmpty()) AgnWidgetProvider().onUpdate(context, mgr, ids)
        } catch (e: Exception) {
            // 桌面未注册（provider 未添加）：静默无操作，不崩溃
        }
    }

    /** MethodChannel 挂载（MainActivity configureFlutterEngine 调用）。 */
    fun attach(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        MethodChannel(messenger, "agn/widget").setMethodCallHandler { call, result ->
            try {
                val ctx = appContext
                if (ctx == null) {
                    result.error("WIDGET_ERROR", "app context 未初始化", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "saveSessions" -> {
                        val json =
                            (call.arguments as? Map<*, *>)?.get("sessions_json") as? String
                                ?: "[]"
                        saveSessions(ctx, json)
                        refreshAll(ctx)
                        result.success(mapOf("ok" to true))
                    }
                    "refresh" -> {
                        refreshAll(ctx)
                        result.success(mapOf("ok" to true))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("WIDGET_ERROR", e.message ?: "unknown", null)
            }
        }
    }
}

/** 小组件 Provider：onUpdate 渲 RemoteViews（布局 res/layout/agn_widget_layout.xml）。 */
class AgnWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, buildViews(context))
        }
    }

    private fun id(context: Context, name: String): Int =
        context.resources.getIdentifier(name, "id", context.packageName)

    private fun layoutId(context: Context): Int =
        context.resources.getIdentifier("agn_widget_layout", "layout", context.packageName)

    private fun buildViews(context: Context): RemoteViews {
        val layout = layoutId(context)
        if (layout == 0) return RemoteViews(context.packageName, layout) // 布局缺失：空渲染（不崩溃）
        val views = RemoteViews(context.packageName, layout)
        val sessions = WidgetChannel.loadSessions(context)
        // 最近 3 个会话（res id：widget_session_1/2/3）
        for (i in 0 until 3) {
            val viewId = id(context, "widget_session_${i + 1}")
            if (viewId == 0) continue
            if (i < sessions.length()) {
                val s = sessions.optJSONObject(i) ?: JSONObject()
                val convId = s.optString("id", "")
                val title = s.optString("title", "").ifBlank { "（无标题）" }
                views.setTextViewText(viewId, "• $title")
                views.setOnClickPendingIntent(
                    viewId, deepLinkPendingIntent(context, convId))
            } else {
                views.setTextViewText(viewId, "—")
            }
        }
        // 「新对话」快捷入口（res id：widget_new_chat）
        val newChatId = id(context, "widget_new_chat")
        if (newChatId != 0) {
            views.setOnClickPendingIntent(newChatId, launchPendingIntent(context))
        }
        return views
    }

    /** 会话深链：agn.action.OPEN_CONVERSATION + agn://conversation/<id>。 */
    private fun deepLinkPendingIntent(context: Context, convId: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = "agn.action.OPEN_CONVERSATION"
            data = android.net.Uri.parse("agn://conversation/$convId")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return PendingIntent.getActivity(
            context,
            convId.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    /** 普通启动（「新对话」入口 → 主界面）。 */
    private fun launchPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return PendingIntent.getActivity(
            context,
            1,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }
}