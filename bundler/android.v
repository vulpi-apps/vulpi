// Android packaging and APK/AAB build orchestration for vulpi.bundler.
//
// Generates `AndroidManifest.xml`, `res/`, `dev/vulpi/runtime/VulpiActivity.java`,
// and `dev/vulpi/runtime/VulpiBridge.java` (fixed `dev.vulpi.runtime` package so
// JNI symbols match `webview/webview_android_jni.c` regardless of app
// `bundle_id`), compiles V via `v -os android`, compiles `libvulpi_app.so`
// with Android NDK `clang`, dexes Java, links resources via `aapt2`, aligns
// with `zipalign`, and signs with `apksigner` using `VULPI_ANDROID_KEYSTORE`
// or an ephemeral debug keystore.
module bundler

import compress.szip
import os

// AndroidBuildError is returned when Android toolchain discovery, C/JNI
// compilation, resource linking, or APK/AAB signing fails.
pub struct AndroidBuildError {
pub:
	// message is the human-readable error message.
	message string
}

// msg returns the AndroidBuildError message (IError).
pub fn (e AndroidBuildError) msg() string {
	return e.message
}

// code returns 1 for AndroidBuildError (IError).
pub fn (e AndroidBuildError) code() int {
	return 1
}

// AndroidToolchain holds discovered Android SDK, NDK, and JDK tool paths.
pub struct AndroidToolchain {
pub:
	// sdk_root is the Android SDK root directory.
	sdk_root string
	// ndk_root is the Android NDK root directory.
	ndk_root string
	// build_tools_dir is the selected `build-tools/<version>` directory.
	build_tools_dir string
	// android_jar is the selected `platforms/android-<api>/android.jar` path.
	android_jar string
	// aapt2 is the path to `aapt2`.
	aapt2 string
	// d8 is the path to `d8`.
	d8 string
	// zipalign is the path to `zipalign`.
	zipalign string
	// apksigner is the path to `apksigner`.
	apksigner string
	// javac is the path to `javac`.
	javac string
	// keytool is the path to `keytool`.
	keytool string
	// adb is the optional path to `adb`.
	adb string
	// bundletool is the optional path to `bundletool`.
	bundletool string
}

// effective_android_application_id returns the Android package/applicationId
// (`android_application_id` -> `bundle_id` -> `dev.vulpi.<name>`).
pub fn (c PackageConfig) effective_android_application_id() string {
	if c.android_application_id.trim_space() != '' {
		return c.android_application_id.trim_space()
	}
	return c.effective_bundle_id()
}

// effective_android_abis returns the configured Android ABI list, defaulting to
// `['arm64-v8a']`.
pub fn (c PackageConfig) effective_android_abis() []string {
	if c.mobile_abis.len > 0 {
		return c.mobile_abis
	}
	return ['arm64-v8a']
}

// android_version_code derives a positive monotonic integer `versionCode`
// from a semver string (`MAJOR * 10000 + MINOR * 100 + PATCH`).
pub fn android_version_code(version string) int {
	parts := parse_core(version) or { return 1 }
	if parts.len < 3 {
		return 1
	}
	code := parts[0] * 10000 + parts[1] * 100 + parts[2]
	return if code > 0 { code } else { 1 }
}

// android_apk_file_name returns the output APK filename (`<name>-<profile>.apk`).
pub fn (c PackageConfig) android_apk_file_name(profile string) !string {
	c.validate()!
	prof := if profile.trim_space() in ['dev', 'debug'] { 'dev' } else { 'release' }
	return '${c.name}-${prof}.apk'
}

// android_aab_file_name returns the output AAB filename (`<name>-<version>.aab`).
pub fn (c PackageConfig) android_aab_file_name() !string {
	c.validate()!
	return '${c.name}-${c.version}.aab'
}

// android_manifest_xml renders a validated `AndroidManifest.xml` for `c`.
pub fn (c PackageConfig) android_manifest_xml() !string {
	c.validate()!
	app_id := c.effective_android_application_id()
	if !is_valid_bundle_id(app_id) {
		return error('package android application_id "${app_id}" must be a reverse-DNS identifier')
	}
	min_sdk := if c.mobile_min_sdk > 0 { c.mobile_min_sdk } else { 24 }
	target_sdk := if c.mobile_target_sdk > 0 { c.mobile_target_sdk } else { 34 }
	ver_code := android_version_code(c.version)
	cleartext := if c.dev_cleartext_traffic { 'true' } else { 'false' }

	mut perms := ['android.permission.INTERNET']
	for p in c.mobile_permissions {
		for expanded in android_permission_entries(p) {
			if expanded != '' && expanded !in perms {
				perms << expanded
			}
		}
	}
	for p in c.effective_android_plugin_permissions() {
		if p != '' && p !in perms {
			perms << p
		}
	}
	has_nfc := 'android.permission.NFC' in perms
	schemes := c.effective_mobile_url_schemes()

	orientation_attr := match c.mobile_orientation {
		'portrait' { ' android:screenOrientation="portrait"' }
		'landscape' { ' android:screenOrientation="landscape"' }
		else { '' }
	}
	icon_attr := if c.icon != '' && c.icon.to_lower().ends_with('.png') {
		' android:icon="@mipmap/ic_launcher"'
	} else {
		''
	}

	mut lines := []string{}
	lines << '<?xml version="1.0" encoding="utf-8"?>'
	lines << '<manifest xmlns:android="http://schemas.android.com/apk/res/android"'
	lines << '    package="${xml_escape(app_id)}"'
	lines << '    android:versionCode="${ver_code}"'
	lines << '    android:versionName="${xml_escape(c.version)}">'
	lines << ''
	lines << '    <uses-sdk android:minSdkVersion="${min_sdk}" android:targetSdkVersion="${target_sdk}" />'
	for perm in perms {
		lines << '    <uses-permission android:name="${xml_escape(perm)}" />'
	}
	if has_nfc {
		lines << '    <uses-feature android:name="android.hardware.nfc" android:required="false" />'
	}
	lines << ''
	lines << '    <application'
	lines << '        android:label="@string/app_name"'
	lines << '        android:allowBackup="false"'
	lines << '        android:extractNativeLibs="true"'
	lines << '        android:usesCleartextTraffic="${cleartext}"${icon_attr}>'
	lines << '        <activity'
	lines << '            android:name="dev.vulpi.runtime.VulpiActivity"'
	lines << '            android:exported="true"'
	lines << '            android:launchMode="singleTask"'
	// The V runtime cannot be started twice in one process, so the activity
	// must not be recreated in place: declare every common configuration
	// change (the WebView adapts on its own, e.g. `prefers-color-scheme`).
	lines << '            android:configChanges="${android_activity_config_changes}"'
	lines << '            android:theme="${android_activity_theme}"${orientation_attr}>'
	lines << '            <intent-filter>'
	lines << '                <action android:name="android.intent.action.MAIN" />'
	lines << '                <category android:name="android.intent.category.LAUNCHER" />'
	lines << '            </intent-filter>'
	if schemes.len > 0 {
		lines << '            <intent-filter>'
		lines << '                <action android:name="android.intent.action.VIEW" />'
		lines << '                <category android:name="android.intent.category.DEFAULT" />'
		lines << '                <category android:name="android.intent.category.BROWSABLE" />'
		for scheme in schemes {
			lines << '                <data android:scheme="${xml_escape(scheme)}" />'
		}
		lines << '            </intent-filter>'
	}
	for fa_line in android_file_assoc_intent_filters(c) {
		lines << fa_line
	}
	lines << '        </activity>'
	lines << '        <provider'
	lines << '            android:name="dev.vulpi.runtime.VulpiFileProvider"'
	lines << '            android:authorities="${xml_escape(app_id)}.vulpi.fileprovider"'
	lines << '            android:exported="false"'
	lines << '            android:grantUriPermissions="true" />'
	lines << '        <receiver'
	lines << '            android:name="dev.vulpi.runtime.VulpiNotificationReceiver"'
	lines << '            android:exported="false" />'
	for extra_entry in c.effective_android_manifest_entries() {
		lines << '        ${extra_entry}'
	}
	lines << '    </application>'
	lines << '</manifest>'
	return lines.join('\n') + '\n'
}

// android_permission_entries expands a logical mobile permission (`camera`,
// `microphone`, `geolocation`, `notifications`, `photos`, `biometrics`,
// `haptics`, `connectivity`) or passes through an explicit `android.permission.*` string.
pub fn android_permission_entries(raw string) []string {
	trimmed := raw.trim_space()
	if trimmed == '' {
		return []string{}
	}
	return match trimmed.to_lower() {
		'camera' { ['android.permission.CAMERA'] }
		'microphone', 'audio' { ['android.permission.RECORD_AUDIO'] }
		'geolocation', 'location' {
			['android.permission.ACCESS_FINE_LOCATION', 'android.permission.ACCESS_COARSE_LOCATION']
		}
		'notifications', 'notification' { ['android.permission.POST_NOTIFICATIONS'] }
		'photos', 'photo_library', 'media_library' {
			['android.permission.READ_MEDIA_IMAGES', 'android.permission.READ_EXTERNAL_STORAGE']
		}
		'biometrics', 'biometric' { ['android.permission.USE_BIOMETRIC'] }
		'haptics', 'vibrate' { ['android.permission.VIBRATE'] }
		'connectivity', 'network' { ['android.permission.ACCESS_NETWORK_STATE'] }
		'nfc' { ['android.permission.NFC'] }
		else { [trimmed] }
	}
}

// android_strings_xml renders `res/values/strings.xml` for `c`.
pub fn (c PackageConfig) android_strings_xml() !string {
	c.validate()!
	display := macos_display_name(c.name)
	return [
		'<?xml version="1.0" encoding="utf-8"?>',
		'<resources>',
		'    <string name="app_name">${xml_escape(display)}</string>',
		'</resources>',
	].join('\n') + '\n'
}

// android_activity_theme is the framework theme of `VulpiActivity`. The
// WebView fills the whole window, so the activity must not draw the default
// title/action bar above the page. `DeviceDefault` keeps the OEM look for
// system UI; `Light` gives a white window background before the first paint.
pub const android_activity_theme = '@android:style/Theme.DeviceDefault.Light.NoActionBar'

// android_activity_config_changes lists the configuration changes that
// `VulpiActivity` handles itself instead of being destroyed and recreated.
pub const android_activity_config_changes = 'orientation|screenSize|keyboardHidden|smallestScreenSize|screenLayout|uiMode|locale|layoutDirection|fontScale|density|keyboard|navigation'

// vulpi_activity_java returns `dev/vulpi/runtime/VulpiActivity.java` using the
// fixed `dev.vulpi.runtime` package so JNI symbol names remain independent of
// the application `bundle_id`.
pub fn vulpi_activity_java() string {
	return 'package dev.vulpi.runtime;

import android.app.Activity;
import android.content.Intent;
import android.os.Build;
import android.os.Bundle;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;

public class VulpiActivity extends Activity {
    private VulpiBridge bridge;
    private Object backInvokedCallback;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        System.loadLibrary("vulpi_app");
        this.bridge = new VulpiBridge(this);
        handleDeepLinkIntent(getIntent());
        VulpiBridge.nativeInit(this, this.bridge);
        handleNotificationIntent(getIntent());
        VulpiBridge.nativeOnLifecycle(0);
        if (Build.VERSION.SDK_INT >= 33) {
            OnBackInvokedCallback cb = new OnBackInvokedCallback() {
                @Override
                public void onBackInvoked() {
                    if (VulpiActivity.this.bridge != null) {
                        VulpiActivity.this.bridge.handleBackPressed();
                    } else {
                        finish();
                    }
                }
            };
            this.backInvokedCallback = cb;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT, cb);
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handleDeepLinkIntent(intent);
        handleNotificationIntent(intent);
    }

    private void handleNotificationIntent(Intent intent) {
        if (intent == null) return;
        String notifId = intent.getStringExtra("vulpi_notif_id");
        if (notifId != null && !notifId.isEmpty()) {
            String notifAction = intent.getStringExtra("vulpi_notif_action");
            VulpiBridge.nativeOnNotificationActivated(notifId,
                    notifAction != null && !notifAction.isEmpty() ? notifAction : "default");
        }
    }

    private void handleDeepLinkIntent(Intent intent) {
        if (intent == null) return;
        String action = intent.getAction();
        if (Intent.ACTION_VIEW.equals(action)) {
            String dataStr = intent.getDataString();
            if (dataStr != null && !dataStr.isEmpty()) {
                VulpiBridge.nativeOnDeepLink(dataStr);
            }
        }
    }

    @Override
    public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        VulpiBridge.onPermissionResult(requestCode, permissions, grantResults);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        VulpiBridge.onActivityResult(requestCode, resultCode, data);
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        if (this.bridge != null) {
            this.bridge.handleBackPressed();
            return;
        }
        super.onBackPressed();
    }

    @Override
    protected void onStart() {
        super.onStart();
        VulpiBridge.nativeOnLifecycle(1);
    }

    @Override
    protected void onResume() {
        super.onResume();
        VulpiBridge.nativeOnLifecycle(2);
    }

    @Override
    protected void onPause() {
        VulpiBridge.nativeOnLifecycle(3);
        super.onPause();
    }

    @Override
    protected void onStop() {
        VulpiBridge.nativeOnLifecycle(4);
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        if (Build.VERSION.SDK_INT >= 33 && this.backInvokedCallback != null) {
            try {
                getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback(
                        (OnBackInvokedCallback) this.backInvokedCallback);
            } catch (Exception ignored) {
            }
            this.backInvokedCallback = null;
        }
        VulpiBridge.nativeOnLifecycle(5);
        if (this.bridge != null) {
            VulpiBridge.destroy(this.bridge.getNativeHandle());
        }
        super.onDestroy();
        // The V runtime cannot run main a second time in this process: on
        // the next launch nativeInit would re-run it and the reset closure
        // state crashes the app (SIGSEGV). End the process now so every
        // launch starts fresh. killProcess skips native global destructors,
        // which would otherwise race the WebView RenderThread teardown.
        android.os.Process.killProcess(android.os.Process.myPid());
    }

    @Override
    public void onLowMemory() {
        super.onLowMemory();
        VulpiBridge.nativeOnLifecycle(6);
    }
}
'
}

// vulpi_file_provider_java returns `dev/vulpi/runtime/VulpiFileProvider.java`
// serving canonical scoped files inside `filesDir` or `cacheDir` via `content://`.
pub fn vulpi_file_provider_java() string {
	return 'package dev.vulpi.runtime;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import android.webkit.MimeTypeMap;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;

public class VulpiFileProvider extends ContentProvider {
    public static Uri getUriForFile(Context ctx, File file) throws IOException {
        if (ctx == null || file == null) {
            throw new IOException("context and file are required");
        }
        String canonical = file.getCanonicalPath();
        File filesDir = ctx.getFilesDir();
        File cacheDir = ctx.getCacheDir();
        String filesRoot = filesDir != null ? filesDir.getCanonicalPath() : "";
        String cacheRoot = cacheDir != null ? cacheDir.getCanonicalPath() : "";
        String rel;
        if (!filesRoot.isEmpty() && canonical.startsWith(filesRoot + File.separator)) {
            rel = "files/" + canonical.substring(filesRoot.length() + 1);
        } else if (!cacheRoot.isEmpty() && canonical.startsWith(cacheRoot + File.separator)) {
            rel = "cache/" + canonical.substring(cacheRoot.length() + 1);
        } else {
            throw new SecurityException("file outside app files/cache sandbox");
        }
        return new Uri.Builder()
                .scheme("content")
                .authority(ctx.getPackageName() + ".vulpi.fileprovider")
                .encodedPath("/" + Uri.encode(rel, "/"))
                .build();
    }

    private File resolveUriFile(Uri uri) throws FileNotFoundException {
        Context ctx = getContext();
        if (ctx == null || uri == null) {
            throw new FileNotFoundException("missing context or uri");
        }
        String path = uri.getPath();
        if (path == null) {
            throw new FileNotFoundException("empty path");
        }
        while (path.startsWith("/")) {
            path = path.substring(1);
        }
        File baseDir;
        String sub;
        if (path.startsWith("files/")) {
            baseDir = ctx.getFilesDir();
            sub = path.substring("files/".length());
        } else if (path.startsWith("cache/")) {
            baseDir = ctx.getCacheDir();
            sub = path.substring("cache/".length());
        } else {
            throw new FileNotFoundException("invalid provider scope");
        }
        if (baseDir == null || sub.isEmpty()) {
            throw new FileNotFoundException("invalid baseDir");
        }
        try {
            String baseCanonical = baseDir.getCanonicalPath();
            File target = new File(baseDir, sub);
            String targetCanonical = target.getCanonicalPath();
            if (!targetCanonical.startsWith(baseCanonical + File.separator)) {
                throw new FileNotFoundException("path traversal denied");
            }
            return target;
        } catch (IOException e) {
            throw new FileNotFoundException(e.getMessage());
        }
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Cursor query(Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
        try {
            File f = resolveUriFile(uri);
            MatrixCursor cur = new MatrixCursor(new String[] { OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE });
            cur.addRow(new Object[] { f.getName(), f.length() });
            return cur;
        } catch (FileNotFoundException e) {
            return null;
        }
    }

    @Override
    public String getType(Uri uri) {
        String name = uri != null ? uri.getLastPathSegment() : null;
        if (name != null) {
            int dot = name.lastIndexOf(\'.\');
            if (dot >= 0 && dot + 1 < name.length()) {
                String ext = name.substring(dot + 1).toLowerCase();
                String mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext);
                if (mime != null) return mime;
            }
        }
        return "application/octet-stream";
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException("read-only provider");
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("read-only provider");
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("read-only provider");
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (mode != null && !"r".equals(mode)) {
            throw new SecurityException("read-only provider");
        }
        File f = resolveUriFile(uri);
        return ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
    }
}
'
}

// vulpi_notification_receiver_java returns `dev/vulpi/runtime/VulpiNotificationReceiver.java`
// which fires scheduled local notifications via `NotificationManager` even when
// the app process has exited (backed by `AlarmManager`).
pub fn vulpi_notification_receiver_java() string {
	return 'package dev.vulpi.runtime;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.os.Build;

public class VulpiNotificationReceiver extends BroadcastReceiver {
    @Override
    @SuppressWarnings("deprecation")
    public void onReceive(Context ctx, Intent intent) {
        if (ctx == null || intent == null) return;
        String id = intent.getStringExtra("vulpi_notif_id");
        String title = intent.getStringExtra("vulpi_notif_title");
        String body = intent.getStringExtra("vulpi_notif_body");
        String channelId = intent.getStringExtra("vulpi_notif_channel");
        String image = intent.getStringExtra("vulpi_notif_image");
        String group = intent.getStringExtra("vulpi_notif_group");
        boolean silent = intent.getBooleanExtra("vulpi_notif_silent", false);
        boolean ongoing = intent.getBooleanExtra("vulpi_notif_ongoing", false);
        if (channelId == null || channelId.isEmpty()) {
            channelId = "vulpi_default";
        }
        NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm == null) return;
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel ch = new NotificationChannel(
                    channelId, "Vulpi", NotificationManager.IMPORTANCE_DEFAULT);
            nm.createNotificationChannel(ch);
        }
        Notification.Builder builder = (Build.VERSION.SDK_INT >= 26)
                ? new Notification.Builder(ctx, channelId)
                : new Notification.Builder(ctx);
        int iconRes = ctx.getApplicationInfo() != null ? ctx.getApplicationInfo().icon : 0;
        if (iconRes == 0) iconRes = android.R.drawable.ic_dialog_info;
        String effId = (id != null && !id.isEmpty()) ? id : ("sched-" + System.currentTimeMillis());
        int intId = effId.hashCode();
        Intent tap = new Intent(ctx, VulpiActivity.class);
        tap.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        tap.putExtra("vulpi_notif_id", effId);
        tap.putExtra("vulpi_notif_action", "default");
        int piFlags = PendingIntent.FLAG_UPDATE_CURRENT
                | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
        PendingIntent pi = PendingIntent.getActivity(ctx, intId, tap, piFlags);
        builder.setSmallIcon(iconRes)
                .setContentTitle(title != null ? title : "")
                .setContentText(body != null ? body : "")
                .setAutoCancel(!ongoing)
                .setOngoing(ongoing)
                .setContentIntent(pi);
        if (silent) {
            builder.setOnlyAlertOnce(true);
            if (Build.VERSION.SDK_INT < 26) {
                builder.setSound(null);
            }
        }
        if (group != null && !group.isEmpty() && Build.VERSION.SDK_INT >= 20) {
            builder.setGroup(group);
        }
        if (image != null && !image.isEmpty()) {
            try {
                Bitmap bmp = BitmapFactory.decodeFile(image);
                if (bmp != null) {
                    builder.setLargeIcon(bmp);
                    builder.setStyle(new Notification.BigPictureStyle().bigPicture(bmp));
                }
            } catch (Exception ignored) {
            }
        }
        nm.notify(effId, intId, builder.build());
    }
}
'
}

// vulpi_bridge_java returns `dev/vulpi/runtime/VulpiBridge.java` implementing
// the single `@JavascriptInterface public void postMessage(String raw)` bridge,
// UI-thread `volatile` origin/URL tracking (never calling `webView.getUrl()` in
// `postMessage`), frame/navigation checks, custom scheme interception, and static
// JNI callbacks matching `webview/webview_android_jni.c`.
pub fn vulpi_bridge_java() string {
	return 'package dev.vulpi.runtime;

import android.Manifest;
import android.app.Activity;
import android.app.AlarmManager;
import android.app.AlertDialog;
import android.app.KeyguardManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.RemoteInput;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ContentResolver;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Insets;
import android.hardware.biometrics.BiometricManager;
import android.hardware.biometrics.BiometricPrompt;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.media.AudioAttributes;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkInfo;
import android.net.Uri;
import android.nfc.NdefMessage;
import android.nfc.NfcAdapter;
import android.nfc.Tag;
import android.nfc.tech.IsoDep;
import android.nfc.tech.Ndef;
import android.nfc.tech.NdefFormatable;
import android.util.Base64;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.provider.DocumentsContract;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import android.view.HapticFeedbackConstants;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.webkit.JavascriptInterface;
import android.webkit.MimeTypeMap;
import android.webkit.ValueCallback;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public class VulpiBridge {
    private static final Handler MAIN_HANDLER = new Handler(Looper.getMainLooper());
    private static final ConcurrentHashMap<Long, VulpiBridge> INSTANCES = new ConcurrentHashMap<>();
    private static final int PERM_REQUEST_BASE = 4100;
    private static final int REQ_CAPTURE_PHOTO = 4201;
    private static final int REQ_PICK_IMAGES = 4202;
    private static final int REQ_SCAN_BARCODE = 4203;
    private static final int REQ_DIALOG_OPEN = 4210;
    private static final int REQ_DIALOG_SAVE = 4211;
    private static final int REQ_DIALOG_FOLDER = 4212;
    private static final String NOTIF_CHANNEL_ID = "vulpi_default";
    private static final Object PERM_LOCK = new Object();
    private static final Object ACT_LOCK = new Object();
    private static final ConcurrentHashMap<String, LocationListener> GEO_WATCHES = new ConcurrentHashMap<>();
    private static volatile CountDownLatch pendingPermLatch = null;
    private static volatile int pendingPermRequestCode = -1;
    private static volatile int pendingPermResult = 0;
    private static volatile CountDownLatch pendingActLatch = null;
    private static volatile int pendingActRequestCode = -1;
    private static volatile int pendingActResultCode = Activity.RESULT_CANCELED;
    private static volatile Intent pendingActData = null;
    private static volatile int lastImeHeightPx = 0;
    private static volatile boolean lastImeVisible = false;
    private static volatile VulpiBridge primaryInstance;
    private final Activity activity;
    private volatile WebView webView;
    private volatile long nativeHandle = 0L;
    private volatile String currentUrl = "";
    private volatile String currentOrigin = "";
    private volatile String bridgeScript = "";
    private volatile double safeTop = 0.0;
    private volatile double safeRight = 0.0;
    private volatile double safeBottom = 0.0;
    private volatile double safeLeft = 0.0;
    private volatile boolean statusBarOverlay = true;

    public VulpiBridge(Activity activity) {
        this.activity = activity;
        primaryInstance = this;
    }

    public long getNativeHandle() {
        return this.nativeHandle;
    }

    private static VulpiBridge resolveInstance(long handle) {
        VulpiBridge found = INSTANCES.get(handle);
        return found != null ? found : primaryInstance;
    }

    @JavascriptInterface
    public void postMessage(String raw) {
        if (raw == null || raw.isEmpty()) {
            return;
        }
        final String origin = this.currentOrigin;
        nativePostMessage(this.nativeHandle, raw, origin, true);
    }

    public static void createWebView(final long handle, final String title, final String url,
            final boolean debug) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return;
        target.nativeHandle = handle;
        INSTANCES.put(handle, target);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                if (title != null && !title.isEmpty()) {
                    target.activity.setTitle(title);
                }
                WebView wv = new WebView(target.activity);
                WebSettings settings = wv.getSettings();
                settings.setJavaScriptEnabled(true);
                settings.setDomStorageEnabled(true);
                settings.setAllowFileAccess(false);
                settings.setAllowContentAccess(false);
                settings.setAllowFileAccessFromFileURLs(false);
                settings.setAllowUniversalAccessFromFileURLs(false);
                settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
                if (debug) {
                    WebView.setWebContentsDebuggingEnabled(true);
                }
                wv.addJavascriptInterface(target, "vulpiAndroid");
                wv.setWebViewClient(target.new VulpiWebViewClient());
                wv.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
                    @Override
                    public WindowInsets onApplyWindowInsets(View v, WindowInsets insets) {
                        target.updateInsets(insets);
                        return v.onApplyWindowInsets(insets);
                    }
                });
                target.webView = wv;
                target.activity.setContentView(wv);
                wv.requestApplyInsets();
                if (url != null && !url.isEmpty()) {
                    target.currentUrl = url;
                    target.currentOrigin = extractOrigin(url);
                    wv.loadUrl(url);
                }
            }
        });
    }

    public static void setBridgeScript(final long handle, final String script) {
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        target.bridgeScript = script != null ? script : "";
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                WebView wv = target.webView;
                String js = target.bridgeScript;
                if (wv != null && js != null && !js.isEmpty()) {
                    wv.evaluateJavascript(js, null);
                }
            }
        });
    }

    public static void navigate(final long handle, final String url) {
        if (url == null) return;
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                WebView wv = target.webView;
                if (wv != null) {
                    target.currentUrl = url;
                    target.currentOrigin = extractOrigin(url);
                    wv.loadUrl(url);
                }
            }
        });
    }

    public static void loadHtml(final long handle, final String html) {
        if (html == null) return;
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                WebView wv = target.webView;
                if (wv != null) {
                    target.currentUrl = "vulpi://app/";
                    target.currentOrigin = "vulpi://app";
                    wv.loadDataWithBaseURL("vulpi://app/", html, "text/html", "utf-8", null);
                }
            }
        });
    }

    public static void evalJs(final long handle, final String js) {
        if (js == null) return;
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                WebView wv = target.webView;
                if (wv != null) {
                    wv.evaluateJavascript(js, null);
                }
            }
        });
    }

    public static void evalJsWithResult(final long handle, final long evalId, final String js) {
        final VulpiBridge target = resolveInstance(handle);
        if (target == null || js == null) {
            nativeEvalResult(evalId, null, "webview unavailable");
            return;
        }
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                WebView wv = target.webView;
                if (wv == null) {
                    nativeEvalResult(evalId, null, "webview unavailable");
                    return;
                }
                wv.evaluateJavascript(js, new ValueCallback<String>() {
                    @Override
                    public void onReceiveValue(String value) {
                        nativeEvalResult(evalId, value, null);
                    }
                });
            }
        });
    }

    public static void setTitle(final long handle, final String title) {
        if (title == null) return;
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                target.activity.setTitle(title);
            }
        });
    }

    public static void destroy(final long handle) {
        final VulpiBridge target = INSTANCES.remove(handle);
        if (target == null) return;
        final WebView wv = target.webView;
        target.webView = null;
        target.nativeHandle = 0L;
        if (wv != null) {
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    wv.removeJavascriptInterface("vulpiAndroid");
                    wv.stopLoading();
                    wv.destroy();
                }
            });
        }
    }

    public static void dispatchMain(final long fnId) {
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                nativeDispatchMain(fnId);
            }
        });
    }

    public static String extractOrigin(String url) {
        if (url == null || url.isEmpty()) return "";
        try {
            Uri parsed = Uri.parse(url);
            String scheme = parsed.getScheme();
            String authority = parsed.getEncodedAuthority();
            if (scheme == null || scheme.isEmpty()) return "";
            if (authority == null || authority.isEmpty()) return scheme.toLowerCase() + "://";
            return scheme.toLowerCase() + "://" + authority.toLowerCase();
        } catch (Exception e) {
            return "";
        }
    }

    private static WebResourceResponse buildSchemeResponse(Object[] parts) {
        if (parts == null || parts.length < 5) return null;
        int statusCode = (parts[0] instanceof Integer) ? ((Integer) parts[0]).intValue() : 200;
        String reason = (parts[1] instanceof String && !((String) parts[1]).isEmpty()) ? (String) parts[1] : "OK";
        String contentType = (parts[2] instanceof String && !((String) parts[2]).isEmpty()) ? (String) parts[2] : "application/octet-stream";
        String headersBlock = (parts[3] instanceof String) ? (String) parts[3] : "";
        byte[] body = (parts[4] instanceof byte[]) ? (byte[]) parts[4] : new byte[0];
        String mime = contentType;
        String encoding = "utf-8";
        int semi = contentType.indexOf(\';\');
        if (semi >= 0) {
            mime = contentType.substring(0, semi).trim();
            String rest = contentType.substring(semi + 1).toLowerCase();
            int cs = rest.indexOf("charset=");
            if (cs >= 0) {
                encoding = rest.substring(cs + 8).trim();
                int end = encoding.indexOf(\';\');
                if (end >= 0) encoding = encoding.substring(0, end).trim();
            }
        }
        Map<String, String> headers = new HashMap<>();
        headers.put("Content-Security-Policy", "default-src \'self\' vulpi:; frame-ancestors \'none\'");
        if (!headersBlock.isEmpty()) {
            String[] lines = headersBlock.split("\\\\r?\\\\n");
            for (String line : lines) {
                int colon = line.indexOf(\':\');
                if (colon > 0) {
                    String k = line.substring(0, colon).trim();
                    String v = line.substring(colon + 1).trim();
                    if (!k.isEmpty()) headers.put(k, v);
                }
            }
        }
        return new WebResourceResponse(mime, encoding, statusCode, reason, headers,
                new ByteArrayInputStream(body));
    }

    private void updateInsets(WindowInsets insets) {
        if (insets == null) return;
        float density = this.activity.getResources().getDisplayMetrics().density;
        if (density <= 0.0f) density = 1.0f;
        int top = 0;
        int right = 0;
        int bottom = 0;
        int left = 0;
        if (Build.VERSION.SDK_INT >= 30) {
            Insets sys = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            top = sys.top;
            right = sys.right;
            bottom = sys.bottom;
            left = sys.left;
        } else {
            top = insets.getSystemWindowInsetTop();
            right = insets.getSystemWindowInsetRight();
            bottom = insets.getSystemWindowInsetBottom();
            left = insets.getSystemWindowInsetLeft();
        }
        this.safeTop = top / (double) density;
        this.safeRight = right / (double) density;
        this.safeBottom = bottom / (double) density;
        this.safeLeft = left / (double) density;
        applySafeAreaCss(this.webView);
        int imePx = 0;
        boolean imeVisible = false;
        if (Build.VERSION.SDK_INT >= 30) {
            Insets imeInsets = insets.getInsets(WindowInsets.Type.ime());
            imePx = (int) Math.round(Math.max(0, imeInsets.bottom - bottom) / (double) density);
            imeVisible = insets.isVisible(WindowInsets.Type.ime()) && imePx > 0;
        }
        if (imeVisible != lastImeVisible || imePx != lastImeHeightPx) {
            lastImeVisible = imeVisible;
            lastImeHeightPx = imePx;
            nativeOnKeyboardEvent(imeVisible ? 1 : 0, imePx, 200);
        }
    }

    private void applySafeAreaCss(final WebView targetView) {
        if (targetView == null) return;
        final String js = String.format(Locale.US,
                "(function(){try{var d=document;if(d&&d.head){var m=d.querySelector(\'meta[name=viewport]\');if(!m){m=d.createElement(\'meta\');m.name=\'viewport\';m.content=\'width=device-width, initial-scale=1.0, viewport-fit=cover\';d.head.appendChild(m);}else{var c=String(m.content||\'\');if(c.indexOf(\'viewport-fit=cover\')===-1){m.content=(c.length>0?c+\', \':\'\')+\'viewport-fit=cover\';}}}var s=d&&d.documentElement&&d.documentElement.style;if(s){s.setProperty(\'--vulpi-safe-area-top\',\'%.2fpx\');s.setProperty(\'--vulpi-safe-area-right\',\'%.2fpx\');s.setProperty(\'--vulpi-safe-area-bottom\',\'%.2fpx\');s.setProperty(\'--vulpi-safe-area-left\',\'%.2fpx\');}}catch(_e){}})();",
                this.safeTop, this.safeRight, this.safeBottom, this.safeLeft);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                targetView.evaluateJavascript(js, null);
            }
        });
    }

    public void handleBackPressed() {
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                final WebView current = VulpiBridge.this.webView;
                if (current == null) {
                    VulpiBridge.this.activity.finish();
                    return;
                }
                final String js = "(function(){try{if(window.__vulpi__&&typeof window.__vulpi__.emit===\'function\'){return window.__vulpi__.emit(\'mobile:back_pressed\',{});}}catch(_e){}return 0;})();";
                current.evaluateJavascript(js, new ValueCallback<String>() {
                    @Override
                    public void onReceiveValue(String value) {
                        if ("0".equals(value) || "null".equals(value) || value == null || value.isEmpty()) {
                            if (current.canGoBack()) {
                                current.goBack();
                            } else {
                                VulpiBridge.this.activity.finish();
                            }
                        }
                    }
                });
            }
        });
    }

    @SuppressWarnings("deprecation")
    public static void setStatusBar(final long handle, final int styleCode, final int bgArgb,
            final boolean hasBg, final boolean overlay, final boolean visible) {
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) return;
        target.statusBarOverlay = overlay;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                Window window = target.activity.getWindow();
                if (window == null) return;
                if (Build.VERSION.SDK_INT >= 30) {
                    window.setDecorFitsSystemWindows(!overlay);
                } else {
                    View decor = window.getDecorView();
                    int flags = decor.getSystemUiVisibility();
                    if (overlay) {
                        flags |= View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN;
                    } else {
                        flags &= ~View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN;
                    }
                    decor.setSystemUiVisibility(flags);
                }
                if (hasBg) {
                    window.setStatusBarColor(bgArgb);
                } else if (overlay) {
                    window.setStatusBarColor(Color.TRANSPARENT);
                }
                if (Build.VERSION.SDK_INT >= 30) {
                    WindowInsetsController controller = window.getInsetsController();
                    if (controller != null) {
                        if (visible) {
                            controller.show(WindowInsets.Type.statusBars());
                        } else {
                            controller.hide(WindowInsets.Type.statusBars());
                        }
                        if (styleCode == 2) {
                            controller.setSystemBarsAppearance(
                                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
                                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS);
                        } else if (styleCode == 1) {
                            controller.setSystemBarsAppearance(0,
                                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS);
                        }
                    }
                } else {
                    if (visible) {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);
                    } else {
                        window.addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);
                    }
                    if (Build.VERSION.SDK_INT >= 23) {
                        View decor = window.getDecorView();
                        int flags = decor.getSystemUiVisibility();
                        if (styleCode == 2) {
                            flags |= View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
                        } else if (styleCode == 1) {
                            flags &= ~View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
                        }
                        decor.setSystemUiVisibility(flags);
                    }
                }
                if (target.webView != null) {
                    target.webView.requestApplyInsets();
                }
            }
        });
    }

    private static String[] manifestPermissionsForKind(int kindCode) {
        switch (kindCode) {
            case 1: return new String[] { Manifest.permission.CAMERA };
            case 2: return new String[] { Manifest.permission.RECORD_AUDIO };
            case 3: return new String[] { Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION };
            case 4:
                if (Build.VERSION.SDK_INT >= 33) {
                    return new String[] { "android.permission.POST_NOTIFICATIONS" };
                }
                return new String[0];
            case 5:
                if (Build.VERSION.SDK_INT >= 33) {
                    return new String[] { "android.permission.READ_MEDIA_IMAGES" };
                }
                return new String[] { Manifest.permission.READ_EXTERNAL_STORAGE };
            case 6:
                if (Build.VERSION.SDK_INT >= 28) {
                    return new String[] { "android.permission.USE_BIOMETRIC" };
                }
                return new String[0];
            default: return new String[0];
        }
    }

    public static int checkPermission(int kindCode) {
        VulpiBridge target = primaryInstance;
        if (target == null) return 4;
        if (kindCode == 6) {
            int bio = biometricsAvailable();
            if (bio == 1) return 1;
            if (bio == 2) return 2;
            return 4;
        }
        String[] perms = manifestPermissionsForKind(kindCode);
        if (perms.length == 0) {
            return kindCode == 4 ? 1 : 4;
        }
        if (Build.VERSION.SDK_INT < 23) {
            return 1;
        }
        for (String perm : perms) {
            if (target.activity.checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED) {
                return 1;
            }
        }
        return 2;
    }

    public static int requestPermission(final int kindCode) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return 4;
        int current = checkPermission(kindCode);
        if (current == 1 || current == 4 || kindCode == 6) {
            return current;
        }
        final String[] perms = manifestPermissionsForKind(kindCode);
        if (perms.length == 0 || Build.VERSION.SDK_INT < 23) {
            return current;
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return current;
        }
        final int reqCode = PERM_REQUEST_BASE + kindCode;
        final CountDownLatch latch = new CountDownLatch(1);
        synchronized (PERM_LOCK) {
            pendingPermLatch = latch;
            pendingPermRequestCode = reqCode;
            pendingPermResult = 0;
        }
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                target.activity.requestPermissions(perms, reqCode);
            }
        });
        try {
            if (!latch.await(60, TimeUnit.SECONDS)) {
                return checkPermission(kindCode);
            }
        } catch (InterruptedException e) {
            return checkPermission(kindCode);
        }
        return pendingPermResult;
    }

    public static void onPermissionResult(int requestCode, String[] permissions, int[] grantResults) {
        synchronized (PERM_LOCK) {
            if (pendingPermLatch != null && requestCode == pendingPermRequestCode) {
                int granted = 0;
                if (grantResults != null) {
                    for (int res : grantResults) {
                        if (res == PackageManager.PERMISSION_GRANTED) {
                            granted = 1;
                            break;
                        }
                    }
                }
                pendingPermResult = granted;
                pendingPermLatch.countDown();
                pendingPermLatch = null;
                pendingPermRequestCode = -1;
            }
        }
    }

    public static int[] getPowerInfo() {
        VulpiBridge target = primaryInstance;
        if (target == null) return new int[] { -1, 0, 0 };
        Context ctx = target.activity.getApplicationContext();
        int pct = -1;
        int charging = 0;
        int lowPower = 0;
        try {
            Intent status = ctx.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
            if (status != null) {
                int level = status.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
                int scale = status.getIntExtra(BatteryManager.EXTRA_SCALE, -1);
                if (level >= 0 && scale > 0) {
                    pct = (level * 100) / scale;
                }
                int plugged = status.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0);
                int bStatus = status.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
                if (plugged != 0 || bStatus == BatteryManager.BATTERY_STATUS_CHARGING
                        || bStatus == BatteryManager.BATTERY_STATUS_FULL) {
                    charging = 1;
                }
            }
            PowerManager pm = (PowerManager) ctx.getSystemService(Context.POWER_SERVICE);
            if (pm != null && pm.isPowerSaveMode()) {
                lowPower = 1;
            }
        } catch (Exception ignored) {
        }
        return new int[] { pct, charging, lowPower };
    }

    @SuppressWarnings("deprecation")
    public static int getConnectivityInfo() {
        VulpiBridge target = primaryInstance;
        if (target == null) return 0;
        Context ctx = target.activity.getApplicationContext();
        try {
            ConnectivityManager cm = (ConnectivityManager) ctx.getSystemService(Context.CONNECTIVITY_SERVICE);
            if (cm == null) return 0;
            if (Build.VERSION.SDK_INT >= 23) {
                Network net = cm.getActiveNetwork();
                if (net == null) return 0;
                NetworkCapabilities caps = cm.getNetworkCapabilities(net);
                if (caps == null) return 0;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return 1;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) return 2;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return 3;
                return 4;
            } else {
                NetworkInfo info = cm.getActiveNetworkInfo();
                if (info == null || !info.isConnected()) return 0;
                int t = info.getType();
                if (t == ConnectivityManager.TYPE_WIFI) return 1;
                if (t == ConnectivityManager.TYPE_MOBILE) return 2;
                if (t == ConnectivityManager.TYPE_ETHERNET) return 3;
                return 4;
            }
        } catch (Exception ignored) {
            return 0;
        }
    }

    @SuppressWarnings("deprecation")
    public static void triggerHaptic(final int kind, final int durationMs) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    if (kind == 10) {
                        Vibrator vib = (Vibrator) target.activity.getSystemService(Context.VIBRATOR_SERVICE);
                        if (vib != null && vib.hasVibrator()) {
                            long dur = durationMs > 0 ? (long) durationMs : 40L;
                            if (Build.VERSION.SDK_INT >= 26) {
                                vib.vibrate(VibrationEffect.createOneShot(dur, VibrationEffect.DEFAULT_AMPLITUDE));
                            } else {
                                vib.vibrate(dur);
                            }
                        }
                        return;
                    }
                    View root = target.webView != null ? target.webView : target.activity.getWindow().getDecorView();
                    if (root != null) {
                        int fb = HapticFeedbackConstants.VIRTUAL_KEY;
                        if (kind == 1) fb = HapticFeedbackConstants.KEYBOARD_TAP;
                        else if (kind == 2) fb = HapticFeedbackConstants.LONG_PRESS;
                        else if (kind == 3 && Build.VERSION.SDK_INT >= 27) fb = HapticFeedbackConstants.TEXT_HANDLE_MOVE;
                        else if (kind == 4 && Build.VERSION.SDK_INT >= 30) fb = HapticFeedbackConstants.CONFIRM;
                        else if (kind == 5 && Build.VERSION.SDK_INT >= 30) fb = HapticFeedbackConstants.REJECT;
                        root.performHapticFeedback(fb);
                    }
                } catch (Exception ignored) {
                }
            }
        });
    }

    // ---------- Secure credential storage (webview.CredentialStore) ----------
    // Each secret is encrypted with AES-256-GCM under a key generated inside
    // the Android Keystore (it never leaves it); only the IV and ciphertext
    // are written, Base64-encoded, to private SharedPreferences. The entry
    // name is bound as associated data so ciphertexts cannot be swapped.
    private static final String CREDENTIAL_PREFS = "vulpi_credentials";
    private static final String CREDENTIAL_ALIAS_PREFIX = "vulpi.credential.";

    private static Context credentialContext() {
        VulpiBridge target = primaryInstance;
        return target != null ? target.activity.getApplicationContext() : null;
    }

    private static javax.crypto.SecretKey credentialKey(String app, boolean create) throws Exception {
        java.security.KeyStore ks = java.security.KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        String alias = CREDENTIAL_ALIAS_PREFIX + app;
        java.security.Key existing = ks.getKey(alias, null);
        if (existing instanceof javax.crypto.SecretKey) return (javax.crypto.SecretKey) existing;
        if (!create) return null;
        javax.crypto.KeyGenerator gen = javax.crypto.KeyGenerator.getInstance(
                android.security.keystore.KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        gen.init(new android.security.keystore.KeyGenParameterSpec.Builder(alias,
                android.security.keystore.KeyProperties.PURPOSE_ENCRYPT
                        | android.security.keystore.KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build());
        return gen.generateKey();
    }

    private static String credentialEntry(String app, String key) {
        return app + "/" + key;
    }

    public static boolean credentialSet(String app, String key, byte[] value) {
        Context ctx = credentialContext();
        if (ctx == null || app == null || key == null || value == null) return false;
        try {
            String entry = credentialEntry(app, key);
            javax.crypto.Cipher cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(javax.crypto.Cipher.ENCRYPT_MODE, credentialKey(app, true));
            cipher.updateAAD(entry.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            byte[] iv = cipher.getIV();
            byte[] ct = cipher.doFinal(value);
            byte[] blob = new byte[1 + iv.length + ct.length];
            blob[0] = (byte) iv.length;
            System.arraycopy(iv, 0, blob, 1, iv.length);
            System.arraycopy(ct, 0, blob, 1 + iv.length, ct.length);
            return ctx.getSharedPreferences(CREDENTIAL_PREFS, Context.MODE_PRIVATE).edit()
                    .putString(entry, android.util.Base64.encodeToString(blob, android.util.Base64.NO_WRAP))
                    .commit();
        } catch (Exception e) {
            return false;
        }
    }

    // Returns null on vault error, {0} when the entry is missing, or {1, secret...}.
    // An entry that no longer decrypts (key invalidated, data tampered) is
    // removed and reported missing: the caller must sign in again.
    public static byte[] credentialGet(String app, String key) {
        Context ctx = credentialContext();
        if (ctx == null || app == null || key == null) return null;
        String entry = credentialEntry(app, key);
        android.content.SharedPreferences prefs = ctx.getSharedPreferences(CREDENTIAL_PREFS, Context.MODE_PRIVATE);
        String stored = prefs.getString(entry, null);
        if (stored == null) return new byte[] { 0 };
        try {
            javax.crypto.SecretKey sk = credentialKey(app, false);
            if (sk == null) throw new java.security.GeneralSecurityException("missing key");
            byte[] blob = android.util.Base64.decode(stored, android.util.Base64.NO_WRAP);
            if (blob.length < 2) throw new java.security.GeneralSecurityException("bad blob");
            int ivLen = blob[0] & 0xff;
            if (ivLen <= 0 || 1 + ivLen >= blob.length) throw new java.security.GeneralSecurityException("bad blob");
            javax.crypto.Cipher cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(javax.crypto.Cipher.DECRYPT_MODE, sk,
                    new javax.crypto.spec.GCMParameterSpec(128, blob, 1, ivLen));
            cipher.updateAAD(entry.getBytes(java.nio.charset.StandardCharsets.UTF_8));
            byte[] plain = cipher.doFinal(blob, 1 + ivLen, blob.length - 1 - ivLen);
            byte[] out = new byte[1 + plain.length];
            out[0] = 1;
            System.arraycopy(plain, 0, out, 1, plain.length);
            java.util.Arrays.fill(plain, (byte) 0);
            return out;
        } catch (java.security.GeneralSecurityException | IllegalArgumentException e) {
            prefs.edit().remove(entry).commit();
            return new byte[] { 0 };
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean credentialDelete(String app, String key) {
        Context ctx = credentialContext();
        if (ctx == null || app == null || key == null) return false;
        return ctx.getSharedPreferences(CREDENTIAL_PREFS, Context.MODE_PRIVATE).edit()
                .remove(credentialEntry(app, key)).commit();
    }

    public static boolean canShare() {
        return primaryInstance != null;
    }

    public static boolean shareContent(final String title, final String text, final String url, final String[] files) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return false;
        try {
            Intent intent;
            if (files != null && files.length > 1) {
                intent = new Intent(Intent.ACTION_SEND_MULTIPLE);
                intent.setType("*/*");
                ArrayList<Uri> uris = new ArrayList<>();
                for (String path : files) {
                    if (path != null && !path.isEmpty()) {
                        uris.add(VulpiFileProvider.getUriForFile(target.activity, new File(path)));
                    }
                }
                intent.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            } else if (files != null && files.length == 1 && files[0] != null && !files[0].isEmpty()) {
                intent = new Intent(Intent.ACTION_SEND);
                intent.setType("*/*");
                Uri uri = VulpiFileProvider.getUriForFile(target.activity, new File(files[0]));
                intent.putExtra(Intent.EXTRA_STREAM, uri);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            } else {
                intent = new Intent(Intent.ACTION_SEND);
                intent.setType("text/plain");
            }
            String body = (text != null ? text : "");
            if (url != null && !url.isEmpty()) {
                body = body.isEmpty() ? url : body + " " + url;
            }
            if (!body.isEmpty()) {
                intent.putExtra(Intent.EXTRA_TEXT, body);
            }
            if (title != null && !title.isEmpty()) {
                intent.putExtra(Intent.EXTRA_SUBJECT, title);
            }
            final Intent chooser = Intent.createChooser(intent, title != null && !title.isEmpty() ? title : "Share");
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    target.activity.startActivity(chooser);
                }
            });
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    @SuppressWarnings("deprecation")
    public static int biometricsAvailable() {
        VulpiBridge target = primaryInstance;
        if (target == null) return 0;
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                BiometricManager bm = target.activity.getSystemService(BiometricManager.class);
                if (bm != null) {
                    int status = bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG
                            | BiometricManager.Authenticators.BIOMETRIC_WEAK);
                    if (status == BiometricManager.BIOMETRIC_SUCCESS) return 1;
                    if (status == BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED) return 2;
                    return 0;
                }
            }
            KeyguardManager km = (KeyguardManager) target.activity.getSystemService(Context.KEYGUARD_SERVICE);
            if (km != null && km.isDeviceSecure()) return 1;
        } catch (Exception ignored) {
        }
        return 0;
    }

    @SuppressWarnings("deprecation")
    public static int authenticateBiometric(final String reason, final boolean allowDeviceCredential) {
        final VulpiBridge target = primaryInstance;
        if (target == null || Build.VERSION.SDK_INT < 28) return 0;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return 0;
        }
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicInteger result = new AtomicInteger(0);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    BiometricPrompt.Builder builder = new BiometricPrompt.Builder(target.activity)
                            .setTitle(reason != null && !reason.isEmpty() ? reason : "Authenticate");
                    if (allowDeviceCredential && Build.VERSION.SDK_INT >= 30) {
                        builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG
                                | BiometricManager.Authenticators.BIOMETRIC_WEAK
                                | BiometricManager.Authenticators.DEVICE_CREDENTIAL);
                    } else if (Build.VERSION.SDK_INT >= 29) {
                        builder.setDeviceCredentialAllowed(allowDeviceCredential);
                        if (!allowDeviceCredential) {
                            builder.setNegativeButton("Cancel", target.activity.getMainExecutor(),
                                    (d, w) -> {
                                        result.set(2);
                                        latch.countDown();
                                    });
                        }
                    } else {
                        builder.setNegativeButton("Cancel", target.activity.getMainExecutor(),
                                (d, w) -> {
                                    result.set(2);
                                    latch.countDown();
                                });
                    }
                    BiometricPrompt prompt = builder.build();
                    prompt.authenticate(new CancellationSignal(), target.activity.getMainExecutor(),
                            new BiometricPrompt.AuthenticationCallback() {
                                @Override
                                public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult res) {
                                    result.set(1);
                                    latch.countDown();
                                }

                                @Override
                                public void onAuthenticationError(int errorCode, CharSequence errString) {
                                    result.set(errorCode == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED ? 2 : 0);
                                    latch.countDown();
                                }

                                @Override
                                public void onAuthenticationFailed() {
                                }
                            });
                } catch (Exception e) {
                    result.set(0);
                    latch.countDown();
                }
            }
        });
        try {
            if (!latch.await(60, TimeUnit.SECONDS)) {
                return 2;
            }
        } catch (InterruptedException e) {
            return 2;
        }
        return result.get();
    }

    @SuppressWarnings("deprecation")
    public static double[] getCurrentLocation(final boolean highAccuracy, final int timeoutMs) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return null;
        try {
            final LocationManager lm = (LocationManager) target.activity.getSystemService(Context.LOCATION_SERVICE);
            if (lm == null) return null;
            final String provider = highAccuracy && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
                    ? LocationManager.GPS_PROVIDER
                    : LocationManager.NETWORK_PROVIDER;
            final CountDownLatch latch = new CountDownLatch(1);
            final AtomicReference<Location> ref = new AtomicReference<>(null);
            final LocationListener listener = new LocationListener() {
                @Override
                public void onLocationChanged(Location loc) {
                    if (loc != null) {
                        ref.compareAndSet(null, loc);
                        latch.countDown();
                    }
                }

                @Override
                public void onProviderDisabled(String p) {}

                @Override
                public void onProviderEnabled(String p) {}

                @Override
                public void onStatusChanged(String p, int s, Bundle e) {}
            };
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    try {
                        lm.requestSingleUpdate(provider, listener, Looper.getMainLooper());
                    } catch (SecurityException | IllegalArgumentException e) {
                        latch.countDown();
                    }
                }
            });
            long waitMs = timeoutMs > 0 ? (long) timeoutMs : 10000L;
            latch.await(waitMs, TimeUnit.MILLISECONDS);
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    try {
                        lm.removeUpdates(listener);
                    } catch (Exception ignored) {
                    }
                }
            });
            Location loc = ref.get();
            if (loc == null) {
                try {
                    loc = lm.getLastKnownLocation(provider);
                } catch (SecurityException ignored) {
                }
            }
            if (loc == null) return null;
            return new double[] {
                    loc.getLatitude(),
                    loc.getLongitude(),
                    (double) loc.getAccuracy(),
                    loc.getAltitude(),
                    (double) loc.getBearing(),
                    (double) loc.getSpeed(),
                    (double) loc.getTime()
            };
        } catch (Exception e) {
            return null;
        }
    }

    @SuppressWarnings("deprecation")
    public static int startLocationWatch(final String watchId, final boolean highAccuracy,
            final int intervalMs, final double minDistanceM) {
        final VulpiBridge target = primaryInstance;
        if (target == null || watchId == null || watchId.isEmpty()) return 0;
        if (checkPermission(3) != 1) return 2;
        final LocationManager lm = (LocationManager) target.activity.getSystemService(Context.LOCATION_SERVICE);
        if (lm == null) return 0;
        final String provider = highAccuracy && lm.isProviderEnabled(LocationManager.GPS_PROVIDER)
                ? LocationManager.GPS_PROVIDER
                : LocationManager.NETWORK_PROVIDER;
        final LocationListener listener = new LocationListener() {
            @Override
            public void onLocationChanged(Location loc) {
                if (loc != null) {
                    nativeOnLocationUpdate(watchId, loc.getLatitude(), loc.getLongitude(),
                            (double) loc.getAccuracy(), loc.getAltitude(), (double) loc.getBearing(),
                            (double) loc.getSpeed(), loc.getTime(), "");
                }
            }

            @Override
            public void onProviderDisabled(String p) {
                nativeOnLocationUpdate(watchId, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0L,
                        "location provider disabled");
            }

            @Override
            public void onProviderEnabled(String p) {}

            @Override
            public void onStatusChanged(String p, int s, Bundle e) {}
        };
        GEO_WATCHES.put(watchId, listener);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    long minTime = intervalMs > 0 ? (long) intervalMs : 1000L;
                    float minDist = minDistanceM > 0.0 ? (float) minDistanceM : 0.0f;
                    lm.requestLocationUpdates(provider, minTime, minDist, listener, Looper.getMainLooper());
                } catch (SecurityException | IllegalArgumentException e) {
                    nativeOnLocationUpdate(watchId, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0L, e.getMessage());
                }
            }
        });
        return 1;
    }

    public static void stopLocationWatch(final String watchId) {
        final VulpiBridge target = primaryInstance;
        if (target == null || watchId == null) return;
        final LocationListener listener = GEO_WATCHES.remove(watchId);
        if (listener == null) return;
        final LocationManager lm = (LocationManager) target.activity.getSystemService(Context.LOCATION_SERVICE);
        if (lm == null) return;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    lm.removeUpdates(listener);
                } catch (Exception ignored) {
                }
            }
        });
    }

    public static boolean showKeyboard() {
        final VulpiBridge target = primaryInstance;
        if (target == null) return false;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                View view = target.webView != null ? target.webView : target.activity.getWindow().getDecorView();
                if (view == null) return;
                view.requestFocus();
                InputMethodManager imm = (InputMethodManager) target.activity.getSystemService(Context.INPUT_METHOD_SERVICE);
                if (imm != null) {
                    imm.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT);
                }
            }
        });
        return true;
    }

    public static boolean hideKeyboard() {
        final VulpiBridge target = primaryInstance;
        if (target == null) return false;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                View view = target.webView != null ? target.webView : target.activity.getCurrentFocus();
                if (view == null) view = target.activity.getWindow().getDecorView();
                InputMethodManager imm = (InputMethodManager) target.activity.getSystemService(Context.INPUT_METHOD_SERVICE);
                if (imm != null && view != null) {
                    imm.hideSoftInputFromWindow(view.getWindowToken(), 0);
                }
            }
        });
        return true;
    }

    @SuppressWarnings("deprecation")
    public static boolean setKeyboardResizeMode(final int modeCode) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return false;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                Window window = target.activity.getWindow();
                if (window == null) return;
                if (modeCode == 3) {
                    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);
                } else if (modeCode == 1 || modeCode == 2) {
                    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN);
                } else {
                    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
                }
            }
        });
        return true;
    }

    public static void onActivityResult(int requestCode, int resultCode, Intent data) {
        synchronized (ACT_LOCK) {
            if (pendingActLatch != null && requestCode == pendingActRequestCode) {
                pendingActResultCode = resultCode;
                pendingActData = data;
                pendingActLatch.countDown();
                pendingActLatch = null;
                pendingActRequestCode = -1;
            }
        }
    }

    private static boolean startActivityForResultSync(final Activity activity, final Intent intent, final int reqCode) {
        if (Looper.myLooper() == Looper.getMainLooper()) return false;
        final CountDownLatch latch = new CountDownLatch(1);
        synchronized (ACT_LOCK) {
            pendingActLatch = latch;
            pendingActRequestCode = reqCode;
            pendingActResultCode = Activity.RESULT_CANCELED;
            pendingActData = null;
        }
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    activity.startActivityForResult(intent, reqCode);
                } catch (Exception e) {
                    onActivityResult(reqCode, Activity.RESULT_CANCELED, null);
                }
            }
        });
        try {
            return latch.await(120, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            return false;
        }
    }

    private static String copyUriToCache(Activity activity, Uri uri, String prefix) {
        if (activity == null || uri == null) return null;
        try {
            File out = new File(activity.getCacheDir(), prefix + "_" + System.currentTimeMillis() + ".jpg");
            try (InputStream in = activity.getContentResolver().openInputStream(uri);
                 FileOutputStream fos = new FileOutputStream(out)) {
                if (in == null) return null;
                byte[] buf = new byte[8192];
                int n;
                while ((n = in.read(buf)) > 0) {
                    fos.write(buf, 0, n);
                }
            }
            return out.getAbsolutePath();
        } catch (Exception e) {
            return null;
        }
    }

    public static String[] capturePhoto(final int quality, final boolean front, final int maxW, final int maxH) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return new String[] { "cancelled" };
        if (requestPermission(1) != 1) return new String[] { "denied" };
        try {
            File outFile = new File(target.activity.getCacheDir(), "vulpi_cam_" + System.currentTimeMillis() + ".jpg");
            Uri outUri = VulpiFileProvider.getUriForFile(target.activity, outFile);
            Intent intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
            intent.putExtra(MediaStore.EXTRA_OUTPUT, outUri);
            intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);
            if (front) {
                intent.putExtra("android.intent.extras.CAMERA_FACING", 1);
            }
            if (!startActivityForResultSync(target.activity, intent, REQ_CAPTURE_PHOTO)) {
                return new String[] { "cancelled" };
            }
            if (pendingActResultCode != Activity.RESULT_OK || !outFile.exists() || outFile.length() == 0L) {
                return new String[] { "cancelled" };
            }
            return new String[] { "ok", outFile.getAbsolutePath() };
        } catch (Exception e) {
            return new String[] { "cancelled" };
        }
    }

    public static String[] pickImages(final int quality, final boolean multiple, final int limit) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return new String[] { "cancelled" };
        if (requestPermission(5) != 1) return new String[] { "denied" };
        try {
            Intent intent = new Intent(Intent.ACTION_GET_CONTENT);
            intent.setType("image/*");
            intent.addCategory(Intent.CATEGORY_OPENABLE);
            if (multiple) {
                intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
            }
            if (!startActivityForResultSync(target.activity, Intent.createChooser(intent, "Select Image"), REQ_PICK_IMAGES)) {
                return new String[] { "cancelled" };
            }
            if (pendingActResultCode != Activity.RESULT_OK || pendingActData == null) {
                return new String[] { "cancelled" };
            }
            List<String> paths = new ArrayList<>();
            int maxCount = limit > 0 ? limit : 1;
            if (pendingActData.getClipData() != null) {
                int count = pendingActData.getClipData().getItemCount();
                for (int i = 0; i < count && paths.size() < maxCount; i++) {
                    String p = copyUriToCache(target.activity, pendingActData.getClipData().getItemAt(i).getUri(), "vulpi_pick_" + i);
                    if (p != null) paths.add(p);
                }
            } else if (pendingActData.getData() != null) {
                String p = copyUriToCache(target.activity, pendingActData.getData(), "vulpi_pick");
                if (p != null) paths.add(p);
            }
            if (paths.isEmpty()) return new String[] { "cancelled" };
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < paths.size(); i++) {
                if (i > 0) sb.append("\\n");
                sb.append(paths.get(i));
            }
            return new String[] { "ok", sb.toString() };
        } catch (Exception e) {
            return new String[] { "cancelled" };
        }
    }

    public static String[] scanBarcode(final String formatsCsv, final int timeoutMs, final boolean front) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return new String[] { "cancelled" };
        if (requestPermission(1) != 1) return new String[] { "denied" };
        try {
            Intent intent = new Intent("com.google.zxing.client.android.SCAN");
            if (formatsCsv != null && !formatsCsv.isEmpty()) {
                intent.putExtra("SCAN_FORMATS", formatsCsv.toUpperCase(Locale.US));
            }
            if (intent.resolveActivity(target.activity.getPackageManager()) == null) {
                return new String[] { "cancelled" };
            }
            if (!startActivityForResultSync(target.activity, intent, REQ_SCAN_BARCODE)) {
                return new String[] { "cancelled" };
            }
            if (pendingActResultCode != Activity.RESULT_OK || pendingActData == null) {
                return new String[] { "cancelled" };
            }
            String val = pendingActData.getStringExtra("SCAN_RESULT");
            String fmt = pendingActData.getStringExtra("SCAN_RESULT_FORMAT");
            if (val == null || val.isEmpty()) return new String[] { "cancelled" };
            return new String[] { "ok", val, fmt != null ? fmt.toLowerCase(Locale.US) : "qr" };
        } catch (Exception e) {
            return new String[] { "cancelled" };
        }
    }

    private static byte[] captureSnapshotSync(final VulpiBridge target, final int formatCode,
            final int quality, final int targetW, final int targetH) {
        try {
            WebView wv = target.webView;
            if (wv == null) {
                return null;
            }
            int vw = wv.getWidth();
            int vh = wv.getHeight();
            if (vw <= 0 || vh <= 0) {
                return null;
            }
            Bitmap bmp = Bitmap.createBitmap(vw, vh, Bitmap.Config.ARGB_8888);
            Canvas canvas = new Canvas(bmp);
            wv.draw(canvas);
            Bitmap finalBmp = bmp;
            if (targetW > 0 || targetH > 0) {
                int dw = targetW > 0 ? targetW : vw;
                int dh = targetH > 0 ? targetH : vh;
                if (dw != vw || dh != vh) {
                    finalBmp = Bitmap.createScaledBitmap(bmp, dw, dh, true);
                }
            }
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            Bitmap.CompressFormat fmt = (formatCode == 1)
                    ? Bitmap.CompressFormat.JPEG
                    : Bitmap.CompressFormat.PNG;
            int q = (quality >= 1 && quality <= 100) ? quality : 90;
            finalBmp.compress(fmt, q, baos);
            byte[] res = baos.toByteArray();
            if (finalBmp != bmp) finalBmp.recycle();
            bmp.recycle();
            return res;
        } catch (Exception ignored) {
            return null;
        }
    }

    public static byte[] captureSnapshot(final long handle, final int formatCode, final int quality,
            final int targetW, final int targetH) {
        final VulpiBridge target = resolveInstance(handle);
        if (target == null) {
            return null;
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return captureSnapshotSync(target, formatCode, quality, targetW, targetH);
        }
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicReference<byte[]> outRef = new AtomicReference<>(null);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    outRef.set(captureSnapshotSync(target, formatCode, quality, targetW, targetH));
                } finally {
                    latch.countDown();
                }
            }
        });
        try {
            if (!latch.await(10, TimeUnit.SECONDS)) {
                return null;
            }
        } catch (InterruptedException e) {
            return null;
        }
        return outRef.get();
    }

    private final class VulpiWebViewClient extends WebViewClient {
        @Override
        public void onPageStarted(WebView view, String url, Bitmap favicon) {
            super.onPageStarted(view, url, favicon);
            VulpiBridge.this.currentUrl = url != null ? url : "";
            VulpiBridge.this.currentOrigin = extractOrigin(VulpiBridge.this.currentUrl);
            String js = VulpiBridge.this.bridgeScript;
            if (js != null && !js.isEmpty()) {
                view.evaluateJavascript(js, null);
            }
        }

        @Override
        public void onPageFinished(WebView view, String url) {
            super.onPageFinished(view, url);
            VulpiBridge.this.applySafeAreaCss(view);
        }

        @Override
        public void doUpdateVisitedHistory(WebView view, String url, boolean isReload) {
            super.doUpdateVisitedHistory(view, url, isReload);
            VulpiBridge.this.currentUrl = url != null ? url : "";
            VulpiBridge.this.currentOrigin = extractOrigin(VulpiBridge.this.currentUrl);
        }

        @Override
        public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
            if (request == null || request.getUrl() == null) return true;
            return nativeShouldOverrideUrl(VulpiBridge.this.nativeHandle,
                    request.getUrl().toString(), request.isForMainFrame());
        }

        @Override
        public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
            if (request == null || request.getUrl() == null) return null;
            String scheme = request.getUrl().getScheme();
            if (scheme == null) return null;
            String lower = scheme.toLowerCase();
            if ("http".equals(lower) || "https".equals(lower) || "about".equals(lower)
                    || "data".equals(lower) || "blob".equals(lower) || "file".equals(lower)) {
                return null;
            }
            String method = request.getMethod() != null ? request.getMethod() : "GET";
            Map<String, String> reqHeaders = request.getRequestHeaders();
            String rangeHeader = reqHeaders != null && reqHeaders.containsKey("Range")
                    ? reqHeaders.get("Range") : "";
            Object[] parts = nativeSchemeRequest(VulpiBridge.this.nativeHandle,
                    request.getUrl().toString(), method, rangeHeader != null ? rangeHeader : "");
            return buildSchemeResponse(parts);
        }
    }

    public static native void nativeInit(Activity activity, VulpiBridge bridge);
    public static native void nativePostMessage(long handle, String raw, String origin, boolean isMainFrame);
    public static native Object[] nativeSchemeRequest(long handle, String url, String method, String rangeHeader);
    public static native boolean nativeShouldOverrideUrl(long handle, String url, boolean isMainFrame);
    public static native void nativeOnLifecycle(int eventCode);
    public static native void nativeDispatchMain(long fnId);
    public static native void nativeEvalResult(long evalId, String result, String err);
    public static native void nativeOnDeepLink(String url);
    public static native int nativeOnBackPressed();
    public static native void nativeOnLocationUpdate(String watchId, double lat, double lon, double acc,
            double alt, double bearing, double speed, long tsMs, String err);
    public static native void nativeOnKeyboardEvent(int visible, int heightPx, int durationMs);
    public static native void nativeOnPushToken(String endpoint, String token, String transport, String distributor);
    public static native void nativeOnPushMessage(String id, String title, String body, String transport,
            int encrypted, String encoding, String ciphertext, int opened);
    public static native void nativeOnNotificationActivated(String id, String action);

    // ---------- Native Dialogs (SAF & AlertDialog) ----------
    private static String[] parseFilterMimeTypes(String filtersSpec) {
        if (filtersSpec == null || filtersSpec.isEmpty()) return new String[0];
        ArrayList<String> mimes = new ArrayList<>();
        MimeTypeMap mtm = MimeTypeMap.getSingleton();
        String[] lines = filtersSpec.split("\\\\r?\\\\n");
        for (String line : lines) {
            int bar = line.indexOf("|");
            if (bar < 0 || bar + 1 >= line.length()) continue;
            String[] exts = line.substring(bar + 1).split(",");
            for (String rawExt : exts) {
                String ext = rawExt.trim().toLowerCase(Locale.ROOT);
                if (ext.isEmpty()) continue;
                String mime = mtm != null ? mtm.getMimeTypeFromExtension(ext) : null;
                if (mime != null && !mime.isEmpty() && !mimes.contains(mime)) {
                    mimes.add(mime);
                }
            }
        }
        return mimes.toArray(new String[0]);
    }

    private static void takePersistablePermissionBestEffort(ContentResolver cr, Uri uri, int flags) {
        if (cr == null || uri == null) return;
        int takeFlags = flags & (Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
        if (takeFlags == 0) {
            takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_GRANT_WRITE_URI_PERMISSION;
        }
        try {
            cr.takePersistableUriPermission(uri, takeFlags);
        } catch (Exception ignored) {
            try {
                cr.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
            } catch (Exception ignored2) {
            }
        }
    }

    public static String[] dialogPick(final int kind, final String title, final String defaultPath,
            final String defaultName, final String filtersSpec, final boolean multiple) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return new String[] { "error" };
        try {
            Intent intent;
            int reqCode;
            if (kind == 1) {
                intent = new Intent(Intent.ACTION_CREATE_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                String[] mimes = parseFilterMimeTypes(filtersSpec);
                String mime = mimes.length > 0 ? mimes[0] : null;
                if ((mime == null || mime.isEmpty()) && defaultName != null) {
                    int dot = defaultName.lastIndexOf(".");
                    if (dot >= 0 && dot + 1 < defaultName.length()) {
                        MimeTypeMap mtm = MimeTypeMap.getSingleton();
                        if (mtm != null) {
                            mime = mtm.getMimeTypeFromExtension(defaultName.substring(dot + 1).toLowerCase(Locale.ROOT));
                        }
                    }
                }
                intent.setType(mime != null && !mime.isEmpty() ? mime : "application/octet-stream");
                if (defaultName != null && !defaultName.isEmpty()) {
                    intent.putExtra(Intent.EXTRA_TITLE, defaultName);
                }
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
                reqCode = REQ_DIALOG_SAVE;
            } else if (kind == 2) {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION);
                reqCode = REQ_DIALOG_FOLDER;
            } else {
                intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
                intent.addCategory(Intent.CATEGORY_OPENABLE);
                String[] mimes = parseFilterMimeTypes(filtersSpec);
                if (mimes.length == 1) {
                    intent.setType(mimes[0]);
                } else {
                    intent.setType("*/*");
                    if (mimes.length > 1) {
                        intent.putExtra(Intent.EXTRA_MIME_TYPES, mimes);
                    }
                }
                if (multiple) {
                    intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
                }
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
                reqCode = REQ_DIALOG_OPEN;
            }
            if (title != null && !title.isEmpty()) {
                intent.putExtra(Intent.EXTRA_TITLE,
                        (kind == 1 && defaultName != null && !defaultName.isEmpty()) ? defaultName : title);
            }
            if (!startActivityForResultSync(target.activity, intent, reqCode)) {
                return new String[] { "cancelled" };
            }
            if (pendingActResultCode != Activity.RESULT_OK || pendingActData == null) {
                return new String[] { "cancelled" };
            }
            ContentResolver cr = target.activity.getContentResolver();
            int resFlags = pendingActData.getFlags();
            ArrayList<String> uris = new ArrayList<>();
            ClipData clip = pendingActData.getClipData();
            if (clip != null && clip.getItemCount() > 0) {
                for (int i = 0; i < clip.getItemCount(); i++) {
                    Uri u = clip.getItemAt(i) != null ? clip.getItemAt(i).getUri() : null;
                    if (u != null) {
                        takePersistablePermissionBestEffort(cr, u, resFlags);
                        uris.add(u.toString());
                    }
                }
            } else {
                Uri u = pendingActData.getData();
                if (u != null) {
                    takePersistablePermissionBestEffort(cr, u, resFlags);
                    uris.add(u.toString());
                }
            }
            if (uris.isEmpty()) {
                return new String[] { "cancelled" };
            }
            StringBuilder sb = new StringBuilder();
            for (int i = 0; i < uris.size(); i++) {
                if (i > 0) sb.append("\\u001e");
                sb.append(uris.get(i));
            }
            return new String[] { "ok", sb.toString() };
        } catch (Exception e) {
            return new String[] { "error" };
        }
    }

    public static int showMessageDialog(final int kind, final int buttons, final String title,
            final String message, final String okLabel, final String cancelLabel) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return -1;
        if (Looper.myLooper() == Looper.getMainLooper()) return -1;
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicInteger res = new AtomicInteger(-1);
        final String posText = (okLabel != null && !okLabel.isEmpty())
                ? okLabel : (buttons == 2 ? "Yes" : "OK");
        final String negText = (cancelLabel != null && !cancelLabel.isEmpty())
                ? cancelLabel : (buttons == 2 ? "No" : "Cancel");
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                try {
                    AlertDialog.Builder builder = new AlertDialog.Builder(target.activity);
                    if (title != null && !title.isEmpty()) {
                        builder.setTitle(title);
                    }
                    if (message != null && !message.isEmpty()) {
                        builder.setMessage(message);
                    }
                    builder.setPositiveButton(posText, new DialogInterface.OnClickListener() {
                        @Override
                        public void onClick(DialogInterface dialog, int which) {
                            res.compareAndSet(-1, 1);
                            latch.countDown();
                        }
                    });
                    if (buttons == 1 || buttons == 2) {
                        builder.setNegativeButton(negText, new DialogInterface.OnClickListener() {
                            @Override
                            public void onClick(DialogInterface dialog, int which) {
                                res.compareAndSet(-1, 0);
                                latch.countDown();
                            }
                        });
                    }
                    builder.setOnCancelListener(new DialogInterface.OnCancelListener() {
                        @Override
                        public void onCancel(DialogInterface dialog) {
                            res.compareAndSet(-1, 0);
                            latch.countDown();
                        }
                    });
                    builder.setOnDismissListener(new DialogInterface.OnDismissListener() {
                        @Override
                        public void onDismiss(DialogInterface dialog) {
                            res.compareAndSet(-1, 0);
                            latch.countDown();
                        }
                    });
                    builder.show();
                } catch (Exception e) {
                    res.set(-1);
                    latch.countDown();
                }
            }
        });
        try {
            if (!latch.await(300, TimeUnit.SECONDS)) {
                return 0;
            }
        } catch (InterruptedException e) {
            return -1;
        }
        return res.get();
    }

    // ---------- Native Clipboard (ClipboardManager) ----------
    private static String readClipboardOnMain(Activity act) {
        try {
            ClipboardManager cm = (ClipboardManager) act.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null || !cm.hasPrimaryClip()) return null;
            ClipData clip = cm.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) return null;
            ClipData.Item item = clip.getItemAt(0);
            if (item == null) return null;
            CharSequence cs = item.coerceToText(act);
            return cs != null ? cs.toString() : null;
        } catch (Exception e) {
            return null;
        }
    }

    public static String clipboardReadText() {
        final VulpiBridge target = primaryInstance;
        if (target == null) return null;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return readClipboardOnMain(target.activity);
        }
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicReference<String> ref = new AtomicReference<>(null);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                ref.set(readClipboardOnMain(target.activity));
                latch.countDown();
            }
        });
        try {
            latch.await(10, TimeUnit.SECONDS);
        } catch (InterruptedException ignored) {
        }
        return ref.get();
    }

    private static boolean writeClipboardOnMain(Activity act, String text) {
        try {
            ClipboardManager cm = (ClipboardManager) act.getSystemService(Context.CLIPBOARD_SERVICE);
            if (cm == null) return false;
            ClipData clip = ClipData.newPlainText("vulpi", text != null ? text : "");
            cm.setPrimaryClip(clip);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    public static boolean clipboardWriteText(final String text) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return false;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return writeClipboardOnMain(target.activity, text);
        }
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicInteger ok = new AtomicInteger(0);
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                ok.set(writeClipboardOnMain(target.activity, text) ? 1 : 0);
                latch.countDown();
            }
        });
        try {
            latch.await(10, TimeUnit.SECONDS);
        } catch (InterruptedException ignored) {
        }
        return ok.get() == 1;
    }

    // ---------- Local Notifications (NotificationChannel + Android 13+ permission) ----------
    @SuppressWarnings("deprecation")
    public static String showLocalNotification(final String id, final String title, final String body,
            final String actionLabel, final String appName) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return "Android activity unavailable";
        Activity act = target.activity;
        Context ctx = act.getApplicationContext();
        if (Build.VERSION.SDK_INT >= 33) {
            if (act.checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                    != PackageManager.PERMISSION_GRANTED) {
                int granted = requestPermission(4);
                if (granted != 1) {
                    return "POST_NOTIFICATIONS permission denied";
                }
            }
        }
        try {
            NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return "NotificationManager unavailable";
            String effApp = (appName != null && !appName.isEmpty()) ? appName : "Vulpi";
            if (Build.VERSION.SDK_INT >= 26) {
                NotificationChannel ch = new NotificationChannel(
                        NOTIF_CHANNEL_ID, effApp, NotificationManager.IMPORTANCE_DEFAULT);
                nm.createNotificationChannel(ch);
            }
            Notification.Builder builder = (Build.VERSION.SDK_INT >= 26)
                    ? new Notification.Builder(ctx, NOTIF_CHANNEL_ID)
                    : new Notification.Builder(ctx);
            int iconRes = ctx.getApplicationInfo() != null ? ctx.getApplicationInfo().icon : 0;
            if (iconRes == 0) {
                iconRes = android.R.drawable.ic_dialog_info;
            }
            String effId = (id != null && !id.isEmpty()) ? id : ("notif-" + System.currentTimeMillis());
            int intId = effId.hashCode();
            Intent tapIntent = new Intent(ctx, act.getClass());
            tapIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            tapIntent.putExtra("vulpi_notif_id", effId);
            tapIntent.putExtra("vulpi_notif_action", "default");
            int piFlags = PendingIntent.FLAG_UPDATE_CURRENT
                    | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
            PendingIntent pi = PendingIntent.getActivity(ctx, intId, tapIntent, piFlags);
            builder.setSmallIcon(iconRes)
                    .setContentTitle(title != null ? title : "")
                    .setContentText(body != null ? body : "")
                    .setAutoCancel(true)
                    .setContentIntent(pi);
            if (actionLabel != null && !actionLabel.isEmpty()) {
                Intent actIntent = new Intent(ctx, act.getClass());
                actIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                actIntent.putExtra("vulpi_notif_id", effId);
                actIntent.putExtra("vulpi_notif_action", actionLabel);
                PendingIntent actPi = PendingIntent.getActivity(ctx, intId ^ 0x5a5a, actIntent, piFlags);
                builder.addAction(new Notification.Action.Builder(iconRes, actionLabel, actPi).build());
            }
            nm.notify(effId, intId, builder.build());
            return "ok";
        } catch (Exception e) {
            return e.getMessage() != null ? e.getMessage() : "notification failed";
        }
    }

    // ---------- Granted SAF content:// URI ContentResolver bridge ----------
    public static byte[] contentReadBytes(final String uriStr) {
        final VulpiBridge target = primaryInstance;
        if (target == null || uriStr == null || uriStr.isEmpty()) return null;
        try {
            Uri uri = Uri.parse(uriStr);
            try (InputStream in = target.activity.getContentResolver().openInputStream(uri)) {
                if (in == null) return null;
                ByteArrayOutputStream bos = new ByteArrayOutputStream();
                byte[] buf = new byte[8192];
                int n;
                while ((n = in.read(buf)) > 0) {
                    bos.write(buf, 0, n);
                }
                return bos.toByteArray();
            }
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean contentWriteBytes(final String uriStr, final byte[] data) {
        final VulpiBridge target = primaryInstance;
        if (target == null || uriStr == null || uriStr.isEmpty()) return false;
        try {
            Uri uri = Uri.parse(uriStr);
            try (OutputStream out = target.activity.getContentResolver().openOutputStream(uri, "wt")) {
                if (out == null) return false;
                if (data != null && data.length > 0) {
                    out.write(data);
                }
                out.flush();
                return true;
            }
        } catch (Exception e) {
            return false;
        }
    }

    public static long[] contentStat(final String uriStr) {
        final VulpiBridge target = primaryInstance;
        if (target == null || uriStr == null || uriStr.isEmpty()) return null;
        try {
            Uri uri = Uri.parse(uriStr);
            ContentResolver cr = target.activity.getContentResolver();
            long size = 0L;
            long isDir = 0L;
            long modSec = 0L;
            String[] cols = new String[] {
                    OpenableColumns.SIZE,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED
            };
            try (Cursor cur = cr.query(uri, cols, null, null, null)) {
                if (cur == null || !cur.moveToFirst()) return null;
                int sizeIdx = cur.getColumnIndex(OpenableColumns.SIZE);
                if (sizeIdx >= 0 && !cur.isNull(sizeIdx)) {
                    size = cur.getLong(sizeIdx);
                }
                int mimeIdx = cur.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE);
                if (mimeIdx >= 0 && !cur.isNull(mimeIdx)) {
                    if (DocumentsContract.Document.MIME_TYPE_DIR.equals(cur.getString(mimeIdx))) {
                        isDir = 1L;
                    }
                }
                int modIdx = cur.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED);
                if (modIdx >= 0 && !cur.isNull(modIdx)) {
                    modSec = cur.getLong(modIdx) / 1000L;
                }
            }
            return new long[] { size, isDir, modSec };
        } catch (Exception e) {
            return null;
        }
    }

    public static String contentList(final String uriStr) {
        final VulpiBridge target = primaryInstance;
        if (target == null || uriStr == null || uriStr.isEmpty()) return null;
        try {
            Uri uri = Uri.parse(uriStr);
            ContentResolver cr = target.activity.getContentResolver();
            String docId = DocumentsContract.isTreeUri(uri)
                    ? DocumentsContract.getTreeDocumentId(uri)
                    : DocumentsContract.getDocumentId(uri);
            Uri childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(uri, docId);
            StringBuilder sb = new StringBuilder();
            String[] cols = new String[] { DocumentsContract.Document.COLUMN_DISPLAY_NAME };
            try (Cursor cur = cr.query(childrenUri, cols, null, null, null)) {
                if (cur == null) return "";
                int nameIdx = cur.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME);
                while (cur.moveToNext()) {
                    String name = nameIdx >= 0 ? cur.getString(nameIdx) : null;
                    if (name != null && !name.isEmpty()) {
                        if (sb.length() > 0) sb.append("\\n");
                        sb.append(name);
                    }
                }
            }
            return sb.toString();
        } catch (Exception e) {
            return null;
        }
    }

    public static boolean contentExists(final String uriStr) {
        return contentStat(uriStr) != null;
    }

    public static boolean contentDelete(final String uriStr) {
        final VulpiBridge target = primaryInstance;
        if (target == null || uriStr == null || uriStr.isEmpty()) return false;
        try {
            Uri uri = Uri.parse(uriStr);
            return DocumentsContract.deleteDocument(target.activity.getContentResolver(), uri);
        } catch (Exception e) {
            return false;
        }
    }

    private static volatile String sPushEndpoint = "";
    private static volatile String sPushDistributor = "";

    public static String[] pushRegister(String transport, String distributor, String vapidKey) {
        VulpiBridge target = primaryInstance;
        Activity act = target != null ? target.activity : null;
        if (act == null) {
            return null;
        }
        if (Build.VERSION.SDK_INT >= 33) {
            if (act.checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                    != PackageManager.PERMISSION_GRANTED) {
                return new String[] { "__PERMISSION_DENIED__", "" };
            }
        }
        String tr = transport != null ? transport.toLowerCase() : "unifiedpush";
        if ("fcm".equals(tr)) {
            // Optional FCM reflection hook (zero compile-time Play Services dependency).
            try {
                Class<?> fcmCls = Class.forName("com.google.firebase.messaging.FirebaseMessaging");
                Object inst = fcmCls.getMethod("getInstance").invoke(null);
                if (inst != null && sPushEndpoint != null && !sPushEndpoint.isEmpty()) {
                    return new String[] { sPushEndpoint, "fcm" };
                }
            } catch (Throwable ignored) {
                return null;
            }
            return null;
        }
        // UnifiedPush FOSS distributor discovery & registration broadcast.
        String chosenDist = distributor != null ? distributor.trim() : "";
        if (chosenDist.isEmpty()) {
            Intent query = new Intent("org.unifiedpush.android.distributor.REGISTER");
            List<android.content.pm.ResolveInfo> infos = act.getPackageManager().queryBroadcastReceivers(query, 0);
            if (infos != null && !infos.isEmpty() && infos.get(0).activityInfo != null) {
                chosenDist = infos.get(0).activityInfo.packageName;
            }
        }
        if (chosenDist.isEmpty()) {
            return null;
        }
        sPushDistributor = chosenDist;
        Intent regIntent = new Intent("org.unifiedpush.android.distributor.REGISTER");
        regIntent.setPackage(chosenDist);
        regIntent.putExtra("application", act.getPackageName());
        regIntent.putExtra("token", act.getPackageName() + ":vulpi");
        if (vapidKey != null && !vapidKey.isEmpty()) {
            regIntent.putExtra("vapid", vapidKey);
        }
        act.sendBroadcast(regIntent);
        if (sPushEndpoint != null && !sPushEndpoint.isEmpty()) {
            return new String[] { sPushEndpoint, chosenDist };
        }
        return null;
    }

    public static boolean pushUnregister() {
        VulpiBridge target = primaryInstance;
        Activity act = target != null ? target.activity : null;
        if (act == null) {
            return false;
        }
        if (sPushDistributor != null && !sPushDistributor.isEmpty()) {
            Intent unreg = new Intent("org.unifiedpush.android.distributor.UNREGISTER");
            unreg.setPackage(sPushDistributor);
            unreg.putExtra("token", act.getPackageName() + ":vulpi");
            act.sendBroadcast(unreg);
        }
        sPushEndpoint = "";
        sPushDistributor = "";
        return true;
    }

    // ---------- Rich Notifications, Channels, Inline Replies & AlarmManager Scheduling ----------
    private static volatile String sActionTypesJson = "[]";

    @SuppressWarnings("deprecation")
    public static String showRichNotification(final String id, final String title, final String body,
            final String actionLabel, final String appName, final String sound, final String image,
            final String group, final String channelId, final String actionTypeId,
            final boolean silent, final boolean ongoing) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return "Android activity unavailable";
        Activity act = target.activity;
        Context ctx = act.getApplicationContext();
        if (Build.VERSION.SDK_INT >= 33) {
            if (act.checkSelfPermission("android.permission.POST_NOTIFICATIONS")
                    != PackageManager.PERMISSION_GRANTED) {
                int granted = requestPermission(4);
                if (granted != 1) {
                    return "POST_NOTIFICATIONS permission denied";
                }
            }
        }
        try {
            NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return "NotificationManager unavailable";
            String effChan = (channelId != null && !channelId.isEmpty()) ? channelId : NOTIF_CHANNEL_ID;
            String effApp = (appName != null && !appName.isEmpty()) ? appName : "Vulpi";
            if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(effChan) == null) {
                NotificationChannel ch = new NotificationChannel(
                        effChan, effApp, silent ? NotificationManager.IMPORTANCE_LOW : NotificationManager.IMPORTANCE_DEFAULT);
                nm.createNotificationChannel(ch);
            }
            Notification.Builder builder = (Build.VERSION.SDK_INT >= 26)
                    ? new Notification.Builder(ctx, effChan)
                    : new Notification.Builder(ctx);
            int iconRes = ctx.getApplicationInfo() != null ? ctx.getApplicationInfo().icon : 0;
            if (iconRes == 0) iconRes = android.R.drawable.ic_dialog_info;
            String effId = (id != null && !id.isEmpty()) ? id : ("notif-" + System.currentTimeMillis());
            int intId = effId.hashCode();
            Intent tapIntent = new Intent(ctx, act.getClass());
            tapIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            tapIntent.putExtra("vulpi_notif_id", effId);
            tapIntent.putExtra("vulpi_notif_action", "default");
            int piFlags = PendingIntent.FLAG_UPDATE_CURRENT
                    | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
            PendingIntent pi = PendingIntent.getActivity(ctx, intId, tapIntent, piFlags);
            builder.setSmallIcon(iconRes)
                    .setContentTitle(title != null ? title : "")
                    .setContentText(body != null ? body : "")
                    .setAutoCancel(!ongoing)
                    .setOngoing(ongoing)
                    .setContentIntent(pi);
            if (silent) {
                builder.setOnlyAlertOnce(true);
                if (Build.VERSION.SDK_INT < 26) builder.setSound(null);
            } else if (sound != null && !sound.isEmpty() && !"default".equals(sound) && Build.VERSION.SDK_INT < 26) {
                builder.setSound(Uri.parse(sound));
            }
            if (group != null && !group.isEmpty() && Build.VERSION.SDK_INT >= 20) {
                builder.setGroup(group);
            }
            if (image != null && !image.isEmpty()) {
                Bitmap bmp = BitmapFactory.decodeFile(image);
                if (bmp != null) {
                    builder.setLargeIcon(bmp);
                    builder.setStyle(new Notification.BigPictureStyle().bigPicture(bmp));
                }
            }
            if (actionTypeId != null && !actionTypeId.isEmpty() && Build.VERSION.SDK_INT >= 20) {
                RemoteInput ri = new RemoteInput.Builder("vulpi_reply_text").setLabel("Reply").build();
                Intent repIntent = new Intent(ctx, act.getClass());
                repIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                repIntent.putExtra("vulpi_notif_id", effId);
                repIntent.putExtra("vulpi_notif_action", actionTypeId);
                int repFlags = PendingIntent.FLAG_UPDATE_CURRENT
                        | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
                PendingIntent repPi = PendingIntent.getActivity(ctx, intId ^ 0x3333, repIntent, repFlags);
                builder.addAction(new Notification.Action.Builder(iconRes, "Reply", repPi).addRemoteInput(ri).build());
            } else if (actionLabel != null && !actionLabel.isEmpty()) {
                Intent actIntent = new Intent(ctx, act.getClass());
                actIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
                actIntent.putExtra("vulpi_notif_id", effId);
                actIntent.putExtra("vulpi_notif_action", actionLabel);
                PendingIntent actPi = PendingIntent.getActivity(ctx, intId ^ 0x5a5a, actIntent, piFlags);
                builder.addAction(new Notification.Action.Builder(iconRes, actionLabel, actPi).build());
            }
            nm.notify(effId, intId, builder.build());
            return "ok";
        } catch (Exception e) {
            return e.getMessage() != null ? e.getMessage() : "notification failed";
        }
    }

    public static boolean cancelNotification(final String id) {
        final VulpiBridge target = primaryInstance;
        if (target == null || id == null || id.isEmpty()) return false;
        try {
            NotificationManager nm = (NotificationManager) target.activity.getApplicationContext()
                    .getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return false;
            nm.cancel(id, id.hashCode());
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    public static boolean createNotificationChannel(final String id, final String name,
            final String desc, final String importance, final String sound,
            final boolean vibration, final boolean lights) {
        final VulpiBridge target = primaryInstance;
        if (target == null || id == null || id.isEmpty()) return false;
        if (Build.VERSION.SDK_INT < 26) return true;
        try {
            NotificationManager nm = (NotificationManager) target.activity.getApplicationContext()
                    .getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return false;
            int imp = NotificationManager.IMPORTANCE_DEFAULT;
            if ("none".equals(importance)) imp = NotificationManager.IMPORTANCE_NONE;
            else if ("min".equals(importance)) imp = NotificationManager.IMPORTANCE_MIN;
            else if ("low".equals(importance)) imp = NotificationManager.IMPORTANCE_LOW;
            else if ("high".equals(importance) || "max".equals(importance)) imp = NotificationManager.IMPORTANCE_HIGH;
            NotificationChannel ch = new NotificationChannel(id, name != null ? name : id, imp);
            if (desc != null) ch.setDescription(desc);
            ch.enableVibration(vibration);
            ch.enableLights(lights);
            if (sound != null && !sound.isEmpty() && !"default".equals(sound)) {
                AudioAttributes aa = new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                        .build();
                ch.setSound(Uri.parse(sound), aa);
            }
            nm.createNotificationChannel(ch);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    public static boolean deleteNotificationChannel(final String id) {
        final VulpiBridge target = primaryInstance;
        if (target == null || id == null || id.isEmpty()) return false;
        if (Build.VERSION.SDK_INT < 26) return true;
        try {
            NotificationManager nm = (NotificationManager) target.activity.getApplicationContext()
                    .getSystemService(Context.NOTIFICATION_SERVICE);
            if (nm == null) return false;
            nm.deleteNotificationChannel(id);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    public static boolean registerNotificationActionTypes(final String typesJson) {
        sActionTypesJson = typesJson != null ? typesJson : "[]";
        return true;
    }

    public static boolean scheduleNotification(final String id, final String title, final String body,
            final String channelId, final String sound, final String image, final String group,
            final String actionTypeId, final boolean silent, final boolean ongoing,
            final long triggerAtMs, final long intervalMs, final boolean repeats,
            final boolean allowWhileIdle) {
        final VulpiBridge target = primaryInstance;
        if (target == null || id == null || id.isEmpty()) return false;
        try {
            Context ctx = target.activity.getApplicationContext();
            AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
            if (am == null) return false;
            Intent intent = new Intent(ctx, VulpiNotificationReceiver.class);
            intent.putExtra("vulpi_notif_id", id);
            intent.putExtra("vulpi_notif_title", title != null ? title : "");
            intent.putExtra("vulpi_notif_body", body != null ? body : "");
            intent.putExtra("vulpi_notif_channel", channelId != null ? channelId : "");
            intent.putExtra("vulpi_notif_sound", sound != null ? sound : "");
            intent.putExtra("vulpi_notif_image", image != null ? image : "");
            intent.putExtra("vulpi_notif_group", group != null ? group : "");
            intent.putExtra("vulpi_notif_action_type", actionTypeId != null ? actionTypeId : "");
            intent.putExtra("vulpi_notif_silent", silent);
            intent.putExtra("vulpi_notif_ongoing", ongoing);
            int piFlags = PendingIntent.FLAG_UPDATE_CURRENT
                    | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
            PendingIntent pi = PendingIntent.getBroadcast(ctx, id.hashCode(), intent, piFlags);
            if (repeats && intervalMs > 0) {
                am.setInexactRepeating(AlarmManager.RTC_WAKEUP, triggerAtMs, intervalMs, pi);
            } else if (allowWhileIdle && Build.VERSION.SDK_INT >= 23) {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi);
            } else {
                am.set(AlarmManager.RTC_WAKEUP, triggerAtMs, pi);
            }
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    public static boolean cancelScheduledNotification(final String id) {
        final VulpiBridge target = primaryInstance;
        if (target == null || id == null || id.isEmpty()) return false;
        try {
            Context ctx = target.activity.getApplicationContext();
            AlarmManager am = (AlarmManager) ctx.getSystemService(Context.ALARM_SERVICE);
            if (am == null) return false;
            Intent intent = new Intent(ctx, VulpiNotificationReceiver.class);
            int piFlags = PendingIntent.FLAG_NO_CREATE
                    | (Build.VERSION.SDK_INT >= 23 ? PendingIntent.FLAG_IMMUTABLE : 0);
            PendingIntent pi = PendingIntent.getBroadcast(ctx, id.hashCode(), intent, piFlags);
            if (pi != null) {
                am.cancel(pi);
                pi.cancel();
                return true;
            }
            return false;
        } catch (Exception e) {
            return false;
        }
    }

    // ---------- NFC Tag Reading and Writing (NfcAdapter Reader Mode / Ndef / IsoDep) ----------
    private static volatile CountDownLatch sNfcLatch = null;

    private static String bytesToHex(byte[] bytes) {
        if (bytes == null) return "";
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(String.format(Locale.US, "%02x", b & 0xff));
        }
        return sb.toString();
    }

    public static int nfcIsAvailable() {
        final VulpiBridge target = primaryInstance;
        if (target == null) return 0;
        try {
            NfcAdapter adapter = NfcAdapter.getDefaultAdapter(target.activity);
            if (adapter == null) return 0;
            return adapter.isEnabled() ? 1 : 2;
        } catch (Exception e) {
            return 0;
        }
    }

    public static boolean nfcCancel() {
        final VulpiBridge target = primaryInstance;
        boolean hadActive = false;
        CountDownLatch latch = sNfcLatch;
        if (latch != null) {
            hadActive = true;
            latch.countDown();
            sNfcLatch = null;
        }
        if (target != null && Build.VERSION.SDK_INT >= 19) {
            try {
                NfcAdapter adapter = NfcAdapter.getDefaultAdapter(target.activity);
                if (adapter != null) {
                    adapter.disableReaderMode(target.activity);
                }
            } catch (Exception ignored) {
            }
        }
        return hadActive;
    }

    public static String nfcScan(final int timeoutMs, final String kind) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return "error:unavailable: Android activity unavailable";
        NfcAdapter adapter = NfcAdapter.getDefaultAdapter(target.activity);
        if (adapter == null) return "error:unavailable: device has no NFC hardware";
        if (!adapter.isEnabled()) return "error:NFC adapter is disabled";
        if (Build.VERSION.SDK_INT < 19) return "error:unavailable: NFC reader mode requires API 19+";

        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicReference<String> result = new AtomicReference<>("error:NFC scan timed out");
        sNfcLatch = latch;
        int flags = NfcAdapter.FLAG_READER_NFC_A | NfcAdapter.FLAG_READER_NFC_B
                | NfcAdapter.FLAG_READER_NFC_F | NfcAdapter.FLAG_READER_NFC_V
                | NfcAdapter.FLAG_READER_NFC_BARCODE;
        if ("iso_dep".equals(kind)) {
            flags |= NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK;
        }
        final int readerFlags = flags;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                adapter.enableReaderMode(target.activity, new NfcAdapter.ReaderCallback() {
                    @Override
                    public void onTagDiscovered(Tag tag) {
                        try {
                            String uid = bytesToHex(tag.getId());
                            String[] techs = tag.getTechList();
                            StringBuilder techJson = new StringBuilder("[");
                            for (int i = 0; i < techs.length; i++) {
                                if (i > 0) techJson.append(",");
                                String shortName = techs[i];
                                int dot = shortName.lastIndexOf(\'.\');
                                if (dot >= 0) shortName = shortName.substring(dot + 1);
                                techJson.append("\\"").append(shortName.replace("\\"", "")).append("\\"");
                            }
                            techJson.append("]");
                            boolean writable = false;
                            int maxSize = 0;
                            String ndefB64 = "";
                            Ndef ndef = Ndef.get(tag);
                            if (ndef != null) {
                                try {
                                    ndef.connect();
                                    writable = ndef.isWritable();
                                    maxSize = ndef.getMaxSize();
                                    NdefMessage msg = ndef.getNdefMessage();
                                    if (msg == null) msg = ndef.getCachedNdefMessage();
                                    if (msg != null) {
                                        ndefB64 = Base64.encodeToString(msg.toByteArray(), Base64.NO_WRAP);
                                    }
                                } finally {
                                    try { ndef.close(); } catch (Exception ignored) {}
                                }
                            } else {
                                IsoDep iso = IsoDep.get(tag);
                                if (iso != null) {
                                    try { iso.connect(); } finally {
                                        try { iso.close(); } catch (Exception ignored) {}
                                    }
                                }
                            }
                            result.set("{\\"id\\":\\"" + uid + "\\",\\"tech\\":" + techJson.toString()
                                    + ",\\"writable\\":" + writable + ",\\"max_size\\":" + maxSize
                                    + ",\\"ndef_b64\\":\\"" + ndefB64 + "\\"}");
                        } catch (Exception e) {
                            result.set("error:" + (e.getMessage() != null ? e.getMessage() : "NFC read failed"));
                        } finally {
                            latch.countDown();
                        }
                    }
                }, readerFlags, null);
            }
        });
        try {
            latch.await(Math.max(500, timeoutMs), TimeUnit.MILLISECONDS);
        } catch (InterruptedException ignored) {
            result.set("error:NFC scan cancelled");
        } finally {
            sNfcLatch = null;
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    try { adapter.disableReaderMode(target.activity); } catch (Exception ignored) {}
                }
            });
        }
        return result.get();
    }

    public static String nfcWrite(final byte[] ndefBytes, final int timeoutMs, final boolean makeReadOnly) {
        final VulpiBridge target = primaryInstance;
        if (target == null) return "error:unavailable: Android activity unavailable";
        if (ndefBytes == null || ndefBytes.length == 0) return "error:empty NDEF payload";
        NfcAdapter adapter = NfcAdapter.getDefaultAdapter(target.activity);
        if (adapter == null) return "error:unavailable: device has no NFC hardware";
        if (!adapter.isEnabled()) return "error:NFC adapter is disabled";
        if (Build.VERSION.SDK_INT < 19) return "error:unavailable: NFC reader mode requires API 19+";

        final NdefMessage message;
        try {
            message = new NdefMessage(ndefBytes);
        } catch (Exception e) {
            return "error:invalid NDEF message: " + e.getMessage();
        }
        final CountDownLatch latch = new CountDownLatch(1);
        final AtomicReference<String> result = new AtomicReference<>("error:NFC write timed out");
        sNfcLatch = latch;
        final int readerFlags = NfcAdapter.FLAG_READER_NFC_A | NfcAdapter.FLAG_READER_NFC_B
                | NfcAdapter.FLAG_READER_NFC_F | NfcAdapter.FLAG_READER_NFC_V;
        MAIN_HANDLER.post(new Runnable() {
            @Override
            public void run() {
                adapter.enableReaderMode(target.activity, new NfcAdapter.ReaderCallback() {
                    @Override
                    public void onTagDiscovered(Tag tag) {
                        try {
                            String uid = bytesToHex(tag.getId());
                            Ndef ndef = Ndef.get(tag);
                            if (ndef != null) {
                                try {
                                    ndef.connect();
                                    if (!ndef.isWritable()) {
                                        result.set("error:NFC tag is read-only");
                                        return;
                                    }
                                    if (ndef.getMaxSize() < ndefBytes.length) {
                                        result.set("error:NFC tag capacity too small");
                                        return;
                                    }
                                    ndef.writeNdefMessage(message);
                                    if (makeReadOnly && ndef.canMakeReadOnly()) {
                                        ndef.makeReadOnly();
                                    }
                                } finally {
                                    try { ndef.close(); } catch (Exception ignored) {}
                                }
                            } else {
                                NdefFormatable fmt = NdefFormatable.get(tag);
                                if (fmt == null) {
                                    result.set("error:tag does not support NDEF");
                                    return;
                                }
                                try {
                                    fmt.connect();
                                    if (makeReadOnly) {
                                        fmt.formatReadOnly(message);
                                    } else {
                                        fmt.format(message);
                                    }
                                } finally {
                                    try { fmt.close(); } catch (Exception ignored) {}
                                }
                            }
                            result.set("{\\"written\\":true,\\"bytes_written\\":" + ndefBytes.length
                                    + ",\\"tag_id\\":\\"" + uid + "\\"}");
                        } catch (Exception e) {
                            result.set("error:" + (e.getMessage() != null ? e.getMessage() : "NFC write failed"));
                        } finally {
                            latch.countDown();
                        }
                    }
                }, readerFlags, null);
            }
        });
        try {
            latch.await(Math.max(500, timeoutMs), TimeUnit.MILLISECONDS);
        } catch (InterruptedException ignored) {
            result.set("error:NFC write cancelled");
        } finally {
            sNfcLatch = null;
            MAIN_HANDLER.post(new Runnable() {
                @Override
                public void run() {
                    try { adapter.disableReaderMode(target.activity); } catch (Exception ignored) {}
                }
            });
        }
        return result.get();
    }
}
'
}

// discover_android_toolchain locates the Android SDK, NDK, build-tools,
// `android.jar`, `javac`, `keytool`, and optional `adb`/`bundletool`.
pub fn discover_android_toolchain(target_sdk int) !AndroidToolchain {
	mut sdk_candidates := []string{}
	for env_key in ['ANDROID_SDK_ROOT', 'ANDROID_HOME'] {
		val := os.getenv(env_key).trim_space()
		if val != '' {
			sdk_candidates << val
		}
	}
	home := os.home_dir()
	if home != '' {
		sdk_candidates << os.join_path(home, 'Android', 'Sdk')
		sdk_candidates << os.join_path(home, 'Library', 'Android', 'sdk')
	}
	sdk_candidates << '/usr/local/lib/android/sdk'
	sdk_candidates << '/opt/android-sdk'

	mut sdk_root := ''
	for cand in sdk_candidates {
		if os.is_dir(cand) {
			sdk_root = cand
			break
		}
	}
	if sdk_root == '' {
		return AndroidBuildError{
			message: 'Android SDK not found (set ANDROID_SDK_ROOT or ANDROID_HOME)'
		}
	}

	// Build-tools (pick newest installed version)
	bt_parent := os.join_path(sdk_root, 'build-tools')
	mut build_tools_dir := ''
	if os.is_dir(bt_parent) {
		mut vers := os.ls(bt_parent) or { []string{} }
		vers.sort()
		for i := vers.len - 1; i >= 0; i-- {
			cand := os.join_path(bt_parent, vers[i])
			if os.is_dir(cand) && os.exists(os.join_path(cand, 'aapt2')) {
				build_tools_dir = cand
				break
			}
		}
	}
	if build_tools_dir == '' {
		return AndroidBuildError{
			message: 'Android build-tools (aapt2/d8/zipalign/apksigner) not found under ${bt_parent}'
		}
	}

	// NDK
	mut ndk_root := ''
	for env_key in ['ANDROID_NDK_ROOT', 'ANDROID_NDK_HOME'] {
		val := os.getenv(env_key).trim_space()
		if val != '' && os.is_dir(val) {
			ndk_root = val
			break
		}
	}
	if ndk_root == '' {
		ndk_parent := os.join_path(sdk_root, 'ndk')
		if os.is_dir(ndk_parent) {
			mut nvers := os.ls(ndk_parent) or { []string{} }
			nvers.sort()
			for i := nvers.len - 1; i >= 0; i-- {
				cand := os.join_path(ndk_parent, nvers[i])
				if os.is_dir(os.join_path(cand, 'toolchains', 'llvm', 'prebuilt')) {
					ndk_root = cand
					break
				}
			}
		}
	}
	if ndk_root == '' {
		bundle_ndk := os.join_path(sdk_root, 'ndk-bundle')
		if os.is_dir(bundle_ndk) {
			ndk_root = bundle_ndk
		}
	}
	if ndk_root == '' {
		return AndroidBuildError{
			message: 'Android NDK not found (set ANDROID_NDK_ROOT or install NDK under ${sdk_root}/ndk)'
		}
	}

	// android.jar
	platforms_dir := os.join_path(sdk_root, 'platforms')
	mut android_jar := os.join_path(platforms_dir, 'android-${target_sdk}', 'android.jar')
	if !os.is_file(android_jar) && os.is_dir(platforms_dir) {
		android_jar = ''
		mut pvers := os.ls(platforms_dir) or { []string{} }
		pvers.sort()
		for i := pvers.len - 1; i >= 0; i-- {
			cand := os.join_path(platforms_dir, pvers[i], 'android.jar')
			if os.is_file(cand) {
				android_jar = cand
				break
			}
		}
	}
	if !os.is_file(android_jar) {
		return AndroidBuildError{
			message: 'Android platform android.jar not found under ${platforms_dir}'
		}
	}

	aapt2 := find_sdk_tool(build_tools_dir, 'aapt2')!
	d8 := find_sdk_tool(build_tools_dir, 'd8')!
	zipalign := find_sdk_tool(build_tools_dir, 'zipalign')!
	apksigner := find_sdk_tool(build_tools_dir, 'apksigner')!
	javac := os.find_abs_path_of_executable('javac') or {
		return AndroidBuildError{
			message: 'javac not found on PATH (install JDK 11+)'
		}
	}
	keytool := os.find_abs_path_of_executable('keytool') or {
		return AndroidBuildError{
			message: 'keytool not found on PATH (install JDK 11+)'
		}
	}
	mut adb := os.find_abs_path_of_executable('adb') or { '' }
	if adb == '' {
		cand_adb := os.join_path(sdk_root, 'platform-tools', $if windows { 'adb.exe' } $else { 'adb' })
		if os.is_file(cand_adb) {
			adb = cand_adb
		}
	}
	bundletool := os.find_abs_path_of_executable('bundletool') or { '' }
	return AndroidToolchain{
		sdk_root:        sdk_root
		ndk_root:        ndk_root
		build_tools_dir: build_tools_dir
		android_jar:     android_jar
		aapt2:           aapt2
		d8:              d8
		zipalign:        zipalign
		apksigner:       apksigner
		javac:           javac
		keytool:         keytool
		adb:             adb
		bundletool:      bundletool
	}
}

fn find_sdk_tool(dir string, name string) !string {
	$if windows {
		for ext in ['.exe', '.bat', '.cmd', ''] {
			cand := os.join_path(dir, '${name}${ext}')
			if os.is_file(cand) {
				return cand
			}
		}
	} $else {
		cand := os.join_path(dir, name)
		if os.is_file(cand) {
			return cand
		}
	}
	return AndroidBuildError{
		message: 'required Android build-tool "${name}" not found in ${dir}'
	}
}

// v_arch_for_android_abi maps an Android ABI to the `v -arch` value whose
// architecture-dependent code must be compiled into that ABI's library.
pub fn v_arch_for_android_abi(abi string) !string {
	return match abi {
		'arm64-v8a' { 'arm64' }
		'armeabi-v7a' { 'arm32' }
		'x86_64' { 'amd64' }
		'x86' { 'i386' }
		else {
			AndroidBuildError{
				message: 'unsupported Android ABI "${abi}"'
			}
		}
	}
}

// android_c_file_name is the staged C translation unit V emits for `abi`.
pub fn android_c_file_name(abi string) string {
	return 'vulpi_android_${abi}.c'
}

// android_v_codegen_cmd builds the `v -os android -arch <arch>` command that
// emits the C translation unit for `abi` into `c_out`.
pub fn android_v_codegen_cmd(v_exe string, abi string, release_mode bool, c_out string, entry_target string) ![]string {
	mut cmd := [v_exe, '-no-parallel', '-os', 'android', '-arch', v_arch_for_android_abi(abi)!]
	if release_mode {
		cmd << '-prod'
	}
	cmd << '-o'
	cmd << c_out
	cmd << if entry_target.trim_space() == '' { '.' } else { entry_target.trim_space() }
	return cmd
}

// ndk_clang_for_abi resolves the NDK LLVM clang binary for `abi` and `api_level`.
pub fn ndk_clang_for_abi(ndk_root string, abi string, api_level int) !string {
	triple := match abi {
		'arm64-v8a' { 'aarch64-linux-android' }
		'armeabi-v7a' { 'armv7a-linux-androideabi' }
		'x86_64' { 'x86_64-linux-android' }
		'x86' { 'i686-linux-android' }
		else {
			return AndroidBuildError{
				message: 'unsupported Android ABI "${abi}"'
			}
		}
	}
	prebuilt_root := os.join_path(ndk_root, 'toolchains', 'llvm', 'prebuilt')
	if !os.is_dir(prebuilt_root) {
		return AndroidBuildError{
			message: 'Android NDK prebuilt toolchain directory missing: ${prebuilt_root}'
		}
	}
	mut host_dirs := os.ls(prebuilt_root) or { []string{} }
	host_dirs.sort()
	suffix := $if windows { '.cmd' } $else { '' }
	for h in host_dirs {
		bin_dir := os.join_path(prebuilt_root, h, 'bin')
		if !os.is_dir(bin_dir) {
			continue
		}
		cand := os.join_path(bin_dir, '${triple}${api_level}-clang${suffix}')
		if os.is_file(cand) {
			return cand
		}
	}
	return AndroidBuildError{
		message: 'NDK clang for ${triple}${api_level} not found under ${prebuilt_root}'
	}
}

// find_vulpi_root locates the `vulpi` module root containing `webview/` from
// `VMODULES`, `~/.vmodules/vulpi`, `source_dir`, or the repository tree.
pub fn find_vulpi_root(source_dir string) string {
	if source_dir != '' {
		if os.is_file(os.join_path(source_dir, 'v.mod')) && os.is_dir(os.join_path(source_dir, 'webview')) {
			return source_dir
		}
	}
	vmodules_env := os.getenv('VMODULES').trim_space()
	if vmodules_env != '' {
		sep := $if windows { ';' } $else { ':' }
		for dir in vmodules_env.split(sep) {
			cand := os.join_path(dir.trim_space(), 'vulpi')
			if os.is_file(os.join_path(cand, 'v.mod')) && os.is_dir(os.join_path(cand, 'webview')) {
				return cand
			}
		}
	}
	home := os.home_dir()
	if home != '' {
		cand := os.join_path(home, '.vmodules', 'vulpi')
		if os.is_file(os.join_path(cand, 'v.mod')) && os.is_dir(os.join_path(cand, 'webview')) {
			return cand
		}
	}
	repo_root := os.real_path(os.join_path(os.dir(@FILE), '..'))
	if os.is_dir(os.join_path(repo_root, 'webview')) {
		return repo_root
	}
	return ''
}

// find_vexeroot locates the active V compiler installation root containing `thirdparty/libgc/gc.c`.
pub fn find_vexeroot() !string {
	for env_key in ['VEXEROOT', 'VROOT'] {
		val := os.getenv(env_key).trim_space()
		if val != '' && os.is_file(os.join_path(val, 'thirdparty', 'libgc', 'gc.c')) {
			return val
		}
	}
	v_exe := os.find_abs_path_of_executable('v') or {
		return AndroidBuildError{
			message: 'v compiler executable not found on PATH'
		}
	}
	real_v := os.real_path(v_exe)
	v_dir := os.dir(real_v)
	if os.is_file(os.join_path(v_dir, 'thirdparty', 'libgc', 'gc.c')) {
		return v_dir
	}
	return AndroidBuildError{
		message: 'unable to locate VEXEROOT (thirdparty/libgc/gc.c missing near ${v_dir})'
	}
}

// materialize_android_project writes the Android manifest, resources, and
// `dev.vulpi.runtime` Java sources into `stage_dir`.
pub fn (c PackageConfig) materialize_android_project(source_dir string, stage_dir string) ![]string {
	c.validate()!
	manifest := c.android_manifest_xml()!
	strings_xml := c.android_strings_xml()!
	activity_java := vulpi_activity_java()
	bridge_java := vulpi_bridge_java()

	mut icon_src := ''
	if c.icon != '' && c.icon.to_lower().ends_with('.png') {
		icon_src = resolve_bundle_source(source_dir, 'icon', c.icon)!
	}

	mut written := []string{}
	manifest_dest := os.join_path(stage_dir, 'AndroidManifest.xml')
	os.mkdir_all(os.dir(manifest_dest))!
	os.write_file(manifest_dest, manifest)!
	written << 'AndroidManifest.xml'

	strings_dest := os.join_path(stage_dir, 'res', 'values', 'strings.xml')
	os.mkdir_all(os.dir(strings_dest))!
	os.write_file(strings_dest, strings_xml)!
	written << 'res/values/strings.xml'

	if icon_src != '' {
		icon_dest := os.join_path(stage_dir, 'res', 'mipmap-xxxhdpi', 'ic_launcher.png')
		os.mkdir_all(os.dir(icon_dest))!
		os.cp(icon_src, icon_dest)!
		written << 'res/mipmap-xxxhdpi/ic_launcher.png'
	}

	act_dest := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiActivity.java')
	os.mkdir_all(os.dir(act_dest))!
	os.write_file(act_dest, activity_java)!
	written << 'java/dev/vulpi/runtime/VulpiActivity.java'

	br_dest := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiBridge.java')
	os.write_file(br_dest, bridge_java)!
	written << 'java/dev/vulpi/runtime/VulpiBridge.java'

	fp_dest := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiFileProvider.java')
	os.write_file(fp_dest, vulpi_file_provider_java())!
	written << 'java/dev/vulpi/runtime/VulpiFileProvider.java'

	nr_dest := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiNotificationReceiver.java')
	os.write_file(nr_dest, vulpi_notification_receiver_java())!
	written << 'java/dev/vulpi/runtime/VulpiNotificationReceiver.java'

	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(stage_dir, 'assets',
			'dist'), 'assets/dist')!
	}
	res_entries := c.effective_resources()
	if res_entries.len > 0 {
		written << stage_resources(source_dir, res_entries, os.join_path(stage_dir, 'assets'),
			'assets', 'android', c.architecture)!
	}
	return written
}

// AndroidSigningPlan describes resolved Android release signing and F-Droid
// reproducibility settings validated before building or signing an APK/AAB.
pub struct AndroidSigningPlan {
pub:
	// keystore_path is the resolved keystore path (empty when using ephemeral debug signing).
	keystore_path string
	// keystore_source describes where the keystore path came from (`config`, `env:<VAR>`, or `debug`).
	keystore_source string
	// key_alias is the signing key alias.
	key_alias string
	// play_app_signing is true when Google Play App Signing upload-key mode is enabled.
	play_app_signing bool
	// reproducible_foss is true when F-Droid / FOSS reproducible mode is enabled.
	reproducible_foss bool
	// artifact_format is `aab` when `play_app_signing` is enabled, otherwise `apk`.
	artifact_format string
	// normalize_zip_timestamps is true when ZIP entry timestamps are pinned to DOS epoch.
	normalize_zip_timestamps bool
}

// validate_android_release_signing validates Android release signing and F-Droid
// reproducibility configuration for `c` without requiring a live Android SDK.
pub fn (c PackageConfig) validate_android_release_signing() !AndroidSigningPlan {
	c.validate()!
	if c.android_reproducible_foss {
		for perm in c.mobile_permissions {
			lower := perm.trim_space().to_lower()
			if lower.starts_with('com.google.android.c2dm') || lower.starts_with('com.google.android.gms')
				|| lower.starts_with('com.google.firebase') {
				return AndroidBuildError{
					message: 'reproducible_foss build forbids proprietary Google/Firebase permission "${perm}"'
				}
			}
		}
	}
	mut ks_path := c.android_keystore_path.trim_space()
	mut ks_source := 'debug'
	if ks_path != '' {
		ks_source = 'config'
	} else {
		env_name := if c.android_keystore_env.trim_space() != '' {
			c.android_keystore_env.trim_space()
		} else {
			'VULPI_ANDROID_KEYSTORE'
		}
		env_val := os.getenv(env_name).trim_space()
		if env_val != '' {
			ks_path = env_val
			ks_source = 'env:${env_name}'
		}
	}
	mut alias := c.android_key_alias.trim_space()
	if alias == '' {
		alias = os.getenv('VULPI_ANDROID_KEY_ALIAS').trim_space()
	}
	if ks_path == '' && alias == '' {
		alias = 'androiddebugkey'
	}
	return AndroidSigningPlan{
		keystore_path:            ks_path
		keystore_source:          ks_source
		key_alias:                alias
		play_app_signing:         c.android_play_app_signing
		reproducible_foss:        c.android_reproducible_foss
		artifact_format:          if c.android_play_app_signing { 'aab' } else { 'apk' }
		normalize_zip_timestamps: c.android_reproducible_foss
	}
}

// normalize_zip_timestamps rewrites all Local File Header and Central Directory
// File Header DOS modification time/date fields in `zip_path` to 1980-01-01 00:00:00
// (`time=0x0000`, `date=0x0021`) for deterministic F-Droid / FOSS APK reproducibility.
pub fn normalize_zip_timestamps(zip_path string) !int {
	mut data := os.read_bytes(zip_path) or {
		return AndroidBuildError{
			message: 'failed reading zip for timestamp normalization (${zip_path}): ${err.msg()}'
		}
	}
	mut patched := 0
	mut i := 0
	for i + 4 <= data.len {
		// Local File Header signature: 50 4B 03 04 (mtime at +10..11, mdate at +12..13).
		if data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x03 && data[i + 3] == 0x04
			&& i + 30 <= data.len {
			data[i + 10] = 0x00
			data[i + 11] = 0x00
			data[i + 12] = 0x21
			data[i + 13] = 0x00
			patched++
			i += 30
			continue
		}
		// Central Directory File Header signature: 50 4B 01 02 (mtime at +12..13, mdate at +14..15).
		if data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x01 && data[i + 3] == 0x02
			&& i + 46 <= data.len {
			data[i + 12] = 0x00
			data[i + 13] = 0x00
			data[i + 14] = 0x21
			data[i + 15] = 0x00
			patched++
			i += 46
			continue
		}
		i++
	}
	os.write_file_array(zip_path, data) or {
		return AndroidBuildError{
			message: 'failed writing normalized zip (${zip_path}): ${err.msg()}'
		}
	}
	return patched
}

// build_android_apk compiles the V application for Android, compiles
// `libvulpi_app.so` via NDK `clang`, compiles and dexes the `dev.vulpi.runtime`
// Java runtime, links Android resources with `aapt2`, merges JNI libs/dex/assets,
// aligns via `zipalign`, and signs the APK via `apksigner`.
pub fn (c PackageConfig) build_android_apk(source_dir string, entry_target string, out_dir string, release_mode bool) !string {
	c.validate()!
	target_sdk := if c.mobile_target_sdk > 0 { c.mobile_target_sdk } else { 34 }
	min_sdk := if c.mobile_min_sdk > 0 { c.mobile_min_sdk } else { 24 }
	tc := discover_android_toolchain(target_sdk)!
	vexeroot := find_vexeroot()!
	vulpi_root := find_vulpi_root(source_dir)
	if vulpi_root == '' {
		return AndroidBuildError{
			message: 'unable to locate vulpi module root containing webview/'
		}
	}
	jni_c := os.join_path(vulpi_root, 'webview', 'webview_android_jni.c')
	if !os.is_file(jni_c) {
		return AndroidBuildError{
			message: 'missing Android JNI runtime file: ${jni_c}'
		}
	}

	os.mkdir_all(out_dir)!
	stage_dir := os.join_path(out_dir, 'stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	os.mkdir_all(stage_dir)!
	c.materialize_android_project(source_dir, stage_dir)!

	// 1. V is run once per ABI, inside the loop below: `v -os android` alone
	// resolves architecture-dependent code (e.g. the closure trampolines in
	// vlib/builtin/closure) for the *host* CPU, so it must be told the target
	// `-arch` of each ABI.
	v_exe := os.find_abs_path_of_executable('v') or { 'v' }
	webview_dir := os.join_path(vulpi_root, 'webview')

	// 2. Compile libvulpi_app.so for each requested ABI.
	gc_inc := os.join_path(vexeroot, 'thirdparty', 'libgc', 'include')
	atomic_inc := os.join_path(vexeroot, 'thirdparty', 'stdatomic', 'nix')
	mbedtls_inc := os.join_path(vexeroot, 'thirdparty', 'mbedtls', 'include')
	mbedtls_lib := os.join_path(vexeroot, 'thirdparty', 'mbedtls', 'library')
	everest_inc := os.join_path(vexeroot, 'thirdparty', 'mbedtls', '3rdparty', 'everest', 'include')
	everest_krem := os.join_path(everest_inc, 'everest', 'kremlib')
	everest_vs := os.join_path(everest_inc, 'everest', 'vs2013')

	for abi in c.effective_android_abis() {
		clang_exe := ndk_clang_for_abi(tc.ndk_root, abi, min_sdk)!
		obj_dir := os.join_path(stage_dir, 'obj', abi)
		lib_dir := os.join_path(stage_dir, 'lib', abi)
		os.mkdir_all(obj_dir)!
		os.mkdir_all(lib_dir)!

		// Emit this ABI's C translation unit from V.
		c_out := os.join_path(stage_dir, android_c_file_name(abi))
		v_cmd := android_v_codegen_cmd(v_exe, abi, release_mode, c_out, entry_target)!
		v_res := run_in_dir(source_dir, v_cmd)
		if v_res.exit_code != 0 {
			return AndroidBuildError{
				message: 'v -os android codegen failed for ${abi} (exit ${v_res.exit_code}): ${v_res.output.trim_space()}'
			}
		}
		c_text := os.read_file(c_out) or { '' }
		if c_text != '' && !c_text.contains('int android_print(') {
			os.write_file(c_out, 'int android_print(void *stream, const char *format, ...);\n' +
				c_text)!
		}
		needs_mbedtls := c_text.contains('mbedtls_')
		runtime_c_files := collect_v_runtime_c_files(vexeroot, true, needs_mbedtls)

		mut common_cflags := [
			'-fPIC',
			'-DGC_THREADS=1',
			'-DTHREAD_LOCAL_ALLOC=1',
			'-DALL_INTERIOR_POINTERS=1',
			'-DGC_BUILTIN_ATOMIC=1',
			'-DNO_GETCONTEXT=1',
			'-DUSE_MMAP=1',
			'-DUSE_MUNMAP=1',
			'-DHANDLE_FORK=1',
			'-DV_GCBOEHM_NATIVE',
			'-I${gc_inc}',
			'-I${atomic_inc}',
			'-w',
		]
		if release_mode {
			common_cflags << '-O2'
		} else {
			common_cflags << '-O0'
		}
		if needs_mbedtls {
			common_cflags << '-I${mbedtls_inc}'
			common_cflags << '-I${mbedtls_lib}'
			common_cflags << '-I${everest_inc}'
			common_cflags << '-I${everest_krem}'
			common_cflags << '-I${everest_vs}'
		}

		mut obj_files := []string{}
		// App V C file (-Dmain=vulpi_v_main)
		app_obj := os.join_path(obj_dir, 'vulpi_android.o')
		mut app_compile := [clang_exe, '-x', 'c', '-c', c_out, '-o', app_obj, '-Dmain=vulpi_v_main',
			'-I${webview_dir}']
		app_compile << common_cflags
		app_compile_res := os.exec(app_compile)
		if app_compile_res.exit_code != 0 {
			return AndroidBuildError{
				message: 'NDK clang failed compiling ${c_out} (${abi}): ${app_compile_res.output.trim_space()}'
			}
		}
		obj_files << app_obj

		// JNI C file
		jni_obj := os.join_path(obj_dir, 'webview_android_jni.o')
		mut jni_compile := [clang_exe, '-x', 'c', '-c', jni_c, '-o', jni_obj, '-I${webview_dir}']
		jni_compile << common_cflags
		jni_compile_res := os.exec(jni_compile)
		if jni_compile_res.exit_code != 0 {
			return AndroidBuildError{
				message: 'NDK clang failed compiling ${jni_c} (${abi}): ${jni_compile_res.output.trim_space()}'
			}
		}
		obj_files << jni_obj

		// V runtime C files
		for idx, rt_c in runtime_c_files {
			rt_obj := os.join_path(obj_dir, 'rt_${idx}_${os.base(rt_c)}.o')
			mut rt_compile := [clang_exe, '-x', 'c', '-c', rt_c, '-o', rt_obj]
			rt_compile << common_cflags
			rt_res := os.exec(rt_compile)
			if rt_res.exit_code != 0 {
				return AndroidBuildError{
					message: 'NDK clang failed compiling runtime unit ${rt_c} (${abi}): ${rt_res.output.trim_space()}'
				}
			}
			obj_files << rt_obj
		}

		so_out := os.join_path(lib_dir, 'libvulpi_app.so')
		mut link_cmd := [clang_exe, '-shared', '-fPIC', '-o', so_out]
		link_cmd << obj_files
		link_cmd << ['-llog', '-landroid', '-ldl', '-lm', '-pthread']
		link_res := os.exec(link_cmd)
		if link_res.exit_code != 0 {
			return AndroidBuildError{
				message: 'NDK clang failed linking ${so_out}: ${link_res.output.trim_space()}'
			}
		}
	}

	// 3. Compile Java sources & dex with d8.
	classes_dir := os.join_path(stage_dir, 'classes')
	dex_dir := os.join_path(stage_dir, 'dex')
	os.mkdir_all(classes_dir)!
	os.mkdir_all(dex_dir)!
	act_java := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiActivity.java')
	br_java := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiBridge.java')
	fp_java := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiFileProvider.java')
	nr_java := os.join_path(stage_dir, 'java', 'dev', 'vulpi', 'runtime', 'VulpiNotificationReceiver.java')
	javac_res := os.exec([tc.javac, '-source', '11', '-target', '11', '-classpath', tc.android_jar,
		'-d', classes_dir, act_java, br_java, fp_java, nr_java])
	if javac_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'javac failed (exit ${javac_res.exit_code}): ${javac_res.output.trim_space()}'
		}
	}
	mut class_files := []string{}
	collect_files_with_ext(classes_dir, '.class', mut class_files)
	if class_files.len == 0 {
		return AndroidBuildError{
			message: 'javac produced no .class files'
		}
	}
	mut d8_cmd := [tc.d8, '--min-api', '${min_sdk}', '--output', dex_dir]
	d8_cmd << class_files
	d8_res := os.exec(d8_cmd)
	if d8_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'd8 dexer failed (exit ${d8_res.exit_code}): ${d8_res.output.trim_space()}'
		}
	}
	classes_dex := os.join_path(dex_dir, 'classes.dex')
	if !os.is_file(classes_dex) {
		return AndroidBuildError{
			message: 'd8 did not produce ${classes_dex}'
		}
	}

	// 4. Compile & link resources with aapt2.
	res_zip := os.join_path(stage_dir, 'res.zip')
	aapt2_c := os.exec([tc.aapt2, 'compile', '--dir', os.join_path(stage_dir, 'res'), '-o', res_zip])
	if aapt2_c.exit_code != 0 {
		return AndroidBuildError{
			message: 'aapt2 compile failed (exit ${aapt2_c.exit_code}): ${aapt2_c.output.trim_space()}'
		}
	}
	unaligned_apk := os.join_path(stage_dir, 'unaligned.apk')
	ver_code := android_version_code(c.version)
	aapt2_l := os.exec([
		tc.aapt2,
		'link',
		'-o',
		unaligned_apk,
		'-I',
		tc.android_jar,
		'--manifest',
		os.join_path(stage_dir, 'AndroidManifest.xml'),
		'--min-sdk-version',
		'${min_sdk}',
		'--target-sdk-version',
		'${target_sdk}',
		'--version-code',
		'${ver_code}',
		'--version-name',
		c.version,
		res_zip,
	])
	if aapt2_l.exit_code != 0 {
		return AndroidBuildError{
			message: 'aapt2 link failed (exit ${aapt2_l.exit_code}): ${aapt2_l.output.trim_space()}'
		}
	}

	// 5. Merge classes.dex, lib/<abi>/libvulpi_app.so, and assets/ into unaligned.apk.
	merge_android_apk_payloads(unaligned_apk, stage_dir, classes_dex)!
	if c.android_reproducible_foss {
		normalize_zip_timestamps(unaligned_apk)!
	}

	// 6. Align APK with zipalign -p 4.
	aligned_apk := os.join_path(stage_dir, 'aligned.apk')
	align_res := os.exec([tc.zipalign, '-f', '-p', '4', unaligned_apk, aligned_apk])
	if align_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'zipalign failed (exit ${align_res.exit_code}): ${align_res.output.trim_space()}'
		}
	}

	// 7. Sign APK using configured keystore, VULPI_ANDROID_KEYSTORE, or ephemeral debug keystore.
	prof := if release_mode { 'release' } else { 'dev' }
	final_apk := os.join_path(out_dir, c.android_apk_file_name(prof)!)
	if os.exists(final_apk) {
		os.rm(final_apk)!
	}
	sign_android_apk_with_config(c, tc, aligned_apk, final_apk, out_dir)!
	if !os.is_file(final_apk) || os.file_size(final_apk) == 0 {
		return AndroidBuildError{
			message: 'apksigner succeeded but produced no APK at ${final_apk}'
		}
	}
	return final_apk
}

// build_android_aab builds an Android App Bundle (`.aab`) when `bundletool` is
// installed on `PATH`, or fails closed with `AndroidBuildError`.
pub fn (c PackageConfig) build_android_aab(source_dir string, entry_target string, out_dir string, release_mode bool) !string {
	c.validate()!
	target_sdk := if c.mobile_target_sdk > 0 { c.mobile_target_sdk } else { 34 }
	tc := discover_android_toolchain(target_sdk)!
	if tc.bundletool == '' {
		return AndroidBuildError{
			message: 'bundletool not found on PATH; --format aab requires external bundletool (use --format apk for zero-extra-dep APK builds)'
		}
	}
	apk_path := c.build_android_apk(source_dir, entry_target, out_dir, release_mode)!
	stage_dir := os.join_path(out_dir, 'aab-stage')
	if os.exists(stage_dir) {
		os.rmdir_all(stage_dir)!
	}
	os.mkdir_all(stage_dir)!
	base_zip := os.join_path(stage_dir, 'base.zip')
	mut z_in := szip.open_with_limits(apk_path, .no_compression, .read_only, szip.untrusted_limits()) or {
		return AndroidBuildError{
			message: 'failed reading built APK for AAB conversion: ${err.msg()}'
		}
	}
	defer { z_in.close() }
	mut z_out := szip.open(base_zip, .default_compression, .write) or {
		return AndroidBuildError{
			message: 'failed creating AAB base module zip: ${err.msg()}'
		}
	}
	total := z_in.total() or { 0 }
	for i in 0 .. total {
		z_in.open_entry_by_index(i) or { continue }
		name := z_in.name()
		if name.starts_with('META-INF/') {
			z_in.close_entry()
			continue
		}
		target_name := if name == 'AndroidManifest.xml' {
			'manifest/AndroidManifest.xml'
		} else if name.ends_with('.dex') {
			'dex/${os.base(name)}'
		} else if name == 'resources.arsc' || name.starts_with('res/') || name.starts_with('lib/')
			|| name.starts_with('assets/') {
			name
		} else {
			'root/${name}'
		}
		if z_in.is_dir() or { false } {
			z_in.close_entry()
			continue
		}
		tmp_file := os.join_path(stage_dir, 'entry_${i}.bin')
		z_in.extract_entry(tmp_file) or {
			z_in.close_entry()
			continue
		}
		z_in.close_entry()
		z_out.open_entry(target_name) or {
			z_out.close()
			return AndroidBuildError{
				message: 'failed writing AAB entry ${target_name}: ${err.msg()}'
			}
		}
		z_out.create_entry(tmp_file) or {
			z_out.close()
			return AndroidBuildError{
				message: 'failed populating AAB entry ${target_name}: ${err.msg()}'
			}
		}
		z_out.close_entry()
		os.rm(tmp_file) or {}
	}
	z_out.close()
	aab_out := os.join_path(out_dir, c.android_aab_file_name()!)
	if os.exists(aab_out) {
		os.rm(aab_out)!
	}
	bt_res := os.exec([tc.bundletool, 'build-bundle', '--modules=${base_zip}', '--output=${aab_out}'])
	if bt_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'bundletool build-bundle failed (exit ${bt_res.exit_code}): ${bt_res.output.trim_space()}'
		}
	}
	return aab_out
}

fn merge_android_apk_payloads(unaligned_apk string, stage_dir string, classes_dex string) ! {
	mut zip := szip.open(unaligned_apk, .default_compression, .append) or {
		return AndroidBuildError{
			message: 'failed opening ${unaligned_apk} for payload merge: ${err.msg()}'
		}
	}
	// classes.dex
	zip.open_entry('classes.dex') or {
		zip.close()
		return AndroidBuildError{
			message: 'failed adding classes.dex to APK: ${err.msg()}'
		}
	}
	zip.create_entry(classes_dex) or {
		zip.close()
		return AndroidBuildError{
			message: 'failed writing classes.dex to APK: ${err.msg()}'
		}
	}
	zip.close_entry()

	// lib/<abi>/libvulpi_app.so
	lib_root := os.join_path(stage_dir, 'lib')
	if os.is_dir(lib_root) {
		mut lib_rels := []string{}
		collect_files_rel(lib_root, '', mut lib_rels) or {}
		lib_rels.sort()
		for rel in lib_rels {
			zip_path := 'lib/${rel}'
			src_abs := os.join_path(lib_root, rel)
			zip.open_entry(zip_path) or {
				zip.close()
				return AndroidBuildError{
					message: 'failed adding ${zip_path} to APK: ${err.msg()}'
				}
			}
			zip.create_entry(src_abs) or {
				zip.close()
				return AndroidBuildError{
					message: 'failed writing ${zip_path} to APK: ${err.msg()}'
				}
			}
			zip.close_entry()
		}
	}

	// assets/
	assets_root := os.join_path(stage_dir, 'assets')
	if os.is_dir(assets_root) {
		mut asset_rels := []string{}
		collect_files_rel(assets_root, '', mut asset_rels) or {}
		asset_rels.sort()
		for rel in asset_rels {
			zip_path := 'assets/${rel}'
			src_abs := os.join_path(assets_root, rel)
			zip.open_entry(zip_path) or {
				zip.close()
				return AndroidBuildError{
					message: 'failed adding ${zip_path} to APK: ${err.msg()}'
				}
			}
			zip.create_entry(src_abs) or {
				zip.close()
				return AndroidBuildError{
					message: 'failed writing ${zip_path} to APK: ${err.msg()}'
				}
			}
			zip.close_entry()
		}
	}

	zip.close()
}

fn sign_android_apk_with_config(c PackageConfig, tc AndroidToolchain, aligned_apk string, signed_apk string, out_dir string) ! {
	plan := c.validate_android_release_signing()!
	mut ks_path := plan.keystore_path
	mut ks_pass := os.getenv('VULPI_ANDROID_KEYSTORE_PASS').trim_space()
	mut key_alias := plan.key_alias
	mut key_pass := os.getenv('VULPI_ANDROID_KEY_PASS').trim_space()
	if ks_path == '' {
		ks_path = os.join_path(out_dir, 'debug.keystore')
		ks_pass = 'android'
		key_alias = 'androiddebugkey'
		key_pass = 'android'
		if !os.is_file(ks_path) {
			kt_res := os.exec([
				tc.keytool,
				'-genkeypair',
				'-v',
				'-keystore',
				ks_path,
				'-storepass',
				ks_pass,
				'-alias',
				key_alias,
				'-keypass',
				key_pass,
				'-keyalg',
				'RSA',
				'-keysize',
				'2048',
				'-validity',
				'10000',
				'-dname',
				'CN=Vulpi Debug,O=Vulpi,C=US',
			])
			if kt_res.exit_code != 0 {
				return AndroidBuildError{
					message: 'keytool failed creating debug keystore (exit ${kt_res.exit_code}): ${kt_res.output.trim_space()}'
				}
			}
		}
	} else {
		if !os.is_file(ks_path) {
			return AndroidBuildError{
				message: 'VULPI_ANDROID_KEYSTORE file not found: ${ks_path}'
			}
		}
		if ks_pass == '' {
			ks_pass = 'android'
		}
		if key_alias == '' {
			key_alias = 'androiddebugkey'
		}
		if key_pass == '' {
			key_pass = ks_pass
		}
	}

	sign_res := os.exec([
		tc.apksigner,
		'sign',
		'--ks',
		ks_path,
		'--ks-pass',
		'pass:${ks_pass}',
		'--ks-key-alias',
		key_alias,
		'--key-pass',
		'pass:${key_pass}',
		'--out',
		signed_apk,
		aligned_apk,
	])
	if sign_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'apksigner failed (exit ${sign_res.exit_code}): ${sign_res.output.trim_space()}'
		}
	}
}

fn collect_v_runtime_c_files(vexeroot string, is_android bool, include_mbedtls bool) []string {
	mut files := [
		os.join_path(vexeroot, 'thirdparty', 'libgc', 'gc.c'),
		os.join_path(vexeroot, 'vlib', 'builtin', 'gc_boehm_helpers.c'),
		os.join_path(vexeroot, 'vlib', 'builtin', 'segfault_handler_nix.c'),
		os.join_path(vexeroot, 'vlib', 'os', 'execute_capture_nix.c'),
		os.join_path(vexeroot, 'vlib', 'sync', 'thread_helper.c'),
	]
	if is_android {
		files << os.join_path(vexeroot, 'vlib', 'builtin', 'android_print.c')
	} else {
		files << os.join_path(vexeroot, 'vlib', 'os', 'posix_spawn_nix.c')
	}
	if include_mbedtls {
		mbed_dir := os.join_path(vexeroot, 'thirdparty', 'mbedtls', 'library')
		if os.is_dir(mbed_dir) {
			mut entries := os.ls(mbed_dir) or { []string{} }
			entries.sort()
			for e in entries {
				if e.ends_with('.c') {
					files << os.join_path(mbed_dir, e)
				}
			}
		}
		everest_dir := os.join_path(vexeroot, 'thirdparty', 'mbedtls', '3rdparty', 'everest',
			'library')
		for ev in ['everest.c', 'x25519.c', 'Hacl_Curve25519_joined.c'] {
			cand := os.join_path(everest_dir, ev)
			if os.is_file(cand) {
				files << cand
			}
		}
	}
	mut existing := []string{}
	for f in files {
		if os.is_file(f) {
			existing << f
		}
	}
	return existing
}

fn collect_files_with_ext(dir string, ext string, mut out []string) {
	mut entries := os.ls(dir) or { return }
	entries.sort()
	for e in entries {
		full := os.join_path(dir, e)
		if os.is_dir(full) {
			collect_files_with_ext(full, ext, mut out)
		} else if os.is_file(full) && e.ends_with(ext) {
			out << full
		}
	}
}

fn run_in_dir(dir string, args []string) os.Result {
	if args.len == 0 {
		return os.Result{
			exit_code: 2
			output:    'empty command'
		}
	}
	exe := if os.is_abs_path(args[0]) || args[0].contains('/') || args[0].contains('\\') {
		args[0]
	} else {
		os.find_abs_path_of_executable(args[0]) or { args[0] }
	}
	mut p := os.new_process(exe)
	p.set_args(args[1..])
	p.set_work_folder(dir)
	p.set_redirect_stdio_merged()
	p.run()
	if p.status == .aborted {
		msg := p.err
		p.close()
		return os.Result{
			exit_code: 1
			output:    msg
		}
	}
	out := p.stdout_slurp()
	p.wait()
	code := p.code
	p.close()
	return os.Result{
		exit_code: code
		output:    out
	}
}
