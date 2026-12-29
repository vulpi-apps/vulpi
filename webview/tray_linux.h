/* GTK 3 status icon and close-to-tray integration (Wayland SNI + X11 GtkStatusIcon).
 *
 * All callbacks run on the GTK main thread. Cross-thread updates copy payloads
 * and marshal via g_idle_add. A window is never hidden without an embedded tray icon.
 */
#ifndef VULPI_TRAY_LINUX_H
#define VULPI_TRAY_LINUX_H

#include <gtk/gtk.h>
#include "tray_native.h"
#include "tray_sni_linux.h"

typedef struct {
    GtkWidget *window;
    GtkStatusIcon *icon;
    GtkWidget *menu;
    gboolean close_to_tray;
    VulpiTrayActionCb action_cb;
    void *action_ctx;
    gboolean active;
    gboolean destroyed;
} VulpiLinuxTray;

static VulpiLinuxTray *g_vulpi_active_x11_tray = NULL;
static volatile gint g_vulpi_linux_tray_active = 0;

static void vulpi_tray_restore(VulpiLinuxTray *tray)
{
    if (tray && tray->active && !tray->destroyed) {
        gtk_widget_show_all(tray->window);
        gtk_window_present(GTK_WINDOW(tray->window));
    }
}

static void vulpi_tray_hide_x11(VulpiLinuxTray *tray)
{
    if (tray && tray->active && !tray->destroyed && gtk_status_icon_is_embedded(tray->icon)) {
        gtk_widget_hide(tray->window);
    }
}

static void vulpi_tray_activate(GtkStatusIcon *icon, gpointer data)
{
    (void)icon;
    vulpi_tray_restore(data);
}

static void vulpi_tray_menu_item_activate(GtkMenuItem *item, gpointer data)
{
    VulpiLinuxTray *tray = data;
    if (!tray || !tray->active) return;
    const gchar *id = (const gchar *)g_object_get_data(G_OBJECT(item), "vulpi-tray-id");
    gchar *id_copy = g_strdup(id ? id : "");
    if (tray->action_cb != NULL) {
        tray->action_cb(id_copy, tray->action_ctx);
    } else {
        if (g_str_equal(id_copy, "show")) {
            vulpi_tray_restore(tray);
        } else if (g_str_equal(id_copy, "quit")) {
            if (gtk_main_level() > 0) gtk_main_quit();
        }
    }
    g_free(id_copy);
}

static GtkWidget *vulpi_tray_build_x11_menu(VulpiLinuxTray *tray,
                                            const VulpiSniMenuItem *items, int count)
{
    GtkWidget *menu = gtk_menu_new();
    g_object_ref_sink(menu);
    for (int i = 0; i < count; ++i) {
        const VulpiSniMenuItem *it = &items[i];
        GtkWidget *mi = NULL;
        if (it->kind == 1) {
            mi = gtk_separator_menu_item_new();
        } else {
            mi = gtk_menu_item_new_with_label(it->label ? it->label : "");
            if (it->kind == 2 || !it->enabled) {
                gtk_widget_set_sensitive(mi, FALSE);
            } else {
                g_object_set_data_full(G_OBJECT(mi), "vulpi-tray-id",
                    g_strdup(it->id ? it->id : ""), g_free);
                g_signal_connect(mi, "activate",
                    G_CALLBACK(vulpi_tray_menu_item_activate), tray);
            }
        }
        gtk_menu_shell_append(GTK_MENU_SHELL(menu), mi);
    }
    gtk_widget_show_all(menu);
    return menu;
}

static void vulpi_tray_popup(GtkStatusIcon *icon, guint button,
                             guint activate_time, gpointer data)
{
    VulpiLinuxTray *tray = data;
    if (!tray || !tray->menu) return;
    gtk_menu_popup(GTK_MENU(tray->menu), NULL, NULL,
                   gtk_status_icon_position_menu, icon, button, activate_time);
}

static gboolean vulpi_tray_delete(GtkWidget *window, GdkEvent *event,
                                  gpointer data)
{
    VulpiLinuxTray *tray = data;
    (void)event;
    if (tray->close_to_tray && gtk_status_icon_is_embedded(tray->icon)) {
        gtk_widget_hide(window);
    } else if (gtk_main_level() > 0) {
        /* No usable tray or close-to-tray disabled: quit normally. */
        gtk_main_quit();
    }
    /* V owns the window and destroys it after the loop exits. */
    return TRUE;
}

static void vulpi_tray_embedded(GObject *object, GParamSpec *property,
                                gpointer data)
{
    VulpiLinuxTray *tray = data;
    (void)object;
    (void)property;
    if (!tray->destroyed && !gtk_status_icon_is_embedded(tray->icon)
        && !gtk_widget_get_visible(tray->window))
        vulpi_tray_restore(tray);
}

static void vulpi_tray_destroy(GtkWidget *window, gpointer data)
{
    VulpiLinuxTray *tray = data;
    (void)window;
    tray->destroyed = TRUE;
    if (gtk_main_level() > 0)
        gtk_main_quit();
}

static GdkPixbuf *vulpi_linux_load_tray_pixbuf(const char *icon_name,
                                               const unsigned char *icon_png, int icon_png_len,
                                               gboolean *out_theme_has_icon)
{
    GtkIconTheme *theme = gtk_icon_theme_get_default();
    gboolean has_theme_icon = (theme && icon_name && icon_name[0]
        && gtk_icon_theme_has_icon(theme, icon_name)) ? TRUE : FALSE;
    if (out_theme_has_icon) *out_theme_has_icon = has_theme_icon;

    if (icon_png != NULL && icon_png_len > 0) {
        GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
        if (loader) {
            gboolean ok = gdk_pixbuf_loader_write(loader, (const guchar *)icon_png,
                                                  (gsize)icon_png_len, NULL);
            if (ok) ok = gdk_pixbuf_loader_close(loader, NULL);
            else gdk_pixbuf_loader_close(loader, NULL);
            if (ok) {
                GdkPixbuf *raw = gdk_pixbuf_loader_get_pixbuf(loader);
                if (raw) {
                    int w = gdk_pixbuf_get_width(raw);
                    int h = gdk_pixbuf_get_height(raw);
                    GdkPixbuf *scaled = NULL;
                    if (w > 48 || h > 48) {
                        scaled = gdk_pixbuf_scale_simple(raw, 48, 48, GDK_INTERP_BILINEAR);
                    } else {
                        scaled = g_object_ref(raw);
                    }
                    g_object_unref(loader);
                    if (scaled) return scaled;
                }
            }
            g_object_unref(loader);
        }
    }
    if (!theme || !icon_name || !icon_name[0]) return NULL;
    return gtk_icon_theme_load_icon(theme, icon_name, 32,
                                    GTK_ICON_LOOKUP_USE_BUILTIN, NULL);
}

typedef struct {
    VulpiSniMenuItem *items;
    int count;
} VulpiLinuxTrayMenuUpdate;

static gboolean vulpi_linux_tray_update_menu_idle(gpointer data)
{
    VulpiLinuxTrayMenuUpdate *upd = data;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        vulpi_sni_apply_menu_on_main(g_vulpi_active_sni, upd->items, upd->count);
        upd->items = NULL;
        upd->count = 0;
    } else if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active) {
        GtkWidget *new_menu = vulpi_tray_build_x11_menu(g_vulpi_active_x11_tray, upd->items, upd->count);
        if (g_vulpi_active_x11_tray->menu) {
            gtk_widget_destroy(g_vulpi_active_x11_tray->menu);
            g_object_unref(g_vulpi_active_x11_tray->menu);
        }
        g_vulpi_active_x11_tray->menu = new_menu;
    }
    vulpi_sni_free_items(upd->items, upd->count);
    g_free(upd);
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_update_tooltip_idle(gpointer data)
{
    gchar *tip = data;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        vulpi_sni_apply_tooltip_on_main(g_vulpi_active_sni, tip);
        return G_SOURCE_REMOVE;
    }
    if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active && g_vulpi_active_x11_tray->icon) {
        gtk_status_icon_set_tooltip_text(g_vulpi_active_x11_tray->icon, tip);
    }
    g_free(tip);
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_set_close_to_tray_idle(gpointer data)
{
    gboolean enabled = GPOINTER_TO_INT(data) ? TRUE : FALSE;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        g_vulpi_active_sni->close_to_tray = enabled;
    }
    if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active) {
        g_vulpi_active_x11_tray->close_to_tray = enabled;
    }
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_show_idle(gpointer data)
{
    (void)data;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        vulpi_sni_show(g_vulpi_active_sni);
    } else if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active) {
        vulpi_tray_restore(g_vulpi_active_x11_tray);
    }
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_hide_idle(gpointer data)
{
    (void)data;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        vulpi_sni_hide(g_vulpi_active_sni);
    } else if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active) {
        vulpi_tray_hide_x11(g_vulpi_active_x11_tray);
    }
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_toggle_idle(gpointer data)
{
    (void)data;
    if (g_vulpi_active_sni && g_vulpi_active_sni->active) {
        vulpi_sni_toggle(g_vulpi_active_sni);
    } else if (g_vulpi_active_x11_tray && g_vulpi_active_x11_tray->active) {
        if (gtk_widget_get_visible(g_vulpi_active_x11_tray->window)) {
            vulpi_tray_hide_x11(g_vulpi_active_x11_tray);
        } else {
            vulpi_tray_restore(g_vulpi_active_x11_tray);
        }
    }
    return G_SOURCE_REMOVE;
}

static gboolean vulpi_linux_tray_quit_idle(gpointer data)
{
    (void)data;
    if (gtk_main_level() > 0) {
        gtk_main_quit();
    }
    return G_SOURCE_REMOVE;
}

static void vulpi_linux_tray_update_menu(const VulpiTrayMenuItem *items, int count)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    VulpiLinuxTrayMenuUpdate *upd = g_new0(VulpiLinuxTrayMenuUpdate, 1);
    upd->items = vulpi_sni_clone_items(items, count, &upd->count);
    g_idle_add(vulpi_linux_tray_update_menu_idle, upd);
}

static void vulpi_linux_tray_update_tooltip(const char *tooltip)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active) || !tooltip) return;
    g_idle_add(vulpi_linux_tray_update_tooltip_idle, g_strdup(tooltip));
}

static void vulpi_linux_tray_set_close_to_tray(int enabled)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    g_idle_add(vulpi_linux_tray_set_close_to_tray_idle, GINT_TO_POINTER(enabled ? 1 : 0));
}

static void vulpi_linux_tray_show(void)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    g_idle_add(vulpi_linux_tray_show_idle, NULL);
}

static void vulpi_linux_tray_hide(void)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    g_idle_add(vulpi_linux_tray_hide_idle, NULL);
}

static void vulpi_linux_tray_toggle(void)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    g_idle_add(vulpi_linux_tray_toggle_idle, NULL);
}

static void vulpi_linux_tray_quit(void)
{
    if (!g_atomic_int_get(&g_vulpi_linux_tray_active)) return;
    g_idle_add(vulpi_linux_tray_quit_idle, NULL);
}

static int vulpi_linux_tray_is_active(void)
{
    return g_atomic_int_get(&g_vulpi_linux_tray_active) ? 1 : 0;
}

/* Returns 0 on setup failure, 1 on normal quit, 2 if the borrowed
 * window was destroyed elsewhere during the loop.
 */
static int vulpi_linux_run_tray_ex(void *window, const char *app_id, const char *icon_name,
                                   const unsigned char *icon_png, int icon_png_len,
                                   const char *tooltip,
                                   const VulpiTrayMenuItem *items, int item_count,
                                   int close_to_tray,
                                   VulpiTrayActionCb action_cb, void *action_ctx)
{
    if (!window || gtk_main_level() != 0)
        return 0;

    gboolean theme_has_icon = FALSE;
    GdkPixbuf *pixbuf = vulpi_linux_load_tray_pixbuf(icon_name, icon_png, icon_png_len, &theme_has_icon);
    if (!pixbuf)
        return 0;

    /* Wayland has no XEmbed notification area. Use StatusNotifierItem + dbusmenu. */
    GdkDisplay *display = gtk_widget_get_display(GTK_WIDGET(window));
    if (display && g_strcmp0(G_OBJECT_TYPE_NAME(display), "GdkWaylandDisplay") == 0) {
        const char *effective_icon_name = (icon_png != NULL && icon_png_len > 0 && !theme_has_icon)
            ? "" : icon_name;
        g_atomic_int_set(&g_vulpi_linux_tray_active, 1);
        int result = vulpi_linux_run_sni_ex(GTK_WIDGET(window), app_id, effective_icon_name,
                                            tooltip, pixbuf, items, item_count,
                                            close_to_tray, action_cb, action_ctx);
        g_atomic_int_set(&g_vulpi_linux_tray_active, 0);
        g_object_unref(pixbuf);
        return result;
    }

    GtkStatusIcon *icon = gtk_status_icon_new_from_pixbuf(pixbuf);
    g_object_unref(pixbuf);
    if (!icon)
        return 0;

    gtk_status_icon_set_visible(icon, FALSE);
    gtk_status_icon_set_tooltip_text(icon, tooltip);

    int cloned_count = 0;
    VulpiSniMenuItem *cloned = vulpi_sni_clone_items(items, item_count, &cloned_count);

    VulpiLinuxTray tray = {
        GTK_WIDGET(window), icon, NULL,
        close_to_tray ? TRUE : FALSE,
        action_cb, action_ctx, TRUE, FALSE
    };
    tray.menu = vulpi_tray_build_x11_menu(&tray, cloned, cloned_count);
    vulpi_sni_free_items(cloned, cloned_count);

    g_vulpi_active_x11_tray = &tray;
    g_atomic_int_set(&g_vulpi_linux_tray_active, 1);
    g_object_ref(tray.window);
    gulong delete_id = g_signal_connect(tray.window, "delete-event",
                                        G_CALLBACK(vulpi_tray_delete), &tray);
    gulong destroy_id = g_signal_connect(tray.window, "destroy",
                                         G_CALLBACK(vulpi_tray_destroy), &tray);
    g_signal_connect(icon, "activate", G_CALLBACK(vulpi_tray_activate), &tray);
    g_signal_connect(icon, "popup-menu", G_CALLBACK(vulpi_tray_popup), &tray);
    g_signal_connect(icon, "notify::embedded", G_CALLBACK(vulpi_tray_embedded), &tray);

    gtk_status_icon_set_visible(icon, TRUE);
    if (!tray.destroyed)
        gtk_main();

    tray.active = FALSE;
    g_vulpi_active_x11_tray = NULL;
    g_atomic_int_set(&g_vulpi_linux_tray_active, 0);

    /* Disconnect before hiding the icon: hiding it may notify "embedded". */
    g_signal_handlers_disconnect_by_data(icon, &tray);
    if (g_signal_handler_is_connected(tray.window, delete_id))
        g_signal_handler_disconnect(tray.window, delete_id);
    if (g_signal_handler_is_connected(tray.window, destroy_id))
        g_signal_handler_disconnect(tray.window, destroy_id);
    gtk_status_icon_set_visible(icon, FALSE);
    if (tray.menu) {
        gtk_widget_destroy(tray.menu);
        g_object_unref(tray.menu);
    }
    g_object_unref(icon);
    g_object_unref(tray.window);
    return tray.destroyed ? 2 : 1;
}

static int vulpi_linux_run_tray(void *window, const char *icon_name,
                               const char *tooltip)
{
    return vulpi_linux_run_tray_ex(window, "vulpi", icon_name, NULL, 0, tooltip,
                                   NULL, 0, 1, NULL, NULL);
}

#endif
