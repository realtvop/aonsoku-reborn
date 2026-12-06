package github.realtvop.aonsoku.sdk.quickjs

import org.junit.Assert.assertEquals
import org.junit.Test

class QuickJSHostTest {
    @Test
    fun hostJniRunsJavaScriptAndDeliversAFrame() {
        QuickJSHost(logger = { _, _, _ -> }).use { host ->
            val frames = mutableListOf<String>()
            host.onFrame(frames::add)
            host.evalModule("globalThis.__host_post_frame(JSON.stringify({title: '音楽'}))")
            assertEquals(listOf("""{"title":"音楽"}"""), frames)
        }
    }
}
