package github.realtvop.aonsoku.sdk.quickjs

import android.util.Log
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import java.io.Closeable
import java.security.SecureRandom
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.TimeUnit

class QuickJSHostException(message: String) : RuntimeException(message)

/** Owns one QuickJS runtime. All engine state and timer registrations belong to its worker. */
class QuickJSHost(
    memoryLimit: Int = 64 * 1024 * 1024,
    private val logger: (level: Int, source: String, message: String) -> Unit = ::androidLog,
) : RpcFrameTransport, Closeable {
    private class Timer(val generation: Any, val future: ScheduledFuture<*>)

    private val lifecycle = Any()
    private val subscribers = mutableMapOf<Any, (String) -> Unit>()
    private var teardown: Future<*>? = null
    private var transportError: QuickJSHostException? = null
    private val failures = mutableMapOf<Any, (Throwable) -> Unit>()

    @Volatile
    private var workerThread: Thread? = null
    private val worker = Executors.newSingleThreadExecutor(ThreadFactory { runnable ->
        Thread(null, runnable, "aonsoku.qjs", 4L * 1024 * 1024).also { workerThread = it }
    })
    private val timerScheduler = ScheduledThreadPoolExecutor(1) { runnable ->
        Thread(runnable, "aonsoku.qjs.timers")
    }.apply { removeOnCancelPolicy = true }
    private val timers = mutableMapOf<Double, Timer>()
    private val random by lazy(LazyThreadSafetyMode.NONE) { SecureRandom() }
    private val handle: Long

    init {
        try {
            require(memoryLimit >= 0) { "QuickJS memory limit must be nonnegative" }
            handle = worker.submit<Long> { nativeCreate(memoryLimit) }.awaitWorker()
            if (handle == 0L) throw QuickJSHostException("Could not create QuickJS runtime")
        } catch (error: Throwable) {
            worker.shutdown()
            timerScheduler.shutdown()
            throw error
        }
    }

    /** Promise rejections reached after evaluation returns are reported to the logger. */
    fun evalModule(source: String, filename: String = "module.js") = eval(source, filename, module = true)

    fun evalScript(source: String, filename: String = "script.js") = eval(source, filename, module = false)

    private fun eval(source: String, filename: String, module: Boolean) {
        check(Thread.currentThread() !== workerThread) { "Cannot evaluate from a QuickJS callback" }
        require('\u0000' !in filename) { "QuickJS filename must not contain NUL" }
        val result = synchronized(lifecycle) {
            check(teardown == null) { "QuickJS host is closed" }
            worker.submit<String?> { nativeEval(handle, source.toByteArray(), filename.toByteArray(), module) }
        }.awaitWorker()
        if (result != null) throw QuickJSHostException(result)
    }

    fun runGC() = post { nativeRunGC(handle) }

    override fun sendFrame(utf8Json: String) = post {
        if (!nativeSendFrame(handle, utf8Json)) frameDeliveryFailed()
    }

    override fun onFrame(handler: (String) -> Unit): () -> Unit {
        val token = Any()
        synchronized(lifecycle) {
            check(teardown == null) { "QuickJS host is closed" }
            subscribers[token] = handler
        }
        return { synchronized(lifecycle) { subscribers.remove(token) } }
    }

    override fun onFailure(handler: (Throwable) -> Unit): () -> Unit {
        val token = Any()
        val error = synchronized(lifecycle) {
            if (transportError == null) failures[token] = handler
            transportError
        }
        if (error != null) handler(error)
        return { synchronized(lifecycle) { failures.remove(token) } }
    }

    @Suppress("unused") // Called by JNI if a JS frame cannot be copied.
    private fun frameDeliveryFailed() = failTransport(QuickJSHostException("QuickJS frame delivery failed"))

    private fun failTransport(error: QuickJSHostException) {
        val listeners = synchronized(lifecycle) {
            if (transportError != null) return
            transportError = error
            failures.values.toList().also { failures.clear() }
        }
        for (listener in listeners) listener(error)
    }

    override fun close() {
        failTransport(QuickJSHostException("QuickJS transport closed"))
        val completion = synchronized(lifecycle) {
            teardown ?: worker.submit {
                timerScheduler.shutdownNow()
                timers.clear()
                nativeDestroy(handle)
            }.also {
                teardown = it
                subscribers.clear()
                worker.shutdown()
            }
        }
        // A callback can request close. Destruction runs once that JS entry returns.
        if (Thread.currentThread() !== workerThread) completion.awaitWorker()
    }

    private fun post(action: () -> Unit) {
        synchronized(lifecycle) {
            if (teardown == null && transportError == null) worker.submit {
                if (synchronized(lifecycle) { transportError == null }) action()
            }
        }
    }

    @Suppress("unused") // Called by JNI on the engine worker.
    private fun postFrameFromJs(frame: String) {
        val handlers = synchronized(lifecycle) {
            if (transportError == null) subscribers.values.toList() else emptyList()
        }
        for (handler in handlers) {
            try {
                handler(frame)
            } catch (error: Exception) {
                frameDeliveryFailed()
                throw error
            }
        }
    }

    @Suppress("unused") // Called by JNI on the engine worker.
    private fun setTimerFromJs(id: Double, delayMs: Double) {
        val deadline = System.nanoTime() + (delayMs.coerceIn(0.0, Int.MAX_VALUE.toDouble()) * 1_000_000).toLong()
        val key = timerKey(id)
        timers.remove(key)?.future?.cancel(false)
        val generation = Any()
        val future = timerScheduler.schedule({
            post {
                if (timers[key]?.generation === generation) {
                    timers.remove(key)
                    if (!nativeFireTimer(handle, id)) frameDeliveryFailed()
                }
            }
        }, deadline - System.nanoTime(), TimeUnit.NANOSECONDS)
        timers[key] = Timer(generation, future)
    }

    @Suppress("unused") // Called by JNI on the engine worker.
    private fun clearTimerFromJs(id: Double) {
        timers.remove(timerKey(id))?.future?.cancel(false)
    }

    private fun timerKey(id: Double) = if (id == 0.0) 0.0 else id

    @Suppress("unused") // Called by JNI on the engine worker.
    private fun randomBytesFromJs(length: Int): ByteArray = ByteArray(length).also { random.nextBytes(it) }

    @Suppress("unused") // Called by JNI on the engine worker.
    private fun logFromJs(level: Int, source: String, message: String) {
        try {
            logger(level, source, message)
        } catch (error: Exception) {
            Log.e("AonsokuQuickJS", "QuickJS logger failed", error)
        }
    }

    private external fun nativeCreate(memoryLimit: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeRunGC(handle: Long)
    private external fun nativeEval(handle: Long, source: ByteArray, filename: ByteArray, module: Boolean): String?
    private external fun nativeSendFrame(handle: Long, frame: String): Boolean
    private external fun nativeFireTimer(handle: Long, id: Double): Boolean

    companion object {
        init {
            System.loadLibrary("aonsoku_qjs")
        }
    }
}

private fun <T> Future<T>.awaitWorker(): T {
    var interrupted = false
    try {
        while (true) {
            try {
                return get()
            } catch (_: InterruptedException) {
                interrupted = true
            } catch (error: ExecutionException) {
                throw error.cause ?: error
            }
        }
    } finally {
        if (interrupted) Thread.currentThread().interrupt()
    }
}

private fun androidLog(level: Int, source: String, message: String) {
    val priority = when {
        level >= 3 -> Log.ERROR
        level == 2 -> Log.WARN
        level == 1 -> Log.INFO
        else -> Log.DEBUG
    }
    Log.println(priority, "AonsokuQuickJS", "[$source] $message")
}
