plugins {
    id("com.android.application")
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.mobile_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.mobile_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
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

// Flutter generates dev plugins in the main registrant, but excludes them from release classpaths.
val integrationTestRegistration = Regex(
    """(?m)^[ \t]*try \{\r?\n[ \t]*flutterEngine\.getPlugins\(\)\.add\(new dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin\(\)\);\r?\n[ \t]*\} catch \(Exception e\) \{\r?\n[ \t]*Log\.e\(TAG, "Error registering plugin integration_test, dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin", e\);\r?\n[ \t]*\}\r?\n?"""
)

tasks.configureEach {
    if (name == "compileReleaseJavaWithJavac") {
        doFirst {
            val registrant = project.file(
                "src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java"
            )
            if (!registrant.isFile) {
                throw org.gradle.api.GradleException(
                    "Generated Android plugin registrant is missing: ${registrant.path}"
                )
            }

            val source = registrant.readText()
            val releaseSource = integrationTestRegistration.replace(source, "")
            if (
                releaseSource == source &&
                source.contains("dev.flutter.plugins.integration_test.IntegrationTestPlugin")
            ) {
                throw org.gradle.api.GradleException(
                    "Could not exclude the dev-only integration_test registration from the release build."
                )
            }
            if (releaseSource != source) {
                registrant.writeText(releaseSource)
            }
        }
    }
}
