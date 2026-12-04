package com.zaxver.agn_app

import android.app.Application
import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * v1.4.34 审计 I5（第四十二批）：崩溃自愈（JVM 层）。
 *
 * - 进程内所有未捕获异常（Flutter 之外的 Kotlin/Java 层）统一捕获，
 *   堆栈原子写入 filesDir/crash/（先写 .tmp 再 rename，任何时刻目标
 *   文件都是完整版或不存在），滚动保留最近 10 个。
 * - 捕获后**不吞**：委托原 defaultHandler 让系统正常终止进程（保持
 *   系统崩溃统计/ANR 上报一致，也避免吞异常导致进程带伤运行）。
 * - Flutter/Dart 层的崩溃由 main.dart 的 CrashGuard（runZonedGuarded +
 *   FlutterError.onError + ErrorWidget.builder 降级）处理，经
 *   CrashChannel 上报本目录；Kotlin 层仅负责「本进程自身」的兜底。
 */
class AgnApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            try {
                writeCrashFile(this, t.name, e)
            } catch (ignored: Exception) {
                // 崩溃写入自身失败则放弃（不能在崩溃路径上再抛）
            }
            previous?.uncaughtException(t, e)
        }
    }

    // ---------------- v5 审计 P0-6：低内存事件全生命周期覆盖 ----------------
    // MainActivity.onTrimMemory 只在 Activity 存活期间回调；切后台/Activity
    // 被销毁后系统只回调 Application/前台服务——后台低内存事件收不到，
    // 熔断在最需要的场景失效。Application 层转发补齐这一缺口。
    // engine 传 null：后台态 Flutter 引擎可能未挂载（Application 回调时
    // Activity 已销毁），notifyFlutter 对 null 安全跳过，Kotlin 侧终止
    // 依然完成（与 Activity 层路径同款语义）。
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        try {
            MemoryFireguard.onTrim(this, null, level)
        } catch (e: Exception) { /* 熔断链自身异常绝不外抛 */ }
    }

    @Deprecated("Deprecated in Java")
    override fun onLowMemory() {
        super.onLowMemory()
        // 兜底通道：部分 ROM 不回调 onTrimMemory(LOW_MEMORY) 而只回调这里。
        try {
            MemoryFireguard.firefight(this, null)
        } catch (e: Exception) { /* 同上 */ }
    }

    companion object {
        const val CRASH_DIR = "crash"
        const val MAX_CRASH_FILES = 10

        /** 崩溃报告格式：头 + 堆栈（原子写：tmp → rename）。 */
        fun writeCrashFile(context: Context, threadName: String, throwable: Throwable) {
            writeRawCrash(context, threadName,
                android.util.Log.getStackTraceString(throwable))
        }

        /** Dart 层崩溃上报落盘（同一目录/格式；stack 为原始文本）。 */
        fun writeRawCrash(context: Context, threadName: String, stack: String) {
            val dir = File(context.filesDir, CRASH_DIR).apply { mkdirs() }
            val ts = SimpleDateFormat("yyyyMMdd_HHmmss_SSS", Locale.US).format(Date())
            val version = try {
                context.packageManager.getPackageInfo(context.packageName, 0).versionName
            } catch (e: Exception) {
                "unknown"
            }
            val body = buildString {
                appendLine("time=$ts")
                appendLine("thread=$threadName")
                appendLine("process=${android.os.Process.myPid()}")
                appendLine("version=$version")
                appendLine("---- stacktrace ----")
                appendLine(stack)
            }
            val target = File(dir, "crash_$ts.log")
            val tmp = File(dir, "crash_$ts.log.tmp")
            tmp.writeText(body)
            tmp.renameTo(target)
            trimOldFiles(dir)
        }

        /** 滚动保留最近 [MAX_CRASH_FILES] 个（按文件名时间戳排序删除更旧的）。 */
        private fun trimOldFiles(dir: File) {
            val files = dir.listFiles { f -> f.name.startsWith("crash_") }
                ?.sortedBy { it.name } ?: return
            if (files.size <= MAX_CRASH_FILES) return
            files.dropLast(MAX_CRASH_FILES).forEach { it.delete() }
        }
    }
}
