// Streaming line reader for `ScopedFs` (`#275`).
module fs

// default_max_line_bytes bounds a single line buffered by `LineReader` (1 MiB).
pub const default_max_line_bytes = 1024 * 1024

// line_reader_chunk_size is the read buffer size used while streaming lines (16 KiB).
const line_reader_chunk_size = 16 * 1024

// LineReader streams UTF-8 text lines from an open `FileHandle` without
// loading the whole file into memory.
@[heap]
pub struct LineReader {
mut:
	handle         &FileHandle
	max_line_bytes int = default_max_line_bytes
	pending        []u8
	eof            bool
	closed         bool
}

// open_line_reader opens a streaming `LineReader` over `path` inside `s`.
pub fn (s ScopedFs) open_line_reader(path string, max_line_bytes int) !&LineReader {
	handle := s.open_handle(path, OpenOptions{
		read: true
	})!
	cap_bytes := if max_line_bytes > 0 { max_line_bytes } else { default_max_line_bytes }
	return &LineReader{
		handle:         handle
		max_line_bytes: cap_bytes
	}
}

// next_line returns `(line, true)` with trailing `\n` and optional `\r` stripped,
// or `('', false)` when end-of-file is reached.
pub fn (mut r LineReader) next_line() !(string, bool) {
	if r.closed {
		return error('vulpi.plugins.fs: line reader is closed')
	}
	for {
		for i := 0; i < r.pending.len; i++ {
			if r.pending[i] == `\n` {
				mut end := i
				if end > 0 && r.pending[end - 1] == `\r` {
					end--
				}
				line := r.pending[..end].bytestr()
				r.pending = r.pending[i + 1..].clone()
				return line, true
			}
		}
		if r.pending.len > r.max_line_bytes {
			return error('vulpi.plugins.fs: line exceeds max_line_bytes (${r.max_line_bytes})')
		}
		if r.eof {
			if r.pending.len == 0 {
				return '', false
			}
			mut end := r.pending.len
			if end > 0 && r.pending[end - 1] == `\r` {
				end--
			}
			line := r.pending[..end].bytestr()
			r.pending.clear()
			return line, true
		}
		chunk := r.handle.read(line_reader_chunk_size)!
		if chunk.len == 0 {
			r.eof = true
		} else {
			r.pending << chunk
		}
	}
	return '', false
}

// close releases the underlying `FileHandle`.
pub fn (mut r LineReader) close() {
	if r.closed {
		return
	}
	r.closed = true
	r.handle.close() or {}
}

// read_lines_stream streams lines of `path` to `on_line` using bounded memory.
// Stops early if `on_line` returns `false`, and always closes the file handle.
pub fn (s ScopedFs) read_lines_stream(path string, max_line_bytes int, on_line fn (string) !bool) !u64 {
	mut reader := s.open_line_reader(path, max_line_bytes)!
	defer { reader.close() }
	mut count := u64(0)
	for {
		line, ok := reader.next_line()!
		if !ok {
			break
		}
		count++
		keep_going := on_line(line)!
		if !keep_going {
			break
		}
	}
	return count
}
