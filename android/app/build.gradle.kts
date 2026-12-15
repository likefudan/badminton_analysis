plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// The Swift side (android/native: AnalysisKit + the JNI layer) is built by scripts/android/build_native.sh
// into build/swift/: jniLibs (libBANative.so, the Swift runtime, libc++_shared.so) and assets (AnalysisKit's
// resources; for debug builds also the golden fixture of the self-test).
val swiftOut = layout.buildDirectory.dir("swift")
val buildSwift by tasks.registering(Exec::class) {
    val root = rootProject.projectDir.parentFile
    commandLine("bash", "${root}/scripts/android/build_native.sh", swiftOut.get().asFile.absolutePath)
    inputs.dir("${root}/ios/AnalysisKit/Sources")
    inputs.dir("${rootProject.projectDir}/native/Sources")
    inputs.file("${rootProject.projectDir}/native/Package.swift")
    inputs.file("${root}/ios/BadmintonAnalysis/Analysis/Checkpoint.swift")  // linked into native/Sources/BANative/Shared
    inputs.file("${root}/scripts/android/build_native.sh")
    inputs.file("${rootProject.projectDir}/gradle/libs.versions.toml")
    outputs.dir(swiftOut)
}

// The texts in English and Traditional Chinese: the iPhone app's string catalogs (scripts/android/make_l10n.py)
val l10nOut = layout.buildDirectory.dir("l10n")
val makeL10n by tasks.registering(Exec::class) {
    val root = rootProject.projectDir.parentFile
    commandLine("python3", "${root}/scripts/android/make_l10n.py", l10nOut.get().asFile.absolutePath)
    inputs.file("${root}/ios/BadmintonAnalysis/App/Localizable.xcstrings")
    inputs.file("${root}/ios/BadmintonAnalysis/App/Terms.xcstrings")
    inputs.file("${projectDir}/l10n-extra.json")
    inputs.file("${root}/scripts/android/make_l10n.py")
    outputs.dir(l10nOut)
}

android {
    namespace = "dev.llmat.badmintonanalysis"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    defaultConfig {
        applicationId = "dev.llmat.badmintonanalysis"
        minSdk = 28
        targetSdk = 36
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += "arm64-v8a" }
    }
    sourceSets {
        getByName("main") {
            jniLibs.directories.add(swiftOut.get().dir("jniLibs").asFile.path)
            assets.directories.add(swiftOut.get().dir("assets").asFile.path)
            assets.directories.add(l10nOut.get().asFile.path)
        }
    }
    buildTypes {
        release { isMinifyEnabled = false }
    }
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    packaging { jniLibs { useLegacyPackaging = false } }
}

tasks.named("preBuild") { dependsOn(buildSwift, makeL10n) }

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.litert)  // libLiteRt.so, which libBANative.so calls (LiteRT C API)
    implementation(libs.media3.transformer)  // the rally videos, full.mp4, the stroke clips
    implementation(libs.media3.effect)
    implementation(libs.media3.common)
    implementation(libs.media3.exoplayer)  // the result page's videos
    implementation(libs.media3.ui)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.material3)
    implementation(libs.compose.icons)
    implementation(libs.compose.ui.tooling.preview)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.junit)
}
