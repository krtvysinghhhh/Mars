plugins {
    id("com.android.application") version "8.7.0"
    id("org.jetbrains.kotlin.android") version "2.0.21"
}

android {
    namespace = "app.mars.companion"
    compileSdk = 35
    defaultConfig {
        applicationId = "app.mars.companion"
        minSdk = 28
        targetSdk = 35
        versionCode = 1
        versionName = "0.3.0"
    }
}
