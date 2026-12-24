import org.jetbrains.intellij.platform.gradle.TestFrameworkType
import org.jetbrains.intellij.platform.gradle.tasks.VerifyPluginTask.FailureLevel
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.intellij.platform")
}

group = "dev.palette"
version = providers.gradleProperty("pluginVersion").get()

repositories {
    mavenCentral()
    intellijPlatform {
        defaultRepositories()
    }
}

dependencies {
    intellijPlatform {
        intellijIdea(providers.gradleProperty("platformVersion"))
        testFramework(TestFrameworkType.Platform)
    }

    // The IntelliJ Platform provides the Kotlin runtime at runtime; only tests
    // get a stdlib on their runtime classpath.
    compileOnly(kotlin("stdlib"))
    testImplementation(kotlin("stdlib"))
    testImplementation("junit:junit:4.13.2")
}

// Compile with the Gradle JVM but emit Java 21 bytecode so the plugin runs on
// IntelliJ 2024.3+ (JBR 21) as well as current releases.
java {
    sourceCompatibility = JavaVersion.VERSION_21
    targetCompatibility = JavaVersion.VERSION_21
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_21)
    }
}

intellijPlatform {
    buildSearchableOptions = false

    pluginConfiguration {
        version.set(providers.gradleProperty("pluginVersion"))
        ideaVersion {
            sinceBuild.set("243")
            untilBuild.set(provider { null })
        }
    }

    pluginVerification {
        failureLevel = listOf(
            FailureLevel.COMPATIBILITY_PROBLEMS,
            FailureLevel.OVERRIDE_ONLY_API_USAGES,
        )
        ides {
            create("IC", "2024.3")
            current()
        }
    }
}

tasks.register<Copy>("copyPluginJar") {
    group = "build"
    description = "Copies the composed plugin JAR to Resources/Integrations/intellij."
    dependsOn("composedJar")
    from(tasks.named("composedJar"))
    into(rootProject.file("../../Resources/Integrations/intellij"))
    rename { "palette-theme-sync.jar" }
}
