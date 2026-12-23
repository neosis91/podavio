import java.io.File
import java.io.FileInputStream
import java.util.Properties
import java.util.concurrent.TimeUnit

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.20"
}

fun publishedVersion(): Pair<String, Int>? {
    val changelog = rootProject.file("../CHANGELOG.md")
    if (!changelog.isFile) return null
    val match =
        Regex(
            """^## \[?(\d{4})\.(\d+)\.(\d+)\]?(?:\s+-\s+\d{4}-\d{2}-\d{2})?\s*$""",
            RegexOption.MULTILINE,
        ).find(changelog.readText()) ?: return null
    val year = match.groupValues[1].toInt()
    val month = match.groupValues[2].toInt()
    val patch = match.groupValues[3].toInt()
    if (month !in 1..12 || patch > 99) return null
    val name = "${match.groupValues[1]}.${match.groupValues[2]}.${match.groupValues[3]}"
    return name to (year * 1_000_000 + month * 10_000 + patch * 100)
}

fun debugVersion(): Pair<String, Int>? {
    val script = rootProject.file("../tool/changelog.py")
    if (!script.isFile) return null
    return try {
        val process = ProcessBuilder("python3", script.absolutePath, "debug-version")
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
        val finished = process.waitFor(15, TimeUnit.SECONDS)
        if (!finished || process.exitValue() != 0) {
            process.destroy()
            return null
        }
        val lines = process.inputStream.bufferedReader().readLines()
        if (lines.size < 2) return null
        val code = lines[1].toIntOrNull() ?: return null
        lines[0] to code
    } catch (_: Exception) {
        null
    }
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

fun signingValue(envName: String, propName: String): String? {
    val fromEnv = System.getenv(envName)?.takeIf { it.isNotBlank() }
    if (fromEnv != null) return fromEnv
    return keystoreProperties.getProperty(propName)?.takeIf { it.isNotBlank() }
}

val releaseStoreFile =
    signingValue("ANDROID_KEYSTORE_PATH", "storeFile")?.let { path ->
        val asFile = File(path)
        if (asFile.isAbsolute) asFile else rootProject.file(path)
    }
val hasReleaseSigning =
    releaseStoreFile != null &&
        releaseStoreFile.exists() &&
        !signingValue("ANDROID_KEY_ALIAS", "keyAlias").isNullOrBlank() &&
        !signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword").isNullOrBlank() &&
        !signingValue("ANDROID_KEY_PASSWORD", "keyPassword").isNullOrBlank()

val published = publishedVersion()
val debugPublished = debugVersion()

android {
    namespace = "org.podavio.app"
    compileSdk = 37

    defaultConfig {
        // Même identifiant que le téléphone : la couche Wear exige les deux,
        // sur deux appareils. Le suffixe debug suit celui de l’app téléphone.
        applicationId = "org.podavio.app"
        minSdk = 30
        targetSdk = 35
        versionCode = System.getenv("PODAVIO_VERSION_CODE")?.toIntOrNull()
            ?: published?.second
            ?: 1
        versionName = System.getenv("PODAVIO_VERSION_NAME")?.takeIf { it.isNotBlank() }
            ?: published?.first
            ?: "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
                keyAlias = signingValue("ANDROID_KEY_ALIAS", "keyAlias")
                keyPassword = signingValue("ANDROID_KEY_PASSWORD", "keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
        }
        release {
            signingConfig =
                if (hasReleaseSigning) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
        }
    }

    buildFeatures {
        compose = true
    }

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// La release garde le CalVer publié. Le debug prend la même base que la bêta.
if (debugPublished != null && System.getenv("PODAVIO_VERSION_CODE").isNullOrBlank()) {
    androidComponents {
        onVariants(selector().withBuildType("debug")) { variant ->
            variant.outputs.forEach { output ->
                output.versionName.set(debugPublished.first)
                output.versionCode.set(debugPublished.second)
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation(project(":wear-protocol"))
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.wear.compose:compose-foundation:1.7.1")
    implementation("androidx.wear.compose:compose-material:1.7.1")
    implementation("androidx.wear:wear-ongoing:1.1.0")
    implementation("androidx.wear:wear-input:1.2.0")
    implementation("androidx.core:core-ktx:1.16.0")
    implementation("androidx.media3:media3-exoplayer:1.8.0")
    implementation("androidx.media3:media3-session:1.8.0")
    implementation("androidx.work:work-runtime-ktx:2.10.1")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("com.google.android.gms:play-services-wearable:19.0.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.10.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4:1.7.8")
    debugImplementation("androidx.compose.ui:ui-test-manifest:1.7.8")
}
