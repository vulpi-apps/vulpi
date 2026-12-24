// Xcode iOS IDE project generator (`vulpi ios init` / `open`) supporting
// Swift Package Manager (SwiftPM), CocoaPods (`Podfile`), plugin Swift/Obj-C
// sources, entitlements, and non-destructive regeneration.
module bundler

import crypto.sha256
import os

fn pbx_id(seed string) string {
	return sha256.hexhash(seed)[..24].to_upper()
}

// ios_package_swift renders a SwiftPM `Package.swift` manifest declaring all
// pinned third-party Swift packages for `c`.
pub fn (c PackageConfig) ios_package_swift() string {
	display := macos_display_name(c.name)
	min_os := if c.ios_deployment_target.trim_space() != '' {
		c.ios_deployment_target.trim_space()
	} else {
		'15.0'
	}
	major_os := min_os.all_before('.')
	pkgs := c.effective_ios_swift_packages()

	mut dep_lines := []string{}
	mut target_dep_lines := []string{}
	for pkg in pkgs {
		url := pkg.url.trim_space()
		if !url.starts_with('https://') {
			dep_lines << '        .package(path: "${url}"),'
		} else if pkg.revision.trim_space() != '' {
			dep_lines << '        .package(url: "${url}", revision: "${pkg.revision.trim_space()}"),'
		} else {
			dep_lines << '        .package(url: "${url}", exact: "${pkg.version.trim_space()}"),'
		}
		products := if pkg.products.len > 0 { pkg.products } else { [pkg.name] }
		for prod in products {
			target_dep_lines << '                .product(name: "${prod.trim_space()}", package: "${pkg.name.trim_space()}"),'
		}
	}
	return '// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "${display}NativeDeps",
    platforms: [
        .iOS(.v${major_os})
    ],
    products: [
        .library(
            name: "${display}NativeDeps",
            targets: ["${display}NativeDeps"]
        )
    ],
    dependencies: [
${dep_lines.join('\n')}
    ],
    targets: [
        .target(
            name: "${display}NativeDeps",
            dependencies: [
${target_dep_lines.join('\n')}
            ],
            path: "Sources"
        )
    ]
)
'
}

// ios_podfile renders a CocoaPods `Podfile` when `c` declares any CocoaPods
// dependencies, or an empty string otherwise.
pub fn (c PackageConfig) ios_podfile() string {
	pods := c.effective_ios_cocoapods()
	if pods.len == 0 {
		return ''
	}
	display := macos_display_name(c.name)
	min_os := if c.ios_deployment_target.trim_space() != '' {
		c.ios_deployment_target.trim_space()
	} else {
		'15.0'
	}
	mut lines := []string{}
	mut sources := []string{}
	for pod in pods {
		if pod.source.trim_space() != '' && pod.source.trim_space() !in sources {
			sources << pod.source.trim_space()
		}
	}
	for src in sources {
		lines << "source '${src}'"
	}
	lines << "platform :ios, '${min_os}'"
	lines << ''
	lines << "target '${display}' do"
	lines << '  use_frameworks!'
	for pod in pods {
		lines << "  pod '${pod.name.trim_space()}', '= ${pod.version.trim_space()}'"
	}
	lines << 'end'
	return lines.join('\n') + '\n'
}

// ios_xcodeproj_pbxproj renders a valid Xcode `project.pbxproj` ASCII plist
// wired to the Vulpi V build shell phase, SwiftPM remote package references,
// frameworks, entitlements, and Debug/Release build configurations.
pub fn (c PackageConfig) ios_xcodeproj_pbxproj(has_entitlements bool) !string {
	c.validate()!
	display := macos_display_name(c.name)
	bundle_id := c.effective_ios_bundle_id()
	min_os := if c.ios_deployment_target.trim_space() != '' {
		c.ios_deployment_target.trim_space()
	} else {
		'15.0'
	}
	team_id := c.ios_team_id.trim_space()
	pkgs := c.effective_ios_swift_packages()

	id_root_proj := pbx_id('${c.name}:proj')
	id_main_group := pbx_id('${c.name}:main_group')
	id_sources_group := pbx_id('${c.name}:sources_group')
	id_products_group := pbx_id('${c.name}:products_group')
	id_target := pbx_id('${c.name}:target')
	id_app_product := pbx_id('${c.name}:app_product')
	id_sources_phase := pbx_id('${c.name}:sources_phase')
	id_frameworks_phase := pbx_id('${c.name}:frameworks_phase')
	id_vulpi_phase := pbx_id('${c.name}:vulpi_phase')
	id_proj_cfg_list := pbx_id('${c.name}:proj_cfg_list')
	id_tgt_cfg_list := pbx_id('${c.name}:tgt_cfg_list')
	id_proj_debug := pbx_id('${c.name}:proj_debug')
	id_proj_release := pbx_id('${c.name}:proj_release')
	id_tgt_debug := pbx_id('${c.name}:tgt_debug')
	id_tgt_release := pbx_id('${c.name}:tgt_release')
	id_app_del_file := pbx_id('${c.name}:app_delegate_file')
	id_app_del_build := pbx_id('${c.name}:app_delegate_build')
	id_info_plist_file := pbx_id('${c.name}:info_plist_file')

	mut spm_ref_ids := []string{}
	mut spm_prod_dep_ids := []string{}
	mut spm_build_file_ids := []string{}
	mut spm_ref_sections := []string{}
	mut spm_prod_sections := []string{}
	mut spm_build_file_sections := []string{}

	for pkg in pkgs {
		ref_id := pbx_id('${c.name}:spm_ref:${pkg.name}')
		spm_ref_ids << '\t\t\t\t${ref_id} /* XCRemoteSwiftPackageReference "${pkg.name}" */,'
		req_block := if pkg.revision.trim_space() != '' {
			'\t\t\trequirement = {\n\t\t\t\tkind = revision;\n\t\t\t\trevision = "${pkg.revision.trim_space()}";\n\t\t\t};'
		} else {
			'\t\t\trequirement = {\n\t\t\t\tkind = exactVersion;\n\t\t\t\tversion = "${pkg.version.trim_space()}";\n\t\t\t};'
		}
		spm_ref_sections << '\t\t${ref_id} /* XCRemoteSwiftPackageReference "${pkg.name}" */ = {\n\t\t\tisa = XCRemoteSwiftPackageReference;\n\t\t\trepositoryURL = "${pkg.url.trim_space()}";\n${req_block}\n\t\t};'

		products := if pkg.products.len > 0 { pkg.products } else { [pkg.name] }
		for prod in products {
			dep_id := pbx_id('${c.name}:spm_prod:${pkg.name}:${prod}')
			bf_id := pbx_id('${c.name}:spm_bf:${pkg.name}:${prod}')
			spm_prod_dep_ids << '\t\t\t\t${dep_id} /* ${prod} */,'
			spm_build_file_ids << '\t\t\t\t${bf_id} /* ${prod} in Frameworks */,'
			spm_prod_sections << '\t\t${dep_id} /* ${prod} */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tpackage = ${ref_id} /* XCRemoteSwiftPackageReference "${pkg.name}" */;\n\t\t\tproductName = "${prod}";\n\t\t};'
			spm_build_file_sections << '\t\t${bf_id} /* ${prod} in Frameworks */ = {isa = PBXBuildFile; productRef = ${dep_id} /* ${prod} */; };'
		}
	}

	ent_setting := if has_entitlements {
		'\n\t\t\t\tCODE_SIGN_ENTITLEMENTS = "${display}.entitlements";'
	} else {
		''
	}
	team_setting := if team_id != '' {
		'\n\t\t\t\tDEVELOPMENT_TEAM = "${team_id}";'
	} else {
		''
	}
	nfc_linker := if c.has_nfc_permission() { ' -weak_framework CoreNFC' } else { '' }

	return '// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 56;
	objects = {

/* Begin PBXBuildFile section */
		${id_app_del_build} /* AppDelegate.swift in Sources */ = {isa = PBXBuildFile; fileRef = ${id_app_del_file} /* AppDelegate.swift */; };
${spm_build_file_sections.join('\n')}
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
		${id_app_product} /* ${display}.app */ = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = "${display}.app"; sourceTree = BUILT_PRODUCTS_DIR; };
		${id_app_del_file} /* AppDelegate.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppDelegate.swift; sourceTree = "<group>"; };
		${id_info_plist_file} /* Info.plist */ = {isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; };
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
		${id_frameworks_phase} /* Frameworks */ = {
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
${spm_build_file_ids.join('\n')}
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
		${id_main_group} = {
			isa = PBXGroup;
			children = (
				${id_sources_group} /* Sources */,
				${id_info_plist_file} /* Info.plist */,
				${id_products_group} /* Products */,
			);
			sourceTree = "<group>";
		};
		${id_sources_group} /* Sources */ = {
			isa = PBXGroup;
			children = (
				${id_app_del_file} /* AppDelegate.swift */,
			);
			path = Sources;
			sourceTree = "<group>";
		};
		${id_products_group} /* Products */ = {
			isa = PBXGroup;
			children = (
				${id_app_product} /* ${display}.app */,
			);
			name = Products;
			sourceTree = "<group>";
		};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
		${id_target} /* ${display} */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = ${id_tgt_cfg_list} /* Build configuration list for PBXNativeTarget "${display}" */;
			buildPhases = (
				${id_vulpi_phase} /* Build Vulpi V Library */,
				${id_sources_phase} /* Sources */,
				${id_frameworks_phase} /* Frameworks */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = "${display}";
			packageProductDependencies = (
${spm_prod_dep_ids.join('\n')}
			);
			productName = "${display}";
			productReference = ${id_app_product} /* ${display}.app */;
			productType = "com.apple.product-type.application";
		};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
		${id_root_proj} /* Project object */ = {
			isa = PBXProject;
			buildConfigurationList = ${id_proj_cfg_list} /* Build configuration list for PBXProject "${display}" */;
			compatibilityVersion = "Xcode 14.0";
			developmentRegion = en;
			hasScannedForEncodings = 0;
			knownRegions = (
				en,
				Base,
			);
			mainGroup = ${id_main_group};
			packageReferences = (
${spm_ref_ids.join('\n')}
			);
			productRefGroup = ${id_products_group} /* Products */;
			projectDirPath = "";
			projectRoot = "";
			targets = (
				${id_target} /* ${display} */,
			);
		};
/* End PBXProject section */

/* Begin PBXShellScriptBuildPhase section */
		${id_vulpi_phase} /* Build Vulpi V Library */ = {
			isa = PBXShellScriptBuildPhase;
			buildActionMask = 2147483647;
			files = (
			);
			inputPaths = (
			);
			name = "Build Vulpi V Library";
			outputPaths = (
			);
			runOnlyForDeploymentPostprocessing = 0;
			shellPath = /bin/sh;
			shellScript = "set -e\\ncd \\"$SRCROOT/../..\\"\\nif [ \\"$PLATFORM_NAME\\" = \\"iphonesimulator\\" ]; then\\n  vulpi build --target ios-sim\\nelse\\n  vulpi build --target ios\\nfi\\n";
		};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
		${id_sources_phase} /* Sources */ = {
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				${id_app_del_build} /* AppDelegate.swift in Sources */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
		${id_proj_debug} /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				IPHONEOS_DEPLOYMENT_TARGET = ${min_os};
				SDKROOT = iphoneos;
				SWIFT_VERSION = 5.0;
			};
			name = Debug;
		};
		${id_proj_release} /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				ALWAYS_SEARCH_USER_PATHS = NO;
				IPHONEOS_DEPLOYMENT_TARGET = ${min_os};
				SDKROOT = iphoneos;
				SWIFT_VERSION = 5.0;
			};
			name = Release;
		};
		${id_tgt_debug} /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				INFOPLIST_FILE = Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = ${min_os};
				OTHER_LDFLAGS = "-framework UIKit -framework WebKit -framework Foundation -framework UserNotifications${nfc_linker}";
				PRODUCT_BUNDLE_IDENTIFIER = "${bundle_id}";
				PRODUCT_NAME = "${display}";
				SWIFT_OBJC_BRIDGING_HEADER = "Sources/VulpiBridge-Bridging-Header.h";
				SWIFT_VERSION = 5.0;${ent_setting}${team_setting}
			};
			name = Debug;
		};
		${id_tgt_release} /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				INFOPLIST_FILE = Info.plist;
				IPHONEOS_DEPLOYMENT_TARGET = ${min_os};
				OTHER_LDFLAGS = "-framework UIKit -framework WebKit -framework Foundation -framework UserNotifications${nfc_linker}";
				PRODUCT_BUNDLE_IDENTIFIER = "${bundle_id}";
				PRODUCT_NAME = "${display}";
				SWIFT_OBJC_BRIDGING_HEADER = "Sources/VulpiBridge-Bridging-Header.h";
				SWIFT_VERSION = 5.0;${ent_setting}${team_setting}
			};
			name = Release;
		};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
		${id_proj_cfg_list} /* Build configuration list for PBXProject "${display}" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				${id_proj_debug} /* Debug */,
				${id_proj_release} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		};
		${id_tgt_cfg_list} /* Build configuration list for PBXNativeTarget "${display}" */ = {
			isa = XCConfigurationList;
			buildConfigurations = (
				${id_tgt_debug} /* Debug */,
				${id_tgt_release} /* Release */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Debug;
		};
/* End XCConfigurationList section */

/* Begin XCRemoteSwiftPackageReference section */
${spm_ref_sections.join('\n')}
/* End XCRemoteSwiftPackageReference section */

/* Begin XCSwiftPackageProductDependency section */
${spm_prod_sections.join('\n')}
/* End XCSwiftPackageProductDependency section */
	};
	rootObject = ${id_root_proj} /* Project object */;
}
'
}

fn (c PackageConfig) ios_xcscheme_xml() string {
	display := macos_display_name(c.name)
	id_target := pbx_id('${c.name}:target')
	return '<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1500" version="1.7">
   <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
         <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
            <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="${id_target}" BuildableName="${display}.app" BlueprintName="${display}" ReferencedContainer="container:${display}.xcodeproj" />
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES">
      <BuildableProductRunnable runnableDebuggingMode="0">
         <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="${id_target}" BuildableName="${display}.app" BlueprintName="${display}" ReferencedContainer="container:${display}.xcodeproj" />
      </BuildableProductRunnable>
   </LaunchAction>
</Scheme>
'
}

fn ios_app_delegate_swift(display string) string {
	return 'import UIKit

// User-owned Swift entry hook for ${display}.
// Vulpi will not overwrite changes to this file when regenerating the Xcode project.
public final class VulpiUserHooks {
    public static func configureNativePlugins() {
        // Initialize third-party SwiftPM or CocoaPods SDKs here.
    }
}
'
}

// init_ios_project generates or updates an Xcode project under `out_dir`
// (for example `<project>/gen/ios`) wired to the Vulpi V runtime, SwiftPM
// packages, optional CocoaPods `Podfile`, and plugin Swift/Obj-C sources.
// Regenerating preserves user-owned files and user-modified files unless `opts.force` is true.
pub fn (c PackageConfig) init_ios_project(source_dir string, out_dir string, opts MobileProjectInitOptions) !MobileProjectInitResult {
	c.validate()!
	c.validate_mobile_native_deps()!
	abs_out := os.abs_path(out_dir)
	os.mkdir_all(abs_out)!

	mut manifest := load_generated_manifest(abs_out)
	mut created := []string{}
	mut updated := []string{}
	mut preserved := []string{}

	display := macos_display_name(c.name)
	xcodeproj_name := '${display}.xcodeproj'

	entitlements_xml := c.ios_entitlements_plist()
	has_ent := entitlements_xml != ''

	pbxproj := c.ios_xcodeproj_pbxproj(has_ent)!
	write_managed_project_file(abs_out, '${xcodeproj_name}/project.pbxproj', pbxproj, opts.force,
		mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, '${xcodeproj_name}/xcshareddata/xcschemes/${display}.xcscheme',
		c.ios_xcscheme_xml(), opts.force, mut manifest, mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'Info.plist', c.ios_info_plist(false)!, opts.force, mut manifest,
		mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'Package.swift', c.ios_package_swift(), opts.force, mut manifest,
		mut created, mut updated, mut preserved)!
	write_managed_project_file(abs_out, 'Sources/VulpiBridge-Bridging-Header.h', '// Vulpi iOS Objective-C / Swift bridging header.\n#import <Foundation/Foundation.h>\n',
		opts.force, mut manifest, mut created, mut updated, mut preserved)!

	if has_ent {
		write_managed_project_file(abs_out, '${display}.entitlements', entitlements_xml, opts.force,
			mut manifest, mut created, mut updated, mut preserved)!
	}

	podfile := c.ios_podfile()
	if podfile != '' {
		write_managed_project_file(abs_out, 'Podfile', podfile, opts.force, mut manifest, mut created,
			mut updated, mut preserved)!
	}

	// User-owned Swift entry file - never overwritten on regeneration.
	write_user_owned_project_file(abs_out, 'Sources/AppDelegate.swift', ios_app_delegate_swift(display),
		opts.force, mut created, mut updated, mut preserved)!

	// Copy any plugin Swift/Obj-C sources into `Sources/Plugins/<plugin>/`.
	for plug in c.mobile_native_plugins {
		if plug.ios_sources.len > 0 {
			dest_root := os.join_path(abs_out, 'Sources', 'Plugins', plug.name)
			copy_plugin_sources(source_dir, plug.ios_sources, dest_root, 'Sources/Plugins/${plug.name}',
				mut created, mut updated)!
		}
	}

	save_generated_manifest(abs_out, manifest)!
	return MobileProjectInitResult{
		platform:             'ios'
		project_dir:          abs_out
		open_target:          os.join_path(abs_out, xcodeproj_name)
		created:              created
		updated:              updated
		preserved_user_files: preserved
	}
}

// xcode_open_plan resolves the OS command used to open `<Name>.xcodeproj` in Xcode.
pub fn (c PackageConfig) xcode_open_plan(ios_dir string) !MobileIdeOpenPlan {
	abs_dir := os.abs_path(ios_dir)
	display := macos_display_name(c.name)
	proj := os.join_path(abs_dir, '${display}.xcodeproj')
	if !os.is_dir(proj) {
		return IosBuildError{
			message: 'Xcode project not found at ${proj} (run `vulpi ios init` first)'
		}
	}
	return MobileIdeOpenPlan{
		platform: 'ios'
		ide:      'xcode'
		target:   proj
		command:  ['open', '-a', 'Xcode', proj]
	}
}
