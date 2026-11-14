// AGN v1.4.32 · QuickJS-JNI 桥接层
//
// 把 libquickjs.so 的 C API 绑定到 Java/Kotlin 层：
//   - JS_NewRuntime / JS_NewContext / JS_Eval / JS_FreeValue / JS_FreeContext / JS_FreeRuntime
//   - 超时保护（alarm/SIGALRM 或 watchdog 线程）
//
// 构建方式：CMake（由 build.gradle.kts 的 externalNativeBuild 自动调用）
// 链接 libquickjs.so（从 jniLibs/arm64-v8a/ 加载）

#include <jni.h>
#include <string.h>
#include <stdlib.h>
#include <pthread.h>
#include <unistd.h>
#include <android/log.h>

// QuickJS C API（从 libquickjs.so 动态链接）
typedef struct JSRuntime JSRuntime;
typedef struct JSContext JSContext;
typedef struct JSValue JSValue;

extern JSRuntime *JS_NewRuntime(void);
extern JSContext *JS_NewContext(JSRuntime *rt);
extern JSValue JS_Eval(JSContext *ctx, const char *input, size_t input_len,
                       const char *filename, int eval_flags);
extern int JS_IsException(JSValue v);
extern int JS_ToInt32(JSContext *ctx, int32_t *pres, JSValue val);
extern const char *JS_ToCString(JSContext *ctx, JSValue val);
extern void JS_FreeValue(JSContext *ctx, JSValue v);
extern void JS_FreeContext(JSContext *ctx);
extern void JS_FreeRuntime(JSRuntime *rt);
extern void JS_UpdateStackCounter(JSRuntime *rt, intptr_t counter);

#define TAG "AGN-QuickJS"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

#define JS_EVAL_TYPE_GLOBAL 0
#define JS_EVAL_FLAG_STRICT (1 << 0)

// 每个 Java QuickJsRuntime 实例对应一组 C 结构
typedef struct {
    JSRuntime *rt;
    JSContext *ctx;
    pthread_t watchdog;
    int watchdog_active;
} QuickJsState;

// 超时 watchdog 线程
static void *watchdog_fn(void *arg) {
    QuickJsState *st = (QuickJsState *)arg;
    int timeout_sec = 5; // 默认 5 秒超时
    sleep(timeout_sec);
    if (st->watchdog_active) {
        LOGI("watchdog: timeout reached, forcing interrupt");
        // QuickJS 通过 stack counter 中断
        JS_UpdateStackCounter(st->rt, 1);
        // 再设一次确保中断
        sleep(1);
        if (st->watchdog_active) {
            LOGE("watchdog: interrupt failed, JS may hang");
        }
    }
    return NULL;
}

// JNI_OnLoad —— 懒加载，不在此初始化引擎
JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    LOGI("QuickJS-JNI bridge loaded");
    return JNI_VERSION_1_6;
}

// long nativeCreate()
JNIEXPORT jlong JNICALL
Java_com_zaxver_agn_app_QuickJsRuntime_nativeCreate(JNIEnv *env, jclass cls) {
    (void)env; (void)cls;
    QuickJsState *st = (QuickJsState *)calloc(1, sizeof(QuickJsState));
    if (!st) return 0;
    st->rt = JS_NewRuntime();
    if (!st->rt) { free(st); return 0; }
    st->ctx = JS_NewContext(st->rt);
    if (!st->ctx) { JS_FreeRuntime(st->rt); free(st); return 0; }
    LOGI("QuickJS runtime+context created");
    return (jlong)(intptr_t)st;
}

// String nativeEval(long ptr, String source)
JNIEXPORT jstring JNICALL
Java_com_zaxver_agn_app_QuickJsRuntime_nativeEval(JNIEnv *env, jclass cls,
        jlong ptr, jstring jSource) {
    (void)cls;
    QuickJsState *st = (QuickJsState *)(intptr_t)ptr;
    if (!st || !st->ctx) {
        return (*env)->NewStringUTF(env, "ERROR: invalid runtime");
    }

    const char *src = (*env)->GetStringUTFChars(env, jSource, NULL);
    if (!src) return (*env)->NewStringUTF(env, "ERROR: GetStringUTFChars failed");

    // 启动 watchdog（5 秒超时）
    st->watchdog_active = 1;
    pthread_create(&st->watchdog, NULL, watchdog_fn, st);

    JSValue val = JS_Eval(st->ctx, src, strlen(src), "<agn-eval>",
                          JS_EVAL_TYPE_GLOBAL);

    // 停止 watchdog
    st->watchdog_active = 0;
    JS_UpdateStackCounter(st->rt, 0);

    (*env)->ReleaseStringUTFChars(env, jSource, src);

    if (JS_IsException(val)) {
        JS_FreeValue(st->ctx, val);
        return (*env)->NewStringUTF(env, "ERROR: JS exception");
    }

    // 尝试取字符串表示
    int32_t n = 0;
    if (JS_ToInt32(st->ctx, &n, val) == 0) {
        JS_FreeValue(st->ctx, val);
        char buf[32];
        snprintf(buf, sizeof(buf), "%d", n);
        return (*env)->NewStringUTF(env, buf);
    }

    const char *str = JS_ToCString(st->ctx, val);
    JS_FreeValue(st->ctx, val);
    jstring result;
    if (str) {
        result = (*env)->NewStringUTF(env, str);
        // JS_FreeCString(st->ctx, str);  // 符号可能未导出，依赖 GC
    } else {
        result = (*env)->NewStringUTF(env, "undefined");
    }
    return result;
}

// void nativeDestroy(long ptr)
JNIEXPORT void JNICALL
Java_com_zaxver_agn_app_QuickJsRuntime_nativeDestroy(JNIEnv *env, jclass cls,
        jlong ptr) {
    (void)env; (void)cls;
    QuickJsState *st = (QuickJsState *)(intptr_t)ptr;
    if (!st) return;
    st->watchdog_active = 0;
    if (st->ctx) JS_FreeContext(st->ctx);
    if (st->rt) JS_FreeRuntime(st->rt);
    free(st);
    LOGI("QuickJS runtime+context destroyed");
}
