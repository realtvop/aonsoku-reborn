package github.realtvop.aonsoku.sdk.rpc

import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put

/** The JSON encoding of Effect's Schema.Void. */
@Serializable(with = RpcVoid.Serializer::class)
data object RpcVoid {
    object Serializer : KSerializer<RpcVoid> {
        private val delegate = JsonNull.serializer()
        override val descriptor: SerialDescriptor = delegate.descriptor
        override fun serialize(encoder: Encoder, value: RpcVoid) =
            delegate.serialize(encoder, JsonNull)
        override fun deserialize(decoder: Decoder): RpcVoid {
            delegate.deserialize(decoder)
            return RpcVoid
        }
    }
}

internal val rpcJson = Json {
    classDiscriminator = "_tag"
    ignoreUnknownKeys = true
}

internal enum class RpcChannel(val wire: Int) { CORE(0), HOST(1) }

internal fun RpcFrameTransport.send(channel: RpcChannel, message: RpcMessage) {
    val frame = buildJsonObject {
        put("c", channel.wire)
        put("m", rpcJson.encodeToJsonElement(RpcMessage.serializer(), message))
    }
    sendFrame(frame.toString())
}

internal fun decodeFrame(frame: String, channel: RpcChannel): RpcMessage? {
    val envelope = rpcJson.parseToJsonElement(frame).jsonObject
    val wire = (envelope["c"] as? JsonPrimitive)?.takeUnless { it.isString }?.doubleOrNull
    require(wire == RpcChannel.CORE.wire.toDouble() || wire == RpcChannel.HOST.wire.toDouble()) {
        "Invalid RPC channel"
    }
    if (wire != channel.wire.toDouble()) return null
    val message = rpcJson.decodeFromJsonElement(RpcMessage.serializer(), envelope.getValue("m"))
    when (message) {
        is RpcMessage.Request -> {
            message.id.requestKey()
            require(message.headers.all { it.size == 2 }) { "Expected header name/value pairs" }
            require(message.isNotification != false && message.discard != false) { "Expected true for request flags" }
        }
        is RpcMessage.Interrupt -> message.requestId.requestKey()
        is RpcMessage.Ack -> message.requestId.requestKey()
        is RpcMessage.Chunk -> {
            message.requestId.requestKey()
            require(message.values.isNotEmpty()) { "Empty RPC chunk" }
        }
        is RpcMessage.Exit -> message.requestId.requestKey()
        is RpcMessage.ClientProtocolError -> {
            require(message.error.tag == "RpcClientError") { "Expected RpcClientError" }
            message.requestIds?.forEach { it.requestKey() }
        }
        else -> Unit
    }
    return message
}

// A number and its string representation are different IDs. Numeric IDs compare by JSON number value.
internal fun JsonPrimitive.requestKey(): Any {
    if (isString) return content
    val number = doubleOrNull
    require(number != null && number.isFinite()) { "Expected a string or numeric RPC ID" }
    return if (number == 0.0) 0.0 else number
}

@Serializable
internal sealed interface RpcMessage {
    @Serializable
    @SerialName("Request")
    data class Request(
        val id: JsonPrimitive,
        val tag: String,
        val payload: JsonElement,
        val headers: List<List<String>>,
        val isNotification: Boolean? = null,
        val discard: Boolean? = null,
        val traceId: String? = null,
        val spanId: String? = null,
        val sampled: Boolean? = null,
    ) : RpcMessage

    @Serializable
    @SerialName("Interrupt")
    data class Interrupt(val requestId: JsonPrimitive) : RpcMessage

    @Serializable
    @SerialName("Ack")
    data class Ack(val requestId: JsonPrimitive) : RpcMessage

    @Serializable
    @SerialName("Eof")
    data object Eof : RpcMessage

    @Serializable
    @SerialName("Ping")
    data object Ping : RpcMessage

    @Serializable
    @SerialName("Pong")
    data object Pong : RpcMessage

    @Serializable
    @SerialName("Chunk")
    data class Chunk(val requestId: JsonPrimitive, val values: List<JsonElement>) : RpcMessage

    @Serializable
    @SerialName("Exit")
    data class Exit(val requestId: JsonPrimitive, val exit: RpcExit) : RpcMessage

    @Serializable
    @SerialName("Defect")
    data class Defect(val defect: JsonElement) : RpcMessage

    @Serializable
    @SerialName("ClientProtocolError")
    data class ClientProtocolError(val error: RpcClientError, val requestIds: List<JsonPrimitive>? = null) : RpcMessage
}

@Serializable
internal data class RpcClientError(@SerialName("_tag") val tag: String, val reason: JsonElement)

@Serializable
internal sealed interface RpcExit {
    @Serializable
    @SerialName("Success")
    data class Success(val value: JsonElement) : RpcExit

    @Serializable
    @SerialName("Failure")
    data class Failure(val cause: List<RpcCause>) : RpcExit
}

@Serializable
internal sealed interface RpcCause {
    @Serializable
    @SerialName("Fail")
    data class Fail(val error: JsonElement) : RpcCause

    @Serializable
    @SerialName("Die")
    data class Die(val defect: JsonElement) : RpcCause

    @OptIn(ExperimentalSerializationApi::class)
    @Serializable
    @SerialName("Interrupt")
    data class Interrupt(@EncodeDefault val fiberId: Double? = null) : RpcCause
}
