#include <jni.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "quickjs.h"

#define HOST_JNI(name) Java_github_realtvop_aonsoku_sdk_quickjs_QuickJSHost_##name

typedef struct PendingModule {
    JSValue promise;
    struct PendingModule *next;
} PendingModule;

typedef struct {
    JSRuntime *runtime;
    JSContext *context;
    PendingModule *modules;
    // JNI locals live only for the current entry on the engine worker.
    JNIEnv *env;
    jobject owner;
    jmethodID post_frame;
    jmethodID frame_failure;
    jmethodID set_timer;
    jmethodID clear_timer;
    jmethodID random_bytes;
    jmethodID log;
} Host;

static jstring java_string(JNIEnv *env, JSContext *ctx, JSValueConst value) {
    size_t length;
    const uint16_t *chars = JS_ToCStringLenUTF16(ctx, &length, value);
    if (!chars) return NULL;
    jstring result = (*env)->NewString(env, chars, (jsize)length);
    JS_FreeCStringUTF16(ctx, chars);
    return result;
}

static JSValue callback_result(Host *host) {
    JNIEnv *env = host->env;
    if (!(*env)->ExceptionCheck(env)) return JS_UNDEFINED;
    (*env)->ExceptionClear(env);
    return JS_ThrowInternalError(host->context, "QuickJS host callback failed");
}

static void report_frame_failure(Host *host) {
    JNIEnv *env = host->env;
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    (*env)->CallVoidMethod(env, host->owner, host->frame_failure);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
}

static JSValue post_frame(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    if (argc < 1 || !JS_IsString(argv[0])) {
        return JS_ThrowTypeError(ctx, "Expected a UTF-8 frame string");
    }
    Host *host = JS_GetContextOpaque(ctx);
    JNIEnv *env = host->env;
    jstring frame = java_string(env, ctx, argv[0]);
    if (!frame) {
        report_frame_failure(host);
        return JS_ThrowInternalError(ctx, "Could not copy QuickJS frame");
    }
    (*env)->CallVoidMethod(env, host->owner, host->post_frame, frame);
    (*env)->DeleteLocalRef(env, frame);
    if ((*env)->ExceptionCheck(env)) {
        report_frame_failure(host);
        return JS_ThrowInternalError(ctx, "QuickJS frame callback failed");
    }
    return JS_UNDEFINED;
}

static JSValue set_timer(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    if (argc < 2) return JS_ThrowTypeError(ctx, "Expected timer ID and delay");
    double id, delay;
    if (JS_ToFloat64(ctx, &id, argv[0]) || JS_ToFloat64(ctx, &delay, argv[1])) return JS_EXCEPTION;
    if (!isfinite(id) || !isfinite(delay)) return JS_ThrowTypeError(ctx, "Invalid timer ID or delay");
    Host *host = JS_GetContextOpaque(ctx);
    (*host->env)->CallVoidMethod(host->env, host->owner, host->set_timer, id, delay);
    return callback_result(host);
}

static JSValue clear_timer(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_ThrowTypeError(ctx, "Expected timer ID");
    double id;
    if (JS_ToFloat64(ctx, &id, argv[0])) return JS_EXCEPTION;
    Host *host = JS_GetContextOpaque(ctx);
    (*host->env)->CallVoidMethod(host->env, host->owner, host->clear_timer, id);
    return callback_result(host);
}

static JSValue now_ms(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time) != 0) {
        return JS_ThrowInternalError(ctx, "Could not read the monotonic clock");
    }
    return JS_NewFloat64(ctx, (double)time.tv_sec * 1000 + (double)time.tv_nsec / 1000000);
}

static JSValue random_bytes(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_ThrowTypeError(ctx, "Expected random byte count");
    double length;
    if (JS_ToFloat64(ctx, &length, argv[0])) return JS_EXCEPTION;
    if (!(length >= 0 && length <= 65536 && trunc(length) == length)) {
        return JS_ThrowTypeError(ctx, "Invalid random byte count");
    }
    static const uint8_t empty = 0;
    if (length == 0) return JS_NewUint8ArrayCopy(ctx, &empty, 0);

    Host *host = JS_GetContextOpaque(ctx);
    JNIEnv *env = host->env;
    jbyteArray array = (*env)->CallObjectMethod(env, host->owner, host->random_bytes, (jint)length);
    if (!array) {
        (*env)->ExceptionClear(env);
        return JS_ThrowInternalError(ctx, "Could not generate random bytes");
    }
    jbyte *bytes = (*env)->GetByteArrayElements(env, array, NULL);
    JSValue result;
    if (bytes) {
        result = JS_NewUint8ArrayCopy(ctx, (const uint8_t *)bytes, (size_t)length);
        (*env)->ReleaseByteArrayElements(env, array, bytes, JNI_ABORT);
    } else {
        (*env)->ExceptionClear(env);
        result = JS_ThrowOutOfMemory(ctx);
    }
    (*env)->DeleteLocalRef(env, array);
    return result;
}

static JSValue host_log(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv) {
    if (argc < 3) return JS_ThrowTypeError(ctx, "Expected log level, source and message");
    int32_t level;
    if (JS_ToInt32(ctx, &level, argv[0])) return JS_EXCEPTION;
    Host *host = JS_GetContextOpaque(ctx);
    JNIEnv *env = host->env;
    jstring source = java_string(env, ctx, argv[1]);
    jstring message = source ? java_string(env, ctx, argv[2]) : NULL;
    if (message) (*env)->CallVoidMethod(env, host->owner, host->log, (jint)level, source, message);
    (*env)->DeleteLocalRef(env, source);
    (*env)->DeleteLocalRef(env, message);
    JSValue result = callback_result(host);
    return !message && !JS_IsException(result) ? JS_EXCEPTION : result;
}

static int install_hooks(JSContext *ctx) {
    static const struct {
        const char *name;
        int argc;
        JSCFunction *function;
    } hooks[] = {
        {"__host_post_frame", 1, post_frame},
        {"__host_set_timer", 2, set_timer},
        {"__host_clear_timer", 1, clear_timer},
        {"__host_now_ms", 0, now_ms},
        {"__host_random_bytes", 1, random_bytes},
        {"__host_log", 3, host_log},
    };
    JSValue global = JS_GetGlobalObject(ctx);
    int status = 0;
    for (size_t i = 0; i < sizeof(hooks) / sizeof(*hooks); i++) {
        JSValue function = JS_NewCFunction(ctx, hooks[i].function, hooks[i].name, hooks[i].argc);
        if (JS_IsException(function) || JS_SetPropertyStr(ctx, global, hooks[i].name, function) < 0) {
            status = -1;
            break;
        }
    }
    JS_FreeValue(ctx, global);
    return status;
}

static jstring describe(JNIEnv *env, JSContext *ctx, JSValueConst error) {
    size_t message_length = 0, stack_length = 0;
    const uint16_t *message = JS_ToCStringLenUTF16(ctx, &message_length, error);
    JSValue stack = JS_IsObject(error) ? JS_GetPropertyStr(ctx, error, "stack") : JS_UNDEFINED;
    const uint16_t *stack_text = JS_IsString(stack) ? JS_ToCStringLenUTF16(ctx, &stack_length, stack) : NULL;
    jstring result = NULL;
    if (message && stack_text && stack_length) {
        size_t length = message_length + 1 + stack_length;
        uint16_t *text = malloc(length * sizeof(*text));
        if (text) {
            memcpy(text, message, message_length * sizeof(*text));
            text[message_length] = '\n';
            memcpy(text + message_length + 1, stack_text, stack_length * sizeof(*text));
            result = (*env)->NewString(env, text, (jsize)length);
            free(text);
        }
    }
    if (!result && !(*env)->ExceptionCheck(env)) {
        result = message ? (*env)->NewString(env, message, (jsize)message_length)
                         : (*env)->NewStringUTF(env, "QuickJS exception");
    }
    if (stack_text) JS_FreeCStringUTF16(ctx, stack_text);
    if (message) JS_FreeCStringUTF16(ctx, message);
    JS_FreeValue(ctx, stack);
    if (JS_HasException(ctx)) JS_FreeValue(ctx, JS_GetException(ctx));
    return result;
}

static jstring take_exception(JNIEnv *env, JSContext *ctx) {
    JSValue exception = JS_GetException(ctx);
    jstring result = describe(env, ctx, exception);
    JS_FreeValue(ctx, exception);
    return result;
}

static jstring module_rejection(Host *host, JSValueConst promise) {
    JS_PromiseMarkAsHandled(host->context, promise);
    JSValue reason = JS_PromiseResult(host->context, promise);
    jstring result = describe(host->env, host->context, reason);
    JS_FreeValue(host->context, reason);
    return result;
}

static void log_error(Host *host, const char *source, jstring error) {
    if (!error) return;
    JNIEnv *env = host->env;
    jstring label = (*env)->NewStringUTF(env, source);
    if (label) (*env)->CallVoidMethod(env, host->owner, host->log, (jint)3, label, error);
    (*env)->DeleteLocalRef(env, label);
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, error);
}

static jstring finish_entry(Host *host, JSValue value, int is_module, int *failed) {
    JSContext *ctx = host->context;
    JNIEnv *env = host->env;
    int exception = JS_IsException(value);
    if (failed) *failed = exception;
    jstring error = exception ? take_exception(env, ctx) : NULL;
    jstring job_error = NULL;
    JSContext *job_context = NULL;
    int status;
    while ((status = JS_ExecutePendingJob(host->runtime, &job_context)) != 0) {
        if (status < 0) {
            if (failed) *failed = 1;
            jstring next = take_exception(env, job_context ? job_context : ctx);
            if (job_error) log_error(host, "QuickJS microtask", next);
            else job_error = next;
        }
    }

    if (is_module && !JS_IsException(value)) {
        JSPromiseStateEnum state = JS_PromiseState(ctx, value);
        if (state == JS_PROMISE_REJECTED) {
            error = module_rejection(host, value);
        } else if (state == JS_PROMISE_PENDING) {
            PendingModule *module = malloc(sizeof(*module));
            if (module) {
                module->promise = JS_DupValue(ctx, value);
                module->next = host->modules;
                host->modules = module;
            } else {
                error = (*env)->NewStringUTF(env, "Could not track pending QuickJS module");
            }
        }
    }
    JS_FreeValue(ctx, value);

    PendingModule **link = &host->modules;
    while (*link) {
        PendingModule *module = *link;
        JSPromiseStateEnum state = JS_PromiseState(ctx, module->promise);
        if (state == JS_PROMISE_PENDING) {
            link = &module->next;
            continue;
        }
        if (state == JS_PROMISE_REJECTED) {
            log_error(host, "QuickJS module", module_rejection(host, module->promise));
        }
        *link = module->next;
        JS_FreeValue(ctx, module->promise);
        free(module);
    }
    if (error) log_error(host, "QuickJS microtask", job_error);
    return error ? error : job_error;
}

static void destroy(Host *host) {
    while (host->modules) {
        PendingModule *module = host->modules;
        host->modules = module->next;
        JS_FreeValue(host->context, module->promise);
        free(module);
    }
    if (host->context) JS_FreeContext(host->context);
    if (host->runtime) JS_FreeRuntime(host->runtime);
    free(host);
}

JNIEXPORT jlong JNICALL HOST_JNI(nativeCreate)(JNIEnv *env, jobject owner, jint memory_limit) {
    Host *host = calloc(1, sizeof(*host));
    if (!host) return 0;
    jclass type = (*env)->GetObjectClass(env, owner);
    if (!type) goto failed;
    host->post_frame = (*env)->GetMethodID(env, type, "postFrameFromJs", "(Ljava/lang/String;)V");
    if (!host->post_frame) goto failed;
    host->frame_failure = (*env)->GetMethodID(env, type, "frameDeliveryFailed", "()V");
    if (!host->frame_failure) goto failed;
    host->set_timer = (*env)->GetMethodID(env, type, "setTimerFromJs", "(DD)V");
    if (!host->set_timer) goto failed;
    host->clear_timer = (*env)->GetMethodID(env, type, "clearTimerFromJs", "(D)V");
    if (!host->clear_timer) goto failed;
    host->random_bytes = (*env)->GetMethodID(env, type, "randomBytesFromJs", "(I)[B");
    if (!host->random_bytes) goto failed;
    host->log = (*env)->GetMethodID(env, type, "logFromJs", "(ILjava/lang/String;Ljava/lang/String;)V");
    if (!host->log) goto failed;

    host->runtime = JS_NewRuntime();
    if (!host->runtime) goto failed;
    JS_SetMemoryLimit(host->runtime, (size_t)memory_limit);
    JS_SetMaxStackSize(host->runtime, 1024 * 1024);
    JS_UpdateStackTop(host->runtime);
    host->context = JS_NewContext(host->runtime);
    if (!host->context) goto failed;
    JS_SetContextOpaque(host->context, host);
    if (install_hooks(host->context) < 0) goto failed;
    return (jlong)(intptr_t)host;

failed:
    destroy(host);
    return 0;
}

JNIEXPORT void JNICALL HOST_JNI(nativeDestroy)(JNIEnv *env, jobject owner, jlong handle) {
    Host *host = (Host *)(intptr_t)handle;
    JS_UpdateStackTop(host->runtime);
    destroy(host);
}

JNIEXPORT void JNICALL HOST_JNI(nativeRunGC)(JNIEnv *env, jobject owner, jlong handle) {
    Host *host = (Host *)(intptr_t)handle;
    JS_UpdateStackTop(host->runtime);
    JS_RunGC(host->runtime);
}

JNIEXPORT jstring JNICALL HOST_JNI(nativeEval)(JNIEnv *env, jobject owner, jlong handle,
                                               jbyteArray source, jbyteArray filename, jboolean module) {
    Host *host = (Host *)(intptr_t)handle;
    jsize source_length = (*env)->GetArrayLength(env, source);
    jsize name_length = (*env)->GetArrayLength(env, filename);
    // JS_Eval needs a terminator beyond the specified source length.
    char *input = malloc((size_t)source_length + 1);
    char *name = malloc((size_t)name_length + 1);
    if (!input || !name) {
        free(input);
        free(name);
        return (*env)->NewStringUTF(env, "Could not allocate QuickJS source buffer");
    }
    (*env)->GetByteArrayRegion(env, source, 0, source_length, (jbyte *)input);
    (*env)->GetByteArrayRegion(env, filename, 0, name_length, (jbyte *)name);
    input[source_length] = '\0';
    name[name_length] = '\0';

    host->env = env;
    host->owner = owner;
    JS_UpdateStackTop(host->runtime);
    JSValue value = JS_Eval(host->context, input, (size_t)source_length, name,
                            module ? JS_EVAL_TYPE_MODULE : JS_EVAL_TYPE_GLOBAL);
    free(input);
    free(name);
    return finish_entry(host, value, module, NULL);
}

static jboolean invoke(Host *host, const char *name, JSValue argument) {
    JSContext *ctx = host->context;
    JSValue result = argument;
    if (!JS_IsException(argument)) {
        JSValue global = JS_GetGlobalObject(ctx);
        JSValue callback = JS_GetPropertyStr(ctx, global, name);
        if (JS_IsException(callback)) result = callback;
        else if (JS_IsFunction(ctx, callback)) result = JS_Call(ctx, callback, global, 1, &argument);
        else result = JS_ThrowTypeError(ctx, "Missing QuickJS hook %s", name);
        JS_FreeValue(ctx, callback);
        JS_FreeValue(ctx, global);
    }
    JS_FreeValue(ctx, argument);
    int failed = 0;
    jstring error = finish_entry(host, result, 0, &failed);
    log_error(host, name, error);
    if ((*host->env)->ExceptionCheck(host->env)) {
        (*host->env)->ExceptionClear(host->env);
        failed = 1;
    }
    return failed ? JNI_FALSE : JNI_TRUE;
}

JNIEXPORT jboolean JNICALL HOST_JNI(nativeSendFrame)(JNIEnv *env, jobject owner, jlong handle, jstring frame) {
    Host *host = (Host *)(intptr_t)handle;
    jsize length = (*env)->GetStringLength(env, frame);
    const jchar *chars = (*env)->GetStringChars(env, frame, NULL);
    if (!chars) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return JNI_FALSE;
    }
    host->env = env;
    host->owner = owner;
    JS_UpdateStackTop(host->runtime);
    JSValue argument = JS_NewStringUTF16(host->context, chars, (size_t)length);
    (*env)->ReleaseStringChars(env, frame, chars);
    return invoke(host, "__qjs_on_frame", argument);
}

JNIEXPORT jboolean JNICALL HOST_JNI(nativeFireTimer)(JNIEnv *env, jobject owner, jlong handle, jdouble id) {
    Host *host = (Host *)(intptr_t)handle;
    host->env = env;
    host->owner = owner;
    JS_UpdateStackTop(host->runtime);
    return invoke(host, "__qjs_on_timer", JS_NewFloat64(host->context, id));
}
