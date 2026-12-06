package github.realtvop.aonsoku.smoke

import org.robolectric.config.AndroidConfigurer
import org.robolectric.internal.bytecode.InstrumentationConfiguration
import org.robolectric.internal.bytecode.Interceptors
import org.robolectric.internal.bytecode.ShadowProviders

/** The JVM loads the host JNI library once, even when Robolectric creates several sandboxes. */
class QuickJSAndroidConfigurer(shadows: ShadowProviders) : AndroidConfigurer(shadows) {
    override fun configure(builder: InstrumentationConfiguration.Builder, interceptors: Interceptors) {
        super.configure(builder, interceptors)
        builder.doNotAcquirePackage("github.realtvop.aonsoku.sdk.quickjs")
        builder.doNotAcquireClass("github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport")
    }
}
