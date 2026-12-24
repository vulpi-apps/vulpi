// Module sql provides local SQLite connections with typed values (null,
// 64-bit integer, real, text, blob), transactional ordered migrations, and
// an opt-in named-statement registry for capability-gated JS access.
module sql

import db.sqlite
import encoding.base64
import json2
import os
import strconv
import sync
import time

#include "@VMODROOT/sql/sql_native.h"

const sqlite_type_integer = 1
const sqlite_type_float = 2
const sqlite_type_text = 3
const sqlite_type_blob = 4
const sqlite_type_null = 5

fn C.vulpi_sqlite_open(path &char, out_db &&C.sqlite3) i32
fn C.vulpi_sqlite_prepare(db &C.sqlite3, sql_text &char, sql_len i32, out_stmt &&C.sqlite3_stmt, out_tail &&char) i32
fn C.vulpi_sqlite_bind_text(stmt &C.sqlite3_stmt, idx i32, text &char, len i32) i32
fn C.vulpi_sqlite_bind_blob(stmt &C.sqlite3_stmt, idx i32, data voidptr, len i32) i32
fn C.vulpi_sqlite_column_blob_bytes(stmt &C.sqlite3_stmt, col i32, out_len &i32) &u8
fn C.vulpi_sqlite_column_text_bytes(stmt &C.sqlite3_stmt, col i32, out_len &i32) &char
fn C.sqlite3_close_v2(db &C.sqlite3) i32
fn C.sqlite3_busy_timeout(db &C.sqlite3, ms i32) i32
fn C.sqlite3_errmsg(db &C.sqlite3) &char
fn C.sqlite3_changes(db &C.sqlite3) i32
fn C.sqlite3_last_insert_rowid(db &C.sqlite3) i64
fn C.sqlite3_bind_null(stmt &C.sqlite3_stmt, idx i32) i32
fn C.sqlite3_bind_int64(stmt &C.sqlite3_stmt, idx i32, val i64) i32
fn C.sqlite3_bind_double(stmt &C.sqlite3_stmt, idx i32, val f64) i32
fn C.sqlite3_step(stmt &C.sqlite3_stmt) i32
fn C.sqlite3_finalize(stmt &C.sqlite3_stmt) i32
fn C.sqlite3_column_count(stmt &C.sqlite3_stmt) i32
fn C.sqlite3_column_name(stmt &C.sqlite3_stmt, col i32) &char
fn C.sqlite3_column_type(stmt &C.sqlite3_stmt, col i32) i32
fn C.sqlite3_column_int64(stmt &C.sqlite3_stmt, col i32) i64
fn C.sqlite3_column_double(stmt &C.sqlite3_stmt, col i32) f64

// ValueKind identifies the SQLite storage class of a `Value`.
pub enum ValueKind {
	null_val
	integer
	real
	text
	blob
}

// Value represents a strongly typed SQLite parameter or result cell,
// distinguishing NULL from empty text and preserving exact 64-bit integers
// and raw binary blobs.
pub struct Value {
pub:
	kind    ValueKind = .null_val
	integer i64
	real    f64
	text    string
	blob    []u8
}

// null_value returns a SQL NULL `Value`.
pub fn null_value() Value {
	return Value{
		kind: .null_val
	}
}

// int_value returns a 64-bit integer `Value`.
pub fn int_value(v i64) Value {
	return Value{
		kind:    .integer
		integer: v
	}
}

// real_value returns a 64-bit floating-point `Value`.
pub fn real_value(v f64) Value {
	return Value{
		kind: .real
		real: v
	}
}

// text_value returns a UTF-8 text `Value` (empty text is distinct from NULL).
pub fn text_value(v string) Value {
	return Value{
		kind: .text
		text: v
	}
}

// blob_value returns a raw binary `Value` (empty blob is distinct from NULL).
pub fn blob_value(v []u8) Value {
	return Value{
		kind: .blob
		blob: v.clone()
	}
}

// is_null reports whether `v` represents SQL NULL.
pub fn (v Value) is_null() bool {
	return v.kind == .null_val
}

// as_int extracts a 64-bit integer or returns an error on type mismatch.
pub fn (v Value) as_int() !i64 {
	if v.kind != .integer {
		return error('sql: expected integer value, got ${v.kind}')
	}
	return v.integer
}

// as_real extracts a floating-point value (accepting integer promotion) or errors.
pub fn (v Value) as_real() !f64 {
	return match v.kind {
		.real { v.real }
		.integer { f64(v.integer) }
		else { error('sql: expected real value, got ${v.kind}') }
	}
}

// as_text extracts a UTF-8 string or returns an error on type mismatch.
pub fn (v Value) as_text() !string {
	if v.kind != .text {
		return error('sql: expected text value, got ${v.kind}')
	}
	return v.text
}

// as_blob extracts raw bytes or returns an error on type mismatch.
pub fn (v Value) as_blob() ![]u8 {
	if v.kind != .blob {
		return error('sql: expected blob value, got ${v.kind}')
	}
	return v.blob.clone()
}

// to_legacy_string converts a typed value into the legacy text-row representation.
fn (v Value) to_legacy_string() string {
	return match v.kind {
		.null_val { '' }
		.integer { v.integer.str() }
		.real { v.real.str() }
		.text { v.text }
		.blob { v.blob.bytestr() }
	}
}

// WireValue is the lossless JSON wire format for typed SQLite values over IPC.
// 64-bit integers are encoded as decimal strings so JS preserves full precision
// beyond Number.MAX_SAFE_INTEGER, and blobs are base64-encoded.
pub struct WireValue {
pub:
	kind     string @[json: 'type']
	int_str  string @[json: 'int_str'; omitempty]
	real_val f64    @[json: 'real_val'; omitempty]
	text_val string @[json: 'text_val'; omitempty]
	blob_b64 string @[json: 'blob_b64'; omitempty]
}

// encode_value_json encodes a `Value` into a lossless JSON object:
//   - null:    {"type":"null"}
//   - integer: {"type":"integer","value":"9223372036854775807"}
//   - real:    {"type":"real","value":3.14}
//   - text:    {"type":"text","value":""}
//   - blob:    {"type":"blob","value":"<base64>"}
pub fn encode_value_json(v Value) string {
	return match v.kind {
		.null_val {
			'{"type":"null"}'
		}
		.integer {
			'{"type":"integer","value":${json2.encode(v.integer.str())}}'
		}
		.real {
			'{"type":"real","value":${json2.encode(v.real)}}'
		}
		.text {
			'{"type":"text","value":${json2.encode(v.text)}}'
		}
		.blob {
			'{"type":"blob","value":${json2.encode(base64.encode(v.blob))}}'
		}
	}
}

// decode_value_any decodes a JSON parameter value (either a typed object
// `{"type":"null"|"integer"|"real"|"text"|"blob","value":...}` or a plain
// JSON primitive null/int/float/bool/string) into a `Value`.
pub fn decode_value_any(raw json2.Any) !Value {
	if raw is json2.Null {
		return null_value()
	}
	if raw is string {
		return text_value(raw)
	}
	if raw is bool {
		return int_value(if raw { i64(1) } else { i64(0) })
	}
	if raw is int {
		return int_value(i64(raw))
	}
	if raw is i64 {
		return int_value(raw)
	}
	if raw is u64 {
		if raw > u64(9223372036854775807) {
			return error('sql: unsigned integer exceeds signed 64-bit SQLite range')
		}
		return int_value(i64(raw))
	}
	if raw is f64 {
		return real_value(raw)
	}
	if raw is map[string]json2.Any {
		m := raw.as_map()
		t_any := m['type'] or {
			return error('sql: typed parameter object missing "type" field')
		}
		t := t_any.str().trim_space().to_lower()
		match t {
			'null' {
				return null_value()
			}
			'integer', 'int', 'i64' {
				val := m['value'] or {
					return error('sql: integer parameter missing "value"')
				}
				return match val {
					i64 {
						int_value(val)
					}
					int {
						int_value(i64(val))
					}
					string {
						parsed := strconv.parse_int(val.trim_space(), 10, 64) or {
							return error('sql: invalid 64-bit integer "${val}": ${err.msg()}')
						}
						int_value(parsed)
					}
					f64 {
						int_value(i64(val))
					}
					else {
						error('sql: invalid integer parameter value')
					}
				}
			}
			'real', 'float', 'f64' {
				val := m['value'] or {
					return error('sql: real parameter missing "value"')
				}
				return match val {
					f64 { real_value(val) }
					i64 { real_value(f64(val)) }
					int { real_value(f64(val)) }
					string { real_value(val.f64()) }
					else { error('sql: invalid real parameter value') }
				}
			}
			'text', 'string' {
				val := m['value'] or {
					return error('sql: text parameter missing "value"')
				}
				if val is string {
					return text_value(val)
				}
				return error('sql: text parameter "value" must be a string')
			}
			'blob', 'bytes' {
				val := m['value'] or {
					return error('sql: blob parameter missing "value"')
				}
				if val is string {
					decoded := base64.decode_strict(val) or {
						return error('sql: invalid base64 in blob parameter: ${err.msg()}')
					}
					return blob_value(decoded)
				}
				if val is []json2.Any {
					mut out := []u8{cap: val.len}
					for elem in val {
						b := elem.int()
						if b < 0 || b > 255 {
							return error('sql: blob byte out of range: ${b}')
						}
						out << u8(b)
					}
					return blob_value(out)
				}
				return error('sql: blob parameter "value" must be base64 string or byte array')
			}
			else {
				return error('sql: unsupported parameter type "${t}"')
			}
		}
	}
	return error('sql: unsupported parameter JSON value')
}

// TypedRow holds column names and strongly typed cell values for one SQLite row.
pub struct TypedRow {
pub:
	columns []string
	values  []Value
}

// at returns the typed cell value at column index `idx`.
pub fn (r TypedRow) at(idx int) !Value {
	if idx < 0 || idx >= r.values.len {
		return error('sql: column index ${idx} out of range (${r.values.len})')
	}
	return r.values[idx]
}

// get returns the typed cell value for column `col_name`.
pub fn (r TypedRow) get(col_name string) !Value {
	for i, name in r.columns {
		if name == col_name && i < r.values.len {
			return r.values[i]
		}
	}
	return error('sql: column "${col_name}" not found')
}

// encode_typed_rows_json serializes `rows` into `{"columns":[...],"rows":[[<Value>,...],...]}`.
pub fn encode_typed_rows_json(rows []TypedRow) string {
	cols := if rows.len > 0 { rows[0].columns } else { []string{} }
	mut row_strs := []string{cap: rows.len}
	for row in rows {
		mut vals := []string{cap: row.values.len}
		for v in row.values {
			vals << encode_value_json(v)
		}
		row_strs << '[${vals.join(',')}]'
	}
	return '{"columns":${json2.encode(cols)},"rows":[${row_strs.join(',')}]}'
}

// ExecResult summarizes a non-query SQL statement execution.
pub struct ExecResult {
pub:
	rows_affected     int
	last_insert_rowid i64
}

// Migration defines one versioned schema migration applied atomically in a transaction.
pub struct Migration {
pub:
	version     i64
	description string
	sql_text    string @[json: 'sql']
}

// AppliedMigration records one migration stored in `_vulpi_migrations`.
pub struct AppliedMigration {
pub:
	version     i64
	description string
	applied_at  i64
}

// Database owns one SQLite connection guarded by an internal mutex.
@[heap]
pub struct Database {
mut:
	mu     sync.Mutex
	raw_db &C.sqlite3 = unsafe { nil }
	open   bool
}

// connect opens a host-selected absolute database path or `:memory:`.
// The application is responsible for protecting its database directory.
pub fn connect(path string) !&Database {
	if path == '' || path.contains('\0') || (path != ':memory:' && !os.is_abs_path(path)) {
		return error('sql: expected an absolute database path or :memory:')
	}
	mut raw_db := &C.sqlite3(unsafe { nil })
	rc := C.vulpi_sqlite_open(&char(path.str), &raw_db)
	if rc != sqlite.sqlite_ok || isnil(raw_db) {
		msg := if !isnil(raw_db) {
			s := unsafe { C.sqlite3_errmsg(raw_db).vstring().clone() }
			C.sqlite3_close_v2(raw_db)
			s
		} else {
			'sqlite3_open_v2 failed (${rc})'
		}
		return error('sql: ${msg}')
	}
	if C.sqlite3_busy_timeout(raw_db, 5000) != sqlite.sqlite_ok {
		C.sqlite3_close_v2(raw_db)
		return error('sql: could not configure busy timeout')
	}
	mut db := &Database{
		raw_db: raw_db
		open:   true
	}
	db.exec_single_internal('PRAGMA foreign_keys = ON', []) or {
		db.close() or {}
		return err
	}
	return db
}

fn sqlite_tail_is_empty(tail &char, end_ptr &u8) bool {
	if isnil(tail) {
		return true
	}
	mut p := unsafe { &u8(tail) }
	for unsafe { p < end_ptr } {
		ch := unsafe { *p }
		if ch == 0 {
			return true
		}
		if ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` || ch == `;` {
			unsafe {
				p = p + 1
			}
			continue
		}
		// Allow trailing SQL line comments (`-- ...\n`).
		if ch == `-` && unsafe { p + 1 < end_ptr && *(p + 1) == `-` } {
			unsafe {
				p = p + 2
			}
			for unsafe { p < end_ptr && *p != 0 && *p != `\n` } {
				unsafe {
					p = p + 1
				}
			}
			continue
		}
		return false
	}
	return true
}

fn (db &Database) last_error_msg(fallback string) string {
	if isnil(db.raw_db) {
		return fallback
	}
	cmsg := C.sqlite3_errmsg(db.raw_db)
	if isnil(cmsg) {
		return fallback
	}
	return unsafe { cmsg.vstring().clone() }
}

fn (db &Database) exec_single_internal(statement string, params []Value) !([]TypedRow, ExecResult) {
	if !db.open || isnil(db.raw_db) {
		return error('sql: database is closed')
	}
	if statement.trim_space() == '' || statement.contains('\0') {
		return error('sql: invalid statement')
	}
	mut stmt := &C.sqlite3_stmt(unsafe { nil })
	mut tail := &char(unsafe { nil })
	prep_rc := C.vulpi_sqlite_prepare(db.raw_db, &char(statement.str), i32(statement.len),
		&stmt, &tail)
	if prep_rc != sqlite.sqlite_ok {
		if !isnil(stmt) {
			C.sqlite3_finalize(stmt)
		}
		return error('sql: prepare failed: ${db.last_error_msg('sqlite error')}')
	}
	if isnil(stmt) {
		return error('sql: empty SQL statement')
	}
	defer {
		C.sqlite3_finalize(stmt)
	}
	end_ptr := unsafe { &u8(statement.str) + statement.len }
	if !sqlite_tail_is_empty(tail, end_ptr) {
		return error('sql: multiple statements are not allowed in a single query/execute call')
	}

	for i, param in params {
		idx := i32(i + 1)
		bind_rc := match param.kind {
			.null_val {
				C.sqlite3_bind_null(stmt, idx)
			}
			.integer {
				C.sqlite3_bind_int64(stmt, idx, param.integer)
			}
			.real {
				C.sqlite3_bind_double(stmt, idx, param.real)
			}
			.text {
				C.vulpi_sqlite_bind_text(stmt, idx, &char(param.text.str), i32(param.text.len))
			}
			.blob {
				ptr := if param.blob.len > 0 { voidptr(param.blob.data) } else { unsafe { nil } }
				C.vulpi_sqlite_bind_blob(stmt, idx, ptr, i32(param.blob.len))
			}
		}
		if bind_rc != sqlite.sqlite_ok {
			return error('sql: bind parameter ${idx} failed: ${db.last_error_msg('bind error')}')
		}
	}

	col_count := int(C.sqlite3_column_count(stmt))
	mut col_names := []string{cap: col_count}
	for c := 0; c < col_count; c++ {
		cname := C.sqlite3_column_name(stmt, i32(c))
		col_names << if isnil(cname) { '' } else { unsafe { cname.vstring().clone() } }
	}

	mut rows := []TypedRow{}
	for {
		step_rc := C.sqlite3_step(stmt)
		if step_rc == sqlite.sqlite_row {
			mut vals := []Value{cap: col_count}
			for c := 0; c < col_count; c++ {
				ctype := int(C.sqlite3_column_type(stmt, i32(c)))
				match ctype {
					sqlite_type_null {
						vals << null_value()
					}
					sqlite_type_integer {
						vals << int_value(C.sqlite3_column_int64(stmt, i32(c)))
					}
					sqlite_type_float {
						vals << real_value(C.sqlite3_column_double(stmt, i32(c)))
					}
					sqlite_type_text {
						mut nbytes := i32(0)
						ptr := C.vulpi_sqlite_column_text_bytes(stmt, i32(c), &nbytes)
						if isnil(ptr) || nbytes <= 0 {
							vals << text_value('')
						} else {
							vals << text_value(unsafe { ptr.vstring_with_len(int(nbytes)).clone() })
						}
					}
					sqlite_type_blob {
						mut nbytes := i32(0)
						ptr := C.vulpi_sqlite_column_blob_bytes(stmt, i32(c), &nbytes)
						if isnil(ptr) || nbytes <= 0 {
							vals << blob_value([]u8{})
						} else {
							mut buf := []u8{len: int(nbytes)}
							unsafe { vmemcpy(buf.data, ptr, int(nbytes)) }
							vals << blob_value(buf)
						}
					}
					else {
						vals << null_value()
					}
				}
			}
			rows << TypedRow{
				columns: col_names.clone()
				values:  vals
			}
		} else if step_rc == sqlite.sqlite_done {
			break
		} else {
			return error('sql: step failed: ${db.last_error_msg('step error')}')
		}
	}

	res := ExecResult{
		rows_affected:     int(C.sqlite3_changes(db.raw_db))
		last_insert_rowid: C.sqlite3_last_insert_rowid(db.raw_db)
	}
	return rows, res
}

fn (db &Database) exec_script_internal(script string) ! {
	if !db.open || isnil(db.raw_db) {
		return error('sql: database is closed')
	}
	if script.contains('\0') {
		return error('sql: invalid NUL byte in SQL script')
	}
	mut cur := unsafe { &char(script.str) }
	end_ptr := unsafe { &u8(script.str) + script.len }
	mut executed_any := false
	for unsafe { &u8(cur) < end_ptr } {
		rem := int(unsafe { end_ptr - &u8(cur) })
		if rem <= 0 {
			break
		}
		mut stmt := &C.sqlite3_stmt(unsafe { nil })
		mut tail := &char(unsafe { nil })
		prep_rc := C.vulpi_sqlite_prepare(db.raw_db, cur, i32(rem), &stmt, &tail)
		if prep_rc != sqlite.sqlite_ok {
			if !isnil(stmt) {
				C.sqlite3_finalize(stmt)
			}
			return error('sql: migration prepare failed: ${db.last_error_msg('prepare error')}')
		}
		if !isnil(stmt) {
			executed_any = true
			for {
				step_rc := C.sqlite3_step(stmt)
				if step_rc == sqlite.sqlite_done {
					break
				}
				if step_rc == sqlite.sqlite_row {
					continue
				}
				msg := db.last_error_msg('step error')
				C.sqlite3_finalize(stmt)
				return error('sql: migration step failed: ${msg}')
			}
			C.sqlite3_finalize(stmt)
		}
		if isnil(tail) || tail == cur {
			break
		}
		cur = tail
	}
	if !executed_any {
		return error('sql: migration SQL script contains no executable statements')
	}
}

// query_typed runs a single SQL statement with typed positional parameters
// and returns strongly typed rows (preserving NULL, empty text, 64-bit integers,
// floats, and binary blobs).
pub fn (mut db Database) query_typed(statement string, params []Value) ![]TypedRow {
	db.mu.lock()
	defer { db.mu.unlock() }
	rows, _ := db.exec_single_internal(statement, params)!
	return rows
}

// execute_typed runs a single SQL statement with typed positional parameters
// and returns rows_affected and last_insert_rowid.
pub fn (mut db Database) execute_typed(statement string, params []Value) !ExecResult {
	db.mu.lock()
	defer { db.mu.unlock() }
	_, res := db.exec_single_internal(statement, params)!
	return res
}

// transaction runs `body` inside an immediate SQLite transaction, rolling back
// automatically if `body` returns an error.
pub fn (mut db Database) transaction(body fn (mut Database) !) ! {
	db.execute_typed('BEGIN IMMEDIATE', [])!
	body(mut db) or {
		db.execute_typed('ROLLBACK', []) or {}
		return err
	}
	db.execute_typed('COMMIT', []) or {
		db.execute_typed('ROLLBACK', []) or {}
		return err
	}
}

// migrate applies ordered schema migrations, each inside its own transaction,
// recording applied versions in `_vulpi_migrations`. A failed migration rolls
// back its transaction and leaves the database unchanged. Returns newly applied
// versions in order.
pub fn (mut db Database) migrate(migrations []Migration) ![]i64 {
	if migrations.len == 0 {
		return []i64{}
	}
	mut ordered := migrations.clone()
	ordered.sort(a.version < b.version)
	mut seen := map[i64]bool{}
	for m in ordered {
		if m.version <= 0 {
			return error('sql: migration version must be > 0, got ${m.version}')
		}
		if seen[m.version] {
			return error('sql: duplicate migration version ${m.version}')
		}
		if m.sql_text.trim_space() == '' {
			return error('sql: migration ${m.version} has empty SQL')
		}
		seen[m.version] = true
	}

	db.mu.lock()
	defer { db.mu.unlock() }
	if !db.open || isnil(db.raw_db) {
		return error('sql: database is closed')
	}

	db.exec_single_internal('CREATE TABLE IF NOT EXISTS _vulpi_migrations (version INTEGER PRIMARY KEY, description TEXT NOT NULL, applied_at INTEGER NOT NULL)',
		[])!

	applied_rows, _ := db.exec_single_internal('SELECT version FROM _vulpi_migrations ORDER BY version ASC',
		[])!
	mut already_applied := map[i64]bool{}
	for row in applied_rows {
		v := row.at(0)!.as_int()!
		already_applied[v] = true
	}

	mut newly_applied := []i64{}
	for m in ordered {
		if already_applied[m.version] {
			continue
		}
		db.exec_single_internal('BEGIN IMMEDIATE', [])!
		db.exec_script_internal(m.sql_text) or {
			db.exec_single_internal('ROLLBACK', []) or {}
			return error('sql: migration v${m.version} (${m.description}) failed: ${err.msg()}')
		}
		db.exec_single_internal('INSERT INTO _vulpi_migrations (version, description, applied_at) VALUES (?, ?, ?)',
			[
				int_value(m.version),
				text_value(m.description),
				int_value(time.now().unix_milli()),
			]) or {
			db.exec_single_internal('ROLLBACK', []) or {}
			return error('sql: recording migration v${m.version} failed: ${err.msg()}')
		}
		db.exec_single_internal('COMMIT', []) or {
			db.exec_single_internal('ROLLBACK', []) or {}
			return error('sql: committing migration v${m.version} failed: ${err.msg()}')
		}
		newly_applied << m.version
	}
	return newly_applied
}

// applied_migrations returns all migrations recorded in `_vulpi_migrations`
// ordered by ascending version.
pub fn (mut db Database) applied_migrations() ![]AppliedMigration {
	db.mu.lock()
	defer { db.mu.unlock() }
	if !db.open || isnil(db.raw_db) {
		return error('sql: database is closed')
	}
	check_rows, _ := db.exec_single_internal("SELECT name FROM sqlite_master WHERE type='table' AND name='_vulpi_migrations'",
		[])!
	if check_rows.len == 0 {
		return []AppliedMigration{}
	}
	rows, _ := db.exec_single_internal('SELECT version, description, applied_at FROM _vulpi_migrations ORDER BY version ASC',
		[])!
	mut out := []AppliedMigration{cap: rows.len}
	for row in rows {
		out << AppliedMigration{
			version:     row.at(0)!.as_int()!
			description: row.at(1)!.as_text()!
			applied_at:  row.at(2)!.as_int()!
		}
	}
	return out
}

// query runs a trusted single SQL statement using positional text parameters.
// Preserved for backwards compatibility; prefer `query_typed` for typed values.
pub fn (db &Database) query(statement string, params []string) ![]sqlite.Row {
	for param in params {
		if param.contains('\0') {
			return error('sql: embedded NUL is not supported in text parameters')
		}
	}
	mut typed_params := []Value{cap: params.len}
	for p in params {
		typed_params << text_value(p)
	}
	mut mdb := unsafe { db }
	typed_rows := mdb.query_typed(statement, typed_params)!
	mut out := []sqlite.Row{cap: typed_rows.len}
	for tr in typed_rows {
		mut vals := []string{cap: tr.values.len}
		for v in tr.values {
			vals << v.to_legacy_string()
		}
		out << sqlite.Row{
			vals:  vals
			names: tr.columns.clone()
		}
	}
	return out
}

// execute runs a trusted SQL statement and returns the changed row count.
// Preserved for backwards compatibility; prefer `execute_typed`.
pub fn (db &Database) execute(statement string, params []string) !int {
	for param in params {
		if param.contains('\0') {
			return error('sql: embedded NUL is not supported in text parameters')
		}
	}
	mut typed_params := []Value{cap: params.len}
	for p in params {
		typed_params << text_value(p)
	}
	mut mdb := unsafe { db }
	res := mdb.execute_typed(statement, typed_params)!
	return res.rows_affected
}

// close closes the connection; subsequent calls are harmless.
pub fn (mut db Database) close() ! {
	db.mu.lock()
	defer { db.mu.unlock() }
	if !db.open {
		return
	}
	if !isnil(db.raw_db) {
		rc := C.sqlite3_close_v2(db.raw_db)
		if rc != sqlite.sqlite_ok {
			return error('sql: close failed: ${db.last_error_msg('close error')}')
		}
		db.raw_db = unsafe { nil }
	}
	db.open = false
}

// StatementKind classifies a host-declared named statement for opt-in JS access.
pub enum StatementKind {
	query
	execute
}

// NamedStatement declares one SQL statement in V host code that may be invoked
// by name from a webview page when permitted by manifest policy and capability.
pub struct NamedStatement {
pub:
	// name is the unique statement identifier within a database alias.
	name string
	// sql_text is the trusted host-defined SQL statement (never supplied by the page).
	sql_text string @[json: 'sql']
	// kind distinguishes read queries (`sql.query`) from mutations (`sql.execute`).
	kind StatementKind = .query
	// allow_from_page opts this statement into page IPC access (deny by default).
	allow_from_page bool
	// allowed_windows optionally restricts access to specific window labels.
	allowed_windows []string
}

// StatementInfo is the public metadata returned by `sql.list_statements`.
pub struct StatementInfo {
pub:
	db   string
	name string
	kind string
}

// SqlPolicy restricts which `<db>:<statement>` entries pages may run (manifest allowlist).
pub struct SqlPolicy {
pub:
	// enforce activates manifest allowlist enforcement when true.
	enforce bool
	// allowed_statements lists allowed `<db>:<statement>`, `<db>:*`, or `*` patterns.
	allowed_statements []string
}

// SqlManager owns host-registered databases and named statements for opt-in JS access.
@[heap]
pub struct SqlManager {
mut:
	mu         sync.Mutex
	databases  map[string]&Database
	statements map[string]map[string]NamedStatement
	policy     SqlPolicy
}

// new_manager allocates an empty `SqlManager` (deny-by-default: zero databases or statements).
pub fn new_manager() &SqlManager {
	return &SqlManager{}
}

// set_policy installs a manifest `SqlPolicy` limiting which named statements pages may run.
pub fn (mut m SqlManager) set_policy(policy SqlPolicy) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.policy = policy
}

// register_database binds `db` under `alias` for named-statement execution.
pub fn (mut m SqlManager) register_database(alias string, db &Database) ! {
	name := alias.trim_space()
	if name == '' || name.contains(':') || name.contains('\0') {
		return error('sql: invalid database alias "${alias}"')
	}
	if isnil(db) {
		return error('sql: database handle must not be nil')
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	m.databases[name] = unsafe { db }
}

// register_statement declares a host-side named statement for `db_alias`.
pub fn (mut m SqlManager) register_statement(db_alias string, stmt NamedStatement) ! {
	alias := db_alias.trim_space()
	sname := stmt.name.trim_space()
	if alias == '' || sname == '' || sname.contains(':') || sname.contains('\0') {
		return error('sql: invalid named statement "${alias}:${sname}"')
	}
	if stmt.sql_text.trim_space() == '' || stmt.sql_text.contains('\0') {
		return error('sql: named statement "${sname}" has empty or invalid SQL')
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	if alias !in m.statements {
		m.statements[alias] = map[string]NamedStatement{}
	}
	m.statements[alias][sname] = stmt
}

fn (m &SqlManager) policy_allows_locked(db_alias string, stmt_name string) bool {
	if !m.policy.enforce {
		return true
	}
	exact := '${db_alias}:${stmt_name}'
	db_wild := '${db_alias}:*'
	for pattern in m.policy.allowed_statements {
		p := pattern.trim_space()
		if p == '*' || p == exact || p == db_wild {
			return true
		}
	}
	return false
}

fn window_allowed(allowed []string, window string) bool {
	if allowed.len == 0 {
		return true
	}
	return '*' in allowed || window in allowed
}

fn (mut m SqlManager) resolve_page_statement(db_alias string, stmt_name string, window string, expected_kind StatementKind) !(&Database, NamedStatement) {
	m.mu.lock()
	defer { m.mu.unlock() }
	db := m.databases[db_alias] or {
		return error('sql: unknown or unexposed database "${db_alias}"')
	}
	if db_alias !in m.statements {
		return error('sql: statement "${stmt_name}" is not declared for database "${db_alias}"')
	}
	stmt := m.statements[db_alias][stmt_name] or {
		return error('sql: statement "${stmt_name}" is not declared for database "${db_alias}"')
	}
	if !stmt.allow_from_page {
		return error('sql: statement "${db_alias}:${stmt_name}" is not opted in for page access')
	}
	if !window_allowed(stmt.allowed_windows, window) {
		return error('sql: statement "${db_alias}:${stmt_name}" is not allowed for window "${window}"')
	}
	if !m.policy_allows_locked(db_alias, stmt_name) {
		return error('sql: statement "${db_alias}:${stmt_name}" denied by manifest SQL policy')
	}
	if stmt.kind != expected_kind {
		return error('sql: statement "${db_alias}:${stmt_name}" kind mismatch (expected ${expected_kind}, got ${stmt.kind})')
	}
	return db, stmt
}

// run_named_query executes a page-permitted named query statement with typed parameters.
pub fn (mut m SqlManager) run_named_query(db_alias string, stmt_name string, window string, params []Value) ![]TypedRow {
	mut db, stmt := m.resolve_page_statement(db_alias, stmt_name, window, .query)!
	return db.query_typed(stmt.sql_text, params)
}

// run_named_execute executes a page-permitted named mutation statement with typed parameters.
pub fn (mut m SqlManager) run_named_execute(db_alias string, stmt_name string, window string, params []Value) !ExecResult {
	mut db, stmt := m.resolve_page_statement(db_alias, stmt_name, window, .execute)!
	return db.execute_typed(stmt.sql_text, params)
}

fn decode_params_json(params_json string) ![]Value {
	trimmed := params_json.trim_space()
	if trimmed == '' || trimmed == '[]' {
		return []Value{}
	}
	parsed := json2.decode[json2.Any](trimmed) or {
		return error('sql: invalid params JSON: ${err.msg()}')
	}
	if parsed !is []json2.Any {
		return error('sql: params JSON must be an array')
	}
	arr := parsed.as_array()
	mut out := []Value{cap: arr.len}
	for elem in arr {
		out << decode_value_any(elem)!
	}
	return out
}

// run_named_query_json executes a page-permitted named query from JSON params
// and returns the lossless typed JSON result (`adapters.SqlProvider`).
pub fn (mut m SqlManager) run_named_query_json(db_alias string, stmt_name string, window string, params_json string) !string {
	params := decode_params_json(params_json)!
	rows := m.run_named_query(db_alias, stmt_name, window, params)!
	return encode_typed_rows_json(rows)
}

// run_named_execute_json executes a page-permitted named write statement from
// JSON params and returns JSON `{rows_affected, last_insert_rowid}` (`adapters.SqlProvider`).
pub fn (mut m SqlManager) run_named_execute_json(db_alias string, stmt_name string, window string, params_json string) !string {
	params := decode_params_json(params_json)!
	res := m.run_named_execute(db_alias, stmt_name, window, params)!
	return '{"rows_affected":${res.rows_affected},"last_insert_rowid":${json2.encode(res.last_insert_rowid.str())}}'
}

// list_allowed_statements_json returns JSON-encoded permitted statements (`adapters.SqlProvider`).
pub fn (mut m SqlManager) list_allowed_statements_json(db_alias string, window string) string {
	return json2.encode(m.list_allowed_statements(db_alias, window))
}

// applied_migrations_json returns JSON-encoded applied migrations (`adapters.SqlProvider`).
pub fn (mut m SqlManager) applied_migrations_json(db_alias string, window string) !string {
	return json2.encode(m.applied_migrations_for(db_alias, window)!)
}

// list_allowed_statements returns all page-accessible statements for `window` (and optional `db_alias`).
pub fn (mut m SqlManager) list_allowed_statements(db_alias string, window string) []StatementInfo {
	m.mu.lock()
	defer { m.mu.unlock() }
	mut out := []StatementInfo{}
	for alias, bucket in m.statements {
		if db_alias != '' && alias != db_alias {
			continue
		}
		if alias !in m.databases {
			continue
		}
		for sname, stmt in bucket {
			if !stmt.allow_from_page || !window_allowed(stmt.allowed_windows, window)
				|| !m.policy_allows_locked(alias, sname) {
				continue
			}
			out << StatementInfo{
				db:   alias
				name: sname
				kind: if stmt.kind == .query { 'query' } else { 'execute' }
			}
		}
	}
	out.sort_with_compare(fn (a &StatementInfo, b &StatementInfo) int {
		if a.db != b.db {
			return if a.db < b.db { -1 } else { 1 }
		}
		if a.name != b.name {
			return if a.name < b.name { -1 } else { 1 }
		}
		return 0
	})
	return out
}

// applied_migrations_for returns applied migration metadata for `db_alias` when permitted by policy.
pub fn (mut m SqlManager) applied_migrations_for(db_alias string, window string) ![]AppliedMigration {
	m.mu.lock()
	db := m.databases[db_alias] or {
		m.mu.unlock()
		return error('sql: unknown or unexposed database "${db_alias}"')
	}
	if m.policy.enforce {
		mut any_allowed := false
		if bucket := m.statements[db_alias] {
			for sname, stmt in bucket {
				if stmt.allow_from_page && window_allowed(stmt.allowed_windows, window)
					&& m.policy_allows_locked(db_alias, sname) {
					any_allowed = true
					break
				}
			}
		}
		if !any_allowed && !m.policy_allows_locked(db_alias, '*') {
			m.mu.unlock()
			return error('sql: migrations for database "${db_alias}" denied by manifest SQL policy')
		}
	}
	m.mu.unlock()
	mut mdb := unsafe { db }
	return mdb.applied_migrations()
}

// close_all closes all registered databases.
pub fn (mut m SqlManager) close_all() {
	m.mu.lock()
	mut dbs := []&Database{cap: m.databases.len}
	for _, db in m.databases {
		if !isnil(db) {
			dbs << db
		}
	}
	m.databases = map[string]&Database{}
	m.mu.unlock()
	for mut db in dbs {
		db.close() or {}
	}
}
