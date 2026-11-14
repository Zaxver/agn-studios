/* Minimal QuickJS type definitions for JNI bridge.
 * Only defines what quickjs_jni.c needs to compile.
 * The actual implementations are in libquickjs.so (jniLibs). */
#ifndef QUICKJS_H
#define QUICKJS_H

#include <stdint.h>

/* QuickJS JSValue: tag + value union (64-bit).
 * This matches the layout used by QuickJS when JS_NAN_BOXING is not defined. */
typedef struct JSValue {
    int64_t tag;
    union {
        int32_t int32;
        double float64;
        void *ptr;
    } u;
} JSValue;

typedef struct JSRuntime JSRuntime;
typedef struct JSContext JSContext;

/* Function declarations (implemented in libquickjs.so) */
JSRuntime *JS_NewRuntime(void);
JSContext *JS_NewContext(JSRuntime *rt);
JSValue JS_Eval(JSContext *ctx, const char *input, size_t input_len,
                const char *filename, int eval_flags);
int JS_ToInt32(JSContext *ctx, int32_t *pres, JSValue val);
const char *JS_ToCString(JSContext *ctx, JSValue val);
void JS_FreeValue(JSContext *ctx, JSValue v);
void JS_FreeContext(JSContext *ctx);
void JS_FreeRuntime(JSRuntime *rt);

#define JS_TAG_EXCEPTION 6
static inline int JS_IsException(JSValue v) { return v.tag == JS_TAG_EXCEPTION; }

#define JS_EVAL_TYPE_GLOBAL 0
#define JS_EVAL_FLAG_STRICT (1 << 0)

#endif /* QUICKJS_H */
