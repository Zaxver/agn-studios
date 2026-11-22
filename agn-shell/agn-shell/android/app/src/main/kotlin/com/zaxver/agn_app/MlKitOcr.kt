package com.zaxver.agn_app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64

/// v1.4.34 · 审计 K3（第四十七批）：本地 OCR 引擎（MLKit text recognition）。
///
/// 与 ocr_image（视觉模型 OCR）的关系：
/// - ocr_local 零网络、零 Key、速度快（亚秒级），适合扫描件/截图快速转录；
/// - 视觉模型 OCR 理解力强（表格→Markdown、排版还原）。
/// 工具链在 ocr_image 不可用（无视觉模型/Key 用尽）时自动回退 ocr_local。
///
/// 设计（构建叫停期约束下的零编译期依赖方案）：
/// - **全链反射**——本文件零编译期 MLKit/gms import，构建未包含依赖时
///   只降级（mlkit_unavailable）不编译失败；恢复构建后在
///   build.gradle.kts 加一行 implementation 即可激活（见文件尾注释）。
/// - 挂载于 MainActivity.runBridgeTool（agn/system.bridgeTool，与 M3/I6
///   同族），前端 device_tool_router default 路由自动到达。
object MlKitOcr {
    /// 类加载探测 MLKit 可用性（依赖缺失返回 false 而非崩溃）。
    fun isAvailable(): Boolean {
        return try {
            Class.forName("com.google.mlkit.vision.text.TextRecognition")
            true
        } catch (_: Throwable) {
            false
        }
    }

    /// 本地识别：b64 PNG/JPEG → 文本。
    /// 返回 {ok, text, engine} 或 {ok:false, error, hint}。
    fun recognize(b64: String): Map<String, Any> {
        if (b64.isEmpty()) {
            return mapOf<String, Any>("ok" to false, "error" to "empty_image")
        }
        if (!isAvailable()) {
            return mapOf<String, Any>(
                "ok" to false,
                "error" to "mlkit_unavailable",
                "hint" to "MLKit text-recognition 依赖未就绪（构建未包含）；请改用 ocr_image（视觉模型 OCR）"
            )
        }
        return try {
            val bytes = Base64.decode(b64, Base64.NO_WRAP)
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: return mapOf<String, Any>("ok" to false, "error" to "invalid_image")
            val text = recognizeSync(bitmap)
            mapOf<String, Any>(
                "ok" to true,
                "text" to text,
                "engine" to "mlkit_local"
            )
        } catch (e: Exception) {
            mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    /// 全链反射调用 MLKit：
    /// TextRecognition.getClient() → InputImage.fromBitmap() →
    /// process() → Tasks.await() → Text.getText()
    private fun recognizeSync(bitmap: Bitmap): String {
        val inputImageClass = Class.forName("com.google.mlkit.vision.common.InputImage")
        val fromBitmap = inputImageClass.getMethod(
            "fromBitmap", Bitmap::class.java, Int::class.javaPrimitiveType)
        val inputImage = fromBitmap.invoke(null, bitmap, 0)

        val clientClass = Class.forName("com.google.mlkit.vision.text.TextRecognition")
        val getClient = clientClass.getMethod("getClient")
        val client = getClient.invoke(null)

        val textRecognizerClass = Class.forName("com.google.mlkit.vision.text.TextRecognizer")
        val process = textRecognizerClass.getMethod("process", inputImageClass)
        val task = process.invoke(client, inputImage)

        // Tasks.await(task) 反射（gms tasks 库随 MLKit 传递引入）
        val tasksClass = Class.forName("com.google.android.gms.tasks.Tasks")
        val await = tasksClass.getMethod("await",
            Class.forName("com.google.android.gms.tasks.Task"))
        val textObj = await.invoke(null, task)
        val getText = textObj.javaClass.getMethod("getText")
        return (getText.invoke(textObj) as? String) ?: ""
    }
}

/// ────────────────────────────────────────────────────────────
/// 激活说明（构建恢复时）：
///
/// 在 android/app/build.gradle.kts 的 dependencies 块加：
///     implementation("com.google.mlkit:text-recognition:16.0.0")
/// （bundled 版：拉丁文模型内置，离线可用，无需 Google Play Services）
///
/// 本文件已零编译期依赖（全链反射），未加依赖时工具如实报
/// mlkit_unavailable 并引导改用 ocr_image；加依赖后无需改任何
/// Kotlin/Dart 代码即自动激活。
/// ────────────────────────────────────────────────────────────