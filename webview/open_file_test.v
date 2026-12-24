module webview

import os

fn test_open_file_filter_and_arg_parsing() ! {
	filter := OpenFileFilter{
		extensions: ['.md', 'txt']
	}
	args := [
		'--devtools',
		'-v',
		'myapp://auth?code=1',
		'/tmp/hello.md',
		'file:///tmp/notes%20one.txt',
		'/tmp/ignored.png',
		'/tmp/a/../escape.md',
	]
	paths := filter.from_args(args)!
	assert paths.len == 2
	assert paths[0] == '/tmp/hello.md'
	assert paths[1] == '/tmp/notes one.txt'

	// Empty extensions filter accepts any valid local file path, still rejecting URLs and traversal.
	any_filter := OpenFileFilter{}
	assert any_filter.accepts('/tmp/doc.pdf')
	assert !any_filter.accepts('https://example.com/a.pdf')
	assert !any_filter.accepts('/tmp/../etc/passwd')
	assert !any_filter.accepts('/tmp/bad\nfile.txt')
}

fn test_open_file_second_instance_forwarding() ! {
	$if linux || windows {
		app_id := 'dev.vulpi.test.openfile.${os.getpid()}'
		filter := OpenFileFilter{
			extensions: ['md', 'txt']
		}
		mut listener := open_open_file_listener(app_id, filter)!
		defer { listener.close() }

		forward_open_files(app_id, ['/tmp/first.md', '/tmp/second.txt'])!

		mut got := []string{}
		for _ in 0 .. 10 {
			ev := listener.take() or { break }
			if ev.kind == .received {
				got << ev.path
			}
		}
		assert got == ['/tmp/first.md', '/tmp/second.txt']

		// Disallowed extension is reported as rejected, never silently delivered.
		forward_open_files(app_id, ['/tmp/not-allowed.exe'])!
		ev := listener.take() or {
			assert false, 'expected rejected event for disallowed extension'
			return
		}
		assert ev.kind == .rejected
		assert ev.reason == 'disallowed_ext'
		assert ev.path == ''
	}
}
