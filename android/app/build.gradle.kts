plugins {
    id("com.android.application")
}

android {
    namespace = "dev.wincore.check"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.wincore.check"
        minSdk = 29
        targetSdk = 34 // >= 29 on purpose: the test must run under the same SELinux rules as the real app
        versionCode = 1
        versionName = "0.1"
        ndk { abiFilters += "arm64-v8a" }
    }

    // The test programs are executables named lib*.so. They must be extracted to
    // nativeLibraryDir, the one place an app (targetSdk >= 29) may exec files from.
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
