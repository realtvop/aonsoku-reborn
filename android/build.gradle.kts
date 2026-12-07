// Top-level build file where you can add configuration options common to all sub-projects/modules.

import org.gradle.api.tasks.testing.logging.TestExceptionFormat
import org.gradle.api.tasks.testing.logging.TestLogEvent

plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.kotlin.serialization) apply false
    alias(libs.plugins.ksp) apply false
}

// A failing unit test prints its message and stack trace, so the reason can be
// read from a CI log.
val supportsHostJni = System.getProperty("os.name") in setOf("Mac OS X", "Linux")
val hostJniDirectory = project(":sdk-kotlin").layout.buildDirectory.dir("host-jni")
subprojects {
    tasks.withType<Test>().configureEach {
        val quickJsTests = when (project.name) {
            "sdk-kotlin" -> "github.realtvop.aonsoku.sdk.quickjs.*"
            "core" -> "github.realtvop.aonsoku.plugins.core.CoreBridgeTest"
            "app" -> "github.realtvop.aonsoku.smoke.*"
            else -> null
        }
        if (quickJsTests != null) {
            if (supportsHostJni) {
                dependsOn(":sdk-kotlin:buildHostQuickJSJni")
                systemProperty("java.library.path", hostJniDirectory.get().asFile.absolutePath)
            } else {
                filter.excludeTestsMatching(quickJsTests)
            }
        }
        testLogging {
            events(TestLogEvent.FAILED)
            exceptionFormat = TestExceptionFormat.FULL
        }
    }
}
