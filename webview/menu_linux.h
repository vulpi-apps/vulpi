// GTK3 menu implementation, included in V's C translation unit.
#ifndef VULPI_MENU_LINUX_H
#define VULPI_MENU_LINUX_H

#include "menu_native.h"
#include <string.h>

typedef struct {
    char *script;
    char *about_app;
    char *about_ver;
    char *about_copy;
    char *about_web;
    char *about_icon;
    int role;
    GtkWidget *window;
    GtkWidget *view;
} VulpiGtkMenuData;

static void vulpi_gtk_menu_data_free(gpointer ptr) {
    VulpiGtkMenuData *d = (VulpiGtkMenuData *)ptr;
    if (!d) return;
    g_free(d->script);
    g_free(d->about_app);
    g_free(d->about_ver);
    g_free(d->about_copy);
    g_free(d->about_web);
    g_free(d->about_icon);
    g_free(d);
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
        if (d->about_web && d->about_web[0]) gtk_about_dialog_set_website(dlg, d->about_web);
        if (d->about_icon && d->about_icon[0]) {
            GdkPixbuf *pb = gdk_pixbuf_new_from_file_at_scale(d->about_icon, 64, 64, TRUE, NULL);
            if (pb) {
                gtk_about_dialog_set_logo(dlg, pb);
                g_object_unref(pb);
            }
        }
        if (d->window) gtk_window_set_transient_for(GTK_WINDOW(dlg), GTK_WINDOW(d->window));
        g_signal_connect(dlg, "response", G_CALLBACK(gtk_widget_destroy), NULL);
        gtk_widget_show(GTK_WIDGET(dlg));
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
    }
    if (d->script && d->script[0] && d->view) {
        webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(d->view), d->script, -1,
            NULL, NULL, NULL, NULL, NULL);
    }
}

static gboolean vulpi_gtk_parse_accel(const char *canon, guint *out_key, GdkModifierType *out_mods) {
    if (!canon || !canon[0]) return FALSE;
    GString *gs = g_string_new("");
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
            if (g_ascii_strcasecmp(tok, "CmdOrCtrl") == 0) g_string_append(gs, "<Primary>");
            else if (g_ascii_strcasecmp(tok, "Ctrl") == 0) g_string_append(gs, "<Control>");
            else if (g_ascii_strcasecmp(tok, "Alt") == 0) g_string_append(gs, "<Alt>");
            else if (g_ascii_strcasecmp(tok, "Shift") == 0) g_string_append(gs, "<Shift>");
            else if (g_ascii_strcasecmp(tok, "Meta") == 0) g_string_append(gs, "<Super>");
        } else {
            last = tok;
        }
        tok = next;
    }
    if (last && last[0]) {
        if (g_ascii_strcasecmp(last, "Space") == 0) g_string_append(gs, "space");
        else if (g_ascii_strcasecmp(last, "Backspace") == 0) g_string_append(gs, "BackSpace");
        else if (g_ascii_strcasecmp(last, "PageUp") == 0) g_string_append(gs, "Page_Up");
        else if (g_ascii_strcasecmp(last, "PageDown") == 0) g_string_append(gs, "Page_Down");
        else if (g_ascii_strcasecmp(last, "Plus") == 0) g_string_append(gs, "plus");
        else if (strcmp(last, ",") == 0) g_string_append(gs, "comma");
        else if (strcmp(last, ".") == 0) g_string_append(gs, "period");
        else if (strcmp(last, "/") == 0) g_string_append(gs, "slash");
        else if (strcmp(last, "-") == 0) g_string_append(gs, "minus");
        else if (strcmp(last, "=") == 0) g_string_append(gs, "equal");
        else if (last[0] != '\0' && last[1] == '\0' && last[0] >= 'A' && last[0] <= 'Z') {
            g_string_append_c(gs, (gchar)(last[0] + 32));
        } else {
            g_string_append(gs, last);
        }
    }
    *out_key = 0;
    *out_mods = 0;
    gtk_accelerator_parse(gs->str, out_key, out_mods);
    g_string_free(gs, TRUE);
    return *out_key != 0;
}

// GtkMenuShell owns each appended item; submenus belong to their item.
static GtkWidget *vulpi_gtk_menu_build(GtkWidget *window, GtkWidget *view,
    const VulpiMenuEntry *entries, int count, gboolean application, GtkAccelGroup *accel_group) {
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
        if (entry->kind == 1) {
            parents[i] = gtk_menu_new();
            gtk_menu_item_set_submenu(GTK_MENU_ITEM(item), parents[i]);
        } else if (entry->kind == 0) {
            VulpiGtkMenuData *data = g_new0(VulpiGtkMenuData, 1);
            data->script = g_strdup(entry->script ? entry->script : "");
            data->about_app = g_strdup(entry->about_app_name ? entry->about_app_name : "");
            data->about_ver = g_strdup(entry->about_version ? entry->about_version : "");
            data->about_copy = g_strdup(entry->about_copyright ? entry->about_copyright : "");
            data->about_web = g_strdup(entry->about_website ? entry->about_website : "");
            data->about_icon = g_strdup(entry->about_icon_path ? entry->about_icon_path : "");
            data->role = entry->role;
            data->window = window;
            data->view = view;
            g_object_set_data_full(G_OBJECT(item), "vulpi-menu-data", data, vulpi_gtk_menu_data_free);
            g_signal_connect(item, "activate", G_CALLBACK(vulpi_gtk_menu_activate), NULL);
            if (accel_group != NULL && entry->accelerator && entry->accelerator[0]) {
                guint akey = 0;
                GdkModifierType amods = 0;
                if (vulpi_gtk_parse_accel(entry->accelerator, &akey, &amods)) {
                    gtk_widget_add_accelerator(item, "activate", accel_group, akey, amods, GTK_ACCEL_VISIBLE);
                }
            }
        }
    }
    g_free(parents);
    return root;
}

static void vulpi_gtk_popup_destroy(GtkWidget *popup, gpointer window) {
    if (g_object_get_data(G_OBJECT(window), "vulpi-popup") == popup)
        g_object_set_data(G_OBJECT(window), "vulpi-popup", NULL);
}

static void vulpi_gtk_popup_dismiss(GtkMenuShell *popup, gpointer unused) {
    (void)unused;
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
    GtkWidget *old = g_object_get_data(G_OBJECT(window), "vulpi-menu-bar");
    GtkAccelGroup *old_accel = g_object_get_data(G_OBJECT(window), "vulpi-accel-group");
    if (old_accel != NULL) {
        g_object_ref(old_accel);
    }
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
    GtkWidget *bar = count > 0
        ? vulpi_gtk_menu_build(GTK_WIDGET(window), GTK_WIDGET(view), entries, count, TRUE, new_accel)
        : NULL;
    g_object_set_data(G_OBJECT(window), "vulpi-menu-bar", bar);
    if (bar != NULL) {
        gtk_box_pack_start(GTK_BOX(box), bar, FALSE, FALSE, 0);
        gtk_box_reorder_child(GTK_BOX(box), bar, 0);
        gtk_widget_show_all(bar);
    }
    return 1;
}

static int vulpi_gtk_menu_popup(void *window, void *view,
    const VulpiMenuEntry *entries, int count) {
    GdkWindow *anchor = gtk_widget_get_window(GTK_WIDGET(view));
    if (anchor == NULL) return 0;
    GtkWidget *old = g_object_get_data(G_OBJECT(window), "vulpi-popup");
    if (old != NULL) gtk_widget_destroy(old);
    GtkWidget *menu = vulpi_gtk_menu_build(GTK_WIDGET(window), GTK_WIDGET(view), entries, count, FALSE, NULL);
    g_object_ref_sink(menu);
    gtk_menu_attach_to_widget(GTK_MENU(menu), GTK_WIDGET(view), NULL);
    g_object_set_data(G_OBJECT(window), "vulpi-popup", menu);
    g_signal_connect(menu, "destroy", G_CALLBACK(vulpi_gtk_popup_destroy), window);
    g_signal_connect(menu, "selection-done", G_CALLBACK(vulpi_gtk_popup_dismiss), NULL);
    gtk_widget_show_all(menu);
    // Anchor at the pointer even if invoked outside a GTK input event.
    GdkSeat *seat = gdk_display_get_default_seat(gdk_window_get_display(anchor));
    GdkDevice *pointer = seat != NULL ? gdk_seat_get_pointer(seat) : NULL;
    GdkRectangle rect = {0, 0, 1, 1};
    if (pointer != NULL)
        gdk_window_get_device_position(anchor, pointer, &rect.x, &rect.y, NULL);
    GdkEvent *event = gtk_get_current_event();
    gtk_menu_popup_at_rect(GTK_MENU(menu), anchor, &rect,
        GDK_GRAVITY_NORTH_WEST, GDK_GRAVITY_NORTH_WEST, event);
    if (event != NULL) gdk_event_free(event);
    g_object_unref(menu); // attached widget owns popup until destroy
    return 1;
}
#endif
