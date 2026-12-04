package github.realtvop.aonsoku.sdk.rpc

import kotlinx.coroutines.CancellationException
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.SerializationStrategy
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** An unexpected RPC failure, including JavaScript defects and schema or transport faults. */
class RpcDefectException(
    val code: String,
    override val message: String,
    val jsStack: String? = null,
    cause: Throwable? = null,
) : RuntimeException(message, cause) {
    internal fun encode(): JsonElement = buildJsonObject {
        put("code", code)
        put("message", message)
        jsStack?.let { put("stack", it) }
    }

    internal companion object {
        fun protocol(message: String, cause: Throwable? = null) =
            RpcDefectException("protocolError", message, cause = cause)

        fun remote(defect: JsonElement, code: String = "remoteDefect"): RpcDefectException {
            val fields = defect as? JsonObject
            return RpcDefectException(
                fields?.get("code").stringValue() ?: code,
                fields?.get("message").stringValue() ?: defect.stringValue() ?: defect.toString(),
                fields?.get("stack").stringValue(),
            )
        }

        private fun JsonElement?.stringValue() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
    }
}

internal typealias DecodeFailure = (JsonElement) -> Throwable

internal fun decodeUntypedFailure(value: JsonElement): Throwable =
    RpcDefectException.remote(value, code = "remoteFailure")

internal fun <T> JsonElement.decode(serializer: DeserializationStrategy<T>, field: String): T =
    try {
        rpcJson.decodeFromJsonElement(serializer, this)
    } catch (error: Exception) {
        if (error is CancellationException) throw error
        throw RpcDefectException.protocol("Could not decode RPC $field", error)
    }

internal fun <T> T.encode(serializer: SerializationStrategy<T>, field: String): JsonElement =
    try {
        rpcJson.encodeToJsonElement(serializer, this)
    } catch (error: Exception) {
        if (error is CancellationException) throw error
        throw RpcDefectException.protocol("Could not encode RPC $field", error)
    }

internal fun RpcExit.value(decodeFailure: DecodeFailure): JsonElement = when (this) {
    is RpcExit.Success -> value
    is RpcExit.Failure -> {
        cause.filterIsInstance<RpcCause.Die>().firstOrNull()?.let { throw RpcDefectException.remote(it.defect) }
        cause.filterIsInstance<RpcCause.Fail>().firstOrNull()?.let { throw decodeFailure(it.error) }
        if (cause.isNotEmpty()) throw CancellationException("Remote RPC was interrupted")
        throw RpcDefectException.protocol("RPC failure has no cause")
    }
}
