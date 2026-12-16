// Module vulpi.plugins.geolocation provides cross-platform mobile geolocation
// (`get_current_position`, `watch_position`, `clear_watch`) backed by
// Android `LocationManager` and iOS `CLLocationManager`, failing closed on
// desktop hosts and when OS location permissions are denied.
module geolocation

import json2
import sync
import vulpi.ipc
import vulpi.plugins

// PositionOptions configures a geolocation read or watch subscription.
pub struct PositionOptions {
pub:
	// enable_high_accuracy requests GPS/high-precision positioning when true.
	enable_high_accuracy bool
	// timeout_ms bounds single-fix wait duration in milliseconds (1..300000, default 10000).
	timeout_ms int = 10000
	// maximum_age_ms permits cached fixes no older than this many milliseconds.
	maximum_age_ms int
	// min_distance_m sets minimum displacement in meters between watch updates.
	min_distance_m f64
}

// Position holds one geographic coordinate fix.
pub struct Position {
pub:
	// latitude is WGS84 latitude in decimal degrees.
	latitude f64
	// longitude is WGS84 longitude in decimal degrees.
	longitude f64
	// accuracy is horizontal accuracy radius in meters.
	accuracy f64
	// altitude is altitude in meters above WGS84 ellipsoid.
	altitude f64
	// altitude_accuracy is vertical accuracy in meters.
	altitude_accuracy f64
	// heading is course/bearing in degrees (`0..360`).
	heading f64
	// speed is ground speed in meters per second.
	speed f64
	// timestamp_ms is the fix timestamp in Unix milliseconds.
	timestamp_ms i64
}

// WatchUpdate delivers a streaming coordinate fix or error for an active watch.
pub struct WatchUpdate {
pub:
	// watch_id identifies the active watch subscription.
	watch_id string
	// position holds the latest geographic fix when `error` is empty.
	position Position
	// error carries a diagnostic error string when a watch update fails.
	error string
}

// WatchCallback receives streaming geolocation updates for a watch subscription.
pub type WatchCallback = fn (update WatchUpdate)

// GeoCurrentFn abstracts `get_current_position` for deterministic unit tests.
pub type GeoCurrentFn = fn (opts PositionOptions) !Position

// GeoWatchFn abstracts `watch_position` for deterministic unit tests.
pub type GeoWatchFn = fn (opts PositionOptions, cb WatchCallback) !string

// GeoClearFn abstracts `clear_watch` for deterministic unit tests.
pub type GeoClearFn = fn (watch_id string) !bool

// UnsupportedError is returned on hosts without mobile geolocation hardware/APIs.
pub struct UnsupportedError {
	Error
pub:
	// message describes why geolocation is unavailable.
	message string
}

// msg returns the error message.
pub fn (e UnsupportedError) msg() string {
	return e.message
}

// InvalidRequestError is returned when geolocation request parameters are invalid.
pub struct InvalidRequestError {
	Error
pub:
	// message describes the invalid request.
	message string
}

// msg returns the error message.
pub fn (e InvalidRequestError) msg() string {
	return e.message
}

// PermissionDeniedError is returned when OS location permission is denied or restricted.
pub struct PermissionDeniedError {
	Error
pub:
	// message describes the permission denial.
	message string
}

// msg returns the error message.
pub fn (e PermissionDeniedError) msg() string {
	return e.message
}

struct GeoHookState {
mut:
	mu           sync.Mutex
	current_fn   ?GeoCurrentFn
	watch_fn     ?GeoWatchFn
	clear_fn     ?GeoClearFn
	next_id      int = 1
	watches      map[string]WatchCallback
	native_bound bool
}

const g_geo_state = &GeoHookState{}

// set_driver_for_test installs or clears mock geolocation callbacks (pass `none` to restore defaults).
pub fn set_driver_for_test(current_fn ?GeoCurrentFn, watch_fn ?GeoWatchFn, clear_fn ?GeoClearFn) {
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	st.current_fn = current_fn
	st.watch_fn = watch_fn
	st.clear_fn = clear_fn
	st.mu.unlock()
}

// validate_options validates `opts`, enforcing bounded timeouts and distances.
pub fn validate_options(opts PositionOptions) !PositionOptions {
	if opts.timeout_ms < 0 || opts.timeout_ms > 300000 {
		return InvalidRequestError{
			message: 'geolocation: timeout_ms must be between 0 and 300000, got ${opts.timeout_ms}'
		}
	}
	if opts.maximum_age_ms < 0 {
		return InvalidRequestError{
			message: 'geolocation: maximum_age_ms must be non-negative, got ${opts.maximum_age_ms}'
		}
	}
	if opts.min_distance_m < 0.0 || opts.min_distance_m > 100000.0 {
		return InvalidRequestError{
			message: 'geolocation: min_distance_m must be between 0 and 100000'
		}
	}
	eff_timeout := if opts.timeout_ms == 0 { 10000 } else { opts.timeout_ms }
	return PositionOptions{
		enable_high_accuracy: opts.enable_high_accuracy
		timeout_ms:           eff_timeout
		maximum_age_ms:       opts.maximum_age_ms
		min_distance_m:       opts.min_distance_m
	}
}

fn dispatch_native_watch_update(watch_id string, pos Position, err_msg string) {
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	cb := st.watches[watch_id] or {
		st.mu.unlock()
		return
	}
	st.mu.unlock()
	cb(WatchUpdate{
		watch_id: watch_id
		position: pos
		error:    err_msg
	})
}

fn alloc_watch_id() string {
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	id := 'geo-watch-${st.next_id}'
	st.next_id++
	st.mu.unlock()
	return id
}

// get_current_position queries a single geographic coordinate fix.
pub fn get_current_position(opts PositionOptions) !Position {
	clean := validate_options(opts)!
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	hook := st.current_fn
	st.mu.unlock()
	if f := hook {
		return f(clean)!
	}
	$if android {
		mut out := Position{}
		mut vals := [7]f64{}
		mut ts := i64(0)
		rc := unsafe {
			C.vulpi_geolocation_android_get_current(if clean.enable_high_accuracy { 1 } else { 0 },
				clean.timeout_ms, &vals[0], &ts)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'geolocation: Android location permission denied'
			}
		}
		if rc != 1 {
			return error('geolocation: Android location unavailable')
		}
		out = Position{
			latitude:     vals[0]
			longitude:    vals[1]
			accuracy:     vals[2]
			altitude:     vals[3]
			heading:      vals[4]
			speed:        vals[5]
			timestamp_ms: ts
		}
		return out
	} $else $if ios {
		mut vals := [7]f64{}
		mut ts := i64(0)
		rc := unsafe {
			C.vulpi_geolocation_ios_get_current(if clean.enable_high_accuracy { 1 } else { 0 },
				clean.timeout_ms, &vals[0], &ts)
		}
		if rc == 2 {
			return PermissionDeniedError{
				message: 'geolocation: iOS location permission denied'
			}
		}
		if rc != 1 {
			return error('geolocation: iOS location unavailable')
		}
		return Position{
			latitude:          vals[0]
			longitude:         vals[1]
			accuracy:          vals[2]
			altitude:          vals[3]
			altitude_accuracy: vals[4]
			heading:           vals[5]
			speed:             vals[6]
			timestamp_ms:      ts
		}
	} $else {
		return UnsupportedError{
			message: 'geolocation: native geolocation is only supported on Android and iOS'
		}
	}
}

// watch_position starts streaming location updates to `cb` and returns a `watch_id`.
pub fn watch_position(opts PositionOptions, cb WatchCallback) !string {
	clean := validate_options(opts)!
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	hook := st.watch_fn
	st.mu.unlock()
	if f := hook {
		return f(clean, cb)!
	}
	$if android {
		watch_id := alloc_watch_id()
		st.mu.lock()
		if !st.native_bound {
			unsafe { C.vulpi_geolocation_android_set_callback(voidptr(android_geo_watch_cb)) }
			st.native_bound = true
		}
		st.watches[watch_id] = cb
		st.mu.unlock()
		rc := unsafe {
			C.vulpi_geolocation_android_start_watch(&char(watch_id.str),
				if clean.enable_high_accuracy { 1 } else { 0 }, clean.timeout_ms, clean.min_distance_m)
		}
		if rc != 1 {
			st.mu.lock()
			st.watches.delete(watch_id)
			st.mu.unlock()
			if rc == 2 {
				return PermissionDeniedError{
					message: 'geolocation: Android location permission denied'
				}
			}
			return error('geolocation: failed to start Android location watch')
		}
		return watch_id
	} $else $if ios {
		watch_id := alloc_watch_id()
		st.mu.lock()
		if !st.native_bound {
			unsafe { C.vulpi_geolocation_ios_set_callback(voidptr(ios_geo_watch_cb)) }
			st.native_bound = true
		}
		st.watches[watch_id] = cb
		st.mu.unlock()
		rc := unsafe {
			C.vulpi_geolocation_ios_start_watch(&char(watch_id.str),
				if clean.enable_high_accuracy { 1 } else { 0 }, clean.min_distance_m)
		}
		if rc != 1 {
			st.mu.lock()
			st.watches.delete(watch_id)
			st.mu.unlock()
			if rc == 2 {
				return PermissionDeniedError{
					message: 'geolocation: iOS location permission denied'
				}
			}
			return error('geolocation: failed to start iOS location watch')
		}
		return watch_id
	} $else {
		return UnsupportedError{
			message: 'geolocation: native geolocation watch is only supported on Android and iOS'
		}
	}
}

// clear_watch stops an active geolocation watch subscription by `watch_id`.
pub fn clear_watch(watch_id string) !bool {
	trimmed := watch_id.trim_space()
	if trimmed == '' {
		return InvalidRequestError{
			message: 'geolocation: watch_id must not be empty'
		}
	}
	mut st := unsafe { g_geo_state }
	st.mu.lock()
	hook := st.clear_fn
	st.mu.unlock()
	if f := hook {
		return f(trimmed)!
	}
	$if android {
		st.mu.lock()
		existed := trimmed in st.watches
		st.watches.delete(trimmed)
		st.mu.unlock()
		unsafe { C.vulpi_geolocation_android_stop_watch(&char(trimmed.str)) }
		return existed
	} $else $if ios {
		st.mu.lock()
		existed := trimmed in st.watches
		st.watches.delete(trimmed)
		st.mu.unlock()
		unsafe { C.vulpi_geolocation_ios_stop_watch(&char(trimmed.str)) }
		return existed
	} $else {
		return UnsupportedError{
			message: 'geolocation: native geolocation is only supported on Android and iOS'
		}
	}
}

// GeolocationPlugin implements `vulpi.plugins.Plugin` for mobile geolocation.
pub struct GeolocationPlugin {
mut:
	ctx         plugins.PluginContext
	initialized bool
}

// new_plugin constructs a `GeolocationPlugin`.
pub fn new_plugin() GeolocationPlugin {
	return GeolocationPlugin{}
}

// manifest returns the capability manifest for `vulpi.plugins.geolocation`.
pub fn (p GeolocationPlugin) manifest() plugins.Manifest {
	_ = p
	return plugins.Manifest{
		name:         'geolocation'
		version:      '0.1.0'
		capabilities: ['geolocation.get_current_position', 'geolocation.watch_position',
			'geolocation.clear_watch']
		trusted:      true
		description:  'Mobile GPS and network geolocation queries and streaming watches'
	}
}

// init initializes `GeolocationPlugin` with its capability-scoped `PluginContext`.
pub fn (mut p GeolocationPlugin) init(mut ctx plugins.PluginContext) ! {
	p.ctx = ctx
	p.initialized = true
}

// register_commands registers `geolocation.*` commands on `router`.
pub fn (mut p GeolocationPlugin) register_commands(mut router ipc.Router) ! {
	if !p.initialized {
		return error('geolocation: plugin not initialized')
	}
	ctx := p.ctx
	router.register('geolocation.get_current_position', fn [ctx] (msg ipc.Message) !string {
		ctx.require('geolocation.get_current_position')!
		opts := parse_position_options_json(msg.payload)!
		pos := get_current_position(opts)!
		return json2.encode(pos)
	})
	router.register('geolocation.watch_position', fn [ctx] (msg ipc.Message) !string {
		ctx.require('geolocation.watch_position')!
		opts := parse_position_options_json(msg.payload)!
		mut c := ctx
		watch_id := watch_position(opts, fn [mut c] (upd WatchUpdate) {
			c.emit('geolocation:update', json2.encode(upd)) or {}
		})!
		return json2.encode({
			'watch_id': watch_id
		})
	})
	router.register('geolocation.clear_watch', fn [ctx] (msg ipc.Message) !string {
		ctx.require('geolocation.clear_watch')!
		wid := parse_watch_id_payload(msg.payload)
		cleared := clear_watch(wid)!
		return json2.encode({
			'cleared': cleared
		})
	})
}

// shutdown releases `GeolocationPlugin` resources cleanly.
pub fn (mut p GeolocationPlugin) shutdown() ! {
	p.initialized = false
	p.ctx = plugins.PluginContext{}
}

// parse_position_options_json parses a JSON payload into `PositionOptions`.
pub fn parse_position_options_json(raw string) !PositionOptions {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return PositionOptions{}
	}
	return json2.decode[PositionOptions](trimmed) or {
		return InvalidRequestError{
			message: 'geolocation: invalid options JSON: ${err.msg()}'
		}
	}
}

fn parse_watch_id_payload(raw string) string {
	trimmed := raw.trim_space()
	if trimmed == '' || trimmed == 'null' {
		return ''
	}
	if !trimmed.starts_with('{') {
		return trimmed
	}
	any := json2.decode[json2.Any](trimmed) or { return '' }
	m := any.as_map()
	if v := m['watch_id'] {
		if v is string {
			return v
		}
	}
	return ''
}
