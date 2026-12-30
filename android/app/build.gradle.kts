import java.util.zip.GZIPInputStream
import javax.inject.Inject

plugins {
    alias(libs.plugins.android)
    alias(libs.plugins.compose)
}

// -Pabis=arm64-v8a builds one alone.
val architectures: List<String> = providers.gradleProperty("abis").getOrElse("arm64-v8a,armeabi-v7a,x86_64").split(",")

android {
    namespace = "io.github.mohammadmrd.earshot"
    compileSdk { version = release(37) { minorApiLevel = 1 } }
    ndkVersion = "29.0.14206865"
    defaultConfig {
        applicationId = "io.github.mohammadmrd.earshot"
        minSdk = 26
        targetSdk = 37
        versionCode = 3
        versionName = "0.3.0"
        // Libraries bring more, but the recognizer is only built for these.
        ndk { abiFilters += architectures }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    buildFeatures { compose = true }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            // Installable for tests. A published APK has to be signed again with the real key.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    // The recorded test sentences are shared with the Mac app.
    sourceSets.getByName("androidTest").assets.directories.add("../../mac/Tests/fixtures")
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.ui.tooling.preview)
    debugImplementation(libs.compose.ui.tooling)
    debugImplementation(libs.compose.ui.test.manifest)
    implementation(libs.activity.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.core.ktx)
    implementation(libs.datastore.preferences)
    implementation(libs.navigation3.runtime)
    implementation(libs.navigation3.ui)
    implementation(libs.graphics.shapes)
    implementation(libs.coroutines.android)
    testImplementation(libs.junit)
    testImplementation(libs.json)
    androidTestImplementation(platform(libs.compose.bom))
    androidTestImplementation(libs.compose.ui.test)
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.junit)
}

val repo: Directory = rootProject.layout.projectDirectory.dir("..")

/** The recognizer and its JNI layer, one library per ABI. */
abstract class NativeLibraries @Inject constructor(private val exec: ExecOperations) : DefaultTask() {
    @get:InputFiles @get:PathSensitive(PathSensitivity.RELATIVE) abstract val sources: ConfigurableFileCollection
    @get:InputFile @get:PathSensitive(PathSensitivity.NONE) abstract val script: RegularFileProperty
    @get:Input abstract val abis: ListProperty<String>
    @get:Input abstract val minSdk: Property<Int>
    @get:Internal abstract val ndk: DirectoryProperty
    @get:Input abstract val ndkVersion: Property<String>
    @get:Internal abstract val cargoTarget: DirectoryProperty
    @get:OutputDirectory abstract val output: DirectoryProperty
    @TaskAction fun build() {
        exec.exec {
            commandLine(listOf("bash", script.get().asFile.path, output.get().asFile.path) + abis.get())
            environment("NDK", ndk.get().asFile.path)
            environment("API", minSdk.get())
            environment("CARGO_TARGET_DIR", cargoTarget.get().asFile.path)
        }
    }
}

/** The pack list, from the same source as the web app's, and the small models. */
abstract class SpeechAssets @Inject constructor(private val exec: ExecOperations) : DefaultTask() {
    @get:InputFile @get:PathSensitive(PathSensitivity.NONE) abstract val packs: RegularFileProperty
    @get:InputFiles @get:PathSensitive(PathSensitivity.NAME_ONLY) abstract val models: ConfigurableFileCollection
    @get:InputFiles @get:PathSensitive(PathSensitivity.NAME_ONLY) abstract val licenses: ConfigurableFileCollection
    @get:OutputDirectory abstract val output: DirectoryProperty
    @TaskAction fun build() {
        val dir = output.get().asFile
        val list = dir.resolve("packs.json")
        list.outputStream().use { out ->
            exec.exec {
                commandLine("node", "--input-type=module", "-e",
                    "const {MODELS, BASE} = await import(process.argv[1]); console.log(JSON.stringify({base: BASE, models: MODELS.map(({file, name, langs, bytes, sha256}) => ({file, name, langs, bytes, sha256}))}))",
                    packs.get().asFile.toURI().toString().replaceFirst("file:/", "file:///"))
                standardOutput = out
            }
        }
        for (f in models) GZIPInputStream(f.inputStream()).use { from -> dir.resolve(f.name.removeSuffix(".gz")).outputStream().use { from.copyTo(it) } }
        for (f in licenses) f.copyTo(dir.resolve("licenses/tinyasr-" + f.name), overwrite = true)
    }
}

val nativeLibraries = tasks.register<NativeLibraries>("nativeLibraries") {
    script = layout.projectDirectory.file("src/main/native/build.sh")
    sources.from(layout.projectDirectory.file("src/main/native/jni.c"))
    sources.from(fileTree(repo.dir("mac/vendor/tinyasr")) { include("src/**", "include/**", "Cargo.*") })
    abis = architectures
    minSdk = 26
    ndk = androidComponents.sdkComponents.ndkDirectory
    ndkVersion = "29.0.14206865"
    cargoTarget = rootProject.layout.buildDirectory.dir("cargo")
}
val speechAssets = tasks.register<SpeechAssets>("speechAssets") {
    packs = repo.file("web/public/packs.js")
    models.from(listOf("silero_vad.onnx.gz", "tinylid.bin.gz", "tinypar.tpar.gz").map { repo.file("web/public/vendor/$it") })
    licenses.from(repo.file("web/public/vendor/LICENSE"), repo.file("web/public/vendor/LICENSE-EXCEPTION.md"))
}
androidComponents.onVariants { variant ->
    variant.sources.jniLibs?.addGeneratedSourceDirectory(nativeLibraries, NativeLibraries::output)
    variant.sources.assets?.addGeneratedSourceDirectory(speechAssets, SpeechAssets::output)
}
