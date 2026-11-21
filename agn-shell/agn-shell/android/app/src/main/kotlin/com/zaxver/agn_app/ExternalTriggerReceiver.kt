// v1.4.34 · 审计 I1：外部触发接收器（Tasker / Intent / 开机广播）。
//
// 三种入口：
//  1. BOOT_COMPLETED —— 开机自启触发（需要 RECEIVE_BOOT_COMPLETED 权限）；
//  2. com.zaxver.agn_app.EXTERNAL_TRIGGER —— 自定义 action，Tasker / am /
//     其它 App 可显式 Intent 触发（exported=true，extras：trigger_id /
//     title / body 透传）；
//  3. QuickBOOT 类广播（QUICKBOOT_POWERSON / htc 等 OEM 变体）。
//
// 行为：收到广播 → 若 app 进程存活且 Flutter engine 可用，经
// MethodChannel "agn/external_trigger" 通知 Dart 侧（Dart 再调后端
// REST 落收件箱）；否则记录到静态待处理队列（MainActivity 恢复前台时
// 补交，绝不静默丢触发）。日志全部走 Log.i（AGN_I1 tag）便于 adb 排查。
package com.zaxver.agn_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

object ExternalTriggerBus {
    /// 进程内存态待处理队列（receiver 命中但 Flutter engine 未就绪时暂存）。
    /// 上限 50 条防溢出；MainActivity/engine 就绪后逐条补交。
    @Volatile var pending: MutableList<Map<String, String>> = mutableListOf()
        private set

    /// Flutter engine 就绪时注册的通道（由 ExternalTriggerChannel 挂载）。
    @Volatile var channel: MethodChannel? = null

    fun enqueue(map: Map<String, String>) {
        synchronized(pending) {
            if (pending.size >= 50) pending.removeAt(0)
            pending.add(map)
        }
    }

    /// engine 就绪后冲刷待处理队列（返回成功派发的条数）。
    fun flush(engineChannel: MethodChannel?): Int {
        val ch = engineChannel ?: return 0
        val snapshot: List<Map<String, String>>
        synchronized(pending) {
            if (pending.isEmpty()) return 0
            snapshot = ArrayList(pending)
            pending.clear()
        }
        for (m in snapshot) {
            try {
                ch.invokeMethod("external_trigger", m)
            } catch (e: Exception) {
                Log.w("AGN_I1", "flush 派发失败，回队: ${m["trigger_id"]} ${e.message}")
                synchronized(pending) { pending.add(m) }
            }
        }
        return snapshot.size
    }
}

class ExternalTriggerReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_EXTERNAL = "com.zaxver.agn_app.EXTERNAL_TRIGGER"
        const val ACTION_BOOT = Intent.ACTION_BOOT_COMPLETED
        /// OEM 快速启动变体（部分设备开机不走标准 BOOT_COMPLETED）。
        private val BOOT_VARIANTS = setOf(
            "android.intent.action.QUICKBOOT_POWERSON",
            "com.htc.intent.action.QUICKBOOT_POWERSON",
        )
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val source = when {
            action == ACTION_EXTERNAL -> "external"
            action == ACTION_BOOT -> "boot"
            BOOT_VARIANTS.contains(action) -> "boot_variant"
            else -> return
        }
        val triggerId = intent.getStringExtra("trigger_id")
            ?: "${source}-${System.currentTimeMillis()}"
        val title = intent.getStringExtra("title")
            ?: if (source == "boot") "开机触发" else "外部触发"
        val body = intent.getStringExtra("body")
            ?: intent.getStringExtra("message")
            ?: if (source == "boot") "设备开机完成（BOOT_COMPLETED）" else "外部 Intent 触发"

        val payload = mapOf(
            "trigger_id" to triggerId,
            "source" to source,
            "title" to title,
            "body" to body,
            "at" to java.time.Instant.now().toString(),
        )
        Log.i("AGN_I1", "收到外部触发 source=$source id=$triggerId")

        // 1. engine 存活 → 直接派发到 Dart。
        val ch = ExternalTriggerBus.channel
        if (ch != null) {
            try {
                ch.invokeMethod("external_trigger", payload)
                Log.i("AGN_I1", "已派发到 Dart（engine 存活）")
                return
            } catch (e: Exception) {
                Log.w("AGN_I1", "Dart 派发失败，转入待处理队列: ${e.message}")
            }
        }
        // 2. engine 未就绪 → 暂存 + 拉起 MainActivity 补交（开机场景）。
        ExternalTriggerBus.enqueue(payload)
        if (source == "boot" || source == "boot_variant") {
            try {
                val launch = Intent(context, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    putExtra("external_trigger_boot", true)
                }
                context.startActivity(launch)
                Log.i("AGN_I1", "开机触发已拉起 MainActivity 补交")
            } catch (e: Exception) {
                Log.w("AGN_I1", "拉起 MainActivity 失败（后台限制），" +
                    "触发保留在待处理队列（${ExternalTriggerBus.pending.size} 条）: ${e.message}")
            }
        }
    }
}

/// Flutter 侧挂载工具：engine 就绪时由 MainActivity 调用。
object ExternalTriggerChannel {
    fun attach(engine: FlutterEngine) {
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "agn/external_trigger")
        ExternalTriggerBus.channel = ch
        // 冲刷历史待处理（开机场景 receiver 先于 engine 命中）。
        val n = ExternalTriggerBus.flush(ch)
        if (n > 0) Log.i("AGN_I1", "补交待处理触发 $n 条")
    }
}