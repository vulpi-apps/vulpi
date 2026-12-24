// Android Studio Gradle + Kotlin DSL IDE project generator (`vulpi android init` / `open`)
// supporting pinned Maven dependencies, Gradle SHA-256 verification metadata,
// plugin Kotlin/Java sources, and non-destructive regeneration.
module bundler

import os

const vulpi_gradle_deps_start = '// >>> VULPI MANAGED DEPENDENCIES START'
const vulpi_gradle_deps_end = '// <<< VULPI MANAGED DEPENDENCIES END'

fn (c PackageConfig) effective_gradle_version() string {
	v := c.android_gradle_version.trim_space()
	return if v != '' { v } else { '8.7' }
}

fn (c PackageConfig) effective_agp_version() string {
	v := c.android_agp_version.trim_space()
	return if v != '' { v } else { '8.5.2' }
}

fn (c PackageConfig) needs_android_kotlin() bool {
	if c.android_kotlin_enabled {
		return true
	}
	for plug in c.mobile_native_plugins {
		for src in plug.android_sources {
			if src.to_lower().ends_with('.kt') || src.to_lower().contains('kotlin') {
				return true
			}
		}
	}
	return false
}

// android_gradle_managed_deps_block renders the pinned Maven dependencies block
// placed between managed markers in `app/build.gradle.kts`.
pub fn (c PackageConfig) android_gradle_managed_deps_block() string {
	deps := c.effective_android_maven_deps()
	mut lines := []string{}
	if deps.len == 0 {
		lines << '    // No third-party Maven dependencies declared in vulpi.config.json.'
	} else {
		for dep in deps {
			scope := if dep.scope.trim_space() != '' {
				dep.scope.trim_space()
			} else {
				'implementation'
			}
			lines << '    ${scope}("${dep.group.trim_space()}:${dep.artifact.trim_space()}:${dep.version.trim_space()}")'
		}
	}
	return lines.join('\n')
}

// android_gradle_verification_xml renders `gradle/verification-metadata.xml`
// pinning SHA-256 checksums for every Maven dependency that declares `sha256`.
pub fn (c PackageConfig) android_gradle_verification_xml() string {
	deps := c.effective_android_maven_deps().filter(it.sha256.trim_space() != '')
	if deps.len == 0 {
		return ''
	}
	mut lines := [
		'<?xml version="1.0" encoding="UTF-8"?>',
		'<verification-metadata xmlns="https://schema.gradle.org/dependency-verification"',
		'                       xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"',
		'                       xsi:schemaLocation="https://schema.gradle.org/dependency-verification https://schema.gradle.org/dependency-verification/dependency-verification-1.3.xsd">',
		'    <configuration>',
		'        <verify-metadata>false</verify-metadata>',
		'        <verify-signatures>false</verify-signatures>',
		'    </configuration>',
		'    <components>',
	]
	for dep in deps {
		g := xml_escape(dep.group.trim_space())
		a := xml_escape(dep.artifact.trim_space())
		v := xml_escape(dep.version.trim_space())
		h := xml_escape(dep.sha256.trim_space().to_lower())
		lines << '        <component group="${g}" name="${a}" version="${v}">'
		lines << '            <artifact name="${a}-${v}.aar">'
		lines << '                <sha256 value="${h}" origin="vulpi.config.json" />'
		lines << '            </artifact>'
		lines << '            <artifact name="${a}-${v}.jar">'
		lines << '                <sha256 value="${h}" origin="vulpi.config.json" />'
		lines << '            </artifact>'
		lines << '        </component>'
	}
	lines << '    </components>'
	lines << '</verification-metadata>'
	return lines.join('\n') + '\n'
}

fn (c PackageConfig) android_settings_gradle_kts() string {
	mut extra_repos := []string{}
	for dep in c.effective_android_maven_deps() {
		r := dep.repository.trim_space()
		if r != '' && r !in extra_repos {
			extra_repos << r
		}
	}
	mut repo_lines := [
		'        google()',
		'        mavenCentral()',
	]
	for r in extra_repos {
		repo_lines << '        maven(url = "${r}")'
	}
	return 'pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
${repo_lines.join('\n')}
    }
}

rootProject.name = "${c.name}"
include(":app")
'
}

fn (c PackageConfig) android_root_build_gradle_kts() string {
	agp := c.effective_agp_version()
	kotlin_plugin := if c.needs_android_kotlin() {
		'\n    id("org.jetbrains.kotlin.android") version "2.0.21" apply false'
	} else {
		''
	}
	return 'plugins {
    id("com.android.application") version "${agp}" apply false${kotlin_plugin}
}
'
}

fn (c PackageConfig) android_app_build_gradle_kts() string {
	app_id := c.effective_android_application_id()
	min_sdk := if c.mobile_min_sdk > 0 { c.mobile_min_sdk } else { 24 }
	target_sdk := if c.mobile_target_sdk > 0 { c.mobile_target_sdk } else { 34 }
	ver_code := android_version_code(c.version)
	abis := c.effective_android_abis().map('"${it}"').join(', ')
	kotlin_plugin := if c.needs_android_kotlin() {
		'\n    id("org.jetbrains.kotlin.android")'
	} else {
		''
	}
	kotlin_opts := if c.needs_android_kotlin() {
		'\n    kotlinOptions {\n        jvmTarget = "17"\n    }'
	} else {
		''
	}
	managed_deps := c.android_gradle_managed_deps_block()
	return 'plugins {
    id("com.android.application")${kotlin_plugin}
}

android {
    namespace = "${app_id}"
    compileSdk = ${target_sdk}

    defaultConfig {
        applicationId = "${app_id}"
        minSdk = ${min_sdk}
        targetSdk = ${target_sdk}
        versionCode = ${ver_code}
        versionName = "${c.version}"
        ndk {
            abiFilters += listOf(${abis})
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }${kotlin_opts}

    sourceSets {
        getByName("main") {
            jniLibs.srcDirs("src/main/jniLibs")
        }
    }
}

apply(from = "vulpi.gradle.kts")

dependencies {
${vulpi_gradle_deps_start}
${managed_deps}
${vulpi_gradle_deps_end}
}
'
}

fn (c PackageConfig) android_vulpi_gradle_kts() string {
	return '// Auto-generated by Vulpi. Builds libvulpi_app.so via the Vulpi CLI before Gradle merges JNI libs.
tasks.register<Exec>("vulpiBuildNative") {
    group = "vulpi"
    description = "Compile V native library (libvulpi_app.so) for Android"
    workingDir = file("../../..")
    commandLine("vulpi", "build", "--target", "android")
    isIgnoreExitValue = false
}
'
}

fn android_main_activity_source(app_id string, use_kotlin bool) (string, string) {
	pkg_path := app_id.replace('.', '/')
	if use_kotlin {
		return 'app/src/main/java/${pkg_path}/MainActivity.kt', 'package ${app_id}

import dev.vulpi.runtime.VulpiActivity

// User-owned entry activity. Vulpi will not overwrite changes to this file on regeneration.
class MainActivity : VulpiActivity()
'
	}
	return 'app/src/main/java/${pkg_path}/MainActivity.java', 'package ${app_id};

import dev.vulpi.runtime.VulpiActivity;

// User-owned entry activity. Vulpi will not overwrite changes to this file on regeneration.
public class MainActivity extends VulpiActivity {
}
'
}

// init_android_project generates or updates an Android Studio Gradle project
// under `out_dir` (for example `<project>/gen/android`) using the same V
// `libvulpi_app.so` runtime. Regenerating preserves user-owned files and any
// user modifications outside managed blocks unless `opts.force` is true.
pub fn (c PackageConfig) init_android_project(source_dir string, out_dir string, opts MobileProjectInitOptions) !MobileProjectInitResult {
	c.validate()!
	c.validate_mobile_native_deps()!
	abs_out := os.abs_path(out_dir)
	os.mkdir_all(abs_out)!

	mut manifest := load_generated_manifest(abs_out)
	mut created := []string{}
	mut updated := []string{}
	mut preserved := []string{}

	app_id := c.effective_android_application_id()
	gradle_ver := c.effective_gradle_version()

	write_managed_project_file(abs_out, 'settings.gradle.kts', c.android_settings_gradle_kts(),
		opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'build.gradle.kts', c.android_root_build_gradle_kts(),
		opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'gradle.properties', 'org.gradle.jvmargs=-Xmx2048m -Dfile.encoding=UTF-8\nandroid.useAndroidX=true\nandroid.nonTransitiveRClass=true\n',
		opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'gradle/wrapper/gradle-wrapper.properties', 'distributionBase=GRADLE_USER_HOME\ndistributionPath=wrapper/dists\ndistributionUrl=https\\://services.gradle.org/distributions/gradle-${gradle_ver}-bin.zip\nzipStoreBase=GRADLE_USER_HOME\nzipStorePath=wrapper/dists\n',
		opts.force, mut manifest, mut created, mut updated, mut preserved)!

	verif_xml := c.android_gradle_verification_xml()
	if verif_xml != '' {
		write_managed_project_file(abs_out, 'gradle/verification-metadata.xml', verif_xml,
			opts.force, mut manifest, mut created, mut updated, mut preserved)!
	}

	write_file_with_managed_block(abs_out, 'app/build.gradle.kts', c.android_app_build_gradle_kts(),
		vulpi_gradle_deps_start, vulpi_gradle_deps_end, c.android_gradle_managed_deps_block(),
		opts.force, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/vulpi.gradle.kts', c.android_vulpi_gradle_kts(),
		opts.force, mut manifest, mut created, mut updated, mut preserved)!

	// AndroidManifest + resources + runtime Java sources.
	manifest_xml := c.android_manifest_xml()!
	strings_xml := c.android_strings_xml()!
	write_managed_project_file(abs_out, 'app/src/main/AndroidManifest.xml', manifest_xml,
		opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/src/main/res/values/strings.xml', strings_xml,
		opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/src/main/java/dev/vulpi/runtime/VulpiActivity.java',
		vulpi_activity_java(), opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/src/main/java/dev/vulpi/runtime/VulpiBridge.java',
		vulpi_bridge_java(), opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/src/main/java/dev/vulpi/runtime/VulpiFileProvider.java',
		vulpi_file_provider_java(), opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'app/src/main/java/dev/vulpi/runtime/VulpiNotificationReceiver.java',
		vulpi_notification_receiver_java(), opts.force, mut manifest, mut created, mut updated,
		mut preserved)!

	// User-owned MainActivity.kt (or .java) - never overwritten on regeneration.
	main_act_rel, main_act_src := android_main_activity_source(app_id, c.needs_android_kotlin())
	write_user_owned_project_file(abs_out, main_act_rel, main_act_src, opts.force, mut created,
		mut updated, mut preserved)!

	// Copy any plugin Kotlin/Java sources into `app/src/main/java/plugins/<plugin>/`.
	for plug in c.mobile_native_plugins {
		if plug.android_sources.len > 0 {
			dest_root := os.join_path(abs_out, 'app', 'src', 'main', 'java', 'plugins', plug.name)
			copy_plugin_sources(source_dir, plug.android_sources, dest_root, 'app/src/main/java/plugins/${plug.name}',
				mut created, mut updated)!
		}
	}

	// Stage empty jniLibs directory so Android Studio recognizes native ABI folders.
	for abi in c.effective_android_abis() {
		os.mkdir_all(os.join_path(abs_out, 'app', 'src', 'main', 'jniLibs', abi))!
	}

	save_generated_manifest(abs_out, manifest)!
	return MobileProjectInitResult{
		platform:             'android'
		project_dir:          abs_out
		open_target:          abs_out
		created:              created
		updated:              updated
		preserved_user_files: preserved
	}
}

// android_studio_open_plan resolves the OS command used to open `android_dir` in Android Studio.
pub fn android_studio_open_plan(android_dir string) !MobileIdeOpenPlan {
	abs_dir := os.abs_path(android_dir)
	if !os.is_dir(abs_dir) {
		return AndroidBuildError{
			message: 'Android Gradle project not found at ${abs_dir} (run `vulpi android init` first)'
		}
	}
	env_studio := os.getenv('ANDROID_STUDIO').trim_space()
	if env_studio != '' {
		return MobileIdeOpenPlan{
			platform: 'android'
			ide:      'android-studio'
			target:   abs_dir
			command:  [env_studio, abs_dir]
		}
	}
	$if macos {
		return MobileIdeOpenPlan{
			platform: 'android'
			ide:      'android-studio'
			target:   abs_dir
			command:  ['open', '-a', 'Android Studio', abs_dir]
		}
	} $else $if windows {
		studio := os.find_abs_path_of_executable('studio64.exe') or { 'studio64.exe' }
		return MobileIdeOpenPlan{
			platform: 'android'
			ide:      'android-studio'
			target:   abs_dir
			command:  [studio, abs_dir]
		}
	} $else {
		studio := os.find_abs_path_of_executable('studio') or {
			os.find_abs_path_of_executable('android-studio') or { 'studio' }
		}
		return MobileIdeOpenPlan{
			platform: 'android'
			ide:      'android-studio'
			target:   abs_dir
			command:  [studio, abs_dir]
		}
	}
}
