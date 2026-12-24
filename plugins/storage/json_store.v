// Typed JSON store layer (`JsonStore` and `JsonStoreManager`) with multiple
// named stores, defaults and `reset`, debounced autosave with flush-on-exit,
// atomic persistence, strict corruption handling, and cross-window change
// events (`#276`).
module storage

import json2
import os
import strings
import sync
import time
import vulpi.plugins.fs

// json_store_suffix is the file suffix used for named JSON store files.
const json_store_suffix = '.store.json'

// default_autosave_delay_ms is the default debounce delay for autosave.
pub const default_autosave_delay_ms = 250

// CorruptPolicy controls how `JsonStore.load` reacts to a corrupt store file.
pub enum CorruptPolicy {
	// error_out returns an error without overwriting or discarding the corrupt file.
	error_out
	// use_defaults preserves a `.corrupt.<ts>` backup and falls back to defaults.
	use_defaults
}

// JsonStoreOptions configures a named `JsonStore`.
pub struct JsonStoreOptions {
pub:
	// defaults supplies initial/reset key values as `json2.Any`.
	defaults map[string]json2.Any
	// defaults_json optionally supplies defaults as a raw JSON object string.
	defaults_json string
	// auto_save persists mutations automatically (default true).
	auto_save bool = true
	// auto_save_delay_ms sets debounce delay in milliseconds (0 = immediate).
	auto_save_delay_ms int = default_autosave_delay_ms
	// corrupt_policy chooses `.error_out` (default) or `.use_defaults`.
	corrupt_policy CorruptPolicy = .error_out
}

// StoreChangeEvent describes a key mutation in a named `JsonStore`.
pub struct StoreChangeEvent {
pub:
	store         string
	key           string
	value_json    string
	exists        bool
	source_window string
}

// StoreChangeFn observes `StoreChangeEvent` notifications.
pub type StoreChangeFn = fn (ev StoreChangeEvent)

// JsonStoreEntry represents one `(key, value_json)` pair in a `JsonStore`.
pub struct JsonStoreEntry {
pub:
	key        string
	value_json string
}

// canonicalize_json_value validates `raw_json` as one JSON value and returns
// its canonical JSON encoding.
pub fn canonicalize_json_value(raw_json string) !string {
	trimmed := raw_json.trim_space()
	if trimmed == '' {
		return error('vulpi.plugins.storage: JSON value must not be empty')
	}
	parsed := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.plugins.storage: invalid JSON value: ${err.msg()}')
	}
	return encode_any_canonical(parsed)
}

// encode_any_canonical serializes a `json2.Any` value into valid canonical JSON
// preserving nested objects, arrays, numbers, booleans, strings, and null.
pub fn encode_any_canonical(val json2.Any) string {
	return match val {
		json2.Null {
			'null'
		}
		bool {
			if val { 'true' } else { 'false' }
		}
		int {
			val.str()
		}
		i64 {
			val.str()
		}
		u64 {
			val.str()
		}
		f64 {
			json2.encode(val)
		}
		string {
			json2.encode(val)
		}
		[]json2.Any {
			mut items := []string{cap: val.len}
			for item in val {
				items << encode_any_canonical(item)
			}
			'[${items.join(',')}]'
		}
		map[string]json2.Any {
			mut ks := val.keys()
			ks.sort()
			mut pairs := []string{cap: ks.len}
			for k in ks {
				v := val[k] or { json2.Any(json2.null) }
				pairs << '${json2.encode(k)}:${encode_any_canonical(v)}'
			}
			'{${pairs.join(',')}}'
		}
		else {
			json2.encode(val.str())
		}
	}
}

fn validate_json_store_key(key string) ! {
	if key == '' || key.contains('\0') {
		return error('vulpi.plugins.storage: store key must be non-empty and contain no NUL')
	}
}

// JsonStore is a file-backed typed JSON object store with atomic writes,
// defaults, reset, debounced autosave, corruption handling, and change events.
@[heap]
pub struct JsonStore {
pub:
	name      string
	root      string
	file_name string
mut:
	scoped             fs.ScopedFs
	mu                 sync.Mutex
	data               map[string]string
	defaults           map[string]string
	auto_save          bool = true
	auto_save_delay_ms int  = default_autosave_delay_ms
	corrupt_policy     CorruptPolicy
	corrupt_recovered  bool
	dirty              bool
	save_gen           u64
	closed             bool
	listeners          []StoreChangeFn
	key_listeners      map[string][]StoreChangeFn
}

// new_json_store opens or creates a named `JsonStore` confined to `root` and
// loads any persisted data from `<name>.store.json`.
pub fn new_json_store(root string, name string, opts JsonStoreOptions) !&JsonStore {
	validate_key(name)!
	scoped := fs.new_scoped_fs(root)!

	mut defs := map[string]string{}
	if opts.defaults_json.trim_space() != '' {
		parsed := json2.decode[json2.Any](opts.defaults_json) or {
			return error('vulpi.plugins.storage: invalid defaults_json: ${err.msg()}')
		}
		if parsed !is map[string]json2.Any {
			return error('vulpi.plugins.storage: defaults_json must be a JSON object')
		}
		for k, v in parsed.as_map() {
			validate_json_store_key(k)!
			defs[k] = encode_any_canonical(v)
		}
	}
	for k, v in opts.defaults {
		validate_json_store_key(k)!
		defs[k] = encode_any_canonical(v)
	}

	mut s := &JsonStore{
		name:               name
		root:               scoped.root
		file_name:          '${name}${json_store_suffix}'
		scoped:             scoped
		data:               defs.clone()
		defaults:           defs
		auto_save:          opts.auto_save
		auto_save_delay_ms: if opts.auto_save_delay_ms < 0 { 0 } else { opts.auto_save_delay_ms }
		corrupt_policy:     opts.corrupt_policy
	}
	s.load()!
	return s
}

// load reads `<name>.store.json` from disk, applying `defaults` for missing
// keys and honoring `corrupt_policy` on malformed files without silent loss.
pub fn (mut s JsonStore) load() ! {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.corrupt_recovered = false
	if !s.scoped.exists(s.file_name) {
		s.data = s.defaults.clone()
		s.dirty = false
		return
	}
	raw := s.scoped.read(s.file_name)!
	parsed := json2.decode[json2.Any](raw) or {
		return s.handle_corrupt_locked('invalid JSON in "${s.file_name}": ${err.msg()}')
	}
	if parsed !is map[string]json2.Any {
		return s.handle_corrupt_locked('root value in "${s.file_name}" is not a JSON object')
	}
	mut next_data := s.defaults.clone()
	for k, v in parsed.as_map() {
		next_data[k] = encode_any_canonical(v)
	}
	s.data = next_data
	s.dirty = false
}

fn (mut s JsonStore) handle_corrupt_locked(reason string) ! {
	if s.corrupt_policy == .error_out {
		return error('vulpi.plugins.storage: corrupt store "${s.name}": ${reason}')
	}
	// Preserve corrupt file as backup so user data is never silently lost.
	if raw_bytes := s.scoped.read_bytes(s.file_name) {
		backup_name := '${s.file_name}.corrupt.${time.now().unix_milli()}'
		s.scoped.write_bytes_atomic(backup_name, raw_bytes, 0o600) or {}
	}
	s.data = s.defaults.clone()
	s.corrupt_recovered = true
	s.dirty = false
}

// reload reloads the store from disk.
pub fn (mut s JsonStore) reload() ! {
	s.load()!
}

// was_corrupt_recovered reports whether the most recent load fell back to defaults
// after preserving a corrupt file backup.
pub fn (mut s JsonStore) was_corrupt_recovered() bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.corrupt_recovered
}

// is_dirty reports whether in-memory mutations are awaiting disk persistence.
pub fn (mut s JsonStore) is_dirty() bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.dirty
}

// on_change registers a listener notified on any key mutation in this store.
pub fn (mut s JsonStore) on_change(cb StoreChangeFn) {
	s.mu.lock()
	defer { s.mu.unlock() }
	s.listeners << cb
}

// on_key_change registers a listener notified when `key` changes in this store.
pub fn (mut s JsonStore) on_key_change(key string, cb StoreChangeFn) {
	s.mu.lock()
	defer { s.mu.unlock() }
	if key !in s.key_listeners {
		s.key_listeners[key] = []StoreChangeFn{}
	}
	s.key_listeners[key] << cb
}

fn (mut s JsonStore) notify_events(events []StoreChangeEvent) {
	if events.len == 0 {
		return
	}
	s.mu.lock()
	global_cbs := s.listeners.clone()
	mut keyed := map[string][]StoreChangeFn{}
	for ev in events {
		if klist := s.key_listeners[ev.key] {
			keyed[ev.key] = klist.clone()
		}
	}
	s.mu.unlock()

	for ev in events {
		for cb in global_cbs {
			cb(ev)
		}
		if klist := keyed[ev.key] {
			for cb in klist {
				cb(ev)
			}
		}
	}
}

fn (s &JsonStore) encode_snapshot_locked() []u8 {
	mut ks := s.data.keys()
	ks.sort()
	mut sb := strings.new_builder(ks.len * 32 + 8)
	sb.write_u8(`{`)
	for i, k in ks {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_string(json2.encode(k))
		sb.write_u8(`:`)
		sb.write_string(s.data[k])
	}
	sb.write_u8(`}`)
	return sb.str().bytes()
}

fn (mut s JsonStore) persist_after_mutation(should_save_now bool, delay_ms int, gen u64) ! {
	if should_save_now {
		s.save()!
		return
	}
	if delay_ms > 0 {
		spawn fn [mut s, delay_ms, gen] () {
			time.sleep(i64(delay_ms) * time.millisecond)
			s.mu.lock()
			still_matches := s.dirty && s.save_gen == gen && !s.closed
			s.mu.unlock()
			if still_matches {
				s.flush() or {}
			}
		}()
	}
}

// get_json returns the canonical JSON string stored under `key`, or `none`.
pub fn (mut s JsonStore) get_json(key string) ?string {
	s.mu.lock()
	defer { s.mu.unlock() }
	if v := s.data[key] {
		return v
	}
	return none
}

// get returns the decoded `json2.Any` stored under `key`, or `none`.
pub fn (mut s JsonStore) get(key string) ?json2.Any {
	raw := s.get_json(key) or { return none }
	return json2.decode[json2.Any](raw) or { return none }
}

// set stores a typed `json2.Any` under `key`.
pub fn (mut s JsonStore) set(key string, val json2.Any) ! {
	s.set_json(key, encode_any_canonical(val), 'main')!
}

// set_json stores a validated JSON value string under `key`, emits change
// notifications, and persists or schedules a debounced autosave.
pub fn (mut s JsonStore) set_json(key string, raw_json string, source_window string) ! {
	validate_json_store_key(key)!
	canon := canonicalize_json_value(raw_json)!
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return error('vulpi.plugins.storage: store "${s.name}" is closed')
	}
	s.data[key] = canon
	s.dirty = true
	s.save_gen++
	gen := s.save_gen
	should_save_now := s.auto_save && s.auto_save_delay_ms <= 0
	delay_ms := if s.auto_save { s.auto_save_delay_ms } else { 0 }
	s.mu.unlock()

	s.persist_after_mutation(should_save_now, delay_ms, gen)!
	s.notify_events([
		StoreChangeEvent{
			store:         s.name
			key:           key
			value_json:    canon
			exists:        true
			source_window: source_window
		},
	])
}

// delete removes `key` and returns whether it existed.
pub fn (mut s JsonStore) delete(key string) !bool {
	return s.delete_with_source(key, 'main')
}

// delete_with_source removes `key`, annotating emitted change events with `source_window`.
pub fn (mut s JsonStore) delete_with_source(key string, source_window string) !bool {
	validate_json_store_key(key)!
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return error('vulpi.plugins.storage: store "${s.name}" is closed')
	}
	existed := key in s.data
	if !existed {
		s.mu.unlock()
		return false
	}
	s.data.delete(key)
	s.dirty = true
	s.save_gen++
	gen := s.save_gen
	should_save_now := s.auto_save && s.auto_save_delay_ms <= 0
	delay_ms := if s.auto_save { s.auto_save_delay_ms } else { 0 }
	s.mu.unlock()

	s.persist_after_mutation(should_save_now, delay_ms, gen)!
	s.notify_events([
		StoreChangeEvent{
			store:         s.name
			key:           key
			value_json:    'null'
			exists:        false
			source_window: source_window
		},
	])
	return true
}

// has reports whether `key` is present in the store.
pub fn (mut s JsonStore) has(key string) bool {
	s.mu.lock()
	defer { s.mu.unlock() }
	return key in s.data
}

// keys returns all keys sorted lexicographically.
pub fn (mut s JsonStore) keys() []string {
	s.mu.lock()
	defer { s.mu.unlock() }
	mut ks := s.data.keys()
	ks.sort()
	return ks
}

// values_json returns canonical JSON strings for all values ordered by sorted key.
pub fn (mut s JsonStore) values_json() []string {
	s.mu.lock()
	defer { s.mu.unlock() }
	mut ks := s.data.keys()
	ks.sort()
	mut out := []string{cap: ks.len}
	for k in ks {
		out << s.data[k]
	}
	return out
}

// values returns all decoded `json2.Any` values ordered by sorted key.
pub fn (mut s JsonStore) values() []json2.Any {
	raw_vals := s.values_json()
	mut out := []json2.Any{cap: raw_vals.len}
	for raw in raw_vals {
		out << (json2.decode[json2.Any](raw) or { json2.Any(json2.null) })
	}
	return out
}

// entries_json returns all `(key, value_json)` entries ordered by sorted key.
pub fn (mut s JsonStore) entries_json() []JsonStoreEntry {
	s.mu.lock()
	defer { s.mu.unlock() }
	mut ks := s.data.keys()
	ks.sort()
	mut out := []JsonStoreEntry{cap: ks.len}
	for k in ks {
		out << JsonStoreEntry{
			key:        k
			value_json: s.data[k]
		}
	}
	return out
}

// length returns the number of entries in the store.
pub fn (mut s JsonStore) length() int {
	s.mu.lock()
	defer { s.mu.unlock() }
	return s.data.len
}

// clear removes every entry (not restoring defaults).
pub fn (mut s JsonStore) clear() ! {
	s.clear_with_source('main')!
}

// clear_with_source removes every entry and emits change events tagged with `source_window`.
pub fn (mut s JsonStore) clear_with_source(source_window string) ! {
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return error('vulpi.plugins.storage: store "${s.name}" is closed')
	}
	mut removed := s.data.keys()
	removed.sort()
	s.data = map[string]string{}
	s.dirty = true
	s.save_gen++
	gen := s.save_gen
	should_save_now := s.auto_save && s.auto_save_delay_ms <= 0
	delay_ms := if s.auto_save { s.auto_save_delay_ms } else { 0 }
	s.mu.unlock()

	s.persist_after_mutation(should_save_now, delay_ms, gen)!
	mut events := []StoreChangeEvent{cap: removed.len}
	for k in removed {
		events << StoreChangeEvent{
			store:         s.name
			key:           k
			value_json:    'null'
			exists:        false
			source_window: source_window
		}
	}
	s.notify_events(events)
}

// reset restores the store to its configured `defaults`.
pub fn (mut s JsonStore) reset() ! {
	s.reset_with_source('main')!
}

// reset_with_source restores defaults and emits change events for every added,
// updated, or removed key.
pub fn (mut s JsonStore) reset_with_source(source_window string) ! {
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return error('vulpi.plugins.storage: store "${s.name}" is closed')
	}
	prev := s.data.clone()
	s.data = s.defaults.clone()
	s.dirty = true
	s.save_gen++
	gen := s.save_gen
	should_save_now := s.auto_save && s.auto_save_delay_ms <= 0
	delay_ms := if s.auto_save { s.auto_save_delay_ms } else { 0 }
	next := s.data.clone()
	s.mu.unlock()

	s.persist_after_mutation(should_save_now, delay_ms, gen)!
	mut all_keys := map[string]bool{}
	for k, _ in prev {
		all_keys[k] = true
	}
	for k, _ in next {
		all_keys[k] = true
	}
	mut sorted := all_keys.keys()
	sorted.sort()
	mut events := []StoreChangeEvent{}
	for k in sorted {
		if nv := next[k] {
			pv := prev[k] or { '' }
			if k !in prev || pv != nv {
				events << StoreChangeEvent{
					store:         s.name
					key:           k
					value_json:    nv
					exists:        true
					source_window: source_window
				}
			}
		} else {
			events << StoreChangeEvent{
				store:         s.name
				key:           k
				value_json:    'null'
				exists:        false
				source_window: source_window
			}
		}
	}
	s.notify_events(events)
}

// save atomically persists the current store state to disk immediately.
pub fn (mut s JsonStore) save() ! {
	s.mu.lock()
	snapshot := s.encode_snapshot_locked()
	gen := s.save_gen
	s.mu.unlock()

	os.mkdir_all(s.root)!
	s.scoped.write_bytes_atomic(s.file_name, snapshot, 0o600)!

	s.mu.lock()
	if s.save_gen == gen {
		s.dirty = false
	}
	s.mu.unlock()
}

// flush persists pending changes to disk if dirty.
pub fn (mut s JsonStore) flush() ! {
	s.mu.lock()
	dirty := s.dirty
	s.mu.unlock()
	if dirty {
		s.save()!
	}
}

// close flushes any pending autosave and closes the store.
pub fn (mut s JsonStore) close() ! {
	s.mu.lock()
	if s.closed {
		s.mu.unlock()
		return
	}
	dirty := s.dirty
	s.closed = true
	s.mu.unlock()
	if dirty {
		s.save()!
	}
}

// JsonStoreManager owns multiple named `JsonStore` instances under a single
// scoped storage root, forwards change events to registered observers, and
// guarantees pending autosaves are flushed on exit.
@[heap]
pub struct JsonStoreManager {
pub:
	root string
mut:
	mu        sync.Mutex
	stores    map[string]&JsonStore
	listeners []StoreChangeFn
}

// new_json_store_manager creates a manager confined to `root`.
pub fn new_json_store_manager(root string) !&JsonStoreManager {
	scoped := fs.new_scoped_fs(root)!
	return &JsonStoreManager{
		root: scoped.root
	}
}

// on_change registers a manager-wide change observer invoked for mutations in
// any managed store (used by IPC adapters to fan out cross-window events).
pub fn (mut m JsonStoreManager) on_change(cb StoreChangeFn) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.listeners << cb
}

fn (mut m JsonStoreManager) dispatch_change(ev StoreChangeEvent) {
	m.mu.lock()
	cbs := m.listeners.clone()
	m.mu.unlock()
	for cb in cbs {
		cb(ev)
	}
}

// load opens (or returns an already-loaded) named `JsonStore`.
pub fn (mut m JsonStoreManager) load(name string, opts JsonStoreOptions) !&JsonStore {
	validate_key(name)!
	m.mu.lock()
	if existing := m.stores[name] {
		m.mu.unlock()
		return existing
	}
	m.mu.unlock()

	mut store := new_json_store(m.root, name, opts)!
	store.on_change(fn [mut m] (ev StoreChangeEvent) {
		m.dispatch_change(ev)
	})

	m.mu.lock()
	defer { m.mu.unlock() }
	if existing := m.stores[name] {
		return existing
	}
	m.stores[name] = store
	return store
}

// get_store returns a previously loaded store or loads it lazily with default options.
pub fn (mut m JsonStoreManager) get_store(name string) !&JsonStore {
	return m.load(name, JsonStoreOptions{})
}

// flush_all synchronously persists every dirty managed store.
pub fn (mut m JsonStoreManager) flush_all() ! {
	m.mu.lock()
	mut list := []&JsonStore{cap: m.stores.len}
	for _, st in m.stores {
		list << st
	}
	m.mu.unlock()
	mut first_err := ''
	for mut st in list {
		st.flush() or {
			if first_err == '' {
				first_err = err.msg()
			}
		}
	}
	if first_err != '' {
		return error(first_err)
	}
}

// close_all flushes and closes every managed store.
pub fn (mut m JsonStoreManager) close_all() {
	m.mu.lock()
	mut list := []&JsonStore{cap: m.stores.len}
	for _, st in m.stores {
		list << st
	}
	m.stores = map[string]&JsonStore{}
	m.mu.unlock()
	for mut st in list {
		st.close() or {}
	}
}
