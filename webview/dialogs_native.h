// Native modal choosers and message dialogs, compiled only into desktop webview.
// Result is a malloc-owned UTF-8 path (or \x1e-delimited multi-select paths);
// status 0=cancelled, -1=error, 1=selected.
#ifndef VULPI_DIALOGS_NATIVE_H
#define VULPI_DIALOGS_NATIVE_H
#include <stdlib.h>
#include <string.h>

static char *vulpi_dialog_copy(const char *text) {
    if (!text || !*text) return NULL;
    size_t len = strnlen(text, 65536);
    if (len == 65536) return NULL;
    size_t n = len + 1;
    char *out = (char *)calloc(n, 1);
    if (out) {
        for (size_t i = 0; i < n; ++i) out[i] = text[i];
    }
    return out;
}
static void vulpi_dialog_free(char *text) { free(text); }

#if defined(_WIN32)
#include <windows.h>
#include <shobjidl.h>

static wchar_t *vulpi_dialog_wide(const char *text) {
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    if (n <= 0) return NULL;
    wchar_t *out = (wchar_t *)calloc((size_t)n, sizeof(wchar_t));
    if (out && !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, out, n)) {
        free(out); out = NULL;
    }
    return out;
}

static char *vulpi_dialog_utf8_from_wide(const wchar_t *wide) {
    if (!wide || !*wide) return NULL;
    int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, -1, NULL, 0, NULL, NULL);
    if (n <= 1) return NULL;
    char *out = (char *)calloc((size_t)n, 1);
    if (out && !WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, -1, out, n, NULL, NULL)) {
        free(out);
        out = NULL;
    }
    return out;
}

static wchar_t *vulpi_dialog_wide_slice(const char *start, size_t len) {
    if (!start || len == 0 || len > 4096) return NULL;
    char *tmp = (char *)calloc(len + 1, 1);
    if (!tmp) return NULL;
    for (size_t i = 0; i < len; ++i) tmp[i] = start[i];
    wchar_t *w = vulpi_dialog_wide(tmp);
    free(tmp);
    return w;
}

static wchar_t *vulpi_dialog_wide_filter_spec(const char *exts, size_t exts_len) {
    if (!exts || exts_len == 0 || exts_len > 2048) return NULL;
    size_t cap = exts_len * 3 + 4;
    char *pat = (char *)calloc(cap, 1);
    if (!pat) return NULL;
    size_t pos = 0;
    size_t i = 0;
    while (i < exts_len) {
        size_t j = i;
        while (j < exts_len && exts[j] != ',') ++j;
        size_t elen = j - i;
        if (elen > 0 && pos + elen + 4 < cap) {
            if (pos > 0) pat[pos++] = ';';
            pat[pos++] = '*';
            pat[pos++] = '.';
            for (size_t k = 0; k < elen; ++k) pat[pos++] = exts[i + k];
        }
        i = j + 1;
    }
    wchar_t *w = (pos > 0) ? vulpi_dialog_wide(pat) : NULL;
    free(pat);
    return w;
}

static void vulpi_dialog_apply_win_filters(IFileDialog *dialog, const char *filters_spec) {
    if (!dialog || !filters_spec || !*filters_spec) return;
    size_t cap = 8;
    size_t count = 0;
    wchar_t **names = (wchar_t **)calloc(cap, sizeof(wchar_t *));
    wchar_t **specs = (wchar_t **)calloc(cap, sizeof(wchar_t *));
    COMDLG_FILTERSPEC *cspecs = NULL;
    if (!names || !specs) {
        free(names);
        free(specs);
        return;
    }
    const char *p = filters_spec;
    while (*p) {
        const char *nl = strchr(p, '\n');
        size_t line_len = nl ? (size_t)(nl - p) : strnlen(p, 4096);
        const char *bar = NULL;
        for (size_t i = 0; i < line_len; ++i) {
            if (p[i] == '|') { bar = p + i; break; }
        }
        if (bar && bar > p && (size_t)(bar - p) + 1 < line_len) {
            size_t name_len = (size_t)(bar - p);
            size_t exts_len = line_len - name_len - 1;
            wchar_t *wn = vulpi_dialog_wide_slice(p, name_len);
            wchar_t *wp = vulpi_dialog_wide_filter_spec(bar + 1, exts_len);
            if (wn && wp) {
                if (count >= cap) {
                    size_t ncap = cap * 2;
                    wchar_t **nn = (wchar_t **)realloc(names, ncap * sizeof(wchar_t *));
                    wchar_t **ns = (wchar_t **)realloc(specs, ncap * sizeof(wchar_t *));
                    if (!nn || !ns) {
                        free(wn);
                        free(wp);
                        if (nn) names = nn;
                        if (ns) specs = ns;
                        break;
                    }
                    names = nn;
                    specs = ns;
                    cap = ncap;
                }
                names[count] = wn;
                specs[count] = wp;
                ++count;
            } else {
                free(wn);
                free(wp);
            }
        }
        if (!nl) break;
        p = nl + 1;
    }
    if (count > 0) {
        cspecs = (COMDLG_FILTERSPEC *)calloc(count, sizeof(COMDLG_FILTERSPEC));
        if (cspecs) {
            for (size_t i = 0; i < count; ++i) {
                cspecs[i].pszName = names[i];
                cspecs[i].pszSpec = specs[i];
            }
            dialog->lpVtbl->SetFileTypes(dialog, (UINT)count, cspecs);
            free(cspecs);
        }
    }
    for (size_t i = 0; i < count; ++i) {
        free(names[i]);
        free(specs[i]);
    }
    free(names);
    free(specs);
}

static char *vulpi_dialog_pick_ex(int kind, const char *title, const char *default_path,
    const char *default_name, const char *filters_spec, int multiple,
    int confirm_overwrite, int *status) {
    *status = -1;
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) return NULL;
    IFileDialog *dialog = NULL;
    IShellItem *item = NULL;
    IShellItem *folder_item = NULL;
    IShellItemArray *items = NULL;
    PWSTR path = NULL;
    char *out = NULL;
    wchar_t *wide_title = NULL;
    wchar_t *wide_name = NULL;
    wchar_t *wide_dir = NULL;
    hr = CoCreateInstance(kind == 1 ? &CLSID_FileSaveDialog : &CLSID_FileOpenDialog,
        NULL, CLSCTX_INPROC_SERVER, &IID_IFileDialog, (void **)&dialog);
    if (FAILED(hr) || !dialog) goto done;
    FILEOPENDIALOGOPTIONS flags = 0;
    if (FAILED(dialog->lpVtbl->GetOptions(dialog, &flags))) goto done;
    flags |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST;
    if (kind == 0) {
        flags |= FOS_FILEMUSTEXIST;
        if (multiple) flags |= FOS_ALLOWMULTISELECT;
    }
    if (kind == 1) {
        if (confirm_overwrite) flags |= FOS_OVERWRITEPROMPT;
        else flags &= ~FOS_OVERWRITEPROMPT;
    }
    if (kind == 2) flags |= FOS_PICKFOLDERS;
    if (FAILED(dialog->lpVtbl->SetOptions(dialog, flags))) goto done;
    if (title && *title) {
        wide_title = vulpi_dialog_wide(title);
        if (!wide_title || FAILED(dialog->lpVtbl->SetTitle(dialog, wide_title))) goto done;
    }
    const char *eff_name = (default_name && *default_name) ? default_name : NULL;
    char *split_dir = NULL;
    if (default_path && *default_path) {
        wide_dir = vulpi_dialog_wide(default_path);
        if (wide_dir) {
            DWORD attrs = GetFileAttributesW(wide_dir);
            int is_dir = (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0);
            size_t plen = strnlen(default_path, 8192);
            int ends_sep = (plen > 0 && (default_path[plen - 1] == '\\' || default_path[plen - 1] == '/'));
            if (kind == 1 && !is_dir && !ends_sep) {
                const char *last_sep = NULL;
                for (size_t k = plen; k > 0; --k) {
                    if (default_path[k - 1] == '\\' || default_path[k - 1] == '/') {
                        last_sep = default_path + (k - 1);
                        break;
                    }
                }
                if (last_sep != NULL) {
                    size_t dlen = (size_t)(last_sep - default_path);
                    if (dlen == 2 && default_path[1] == ':') dlen = 3;
                    if (dlen > 0) {
                        split_dir = (char *)calloc(dlen + 1, 1);
                        if (split_dir) {
                            for (size_t m = 0; m < dlen; ++m) {
                                split_dir[m] = default_path[m];
                            }
                            free(wide_dir);
                            wide_dir = vulpi_dialog_wide(split_dir);
                        }
                    }
                    if (!eff_name && last_sep[1] != '\0') {
                        eff_name = last_sep + 1;
                    }
                } else if (!eff_name) {
                    eff_name = default_path;
                    free(wide_dir);
                    wide_dir = NULL;
                }
            }
            if (wide_dir) {
                if (SUCCEEDED(SHCreateItemFromParsingName(wide_dir, NULL, &IID_IShellItem, (void **)&folder_item)) && folder_item) {
                    dialog->lpVtbl->SetFolder(dialog, folder_item);
                }
            }
        }
    }
    if (eff_name && *eff_name) {
        wide_name = vulpi_dialog_wide(eff_name);
        if (wide_name) dialog->lpVtbl->SetFileName(dialog, wide_name);
    }
    free(split_dir);
    if (kind != 2 && filters_spec && *filters_spec) {
        vulpi_dialog_apply_win_filters(dialog, filters_spec);
    }
    hr = dialog->lpVtbl->Show(dialog, GetActiveWindow());
    if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) { *status = 0; goto done; }
    if (FAILED(hr)) goto done;
    if (kind == 0 && multiple) {
        IFileOpenDialog *open_dlg = NULL;
        if (SUCCEEDED(dialog->lpVtbl->QueryInterface(dialog, &IID_IFileOpenDialog, (void **)&open_dlg)) && open_dlg) {
            if (SUCCEEDED(open_dlg->lpVtbl->GetResults(open_dlg, &items)) && items) {
                DWORD count = 0;
                items->lpVtbl->GetCount(items, &count);
                size_t buf_cap = 1024;
                size_t buf_len = 0;
                char *joined = (char *)calloc(buf_cap, 1);
                if (joined) {
                    for (DWORD i = 0; i < count; ++i) {
                        IShellItem *el = NULL;
                        if (SUCCEEDED(items->lpVtbl->GetItemAt(items, i, &el)) && el) {
                            PWSTR el_path = NULL;
                            if (SUCCEEDED(el->lpVtbl->GetDisplayName(el, SIGDN_FILESYSPATH, &el_path)) && el_path) {
                                char *u8 = vulpi_dialog_utf8_from_wide(el_path);
                                if (u8) {
                                    size_t ulen = strnlen(u8, 32768);
                                    size_t need = buf_len + ulen + 2;
                                    if (need > buf_cap) {
                                        size_t ncap = need * 2;
                                        char *nb = (char *)realloc(joined, ncap);
                                        if (nb) {
                                            joined = nb;
                                            buf_cap = ncap;
                                        }
                                    }
                                    if (buf_len + ulen + 2 <= buf_cap) {
                                        if (buf_len > 0) joined[buf_len++] = '\x1e';
                                        for (size_t k = 0; k < ulen; ++k) joined[buf_len++] = u8[k];
                                        joined[buf_len] = '\0';
                                    }
                                    free(u8);
                                }
                                CoTaskMemFree(el_path);
                            }
                            el->lpVtbl->Release(el);
                        }
                    }
                    if (buf_len > 0) out = joined;
                    else free(joined);
                }
            }
            open_dlg->lpVtbl->Release(open_dlg);
        }
    }
    if (!out) {
        if (FAILED(dialog->lpVtbl->GetResult(dialog, &item)) || !item) goto done;
        if (FAILED(item->lpVtbl->GetDisplayName(item, SIGDN_FILESYSPATH, &path)) || !path) goto done;
        out = vulpi_dialog_utf8_from_wide(path);
    }
    if (out) *status = 1;
done:
    free(wide_title);
    free(wide_name);
    free(wide_dir);
    if (path) CoTaskMemFree(path);
    if (items) items->lpVtbl->Release(items);
    if (folder_item) folder_item->lpVtbl->Release(folder_item);
    if (item) item->lpVtbl->Release(item);
    if (dialog) dialog->lpVtbl->Release(dialog);
    if (hr != RPC_E_CHANGED_MODE) CoUninitialize();
    return out;
}

static char *vulpi_dialog_pick(int kind, const char *title, int *status) {
    return vulpi_dialog_pick_ex(kind, title, "", "", "", 0, 1, status);
}

static int vulpi_message_dialog(int kind, int buttons, const char *title,
    const char *message, const char *ok_label, const char *cancel_label,
    int *out_confirmed) {
    (void)ok_label;
    (void)cancel_label;
    if (out_confirmed) *out_confirmed = 0;
    wchar_t *wt = vulpi_dialog_wide((title && *title) ? title : "Message");
    wchar_t *wm = vulpi_dialog_wide(message ? message : "");
    if (!wt || !wm) {
        free(wt);
        free(wm);
        return 0;
    }
    UINT flags = MB_SETFOREGROUND;
    if (kind == 1) flags |= MB_ICONWARNING;
    else if (kind == 2) flags |= MB_ICONERROR;
    else if (kind == 3) flags |= MB_ICONQUESTION;
    else flags |= MB_ICONINFORMATION;
    if (buttons == 1) flags |= MB_OKCANCEL;
    else if (buttons == 2) flags |= MB_YESNO;
    else flags |= MB_OK;
    int res = MessageBoxW(GetActiveWindow(), wm, wt, flags);
    free(wt);
    free(wm);
    if (out_confirmed) {
        *out_confirmed = (res == IDOK || res == IDYES) ? 1 : 0;
    }
    return 1;
}
#elif defined(__APPLE__)
#import <Cocoa/Cocoa.h>

static NSArray *vulpi_darwin_build_allowed_types(const char *filters_spec) {
    if (!filters_spec || !*filters_spec) return nil;
    NSMutableArray *exts = [NSMutableArray array];
    NSString *spec = [NSString stringWithUTF8String:filters_spec];
    if (!spec) return nil;
    for (NSString *line in [spec componentsSeparatedByString:@"\n"]) {
        NSRange bar = [line rangeOfString:@"|"];
        if (bar.location == NSNotFound || bar.location + 1 >= line.length) continue;
        NSString *tail = [line substringFromIndex:bar.location + 1];
        for (NSString *ext in [tail componentsSeparatedByString:@","]) {
            if (ext.length > 0) [exts addObject:ext];
        }
    }
    return exts.count > 0 ? exts : nil;
}

static char *vulpi_dialog_pick_ex(int kind, const char *title, const char *default_path,
    const char *default_name, const char *filters_spec, int multiple,
    int confirm_overwrite, int *status) {
    (void)confirm_overwrite;
    *status = -1;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return NULL;
    @autoreleasepool {
        if ([NSApplication sharedApplication] == nil) return NULL;
        NSSavePanel *panel;
        if (kind == 1) {
            panel = [NSSavePanel savePanel];
        } else {
            NSOpenPanel *open = [NSOpenPanel openPanel];
            open.canChooseFiles = kind == 0;
            open.canChooseDirectories = kind == 2;
            open.allowsMultipleSelection = (kind == 0 && multiple != 0);
            panel = open;
        }
        if (!panel) return NULL;
        if (title && *title) {
            NSString *caption = [NSString stringWithUTF8String:title];
            if (!caption) return NULL;
            panel.title = caption;
        }
        NSString *effName = (kind == 1 && default_name && *default_name)
            ? [NSString stringWithUTF8String:default_name] : nil;
        if (default_path && *default_path) {
            NSString *nsPath = [NSString stringWithUTF8String:default_path];
            if (nsPath.length > 0) {
                BOOL isDir = NO;
                BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:nsPath isDirectory:&isDir];
                if (kind == 1 && !(exists && isDir) && ![nsPath hasSuffix:@"/"]) {
                    NSString *parentDir = [nsPath stringByDeletingLastPathComponent];
                    NSString *baseName = [nsPath lastPathComponent];
                    if (parentDir.length > 0) {
                        panel.directoryURL = [NSURL fileURLWithPath:parentDir isDirectory:YES];
                    }
                    if ((!effName || effName.length == 0) && baseName.length > 0 &&
                        ![baseName isEqualToString:@"/"] && ![baseName isEqualToString:@"."] &&
                        ![baseName isEqualToString:@".."]) {
                        effName = baseName;
                    }
                } else {
                    panel.directoryURL = [NSURL fileURLWithPath:nsPath isDirectory:YES];
                }
            }
        }
        if (kind == 1 && effName != nil && effName.length > 0) {
            panel.nameFieldStringValue = effName;
        }
        if (kind != 2) {
            NSArray *exts = vulpi_darwin_build_allowed_types(filters_spec);
            if (exts != nil) {
                Class utClass = NSClassFromString(@"UTType");
                SEL selType = NSSelectorFromString(@"typeWithFilenameExtension:");
                SEL selSetTypes = NSSelectorFromString(@"setAllowedContentTypes:");
                if (utClass != nil && [utClass respondsToSelector:selType] &&
                    [panel respondsToSelector:selSetTypes]) {
                    NSMutableArray *uts = [NSMutableArray array];
                    for (NSString *ext in exts) {
                        id ut = [utClass performSelector:selType withObject:ext];
                        if (ut != nil) [uts addObject:ut];
                    }
                    if (uts.count > 0) {
                        [panel performSelector:selSetTypes withObject:uts];
                    }
                } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                    panel.allowedFileTypes = exts;
#pragma clang diagnostic pop
                }
            }
        }
        NSModalResponse response = [panel runModal];
        if (response == NSModalResponseCancel) { *status = 0; return NULL; }
        if (response != NSModalResponseOK) return NULL;
        if (kind == 0 && multiple && [panel isKindOfClass:[NSOpenPanel class]]) {
            NSArray<NSURL *> *urls = ((NSOpenPanel *)panel).URLs;
            NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:urls.count];
            for (NSURL *u in urls) {
                if (u.isFileURL && u.path.length > 0) [parts addObject:u.path];
            }
            if (parts.count == 0) return NULL;
            NSString *joined = [parts componentsJoinedByString:@"\x1e"];
            char *out = vulpi_dialog_copy(joined.UTF8String);
            if (out) *status = 1;
            return out;
        }
        if (!panel.URL.isFileURL) return NULL;
        char *out = vulpi_dialog_copy(panel.URL.path.UTF8String);
        if (out) *status = 1;
        return out;
    }
}

static char *vulpi_dialog_pick(int kind, const char *title, int *status) {
    return vulpi_dialog_pick_ex(kind, title, "", "", "", 0, 1, status);
}

static int vulpi_message_dialog(int kind, int buttons, const char *title,
    const char *message, const char *ok_label, const char *cancel_label,
    int *out_confirmed) {
    if (out_confirmed) *out_confirmed = 0;
    if (![NSThread isMainThread] || CGMainDisplayID() == 0) return 0;
    @autoreleasepool {
        if ([NSApplication sharedApplication] == nil) return 0;
        NSAlert *alert = [[NSAlert alloc] init];
        if (kind == 1 || kind == 3) alert.alertStyle = NSAlertStyleWarning;
        else if (kind == 2) alert.alertStyle = NSAlertStyleCritical;
        else alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = (title && *title)
            ? [NSString stringWithUTF8String:title]
            : @"Message";
        alert.informativeText = message ? [NSString stringWithUTF8String:message] : @"";
        NSString *okStr = (ok_label && *ok_label)
            ? [NSString stringWithUTF8String:ok_label]
            : (buttons == 2 ? @"Yes" : @"OK");
        [alert addButtonWithTitle:okStr];
        if (buttons == 1 || buttons == 2) {
            NSString *cancelStr = (cancel_label && *cancel_label)
                ? [NSString stringWithUTF8String:cancel_label]
                : (buttons == 2 ? @"No" : @"Cancel");
            [alert addButtonWithTitle:cancelStr];
        }
        NSModalResponse resp = [alert runModal];
        [alert release];
        if (out_confirmed) {
            *out_confirmed = (resp == NSAlertFirstButtonReturn) ? 1 : 0;
        }
        return 1;
    }
}
#elif defined(__linux__)
#include <gtk/gtk.h>

static void vulpi_gtk_apply_filters(GtkFileChooser *chooser, const char *filters_spec) {
    if (!filters_spec || !*filters_spec) return;
    gchar **lines = g_strsplit(filters_spec, "\n", -1);
    for (gsize i = 0; lines && lines[i]; ++i) {
        if (!lines[i][0]) continue;
        gchar **pair = g_strsplit(lines[i], "|", 2);
        if (pair && pair[0] && pair[1] && pair[0][0] && pair[1][0]) {
            GtkFileFilter *flt = gtk_file_filter_new();
            gtk_file_filter_set_name(flt, pair[0]);
            gchar **exts = g_strsplit(pair[1], ",", -1);
            for (gsize j = 0; exts && exts[j]; ++j) {
                if (!exts[j][0]) continue;
                gchar *lower_pat = g_strdup_printf("*.%s", exts[j]);
                gchar *upper_ext = g_ascii_strup(exts[j], -1);
                gchar *upper_pat = g_strdup_printf("*.%s", upper_ext);
                gtk_file_filter_add_pattern(flt, lower_pat);
                if (strcmp(lower_pat, upper_pat) != 0) {
                    gtk_file_filter_add_pattern(flt, upper_pat);
                }
                g_free(lower_pat);
                g_free(upper_ext);
                g_free(upper_pat);
            }
            g_strfreev(exts);
            gtk_file_chooser_add_filter(chooser, flt);
        }
        g_strfreev(pair);
    }
    g_strfreev(lines);
}

static GtkWindow *vulpi_gtk_active_parent(void) {
    GtkWindow *parent = NULL;
    GList *windows = gtk_window_list_toplevels();
    for (GList *p = windows; p; p = p->next) {
        if (gtk_window_is_active(GTK_WINDOW(p->data))) { parent = GTK_WINDOW(p->data); break; }
    }
    g_list_free(windows);
    return parent;
}

static char *vulpi_dialog_pick_ex(int kind, const char *title, const char *default_path,
    const char *default_name, const char *filters_spec, int multiple,
    int confirm_overwrite, int *status) {
    *status = -1;
    if (!g_utf8_validate(title, -1, NULL) || !gtk_init_check(NULL, NULL)) return NULL;
    GtkWindow *parent = vulpi_gtk_active_parent();
    GtkFileChooserAction action = kind == 1 ? GTK_FILE_CHOOSER_ACTION_SAVE :
        kind == 2 ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER : GTK_FILE_CHOOSER_ACTION_OPEN;
    GtkWidget *dialog = gtk_file_chooser_dialog_new(*title ? title :
        kind == 1 ? "Save file" : kind == 2 ? "Choose folder" : "Open file",
        parent, action, "_Cancel", GTK_RESPONSE_CANCEL,
        kind == 1 ? "_Save" : "_Select", GTK_RESPONSE_ACCEPT, NULL);
    if (!dialog) return NULL;
    GtkFileChooser *chooser = GTK_FILE_CHOOSER(dialog);
    gtk_file_chooser_set_local_only(chooser, TRUE);
    if (kind == 0 && multiple) gtk_file_chooser_set_select_multiple(chooser, TRUE);
    if (kind == 1) gtk_file_chooser_set_do_overwrite_confirmation(chooser, confirm_overwrite != 0);
    gchar *derived_name = NULL;
    if (default_path && *default_path) {
        if (g_file_test(default_path, G_FILE_TEST_IS_DIR)) {
            gtk_file_chooser_set_current_folder(chooser, default_path);
        } else if (kind != 1 && g_file_test(default_path, G_FILE_TEST_EXISTS)) {
            gtk_file_chooser_set_filename(chooser, default_path);
        } else {
            gchar *dir = g_path_get_dirname(default_path);
            if (dir && strcmp(dir, ".") != 0 && g_file_test(dir, G_FILE_TEST_IS_DIR)) {
                gtk_file_chooser_set_current_folder(chooser, dir);
            } else if (kind == 1) {
                const char *doc_dir = g_get_user_special_dir(G_USER_DIRECTORY_DOCUMENTS);
                const char *fallback = (doc_dir && *doc_dir && g_file_test(doc_dir, G_FILE_TEST_IS_DIR))
                    ? doc_dir : g_get_home_dir();
                if (fallback && *fallback && g_file_test(fallback, G_FILE_TEST_IS_DIR)) {
                    gtk_file_chooser_set_current_folder(chooser, fallback);
                }
            }
            if (kind == 1 && !(default_name && *default_name)) {
                size_t dplen = strlen(default_path); // DevSkim: ignore DS140021 (NUL-terminated dialog default_path)
                if (dplen > 0 && default_path[dplen - 1] != '/') {
                    gchar *base = g_path_get_basename(default_path);
                    if (base && *base && strcmp(base, ".") != 0 && strcmp(base, "..") != 0 && strcmp(base, "/") != 0) {
                        derived_name = base;
                    } else {
                        g_free(base);
                    }
                }
            }
            g_free(dir);
        }
    } else if (kind == 1) {
        const char *doc_dir = g_get_user_special_dir(G_USER_DIRECTORY_DOCUMENTS);
        const char *fallback = (doc_dir && *doc_dir && g_file_test(doc_dir, G_FILE_TEST_IS_DIR))
            ? doc_dir : g_get_home_dir();
        if (fallback && *fallback && g_file_test(fallback, G_FILE_TEST_IS_DIR)) {
            gtk_file_chooser_set_current_folder(chooser, fallback);
        }
    }
    if (kind == 1) {
        const char *eff_save_name = (default_name && *default_name) ? default_name : derived_name;
        if (eff_save_name && *eff_save_name) {
            gtk_file_chooser_set_current_name(chooser, eff_save_name);
        }
    }
    g_free(derived_name);
    if (kind != 2) {
        vulpi_gtk_apply_filters(chooser, filters_spec);
    }
    int response = gtk_dialog_run(GTK_DIALOG(dialog));
    char *out = NULL;
    if (response == GTK_RESPONSE_ACCEPT) {
        if (kind == 0 && multiple) {
            GSList *list = gtk_file_chooser_get_filenames(chooser);
            GString *joined = g_string_new("");
            for (GSList *it = list; it; it = it->next) {
                gchar *path = (gchar *)it->data;
                gchar *utf8 = path ? g_filename_to_utf8(path, -1, NULL, NULL, NULL) : NULL;
                if (utf8 && *utf8) {
                    if (joined->len > 0) g_string_append_c(joined, '\x1e');
                    g_string_append(joined, utf8);
                }
                g_free(utf8);
                g_free(path);
            }
            g_slist_free(list);
            out = vulpi_dialog_copy(joined->str);
            g_string_free(joined, TRUE);
        } else {
            char *path = gtk_file_chooser_get_filename(chooser);
            char *utf8 = path ? g_filename_to_utf8(path, -1, NULL, NULL, NULL) : NULL;
            out = vulpi_dialog_copy(utf8);
            g_free(utf8);
            g_free(path);
        }
        if (out) *status = 1;
    } else if (response == GTK_RESPONSE_CANCEL || response == GTK_RESPONSE_DELETE_EVENT) {
        *status = 0;
    }
    gtk_widget_destroy(dialog);
    return out;
}

static char *vulpi_dialog_pick(int kind, const char *title, int *status) {
    return vulpi_dialog_pick_ex(kind, title, "", "", "", 0, 1, status);
}

static int vulpi_message_dialog(int kind, int buttons, const char *title,
    const char *message, const char *ok_label, const char *cancel_label,
    int *out_confirmed) {
    (void)ok_label;
    (void)cancel_label;
    if (out_confirmed) *out_confirmed = 0;
    if (!g_utf8_validate(message ? message : "", -1, NULL) || !gtk_init_check(NULL, NULL)) return 0;
    GtkWindow *parent = vulpi_gtk_active_parent();
    GtkMessageType mtype = GTK_MESSAGE_INFO;
    if (kind == 1) mtype = GTK_MESSAGE_WARNING;
    else if (kind == 2) mtype = GTK_MESSAGE_ERROR;
    else if (kind == 3) mtype = GTK_MESSAGE_QUESTION;
    GtkButtonsType btype = GTK_BUTTONS_OK;
    if (buttons == 1) btype = GTK_BUTTONS_OK_CANCEL;
    else if (buttons == 2) btype = GTK_BUTTONS_YES_NO;
    GtkWidget *dlg = gtk_message_dialog_new(parent, GTK_DIALOG_MODAL, mtype, btype, "%s",
        (title && *title) ? title : "Message");
    if (!dlg) return 0;
    if (message && *message) {
        gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(dlg), "%s", message);
    }
    int resp = gtk_dialog_run(GTK_DIALOG(dlg));
    gtk_widget_destroy(dlg);
    if (out_confirmed) {
        *out_confirmed = (resp == GTK_RESPONSE_OK || resp == GTK_RESPONSE_YES || resp == GTK_RESPONSE_ACCEPT) ? 1 : 0;
    }
    return 1;
}
#endif
#endif
