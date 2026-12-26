#ifndef VULPI_TERMINAL_PTY_WINDOWS_NATIVE_H
#define VULPI_TERMINAL_PTY_WINDOWS_NATIVE_H

#if defined(_WIN32)

#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE
#define PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE 0x00020016
#endif

typedef void *VulpiHpcon;
typedef HRESULT (WINAPI *vulpi_create_pcon_fn)(COORD size, HANDLE hInput, HANDLE hOutput, DWORD dwFlags, VulpiHpcon *phPC);
typedef HRESULT (WINAPI *vulpi_resize_pcon_fn)(VulpiHpcon hPC, COORD size);
typedef void (WINAPI *vulpi_close_pcon_fn)(VulpiHpcon hPC);

typedef struct {
    int32_t pid;
    void *process_handle;
    void *job_handle;
    void *conpty_handle;
    void *in_write;
    void *out_read;
    int32_t using_conpty;
    char err_msg[256];
} VulpiTermPtyWinResult;

static void vulpi_term_win_set_err(char *buf, size_t cap, const char *prefix) {
    if (!buf || cap == 0) {
        return;
    }
    snprintf(buf, cap, "%s (winerr=%lu)", prefix, (unsigned long)GetLastError());
}

static HANDLE vulpi_term_win_create_job(void) {
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (!job) {
        return NULL;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION info;
    memset(&info, 0, sizeof(info));
    info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info, sizeof(info))) {
        CloseHandle(job);
        return NULL;
    }
    return job;
}

static int vulpi_term_pty_spawn_win(
    const wchar_t *app_path,
    wchar_t *cmd_line,
    void *env_block,
    const wchar_t *working_dir,
    int16_t cols,
    int16_t rows,
    VulpiTermPtyWinResult *out) {
    if (!app_path || !cmd_line || !out) {
        return -1;
    }
    memset(out, 0, sizeof(*out));

    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    HANDLE in_read = NULL;
    HANDLE in_write = NULL;
    HANDLE out_read = NULL;
    HANDLE out_write = NULL;

    if (!CreatePipe(&in_read, &in_write, &sa, 0) ||
        !CreatePipe(&out_read, &out_write, &sa, 0)) {
        vulpi_term_win_set_err(out->err_msg, sizeof(out->err_msg), "CreatePipe failed");
        if (in_read) CloseHandle(in_read);
        if (in_write) CloseHandle(in_write);
        if (out_read) CloseHandle(out_read);
        if (out_write) CloseHandle(out_write);
        return -1;
    }
    SetHandleInformation(in_write, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(out_read, HANDLE_FLAG_INHERIT, 0);

    HMODULE k32 = GetModuleHandleA("kernel32.dll");
    vulpi_create_pcon_fn create_pcon = k32 ? (vulpi_create_pcon_fn)GetProcAddress(k32, "CreatePseudoConsole") : NULL;
    vulpi_close_pcon_fn close_pcon = k32 ? (vulpi_close_pcon_fn)GetProcAddress(k32, "ClosePseudoConsole") : NULL;

    VulpiHpcon hpc = NULL;
    int using_conpty = 0;
    if (create_pcon && close_pcon) {
        COORD sz;
        sz.X = cols;
        sz.Y = rows;
        if (SUCCEEDED(create_pcon(sz, in_read, out_write, 0, &hpc)) && hpc != NULL) {
            using_conpty = 1;
        }
    }

    PROCESS_INFORMATION pi;
    memset(&pi, 0, sizeof(pi));
    BOOL ok = FALSE;

    if (using_conpty) {
        SIZE_T attr_size = 0;
        InitializeProcThreadAttributeList(NULL, 1, 0, &attr_size);
        LPPROC_THREAD_ATTRIBUTE_LIST attr_list = (LPPROC_THREAD_ATTRIBUTE_LIST)calloc(1, attr_size);
        if (attr_list &&
            InitializeProcThreadAttributeList(attr_list, 1, 0, &attr_size) &&
            UpdateProcThreadAttribute(attr_list, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, hpc, sizeof(hpc), NULL, NULL)) {
            STARTUPINFOEXW si;
            memset(&si, 0, sizeof(si));
            si.StartupInfo.cb = sizeof(si);
            /* Prevent inheriting redirected parent stdio pipes under CI runners so
             * the child binds its console I/O to the ConPTY pseudo console. */
            si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
            si.StartupInfo.hStdInput = NULL;
            si.StartupInfo.hStdOutput = NULL;
            si.StartupInfo.hStdError = NULL;
            si.lpAttributeList = attr_list;
            DWORD flags = EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED;
            ok = CreateProcessW(app_path, cmd_line, NULL, NULL, FALSE, flags, env_block, working_dir, &si.StartupInfo, &pi);
            DeleteProcThreadAttributeList(attr_list);
        }
        if (attr_list) {
            free(attr_list);
        }
        CloseHandle(in_read);
        CloseHandle(out_write);
        if (!ok) {
            close_pcon(hpc);
            CloseHandle(in_write);
            CloseHandle(out_read);
            vulpi_term_win_set_err(out->err_msg, sizeof(out->err_msg), "CreateProcessW(ConPTY) failed");
            return -1;
        }
    } else {
        STARTUPINFOW si;
        memset(&si, 0, sizeof(si));
        si.cb = sizeof(si);
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = in_read;
        si.hStdOutput = out_write;
        si.hStdError = out_write;
        DWORD flags = CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED;
        ok = CreateProcessW(app_path, cmd_line, NULL, NULL, TRUE, flags, env_block, working_dir, &si, &pi);
        CloseHandle(in_read);
        CloseHandle(out_write);
        if (!ok) {
            CloseHandle(in_write);
            CloseHandle(out_read);
            vulpi_term_win_set_err(out->err_msg, sizeof(out->err_msg), "CreateProcessW(pipe) failed");
            return -1;
        }
    }

    HANDLE job = vulpi_term_win_create_job();
    if (job) {
        if (!AssignProcessToJobObject(job, pi.hProcess)) {
            CloseHandle(job);
            job = NULL;
        }
    }
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);

    out->pid = (int32_t)pi.dwProcessId;
    out->process_handle = (void *)pi.hProcess;
    out->job_handle = (void *)job;
    out->conpty_handle = (void *)hpc;
    out->in_write = (void *)in_write;
    out->out_read = (void *)out_read;
    out->using_conpty = using_conpty;
    return 0;
}

static int32_t vulpi_term_pty_read_win(
    void *out_read,
    void *buf,
    size_t cap,
    int32_t timeout_ms,
    const volatile int32_t *stop_flag) {
    if (!out_read || !buf || cap == 0) {
        return -1;
    }
    if (stop_flag && *stop_flag != 0) {
        return -1;
    }
    DWORD avail = 0;
    if (!PeekNamedPipe((HANDLE)out_read, NULL, 0, NULL, &avail, NULL)) {
        return -1;
    }
    if (avail == 0) {
        Sleep(timeout_ms > 0 ? (DWORD)(timeout_ms < 20 ? timeout_ms : 20) : 5);
        return 0;
    }
    DWORD to_read = avail < (DWORD)cap ? avail : (DWORD)cap;
    DWORD got = 0;
    if (!ReadFile((HANDLE)out_read, buf, to_read, &got, NULL)) {
        return -1;
    }
    return (int32_t)got;
}

static int32_t vulpi_term_pty_write_win(void *in_write, const void *buf, size_t len) {
    if (!in_write) {
        return -1;
    }
    if (len == 0) {
        return 0;
    }
    DWORD written = 0;
    if (!WriteFile((HANDLE)in_write, buf, (DWORD)len, &written, NULL)) {
        return -1;
    }
    return (int32_t)written;
}

static int32_t vulpi_term_pty_resize_win(void *hpc, int16_t cols, int16_t rows) {
    if (!hpc) {
        return 0;
    }
    HMODULE k32 = GetModuleHandleA("kernel32.dll");
    vulpi_resize_pcon_fn resize_pcon = k32 ? (vulpi_resize_pcon_fn)GetProcAddress(k32, "ResizePseudoConsole") : NULL;
    if (!resize_pcon) {
        return 0;
    }
    COORD sz;
    sz.X = cols;
    sz.Y = rows;
    return SUCCEEDED(resize_pcon((VulpiHpcon)hpc, sz)) ? 0 : -1;
}

static int32_t vulpi_term_pty_terminate_win(void *job, void *proc) {
    if (job) {
        TerminateJobObject((HANDLE)job, 1);
    }
    if (proc) {
        TerminateProcess((HANDLE)proc, 1);
    }
    return 0;
}

static int32_t vulpi_term_pty_wait_win(void *proc, int32_t blocking, int32_t *exit_code) {
    if (!proc) {
        return 1;
    }
    DWORD rc = WaitForSingleObject((HANDLE)proc, blocking ? INFINITE : 0);
    if (rc == WAIT_TIMEOUT) {
        return 0;
    }
    if (rc == WAIT_OBJECT_0) {
        DWORD code = 0;
        if (GetExitCodeProcess((HANDLE)proc, &code) && exit_code) {
            *exit_code = (int32_t)code;
        }
        return 1;
    }
    return -1;
}

static void vulpi_term_pty_close_win(void *hpc, void *in_write, void *out_read, void *job, void *proc) {
    if (hpc) {
        HMODULE k32 = GetModuleHandleA("kernel32.dll");
        vulpi_close_pcon_fn close_pcon = k32 ? (vulpi_close_pcon_fn)GetProcAddress(k32, "ClosePseudoConsole") : NULL;
        if (close_pcon) {
            close_pcon((VulpiHpcon)hpc);
        }
    }
    if (in_write) CloseHandle((HANDLE)in_write);
    if (out_read) CloseHandle((HANDLE)out_read);
    if (job) CloseHandle((HANDLE)job);
    if (proc) CloseHandle((HANDLE)proc);
}

#endif /* _WIN32 */

#endif /* VULPI_TERMINAL_PTY_WINDOWS_NATIVE_H */
