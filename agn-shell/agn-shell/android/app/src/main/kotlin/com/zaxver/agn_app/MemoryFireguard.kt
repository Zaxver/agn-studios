package com.zaxver.agn_app

import android.app.ActivityManager
import android.content.Context
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/// v4 审计 P0（第九十批）：防起火装置——内存 OOM 任务熔断。
///
/// 设计铁律（任务书原话口径）：
/// - 终止对象是终端调用或其他工具任务（后台 shell/长任务），不是会话——
///   会话保留，聊天继续；不重启 App、不动前台服务、不动 UI。
/// - 触发后按任务内存占用从大到小逐个终止：先杀最大；仍不够再杀第二个；
///   全杀完仍低内存 → 只记日志不再动作。
///
/// 内存占用说明（v5 P1-6 更新）：BackgroundShellManager.fireguardTasks 优先
/// 读子进程真实 VmRSS（/proc/<pid>/status，pid 经反射取 java.lang.Process
/// 的 pid 字段）；不可得时回退「输出日志体积 + 运行时长」代理指标
/// （MemoryFireguard.taskWeight 构造，非精确内存值）——诚实降级，不伪造 RSS。
///
/// 接线：MainActivity.onTrimMemory(level) → MemoryFireguard.onTrim(this,
/// engine, level)。杀任务后经 MethodChannel("agn/system") invokeMethod
/// ("fireguard_kill", {taskId, reason}) 通知 Flutter 侧（气泡 + 转发后端）。
object MemoryFireguard {

    // 触发门槛：RUNNING_CRITICAL（15）及以上（COMPLETE/5、UI_HIDDEN/20、
    // BACKGROUND/40、MODERATE/60、COMPLETE/80 均覆盖）；LOW_MEMORY 走
    // ActivityManager.MemoryInfo.lowMemory 双通道。
    private const val TRIM_CRITICAL = 15 // TRIM_MEMORY_RUNNING_CRITICAL
    private const val TAG = "AgnFireguard"

    /// 已杀空但内存仍紧张的记录（同一次低内存风暴内不重复刷日志）。
    /// v5 P2-1：风暴结束（isLowMemory 恢复正常）时复位——跨风暴各记一次
    /// （对照 A11yKeeper「稳定后重置」哲学），旧实现一次性置位永不清零。
    private val exhaustedLogged = AtomicBoolean(false)
    /// 风暴结束复位（firefight 每次入口在非低内存时调用）。
    fun resetExhaustedIfRecovered(context: Context) {
        try {
            if (exhaustedLogged.get() && !isLowMemory(context)) {
                exhaustedLogged.set(false)
            }
        } catch (e: Exception) { /* 观测位，绝不外抛 */ }
    }

    /** 后台 shell 任务快照（供排序与终止）。 */
    data class FireguardTaskInfo(
        val id: String,
        val command: String,
        val running: Boolean,
        /** 排序权重（代理指标，非精确内存值，见文件头说明）。 */
        val weight: Long,
    )

    /// killOrder：按权重从大到小排序（纯函数，可测；Dart 侧
    /// fireguard.dart 有行为一致的镜像实现，由 v4_batch90 单测共同覆盖）。
    fun killOrder(tasks: List<FireguardTaskInfo>): List<FireguardTaskInfo> =
        tasks.filter { it.running }
            .sortedByDescending { it.weight }

    /// 排序权重：日志体积 × 1024 + 运行秒数。
    /// 运行时长单位是秒（数值小），乘 1KB 系数把「体积字节」放在主导位，
    /// 时长作次级比较——避免秒数淹没体积差异（1 秒 ≈ 1KB，量级合理）。
    fun taskWeight(logBytes: Long, runSec: Long): Long = logBytes * 1024L + runSec

    /// 系统低内存状态（ActivityManager.MemoryInfo.lowMemory）。
    fun isLowMemory(context: Context): Boolean = try {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        info.lowMemory
    } catch (e: Exception) {
        Log.w(TAG, "memoryInfo: ${e.message}")
        false
    }

    /// MainActivity.onTrimMemory(level) 入口。level 达到 RUNNING_CRITICAL
    /// 或 MemoryInfo.lowMemory 为真 → 熔断一次。
    fun onTrim(context: Context, engine: FlutterEngine?, level: Int) {
        if (level < TRIM_CRITICAL && !isLowMemory(context)) return
        firefight(context, engine)
    }
    /// v5 P2-26：巡检入口（前台服务 30s 低频调用）。与 onTrim 同款双判据：
    /// isLowMemory 才动手（firefight 入口自查）；与事件通道并行不互斥
    ///（firefight 幂等——无活跃任务/已恢复则直接返回）。
    fun patrol(context: Context) {
        try {
            if (!isLowMemory(context)) return
            firefight(context, null)
        } catch (e: Exception) {
            Log.w(TAG, "patrol: ${e.message}")
        }
    }

    /// 熔断主流程：排序 → 逐个杀（每杀一个重新评估内存）→ 全杀完仍低
    /// 只记日志。异常全程吞掉（内存紧张时绝不能再抛/崩——铁律优先）。
    fun firefight(context: Context, engine: FlutterEngine?) {
        try {
            // v5 审计 P0-7：熔断入口必须真实低内存才动手——onTrim 里
            // level=UI_HIDDEN(20) 等高于 TRIM_CRITICAL 的回调在内存完全
            // 正常时也会触发（只是「建议回收缓存」级），此时杀掉最大任务
            // 属于无条件误杀。isLowMemory 是唯一动手判据（ActivityManager
            // 真实低内存标志，与 onTrim 双通道判定的另一半）。
            if (!isLowMemory(context)) {
                Log.i(TAG, "低内存回调但 MemoryInfo.lowMemory=false（如 UI_HIDDEN），不熔断")
                // v5 P2-1：内存正常 = 上一场风暴已结束 → 复位观测位
                //（下次风暴的 exhausted 日志照记，跨风暴不静默）。
                resetExhaustedIfRecovered(context)
                return
            }
            val alive = killOrder(BackgroundShellManager.fireguardTasks(context))
            if (alive.isEmpty()) {
                logExhausted("低内存触发，但无活跃后台任务可终止")
                return
            }
            for (t in alive) {
                val r = BackgroundShellManager.kill(context, t.id)
                if (r["ok"] == true) {
                    Log.w(TAG, "fireguard kill ${t.id}（weight=${t.weight}）")
                    notifyFlutter(engine, t.id)
                } else {
                    Log.w(TAG, "fireguard kill ${t.id} 失败: ${r["error"]}")
                }
                // 每杀一个重新评估：内存已恢复（不再低内存）→ 提前收手。
                if (!isLowMemory(context)) {
                    Log.i(TAG, "内存已恢复，停止熔断（剩余 ${alive.size} 个任务不再动）")
                    return
                }
            }
            logExhausted("全部后台任务已终止，内存仍低——只记日志不再动作")
        } catch (e: Exception) {
            // 兜底：熔断自身异常绝不外抛（onTrimMemory 里崩 = 火上浇油）。
            Log.w(TAG, "firefight: ${e.message}")
        }
    }

    /// 杀任务后通知 Flutter：agn/system 单槽 handler 分发（system_channel
    /// .dart 的 fireguard_kill 分支接收——与 sharedText 同注册表）。
    private fun notifyFlutter(engine: FlutterEngine?, taskId: String) {
        try {
            if (engine == null) return
            MethodChannel(engine.dartExecutor.binaryMessenger, "agn/system")
                .invokeMethod("fireguard_kill",
                    mapOf("type" to "fireguard_kill",
                          "taskId" to taskId, "reason" to "memory"))
        } catch (e: Exception) {
            Log.w(TAG, "notifyFlutter: ${e.message}")
        }
    }

    private fun logExhausted(msg: String) {
        if (exhaustedLogged.getAndSet(true)) return
        Log.w(TAG, msg)
    }
}
