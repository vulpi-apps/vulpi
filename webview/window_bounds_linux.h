#ifndef VULPI_WINDOW_BOUNDS_LINUX_H
#define VULPI_WINDOW_BOUNDS_LINUX_H
#include <gtk/gtk.h>
#include <string.h>
static int vulpi_gtk_bounds_get(void *ptr, int *x, int *y, int *w, int *h, int *position) {
    GtkWindow *window = GTK_WINDOW(ptr);
    GdkWindow *surface = gtk_widget_get_window(GTK_WIDGET(window));
    if (surface && (gdk_window_get_state(surface) &
        (GDK_WINDOW_STATE_ICONIFIED | GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_FULLSCREEN))) return 0;
    gtk_window_get_size(window, w, h);
    GdkDisplay *display = gtk_widget_get_display(GTK_WIDGET(window));
    *position = display && strstr(G_OBJECT_TYPE_NAME(display), "X11") != NULL;
    *x = *y = 0;
    if (*position) gtk_window_get_position(window, x, y);
    return 1;
}
static int vulpi_gtk_bounds_set(void *ptr, int x, int y, int w, int h, int position) {
    GtkWindow *window = GTK_WINDOW(ptr);
    GdkDisplay *display = gtk_widget_get_display(GTK_WIDGET(window));
    if (!display) return 0;
    GdkMonitor *monitor = position ? gdk_display_get_monitor_at_point(display, x, y)
        : gdk_display_get_primary_monitor(display);
    if (!monitor && gdk_display_get_n_monitors(display) > 0) monitor = gdk_display_get_monitor(display, 0);
    if (!monitor) return 0;
    GdkRectangle work;
    gdk_monitor_get_workarea(monitor, &work);
    if (work.width < 1 || work.height < 1) return 0;
    w = MIN(w, work.width); h = MIN(h, work.height);
    GdkWindow *surface = gtk_widget_get_window(GTK_WIDGET(window));
    GdkWindowState state = surface ? gdk_window_get_state(surface) : (GdkWindowState)0;
    if ((state & GDK_WINDOW_STATE_MAXIMIZED) != 0) {
        gtk_window_unmaximize(window);
    } else if (surface == NULL && gtk_window_is_maximized(window)) {
        gtk_window_unmaximize(window);
    }
    if ((state & GDK_WINDOW_STATE_FULLSCREEN) != 0) {
        gtk_window_unfullscreen(window);
    }
    gtk_window_resize(window, w, h);
    if (position && strstr(G_OBJECT_TYPE_NAME(display), "X11") != NULL)
        gtk_window_move(window, CLAMP(x, work.x, work.x + work.width - w),
            CLAMP(y, work.y, work.y + work.height - h));
    return 1;
}
#endif
