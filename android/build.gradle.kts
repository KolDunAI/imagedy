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

// onnxruntime_v2 brings ONNX Runtime 1.23.2 for Android, which uses SME2
// instructions on every processor with SME and crashes (SIGILL) on the ones
// without SME2, for example when a project is opened
// (github.com/microsoft/onnxruntime/issues/26377). 1.22.0 has no SME code and
// is the version the package bundles for Windows and Linux.
allprojects {
    configurations.configureEach {
        resolutionStrategy.force("com.microsoft.onnxruntime:onnxruntime-android:1.22.0")
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
