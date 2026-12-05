import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import javax.inject.Inject

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.serialization)
}

android {
    namespace = "github.realtvop.aonsoku.sdk"
    compileSdk = libs.versions.compileSdk.get().toInt()

    defaultConfig {
        minSdk = libs.versions.minSdk.get().toInt()
        consumerProguardFiles("consumer-rules.pro")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_21
        targetCompatibility = JavaVersion.VERSION_21
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_21
    }
}

dependencies {
    api(libs.kotlinx.coroutines.android)
    api(libs.kotlinx.serialization.json)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.org.json)

    androidTestImplementation(libs.androidx.test.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.kotlinx.coroutines.test)
}

abstract class BuildPhase0Asset @Inject constructor(private val execOperations: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val repository: DirectoryProperty

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val bundleInputs: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @TaskAction
    fun build() {
        val root = repository.get().asFile
        val output = assets.file("phase0-core.bundle.js").get().asFile
        execOperations.exec {
            workingDir(root)
            commandLine(
                "node", "packages/core-protocol/scripts/build-bundle.mjs",
                "packages/core/src/phase0-entry.ts", output.absolutePath,
            )
        }
        // The Android test only loads the executable fixture.
        output.resolveSibling("${output.name}.map").delete()
    }
}

val buildPhase0Asset = tasks.register<BuildPhase0Asset>("buildPhase0Asset") {
    val root = rootProject.layout.projectDirectory.dir("..")
    repository.set(root)
    bundleInputs.from(
        root.dir("packages/core/src"), root.dir("packages/core-protocol/src"),
        root.file("packages/core-protocol/scripts/build-bundle.mjs"),
        root.file("pnpm-lock.yaml"),
    )
    assets.set(layout.buildDirectory.dir("generated/androidTest/phase0Assets"))
}

androidComponents.onVariants { variant ->
    variant.androidTest?.sources?.assets?.addGeneratedSourceDirectory(buildPhase0Asset, BuildPhase0Asset::assets)
}
