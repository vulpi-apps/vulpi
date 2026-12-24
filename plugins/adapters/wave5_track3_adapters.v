// Capability-gated IPC adapters for Wave 5 Track 3:
//   - Mobile NFC (`#278`): `nfc.is_available`, `nfc.scan`, `nfc.write`, `nfc.cancel`
//   - Rich Notifications (`#281`): `notification.send`, `notification.schedule`,
//     `notification.pending`, `notification.cancel`, `notification.cancel_all`,
//     `notification.active`, `notification.remove_active`, `notification.remove_all_active`,
//     `notification.create_channel`, `notification.list_channels`,
//     `notification.remove_channel`, `notification.register_action_types`
module adapters

import json2
import os
import vulpi.ipc
import vulpi.plugins.nfc
import vulpi.plugins.notification as notif_plugin

// command_nfc_is_available is the IPC command and capability name for checking NFC hardware availability.
pub const command_nfc_is_available = 'nfc.is_available'

// command_nfc_scan is the IPC command and capability name for scanning an NFC NDEF tag.
pub const command_nfc_scan = 'nfc.scan'

// command_nfc_write is the IPC command and capability name for writing NDEF records to an NFC tag.
pub const command_nfc_write = 'nfc.write'

// command_nfc_cancel is the IPC command and capability name for cancelling an active NFC session.
pub const command_nfc_cancel = 'nfc.cancel'

// command_notification_send is the IPC command and capability name for sending a rich notification.
pub const command_notification_send = 'notification.send'

// command_notification_schedule is the IPC command and capability name for scheduling a notification.
pub const command_notification_schedule = 'notification.schedule'

// command_notification_pending is the IPC command and capability name for listing pending scheduled notifications.
pub const command_notification_pending = 'notification.pending'

// command_notification_cancel is the IPC command and capability name for cancelling pending notifications by ID.
pub const command_notification_cancel = 'notification.cancel'

// command_notification_cancel_all is the IPC command and capability name for cancelling all pending notifications.
pub const command_notification_cancel_all = 'notification.cancel_all'

// command_notification_active is the IPC command and capability name for listing delivered/active notifications.
pub const command_notification_active = 'notification.active'

// command_notification_remove_active is the IPC command and capability name for removing delivered notifications by ID.
pub const command_notification_remove_active = 'notification.remove_active'

// command_notification_remove_all_active is the IPC command and capability name for removing all delivered notifications.
pub const command_notification_remove_all_active = 'notification.remove_all_active'

// command_notification_create_channel is the IPC command and capability name for creating an Android notification channel.
pub const command_notification_create_channel = 'notification.create_channel'

// command_notification_list_channels is the IPC command and capability name for listing notification channels.
pub const command_notification_list_channels = 'notification.list_channels'

// command_notification_remove_channel is the IPC command and capability name for deleting a notification channel.
pub const command_notification_remove_channel = 'notification.remove_channel'

// command_notification_register_action_types is the IPC command and capability name for registering notification action types with inline replies.
pub const command_notification_register_action_types = 'notification.register_action_types'

// set_notification_manager attaches a custom `notif_plugin.NotificationManager` to `a`.
pub fn (a Adapters) set_notification_manager(mgr &notif_plugin.NotificationManager) {
	mut st := a.state
	st.mu.lock()
	defer { st.mu.unlock() }
	st.notif_mgr = unsafe { mgr }
}

// notification_manager returns the active `notif_plugin.NotificationManager`, initializing it lazily.
pub fn (a Adapters) notification_manager() &notif_plugin.NotificationManager {
	mut st := a.state
	st.mu.lock()
	if isnil(st.notif_mgr) {
		state_dir := if a.store.root != '' {
			a.store.root
		} else if a.scoped.root != '' {
			os.join_path(a.scoped.root, 'notifications')
		} else {
			''
		}
		st.notif_mgr = notif_plugin.new_manager(state_dir)
	}
	mgr := st.notif_mgr
	st.mu.unlock()
	return mgr
}

// register_wave5_track3_adapters registers all 16 Wave 5 Track 3 IPC commands on `router`.
pub fn register_wave5_track3_adapters(mut router ipc.Router, a Adapters) {
	// NFC (#278)
	router.register(command_nfc_is_available, fn [a] (msg ipc.Message) !string {
		return a.handle_nfc_is_available(msg)!
	})
	router.register(command_nfc_scan, fn [a] (msg ipc.Message) !string {
		return a.handle_nfc_scan(msg)!
	})
	router.register(command_nfc_write, fn [a] (msg ipc.Message) !string {
		return a.handle_nfc_write(msg)!
	})
	router.register(command_nfc_cancel, fn [a] (msg ipc.Message) !string {
		return a.handle_nfc_cancel(msg)!
	})

	// Rich Notifications (#281)
	router.register(command_notification_send, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_send(msg)!
	})
	router.register(command_notification_schedule, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_schedule(msg)!
	})
	router.register(command_notification_pending, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_pending(msg)!
	})
	router.register(command_notification_cancel, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_cancel(msg)!
	})
	router.register(command_notification_cancel_all, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_cancel_all(msg)!
	})
	router.register(command_notification_active, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_active(msg)!
	})
	router.register(command_notification_remove_active, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_remove_active(msg)!
	})
	router.register(command_notification_remove_all_active, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_remove_all_active(msg)!
	})
	router.register(command_notification_create_channel, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_create_channel(msg)!
	})
	router.register(command_notification_list_channels, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_list_channels(msg)!
	})
	router.register(command_notification_remove_channel, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_remove_channel(msg)!
	})
	router.register(command_notification_register_action_types, fn [a] (msg ipc.Message) !string {
		return a.handle_notification_register_action_types(msg)!
	})
}

// --- NFC handlers (#278) ---

fn (a Adapters) handle_nfc_is_available(msg ipc.Message) !string {
	a.require_capability_msg(command_nfc_is_available, msg)!
	return json2.encode(nfc.is_available())
}

fn (a Adapters) handle_nfc_scan(msg ipc.Message) !string {
	a.require_capability_msg(command_nfc_scan, msg)!
	opts := nfc.parse_scan_options_json(msg.payload)!
	tag := nfc.scan(opts)!
	return json2.encode(tag)
}

fn (a Adapters) handle_nfc_write(msg ipc.Message) !string {
	a.require_capability_msg(command_nfc_write, msg)!
	opts := nfc.parse_write_options_json(msg.payload)!
	res := nfc.write(opts)!
	return json2.encode(res)
}

fn (a Adapters) handle_nfc_cancel(msg ipc.Message) !string {
	a.require_capability_msg(command_nfc_cancel, msg)!
	cancelled := nfc.cancel()!
	return json2.encode({
		'cancelled': cancelled
	})
}

// --- Rich Notification handlers (#281) ---

fn parse_rich_notification_options(payload string, caller string) !notif_plugin.RichNotificationOptions {
	obj := decode_json_object(payload, caller)!
	mut extra := map[string]string{}
	if ex_any := obj['extra'] {
		if ex_any is map[string]json2.Any {
			for k, v in ex_any.as_map() {
				extra[k] = v.str()
			}
		}
	}
	mut sched := ?notif_plugin.NotificationSchedule(none)
	if sc_any := obj['schedule'] {
		if sc_any is map[string]json2.Any {
			sm := sc_any.as_map()
			sched = notif_plugin.NotificationSchedule{
				at:               pick_json_i64(sm, ['at'], 0)
				interval_ms:      pick_json_i64(sm, ['interval_ms', 'intervalMs'], 0)
				every:            pick_json_string(sm, ['every'])
				repeats:          pick_json_bool(sm, ['repeats'], false)
				allow_while_idle: pick_json_bool(sm, ['allow_while_idle', 'allowWhileIdle'], false)
			}
		}
	}
	return notif_plugin.RichNotificationOptions{
		id:             pick_json_string(obj, ['id'])
		title:          pick_json_string(obj, ['title'])
		body:           pick_json_string(obj, ['body'])
		subtitle:       pick_json_string(obj, ['subtitle'])
		action_label:   pick_json_string(obj, ['action_label', 'actionLabel'])
		app_name:       pick_json_string(obj, ['app_name', 'appName'])
		channel_id:     pick_json_string(obj, ['channel_id', 'channelId'])
		sound:          pick_json_string(obj, ['sound'])
		image:          pick_json_string(obj, ['image'])
		attachments:    pick_json_string_array(obj, ['attachments'])
		group:          pick_json_string(obj, ['group'])
		silent:         pick_json_bool(obj, ['silent'], false)
		ongoing:        pick_json_bool(obj, ['ongoing'], false)
		auto_cancel:    pick_json_bool(obj, ['auto_cancel', 'autoCancel'], true)
		action_type_id: pick_json_string(obj, ['action_type_id', 'actionTypeId'])
		schedule:       sched
		extra:          extra
	}
}

fn parse_notification_ids(payload string, caller string) ![]string {
	trimmed := payload.trim_space()
	if trimmed == '' {
		return []string{}
	}
	if trimmed.starts_with('[') {
		arr := json2.decode[[]string](trimmed) or {
			return error('vulpi.plugins.adapters: invalid ${caller} ID array: ${err.msg()}')
		}
		return arr
	}
	obj := decode_json_object(trimmed, caller)!
	mut ids := pick_json_string_array(obj, ['ids'])
	if ids.len == 0 {
		single := pick_json_string(obj, ['id'])
		if single != '' {
			ids << single
		}
	}
	return ids
}

fn (a Adapters) handle_notification_send(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_send, msg)!
	opts := parse_rich_notification_options(msg.payload, command_notification_send)!
	mut mgr := a.notification_manager()
	res := mgr.send(opts)!
	return json2.encode(res)
}

fn (a Adapters) handle_notification_schedule(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_schedule, msg)!
	opts := parse_rich_notification_options(msg.payload, command_notification_schedule)!
	mut mgr := a.notification_manager()
	res := mgr.schedule(opts)!
	return json2.encode(res)
}

fn (a Adapters) handle_notification_pending(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_pending, msg)!
	mut mgr := a.notification_manager()
	return json2.encode(mgr.list_pending())
}

fn (a Adapters) handle_notification_cancel(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_cancel, msg)!
	ids := parse_notification_ids(msg.payload, command_notification_cancel)!
	mut mgr := a.notification_manager()
	cancelled := mgr.cancel(ids)
	return json2.encode({
		'cancelled': cancelled
	})
}

fn (a Adapters) handle_notification_cancel_all(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_cancel_all, msg)!
	mut mgr := a.notification_manager()
	cancelled := mgr.cancel_all()
	return json2.encode({
		'cancelled': cancelled
	})
}

fn (a Adapters) handle_notification_active(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_active, msg)!
	mut mgr := a.notification_manager()
	return json2.encode(mgr.list_delivered())
}

fn (a Adapters) handle_notification_remove_active(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_remove_active, msg)!
	ids := parse_notification_ids(msg.payload, command_notification_remove_active)!
	mut mgr := a.notification_manager()
	removed := mgr.remove_delivered(ids)
	return json2.encode({
		'removed': removed
	})
}

fn (a Adapters) handle_notification_remove_all_active(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_remove_all_active, msg)!
	mut mgr := a.notification_manager()
	removed := mgr.remove_all_delivered()
	return json2.encode({
		'removed': removed
	})
}

fn (a Adapters) handle_notification_create_channel(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_create_channel, msg)!
	obj := decode_json_object(msg.payload, command_notification_create_channel)!
	ch := notif_plugin.NotificationChannel{
		id:          pick_json_string(obj, ['id'])
		name:        pick_json_string(obj, ['name'])
		description: pick_json_string(obj, ['description'])
		importance:  pick_json_string(obj, ['importance'])
		sound:       pick_json_string(obj, ['sound'])
		vibration:   pick_json_bool(obj, ['vibration'], true)
		lights:      pick_json_bool(obj, ['lights'], false)
		light_color: pick_json_string(obj, ['light_color', 'lightColor'])
		visibility:  pick_json_int(obj, ['visibility'], 0)
	}
	mut mgr := a.notification_manager()
	created := mgr.create_channel(ch)!
	return json2.encode(created)
}

fn (a Adapters) handle_notification_list_channels(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_list_channels, msg)!
	mut mgr := a.notification_manager()
	return json2.encode(mgr.list_channels())
}

fn (a Adapters) handle_notification_remove_channel(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_remove_channel, msg)!
	trimmed := msg.payload.trim_space()
	id := if trimmed.starts_with('{') {
		obj := decode_json_object(trimmed, command_notification_remove_channel)!
		pick_json_string(obj, ['id', 'channel_id', 'channelId'])
	} else {
		trimmed
	}
	mut mgr := a.notification_manager()
	removed := mgr.remove_channel(id)!
	return json2.encode({
		'removed': removed
	})
}

fn (a Adapters) handle_notification_register_action_types(msg ipc.Message) !string {
	a.require_capability_msg(command_notification_register_action_types, msg)!
	trimmed := msg.payload.trim_space()
	val := json2.decode[json2.Any](trimmed) or {
		return error('vulpi.plugins.adapters: invalid notification.register_action_types JSON: ${err.msg()}')
	}
	mut raw_types := []json2.Any{}
	if val is []json2.Any {
		raw_types = val.as_array()
	} else if val is map[string]json2.Any {
		m := val.as_map()
		if t_any := m['types'] {
			if t_any is []json2.Any {
				raw_types = t_any.as_array()
			}
		} else if t_any := m['action_types'] {
			if t_any is []json2.Any {
				raw_types = t_any.as_array()
			}
		}
	} else {
		return error('vulpi.plugins.adapters: notification.register_action_types expects an array or {types: [...]}')
	}
	mut parsed := []notif_plugin.ActionType{}
	for item in raw_types {
		if item !is map[string]json2.Any {
			return error('vulpi.plugins.adapters: each action type must be an object')
		}
		im := item.as_map()
		mut actions := []notif_plugin.NotificationAction{}
		if acts_any := im['actions'] {
			if acts_any is []json2.Any {
				for aitem in acts_any.as_array() {
					if aitem !is map[string]json2.Any {
						continue
					}
					am := aitem.as_map()
					actions << notif_plugin.NotificationAction{
						id:                 pick_json_string(am, ['id'])
						title:              pick_json_string(am, ['title'])
						input:              pick_json_bool(am, ['input'], false)
						input_button_title: pick_json_string(am, ['input_button_title',
							'inputButtonTitle'])
						input_placeholder:  pick_json_string(am, ['input_placeholder',
							'inputPlaceholder'])
						foreground:         pick_json_bool(am, ['foreground'], true)
						destructive:        pick_json_bool(am, ['destructive'], false)
					}
				}
			}
		}
		parsed << notif_plugin.ActionType{
			id:      pick_json_string(im, ['id'])
			actions: actions
		}
	}
	mut mgr := a.notification_manager()
	registered := mgr.register_action_types(parsed)!
	return json2.encode(registered)
}

// wave5_track3_command_specs returns canonical `ipc.CommandSpec` descriptors
// for all 16 Wave 5 Track 3 commands (NFC + rich notifications).
pub fn wave5_track3_command_specs() []ipc.CommandSpec {
	return [
		// NFC (#278)
		ipc.CommandSpec{
			command:        command_nfc_is_available
			description:    'Query NFC reader/writer hardware availability and enabled state.'
			capability:     command_nfc_is_available
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'available', kind: .bool_type },
				ipc.FieldSpec{ name: 'enabled', kind: .bool_type },
				ipc.FieldSpec{ name: 'status', kind: .string_type },
				ipc.FieldSpec{ name: 'supports_read', kind: .bool_type },
				ipc.FieldSpec{ name: 'supports_write', kind: .bool_type },
				ipc.FieldSpec{ name: 'reason', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_nfc_scan
			description:    'Scan a nearby NFC tag and decode NDEF records.'
			capability:     command_nfc_scan
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'alert_message', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'keep_session_open', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'kind', kind: .string_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'tech_list', kind: .array_type },
				ipc.FieldSpec{ name: 'writable', kind: .bool_type },
				ipc.FieldSpec{ name: 'max_size', kind: .int_type },
				ipc.FieldSpec{ name: 'records', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        command_nfc_write
			description:    'Encode and write NDEF text, URI, or MIME records to an NFC tag.'
			capability:     command_nfc_write
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'records', kind: .array_type },
				ipc.FieldSpec{ name: 'timeout_ms', kind: .int_type, required: false },
				ipc.FieldSpec{ name: 'alert_message', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'make_read_only', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'written', kind: .bool_type },
				ipc.FieldSpec{ name: 'bytes_written', kind: .int_type },
				ipc.FieldSpec{ name: 'tag_id', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_nfc_cancel
			description:    'Cancel an active mobile NFC scan or write session.'
			capability:     command_nfc_cancel
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .bool_type },
			]
		},
		// Rich Notifications (#281)
		ipc.CommandSpec{
			command:        command_notification_send
			description:    'Send an immediate or scheduled rich notification with sound, image, group, silent, ongoing, channel, and unsupported-field reporting.'
			capability:     command_notification_send
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
				ipc.FieldSpec{ name: 'body', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'subtitle', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'channel_id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'sound', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'image', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'group', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'silent', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'ongoing', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'action_type_id', kind: .string_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'scheduled', kind: .bool_type },
				ipc.FieldSpec{ name: 'trigger_at', kind: .int_type },
				ipc.FieldSpec{ name: 'os_scheduled', kind: .bool_type },
				ipc.FieldSpec{ name: 'unsupported_fields', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_schedule
			description:    'Schedule a notification at a timestamp, interval, or repeating calendar cadence.'
			capability:     command_notification_schedule
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'title', kind: .string_type },
				ipc.FieldSpec{ name: 'body', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'schedule', kind: .object_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'state', kind: .string_type },
				ipc.FieldSpec{ name: 'scheduled', kind: .bool_type },
				ipc.FieldSpec{ name: 'trigger_at', kind: .int_type },
				ipc.FieldSpec{ name: 'os_scheduled', kind: .bool_type },
				ipc.FieldSpec{ name: 'unsupported_fields', kind: .array_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_pending
			description:    'List pending scheduled notifications.'
			capability:     command_notification_pending
			payload_format: 'empty'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_notification_cancel
			description:    'Cancel pending scheduled notifications by ID.'
			capability:     command_notification_cancel
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'ids', kind: .array_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_cancel_all
			description:    'Cancel all pending scheduled notifications.'
			capability:     command_notification_cancel_all
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'cancelled', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_active
			description:    'List delivered/active notifications.'
			capability:     command_notification_active
			payload_format: 'empty'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_notification_remove_active
			description:    'Remove delivered notifications by ID.'
			capability:     command_notification_remove_active
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'ids', kind: .array_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'removed', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_remove_all_active
			description:    'Remove all delivered notifications.'
			capability:     command_notification_remove_all_active
			payload_format: 'empty'
			output_fields:  [
				ipc.FieldSpec{ name: 'removed', kind: .int_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_create_channel
			description:    'Create or update an Android notification channel with importance, sound, and vibration.'
			capability:     command_notification_create_channel
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'description', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'importance', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'sound', kind: .string_type, required: false },
				ipc.FieldSpec{ name: 'vibration', kind: .bool_type, required: false },
				ipc.FieldSpec{ name: 'lights', kind: .bool_type, required: false },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
				ipc.FieldSpec{ name: 'name', kind: .string_type },
				ipc.FieldSpec{ name: 'importance', kind: .string_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_list_channels
			description:    'List registered notification channels.'
			capability:     command_notification_list_channels
			payload_format: 'empty'
			output_kind:    .array_type
		},
		ipc.CommandSpec{
			command:        command_notification_remove_channel
			description:    'Remove a notification channel by ID.'
			capability:     command_notification_remove_channel
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'id', kind: .string_type },
			]
			output_fields:  [
				ipc.FieldSpec{ name: 'removed', kind: .bool_type },
			]
		},
		ipc.CommandSpec{
			command:        command_notification_register_action_types
			description:    'Register notification action categories supporting buttons and inline text replies.'
			capability:     command_notification_register_action_types
			payload_format: 'json'
			input_fields:   [
				ipc.FieldSpec{ name: 'types', kind: .array_type },
			]
			output_kind:    .array_type
		},
	]
}
