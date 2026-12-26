// Platform-independent PTY process descriptor shared by POSIX, Windows ConPTY,
// and stub mobile implementations in `vulpi.plugins.terminal`.
module terminal

struct PtySpawnConfig {
	executable  string
	args        []string
	env         []string
	working_dir string
	cols        int
	rows        int
}

struct PtyProcess {
mut:
	pid           int
	pgid          int
	master_fd     i32 = -1
	proc_handle   voidptr
	job_handle    voidptr
	conpty_handle voidptr
	in_write      voidptr
	out_read      voidptr
	using_conpty  bool
}

struct PtyWaitResult {
	exited    bool
	exit_code int
	signal    int
}
