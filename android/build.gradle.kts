allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// NOTE: onnxruntime 1.4.1 pins compileSdkVersion 33 in its own
// build.gradle; AGP 9 reads compileSdk during evaluation, so it cannot
// be raised from here. Instead, AndroidX dependencies are pinned below
// to versions compatible with SDK 33 (see android/gradle.properties).
subprojects {
    if (project.name == "onnxruntime") {
        configurations.configureEach {
            resolutionStrategy {
                force(
                    "androidx.fragment:fragment:1.6.2",
                    "androidx.window:window:1.1.0",
                    "androidx.window:window-java:1.1.0",
                    "androidx.lifecycle:lifecycle-runtime:2.6.2",
                    "androidx.lifecycle:lifecycle-runtime-ktx:2.6.2",
                    "androidx.lifecycle:lifecycle-viewmodel:2.6.2",
                    "androidx.lifecycle:lifecycle-viewmodel-savedstate:2.6.2",
                    "androidx.lifecycle:lifecycle-livedata:2.6.2",
                    "androidx.lifecycle:lifecycle-livedata-core:2.6.2",
                    "androidx.lifecycle:lifecycle-livedata-core-ktx:2.6.2",
                    "androidx.lifecycle:lifecycle-process:2.6.2",
                    "androidx.core:core:1.9.0",
                    "androidx.core:core-ktx:1.9.0",
                    "androidx.exifinterface:exifinterface:1.3.7",
                    "androidx.annotation:annotation:1.7.1",
                    "androidx.annotation:annotation-experimental:1.3.0",
                )
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
