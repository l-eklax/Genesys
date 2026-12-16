plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "app.genesys"
    compileSdk = 34
    ndkVersion = "26.1.10909125"

    defaultConfig {
        applicationId = "app.genesys"
        minSdk = 24
        targetSdk = 33
        versionCode = 10
        versionName = "1.0"
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
    }
    buildTypes { release { isMinifyEnabled = false } }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    externalNativeBuild { ndkBuild { path = file("src/main/jni/Android.mk") } }
    // движок обхода (libbyedpi.so) запускается как отдельный процесс — библиотеки должны быть распакованы на диск
    packaging { jniLibs { useLegacyPackaging = true } }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.09.03"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.animation:animation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.9.2")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}

// ---------------------------------------------------------------------------------------------
// Нативные части (туннель hev-socks5-tunnel и движок ByeDPI) скачиваются и собираются при
// синхронизации Gradle в Android Studio. Нужны: установленный git и NDK 26.1.10909125
// (Android Studio → Settings → SDK Manager → SDK Tools → NDK (Side by side)).
// ---------------------------------------------------------------------------------------------
fun sh(vararg cmd: String) {
    val p = ProcessBuilder(*cmd).redirectErrorStream(true).start()
    p.inputStream.bufferedReader().forEachLine { println(it) }
    if (p.waitFor() != 0) throw GradleException("Команда завершилась с ошибкой: " + cmd.joinToString(" ") + "\nУстановите git (git-scm.com) и повторите синхронизацию.")
}

val hevDir = file("src/main/jni/hev-socks5-tunnel")
if (!hevDir.exists()) {
    sh("git", "clone", "--recursive", "--depth", "1", "--shallow-submodules", "https://github.com/heiher/hev-socks5-tunnel", hevDir.absolutePath)
}

val abiTriples = mapOf(
    "arm64-v8a" to "aarch64-linux-android",
    "armeabi-v7a" to "armv7a-linux-androideabi"
)
val jniLibsDir = file("src/main/jniLibs")
if (abiTriples.keys.any { !File(jniLibsDir, "$it/libbyedpi.so").exists() }) {
    val srcDir = rootProject.file("third_party/byedpi")
    if (!srcDir.exists()) sh("git", "clone", "--depth", "1", "https://github.com/hufrea/byedpi", srcDir.absolutePath)
    val ndk = try { android.ndkDirectory } catch (e: Throwable) { File(System.getenv("ANDROID_NDK_HOME") ?: "") }
    if (!ndk.exists()) throw GradleException("NDK не найден: " + ndk + ". Установите NDK 26.1.10909125 в SDK Manager → SDK Tools → NDK (Side by side) и синхронизируйте проект.")
    val os = System.getProperty("os.name").lowercase()
    val win = os.contains("win")
    val host = if (win) "windows-x86_64" else if (os.contains("mac")) "darwin-x86_64" else "linux-x86_64"
    val bin = File(ndk, "toolchains/llvm/prebuilt/$host/bin")
    val sources = srcDir.listFiles { f -> f.extension == "c" && !f.name.startsWith("win_") }!!.map { it.absolutePath }
    for ((abi, triple) in abiTriples) {
        val out = File(jniLibsDir, "$abi/libbyedpi.so")
        out.parentFile.mkdirs()
        var ok = false
        for (api in listOf(24, 29, 30)) {
            // clang вызывается напрямую с --target (то же, что делают *-clang(.cmd) обёртки NDK) — без cmd /c и проблем с пробелами/кириллицей в путях
            val clang = File(bin, "clang" + (if (win) ".exe" else "")).absolutePath
            val cmd = listOf(clang, "--target=" + triple + api, "-O2", "-std=gnu99", "-D_GNU_SOURCE", "-I" + srcDir.absolutePath, "-fPIE", "-pie", "-o", out.absolutePath) + sources
            val p = ProcessBuilder(cmd).redirectErrorStream(true).start()
            val log = p.inputStream.bufferedReader().readText()
            if (p.waitFor() == 0) { ok = true; break } else if (api == 30) println(log)
        }
        if (!ok) throw GradleException("ByeDPI не собрался для $abi (лог выше)")
        println("ByeDPI $abi OK")
    }
}
