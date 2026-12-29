// Windows WebView2 shim for vulpi.webview (C++).
//
// The only C++ file in the repo (ADR 0007). All COM/WebView2/Win32
// code lives here; V sees only the flat extern "C" vulpi_wv2_* ABI in
// webview_windows_shim.h. COM callback objects are hand-refcounted
// (no WRL dependency, so mingw gcc works).
#include "webview_windows_shim.h"

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif

#include <windows.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlwapi.h>
#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <cwchar>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "WebView2.h"

namespace {

constexpr UINT WM_VULPI_DISPATCH = WM_APP + 101;
constexpr UINT WM_VULPI_SCHEME_FINISH = WM_APP + 102;
const wchar_t kWindowClass[] = L"VulpiWebView2Window";
const wchar_t kDispatchClass[] = L"VulpiWebView2DispatchWindow";

std::atomic<int> g_wv2_open_windows{0};
std::atomic<HWND> g_dispatch_hwnd{nullptr};
std::mutex g_wv2_handles_mu;
std::vector<struct VulpiWv2Handle *> g_wv2_live_handles;

std::wstring utf8_to_utf16(const char *text) {
    if (text == nullptr) return std::wstring();
    int len = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (len <= 1) return std::wstring();
    std::wstring out(static_cast<size_t>(len - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, &out[0], len);
    return out;
}

std::string utf16_to_utf8(const wchar_t *text) {
    if (text == nullptr) return std::string();
    int len = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (len <= 1) return std::string();
    std::string out(static_cast<size_t>(len - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, -1, &out[0], len, nullptr, nullptr);
    return out;
}

LPWSTR dup_cotask_wstr(const std::wstring &src) {
    size_t bytes = (src.size() + 1) * sizeof(wchar_t);
    auto *out = static_cast<LPWSTR>(CoTaskMemAlloc(bytes));
    if (out != nullptr) {
        std::copy(src.begin(), src.end(), out);
        out[src.size()] = L'\0';
    }
    return out;
}

std::vector<std::string> split_csv_lower(const char *csv) {
    std::vector<std::string> out;
    if (csv == nullptr || csv[0] == '\0') {
        out.push_back("vulpi");
        return out;
    }
    std::string cur;
    for (const char *p = csv;; ++p) {
        char ch = *p;
        if (ch == ',' || ch == '\0') {
            std::string trimmed;
            for (char c : cur) {
                if (!std::isspace(static_cast<unsigned char>(c))) {
                    trimmed.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
                }
            }
            if (!trimmed.empty() && std::find(out.begin(), out.end(), trimmed) == out.end()) {
                out.push_back(trimmed);
            }
            cur.clear();
            if (ch == '\0') break;
        } else {
            cur.push_back(ch);
        }
    }
    if (std::find(out.begin(), out.end(), "vulpi") == out.end()) {
        out.insert(out.begin(), "vulpi");
    }
    return out;
}

UINT get_hwnd_dpi(HWND hwnd) {
    if (hwnd == nullptr) return 96;
    using GetDpiForWindowFn = UINT(WINAPI *)(HWND);
    static auto fn = reinterpret_cast<GetDpiForWindowFn>(
        GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
    if (fn != nullptr) {
        UINT dpi = fn(hwnd);
        if (dpi > 0) return dpi;
    }
    HDC hdc = GetDC(hwnd);
    UINT dpi = 96;
    if (hdc != nullptr) {
        int px = GetDeviceCaps(hdc, LOGPIXELSX);
        if (px > 0) dpi = static_cast<UINT>(px);
        ReleaseDC(hwnd, hdc);
    }
    return dpi;
}

UINT get_hmonitor_dpi(HMONITOR mon) {
    if (mon == nullptr) return 96;
    using GetDpiForMonitorFn = HRESULT(WINAPI *)(HMONITOR, int, UINT *, UINT *);
    static HMODULE shcore = LoadLibraryW(L"Shcore.dll");
    static auto fn = shcore != nullptr
        ? reinterpret_cast<GetDpiForMonitorFn>(GetProcAddress(shcore, "GetDpiForMonitor"))
        : nullptr;
    if (fn != nullptr) {
        UINT dx = 96, dy = 96;
        if (SUCCEEDED(fn(mon, 0 /* MDT_EFFECTIVE_DPI */, &dx, &dy)) && dx > 0) {
            return dx;
        }
    }
    return 96;
}

std::wstring sanitize_app_id(const char *app_id) {
    std::string raw = (app_id != nullptr && app_id[0] != '\0') ? app_id : "vulpi";
    std::string clean;
    for (char ch : raw) {
        if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
            (ch >= '0' && ch <= '9') || ch == '.' || ch == '-' || ch == '_') {
            clean.push_back(ch);
        } else {
            clean.push_back('_');
        }
    }
    if (clean.empty()) clean = "vulpi";
    return utf8_to_utf16(clean.c_str());
}

std::wstring resolve_user_data_folder(const char *user_data_folder, const char *app_id) {
    if (user_data_folder != nullptr && user_data_folder[0] != '\0') {
        return utf8_to_utf16(user_data_folder);
    }
    wchar_t local_app_data[MAX_PATH] = {};
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local_app_data, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        return std::wstring(local_app_data) + L"\\" + sanitize_app_id(app_id) + L"\\WebView2";
    }
    return std::wstring();
}

// --- Bounded Win32 File IStream for O(1)-memory ranged media streaming ---

class VulpiFileIStream final : public IStream {
    std::atomic<long> ref_{1};
    HANDLE file_ = INVALID_HANDLE_VALUE;
    uint64_t range_start_ = 0;
    uint64_t length_ = 0;
    uint64_t pos_ = 0;

    explicit VulpiFileIStream(HANDLE h, uint64_t start, uint64_t len)
        : file_(h), range_start_(start), length_(len) {}
    ~VulpiFileIStream() {
        if (file_ != INVALID_HANDLE_VALUE) {
            CloseHandle(file_);
            file_ = INVALID_HANDLE_VALUE;
        }
    }

public:
    static IStream *open(const wchar_t *path, uint64_t start, uint64_t end, bool has_end) {
        HANDLE h = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
            nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (h == INVALID_HANDLE_VALUE) return nullptr;
        LARGE_INTEGER fsize{};
        if (!GetFileSizeEx(h, &fsize) || fsize.QuadPart < 0) {
            CloseHandle(h);
            return nullptr;
        }
        uint64_t total = static_cast<uint64_t>(fsize.QuadPart);
        if (start >= total) {
            CloseHandle(h);
            return new VulpiFileIStream(INVALID_HANDLE_VALUE, 0, 0);
        }
        uint64_t eff_end = has_end ? (std::min)(end, total - 1) : (total > 0 ? total - 1 : 0);
        uint64_t len = (eff_end >= start) ? (eff_end - start + 1) : 0;
        LARGE_INTEGER off{};
        off.QuadPart = static_cast<LONGLONG>(start);
        if (len > 0 && !SetFilePointerEx(h, off, nullptr, FILE_BEGIN)) {
            CloseHandle(h);
            return nullptr;
        }
        return new VulpiFileIStream(h, start, len);
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ISequentialStream) ||
            IsEqualGUID(riid, IID_IStream)) {
            *ppv = static_cast<IStream *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref_); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref_;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }

    HRESULT STDMETHODCALLTYPE Read(void *pv, ULONG cb, ULONG *pcbRead) override {
        if (pcbRead != nullptr) *pcbRead = 0;
        if (pv == nullptr) return STG_E_INVALIDPOINTER;
        if (file_ == INVALID_HANDLE_VALUE || pos_ >= length_ || cb == 0) return S_FALSE;
        uint64_t rem = length_ - pos_;
        DWORD to_read = static_cast<DWORD>((std::min)(static_cast<uint64_t>(cb), rem));
        DWORD read_now = 0;
        if (!ReadFile(file_, pv, to_read, &read_now, nullptr)) {
            return HRESULT_FROM_WIN32(GetLastError());
        }
        pos_ += read_now;
        if (pcbRead != nullptr) *pcbRead = read_now;
        return read_now < cb ? S_FALSE : S_OK;
    }

    HRESULT STDMETHODCALLTYPE Write(const void *, ULONG, ULONG *) override { return STG_E_ACCESSDENIED; }

    HRESULT STDMETHODCALLTYPE Seek(LARGE_INTEGER dlibMove, DWORD dwOrigin,
        ULARGE_INTEGER *plibNewPosition) override {
        int64_t base = 0;
        switch (dwOrigin) {
            case STREAM_SEEK_SET: base = 0; break;
            case STREAM_SEEK_CUR: base = static_cast<int64_t>(pos_); break;
            case STREAM_SEEK_END: base = static_cast<int64_t>(length_); break;
            default: return STG_E_INVALIDFUNCTION;
        }
        int64_t next = base + dlibMove.QuadPart;
        if (next < 0) return STG_E_INVALIDFUNCTION;
        uint64_t clamped = (std::min)(static_cast<uint64_t>(next), length_);
        if (file_ != INVALID_HANDLE_VALUE) {
            LARGE_INTEGER off{};
            off.QuadPart = static_cast<LONGLONG>(range_start_ + clamped);
            if (!SetFilePointerEx(file_, off, nullptr, FILE_BEGIN)) {
                return HRESULT_FROM_WIN32(GetLastError());
            }
        }
        pos_ = clamped;
        if (plibNewPosition != nullptr) plibNewPosition->QuadPart = pos_;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE SetSize(ULARGE_INTEGER) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE CopyTo(IStream *, ULARGE_INTEGER, ULARGE_INTEGER *, ULARGE_INTEGER *) override {
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE Commit(DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Revert() override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE LockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE UnlockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Stat(STATSTG *pstatstg, DWORD grfStatFlag) override {
        (void)grfStatFlag;
        if (pstatstg == nullptr) return STG_E_INVALIDPOINTER;
        std::memset(pstatstg, 0, sizeof(*pstatstg));
        pstatstg->type = STGTY_STREAM;
        pstatstg->cbSize.QuadPart = length_;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Clone(IStream **) override { return E_NOTIMPL; }
};

// --- COM CustomSchemeRegistration & EnvironmentOptions4 (no WRL needed) ---

class VulpiCustomSchemeReg final : public ICoreWebView2CustomSchemeRegistration {
    std::atomic<long> ref_{1};
    std::wstring scheme_;
    BOOL treat_as_secure_ = TRUE;
    BOOL has_authority_ = TRUE;
    std::vector<std::wstring> origins_{};

public:
    explicit VulpiCustomSchemeReg(std::wstring name) : scheme_(std::move(name)) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) ||
            IsEqualGUID(riid, IID_ICoreWebView2CustomSchemeRegistration)) {
            *ppv = static_cast<ICoreWebView2CustomSchemeRegistration *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref_); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref_;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE get_SchemeName(LPWSTR *schemeName) override {
        if (schemeName == nullptr) return E_POINTER;
        *schemeName = dup_cotask_wstr(scheme_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_TreatAsSecure(BOOL *treatAsSecure) override {
        if (treatAsSecure == nullptr) return E_POINTER;
        *treatAsSecure = treat_as_secure_;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_TreatAsSecure(BOOL treatAsSecure) override {
        treat_as_secure_ = treatAsSecure;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetAllowedOrigins(UINT32 *allowedOriginsCount,
        LPWSTR **allowedOrigins) override {
        if (allowedOriginsCount == nullptr || allowedOrigins == nullptr) return E_POINTER;
        *allowedOriginsCount = static_cast<UINT32>(origins_.size());
        if (origins_.empty()) {
            *allowedOrigins = nullptr;
            return S_OK;
        }
        auto *arr = static_cast<LPWSTR *>(CoTaskMemAlloc(origins_.size() * sizeof(LPWSTR)));
        for (size_t i = 0; i < origins_.size(); ++i) {
            arr[i] = dup_cotask_wstr(origins_[i]);
        }
        *allowedOrigins = arr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetAllowedOrigins(UINT32 allowedOriginsCount,
        LPCWSTR *allowedOrigins) override {
        origins_.clear();
        for (UINT32 i = 0; i < allowedOriginsCount; ++i) {
            if (allowedOrigins[i] != nullptr) origins_.emplace_back(allowedOrigins[i]);
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HasAuthorityComponent(BOOL *hasAuthorityComponent) override {
        if (hasAuthorityComponent == nullptr) return E_POINTER;
        *hasAuthorityComponent = has_authority_;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_HasAuthorityComponent(BOOL hasAuthorityComponent) override {
        has_authority_ = hasAuthorityComponent;
        return S_OK;
    }
};

class VulpiEnvOptions final : public ICoreWebView2EnvironmentOptions,
                              public ICoreWebView2EnvironmentOptions4 {
    std::atomic<long> ref_{1};
    std::wstring extra_args_;
    std::wstring language_;
    std::wstring target_ver_;
    BOOL allow_sso_ = FALSE;
    std::vector<ICoreWebView2CustomSchemeRegistration *> schemes_;

public:
    ~VulpiEnvOptions() {
        for (auto *s : schemes_) {
            if (s != nullptr) s->Release();
        }
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) ||
            IsEqualGUID(riid, IID_ICoreWebView2EnvironmentOptions)) {
            *ppv = static_cast<ICoreWebView2EnvironmentOptions *>(this);
            AddRef();
            return S_OK;
        }
        if (IsEqualGUID(riid, IID_ICoreWebView2EnvironmentOptions4)) {
            *ppv = static_cast<ICoreWebView2EnvironmentOptions4 *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref_); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref_;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }

    HRESULT STDMETHODCALLTYPE get_AdditionalBrowserArguments(LPWSTR *value) override {
        if (value == nullptr) return E_POINTER;
        *value = extra_args_.empty() ? nullptr : dup_cotask_wstr(extra_args_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_AdditionalBrowserArguments(LPCWSTR value) override {
        extra_args_ = value != nullptr ? value : L"";
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_Language(LPWSTR *value) override {
        if (value == nullptr) return E_POINTER;
        *value = language_.empty() ? nullptr : dup_cotask_wstr(language_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_Language(LPCWSTR value) override {
        language_ = value != nullptr ? value : L"";
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_TargetCompatibleBrowserVersion(LPWSTR *value) override {
        if (value == nullptr) return E_POINTER;
        *value = target_ver_.empty() ? nullptr : dup_cotask_wstr(target_ver_);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_TargetCompatibleBrowserVersion(LPCWSTR value) override {
        target_ver_ = value != nullptr ? value : L"";
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_AllowSingleSignOnUsingOSPrimaryAccount(BOOL *allow) override {
        if (allow == nullptr) return E_POINTER;
        *allow = allow_sso_;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE put_AllowSingleSignOnUsingOSPrimaryAccount(BOOL allow) override {
        allow_sso_ = allow;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetCustomSchemeRegistrations(UINT32 *count,
        ICoreWebView2CustomSchemeRegistration ***schemeRegistrations) override {
        if (count == nullptr || schemeRegistrations == nullptr) return E_POINTER;
        *count = static_cast<UINT32>(schemes_.size());
        if (schemes_.empty()) {
            *schemeRegistrations = nullptr;
            return S_OK;
        }
        auto *arr = static_cast<ICoreWebView2CustomSchemeRegistration **>(
            CoTaskMemAlloc(schemes_.size() * sizeof(ICoreWebView2CustomSchemeRegistration *)));
        for (size_t i = 0; i < schemes_.size(); ++i) {
            arr[i] = schemes_[i];
            if (arr[i] != nullptr) arr[i]->AddRef();
        }
        *schemeRegistrations = arr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetCustomSchemeRegistrations(UINT32 count,
        ICoreWebView2CustomSchemeRegistration **schemeRegistrations) override {
        for (auto *s : schemes_) {
            if (s != nullptr) s->Release();
        }
        schemes_.clear();
        for (UINT32 i = 0; i < count; ++i) {
            if (schemeRegistrations[i] != nullptr) {
                schemeRegistrations[i]->AddRef();
                schemes_.push_back(schemeRegistrations[i]);
            }
        }
        return S_OK;
    }
};

struct VulpiWv2Handle {
    HWND hwnd = nullptr;
    ICoreWebView2Environment *env = nullptr;
    ICoreWebView2Controller *controller = nullptr;
    ICoreWebView2 *webview = nullptr;
    VulpiWv2MessageCallback callback = nullptr;
    VulpiWv2OversizeCallback oversize_cb = nullptr;
    VulpiWv2BodyLimitCallback body_limit_cb = nullptr;
    VulpiWv2SchemeCallback scheme_cb = nullptr;
    VulpiWv2NavCallback nav_cb = nullptr;
    VulpiWv2PageLoadCallback page_load_cb = nullptr;
    VulpiWv2LoadFailedCallback load_failed_cb = nullptr;
    VulpiWv2ProcessTermCallback process_term_cb = nullptr;
    VulpiWv2CloseCallback close_cb = nullptr;
    VulpiWv2RuleCallback rule_cb = nullptr;
    VulpiWv2GeometryCallback geo_cb = nullptr;
    VulpiWv2DndCallback dnd_cb = nullptr;
    void *ctx = nullptr;
    DWORD ui_tid = 0;
    std::vector<HWND> dnd_hwnds;
    std::vector<struct VulpiWv2DropTarget *> dnd_targets;
    std::wstring bridge_script;
    std::vector<std::string> custom_schemes;
    std::vector<std::string> menu_scripts;
    std::vector<int> menu_roles;
    std::vector<int> menu_emit_event_only;
    std::vector<std::string> menu_about;
    std::vector<std::string> menu_ids;
    std::vector<int> menu_is_check;
    std::vector<int> menu_checked;
    std::vector<int> menu_kinds;
    std::vector<int> menu_enabled;
    std::vector<std::string> menu_labels;
    std::vector<std::string> menu_accels;
    std::vector<int> menu_accel_modes;
    std::vector<HMENU> menu_parents;
    std::vector<UINT> menu_positions;
    HACCEL menu_accel = nullptr;
    HMENU pending_popup = nullptr;
    std::vector<std::string> popup_scripts;
    std::vector<int> popup_roles;
    std::vector<int> popup_emit_event_only;
    std::vector<std::string> popup_about;
    std::vector<std::string> popup_ids;
    std::vector<int> popup_is_check;
    std::vector<int> popup_checked;
    int popup_has_pos = 0;
    double popup_x = 0.0;
    double popup_y = 0.0;
    std::string popup_closed_script;
    VulpiMenuCheckToggleFn check_toggle_fn = nullptr;
    void *check_toggle_ctx = nullptr;
    std::string menu_closed_script;
    HICON icon_big = nullptr;
    HICON icon_small = nullptr;
    int min_width = 0;
    int min_height = 0;
    int max_width = 0;
    int max_height = 0;
    int resizable = 1;
    int decorations = 1;
    int custom_titlebar = 0;
    int transparent = 0;
    int always_on_top = 0;
    int always_on_bottom = 0;
    int closable = 1;
    VulpiWv2FocusCallback focus_cb = nullptr;
    VulpiWv2ScaleCallback scale_cb = nullptr;
    VulpiWv2ThemeCallback theme_cb = nullptr;
    VulpiWv2DestroyedCallback destroyed_cb = nullptr;
    VulpiWv2DownloadDecideCallback dl_decide_cb = nullptr;
    VulpiWv2DownloadProgressCallback dl_progress_cb = nullptr;
    VulpiWv2DownloadFinishedCallback dl_finished_cb = nullptr;
    double initial_zoom = 0.0;
    int zoom_hotkeys_enabled = 1;
    int incognito = 0;
    std::string user_agent;
    std::string data_store_identifier;
    int has_bg_color = 0;
    int bg_r = 255;
    int bg_g = 255;
    int bg_b = 255;
    int bg_a = 255;
    int theme_override = 0;
    int last_theme_dark = 0;
    int cursor_hidden = 0;
    int cursor_grabbed = 0;
    HCURSOR custom_cursor = nullptr;
    HICON overlay_icon = nullptr;
    void *taskbar_list = nullptr;
    int minimizable = 1;
    int maximizable = 1;
    int drag_drop_enabled = 1;
    int autoplay = 0;
    int element_fullscreen = 1;
    int debug_flag = 0;
    int allow_devtools_release = 0;
    int devtools_shortcut_enabled = 0;
    int show_fallback_timeout_ms = 0;
    int visible_flag = 1;
    int exit_on_last = 1;
    int automation_flag = 0;
    int disable_webrtc = 0;
    int rules_active = 0;
    int max_payload_bytes = 1024 * 1024;
    bool closed = false;
    bool counted_closed = false;
    bool create_done = false;
    bool is_fullscreen = false;
    bool element_fullscreen_active = false;
    LONG_PTR saved_style = 0;
    WINDOWPLACEMENT saved_placement{};
    HRESULT create_hr = S_OK;
    NOTIFYICONDATAW tray{};
    bool tray_active = false;
    bool tray_mode = false;
    bool tray_close_to_tray = true;
    bool tray_owns_icon = false;
    UINT taskbar_created = 0;
    UINT_PTR tray_timer = 0;
    struct TrayItem {
        std::string id;
        std::string label;
        int kind = 0;
        bool enabled = true;
    };
    std::vector<TrayItem> tray_items;
    VulpiTrayActionCb tray_action_cb = nullptr;
    void *tray_action_ctx = nullptr;
};

struct VulpiWv2SchemeRequestCtx {
    ICoreWebView2Environment *env = nullptr;
    ICoreWebView2WebResourceRequestedEventArgs *args = nullptr;
    ICoreWebView2Deferral *deferral = nullptr;
    DWORD ui_tid = 0;
    int resource_ctx = 0;
    bool body_too_large = false;
    bool body_read_error = false;
    std::vector<std::pair<std::string, std::string>> headers;
    std::vector<unsigned char> body;
};

struct VulpiWv2SchemeFinishPacket {
    VulpiWv2SchemeRequestCtx *req_ctx = nullptr;
    int status = 200;
    std::string reason;
    std::string mime_type;
    std::string headers_block;
    std::string file_path;
    unsigned long long range_start = 0;
    unsigned long long range_end = 0;
    int is_partial = 0;
    std::vector<unsigned char> body;
};

bool is_registered_custom_scheme(const VulpiWv2Handle *h, const std::string &uri) {
    auto pos = uri.find("://");
    if (pos == std::string::npos || pos == 0) return false;
    std::string scheme = uri.substr(0, pos);
    for (char &c : scheme) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    if (h == nullptr) return scheme == "vulpi";
    for (const auto &s : h->custom_schemes) {
        if (s == scheme) return true;
    }
    return false;
}

const char *resource_ctx_name(COREWEBVIEW2_WEB_RESOURCE_CONTEXT ctx) {
    switch (ctx) {
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT: return "document";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_STYLESHEET: return "style-sheet";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_IMAGE: return "image";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_MEDIA: return "media";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FONT: return "font";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_SCRIPT: return "script";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_XML_HTTP_REQUEST: return "raw";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_FETCH: return "raw";
        case COREWEBVIEW2_WEB_RESOURCE_CONTEXT_WEBSOCKET: return "raw";
        default: return "other";
    }
}

void vulpi_wv2_maybe_quit(VulpiWv2Handle *handle) {
    if (handle == nullptr || handle->counted_closed) return;
    handle->counted_closed = true;
    int prev = g_wv2_open_windows.fetch_sub(1);
    int remaining = prev - 1;
    if (remaining <= 0) {
        g_wv2_open_windows.store(0);
        if (handle->exit_on_last != 0) {
            PostQuitMessage(0);
        }
    }
}

VulpiWv2Handle *handle_from_hwnd(HWND hwnd) {
    return reinterpret_cast<VulpiWv2Handle *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
}

void update_bounds(VulpiWv2Handle *handle) {
    if (handle == nullptr || handle->controller == nullptr || handle->hwnd == nullptr) return;
    RECT rect{};
    if (GetClientRect(handle->hwnd, &rect)) {
        handle->controller->put_Bounds(rect);
    }
}

// Menu ids are one-based indices into the corresponding script array.
// All captions and scripts are copied before returning across the C ABI.
constexpr UINT kPopupMessage = WM_APP + 1;

std::wstring literal_menu_label(const char *label, const char *accel) {
    std::wstring wide = utf8_to_utf16(label);
    std::wstring escaped;
    for (wchar_t ch : wide) {
        if (ch == L'&') escaped += L'&';
        escaped += ch;
    }
    if (accel != nullptr && accel[0] != '\0') {
        std::string a(accel);
        std::string disp;
        size_t pos = 0;
        while (pos < a.size()) {
            size_t next = a.find('+', pos);
            std::string tok = (next == std::string::npos) ? a.substr(pos) : a.substr(pos, next - pos);
            if (tok == "CmdOrCtrl") disp += "Ctrl";
            else disp += tok;
            if (next != std::string::npos) disp += "+";
            else break;
            pos = next + 1;
        }
        escaped += L"\t" + utf8_to_utf16(disp.c_str());
    }
    return escaped;
}

bool parse_win32_accel(const char *canon, UINT id, ACCEL *out_accel) {
    if (canon == nullptr || canon[0] == '\0' || out_accel == nullptr) return false;
    BYTE fvirt = FVIRTKEY;
    std::string s(canon);
    std::vector<std::string> parts;
    size_t pos = 0;
    while (pos <= s.size()) {
        size_t next = s.find('+', pos);
        if (next == std::string::npos) {
            parts.push_back(s.substr(pos));
            break;
        }
        parts.push_back(s.substr(pos, next - pos));
        pos = next + 1;
    }
    if (parts.empty()) return false;
    for (size_t i = 0; i + 1 < parts.size(); ++i) {
        std::string m = parts[i];
        for (char &c : m) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        if (m == "cmdorctrl" || m == "ctrl") fvirt |= FCONTROL;
        else if (m == "alt") fvirt |= FALT;
        else if (m == "shift") fvirt |= FSHIFT;
    }
    std::string k = parts.back();
    std::string kl = k;
    for (char &c : kl) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    WORD vk = 0;
    if (k.size() == 1) {
        unsigned char ch = static_cast<unsigned char>(k[0]);
        if (ch >= 'a' && ch <= 'z') vk = static_cast<WORD>(ch - 32);
        else if ((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) vk = ch;
        else if (ch == ',') vk = VK_OEM_COMMA;
        else if (ch == '.') vk = VK_OEM_PERIOD;
        else if (ch == '/') vk = VK_OEM_2;
        else if (ch == '-') vk = VK_OEM_MINUS;
        else if (ch == '=') vk = VK_OEM_PLUS;
        else if (ch == ';') vk = VK_OEM_1;
        else if (ch == '\'') vk = VK_OEM_7;
        else if (ch == '[') vk = VK_OEM_4;
        else if (ch == ']') vk = VK_OEM_6;
        else if (ch == '\\') vk = VK_OEM_5;
        else if (ch == '`') vk = VK_OEM_3;
    } else if (kl == "space") vk = VK_SPACE;
    else if (kl == "return") vk = VK_RETURN;
    else if (kl == "tab") vk = VK_TAB;
    else if (kl == "escape") vk = VK_ESCAPE;
    else if (kl == "backspace") vk = VK_BACK;
    else if (kl == "plus") vk = VK_OEM_PLUS;
    else if (kl == "insert") vk = VK_INSERT;
    else if (kl == "printscreen") vk = VK_SNAPSHOT;
    else if (kl == "delete") vk = VK_DELETE;
    else if (kl == "up") vk = VK_UP;
    else if (kl == "down") vk = VK_DOWN;
    else if (kl == "left") vk = VK_LEFT;
    else if (kl == "right") vk = VK_RIGHT;
    else if (kl == "home") vk = VK_HOME;
    else if (kl == "end") vk = VK_END;
    else if (kl == "pageup") vk = VK_PRIOR;
    else if (kl == "pagedown") vk = VK_NEXT;
    else if (kl.size() >= 2 && kl[0] == 'f') {
        int fn = static_cast<int>(std::strtol(kl.c_str() + 1, nullptr, 10));
        if (fn >= 1 && fn <= 24) vk = static_cast<WORD>(VK_F1 + fn - 1);
    }
    if (vk == 0) return false;
    out_accel->fVirt = fvirt;
    out_accel->key = vk;
    out_accel->cmd = static_cast<WORD>(id);
    return true;
}

std::string build_about_text(const VulpiMenuEntry &entry) {
    std::string out;
    if (entry.about_app_name != nullptr && entry.about_app_name[0] != '\0') {
        out += entry.about_app_name;
    }
    if (entry.about_version != nullptr && entry.about_version[0] != '\0') {
        if (!out.empty()) out += " ";
        out += entry.about_version;
    }
    if (entry.about_copyright != nullptr && entry.about_copyright[0] != '\0') {
        if (!out.empty()) out += "\n";
        out += entry.about_copyright;
    }
    if (entry.about_website_label != nullptr && entry.about_website_label[0] != '\0') {
        if (!out.empty()) out += "\n";
        out += entry.about_website_label;
        if (entry.about_website != nullptr && entry.about_website[0] != '\0') {
            out += ": ";
            out += entry.about_website;
        }
    } else if (entry.about_website != nullptr && entry.about_website[0] != '\0') {
        if (!out.empty()) out += "\n";
        out += entry.about_website;
    }
    return out.empty() ? std::string("About") : out;
}

static VulpiMenuActionFn g_vulpi_wv2_menu_action_cb = nullptr;

extern "C" void vulpi_wv2_menu_set_action_cb(void *cb) {
    g_vulpi_wv2_menu_action_cb = reinterpret_cast<VulpiMenuActionFn>(cb);
}

static const char *default_win32_role_accel(int role) {
    switch (role) {
        case 3: return "Ctrl+X";
        case 4: return "Ctrl+C";
        case 5: return "Ctrl+V";
        case 6: return "Ctrl+A";
        case 11: return "Alt+F4";
        case 14: return "Ctrl+Z";
        case 15: return "Ctrl+Y";
        default: return nullptr;
    }
}

HMENU build_native_menu(const VulpiMenuEntry *entries, int count,
    bool application, std::vector<std::string> &scripts,
    std::vector<int> &roles, std::vector<int> &emit_events,
    std::vector<std::string> &about_texts,
    std::vector<std::string> &ids, std::vector<int> &is_checks,
    std::vector<int> &checkeds, std::vector<ACCEL> &accels,
    std::vector<int> *out_kinds = nullptr,
    std::vector<int> *out_enabled = nullptr,
    std::vector<std::string> *out_labels = nullptr,
    std::vector<std::string> *out_accels = nullptr,
    std::vector<HMENU> *out_parents = nullptr,
    std::vector<UINT> *out_positions = nullptr,
    std::vector<int> *out_accel_modes = nullptr) {
    HMENU root = application ? CreateMenu() : CreatePopupMenu();
    if (root == nullptr) return nullptr;
    std::vector<HMENU> parents(static_cast<size_t>(count), nullptr);
    scripts.resize(static_cast<size_t>(count));
    roles.assign(static_cast<size_t>(count), 0);
    emit_events.assign(static_cast<size_t>(count), 0);
    about_texts.resize(static_cast<size_t>(count));
    ids.resize(static_cast<size_t>(count));
    is_checks.assign(static_cast<size_t>(count), 0);
    checkeds.assign(static_cast<size_t>(count), 0);
    if (out_kinds) out_kinds->assign(static_cast<size_t>(count), 0);
    if (out_enabled) out_enabled->assign(static_cast<size_t>(count), 0);
    if (out_labels) out_labels->resize(static_cast<size_t>(count));
    if (out_accels) out_accels->resize(static_cast<size_t>(count));
    if (out_parents) out_parents->assign(static_cast<size_t>(count), nullptr);
    if (out_positions) out_positions->assign(static_cast<size_t>(count), 0);
    if (out_accel_modes) out_accel_modes->assign(static_cast<size_t>(count), 0);
    for (int i = 0; i < count; ++i) {
        const VulpiMenuEntry &entry = entries[i];
        HMENU parent = entry.parent < 0 ? root : parents[entry.parent];
        if (!entry.visible) {
            continue;
        }
        UINT flags = entry.enabled ? MF_ENABLED : MF_GRAYED;
        if (entry.is_check && entry.checked) flags |= MF_CHECKED;
        BOOL ok = FALSE;
        int pos_before = GetMenuItemCount(parent);
        if (entry.kind == 2 || entry.role == 1) {
            ok = AppendMenuW(parent, MF_SEPARATOR, 0, nullptr);
        } else {
            const char *display_accel = nullptr;
            if (entry.kind == 0 && entry.accelerator_mode != 1) {
                if (entry.accelerator != nullptr && entry.accelerator[0] != '\0') {
                    display_accel = entry.accelerator;
                } else if (entry.accelerator_mode == 2 && application) {
                    display_accel = default_win32_role_accel(entry.role);
                }
            }
            std::wstring label = literal_menu_label(entry.label, display_accel);
            if (entry.kind == 1) {
                HMENU child = CreatePopupMenu();
                if (child != nullptr) {
                    ok = AppendMenuW(parent, flags | MF_POPUP,
                        reinterpret_cast<UINT_PTR>(child), label.c_str());
                    if (ok) {
                        parents[i] = child;
                        if (entry.id != nullptr) ids[i] = entry.id;
                        if (out_kinds) (*out_kinds)[i] = entry.kind;
                        if (out_enabled) (*out_enabled)[i] = entry.enabled ? 1 : 0;
                        if (out_labels && entry.label != nullptr) (*out_labels)[i] = entry.label;
                        if (out_parents) (*out_parents)[i] = parent;
                        if (out_positions && pos_before >= 0) (*out_positions)[i] = static_cast<UINT>(pos_before);
                    } else {
                        DestroyMenu(child);
                    }
                }
            } else {
                ok = AppendMenuW(parent, flags | MF_STRING,
                    static_cast<UINT_PTR>(i + 1), label.c_str());
                if (ok) {
                    if (entry.script != nullptr) scripts[i] = entry.script;
                    if (entry.id != nullptr) ids[i] = entry.id;
                    roles[i] = entry.role;
                    emit_events[i] = entry.emit_event_only;
                    is_checks[i] = entry.is_check;
                    checkeds[i] = entry.checked;
                    if (entry.role == 2) about_texts[i] = build_about_text(entry);
                    if (out_kinds) (*out_kinds)[i] = entry.kind;
                    if (out_enabled) (*out_enabled)[i] = entry.enabled ? 1 : 0;
                    if (out_labels && entry.label != nullptr) (*out_labels)[i] = entry.label;
                    if (out_accels && display_accel != nullptr) (*out_accels)[i] = display_accel;
                    if (out_parents) (*out_parents)[i] = parent;
                    if (out_positions && pos_before >= 0) (*out_positions)[i] = static_cast<UINT>(pos_before);
                    if (out_accel_modes) (*out_accel_modes)[i] = entry.accelerator_mode;
                    ACCEL ac{};
                    if (entry.accelerator_mode == 0 && entry.enabled &&
                        parse_win32_accel(entry.accelerator, static_cast<UINT>(i + 1), &ac)) {
                        accels.push_back(ac);
                    }
                }
            }
        }
        if (!ok) {
            DestroyMenu(root); // recursively destroys attached submenus
            return nullptr;
        }
    }
    return root;
}

void dispatch_menu_action(VulpiWv2Handle *handle,
    const std::vector<std::string> &scripts,
    const std::vector<int> &roles,
    const std::vector<int> &emit_events,
    const std::vector<std::string> &about_texts,
    const std::vector<std::string> &ids,
    const std::vector<int> &is_checks,
    std::vector<int> &checkeds,
    HMENU owner_menu, UINT id) {
    if (handle == nullptr || handle->closed || id == 0 || id > scripts.size()) return;
    size_t idx = id - 1;
    int role = idx < roles.size() ? roles[idx] : 0;
    int emit_only = idx < emit_events.size() ? emit_events[idx] : 0;
    if (idx < is_checks.size() && is_checks[idx] != 0) {
        int next_checked = (idx < checkeds.size() && checkeds[idx] != 0) ? 0 : 1;
        if (idx < checkeds.size()) checkeds[idx] = next_checked;
        if (owner_menu != nullptr) {
            CheckMenuItem(owner_menu, id, MF_BYCOMMAND | (next_checked ? MF_CHECKED : MF_UNCHECKED));
        }
        if (handle->check_toggle_fn != nullptr && idx < ids.size() && !ids[idx].empty()) {
            handle->check_toggle_fn(handle->check_toggle_ctx, ids[idx].c_str(), next_checked);
        }
    }
    if (role == 2) {
        std::wstring msg = utf8_to_utf16(idx < about_texts.size() ? about_texts[idx].c_str() : "About");
        MessageBoxW(handle->hwnd, msg.c_str(), L"About", MB_OK | MB_ICONINFORMATION);
    } else if (emit_only != 0) {
        if (g_vulpi_wv2_menu_action_cb != nullptr && idx < ids.size() && !ids[idx].empty()) {
            g_vulpi_wv2_menu_action_cb(handle->check_toggle_ctx, ids[idx].c_str());
        }
        if (!scripts[idx].empty()) {
            vulpi_wv2_eval(handle, scripts[idx].c_str());
        }
    } else if (role == 3) {
        vulpi_wv2_eval(handle, "document.execCommand('cut');");
    } else if (role == 4) {
        vulpi_wv2_eval(handle, "document.execCommand('copy');");
    } else if (role == 5) {
        vulpi_wv2_eval(handle, "document.execCommand('paste');");
    } else if (role == 6) {
        vulpi_wv2_eval(handle, "document.execCommand('selectAll');");
    } else if (role == 11 && handle->hwnd != nullptr) {
        PostMessageW(handle->hwnd, WM_CLOSE, 0, 0);
    } else if (role == 12 && handle->hwnd != nullptr) {
        ShowWindow(handle->hwnd, SW_MINIMIZE);
    } else if (role == 13 && handle->hwnd != nullptr) {
        ShowWindow(handle->hwnd, IsZoomed(handle->hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    } else if (role == 14) {
        vulpi_wv2_eval(handle, "document.execCommand('undo');");
    } else if (role == 15) {
        vulpi_wv2_eval(handle, "document.execCommand('redo');");
    }
    if (emit_only == 0 && role == 0) {
        if (g_vulpi_wv2_menu_action_cb != nullptr && idx < ids.size() && !ids[idx].empty()) {
            g_vulpi_wv2_menu_action_cb(handle->check_toggle_ctx, ids[idx].c_str());
        }
        if (!scripts[idx].empty()) vulpi_wv2_eval(handle, scripts[idx].c_str());
    }
}

void clear_pending_popup(VulpiWv2Handle *handle) {
    if (handle->pending_popup != nullptr) DestroyMenu(handle->pending_popup);
    handle->pending_popup = nullptr;
    handle->popup_scripts.clear();
    handle->popup_roles.clear();
    handle->popup_emit_event_only.clear();
    handle->popup_about.clear();
    handle->popup_ids.clear();
    handle->popup_is_check.clear();
    handle->popup_checked.clear();
}

constexpr UINT kTrayMessage = WM_APP + 31;
constexpr UINT_PTR kTrayTimer = 0x5654;
constexpr UINT_PTR kShowFallbackTimer = 0x5655;

static std::atomic<VulpiWv2Handle *> g_vulpi_win_active_tray{nullptr};

void tray_show(VulpiWv2Handle *handle) {
    if (!handle || !handle->hwnd || handle->closed) return;
    ShowWindow(handle->hwnd, SW_RESTORE);
    SetForegroundWindow(handle->hwnd);
}

void tray_hide(VulpiWv2Handle *handle) {
    if (!handle || !handle->hwnd || handle->closed || !handle->tray_active) return;
    if (FindWindowW(L"Shell_TrayWnd", nullptr)) {
        ShowWindow(handle->hwnd, SW_HIDE);
    }
}

void tray_remove(VulpiWv2Handle *handle) {
    if (!handle) return;
    VulpiWv2Handle *expected = handle;
    g_vulpi_win_active_tray.compare_exchange_strong(expected, nullptr);
    if (handle->tray_active) Shell_NotifyIconW(NIM_DELETE, &handle->tray);
    handle->tray_active = false;
    if (handle->tray_owns_icon && handle->tray.hIcon) {
        DestroyIcon(handle->tray.hIcon);
        handle->tray.hIcon = nullptr;
        handle->tray_owns_icon = false;
    }
    if (handle->tray_timer && handle->hwnd)
        KillTimer(handle->hwnd, handle->tray_timer);
    handle->tray_timer = 0;
    handle->tray_mode = false;
    handle->tray_items.clear();
    handle->tray_action_cb = nullptr;
    handle->tray_action_ctx = nullptr;
}

bool tray_add(VulpiWv2Handle *handle) {
    handle->tray_active = Shell_NotifyIconW(NIM_ADD, &handle->tray) != FALSE;
    if (handle->tray_active) {
        handle->tray.uVersion = NOTIFYICON_VERSION_4;
        if (!Shell_NotifyIconW(NIM_SETVERSION, &handle->tray))
            handle->tray.uVersion = 0;
    }
    return handle->tray_active;
}

void tray_copy_tooltip(NOTIFYICONDATAW &tray, const char *tooltip) {
    const std::wstring tip = utf8_to_utf16(tooltip ? tooltip : "");
    const size_t capacity = sizeof(tray.szTip) / sizeof(wchar_t);
    size_t length = tip.size() < capacity - 1 ? tip.size() : capacity - 1;
    if (length && tip[length - 1] >= 0xd800 && tip[length - 1] <= 0xdbff) --length;
    for (size_t i = 0; i < length; ++i) {
        tray.szTip[i] = tip[i];
    }
    tray.szTip[length] = L'\0';
}

void tray_menu(VulpiWv2Handle *handle) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return;
    std::vector<VulpiWv2Handle::TrayItem> snapshot = handle->tray_items;
    if (snapshot.empty()) {
        snapshot.push_back({"show", "Show", 0, true});
        snapshot.push_back({"quit", "Quit", 0, true});
    }
    for (size_t i = 0; i < snapshot.size(); ++i) {
        const auto &it = snapshot[i];
        if (it.kind == 1) {
            AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        } else {
            std::wstring label = utf8_to_utf16(it.label.c_str());
            UINT flags = MF_STRING;
            if (it.kind == 2 || !it.enabled) {
                flags |= MF_DISABLED | MF_GRAYED;
            }
            AppendMenuW(menu, flags, static_cast<UINT_PTR>(i + 1), label.c_str());
        }
    }
    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(handle->hwnd);
    UINT command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY |
        TPM_RIGHTBUTTON, pt.x, pt.y, 0, handle->hwnd, nullptr);
    DestroyMenu(menu);
    PostMessageW(handle->hwnd, WM_NULL, 0, 0);
    if (command >= 1 && command <= snapshot.size()) {
        const auto &chosen = snapshot[command - 1];
        if (chosen.kind == 0 && chosen.enabled) {
            if (handle->tray_action_cb != nullptr) {
                handle->tray_action_cb(chosen.id.c_str(), handle->tray_action_ctx);
            } else if (chosen.id == "show") {
                tray_show(handle);
            } else if (chosen.id == "quit") {
                handle->closed = true;
                PostQuitMessage(0);
            }
        }
    }
}

void finish_wv2_scheme_sync(ICoreWebView2Environment *env, ICoreWebView2WebResourceRequestedEventArgs *args,
    int status, const char *reason, const char *mime_type, const char *headers_block,
    const char *file_path, unsigned long long range_start, unsigned long long range_end,
    int is_partial, const void *body, int body_len) {
    if (env == nullptr || args == nullptr) return;
    IStream *stream = nullptr;
    if (file_path != nullptr && file_path[0] != '\0') {
        std::wstring wpath = utf8_to_utf16(file_path);
        stream = VulpiFileIStream::open(wpath.c_str(), range_start, range_end,
            is_partial != 0 || range_end >= range_start);
        if (stream == nullptr) {
            stream = SHCreateMemStream(nullptr, 0);
        }
    } else {
        const BYTE *bytes = static_cast<const BYTE *>(body);
        UINT byte_len = (bytes != nullptr && body_len > 0) ? static_cast<UINT>(body_len) : 0;
        stream = SHCreateMemStream(bytes, byte_len);
    }
    std::string headers_utf8;
    if (headers_block != nullptr && headers_block[0] != '\0') {
        headers_utf8 = headers_block;
    } else {
        headers_utf8 = "Content-Type: ";
        headers_utf8 += (mime_type != nullptr && mime_type[0] != '\0') ? mime_type : "application/octet-stream";
        headers_utf8 += "\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store";
    }
    std::wstring w_reason = utf8_to_utf16(reason != nullptr ? reason : "OK");
    std::wstring w_headers = utf8_to_utf16(headers_utf8.c_str());
    ICoreWebView2WebResourceResponse *resp = nullptr;
    if (SUCCEEDED(env->CreateWebResourceResponse(
            stream, status, w_reason.c_str(), w_headers.c_str(), &resp)) && resp != nullptr) {
        args->put_Response(resp);
        resp->Release();
    }
    if (stream != nullptr) stream->Release();
}

void complete_scheme_finish_packet(VulpiWv2SchemeFinishPacket *pkt) {
    if (pkt == nullptr) return;
    VulpiWv2SchemeRequestCtx *rctx = pkt->req_ctx;
    if (rctx != nullptr) {
        finish_wv2_scheme_sync(rctx->env, rctx->args, pkt->status, pkt->reason.c_str(),
            pkt->mime_type.c_str(), pkt->headers_block.c_str(), pkt->file_path.c_str(),
            pkt->range_start, pkt->range_end, pkt->is_partial,
            pkt->body.empty() ? nullptr : pkt->body.data(),
            static_cast<int>(pkt->body.size()));
        if (rctx->deferral != nullptr) {
            rctx->deferral->Complete();
            rctx->deferral->Release();
        }
        if (rctx->args != nullptr) rctx->args->Release();
        if (rctx->env != nullptr) rctx->env->Release();
        delete rctx;
    }
    delete pkt;
}

LRESULT CALLBACK vulpi_dispatch_wnd_proc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    if (msg == WM_VULPI_DISPATCH) {
        auto fn = reinterpret_cast<VulpiWv2DispatchFn>(wparam);
        void *data = reinterpret_cast<void *>(lparam);
        if (fn != nullptr) {
            fn(data);
        }
        return 0;
    }
    if (msg == WM_VULPI_SCHEME_FINISH) {
        complete_scheme_finish_packet(reinterpret_cast<VulpiWv2SchemeFinishPacket *>(lparam));
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wparam, lparam);
}

LRESULT CALLBACK vulpi_wnd_proc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    VulpiWv2Handle *handle = handle_from_hwnd(hwnd);
    if (handle && handle->tray_mode && handle->taskbar_created &&
        msg == handle->taskbar_created) {
        handle->tray_active = false;
        if (!tray_add(handle)) tray_show(handle);
        return 0;
    }
    switch (msg) {
        case WM_GETMINMAXINFO:
            if (handle != nullptr && (handle->min_width > 0 || handle->min_height > 0 ||
                handle->max_width > 0 || handle->max_height > 0)) {
                auto *mmi = reinterpret_cast<MINMAXINFO *>(lparam);
                UINT dpi = get_hwnd_dpi(hwnd);
                double sf = static_cast<double>(dpi) / 96.0;
                if (handle->min_width > 0) {
                    mmi->ptMinTrackSize.x = static_cast<LONG>(static_cast<double>(handle->min_width) * sf);
                }
                if (handle->min_height > 0) {
                    mmi->ptMinTrackSize.y = static_cast<LONG>(static_cast<double>(handle->min_height) * sf);
                }
                if (handle->max_width > 0) {
                    mmi->ptMaxTrackSize.x = static_cast<LONG>(static_cast<double>(handle->max_width) * sf);
                }
                if (handle->max_height > 0) {
                    mmi->ptMaxTrackSize.y = static_cast<LONG>(static_cast<double>(handle->max_height) * sf);
                }
                return 0;
            }
            break;
        case WM_ERASEBKGND:
            if (handle != nullptr && handle->transparent) {
                return 1;
            }
            if (handle != nullptr && handle->has_bg_color) {
                HDC hdc = reinterpret_cast<HDC>(wparam);
                RECT rc{};
                GetClientRect(hwnd, &rc);
                HBRUSH brush = CreateSolidBrush(RGB(handle->bg_r, handle->bg_g, handle->bg_b));
                if (brush != nullptr) {
                    FillRect(hdc, &rc, brush);
                    DeleteObject(brush);
                    return 1;
                }
            }
            break;
        case WM_ACTIVATE:
            if (handle != nullptr && handle->create_done && !handle->closed && handle->focus_cb != nullptr) {
                int focused = (LOWORD(wparam) != WA_INACTIVE) ? 1 : 0;
                handle->focus_cb(handle->ctx, focused);
            }
            break;
        case 0x02E0: // WM_DPICHANGED
            if (handle != nullptr && !handle->closed) {
                const RECT *suggested = reinterpret_cast<const RECT *>(lparam);
                if (suggested != nullptr) {
                    SetWindowPos(hwnd, nullptr,
                        suggested->left, suggested->top,
                        suggested->right - suggested->left,
                        suggested->bottom - suggested->top,
                        SWP_NOZORDER | SWP_NOACTIVATE);
                }
                if (handle->scale_cb != nullptr) {
                    UINT dpi = HIWORD(wparam);
                    double sf = dpi > 0 ? (static_cast<double>(dpi) / 96.0) : 1.0;
                    RECT wr{};
                    GetWindowRect(hwnd, &wr);
                    handle->scale_cb(handle->ctx, sf,
                        static_cast<int>(wr.right - wr.left),
                        static_cast<int>(wr.bottom - wr.top));
                }
                return 0;
            }
            break;
        case WM_SETTINGCHANGE:
            if (handle != nullptr && !handle->closed && handle->theme_override == 0 &&
                handle->theme_cb != nullptr) {
                int dark = vulpi_wv2_get_theme(handle) == 2 ? 1 : 0;
                if (dark != handle->last_theme_dark) {
                    handle->last_theme_dark = dark;
                    handle->theme_cb(handle->ctx, dark);
                }
            }
            break;
        case WM_SETCURSOR:
            if (handle != nullptr && LOWORD(lparam) == HTCLIENT) {
                if (handle->cursor_hidden) {
                    SetCursor(nullptr);
                    return TRUE;
                }
                if (handle->custom_cursor != nullptr) {
                    SetCursor(handle->custom_cursor);
                    return TRUE;
                }
            }
            break;
        case WM_WINDOWPOSCHANGING:
            if (handle != nullptr && handle->always_on_bottom && !handle->always_on_top) {
                auto *wp = reinterpret_cast<WINDOWPOS *>(lparam);
                if (wp != nullptr && (wp->flags & SWP_NOZORDER) == 0) {
                    wp->hwndInsertAfter = HWND_BOTTOM;
                }
            }
            break;
        case WM_COMMAND:
            if (handle != nullptr && (HIWORD(wparam) == 0 || HIWORD(wparam) == 1) && lparam == 0) {
                dispatch_menu_action(handle, handle->menu_scripts, handle->menu_roles,
                    handle->menu_emit_event_only, handle->menu_about, handle->menu_ids,
                    handle->menu_is_check, handle->menu_checked, GetMenu(hwnd), LOWORD(wparam));
                return 0;
            }
            break;
        case kPopupMessage:
            if (handle != nullptr && !handle->closed && handle->pending_popup != nullptr) {
                HMENU menu = handle->pending_popup;
                handle->pending_popup = nullptr;
                auto scripts = std::move(handle->popup_scripts);
                auto roles = std::move(handle->popup_roles);
                auto emit_events = std::move(handle->popup_emit_event_only);
                auto abouts = std::move(handle->popup_about);
                auto ids = std::move(handle->popup_ids);
                auto is_checks = std::move(handle->popup_is_check);
                auto checkeds = std::move(handle->popup_checked);
                int has_pos = handle->popup_has_pos;
                double px = handle->popup_x;
                double py = handle->popup_y;
                std::string closed_script = std::move(handle->popup_closed_script);
                handle->popup_has_pos = 0;
                handle->popup_x = 0.0;
                handle->popup_y = 0.0;
                handle->popup_closed_script.clear();
                POINT point{};
                bool have_pt = false;
                if (has_pos != 0) {
                    double scale = static_cast<double>(get_hwnd_dpi(hwnd)) / 96.0;
                    if (scale <= 0.0) scale = 1.0;
                    point.x = static_cast<LONG>(px * scale);
                    point.y = static_cast<LONG>(py * scale);
                    have_pt = ClientToScreen(hwnd, &point) != FALSE;
                } else {
                    have_pt = GetCursorPos(&point) != FALSE;
                }
                UINT chosen = 0;
                if (have_pt) {
                    SetForegroundWindow(hwnd);
                    chosen = TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_NONOTIFY |
                        TPM_RIGHTBUTTON, point.x, point.y, hwnd, nullptr);
                    PostMessageW(hwnd, WM_NULL, 0, 0);
                }
                DestroyMenu(menu);
                if (IsWindow(hwnd)) {
                    VulpiWv2Handle *cur = handle_from_hwnd(hwnd);
                    dispatch_menu_action(cur, scripts, roles, emit_events, abouts, ids,
                        is_checks, checkeds, nullptr, chosen);
                    if (cur != nullptr && !cur->closed) {
                        const std::string &cs = !closed_script.empty() ? closed_script : cur->menu_closed_script;
                        if (!cs.empty()) {
                            vulpi_wv2_eval(cur, cs.c_str());
                        }
                    }
                }
            }
            return 0;
        case kTrayMessage:
            if (handle && handle->tray_active) {
                const UINT event = LOWORD(lparam);
                if (event == WM_LBUTTONUP || event == NIN_SELECT ||
                    event == NIN_KEYSELECT) tray_show(handle);
                if (event == WM_RBUTTONUP || event == WM_CONTEXTMENU)
                    tray_menu(handle);
            }
            return 0;
        case WM_TIMER:
            if (handle && wparam == kShowFallbackTimer) {
                KillTimer(hwnd, kShowFallbackTimer);
                if (!handle->closed && !IsWindowVisible(hwnd)) {
                    fprintf(stderr, // DevSkim: ignore DS154189 (static format string to stderr)
                        "vulpi.webview: show_fallback_timeout_ms (%dms) elapsed while window hidden; showing window\n",
                        handle->show_fallback_timeout_ms);
                    vulpi_wv2_show(handle);
                }
                return 0;
            }
            if (handle && handle->tray_mode && wparam == handle->tray_timer) {
                if (!FindWindowW(L"Shell_TrayWnd", nullptr)) {
                    handle->tray_active = false;
                    if (!IsWindowVisible(hwnd)) tray_show(handle);
                } else if (!handle->tray_active) {
                    if (!tray_add(handle) && !IsWindowVisible(hwnd)) tray_show(handle);
                }
                return 0;
            }
            break;
        case WM_MOVE:
            if (handle != nullptr && handle->create_done && !handle->closed && handle->geo_cb != nullptr) {
                RECT wr{};
                if (GetWindowRect(hwnd, &wr)) {
                    handle->geo_cb(handle->ctx, 0, static_cast<int>(wr.left), static_cast<int>(wr.top));
                }
            }
            return 0;
        case WM_SIZE:
            update_bounds(handle);
            if (handle != nullptr && handle->create_done && !handle->closed &&
                handle->geo_cb != nullptr && wparam != SIZE_MINIMIZED) {
                RECT wr{};
                if (GetWindowRect(hwnd, &wr)) {
                    handle->geo_cb(handle->ctx, 1,
                        static_cast<int>(wr.right - wr.left),
                        static_cast<int>(wr.bottom - wr.top));
                }
            }
            return 0;
        case WM_CLOSE:
            if (handle != nullptr && !handle->closable) {
                return 0;
            }
            if (handle != nullptr && handle->close_cb != nullptr) {
                if (handle->close_cb(handle->ctx)) {
                    return 0;
                }
            }
            if (handle && handle->tray_active && handle->tray_close_to_tray &&
                FindWindowW(L"Shell_TrayWnd", nullptr)) {
                ShowWindow(hwnd, SW_HIDE);
                return 0;
            }
            if (handle != nullptr) handle->closed = true;
            DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            KillTimer(hwnd, kShowFallbackTimer);
            if (handle != nullptr) {
                {
                    std::lock_guard<std::mutex> lk(g_wv2_handles_mu);
                    g_wv2_live_handles.erase(
                        std::remove(g_wv2_live_handles.begin(), g_wv2_live_handles.end(), handle),
                        g_wv2_live_handles.end());
                }
                tray_remove(handle);
                clear_pending_popup(handle);
                vulpi_wv2_set_progress_bar(handle, 0, 0);
                vulpi_wv2_clear_overlay_icon(handle);
                vulpi_wv2_request_user_attention(handle, 0);
                if (handle->cursor_grabbed) {
                    ClipCursor(nullptr);
                    handle->cursor_grabbed = 0;
                }
                if (handle->cursor_hidden) {
                    ShowCursor(TRUE);
                    handle->cursor_hidden = 0;
                }
                if (handle->taskbar_list != nullptr) {
                    static_cast<IUnknown *>(handle->taskbar_list)->Release();
                    handle->taskbar_list = nullptr;
                }
                if (handle->icon_big != nullptr) {
                    DestroyIcon(handle->icon_big);
                    handle->icon_big = nullptr;
                }
                if (handle->icon_small != nullptr) {
                    DestroyIcon(handle->icon_small);
                    handle->icon_small = nullptr;
                }
                handle->menu_scripts.clear();
                handle->closed = true;
                if (handle->destroyed_cb != nullptr) {
                    handle->destroyed_cb(handle->ctx);
                }
                handle->hwnd = nullptr;
                vulpi_wv2_maybe_quit(handle);
            }
            return 0;
        default:
            break;
    }
    return DefWindowProcW(hwnd, msg, wparam, lparam);
}

// --- COM event handlers (manual IUnknown refcounting, no WRL) ---

struct WebMessageHandler final : ICoreWebView2WebMessageReceivedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit WebMessageHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2WebMessageReceivedEventHandler)) {
            *ppv = static_cast<ICoreWebView2WebMessageReceivedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2WebMessageReceivedEventArgs *args) override {
        if (owner == nullptr || owner->callback == nullptr || owner->ctx == nullptr || args == nullptr) return S_OK;
        LPWSTR src_wide = nullptr;
        std::string source_utf8;
        if (SUCCEEDED(args->get_Source(&src_wide)) && src_wide != nullptr) {
            source_utf8 = utf16_to_utf8(src_wide);
            CoTaskMemFree(src_wide);
        }
        std::string top_utf8;
        if (sender != nullptr) {
            LPWSTR top_wide = nullptr;
            if (SUCCEEDED(sender->get_Source(&top_wide)) && top_wide != nullptr) {
                top_utf8 = utf16_to_utf8(top_wide);
                CoTaskMemFree(top_wide);
            }
        }
        LPWSTR wide = nullptr;
        if (FAILED(args->TryGetWebMessageAsString(&wide)) || wide == nullptr) return S_OK;
        std::string utf8 = utf16_to_utf8(wide);
        CoTaskMemFree(wide);
        if (owner->max_payload_bytes > 0 &&
            utf8.size() > static_cast<size_t>(owner->max_payload_bytes) + 4096) {
            if (owner->oversize_cb != nullptr) {
                std::string prefix = utf8.substr(0, (std::min)(utf8.size(), static_cast<size_t>(4096)));
                owner->oversize_cb(owner->ctx, prefix.c_str());
            }
            return S_OK;
        }
        if (!utf8.empty()) {
            owner->callback(owner->ctx, utf8.c_str(), source_utf8.c_str(), top_utf8.c_str());
        }
        return S_OK;
    }
};

struct WebResourceHandler final : ICoreWebView2WebResourceRequestedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit WebResourceHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2WebResourceRequestedEventHandler)) {
            *ppv = static_cast<ICoreWebView2WebResourceRequestedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2WebResourceRequestedEventArgs *args) override {
        (void)sender;
        if (owner == nullptr || owner->env == nullptr || args == nullptr) {
            return S_OK;
        }
        ICoreWebView2WebResourceRequest *req = nullptr;
        if (FAILED(args->get_Request(&req)) || req == nullptr) return S_OK;
        LPWSTR uri_wide = nullptr;
        std::string uri_utf8;
        if (SUCCEEDED(req->get_Uri(&uri_wide)) && uri_wide != nullptr) {
            uri_utf8 = utf16_to_utf8(uri_wide);
            CoTaskMemFree(uri_wide);
        }
        LPWSTR method_wide = nullptr;
        std::string method_utf8 = "GET";
        if (SUCCEEDED(req->get_Method(&method_wide)) && method_wide != nullptr) {
            method_utf8 = utf16_to_utf8(method_wide);
            CoTaskMemFree(method_wide);
        }
        std::string range_utf8;
        std::vector<std::pair<std::string, std::string>> all_headers;
        ICoreWebView2HttpRequestHeaders *hdrs = nullptr;
        if (SUCCEEDED(req->get_Headers(&hdrs)) && hdrs != nullptr) {
            LPWSTR range_wide = nullptr;
            if (SUCCEEDED(hdrs->GetHeader(L"Range", &range_wide)) && range_wide != nullptr) {
                range_utf8 = utf16_to_utf8(range_wide);
                CoTaskMemFree(range_wide);
            }
            ICoreWebView2HttpHeadersCollectionIterator *iter = nullptr;
            if (SUCCEEDED(hdrs->GetIterator(&iter)) && iter != nullptr) {
                BOOL has_cur = FALSE;
                while (SUCCEEDED(iter->get_HasCurrentHeader(&has_cur)) && has_cur) {
                    LPWSTR nk = nullptr;
                    LPWSTR nv = nullptr;
                    if (SUCCEEDED(iter->GetCurrentHeader(&nk, &nv))) {
                        std::string k8 = nk != nullptr ? utf16_to_utf8(nk) : "";
                        std::string v8 = nv != nullptr ? utf16_to_utf8(nv) : "";
                        if (!k8.empty()) all_headers.emplace_back(std::move(k8), std::move(v8));
                        if (nk != nullptr) CoTaskMemFree(nk);
                        if (nv != nullptr) CoTaskMemFree(nv);
                    }
                    if (FAILED(iter->MoveNext(&has_cur)) || !has_cur) break;
                }
                iter->Release();
            }
            hdrs->Release();
        }
        std::vector<unsigned char> req_body;
        bool too_large = false;
        bool read_error = false;
        size_t max_body = owner->max_payload_bytes > 0
            ? static_cast<size_t>(owner->max_payload_bytes)
            : (16U * 1024U * 1024U);
        if (owner->body_limit_cb != nullptr && !uri_utf8.empty()) {
            int per_cmd = owner->body_limit_cb(owner->ctx, uri_utf8.c_str());
            if (per_cmd > 0) {
                max_body = static_cast<size_t>(per_cmd);
            }
        }
        IStream *content_stream = nullptr;
        if (SUCCEEDED(req->get_Content(&content_stream)) && content_stream != nullptr) {
            unsigned char tmp[8192];
            while (req_body.size() <= max_body) {
                ULONG n_read = 0;
                ULONG cap = static_cast<ULONG>(std::min<size_t>(sizeof(tmp), (max_body + 1U) - req_body.size()));
                HRESULT rhr = content_stream->Read(tmp, cap, &n_read);
                if (FAILED(rhr)) {
                    read_error = true;
                    break;
                }
                if (n_read == 0) break;
                req_body.insert(req_body.end(), tmp, tmp + n_read);
                if (req_body.size() > max_body) {
                    too_large = true;
                    break;
                }
            }
            content_stream->Release();
        }
        req->Release();
        if (uri_utf8.empty()) return S_OK;

        COREWEBVIEW2_WEB_RESOURCE_CONTEXT res_ctx = COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL;
        args->get_ResourceContext(&res_ctx);
        if (is_registered_custom_scheme(owner, uri_utf8)) {
            if (owner->scheme_cb != nullptr) {
                auto *req_ctx = new VulpiWv2SchemeRequestCtx();
                owner->env->AddRef();
                req_ctx->env = owner->env;
                args->AddRef();
                req_ctx->args = args;
                req_ctx->ui_tid = owner->ui_tid;
                req_ctx->resource_ctx = static_cast<int>(res_ctx);
                req_ctx->body_too_large = too_large;
                req_ctx->body_read_error = read_error;
                req_ctx->headers = std::move(all_headers);
                if (!too_large && !read_error) {
                    req_ctx->body = std::move(req_body);
                }
                args->GetDeferral(&req_ctx->deferral);
                owner->scheme_cb(owner->ctx, req_ctx, uri_utf8.c_str(),
                    method_utf8.c_str(), range_utf8.c_str());
            }
            return S_OK;
        }
        if (owner->rules_active && owner->rule_cb != nullptr) {
            if (owner->rule_cb(owner->ctx, uri_utf8.c_str(), resource_ctx_name(res_ctx)) != 0) {
                finish_wv2_scheme_sync(owner->env, args, 403, "Forbidden", "text/plain; charset=utf-8",
                    "X-Content-Type-Options: nosniff\r\nCache-Control: no-store", nullptr, 0, 0, 0,
                    nullptr, 0);
            }
        }
        return S_OK;
    }
};

struct PermissionHandler final : ICoreWebView2PermissionRequestedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit PermissionHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2PermissionRequestedEventHandler)) {
            *ppv = static_cast<ICoreWebView2PermissionRequestedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2PermissionRequestedEventArgs *args) override {
        (void)sender;
        if (owner != nullptr && owner->disable_webrtc && args != nullptr) {
            COREWEBVIEW2_PERMISSION_KIND kind = COREWEBVIEW2_PERMISSION_KIND_UNKNOWN_PERMISSION;
            if (SUCCEEDED(args->get_PermissionKind(&kind))) {
                if (kind == COREWEBVIEW2_PERMISSION_KIND_MICROPHONE ||
                    kind == COREWEBVIEW2_PERMISSION_KIND_CAMERA) {
                    args->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
                }
            }
        }
        return S_OK;
    }
};

struct NavigationStartingHandler final : ICoreWebView2NavigationStartingEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    bool is_main_frame = true;
    explicit NavigationStartingHandler(VulpiWv2Handle *o, bool main_frame = true)
        : owner(o), is_main_frame(main_frame) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2NavigationStartingEventHandler)) {
            *ppv = static_cast<ICoreWebView2NavigationStartingEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2NavigationStartingEventArgs *args) override {
        (void)sender;
        if (owner == nullptr || args == nullptr) return S_OK;
        LPWSTR uri_wide = nullptr;
        std::string uri_utf8;
        if (SUCCEEDED(args->get_Uri(&uri_wide)) && uri_wide != nullptr) {
            uri_utf8 = utf16_to_utf8(uri_wide);
            CoTaskMemFree(uri_wide);
        }
        if (owner->nav_cb != nullptr && owner->nav_cb(owner->ctx, 0, uri_utf8.c_str(), is_main_frame ? 1 : 0) == 0) {
            args->put_Cancel(TRUE);
            return S_OK;
        }
        if (is_main_frame && owner->page_load_cb != nullptr) {
            owner->page_load_cb(owner->ctx, 0, uri_utf8.c_str());
        }
        return S_OK;
    }
};

struct ContentLoadingHandler final : ICoreWebView2ContentLoadingEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit ContentLoadingHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2ContentLoadingEventHandler)) {
            *ppv = static_cast<ICoreWebView2ContentLoadingEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2ContentLoadingEventArgs *args) override {
        (void)args;
        if (owner != nullptr && owner->page_load_cb != nullptr) {
            std::string uri_utf8;
            if (sender != nullptr) {
                LPWSTR src = nullptr;
                if (SUCCEEDED(sender->get_Source(&src)) && src != nullptr) {
                    uri_utf8 = utf16_to_utf8(src);
                    CoTaskMemFree(src);
                }
            }
            owner->page_load_cb(owner->ctx, 1, uri_utf8.c_str());
        }
        return S_OK;
    }
};

struct NavigationCompletedHandler final : ICoreWebView2NavigationCompletedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit NavigationCompletedHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2NavigationCompletedEventHandler)) {
            *ppv = static_cast<ICoreWebView2NavigationCompletedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2NavigationCompletedEventArgs *args) override {
        if (owner == nullptr) return S_OK;
        std::string uri_utf8;
        if (sender != nullptr) {
            LPWSTR src = nullptr;
            if (SUCCEEDED(sender->get_Source(&src)) && src != nullptr) {
                uri_utf8 = utf16_to_utf8(src);
                CoTaskMemFree(src);
            }
        }
        BOOL is_success = TRUE;
        COREWEBVIEW2_WEB_ERROR_STATUS err_status = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
        if (args != nullptr) {
            args->get_IsSuccess(&is_success);
            args->get_WebErrorStatus(&err_status);
        }
        if (!is_success) {
            if (err_status == COREWEBVIEW2_WEB_ERROR_STATUS_OPERATION_CANCELED) {
                return S_OK;
            }
            char err_buf[64];
            snprintf(err_buf, sizeof(err_buf), "WebView2 error status %d", static_cast<int>(err_status));
            fprintf(stderr, "vulpi: windows load failed (%s): %s\n", uri_utf8.c_str(), err_buf); // DevSkim: ignore DS154189 (static format string to stderr)
            if (owner->load_failed_cb != nullptr) {
                owner->load_failed_cb(owner->ctx, uri_utf8.c_str(), err_buf, static_cast<int>(err_status));
            }
            return S_OK;
        }
        if (owner->page_load_cb != nullptr) {
            owner->page_load_cb(owner->ctx, 2, uri_utf8.c_str());
        }
        return S_OK;
    }
};

struct ProcessFailedHandler final : ICoreWebView2ProcessFailedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit ProcessFailedHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2ProcessFailedEventHandler)) {
            *ppv = static_cast<ICoreWebView2ProcessFailedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2ProcessFailedEventArgs *args) override {
        (void)sender;
        COREWEBVIEW2_PROCESS_FAILED_KIND kind = COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED;
        if (args != nullptr) args->get_ProcessFailedKind(&kind);
        fprintf(stderr, "vulpi: windows WebView2 process failed (kind=%d)\n", static_cast<int>(kind)); // DevSkim: ignore DS154189 (static format string to stderr)
        if (owner != nullptr && owner->process_term_cb != nullptr) {
            owner->process_term_cb(owner->ctx, static_cast<int>(kind));
        }
        return S_OK;
    }
};

struct AcceleratorKeyHandler final : ICoreWebView2AcceleratorKeyPressedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit AcceleratorKeyHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2AcceleratorKeyPressedEventHandler)) {
            *ppv = static_cast<ICoreWebView2AcceleratorKeyPressedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2Controller *sender, ICoreWebView2AcceleratorKeyPressedEventArgs *args) override {
        (void)sender;
#ifndef VULPI_RELEASE
        if (owner != nullptr && !owner->closed && owner->devtools_shortcut_enabled && args != nullptr) {
            COREWEBVIEW2_KEY_EVENT_KIND kind = COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN;
            UINT vk = 0;
            args->get_KeyEventKind(&kind);
            args->get_VirtualKey(&vk);
            if ((kind == COREWEBVIEW2_KEY_EVENT_KIND_KEY_DOWN ||
                 kind == COREWEBVIEW2_KEY_EVENT_KIND_SYSTEM_KEY_DOWN) &&
                vk == 'I') {
                BOOL ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                BOOL shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                BOOL alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                if (ctrl && shift && !alt) {
                    args->put_Handled(TRUE);
                    vulpi_wv2_open_devtools_ex(owner, 0);
                }
            }
        }
#else
        (void)args;
#endif
        return S_OK;
    }
};

struct NewWindowHandler final : ICoreWebView2NewWindowRequestedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit NewWindowHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2NewWindowRequestedEventHandler)) {
            *ppv = static_cast<ICoreWebView2NewWindowRequestedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2NewWindowRequestedEventArgs *args) override {
        (void)sender;
        if (args == nullptr) return S_OK;
        LPWSTR uri_wide = nullptr;
        std::string uri_utf8;
        if (SUCCEEDED(args->get_Uri(&uri_wide)) && uri_wide != nullptr) {
            uri_utf8 = utf16_to_utf8(uri_wide);
            CoTaskMemFree(uri_wide);
        }
        int allowed = (owner != nullptr && owner->nav_cb != nullptr)
            ? owner->nav_cb(owner->ctx, 1, uri_utf8.c_str(), 1)
            : 0;
        args->put_Handled(TRUE);
        if (allowed != 0 && owner != nullptr && owner->webview != nullptr && !uri_utf8.empty()) {
            owner->webview->Navigate(utf8_to_utf16(uri_utf8.c_str()).c_str());
        }
        return S_OK;
    }
};

struct ExecuteScriptHandler final : ICoreWebView2ExecuteScriptCompletedHandler {
    std::atomic<long> ref{1};
    VulpiWv2EvalCallback cb = nullptr;
    unsigned long long eval_id = 0;
    ExecuteScriptHandler(VulpiWv2EvalCallback c, unsigned long long id) : cb(c), eval_id(id) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2ExecuteScriptCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2ExecuteScriptCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode, LPCWSTR resultObjectAsJson) override {
        if (cb == nullptr) return S_OK;
        if (FAILED(errorCode)) {
            cb(eval_id, "", "webview: ExecuteScript failed");
            return S_OK;
        }
        std::string utf8 = resultObjectAsJson != nullptr ? utf16_to_utf8(resultObjectAsJson) : std::string();
        cb(eval_id, utf8.c_str(), "");
        return S_OK;
    }
};

struct VulpiWv2DropTarget final : IDropTarget {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    bool active_file_drag = false;

    explicit VulpiWv2DropTarget(VulpiWv2Handle *h) : owner(h) {}
    ~VulpiWv2DropTarget() = default;

    static bool has_hdrop(IDataObject *obj) {
        if (obj == nullptr) return false;
        FORMATETC fmt{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        return obj->QueryGetData(&fmt) == S_OK;
    }

    static std::vector<std::string> extract_paths(IDataObject *obj) {
        std::vector<std::string> out;
        if (obj == nullptr) return out;
        FORMATETC fmt{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
        STGMEDIUM stg{};
        if (FAILED(obj->GetData(&fmt, &stg))) return out;
        HDROP drop = static_cast<HDROP>(stg.hGlobal);
        if (drop != nullptr) {
            UINT count = DragQueryFileW(drop, 0xffffffff, nullptr, 0);
            for (UINT i = 0; i < count && out.size() < 256; ++i) {
                UINT n = DragQueryFileW(drop, i, nullptr, 0);
                if (n == 0 || n > 32768) continue;
                std::wstring wide(static_cast<size_t>(n) + 1, L'\0');
                if (DragQueryFileW(drop, i, &wide[0], n + 1) == n) {
                    wide.resize(n);
                    if (n >= 3 &&
                        ((wide[0] >= L'A' && wide[0] <= L'Z') || (wide[0] >= L'a' && wide[0] <= L'z')) &&
                        wide[1] == L':' && (wide[2] == L'\\' || wide[2] == L'/')) {
                        std::string u8 = utf16_to_utf8(wide.c_str());
                        if (!u8.empty()) out.push_back(std::move(u8));
                    }
                }
            }
        }
        ReleaseStgMedium(&stg);
        return out;
    }

    void emit(int kind, const std::vector<std::string> &paths, POINTL pt) const {
        if (owner == nullptr || owner->closed || owner->dnd_cb == nullptr || owner->ctx == nullptr) {
            return;
        }
        POINT cpt{pt.x, pt.y};
        if (owner->hwnd != nullptr) ScreenToClient(owner->hwnd, &cpt);
        double scale = static_cast<double>(get_hwnd_dpi(owner->hwnd)) / 96.0;
        if (scale <= 0.0) scale = 1.0;
        double lx = static_cast<double>(cpt.x) / scale;
        double ly = static_cast<double>(cpt.y) / scale;
        if (paths.empty()) {
            owner->dnd_cb(owner->ctx, kind, nullptr, 0, lx, ly);
            return;
        }
        std::vector<const char *> ptrs;
        ptrs.reserve(paths.size());
        for (const auto &p : paths) ptrs.push_back(p.c_str());
        owner->dnd_cb(owner->ctx, kind, ptrs.data(), static_cast<int>(ptrs.size()), lx, ly);
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_IDropTarget)) {
            *ppv = static_cast<IDropTarget *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject *pDataObj, DWORD grfKeyState, POINTL pt, DWORD *pdwEffect) override {
        (void)grfKeyState;
        if (owner != nullptr && !owner->closed && owner->drag_drop_enabled && has_hdrop(pDataObj)) {
            active_file_drag = true;
            auto paths = extract_paths(pDataObj);
            emit(0, paths, pt);
            if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_COPY;
            return S_OK;
        }
        active_file_drag = false;
        if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_NONE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragOver(DWORD grfKeyState, POINTL pt, DWORD *pdwEffect) override {
        (void)grfKeyState;
        if (active_file_drag && owner != nullptr && !owner->closed) {
            emit(1, {}, pt);
            if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_COPY;
            return S_OK;
        }
        if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_NONE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragLeave() override {
        if (active_file_drag) {
            active_file_drag = false;
            if (owner != nullptr && !owner->closed) {
                emit(3, {}, POINTL{0, 0});
            }
            return S_OK;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Drop(IDataObject *pDataObj, DWORD grfKeyState, POINTL pt, DWORD *pdwEffect) override {
        (void)grfKeyState;
        if (owner != nullptr && !owner->closed &&
            (active_file_drag || (owner->drag_drop_enabled && has_hdrop(pDataObj)))) {
            active_file_drag = false;
            auto paths = extract_paths(pDataObj);
            emit(2, paths, pt);
            if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_COPY;
            return S_OK;
        }
        active_file_drag = false;
        if (pdwEffect != nullptr) *pdwEffect = DROPEFFECT_NONE;
        return S_OK;
    }
};

struct DndTargetCollect {
    DWORD pid = 0;
    DWORD tid = 0;
    std::vector<HWND> hwnds;
};

BOOL CALLBACK collect_inproc_drop_hwnds(HWND child, LPARAM lParam) {
    auto *collect = reinterpret_cast<DndTargetCollect *>(lParam);
    if (collect == nullptr || child == nullptr) return TRUE;
    DWORD child_pid = 0;
    DWORD child_tid = GetWindowThreadProcessId(child, &child_pid);
    if (child_pid == collect->pid && child_tid == collect->tid) {
        collect->hwnds.push_back(child);
    }
    return TRUE;
}

void attach_wv2_drop_target(VulpiWv2Handle *h) {
    if (h == nullptr || h->closed || !h->drag_drop_enabled ||
        h->dnd_cb == nullptr || h->hwnd == nullptr) {
        return;
    }
    DndTargetCollect collect{};
    collect.pid = GetCurrentProcessId();
    collect.tid = GetCurrentThreadId();
    collect.hwnds.push_back(h->hwnd);
    EnumChildWindows(h->hwnd, collect_inproc_drop_hwnds, reinterpret_cast<LPARAM>(&collect));
    for (HWND target_hwnd : collect.hwnds) {
        if (target_hwnd == nullptr || !IsWindow(target_hwnd)) continue;
        // Only register on in-process HWNDs owned by the current thread; never
        // dereference OleDropTargetInterface which may hold an out-of-process pointer.
        RevokeDragDrop(target_hwnd);
        auto *dt = new VulpiWv2DropTarget(h);
        if (SUCCEEDED(RegisterDragDrop(target_hwnd, dt))) {
            h->dnd_hwnds.push_back(target_hwnd);
            h->dnd_targets.push_back(dt);
        } else {
            dt->Release();
        }
    }
}

struct ContainsFullScreenElementHandler final
    : ICoreWebView2ContainsFullScreenElementChangedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit ContainsFullScreenElementHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) ||
            IsEqualGUID(riid, IID_ICoreWebView2ContainsFullScreenElementChangedEventHandler)) {
            *ppv = static_cast<ICoreWebView2ContainsFullScreenElementChangedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, IUnknown *args) override {
        (void)args;
        if (owner == nullptr || owner->closed || sender == nullptr) return S_OK;
        BOOL contains = FALSE;
        if (FAILED(sender->get_ContainsFullScreenElement(&contains))) return S_OK;
        if (!owner->element_fullscreen) {
            if (contains) {
                sender->ExecuteScript(
                    L"if(document.fullscreenElement){document.exitFullscreen().catch(function(){});}",
                    nullptr);
            }
            return S_OK;
        }
        if (contains) {
            if (!owner->is_fullscreen) {
                owner->element_fullscreen_active = true;
                vulpi_wv2_set_fullscreen(owner, 1);
            }
        } else if (owner->element_fullscreen_active) {
            owner->element_fullscreen_active = false;
            vulpi_wv2_set_fullscreen(owner, 0);
        }
        return S_OK;
    }
};

struct ControllerHandler final : ICoreWebView2CreateCoreWebView2ControllerCompletedHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit ControllerHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT hr, ICoreWebView2Controller *controller) override {
        VulpiWv2Handle *h = owner;
        if (h == nullptr) return S_OK;
        if (FAILED(hr) || controller == nullptr) {
            h->create_hr = FAILED(hr) ? hr : E_FAIL;
            h->create_done = true;
            return S_OK;
        }
        controller->AddRef();
        h->controller = controller;
        ICoreWebView2 *webview = nullptr;
        hr = controller->get_CoreWebView2(&webview);
        if (FAILED(hr) || webview == nullptr) {
            h->create_hr = FAILED(hr) ? hr : E_FAIL;
            h->create_done = true;
            return S_OK;
        }
        h->webview = webview;
        // Leave WebView2's default AllowExternalDrop = TRUE intact when
        // `drag_drop_enabled` is false so standard HTML5 dragover/drop events
        // with files reach the page (#228). Native OS file-drop interception is
        // controlled solely by `attach_wv2_drop_target`.
        ICoreWebView2Settings *settings = nullptr;
        if (SUCCEEDED(webview->get_Settings(&settings)) && settings != nullptr) {
            BOOL enable_dev = (h->debug_flag || h->automation_flag) ? TRUE : FALSE;
#ifdef VULPI_RELEASE
            enable_dev = FALSE;
#endif
            settings->put_AreDevToolsEnabled(enable_dev);
            settings->put_IsZoomControlEnabled(h->zoom_hotkeys_enabled ? TRUE : FALSE);
            if (!h->user_agent.empty()) {
                ICoreWebView2Settings2 *s2 = nullptr;
                if (SUCCEEDED(settings->QueryInterface(IID_ICoreWebView2Settings2,
                    reinterpret_cast<void **>(&s2))) && s2 != nullptr) {
                    s2->put_UserAgent(utf8_to_utf16(h->user_agent.c_str()).c_str());
                    s2->Release();
                }
            }
            settings->Release();
        }
        if (h->initial_zoom > 0.0) {
            controller->put_ZoomFactor(h->initial_zoom);
        }
        auto *msg_handler = new WebMessageHandler(h);
        EventRegistrationToken token{};
        hr = webview->add_WebMessageReceived(msg_handler, &token);
        msg_handler->Release();
        if (FAILED(hr)) {
            h->create_hr = hr;
            h->create_done = true;
            return S_OK;
        }
        if (h->scheme_cb != nullptr || h->rules_active) {
            for (const auto &scheme : h->custom_schemes) {
                std::wstring filter = utf8_to_utf16(scheme.c_str()) + L"://*";
                webview->AddWebResourceRequestedFilter(filter.c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
            }
            if (h->rules_active) {
                webview->AddWebResourceRequestedFilter(L"http://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
                webview->AddWebResourceRequestedFilter(L"https://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
                webview->AddWebResourceRequestedFilter(L"ws://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
                webview->AddWebResourceRequestedFilter(L"wss://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
            }
            auto *res_handler = new WebResourceHandler(h);
            EventRegistrationToken res_token{};
            webview->add_WebResourceRequested(res_handler, &res_token);
            res_handler->Release();
        }
        if (h->disable_webrtc) {
            auto *perm_handler = new PermissionHandler(h);
            EventRegistrationToken perm_token{};
            webview->add_PermissionRequested(perm_handler, &perm_token);
            perm_handler->Release();
        }
        if (h->nav_cb != nullptr || h->page_load_cb != nullptr) {
            auto *nav_handler = new NavigationStartingHandler(h, true);
            EventRegistrationToken nav_token{};
            webview->add_NavigationStarting(nav_handler, &nav_token);
            nav_handler->Release();
        }
        if (h->nav_cb != nullptr) {
            auto *frame_nav_handler = new NavigationStartingHandler(h, false);
            EventRegistrationToken frame_nav_token{};
            webview->add_FrameNavigationStarting(frame_nav_handler, &frame_nav_token);
            frame_nav_handler->Release();

            auto *win_handler = new NewWindowHandler(h);
            EventRegistrationToken win_token{};
            webview->add_NewWindowRequested(win_handler, &win_token);
            win_handler->Release();
        }
        if (h->page_load_cb != nullptr) {
            auto *cl_handler = new ContentLoadingHandler(h);
            EventRegistrationToken cl_token{};
            webview->add_ContentLoading(cl_handler, &cl_token);
            cl_handler->Release();
        }
        auto *nc_handler = new NavigationCompletedHandler(h);
        EventRegistrationToken nc_token{};
        webview->add_NavigationCompleted(nc_handler, &nc_token);
        nc_handler->Release();

        auto *pf_handler = new ProcessFailedHandler(h);
        EventRegistrationToken pf_token{};
        webview->add_ProcessFailed(pf_handler, &pf_token);
        pf_handler->Release();

        auto *fs_handler = new ContainsFullScreenElementHandler(h);
        EventRegistrationToken fs_token{};
        webview->add_ContainsFullScreenElementChanged(fs_handler, &fs_token);
        fs_handler->Release();

        auto *ak_handler = new AcceleratorKeyHandler(h);
        EventRegistrationToken ak_token{};
        controller->add_AcceleratorKeyPressed(ak_handler, &ak_token);
        ak_handler->Release();
        if (!h->bridge_script.empty()) {
            hr = webview->AddScriptToExecuteOnDocumentCreated(h->bridge_script.c_str(), nullptr);
            if (FAILED(hr)) {
                h->create_hr = hr;
                h->create_done = true;
                return S_OK;
            }
        }
        if (h->transparent || h->has_bg_color) {
            ICoreWebView2Controller2 *ctrl2 = nullptr;
            if (SUCCEEDED(controller->QueryInterface(IID_ICoreWebView2Controller2,
                reinterpret_cast<void **>(&ctrl2))) && ctrl2 != nullptr) {
                COREWEBVIEW2_COLOR bg = h->transparent
                    ? COREWEBVIEW2_COLOR{0, 0, 0, 0}
                    : COREWEBVIEW2_COLOR{
                        static_cast<BYTE>(h->bg_a),
                        static_cast<BYTE>(h->bg_r),
                        static_cast<BYTE>(h->bg_g),
                        static_cast<BYTE>(h->bg_b)};
                ctrl2->put_DefaultBackgroundColor(bg);
                ctrl2->Release();
            }
        }
        if (h->theme_override != 0) {
            vulpi_wv2_set_theme(h, h->theme_override);
        }
        controller->put_IsVisible(h->visible_flag ? TRUE : FALSE);
        update_bounds(h);
        attach_wv2_drop_target(h);
        h->create_hr = S_OK;
        h->create_done = true;
        return S_OK;
    }
};

struct EnvironmentHandler final : ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    HWND hwnd = nullptr;
    EnvironmentHandler(VulpiWv2Handle *o, HWND w) : owner(o), hwnd(w) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT hr, ICoreWebView2Environment *env) override {
        VulpiWv2Handle *h = owner;
        if (h == nullptr) return S_OK;
        if (FAILED(hr) || env == nullptr) {
            h->create_hr = FAILED(hr) ? hr : E_FAIL;
            h->create_done = true;
            return S_OK;
        }
        env->AddRef();
        h->env = env;
        auto *ctrl_handler = new ControllerHandler(h);
        hr = E_NOTIMPL;
        if (h->incognito || !h->data_store_identifier.empty()) {
            ICoreWebView2Environment10 *env10 = nullptr;
            if (SUCCEEDED(env->QueryInterface(IID_ICoreWebView2Environment10,
                reinterpret_cast<void **>(&env10))) && env10 != nullptr) {
                ICoreWebView2ControllerOptions *copts = nullptr;
                if (SUCCEEDED(env10->CreateCoreWebView2ControllerOptions(&copts)) && copts != nullptr) {
                    if (h->incognito) {
                        copts->put_IsInPrivateModeEnabled(TRUE);
                    }
                    if (!h->data_store_identifier.empty()) {
                        copts->put_ProfileName(utf8_to_utf16(h->data_store_identifier.c_str()).c_str());
                    }
                    hr = env10->CreateCoreWebView2ControllerWithOptions(hwnd, copts, ctrl_handler);
                    copts->Release();
                }
                env10->Release();
            }
        }
        if (hr == E_NOTIMPL) {
            hr = env->CreateCoreWebView2Controller(hwnd, ctrl_handler);
        }
        ctrl_handler->Release();
        if (FAILED(hr)) {
            h->create_hr = hr;
            h->create_done = true;
        }
        return S_OK;
    }
};

using CreateEnvFn = HRESULT(STDAPICALLTYPE *)(
    PCWSTR, PCWSTR, ICoreWebView2EnvironmentOptions *,
    ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *);
using GetAvailVerFn = HRESULT(STDAPICALLTYPE *)(PCWSTR, LPWSTR *);

GetAvailVerFn g_get_avail_ver = nullptr;

CreateEnvFn load_create_env(HRESULT *out_hr) {
    static CreateEnvFn fn = nullptr;
    static HRESULT cached_hr = S_OK;
    if (fn != nullptr || cached_hr != S_OK) {
        if (out_hr != nullptr) *out_hr = cached_hr;
        return fn;
    }
    HMODULE mod = nullptr;
    wchar_t exe_dir[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, exe_dir, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        for (DWORD i = n; i > 0; --i) {
            if (exe_dir[i - 1] == L'\\' || exe_dir[i - 1] == L'/') {
                exe_dir[i - 1] = L'\0';
                break;
            }
        }
        std::wstring candidate = std::wstring(exe_dir) + L"\\WebView2Loader.dll";
        mod = LoadLibraryW(candidate.c_str());
    }
    if (mod == nullptr) mod = LoadLibraryW(L"WebView2Loader.dll");
    if (mod == nullptr) {
        cached_hr = HRESULT_FROM_WIN32(GetLastError());
        if (out_hr != nullptr) *out_hr = cached_hr;
        return nullptr;
    }
    fn = reinterpret_cast<CreateEnvFn>(
        GetProcAddress(mod, "CreateCoreWebView2EnvironmentWithOptions"));
    g_get_avail_ver = reinterpret_cast<GetAvailVerFn>(
        GetProcAddress(mod, "GetAvailableCoreWebView2BrowserVersionString"));
    if (fn == nullptr) {
        cached_hr = HRESULT_FROM_WIN32(GetLastError());
        if (out_hr != nullptr) *out_hr = cached_hr;
        return nullptr;
    }
    cached_hr = S_OK;
    if (out_hr != nullptr) *out_hr = S_OK;
    return fn;
}

struct WinMonitorItem {
    std::string name;
    int x = 0;
    int y = 0;
    int w = 0;
    int h = 0;
    int wx = 0;
    int wy = 0;
    int ww = 0;
    int wh = 0;
    double scale = 1.0;
    int primary = 0;
};

BOOL CALLBACK enum_monitors_proc(HMONITOR hMon, HDC, LPRECT, LPARAM dwData) {
    auto *vec = reinterpret_cast<std::vector<WinMonitorItem> *>(dwData);
    if (vec == nullptr) return TRUE;
    MONITORINFOEXW mi{};
    mi.cbSize = sizeof(mi);
    if (!GetMonitorInfoW(hMon, reinterpret_cast<LPMONITORINFO>(&mi))) return TRUE;
    UINT dpi = get_hmonitor_dpi(hMon);
    WinMonitorItem item;
    item.name = utf16_to_utf8(mi.szDevice);
    if (item.name.empty()) item.name = "Display";
    item.x = static_cast<int>(mi.rcMonitor.left);
    item.y = static_cast<int>(mi.rcMonitor.top);
    item.w = static_cast<int>(mi.rcMonitor.right - mi.rcMonitor.left);
    item.h = static_cast<int>(mi.rcMonitor.bottom - mi.rcMonitor.top);
    item.wx = static_cast<int>(mi.rcWork.left);
    item.wy = static_cast<int>(mi.rcWork.top);
    item.ww = static_cast<int>(mi.rcWork.right - mi.rcWork.left);
    item.wh = static_cast<int>(mi.rcWork.bottom - mi.rcWork.top);
    item.scale = static_cast<double>(dpi) / 96.0;
    item.primary = (mi.dwFlags & MONITORINFOF_PRIMARY) ? 1 : 0;
    vec->push_back(std::move(item));
    return TRUE;
}

std::vector<WinMonitorItem> collect_win_monitors() {
    std::vector<WinMonitorItem> vec;
    EnumDisplayMonitors(nullptr, nullptr, enum_monitors_proc, reinterpret_cast<LPARAM>(&vec));
    return vec;
}

} // namespace

extern "C" int vulpi_wv2_runtime_version(char *buf, int buf_len) {
    if (buf == nullptr || buf_len <= 0) return 1;
    buf[0] = '\0';
    HRESULT load_hr = S_OK;
    if (load_create_env(&load_hr) == nullptr || g_get_avail_ver == nullptr) return 2;
    LPWSTR ver = nullptr;
    if (FAILED(g_get_avail_ver(nullptr, &ver)) || ver == nullptr) return 3;
    std::string utf8 = utf16_to_utf8(ver);
    CoTaskMemFree(ver);
    if (utf8.empty() || static_cast<int>(utf8.size()) >= buf_len) return 4;
    memcpy(buf, utf8.c_str(), utf8.size() + 1); // DevSkim: ignore DS121708 (bounds checked against buf_len above)
    return 0;
}

extern "C" void vulpi_wv2_init_dispatcher(void) {
    if (g_dispatch_hwnd.load() != nullptr) return;
    HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = vulpi_dispatch_wnd_proc;
    wc.hInstance = instance;
    wc.lpszClassName = kDispatchClass;
    RegisterClassExW(&wc);
    HWND msg_hwnd = CreateWindowExW(0, kDispatchClass, L"", 0, 0, 0, 0, 0,
        HWND_MESSAGE, nullptr, instance, nullptr);
    if (msg_hwnd != nullptr) {
        HWND expected = nullptr;
        if (!g_dispatch_hwnd.compare_exchange_strong(expected, msg_hwnd)) {
            DestroyWindow(msg_hwnd);
        }
    }
}

extern "C" void vulpi_wv2_scheme_request_headers(void *req_ctx_ptr, VulpiWv2HeaderCallback cb, void *ctx) {
    auto *req_ctx = static_cast<VulpiWv2SchemeRequestCtx *>(req_ctx_ptr);
    if (req_ctx == nullptr || cb == nullptr) return;
    for (const auto &kv : req_ctx->headers) {
        cb(ctx, kv.first.c_str(), kv.second.c_str());
    }
}

extern "C" void vulpi_wv2_scheme_request_frame_info(void *req_ctx_ptr, int *out_frame_kind,
    char *origin_buf, int origin_cap) {
    if (out_frame_kind != nullptr) *out_frame_kind = 0;
    if (origin_buf != nullptr && origin_cap > 0) origin_buf[0] = '\0';
    auto *req_ctx = static_cast<VulpiWv2SchemeRequestCtx *>(req_ctx_ptr);
    if (req_ctx == nullptr) return;
    auto eq_ci = [](const std::string &a, const char *b) -> bool {
        size_t blen = strlen(b); // DevSkim: ignore DS140021 (compile-time NUL-terminated string literal)
        if (a.size() != blen) return false;
        for (size_t i = 0; i < blen; ++i) {
            if (std::tolower(static_cast<unsigned char>(a[i])) !=
                std::tolower(static_cast<unsigned char>(b[i]))) {
                return false;
            }
        }
        return true;
    };
    if (out_frame_kind != nullptr) {
        std::string dest;
        for (const auto &kv : req_ctx->headers) {
            if (eq_ci(kv.first, "Sec-Fetch-Dest")) {
                dest = kv.second;
                break;
            }
        }
        if (eq_ci(dest, "document")) {
            *out_frame_kind = 1;
        } else if (eq_ci(dest, "iframe") || eq_ci(dest, "frame")) {
            *out_frame_kind = 2;
        } else if (req_ctx->resource_ctx == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT) {
            *out_frame_kind = 1;
        }
    }
    if (origin_buf != nullptr && origin_cap > 1) {
        for (const auto &kv : req_ctx->headers) {
            if (eq_ci(kv.first, "Origin") && !kv.second.empty()) {
                size_t len = kv.second.size();
                size_t copy_len = len < static_cast<size_t>(origin_cap - 1)
                    ? len
                    : static_cast<size_t>(origin_cap - 1);
                memcpy(origin_buf, kv.second.data(), copy_len); // DevSkim: ignore DS121708 (copy_len < origin_cap)
                origin_buf[copy_len] = '\0';
                break;
            }
        }
    }
}

extern "C" void *vulpi_wv2_scheme_request_body(void *req_ctx_ptr, int *out_len) {
    if (out_len != nullptr) *out_len = 0;
    auto *req_ctx = static_cast<VulpiWv2SchemeRequestCtx *>(req_ctx_ptr);
    if (req_ctx == nullptr || out_len == nullptr || req_ctx->body.empty()) return nullptr;
    void *buf = malloc(req_ctx->body.size()); // DevSkim: ignore DS161085 (bounded by req_ctx->body.size())
    if (buf == nullptr) return nullptr;
    memcpy(buf, req_ctx->body.data(), req_ctx->body.size()); // DevSkim: ignore DS121708 (exact body.size() copy)
    *out_len = static_cast<int>(req_ctx->body.size());
    return buf;
}

extern "C" void vulpi_wv2_scheme_request_body_status(void *req_ctx_ptr, int *out_too_large,
    int *out_read_error) {
    if (out_too_large != nullptr) *out_too_large = 0;
    if (out_read_error != nullptr) *out_read_error = 0;
    auto *req_ctx = static_cast<VulpiWv2SchemeRequestCtx *>(req_ctx_ptr);
    if (req_ctx == nullptr) return;
    if (out_too_large != nullptr) *out_too_large = req_ctx->body_too_large ? 1 : 0;
    if (out_read_error != nullptr) *out_read_error = req_ctx->body_read_error ? 1 : 0;
}

extern "C" void vulpi_wv2_scheme_reply(void *req_ctx_ptr, int status, const char *reason,
    const char *mime_type, const char *headers_block, const char *file_path,
    unsigned long long range_start, unsigned long long range_end, int is_partial,
    const void *body, int body_len) {
    auto *req_ctx = static_cast<VulpiWv2SchemeRequestCtx *>(req_ctx_ptr);
    if (req_ctx == nullptr) return;
    auto *pkt = new VulpiWv2SchemeFinishPacket();
    pkt->req_ctx = req_ctx;
    pkt->status = status;
    pkt->reason = reason != nullptr ? reason : "OK";
    pkt->mime_type = mime_type != nullptr ? mime_type : "application/octet-stream";
    pkt->headers_block = headers_block != nullptr ? headers_block : "";
    pkt->file_path = file_path != nullptr ? file_path : "";
    pkt->range_start = range_start;
    pkt->range_end = range_end;
    pkt->is_partial = is_partial;
    if (body != nullptr && body_len > 0) {
        const auto *bytes = static_cast<const unsigned char *>(body);
        pkt->body.assign(bytes, bytes + body_len);
    }
    HWND dhwnd = g_dispatch_hwnd.load();
    if (GetCurrentThreadId() == req_ctx->ui_tid || dhwnd == nullptr) {
        complete_scheme_finish_packet(pkt);
        return;
    }
    if (!PostMessageW(dhwnd, WM_VULPI_SCHEME_FINISH, 0, reinterpret_cast<LPARAM>(pkt))) {
        complete_scheme_finish_packet(pkt);
    }
}

static BOOL WINAPI vulpi_win_console_ctrl(DWORD ctrl_type) {
    switch (ctrl_type) {
        case CTRL_C_EVENT:
        case CTRL_BREAK_EVENT:
        case CTRL_CLOSE_EVENT:
#ifdef CTRL_SIGTERM_EVENT
        case CTRL_SIGTERM_EVENT:
#endif
        case CTRL_SHUTDOWN_EVENT: {
            std::vector<HWND> hwnds;
            {
                std::lock_guard<std::mutex> lk(g_wv2_handles_mu);
                for (VulpiWv2Handle *h : g_wv2_live_handles) {
                    if (h != nullptr && !h->closed && h->hwnd != nullptr) {
                        hwnds.push_back(h->hwnd);
                    }
                }
            }
            for (HWND hwnd : hwnds) {
                PostMessageW(hwnd, WM_CLOSE, 0, 0);
            }
            return TRUE;
        }
        default:
            return FALSE;
    }
}

static DWORD vulpi_win_compute_style(int decorations, int custom_titlebar, int resizable,
    int minimizable, int maximizable) {
    if (!decorations || custom_titlebar) {
        DWORD style = WS_POPUP;
        if (minimizable) style |= WS_MINIMIZEBOX;
        if (maximizable) style |= WS_MAXIMIZEBOX;
        return style;
    }
    DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU;
    if (resizable) style |= WS_THICKFRAME;
    if (minimizable) style |= WS_MINIMIZEBOX;
    if (maximizable) style |= WS_MAXIMIZEBOX;
    return style;
}

static void vulpi_win_apply_closable(HWND hwnd, int closable) {
    if (hwnd == nullptr) return;
    HMENU sys = GetSystemMenu(hwnd, FALSE);
    if (sys != nullptr) {
        EnableMenuItem(sys, SC_CLOSE,
            MF_BYCOMMAND | (closable ? MF_ENABLED : (MF_DISABLED | MF_GRAYED)));
    }
}

static void vulpi_win_enable_transparency(HWND hwnd) {
    if (hwnd == nullptr) return;
    struct VulpiDwmMargins {
        int left;
        int right;
        int top;
        int bottom;
    };
    using DwmExtendFn = HRESULT(WINAPI *)(HWND, const VulpiDwmMargins *);
    static HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
    static auto fn = dwmapi != nullptr
        ? reinterpret_cast<DwmExtendFn>(GetProcAddress(dwmapi, "DwmExtendFrameIntoClientArea"))
        : nullptr;
    if (fn != nullptr) {
        VulpiDwmMargins margins{-1, -1, -1, -1};
        fn(hwnd, &margins);
    }
}

extern "C" void *vulpi_wv2_create_with_options(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv,
    const VulpiWindowOptions *opts_in, int drag_drop_enabled, int debug,
    int allow_devtools_release, int visible, int exit_on_last, int automation,
    int disable_preconnect, int disable_webrtc, int has_content_rules,
    int graceful_signal_quit, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2OversizeCallback oversize_cb,
    VulpiWv2SchemeCallback scheme_cb, VulpiWv2NavCallback nav_cb,
    VulpiWv2PageLoadCallback page_load_cb, VulpiWv2CloseCallback close_cb,
    VulpiWv2RuleCallback rule_cb, VulpiWv2GeometryCallback geo_cb,
    VulpiWv2DndCallback dnd_cb, int *harden_mask_out, void *ctx,
    int timeout_ms, long *out_hresult) {
    VulpiWindowOptions opts{};
    if (opts_in != nullptr) {
        opts = *opts_in;
    } else {
        opts.resizable = 1;
        opts.decorations = 1;
        opts.focused = 1;
        opts.closable = 1;
        opts.minimizable = 1;
        opts.maximizable = 1;
        opts.element_fullscreen = 1;
    }
    if (out_hresult != nullptr) *out_hresult = S_OK;
    if (graceful_signal_quit) {
        static std::atomic<bool> ctrl_installed{false};
        bool expected = false;
        if (ctrl_installed.compare_exchange_strong(expected, true)) {
            SetConsoleCtrlHandler(vulpi_win_console_ctrl, TRUE);
        }
    }
    HRESULT hr = OleInitialize(nullptr);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
        hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
            if (out_hresult != nullptr) *out_hresult = static_cast<long>(hr);
            return nullptr;
        }
    }
    vulpi_wv2_init_dispatcher();
    HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = vulpi_wnd_proc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kWindowClass;
    RegisterClassExW(&wc);

    auto *handle = new VulpiWv2Handle();
    handle->callback = callback;
    handle->oversize_cb = oversize_cb;
    handle->scheme_cb = scheme_cb;
    handle->nav_cb = nav_cb;
    handle->page_load_cb = page_load_cb;
    handle->close_cb = close_cb;
    handle->rule_cb = rule_cb;
    handle->geo_cb = geo_cb;
    handle->dnd_cb = dnd_cb;
    handle->ctx = ctx;
    handle->ui_tid = GetCurrentThreadId();
    handle->min_width = opts.min_width;
    handle->min_height = opts.min_height;
    handle->max_width = opts.max_width;
    handle->max_height = opts.max_height;
    handle->resizable = opts.resizable ? 1 : 0;
    handle->decorations = opts.decorations ? 1 : 0;
    handle->custom_titlebar = opts.custom_titlebar ? 1 : 0;
    handle->transparent = opts.transparent ? 1 : 0;
    handle->always_on_top = opts.always_on_top ? 1 : 0;
    handle->always_on_bottom = opts.always_on_bottom ? 1 : 0;
    handle->closable = opts.closable ? 1 : 0;
    handle->minimizable = opts.minimizable ? 1 : 0;
    handle->maximizable = opts.maximizable ? 1 : 0;
    handle->drag_drop_enabled = drag_drop_enabled;
    handle->autoplay = opts.autoplay ? 1 : 0;
    handle->element_fullscreen = opts.element_fullscreen ? 1 : 0;
    handle->initial_zoom = opts.zoom;
    handle->zoom_hotkeys_enabled = opts.zoom_hotkeys_enabled ? 1 : 0;
    handle->incognito = opts.incognito ? 1 : 0;
    if (opts.user_agent != nullptr && opts.user_agent[0] != '\0') {
        handle->user_agent = opts.user_agent;
    }
    if (opts.data_store_identifier != nullptr && opts.data_store_identifier[0] != '\0') {
        handle->data_store_identifier = opts.data_store_identifier;
    }
    handle->debug_flag = debug;
    handle->allow_devtools_release = allow_devtools_release;
    handle->visible_flag = visible;
    handle->exit_on_last = exit_on_last;
    handle->automation_flag = automation;
    handle->disable_webrtc = disable_webrtc;
    handle->rules_active = has_content_rules;
    handle->max_payload_bytes = max_payload_bytes > 0 ? max_payload_bytes : (1024 * 1024);
    handle->bridge_script = utf8_to_utf16(adapter_and_bridge_script);
    handle->custom_schemes = split_csv_lower(custom_schemes_csv);

    DWORD style = vulpi_win_compute_style(handle->decorations, handle->custom_titlebar,
        handle->resizable, handle->minimizable, handle->maximizable);
    DWORD ex_style = handle->always_on_top ? WS_EX_TOPMOST : 0;
    int pos_x = opts.has_position ? opts.x : CW_USEDEFAULT;
    int pos_y = opts.has_position ? opts.y : CW_USEDEFAULT;
    HWND parent_hwnd = static_cast<HWND>(opts.parent_window);
    std::wstring wtitle = utf8_to_utf16(title != nullptr ? title : "Vulpi");
    HWND hwnd = CreateWindowExW(ex_style, kWindowClass, wtitle.c_str(),
        style, pos_x, pos_y,
        width > 0 ? width : 1024, height > 0 ? height : 768,
        parent_hwnd, nullptr, instance, nullptr);
    if (hwnd == nullptr) {
        if (out_hresult != nullptr) *out_hresult = static_cast<long>(HRESULT_FROM_WIN32(GetLastError()));
        delete handle;
        return nullptr;
    }
    handle->hwnd = hwnd;
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(handle));
    vulpi_win_apply_closable(hwnd, handle->closable);
    if (handle->transparent) {
        vulpi_win_enable_transparency(hwnd);
    }
    if (opts.has_background_color) {
        handle->has_bg_color = 1;
        handle->bg_r = opts.bg_r;
        handle->bg_g = opts.bg_g;
        handle->bg_b = opts.bg_b;
        handle->bg_a = opts.bg_a;
    }
    if (opts.content_protected) {
        vulpi_wv2_set_content_protected(handle, 1);
    }
    if (opts.has_shadow) {
        vulpi_wv2_set_shadow(handle, opts.shadow_enabled);
    }
    if (opts.skip_taskbar) {
        vulpi_wv2_set_skip_taskbar(handle, 1);
    }
    if (opts.effect != 0) {
        vulpi_wv2_set_effects(handle, opts.effect);
    }
    handle->theme_override = opts.theme;
    handle->last_theme_dark = (vulpi_wv2_get_theme(handle) == 2) ? 1 : 0;
    if (opts.theme != 0) {
        vulpi_wv2_set_theme(handle, opts.theme);
    }
    if (opts.center && !opts.has_position) {
        vulpi_wv2_center(handle);
    }
    if (handle->always_on_top) {
        SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    } else if (handle->always_on_bottom) {
        SetWindowPos(hwnd, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
    {
        std::lock_guard<std::mutex> lk(g_wv2_handles_mu);
        g_wv2_live_handles.push_back(handle);
    }
    if (visible) {
        if (opts.maximized) {
            ShowWindow(hwnd, SW_SHOWMAXIMIZED);
        } else {
            ShowWindow(hwnd, opts.focused ? SW_SHOW : SW_SHOWNOACTIVATE);
        }
        UpdateWindow(hwnd);
    } else {
        ShowWindow(hwnd, SW_HIDE);
    }
    if (opts.fullscreen) {
        vulpi_wv2_set_fullscreen(handle, 1);
    }
    g_wv2_open_windows.fetch_add(1);

    HRESULT load_hr = S_OK;
    CreateEnvFn create_env = load_create_env(&load_hr);
    if (create_env == nullptr) {
        if (out_hresult != nullptr) *out_hresult = static_cast<long>(load_hr);
        vulpi_wv2_destroy(handle);
        return nullptr;
    }

    auto *env_opts = new VulpiEnvOptions();
    if (g_get_avail_ver != nullptr) {
        LPWSTR avail_ver = nullptr;
        if (SUCCEEDED(g_get_avail_ver(nullptr, &avail_ver)) && avail_ver != nullptr) {
            env_opts->put_TargetCompatibleBrowserVersion(avail_ver);
            CoTaskMemFree(avail_ver);
        }
    }
    std::wstring browser_args;
    if (disable_preconnect) {
        browser_args += L"--disable-background-networking ";
    }
    if (disable_webrtc) {
        browser_args += L"--webrtc-ip-handling-policy=disable_non_proxied_udp ";
    }
    if (automation) {
        browser_args += L"--enable-automation ";
    }
    if (handle->autoplay) {
        browser_args += L"--autoplay-policy=no-user-gesture-required ";
    }
    if (opts.proxy_url != nullptr && opts.proxy_url[0] != '\0') {
        browser_args += L"--proxy-server=" + utf8_to_utf16(opts.proxy_url) + L" ";
    }
    HRESULT arg_hr = S_OK;
    if (!browser_args.empty()) {
        arg_hr = env_opts->put_AdditionalBrowserArguments(browser_args.c_str());
    }
    if (harden_mask_out != nullptr) {
        *harden_mask_out = SUCCEEDED(arg_hr) ? ((disable_preconnect ? 1 : 0) | (disable_webrtc ? 2 : 0)) : 0;
    }
    std::vector<ICoreWebView2CustomSchemeRegistration *> regs;
    regs.reserve(handle->custom_schemes.size());
    for (const auto &s : handle->custom_schemes) {
        regs.push_back(new VulpiCustomSchemeReg(utf8_to_utf16(s.c_str())));
    }
    env_opts->SetCustomSchemeRegistrations(static_cast<UINT32>(regs.size()), regs.data());
    for (auto *r : regs) r->Release();

    std::wstring udf = resolve_user_data_folder(user_data_folder, app_id);
    PCWSTR udf_ptr = udf.empty() ? nullptr : udf.c_str();
    auto *env_handler = new EnvironmentHandler(handle, hwnd);
    hr = create_env(nullptr, udf_ptr, static_cast<ICoreWebView2EnvironmentOptions *>(env_opts), env_handler);
    env_handler->Release();
    env_opts->Release();
    if (FAILED(hr)) {
        if (out_hresult != nullptr) *out_hresult = static_cast<long>(hr);
        vulpi_wv2_destroy(handle);
        return nullptr;
    }

    const ULONGLONG deadline = GetTickCount64() + static_cast<ULONGLONG>(timeout_ms > 0 ? timeout_ms : 10000);
    while (!handle->create_done) {
        if (GetTickCount64() >= deadline) {
            if (out_hresult != nullptr) *out_hresult = static_cast<long>(E_ABORT);
            vulpi_wv2_destroy(handle);
            return nullptr;
        }
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            if (msg.message == WM_QUIT) {
                if (out_hresult != nullptr) *out_hresult = static_cast<long>(E_ABORT);
                vulpi_wv2_destroy(handle);
                return nullptr;
            }
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_ALLINPUT);
    }
    if (FAILED(handle->create_hr) || handle->webview == nullptr) {
        if (out_hresult != nullptr) *out_hresult = static_cast<long>(handle->create_hr);
        vulpi_wv2_destroy(handle);
        return nullptr;
    }
    return handle;
}

extern "C" void *vulpi_wv2_create_ex(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv, int min_width,
    int min_height, int resizable, int drag_drop_enabled, int debug,
    int allow_devtools_release, int visible, int exit_on_last, int automation,
    int disable_preconnect, int disable_webrtc, int has_content_rules,
    int graceful_signal_quit, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2OversizeCallback oversize_cb,
    VulpiWv2SchemeCallback scheme_cb, VulpiWv2NavCallback nav_cb,
    VulpiWv2PageLoadCallback page_load_cb, VulpiWv2CloseCallback close_cb,
    VulpiWv2RuleCallback rule_cb, VulpiWv2GeometryCallback geo_cb,
    VulpiWv2DndCallback dnd_cb, int *harden_mask_out, void *ctx,
    int timeout_ms, long *out_hresult) {
    VulpiWindowOptions opts{};
    opts.min_width = min_width;
    opts.min_height = min_height;
    opts.resizable = resizable;
    opts.decorations = 1;
    opts.focused = 1;
    opts.closable = 1;
    opts.minimizable = 1;
    opts.maximizable = 1;
    opts.element_fullscreen = 1;
    return vulpi_wv2_create_with_options(title, width, height, adapter_and_bridge_script,
        user_data_folder, app_id, custom_schemes_csv, &opts, drag_drop_enabled, debug,
        allow_devtools_release, visible, exit_on_last, automation, disable_preconnect,
        disable_webrtc, has_content_rules, graceful_signal_quit, max_payload_bytes,
        callback, oversize_cb, scheme_cb, nav_cb, page_load_cb, close_cb, rule_cb,
        geo_cb, dnd_cb, harden_mask_out, ctx, timeout_ms, out_hresult);
}

extern "C" void *vulpi_wv2_create(const char *title, int width, int height,
    const char *adapter_and_bridge_script, const char *user_data_folder,
    const char *app_id, const char *custom_schemes_csv, int min_width,
    int min_height, int resizable, int drag_drop_enabled, int debug,
    int visible, int exit_on_last, int automation, int disable_preconnect,
    int disable_webrtc, int has_content_rules, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2SchemeCallback scheme_cb,
    VulpiWv2NavCallback nav_cb, VulpiWv2RuleCallback rule_cb,
    VulpiWv2GeometryCallback geo_cb, VulpiWv2DndCallback dnd_cb,
    void *ctx, int timeout_ms, long *out_hresult) {
    return vulpi_wv2_create_ex(title, width, height, adapter_and_bridge_script,
        user_data_folder, app_id, custom_schemes_csv, min_width, min_height,
        resizable, drag_drop_enabled, debug, 0, visible, exit_on_last, automation,
        disable_preconnect, disable_webrtc, has_content_rules, 1, max_payload_bytes,
        callback, nullptr, scheme_cb, nav_cb, nullptr, nullptr, rule_cb, geo_cb,
        dnd_cb, nullptr, ctx, timeout_ms, out_hresult);
}

extern "C" void vulpi_wv2_set_lifecycle_callbacks(void *handle_ptr,
    VulpiWv2LoadFailedCallback load_failed_cb,
    VulpiWv2ProcessTermCallback process_term_cb) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    handle->load_failed_cb = load_failed_cb;
    handle->process_term_cb = process_term_cb;
}

extern "C" void vulpi_wv2_set_payload_limit_hooks(void *handle_ptr, int max_payload_bytes,
    VulpiWv2BodyLimitCallback body_limit_cb) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    if (max_payload_bytes > 0) {
        handle->max_payload_bytes = max_payload_bytes;
    }
    handle->body_limit_cb = body_limit_cb;
}

extern "C" void vulpi_wv2_set_devtools_shortcut(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    handle->devtools_shortcut_enabled = enabled ? 1 : 0;
}

extern "C" void vulpi_wv2_schedule_show_fallback(void *handle_ptr, int timeout_ms) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr || timeout_ms <= 0) return;
    if (IsWindowVisible(handle->hwnd)) return;
    handle->show_fallback_timeout_ms = timeout_ms;
    SetTimer(handle->hwnd, kShowFallbackTimer, static_cast<UINT>(timeout_ms), nullptr);
}

extern "C" void vulpi_wv2_set_content_rules_active(void *handle_ptr, int active) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    int prev = handle->rules_active;
    handle->rules_active = active != 0 ? 1 : 0;
    if (!prev && handle->rules_active && handle->webview != nullptr) {
        handle->webview->AddWebResourceRequestedFilter(L"http://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        handle->webview->AddWebResourceRequestedFilter(L"https://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        handle->webview->AddWebResourceRequestedFilter(L"ws://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        handle->webview->AddWebResourceRequestedFilter(L"wss://*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
        if (handle->scheme_cb == nullptr) {
            auto *res_handler = new WebResourceHandler(handle);
            EventRegistrationToken res_token{};
            handle->webview->add_WebResourceRequested(res_handler, &res_token);
            res_handler->Release();
        }
    }
}

extern "C" void vulpi_wv2_destroy(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return;
    handle->closed = true;
    handle->geo_cb = nullptr;
    handle->dnd_cb = nullptr;
    for (VulpiWv2DropTarget *dt : handle->dnd_targets) {
        if (dt != nullptr) {
            dt->owner = nullptr;
        }
    }
    for (HWND dw : handle->dnd_hwnds) {
        if (dw != nullptr && IsWindow(dw)) {
            RevokeDragDrop(dw);
        }
    }
    handle->dnd_hwnds.clear();
    for (VulpiWv2DropTarget *dt : handle->dnd_targets) {
        if (dt != nullptr) {
            dt->Release();
        }
    }
    handle->dnd_targets.clear();
    clear_pending_popup(handle);
    if (handle->menu_accel != nullptr) {
        DestroyAcceleratorTable(handle->menu_accel);
        handle->menu_accel = nullptr;
    }
    if (handle->icon_big != nullptr) {
        DestroyIcon(handle->icon_big);
        handle->icon_big = nullptr;
    }
    if (handle->icon_small != nullptr) {
        DestroyIcon(handle->icon_small);
        handle->icon_small = nullptr;
    }
    {
        std::lock_guard<std::mutex> lk(g_wv2_handles_mu);
        g_wv2_live_handles.erase(
            std::remove(g_wv2_live_handles.begin(), g_wv2_live_handles.end(), handle),
            g_wv2_live_handles.end());
    }
    tray_remove(handle);
    // Disable the bridge before releasing anything it can reach.
    handle->callback = nullptr;
    handle->oversize_cb = nullptr;
    handle->scheme_cb = nullptr;
    handle->nav_cb = nullptr;
    handle->page_load_cb = nullptr;
    handle->close_cb = nullptr;
    handle->rule_cb = nullptr;
    handle->ctx = nullptr;
    if (handle->controller != nullptr) {
        handle->controller->Close();
        handle->controller->Release();
        handle->controller = nullptr;
    }
    if (handle->webview != nullptr) {
        handle->webview->Release();
        handle->webview = nullptr;
    }
    if (handle->env != nullptr) {
        handle->env->Release();
        handle->env = nullptr;
    }
    if (handle->hwnd != nullptr) {
        SetWindowLongPtrW(handle->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(handle->hwnd);
        handle->hwnd = nullptr;
    }
    vulpi_wv2_maybe_quit(handle);
    delete handle;
}

extern "C" void vulpi_wv2_navigate(void *handle_ptr, const char *url) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->webview == nullptr || url == nullptr) return;
    handle->webview->Navigate(utf8_to_utf16(url).c_str());
}

extern "C" void vulpi_wv2_load_html(void *handle_ptr, const char *html) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->webview == nullptr || html == nullptr) return;
    handle->webview->NavigateToString(utf8_to_utf16(html).c_str());
}

extern "C" void vulpi_wv2_eval(void *handle_ptr, const char *script) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->webview == nullptr || script == nullptr) return;
    HRESULT hr = handle->webview->ExecuteScript(utf8_to_utf16(script).c_str(), nullptr);
    if (FAILED(hr)) {
        fprintf(stderr, "vulpi: windows eval failed (0x%08lx)\n", static_cast<unsigned long>(hr)); // DevSkim: ignore DS154189 (static format string to stderr)
    }
}

extern "C" void vulpi_wv2_eval_result(void *handle_ptr, const char *script,
    VulpiWv2EvalCallback cb, unsigned long long eval_id) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->webview == nullptr || script == nullptr || cb == nullptr) return;
    auto *handler = new ExecuteScriptHandler(cb, eval_id);
    HRESULT hr = handle->webview->ExecuteScript(utf8_to_utf16(script).c_str(), handler);
    handler->Release();
    if (FAILED(hr)) {
        cb(eval_id, "", "webview: ExecuteScript failed");
    }
}

extern "C" void vulpi_wv2_set_title(void *handle_ptr, const char *title) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr || title == nullptr) return;
    SetWindowTextW(handle->hwnd, utf8_to_utf16(title).c_str());
}

extern "C" void vulpi_wv2_show(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    ShowWindow(handle->hwnd, SW_SHOW);
    UpdateWindow(handle->hwnd);
    if (handle->controller != nullptr) handle->controller->put_IsVisible(TRUE);
}

extern "C" void vulpi_wv2_hide(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    ShowWindow(handle->hwnd, SW_HIDE);
    if (handle->controller != nullptr) handle->controller->put_IsVisible(FALSE);
}

extern "C" void vulpi_wv2_focus(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    ShowWindow(handle->hwnd, SW_SHOW);
    SetForegroundWindow(handle->hwnd);
    SetFocus(handle->hwnd);
}

extern "C" int vulpi_wv2_is_focused(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    return GetForegroundWindow() == handle->hwnd ? 1 : 0;
}

extern "C" double vulpi_wv2_scale_factor(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 1.0;
    return static_cast<double>(get_hwnd_dpi(handle->hwnd)) / 96.0;
}

extern "C" void vulpi_wv2_set_size(void *handle_ptr, int w, int h, int logical) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr || w <= 0 || h <= 0) return;
    double sf = logical ? vulpi_wv2_scale_factor(handle_ptr) : 1.0;
    int pw = static_cast<int>(static_cast<double>(w) * sf);
    int ph = static_cast<int>(static_cast<double>(h) * sf);
    if (pw < 1) pw = 1;
    if (ph < 1) ph = 1;
    SetWindowPos(handle->hwnd, nullptr, 0, 0, pw, ph, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    update_bounds(handle);
}

extern "C" void vulpi_wv2_set_position(void *handle_ptr, int x, int y, int logical) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    double sf = logical ? vulpi_wv2_scale_factor(handle_ptr) : 1.0;
    int px = static_cast<int>(static_cast<double>(x) * sf);
    int py = static_cast<int>(static_cast<double>(y) * sf);
    SetWindowPos(handle->hwnd, nullptr, px, py, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

extern "C" void vulpi_wv2_maximize(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle != nullptr && handle->hwnd != nullptr) ShowWindow(handle->hwnd, SW_MAXIMIZE);
}

extern "C" void vulpi_wv2_unmaximize(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle != nullptr && handle->hwnd != nullptr && IsZoomed(handle->hwnd)) {
        ShowWindow(handle->hwnd, SW_RESTORE);
    }
}

extern "C" void vulpi_wv2_minimize(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle != nullptr && handle->hwnd != nullptr) ShowWindow(handle->hwnd, SW_MINIMIZE);
}

extern "C" void vulpi_wv2_unminimize(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle != nullptr && handle->hwnd != nullptr && IsIconic(handle->hwnd)) {
        ShowWindow(handle->hwnd, SW_RESTORE);
    }
}

extern "C" int vulpi_wv2_is_maximized(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    return IsZoomed(handle->hwnd) ? 1 : 0;
}

extern "C" int vulpi_wv2_is_minimized(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    return IsIconic(handle->hwnd) ? 1 : 0;
}

extern "C" int vulpi_wv2_is_fullscreen(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return 0;
    return handle->is_fullscreen ? 1 : 0;
}

extern "C" void vulpi_wv2_set_fullscreen(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    bool want = (enabled != 0);
    if (want == handle->is_fullscreen) return;
    if (want) {
        handle->saved_style = GetWindowLongPtrW(handle->hwnd, GWL_STYLE);
        handle->saved_placement.length = sizeof(WINDOWPLACEMENT);
        GetWindowPlacement(handle->hwnd, &handle->saved_placement);
        HMONITOR mon = MonitorFromWindow(handle->hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        if (GetMonitorInfoW(mon, &mi)) {
            SetWindowLongPtrW(handle->hwnd, GWL_STYLE,
                handle->saved_style & ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW));
            SetWindowPos(handle->hwnd, HWND_TOP,
                mi.rcMonitor.left, mi.rcMonitor.top,
                mi.rcMonitor.right - mi.rcMonitor.left,
                mi.rcMonitor.bottom - mi.rcMonitor.top,
                SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
            handle->is_fullscreen = true;
            update_bounds(handle);
        }
    } else {
        SetWindowLongPtrW(handle->hwnd, GWL_STYLE, handle->saved_style);
        SetWindowPlacement(handle->hwnd, &handle->saved_placement);
        SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        handle->is_fullscreen = false;
        update_bounds(handle);
    }
}

extern "C" void vulpi_wv2_set_decorations(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->decorations = enabled ? 1 : 0;
    DWORD style = vulpi_win_compute_style(handle->decorations, handle->custom_titlebar,
        handle->resizable, handle->minimizable, handle->maximizable);
    if (IsWindowVisible(handle->hwnd)) style |= WS_VISIBLE;
    SetWindowLongPtrW(handle->hwnd, GWL_STYLE, static_cast<LONG_PTR>(style));
    SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    update_bounds(handle);
}

extern "C" void vulpi_wv2_set_always_on_top(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->always_on_top = enabled ? 1 : 0;
    if (enabled) handle->always_on_bottom = 0;
    SetWindowPos(handle->hwnd, enabled ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

extern "C" void vulpi_wv2_set_always_on_bottom(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->always_on_bottom = enabled ? 1 : 0;
    if (enabled) {
        handle->always_on_top = 0;
        SetWindowPos(handle->hwnd, HWND_NOTOPMOST, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        SetWindowPos(handle->hwnd, HWND_BOTTOM, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    } else {
        SetWindowPos(handle->hwnd, HWND_TOP, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
}

extern "C" void vulpi_wv2_set_resizable(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->resizable = enabled ? 1 : 0;
    LONG_PTR style = GetWindowLongPtrW(handle->hwnd, GWL_STYLE);
    if (enabled && handle->decorations && !handle->custom_titlebar) {
        style |= static_cast<LONG_PTR>(WS_THICKFRAME);
    } else {
        style &= ~static_cast<LONG_PTR>(WS_THICKFRAME);
    }
    SetWindowLongPtrW(handle->hwnd, GWL_STYLE, style);
    SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

extern "C" void vulpi_wv2_set_closable(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->closable = enabled ? 1 : 0;
    vulpi_win_apply_closable(handle->hwnd, handle->closable);
}

extern "C" void vulpi_wv2_set_minimizable(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->minimizable = enabled ? 1 : 0;
    LONG_PTR style = GetWindowLongPtrW(handle->hwnd, GWL_STYLE);
    if (enabled) style |= static_cast<LONG_PTR>(WS_MINIMIZEBOX);
    else style &= ~static_cast<LONG_PTR>(WS_MINIMIZEBOX);
    SetWindowLongPtrW(handle->hwnd, GWL_STYLE, style);
    SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

extern "C" void vulpi_wv2_set_maximizable(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    handle->maximizable = enabled ? 1 : 0;
    LONG_PTR style = GetWindowLongPtrW(handle->hwnd, GWL_STYLE);
    if (enabled) style |= static_cast<LONG_PTR>(WS_MAXIMIZEBOX);
    else style &= ~static_cast<LONG_PTR>(WS_MAXIMIZEBOX);
    SetWindowLongPtrW(handle->hwnd, GWL_STYLE, style);
    SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

extern "C" void vulpi_wv2_set_min_size(void *handle_ptr, int w, int h) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return;
    handle->min_width = w > 0 ? w : 0;
    handle->min_height = h > 0 ? h : 0;
}

extern "C" void vulpi_wv2_set_max_size(void *handle_ptr, int w, int h) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return;
    handle->max_width = w > 0 ? w : 0;
    handle->max_height = h > 0 ? h : 0;
}

extern "C" void vulpi_wv2_center(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    HMONITOR mon = MonitorFromWindow(handle->hwnd, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (!GetMonitorInfoW(mon, &mi)) return;
    RECT wr{};
    if (!GetWindowRect(handle->hwnd, &wr)) return;
    int ww = static_cast<int>(wr.right - wr.left);
    int wh = static_cast<int>(wr.bottom - wr.top);
    int cx = mi.rcWork.left + (mi.rcWork.right - mi.rcWork.left - ww) / 2;
    int cy = mi.rcWork.top + (mi.rcWork.bottom - mi.rcWork.top - wh) / 2;
    SetWindowPos(handle->hwnd, nullptr, cx, cy, 0, 0,
        SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

extern "C" void vulpi_wv2_get_geometry(void *handle_ptr, int *inner_w, int *inner_h,
    int *outer_w, int *outer_h, int *outer_x, int *outer_y, double *out_scale) {
    *inner_w = 0; *inner_h = 0;
    *outer_w = 0; *outer_h = 0;
    *outer_x = 0; *outer_y = 0;
    *out_scale = 1.0;
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    *out_scale = vulpi_wv2_scale_factor(handle_ptr);
    RECT cr{};
    if (GetClientRect(handle->hwnd, &cr)) {
        *inner_w = static_cast<int>(cr.right - cr.left);
        *inner_h = static_cast<int>(cr.bottom - cr.top);
    }
    RECT wr{};
    if (GetWindowRect(handle->hwnd, &wr)) {
        *outer_x = static_cast<int>(wr.left);
        *outer_y = static_cast<int>(wr.top);
        *outer_w = static_cast<int>(wr.right - wr.left);
        *outer_h = static_cast<int>(wr.bottom - wr.top);
    }
}

extern "C" int vulpi_wv2_monitor_count(void) {
    return static_cast<int>(collect_win_monitors().size());
}

extern "C" int vulpi_wv2_monitor_at_ex(int idx, int *x, int *y, int *w, int *h,
    int *wx, int *wy, int *ww, int *wh, double *scale, int *is_primary,
    char *name_buf, int name_cap) {
    auto list = collect_win_monitors();
    if (idx < 0 || idx >= static_cast<int>(list.size())) return 0;
    const auto &m = list[static_cast<size_t>(idx)];
    *x = m.x; *y = m.y; *w = m.w; *h = m.h;
    if (wx != nullptr) *wx = m.wx;
    if (wy != nullptr) *wy = m.wy;
    if (ww != nullptr) *ww = m.ww;
    if (wh != nullptr) *wh = m.wh;
    *scale = m.scale; *is_primary = m.primary;
    if (name_buf != nullptr && name_cap > 0) {
        std::snprintf(name_buf, static_cast<size_t>(name_cap), "%s", m.name.c_str());
    }
    return 1;
}

extern "C" int vulpi_wv2_monitor_at(int idx, int *x, int *y, int *w, int *h,
    double *scale, int *is_primary, char *name_buf, int name_cap) {
    return vulpi_wv2_monitor_at_ex(idx, x, y, w, h, nullptr, nullptr, nullptr, nullptr,
        scale, is_primary, name_buf, name_cap);
}

extern "C" void vulpi_wv2_open_devtools_ex(void *handle_ptr, int allow_in_release) {
    (void)allow_in_release;
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->webview == nullptr) return;
#ifdef VULPI_RELEASE
    return;
#else
    ICoreWebView2Settings *settings = nullptr;
    if (SUCCEEDED(handle->webview->get_Settings(&settings)) && settings != nullptr) {
        settings->put_AreDevToolsEnabled(TRUE);
        settings->Release();
    }
    handle->webview->OpenDevToolsWindow();
#endif
}

extern "C" void vulpi_wv2_open_devtools(void *handle_ptr) {
    vulpi_wv2_open_devtools_ex(handle_ptr, 0);
}

extern "C" void *vulpi_wv2_native_window(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    return (handle != nullptr && !handle->closed) ? static_cast<void *>(handle->hwnd) : nullptr;
}

extern "C" void *vulpi_wv2_native_webview(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    return (handle != nullptr && !handle->closed) ? static_cast<void *>(handle->controller) : nullptr;
}

extern "C" int vulpi_wv2_is_visible(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    return IsWindowVisible(handle->hwnd) ? 1 : 0;
}

extern "C" int vulpi_wv2_set_window_icon_file(void *handle_ptr, const char *path) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr || path == nullptr || path[0] == '\0') return 0;
    std::wstring wpath = utf8_to_utf16(path);
    HICON hbig = static_cast<HICON>(LoadImageW(nullptr, wpath.c_str(), IMAGE_ICON,
        GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_LOADFROMFILE));
    HICON hsmall = static_cast<HICON>(LoadImageW(nullptr, wpath.c_str(), IMAGE_ICON,
        GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_LOADFROMFILE));
    if (hbig == nullptr && hsmall == nullptr) return 0;
    if (hbig != nullptr) {
        if (handle->icon_big != nullptr) DestroyIcon(handle->icon_big);
        handle->icon_big = hbig;
        SendMessageW(handle->hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(hbig));
    }
    if (hsmall != nullptr) {
        if (handle->icon_small != nullptr) DestroyIcon(handle->icon_small);
        handle->icon_small = hsmall;
        SendMessageW(handle->hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(hsmall));
    }
    return 1;
}

extern "C" int vulpi_wv2_set_window_icon_rgba(void *handle_ptr, const unsigned char *rgba, int w, int h) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr || rgba == nullptr || w <= 0 || h <= 0) return 0;
    BITMAPV5HEADER bi{};
    bi.bV5Size = sizeof(BITMAPV5HEADER);
    bi.bV5Width = w;
    bi.bV5Height = -h;
    bi.bV5Planes = 1;
    bi.bV5BitCount = 32;
    bi.bV5Compression = BI_BITFIELDS;
    bi.bV5RedMask = 0x00FF0000;
    bi.bV5GreenMask = 0x0000FF00;
    bi.bV5BlueMask = 0x000000FF;
    bi.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC hdc = GetDC(nullptr);
    HBITMAP hbm_color = CreateDIBSection(hdc, reinterpret_cast<BITMAPINFO *>(&bi), DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, hdc);
    if (hbm_color == nullptr || bits == nullptr) {
        if (hbm_color != nullptr) DeleteObject(hbm_color);
        return 0;
    }
    auto *dst = static_cast<unsigned char *>(bits);
    const size_t total = static_cast<size_t>(w) * static_cast<size_t>(h);
    for (size_t i = 0; i < total; ++i) {
        // RGBA -> BGRA
        dst[i * 4 + 0] = rgba[i * 4 + 2];
        dst[i * 4 + 1] = rgba[i * 4 + 1];
        dst[i * 4 + 2] = rgba[i * 4 + 0];
        dst[i * 4 + 3] = rgba[i * 4 + 3];
    }
    HBITMAP hbm_mask = CreateBitmap(w, h, 1, 1, nullptr);
    ICONINFO ii{};
    ii.fIcon = TRUE;
    ii.hbmMask = hbm_mask;
    ii.hbmColor = hbm_color;
    HICON icon = CreateIconIndirect(&ii);
    if (hbm_mask != nullptr) DeleteObject(hbm_mask);
    DeleteObject(hbm_color);
    if (icon == nullptr) return 0;
    if (handle->icon_big != nullptr) DestroyIcon(handle->icon_big);
    handle->icon_big = icon;
    SendMessageW(handle->hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(icon));
    SendMessageW(handle->hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(icon));
    return 1;
}

extern "C" void vulpi_wv2_set_menu_hooks(void *handle_ptr, VulpiMenuCheckToggleFn check_fn,
    void *check_ctx, const char *closed_script) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return;
    handle->check_toggle_fn = check_fn;
    handle->check_toggle_ctx = check_ctx;
    handle->menu_closed_script = closed_script != nullptr ? closed_script : "";
}

extern "C" int vulpi_wv2_is_closed(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return 1;
    return handle->closed ? 1 : 0;
}

extern "C" void vulpi_wv2_run(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (handle->menu_accel != nullptr && handle->hwnd != nullptr &&
            TranslateAcceleratorW(handle->hwnd, handle->menu_accel, &msg)) {
            continue;
        }
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
        if (handle->closed && g_wv2_open_windows.load() <= 0) break;
    }
}

static void rebuild_win32_accels(VulpiWv2Handle *handle) {
    if (handle == nullptr) return;
    if (handle->menu_accel != nullptr) {
        DestroyAcceleratorTable(handle->menu_accel);
        handle->menu_accel = nullptr;
    }
    std::vector<ACCEL> accels;
    const size_t n = handle->menu_accels.size();
    for (size_t i = 0; i < n; ++i) {
        if (i < handle->menu_kinds.size() && handle->menu_kinds[i] != 0) continue;
        if (i < handle->menu_enabled.size() && handle->menu_enabled[i] == 0) continue;
        if (i < handle->menu_accel_modes.size() && handle->menu_accel_modes[i] != 0) continue;
        if (i < handle->menu_parents.size() && handle->menu_parents[i] == nullptr) continue;
        if (handle->menu_accels[i].empty()) continue;
        ACCEL ac{};
        if (parse_win32_accel(handle->menu_accels[i].c_str(), static_cast<UINT>(i + 1), &ac)) {
            accels.push_back(ac);
        }
    }
    if (!accels.empty()) {
        handle->menu_accel = CreateAcceleratorTableW(accels.data(), static_cast<int>(accels.size()));
    }
}

static size_t find_win32_menu_index(const VulpiWv2Handle *handle, const char *id) {
    if (handle == nullptr || id == nullptr || id[0] == '\0') return static_cast<size_t>(-1);
    for (size_t i = 0; i < handle->menu_ids.size(); ++i) {
        if (handle->menu_ids[i] == id &&
            i < handle->menu_parents.size() && handle->menu_parents[i] != nullptr) {
            return i;
        }
    }
    return static_cast<size_t>(-1);
}

extern "C" int vulpi_wv2_menu_set(void *handle_ptr,
    const VulpiMenuEntry *entries, int count) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || !IsWindow(handle->hwnd)) return 0;
    std::vector<std::string> scripts;
    std::vector<int> roles;
    std::vector<int> emit_events;
    std::vector<std::string> abouts;
    std::vector<std::string> ids;
    std::vector<int> is_checks;
    std::vector<int> checkeds;
    std::vector<ACCEL> accels;
    std::vector<int> kinds;
    std::vector<int> enableds;
    std::vector<std::string> labels;
    std::vector<std::string> accels_canon;
    std::vector<HMENU> parents_hmenu;
    std::vector<UINT> positions;
    std::vector<int> accel_modes;
    HMENU menu = count > 0
        ? build_native_menu(entries, count, true, scripts, roles, emit_events, abouts,
            ids, is_checks, checkeds, accels, &kinds, &enableds, &labels,
            &accels_canon, &parents_hmenu, &positions, &accel_modes)
        : nullptr;
    if (count > 0 && menu == nullptr) return 0;
    HMENU old = GetMenu(handle->hwnd);
    if (!SetMenu(handle->hwnd, menu)) {
        if (menu != nullptr) DestroyMenu(menu);
        return 0;
    }
    if (old != nullptr) DestroyMenu(old);
    if (handle->menu_accel != nullptr) {
        DestroyAcceleratorTable(handle->menu_accel);
        handle->menu_accel = nullptr;
    }
    if (!accels.empty()) {
        handle->menu_accel = CreateAcceleratorTableW(accels.data(), static_cast<int>(accels.size()));
    }
    handle->menu_scripts = std::move(scripts);
    handle->menu_roles = std::move(roles);
    handle->menu_emit_event_only = std::move(emit_events);
    handle->menu_about = std::move(abouts);
    handle->menu_ids = std::move(ids);
    handle->menu_is_check = std::move(is_checks);
    handle->menu_checked = std::move(checkeds);
    handle->menu_kinds = std::move(kinds);
    handle->menu_enabled = std::move(enableds);
    handle->menu_labels = std::move(labels);
    handle->menu_accels = std::move(accels_canon);
    handle->menu_accel_modes = std::move(accel_modes);
    handle->menu_parents = std::move(parents_hmenu);
    handle->menu_positions = std::move(positions);
    DrawMenuBar(handle->hwnd);
    update_bounds(handle);
    return 1;
}

extern "C" int vulpi_wv2_menu_update_item_enabled(void *handle_ptr, const char *id, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || !IsWindow(handle->hwnd)) return 0;
    HMENU root = GetMenu(handle->hwnd);
    if (root == nullptr) return 0;
    size_t idx = find_win32_menu_index(handle, id);
    if (idx == static_cast<size_t>(-1)) return 0;
    UINT flags = enabled ? MF_ENABLED : MF_GRAYED;
    if (idx < handle->menu_kinds.size() && handle->menu_kinds[idx] == 1) {
        EnableMenuItem(handle->menu_parents[idx], handle->menu_positions[idx], MF_BYPOSITION | flags);
    } else {
        EnableMenuItem(root, static_cast<UINT>(idx + 1), MF_BYCOMMAND | flags);
    }
    if (idx < handle->menu_enabled.size()) {
        handle->menu_enabled[idx] = enabled ? 1 : 0;
    }
    rebuild_win32_accels(handle);
    DrawMenuBar(handle->hwnd);
    return 1;
}

extern "C" int vulpi_wv2_menu_update_item_checked(void *handle_ptr, const char *id, int checked) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || !IsWindow(handle->hwnd)) return 0;
    HMENU root = GetMenu(handle->hwnd);
    if (root == nullptr) return 0;
    size_t idx = find_win32_menu_index(handle, id);
    if (idx == static_cast<size_t>(-1) || (idx < handle->menu_kinds.size() && handle->menu_kinds[idx] != 0)) {
        return 0;
    }
    CheckMenuItem(root, static_cast<UINT>(idx + 1), MF_BYCOMMAND | (checked ? MF_CHECKED : MF_UNCHECKED));
    if (idx < handle->menu_checked.size()) {
        handle->menu_checked[idx] = checked ? 1 : 0;
    }
    DrawMenuBar(handle->hwnd);
    return 1;
}

extern "C" int vulpi_wv2_menu_update_item_accelerator(void *handle_ptr, const char *id, const char *accel) {
    const char *ids_arr[1] = { id };
    const char *accels_arr[1] = { accel != nullptr ? accel : "" };
    return vulpi_wv2_menu_update_accelerators(handle_ptr, ids_arr, accels_arr, 1);
}

extern "C" int vulpi_wv2_menu_update_accelerators(void *handle_ptr, const char * const *ids,
    const char * const *accels, int count) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || !IsWindow(handle->hwnd)) return 0;
    if (count <= 0) return 1;
    if (ids == nullptr || accels == nullptr) return 0;
    HMENU root = GetMenu(handle->hwnd);
    if (root == nullptr) return 0;
    std::vector<size_t> target_indices(static_cast<size_t>(count));
    for (int k = 0; k < count; ++k) {
        size_t idx = find_win32_menu_index(handle, ids[k]);
        if (idx == static_cast<size_t>(-1) ||
            (idx < handle->menu_kinds.size() && handle->menu_kinds[idx] != 0)) {
            return 0;
        }
        const char *a = accels[k];
        if (a != nullptr && a[0] != '\0') {
            ACCEL tmp{};
            if (!parse_win32_accel(a, static_cast<UINT>(idx + 1), &tmp)) {
                return 0;
            }
        }
        target_indices[static_cast<size_t>(k)] = idx;
    }
    for (int k = 0; k < count; ++k) {
        size_t idx = target_indices[static_cast<size_t>(k)];
        const char *a = accels[k] != nullptr ? accels[k] : "";
        if (idx < handle->menu_accels.size()) {
            handle->menu_accels[idx] = a;
        }
        std::wstring new_label = literal_menu_label(
            idx < handle->menu_labels.size() ? handle->menu_labels[idx].c_str() : "",
            a);
        MENUITEMINFOW mii{};
        mii.cbSize = sizeof(mii);
        mii.fMask = MIIM_STRING;
        mii.dwTypeData = const_cast<LPWSTR>(new_label.c_str());
        SetMenuItemInfoW(root, static_cast<UINT>(idx + 1), FALSE, &mii);
    }
    rebuild_win32_accels(handle);
    DrawMenuBar(handle->hwnd);
    return 1;
}

extern "C" int vulpi_wv2_menu_popup_at(void *handle_ptr,
    const VulpiMenuEntry *entries, int count, int has_pos, double x, double y,
    const char *closed_script) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || !IsWindow(handle->hwnd) ||
        count <= 0 || handle->pending_popup != nullptr) return 0;
    std::vector<std::string> scripts;
    std::vector<int> roles;
    std::vector<int> emit_events;
    std::vector<std::string> abouts;
    std::vector<std::string> ids;
    std::vector<int> is_checks;
    std::vector<int> checkeds;
    std::vector<ACCEL> accels;
    HMENU menu = build_native_menu(entries, count, false, scripts, roles, emit_events, abouts, ids, is_checks, checkeds, accels);
    if (menu == nullptr) return 0;
    handle->pending_popup = menu;
    handle->popup_scripts = std::move(scripts);
    handle->popup_roles = std::move(roles);
    handle->popup_emit_event_only = std::move(emit_events);
    handle->popup_about = std::move(abouts);
    handle->popup_ids = std::move(ids);
    handle->popup_is_check = std::move(is_checks);
    handle->popup_checked = std::move(checkeds);
    handle->popup_has_pos = has_pos;
    handle->popup_x = x;
    handle->popup_y = y;
    handle->popup_closed_script = closed_script != nullptr ? closed_script : "";
    if (!PostMessageW(handle->hwnd, kPopupMessage, 0, 0)) {
        clear_pending_popup(handle);
        return 0;
    }
    return 1;
}

extern "C" int vulpi_wv2_menu_popup(void *handle_ptr,
    const VulpiMenuEntry *entries, int count) {
    return vulpi_wv2_menu_popup_at(handle_ptr, entries, count, 0, 0.0, 0.0, nullptr);
}

extern "C" void vulpi_wv2_dispatch_main(VulpiWv2DispatchFn fn, void *data) {
    if (fn == nullptr) return;
    HWND target = g_dispatch_hwnd.load();
    if (target == nullptr) {
        vulpi_wv2_init_dispatcher();
        target = g_dispatch_hwnd.load();
    }
    if (target != nullptr) {
        PostMessageW(target, WM_VULPI_DISPATCH, reinterpret_cast<WPARAM>(fn),
            reinterpret_cast<LPARAM>(data));
    }
}

extern "C" int vulpi_wv2_bounds_get(void *ptr, int *x, int *y, int *w, int *h, int *position) {
    auto *handle = static_cast<VulpiWv2Handle *>(ptr);
    if (!handle || handle->closed || !IsWindow(handle->hwnd) ||
        IsIconic(handle->hwnd) || IsZoomed(handle->hwnd)) return 0;
    RECT frame{};
    if (!GetWindowRect(handle->hwnd, &frame)) return 0;
    *x = frame.left; *y = frame.top;
    *w = frame.right - frame.left; *h = frame.bottom - frame.top; *position = 1;
    return 1;
}
extern "C" int vulpi_wv2_bounds_set(void *ptr, int x, int y, int w, int h, int position) {
    auto *handle = static_cast<VulpiWv2Handle *>(ptr);
    if (!handle || handle->closed || !IsWindow(handle->hwnd) ||
        IsIconic(handle->hwnd) || IsZoomed(handle->hwnd)) return 0;
    RECT desired{x, y, x + w, y + h};
    if (!position && !GetWindowRect(handle->hwnd, &desired)) return 0;
    HMONITOR monitor = MonitorFromRect(&desired, MONITOR_DEFAULTTONEAREST);
    MONITORINFO info{}; info.cbSize = sizeof(info);
    if (!monitor || !GetMonitorInfoW(monitor, &info)) return 0;
    const RECT &area = info.rcWork;
    if (w > area.right - area.left) w = area.right - area.left;
    if (h > area.bottom - area.top) h = area.bottom - area.top;
    x = desired.left; y = desired.top;
    if (x < area.left) x = area.left;
    if (y < area.top) y = area.top;
    if (x + w > area.right) x = area.right - w;
    if (y + h > area.bottom) y = area.bottom - h;
    return SetWindowPos(handle->hwnd, nullptr, x, y, w, h,
        SWP_NOZORDER | SWP_NOACTIVATE) ? 1 : 0;
}
extern "C" int vulpi_wv2_run_tray_ex(void *handle_ptr, const char *icon_name,
                                     const unsigned char *icon_png, int icon_png_len,
                                     const char *tooltip,
                                     const VulpiTrayMenuItem *items, int item_count,
                                     int close_to_tray,
                                     VulpiTrayActionCb action_cb, void *action_ctx) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (!handle || handle->closed || !handle->hwnd || handle->tray_mode)
        return 0;
    HICON icon = nullptr;
    bool owns_icon = false;
    if (icon_png != nullptr && icon_png_len > 0) {
        icon = CreateIconFromResourceEx(
            const_cast<PBYTE>(static_cast<const BYTE *>(icon_png)),
            static_cast<DWORD>(icon_png_len),
            TRUE, 0x00030000, 32, 32, LR_DEFAULTCOLOR);
        if (icon != nullptr) owns_icon = true;
    }
    if (!icon) {
        const std::wstring name = utf8_to_utf16(icon_name ? icon_name : "");
        LPCWSTR resource = nullptr;
        if (name == L"application-x-executable") resource = IDI_APPLICATION;
        else if (name == L"dialog-information") resource = IDI_INFORMATION;
        else if (name == L"dialog-warning") resource = IDI_WARNING;
        else if (name == L"dialog-error") resource = IDI_ERROR;
        else if (icon_png != nullptr && icon_png_len > 0) resource = IDI_APPLICATION;
        if (!resource) return 0;
        icon = LoadIconW(nullptr, resource); // shared system icon; do not destroy
    }
    if (!icon) return 0;
    const std::wstring tip = utf8_to_utf16(tooltip ? tooltip : "");
    if (tip.empty()) {
        if (owns_icon) DestroyIcon(icon);
        return 0;
    }
    handle->tray = {};
    handle->tray.cbSize = sizeof(handle->tray);
    handle->tray.hWnd = handle->hwnd;
    handle->tray.uID = 1;
    handle->tray.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    handle->tray.uCallbackMessage = kTrayMessage;
    handle->tray.hIcon = icon;
    handle->tray_owns_icon = owns_icon;
    handle->tray_close_to_tray = close_to_tray != 0;
    handle->tray_action_cb = action_cb;
    handle->tray_action_ctx = action_ctx;
    handle->tray_items.clear();
    if (items != nullptr && item_count > 0) {
        handle->tray_items.reserve(static_cast<size_t>(item_count));
        for (int i = 0; i < item_count; ++i) {
            VulpiWv2Handle::TrayItem ti;
            ti.id = items[i].id ? items[i].id : "";
            ti.label = items[i].label ? items[i].label : "";
            ti.kind = items[i].kind;
            ti.enabled = items[i].enabled != 0;
            handle->tray_items.push_back(std::move(ti));
        }
    }
    tray_copy_tooltip(handle->tray, tooltip);
    handle->taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
    if (!tray_add(handle)) {
        if (owns_icon) {
            DestroyIcon(icon);
            handle->tray.hIcon = nullptr;
            handle->tray_owns_icon = false;
        }
        return 0;
    }
    handle->tray_mode = true;
    handle->tray_timer = SetTimer(handle->hwnd, kTrayTimer, 1000, nullptr);
    if (!handle->tray_timer) {
        tray_remove(handle);
        return 0;
    }
    g_vulpi_win_active_tray.store(handle);
    vulpi_wv2_run(handle);
    tray_remove(handle);
    return 1;
}

extern "C" int vulpi_wv2_run_tray(void *handle_ptr, const char *icon_name,
                                  const char *tooltip) {
    return vulpi_wv2_run_tray_ex(handle_ptr, icon_name, nullptr, 0, tooltip,
                                 nullptr, 0, 1, nullptr, nullptr);
}

extern "C" int vulpi_wv2_tray_is_active(void) {
    return g_vulpi_win_active_tray.load() != nullptr ? 1 : 0;
}

extern "C" void vulpi_wv2_tray_update_menu(const VulpiTrayMenuItem *items, int count) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    auto *copy = new std::vector<VulpiWv2Handle::TrayItem>();
    if (items != nullptr && count > 0) {
        copy->reserve(static_cast<size_t>(count));
        for (int i = 0; i < count; ++i) {
            VulpiWv2Handle::TrayItem ti;
            ti.id = items[i].id ? items[i].id : "";
            ti.label = items[i].label ? items[i].label : "";
            ti.kind = items[i].kind;
            ti.enabled = items[i].enabled != 0;
            copy->push_back(std::move(ti));
        }
    }
    vulpi_wv2_dispatch_main([](void *data) {
        auto *vec = static_cast<std::vector<VulpiWv2Handle::TrayItem> *>(data);
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_mode && !handle->closed) {
            handle->tray_items = std::move(*vec);
        }
        delete vec;
    }, copy);
}

extern "C" void vulpi_wv2_tray_update_tooltip(const char *tooltip) {
    if (g_vulpi_win_active_tray.load() == nullptr || tooltip == nullptr) return;
    auto *copy = new std::string(tooltip);
    vulpi_wv2_dispatch_main([](void *data) {
        auto *tip = static_cast<std::string *>(data);
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_active && !handle->closed) {
            tray_copy_tooltip(handle->tray, tip->c_str());
            Shell_NotifyIconW(NIM_MODIFY, &handle->tray);
        }
        delete tip;
    }, copy);
}

extern "C" void vulpi_wv2_tray_set_close_to_tray(int enabled) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    vulpi_wv2_dispatch_main([](void *data) {
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_mode && !handle->closed) {
            handle->tray_close_to_tray = (data != nullptr);
        }
    }, enabled ? reinterpret_cast<void *>(1) : nullptr);
}

extern "C" void vulpi_wv2_tray_show(void) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    vulpi_wv2_dispatch_main([](void *) {
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_mode && !handle->closed) {
            tray_show(handle);
        }
    }, nullptr);
}

extern "C" void vulpi_wv2_tray_hide(void) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    vulpi_wv2_dispatch_main([](void *) {
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_mode && !handle->closed) {
            tray_hide(handle);
        }
    }, nullptr);
}

extern "C" void vulpi_wv2_tray_toggle(void) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    vulpi_wv2_dispatch_main([](void *) {
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle == nullptr || !handle->tray_mode || handle->closed || !handle->hwnd) return;
        if (IsWindowVisible(handle->hwnd)) {
            tray_hide(handle);
        } else {
            tray_show(handle);
        }
    }, nullptr);
}

extern "C" void vulpi_wv2_tray_quit(void) {
    if (g_vulpi_win_active_tray.load() == nullptr) return;
    vulpi_wv2_dispatch_main([](void *) {
        VulpiWv2Handle *handle = g_vulpi_win_active_tray.load();
        if (handle != nullptr && handle->tray_mode) {
            handle->closed = true;
            PostQuitMessage(0);
        }
    }, nullptr);
}

class VulpiCapturePreviewHandler final : public ICoreWebView2CapturePreviewCompletedHandler {
    std::atomic<long> ref_{1};
    bool *done_;
    HRESULT *hr_out_;
public:
    VulpiCapturePreviewHandler(bool *done, HRESULT *hr_out) : done_(done), hr_out_(hr_out) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (!ppv) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2CapturePreviewCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2CapturePreviewCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref_); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref_;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT errorCode) override {
        if (hr_out_) *hr_out_ = errorCode;
        if (done_) *done_ = true;
        return S_OK;
    }
};

extern "C" void vulpi_wv2_free_bytes(void *ptr) {
    if (ptr != nullptr) std::free(ptr);
}

extern "C" int vulpi_wv2_capture_snapshot(void *handle_ptr, int format_code, int quality,
                                          void **out_ptr, int *out_len) {
    if (out_ptr) *out_ptr = nullptr;
    if (out_len) *out_len = 0;
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (!handle || handle->closed || !handle->webview || !out_ptr || !out_len) return 0;
    (void)quality;
    IStream *stream = nullptr;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)) || stream == nullptr) {
        return 0;
    }
    bool done = false;
    HRESULT cb_hr = E_FAIL;
    auto *cb = new VulpiCapturePreviewHandler(&done, &cb_hr);
    COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT fmt = (format_code == 1)
        ? COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_JPEG
        : COREWEBVIEW2_CAPTURE_PREVIEW_IMAGE_FORMAT_PNG;
    HRESULT hr = handle->webview->CapturePreview(fmt, stream, cb);
    cb->Release();
    if (FAILED(hr)) {
        stream->Release();
        return 0;
    }
    ULONGLONG start = GetTickCount64();
    while (!done && (GetTickCount64() - start) < 10000ULL) {
        MSG msg{};
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (!done) Sleep(2);
    }
    if (!done || FAILED(cb_hr)) {
        stream->Release();
        return 0;
    }
    STATSTG stat{};
    if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart == 0
        || stat.cbSize.QuadPart > 64ULL * 1024ULL * 1024ULL) {
        stream->Release();
        return 0;
    }
    ULONG size = static_cast<ULONG>(stat.cbSize.QuadPart);
    LARGE_INTEGER zero{};
    stream->Seek(zero, STREAM_SEEK_SET, nullptr);
    void *buf = std::calloc(size, 1);
    if (!buf) {
        stream->Release();
        return 0;
    }
    ULONG read_total = 0;
    while (read_total < size) {
        ULONG chunk = 0;
        if (FAILED(stream->Read(static_cast<char *>(buf) + read_total, size - read_total, &chunk)) || chunk == 0) {
            break;
        }
        read_total += chunk;
    }
    stream->Release();
    if (read_total == 0) {
        std::free(buf);
        return 0;
    }
    *out_ptr = buf;
    *out_len = static_cast<int>(read_total);
    return 1;
}

// --- Wave 4 Track 1: Windows Polish, Events, Theme, Taskbar, and Attributes ---

namespace {

// Minimal COM vtable mirror for ITaskbarList3 so MinGW SDK version differences do not break builds.
struct VulpiITaskbarList3 : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE HrInit() = 0;
    virtual HRESULT STDMETHODCALLTYPE AddTab(HWND hwnd) = 0;
    virtual HRESULT STDMETHODCALLTYPE DeleteTab(HWND hwnd) = 0;
    virtual HRESULT STDMETHODCALLTYPE ActivateTab(HWND hwnd) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetActiveAlt(HWND hwnd) = 0;
    virtual HRESULT STDMETHODCALLTYPE MarkFullscreenWindow(HWND hwnd, BOOL fFullscreen) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetProgressValue(HWND hwnd, ULONGLONG ullCompleted, ULONGLONG ullTotal) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetProgressState(HWND hwnd, int tbpFlags) = 0;
    virtual HRESULT STDMETHODCALLTYPE RegisterTab(HWND hwndTab, HWND hwndMDI) = 0;
    virtual HRESULT STDMETHODCALLTYPE UnregisterTab(HWND hwndTab) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetTabOrder(HWND hwndTab, HWND hwndInsertBefore) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetTabActive(HWND hwndTab, HWND hwndMDI, DWORD dwReserved) = 0;
    virtual HRESULT STDMETHODCALLTYPE ThumbBarAddButtons(HWND hwnd, UINT cButtons, void *pButton) = 0;
    virtual HRESULT STDMETHODCALLTYPE ThumbBarUpdateButtons(HWND hwnd, UINT cButtons, void *pButton) = 0;
    virtual HRESULT STDMETHODCALLTYPE ThumbBarSetImageList(HWND hwnd, void *himl) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetOverlayIcon(HWND hwnd, HICON hIcon, LPCWSTR pszDescription) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetThumbnailTooltip(HWND hwnd, LPCWSTR pszTip) = 0;
    virtual HRESULT STDMETHODCALLTYPE SetThumbnailClip(HWND hwnd, RECT *prcClip) = 0;
};

static const CLSID kClsidTaskbarList = {
    0x56fdf344, 0xfd6d, 0x11d0, {0x95, 0x8a, 0x00, 0x60, 0x97, 0xc9, 0xa0, 0x90}
};
static const IID kIidTaskbarList3 = {
    0xea1afb91, 0x9e28, 0x4b86, {0x90, 0xe9, 0x9e, 0x9f, 0x8a, 0x5e, 0xef, 0xaf}
};

static VulpiITaskbarList3 *vulpi_win_get_taskbar(VulpiWv2Handle *handle) {
    if (handle == nullptr) return nullptr;
    if (handle->taskbar_list != nullptr) {
        return static_cast<VulpiITaskbarList3 *>(handle->taskbar_list);
    }
    VulpiITaskbarList3 *tb = nullptr;
    if (SUCCEEDED(CoCreateInstance(kClsidTaskbarList, nullptr, CLSCTX_INPROC_SERVER,
        kIidTaskbarList3, reinterpret_cast<void **>(&tb))) && tb != nullptr) {
        if (SUCCEEDED(tb->HrInit())) {
            handle->taskbar_list = tb;
            return tb;
        }
        tb->Release();
    }
    return nullptr;
}

static HRESULT vulpi_dwm_set_attr(HWND hwnd, DWORD attr, const void *val, DWORD size) {
    using DwmSetAttrFn = HRESULT(WINAPI *)(HWND, DWORD, LPCVOID, DWORD);
    static HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
    static auto fn = dwmapi != nullptr
        ? reinterpret_cast<DwmSetAttrFn>(GetProcAddress(dwmapi, "DwmSetWindowAttribute"))
        : nullptr;
    if (fn == nullptr) return E_NOTIMPL;
    return fn(hwnd, attr, val, size);
}

static int vulpi_win_system_is_dark() {
    HKEY key = nullptr;
    DWORD value = 1;
    DWORD size = sizeof(value);
    if (RegOpenKeyExW(HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        0, KEY_READ, &key) == ERROR_SUCCESS) {
        RegQueryValueExW(key, L"AppsUseLightTheme", nullptr, nullptr,
            reinterpret_cast<LPBYTE>(&value), &size);
        RegCloseKey(key);
    }
    return value == 0 ? 1 : 0;
}

static HICON vulpi_win_create_hicon_rgba(const unsigned char *rgba, int w, int h) {
    if (rgba == nullptr || w <= 0 || h <= 0) return nullptr;
    BITMAPV5HEADER bi{};
    bi.bV5Size = sizeof(BITMAPV5HEADER);
    bi.bV5Width = w;
    bi.bV5Height = -h;
    bi.bV5Planes = 1;
    bi.bV5BitCount = 32;
    bi.bV5Compression = BI_BITFIELDS;
    bi.bV5RedMask = 0x00FF0000;
    bi.bV5GreenMask = 0x0000FF00;
    bi.bV5BlueMask = 0x000000FF;
    bi.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC hdc = GetDC(nullptr);
    HBITMAP color_bmp = CreateDIBSection(hdc, reinterpret_cast<BITMAPINFO *>(&bi),
        DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, hdc);
    if (color_bmp == nullptr || bits == nullptr) {
        if (color_bmp != nullptr) DeleteObject(color_bmp);
        return nullptr;
    }
    auto *dst = static_cast<unsigned char *>(bits);
    int px_count = w * h;
    for (int i = 0; i < px_count; ++i) {
        dst[i * 4 + 0] = rgba[i * 4 + 2];
        dst[i * 4 + 1] = rgba[i * 4 + 1];
        dst[i * 4 + 2] = rgba[i * 4 + 0];
        dst[i * 4 + 3] = rgba[i * 4 + 3];
    }
    HBITMAP mask_bmp = CreateBitmap(w, h, 1, 1, nullptr);
    ICONINFO ii{};
    ii.fIcon = TRUE;
    ii.hbmMask = mask_bmp;
    ii.hbmColor = color_bmp;
    HICON icon = CreateIconIndirect(&ii);
    if (mask_bmp != nullptr) DeleteObject(mask_bmp);
    DeleteObject(color_bmp);
    return icon;
}

} // namespace

extern "C" void vulpi_wv2_set_polish_callbacks(void *handle_ptr, VulpiWv2FocusCallback focus_cb,
    VulpiWv2ScaleCallback scale_cb, VulpiWv2ThemeCallback theme_cb,
    VulpiWv2DestroyedCallback destroyed_cb) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr) return;
    handle->focus_cb = focus_cb;
    handle->scale_cb = scale_cb;
    handle->theme_cb = theme_cb;
    handle->destroyed_cb = destroyed_cb;
}

extern "C" int vulpi_wv2_start_dragging(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    POINT pt{};
    GetCursorPos(&pt);
    ReleaseCapture();
    PostMessageW(handle->hwnd, WM_NCLBUTTONDOWN, HTCAPTION, MAKELPARAM(pt.x, pt.y));
    return 1;
}

extern "C" int vulpi_wv2_start_resize_dragging(void *handle_ptr, int dir) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    WPARAM ht = HTBOTTOMRIGHT;
    switch (dir) {
        case 0: ht = HTRIGHT; break;
        case 1: ht = HTTOP; break;
        case 2: ht = HTTOPRIGHT; break;
        case 3: ht = HTTOPLEFT; break;
        case 4: ht = HTBOTTOM; break;
        case 5: ht = HTBOTTOMRIGHT; break;
        case 6: ht = HTBOTTOMLEFT; break;
        case 7: ht = HTLEFT; break;
        default: return 0;
    }
    POINT pt{};
    GetCursorPos(&pt);
    ReleaseCapture();
    PostMessageW(handle->hwnd, WM_NCLBUTTONDOWN, ht, MAKELPARAM(pt.x, pt.y));
    return 1;
}

extern "C" int vulpi_wv2_get_theme(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle != nullptr && (handle->theme_override == 1 || handle->theme_override == 2)) {
        return handle->theme_override;
    }
    return vulpi_win_system_is_dark() ? 2 : 1;
}

extern "C" void vulpi_wv2_set_theme(void *handle_ptr, int theme_code) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return;
    handle->theme_override = theme_code;
    int dark = (theme_code == 2) ? 1 : (theme_code == 1 ? 0 : vulpi_win_system_is_dark());
    BOOL use_dark = dark ? TRUE : FALSE;
    // DWMWA_USE_IMMERSIVE_DARK_MODE = 20 (Win10 20H1+/Win11), fallback 19 (Win10 1903-1909).
    if (FAILED(vulpi_dwm_set_attr(handle->hwnd, 20, &use_dark, sizeof(use_dark)))) {
        vulpi_dwm_set_attr(handle->hwnd, 19, &use_dark, sizeof(use_dark));
    }
#ifdef __ICoreWebView2_13_INTERFACE_DEFINED__
    if (handle->webview != nullptr) {
        ICoreWebView2_13 *wv13 = nullptr;
        if (SUCCEEDED(handle->webview->QueryInterface(IID_ICoreWebView2_13,
            reinterpret_cast<void **>(&wv13))) && wv13 != nullptr) {
            ICoreWebView2Profile *profile = nullptr;
            if (SUCCEEDED(wv13->get_Profile(&profile)) && profile != nullptr) {
                COREWEBVIEW2_PREFERRED_COLOR_SCHEME scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_AUTO;
                if (theme_code == 1) scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_LIGHT;
                else if (theme_code == 2) scheme = COREWEBVIEW2_PREFERRED_COLOR_SCHEME_DARK;
                profile->put_PreferredColorScheme(scheme);
                profile->Release();
            }
            wv13->Release();
        }
    }
#endif
    if (dark != handle->last_theme_dark) {
        handle->last_theme_dark = dark;
        if (handle->theme_cb != nullptr) {
            handle->theme_cb(handle->ctx, dark);
        }
    }
}

extern "C" int vulpi_wv2_set_progress_bar(void *handle_ptr, int status, int progress) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    VulpiITaskbarList3 *tb = vulpi_win_get_taskbar(handle);
    if (tb == nullptr) return 0;
    int flag = 0; // TBPF_NOPROGRESS
    switch (status) {
        case 0: flag = 0x0; break; // TBPF_NOPROGRESS
        case 1: flag = 0x2; break; // TBPF_NORMAL
        case 2: flag = 0x1; break; // TBPF_INDETERMINATE
        case 3: flag = 0x8; break; // TBPF_PAUSED
        case 4: flag = 0x4; break; // TBPF_ERROR
        default: return 0;
    }
    tb->SetProgressState(handle->hwnd, flag);
    if (status == 1 || status == 3 || status == 4) {
        int clamped = progress < 0 ? 0 : (progress > 100 ? 100 : progress);
        tb->SetProgressValue(handle->hwnd, static_cast<ULONGLONG>(clamped), 100ULL);
    }
    return 1;
}

extern "C" int vulpi_wv2_set_overlay_icon_file(void *handle_ptr, const char *path) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr || path == nullptr) return 0;
    VulpiITaskbarList3 *tb = vulpi_win_get_taskbar(handle);
    if (tb == nullptr) return 0;
    std::wstring wpath = utf8_to_utf16(path);
    HICON icon = static_cast<HICON>(LoadImageW(nullptr, wpath.c_str(), IMAGE_ICON, 16, 16,
        LR_LOADFROMFILE));
    if (icon == nullptr) return 0;
    HRESULT hr = tb->SetOverlayIcon(handle->hwnd, icon, L"");
    if (handle->overlay_icon != nullptr) DestroyIcon(handle->overlay_icon);
    handle->overlay_icon = icon;
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" int vulpi_wv2_set_overlay_icon_rgba(void *handle_ptr, const unsigned char *rgba, int w, int h) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    VulpiITaskbarList3 *tb = vulpi_win_get_taskbar(handle);
    if (tb == nullptr) return 0;
    HICON icon = vulpi_win_create_hicon_rgba(rgba, w, h);
    if (icon == nullptr) return 0;
    HRESULT hr = tb->SetOverlayIcon(handle->hwnd, icon, L"");
    if (handle->overlay_icon != nullptr) DestroyIcon(handle->overlay_icon);
    handle->overlay_icon = icon;
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" void vulpi_wv2_clear_overlay_icon(void *handle_ptr) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    VulpiITaskbarList3 *tb = vulpi_win_get_taskbar(handle);
    if (tb != nullptr) {
        tb->SetOverlayIcon(handle->hwnd, nullptr, L"");
    }
    if (handle->overlay_icon != nullptr) {
        DestroyIcon(handle->overlay_icon);
        handle->overlay_icon = nullptr;
    }
}

extern "C" void vulpi_wv2_request_user_attention(void *handle_ptr, int kind) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return;
    FLASHWINFO fi{};
    fi.cbSize = sizeof(fi);
    fi.hwnd = handle->hwnd;
    if (kind == 1) {
        fi.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
        fi.uCount = 0;
    } else if (kind == 2) {
        fi.dwFlags = FLASHW_TRAY;
        fi.uCount = 3;
    } else {
        fi.dwFlags = FLASHW_STOP;
        fi.uCount = 0;
    }
    FlashWindowEx(&fi);
}

extern "C" int vulpi_wv2_set_skip_taskbar(void *handle_ptr, int skip) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    VulpiITaskbarList3 *tb = vulpi_win_get_taskbar(handle);
    if (tb != nullptr) {
        HRESULT hr = skip ? tb->DeleteTab(handle->hwnd) : tb->AddTab(handle->hwnd);
        return SUCCEEDED(hr) ? 1 : 0;
    }
    return 0;
}

extern "C" int vulpi_wv2_set_effects(void *handle_ptr, int effect) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    // DWMWA_SYSTEMBACKDROP_TYPE = 38 (Win11 22H2+): 1=NONE, 2=MAINWINDOW(Mica), 3=TRANSIENT(Acrylic), 4=TABBED.
    int backdrop = 1;
    switch (effect) {
        case 0: backdrop = 1; break;
        case 1: backdrop = 2; break;
        case 2: backdrop = 2; vulpi_wv2_set_theme(handle, 2); break;
        case 3: backdrop = 2; vulpi_wv2_set_theme(handle, 1); break;
        case 4: backdrop = 4; break;
        case 5: backdrop = 3; break;
        case 6: backdrop = 3; break;
        default: return -1;
    }
    if (effect != 0) {
        vulpi_win_enable_transparency(handle->hwnd);
    }
    HRESULT hr = vulpi_dwm_set_attr(handle->hwnd, 38, &backdrop, sizeof(backdrop));
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" int vulpi_wv2_set_content_protected(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->hwnd == nullptr) return 0;
    // WDA_EXCLUDEFROMCAPTURE = 0x11 (Win10 2004+), WDA_MONITOR = 0x01, WDA_NONE = 0x00.
    DWORD aff = enabled ? 0x00000011U : 0x00000000U;
    if (SetWindowDisplayAffinity(handle->hwnd, aff)) return 1;
    if (enabled && SetWindowDisplayAffinity(handle->hwnd, 0x00000001U)) return 1;
    return 0;
}

extern "C" void vulpi_wv2_set_background_color(void *handle_ptr, int r, int g, int b, int a) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return;
    handle->has_bg_color = 1;
    handle->bg_r = r;
    handle->bg_g = g;
    handle->bg_b = b;
    handle->bg_a = a;
    if (handle->controller != nullptr) {
        ICoreWebView2Controller2 *ctrl2 = nullptr;
        if (SUCCEEDED(handle->controller->QueryInterface(IID_ICoreWebView2Controller2,
            reinterpret_cast<void **>(&ctrl2))) && ctrl2 != nullptr) {
            COREWEBVIEW2_COLOR bg{
                static_cast<BYTE>(a), static_cast<BYTE>(r),
                static_cast<BYTE>(g), static_cast<BYTE>(b)};
            ctrl2->put_DefaultBackgroundColor(bg);
            ctrl2->Release();
        }
    }
    InvalidateRect(handle->hwnd, nullptr, TRUE);
}

extern "C" void vulpi_wv2_set_cursor_icon(void *handle_ptr, const char *icon) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return;
    LPCWSTR id = IDC_ARROW;
    if (icon != nullptr) {
        if (std::strcmp(icon, "hand") == 0 || std::strcmp(icon, "pointer") == 0) id = IDC_HAND;
        else if (std::strcmp(icon, "crosshair") == 0) id = IDC_CROSS;
        else if (std::strcmp(icon, "text") == 0) id = IDC_IBEAM;
        else if (std::strcmp(icon, "wait") == 0) id = IDC_WAIT;
        else if (std::strcmp(icon, "help") == 0) id = IDC_HELP;
        else if (std::strcmp(icon, "progress") == 0) id = IDC_APPSTARTING;
        else if (std::strcmp(icon, "not_allowed") == 0 || std::strcmp(icon, "no_drop") == 0) id = IDC_NO;
        else if (std::strcmp(icon, "move") == 0 || std::strcmp(icon, "all_scroll") == 0) id = IDC_SIZEALL;
        else if (std::strcmp(icon, "e_resize") == 0 || std::strcmp(icon, "w_resize") == 0 ||
            std::strcmp(icon, "ew_resize") == 0 || std::strcmp(icon, "col_resize") == 0) id = IDC_SIZEWE;
        else if (std::strcmp(icon, "n_resize") == 0 || std::strcmp(icon, "s_resize") == 0 ||
            std::strcmp(icon, "ns_resize") == 0 || std::strcmp(icon, "row_resize") == 0) id = IDC_SIZENS;
        else if (std::strcmp(icon, "ne_resize") == 0 || std::strcmp(icon, "sw_resize") == 0 ||
            std::strcmp(icon, "nesw_resize") == 0) id = IDC_SIZENESW;
        else if (std::strcmp(icon, "nw_resize") == 0 || std::strcmp(icon, "se_resize") == 0 ||
            std::strcmp(icon, "nwse_resize") == 0) id = IDC_SIZENWSE;
    }
    handle->custom_cursor = LoadCursorW(nullptr, id);
    if (handle->custom_cursor != nullptr && !handle->cursor_hidden) {
        SetCursor(handle->custom_cursor);
    }
}

extern "C" void vulpi_wv2_set_cursor_visible(void *handle_ptr, int visible) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed) return;
    if (!visible && !handle->cursor_hidden) {
        handle->cursor_hidden = 1;
        ShowCursor(FALSE);
    } else if (visible && handle->cursor_hidden) {
        handle->cursor_hidden = 0;
        ShowCursor(TRUE);
    }
}

extern "C" int vulpi_wv2_set_cursor_position(void *handle_ptr, double x, double y, int logical) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    double sf = logical ? vulpi_wv2_scale_factor(handle) : 1.0;
    POINT pt{static_cast<LONG>(x * sf), static_cast<LONG>(y * sf)};
    ClientToScreen(handle->hwnd, &pt);
    return SetCursorPos(pt.x, pt.y) ? 1 : 0;
}

extern "C" int vulpi_wv2_set_cursor_grab(void *handle_ptr, int grab) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return 0;
    if (grab) {
        RECT rc{};
        if (!GetClientRect(handle->hwnd, &rc)) return 0;
        POINT tl{rc.left, rc.top};
        POINT br{rc.right, rc.bottom};
        ClientToScreen(handle->hwnd, &tl);
        ClientToScreen(handle->hwnd, &br);
        RECT screen_rc{tl.x, tl.y, br.x, br.y};
        if (ClipCursor(&screen_rc)) {
            handle->cursor_grabbed = 1;
            return 1;
        }
        return 0;
    }
    handle->cursor_grabbed = 0;
    return ClipCursor(nullptr) ? 1 : 0;
}

extern "C" void vulpi_wv2_set_ignore_cursor_events(void *handle_ptr, int ignore) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return;
    LONG_PTR ex = GetWindowLongPtrW(handle->hwnd, GWL_EXSTYLE);
    if (ignore) {
        ex |= (WS_EX_TRANSPARENT | WS_EX_LAYERED);
    } else {
        ex &= ~WS_EX_TRANSPARENT;
    }
    SetWindowLongPtrW(handle->hwnd, GWL_EXSTYLE, ex);
    SetWindowPos(handle->hwnd, nullptr, 0, 0, 0, 0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
}

extern "C" void vulpi_wv2_set_shadow(void *handle_ptr, int enabled) {
    auto *handle = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (handle == nullptr || handle->closed || handle->hwnd == nullptr) return;
    struct VulpiDwmMargins { int left, right, top, bottom; };
    using DwmExtendFn = HRESULT(WINAPI *)(HWND, const VulpiDwmMargins *);
    static HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
    static auto fn = dwmapi != nullptr
        ? reinterpret_cast<DwmExtendFn>(GetProcAddress(dwmapi, "DwmExtendFrameIntoClientArea"))
        : nullptr;
    if (fn != nullptr) {
        int m = enabled ? 1 : 0;
        VulpiDwmMargins margins{m, m, m, m};
        fn(handle->hwnd, &margins);
    }
}

// --- Wave 5 Track 1 (#266-#269): WebView2 Advanced Features ---

namespace {

std::atomic<unsigned long long> g_wv2_dl_seq{1};

void append_json_escaped(std::string &out, const std::string &s) {
    out.push_back('"');
    for (unsigned char ch : s) {
        if (ch == '"') out += "\\\"";
        else if (ch == '\\') out += "\\\\";
        else if (ch == '\b') out += "\\b";
        else if (ch == '\f') out += "\\f";
        else if (ch == '\n') out += "\\n";
        else if (ch == '\r') out += "\\r";
        else if (ch == '\t') out += "\\t";
        else if (ch < 0x20) {
            char buf[8];
            snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned int>(ch));
            out += buf;
        } else {
            out.push_back(static_cast<char>(ch));
        }
    }
    out.push_back('"');
}

struct GetCookiesHandler final : ICoreWebView2GetCookiesCompletedHandler {
    std::atomic<long> ref{1};
    unsigned long long op_id = 0;
    VulpiWv2CookiesCallback cb = nullptr;
    GetCookiesHandler(unsigned long long id, VulpiWv2CookiesCallback c) : op_id(id), cb(c) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2GetCookiesCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2GetCookiesCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT hr, ICoreWebView2CookieList *list) override {
        if (cb == nullptr) return S_OK;
        if (FAILED(hr) || list == nullptr) {
            cb(op_id, "[]", "WebView2 GetCookies failed");
            return S_OK;
        }
        UINT count = 0;
        list->get_Count(&count);
        std::string json = "[";
        for (UINT i = 0; i < count; ++i) {
            ICoreWebView2Cookie *c = nullptr;
            if (FAILED(list->GetValueAtIndex(i, &c)) || c == nullptr) continue;
            if (i > 0) json.push_back(',');
            LPWSTR wname = nullptr, wval = nullptr, wdom = nullptr, wpath = nullptr;
            BOOL http_only = FALSE, secure = FALSE;
            double exp = -1.0;
            COREWEBVIEW2_COOKIE_SAME_SITE_KIND ss = COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX;
            c->get_Name(&wname);
            c->get_Value(&wval);
            c->get_Domain(&wdom);
            c->get_Path(&wpath);
            c->get_IsHttpOnly(&http_only);
            c->get_IsSecure(&secure);
            c->get_Expires(&exp);
            c->get_SameSite(&ss);
            std::string name = wname ? utf16_to_utf8(wname) : "";
            std::string val = wval ? utf16_to_utf8(wval) : "";
            std::string dom = wdom ? utf16_to_utf8(wdom) : "";
            std::string path = wpath ? utf16_to_utf8(wpath) : "/";
            if (wname) CoTaskMemFree(wname);
            if (wval) CoTaskMemFree(wval);
            if (wdom) CoTaskMemFree(wdom);
            if (wpath) CoTaskMemFree(wpath);
            const char *ss_str = "lax";
            if (ss == COREWEBVIEW2_COOKIE_SAME_SITE_KIND_STRICT) ss_str = "strict";
            else if (ss == COREWEBVIEW2_COOKIE_SAME_SITE_KIND_NONE) ss_str = "none";
            long long exp_sec = exp > 0.0 ? static_cast<long long>(exp) : 0LL;
            json += "{\"name\":";
            append_json_escaped(json, name);
            json += ",\"value\":";
            append_json_escaped(json, val);
            json += ",\"domain\":";
            append_json_escaped(json, dom);
            json += ",\"path\":";
            append_json_escaped(json, path);
            char tail[128];
            snprintf(tail, sizeof(tail),
                ",\"http_only\":%s,\"secure\":%s,\"same_site\":\"%s\",\"expires\":%lld}",
                http_only ? "true" : "false",
                secure ? "true" : "false",
                ss_str,
                exp_sec);
            json += tail;
            c->Release();
        }
        json.push_back(']');
        cb(op_id, json.c_str(), "");
        return S_OK;
    }
};

struct ClearBrowsingDataHandler final : ICoreWebView2ClearBrowsingDataCompletedHandler {
    std::atomic<long> ref{1};
    unsigned long long op_id = 0;
    VulpiWv2VoidCallback cb = nullptr;
    ClearBrowsingDataHandler(unsigned long long id, VulpiWv2VoidCallback c) : op_id(id), cb(c) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2ClearBrowsingDataCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2ClearBrowsingDataCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT hr) override {
        if (cb != nullptr) {
            cb(op_id, SUCCEEDED(hr) ? "" : "WebView2 ClearBrowsingDataAll failed");
        }
        return S_OK;
    }
};

struct DownloadBytesHandler final : ICoreWebView2BytesReceivedChangedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    std::string dl_id;
    std::string url;
    std::string dest;
    DownloadBytesHandler(VulpiWv2Handle *o, std::string id, std::string u, std::string d)
        : owner(o), dl_id(std::move(id)), url(std::move(u)), dest(std::move(d)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2BytesReceivedChangedEventHandler)) {
            *ppv = static_cast<ICoreWebView2BytesReceivedChangedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2DownloadOperation *sender, IUnknown *args) override {
        (void)args;
        if (owner == nullptr || owner->closed || owner->dl_progress_cb == nullptr || sender == nullptr) {
            return S_OK;
        }
        INT64 rec = 0, total = 0;
        sender->get_BytesReceived(&rec);
        sender->get_TotalBytesToReceive(&total);
        owner->dl_progress_cb(owner->ctx, dl_id.c_str(), url.c_str(), dest.c_str(),
            rec > 0 ? static_cast<unsigned long long>(rec) : 0ULL,
            total > 0 ? static_cast<unsigned long long>(total) : 0ULL);
        return S_OK;
    }
};

struct DownloadStateHandler final : ICoreWebView2StateChangedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    std::string dl_id;
    std::string url;
    std::string dest;
    DownloadStateHandler(VulpiWv2Handle *o, std::string id, std::string u, std::string d)
        : owner(o), dl_id(std::move(id)), url(std::move(u)), dest(std::move(d)) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2StateChangedEventHandler)) {
            *ppv = static_cast<ICoreWebView2StateChangedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2DownloadOperation *sender, IUnknown *args) override {
        (void)args;
        if (owner == nullptr || owner->closed || owner->dl_finished_cb == nullptr || sender == nullptr) {
            return S_OK;
        }
        COREWEBVIEW2_DOWNLOAD_STATE state = COREWEBVIEW2_DOWNLOAD_STATE_IN_PROGRESS;
        sender->get_State(&state);
        if (state == COREWEBVIEW2_DOWNLOAD_STATE_COMPLETED) {
            owner->dl_finished_cb(owner->ctx, dl_id.c_str(), url.c_str(), dest.c_str(), 1, "");
        } else if (state == COREWEBVIEW2_DOWNLOAD_STATE_INTERRUPTED) {
            COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON reason = COREWEBVIEW2_DOWNLOAD_INTERRUPT_REASON_NONE;
            sender->get_InterruptReason(&reason);
            char err_buf[64];
            snprintf(err_buf, sizeof(err_buf), "download interrupted (reason=%d)", static_cast<int>(reason));
            owner->dl_finished_cb(owner->ctx, dl_id.c_str(), url.c_str(), dest.c_str(), 0, err_buf);
        }
        return S_OK;
    }
};

struct DownloadStartingHandler final : ICoreWebView2DownloadStartingEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2Handle *owner = nullptr;
    explicit DownloadStartingHandler(VulpiWv2Handle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2DownloadStartingEventHandler)) {
            *ppv = static_cast<ICoreWebView2DownloadStartingEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2DownloadStartingEventArgs *args) override {
        if (owner == nullptr || args == nullptr) return S_OK;
        args->put_Handled(TRUE);
        if (owner->dl_decide_cb == nullptr) {
            args->put_Cancel(TRUE);
            return S_OK;
        }
        ICoreWebView2DownloadOperation *op = nullptr;
        std::string url_utf8;
        if (SUCCEEDED(args->get_DownloadOperation(&op)) && op != nullptr) {
            LPWSTR wuri = nullptr;
            if (SUCCEEDED(op->get_Uri(&wuri)) && wuri != nullptr) {
                url_utf8 = utf16_to_utf8(wuri);
                CoTaskMemFree(wuri);
            }
        }
        std::string sugg_utf8;
        LPWSTR wres = nullptr;
        if (SUCCEEDED(args->get_ResultFilePath(&wres)) && wres != nullptr) {
            sugg_utf8 = utf16_to_utf8(wres);
            CoTaskMemFree(wres);
        }
        std::string src_utf8;
        if (sender != nullptr) {
            LPWSTR wsrc = nullptr;
            if (SUCCEEDED(sender->get_Source(&wsrc)) && wsrc != nullptr) {
                src_utf8 = utf16_to_utf8(wsrc);
                CoTaskMemFree(wsrc);
            }
        }
        char id_buf[48];
        snprintf(id_buf, sizeof(id_buf), "dl-wv2-%llu", g_wv2_dl_seq.fetch_add(1));
        char dest_buf[4096];
        dest_buf[0] = '\0';
        int allow = owner->dl_decide_cb(owner->ctx, id_buf, url_utf8.c_str(),
            sugg_utf8.c_str(), src_utf8.c_str(), dest_buf, static_cast<int>(sizeof(dest_buf)));
        if (!allow || dest_buf[0] == '\0') {
            args->put_Cancel(TRUE);
            if (op != nullptr) op->Release();
            return S_OK;
        }
        std::string dest_str(dest_buf);
        args->put_ResultFilePath(utf8_to_utf16(dest_buf).c_str());
        if (op != nullptr) {
            auto *bh = new DownloadBytesHandler(owner, id_buf, url_utf8, dest_str);
            EventRegistrationToken bt{};
            op->add_BytesReceivedChanged(bh, &bt);
            bh->Release();
            auto *sh = new DownloadStateHandler(owner, id_buf, url_utf8, dest_str);
            EventRegistrationToken st{};
            op->add_StateChanged(sh, &st);
            sh->Release();
            op->Release();
        }
        return S_OK;
    }
};

struct VulpiWv2ChildHandle {
    HWND host_hwnd = nullptr;
    ICoreWebView2Environment *env = nullptr;
    ICoreWebView2Controller *controller = nullptr;
    ICoreWebView2 *webview = nullptr;
    VulpiWv2MessageCallback callback = nullptr;
    VulpiWv2SchemeCallback scheme_cb = nullptr;
    void *ctx = nullptr;
    DWORD ui_tid = 0;
    std::wstring bridge_script;
    std::vector<std::string> custom_schemes;
    std::string user_agent;
    double x = 0, y = 0, w = 400, h = 300;
    double initial_zoom = 0.0;
    int zoom_hotkeys = 1;
    int visible = 1;
    int focused = 0;
    int transparent = 0;
    int has_bg = 0;
    int bg_r = 255, bg_g = 255, bg_b = 255, bg_a = 255;
    int debug_flag = 0;
    int max_payload_bytes = 1024 * 1024;
    bool create_done = false;
    HRESULT create_hr = S_OK;
    bool closed = false;
    bool has_focus = false;
};

struct ChildMessageHandler final : ICoreWebView2WebMessageReceivedEventHandler {
    std::atomic<long> ref{1};
    VulpiWv2ChildHandle *owner = nullptr;
    explicit ChildMessageHandler(VulpiWv2ChildHandle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2WebMessageReceivedEventHandler)) {
            *ppv = static_cast<ICoreWebView2WebMessageReceivedEventHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2WebMessageReceivedEventArgs *args) override {
        if (owner == nullptr || owner->closed || owner->callback == nullptr || args == nullptr) return S_OK;
        LPWSTR msg = nullptr;
        if (FAILED(args->TryGetWebMessageAsString(&msg)) || msg == nullptr) return S_OK;
        std::string msg8 = utf16_to_utf8(msg);
        CoTaskMemFree(msg);
        LPWSTR src = nullptr;
        std::string src8;
        if (SUCCEEDED(args->get_Source(&src)) && src != nullptr) {
            src8 = utf16_to_utf8(src);
            CoTaskMemFree(src);
        }
        std::string top8 = src8;
        if (sender != nullptr) {
            LPWSTR t = nullptr;
            if (SUCCEEDED(sender->get_Source(&t)) && t != nullptr) {
                top8 = utf16_to_utf8(t);
                CoTaskMemFree(t);
            }
        }
        owner->callback(owner->ctx, msg8.c_str(), src8.c_str(), top8.c_str());
        return S_OK;
    }
};

struct ChildControllerHandler final : ICoreWebView2CreateCoreWebView2ControllerCompletedHandler {
    std::atomic<long> ref{1};
    VulpiWv2ChildHandle *owner = nullptr;
    explicit ChildControllerHandler(VulpiWv2ChildHandle *o) : owner(o) {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **ppv) override {
        if (ppv == nullptr) return E_POINTER;
        if (IsEqualGUID(riid, IID_IUnknown) || IsEqualGUID(riid, IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler)) {
            *ppv = static_cast<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler *>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(++ref); }
    ULONG STDMETHODCALLTYPE Release() override {
        long n = --ref;
        if (n == 0) delete this;
        return static_cast<ULONG>(n);
    }
    HRESULT STDMETHODCALLTYPE Invoke(HRESULT hr, ICoreWebView2Controller *controller) override {
        VulpiWv2ChildHandle *c = owner;
        if (c == nullptr) return S_OK;
        if (FAILED(hr) || controller == nullptr) {
            c->create_hr = FAILED(hr) ? hr : E_FAIL;
            c->create_done = true;
            return S_OK;
        }
        controller->AddRef();
        c->controller = controller;
        ICoreWebView2 *wv = nullptr;
        hr = controller->get_CoreWebView2(&wv);
        if (FAILED(hr) || wv == nullptr) {
            c->create_hr = FAILED(hr) ? hr : E_FAIL;
            c->create_done = true;
            return S_OK;
        }
        c->webview = wv;
        ICoreWebView2Settings *settings = nullptr;
        if (SUCCEEDED(wv->get_Settings(&settings)) && settings != nullptr) {
            BOOL enable_dev = c->debug_flag ? TRUE : FALSE;
#ifdef VULPI_RELEASE
            enable_dev = FALSE;
#endif
            settings->put_AreDevToolsEnabled(enable_dev);
            settings->put_IsZoomControlEnabled(c->zoom_hotkeys ? TRUE : FALSE);
            if (!c->user_agent.empty()) {
                ICoreWebView2Settings2 *s2 = nullptr;
                if (SUCCEEDED(settings->QueryInterface(IID_ICoreWebView2Settings2,
                    reinterpret_cast<void **>(&s2))) && s2 != nullptr) {
                    s2->put_UserAgent(utf8_to_utf16(c->user_agent.c_str()).c_str());
                    s2->Release();
                }
            }
            settings->Release();
        }
        auto *mh = new ChildMessageHandler(c);
        EventRegistrationToken mt{};
        wv->add_WebMessageReceived(mh, &mt);
        mh->Release();
        if (!c->bridge_script.empty()) {
            wv->AddScriptToExecuteOnDocumentCreated(c->bridge_script.c_str(), nullptr);
        }
        if (c->initial_zoom > 0.0) {
            controller->put_ZoomFactor(c->initial_zoom);
        }
        if (c->transparent || c->has_bg) {
            ICoreWebView2Controller2 *ctrl2 = nullptr;
            if (SUCCEEDED(controller->QueryInterface(IID_ICoreWebView2Controller2,
                reinterpret_cast<void **>(&ctrl2))) && ctrl2 != nullptr) {
                COREWEBVIEW2_COLOR bg = c->transparent
                    ? COREWEBVIEW2_COLOR{0, 0, 0, 0}
                    : COREWEBVIEW2_COLOR{
                        static_cast<BYTE>(c->bg_a), static_cast<BYTE>(c->bg_r),
                        static_cast<BYTE>(c->bg_g), static_cast<BYTE>(c->bg_b)};
                ctrl2->put_DefaultBackgroundColor(bg);
                ctrl2->Release();
            }
        }
        double scale = static_cast<double>(get_hwnd_dpi(c->host_hwnd)) / 96.0;
        RECT r{};
        r.left = static_cast<LONG>(c->x * scale);
        r.top = static_cast<LONG>(c->y * scale);
        r.right = static_cast<LONG>((c->x + c->w) * scale);
        r.bottom = static_cast<LONG>((c->y + c->h) * scale);
        controller->put_Bounds(r);
        controller->put_IsVisible(c->visible ? TRUE : FALSE);
        if (c->focused) {
            controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
            c->has_focus = true;
        }
        c->create_hr = S_OK;
        c->create_done = true;
        return S_OK;
    }
};

} // namespace

extern "C" void vulpi_wv2_set_zoom(void *handle_ptr, double factor) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->controller == nullptr) return;
    if (factor < 0.1) factor = 0.1;
    if (factor > 10.0) factor = 10.0;
    h->controller->put_ZoomFactor(factor);
}

extern "C" double vulpi_wv2_get_zoom(void *handle_ptr) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->controller == nullptr) return 1.0;
    double z = 1.0;
    if (SUCCEEDED(h->controller->get_ZoomFactor(&z)) && z > 0.0) return z;
    return 1.0;
}

extern "C" void vulpi_wv2_set_zoom_hotkeys(void *handle_ptr, int enabled) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr) return;
    h->zoom_hotkeys_enabled = enabled ? 1 : 0;
    ICoreWebView2Settings *settings = nullptr;
    if (SUCCEEDED(h->webview->get_Settings(&settings)) && settings != nullptr) {
        settings->put_IsZoomControlEnabled(enabled ? TRUE : FALSE);
        settings->Release();
    }
}

extern "C" void vulpi_wv2_set_user_agent(void *handle_ptr, const char *ua) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr) return;
    ICoreWebView2Settings *settings = nullptr;
    if (SUCCEEDED(h->webview->get_Settings(&settings)) && settings != nullptr) {
        ICoreWebView2Settings2 *s2 = nullptr;
        if (SUCCEEDED(settings->QueryInterface(IID_ICoreWebView2Settings2,
            reinterpret_cast<void **>(&s2))) && s2 != nullptr) {
            s2->put_UserAgent(utf8_to_utf16(ua != nullptr ? ua : "").c_str());
            s2->Release();
        }
        settings->Release();
    }
}

extern "C" void vulpi_wv2_add_init_script(void *handle_ptr, const char *source) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr || source == nullptr || source[0] == '\0') return;
    h->webview->AddScriptToExecuteOnDocumentCreated(utf8_to_utf16(source).c_str(), nullptr);
}

extern "C" void vulpi_wv2_set_download_callbacks(void *handle_ptr,
    VulpiWv2DownloadDecideCallback decide_cb,
    VulpiWv2DownloadProgressCallback progress_cb,
    VulpiWv2DownloadFinishedCallback finished_cb) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr) return;
    bool first_wire = (h->dl_decide_cb == nullptr && h->dl_progress_cb == nullptr && h->dl_finished_cb == nullptr);
    h->dl_decide_cb = decide_cb;
    h->dl_progress_cb = progress_cb;
    h->dl_finished_cb = finished_cb;
    if (first_wire) {
        ICoreWebView2_4 *wv4 = nullptr;
        if (SUCCEEDED(h->webview->QueryInterface(IID_ICoreWebView2_4,
            reinterpret_cast<void **>(&wv4))) && wv4 != nullptr) {
            auto *dh = new DownloadStartingHandler(h);
            EventRegistrationToken tok{};
            wv4->add_DownloadStarting(dh, &tok);
            dh->Release();
            wv4->Release();
        }
    }
}

extern "C" int vulpi_wv2_cookies_get_for_url(void *handle_ptr, const char *url,
    unsigned long long op_id, VulpiWv2CookiesCallback cb) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr || cb == nullptr) return 0;
    ICoreWebView2_2 *wv2 = nullptr;
    if (FAILED(h->webview->QueryInterface(IID_ICoreWebView2_2,
        reinterpret_cast<void **>(&wv2))) || wv2 == nullptr) return 0;
    ICoreWebView2CookieManager *cm = nullptr;
    HRESULT hr = wv2->get_CookieManager(&cm);
    wv2->Release();
    if (FAILED(hr) || cm == nullptr) return 0;
    std::wstring wurl = (url != nullptr && url[0] != '\0') ? utf8_to_utf16(url) : L"";
    auto *gh = new GetCookiesHandler(op_id, cb);
    hr = cm->GetCookies(wurl.empty() ? nullptr : wurl.c_str(), gh);
    gh->Release();
    cm->Release();
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" int vulpi_wv2_cookie_set(void *handle_ptr, const char *name, const char *value,
    const char *domain, const char *path, int http_only, int secure,
    const char *same_site, long long expires, unsigned long long op_id, VulpiWv2VoidCallback cb) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr || cb == nullptr) return 0;
    ICoreWebView2_2 *wv2 = nullptr;
    if (FAILED(h->webview->QueryInterface(IID_ICoreWebView2_2,
        reinterpret_cast<void **>(&wv2))) || wv2 == nullptr) return 0;
    ICoreWebView2CookieManager *cm = nullptr;
    HRESULT hr = wv2->get_CookieManager(&cm);
    wv2->Release();
    if (FAILED(hr) || cm == nullptr) return 0;
    ICoreWebView2Cookie *cookie = nullptr;
    hr = cm->CreateCookie(utf8_to_utf16(name).c_str(), utf8_to_utf16(value ? value : "").c_str(),
        utf8_to_utf16(domain).c_str(), utf8_to_utf16((path && path[0]) ? path : "/").c_str(), &cookie);
    if (FAILED(hr) || cookie == nullptr) {
        cm->Release();
        return 0;
    }
    cookie->put_IsHttpOnly(http_only ? TRUE : FALSE);
    cookie->put_IsSecure(secure ? TRUE : FALSE);
    if (expires > 0) cookie->put_Expires(static_cast<double>(expires));
    if (same_site != nullptr) {
        if (_stricmp(same_site, "strict") == 0) {
            cookie->put_SameSite(COREWEBVIEW2_COOKIE_SAME_SITE_KIND_STRICT);
        } else if (_stricmp(same_site, "none") == 0) {
            cookie->put_SameSite(COREWEBVIEW2_COOKIE_SAME_SITE_KIND_NONE);
        } else {
            cookie->put_SameSite(COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX);
        }
    }
    hr = cm->AddOrUpdateCookie(cookie);
    cookie->Release();
    cm->Release();
    cb(op_id, SUCCEEDED(hr) ? "" : "WebView2 AddOrUpdateCookie failed");
    return 1;
}

extern "C" int vulpi_wv2_cookie_delete(void *handle_ptr, const char *name, const char *domain,
    const char *path, unsigned long long op_id, VulpiWv2VoidCallback cb) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr || cb == nullptr) return 0;
    ICoreWebView2_2 *wv2 = nullptr;
    if (FAILED(h->webview->QueryInterface(IID_ICoreWebView2_2,
        reinterpret_cast<void **>(&wv2))) || wv2 == nullptr) return 0;
    ICoreWebView2CookieManager *cm = nullptr;
    HRESULT hr = wv2->get_CookieManager(&cm);
    wv2->Release();
    if (FAILED(hr) || cm == nullptr) return 0;
    hr = cm->DeleteCookiesWithDomainAndPath(utf8_to_utf16(name).c_str(),
        utf8_to_utf16(domain).c_str(),
        utf8_to_utf16((path && path[0]) ? path : "/").c_str());
    cm->Release();
    cb(op_id, SUCCEEDED(hr) ? "" : "WebView2 DeleteCookiesWithDomainAndPath failed");
    return 1;
}

extern "C" int vulpi_wv2_clear_browsing_data(void *handle_ptr, unsigned long long op_id,
    VulpiWv2VoidCallback cb) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->webview == nullptr || cb == nullptr) return 0;
    ICoreWebView2_13 *wv13 = nullptr;
    if (FAILED(h->webview->QueryInterface(IID_ICoreWebView2_13,
        reinterpret_cast<void **>(&wv13))) || wv13 == nullptr) return 0;
    ICoreWebView2Profile *prof = nullptr;
    HRESULT hr = wv13->get_Profile(&prof);
    wv13->Release();
    if (FAILED(hr) || prof == nullptr) return 0;
    ICoreWebView2Profile2 *prof2 = nullptr;
    hr = prof->QueryInterface(IID_ICoreWebView2Profile2, reinterpret_cast<void **>(&prof2));
    prof->Release();
    if (FAILED(hr) || prof2 == nullptr) return 0;
    auto *ch = new ClearBrowsingDataHandler(op_id, cb);
    hr = prof2->ClearBrowsingDataAll(ch);
    ch->Release();
    prof2->Release();
    return SUCCEEDED(hr) ? 1 : 0;
}

extern "C" void *vulpi_wv2_child_create(void *parent_handle_ptr, double x, double y, double w, double h,
    int visible, int focused, int transparent, int has_bg, int bg_r, int bg_g, int bg_b, int bg_a,
    int incognito, const char *data_store_id, const char *user_agent, double zoom, int zoom_hotkeys,
    const char *bridge_script, const char *custom_schemes_csv, int debug, int max_payload_bytes,
    VulpiWv2MessageCallback callback, VulpiWv2SchemeCallback scheme_cb, void *ctx, int timeout_ms) {
    auto *parent = static_cast<VulpiWv2Handle *>(parent_handle_ptr);
    if (parent == nullptr || parent->closed || parent->hwnd == nullptr || parent->env == nullptr) {
        return nullptr;
    }
    auto *ch = new VulpiWv2ChildHandle();
    ch->host_hwnd = parent->hwnd;
    parent->env->AddRef();
    ch->env = parent->env;
    ch->callback = callback;
    ch->scheme_cb = scheme_cb;
    ch->ctx = ctx;
    ch->ui_tid = GetCurrentThreadId();
    ch->x = x;
    ch->y = y;
    ch->w = w;
    ch->h = h;
    ch->visible = visible ? 1 : 0;
    ch->focused = focused ? 1 : 0;
    ch->transparent = transparent ? 1 : 0;
    ch->has_bg = has_bg ? 1 : 0;
    ch->bg_r = bg_r;
    ch->bg_g = bg_g;
    ch->bg_b = bg_b;
    ch->bg_a = bg_a;
    ch->initial_zoom = zoom;
    ch->zoom_hotkeys = zoom_hotkeys ? 1 : 0;
    ch->debug_flag = debug ? 1 : 0;
    ch->max_payload_bytes = max_payload_bytes > 0 ? max_payload_bytes : (1024 * 1024);
    if (user_agent != nullptr && user_agent[0] != '\0') ch->user_agent = user_agent;
    if (bridge_script != nullptr && bridge_script[0] != '\0') ch->bridge_script = utf8_to_utf16(bridge_script);
    ch->custom_schemes = split_csv_lower(custom_schemes_csv);

    auto *ctrl_handler = new ChildControllerHandler(ch);
    HRESULT hr = E_NOTIMPL;
    if (incognito || (data_store_id != nullptr && data_store_id[0] != '\0')) {
        ICoreWebView2Environment10 *env10 = nullptr;
        if (SUCCEEDED(parent->env->QueryInterface(IID_ICoreWebView2Environment10,
            reinterpret_cast<void **>(&env10))) && env10 != nullptr) {
            ICoreWebView2ControllerOptions *copts = nullptr;
            if (SUCCEEDED(env10->CreateCoreWebView2ControllerOptions(&copts)) && copts != nullptr) {
                if (incognito) copts->put_IsInPrivateModeEnabled(TRUE);
                if (data_store_id != nullptr && data_store_id[0] != '\0') {
                    copts->put_ProfileName(utf8_to_utf16(data_store_id).c_str());
                }
                hr = env10->CreateCoreWebView2ControllerWithOptions(parent->hwnd, copts, ctrl_handler);
                copts->Release();
            }
            env10->Release();
        }
    }
    if (hr == E_NOTIMPL) {
        hr = parent->env->CreateCoreWebView2Controller(parent->hwnd, ctrl_handler);
    }
    ctrl_handler->Release();
    if (FAILED(hr)) {
        ch->env->Release();
        delete ch;
        return nullptr;
    }
    DWORD start = GetTickCount();
    DWORD max_wait = timeout_ms > 0 ? static_cast<DWORD>(timeout_ms) : 10000U;
    MSG msg{};
    while (!ch->create_done && (GetTickCount() - start) < max_wait) {
        while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        if (!ch->create_done) Sleep(5);
    }
    if (!ch->create_done || FAILED(ch->create_hr) || ch->controller == nullptr || ch->webview == nullptr) {
        vulpi_wv2_child_destroy(ch);
        return nullptr;
    }
    return ch;
}

extern "C" void vulpi_wv2_child_add_init_script(void *child_ptr, const char *source) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->webview == nullptr || source == nullptr || source[0] == '\0') return;
    c->webview->AddScriptToExecuteOnDocumentCreated(utf8_to_utf16(source).c_str(), nullptr);
}

extern "C" void vulpi_wv2_child_navigate(void *child_ptr, const char *url) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->webview == nullptr || url == nullptr) return;
    c->webview->Navigate(utf8_to_utf16(url).c_str());
}

extern "C" void vulpi_wv2_child_eval(void *child_ptr, const char *script) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->webview == nullptr || script == nullptr) return;
    c->webview->ExecuteScript(utf8_to_utf16(script).c_str(), nullptr);
}

extern "C" void vulpi_wv2_child_set_bounds(void *child_ptr, double x, double y, double w, double h) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return;
    c->x = x; c->y = y; c->w = w; c->h = h;
    double scale = static_cast<double>(get_hwnd_dpi(c->host_hwnd)) / 96.0;
    RECT r{};
    r.left = static_cast<LONG>(x * scale);
    r.top = static_cast<LONG>(y * scale);
    r.right = static_cast<LONG>((x + w) * scale);
    r.bottom = static_cast<LONG>((y + h) * scale);
    c->controller->put_Bounds(r);
}

extern "C" void vulpi_wv2_child_focus(void *child_ptr) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return;
    c->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
    c->has_focus = true;
}

extern "C" int vulpi_wv2_child_is_focused(void *child_ptr) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed) return 0;
    return c->has_focus ? 1 : 0;
}

extern "C" void vulpi_wv2_child_set_visible(void *child_ptr, int visible) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return;
    c->visible = visible ? 1 : 0;
    c->controller->put_IsVisible(visible ? TRUE : FALSE);
}

extern "C" void vulpi_wv2_child_set_zoom(void *child_ptr, double factor) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return;
    c->controller->put_ZoomFactor(factor);
}

extern "C" double vulpi_wv2_child_get_zoom(void *child_ptr) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return 1.0;
    double z = 1.0;
    if (SUCCEEDED(c->controller->get_ZoomFactor(&z)) && z > 0.0) return z;
    return 1.0;
}

extern "C" void vulpi_wv2_child_set_background_color(void *child_ptr, int r, int g, int b, int a) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed || c->controller == nullptr) return;
    ICoreWebView2Controller2 *ctrl2 = nullptr;
    if (SUCCEEDED(c->controller->QueryInterface(IID_ICoreWebView2Controller2,
        reinterpret_cast<void **>(&ctrl2))) && ctrl2 != nullptr) {
        COREWEBVIEW2_COLOR bg{static_cast<BYTE>(a), static_cast<BYTE>(r),
            static_cast<BYTE>(g), static_cast<BYTE>(b)};
        ctrl2->put_DefaultBackgroundColor(bg);
        ctrl2->Release();
    }
}

extern "C" void vulpi_wv2_child_destroy(void *child_ptr) {
    auto *c = static_cast<VulpiWv2ChildHandle *>(child_ptr);
    if (c == nullptr || c->closed) return;
    c->closed = true;
    if (c->controller != nullptr) {
        c->controller->Close();
        c->controller->Release();
        c->controller = nullptr;
    }
    if (c->webview != nullptr) {
        c->webview->Release();
        c->webview = nullptr;
    }
    if (c->env != nullptr) {
        c->env->Release();
        c->env = nullptr;
    }
    delete c;
}

extern "C" void vulpi_wv2_focus_primary_webview(void *handle_ptr) {
    auto *h = static_cast<VulpiWv2Handle *>(handle_ptr);
    if (h == nullptr || h->closed || h->controller == nullptr) return;
    h->controller->MoveFocus(COREWEBVIEW2_MOVE_FOCUS_REASON_PROGRAMMATIC);
}
