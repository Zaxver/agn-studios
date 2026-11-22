package com.zaxver.agn_app

import android.app.Activity
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// v1.4.34 · 审计 B12（第四十六批）：圈选识屏（悬浮圈选 + 局部 OCR）。
///
/// 功能：
/// - pick(timeoutMs)：在全屏半透明遮罩上让用户手绘一个矩形选区，
///   松手确认后返回 {x, y, w, h}；拖回起点（或超时/被移除）即取消。
/// - isPicking：当前是否有圈选进行中。
///
/// 前提：SYSTEM_ALERT_WINDOW 权限已授予（Settings.canDrawOverlays）。
/// 设计：与 OverlayChannel 同族（TYPE_APPLICATION_OVERLAY），但本通道
/// 只承载一次性圈选手势，不常驻；结果异步经 MethodChannel result 回调。
class ScreenPickChannel(private val activity: Activity) {

    companion object {
        private const val CHANNEL = "agn/screen_pick"
    }

    private var windowManager: WindowManager? = null
    private var pickView: View? = null
    private var pendingResult: MethodChannel.Result? = null
    private val mainHandler = android.os.Handler(activity.mainLooper)

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "isPicking" -> result.success(pickView != null)
                    "pick" -> {
                        val timeoutMs = (call.argument<Double>("timeoutMs") ?: 60000.0).toLong()
                        handlePick(result, timeoutMs)
                    }
                    "cancel" -> result.success(handleCancel())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf<String, Any>(
                    "ok" to false, "error" to (e.message ?: "unknown")))
            }
        }
    }

    /// 发起全屏圈选。result 在用户松手 / 取消 / 超时后一次性回调。
    private fun handlePick(result: MethodChannel.Result, timeoutMs: Long) {
        if (!Settings.canDrawOverlays(activity)) {
            result.success(mapOf<String, Any>(
                "ok" to false,
                "error" to "overlay_permission_not_granted",
                "hint" to "请在设置中授予悬浮窗权限（显示在其他应用上层）"))
            return
        }
        if (pickView != null || pendingResult != null) {
            // 已有圈选进行中：拒绝并发，避免回调竞态。
            result.success(mapOf<String, Any>(
                "ok" to false, "error" to "pick_in_progress"))
            return
        }
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE
        val metrics = activity.resources.displayMetrics
        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or Gravity.START

        val view = PickView(activity) { rect ->
            // 松手回调（主线程）：拆掉遮罩并回传矩形（或 null=取消）。
            mainHandler.post { finishPick(rect) }
        }
        pickView = view
        pendingResult = result
        try {
            wm.addView(view, lp)
        } catch (e: Exception) {
            pickView = null
            pendingResult = null
            result.success(mapOf<String, Any>(
                "ok" to false, "error" to (e.message ?: "unknown")))
            return
        }
        // 超时保护：超时未完成即自动取消（回调 canceled）。
        if (timeoutMs > 0) {
            mainHandler.postDelayed({ finishPick(null) }, timeoutMs)
        }
    }

    /// 统一收尾：移除遮罩 + 清回调 + 回传结果。
    private fun finishPick(rect: Rect?) {
        mainHandler.removeCallbacksAndMessages(null)
        val view = pickView
        val wm = windowManager
        if (view != null && wm != null) {
            try { wm.removeView(view) } catch (_: Exception) {}
        }
        pickView = null
        val r = pendingResult
        pendingResult = null
        if (r == null) return
        if (rect == null) {
            r.success(mapOf<String, Any>("ok" to false, "cancelled" to true))
        } else {
            r.success(mapOf<String, Any>(
                "ok" to true,
                "x" to rect.left.toDouble(),
                "y" to rect.top.toDouble(),
                "w" to rect.width().toDouble(),
                "h" to rect.height().toDouble()))
        }
    }

    private fun handleCancel(): Map<String, Any> {
        if (pickView == null) {
            return mapOf<String, Any>("ok" to false, "error" to "no_pick_in_progress")
        }
        finishPick(null)
        return mapOf<String, Any>("ok" to true)
    }

    /// 全屏遮罩 + 手绘矩形选区视图。
    private class PickView(context: Context,
                           private val onDone: (Rect?) -> Unit) : View(context) {
        private val maskPaint = Paint().apply {
            color = Color.parseColor("#66000000")
            style = Paint.Style.FILL
        }
        private val strokePaint = Paint().apply {
            color = Color.parseColor("#FF4FC3F7")
            style = Paint.Style.STROKE
            strokeWidth = 3f
        }
        private val fillPaint = Paint().apply {
            color = Color.parseColor("#334FC3F7")
            style = Paint.Style.FILL
        }
        private var startX = 0f
        private var startY = 0f
        private var curX = 0f
        private var curY = 0f
        private var dragging = false
        private var selection: RectF? = null

        override fun onTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    dragging = true
                    startX = event.x
                    startY = event.y
                    curX = event.x
                    curY = event.y
                    selection = null
                    invalidate()
                    return true
                }
                MotionEvent.ACTION_MOVE -> {
                    if (dragging) {
                        curX = event.x
                        curY = event.y
                        invalidate()
                    }
                    return true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    dragging = false
                    val rect = selection
                    if (rect != null && rect.width() >= MIN_PICK && rect.height() >= MIN_PICK) {
                        onDone(Rect(
                            rect.left.toInt(), rect.top.toInt(),
                            rect.right.toInt(), rect.bottom.toInt()))
                    } else {
                        // 拖动距离过小视为取消。
                        onDone(null)
                    }
                    return true
                }
            }
            return false
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            // 半透明遮罩
            canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), maskPaint)
            // 当前选区（拖动中实时刷新）
            if (dragging) {
                val l = minOf(startX, curX)
                val t = minOf(startY, curY)
                val r = maxOf(startX, curX)
                val b = maxOf(startY, curY)
                val sel = RectF(l, t, r, b)
                selection = sel
                canvas.drawRect(sel, fillPaint)
                canvas.drawRect(sel, strokePaint)
            }
        }

        companion object {
            private const val MIN_PICK = 12f
        }
    }
}