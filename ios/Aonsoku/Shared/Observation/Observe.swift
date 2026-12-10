import Foundation
import ObjectiveC
import Perception

/// Runs `apply` now, then again on the main actor whenever a `@Perceptible`
/// property it read changes. Several changes before the next run cause one
/// run, which reads the latest values and tracks what it reads afresh. The
/// closure stops once the token is cancelled or released.
///
/// Inside a view, view controller or other `NSObject`, `observe` is the
/// member below, which keeps the token for the object's lifetime; capture
/// the object weakly. Reads made while another `observe` closure runs are
/// tracked by that closure too, so start observers outside `apply`.
@MainActor
@discardableResult
func observe(_ apply: @escaping @MainActor () -> Void) -> ObservationToken {
    ObservationToken.start(apply)
}

/// Reads stores once, outside `observe`, without Perception's DEBUG check.
/// The check only warns about reads made while SwiftUI updates a view, but
/// walks the stack for every untracked read; actions and callbacks that can
/// run inside a SwiftUI update read through this.
@MainActor
func peek<T>(_ read: () -> T) -> T {
    _PerceptionLocals.$skipPerceptionChecking.withValue(true, operation: read)
}

/// One `observe` closure. Cancelling or releasing it stops the closure.
@MainActor
final class ObservationToken: Hashable {
    private var apply: (@MainActor () -> Void)?
    /// Counts runs, so that a change reported twice re-runs once.
    private var generation = 0

    private init(_ apply: @escaping @MainActor () -> Void) {
        self.apply = apply
    }

    static func start(_ apply: @escaping @MainActor () -> Void) -> ObservationToken {
        let token = ObservationToken(apply)
        token.run()
        return token
    }

    var isCancelled: Bool { apply == nil }

    /// Stops re-running the closure and releases it.
    func cancel() {
        apply = nil
    }

    func store(in bag: ObservationBag) {
        bag.insert(self)
    }

    func store(in tokens: inout Set<ObservationToken>) {
        tokens.insert(self)
    }

    private func run() {
        guard let apply else { return }
        generation &+= 1
        let generation = generation
        Self.track(apply) { [weak self] in
            // Called once, before the change is stored and on the thread
            // that makes it; the run reads the stored value later.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.run()
            }
        }
    }

    private static func track(
        _ apply: @MainActor () -> Void,
        onChange: @escaping @Sendable () -> Void
    ) {
        #if os(macOS)
        // `withPerceptionTracking` is deprecated from macOS 14, where stores
        // are `Observable`. Skipping the DEBUG check matches what
        // `withPerceptionTracking` does for the reads it tracks.
        _PerceptionLocals.$skipPerceptionChecking.withValue(true) {
            withObservationTracking { apply() } onChange: { onChange() }
        }
        #else
        withPerceptionTracking { apply() } onChange: { onChange() }
        #endif
    }

    nonisolated static func == (lhs: ObservationToken, rhs: ObservationToken) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

/// Holds tokens until it is released or cancelled.
@MainActor
final class ObservationBag {
    private var tokens: [ObservationToken] = []

    init() {}

    func insert(_ token: ObservationToken) {
        tokens.append(token)
    }

    func cancelAll() {
        tokens.forEach { $0.cancel() }
        tokens.removeAll()
    }
}

private var observationBagKey: UInt8 = 0

extension NSObject {
    /// Observers that live as long as this object.
    @MainActor
    var observationBag: ObservationBag {
        if let bag = objc_getAssociatedObject(self, &observationBagKey) as? ObservationBag {
            return bag
        }
        let bag = ObservationBag()
        objc_setAssociatedObject(self, &observationBagKey, bag, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return bag
    }

    /// `observe(_:)` for as long as this object lives. Capture the object
    /// weakly in `apply`; cancel the returned token to stop earlier.
    @MainActor
    @discardableResult
    func observe(_ apply: @escaping @MainActor () -> Void) -> ObservationToken {
        let token = ObservationToken.start(apply)
        token.store(in: observationBag)
        return token
    }
}
