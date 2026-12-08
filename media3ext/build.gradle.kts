import com.android.build.gradle.internal.tasks.factory.dependsOn

plugins {
    alias(libs.plugins.androidLibrary)
    alias(libs.plugins.kotlinAndroid)
    alias(libs.plugins.mavenPublish)
}

android {
    namespace = "io.github.anilbeesetti.nextlib.media3ext"
    compileSdk = libs.versions.androidCompileSdk.get().toInt()
    ndkVersion = libs.versions.ndk.get()

    defaultConfig {

        minSdk = libs.versions.media3MinSdk.get().toInt()
        consumerProguardFiles("consumer-rules.pro")
        externalNativeBuild {
            cmake {
                cppFlags("")
            }
        }

        ndk {
            abiFilters += listOf("x86", "x86_64", "armeabi-v7a", "arm64-v8a")
        }
    }

    val media3Version = libs.versions.androidxMedia3.get()
    val media3CompatDir = if (media3Version.startsWith("1.8.")) "src/media3_1_8/java" else "src/media3_1_10/java"
    sourceSets {
        getByName("main") {
            java.srcDir(media3CompatDir)
            assets.srcDir(rootProject.file("dovi/licenses"))
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        /// Set JVM target to 17
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    externalNativeBuild {
        cmake {
            path("src/main/cpp/CMakeLists.txt")
            version = libs.versions.cmake.get()
        }
    }
}

androidComponents {
    onVariants { variant ->
        variant.sources.assets?.addStaticSourceDirectory(rootProject.file("ffmpeg/output/licenses").absolutePath)
    }
}

// Gradle task to setup ffmpeg
val ffmpegSetup by tasks.registering(Exec::class) {
    workingDir = file("../ffmpeg")
    // export ndk path and run bash script
    environment("ANDROID_SDK_HOME", android.sdkDirectory.absolutePath)
    environment("ANDROID_NDK_HOME", android.ndkDirectory.absolutePath)
    environment("ANDROID_CMAKE_VERSION", libs.versions.cmake.get())
    commandLine("bash", "setup.sh")
}

// Builds the Dolby Vision RPU parser static libraries (requires rustup; see dovi/rust-toolchain.toml).
val doviSetup by tasks.registering(Exec::class) {
    workingDir = file("../dovi")
    commandLine("bash", "build.sh")
}

tasks.configureEach {
    if (name == "preBuild" || name.startsWith("configureCMake") || name.startsWith("buildCMake")) {
        dependsOn(ffmpegSetup, doviSetup)
    }
}

android.testOptions.unitTests.isIncludeAndroidResources = true

// Optional Linux host JNI integration tests. Does not launch an Android emulator.
val hostDemuxer by tasks.registering(Exec::class) {
    workingDir = rootDir
    commandLine("bash", "media3ext/src/test/native/build.sh")
}
if (providers.gradleProperty("nextlibHostTests").isPresent) {
    tasks.withType<Test>().configureEach {
        dependsOn(hostDemuxer)
        systemProperty("nextlib.host.library", rootDir.resolve("build/host/libnextlib_demux_test.so").absolutePath)
        systemProperty("nextlib.sample.dir", providers.gradleProperty("nextlibSamples").getOrElse("/tmp/nextlib-samples"))
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.17")
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.google.errorprone.annotations)
    implementation(libs.androidx.annotation)
    compileOnly(libs.checker.qual)
    compileOnly(libs.kotlin.annotations.jvm)
}
