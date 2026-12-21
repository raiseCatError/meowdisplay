import org.gradle.api.artifacts.component.ModuleComponentIdentifier
import org.gradle.api.artifacts.result.ResolvedComponentResult
import org.gradle.api.artifacts.result.ResolvedDependencyResult

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Release builds take their version and upload key from CI
// (.github/workflows/release-android.yml); nothing secret lives in the repo.
val uploadStoreFile: String? = System.getenv("MEOW_UPLOAD_STORE_FILE")

android {
    namespace = "com.raisecaterror.meowdisplay.android"
    // Current AndroidX needs API 37 to compile against; the app still targets 36.
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        // Confirm against the Play Console listing before the first upload.
        applicationId = "com.raisecaterror.meowdisplay.android"
        minSdk = 29
        // 36 meets Play's current requirement. 37 opts in to Android 17's
        // local-network permission, which this LAN-only app must handle first.
        targetSdk = 36
        versionCode = providers.gradleProperty("meow.versionCode").map(String::toInt).getOrElse(1)
        versionName = providers.gradleProperty("meow.versionName").getOrElse("2.0.0-dev")
    }

    signingConfigs {
        if (uploadStoreFile != null) {
            create("upload") {
                fun required(name: String) = requireNotNull(System.getenv(name)) { "$name is required with MEOW_UPLOAD_STORE_FILE" }
                storeFile = file(uploadStoreFile)
                storePassword = required("MEOW_UPLOAD_STORE_PASSWORD")
                keyAlias = required("MEOW_UPLOAD_KEY_ALIAS")
                keyPassword = required("MEOW_UPLOAD_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Unsigned unless CI provides the upload key.
            signingConfig = signingConfigs.findByName("upload")
        }
        debug {
            applicationIdSuffix = ".debug"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(project(":core"))
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.material3)
    // Fold and hinge bounds for the adaptive controls (foldables, dual screens).
    implementation(libs.androidx.window)
    implementation(libs.androidx.compose.ui.tooling.preview)
    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
}

/**
 * The notices in src/main/assets: third-party/ and every library of the release app. A release build
 * fails while the committed file differs, or a library comes from somewhere whose license nobody read.
 * After a dependency change: `./gradlew :app:writeThirdPartyNotices`, then read the diff.
 */
abstract class ThirdPartyNotices : DefaultTask() {
    @get:Input abstract val libraries: SetProperty<String>
    @get:Input abstract val write: Property<Boolean>
    @get:InputDirectory abstract val texts: DirectoryProperty
    @get:InputFile abstract val appLicense: RegularFileProperty
    @get:Internal abstract val assets: DirectoryProperty

    @TaskAction
    fun run() {
        // Every module of these declares the Apache License 2.0 in its POM (read 2026-12-21).
        val apache = Regex("""androidx\..+|org\.jetbrains\.kotlin:.+|org\.jetbrains\.kotlinx:kotlinx-(coroutines|serialization)-.+""" +
            """|org\.jetbrains:annotations .+|com\.google\.guava:listenablefuture .+|org\.jspecify:jspecify .+""")
        val unknown = libraries.get().filterNot(apache::matches)
        if (unknown.isNotEmpty()) throw GradleException("Read the license of $unknown, then add it to app/third-party and ThirdPartyNotices")
        val (header, licenses) = texts.get().asFile.listFiles()!!.sorted().map { it.readText().trim('\n') }.let { it.first() to it.drop(1) }
        val text = (listOf(header, libraries.get().sorted().joinToString("\n")) + licenses)
            .joinToString("\n\n" + "=".repeat(78) + "\n\n", postfix = "\n")
        for ((name, expected) in listOf("ThirdPartyNotices.txt" to text, "LICENSE" to appLicense.get().asFile.readText())) {
            val file = assets.get().asFile.resolve(name)
            if (write.get()) {
                file.writeText(expected)
            } else if (!file.isFile || file.readText() != expected) {
                throw GradleException("$file is out of date: run ./gradlew :app:writeThirdPartyNotices and read the diff")
            }
        }
    }
}

androidComponents.onVariants(androidComponents.selector().withBuildType("release")) { variant ->
    val modules = variant.runtimeConfiguration.incoming.resolutionResult.rootComponent.map { root ->
        val seen = mutableSetOf<ResolvedComponentResult>()
        fun visit(component: ResolvedComponentResult) {
            if (!seen.add(component)) return
            component.dependencies.filterIsInstance<ResolvedDependencyResult>().forEach { visit(it.selected) }
        }
        visit(root)
        seen.mapNotNull { it.id as? ModuleComponentIdentifier }.filterNot { it.module.endsWith("-bom") }
            .map { "${it.group}:${it.module} ${it.version}" }.toSet()
    }
    fun ThirdPartyNotices.configure(writes: Boolean) {
        libraries.set(modules)
        write.set(writes)
        texts.set(layout.projectDirectory.dir("third-party"))
        appLicense.set(rootProject.layout.projectDirectory.file("../LICENSE"))
        assets.set(layout.projectDirectory.dir("src/main/assets"))
    }
    tasks.register<ThirdPartyNotices>("writeThirdPartyNotices") { configure(writes = true) }
    val check = tasks.register<ThirdPartyNotices>("checkThirdPartyNotices") { configure(writes = false) }
    tasks.matching { it.name == "preReleaseBuild" }.configureEach { dependsOn(check) }
}
