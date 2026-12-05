package github.realtvop.aonsoku.sdk.rpc

/** A full-duplex connection carrying UTF-8 JSON frames. */
interface RpcFrameTransport {
    fun sendFrame(utf8Json: String)

    /** Subscribes to peer frames and returns an unsubscribe function. */
    fun onFrame(handler: (String) -> Unit): () -> Unit

    /** Reports terminal delivery failure, including for a late subscriber. */
    fun onFailure(handler: (Throwable) -> Unit): () -> Unit = {}
}
