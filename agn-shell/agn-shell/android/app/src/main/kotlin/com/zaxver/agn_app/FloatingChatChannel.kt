package com.zaxver.agn_app

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.provider.Settings
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// v1.4.34 · 审计 H3（第四十一批）：悬浮聊天交互（对标 Operit FloatingChatService）。
///
/// 在既有 overlay 文本浮层（OverlayChannel，仅 show/update/dismiss）之上
/// 新增「可交互聊天浮层」：
/// - showChat(x, y, w, h, sessions)：标题栏（可拖动整窗）+ 会话选择条 +
///   消息列表（ScrollView）+ 输入框 + 发送按钮；
/// - 输入回传：发送按钮 / 软键盘 action → invokeMethod("onChatMessage",
///   {text, conversationId}) 回调 Dart 侧（走既有后端 WS 发送链路）；
/// - updateMessages(conversationId, messages)：Dart 侧推送最近消息更新列表；
/// - dismissChat / isChatShowing / canDrawOverlays（权限同 OverlayChannel）。
///
/// 真机行为归 K4 验证（构建叫停期仅代码级验证）。
class FloatingChatChannel(private val activity: Activity) {
    companion object {
        private const val CHANNEL = "agn/floating_chat"
    }

    private var windowManager: WindowManager? = null
    private var chatView: View? = null
    private var chatParams: WindowManager.LayoutParams? = null
    private var messagesBox: LinearLayout? = null
    private var scrollView: ScrollView? = null
    private var inputEdit: EditText? = null
    private var sessionBar: LinearLayout? = null
    private var currentConversationId: String? = null
    private var conversationTitles: MutableMap<String, String> = mutableMapOf()

    fun attach(messenger: BinaryMessenger) {
        this.messenger = messenger
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "isChatShowing" -> result.success(chatView != null)
                    "canDrawOverlays" ->
                        result.success(Settings.canDrawOverlays(activity))
                    "showChat" -> {
                        val x = (call.argument<Double>("x") ?: 60.0).toInt()
                        val y = (call.argument<Double>("y") ?: 120.0).toInt()
                        val w = (call.argument<Double>("w") ?: 520.0).toInt()
                        val h = (call.argument<Double>("h") ?: 640.0).toInt()
                        @Suppress("UNCHECKED_CAST")
                        val sessions = (call.argument<List<Map<String, Any>>>("sessions"))
                            ?: emptyList<Map<String, Any>>()
                        result.success(handleShowChat(x, y, w, h, sessions))
                    }
                    "updateMessages" -> {
                        val conversationId = call.argument<String>("conversationId") ?: ""
                        @Suppress("UNCHECKED_CAST")
                        val messages = (call.argument<List<Map<String, Any>>>("messages"))
                            ?: emptyList<Map<String, Any>>()
                        result.success(handleUpdateMessages(conversationId, messages))
                    }
                    "dismissChat" -> result.success(handleDismissChat())
                    "updateInput" -> {
                        // v5 审计 S-5：ASR final 文本落浮层输入框
                        //（Dart 侧识别完成后回写；append=true 追加）。
                        val text = call.argument<String>("text") ?: ""
                        val append = call.argument<Boolean>("append") ?: false
                        val input = inputEdit
                        if (input == null) {
                            result.success(mapOf("ok" to false,
                                "error" to "not_showing"))
                        } else {
                            activity.runOnUiThread {
                                if (append) {
                                    val cur = input.text.toString()
                                    input.setText(
                                        if (cur.isEmpty()) text else cur + text)
                                } else {
                                    input.setText(text)
                                }
                                input.setSelection(input.text.length)
                            }
                            result.success(mapOf("ok" to true))
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.success(mapOf<String, Any>(
                    "ok" to false, "error" to (e.message ?: "unknown")))
            }
        }
    }

    /// 构建悬浮聊天窗。sessions：[{id, title}]（Dart 侧已取最近会话）。
    private fun handleShowChat(
        x: Int, y: Int, w: Int, h: Int,
        sessions: List<Map<String, Any>>,
    ): Map<String, Any> {
        if (!Settings.canDrawOverlays(activity)) {
            return mapOf(
                "ok" to false, "error" to "overlay_permission_not_granted",
                "hint" to "请在设置中授予悬浮窗权限")
        }
        if (chatView != null) handleDismissChat()

        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE
        // 输入框需要焦点：不带 FLAG_NOT_FOCUSABLE（软键盘可用）。
        val lp = WindowManager.LayoutParams(
            w, h, type,
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT)
        lp.gravity = Gravity.TOP or Gravity.START
        lp.x = x
        lp.y = y
        chatParams = lp

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F21A1A2E"))
                cornerRadius = 18f
            }
        }

        // ===== 标题栏：拖动手柄 + 关闭按钮 =====
        val titleBar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(16, 10, 8, 10)
        }
        val titleText = TextView(activity).apply {
            text = "AGN ⚡ 悬浮聊天"
            setTextColor(Color.parseColor("#7FD4FF"))
            textSize = 15f
            typeface = Typeface.DEFAULT_BOLD
        }
        val closeBtn = TextView(activity).apply {
            text = "✕"
            setTextColor(Color.parseColor("#9AA4B2"))
            textSize = 16f
            setPadding(20, 4, 20, 4)
        }
        closeBtn.setOnClickListener { handleDismissChat() }
        titleBar.addView(titleText, LinearLayout.LayoutParams(
            0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        titleBar.addView(closeBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT))
        // 标题栏按下拖动整窗。
        titleBar.setOnTouchListener { _, ev ->
            var startX = 0; var startY = 0; var startLpX = 0; var startLpY = 0
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    startX = ev.rawX.toInt(); startY = ev.rawY.toInt()
                    startLpX = chatParams?.x ?: 0; startLpY = chatParams?.y ?: 0
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val p = chatParams ?: return@setOnTouchListener true
                    p.x = startLpX + (ev.rawX.toInt() - startX)
                    p.y = startLpY + (ev.rawY.toInt() - startY)
                    try { wm.updateViewLayout(chatView, p) } catch (_: Exception) {}
                    true
                }
                else -> false
            }
        }
        root.addView(titleBar)

        // ===== 会话选择条：最近 4 个会话切换 =====
        val bar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(12, 0, 12, 6)
        }
        conversationTitles.clear()
        sessions.take(4).forEach { s ->
            val id = (s["id"] ?: "").toString()
            val title = (s["title"] ?: "会话").toString()
            conversationTitles[id] = title
            val chip = TextView(activity).apply {
                text = if (title.length > 8) title.take(8) + "…" else title
                setTextColor(Color.WHITE)
                textSize = 12f
                setPadding(14, 6, 14, 6)
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#663A3F55"))
                    cornerRadius = 12f
                }
                setOnClickListener {
                    currentConversationId = id
                    messenger?.let { m ->
                        MethodChannel(m, CHANNEL)
                            .invokeMethod("onConversationSelected", mapOf("id" to id))
                    }
                    refreshChipStyles()
                }
            }
            bar.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                marginEnd = 8
            })
        }
        sessionBar = bar
        root.addView(bar)
        if (conversationTitles.isNotEmpty()) {
            currentConversationId = conversationTitles.keys.firstOrNull()
        }
        refreshChipStyles()

        // ===== 消息列表（ScrollView + 动态行）=====
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(16, 4, 16, 4)
        }
        messagesBox = box
        val sv = ScrollView(activity).apply { addView(box) }
        scrollView = sv
        root.addView(sv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        // ===== 输入行：输入框 + 发送按钮 =====
        val inputRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(12, 6, 12, 10)
        }
        val input = EditText(activity).apply {
            hint = "发送消息…"
            setHintTextColor(Color.parseColor("#55607080"))
            setTextColor(Color.WHITE)
            textSize = 14f
            setSingleLine(true)
            inputType = InputType.TYPE_CLASS_TEXT
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#553A3F55"))
                cornerRadius = 14f
            }
            setPadding(16, 10, 16, 10)
        }
        inputEdit = input
        // ===== v5 审计 S-5：语音按钮（按住说话 → Dart ASR 链路）=====
        // 触摸事件整体回调 Dart（onVoiceTouch action down/up/cancel），
        // Dart 侧走既有 VoiceChannel.asrStart/asrStop + partial→hint/
        // final→落框链路；识别文本填入本输入框，发送仍走发送按钮
        //（不自动发送——用户确认后再发，与主聊天页一致）。
        val voiceBtn = Button(activity).apply {
            text = "🎤"
            textSize = 15f
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#FF3A7CC8"))
                cornerRadius = 14f
            }
            setPadding(12, 4, 12, 4)
        }
        voiceBtn.setOnTouchListener { _, ev ->
            val action = when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> "down"
                MotionEvent.ACTION_UP -> "up"
                MotionEvent.ACTION_CANCEL -> "cancel"
                else -> null
            } ?: return@setOnTouchListener false
            messenger?.let { m ->
                MethodChannel(m, CHANNEL).invokeMethod("onVoiceTouch",
                    mapOf("action" to action,
                          "conversationId" to (currentConversationId ?: "")))
            }
            // down 吞掉事件（防透传成 click），up/cancel 同理由本控件消费。
            true
        }
        val sendBtn = Button(activity).apply {
            text = "发送"
            textSize = 13f
            setTextColor(Color.WHITE)
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#FF4F7CC8"))
                cornerRadius = 14f
            }
            setPadding(8, 4, 8, 4)
        }
        sendBtn.setOnClickListener { dispatchSend() }
        input.setOnEditorActionListener { _, _, _ -> dispatchSend(); true }
        inputRow.addView(input, LinearLayout.LayoutParams(
            0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { marginEnd = 8 })
        inputRow.addView(voiceBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT).apply { marginEnd = 8 })
        inputRow.addView(sendBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT))
        root.addView(inputRow)

        chatView = root
        try {
            wm.addView(root, lp)
            return mapOf("ok" to true, "x" to x, "y" to y, "w" to w, "h" to h,
                "conversationId" to (currentConversationId ?: ""))
        } catch (e: Exception) {
            return mapOf("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    private var messenger: BinaryMessenger? = null
    fun setMessenger(m: BinaryMessenger) { messenger = m }

    /// 发送按钮：把输入文本回调 Dart（走既有聊天链路发送），并清空输入框。
    private fun dispatchSend() {
        val input = inputEdit ?: return
        val text = input.text.toString().trim()
        if (text.isEmpty()) return
        val convId = currentConversationId
        val m = messenger ?: return
        MethodChannel(m, CHANNEL).invokeMethod("onChatMessage",
            mapOf("text" to text, "conversationId" to (convId ?: "")))
        input.setText("")
    }

    /// 会话 chip 高亮当前选中项。
    private fun refreshChipStyles() {
        val bar = sessionBar ?: return
        val cur = currentConversationId
        for (i in 0 until bar.childCount) {
            val chip = bar.getChildAt(i) as? TextView ?: continue
            val bg = chip.background as? GradientDrawable ?: continue
            val id = conversationTitles.entries
                .firstOrNull { it.value == chip.text.toString().removeSuffix("…") }?.key
            bg.setColor(if (id == cur && cur != null)
                Color.parseColor("#CC4F7CC8")
            else
                Color.parseColor("#663A3F55"))
        }
    }

    /// Dart 侧推送最近消息列表（更新浮层内容区）。
    private fun handleUpdateMessages(
        conversationId: String,
        messages: List<Map<String, Any>>,
    ): Map<String, Any> {
        val box = messagesBox
            ?: return mapOf("ok" to false, "error" to "not_showing")
        try {
            if (conversationId != (currentConversationId ?: "")) {
                return mapOf("ok" to true, "skipped" to true) // 非当前会话，不刷
            }
            activity.runOnUiThread {
                box.removeAllViews()
                messages.takeLast(12).forEach { m ->
                    val role = (m["role"] ?: "system").toString()
                    val content = (m["content"] ?: "").toString()
                    val isUser = role == "user"
                    val tv = TextView(activity).apply {
                        text = (if (isUser) "你: " else "AGN: ") + content
                        setTextColor(if (isUser) Color.parseColor("#BFD9FF")
                                     else Color.parseColor("#E8E8F0"))
                        textSize = 13f
                        setPadding(6, 6, 6, 6)
                    }
                    box.addView(tv, LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT))
                }
                scrollView?.post { scrollView?.fullScroll(ScrollView.FOCUS_DOWN) }
            }
            return mapOf("ok" to true)
        } catch (e: Exception) {
            return mapOf("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }

    private fun handleDismissChat(): Map<String, Any> {
        try {
            val view = chatView
            val wm = windowManager
            if (view != null && wm != null) wm.removeView(view)
            chatView = null
            chatParams = null
            messagesBox = null
            scrollView = null
            inputEdit = null
            sessionBar = null
            currentConversationId = null
            return mapOf("ok" to true)
        } catch (e: Exception) {
            return mapOf("ok" to false, "error" to (e.message ?: "unknown"))
        }
    }
}