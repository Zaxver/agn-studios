plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.zaxver.agn_app"
    // v1.4.5：编译版本固定 Android 17（API 37，SDK 目录名 android-37.0 由
    // AGP 9 自动解析）——不再跟随 flutter.compileSdkVersion（验收要求）
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.zaxver.agn_app"
        // v1.4.5（验收定稿）：最小 Android 13（API 33）· 编译 Android 17
        // （API 37）· 目标 Android 16（API 36）。targetSdk 36 起 edge-to-edge
        // 强制生效，页面均已用 SafeArea/AppBar 处理系统插边。
        minSdk = 33
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
    // v1.4.4：Shizuku / Dhizuku 官方 SDK——OOBE 工作模式授权真正调起
    // "是否允许 xxx 使用 Shizuku" 系统弹窗（此前只能跳转 Shizuku app 手动授权）
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    implementation("io.github.iamr0s:Dhizuku-API:2.5.4")
}
