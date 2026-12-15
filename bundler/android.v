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
		trimmed := p.trim_space()
		if trimmed != '' && trimmed !in perms {
			perms << trimmed
		}
	}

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
	lines << '            android:configChanges="orientation|screenSize|keyboardHidden|smallestScreenSize|screenLayout"${orientation_attr}>'
	lines << '            <intent-filter>'
	lines << '                <action android:name="android.intent.action.MAIN" />'
	lines << '                <category android:name="android.intent.category.LAUNCHER" />'
	lines << '            </intent-filter>'
	lines << '        </activity>'
	lines << '    </application>'
	lines << '</manifest>'
	return lines.join('\n') + '\n'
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

// vulpi_activity_java returns `dev/vulpi/runtime/VulpiActivity.java` using the
// fixed `dev.vulpi.runtime` package so JNI symbol names remain independent of
// the application `bundle_id`.
pub fn vulpi_activity_java() string {
	return 'package dev.vulpi.runtime;

import android.app.Activity;
import android.os.Bundle;

public class VulpiActivity extends Activity {
    private VulpiBridge bridge;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        System.loadLibrary("vulpi_app");
        this.bridge = new VulpiBridge(this);
        VulpiBridge.nativeInit(this, this.bridge);
        VulpiBridge.nativeOnLifecycle(0);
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
        VulpiBridge.nativeOnLifecycle(5);
        if (this.bridge != null) {
            VulpiBridge.destroy(this.bridge.getNativeHandle());
        }
        super.onDestroy();
    }

    @Override
    public void onLowMemory() {
        super.onLowMemory();
        VulpiBridge.nativeOnLifecycle(6);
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

import android.app.Activity;
import android.graphics.Bitmap;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import java.io.ByteArrayInputStream;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

public class VulpiBridge {
    private static final Handler MAIN_HANDLER = new Handler(Looper.getMainLooper());
    private static final ConcurrentHashMap<Long, VulpiBridge> INSTANCES = new ConcurrentHashMap<>();
    private static volatile VulpiBridge primaryInstance;
    private final Activity activity;
    private volatile WebView webView;
    private volatile long nativeHandle = 0L;
    private volatile String currentUrl = "";
    private volatile String currentOrigin = "";
    private volatile String bridgeScript = "";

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
                target.webView = wv;
                target.activity.setContentView(wv);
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

	if c.resources_dir != '' {
		written << copy_resources_tree(source_dir, c.resources_dir, os.join_path(stage_dir, 'assets',
			'dist'), 'assets/dist')!
	}
	if c.resources.len > 0 {
		written << stage_resources(source_dir, c.resources, os.join_path(stage_dir, 'assets'),
			'assets', 'android', c.architecture)!
	}
	return written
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

	// 1. Emit Android C translation unit from V.
	c_out := os.join_path(stage_dir, 'vulpi_android.c')
	v_exe := os.find_abs_path_of_executable('v') or { 'v' }
	mut v_cmd := [v_exe, '-no-parallel', '-os', 'android']
	if release_mode {
		v_cmd << '-prod'
	}
	v_cmd << '-o'
	v_cmd << c_out
	v_cmd << if entry_target.trim_space() == '' { '.' } else { entry_target.trim_space() }
	v_res := run_in_dir(source_dir, v_cmd)
	if v_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'v -os android codegen failed (exit ${v_res.exit_code}): ${v_res.output.trim_space()}'
		}
	}
	c_text := os.read_file(c_out) or { '' }
	if c_text != '' && !c_text.contains('int android_print(') {
		os.write_file(c_out, 'int android_print(void *stream, const char *format, ...);\n' +
			c_text)!
	}
	needs_mbedtls := c_text.contains('mbedtls_')
	webview_dir := os.join_path(vulpi_root, 'webview')

	// 2. Compile libvulpi_app.so for each requested ABI.
	runtime_c_files := collect_v_runtime_c_files(vexeroot, true, needs_mbedtls)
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
	javac_res := os.exec([tc.javac, '-source', '11', '-target', '11', '-classpath', tc.android_jar,
		'-d', classes_dir, act_java, br_java])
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

	// 6. Align APK with zipalign -p 4.
	aligned_apk := os.join_path(stage_dir, 'aligned.apk')
	align_res := os.exec([tc.zipalign, '-f', '-p', '4', unaligned_apk, aligned_apk])
	if align_res.exit_code != 0 {
		return AndroidBuildError{
			message: 'zipalign failed (exit ${align_res.exit_code}): ${align_res.output.trim_space()}'
		}
	}

	// 7. Sign APK using VULPI_ANDROID_KEYSTORE or ephemeral debug keystore.
	prof := if release_mode { 'release' } else { 'dev' }
	final_apk := os.join_path(out_dir, c.android_apk_file_name(prof)!)
	if os.exists(final_apk) {
		os.rm(final_apk)!
	}
	sign_android_apk(tc, aligned_apk, final_apk, out_dir)!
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
	mut z_in := szip.open(apk_path, .no_compression, .read_only) or {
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

fn sign_android_apk(tc AndroidToolchain, aligned_apk string, signed_apk string, out_dir string) ! {
	env_ks := os.getenv('VULPI_ANDROID_KEYSTORE').trim_space()
	mut ks_path := env_ks
	mut ks_pass := os.getenv('VULPI_ANDROID_KEYSTORE_PASS').trim_space()
	mut key_alias := os.getenv('VULPI_ANDROID_KEY_ALIAS').trim_space()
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
