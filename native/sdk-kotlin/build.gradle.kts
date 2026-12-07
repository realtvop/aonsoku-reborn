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

abstract class FetchQuickJsNg @Inject constructor(private val execOperations: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val repository: DirectoryProperty

    @get:InputFile
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val fetchScript: RegularFileProperty

    @get:OutputFile
    abstract val marker: RegularFileProperty

    @TaskAction
    fun fetch() {
        execOperations.exec {
            workingDir(repository.get().asFile)
            commandLine("bash", "scripts/fetch-quickjs-ng.sh")
        }
    }
}

val root = rootProject.layout.projectDirectory.dir("..")
val quickJsSources = layout.projectDirectory.dir("../quickjs-ng")
val fetchQuickJsNg = tasks.register<FetchQuickJsNg>("fetchQuickJsNg") {
    repository.set(root)
    fetchScript.set(root.file("scripts/fetch-quickjs-ng.sh"))
    marker.set(quickJsSources.file(".quickjs-ng-revision"))
}

val jniSource = layout.projectDirectory.file("src/main/cpp/aonsoku_qjs_jni.c")
val jdkIncludes = file("${System.getProperty("java.home")}/include")
val hostOs = System.getProperty("os.name")
val macHost = hostOs == "Mac OS X"
val jniPlatform = if (macHost) "darwin" else "linux"
val hostLibrary = layout.buildDirectory.file("host-jni/${System.mapLibraryName("aonsoku_qjs")}")

tasks.register<Exec>("buildHostQuickJSJni") {
    dependsOn(fetchQuickJsNg)
    val quickJsFiles = listOf("dtoa.c", "libregexp.c", "libunicode.c", "quickjs.c")
        .map { quickJsSources.file(it).asFile }
    val output = hostLibrary.get().asFile
    inputs.files(jniSource, fileTree(quickJsSources) { include("*.c", "*.h") }, jdkIncludes)
    inputs.property("hostOs", hostOs)
    inputs.property("hostArch", System.getProperty("os.arch"))
    outputs.file(output)
    commandLine(
        listOf(
            "cc", "-std=gnu11", "-O2", "-fPIC", "-fvisibility=hidden", "-funsigned-char",
            "-DQUICKJS_NG_BUILD", "-D_GNU_SOURCE", if (macHost) "-dynamiclib" else "-shared",
            "-pthread", "-I", jdkIncludes.absolutePath, "-I", jdkIncludes.resolve(jniPlatform).absolutePath,
            "-I", quickJsSources.asFile.absolutePath,
        ) + quickJsFiles.map { it.absolutePath } + listOf(
            jniSource.asFile.absolutePath, "-o", output.absolutePath, "-lm",
        ) + if (macHost) emptyList() else listOf("-ldl"),
    )
    doFirst {
        check(macHost || hostOs == "Linux") { "Host QuickJS JNI requires macOS or Linux" }
        output.parentFile.mkdirs()
    }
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

abstract class BuildCoreBundleAsset @Inject constructor(private val execOperations: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val repository: DirectoryProperty

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val bundleInputs: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @TaskAction
    fun build() {
        val output = assets.file("aonsoku-core.bundle.js").get().asFile
        execOperations.exec {
            workingDir(repository.get().asFile)
            commandLine(
                "node", "packages/core-protocol/scripts/build-bundle.mjs",
                "packages/core/src/quickjs-entry.ts", output.absolutePath,
            )
        }
        output.resolveSibling("${output.name}.map").delete()
    }
}

abstract class BuildContractVectors @Inject constructor(private val execOperations: ExecOperations) : DefaultTask() {
    @get:Internal
    abstract val repository: DirectoryProperty

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val vectorInputs: ConfigurableFileCollection

    @get:OutputFile
    abstract val vectors: RegularFileProperty

    @TaskAction
    fun build() {
        execOperations.exec {
            workingDir(repository.get().asFile)
            commandLine("node", "packages/core/scripts/build-contract-vectors.mjs")
        }
    }
}

val buildCoreBundleAsset = tasks.register<BuildCoreBundleAsset>("buildCoreBundleAsset") {
    repository.set(root)
    bundleInputs.from(
        root.dir("packages/core/src"), root.dir("packages/core-protocol/src"),
        root.file("packages/core-protocol/scripts/build-bundle.mjs"),
        root.file("pnpm-lock.yaml"),
    )
    assets.set(layout.buildDirectory.dir("generated/coreBundleAssets"))
}

val contractVectors = root.file("native/fixtures/core-contract-vectors.json")
val buildContractVectors = tasks.register<BuildContractVectors>("buildContractVectors") {
    repository.set(root)
    vectorInputs.from(
        root.dir("packages/core/src"), root.dir("packages/core-protocol/src"), root.dir("packages/rpc-codegen/src"),
        root.file("packages/core/scripts/build-contract-vectors.mjs"),
        root.file("pnpm-lock.yaml"),
    )
    vectors.set(contractVectors)
}

tasks.withType<Test>().configureEach {
    dependsOn(buildContractVectors)
    inputs.file(contractVectors).withPathSensitivity(PathSensitivity.RELATIVE)
    systemProperty("aonsoku.core.contractVectors", contractVectors.asFile.absolutePath)
}

tasks.matching {
    it.name == "preBuild" ||
        it.name.startsWith("configureCMake") ||
        it.name.startsWith("buildCMake") ||
        it.name.startsWith("externalNativeBuild")
}.configureEach {
    dependsOn(fetchQuickJsNg)
}

androidComponents.onVariants { variant ->
    variant.sources.assets?.addGeneratedSourceDirectory(buildCoreBundleAsset, BuildCoreBundleAsset::assets)
    variant.androidTest?.sources?.assets?.addGeneratedSourceDirectory(buildPhase0Asset, BuildPhase0Asset::assets)
}
