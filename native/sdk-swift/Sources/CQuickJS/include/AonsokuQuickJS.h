#ifndef AONSOKU_QUICKJS_H
#define AONSOKU_QUICKJS_H

#include "quickjs.h"

static inline JSValue AonsokuQJSUndefined(void) { return JS_UNDEFINED; }
static inline JSValue AonsokuQJSException(void) { return JS_EXCEPTION; }

static inline JSValue AonsokuQJSThrowTypeError(JSContext *ctx, const char *message)
{
    return JS_ThrowTypeError(ctx, "%s", message);
}

static inline JSValue AonsokuQJSThrowInternalError(JSContext *ctx, const char *message)
{
    return JS_ThrowInternalError(ctx, "%s", message);
}

#endif
