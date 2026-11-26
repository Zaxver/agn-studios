package com.zaxver.agn_app

import android.media.session.MediaController
import android.media.session.PlaybackState

/**
 * v3 审计报告（第六十二批）：音乐播放控制工具族（对标 Operit
 * StandardMusicPlaybackTools + MediaSession）。
 *
 * 实现方式：NotificationListenerService.getActiveSessions() 是 Android
 * 官方给第三方 App 读取/控制其他 App 媒体会话的稳定入口（与通知读取
 * 同一授权开关，无需 root）。拿到 MediaController 后即可 play/pause/seek/
 * 队列读取——与系统媒体控制面板同源。
 *
 * 如实边界（不伪造）：
 *  - 通知访问未授权 → ok=false + needsPermission 引导；
 *  - 无活跃媒体会话 → ok=false + no_active_session；
 *  - 目标 App 的会话不支持该操作（TransportControls 不可用/被拒）→
 *    如实报错，绝不返回「已暂停/已播放」。
 */
object MusicChannel {

    /** 拉取当前活跃的媒体会话（来自通知监听服务的合法入口）。 */
    fun activeControllers(): List<MediaController> =
        AgnNotificationListener.activeMediaSessions()

    /** 通知访问是否已授权（与通知读取同一开关）。 */
    fun isGranted(): Boolean = AgnNotificationListener.isGranted()

    /**
     * 选出目标会话：package 指定则按包名精确匹配；否则取「正在播放」的
     * 第一个，无正在播放则取第一个活跃会话。返回 null = 无匹配。
     */
    fun pickController(pkg: String?): MediaController? {
        val all = activeControllers()
        if (all.isEmpty()) return null
        if (!pkg.isNullOrBlank()) {
            return all.firstOrNull { it.packageName == pkg }
        }
        return all.firstOrNull {
            it.playbackState?.state == PlaybackState.STATE_PLAYING
        } ?: all.first()
    }

    /** 播放状态 → 人类可读文案。 */
    private fun stateText(state: Int): String = when (state) {
        PlaybackState.STATE_PLAYING -> "播放中"
        PlaybackState.STATE_PAUSED -> "已暂停"
        PlaybackState.STATE_STOPPED -> "已停止"
        PlaybackState.STATE_BUFFERING -> "缓冲中"
        PlaybackState.STATE_CONNECTING -> "连接中"
        PlaybackState.STATE_NONE -> "无状态"
        PlaybackState.STATE_ERROR -> "错误"
        else -> "未知($state)"
    }

    /** 会话状态快照（结构化，供 music_status / 其他工具带出）。 */
    fun statusOf(c: MediaController): Map<String, Any?> {
        val st = c.playbackState
        val meta = c.metadata
        return mapOf(
            "package" to c.packageName,
            "state" to (st?.state ?: PlaybackState.STATE_NONE),
            "state_text" to stateText(st?.state ?: PlaybackState.STATE_NONE),
            "position" to (st?.position ?: 0L),
            "duration" to (meta?.getLong(
                android.media.MediaMetadata.METADATA_KEY_DURATION) ?: 0L),
            "title" to (meta?.getString(
                android.media.MediaMetadata.METADATA_KEY_TITLE) ?: ""),
            "artist" to (meta?.getString(
                android.media.MediaMetadata.METADATA_KEY_ARTIST) ?: ""),
            "album" to (meta?.getString(
                android.media.MediaMetadata.METADATA_KEY_ALBUM) ?: "")
        )
    }

    /** 无权限 / 无会话的统一错误 Map。 */
    private fun errNotGranted(): Map<String, Any?> = mapOf(
        "ok" to false,
        "error" to "音乐控制未授权：请在系统设置 → 通知访问 中开启 AGN",
        "needsPermission" to true
    )

    private fun errNoSession(pkg: String?): Map<String, Any?> {
        val target = if (pkg.isNullOrBlank()) "" else "（$pkg）"
        return mapOf(
            "ok" to false,
            "error" to "无活跃媒体会话$target：请先在音乐 App 开始播放",
            "no_active_session" to true
        )
    }

    /** 主入口：工具分发（由 MainActivity.runBridgeTool 调用）。 */
    fun dispatch(tool: String, args: Map<*, *>): Map<String, Any?> {
        if (!isGranted()) return errNotGranted()
        val pkg = args["package"]?.toString()
        when (tool) {
            "music_status" -> {
                // 无 package：返回全部活跃会话列表；有 package：单会话详情。
                val all = activeControllers()
                if (pkg.isNullOrBlank()) {
                    if (all.isEmpty()) return errNoSession(null)
                    return mapOf(
                        "ok" to true,
                        "sessions" to all.map { statusOf(it) },
                        "count" to all.size
                    )
                }
                val c = pickController(pkg) ?: return errNoSession(pkg)
                return mapOf("ok" to true, "session" to statusOf(c))
            }
            "music_play", "music_pause" -> {
                val c = pickController(pkg) ?: return errNoSession(pkg)
                val tc = c.transportControls
                    ?: return mapOf(
                        "ok" to false,
                        "error" to "该会话不支持传输控制",
                        "not_supported" to true)
                if (tool == "music_play") tc.play() else tc.pause()
                return mapOf("ok" to true)
            }
            "music_seek" -> {
                val c = pickController(pkg) ?: return errNoSession(pkg)
                val pos = (args["position_ms"] as? Number)?.toLong()
                    ?: return mapOf(
                        "ok" to false,
                        "error" to "缺少 position_ms（毫秒）")
                val tc = c.transportControls
                    ?: return mapOf(
                        "ok" to false,
                        "error" to "该会话不支持传输控制",
                        "not_supported" to true)
                tc.seekTo(pos)
                return mapOf("ok" to true, "position_ms" to pos)
            }
            "music_queue" -> {
                val c = pickController(pkg) ?: return errNoSession(pkg)
                val q = c.queue
                if (q == null || q.isEmpty()) {
                    return mapOf(
                        "ok" to true,
                        "queue" to emptyList<Any>(),
                        "note" to "该会话未提供队列信息（部分 App 不暴露队列）")
                }
                return mapOf(
                    "ok" to true,
                    "queue" to q.map { qd ->
                        val d = qd.description
                        mapOf(
                            "id" to (qd.queueId),
                            "title" to (d?.title?.toString() ?: ""),
                            "subtitle" to (d?.subtitle?.toString() ?: "")
                        )
                    }
                )
            }
            "music_volume" -> {
                // 音量走 AudioManager（STREAM_MUSIC），不依赖媒体会话——
                // 无会话也可调节（系统媒体音量）。
                val ctx = AgnNotificationListener.instance
                if (ctx == null) {
                    return mapOf(
                        "ok" to false,
                        "error" to "通知监听服务未运行，音量调节不可用",
                        "needsPermission" to true)
                }
                @Suppress("DEPRECATION")
                val am = ctx.getSystemService(android.content.Context.AUDIO_SERVICE)
                    as android.media.AudioManager
                val set = (args["set"] as? Number)?.toInt()
                if (set == null) {
                    // 查询模式。
                    return mapOf(
                        "ok" to true,
                        "volume" to am.getStreamVolume(
                            android.media.AudioManager.STREAM_MUSIC),
                        "max" to am.getStreamMaxVolume(
                            android.media.AudioManager.STREAM_MUSIC)
                    )
                }
                val max = am.getStreamMaxVolume(
                    android.media.AudioManager.STREAM_MUSIC)
                val v = set.coerceIn(0, max)
                am.setStreamVolume(
                    android.media.AudioManager.STREAM_MUSIC,
                    v,
                    0)
                return mapOf("ok" to true, "volume" to v, "max" to max)
            }
            else -> return mapOf(
                "ok" to false,
                "error" to "未知音乐工具: $tool")
        }
    }
}