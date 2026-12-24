module bundler

import os

fn test_nfc_permissions_and_entitlements_are_strictly_opt_in() ! {
	// App without NFC requests ZERO NFC permissions, features, usage descriptions, or entitlements.
	plain := PackageConfig{
		name:               'no-nfc-app'
		version:            '1.0.0'
		binary:             'no-nfc-app'
		bundle_id:          'dev.vulpi.nonfc'
		mobile_permissions: ['camera']
	}
	plain_manifest := plain.android_manifest_xml()!
	assert !plain_manifest.contains('android.permission.NFC')
	assert !plain_manifest.contains('android.hardware.nfc')
	plain_plist := plain.ios_info_plist(false)!
	assert !plain_plist.contains('NFCReaderUsageDescription')
	assert !plain.has_nfc_permission()
	assert plain.ios_entitlements_plist() == ''

	// App enabling NFC gets Android permission + optional hardware feature + iOS usage description + entitlement.
	nfc_app := PackageConfig{
		name:               'nfc-app'
		version:            '1.0.0'
		binary:             'nfc-app'
		bundle_id:          'dev.vulpi.nfcapp'
		mobile_permissions: ['nfc']
	}
	nfc_manifest := nfc_app.android_manifest_xml()!
	assert nfc_manifest.contains('android.permission.NFC')
	assert nfc_manifest.contains('android.hardware.nfc')
	nfc_plist := nfc_app.ios_info_plist(false)!
	assert nfc_plist.contains('NFCReaderUsageDescription')
	assert nfc_app.has_nfc_permission()
	ent := nfc_app.ios_entitlements_plist()
	assert ent.contains('com.apple.developer.nfc.readersession.formats')
	assert ent.contains('<string>NDEF</string>')
}

fn test_android_nfc_and_rich_notification_jni_signature_parity() ! {
	bridge := vulpi_bridge_java()
	assert !bridge.contains('"""'), 'VulpiBridge.java must not contain Java 15 text-block quotes'
	assert bridge.contains('public static int nfcIsAvailable()')
	assert bridge.contains('public static String nfcScan(final int timeoutMs, final String kind)')
	assert bridge.contains('public static String nfcWrite(final byte[] ndefBytes, final int timeoutMs, final boolean makeReadOnly)')
	assert bridge.contains('public static boolean nfcCancel()')
	assert bridge.contains('public static String showRichNotification(')
	assert bridge.contains('public static boolean cancelNotification(final String id)')
	assert bridge.contains('public static boolean createNotificationChannel(')
	assert bridge.contains('public static boolean deleteNotificationChannel(final String id)')
	assert bridge.contains('public static boolean registerNotificationActionTypes(final String typesJson)')
	assert bridge.contains('public static boolean scheduleNotification(')
	assert bridge.contains('public static boolean cancelScheduledNotification(final String id)')

	nfc_h := os.read_file(os.join_path(@VMODROOT, 'plugins', 'nfc', 'nfc_android.h'))!
	assert nfc_h.contains('"nfcIsAvailable", "()I"')
	assert nfc_h.contains('"nfcScan", "(ILjava/lang/String;)Ljava/lang/String;"')
	assert nfc_h.contains('"nfcWrite", "([BIZ)Ljava/lang/String;"')
	assert nfc_h.contains('"nfcCancel", "()Z"')

	notif_h := os.read_file(os.join_path(@VMODROOT, 'plugins', 'notification', 'notification_android.h'))!
	assert notif_h.contains('"scheduleNotification"')
	assert notif_h.contains('"cancelScheduledNotification", "(Ljava/lang/String;)Z"')
	assert notif_h.contains('"createNotificationChannel"')
	assert notif_h.contains('"deleteNotificationChannel", "(Ljava/lang/String;)Z"')
	assert notif_h.contains('"registerNotificationActionTypes", "(Ljava/lang/String;)Z"')

	wv_notif_h := os.read_file(os.join_path(@VMODROOT, 'webview', 'notifications_android.h'))!
	assert wv_notif_h.contains('"showRichNotification"')
	assert wv_notif_h.contains('"cancelNotification", "(Ljava/lang/String;)Z"')
}

fn test_mobile_native_deps_validation_rejects_unpinned_and_unsafe() ! {
	// Reject dynamic Maven version.
	mut bad_maven := false
	PackageConfig{
		name:                       'demo'
		version:                    '1.0.0'
		binary:                     'demo'
		android_maven_dependencies: [
			AndroidMavenDependency{
				group:    'com.example'
				artifact: 'sdk'
				version:  '1.+'
			},
		]
	}.validate_mobile_native_deps() or { bad_maven = true }
	assert bad_maven

	// Reject bad SHA-256 length.
	mut bad_sha := false
	PackageConfig{
		name:                       'demo'
		version:                    '1.0.0'
		binary:                     'demo'
		android_maven_dependencies: [
			AndroidMavenDependency{
				group:    'com.example'
				artifact: 'sdk'
				version:  '1.2.3'
				sha256:   'not-hex'
			},
		]
	}.validate_mobile_native_deps() or { bad_sha = true }
	assert bad_sha

	// Reject non-HTTPS SwiftPM URL.
	mut bad_spm := false
	PackageConfig{
		name:               'demo'
		version:            '1.0.0'
		binary:             'demo'
		ios_swift_packages: [
			IosSwiftPackageDependency{
				name:    'UnsafeKit'
				url:     'http://example.com/UnsafeKit.git'
				version: '1.0.0'
			},
		]
	}.validate_mobile_native_deps() or { bad_spm = true }
	assert bad_spm

	// Reject path traversal in plugin native source.
	mut bad_src := false
	PackageConfig{
		name:                  'demo'
		version:               '1.0.0'
		binary:                'demo'
		mobile_native_plugins: [
			MobileNativePluginSpec{
				name:            'evil'
				android_sources: ['../escape/Evil.kt']
			},
		]
	}.validate_mobile_native_deps() or { bad_src = true }
	assert bad_src
}

fn test_android_and_ios_ide_project_generation_and_non_destructive_regeneration() ! {
	root := os.join_path(os.temp_dir(), 'vulpi_ide_gen_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }

	src := os.join_path(root, 'app')
	os.mkdir_all(os.join_path(src, 'plugins', 'payments', 'android'))!
	os.mkdir_all(os.join_path(src, 'plugins', 'payments', 'ios'))!
	os.write_file(os.join_path(src, 'plugins', 'payments', 'android', 'PaymentsBridge.kt'), 'package plugins.payments\nclass PaymentsBridge\n')!
	os.write_file(os.join_path(src, 'plugins', 'payments', 'ios', 'PaymentsBridge.swift'), 'import Foundation\npublic final class PaymentsBridge {}\n')!

	pin_sha := 'a'.repeat(64)
	cfg := PackageConfig{
		name:                  'shop-app'
		version:               '1.4.2'
		binary:                'shop-app'
		bundle_id:             'dev.vulpi.shop'
		mobile_permissions:    ['nfc', 'notifications']
		ios_team_id:           'TEAM987654'
		ios_deployment_target: '16.0'
		ios_cocoapods:         [
			IosCocoaPodDependency{
				name:    'KeychainAccess'
				version: '4.2.2'
			},
		]
		mobile_native_plugins: [
			MobileNativePluginSpec{
				name:                     'payments'
				android_sources:          ['plugins/payments/android/PaymentsBridge.kt']
				ios_sources:              ['plugins/payments/ios/PaymentsBridge.swift']
				android_dependencies:     [
					AndroidMavenDependency{
						group:    'com.stripe'
						artifact: 'stripe-android'
						version:  '20.48.0'
						sha256:   pin_sha
					},
				]
				ios_swift_packages:       [
					IosSwiftPackageDependency{
						name:     'Stripe'
						url:      'https://github.com/stripe/stripe-ios-spm.git'
						version:  '23.27.0'
						products: ['StripePaymentSheet']
					},
				]
				android_permissions:      ['android.permission.VIBRATE']
				android_manifest_entries: [
					'<meta-data android:name="com.vulpi.payments.enabled" android:value="true" />',
				]
				ios_info_plist:           {
					'VulpiPaymentsMode': 'live'
				}
			},
		]
	}

	// 1. Generate Android Studio Gradle project.
	and_dir := os.join_path(src, 'gen', 'android')
	and_res := cfg.init_android_project(src, and_dir, MobileProjectInitOptions{})!
	assert and_res.platform == 'android'
	assert os.is_file(os.join_path(and_dir, 'settings.gradle.kts'))
	assert os.is_file(os.join_path(and_dir, 'build.gradle.kts'))
	assert os.is_file(os.join_path(and_dir, 'app', 'build.gradle.kts'))
	assert os.is_file(os.join_path(and_dir, 'app', 'vulpi.gradle.kts'))
	assert os.is_file(os.join_path(and_dir, 'gradle', 'verification-metadata.xml'))
	assert os.is_file(os.join_path(and_dir, 'app', 'src', 'main', 'java', 'plugins', 'payments',
		'PaymentsBridge.kt'))

	app_gradle := os.read_file(os.join_path(and_dir, 'app', 'build.gradle.kts'))!
	assert app_gradle.contains('implementation("com.stripe:stripe-android:20.48.0")')
	assert app_gradle.contains('org.jetbrains.kotlin.android')
	verif_xml := os.read_file(os.join_path(and_dir, 'gradle', 'verification-metadata.xml'))!
	assert verif_xml.contains(pin_sha)
	and_manifest := os.read_file(os.join_path(and_dir, 'app', 'src', 'main', 'AndroidManifest.xml'))!
	assert and_manifest.contains('com.vulpi.payments.enabled')
	assert and_manifest.contains('android.permission.NFC')
	assert and_manifest.contains('VulpiNotificationReceiver')

	// Simulate user editing MainActivity.kt and app/build.gradle.kts outside managed block.
	main_kt_path := os.join_path(and_dir, 'app', 'src', 'main', 'java', 'dev', 'vulpi', 'shop',
		'MainActivity.kt')
	assert os.is_file(main_kt_path)
	os.write_file(main_kt_path, os.read_file(main_kt_path)! + '\n// USER CUSTOMIZATION\n')!
	os.write_file(os.join_path(and_dir, 'app', 'build.gradle.kts'), app_gradle +
		'\n// USER CUSTOM GRADLE FOOTER\n')!

	// Add a second Maven dependency and regenerate without --force.
	cfg2 := PackageConfig{
		...cfg
		android_maven_dependencies: [
			AndroidMavenDependency{
				group:    'androidx.core'
				artifact: 'core-ktx'
				version:  '1.13.1'
			},
		]
	}
	and_res2 := cfg2.init_android_project(src, and_dir, MobileProjectInitOptions{})!
	assert 'app/src/main/java/dev/vulpi/shop/MainActivity.kt' in and_res2.preserved_user_files
	assert os.read_file(main_kt_path)!.contains('// USER CUSTOMIZATION')
	updated_gradle := os.read_file(os.join_path(and_dir, 'app', 'build.gradle.kts'))!
	assert updated_gradle.contains('// USER CUSTOM GRADLE FOOTER')
	assert updated_gradle.contains('implementation("androidx.core:core-ktx:1.13.1")')
	assert updated_gradle.contains('implementation("com.stripe:stripe-android:20.48.0")')

	and_open := android_studio_open_plan(and_dir)!
	assert and_open.ide == 'android-studio'
	assert and_open.command.len >= 2

	// 2. Generate Xcode iOS project.
	ios_dir := os.join_path(src, 'gen', 'ios')
	ios_res := cfg.init_ios_project(src, ios_dir, MobileProjectInitOptions{})!
	assert ios_res.platform == 'ios'
	display_name := macos_display_name(cfg.name)
	pbx_path := os.join_path(ios_res.open_target, 'project.pbxproj')
	assert os.is_file(pbx_path)
	assert os.is_file(os.join_path(ios_dir, 'Package.swift'))
	assert os.is_file(os.join_path(ios_dir, 'Podfile'))
	assert os.is_file(os.join_path(ios_dir, '${display_name}.entitlements'))
	assert os.is_file(os.join_path(ios_dir, 'Sources', 'Plugins', 'payments', 'PaymentsBridge.swift'))

	pbx := os.read_file(pbx_path)!
	assert pbx.contains('XCRemoteSwiftPackageReference')
	assert pbx.contains('https://github.com/stripe/stripe-ios-spm.git')
	assert pbx.contains('StripePaymentSheet')
	assert pbx.contains('TEAM987654')
	assert pbx.contains('-weak_framework CoreNFC')
	pkg_swift := os.read_file(os.join_path(ios_dir, 'Package.swift'))!
	assert pkg_swift.contains('exact: "23.27.0"')
	podfile := os.read_file(os.join_path(ios_dir, 'Podfile'))!
	assert podfile.contains("pod 'KeychainAccess', '= 4.2.2'")
	ios_plist := os.read_file(os.join_path(ios_dir, 'Info.plist'))!
	assert ios_plist.contains('VulpiPaymentsMode')
	assert ios_plist.contains('NFCReaderUsageDescription')

	// Simulate user editing AppDelegate.swift and Info.plist, then regenerate.
	app_del_path := os.join_path(ios_dir, 'Sources', 'AppDelegate.swift')
	os.write_file(app_del_path, os.read_file(app_del_path)! + '\n// USER SWIFT HOOK\n')!
	os.write_file(os.join_path(ios_dir, 'Info.plist'), ios_plist + '<!-- USER PLIST EDIT -->\n')!

	ios_res2 := cfg2.init_ios_project(src, ios_dir, MobileProjectInitOptions{})!
	assert 'Sources/AppDelegate.swift' in ios_res2.preserved_user_files
	assert 'Info.plist' in ios_res2.preserved_user_files
	assert os.read_file(app_del_path)!.contains('// USER SWIFT HOOK')
	assert os.read_file(os.join_path(ios_dir, 'Info.plist'))!.contains('USER PLIST EDIT')

	ios_open := cfg.xcode_open_plan(ios_dir)!
	assert ios_open.ide == 'xcode'
	assert ios_open.target.ends_with('.xcodeproj')
}
