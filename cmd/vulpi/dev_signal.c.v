module main

import os

#flag -I @DIR
#include "dev_signal.h"

fn C.vulpi_dev_set_signal(sig i32)
fn C.vulpi_dev_get_signal() i32
fn C.vulpi_dev_clear_signal()

fn on_dev_signal_received(sig os.Signal) {
	C.vulpi_dev_set_signal(i32(sig))
}

fn clear_dev_signal() {
	C.vulpi_dev_clear_signal()
}

// dev_signal_requested reports whether SIGINT, SIGTERM, or SIGHUP was received by `vulpi dev`.
pub fn dev_signal_requested() bool {
	return C.vulpi_dev_get_signal() != 0
}

fn install_dev_signal_handlers() {
	clear_dev_signal()
	os.signal_opt(.int, on_dev_signal_received) or {}
	os.signal_opt(.term, on_dev_signal_received) or {}
	$if !windows {
		os.signal_opt(.hup, on_dev_signal_received) or {}
	}
}
