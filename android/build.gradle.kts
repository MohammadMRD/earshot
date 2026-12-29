// The Android plugin brings its own Kotlin; this line picks ours.
buildscript {
    repositories { google(); mavenCentral() }
    dependencies { classpath(libs.kotlin.gradle) }
}
plugins {
    alias(libs.plugins.android) apply false
    alias(libs.plugins.compose) apply false
}
