// Thin C helper wrappers around sqlite3 for typed binding and tail inspection.
#ifndef VULPI_SQL_NATIVE_H
#define VULPI_SQL_NATIVE_H

#include "sqlite3.h"
#include <stddef.h>
#include <stdint.h>

static int vulpi_sqlite_open(const char *path, sqlite3 **out_db) {
	return sqlite3_open_v2(path, out_db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
}

static int vulpi_sqlite_prepare(sqlite3 *db, const char *sql, int sql_len, sqlite3_stmt **out_stmt, const char **out_tail) {
	return sqlite3_prepare_v2(db, sql, sql_len, out_stmt, out_tail);
}

static int vulpi_sqlite_bind_text(sqlite3_stmt *stmt, int idx, const char *text, int len) {
	return sqlite3_bind_text(stmt, idx, text ? text : "", len, SQLITE_TRANSIENT);
}

static int vulpi_sqlite_bind_blob(sqlite3_stmt *stmt, int idx, const void *data, int len) {
	// Pass a non-NULL dummy pointer when len == 0 so SQLite binds an empty BLOB
	// (X'') instead of SQL NULL.
	static const unsigned char empty_blob_sentinel = 0;
	const void *ptr = (len == 0 && data == NULL) ? (const void *)&empty_blob_sentinel : data;
	return sqlite3_bind_blob(stmt, idx, ptr, len, SQLITE_TRANSIENT);
}

static const unsigned char *vulpi_sqlite_column_blob_bytes(sqlite3_stmt *stmt, int col, int *out_len) {
	*out_len = sqlite3_column_bytes(stmt, col);
	return (const unsigned char *)sqlite3_column_blob(stmt, col);
}

static const char *vulpi_sqlite_column_text_bytes(sqlite3_stmt *stmt, int col, int *out_len) {
	*out_len = sqlite3_column_bytes(stmt, col);
	return (const char *)sqlite3_column_text(stmt, col);
}

#endif
