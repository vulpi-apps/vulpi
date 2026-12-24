module cli

// attach_parent_console is a no-op on POSIX platforms where `stdout`/`stderr`
// are already connected to the launching terminal.
pub fn attach_parent_console() bool {
	return false
}
