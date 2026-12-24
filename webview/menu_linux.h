// GTK3 menu implementation, included in V's C translation unit.
#ifndef VULPI_MENU_LINUX_H
#define VULPI_MENU_LINUX_H

#include "menu_native.h"
#include <string.h>

static VulpiMenuCheckToggleFn g_vulpi_menu_check_cb = NULL;
static VulpiMenuActionFn g_vulpi_menu_action_cb = NULL;

static void vulpi_gtk_menu_set_check_cb(void *cb) {
    g_vulpi_menu_check_cb = (VulpiMenuCheckToggleFn)cb;
}

static void vulpi_gtk_menu_set_action_cb(void *cb) {
    g_vulpi_menu_action_cb = (VulpiMenuActionFn)cb;
}

typedef struct {
    char *id;
    char *script;
    char *about_app;
    char *about_ver;
    char *about_copy;
    char *about_web;
    char *about_web_label;
    char *about_icon;
    unsigned char *about_icon_rgba;
    int about_icon_w;
    int about_icon_h;
    unsigned char *about_icon_png;
    int about_icon_png_len;
    int role;
    int is_check;
    int is_application;
    int emit_event_only;
    int accel_mode; // 0=default, 1=none, 2=display_only
    guint accel_key;
    GdkModifierType accel_mods;
    GtkWidget *window;
    GtkWidget *view;
} VulpiGtkMenuData;

typedef struct {
    GtkWidget *view;
    char *closed_script;
    int closed_emitted;
} VulpiGtkPopupData;

static void vulpi_gtk_pixbuf_free(guchar *pixels, gpointer data) {
    (void)data;
    g_free(pixels);
}

static void vulpi_gtk_menu_data_free(gpointer ptr) {
    VulpiGtkMenuData *d = (VulpiGtkMenuData *)ptr;
    if (!d) return;
    g_free(d->id);
    g_free(d->script);
    g_free(d->about_app);
    g_free(d->about_ver);
    g_free(d->about_copy);
    g_free(d->about_web);
    g_free(d->about_web_label);
    g_free(d->about_icon);
    g_free(d->about_icon_rgba);
    g_free(d->about_icon_png);
    g_free(d);
}

static void vulpi_gtk_popup_data_free(gpointer ptr) {
    VulpiGtkPopupData *pd = (VulpiGtkPopupData *)ptr;
    if (!pd) return;
    if (pd->view != NULL) {
        g_object_remove_weak_pointer(G_OBJECT(pd->view), (gpointer *)&pd->view);
        pd->view = NULL;
    }
    g_free(pd->closed_script);
    g_free(pd);
}

static void vulpi_gtk_menu_toggled(GtkCheckMenuItem *item, gpointer unused) {
    (void)unused;
    VulpiGtkMenuData *d = (VulpiGtkMenuData *)g_object_get_data(G_OBJECT(item), "vulpi-menu-data");
    if (!d || !d->is_application || !d->id || !d->id[0]) return;
    int active = gtk_check_menu_item_get_active(item) ? 1 : 0;
    if (g_vulpi_menu_check_cb != NULL) {
        g_vulpi_menu_check_cb((void *)d->window, d->id, active);
    }
}

// vulpi_gtk_scale_about_pixbuf scales `pb` down only when width or height
// exceeds 128 px, preserving aspect ratio for PNG, file, and RGBA icons.
static GdkPixbuf *vulpi_gtk_scale_about_pixbuf(GdkPixbuf *pb) {
    if (pb == NULL) return NULL;
    const int max_dim = 128;
    int pw = gdk_pixbuf_get_width(pb);
    int ph = gdk_pixbuf_get_height(pb);
    if (pw <= 0 || ph <= 0) return NULL;
    if (pw <= max_dim && ph <= max_dim) {
        g_object_ref(pb);
        return pb;
    }
    int nw = pw;
    int nh = ph;
    if (pw >= ph) {
        nw = max_dim;
        nh = (int)((double)ph * (double)max_dim / (double)pw + 0.5);
        if (nh < 1) nh = 1;
    } else {
        nh = max_dim;
        nw = (int)((double)pw * (double)max_dim / (double)ph + 0.5);
        if (nw < 1) nw = 1;
    }
    GdkPixbuf *scaled = gdk_pixbuf_scale_simple(pb, nw, nh, GDK_INTERP_BILINEAR);
    if (scaled != NULL) {
        return scaled;
    }
    g_object_ref(pb);
    return pb;
}

static void vulpi_gtk_menu_activate(GtkMenuItem *item, gpointer unused) {
    (void)unused;
    VulpiGtkMenuData *d = (VulpiGtkMenuData *)g_object_get_data(G_OBJECT(item), "vulpi-menu-data");
    if (!d) return;
    if (d->role == 2) { // about
        GtkAboutDialog *dlg = GTK_ABOUT_DIALOG(gtk_about_dialog_new());
        if (d->about_app && d->about_app[0]) gtk_about_dialog_set_program_name(dlg, d->about_app);
        if (d->about_ver && d->about_ver[0]) gtk_about_dialog_set_version(dlg, d->about_ver);
        if (d->about_copy && d->about_copy[0]) gtk_about_dialog_set_copyright(dlg, d->about_copy);
        if (d->about_web && d->about_web[0]) {
            gtk_about_dialog_set_website(dlg, d->about_web);
            if (d->about_web_label && d->about_web_label[0]) {
                gtk_about_dialog_set_website_label(dlg, d->about_web_label);
            }
        }
        if (d->about_icon_png != NULL && d->about_icon_png_len > 0) {
            GdkPixbufLoader *loader = gdk_pixbuf_loader_new();
            if (loader != NULL) {
                GError *lerr = NULL;
                if (gdk_pixbuf_loader_write(loader, d->about_icon_png, (gsize)d->about_icon_png_len, &lerr) &&
                    gdk_pixbuf_loader_close(loader, &lerr)) {
                    GdkPixbuf *pb = gdk_pixbuf_loader_get_pixbuf(loader);
                    GdkPixbuf *logo = vulpi_gtk_scale_about_pixbuf(pb);
                    if (logo != NULL) {
                        gtk_about_dialog_set_logo(dlg, logo);
                        g_object_unref(logo);
                    }
                }
                if (lerr) g_error_free(lerr);
                g_object_unref(loader);
            }
        } else if (d->about_icon && d->about_icon[0]) {
            GdkPixbuf *pb = gdk_pixbuf_new_from_file(d->about_icon, NULL);
            if (pb != NULL) {
                GdkPixbuf *logo = vulpi_gtk_scale_about_pixbuf(pb);
                if (logo != NULL) {
                    gtk_about_dialog_set_logo(dlg, logo);
                    g_object_unref(logo);
                }
                g_object_unref(pb);
            }
        } else if (d->about_icon_rgba != NULL && d->about_icon_w > 0 && d->about_icon_h > 0) {
            size_t sz = (size_t)d->about_icon_w * (size_t)d->about_icon_h * 4;
            guchar *pix = (guchar *)g_malloc(sz);
            if (pix) {
                memcpy(pix, d->about_icon_rgba, sz); // DevSkim: ignore DS121708 (sz allocated immediately above for w*h*4)
                GdkPixbuf *pb = gdk_pixbuf_new_from_data(pix, GDK_COLORSPACE_RGB, TRUE, 8,
                    d->about_icon_w, d->about_icon_h, d->about_icon_w * 4,
                    vulpi_gtk_pixbuf_free, NULL);
                if (pb) {
                    GdkPixbuf *logo = vulpi_gtk_scale_about_pixbuf(pb);
                    if (logo != NULL) {
                        gtk_about_dialog_set_logo(dlg, logo);
                        g_object_unref(logo);
                    }
                    g_object_unref(pb);
                } else {
                    g_free(pix);
                }
            }
        }
        if (d->window) gtk_window_set_transient_for(GTK_WINDOW(dlg), GTK_WINDOW(d->window));
        g_signal_connect(dlg, "response", G_CALLBACK(gtk_widget_destroy), NULL);
        gtk_widget_show(GTK_WIDGET(dlg));
    } else if (d->emit_event_only) {
        if (g_vulpi_menu_action_cb != NULL && d->id && d->id[0]) {
            g_vulpi_menu_action_cb((void *)d->window, d->id);
        }
        if (d->script && d->script[0] && d->view) {
            webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(d->view), d->script, -1,
                NULL, NULL, NULL, NULL, NULL);
        }
    } else if (d->role == 3 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_CUT);
    } else if (d->role == 4 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_COPY);
    } else if (d->role == 5 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_PASTE);
    } else if (d->role == 6 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_SELECT_ALL);
    } else if (d->role == 11 && d->window) {
        gtk_window_close(GTK_WINDOW(d->window));
    } else if (d->role == 12 && d->window) {
        gtk_window_iconify(GTK_WINDOW(d->window));
    } else if (d->role == 13 && d->window) {
        if (gtk_window_is_maximized(GTK_WINDOW(d->window))) {
            gtk_window_unmaximize(GTK_WINDOW(d->window));
        } else {
            gtk_window_maximize(GTK_WINDOW(d->window));
        }
    } else if (d->role == 14 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_UNDO);
    } else if (d->role == 15 && d->view) {
        webkit_web_view_execute_editing_command(WEBKIT_WEB_VIEW(d->view), WEBKIT_EDITING_COMMAND_REDO);
    }
    if (!d->emit_event_only && d->role == 0) {
        if (g_vulpi_menu_action_cb != NULL && d->id && d->id[0]) {
            g_vulpi_menu_action_cb((void *)d->window, d->id);
        }
        if (d->script && d->script[0] && d->view) {
            webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(d->view), d->script, -1,
                NULL, NULL, NULL, NULL, NULL);
        }
    }
}

static const char *vulpi_gtk_keysym_for_token(const char *last) {
    if (!last || !last[0]) return NULL;
    if (g_ascii_strcasecmp(last, "Space") == 0) return "space";
    if (g_ascii_strcasecmp(last, "Backspace") == 0) return "BackSpace";
    if (g_ascii_strcasecmp(last, "PageUp") == 0) return "Page_Up";
    if (g_ascii_strcasecmp(last, "PageDown") == 0) return "Page_Down";
    if (g_ascii_strcasecmp(last, "PrintScreen") == 0) return "Print";
    if (g_ascii_strcasecmp(last, "Plus") == 0) return "plus";
    if (strcmp(last, ",") == 0) return "comma";
    if (strcmp(last, ".") == 0) return "period";
    if (strcmp(last, "/") == 0) return "slash";
    if (strcmp(last, "-") == 0) return "minus";
    if (strcmp(last, "=") == 0) return "equal";
    if (strcmp(last, "[") == 0) return "bracketleft";
    if (strcmp(last, "]") == 0) return "bracketright";
    if (strcmp(last, ";") == 0) return "semicolon";
    if (strcmp(last, "'") == 0) return "apostrophe";
    if (strcmp(last, "\\") == 0) return "backslash";
    if (strcmp(last, "`") == 0) return "grave";
    return NULL;
}

static gboolean vulpi_gtk_parse_accel(const char *canon, guint *out_key, GdkModifierType *out_mods) {
    if (!canon || !canon[0]) return FALSE;
    GString *mod_gs = g_string_new("");
    char buf[129];
    size_t len = strnlen(canon, 128);
    for (size_t i = 0; i < len; ++i) buf[i] = canon[i];
    buf[len] = '\0';
    char *saveptr = NULL;
    char *tok = strtok_r(buf, "+", &saveptr);
    char *last = NULL;
    while (tok) {
        char *next = strtok_r(NULL, "+", &saveptr);
        if (next) {
            if (g_ascii_strcasecmp(tok, "CmdOrCtrl") == 0) g_string_append(mod_gs, "<Primary>");
            else if (g_ascii_strcasecmp(tok, "Ctrl") == 0) g_string_append(mod_gs, "<Control>");
            else if (g_ascii_strcasecmp(tok, "Alt") == 0) g_string_append(mod_gs, "<Alt>");
            else if (g_ascii_strcasecmp(tok, "Shift") == 0) g_string_append(mod_gs, "<Shift>");
            else if (g_ascii_strcasecmp(tok, "Meta") == 0) g_string_append(mod_gs, "<Super>");
        } else {
            last = tok;
        }
        tok = next;
    }
    if (!last || !last[0]) {
        g_string_free(mod_gs, TRUE);
        return FALSE;
    }
    GString *full_gs = g_string_new(mod_gs->str);
    const char *mapped = vulpi_gtk_keysym_for_token(last);
    if (mapped != NULL) {
        g_string_append(full_gs, mapped);
    } else if (last[0] != '\0' && last[1] == '\0' && last[0] >= 'A' && last[0] <= 'Z') {
        g_string_append_c(full_gs, (gchar)(last[0] + 32));
    } else {
        g_string_append(full_gs, last);
    }
    *out_key = 0;
    *out_mods = 0;
    gtk_accelerator_parse(full_gs->str, out_key, out_mods);
    if (*out_key == 0 && g_utf8_validate(last, -1, NULL)) {
        const char *next_ch = g_utf8_next_char(last);
        if (next_ch != NULL && next_ch[0] == '\0') {
            gunichar uc = g_utf8_get_char(last);
            guint kv = gdk_unicode_to_keyval(uc);
            if (kv != 0 && kv != GDK_KEY_VoidSymbol) {
                guint dummy_key = 0;
                GdkModifierType parsed_mods = 0;
                GString *dummy_gs = g_string_new(mod_gs->str);
                g_string_append_c(dummy_gs, 'a');
                gtk_accelerator_parse(dummy_gs->str, &dummy_key, &parsed_mods);
                g_string_free(dummy_gs, TRUE);
                if (dummy_key != 0) {
                    *out_key = kv;
                    *out_mods = parsed_mods;
                }
            }
        }
    }
    g_string_free(full_gs, TRUE);
    g_string_free(mod_gs, TRUE);
    return *out_key != 0;
}

static int vulpi_gtk_menu_validate_accels(const VulpiMenuEntry *entries, int count) {
    for (int i = 0; i < count; ++i) {
        const VulpiMenuEntry *entry = &entries[i];
        if (entry->kind == 0 && entry->accelerator && entry->accelerator[0]) {
            guint akey = 0;
            GdkModifierType amods = 0;
            if (!vulpi_gtk_parse_accel(entry->accelerator, &akey, &amods) || akey == 0) {
                return 0;
            }
        }
    }
    return 1;
}

static const char *vulpi_gtk_default_role_accel(int role) {
    switch (role) {
        case 3: return "Ctrl+X";
        case 4: return "Ctrl+C";
        case 5: return "Ctrl+V";
        case 6: return "Ctrl+A";
        case 11: return "Ctrl+Q";
        case 14: return "Ctrl+Z";
        case 15: return "Ctrl+Shift+Z";
        default: return NULL;
    }
}

// GtkMenuShell owns each appended item; submenus belong to their item.
static GtkWidget *vulpi_gtk_menu_build(GtkWidget *window, GtkWidget *view,
    const VulpiMenuEntry *entries, int count, gboolean application,
    GtkAccelGroup *accel_group, GHashTable *id_map) {
    GtkWidget *root = application ? gtk_menu_bar_new() : gtk_menu_new();
    GtkWidget **parents = g_new0(GtkWidget *, count);
    for (int i = 0; i < count; ++i) {
        const VulpiMenuEntry *entry = &entries[i];
        GtkWidget *parent = entry->parent < 0 ? root : parents[entry->parent];
        GtkWidget *item = NULL;
        if (entry->kind == 2 || entry->role == 1) {
            item = gtk_separator_menu_item_new();
        } else if (entry->is_check) {
            item = gtk_check_menu_item_new_with_label(entry->label);
            gtk_check_menu_item_set_active(GTK_CHECK_MENU_ITEM(item), entry->checked != 0);
        } else {
            item = gtk_menu_item_new_with_label(entry->label);
        }
        gtk_menu_shell_append(GTK_MENU_SHELL(parent), item);
        gtk_widget_set_sensitive(item, entry->enabled != 0);
        if (!entry->visible) {
            gtk_widget_set_no_show_all(item, TRUE);
            gtk_widget_hide(item);
        }
        if (id_map != NULL && entry->id && entry->id[0]) {
            g_hash_table_insert(id_map, g_strdup(entry->id), item);
        }
        if (entry->kind == 1) {
            parents[i] = gtk_menu_new();
            gtk_menu_item_set_submenu(GTK_MENU_ITEM(item), parents[i]);
        } else if (entry->kind == 0) {
            VulpiGtkMenuData *data = g_new0(VulpiGtkMenuData, 1);
            data->id = g_strdup(entry->id ? entry->id : "");
            data->script = g_strdup(entry->script ? entry->script : "");
            data->about_app = g_strdup(entry->about_app_name ? entry->about_app_name : "");
            data->about_ver = g_strdup(entry->about_version ? entry->about_version : "");
            data->about_copy = g_strdup(entry->about_copyright ? entry->about_copyright : "");
            data->about_web = g_strdup(entry->about_website ? entry->about_website : "");
            data->about_web_label = g_strdup(entry->about_website_label ? entry->about_website_label : "");
            data->about_icon = g_strdup(entry->about_icon_path ? entry->about_icon_path : "");
            if (entry->about_icon_rgba != NULL && entry->about_icon_width > 0 &&
                entry->about_icon_height > 0 && entry->about_icon_width <= 4096 &&
                entry->about_icon_height <= 4096) {
                size_t sz = (size_t)entry->about_icon_width * (size_t)entry->about_icon_height * 4;
                data->about_icon_rgba = (unsigned char *)g_malloc(sz);
                if (data->about_icon_rgba) {
                    memcpy(data->about_icon_rgba, entry->about_icon_rgba, sz); // DevSkim: ignore DS121708 (sz bounded <= 4096*4096*4)
                    data->about_icon_w = entry->about_icon_width;
                    data->about_icon_h = entry->about_icon_height;
                }
            }
            if (entry->about_icon_png != NULL && entry->about_icon_png_len > 0 &&
                entry->about_icon_png_len <= 16 * 1024 * 1024) {
                size_t psz = (size_t)entry->about_icon_png_len;
                data->about_icon_png = (unsigned char *)g_malloc(psz);
                if (data->about_icon_png) {
                    memcpy(data->about_icon_png, entry->about_icon_png, psz); // DevSkim: ignore DS121708 (psz bounded <= 16 MiB)
                    data->about_icon_png_len = entry->about_icon_png_len;
                }
            }
            data->role = entry->role;
            data->is_check = entry->is_check ? 1 : 0;
            data->is_application = application ? 1 : 0;
            data->emit_event_only = entry->emit_event_only ? 1 : 0;
            data->accel_mode = entry->accelerator_mode;
            data->window = window;
            data->view = view;
            g_object_set_data_full(G_OBJECT(item), "vulpi-menu-data", data, vulpi_gtk_menu_data_free);
            if (entry->is_check && application) {
                g_signal_connect(item, "toggled", G_CALLBACK(vulpi_gtk_menu_toggled), NULL);
            }
            g_signal_connect(item, "activate", G_CALLBACK(vulpi_gtk_menu_activate), NULL);
            if (entry->accelerator_mode != 1) { // 1 == none: suppress both explicit and default role accel
                const char *eff_accel = (entry->accelerator && entry->accelerator[0])
                    ? entry->accelerator
                    : (application ? vulpi_gtk_default_role_accel(entry->role) : NULL);
                if (eff_accel != NULL && eff_accel[0]) {
                    guint akey = 0;
                    GdkModifierType amods = 0;
                    if (vulpi_gtk_parse_accel(eff_accel, &akey, &amods) && akey != 0) {
                        if (entry->accelerator_mode == 2) {
                            // display_only: show shortcut hint without capturing keystrokes in GtkAccelGroup.
                            GtkWidget *child = gtk_bin_get_child(GTK_BIN(item));
                            if (child != NULL && GTK_IS_ACCEL_LABEL(child)) {
                                gtk_accel_label_set_accel(GTK_ACCEL_LABEL(child), akey, amods);
                            }
                        } else if (accel_group != NULL) {
                            gtk_widget_add_accelerator(item, "activate", accel_group, akey, amods, GTK_ACCEL_VISIBLE);
                            data->accel_key = akey;
                            data->accel_mods = amods;
                        }
                    }
                }
            }
        }
    }
    g_free(parents);
    return root;
}

static void vulpi_gtk_popup_emit_closed(GtkWidget *popup) {
    if (popup == NULL) return;
    VulpiGtkPopupData *pd = (VulpiGtkPopupData *)g_object_get_data(G_OBJECT(popup), "vulpi-popup-data");
    if (pd == NULL || pd->closed_emitted) return;
    pd->closed_emitted = 1;
    if (pd->view != NULL && GTK_IS_WIDGET(pd->view) &&
        !gtk_widget_in_destruction(pd->view) &&
        pd->closed_script != NULL && pd->closed_script[0] != '\0') {
        webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(pd->view),
            pd->closed_script, -1, NULL, NULL, NULL, NULL, NULL);
    }
}

static gboolean vulpi_gtk_popup_idle_close_cb(gpointer data) {
    GtkWidget *popup = (GtkWidget *)data;
    if (popup != NULL) {
        if (GTK_IS_WIDGET(popup)) {
            vulpi_gtk_popup_emit_closed(popup);
        }
        g_object_unref(popup);
    }
    return G_SOURCE_REMOVE;
}

static void vulpi_gtk_popup_deactivate(GtkMenuShell *popup, gpointer unused) {
    (void)unused;
    if (popup != NULL) {
        g_object_ref(popup);
        g_idle_add(vulpi_gtk_popup_idle_close_cb, popup);
    }
}

static void vulpi_gtk_popup_destroy(GtkWidget *popup, gpointer window) {
    vulpi_gtk_popup_emit_closed(popup);
    if (g_object_get_data(G_OBJECT(window), "vulpi-popup") == popup)
        g_object_set_data(G_OBJECT(window), "vulpi-popup", NULL);
}

static void vulpi_gtk_popup_dismiss(GtkMenuShell *popup, gpointer unused) {
    (void)unused;
    vulpi_gtk_popup_emit_closed(GTK_WIDGET(popup));
    gtk_widget_destroy(GTK_WIDGET(popup));
}

static void vulpi_gtk_popup_close(GtkWidget *window, gpointer unused) {
    (void)unused;
    GtkWidget *popup = g_object_get_data(G_OBJECT(window), "vulpi-popup");
    if (popup != NULL) gtk_widget_destroy(popup);
}

static void vulpi_gtk_menu_layout(void *window, void *view) {
    GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(window), box);
    gtk_box_pack_start(GTK_BOX(box), GTK_WIDGET(view), TRUE, TRUE, 0);
    g_object_set_data(G_OBJECT(window), "vulpi-menu-box", box);
    g_signal_connect(window, "destroy", G_CALLBACK(vulpi_gtk_popup_close), NULL);
}

static int vulpi_gtk_menu_set(void *window, void *view,
    const VulpiMenuEntry *entries, int count) {
    GtkWidget *box = g_object_get_data(G_OBJECT(window), "vulpi-menu-box");
    if (box == NULL) return 0;
    if (count > 0 && !vulpi_gtk_menu_validate_accels(entries, count)) {
        return 0;
    }
    GtkWidget *old = g_object_get_data(G_OBJECT(window), "vulpi-menu-bar");
    GtkAccelGroup *old_accel = g_object_get_data(G_OBJECT(window), "vulpi-accel-group");
    if (old_accel != NULL) {
        g_object_ref(old_accel);
    }
    g_object_set_data(G_OBJECT(window), "vulpi-menu-id-map", NULL);
    if (old != NULL) {
        gtk_widget_destroy(old);
        g_object_set_data(G_OBJECT(window), "vulpi-menu-bar", NULL);
    }
    if (old_accel != NULL) {
        gtk_window_remove_accel_group(GTK_WINDOW(window), old_accel);
        g_object_set_data(G_OBJECT(window), "vulpi-accel-group", NULL);
        g_object_unref(old_accel);
    }
    GtkAccelGroup *new_accel = count > 0 ? gtk_accel_group_new() : NULL;
    if (new_accel != NULL) {
        gtk_window_add_accel_group(GTK_WINDOW(window), new_accel);
        g_object_set_data_full(G_OBJECT(window), "vulpi-accel-group", new_accel, g_object_unref);
    }
    GHashTable *id_map = count > 0
        ? g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL)
        : NULL;
    if (id_map != NULL) {
        g_object_set_data_full(G_OBJECT(window), "vulpi-menu-id-map", id_map,
            (GDestroyNotify)g_hash_table_destroy);
    }
    GtkWidget *bar = count > 0
        ? vulpi_gtk_menu_build(GTK_WIDGET(window), GTK_WIDGET(view), entries, count, TRUE, new_accel, id_map)
        : NULL;
    g_object_set_data(G_OBJECT(window), "vulpi-menu-bar", bar);
    if (bar != NULL) {
        gtk_box_pack_start(GTK_BOX(box), bar, FALSE, FALSE, 0);
        gtk_box_reorder_child(GTK_BOX(box), bar, 0);
        gtk_widget_show_all(bar);
    }
    return 1;
}

static int vulpi_gtk_menu_update_item_enabled(void *window, const char *id, int enabled) {
    if (!window || !id || !id[0]) return 0;
    GHashTable *id_map = (GHashTable *)g_object_get_data(G_OBJECT(window), "vulpi-menu-id-map");
    if (!id_map) return 0;
    GtkWidget *item = (GtkWidget *)g_hash_table_lookup(id_map, id);
    if (!item || !GTK_IS_WIDGET(item)) return 0;
    gtk_widget_set_sensitive(item, enabled != 0);
    return 1;
}

static int vulpi_gtk_menu_update_item_checked(void *window, const char *id, int checked) {
    if (!window || !id || !id[0]) return 0;
    GHashTable *id_map = (GHashTable *)g_object_get_data(G_OBJECT(window), "vulpi-menu-id-map");
    if (!id_map) return 0;
    GtkWidget *item = (GtkWidget *)g_hash_table_lookup(id_map, id);
    if (!item || !GTK_IS_CHECK_MENU_ITEM(item)) return 0;
    g_signal_handlers_block_by_func(item, (gpointer)vulpi_gtk_menu_toggled, NULL);
    gtk_check_menu_item_set_active(GTK_CHECK_MENU_ITEM(item), checked != 0);
    g_signal_handlers_unblock_by_func(item, (gpointer)vulpi_gtk_menu_toggled, NULL);
    return 1;
}

static int vulpi_gtk_menu_apply_item_accel(GtkWidget *item, GtkAccelGroup *accel_group,
    const char *accel, guint new_key, GdkModifierType new_mods) {
    VulpiGtkMenuData *data = (VulpiGtkMenuData *)g_object_get_data(G_OBJECT(item), "vulpi-menu-data");
    if (!data) return 0;
    if (accel_group != NULL && data->accel_key != 0) {
        gtk_widget_remove_accelerator(item, accel_group, data->accel_key, data->accel_mods);
        data->accel_key = 0;
        data->accel_mods = 0;
    }
    if (data->accel_mode == 1) {
        return 1;
    }
    if (data->accel_mode == 2) {
        GtkWidget *child = gtk_bin_get_child(GTK_BIN(item));
        if (child != NULL && GTK_IS_ACCEL_LABEL(child)) {
            if (accel && accel[0] && new_key != 0) {
                gtk_accel_label_set_accel(GTK_ACCEL_LABEL(child), new_key, new_mods);
            } else {
                gtk_accel_label_set_accel(GTK_ACCEL_LABEL(child), 0, (GdkModifierType)0);
            }
        }
        return 1;
    }
    if (accel_group != NULL && accel && accel[0] && new_key != 0) {
        gtk_widget_add_accelerator(item, "activate", accel_group, new_key, new_mods, GTK_ACCEL_VISIBLE);
        data->accel_key = new_key;
        data->accel_mods = new_mods;
    }
    return 1;
}

static int vulpi_gtk_menu_update_item_accelerator(void *window, const char *id, const char *accel) {
    if (!window || !id || !id[0]) return 0;
    GHashTable *id_map = (GHashTable *)g_object_get_data(G_OBJECT(window), "vulpi-menu-id-map");
    GtkAccelGroup *accel_group = (GtkAccelGroup *)g_object_get_data(G_OBJECT(window), "vulpi-accel-group");
    if (!id_map) return 0;
    GtkWidget *item = (GtkWidget *)g_hash_table_lookup(id_map, id);
    if (!item || !GTK_IS_MENU_ITEM(item)) return 0;
    guint new_key = 0;
    GdkModifierType new_mods = 0;
    if (accel && accel[0]) {
        if (!vulpi_gtk_parse_accel(accel, &new_key, &new_mods) || new_key == 0) {
            return 0;
        }
    }
    return vulpi_gtk_menu_apply_item_accel(item, accel_group, accel, new_key, new_mods);
}

static int vulpi_gtk_menu_update_accelerators(void *window, const char * const *ids,
    const char * const *accels, int count) {
    if (!window) return 0;
    if (count <= 0) return 1;
    if (!ids || !accels) return 0;
    GHashTable *id_map = (GHashTable *)g_object_get_data(G_OBJECT(window), "vulpi-menu-id-map");
    GtkAccelGroup *accel_group = (GtkAccelGroup *)g_object_get_data(G_OBJECT(window), "vulpi-accel-group");
    if (!id_map) return 0;
    GtkWidget **items = g_new0(GtkWidget *, count);
    guint *keys = g_new0(guint, count);
    GdkModifierType *mods = g_new0(GdkModifierType, count);
    for (int i = 0; i < count; ++i) {
        const char *id = ids[i];
        const char *accel = accels[i];
        if (!id || !id[0]) {
            g_free(items); g_free(keys); g_free(mods);
            return 0;
        }
        GtkWidget *item = (GtkWidget *)g_hash_table_lookup(id_map, id);
        if (!item || !GTK_IS_MENU_ITEM(item) ||
            !g_object_get_data(G_OBJECT(item), "vulpi-menu-data")) {
            g_free(items); g_free(keys); g_free(mods);
            return 0;
        }
        items[i] = item;
        if (accel && accel[0]) {
            if (!vulpi_gtk_parse_accel(accel, &keys[i], &mods[i]) || keys[i] == 0) {
                g_free(items); g_free(keys); g_free(mods);
                return 0;
            }
        }
    }
    for (int i = 0; i < count; ++i) {
        vulpi_gtk_menu_apply_item_accel(items[i], accel_group, accels[i], keys[i], mods[i]);
    }
    g_free(items);
    g_free(keys);
    g_free(mods);
    return 1;
}

static int vulpi_gtk_menu_popup_at(void *window, void *view,
    const VulpiMenuEntry *entries, int count, int has_x, double x, int has_y, double y,
    const char *closed_script) {
    GdkWindow *anchor = gtk_widget_get_window(GTK_WIDGET(view));
    if (anchor == NULL) return 0;
    if (count <= 0 || !vulpi_gtk_menu_validate_accels(entries, count)) return 0;
    GtkWidget *old = g_object_get_data(G_OBJECT(window), "vulpi-popup");
    if (old != NULL) gtk_widget_destroy(old);
    GtkWidget *menu = vulpi_gtk_menu_build(GTK_WIDGET(window), GTK_WIDGET(view), entries, count, FALSE, NULL, NULL);
    g_object_ref_sink(menu);
    VulpiGtkPopupData *pd = g_new0(VulpiGtkPopupData, 1);
    pd->view = GTK_WIDGET(view);
    if (pd->view != NULL) {
        g_object_add_weak_pointer(G_OBJECT(pd->view), (gpointer *)&pd->view);
    }
    pd->closed_script = g_strdup(closed_script ? closed_script : "");
    g_object_set_data_full(G_OBJECT(menu), "vulpi-popup-data", pd, vulpi_gtk_popup_data_free);
    gtk_menu_attach_to_widget(GTK_MENU(menu), GTK_WIDGET(view), NULL);
    g_object_set_data(G_OBJECT(window), "vulpi-popup", menu);
    g_signal_connect(menu, "destroy", G_CALLBACK(vulpi_gtk_popup_destroy), window);
    g_signal_connect(menu, "deactivate", G_CALLBACK(vulpi_gtk_popup_deactivate), NULL);
    g_signal_connect(menu, "selection-done", G_CALLBACK(vulpi_gtk_popup_dismiss), NULL);
    gtk_widget_show_all(menu);
    // Anchor at explicit coordinates if supplied, or at the pointer otherwise.
    GdkRectangle rect = {0, 0, 1, 1};
    if (!has_x || !has_y) {
        GdkSeat *seat = gdk_display_get_default_seat(gdk_window_get_display(anchor));
        GdkDevice *pointer = seat != NULL ? gdk_seat_get_pointer(seat) : NULL;
        if (pointer != NULL) {
            gdk_window_get_device_position(anchor, pointer, &rect.x, &rect.y, NULL);
        }
    }
    if (has_x) rect.x = (int)x;
    if (has_y) rect.y = (int)y;
    GdkEvent *event = gtk_get_current_event();
    gtk_menu_popup_at_rect(GTK_MENU(menu), anchor, &rect,
        GDK_GRAVITY_NORTH_WEST, GDK_GRAVITY_NORTH_WEST, event);
    if (event != NULL) gdk_event_free(event);
    g_object_unref(menu); // attached widget owns popup until destroy
    return 1;
}

static int vulpi_gtk_menu_popup(void *window, void *view,
    const VulpiMenuEntry *entries, int count) {
    return vulpi_gtk_menu_popup_at(window, view, entries, count, 0, 0.0, 0, 0.0,
        "window.__vulpi__ && window.__vulpi__.emit(\"menu:closed\", \"\");");
}
#endif
