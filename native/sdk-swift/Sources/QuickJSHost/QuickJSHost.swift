import CQuickJS
import Darwin
import EffectRpcSDK
import Foundation
import os
import Security

public struct QuickJSHostError: Error, CustomStringConvertible {
    public let message: String
    public let jsStack: String?

    public var description: String {
        jsStack.map { "\(message)\n\($0)" } ?? message
    }

    fileprivate init(_ message: String, jsStack: String? = nil) {
        self.message = message
        self.jsStack = jsStack
    }
}

/// Owns one QuickJS runtime. Engine state is accessed only on its dedicated thread.
public final class QuickJSHost: RpcFrameTransport, @unchecked Sendable {
    public typealias LogHandler = @Sendable (_ level: Int, _ source: String, _ message: String) -> Void
    private typealias FrameHandler = @Sendable (String) -> Void

    private final class WorkerThread: Thread, @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [() -> Void] = []
        private var stopped = false

        override init() {
            super.init()
            name = "aonsoku.qjs"
            qualityOfService = .userInitiated
            stackSize = 4 * 1024 * 1024
        }

        override func main() {
            while true {
                let batch: [() -> Void]
                condition.lock()
                while jobs.isEmpty && !stopped {
                    condition.wait()
                }
                if jobs.isEmpty && stopped {
                    condition.unlock()
                    return
                }
                batch = jobs
                jobs.removeAll(keepingCapacity: true)
                condition.unlock()
                for job in batch { job() }
            }
        }

        @discardableResult
        func async(_ work: @escaping () -> Void) -> Bool {
            condition.lock()
            guard !stopped else {
                condition.unlock()
                return false
            }
            jobs.append(work)
            condition.signal()
            condition.unlock()
            return true
        }

        func sync<T>(_ work: @escaping () throws -> T) throws -> T {
            if Thread.current === self {
                return try work()
            }
            let semaphore = DispatchSemaphore(value: 0)
            var result: Result<T, Error>!
            guard async({
                result = Result { try work() }
                semaphore.signal()
            }) else { throw QuickJSHostError("QuickJS transport closed") }
            semaphore.wait()
            return try result.get()
        }

        func sync(_ work: @escaping () -> Void) {
            if Thread.current === self {
                work()
                return
            }
            let semaphore = DispatchSemaphore(value: 0)
            if async({
                work()
                semaphore.signal()
            }) { semaphore.wait() }
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.signal()
            condition.unlock()
        }
    }

    private let worker = WorkerThread()
    private let timerQueue = DispatchQueue(label: "aonsoku.qjs.timers", qos: .userInitiated)
    private let log: LogHandler
    private let subscriberLock = NSLock()
    private var subscribers: [UUID: FrameHandler] = [:]
    private var failures: [UUID: @Sendable (any Error) -> Void] = [:]
    private var transportError: QuickJSHostError?

    private var runtime: OpaquePointer!
    private var context: OpaquePointer!
    private var timers: [Double: (generation: UUID, source: DispatchSourceTimer)] = [:]
    private var pendingModules: [JSValue] = []

    public init(memoryLimit: Int = 64 * 1024 * 1024, log: LogHandler? = nil) throws {
        self.log = log ?? { level, source, message in
            let logger = Logger(subsystem: "app.aonsoku", category: "QuickJS")
            let type: OSLogType = level >= 3 ? .error : level == 2 ? .default : level == 1 ? .info : .debug
            logger.log(level: type, "[\(source, privacy: .public)] \(message, privacy: .private)")
        }
        guard memoryLimit >= 0 else {
            throw QuickJSHostError("QuickJS memory limit must be nonnegative")
        }
        worker.start()
        do {
            try worker.sync { [self] in
                guard let rt = JS_NewRuntime() else { throw QuickJSHostError("Could not create QuickJS runtime") }
                runtime = rt
                JS_SetMemoryLimit(rt, memoryLimit)
                JS_SetMaxStackSize(rt, 1024 * 1024)
                guard let ctx = JS_NewContext(rt) else { throw QuickJSHostError("Could not create QuickJS context") }
                context = ctx
                JS_SetContextOpaque(ctx, Unmanaged.passUnretained(self).toOpaque())
                try installHooks(ctx)
            }
        } catch {
            worker.sync { [rt = runtime, ctx = context, ts = timers, mods = pendingModules] in
                Self.tearDown(runtime: rt, context: ctx, timers: ts, pendingModules: mods)
            }
            runtime = nil
            context = nil
            worker.stop()
            throw error
        }
    }

    deinit {
        let rt = runtime
        let ctx = context
        let ts = timers
        let mods = pendingModules
        worker.sync {
            Self.tearDown(runtime: rt, context: ctx, timers: ts, pendingModules: mods)
        }
        worker.stop()
    }

    /// Throws on evaluation errors and rejections reached while draining microtasks.
    /// If top-level await suspends on a host callback, subsequent rejections go to the logger.
    public func evalModule(_ source: String, filename: String) throws {
        guard Thread.current !== worker else {
            throw QuickJSHostError("Cannot evaluate a module from a QuickJS callback")
        }
        try worker.sync { [self] in
            guard let runtime else { throw QuickJSHostError("QuickJS transport closed") }
            JS_UpdateStackTop(runtime)
            let result = source.utf8CString.withUnsafeBufferPointer {
                JS_Eval(context, $0.baseAddress, $0.count - 1, filename, Int32(JS_EVAL_TYPE_MODULE))
            }
            try finishEntry(result, isModule: true)
        }
    }

    public func runGC() {
        worker.async { [self] in
            guard let runtime else { return }
            JS_UpdateStackTop(runtime)
            JS_RunGC(runtime)
        }
    }

    public func sendFrame(_ utf8Json: String) {
        worker.async { [self] in
            guard subscriberLock.withLock({ transportError == nil }) else { return }
            JS_UpdateStackTop(runtime)
            let arg = utf8Json.utf8CString.withUnsafeBufferPointer {
                JS_NewStringLen(context, $0.baseAddress, $0.count - 1)
            }
            do { try invoke("__qjs_on_frame", argument: arg) }
            catch { failTransport(QuickJSHostError("QuickJS frame delivery failed")) }
        }
    }

    public func onFrame(_ handler: @escaping @Sendable (String) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        subscriberLock.withLock { subscribers[id] = handler }
        return { [weak self] in
            guard let self else { return }
            let removed = subscriberLock.withLock { self.subscribers.removeValue(forKey: id) }
            withExtendedLifetime(removed) {}
        }
    }

    public func onFailure(_ handler: @escaping @Sendable (any Error) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        let failure = subscriberLock.withLock {
            if transportError == nil { failures[id] = handler }
            return transportError
        }
        if let failure { handler(failure) }
        return { [weak self] in
            guard let self else { return }
            let removed = subscriberLock.withLock { self.failures.removeValue(forKey: id) }
            withExtendedLifetime(removed) {}
        }
    }

    public func invalidate() { failTransport(QuickJSHostError("QuickJS transport closed")) }

    /// Releases the engine on its worker after callers finish using the transport.
    public func shutdown() async {
        invalidate()
        await withCheckedContinuation { continuation in
            let scheduled = worker.async { [self] in
                Self.tearDown(runtime: runtime, context: context, timers: timers, pendingModules: pendingModules)
                runtime = nil
                context = nil
                timers.removeAll()
                pendingModules.removeAll()
                worker.stop()
                continuation.resume()
            }
            if !scheduled { continuation.resume() }
        }
    }

    private func failTransport(_ error: QuickJSHostError) {
        let handlers: [@Sendable (any Error) -> Void] = subscriberLock.withLock {
            guard transportError == nil else { return [] }
            transportError = error
            let handlers = Array(failures.values)
            failures.removeAll()
            return handlers
        }
        for handler in handlers { handler(error) }
    }

    private static func tearDown(
        runtime: OpaquePointer?,
        context: OpaquePointer?,
        timers: [Double: (generation: UUID, source: DispatchSourceTimer)],
        pendingModules: [JSValue]
    ) {
        guard let runtime else { return }
        JS_UpdateStackTop(runtime)
        for timer in timers.values { timer.source.cancel() }
        if let context {
            for module in pendingModules { JS_FreeValue(context, module) }
            JS_SetContextOpaque(context, nil)
            JS_FreeContext(context)
        }
        JS_FreeRuntime(runtime)
    }

    private func invoke(_ name: String, argument: JSValue) throws {
        defer { JS_FreeValue(context, argument) }
        let result: JSValue
        if JS_IsException(argument) {
            result = argument
        } else {
            let global = JS_GetGlobalObject(context)
            defer { JS_FreeValue(context, global) }
            let callback = JS_GetPropertyStr(context, global, name)
            defer { JS_FreeValue(context, callback) }
            if JS_IsException(callback) {
                result = callback
            } else if JS_IsFunction(context, callback) {
                var argument = argument
                result = JS_Call(context, callback, global, 1, &argument)
            } else {
                result = AonsokuQJSThrowTypeError(context, "Missing QuickJS hook \(name)")
            }
        }
        try finishEntry(result)
    }

    private func finishEntry(_ result: JSValue, isModule: Bool = false) throws {
        defer { JS_FreeValue(context, result) }
        let exception = JS_IsException(result) ? Self.takeException(context) : nil
        let jobError = drainJobs()
        let rejection = isModule && exception == nil ? moduleRejection(result) : nil
        if isModule, exception == nil, JS_PromiseState(context, result) == JS_PROMISE_PENDING {
            pendingModules.append(JS_DupValue(context, result))
        }
        pendingModules = pendingModules.filter { module in
            guard JS_PromiseState(context, module) != JS_PROMISE_PENDING else { return true }
            if let rejection = moduleRejection(module) { log(3, "QuickJS module", rejection.description) }
            JS_FreeValue(context, module)
            return false
        }
        if let error = exception ?? rejection ?? jobError {
            if let jobError, exception != nil || rejection != nil {
                log(3, "QuickJS microtask", jobError.description)
            }
            throw error
        }
    }

    private func drainJobs() -> QuickJSHostError? {
        var firstError: QuickJSHostError?
        var jobContext: OpaquePointer?
        while true {
            let status = JS_ExecutePendingJob(runtime, &jobContext)
            if status == 0 { return firstError }
            if status < 0 {
                let error = Self.takeException(jobContext ?? context)
                if firstError == nil { firstError = error }
                else { log(3, "QuickJS microtask", error.description) }
            }
        }
    }

    private func moduleRejection(_ module: JSValue) -> QuickJSHostError? {
        guard JS_PromiseState(context, module) == JS_PROMISE_REJECTED else { return nil }
        JS_PromiseMarkAsHandled(context, module)
        let reason = JS_PromiseResult(context, module)
        defer { JS_FreeValue(context, reason) }
        return Self.describe(context, reason)
    }

    private static func takeException(_ ctx: OpaquePointer) -> QuickJSHostError {
        let exception = JS_GetException(ctx)
        defer { JS_FreeValue(ctx, exception) }
        return describe(ctx, exception)
    }

    private static func describe(_ ctx: OpaquePointer, _ value: JSValue) -> QuickJSHostError {
        let message = readString(ctx, value) ?? "QuickJS exception"
        let stack = JS_IsObject(value) ? JS_GetPropertyStr(ctx, value, "stack") : AonsokuQJSUndefined()
        defer { JS_FreeValue(ctx, stack) }
        let stackText = JS_IsString(stack) ? readString(ctx, stack) : nil
        if JS_HasException(ctx) { JS_FreeValue(ctx, JS_GetException(ctx)) }
        return QuickJSHostError(message, jsStack: stackText)
    }

    private static func readString(_ ctx: OpaquePointer, _ value: JSValue) -> String? {
        var length = 0
        guard let pointer = JS_ToCStringLen(ctx, &length, value) else { return nil }
        defer { JS_FreeCString(ctx, pointer) }
        return String(decoding: UnsafeRawBufferPointer(start: pointer, count: length), as: UTF8.self)
    }

    private static func host(_ ctx: OpaquePointer) -> QuickJSHost {
        Unmanaged<QuickJSHost>.fromOpaque(JS_GetContextOpaque(ctx)!).takeUnretainedValue()
    }

    private func setTimer(id: Double, delayMs: Double) {
        timers.removeValue(forKey: id)?.source.cancel()
        let generation = UUID()
        let source = DispatchSource.makeTimerSource(queue: timerQueue)
        // Clamp to the longest delay supported by JavaScript's usual timer API.
        let nanoseconds = Int(min(max(0, delayMs), Double(Int32.max)) * 1_000_000)
        source.schedule(deadline: .now() + .nanoseconds(nanoseconds))
        source.setEventHandler { [weak self] in
            self?.worker.async { [weak self] in
                guard let self, self.timers[id]?.generation == generation else { return }
                self.timers.removeValue(forKey: id)?.source.cancel()
                JS_UpdateStackTop(self.runtime)
                guard self.subscriberLock.withLock({ self.transportError == nil }) else { return }
                do { try self.invoke("__qjs_on_timer", argument: JS_NewFloat64(self.context, id)) }
                catch { self.failTransport(QuickJSHostError("QuickJS timer delivery failed")) }
            }
        }
        timers[id] = (generation, source)
        source.activate()
    }

    private func installHooks(_ ctx: OpaquePointer) throws {
        let global = JS_GetGlobalObject(ctx)
        defer { JS_FreeValue(ctx, global) }

        func bind(
            _ name: String,
            _ length: Int32,
            _ fn: @convention(c) (OpaquePointer?, JSValue, Int32, UnsafeMutablePointer<JSValue>?) -> JSValue
        ) throws {
            let function = JS_NewCFunction(ctx, fn, name, length)
            guard !JS_IsException(function), JS_SetPropertyStr(ctx, global, name, function) >= 0 else {
                throw Self.takeException(ctx)
            }
        }

        try bind("__host_post_frame", 1) { ctx, _, count, args in
            let ctx = ctx!
            guard count >= 1, let args, JS_IsString(args[0]) else {
                return AonsokuQJSThrowTypeError(ctx, "Expected a UTF-8 frame string")
            }
            let host = QuickJSHost.host(ctx)
            guard let frame = QuickJSHost.readString(ctx, args[0]) else {
                host.failTransport(QuickJSHostError("QuickJS frame allocation failed"))
                return AonsokuQJSException()
            }
            let handlers = host.subscriberLock.withLock {
                host.transportError == nil ? Array(host.subscribers.values) : []
            }
            for handler in handlers { handler(frame) }
            return AonsokuQJSUndefined()
        }
        try bind("__host_set_timer", 2) { ctx, _, count, args in
            let ctx = ctx!
            guard count >= 2, let args else { return AonsokuQJSThrowTypeError(ctx, "Expected timer ID and delay") }
            var id = 0.0
            var delay = 0.0
            guard JS_ToFloat64(ctx, &id, args[0]) == 0, JS_ToFloat64(ctx, &delay, args[1]) == 0 else {
                return AonsokuQJSException()
            }
            guard id.isFinite, delay.isFinite else { return AonsokuQJSThrowTypeError(ctx, "Invalid timer ID or delay") }
            QuickJSHost.host(ctx).setTimer(id: id, delayMs: delay)
            return AonsokuQJSUndefined()
        }
        try bind("__host_clear_timer", 1) { ctx, _, count, args in
            let ctx = ctx!
            guard count >= 1, let args else { return AonsokuQJSThrowTypeError(ctx, "Expected timer ID") }
            var id = 0.0
            guard JS_ToFloat64(ctx, &id, args[0]) == 0 else { return AonsokuQJSException() }
            QuickJSHost.host(ctx).timers.removeValue(forKey: id)?.source.cancel()
            return AonsokuQJSUndefined()
        }
        try bind("__host_now_ms", 0) { ctx, _, _, _ in
            var time = timespec()
            guard clock_gettime(CLOCK_MONOTONIC, &time) == 0 else {
                return AonsokuQJSThrowInternalError(ctx, "Could not read the monotonic clock")
            }
            return JS_NewFloat64(ctx, Double(time.tv_sec) * 1_000 + Double(time.tv_nsec) / 1_000_000)
        }
        try bind("__host_random_bytes", 1) { ctx, _, count, args in
            let ctx = ctx!
            guard count >= 1, let args else { return AonsokuQJSThrowTypeError(ctx, "Expected random byte count") }
            var length = 0.0
            guard JS_ToFloat64(ctx, &length, args[0]) == 0 else { return AonsokuQJSException() }
            guard (0...65_536).contains(length), length.rounded(.towardZero) == length else {
                return AonsokuQJSThrowTypeError(ctx, "Invalid random byte count")
            }
            let count = Int(length)
            var bytes = [UInt8](repeating: 0, count: max(1, count))
            return bytes.withUnsafeMutableBufferPointer { buffer in
                guard count == 0 || SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!) == errSecSuccess else {
                    return AonsokuQJSThrowInternalError(ctx, "Could not generate random bytes")
                }
                return JS_NewUint8ArrayCopy(ctx, buffer.baseAddress, count)
            }
        }
        try bind("__host_log", 3) { ctx, _, count, args in
            let ctx = ctx!
            guard count >= 3, let args else { return AonsokuQJSThrowTypeError(ctx, "Expected log level, source and message") }
            var level: Int32 = 0
            guard JS_ToInt32(ctx, &level, args[0]) == 0,
                  let source = QuickJSHost.readString(ctx, args[1]), let message = QuickJSHost.readString(ctx, args[2]) else {
                return AonsokuQJSException()
            }
            QuickJSHost.host(ctx).log(Int(level), source, message)
            return AonsokuQJSUndefined()
        }
    }
}
