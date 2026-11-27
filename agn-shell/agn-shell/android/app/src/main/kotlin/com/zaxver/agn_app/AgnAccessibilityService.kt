package com.zaxver.agn_app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import io.flutter.plugin.common.MethodChannel

/// v1.4.32 · DEV-05：真实无障碍服务。
///
/// 功能：
/// - getFlatTree：读取系统真实节点树，扁平化为 JSON 列表
/// - clickAt(x, y)：找到坐标处的可点击节点并执行 ACTION_CLICK
/// - clickByText(text)：找到文本匹配的节点并点击
/// - performScroll(direction)：在当前窗口执行滚动
/// - globalAction(action)：执行 GLOBAL_ACTION_BACK / HOME / RECENTS 等
/// - gestureClick(x, y) / gestureSwipe(x1,y1,x2,y2,duration)：精确手势注入
///
/// 前提：用户需在「设置 → 无障碍」中手动开启本服务。
class AgnAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        private var instance: AgnAccessibilityService? = null
        val isConnected: Boolean get() = instance != null
        fun getInstance(): AgnAccessibilityService? = instance
        private const val CHANNEL = "agn/a11y"

        // v3 审计报告 7.6（第七十四批）：应用名单精细权限——
        // 前台 App 三态策略表（Dart 侧经 setAppPolicies 推送，包名 → 策略）：
        //   "block"  = 不碰（ui_* 操作一律拒绝）
        //   "confirm"= 每一步都确认（73 批确认协议接入前的过渡态：
        //              当前版本如实拒绝并提示需要人工确认）
        //   "allow"  = 照常（缺省，未配置包名同此）
        private val appPolicies = mutableMapOf<String, String>()

        /// 策略门：每次 ui_* 操作前调用。返回 null = 放行；
        /// 返回 map = 拦截结果（直接作为操作结果返回）。
        private fun policyGate(): Map<String, Any>? {
            if (appPolicies.isEmpty()) return null
            val pkg = try {
                instance?.rootInActiveWindow?.packageName?.toString()
            } catch (_: Throwable) {
                null
            } ?: return null
            val policy = appPolicies[pkg] ?: return null
            return when (policy) {
                "block" -> mapOf(
                    "ok" to false,
                    "error" to "blocked_by_policy",
                    "package" to pkg,
                    "hint" to "该应用已设置为「不碰」"
                )
                "confirm" -> mapOf(
                    "ok" to false,
                    "error" to "confirm_required",
                    "package" to pkg,
                    "hint" to "该应用已设置为「每一步都确认」，当前版本请人工操作"
                )
                else -> null
            }
        }

        /// 注册 MethodChannel（由 MainActivity.configureFlutterEngine 调用）
        fun attach(messenger: io.flutter.plugin.common.BinaryMessenger) {
            MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
                val svc = instance
                if (svc == null) {
                    result.success(mapOf(
                        "ok" to false,
                        "error" to "accessibility_service_not_connected",
                        "hint" to "请在设置 → 无障碍中开启 AGN 服务"
                    ))
                    return@setMethodCallHandler
                }
                try {
                    when (call.method) {
                        // v3 审计报告 7.6（第七十四批）：setAppPolicies——
                        // Dart 侧推送策略表 {包名: "block"|"confirm"|"allow"}。
                        "setAppPolicies" -> {
                            val policies = call.argument<Map<String, Any>>("policies") ?: emptyMap()
                            appPolicies.clear()
                            for ((k, v) in policies) {
                                appPolicies[k] = v.toString()
                            }
                            result.success(mapOf("ok" to true, "count" to appPolicies.size))
                        }
                        else -> {
                            // 策略门：ui_* 操作统一先过门（block/confirm 拦截，
                            // allow 或未配置放行到原处理分支）。
                            val gated = policyGate()
                            if (gated != null) {
                                result.success(gated)
                                return@setMethodCallHandler
                            }
                            when (call.method) {
                                "getFlatTree" -> result.success(svc.handleGetFlatTree())
                                "clickAt" -> {
                                    val x = (call.argument<Double>("x") ?: 0.0).toInt()
                                    val y = (call.argument<Double>("y") ?: 0.0).toInt()
                                    result.success(svc.handleClickAt(x, y))
                                }
                                "clickByText" -> {
                                    val text = call.argument<String>("text") ?: ""
                                    val partial = call.argument<Boolean>("partial") ?: false
                                    result.success(svc.handleClickByText(text, partial))
                                }
                                "performScroll" -> {
                                    val dir = call.argument<String>("direction") ?: "down"
                                    result.success(svc.handleScroll(dir))
                                }
                                "globalAction" -> {
                                    val action = (call.argument<Int>("action") ?: 1)
                                    result.success(svc.handleGlobalAction(action))
                                }
                                "gestureClick" -> {
                                    val x = (call.argument<Double>("x") ?: 0.0)
                                    val y = (call.argument<Double>("y") ?: 0.0)
                                    result.success(svc.handleGestureClick(x, y))
                                }
                                "gestureSwipe" -> {
                                    val x1 = (call.argument<Double>("x1") ?: 0.0)
                                    val y1 = (call.argument<Double>("y1") ?: 0.0)
                                    val x2 = (call.argument<Double>("x2") ?: 0.0)
                                    val y2 = (call.argument<Double>("y2") ?: 0.0)
                                    val dur = (call.argument<Long>("duration") ?: 300L)
                                    result.success(svc.handleGestureSwipe(x1, y1, x2, y2, dur))
                                }
                                "isConnected" -> result.success(true)
                                else -> result.notImplemented()
                            }
                        }
                    }
                } catch (e: Exception) {
                    result.success(mapOf("ok" to false, "error" to e.message))
                }
            }
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // 本版不处理事件流，只提供按需查询/操作接口
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    // ==================== 实现 ====================

    /// 扁平化当前活动窗口的节点树
    private fun handleGetFlatTree(): Map<String, Any> {
        val root = rootInActiveWindow ?: return mapOf(
            "ok" to false, "error" to "no_active_window",
            "nodes" to emptyList<Map<String, Any>>(),
            "count" to 0
        )
        val nodes = mutableListOf<Map<String, Any>>()
        flattenNode(root, 0, 0, nodes)
        return mapOf(
            "ok" to true,
            "nodes" to nodes,
            "count" to nodes.size,
            "max_depth" to (nodes.maxOfOrNull { it["depth"] as Int } ?: 0),
            "clickable_count" to nodes.count { it["clickable"] as Boolean },
            "text_count" to nodes.count { (it["text"] as String).isNotEmpty() }
        )
    }

    private fun flattenNode(
        node: AccessibilityNodeInfo,
        depth: Int,
        index: Int,
        out: MutableList<Map<String, Any>>
    ) {
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        val text = node.text?.toString() ?: ""
        val desc = node.contentDescription?.toString() ?: ""
        val className = node.className?.toString() ?: ""
        val viewId = node.viewIdResourceName ?: ""
        val entry = mapOf<String, Any>(
            "text" to text,
            "desc" to desc,
            "class" to className,
            "id" to viewId,
            "clickable" to node.isClickable,
            "bounds" to listOf(bounds.left, bounds.top, bounds.right, bounds.bottom),
            "depth" to depth,
            "index" to index
        )
        out.add(entry)

        val childCount = node.childCount
        for (i in 0 until childCount) {
            val child = node.getChild(i) ?: continue
            flattenNode(child, depth + 1, i, out)
        }
    }

    /// 在坐标 (x,y) 处找到可点击节点并执行点击
    private fun handleClickAt(x: Int, y: Int): Map<String, Any> {
        val root = rootInActiveWindow ?: return mapOf("ok" to false, "error" to "no_active_window")
        val target = findClickableAt(root, x, y)
        if (target == null) {
            return mapOf("ok" to false, "error" to "no_clickable_node_at", "x" to x, "y" to y)
        }
        val clicked = target.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        return mapOf(
            "ok" to clicked,
            "target_text" to (target.text?.toString() ?: ""),
            "target_class" to (target.className?.toString() ?: "")
        )
    }

    private fun findClickableAt(root: AccessibilityNodeInfo, x: Int, y: Int): AccessibilityNodeInfo? {
        val bounds = Rect()
        var best: AccessibilityNodeInfo? = null
        var bestArea = Int.MAX_VALUE
        findClickableAtRecursive(root, x, y, bounds, { node, area ->
            if (area < bestArea) {
                bestArea = area
                best = node
            }
        })
        return best
    }

    private fun findClickableAtRecursive(
        node: AccessibilityNodeInfo,
        x: Int,
        y: Int,
        bounds: Rect,
        onMatch: (AccessibilityNodeInfo, Int) -> Unit
    ) {
        node.getBoundsInScreen(bounds)
        if (bounds.contains(x, y) && node.isClickable) {
            val area = bounds.width() * bounds.height()
            onMatch(node, area)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            findClickableAtRecursive(child, x, y, bounds, onMatch)
        }
    }

    /// 按文本查找并点击
    private fun handleClickByText(text: String, partial: Boolean): Map<String, Any> {
        if (text.isEmpty()) return mapOf("ok" to false, "error" to "empty_text")
        val root = rootInActiveWindow ?: return mapOf("ok" to false, "error" to "no_active_window")
        val target = findNodeByText(root, text, partial)
        if (target == null) {
            return mapOf("ok" to false, "error" to "node_not_found", "text" to text)
        }
        // 如果节点本身不可点击，尝试找父节点
        var clickTarget = target
        if (!clickTarget.isClickable) {
            var parent = clickTarget.parent
            while (parent != null && !parent.isClickable) {
                parent = parent.parent
            }
            if (parent != null) clickTarget = parent
        }
        val clicked = clickTarget.performAction(AccessibilityNodeInfo.ACTION_CLICK)
        return mapOf(
            "ok" to clicked,
            "target_text" to (target.text?.toString() ?: ""),
            "click_target_class" to (clickTarget.className?.toString() ?: "")
        )
    }

    private fun findNodeByText(
        node: AccessibilityNodeInfo,
        text: String,
        partial: Boolean
    ): AccessibilityNodeInfo? {
        val nodeText = node.text?.toString() ?: ""
        val nodeDesc = node.contentDescription?.toString() ?: ""
        val matches = if (partial) {
            nodeText.contains(text, ignoreCase = true) ||
                nodeDesc.contains(text, ignoreCase = true)
        } else {
            nodeText.equals(text, ignoreCase = true) ||
                nodeDesc.equals(text, ignoreCase = true)
        }
        if (matches) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val result = findNodeByText(child, text, partial)
            if (result != null) return result
        }
        return null
    }

    /// 滚动
    private fun handleScroll(direction: String): Map<String, Any> {
        val root = rootInActiveWindow ?: return mapOf("ok" to false, "error" to "no_active_window")
        val scrollable = findScrollable(root)
        if (scrollable == null) {
            return mapOf("ok" to false, "error" to "no_scrollable_node")
        }
        val action = when (direction) {
            "up" -> AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            "down" -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            "left" -> AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            "right" -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            else -> AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
        }
        val ok = scrollable.performAction(action)
        return mapOf("ok" to ok, "direction" to direction)
    }

    private fun findScrollable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isScrollable) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val result = findScrollable(child)
            if (result != null) return result
        }
        return null
    }

    /// 全局动作
    private fun handleGlobalAction(action: Int): Map<String, Any> {
        val globalAction = when (action) {
            1 -> GLOBAL_ACTION_BACK
            2 -> GLOBAL_ACTION_HOME
            3 -> GLOBAL_ACTION_RECENTS
            4 -> GLOBAL_ACTION_NOTIFICATIONS
            5 -> GLOBAL_ACTION_QUICK_SETTINGS
            6 -> GLOBAL_ACTION_POWER_DIALOG
            7 -> GLOBAL_ACTION_TAKE_SCREENSHOT
            8 -> GLOBAL_ACTION_LOCK_SCREEN
            9 -> GLOBAL_ACTION_RECENTS  // toggle split screen
            10 -> GLOBAL_ACTION_DPAD_UP
            11 -> GLOBAL_ACTION_DPAD_DOWN
            12 -> GLOBAL_ACTION_DPAD_LEFT
            13 -> GLOBAL_ACTION_DPAD_RIGHT
            14 -> GLOBAL_ACTION_DPAD_CENTER
            else -> GLOBAL_ACTION_BACK
        }
        val ok = performGlobalAction(globalAction)
        return mapOf("ok" to ok, "action" to action)
    }

    /// 精确手势点击（API 24+）
    private fun handleGestureClick(x: Double, y: Double): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            return mapOf("ok" to false, "error" to "requires_api_24")
        }
        val path = Path()
        path.moveTo(x.toFloat(), y.toFloat())
        val stroke = GestureDescription.StrokeDescription(path, 0, 50)
        val gesture = GestureDescription.Builder()
            .addStroke(stroke)
            .build()
        val ok = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(gesture: GestureDescription?) {}
            override fun onCancelled(gesture: GestureDescription?) {}
        }, null)
        return mapOf("ok" to ok, "x" to x, "y" to y)
    }

    /// 精确手势滑动
    private fun handleGestureSwipe(
        x1: Double, y1: Double,
        x2: Double, y2: Double,
        duration: Long
    ): Map<String, Any> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
            return mapOf("ok" to false, "error" to "requires_api_24")
        }
        val path = Path()
        path.moveTo(x1.toFloat(), y1.toFloat())
        path.lineTo(x2.toFloat(), y2.toFloat())
        val stroke = GestureDescription.StrokeDescription(path, 0, duration)
        val gesture = GestureDescription.Builder()
            .addStroke(stroke)
            .build()
        val ok = dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(gesture: GestureDescription?) {}
            override fun onCancelled(gesture: GestureDescription?) {}
        }, null)
        return mapOf("ok" to ok)
    }
}
