package com.zaxver.agn_app

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.RectF
import android.util.Base64

/// v3 审计报告不完整#24（第六十八批）：本地 QR/条码扫描引擎
///（MLKit barcode-scanning，对标 RikkaHub QRCode.kt 扫码导入）。
///
/// 设计与 MlKitOcr（K3 批）完全同构——零编译期依赖全链反射：
/// - 构建未包含 barcode-scanning 依赖时只降级（qr_unavailable）
///   不编译失败；恢复构建后在 build.gradle.kts 加一行
///   implementation 即自动激活（见文件尾注释）。
/// - 挂载于 MainActivity.runBridgeTool（agn/system.bridgeTool），
///   前端 device_tool_router default 路由自动到达。
///
/// 如实边界：b64 空/图非法 → empty_image/invalid_image；无码 →
/// no_code_found（不伪造内容）；多码 → 返回全部（调用方选择）。
object MlKitQr {

    /// 类加载探测 MLKit barcode 可用性（依赖缺失返回 false 而非崩溃）。
    fun isAvailable(): Boolean {
        return try {
            Class.forName("com.google.mlkit.vision.barcode.BarcodeScanning")
            true
        } catch (_: Throwable) {
            false
        }
    }

    /// 本地扫描：b64 PNG/JPEG → 二维码/条码内容列表。
    /// 返回 {ok, codes:[{value, format, rect}], engine} 或 {ok:false, error, hint}。
    fun scan(b64: String): Map<String, Any> {
        if (b64.isEmpty()) {
            return mapOf<String, Any>("ok" to false, "error" to "empty_image")
        }
        if (!isAvailable()) {
            return mapOf<String, Any>(
                "ok" to false,
                "error" to "qr_unavailable",
                "hint" to "MLKit barcode-scanning 依赖未就绪（构建未包含）；请手动粘贴 Provider 文本导入"
            )
        }
        return try {
            val bytes = Base64.decode(b64, Base64.NO_WRAP)
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: return mapOf<String, Any>("ok" to false, "error" to "invalid_image")
            val codes = scanSync(bitmap)
            if (codes.isEmpty()) {
                mapOf<String, Any>(
                    "ok" to true,
                    "codes" to emptyList<Any>(),
                    "found" to false
                )
            } else {
                mapOf<String, Any>(
                    "ok" to true,
                    "codes" to codes,
                    "found" to true
                )
            }
        } catch (e: Exception) {
            mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    /// 全链反射调用 MLKit barcode：
    /// BarcodeScanning.getClient() → InputImage.fromBitmap() →
    /// process() → Tasks.await() → List<Barcode> → rawValue/format/boundingBox。
    private fun scanSync(bitmap: Bitmap): List<Map<String, Any>> {
        val inputImageClass = Class.forName("com.google.mlkit.vision.common.InputImage")
        val fromBitmap = inputImageClass.getMethod(
            "fromBitmap", Bitmap::class.java, Int::class.javaPrimitiveType)
        val inputImage = fromBitmap.invoke(null, bitmap, 0)
        val clientClass = Class.forName("com.google.mlkit.vision.barcode.BarcodeScanning")
        val getClient = clientClass.getMethod("getClient")
        val client = getClient.invoke(null)
        val detectorClass = Class.forName("com.google.mlkit.vision.barcode.BarcodeScanner")
        val process = detectorClass.getMethod("process", inputImageClass)
        val task = process.invoke(client, inputImage)
        // Tasks.await(task) 反射（gms tasks 库随 MLKit 传递引入）。
        val tasksClass = Class.forName("com.google.android.gms.tasks.Tasks")
        val await = tasksClass.getMethod("await",
            Class.forName("com.google.android.gms.tasks.Task"))
        val barcodes = await.invoke(null, task) as? List<*> ?: return emptyList()
        val out = mutableListOf<Map<String, Any>>()
        for (b in barcodes) {
            val value = b?.javaClass?.getMethod("getRawValue")?.invoke(b) as? String
            if (value.isNullOrEmpty()) continue
            val format = try {
                val f = b.javaClass.getMethod("getFormat").invoke(b) as? Int ?: -1
                formatName(f)
            } catch (_: Throwable) {
                "unknown"
            }
            val rect = try {
                val bb = b.javaClass.getMethod("getBoundingBox").invoke(b) as? RectF
                if (bb != null) {
                    mapOf(
                        "left" to bb.left, "top" to bb.top,
                        "right" to bb.right, "bottom" to bb.bottom
                    )
                } else null
            } catch (_: Throwable) {
                null
            }
            val item = mutableMapOf<String, Any>(
                "value" to value,
                "format" to format
            )
            if (rect != null) item["rect"] = rect
            out.add(item)
        }
        return out
    }

    /// Barcode 格式常量 → 可读名（MLKit Barcode.FORMAT_*）。
    private fun formatName(f: Int): String = when (f) {
        1 -> "QR_CODE"
        2 -> "CODE_128"
        4 -> "CODE_39"
        8 -> "CODE_93"
        16 -> "CODABAR"
        32 -> "DATA_MATRIX"
        64 -> "EAN_13"
        128 -> "EAN_8"
        256 -> "ITF"
        512 -> "PDF417"
        1024 -> "UPC_A"
        2048 -> "UPC_E"
        4096 -> "AZTEC"
        else -> "unknown($f)"
    }
}

/// ────────────────────────────────────────────────────────────
/// 激活说明（构建恢复时）：
///
/// 在 android/app/build.gradle.kts 的 dependencies 块加：
///     implementation("com.google.mlkit:barcode-scanning:17.3.0")
/// （bundled 版：模型内置，离线可用，无需 Google Play Services）
///
/// 本文件已零编译期依赖（全链反射），未加依赖时工具如实报
/// qr_unavailable 并引导手动粘贴导入；加依赖后无需改任何
/// Kotlin/Dart 代码即自动激活。