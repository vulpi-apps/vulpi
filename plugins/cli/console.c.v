module cli

$if windows {
	#include <windows.h>
	#include <stdio.h>

	fn C.AttachConsole(dwProcessId u32) bool
	fn C.freopen(filename &char, mode &char, stream voidptr) voidptr
}

// attach_parent_console attaches a Windows GUI-subsystem binary to its parent
// terminal console (`ATTACH_PARENT_PROCESS`) and binds `stdout`/`stderr` to
// `CONOUT$` so `--help` and `--version` output is visible. On POSIX platforms
// it is a no-op and returns `false`.
pub fn attach_parent_console() bool {
	$if windows {
		attach_parent_process := u32(0xffffffff)
		if C.AttachConsole(attach_parent_process) {
			C.freopen(c'CONOUT$', c'w', C.stdout)
			C.freopen(c'CONOUT$', c'w', C.stderr)
			return true
		}
	}
	return false
}
