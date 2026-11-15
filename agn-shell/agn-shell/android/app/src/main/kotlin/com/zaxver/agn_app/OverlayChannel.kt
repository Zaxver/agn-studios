package com.zaxver.agn_app

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Build
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// v1.4.32 · DEV-05：真实悬浮窗。
///
/// 功能：
/// - show(text, x, y, w, h)：在指定位置显示悬浮文字
/// - update(text)：更新悬浮窗内容
/// - dismiss()：移除悬浮窗
/// - isShowing：当前是否显示中
///
/// 前提：SYSTEM_ALERT_WINDOW 权限已授予（appops set allow）。
class OverlayChannel(private val activity: Activity) {

    companion object {
        private const val CHANNEL = "agn/overlay"
    }

    private var windowManager: WindowManager? = null
    private var overlayView: View? = null
    private var params: WindowManager.LayoutParams? = null

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "isShowing" -> result.success(overlayView != null)
                    "canDrawOverlays" -> result.success(Settings.canDrawOverlays(activity))
                    "show" -> {
                        val text = call.argument<String>("text") ?: ""
                        val x = (call.argument<Double>("x") ?: 100.0).toInt()
                        val y = (call.argument<Double>("y") ?: 100.0).toInt()
                        val w = (call.argument<Double>("w") ?: 400.0).toInt()
                        val h = (call.argument<Double>("h") ?: 120.0).toInt()
                        result.success(handleShow(text, x, y, w, h))
                    }
                    "update" -> {
                        val text = call.argument<String>("text") ?: ""
                        result.success(handleUpdate(text))
                    }
                    "dismiss" -> {
                        result.success(handleDismiss())
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown")))
            }
        }
    }

    private fun handleShow(text: String, x: Int, y: Int, w: Int, h: Int): Map<String, Any> {
        if (!Settings.canDrawOverlays(activity)) {
            return mapOf<String, Any>("ok" to false, "error" to "overlay_permission_not_granted",
                "hint" to "请在设置中授予悬浮窗权限")
        }
        if (overlayView != null) {
            handleDismiss()
        }

        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm

        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

        val lp = WindowManager.LayoutParams(
            w, h,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or Gravity.START
        lp.x = x
        lp.y = y
        params = lp

        // 构建简单文字视图
        val container = FrameLayout(activity)
        val tv = TextView(activity)
        tv.text = text
        tv.setTextColor(Color.WHITE)
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        tv.setPadding(16, 12, 16, 12)
        tv.setBackgroundColor(Color.parseColor("#CC1A1A2E"))

        val params = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        )
        container.addView(tv, params)
        overlayView = container

        try {
            wm.addView(container, lp)
            return mapOf<String, Any>("ok" to true, "x" to x, "y" to y, "w" to w, "h" to h)
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    private fun handleUpdate(text: String): Map<String, Any> {
        val view = overlayView
            ?: return mapOf<String, Any>("ok" to false, "error" to "not_showing")
        try {
            val tv = (view as? FrameLayout)?.getChildAt(0) as? TextView
            tv?.text = text
            return mapOf<String, Any>("ok" to true)
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    private fun handleDismiss(): Map<String, Any> {
        try {
            val view = overlayView
            val wm = windowManager
            if (view != null && wm != null) {
                wm.removeView(view)
            }
            overlayView = null
            params = null
            return mapOf<String, Any>("ok" to true)
        } catch (e: Exception) {
            return mapOf<String, Any>("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }
}