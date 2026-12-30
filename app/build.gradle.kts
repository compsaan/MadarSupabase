import java.util.Properties
val versionProps = Properties().apply { rootProject.file("version.properties").inputStream().use { load(it) } }
plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
// Push config is applied only when Madar's own google-services.json is present,
// so the app still builds safely before Firebase setup is finished.
if (file("google-services.json").exists()) { apply(plugin = "com.google.gms.google-services") }
android {
    namespace = "com.compsaan.madar.supabase"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.compsaan.madar.supabase"
        minSdk = 26
        targetSdk = 35
        versionCode = versionProps.getProperty("versionCode").toInt()
        versionName = versionProps.getProperty("versionName")
    }
    signingConfigs {
        create("release") {
            storeFile = rootProject.file("signing/madar-supabase-release.jks")
            storePassword = System.getenv("MADAR_STORE_PASSWORD") ?: ""
            keyAlias = "madar"
            keyPassword = System.getenv("MADAR_KEY_PASSWORD") ?: ""
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
    }
    buildFeatures { buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}
dependencies {
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("androidx.fragment:fragment-ktx:1.8.5")
    implementation("androidx.webkit:webkit:1.12.1")
    implementation(platform("com.google.firebase:firebase-bom:33.5.1"))
    implementation("com.google.firebase:firebase-messaging")
    implementation("androidx.credentials:credentials:1.3.0")
    implementation("androidx.credentials:credentials-play-services-auth:1.3.0")
    implementation("com.google.android.libraries.identity.googleid:googleid:1.1.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
}

// Notification small icon as PNG in every density (some OEMs render a
// vector small icon as a blank white square in background FCM messages).
val decodeStatIcon by tasks.registering {
    doLast {
        for (d in listOf("mdpi","hdpi","xhdpi","xxhdpi","xxxhdpi")) {
            val src = rootProject.file("icons/ic_stat_$d.png.b64")
            if (src.exists()) {
                val out = project.file("src/main/res/drawable-$d/ic_stat_madar_png.png")
                out.parentFile.mkdirs()
                out.writeBytes(java.util.Base64.getDecoder().decode(src.readText().trim()))
            }
        }
    }
}
tasks.named("preBuild") { dependsOn(decodeStatIcon) }
