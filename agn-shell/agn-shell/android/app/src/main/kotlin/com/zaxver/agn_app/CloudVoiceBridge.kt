package com.zaxver.agn_app

import android.content.Context
import android.media.AudioManager
import android.media.MediaPlayer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * v5 审计 P0-4：云语音 Provider 执行层（Kotlin 侧）。
 *
 * Dart 配置层（lib/services/voice_providers.dart）负责注册表、请求构造
 * 与响应解析；本类负责 HTTP TTS 的真实执行：POST 拿二进制音频 →
 * 落盘 cacheDir/cloud_tts → MediaPlayer 播放（与 QuickJsRuntime.doFetch
 * 的 HttpURLConnection 先例同源），完成/出错事件推回 Dart。
 *
 * 分层决策：云 ASR 的 WS 推流（DashScope realtime / Volcengine sauc）
 * 由 Dart 侧 voice_service 直连（dart:io WebSocket），Kotlin 不重复
 * 实现（避免双实现漂移）；AudioRecord 采集也已在 Dart 侧
 * flutter_sound/stream 链路存在时优先复用。本类只做 Kotlin 不可
 * 替代的部分：音频文件播放 + HTTP 音频下载（主线程隔离，线程池外
 * 唯一新线程仅 TTS 下载，超时 10s/30s，32MB 封顶）。
 *
 * 如实边界（与 VoiceBridge/AndroidInfoChannel 同口径）：
 * - 每个方法独立 try/catch，失败如实返回 ok:false + error，绝不崩溃；
 * - 事件推送失败不影响主流程（Dart 侧可能尚未挂 handler）；
 * - Kotlin 侧改动仅代码级验证（构建叫停期），真机行为归 K4 验证。
 */
class CloudVoiceBridge(private val context: Context) {
    private var channel: MethodChannel? = null
    private var player: MediaPlayer? = null
    private val playingId = AtomicReference<String>("")
    private val playing = AtomicBoolean(false)

    fun attach(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "agn/cloud_voice")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                when (call.method) {
                    "cloudTtsFetch" -> {
                        val url = args["url"] as? String ?: ""
                        val body = args["body"] as? String ?: ""
                        val headers = args["headers"] as? Map<*, *> ?: emptyMap<Any, Any>()
                        cloudTtsFetch(url, body, headers, result)
                    }
                    "cloudTtsPlay" -> {
                        val path = args["path"] as? String ?: ""
                        cloudTtsPlay(path, result)
                    }
                    "cloudTtsStop" -> cloudTtsStop(result)
                    "cloudTtsStatus" -> cloudTtsStatus(result)
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }
    }

    /// HTTP TTS（OpenAI /audio/speech、Qwen SpeechSynthesizer、MiniMax
    /// t2a_v2 三家共用的二进制响应通道）。后台线程同步 POST；响应 32MB
    /// 封顶（宁可截断报错也不 OOM）；错误响应体前 300 字节如实透传。
    private fun cloudTtsFetch(
        url: String,
        body: String,
        headers: Map<*, *>,
        result: MethodChannel.Result,
    ) {
        if (url.isBlank()) {
            result.success(mapOf("ok" to false, "error" to "missing url"))
            return
        }
        Thread {
            try {
                val u = URL(url)
                val proto = u.protocol?.lowercase() ?: ""
                if (proto != "http" && proto != "https") {
                    result.success(mapOf("ok" to false,
                        "error" to "only http/https allowed (got: $proto)"))
                    return@Thread
                }
                val conn = u.openConnection() as HttpURLConnection
                try {
                    conn.connectTimeout = 10_000
                    conn.readTimeout = 30_000
                    conn.requestMethod = "POST"
                    conn.doOutput = true
                    headers.forEach { (k, v) ->
                        if (!k.toString().isBlank()) {
                            conn.setRequestProperty(k.toString(), v.toString())
                        }
                    }
                    conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                    val code = conn.responseCode
                    val stream = if (code in 200..399) conn.inputStream else conn.errorStream
                    val bytes = stream?.use {
                        val buf = ByteArray(64 * 1024)
                        val sink = ByteArrayOutputStream()
                        var total = 0
                        while (total < MAX_AUDIO_BYTES) {
                            val r = it.read(buf)
                            if (r < 0) break
                            sink.write(buf, 0, r)
                            total += r
                        }
                        if (total >= MAX_AUDIO_BYTES) {
                            null
                        } else {
                            sink.toByteArray()
                        }
                    }
                    if (code !in 200..399) {
                        val errText = String(bytes ?: ByteArray(0), Charsets.UTF_8)
                        result.success(mapOf("ok" to false,
                            "error" to "HTTP $code: ${errText.take(300)}"))
                        return@Thread
                    }
                    if (bytes == null) {
                        result.success(mapOf("ok" to false,
                            "error" to "audio too large (>= ${MAX_AUDIO_BYTES / 1024 / 1024}MB)"))
                        return@Thread
                    }
                    if (bytes.isEmpty()) {
                        result.success(mapOf("ok" to false, "error" to "empty audio response"))
                        return@Thread
                    }
                    // 音频落盘 cacheDir/cloud_tts（MediaPlayer 需要文件路径）。
                    val dir = java.io.File(context.cacheDir, "cloud_tts")
                    dir.mkdirs()
                    val f = java.io.File(dir, "tts_${System.currentTimeMillis()}.bin")
                    f.outputStream().use { it.write(bytes) }
                    result.success(mapOf("ok" to true,
                        "path" to f.absolutePath, "bytes" to bytes.size))
                    return@Thread
                } finally {
                    conn.disconnect()
                }
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }.apply {
            isDaemon = true
        }.start()
    }

    /// MediaPlayer 播放云端音频文件（主线程创建/启动）。
    private fun cloudTtsPlay(path: String, result: MethodChannel.Result) {
        if (path.isBlank()) {
            result.success(mapOf("ok" to false, "error" to "missing path"))
            return
        }
        mainHandler().post {
            try {
                stopPlayerQuietly()
                val p = MediaPlayer()
                p.setDataSource(path)
                p.setAudioStreamType(AudioManager.STREAM_MUSIC)
                val id = "cloud_${System.currentTimeMillis()}"
                p.setOnCompletionListener {
                    if (playingId.compareAndSet(id, "")) {
                        playing.set(false)
                        pushEvent("onCloudTtsDone",
                            mapOf("id" to id, "reason" to "done"))
                    }
                }
                p.setOnErrorListener { _, what, extra ->
                    if (playingId.compareAndSet(id, "")) {
                        playing.set(false)
                        pushEvent("onCloudTtsDone",
                            mapOf("id" to id, "reason" to "error",
                                "what" to what, "extra" to extra))
                    }
                    true
                }
                p.prepare()
                p.start()
                player = p
                playingId.set(id)
                playing.set(true)
                result.success(mapOf("ok" to true, "id" to id))
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }
    }

    /// 停止播放（幂等：未初始化/未播放也返回 ok）。
    private fun cloudTtsStop(result: MethodChannel.Result) {
        mainHandler().post { stopPlayerQuietly() }
        result.success(mapOf("ok" to true))
    }

    private fun cloudTtsStatus(result: MethodChannel.Result) {
        result.success(mapOf(
            "ok" to true,
            "playing" to playing.get(),
            "id" to playingId.get(),
        ))
    }

    private fun stopPlayerQuietly() {
        try {
            val p = player
            if (p != null) {
                playingId.set("")
                playing.set(false)
                try {
                    p.stop()
                } catch (_: Exception) {
                }
                p.release()
            }
        } catch (_: Exception) {
        } finally {
            player = null
        }
    }

    private fun pushEvent(method: String, payload: Map<String, Any?>) {
        val ch = channel ?: return
        try {
            ch.invokeMethod(method, payload)
        } catch (_: Exception) {
            // 事件推送失败不影响主流程（Dart 侧可能尚未挂 handler）。
        }
    }

    private fun mainHandler(): android.os.Handler =
        android.os.Handler(android.os.Looper.getMainLooper())

    companion object {
        private const val MAX_AUDIO_BYTES = 32 * 1024 * 1024
    }
}
