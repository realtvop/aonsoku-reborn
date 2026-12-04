/// A full-duplex connection carrying UTF-8 JSON frames.
public protocol RpcFrameTransport: Sendable {
    func sendFrame(_ utf8Json: String)

    /// Subscribes to frames from the peer and returns an unsubscribe function.
    func onFrame(_ handler: @escaping @Sendable (String) -> Void) -> @Sendable () -> Void
}
