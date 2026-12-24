module bundler

import compress.szip
import os

fn test_mobile_package_config_validation() {
	mut cfg := PackageConfig{
		name:                   'mobile-app'
		version:                '1.2.3'
		binary:                 'target/release/mobile-app'
		bundle_id:              'dev.vulpi.mobileapp'
		mobile_min_sdk:         24
		mobile_target_sdk:      34
		mobile_orientation:     'portrait'
		mobile_abis:            ['arm64-v8a', 'x86_64']
		mobile_permissions:     ['android.permission.CAMERA']
		android_application_id: 'dev.vulpi.mobileapp.android'
		ios_bundle_id:          'dev.vulpi.mobileapp.ios'
		ios_deployment_target:  '15.0'
	}
	cfg.validate()!

	// Reject min_sdk < 21
	PackageConfig{
		name:           'app'
		version:        '1.0.0'
		binary:         'app'
		mobile_min_sdk: 19
	}.validate() or {
		assert err.msg().contains('mobile_min_sdk')
		return
	}
	assert false, 'expected mobile_min_sdk < 21 to fail'
}

fn test_mobile_package_config_rejects_bad_orientation_and_abi() {
	PackageConfig{
		name:               'app'
		version:            '1.0.0'
		binary:             'app'
		mobile_orientation: 'upside_down'
	}.validate() or {
		assert err.msg().contains('mobile_orientation')
		PackageConfig{
			name:        'app'
			version:     '1.0.0'
			binary:      'app'
			mobile_abis: ['mips64']
		}.validate() or {
			assert err.msg().contains('mobile_abi')
			return
		}
		assert false, 'expected bad mobile_abi to fail'
	}
	assert false, 'expected bad mobile_orientation to fail'
}

fn test_android_manifest_and_java_security_invariants() {
	cfg := PackageConfig{
		name:                   'vulpi-probe'
		version:                '0.17.0'
		binary:                 'vulpi-probe'
		bundle_id:              'dev.vulpi.probe'
		mobile_min_sdk:         24
		mobile_target_sdk:      34
		mobile_orientation:     'portrait'
		mobile_permissions:     ['android.permission.ACCESS_NETWORK_STATE',
			'android.permission.INTERNET']
		android_application_id: 'dev.vulpi.probe.android'
	}
	manifest := cfg.android_manifest_xml()!
	assert manifest.contains('package="dev.vulpi.probe.android"')
	assert manifest.contains('android:versionCode="1700"')
	assert manifest.contains('android:minSdkVersion="24"')
	assert manifest.contains('android:targetSdkVersion="34"')
	assert manifest.contains('android:screenOrientation="portrait"')
	assert manifest.contains('android:usesCleartextTraffic="false"')
	assert manifest.contains('android:name="dev.vulpi.runtime.VulpiActivity"')
	assert manifest.contains('android.permission.ACCESS_NETWORK_STATE')
	assert manifest.count('android.permission.INTERNET') == 1

	dev_cfg := PackageConfig{
		...cfg
		dev_cleartext_traffic: true
	}
	assert dev_cfg.android_manifest_xml()!.contains('android:usesCleartextTraffic="true"')

	activity_java := vulpi_activity_java()
	assert activity_java.contains('package dev.vulpi.runtime;')
	assert activity_java.contains('System.loadLibrary("vulpi_app");')
	assert activity_java.contains('VulpiBridge.nativeInit(this, this.bridge);')
	assert activity_java.contains('VulpiBridge.nativeOnLifecycle(0);')

	bridge_java := vulpi_bridge_java()
	assert bridge_java.contains('package dev.vulpi.runtime;')
	assert bridge_java.count('@JavascriptInterface') == 1
	assert bridge_java.contains('public void postMessage(String raw)')
	assert bridge_java.contains('private volatile String currentUrl')
	assert bridge_java.contains('private volatile String currentOrigin')
	assert !bridge_java.contains('webView.getUrl()')
	assert !bridge_java.contains('wv.getUrl()')
	assert !bridge_java.contains('view.getUrl()')
	assert bridge_java.contains('onPageStarted(')
	assert bridge_java.contains('doUpdateVisitedHistory(')
	assert bridge_java.contains('shouldOverrideUrlLoading(')
	assert bridge_java.contains('shouldInterceptRequest(')
	assert bridge_java.contains('evaluateJavascript(')
	assert bridge_java.contains('nativeInit(')
	assert bridge_java.contains('nativePostMessage(')
	assert bridge_java.contains('nativeSchemeRequest(')
	assert bridge_java.contains('nativeShouldOverrideUrl(')
	assert bridge_java.contains('nativeOnLifecycle(')
	assert bridge_java.contains('nativeDispatchMain(')
	assert bridge_java.contains('public static void createWebView(')
	assert bridge_java.contains('public static void navigate(')
	assert bridge_java.contains('public static void evalJs(')
	assert bridge_java.contains('public static void evalJsWithResult(')
	assert bridge_java.contains('public static native void nativeEvalResult(')
	assert bridge_java.contains('ValueCallback<String>')
	assert bridge_java.contains('public static void setTitle(')
	assert bridge_java.contains('public static void destroy(')
	assert bridge_java.contains('public static void dispatchMain(')
	assert bridge_java.contains('public static void setBridgeScript(')
	assert bridge_java.contains('public static void loadHtml(')
	assert bridge_java.contains("frame-ancestors 'none'")
}

// test_android_activity_has_no_action_bar verifies that the activity uses a
// NoActionBar theme, so no native title bar is drawn above the WebView.
fn test_android_activity_has_no_action_bar() {
	cfg := PackageConfig{
		name:      'vulpi-probe'
		version:   '0.17.0'
		binary:    'vulpi-probe'
		bundle_id: 'dev.vulpi.probe'
	}
	manifest := cfg.android_manifest_xml()!
	assert android_activity_theme.ends_with('.NoActionBar')
	activity := manifest.all_after('<activity').all_before('>')
	assert activity.contains('android:theme="${android_activity_theme}"')
	assert manifest.count('android:theme=') == 1
}

// Camera capture, gallery pick and barcode scan run on a worker thread and must
// ask for the runtime permission (system dialog) instead of only checking it:
// a never-requested permission used to come back as `denied` with no prompt.
fn test_android_media_requests_runtime_permission() {
	bridge := vulpi_bridge_java()
	for method in ['capturePhoto(', 'pickImages(', 'scanBarcode('] {
		body := bridge.all_after('public static String[] ${method}').all_before('\n    }\n')
		assert body.contains('requestPermission('), method
		assert !body.contains('checkPermission('), method
	}
}

// CredentialStore on Android: the JNI signatures in
// webview/secure_storage_android.h must match the generated bridge, and only
// Keystore-encrypted data may reach SharedPreferences.
fn test_android_bridge_exposes_keystore_credentials() {
	bridge := vulpi_bridge_java()
	assert bridge.contains('public static boolean credentialSet(String app, String key, byte[] value)')
	assert bridge.contains('public static byte[] credentialGet(String app, String key)')
	assert bridge.contains('public static boolean credentialDelete(String app, String key)')
	assert bridge.contains('KeyStore.getInstance("AndroidKeyStore")')
	assert bridge.contains('"AES/GCM/NoPadding"')
	assert bridge.contains('cipher.updateAAD(')
	assert bridge.contains('Context.MODE_PRIVATE')
	header := os.read_file(os.join_path(@VMODROOT, 'webview', 'secure_storage_android.h')) or {
		panic(err)
	}
	assert header.contains('"credentialSet", "(Ljava/lang/String;Ljava/lang/String;[B)Z"')
	assert header.contains('"credentialGet", "(Ljava/lang/String;Ljava/lang/String;)[B"')
	assert header.contains('"credentialDelete", "(Ljava/lang/String;Ljava/lang/String;)Z"')
}

// test_android_and_ios_mobile_dialogs_clipboard_notifications_parity verifies
// that Android JNI signatures match VulpiBridge.java and that Android/iOS
// shims wire SAF, AlertDialog, ClipboardManager, NotificationChannel,
// UIDocumentPickerViewController, UIAlertController, UIPasteboard, and
// UNUserNotificationCenter.
fn test_android_and_ios_mobile_dialogs_clipboard_notifications_parity() {
	bridge := vulpi_bridge_java()
	activity := vulpi_activity_java()

	// Android Java bridge methods and framework APIs.
	assert bridge.contains('public static String[] dialogPick(final int kind, final String title, final String defaultPath,')
	assert bridge.contains('Intent.ACTION_OPEN_DOCUMENT')
	assert bridge.contains('Intent.ACTION_CREATE_DOCUMENT')
	assert bridge.contains('Intent.ACTION_OPEN_DOCUMENT_TREE')
	assert bridge.contains('takePersistableUriPermission(')
	assert bridge.contains('public static int showMessageDialog(final int kind, final int buttons, final String title,')
	assert bridge.contains('new AlertDialog.Builder(')
	assert bridge.contains('public static String clipboardReadText()')
	assert bridge.contains('public static boolean clipboardWriteText(final String text)')
	assert bridge.contains('Context.CLIPBOARD_SERVICE')
	assert bridge.contains('public static String showLocalNotification(final String id, final String title, final String body,')
	assert bridge.contains('new NotificationChannel(')
	assert bridge.contains('android.permission.POST_NOTIFICATIONS')
	assert bridge.contains('public static native void nativeOnNotificationActivated(String id, String action);')
	assert activity.contains('VulpiBridge.nativeOnNotificationActivated(')
	assert bridge.contains('public static byte[] contentReadBytes(final String uriStr)')
	assert bridge.contains('public static boolean contentWriteBytes(final String uriStr, final byte[] data)')
	assert bridge.contains('public static long[] contentStat(final String uriStr)')
	assert bridge.contains('public static String contentList(final String uriStr)')
	assert bridge.contains('public static boolean contentExists(final String uriStr)')
	assert bridge.contains('public static boolean contentDelete(final String uriStr)')

	// Android C header JNI signature parity.
	dlg_h := os.read_file(os.join_path(@VMODROOT, 'webview', 'dialogs_android.h')) or { panic(err) }
	assert dlg_h.contains('"dialogPick"')
	assert dlg_h.contains('"(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Z)[Ljava/lang/String;"')
	assert dlg_h.contains('"showMessageDialog"')
	assert dlg_h.contains('"(IILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)I"')

	clip_h := os.read_file(os.join_path(@VMODROOT, 'webview', 'clipboard_android.h')) or {
		panic(err)
	}
	assert clip_h.contains('"clipboardReadText", "()Ljava/lang/String;"')
	assert clip_h.contains('"clipboardWriteText", "(Ljava/lang/String;)Z"')

	notif_h := os.read_file(os.join_path(@VMODROOT, 'webview', 'notifications_android.h')) or {
		panic(err)
	}
	assert notif_h.contains('"showLocalNotification"')
	assert notif_h.contains('"(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;"')

	fs_h := os.read_file(os.join_path(@VMODROOT, 'plugins', 'fs', 'content_uri_android.h')) or {
		panic(err)
	}
	assert fs_h.contains('"contentReadBytes", "(Ljava/lang/String;)[B"')
	assert fs_h.contains('"contentWriteBytes", "(Ljava/lang/String;[B)Z"')
	assert fs_h.contains('"contentStat", "(Ljava/lang/String;)[J"')
	assert fs_h.contains('"contentList", "(Ljava/lang/String;)Ljava/lang/String;"')
	assert fs_h.contains('"contentExists", "(Ljava/lang/String;)Z"')
	assert fs_h.contains('"contentDelete", "(Ljava/lang/String;)Z"')

	// iOS Objective-C shims.
	ios_dlg := os.read_file(os.join_path(@VMODROOT, 'webview', 'dialogs_ios_shim.m')) or {
		panic(err)
	}
	assert ios_dlg.contains('UIDocumentPickerViewController')
	assert ios_dlg.contains('startAccessingSecurityScopedResource')
	assert ios_dlg.contains('UIAlertController')

	ios_clip := os.read_file(os.join_path(@VMODROOT, 'webview', 'clipboard_ios.h')) or {
		panic(err)
	}
	assert ios_clip.contains('UIPasteboard')

	ios_notif := os.read_file(os.join_path(@VMODROOT, 'webview', 'notifications_ios_shim.m')) or {
		panic(err)
	}
	assert ios_notif.contains('UNUserNotificationCenter')
}

// test_android_activity_never_restarts_v_main_in_process verifies that the
// activity is not recreated on common configuration changes and that
// onDestroy ends the process after the native teardown, since the V runtime
// cannot run main twice in one process.
fn test_android_activity_never_restarts_v_main_in_process() {
	cfg := PackageConfig{
		name:      'vulpi-probe'
		version:   '0.17.0'
		binary:    'vulpi-probe'
		bundle_id: 'dev.vulpi.probe'
	}
	manifest := cfg.android_manifest_xml()!
	declared := android_activity_config_changes.split('|')
	for change in ['orientation', 'screenSize', 'keyboardHidden', 'uiMode', 'locale', 'fontScale',
		'density'] {
		assert change in declared, change
	}
	assert manifest.contains('android:configChanges="${android_activity_config_changes}"')

	activity_java := vulpi_activity_java()
	on_destroy := activity_java.all_after('protected void onDestroy() {').all_before('public void onLowMemory()')
	lifecycle_idx := on_destroy.index('VulpiBridge.nativeOnLifecycle(5);') or { -1 }
	destroy_idx := on_destroy.index('VulpiBridge.destroy(') or { -1 }
	super_idx := on_destroy.index('super.onDestroy();') or { -1 }
	kill_idx := on_destroy.index('android.os.Process.killProcess(android.os.Process.myPid());') or {
		-1
	}
	assert lifecycle_idx >= 0
	assert destroy_idx > lifecycle_idx
	assert super_idx > destroy_idx
	assert kill_idx > super_idx
}

fn test_materialize_android_project_and_fail_closed_aab() {
	root := os.join_path(os.temp_dir(), 'vulpi-android-mat-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	stage := os.join_path(root, 'stage')
	os.mkdir_all(os.join_path(src, 'assets'))!
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'assets', 'icon.png'), 'PNG-DATA')!
	os.write_file(os.join_path(src, 'dist', 'index.html'), '<h1>Hello</h1>')!

	cfg := PackageConfig{
		name:          'demo'
		version:       '0.17.0'
		binary:        'demo'
		icon:          'assets/icon.png'
		resources_dir: 'dist'
		bundle_id:     'dev.vulpi.demo'
	}
	written := cfg.materialize_android_project(src, stage)!
	assert 'AndroidManifest.xml' in written
	assert 'res/values/strings.xml' in written
	assert 'res/mipmap-xxxhdpi/ic_launcher.png' in written
	assert 'java/dev/vulpi/runtime/VulpiActivity.java' in written
	assert 'java/dev/vulpi/runtime/VulpiBridge.java' in written
	assert 'assets/dist/index.html' in written
	assert os.is_file(os.join_path(stage, 'java', 'dev', 'vulpi', 'runtime', 'VulpiBridge.java'))

	// With missing SDK/bundletool, AAB fails closed with AndroidBuildError
	old_sdk := os.getenv('ANDROID_SDK_ROOT')
	old_home := os.getenv('ANDROID_HOME')
	old_path := os.getenv('PATH')
	defer {
		os.setenv('ANDROID_SDK_ROOT', old_sdk, true)
		os.setenv('ANDROID_HOME', old_home, true)
		os.setenv('PATH', old_path, true)
	}
	os.setenv('ANDROID_SDK_ROOT', os.join_path(root, 'no-sdk'), true)
	os.setenv('ANDROID_HOME', os.join_path(root, 'no-sdk'), true)
	os.setenv('PATH', root, true)
	mut got_err := false
	cfg.build_android_aab(src, '.', os.join_path(root, 'out'), false) or {
		got_err = err is AndroidBuildError
	}
	assert got_err, 'expected AndroidBuildError when Android SDK is missing'
}

fn test_ios_info_plist_materialize_and_ipa_zip_layout() {
	root := os.join_path(os.temp_dir(), 'vulpi-ios-mat-${os.getpid()}')
	os.rmdir_all(root) or {}
	defer {
		os.rmdir_all(root) or {}
	}
	src := os.join_path(root, 'src')
	out := os.join_path(root, 'out')
	os.mkdir_all(os.join_path(src, 'dist'))!
	os.write_file(os.join_path(src, 'demo'), 'MACHO-STUB')!
	os.write_file(os.join_path(src, 'dist', 'index.html'), '<h1>iOS</h1>')!

	cfg := PackageConfig{
		name:                  'demo'
		version:               '0.17.0'
		binary:                'demo'
		bundle_id:             'dev.vulpi.demo'
		resources_dir:         'dist'
		ios_deployment_target: '16.0'
		mobile_orientation:    'portrait'
	}

	sim_plist := cfg.ios_info_plist(true)!
	assert sim_plist.contains('<string>iPhoneSimulator</string>')
	assert sim_plist.contains('<string>16.0</string>')
	assert sim_plist.contains('<string>dev.vulpi.demo</string>')
	assert sim_plist.contains('<string>UIInterfaceOrientationPortrait</string>')

	dev_plist := cfg.ios_info_plist(false)!
	assert dev_plist.contains('<string>iPhoneOS</string>')

	ota := ios_ota_manifest_plist('https://example.com/app.ipa', 'dev.vulpi.demo', '0.17.0', 'Demo')
	assert ota.contains('<string>software-package</string>')
	assert ota.contains('<string>https://example.com/app.ipa</string>')

	assert cfg.ios_bundle_plan(false)! == ['Demo.app/demo', 'Demo.app/Info.plist']
	assert cfg.ios_bundle_plan(true)! == ['Payload/Demo.app/demo', 'Payload/Demo.app/Info.plist']

	written := cfg.materialize_ios_bundle(src, out, true)!
	assert 'Demo.app/demo' in written
	assert 'Demo.app/Info.plist' in written
	assert 'Demo.app/dist/index.html' in written

	ipa_path := os.join_path(out, cfg.ios_ipa_file_name()!)
	package_ios_ipa(os.join_path(out, 'Demo.app'), ipa_path)!
	assert os.is_file(ipa_path) && os.file_size(ipa_path) > 0

	mut z := szip.open(ipa_path, .no_compression, .read_only)!
	defer { z.close() }
	mut names := []string{}
	total := z.total()!
	for i in 0 .. total {
		z.open_entry_by_index(i)!
		names << z.name()
		z.close_entry()
	}
	assert 'Payload/Demo.app/demo' in names
	assert 'Payload/Demo.app/Info.plist' in names
	assert 'Payload/Demo.app/dist/index.html' in names

	$if !macos {
		mut ios_err := false
		cfg.build_ios_app(src, '.', out, true, false, false) or { ios_err = err is IosBuildError }
		assert ios_err, 'expected IosBuildError on non-macOS host'
	}
}

fn test_mobile_bundler_m2_deep_links_permissions_and_status_bar() ! {
	cfg := PackageConfig{
		name:                         'mobileprobe'
		version:                      '0.18.0'
		binary:                       'mobileprobe'
		bundle_id:                    'dev.vulpi.mobileprobe'
		mobile_url_schemes:           ['vulpiprobe']
		mobile_permissions:           ['camera', 'microphone', 'geolocation', 'notifications',
			'photos', 'biometrics', 'haptics']
		mobile_status_bar_style:      'light'
		mobile_status_bar_background: '#0f172a'
		mobile_status_bar_overlay:    true
		mobile_status_bar_visible:    true
		mobile_usage_descriptions:    {
			'NSCameraUsageDescription': 'Custom probe camera description.'
		}
	}
	manifest := cfg.android_manifest_xml()!
	assert manifest.contains('android.permission.CAMERA')
	assert manifest.contains('android.permission.RECORD_AUDIO')
	assert manifest.contains('android.permission.ACCESS_FINE_LOCATION')
	assert manifest.contains('android.permission.POST_NOTIFICATIONS')
	assert manifest.contains('android.permission.USE_BIOMETRIC')
	assert manifest.contains('android.permission.VIBRATE')
	assert manifest.contains('<data android:scheme="vulpiprobe" />')
	assert manifest.contains('dev.vulpi.runtime.VulpiFileProvider')
	assert manifest.contains('dev.vulpi.mobileprobe.vulpi.fileprovider')

	act := vulpi_activity_java()
	assert act.contains('onNewIntent(')
	assert act.contains('OnBackInvokedCallback')
	assert act.contains('nativeOnDeepLink(')
	assert act.contains('onRequestPermissionsResult(')

	bridge := vulpi_bridge_java()
	assert bridge.count('@JavascriptInterface') == 1
	assert !bridge.contains('webView.getUrl()')
	assert !bridge.contains('wv.getUrl()')
	assert !bridge.contains('view.getUrl()')
	assert bridge.contains('setStatusBar(')
	assert bridge.contains('checkPermission(')
	assert bridge.contains('requestPermission(')
	assert bridge.contains('triggerHaptic(')
	assert bridge.contains('shareContent(')
	assert bridge.contains('biometricsAvailable(')
	assert bridge.contains('authenticateBiometric(')
	assert bridge.contains('mobile:back_pressed')

	fp := vulpi_file_provider_java()
	assert fp.contains('class VulpiFileProvider extends ContentProvider')

	plist := cfg.ios_info_plist(true)!
	assert plist.contains('<key>CFBundleURLTypes</key>')
	assert plist.contains('<string>vulpiprobe</string>')
	assert plist.contains('<key>UIViewControllerBasedStatusBarAppearance</key>')
	assert plist.contains('<string>UIStatusBarStyleLightContent</string>')
	assert plist.contains('<key>NSCameraUsageDescription</key>')
	assert plist.contains('Custom probe camera description.')
	assert plist.contains('<key>NSMicrophoneUsageDescription</key>')
	assert plist.contains('<key>NSLocationWhenInUseUsageDescription</key>')
	assert plist.contains('<key>NSPhotoLibraryUsageDescription</key>')
	assert plist.contains('<key>NSFaceIDUsageDescription</key>')
}

fn test_android_v_codegen_targets_each_abi_arch() ! {
	assert v_arch_for_android_abi('arm64-v8a')! == 'arm64'
	assert v_arch_for_android_abi('armeabi-v7a')! == 'arm32'
	assert v_arch_for_android_abi('x86_64')! == 'amd64'
	assert v_arch_for_android_abi('x86')! == 'i386'
	if _ := v_arch_for_android_abi('mips') {
		assert false, 'expected unsupported ABI to be rejected'
	}

	// `v -os android` without `-arch` bakes the host CPU's closure
	// trampolines into the library, which crashes (SIGILL) on the device.
	cmd := android_v_codegen_cmd('v', 'arm64-v8a', true, '/tmp/out.c', '')!
	assert cmd == ['v', '-no-parallel', '-os', 'android', '-arch', 'arm64', '-prod', '-o', '/tmp/out.c',
		'.']
	dbg := android_v_codegen_cmd('v', 'x86_64', false, '/tmp/x.c', ' main.v ')!
	assert dbg == ['v', '-no-parallel', '-os', 'android', '-arch', 'amd64', '-o', '/tmp/x.c', 'main.v']

	// Each ABI gets its own translation unit.
	assert android_c_file_name('arm64-v8a') != android_c_file_name('x86_64')
}

fn test_android_jni_enables_gc_thread_registration_before_v_main() ! {
	jni := os.read_file(os.join_path(@VMODROOT, 'webview', 'webview_android_jni.c'))!
	enable_idx := jni.index('vulpi_gc_enable_thread_registration();') or {
		assert false, 'JNI glue must enable GC thread registration'
		return
	}
	main_idx := jni.index('vulpi_v_main(1, argv);') or {
		assert false, 'JNI glue must start vulpi_v_main'
		return
	}
	assert enable_idx < main_idx
	assert jni.contains('GC_allow_register_threads();')
}

fn test_android_release_signing_and_fdroid_reproducible_foss() ! {
	cfg := PackageConfig{
		name:                      'fossapp'
		version:                   '1.2.3'
		binary:                    'fossapp'
		android_keystore_path:     'keys/upload.jks'
		android_key_alias:         'upload'
		android_play_app_signing:  true
		android_reproducible_foss: true
		mobile_permissions:        ['notifications']
	}
	plan := cfg.validate_android_release_signing()!
	assert plan.keystore_path == 'keys/upload.jks'
	assert plan.keystore_source == 'config'
	assert plan.key_alias == 'upload'
	assert plan.play_app_signing
	assert plan.reproducible_foss
	assert plan.artifact_format == 'aab'
	assert plan.normalize_zip_timestamps

	// Reproducible FOSS mode rejects proprietary Google/Firebase permissions.
	bad_foss := PackageConfig{
		name:                      'fossapp'
		version:                   '1.2.3'
		binary:                    'fossapp'
		android_reproducible_foss: true
		mobile_permissions:        ['com.google.android.c2dm.permission.RECEIVE']
	}
	mut rejected := false
	bad_foss.validate_android_release_signing() or { rejected = true }
	assert rejected

	// Deterministic ZIP timestamp normalization rewrites Local & Central headers.
	tmp := os.join_path(os.temp_dir(), 'vulpi_repro_zip_test_${os.getpid()}')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	src_file := os.join_path(tmp, 'hello.txt')
	os.write_file(src_file, 'deterministic-fdroid-payload')!
	z1 := os.join_path(tmp, 'a.apk')
	z2 := os.join_path(tmp, 'b.apk')
	for zpath in [z1, z2] {
		mut z := szip.open(zpath, .default_compression, .write)!
		z.open_entry('assets/hello.txt')!
		z.create_entry(src_file)!
		z.close_entry()
		z.close()
		patched := normalize_zip_timestamps(zpath)!
		assert patched >= 2
	}
	assert compute_sha256_file(z1)! == compute_sha256_file(z2)!
}

fn test_ios_release_signing_provisioning_and_testflight_plan() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_ios_sign_test_${os.getpid()}')
	os.mkdir_all(tmp)!
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(tmp, 'myiosapp'), 'fake-macho')!
	os.write_file(os.join_path(tmp, 'dist.mobileprovision'), 'fake-profile')!

	// app-store without team_id fails closed.
	missing_team := PackageConfig{
		name:                  'myiosapp'
		version:               '1.0.0'
		binary:                'myiosapp'
		ios_export_method:     'app-store'
		ios_upload_testflight: true
	}
	mut failed := false
	missing_team.validate_ios_release_signing() or { failed = true }
	assert failed

	cfg := PackageConfig{
		name:                     'myiosapp'
		version:                  '1.0.0'
		binary:                   'myiosapp'
		ios_bundle_id:            'dev.vulpi.myiosapp'
		ios_team_id:              'TEAM123456'
		ios_signing_identity:     'Apple Distribution: Vulpi (TEAM123456)'
		ios_provisioning_profile: 'dist.mobileprovision'
		ios_export_method:        'app-store'
		ios_upload_testflight:    true
		ios_notarize:             true
	}
	plan := cfg.validate_ios_release_signing()!
	assert plan.team_id == 'TEAM123456'
	assert plan.export_method == 'app-store'
	assert plan.signing_identity == 'Apple Distribution: Vulpi (TEAM123456)'
	assert plan.upload_cmd.len > 0 && plan.upload_cmd[0] == 'xcrun'
	assert plan.notarize_cmd.len > 0 && plan.notarize_cmd[1] == 'notarytool'

	// Provisioning profile is embedded inside `<Name>.app/embedded.mobileprovision`.
	out_dir := os.join_path(tmp, 'out')
	written := cfg.materialize_ios_bundle(tmp, out_dir, false)!
	assert written.any(it.ends_with('/embedded.mobileprovision'))
	assert os.is_file(os.join_path(out_dir, cfg.ios_app_dir_name(), 'embedded.mobileprovision'))
}
