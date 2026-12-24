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
} VulpiWindowOptions;

#ifdef __cplusplus
}
#endif

#endif
