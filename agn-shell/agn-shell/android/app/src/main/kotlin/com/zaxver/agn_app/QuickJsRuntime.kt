package com.zaxver.agn_app

import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * v1.4.32 · QuickJS-JNI Runtime + Flutter MethodChannel 桥接。
 *
 * - 加载 libagn_quickjs_jni.so（CMake 产物）+ libquickjs.so（jniLibs 预装）
 * - native 方法声明与 quickjs_jni.c 一一对应
 * - MethodChannel 'agn/quickjs'：create / eval / destroy / evalOneShot
 * - 每次调用在独立线程执行，避免卡 Flutter UI 线程
 *
 * v3 审计报告不完整#3（第七十批）：sandbox='tools' 注入 JS 全局
 * fetch + Tools.Files（对标 Operit JsTools / RikkaHub injectFetch）。
 *
 * C 桥（quickjs_jni.c）只暴露字符串 eval，无原生回调能力，故采用
 * 「暂停异常 + 序号记忆化重放循环」协议：
 *   1) natives 注入 fetch / Tools.Files：原生调用取自身序号 seq——
 *      seq 已有结果 → 直接返回 __AGN_RES__[seq]（重放旧调用）；
 *      否则 push 进 __AGN_REQ__ 并 throw（暂停异常，请求序列完整）。
 *   2) 每轮主 eval = natives + 累积结果表 + 用户脚本（try/catch 兜住
 *      暂停异常）+ epilogue（{v,e,n,r} JSON 打包尾值/错误/新请求）。
 *   3) n>0 → Kotlin 真执行新请求（错误也返回 {ok:false,error} 不抛），
 *      结果**追加**进结果表 → 重放下一轮（旧调用幂等命中记忆化结果）。
 *   4) n=0 → 返回 v（用户错误 e 也如实回传）。同步串行代码每轮新增
 *      恰一个请求（首个未命中处暂停），MAX_ROUNDS 兜底防失控循环。
 *   5) sandbox 缺省 'pure'：零注入，与旧版逐字一致（零回归）。
 *
 * 如实边界：重放协议假设用户脚本确定性执行——Math.random()/Date.now()
 * 分支导致两轮调用序列不一致时，旧序号可能错配（固有限制，真机验收
 * 归 K4）。
 *
 * 路径安全铁律：realPath = workspace.canonicalFile + 相对路径后再
 * canonicalize，必须落在工作区根内（含 .. 分段一律拒绝，防穿越）。
 */
class QuickJsRuntime {
    companion object {
        private const val TAG = "AGN-QuickJs"
        private const val CHANNEL = "agn/quickjs"

        // v3 第七十批：tools 沙箱限额与协议常量。
        private const val MAX_WRITE_BYTES = 1024 * 1024   // 写操作单文件 ≤ 1MB
        private const val MAX_FETCH_TEXT = 256 * 1024      // fetch 响应 / 文件读取截断 256KB（字节）
        private const val TIMEOUT_MS = 10_000              // 连接 / 读超时各 10s
        private const val MAX_ROUNDS = 32                  // 回放轮数上限（防失控）

        init {
            try {
                // 先加载 libquickjs.so，再加载 JNI 桥——避免 RPATH 硬编码导致 dlopen 失败
                try {
                    System.loadLibrary("quickjs")
                    Log.i(TAG, "libquickjs.so pre-loaded")
                } catch (e: UnsatisfiedLinkError) {
                    Log.w(TAG, "libquickjs.so pre-load failed (will retry via JNI): ${e.message}")
                }
                System.loadLibrary("agn_quickjs_jni")
                Log.i(TAG, "libagn_quickjs_jni.so loaded")
            } catch (e: UnsatisfiedLinkError) {
                Log.e(TAG, "Failed to load libagn_quickjs_jni: ${e.message}")
            }
        }

        // JNI 声明（@JvmStatic 须在 companion object 内）
        @JvmStatic external fun nativeCreate(): Long
        @JvmStatic external fun nativeEval(ptr: Long, source: String): String
        @JvmStatic external fun nativeDestroy(ptr: Long)

        // Application context（MainActivity attach 时注入）。
        @Volatile var appCtx: android.content.Context? = null

        /// 原生函数 JS 定义：序号记忆化回放协议（幂等）。
        /// 每次原生调用先取自身序号 seq：seq < 已有结果数 → 直接返回
        /// __AGN_RES__[seq]（重放旧调用）；否则 push 新请求并 throw
        /// （暂停异常，本轮脚本被 userWrap 兜住，下轮处理）。
        /// 注意（如实边界）：重放协议假设用户脚本确定性执行——含
        /// Math.random()/Date.now() 分支产生不同调用序列时，旧序号可能
        /// 错配新调用（重放式注入的固有限制，真机验收归 K4）。
        private fun jsNatives(): String = """
            var __AGN_REQ__ = [];
            var __AGN_RES__ = [];
            var __AGN_SEQ__ = 0;
            function __AGN_NATIVE__(req) {
                var seq = __AGN_SEQ__++;
                if (seq < __AGN_RES__.length) {
                    return __AGN_RES__[seq];
                }
                __AGN_REQ__.push(req);
                throw 'AGN_PAUSE';
            }
            function fetch(url, options) {
                options = options || {};
                return __AGN_NATIVE__({kind: 'fetch', url: String(url),
                    method: String(options.method || 'GET'),
                    headers: (options.headers || {}),
                    body: (options.body === undefined || options.body === null)
                        ? '' : String(options.body)});
            }
            var Tools = {
                Files: {
                    read: function (path) {
                        return __AGN_NATIVE__({kind: 'files_read', path: String(path)});
                    },
                    write: function (path, content) {
                        return __AGN_NATIVE__({kind: 'files_write', path: String(path),
                            content: (content === undefined || content === null)
                                ? '' : String(content)});
                    },
                    list: function (dir) {
                        return __AGN_NATIVE__({kind: 'files_list', path: String(dir)});
                    }
                }
            };
        """.trimIndent()

        // 用户脚本包装：eval 取尾值（表达式 / 语句均正确），try/catch 兜住
        // 暂停异常与用户自身异常，保证 epilogue 总能执行并打包新请求。
        private fun userWrap(source: String): String =
            "var __AGN_USER__ = null; var __AGN_USER_ERR__ = null;\n" +
                "try { __AGN_USER__ = eval(" + encodeJsString(source) + "); }\n" +
                "catch (e) { __AGN_USER_ERR__ = String(e); }\n"

        // epilogue：尾值 / 错误 / 新请求数 / 新请求列表 一并打包 JSON。
        // eval 完成值 = 该 JSON 字符串（JS_ToString 原样返回）。
        private fun epilogue(): String =
            "try { __AGN_OUT__ = JSON.stringify({v: __AGN_USER__, " +
                "e: __AGN_USER_ERR__, n: __AGN_REQ__.length, r: __AGN_REQ__}); }\n" +
                "catch (e) { __AGN_OUT__ = JSON.stringify(" +
                "{e: 'epilogue: ' + String(e)}); }\n"

        /// 真执行一条请求。所有失败都返回 {ok:false,error}（不抛异常）。
        private fun executeRequest(req: Map<*, *>, rootDir: File): Map<String, Any?> {
            val kind = req["kind"]?.toString() ?: ""
            return try {
                when (kind) {
                    "fetch" -> doFetch(req)
                    "files_read" -> filesRead(req, rootDir)
                    "files_write" -> filesWrite(req, rootDir)
                    "files_list" -> filesList(req, rootDir)
                    else -> mapOf("ok" to false, "error" to "unknown request: $kind")
                }
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: e.javaClass.simpleName))
            }
        }

        /// fetch：HttpURLConnection 同步执行。只允许 http/https；
        /// 连接/读超时各 10s；响应文本截断 256KB；网络失败 {ok:false,error}。
        private fun doFetch(req: Map<*, *>): Map<String, Any?> {
            val url = req["url"]?.toString() ?: ""
            if (url.isEmpty()) return mapOf("ok" to false, "error" to "missing url")
            val u = try {
                URL(url)
            } catch (e: Exception) {
                return mapOf("ok" to false, "error" to "invalid url: ${e.message}")
            }
            val proto = u.protocol?.lowercase() ?: ""
            if (proto != "http" && proto != "https") {
                return mapOf("ok" to false,
                    "error" to "only http/https allowed (got: $proto)")
            }
            val method = (req["method"]?.toString() ?: "GET").uppercase()
            return try {
                val conn = u.openConnection() as HttpURLConnection
                try {
                    conn.connectTimeout = TIMEOUT_MS
                    conn.readTimeout = TIMEOUT_MS
                    conn.requestMethod = method
                    val headers = req["headers"] as? Map<*, *>
                    headers?.forEach { (k, v) ->
                        if (!k.toString().isBlank()) {
                            conn.setRequestProperty(k.toString(), v.toString())
                        }
                    }
                    val body = req["body"]?.toString() ?: ""
                    if (body.isNotEmpty() && method != "GET" && method != "HEAD") {
                        conn.doOutput = true
                        conn.outputStream.use {
                            it.write(body.toByteArray(Charsets.UTF_8))
                        }
                    }
                    val code = conn.responseCode
                    val stream = if (code in 200..399) conn.inputStream else conn.errorStream
                    // 有界读取：最多 MAX_FETCH_TEXT 字节 + 截断标记（防大响应 OOM）。
                    val text = stream?.use {
                        val buf = ByteArray(64 * 1024)
                        val sb = StringBuilder()
                        var total = 0
                        while (total < MAX_FETCH_TEXT) {
                            val r = it.read(buf, 0, minOf(buf.size, MAX_FETCH_TEXT - total))
                            if (r < 0) break
                            sb.append(String(buf, 0, r, Charsets.UTF_8))
                            total += r
                        }
                        if (total >= MAX_FETCH_TEXT) {
                            // 可能读到半个多字节序列：丢弃尾部不完整字符（保守截断）。
                            val s = sb.toString()
                            s.trimEnd(Char::isHighSurrogate) +
                                "…[truncated, ≥${total} bytes]"
                        } else {
                            sb.toString()
                        }
                    } ?: ""
                    val hdrs = mutableMapOf<String, String>()
                    var i = 1
                    while (true) {
                        val k = conn.getHeaderFieldKey(i) ?: break
                        hdrs[k.lowercase()] = conn.getHeaderField(i) ?: ""
                        i++
                    }
                    mapOf("ok" to true, "status" to code, "headers" to hdrs, "text" to text)
                } finally {
                    conn.disconnect()
                }
            } catch (e: Exception) {
                mapOf("ok" to false,
                    "error" to "${e.javaClass.simpleName}: ${e.message}")
            }
        }

        /// 路径安全：realPath 归一化（canonicalize）后必须落在工作区根内。
        /// 含 .. 分段的拒绝；空 / "." / "./" → 工作区根本身（list 根目录用，
        /// 对根 read/write 会以 is a directory / write failed 如实报错）。
        private fun safePath(rel: String, rootDir: File): File? {
            val clean = rel.trim().trimStart('/')
            val rootCanon = try {
                rootDir.canonicalPath
            } catch (e: Exception) {
                return null
            }
            if (clean.isEmpty() || clean == "." || clean == "./") return rootDir
            val segs = clean.split('/')
                .filter { it.isNotEmpty() && it != "." }
            if (segs.isEmpty()) return rootDir
            if (segs.any { it == ".." }) return null
            val f = File(rootDir, segs.joinToString("/"))
            val canon = try {
                f.canonicalPath
            } catch (e: Exception) {
                return null
            }
            return if (canon == rootCanon || canon.startsWith("$rootCanon/")) f else null
        }

        private fun filesRead(req: Map<*, *>, rootDir: File): Map<String, Any?> {
            val path = req["path"]?.toString() ?: ""
            val f = safePath(path, rootDir)
                ?: return mapOf("ok" to false,
                    "error" to "path out of workspace (denied): $path")
            return try {
                val cf = f.canonicalFile
                if (!cf.exists()) {
                    return mapOf("ok" to false, "error" to "file not found: $path")
                }
                if (cf.isDirectory) {
                    return mapOf("ok" to false, "error" to "is a directory: $path")
                }
                // 有界读取：最多 MAX_FETCH_TEXT 字节 + 截断标记（防大文件 OOM）。
                val text = cf.inputStream().use {
                    val buf = ByteArray(64 * 1024)
                    val sb = StringBuilder()
                    var total = 0
                    while (total < MAX_FETCH_TEXT) {
                        val r = it.read(buf, 0, minOf(buf.size, MAX_FETCH_TEXT - total))
                        if (r < 0) break
                        sb.append(String(buf, 0, r, Charsets.UTF_8))
                        total += r
                    }
                    if (total >= MAX_FETCH_TEXT) {
                        val s = sb.toString()
                        s.trimEnd(Char::isHighSurrogate) + "…[truncated, ≥${total} bytes]"
                    } else {
                        sb.toString()
                    }
                }
                mapOf("ok" to true, "text" to text)
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: "read failed"))
            }
        }

        private fun filesWrite(req: Map<*, *>, rootDir: File): Map<String, Any?> {
            val path = req["path"]?.toString() ?: ""
            val f = safePath(path, rootDir)
                ?: return mapOf("ok" to false,
                    "error" to "path out of workspace (denied): $path")
            val content = req["content"]?.toString() ?: ""
            val bytes = content.toByteArray(Charsets.UTF_8)
            if (bytes.size > MAX_WRITE_BYTES) {
                return mapOf("ok" to false,
                    "error" to "file too large: ${bytes.size} bytes > 1MB limit")
            }
            return try {
                val cf = f.canonicalFile
                cf.parentFile?.mkdirs()
                cf.writeBytes(bytes)
                mapOf("ok" to true, "bytes" to bytes.size)
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: "write failed"))
            }
        }

        private fun filesList(req: Map<*, *>, rootDir: File): Map<String, Any?> {
            val path = req["path"]?.toString() ?: ""
            val f = safePath(path, rootDir)
                ?: return mapOf("ok" to false,
                    "error" to "path out of workspace (denied): $path")
            return try {
                val cf = f.canonicalFile
                if (!cf.exists()) {
                    return mapOf("ok" to false, "error" to "directory not found: $path")
                }
                if (!cf.isDirectory) {
                    return mapOf("ok" to false, "error" to "not a directory: $path")
                }
                val names = cf.listFiles()
                    ?.sortedBy { it.name }
                    ?.map { it.name }
                    ?: emptyList<String>()
                mapOf("ok" to true, "files" to names)
            } catch (e: Exception) {
                mapOf("ok" to false, "error" to (e.message ?: "list failed"))
            }
        }

        // -------------------------------------------------------------------
        // 结果编码（string / bool / int / list / map 深层结构）
        // -------------------------------------------------------------------
        private fun encodeResult(r: Any?): String = when (r) {
            null -> "null"
            is String -> encodeJsString(r)
            is Boolean -> r.toString()
            is Int, is Long -> r.toString()
            is Map<*, *> -> {
                val parts = r.entries.joinToString(",") { (k, v) ->
                    "${encodeJsString(k.toString())}: ${encodeResult(v)}"
                }
                "{$parts}"
            }
            is List<*> -> {
                val parts = r.joinToString(",") { encodeResult(it) }
                "[$parts]"
            }
            else -> encodeJsString(r.toString())
        }

        /// JS 字符串转义（含引号 / 反斜杠 / 换行 / 控制字符）。
        private fun encodeJsString(s: String): String {
            val sb = StringBuilder("\"")
            for (c in s) {
                when (c) {
                    '\\' -> sb.append("\\\\")
                    '"' -> sb.append("\\\"")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> if (c.code < 32) {
                        sb.append("\\u")
                        sb.append(String.format("%04x", c.code))
                    } else {
                        sb.append(c)
                    }
                }
            }
            sb.append("\"")
            return sb.toString()
        }

        /// sandbox='tools' 的完整求值（暂停异常 + 序号记忆化重放循环）。
        /// 每轮主 eval = natives 定义 + **累积**结果表（记忆化，旧结果
        /// 按 seq 直接命中，幂等重放）+ 用户脚本（try/catch）+ epilogue。
        /// n>0 → 执行 r 里的新请求、结果**追加**进结果表 → 下一轮；
        /// n=0 → 返回 v（或 e）。__AGN_RES__ 整表重建（前缀不变），
        /// 旧调用 seq 命中旧结果、新调用 seq 越界 push 新请求。
        private fun evalWithTools(ptr: Long, source: String, rootDir: File): String {
            val results = StringBuilder("__AGN_RES__ = [\n")  // 累积结果表
            var rounds = 0
            while (true) {
                val script = jsNatives() + results.toString() + "];\n" +
                    userWrap(source) + epilogue()
                val res = nativeEval(ptr, script)
                if (res == "ERROR: JS exception") {
                    // 唯一残留异常路径：epilogue JSON.stringify 抛（e.g.
                    // 尾值循环引用）——如实报错。
                    return "ERROR: JS exception (tools sandbox)"
                }
                val o = try {
                    org.json.JSONObject(res)
                } catch (e: Exception) {
                    return res    // 非协议 JSON：原样返回（不伪造）
                }
                val n = o.optInt("n", 0)
                if (n == 0) {
                    // 完成：返回用户脚本尾值（错误也如实回传）。
                    val e = o.optString("e", "")
                    if (e.isNotEmpty()) return "ERROR: $e"
                    val v = o.opt("v")
                    return if (v == null || v == org.json.JSONObject.NULL) {
                        "null"
                    } else {
                        v.toString()
                    }
                }
                // n>0：新请求。真执行并**追加**进结果表，进入下一轮。
                rounds++
                if (rounds > MAX_ROUNDS) {
                    return "ERROR: exceeded $MAX_ROUNDS replay rounds " +
                        "(possible infinite native call loop)"
                }
                val reqs = try {
                    val arr = o.optJSONArray("r")
                    if (arr == null) emptyList<Map<*, *>>() else {
                        (0 until arr.length()).map { jsonObjectToMap(arr.getJSONObject(it)) }
                    }
                } catch (e: Exception) {
                    emptyList<Map<*, *>>()
                }
                if (reqs.size < n) {
                    // r 数组解析失败但 n>0：如实报协议错误。
                    return "ERROR: tools sandbox protocol mismatch (n=$n, got=${reqs.size})"
                }
                for (req in reqs) {
                    results.append(encodeResult(executeRequest(req, rootDir)))
                    results.append(",\n")
                }
            }
        }

        /// org.json.JSONObject 无 toMap()（那是 Kotlin 标准库的 Iterable<Pair> 扩展）→
        /// 手动展平为 Map（值取 opt，容忍 null/嵌套类型原样透传）。
        private fun jsonObjectToMap(jo: org.json.JSONObject): Map<String, Any?> {
            val m = LinkedHashMap<String, Any?>()
            val keys = jo.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                m[k] = jo.opt(k)
            }
            return m
        }

        /// 工作区根目录：args['workspace']（Dart 后端 workspaceDir 透传）；
        /// 缺省回退 context.filesDir/workspace（与后端 dataDir/workspace 同构）。
        private fun workspaceRoot(wsArg: String?): File {
            if (!wsArg.isNullOrBlank()) {
                return File(wsArg)
            }
            val ctx = appCtx
            return if (ctx != null) {
                File(ctx.filesDir, "workspace").apply { mkdirs() }
            } else {
                File("/data/local/tmp/agn-workspace").apply { mkdirs() }
            }
        }
    }

    private var ptr: Long = 0L

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "create" -> {
                    Thread {
                        try {
                            ptr = nativeCreate()
                            result.success(mapOf("ok" to (ptr != 0L), "ptr" to ptr))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "eval" -> {
                    val source = call.argument<String>("source") ?: ""
                    Thread {
                        try {
                            if (ptr == 0L) {
                                result.success(mapOf("ok" to false, "error" to "runtime not created"))
                                return@Thread
                            }
                            val res = nativeEval(ptr, source)
                            result.success(mapOf("ok" to true, "result" to res))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "destroy" -> {
                    Thread {
                        try {
                            if (ptr != 0L) {
                                nativeDestroy(ptr)
                                ptr = 0L
                            }
                            result.success(mapOf("ok" to true))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "evalOneShot" -> {
                    // 一次性：create → eval → destroy
                    val source = call.argument<String>("source") ?: ""
                    // v3 审计报告不完整#3（第七十批）：sandbox 参数。
                    // 'pure'（缺省/非法值）= 纯计算，零注入，行为与旧版逐字
                    // 一致（零回归）；'tools' = 注入 fetch + Tools.Files。
                    val sandbox = call.argument<String>("sandbox") ?: "pure"
                    val wsArg = call.argument<String>("workspace") ?: ""
                    Thread {
                        var p = 0L
                        try {
                            p = nativeCreate()
                            if (p == 0L) {
                                result.success(mapOf("ok" to false, "error" to "create failed"))
                                return@Thread
                            }
                            val res = if (sandbox == "tools") {
                                val root = workspaceRoot(wsArg)
                                if (!root.exists()) root.mkdirs()
                                evalWithTools(p, source, root)
                            } else {
                                nativeEval(p, source)
                            }
                            nativeDestroy(p)
                            result.success(mapOf("ok" to true, "result" to res))
                        } catch (e: Exception) {
                            if (p != 0L) {
                                try { nativeDestroy(p) } catch (_: Exception) {}
                            }
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }
}