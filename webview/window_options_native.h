// Shared native window creation options struct passed from `webview.Config`
// to Linux (GTK3/WebKitGTK), macOS (Cocoa/WKWebView), and Windows (Win32/WebView2).
#ifndef VULPI_WINDOW_OPTIONS_NATIVE_H
#define VULPI_WINDOW_OPTIONS_NATIVE_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct VulpiWindowOptions {
    int min_width;
    int min_height;
    int max_width;
    int max_height;
    int x;
    int y;
    int has_position;
    int center;
    int resizable;
    int decorations;
    int transparent;
    int always_on_top;
    int always_on_bottom;
    int maximized;
    int fullscreen;
    int focused;
    int closable;
    int minimizable;
    int maximizable;
    int custom_titlebar;
    int autoplay;
    int element_fullscreen;
    void *parent_window;
    int title_bar_style;
    int hidden_title;
    int has_traffic_light_position;
    double traffic_light_x;
    double traffic_light_y;
    int has_background_color;
    int bg_r;
    int bg_g;
    int bg_b;
    int bg_a;
    int content_protected;
    int has_shadow;
    int shadow_enabled;
    int skip_taskbar;
    int visible_on_all_workspaces;
    int effect;
    double effect_radius;
    int theme;
    double zoom;
    int zoom_hotkeys_enabled;
    int incognito;
    const char *user_agent;
    const char *proxy_url;
    const char *data_store_identifier;
} VulpiWindowOptions;

#ifdef __cplusplus
}
#endif

#endif
