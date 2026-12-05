pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "Aonsoku"

include(":app")
include(":core")
include(":sdk-kotlin")
project(":sdk-kotlin").projectDir = file("../native/sdk-kotlin")
