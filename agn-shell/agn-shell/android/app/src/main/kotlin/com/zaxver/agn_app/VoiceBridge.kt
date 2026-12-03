package com.zaxver.agn_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * v4 需求清单 12-A（第九十二批）：语音 ASR/TTS 第一期——Android 系统引擎方案。
 *
 * 系统能力优先路线（对标 dsh-go 离线 ASR / Operit speech-voice / RikkaHub
 * 多 ASR+TTS 的共同思路）：零 Key 零成本，全部走系统内置引擎。
 *
 *   ASR：android.speech.SpeechRecognizer（系统内置免费，多数机型支持离线）
 *     - asrStart(lang)：开始识别；partial（onAsrPartial）+ final（onAsrFinal）
 *       两级结果事件推送回 Dart；
 *     - asrStop：结束识别等 final；asrCancel：放弃识别；
 *     - 设备无识别引擎时如实返回 unavailable（不伪造识别结果）。
 *   TTS：android.speech.tts.TextToSpeech
 *     - ttsSpeak(text, lang, rate, pitch)：语速/音调默认 1.0 预留；
 *     - 初始化回调如实上报（onTtsInit 事件），完成后推 onTtsDone；
 *     - ttsStop / ttsStatus。
 *
 * 如实边界（与 AndroidInfoChannel/BleChannel 同口径）：
 * - 每个方法独立 try/catch，失败如实返回 ok:false + error，绝不崩溃；
 * - RECORD_AUDIO 未授予 → needsPermission:true（前端走既有
 *   SystemChannel.requestAndroidPermission('microphone') 先例）；
 * - 部分机型无 TTS 数据 / 识别引擎，如实报 unavailable；
 * - Kotlin 侧改动仅代码级验证（构建叫停），真机行为归 K4 验证项。
 */
class VoiceBridge(private val context: Context) {

    private var channel: MethodChannel? = null

    // ───────── ASR：SpeechRecognizer ─────────

    private var recognizer: SpeechRecognizer? = null
    private val asrRunning = AtomicBoolean(false)

    // ───────── TTS：TextToSpeech ─────────

    private var tts: TextToSpeech? = null
    private val ttsReady = AtomicBoolean(false)
    private val ttsError = AtomicReference<String?>(null)
    // 正在朗读的 utteranceId（ttsStop/朗读完成判定用；"" = 空闲）。
    private val currentUtterance = AtomicReference<String>("")

    fun attach(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "agn/voice")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                when (call.method) {
                    "asrAvailable" -> result.success(asrAvailable())
                    "asrStart" -> {
                        val lang = args["lang"] as? String ?: "zh-CN"
                        asrStart(lang, result)
                    }
                    "asrOnce" -> {
                        val lang = args["lang"] as? String ?: "zh-CN"
                        val timeoutMs = (args["timeout_ms"] as? Number)?.toLong() ?: 15000L
                        asrOnce(lang, timeoutMs, result)
                    }
                    "asrStop" -> asrStop(result)
                    "asrCancel" -> asrCancel(result)
                    "ttsSpeak" -> {
                        val text = args["text"] as? String ?: ""
                        val lang = args["lang"] as? String ?: "zh-CN"
                        val rate = (args["rate"] as? Number)?.toFloat() ?: 1.0f
                        val pitch = (args["pitch"] as? Number)?.toFloat() ?: 1.0f
                        ttsSpeak(text, lang, rate, pitch, result)
                    }
                    "ttsStop" -> ttsStop(result)
                    "ttsStatus" -> result.success(ttsStatus())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
            }
        }
    }

    // ================= ASR =================

    private fun hasMicPermission(): Boolean =
        context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun asrAvailable(): Map<String, Any> = try {
        mapOf(
            "ok" to true,
            "available" to SpeechRecognizer.isRecognitionAvailable(context),
        )
    } catch (e: Exception) {
        mapOf("ok" to false, "error" to (e.message ?: e.toString()))
    }

    private fun pushEvent(method: String, payload: Map<String, Any?>) {
        val ch = channel ?: return
        try {
            ch.invokeMethod(method, payload)
        } catch (_: Exception) {
            // 事件推送失败不影响识别主流程（Dart 侧可能尚未挂 handler）。
        }
    }

    private fun asrStart(lang: String, result: MethodChannel.Result) {
        if (!hasMicPermission()) {
            result.success(mapOf(
                "ok" to false,
                "error" to "麦克风权限未授予（需要 RECORD_AUDIO 运行时权限）",
                "needsPermission" to true,
            ))
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(context)) {
            // 设备无识别引擎：如实返回 unavailable，不伪造识别结果。
            result.success(mapOf(
                "ok" to false,
                "error" to "本机没有语音识别引擎（可在系统设置安装/更新语音识别服务）",
                "unavailable" to true,
            ))
            return
        }
        if (!asrRunning.compareAndSet(false, true)) {
            result.success(mapOf("ok" to false, "error" to "识别已在进行中"))
            return
        }
        try {
            // SpeechRecognizer 须在主线程创建/调用（否则抛出运行时异常）。
            mainHandler().post {
                try {
                    startListeningOnMain(lang, result)
                } catch (e: Exception) {
                    asrRunning.set(false)
                    result.success(mapOf(
                        "ok" to false,
                        "error" to "识别启动失败：${e.message ?: e.toString()}",
                    ))
                }
            }
        } catch (e: Exception) {
            asrRunning.set(false)
            result.success(mapOf(
                "ok" to false,
                "error" to "识别启动失败：${e.message ?: e.toString()}",
            ))
        }
    }

    private fun mainHandler(): android.os.Handler =
        android.os.Handler(android.os.Looper.getMainLooper())

    private fun startListeningOnMain(lang: String, result: MethodChannel.Result) {
        val r = recognizer ?: SpeechRecognizer.createSpeechRecognizer(context).also {
            recognizer = it
        }
        r.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {
                pushEvent("onAsrReady", mapOf("lang" to lang))
            }

            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}

            override fun onEndOfSpeech() {
                // 说完话：等 final 结果（onResults），期间保持 running。
            }

            override fun onError(error: Int) {
                asrRunning.set(false)
                pushEvent("onAsrError", mapOf("code" to error,
                    "message" to asrErrorText(error)))
            }

            override fun onResults(results: Bundle?) {
                asrRunning.set(false)
                val list = results
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.filterNotNull().orEmpty()
                val text = list.firstOrNull() ?: ""
                pushEvent("onAsrFinal", mapOf("text" to text))
            }

            override fun onPartialResults(partialResults: Bundle?) {
                val text = partialResults
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull() ?: return
                pushEvent("onAsrPartial", mapOf("text" to text))
            }

            override fun onEvent(eventType: Int, params: Bundle?) {}
        })
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        }
        r.startListening(intent)
        result.success(mapOf("ok" to true, "lang" to lang))
    }

    private fun asrStop(result: MethodChannel.Result) {
        try {
            val r = recognizer
            if (r == null || !asrRunning.get()) {
                // 幂等：没有进行中的识别也返回 ok（final 由事件推送）。
                result.success(mapOf("ok" to true, "stopped" to false))
                return
            }
            // stopListening 也须主线程。
            mainHandler().post {
                try {
                    r.stopListening()
                } catch (_: Exception) {
                }
            }
            result.success(mapOf("ok" to true, "stopped" to true))
        } catch (e: Exception) {
            asrRunning.set(false)
            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
        }
    }

    /// Agent 工具版一次性识别：asrStart → 等 onAsrFinal（或超时）→
    /// 同步返回 {ok, text}。识别中 partial 不回传（工具调用语义：
    /// 单次调用拿最终结果；超时/错误如实返回，绝不伪造文本）。
    private fun asrOnce(lang: String, timeoutMs: Long, result: MethodChannel.Result) {
        if (!hasMicPermission()) {
            result.success(mapOf(
                "ok" to false,
                "error" to "麦克风权限未授予（需要 RECORD_AUDIO 运行时权限）",
                "needsPermission" to true,
            ))
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(context)) {
            result.success(mapOf(
                "ok" to false,
                "error" to "本机没有语音识别引擎（可在系统设置安装/更新语音识别服务）",
                "unavailable" to true,
            ))
            return
        }
        if (!asrRunning.compareAndSet(false, true)) {
            result.success(mapOf("ok" to false, "error" to "识别已在进行中"))
            return
        }
        val done = java.util.concurrent.SynchronousQueue<Map<String, Any?>>()
        try {
            mainHandler().post {
                try {
                    val r = recognizer
                        ?: SpeechRecognizer.createSpeechRecognizer(context).also {
                            recognizer = it
                        }
                    r.setRecognitionListener(object : RecognitionListener {
                        override fun onReadyForSpeech(params: Bundle?) {}
                        override fun onBeginningOfSpeech() {}
                        override fun onRmsChanged(rmsdB: Float) {}
                        override fun onBufferReceived(buffer: ByteArray?) {}
                        override fun onEndOfSpeech() {}

                        override fun onError(error: Int) {
                            asrRunning.set(false)
                            done.offer(mapOf(
                                "ok" to false,
                                "error" to "识别失败：${asrErrorText(error)}",
                                "code" to error,
                            ))
                        }

                        override fun onResults(results: Bundle?) {
                            asrRunning.set(false)
                            val list = results
                                ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                                ?.filterNotNull().orEmpty()
                            val text = list.firstOrNull() ?: ""
                            done.offer(mapOf("ok" to true, "text" to text))
                        }

                        override fun onPartialResults(partialResults: Bundle?) {}
                        override fun onEvent(eventType: Int, params: Bundle?) {}
                    })
                    val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                            RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE, lang)
                    }
                    r.startListening(intent)
                } catch (e: Exception) {
                    asrRunning.set(false)
                    done.offer(mapOf(
                        "ok" to false,
                        "error" to "识别启动失败：${e.message ?: e.toString()}",
                    ))
                }
            }
            // 阻塞等最终结果（超时兜底；MethodChannel handler 本身跑在
            // Dart executor 线程，不卡 UI）。
            val out = done.poll(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS)
            if (out == null) {
                // 超时：取消识别，如实返回。
                asrRunning.set(false)
                mainHandler().post {
                    try {
                        recognizer?.cancel()
                    } catch (_: Exception) {
                    }
                }
                result.success(mapOf("ok" to false, "error" to "识别超时（${timeoutMs}ms 内没有结果）"))
            } else {
                result.success(out)
            }
        } catch (e: Exception) {
            asrRunning.set(false)
            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
        }
    }

    private fun asrCancel(result: MethodChannel.Result) {
        try {
            val r = recognizer
            if (r != null) {
                mainHandler().post {
                    try {
                        r.cancel()
                    } catch (_: Exception) {
                    }
                }
            }
            asrRunning.set(false)
            result.success(mapOf("ok" to true))
        } catch (e: Exception) {
            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
        }
    }

    private fun asrErrorText(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_AUDIO -> "音频录制错误"
        SpeechRecognizer.ERROR_CLIENT -> "客户端错误"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "权限不足"
        SpeechRecognizer.ERROR_NETWORK -> "网络错误"
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "网络超时"
        SpeechRecognizer.ERROR_NO_MATCH -> "没有识别到语音"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "识别服务忙"
        SpeechRecognizer.ERROR_SERVER -> "服务器错误"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "没有检测到语音"
        else -> "未知错误 $code"
    }

    // ================= TTS =================

    /// speak 前置校验（不阻塞：未初始化时先返回 ok:false 由 Dart 重试）。
    private fun ttsSpeak(
        text: String,
        lang: String,
        rate: Float,
        pitch: Float,
        result: MethodChannel.Result,
    ) {
        if (text.isBlank()) {
            result.success(mapOf("ok" to false, "error" to "缺少 text（要朗读的文本）"))
            return
        }
        // TTS 须在主线程创建/调用。首次调用先初始化，成功后重入本方法。
        if (tts == null) {
            initTts(result, Runnable { ttsSpeak(text, lang, rate, pitch, result) })
            return
        }
        try {
            val t = tts
            if (t == null || !ttsReady.get()) {
                result.success(mapOf(
                    "ok" to false,
                    "error" to "TTS 未就绪：${ttsError.get() ?: "初始化未完成"}",
                    "unavailable" to true,
                ))
                return
            }
            t.language = localeOf(lang)
            // 语速/音调参数（预留，默认 1.0）。
            t.setSpeechRate(rate.coerceIn(0.1f, 3.0f))
            t.setPitch(pitch.coerceIn(0.1f, 3.0f))
            val utteranceId = "agn_voice_${System.currentTimeMillis()}"
            currentUtterance.set(utteranceId)
            val params = Bundle()
            params.putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, 1.0f)
            val r = t.speak(text, TextToSpeech.QUEUE_FLUSH, params, utteranceId)
            if (r == TextToSpeech.SUCCESS) {
                result.success(mapOf("ok" to true, "lang" to lang))
            } else {
                currentUtterance.set("")
                result.success(mapOf(
                    "ok" to false,
                    "error" to "朗读提交失败（引擎返回 $r，语言数据可能缺失）",
                ))
            }
        } catch (e: Exception) {
            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
        }
    }

    /// 首次 TTS 初始化（主线程）。onInit 回调如实上报成功/失败；
    /// 成功后重放排队的 [retry]（speak 重入），失败则直接拒绝。
    private fun initTts(result: MethodChannel.Result, retry: Runnable) {
        mainHandler().post {
            try {
                tts = TextToSpeech(context.applicationContext) { status ->
                    val ok = status == TextToSpeech.SUCCESS
                    ttsReady.set(ok)
                    if (!ok) {
                        ttsError.set("引擎初始化失败（status=$status，设备可能无 TTS 数据）")
                    }
                    // 初始化回调（成功/失败如实上报）。
                    pushEvent("onTtsInit", mapOf("ok" to ok, "error" to ttsError.get()))
                    if (ok) {
                        // v5 审计 P1-3：注册 UtteranceProgressListener——
                        // onDone/onStop/onError 推 onTtsDone 事件回 Dart
                        // （事件驱动完成检测，兑现头注释承诺，替代 2s 轮询）。
                        tts?.setOnUtteranceProgressListener(
                            object : UtteranceProgressListener() {
                                override fun onStart(utteranceId: String?) {
                                    pushEvent("onTtsStart",
                                        mapOf("utteranceId" to (utteranceId ?: "")))
                                }

                                override fun onDone(utteranceId: String?) {
                                    currentUtterance.compareAndSet(utteranceId ?: "", "")
                                    pushEvent("onTtsDone", mapOf(
                                        "utteranceId" to (utteranceId ?: ""),
                                        "reason" to "done",
                                    ))
                                }

                                override fun onStop(utteranceId: String?, interrupted: Boolean) {
                                    currentUtterance.compareAndSet(utteranceId ?: "", "")
                                    pushEvent("onTtsDone", mapOf(
                                        "utteranceId" to (utteranceId ?: ""),
                                        "reason" to "stop",
                                        "interrupted" to interrupted,
                                    ))
                                }

                                override fun onError(utteranceId: String?) {
                                    currentUtterance.compareAndSet(utteranceId ?: "", "")
                                    pushEvent("onTtsDone", mapOf(
                                        "utteranceId" to (utteranceId ?: ""),
                                        "reason" to "error",
                                    ))
                                }

                                @Deprecated("Deprecated in Java")
                                override fun onError(utteranceId: String?, errorCode: Int) {
                                    currentUtterance.compareAndSet(utteranceId ?: "", "")
                                    pushEvent("onTtsDone", mapOf(
                                        "utteranceId" to (utteranceId ?: ""),
                                        "reason" to "error",
                                        "code" to errorCode,
                                    ))
                                }
                            })
                        // 初始化成功：重放排队的 speak（Runnable 内部自行校验状态）。
                        retry.run()
                    } else {
                        result.success(mapOf(
                            "ok" to false,
                            "error" to "TTS 初始化失败：${ttsError.get()}",
                            "unavailable" to true,
                        ))
                    }
                }
            } catch (e: Exception) {
                val err = e.message ?: e.toString()
                ttsError.set(err)
                result.success(mapOf("ok" to false, "error" to "TTS 创建失败：$err"))
            }
        }
    }

    private fun localeOf(lang: String): Locale {
        val parts = lang.split('-', '_')
        return when (parts.size) {
            1 -> Locale(parts[0])
            2 -> Locale(parts[0], parts[1])
            else -> Locale(parts[0], parts[1], parts[2])
        }
    }

    private fun ttsStop(result: MethodChannel.Result) {
        try {
            val t = tts
            if (t != null) {
                mainHandler().post {
                    try {
                        t.stop()
                    } catch (_: Exception) {
                    }
                }
            }
            currentUtterance.set("")
            // 幂等：未初始化/未朗读也返回 ok。
            result.success(mapOf("ok" to true))
        } catch (e: Exception) {
            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
        }
    }

    private fun ttsStatus(): Map<String, Any> = try {
        mapOf(
            "ok" to true,
            "ready" to ttsReady.get(),
            "speaking" to (tts?.isSpeaking == true),
        )
    } catch (e: Exception) {
        mapOf("ok" to false, "error" to (e.message ?: e.toString()))
    }
}