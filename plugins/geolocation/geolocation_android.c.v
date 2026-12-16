// Android JNI geolocation FFI for `vulpi.plugins.geolocation`.
module geolocation

$if android {
	#include "@VMODROOT/geolocation/geolocation_android.h"

	fn C.vulpi_geolocation_android_set_callback(cb voidptr)
	fn C.vulpi_geolocation_android_get_current(high_accuracy int, timeout_ms int, out_vals &f64, out_ts &i64) int
	fn C.vulpi_geolocation_android_start_watch(watch_id &char, high_accuracy int, interval_ms int, min_distance_m f64) int
	fn C.vulpi_geolocation_android_stop_watch(watch_id &char)
}

fn android_geo_watch_cb(watch_id &char, lat f64, lon f64, acc f64, alt f64, bearing f64, speed f64, ts i64, err_c &char) {
	wid := if watch_id != unsafe { nil } { unsafe { cstring_to_vstring(watch_id) } } else { '' }
	err_msg := if err_c != unsafe { nil } { unsafe { cstring_to_vstring(err_c) } } else { '' }
	dispatch_native_watch_update(wid, Position{
		latitude:     lat
		longitude:    lon
		accuracy:     acc
		altitude:     alt
		heading:      bearing
		speed:        speed
		timestamp_ms: ts
	}, err_msg)
}
