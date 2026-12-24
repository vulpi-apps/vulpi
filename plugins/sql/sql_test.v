module sql

import json2
import os

fn test_sql_bound_text_round_trip() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }
	db.execute('CREATE TABLE notes (body TEXT NOT NULL)', [])!
	assert db.execute('INSERT INTO notes (body) VALUES (?)', ["O'Brien"])! == 1
	rows := db.query('SELECT body FROM notes WHERE body = ?', ["O'Brien"])!
	assert rows.len == 1
	assert rows[0].vals == ["O'Brien"]
}

fn test_sql_persistence() {
	path := os.join_path(os.temp_dir(), 'vulpi-sql-${os.getpid()}.sqlite')
	defer { os.rm(path) or {} }
	mut db := connect(path)!
	db.execute('CREATE TABLE entries (value TEXT)', [])!
	db.execute('INSERT INTO entries VALUES (?)', ['saved'])!
	db.close()!
	mut reopened := connect(path)!
	defer { reopened.close() or { panic(err) } }
	rows := reopened.query('SELECT value FROM entries', [])!
	assert rows[0].vals == ['saved']
}

fn test_sql_closed_handle_rejected() {
	mut db := connect(':memory:')!
	db.close()!
	db.close()!
	db.query('SELECT 1', []) or {
		assert err.msg().contains('closed')
		return
	}
	assert false
}

fn test_sql_relative_path_rejected() {
	connect('relative.sqlite') or {
		assert err.msg().contains('absolute')
		return
	}
	assert false
}

fn test_sql_transaction_rollback() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }
	db.execute('CREATE TABLE entries (value TEXT)', [])!
	db.execute('BEGIN', [])!
	db.execute('INSERT INTO entries VALUES (?)', ['discard'])!
	db.execute('ROLLBACK', [])!
	assert db.query('SELECT value FROM entries', [])!.len == 0
}

fn test_sql_typed_values_null_empty_i64_real_and_blobs_round_trip() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }

	db.execute_typed('CREATE TABLE typed (id INTEGER PRIMARY KEY, n TEXT, e TEXT, i INTEGER, r REAL, b BLOB, eb BLOB)',
		[])!

	big_pos := i64(9223372036854775807)
	big_neg := i64(-9223372036854775807 - 1)
	raw_blob := [u8(0x00), 0x01, 0x02, 0xff, 0x00, 0xfe, 0x7f]
	empty_blob := []u8{}

	res1 := db.execute_typed('INSERT INTO typed (n, e, i, r, b, eb) VALUES (?, ?, ?, ?, ?, ?)',
		[
			null_value(),
			text_value(''),
			int_value(big_pos),
			real_value(3.141592653589793),
			blob_value(raw_blob),
			blob_value(empty_blob),
		])!
	assert res1.rows_affected == 1
	assert res1.last_insert_rowid == 1

	db.execute_typed('INSERT INTO typed (n, e, i, r, b, eb) VALUES (?, ?, ?, ?, ?, ?)', [
		text_value('non-null'),
		null_value(),
		int_value(big_neg),
		real_value(-0.5),
		null_value(),
		blob_value([u8(42)]),
	])!

	rows := db.query_typed('SELECT n, e, i, r, b, eb FROM typed ORDER BY id ASC', [])!
	assert rows.len == 2

	// Row 1: NULL vs empty string, max i64, real, binary blob with NUL, empty blob.
	assert rows[0].get('n')!.is_null()
	assert !rows[0].get('e')!.is_null()
	assert rows[0].get('e')!.kind == .text
	assert rows[0].get('e')!.as_text()! == ''
	assert rows[0].get('i')!.as_int()! == big_pos
	assert rows[0].get('r')!.as_real()! == 3.141592653589793
	assert rows[0].get('b')!.as_blob()! == raw_blob
	assert !rows[0].get('eb')!.is_null()
	assert rows[0].get('eb')!.kind == .blob
	assert rows[0].get('eb')!.as_blob()! == empty_blob

	// Row 2: non-null text, NULL in e, min i64, NULL blob.
	assert rows[1].get('n')!.as_text()! == 'non-null'
	assert rows[1].get('e')!.is_null()
	assert rows[1].get('i')!.as_int()! == big_neg
	assert rows[1].get('b')!.is_null()
	assert rows[1].get('eb')!.as_blob()! == [u8(42)]

	// Lossless JSON wire round-trip (including 64-bit integer beyond JS MAX_SAFE_INTEGER).
	for v in [null_value(), text_value(''), int_value(big_pos), int_value(big_neg), real_value(1.25),
		blob_value(raw_blob), blob_value(empty_blob)] {
		encoded := encode_value_json(v)
		decoded := decode_value_any(json2.decode[json2.Any](encoded)!)!
		assert decoded.kind == v.kind
		match v.kind {
			.null_val {
				assert decoded.is_null()
			}
			.integer {
				assert decoded.integer == v.integer
			}
			.real {
				assert decoded.real == v.real
			}
			.text {
				assert decoded.text == v.text
			}
			.blob {
				assert decoded.blob == v.blob
			}
		}
	}
}

fn test_sql_multi_statement_rejected_in_query() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }
	mut rejected := false
	db.execute_typed('CREATE TABLE t (x INT); DROP TABLE t;', []) or {
		rejected = err.msg().contains('multiple statements')
	}
	assert rejected
}

fn test_sql_ordered_migrations_and_atomic_rollback() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }

	// Provide out-of-order migrations; migrate() must apply in ascending version order.
	applied := db.migrate([
		Migration{
			version:     2
			description: 'add seed row'
			sql_text:    "INSERT INTO items (name) VALUES ('first'); INSERT INTO items (name) VALUES ('second');"
		},
		Migration{
			version:     1
			description: 'create items'
			sql_text:    'CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);'
		},
	])!
	assert applied == [i64(1), i64(2)]

	// Re-running same migrations is a no-op.
	applied_again := db.migrate([
		Migration{
			version:     1
			description: 'create items'
			sql_text:    'CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);'
		},
		Migration{
			version:     2
			description: 'add seed row'
			sql_text:    "INSERT INTO items (name) VALUES ('first');"
		},
	])!
	assert applied_again.len == 0

	// A failing migration v3 that inserts a row and then violates UNIQUE must roll back completely.
	mut failed := false
	db.migrate([
		Migration{
			version:     3
			description: 'failing multi-statement migration'
			sql_text:    "INSERT INTO items (name) VALUES ('should-rollback'); INSERT INTO items (name) VALUES ('first');"
		},
	]) or { failed = true }
	assert failed

	// Verify DB is completely unchanged (no 'should-rollback' row, only v1 & v2 recorded).
	rows := db.query_typed('SELECT name FROM items ORDER BY id ASC', [])!
	assert rows.len == 2
	assert rows[0].at(0)!.as_text()! == 'first'
	assert rows[1].at(0)!.as_text()! == 'second'

	hist := db.applied_migrations()!
	assert hist.len == 2
	assert hist[0].version == 1
	assert hist[1].version == 2
}

fn test_sql_manager_named_statements_and_manifest_policy() {
	mut db := connect(':memory:')!
	defer { db.close() or { panic(err) } }
	db.migrate([
		Migration{
			version:     1
			description: 'init'
			sql_text:    'CREATE TABLE kv (k TEXT PRIMARY KEY, v BLOB);'
		},
	])!

	mut mgr := new_manager()
	mgr.register_database('app', db)!
	mgr.register_statement('app', NamedStatement{
		name:            'put'
		sql_text:        'INSERT OR REPLACE INTO kv (k, v) VALUES (?, ?)'
		kind:            .execute
		allow_from_page: true
	})!
	mgr.register_statement('app', NamedStatement{
		name:            'get'
		sql_text:        'SELECT v FROM kv WHERE k = ?'
		kind:            .query
		allow_from_page: true
	})!
	mgr.register_statement('app', NamedStatement{
		name:            'secret_delete'
		sql_text:        'DELETE FROM kv'
		kind:            .execute
		allow_from_page: false
	})!

	// Manifest policy allows only app:get and app:put.
	mgr.set_policy(SqlPolicy{
		enforce:            true
		allowed_statements: ['app:get', 'app:put']
	})

	// Execute put and query get succeed.
	exec_res := mgr.run_named_execute('app', 'put', 'main', [text_value('k1'),
		blob_value([u8(1), 2, 3])])!
	assert exec_res.rows_affected == 1
	got := mgr.run_named_query('app', 'get', 'main', [text_value('k1')])!
	assert got.len == 1
	assert got[0].get('v')!.as_blob()! == [u8(1), 2, 3]

	// Unopted statement is denied.
	mut denied_secret := false
	mgr.run_named_execute('app', 'secret_delete', 'main', []) or { denied_secret = true }
	assert denied_secret

	// Undeclared statement / raw SQL is denied.
	mut denied_raw := false
	mgr.run_named_query('app', 'SELECT * FROM kv', 'main', []) or { denied_raw = true }
	assert denied_raw

	// Running an execute statement through run_named_query is denied.
	mut denied_kind := false
	mgr.run_named_query('app', 'put', 'main', [text_value('x'), null_value()]) or {
		denied_kind = true
	}
	assert denied_kind

	// Narrowing manifest policy blocks app:put.
	mgr.set_policy(SqlPolicy{
		enforce:            true
		allowed_statements: ['app:get']
	})
	mut denied_policy := false
	mgr.run_named_execute('app', 'put', 'main', [text_value('k2'), null_value()]) or {
		denied_policy = err.msg().contains('manifest SQL policy')
	}
	assert denied_policy

	list := mgr.list_allowed_statements('app', 'main')
	assert list.len == 1
	assert list[0].name == 'get'

	// Verify JSON provider bridge methods (adapters.SqlProvider structural contract).
	q_json := mgr.run_named_query_json('app', 'get', 'main', '[{"type":"text","value":"k1"}]')!
	assert q_json.contains('"type":"blob"')
	assert mgr.list_allowed_statements_json('app', 'main').contains('"get"')
	assert mgr.applied_migrations_json('app', 'main')!.contains('"version":1')
}
