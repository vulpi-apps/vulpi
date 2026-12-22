module opener

import os

#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <objbase.h>
#flag windows -lshell32
#flag windows -lole32

fn C.ShellExecuteW(hwnd voidptr, lpOperation &u16, lpFile &u16, lpParameters &u16, lpDirectory &u16, nShowCmd i32) voidptr
fn C.ILCreateFromPathW(pszPath &u16) voidptr
fn C.ILFree(pidl voidptr)
fn C.SHOpenFolderAndSelectItems(pidlFolder voidptr, cidl u32, apidl voidptr, dwFlags u32) i32
fn C.CoInitializeEx(pvReserved voidptr, dwCoInit u32) i32

const sw_shownormal = 1

// platform_windows_open executes ShellExecuteW or SHOpenFolderAndSelectItems on Windows.
fn platform_windows_open(action OpenerAction, target string, open_with string) ! {
	match action {
		.open_url, .open_path {
			if action == .open_path {
				validate_windows_open_path(target)!
			}
			exe := if open_with != '' { open_with } else { target }
			params := if open_with != '' { target } else { '' }
			p_ptr := if params != '' { params.to_wide() } else { unsafe { &u16(nil) } }
			res := C.ShellExecuteW(unsafe { nil }, 'open'.to_wide(), exe.to_wide(),
				p_ptr, unsafe { nil }, i32(sw_shownormal))
			if i64(res) <= 32 {
				return error('vulpi.plugins.opener: ShellExecuteW failed (${i64(res)}) for "${target}"')
			}
		}
		.reveal_in_dir {
			_ = C.CoInitializeEx(unsafe { nil }, 2)
			pidl := C.ILCreateFromPathW(target.to_wide())
			if !isnil(pidl) {
				defer { C.ILFree(pidl) }
				hr := C.SHOpenFolderAndSelectItems(pidl, 0, unsafe { nil }, 0)
				if hr == 0 {
					return
				}
			}
			// Fallback to explorer.exe /select,<target> without invoking cmd.exe
			mut proc := os.new_process('explorer.exe')
			proc.set_args(['/select,${target}'])
			proc.run()
			proc.wait()
		}
	}
}
