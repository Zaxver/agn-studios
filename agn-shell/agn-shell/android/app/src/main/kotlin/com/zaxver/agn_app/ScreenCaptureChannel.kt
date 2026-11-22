package com.zaxver.agn_app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Base64
import android.util.DisplayMetrics
import android.util.Log
import android.view.WindowManager
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.BinaryMessenger
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/// v1.4.32 · DEV-05：MediaProjection 真实截屏。
///
/// 功能：
/// - requestPermission：发起 MediaProjection 授权请求（需 Activity result）
/// - captureScreen：截取当前屏幕，返回 base64 PNG
/// - captureScreenRLE：截取当前屏幕，返回 RLE 编码数据（交给 Rust screen.frame.rle 处理）
///
/// 前提：用户需在系统弹窗中点击「立即开始」授权屏幕录制。
class ScreenCaptureChannel(private val activity: Activity) {

    companion object {
        private const val TAG = "ScreenCaptureChannel"
        private const val CHANNEL = "agn/screen_capture"
        private const val REQUEST_CODE = 9527

        @Volatile
        private var projection: MediaProjection? = null
        @Volatile
        private var virtualDisplay: VirtualDisplay? = null
        @Volatile
        private var imageReader: ImageReader? = null
        private var callback: MediaProjection.Callback? = null
    }

    private var pendingResult: MethodChannel.Result? = null

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "requestPermission" -> {
                        pendingResult = result
                        requestProjectionPermission()
                    }
                    "isPermissionGranted" -> {
                        result.success(projection != null)
                    }
                    "captureScreen" -> {
                        Thread {
                            val r = handleCaptureScreen()
                            activity.runOnUiThread { result.success(r) }
                        }.start()
                    }
                    "captureScreenRaw" -> {
                        Thread {
                            val r = handleCaptureScreenRaw()
                            activity.runOnUiThread { result.success(r) }
                        }.start()
                    }
                    "stop" -> {
                        stopProjection()
                        result.success(true)
                    }
                    // v1.4.34 审计 B12（第四十六批）：区域截图（圈选识屏用）。
                    // x/y/w/h 为屏幕坐标；返回裁剪后 base64 PNG。
                    "captureRegion" -> {
                        val x = (call.argument<Double>("x") ?: 0.0).toInt()
                        val y = (call.argument<Double>("y") ?: 0.0).toInt()
                        val w = (call.argument<Double>("w") ?: 0.0).toInt()
                        val h = (call.argument<Double>("h") ?: 0.0).toInt()
                        Thread {
                            val r = handleCaptureRegion(x, y, w, h)
                            activity.runOnUiThread { result.success(r) }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.e(TAG, "error: ${e.message}")
                result.success(mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown")))
            }
        }
    }

    private fun requestProjectionPermission() {
        val mpm = activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                as MediaProjectionManager
        val intent = mpm.createScreenCaptureIntent()
        @Suppress("DEPRECATION")
        activity.startActivityForResult(intent, REQUEST_CODE)
    }

    /// 由 MainActivity.onActivityResult 调用
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_CODE) return
        val pr = pendingResult
        pendingResult = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pr?.success("denied")
            return
        }
        try {
            val mpm = activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
                    as MediaProjectionManager
            projection?.stop()
            val proj = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                mpm.getMediaProjection(resultCode, data)!!
            } else {
                pr?.success("unsupported")
                return
            }
            callback = object : MediaProjection.Callback() {
                override fun onStop() {
                    projection = null
                    virtualDisplay?.release()
                    virtualDisplay = null
                    imageReader?.close()
                    imageReader = null
                }
            }
            val cb = callback!!
            proj.registerCallback(cb, Handler(activity.mainLooper))
            projection = proj
            pr?.success("granted")
        } catch (e: Exception) {
            pr?.success("error:${e.message}")
        }
    }

    /// 截屏并返回 base64 PNG
    private fun handleCaptureScreen(): Map<String, Any> {
        val proj = projection
            ?: return mapOf<String, Any>("ok" to false, "error" to "not_authorized",
                "hint" to "请先调用 requestPermission 授权屏幕录制")

        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(metrics)
        val width = metrics.widthPixels
        val height = metrics.heightPixels
        val density = metrics.densityDpi

        try {
            imageReader?.close()
            val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
            imageReader = reader

            virtualDisplay?.release()
            val vd = proj.createVirtualDisplay(
                "agn_screen_capture",
                width, height, density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, null
            )
            virtualDisplay = vd

            // 等待帧就绪
            val image = waitForImage(reader, 3000)
            if (image == null) {
                return mapOf<String, Any>("ok" to false, "error" to "frame_timeout")
            }

            image.use {
                val planes = it.planes
                val buffer = planes[0].buffer
                val pixelStride = planes[0].pixelStride
                val rowStride = planes[0].rowStride
                val rowPadding = rowStride - pixelStride * width

                val bitmap = Bitmap.createBitmap(
                    width + rowPadding / pixelStride, height,
                    Bitmap.Config.ARGB_8888
                )
                bitmap.copyPixelsFromBuffer(buffer)

                // 裁掉 padding
                val cropped = if (rowPadding > 0) {
                    Bitmap.createBitmap(bitmap, 0, 0, width, height)
                } else {
                    bitmap
                }

                val baos = ByteArrayOutputStream()
                cropped.compress(Bitmap.CompressFormat.PNG, 80, baos)
                val b64 = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)

                return mapOf<String, Any>(
                    "ok" to true,
                    "b64" to b64,
                    "format" to "png",
                    "width" to width,
                    "height" to height
                )
            }
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        } finally {
            virtualDisplay?.release()
            virtualDisplay = null
        }
    }

    /// 截屏并返回原始 RGBA_8888 base64（交给 Rust screen.frame.rle 处理）
    private fun handleCaptureScreenRaw(): Map<String, Any> {
        val proj = projection
            ?: return mapOf<String, Any>("ok" to false, "error" to "not_authorized")

        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(metrics)
        val width = metrics.widthPixels
        val height = metrics.heightPixels
        val density = metrics.densityDpi

        try {
            imageReader?.close()
            val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
            imageReader = reader

            virtualDisplay?.release()
            val vd = proj.createVirtualDisplay(
                "agn_screen_capture",
                width, height, density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, null
            )
            virtualDisplay = vd

            val image = waitForImage(reader, 3000)
            if (image == null) {
                return mapOf<String, Any>("ok" to false, "error" to "frame_timeout")
            }

            image.use {
                val planes = it.planes
                val buffer = planes[0].buffer
                val pixelStride = planes[0].pixelStride
                val rowStride = planes[0].rowStride
                val rowPadding = rowStride - pixelStride * width

                // 构建无 padding 的 RGBA buffer
                val cleanBytes = ByteArray(width * height * 4)
                var srcPos = 0
                var dstPos = 0
                val rowBytes = width * pixelStride
                for (row in 0 until height) {
                    buffer.position(srcPos)
                    buffer.get(cleanBytes, dstPos, rowBytes)
                    srcPos += rowStride
                    dstPos += rowBytes
                }

                val b64 = Base64.encodeToString(cleanBytes, Base64.NO_WRAP)
                return mapOf<String, Any>(
                    "ok" to true,
                    "b64" to b64,
                    "format" to "rgba_8888",
                    "width" to width,
                    "height" to height,
                    "channels" to 4
                )
            }
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        } finally {
            virtualDisplay?.release()
            virtualDisplay = null
        }
    }

    /// v1.4.34 审计 B12（第四十六批）：截屏后裁剪指定区域并返回 base64 PNG。
    /// 复用 handleCaptureScreen 的 VirtualDisplay + ImageReader 机制。
    private fun handleCaptureRegion(x: Int, y: Int, w: Int, h: Int): Map<String, Any> {
        if (w <= 0 || h <= 0) {
            return mapOf<String, Any>("ok" to false, "error" to "invalid_region",
                "hint" to "w/h 必须为正数")
        }
        val proj = projection
            ?: return mapOf<String, Any>("ok" to false, "error" to "not_authorized",
                "hint" to "请先调用 requestPermission 授权屏幕录制")
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        @Suppress("DEPRECATION")
        wm.defaultDisplay.getRealMetrics(metrics)
        val screenW = metrics.widthPixels
        val screenH = metrics.heightPixels
        // 区域与屏幕求交（越界钳制），避免 createBitmap 越界崩溃。
        val clampedX = x.coerceIn(0, screenW - 1)
        val clampedY = y.coerceIn(0, screenH - 1)
        val clampedW = (x + w).coerceAtMost(screenW) - clampedX
        val clampedH = (y + h).coerceAtMost(screenH) - clampedY
        if (clampedW <= 0 || clampedH <= 0) {
            return mapOf<String, Any>("ok" to false, "error" to "region_out_of_screen")
        }
        try {
            imageReader?.close()
            val reader = ImageReader.newInstance(screenW, screenH, PixelFormat.RGBA_8888, 2)
            imageReader = reader
            virtualDisplay?.release()
            val vd = proj.createVirtualDisplay(
                "agn_screen_capture_region",
                screenW, screenH, metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, null
            )
            virtualDisplay = vd
            val image = waitForImage(reader, 3000)
            if (image == null) {
                return mapOf<String, Any>("ok" to false, "error" to "frame_timeout")
            }
            image.use {
                val planes = it.planes
                val buffer = planes[0].buffer
                val pixelStride = planes[0].pixelStride
                val rowStride = planes[0].rowStride
                val rowPadding = rowStride - pixelStride * screenW
                val bitmap = Bitmap.createBitmap(
                    screenW + rowPadding / pixelStride, screenH,
                    Bitmap.Config.ARGB_8888
                )
                bitmap.copyPixelsFromBuffer(buffer)
                val cropped = Bitmap.createBitmap(
                    bitmap, clampedX, clampedY, clampedW, clampedH)
                val baos = ByteArrayOutputStream()
                cropped.compress(Bitmap.CompressFormat.PNG, 90, baos)
                val b64 = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
                return mapOf<String, Any>(
                    "ok" to true,
                    "b64" to b64,
                    "format" to "png",
                    "width" to clampedW,
                    "height" to clampedH
                )
            }
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        } finally {
            virtualDisplay?.release()
            virtualDisplay = null
        }
    }

    private fun waitForImage(reader: ImageReader, timeoutMs: Long): Image? {
        val latch = CountDownLatch(1)
        var capturedImage: Image? = null
        reader.setOnImageAvailableListener({ r ->
            if (capturedImage == null) {
                capturedImage = r.acquireLatestImage()
                if (capturedImage != null) latch.countDown()
            }
        }, Handler(activity.mainLooper))

        latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        return capturedImage
    }

    private fun stopProjection() {
        projection?.stop()
        projection = null
        virtualDisplay?.release()
        virtualDisplay = null
        imageReader?.close()
        imageReader = null
    }
}