// Native OS scheduling, channel, and action-category hooks for `vulpi.plugins.notification`.
module notification

import json2
import time

$if darwin || ios {
	#flag darwin -framework UserNotifications -framework Foundation
	#flag ios -framework UserNotifications -framework Foundation
	#include "@VMODROOT/notification/notification_apple.h"

	fn C.vulpi_notif_apple_schedule(id &char, title &char, body &char, subtitle &char, sound &char, image &char, group &char, action_type_id &char, silent int, delay_sec f64, repeats int) int
	fn C.vulpi_notif_apple_cancel_pending(id &char) int
	fn C.vulpi_notif_apple_remove_delivered(id &char) int
	fn C.vulpi_notif_apple_register_categories(categories_json &char) int
} $else $if android {
	#include "@VMODROOT/notification/notification_android.h"

	fn C.vulpi_notif_android_schedule(id &char, title &char, body &char, channel_id &char, sound &char, image &char, group &char, action_type_id &char, silent int, ongoing int, trigger_at_ms i64, interval_ms i64, repeats int, allow_while_idle int) int
	fn C.vulpi_notif_android_cancel_pending(id &char) int
	fn C.vulpi_notif_android_remove_delivered(id &char) int
	fn C.vulpi_notif_android_create_channel(id &char, name &char, desc &char, importance &char, sound &char, vibration int, lights int) int
	fn C.vulpi_notif_android_remove_channel(id &char) int
	fn C.vulpi_notif_android_register_action_types(types_json &char) int
}

fn native_schedule_notification(opts RichNotificationOptions, resolved_id string, sched NotificationSchedule, trigger_at i64) bool {
	$if darwin || ios {
		now_ms := time.now().unix_milli()
		mut delay_ms := trigger_at - now_ms
		if delay_ms < 1000 {
			delay_ms = 1000
		}
		if sched.repeats && delay_ms < min_repeating_interval_ms {
			delay_ms = min_repeating_interval_ms
		}
		delay_sec := f64(delay_ms) / 1000.0
		rc := unsafe {
			C.vulpi_notif_apple_schedule(&char(resolved_id.str), &char(opts.title.str),
				&char(opts.body.str), &char(opts.subtitle.str), &char(opts.sound.str),
				&char(opts.image.str), &char(opts.group.str), &char(opts.action_type_id.str),
				if opts.silent { 1 } else { 0 }, delay_sec, if sched.repeats { 1 } else { 0 })
		}
		return rc != 0
	} $else $if android {
		rc := unsafe {
			C.vulpi_notif_android_schedule(&char(resolved_id.str), &char(opts.title.str),
				&char(opts.body.str), &char(opts.channel_id.str), &char(opts.sound.str),
				&char(opts.image.str), &char(opts.group.str), &char(opts.action_type_id.str),
				if opts.silent { 1 } else { 0 }, if opts.ongoing { 1 } else { 0 }, trigger_at,
				sched.interval_ms, if sched.repeats { 1 } else { 0 }, if sched.allow_while_idle {
					1
				} else {
					0
				})
		}
		return rc != 0
	} $else {
		_ = opts
		_ = resolved_id
		_ = sched
		_ = trigger_at
		return false
	}
}

fn native_cancel_pending(id string) bool {
	$if darwin || ios {
		return unsafe { C.vulpi_notif_apple_cancel_pending(&char(id.str)) } != 0
	} $else $if android {
		return unsafe { C.vulpi_notif_android_cancel_pending(&char(id.str)) } != 0
	} $else {
		_ = id
		return false
	}
}

fn native_remove_delivered(id string) bool {
	$if darwin || ios {
		return unsafe { C.vulpi_notif_apple_remove_delivered(&char(id.str)) } != 0
	} $else $if android {
		return unsafe { C.vulpi_notif_android_remove_delivered(&char(id.str)) } != 0
	} $else {
		_ = id
		return false
	}
}

fn native_create_channel(ch NotificationChannel) bool {
	$if android {
		return unsafe {
			C.vulpi_notif_android_create_channel(&char(ch.id.str), &char(ch.name.str),
				&char(ch.description.str), &char(ch.importance.str), &char(ch.sound.str),
				if ch.vibration { 1 } else { 0 }, if ch.lights { 1 } else { 0 })
		} != 0
	} $else {
		_ = ch
		return false
	}
}

fn native_remove_channel(id string) bool {
	$if android {
		return unsafe { C.vulpi_notif_android_remove_channel(&char(id.str)) } != 0
	} $else {
		_ = id
		return false
	}
}

fn native_register_action_types(types []ActionType) bool {
	encoded := json2.encode(types)
	$if darwin || ios {
		return unsafe { C.vulpi_notif_apple_register_categories(&char(encoded.str)) } != 0
	} $else $if android {
		return unsafe { C.vulpi_notif_android_register_action_types(&char(encoded.str)) } != 0
	} $else {
		_ = encoded
		return false
	}
}
