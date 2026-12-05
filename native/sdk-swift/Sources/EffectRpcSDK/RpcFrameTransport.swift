/// A full-duplex connection carrying UTF-8 JSON frames.
public protocol RpcFrameTransport: Sendable {
    func sendFrame(_ utf8Json: String)

    /// Subscribes to frames from the peer and returns an unsubscribe function.
    func onFrame(_ handler: @escaping @Sendable (String) -> Void) -> @Sendable () -> Void

    /// Reports terminal delivery failure, including for a late subscriber.
    func onFailure(_ handler: @escaping @Sendable (any Error) -> Void) -> @Sendable () -> Void
}

public extension RpcFrameTransport {
    func onFailure(_ handler: @escaping @Sendable (any Error) -> Void) -> @Sendable () -> Void { {} }
}
