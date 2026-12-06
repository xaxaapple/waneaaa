// Maven Central rate-limits GitHub Actions runners (HTTP 429/403). Google's read-only copy of Maven
// Central is tried before the real one, which stays as a fallback.

pluginManagement {
    repositories {
        google()
        maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2/") }
        mavenCentral()
        gradlePluginPortal()
    }
}
dependencyResolutionManagement {
    repositories {
        google()
        maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2/") }
        mavenCentral()
    }
}
rootProject.name = "WinCoreCheck"
include(":app")
