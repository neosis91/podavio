import io.sentry.android.gradle.extensions.SentryPluginExtension
import java.io.File
import java.io.FileInputStream
import java.util.Properties
import java.util.concurrent.TimeUnit

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
    // Appliqué plus bas, seulement si SENTRY_AUTH_TOKEN est défini.
    // Sans jeton, le plugin télécharge sentry-cli : le build F-Droid ne le fait pas.
    id("io.sentry.android.gradle") apply false
}

// Premier titre ## AAAA.M.N de CHANGELOG.md, et son code AAAAMMPP00.
// Les deux derniers chiffres restent à 00 : une bêta GitHub prend 01 à 99.
fun publishedVersion(): Pair<String, Int>? {
    val changelog = rootProject.file("../CHANGELOG.md")
    if (!changelog.isFile) return null
    val match = Regex(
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

// Même base que la bêta : la prochaine version du journal, suffixe -debug.
// Le code est celui de la future stable. Sans Python, le debug reste 0.1.0.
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

val releaseStoreFile = signingValue("ANDROID_KEYSTORE_PATH", "storeFile")?.let { path ->
    // file() rend toujours un chemin absolu, donc isAbsolute ne distingue plus
    // un chemin relatif à android/ (upload-keystore.jks).
    val asFile = File(path)
    if (asFile.isAbsolute) asFile else rootProject.file(path)
}
val hasReleaseSigning =
    releaseStoreFile != null &&
        releaseStoreFile.exists() &&
        !signingValue("ANDROID_KEY_ALIAS", "keyAlias").isNullOrBlank() &&
        !signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword").isNullOrBlank() &&
        !signingValue("ANDROID_KEY_PASSWORD", "keyPassword").isNullOrBlank()

android {
    namespace = "org.podavio.app"
    // Flutter reste à 36 ; flutter_local_notifications et androidx.core exigent 37.
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        multiDexEnabled = true
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "org.podavio.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Sentry Flutter 10 exige l'API 26, le même plancher que SimpMusic.
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        // versionName = tag CalVer, mois sans zéro (2026.9.12).
        // versionCode = AAAAMMPP00, identique sur chaque APK.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appName"] = "Podavio"
        externalNativeBuild {
            cmake {
                // Dernier -O de la ligne : le variant debug ne laisse pas la
                // conversion en -O0.
                cppFlags += "-O3"
            }
        }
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
            // À côté de la version finale : flutter run n’écrase pas l’APK publié.
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appName"] = "Podavio debug"
        }
        getByName("profile") {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appName"] = "Podavio debug"
        }
        release {
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                // Local / sans secrets : debug (pas pour une release publique).
                signingConfigs.getByName("debug")
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    packaging {
        jniLibs {
            // AGP laisse les .so non compressés. Les compresser réduit l’APK ;
            // extractNativeLibs reste vrai pour qu’ils soient extraits à l’installation.
            useLegacyPackaging = true
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // MediaBrowserServiceCompat + MediaSessionCompat pour Android Auto.
    implementation("androidx.media:media:1.7.1")
    testImplementation("junit:junit:4.13.2")
}

// R8 est activé sur la release Flutter. Le plugin, et donc sentry-cli,
// ne sont chargés que pour la release GitHub, qui a le jeton.
val sentryAuthToken = System.getenv("SENTRY_AUTH_TOKEN")?.takeIf { it.isNotBlank() }

if (sentryAuthToken != null) {
    apply(plugin = "io.sentry.android.gradle")
    extensions.configure(SentryPluginExtension::class.java) {
        org.set("podavio")
        projectName.set("podavio")
        url.set("https://de.sentry.io")
        ignoredBuildTypes.set(setOf("debug"))
        autoInstallation.enabled = false
        telemetry.set(false)
        authToken.set(sentryAuthToken)
        includeProguardMapping.set(true)
        autoUploadProguardMapping.set(true)
        uploadNativeSymbols.set(true)
    }
}

// pubspec reste 0.1.0+1. Sans --build-number, la release prend le CalVer
// du journal, pour que l’APK F-Droid porte AAAAMMPP00 et non 1.
// Le debug et le profile prennent AAAA.M.N-debug, la même base que la bêta.
val published = publishedVersion()
val debugPublished = debugVersion()
if (flutter.versionCode == 1) {
    androidComponents {
        if (published != null) {
            onVariants(selector().withBuildType("release")) { variant ->
                variant.outputs.forEach { output ->
                    output.versionName.set(published.first)
                    output.versionCode.set(published.second)
                }
            }
        }
        if (debugPublished != null) {
            listOf("debug", "profile").forEach { buildType ->
                onVariants(selector().withBuildType(buildType)) { variant ->
                    variant.outputs.forEach { output ->
                        output.versionName.set(debugPublished.first)
                        output.versionCode.set(debugPublished.second)
                    }
                }
            }
        }
    }
}

// Sync montre. play-services-wearable n’entre pas dans le build F-Droid.
// Activé par -PpodavioWear=true (ORG_GRADLE_PROJECT_podavioWear dans la
// release GitHub). Pas de wearApp() : l’APK montre reste un artefact à part.
val podavioWear = providers.gradleProperty("podavioWear").orNull == "true"
if (podavioWear) {
    android.sourceSets.named("main").configure {
        kotlin.srcDir("src/wear/kotlin")
        res.srcDir("src/wear/res")
    }
    dependencies {
        implementation(project(":wear-protocol"))
        implementation("com.google.android.gms:play-services-wearable:19.0.0")
    }
    androidComponents {
        onVariants(selector().all()) { variant ->
            variant.sources.manifests.addStaticManifestFile("src/wear/AndroidManifest.xml")
        }
    }
}
