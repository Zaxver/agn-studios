package com.zaxver.agn_app

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale

/**
 * v1.4.34 审计 B2（第十九批）：通知读取服务——NotificationListenerService。
 * 用户在系统设置 → 通知访问 授权后，本服务把最近通知（去重 key = pkg+id+tag）
 * 存入静态环形缓冲（上限 200 条），供 AndroidInfoChannel.readNotifications 拉取。
 * 未授权时 isGranted() 返回 false，通道侧给出授权引导，绝不伪造数据。
 */
class AgnNotificationListener : NotificationListenerService() {

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
        if (title.isBlank() && text.isBlank()) return
        val item = mapOf(
            "package" to sbn.packageName,
            "title" to title,
            "text" to text,
            "post_time" to sbn.postTime,
            "post_time_text" to SimpleDateFormat("MM-dd HH:mm", Locale.getDefault())
                .format(Date(sbn.postTime)),
            "key" to "${sbn.packageName}#${sbn.id}#${sbn.tag ?: ""}"
        )
        synchronized(bufferLock) {
            // 同 key 去重：移除旧条目再插到头部
            buffer.removeAll { it["key"] == item["key"] }
            buffer.addFirst(item)
            while (buffer.size > 200) buffer.removeLast()
        }
    }

    override fun onListenerConnected() {
        sConnected = true
        instance = this
    }

    override fun onListenerDisconnected() {
        sConnected = false
        if (instance === this) instance = null
    }
    companion object {
        private val buffer = ArrayDeque<Map<String, Any>>()
        private val bufferLock = Any()
        @Volatile
        private var sConnected: Boolean = false
        // v3 审计（第六十二批）：服务实例引用——音乐控制（MediaSession）与
        // 音量调节需要 Context（getActiveSessions / AudioManager），服务
        // 连接时自存、断开置空（与 sConnected 同步生命周期）。
        @Volatile
        var instance: AgnNotificationListener? = null
            private set

        /** 通知读取是否可用（组件已启用 + 服务已连接）。 */
        fun isGranted(): Boolean = sConnected
        // v3 审计（第六十二批）：媒体会话列表——NotificationListenerService
        // 的官方 API（getActiveSessions），音乐控制（music_* 工具族）经此
        // 拿到其他 App 的 MediaController。未授权返回空列表。
        fun activeMediaSessions(): List<android.media.session.MediaController> {
            val s = instance ?: return emptyList()
            return try {
                // NotificationListenerService.getActiveSessions 为隐藏 API（公开 SDK 不暴露）；
                // 公开通道是 MediaSessionManager.getActiveSessions（本服务已持有
                // 通知监听授权时系统放行，语义一致）。
                val msm = s.getSystemService(android.media.session.MediaSessionManager::class.java)
                    ?: return emptyList()
                msm.getActiveSessions(
                    android.content.ComponentName(s, AgnNotificationListener::class.java))
            } catch (e: Exception) {
                emptyList()
            }
        }
        /** 最近 [limit] 条通知（新到旧）。 */
        fun recent(limit: Int): List<Map<String, Any>> {
            synchronized(bufferLock) {
                return buffer.take(limit.coerceIn(1, 200))
            }
        }

        /** 跳转系统通知访问设置（供前端授权引导）。 */
        fun openSettings(context: Context): Boolean = try {
            context.startActivity(
                android.content.Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            true
        } catch (e: Exception) {
            false
        }
    }
}