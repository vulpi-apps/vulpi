/* Shared plain-C tray menu item descriptor and callback for vulpi.webview.
 * Backends copy all strings synchronously before returning.
 */
#ifndef VULPI_TRAY_NATIVE_H
#define VULPI_TRAY_NATIVE_H

typedef struct VulpiTrayMenuItem {
    const char *id;
    const char *label;
    int kind;    /* 0 = action, 1 = separator, 2 = label (read-only status) */
    int enabled; /* 1 = enabled, 0 = disabled */
} VulpiTrayMenuItem;

typedef void (*VulpiTrayActionCb)(const char *id, void *ctx);

#endif
