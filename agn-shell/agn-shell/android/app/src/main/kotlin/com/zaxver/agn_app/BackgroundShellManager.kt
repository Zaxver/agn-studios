package com.zaxver.agn_app

import android.content.Context
import android.content.Intent
import android.os.Build
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * v1.4.34 审计 M3（第四十五批）：后台 Shell。
 *
 * - AI 启动长任务（编译/下载等）→ shell_background 返回 shell_id，
 *   立即返回不阻塞会话；任务在独立 Process 中跑，输出实时进环形缓冲；
 * - shell_output(shell_id) 轮询增量读（返回 running/exit 字段 + pending 字节）；
 * - shell_kill(shell_id) 终止进程；
 * - 每个活跃 shell 同时拉起 AgnForegroundService 保活（长任务切后台不被冻结）；
 *   全部结束后自动停服务。
 * - 缓冲落 filesDir/bgshells/<id>.log（进程死也能读历史）+ 内存增量游标。
 */
object BackgroundShellManager {

    data class Shell(
        val id: String,
        val command: String,
        val process: Process?,
        val startedAt: Long,
        @Volatile var finished: Boolean,
        @Volatile var exitCode: Int?,
    ) {
        /// v5 P1-6：子进程 pid（进程已退/不可得 → null）。
        val pid: Long?
            get() = try {
                // java.lang.Process 无 pid API（API 34+ 才有 Process.pid()），
                // Android 上取 pid 只能反射 processImpl.pid 字段——失败返回
                // null，fireguardTasks 回退「日志体积+时长」代理指标（诚实降级）。
                val p = process ?: return null
                val f = p.javaClass.getDeclaredField("pid")
                f.isAccessible = true
                (f.get(p) as? Int)?.toLong()
            } catch (e: Exception) { null }
        /// v5 P1-6：进程 VmRSS 字节数（/proc/<pid>/status 解析；进程已退/
        /// 读取失败/非 Android Linux 环境 → 0，调用方按 0 处理降级）。
        fun vmRss(): Long {
            val thePid = pid ?: return 0L
            return try {
                val status = java.io.File("/proc/$thePid/status").readText()
                // VmRSS:\t 123456 kB —— 找到行，取数值（kB → bytes）
                val m = Regex("VmRSS:\\s+(\\d+)").find(status) ?: return 0L
                (m.groupValues[1].toLongOrNull() ?: 0L) * 1024L
            } catch (e: Exception) { 0L }
        }
    }

    private val shells = ConcurrentHashMap<String, Shell>()
    private val counter = AtomicLong(System.currentTimeMillis())
    private const val MAX_BUFFER = 512 * 1024 // 环形缓冲 512KB（内存兜底）
    private const val MAX_LIVE = 4 // 最多 4 个并发后台 shell

    fun logFile(context: Context, id: String): File =
        File(File(context.filesDir, "bgshells").apply { mkdirs() }, "$id.log")

    fun start(context: Context, command: String, workdir: String?): Map<String, Any> {
        if (command.isBlank()) return mapOf("ok" to false, "error" to "缺少 command")
        if (shells.size >= MAX_LIVE) {
            return mapOf("ok" to false,
                "error" to "后台 shell 已达上限 $MAX_LIVE，先 shell_kill 清理")
        }
        val id = "bsh-${counter.incrementAndGet()}"
        return try {
            val pb = ProcessBuilder("sh", "-c", command)
            if (!workdir.isNullOrBlank()) {
                val d = File(workdir)
                if (d.isDirectory) pb.directory(d)
            }
            pb.redirectErrorStream(true)
            val p = pb.start()
            val shell = Shell(id, command, p, System.currentTimeMillis(), false, null)
            shells[id] = shell
            // 输出泵：读进程 stdout（环形缓冲 + 落盘）
            val log = logFile(context, id)
            Thread {
                try {
                    java.io.PrintWriter(java.io.FileWriter(log, true)).use { w ->
                        val buf = ByteArray(8192)
                        while (true) {
                            val n = p.inputStream.read(buf)
                            if (n < 0) break
                            if (n > 0) {
                                w.print(String(buf, 0, n, Charsets.UTF_8))
                                w.flush()
                            }
                        }
                    }
                } catch (e: Exception) {
                    android.util.Log.w("AgnBGS", "pump $id: ${e.message}")
                } finally {
                    shell.exitCode = try { p.waitFor() } catch (e: Exception) { -1 }
                    shell.finished = true
                    // 缓冲裁剪（磁盘文件也控制大小）
                    try {
                        if (log.length() > MAX_BUFFER) trimFile(log, MAX_BUFFER.toLong())
                    } catch (e: Exception) { /* 裁剪失败不影响 */ }
                    maybeStopService(context)
                }
            }.start()
            // 前台服务保活（有活跃 shell 才拉起）
            try {
                val i = Intent(context, AgnForegroundService::class.java)
                    .setAction("com.zaxver.agn_app.fgservice.START")
                    .putExtra("title", "后台任务运行中")
                if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i)
                else context.startService(i)
            } catch (e: Exception) { /* 保活失败：任务照跑（仅少一层保命） */ }
            mapOf("ok" to true, "id" to id)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "启动失败: ${e.message}")
        }
    }

    /** v1.4.34 审计 C1 部分（第五十一批）：向 shell 的 stdin 写入一行（交互式会话：repl/持续会话逐行喂入）。 */
    fun input(id: String, text: String): Map<String, Any> {
        val s = shells[id] ?: return mapOf("ok" to false, "error" to "未知 shell_id: $id")
        if (s.finished) return mapOf("ok" to false, "error" to "shell 已结束（exitCode=${s.exitCode ?: -1}）")
        val p = s.process ?: return mapOf("ok" to false, "error" to "进程不可用")
        return try {
            val out = p.outputStream  // Kotlin Process API：outputStream = 子进程 stdin
            out.write((text + "\n").toByteArray(Charsets.UTF_8))
            out.flush()
            mapOf("ok" to true)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "stdin 写入失败: ${e.message}")
        }
    }

    /** 读增量输出（自上次游标以来的新字节；返回是否仍在运行）。 */
    fun output(context: Context, id: String, cursor: Long?): Map<String, Any> {
        val s = shells[id] ?: return mapOf("ok" to false, "error" to "未知 shell_id: $id")
        val log = logFile(context, id)
        return try {
            val size = log.length()
            val cur = cursor ?: 0L
            if (cur >= size) {
                mapOf("ok" to true, "id" to id, "output" to "",
                    "cursor" to size, "running" to !s.finished,
                    "exit" to (s.exitCode ?: -1))
            } else {
                java.io.RandomAccessFile(log, "r").use { raf ->
                    raf.seek(cur)
                    val len = (size - cur).toInt()
                    val buf = ByteArray(len)
                    raf.readFully(buf)
                    mapOf("ok" to true, "id" to id,
                        "output" to String(buf, Charsets.UTF_8),
                        "cursor" to size, "running" to !s.finished,
                        "exit" to (s.exitCode ?: -1))
                }
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "读取失败: ${e.message}")
        }
    }

    fun kill(context: Context, id: String): Map<String, Any> {
        val s = shells[id] ?: return mapOf("ok" to false, "error" to "未知 shell_id: $id")
        return try {
            s.process?.destroy()
            mapOf("ok" to true, "id" to id, "killed" to true)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "终止失败: ${e.message}")
        } finally {
            maybeStopService(context)
        }
    }

    fun list(): Map<String, Any> = mapOf("ok" to true,
        "shells" to shells.entries.map { e ->
            mapOf("id" to e.key, "command" to e.value.command,
                "running" to !e.value.finished,
                "exit" to (e.value.exitCode ?: -1))
        })

    /// v4 审计 P0（第九十批）：防起火装置——内存 OOM 任务熔断的
    /// 任务快照（MemoryFireguard.killOrder 按权重排序后逐个终止）。
    /// v5 P1-6：优先读子进程真实 VmRSS（/proc/<pid>/status）——真实 RSS
    /// 可得时以 RSS 为主，不可得（进程已退/反射失败/无 /proc）回退
    /// 「日志体积 + 运行时长」代理指标（MemoryFireguard.taskWeight）。
    fun fireguardTasks(context: Context): List<MemoryFireguard.FireguardTaskInfo> {
        val now = System.currentTimeMillis()
        return shells.values
            .filter { !it.finished }
            .map { s ->
                val rss = s.vmRss()
                MemoryFireguard.FireguardTaskInfo(
                    id = s.id,
                    command = s.command,
                    running = !s.finished,
                    // RSS 可得（>0）→ 直接用真实内存值（RSS 主导）；
                    // 不可得 → 旧代理权重（诚实降级，不伪造 RSS）。
                    weight = if (rss > 0) rss else MemoryFireguard.taskWeight(
                        logSize(context, s.id), (now - s.startedAt) / 1000L),
                )
            }
    }

    /// 日志文件当前字节数（文件缺失/异常返回 0；logFile 是纯路径构造）。
    private fun logSize(context: Context, id: String): Long = try {
        val f = logFile(context, id)
        if (f.isFile) f.length() else 0L
    } catch (e: Exception) { 0L }

    /** 全部 shell 结束（或被杀）→ 停前台服务。 */
    private fun maybeStopService(context: Context) {
        if (shells.values.any { !it.finished }) return
        try {
            context.stopService(Intent(context, AgnForegroundService::class.java))
        } catch (e: Exception) { /* no-op */ }
    }

    private fun trimFile(f: File, max: Long) {
        // 保留尾部 max 字节（头尾切割，保最新输出）
        val all = f.readBytes()
        if (all.size <= max) return
        f.writeBytes(all.copyOfRange(all.size - max.toInt(), all.size))
    }
}