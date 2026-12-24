// Module vulpi.plugins.notification provides rich local notifications with
// scheduling (at timestamp, interval, repeating), Android channels with
// importance, custom sounds, images/attachments, grouping, ongoing and silent
// flags, action types with inline text replies, pending/delivered management,
// and explicit unsupported-field reporting across desktop and mobile hosts.
module notification

import json2
import os
import sync
import time

// min_repeating_interval_ms enforces the minimum OS-safe repeating trigger interval (60s).
pub const min_repeating_interval_ms = i64(60_000)

// max_title_bytes bounds notification titles.
pub const max_title_bytes = 256

// max_body_bytes bounds notification bodies.
pub const max_body_bytes = 4096

// NotificationSchedule describes when a scheduled notification should fire.
pub struct NotificationSchedule {
pub:
	// at is a Unix epoch timestamp in milliseconds for one-shot delivery.
	at i64
	// interval_ms schedules delivery after `interval_ms` milliseconds (and repeats when `repeats` is true).
	interval_ms i64
	// every selects a calendar cadence (`minute`, `hour`, `day`, `week`, `month`, `year`).
	every string
	// repeats triggers recurring notifications when true.
	repeats bool
	// allow_while_idle requests Android AlarmManager wake-up during Doze mode.
	allow_while_idle bool
}

// NotificationAction describes an interactive button or inline text reply action.
pub struct NotificationAction {
pub:
	// id is the unique action identifier returned on activation or reply.
	id string
	// title is the user-visible button label.
	title string
	// input enables inline text reply input when true.
	input bool
	// input_button_title overrides the inline reply submit button label.
	input_button_title string
	// input_placeholder sets placeholder text inside the inline reply input field.
	input_placeholder string
	// foreground brings the application to foreground when activated (default true).
	foreground bool = true
	// destructive styles the action as destructive where supported (macOS/iOS).
	destructive bool
}

// ActionType defines a reusable notification action category (buttons and/or inline reply).
pub struct ActionType {
pub:
	// id is the category identifier referenced by `RichNotificationOptions.action_type_id`.
	id string
	// actions lists the interactive buttons and reply inputs attached to this category.
	actions []NotificationAction
}

// NotificationChannel describes an Android notification channel and its importance level.
pub struct NotificationChannel {
pub:
	// id is the unique channel identifier.
	id string
	// name is the user-visible channel name shown in Android system settings.
	name string
	// description is the user-visible channel description.
	description string
	// importance is `none`, `min`, `low`, `default`, `high`, or `max`.
	importance string = 'default'
	// sound optionally specifies a channel sound name or resource URI.
	sound string
	// vibration enables vibration on this channel (default true).
	vibration bool = true
	// lights enables LED notification lights where supported.
	lights bool
	// light_color optionally specifies a hex LED color (`#RRGGBB`).
	light_color string
	// visibility controls lock-screen visibility (-1=secret, 0=private, 1=public).
	visibility int
}

// RichNotificationOptions configures an immediate or scheduled rich notification.
pub struct RichNotificationOptions {
pub:
	// id is an optional stable identifier (auto-generated when empty).
	id string
	// title is the visible notification heading (non-empty, NUL-free).
	title string
	// body is the visible notification message (NUL-free).
	body string
	// subtitle is an optional secondary heading (macOS/iOS).
	subtitle string
	// action_label is an optional single primary action button label.
	action_label string
	// app_name optionally overrides the reported application name.
	app_name string
	// channel_id optionally selects an Android NotificationChannel.
	channel_id string
	// sound optionally specifies a sound name (`default`, freedesktop name, or audio file path).
	sound string
	// image optionally specifies a local image file path rendered as attachment or big picture.
	image string
	// attachments optionally lists additional local media attachment file paths.
	attachments []string
	// group optionally specifies a thread/group identifier to group related notifications.
	group string
	// silent suppresses sound and vibration when true.
	silent bool
	// ongoing marks the notification as persistent/resident where supported (Linux/Android).
	ongoing bool
	// auto_cancel dismisses the notification when tapped (default true).
	auto_cancel bool = true
	// action_type_id optionally references a registered `ActionType.id`.
	action_type_id string
	// schedule optionally defers or repeats delivery via OS or local scheduling.
	schedule ?NotificationSchedule
	// extra optionally attaches custom string metadata forwarded on activation/reply.
	extra map[string]string
}

// NotificationDeliveryResult reports the submission/scheduling status and any
// fields unsupported on the active platform (never silently dropped).
pub struct NotificationDeliveryResult {
pub:
	// id is the resolved notification identifier.
	id string
	// state is `submitted`, `scheduled`, `pending`, or `failed`.
	state string
	// scheduled is true when the notification was scheduled for future delivery.
	scheduled bool
	// trigger_at is the resolved Unix epoch trigger time in milliseconds (0 for immediate).
	trigger_at i64
	// os_scheduled is true when backed by an OS scheduler that survives app exit.
	os_scheduled bool
	// unsupported_fields lists requested option fields not supported on the active OS.
	unsupported_fields []string
	// warnings lists non-fatal diagnostic notices (for example fallback scheduling).
	warnings []string
	// error contains the failure reason when `state == 'failed'`.
	error string
}

// PendingNotification describes a scheduled notification awaiting delivery.
pub struct PendingNotification {
pub:
	// id is the notification identifier.
	id string
	// title is the scheduled notification heading.
	title string
	// body is the scheduled notification message.
	body string
	// channel_id is the configured Android channel identifier, if any.
	channel_id string
	// group is the configured group/thread identifier, if any.
	group string
	// schedule is the normalized schedule specification.
	schedule NotificationSchedule
	// trigger_at is the next scheduled Unix epoch delivery time in milliseconds.
	trigger_at i64
	// os_scheduled is true when persisted in the OS scheduler.
	os_scheduled bool
}

// DeliveredNotification describes an active/delivered notification tracked by the manager or OS.
pub struct DeliveredNotification {
pub:
	// id is the notification identifier.
	id string
	// title is the notification heading.
	title string
	// body is the notification message.
	body string
	// channel_id is the Android channel identifier, if any.
	channel_id string
	// group is the group/thread identifier, if any.
	group string
	// delivered_at is the Unix epoch delivery timestamp in milliseconds.
	delivered_at i64
}

// NotificationReplyEvent describes a user inline text reply submitted from a notification.
pub struct NotificationReplyEvent {
pub:
	// id is the notification identifier.
	id string
	// action_id is the invoked reply action identifier.
	action_id string
	// input_value is the UTF-8 text entered by the user.
	input_value string
}

// ReplyCallback receives inline notification reply events.
pub type ReplyCallback = fn (ev NotificationReplyEvent)

// DeliverFn delivers an immediate rich notification via a host or mock backend.
pub type DeliverFn = fn (opts RichNotificationOptions, resolved_id string) !string

// DismissFn retracts a delivered notification by ID via a host or mock backend.
pub type DismissFn = fn (id string) bool

// ScheduleOsFn schedules a notification with an OS-persistent scheduler.
// Returns `true` when OS-level scheduling succeeded (survives app close).
pub type ScheduleOsFn = fn (opts RichNotificationOptions, resolved_id string, trigger_at i64) !bool

// CancelOsFn cancels a pending OS-scheduled notification by ID.
pub type CancelOsFn = fn (id string) bool

// ChannelOsFn creates/updates an OS notification channel.
pub type ChannelOsFn = fn (ch NotificationChannel) !bool

// RemoveChannelOsFn deletes an OS notification channel by ID.
pub type RemoveChannelOsFn = fn (id string) bool

// ActionTypesOsFn registers OS notification action categories.
pub type ActionTypesOsFn = fn (types []ActionType) !bool

// InvalidNotificationError is returned when notification options, schedules, channels, or actions are invalid.
pub struct InvalidNotificationError {
	Error
pub:
	// message describes the validation failure.
	message string
}

// msg returns the InvalidNotificationError message.
pub fn (e InvalidNotificationError) msg() string {
	return e.message
}

struct PersistedNotificationState {
	pending      []PendingNotification
	delivered    []DeliveredNotification
	channels     []NotificationChannel
	action_types []ActionType
}

// NotificationManager coordinates rich notification delivery, OS-persistent
// scheduling, Android channels, action types with inline replies, and
// pending/delivered tracking with optional JSON state persistence.
@[heap]
pub struct NotificationManager {
mut:
	mu              &sync.Mutex = sync.new_mutex()
	platform        string
	state_path      string
	next_seq        u64 = 1
	pending         map[string]PendingNotification
	delivered       map[string]DeliveredNotification
	channels        map[string]NotificationChannel
	action_types    map[string]ActionType
	reply_cbs       []ReplyCallback
	deliver_fn      ?DeliverFn
	dismiss_fn      ?DismissFn
	schedule_os_fn  ?ScheduleOsFn
	cancel_os_fn    ?CancelOsFn
	channel_os_fn   ?ChannelOsFn
	remove_ch_os_fn ?RemoveChannelOsFn
	action_os_fn    ?ActionTypesOsFn
}

// current_platform returns the active platform identifier (`linux`, `macos`, `windows`, `android`, `ios`).
pub fn current_platform() string {
	$if android {
		return 'android'
	} $else $if ios {
		return 'ios'
	} $else $if macos {
		return 'macos'
	} $else $if windows {
		return 'windows'
	} $else $if linux {
		return 'linux'
	} $else {
		return 'unknown'
	}
}

// platform_supports_os_scheduling reports whether `platform` has OS-level
// scheduled notification persistence that fires after the application exits.
pub fn platform_supports_os_scheduling(platform string) bool {
	return platform.trim_space().to_lower() in ['macos', 'darwin', 'ios', 'android']
}

// new_manager creates a `NotificationManager`. When `state_dir` is non-empty,
// pending schedules, channels, action types, and delivered records are persisted
// to `<state_dir>/notifications_state.json`.
pub fn new_manager(state_dir string) &NotificationManager {
	state_path := if state_dir.trim_space() != '' {
		os.join_path(state_dir.trim_space(), 'notifications_state.json')
	} else {
		''
	}
	mut mgr := &NotificationManager{
		mu:         sync.new_mutex()
		platform:   current_platform()
		state_path: state_path
	}
	mgr.load_persisted_state()
	return mgr
}

// set_platform_for_test overrides the detected platform for deterministic unit tests.
pub fn (mut m NotificationManager) set_platform_for_test(platform string) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.platform = platform.trim_space().to_lower()
}

// set_delivery_hooks installs host or mock callbacks for immediate delivery and dismissal.
pub fn (mut m NotificationManager) set_delivery_hooks(deliver_fn ?DeliverFn, dismiss_fn ?DismissFn) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.deliver_fn = deliver_fn
	m.dismiss_fn = dismiss_fn
}

// set_os_hooks installs mock or host callbacks for OS scheduling, channels, and action types.
pub fn (mut m NotificationManager) set_os_hooks(schedule_fn ?ScheduleOsFn, cancel_fn ?CancelOsFn, channel_fn ?ChannelOsFn, remove_ch_fn ?RemoveChannelOsFn, action_fn ?ActionTypesOsFn) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.schedule_os_fn = schedule_fn
	m.cancel_os_fn = cancel_fn
	m.channel_os_fn = channel_fn
	m.remove_ch_os_fn = remove_ch_fn
	m.action_os_fn = action_fn
}

// on_reply registers a callback invoked when an inline reply arrives.
pub fn (mut m NotificationManager) on_reply(cb ReplyCallback) {
	if cb == unsafe { nil } {
		return
	}
	m.mu.lock()
	defer { m.mu.unlock() }
	m.reply_cbs << cb
}

// dispatch_reply delivers a `NotificationReplyEvent` to all registered listeners.
pub fn (mut m NotificationManager) dispatch_reply(ev NotificationReplyEvent) {
	m.mu.lock()
	cbs := m.reply_cbs.clone()
	m.mu.unlock()
	for cb in cbs {
		if cb != unsafe { nil } {
			cb(ev)
		}
	}
}

// validate_channel validates a `NotificationChannel` definition.
pub fn validate_channel(ch NotificationChannel) !NotificationChannel {
	id := ch.id.trim_space()
	name := ch.name.trim_space()
	if id == '' || id.contains('\0') || id.len > 128 {
		return InvalidNotificationError{
			message: 'notification: channel id must be non-empty, NUL-free, and <= 128 bytes'
		}
	}
	if name == '' || name.contains('\0') || name.len > 128 {
		return InvalidNotificationError{
			message: 'notification: channel name must be non-empty, NUL-free, and <= 128 bytes'
		}
	}
	if ch.description.contains('\0') || ch.description.len > 512 {
		return InvalidNotificationError{
			message: 'notification: channel description contains NUL or exceeds 512 bytes'
		}
	}
	imp := if ch.importance.trim_space() != '' {
		ch.importance.trim_space().to_lower()
	} else {
		'default'
	}
	if imp !in ['none', 'min', 'low', 'default', 'high', 'max'] {
		return InvalidNotificationError{
			message: 'notification: invalid channel importance "${imp}" (want none, min, low, default, high, or max)'
		}
	}
	if ch.sound.contains('\0') || ch.sound.len > 256 || ch.light_color.contains('\0')
		|| ch.light_color.len > 16 {
		return InvalidNotificationError{
			message: 'notification: invalid channel sound or light_color'
		}
	}
	return NotificationChannel{
		id:          id
		name:        name
		description: ch.description.trim_space()
		importance:  imp
		sound:       ch.sound.trim_space()
		vibration:   ch.vibration
		lights:      ch.lights
		light_color: ch.light_color.trim_space()
		visibility:  ch.visibility
	}
}

// validate_action_type validates an `ActionType` and its interactive actions.
pub fn validate_action_type(at ActionType) !ActionType {
	id := at.id.trim_space()
	if id == '' || id.contains('\0') || id.len > 128 {
		return InvalidNotificationError{
			message: 'notification: action type id must be non-empty, NUL-free, and <= 128 bytes'
		}
	}
	if at.actions.len == 0 {
		return InvalidNotificationError{
			message: 'notification: action type "${id}" must define at least one action'
		}
	}
	mut clean_actions := []NotificationAction{cap: at.actions.len}
	for act in at.actions {
		aid := act.id.trim_space()
		atitle := act.title.trim_space()
		if aid == '' || aid.contains('\0') || aid.len > 128 {
			return InvalidNotificationError{
				message: 'notification: action id must be non-empty, NUL-free, and <= 128 bytes'
			}
		}
		if atitle == '' || atitle.contains('\0') || atitle.len > 128 {
			return InvalidNotificationError{
				message: 'notification: action title must be non-empty, NUL-free, and <= 128 bytes'
			}
		}
		if act.input_button_title.contains('\0') || act.input_placeholder.contains('\0') {
			return InvalidNotificationError{
				message: 'notification: action input metadata contains NUL byte'
			}
		}
		clean_actions << NotificationAction{
			id:                 aid
			title:              atitle
			input:              act.input
			input_button_title: if act.input_button_title.trim_space() != '' {
				act.input_button_title.trim_space()
			} else if act.input {
				'Send'
			} else {
				''
			}
			input_placeholder:  act.input_placeholder.trim_space()
			foreground:         act.foreground
			destructive:        act.destructive
		}
	}
	return ActionType{
		id:      id
		actions: clean_actions
	}
}

// validate_schedule validates a `NotificationSchedule` and resolves its next trigger timestamp (epoch ms).
pub fn validate_schedule(s NotificationSchedule, now_ms i64) !(NotificationSchedule, i64) {
	every := s.every.trim_space().to_lower()
	if every != '' && every !in ['minute', 'hour', 'day', 'week', 'month', 'year'] {
		return InvalidNotificationError{
			message: 'notification: invalid schedule "every" cadence "${every}" (want minute, hour, day, week, month, or year)'
		}
	}
	if s.at <= 0 && s.interval_ms <= 0 && every == '' {
		return InvalidNotificationError{
			message: 'notification: schedule requires at, interval_ms, or every'
		}
	}
	if s.interval_ms < 0 {
		return InvalidNotificationError{
			message: 'notification: schedule interval_ms must be non-negative'
		}
	}
	if s.repeats && s.interval_ms > 0 && s.interval_ms < min_repeating_interval_ms {
		return InvalidNotificationError{
			message: 'notification: repeating interval_ms must be at least ${min_repeating_interval_ms} ms'
		}
	}
	mut trigger_at := s.at
	if trigger_at <= 0 {
		if s.interval_ms > 0 {
			trigger_at = now_ms + s.interval_ms
		} else {
			step := cadence_interval_ms(every)
			trigger_at = now_ms + step
		}
	}
	repeats := s.repeats || every != ''
	return NotificationSchedule{
		at:               s.at
		interval_ms:      if s.interval_ms > 0 {
			s.interval_ms
		} else if every != '' {
			cadence_interval_ms(every)
		} else {
			0
		}
		every:            every
		repeats:          repeats
		allow_while_idle: s.allow_while_idle
	}, trigger_at
}

fn cadence_interval_ms(every string) i64 {
	return match every {
		'minute' { i64(60_000) }
		'hour' { i64(3_600_000) }
		'day' { i64(86_400_000) }
		'week' { i64(604_800_000) }
		'month' { i64(2_592_000_000) }
		'year' { i64(31_536_000_000) }
		else { i64(60_000) }
	}
}

// validate_options validates `RichNotificationOptions`.
pub fn validate_options(opts RichNotificationOptions) ! {
	if opts.title.trim_space() == '' || opts.title.contains('\0') || opts.title.len > max_title_bytes * 4 {
		return InvalidNotificationError{
			message: 'notification: title must be non-empty and NUL-free'
		}
	}
	if opts.body.contains('\0') || opts.id.contains('\0') || opts.id.len > 255
		|| opts.subtitle.contains('\0') || opts.subtitle.len > 256
		|| opts.action_label.contains('\0') || opts.action_label.len > 128
		|| opts.app_name.contains('\0') || opts.app_name.len > 127
		|| opts.channel_id.contains('\0') || opts.channel_id.len > 128
		|| opts.sound.contains('\0') || opts.sound.len > 512
		|| opts.image.contains('\0') || opts.image.len > 1024
		|| opts.group.contains('\0') || opts.group.len > 255
		|| opts.action_type_id.contains('\0') || opts.action_type_id.len > 128 {
		return InvalidNotificationError{
			message: 'notification: option contains NUL byte or exceeds length limit'
		}
	}
	for att in opts.attachments {
		if att.contains('\0') || att.len > 1024 {
			return InvalidNotificationError{
				message: 'notification: attachment path contains NUL or exceeds length limit'
			}
		}
	}
}

// unsupported_fields_for_platform reports every requested field in `opts` that
// is not supported by the native notification service on `platform`.
pub fn unsupported_fields_for_platform(opts RichNotificationOptions, platform string) []string {
	plat := platform.trim_space().to_lower()
	mut unsup := []string{}
	match plat {
		'linux' {
			if opts.channel_id.trim_space() != '' {
				unsup << 'channel_id'
			}
			if opts.subtitle.trim_space() != '' {
				unsup << 'subtitle'
			}
			if opts.attachments.len > 0 {
				unsup << 'attachments'
			}
			if opts.action_type_id.trim_space() != '' {
				unsup << 'action_type_id'
			}
			if opts.schedule != none {
				unsup << 'os_scheduling'
			}
		}
		'macos', 'darwin' {
			if opts.channel_id.trim_space() != '' {
				unsup << 'channel_id'
			}
			if opts.ongoing {
				unsup << 'ongoing'
			}
		}
		'windows' {
			if opts.channel_id.trim_space() != '' {
				unsup << 'channel_id'
			}
			if opts.subtitle.trim_space() != '' {
				unsup << 'subtitle'
			}
			if opts.group.trim_space() != '' {
				unsup << 'group'
			}
			if opts.ongoing {
				unsup << 'ongoing'
			}
			if opts.attachments.len > 0 {
				unsup << 'attachments'
			}
			if opts.action_type_id.trim_space() != '' {
				unsup << 'action_type_id'
			}
			if opts.schedule != none {
				unsup << 'os_scheduling'
			}
		}
		'ios' {
			if opts.channel_id.trim_space() != '' {
				unsup << 'channel_id'
			}
			if opts.ongoing {
				unsup << 'ongoing'
			}
		}
		'android' {
			if opts.subtitle.trim_space() != '' {
				unsup << 'subtitle'
			}
			if opts.attachments.len > 0 {
				unsup << 'attachments'
			}
		}
		else {
			if opts.sound.trim_space() != '' {
				unsup << 'sound'
			}
			if opts.image.trim_space() != '' {
				unsup << 'image'
			}
			if opts.attachments.len > 0 {
				unsup << 'attachments'
			}
			if opts.group.trim_space() != '' {
				unsup << 'group'
			}
			if opts.silent {
				unsup << 'silent'
			}
			if opts.ongoing {
				unsup << 'ongoing'
			}
			if opts.channel_id.trim_space() != '' {
				unsup << 'channel_id'
			}
			if opts.subtitle.trim_space() != '' {
				unsup << 'subtitle'
			}
			if opts.action_type_id.trim_space() != '' {
				unsup << 'action_type_id'
			}
			if opts.schedule != none {
				unsup << 'os_scheduling'
			}
		}
	}
	return unsup
}

fn (mut m NotificationManager) resolve_id_locked(requested string) string {
	trimmed := requested.trim_space()
	if trimmed != '' {
		return trimmed
	}
	seq := m.next_seq
	m.next_seq++
	return 'notif-${seq}'
}

// send submits an immediate notification, or schedules it when `opts.schedule` is set.
// Unsupported fields on the active platform are always reported in `unsupported_fields`.
pub fn (mut m NotificationManager) send(opts RichNotificationOptions) !NotificationDeliveryResult {
	if opts.schedule != none {
		return m.schedule(opts)
	}
	validate_options(opts)!
	m.mu.lock()
	plat := m.platform
	resolved_id := m.resolve_id_locked(opts.id)
	deliver_hook := m.deliver_fn
	m.mu.unlock()

	unsup := unsupported_fields_for_platform(opts, plat)
	mut warnings := []string{}
	if unsup.len > 0 {
		warnings << 'unsupported notification fields on ${plat}: ${unsup.join(', ')}'
	}

	mut state := 'submitted'
	mut err_msg := ''
	if f := deliver_hook {
		res_state := f(opts, resolved_id) or {
			return NotificationDeliveryResult{
				id:                 resolved_id
				state:              'failed'
				unsupported_fields: unsup
				warnings:           warnings
				error:              err.msg()
			}
		}
		if res_state != '' {
			state = res_state
		}
	}

	m.mu.lock()
	m.delivered[resolved_id] = DeliveredNotification{
		id:           resolved_id
		title:        opts.title
		body:         opts.body
		channel_id:   opts.channel_id.trim_space()
		group:        opts.group.trim_space()
		delivered_at: time.now().unix_milli()
	}
	m.persist_state_locked()
	m.mu.unlock()

	return NotificationDeliveryResult{
		id:                 resolved_id
		state:              state
		scheduled:          false
		trigger_at:         0
		os_scheduled:       false
		unsupported_fields: unsup
		warnings:           warnings
		error:              err_msg
	}
}

// schedule schedules a notification for future or repeating delivery.
// On macOS, iOS, and Android, uses OS-level scheduling so notifications fire
// even after the application exits; on Linux and Windows, records the pending
// schedule and reports `'os_scheduling'` in `unsupported_fields`.
pub fn (mut m NotificationManager) schedule(opts RichNotificationOptions) !NotificationDeliveryResult {
	validate_options(opts)!
	raw_sched := opts.schedule or {
		return InvalidNotificationError{
			message: 'notification: schedule requires a schedule configuration'
		}
	}
	now_ms := time.now().unix_milli()
	clean_sched, trigger_at := validate_schedule(raw_sched, now_ms)!

	m.mu.lock()
	plat := m.platform
	resolved_id := m.resolve_id_locked(opts.id)
	sched_hook := m.schedule_os_fn
	m.mu.unlock()

	unsup := unsupported_fields_for_platform(opts, plat)
	mut warnings := []string{}
	if unsup.len > 0 {
		warnings << 'unsupported notification fields on ${plat}: ${unsup.join(', ')}'
	}

	mut os_scheduled := false
	if f := sched_hook {
		os_scheduled = f(opts, resolved_id, trigger_at)!
	} else if platform_supports_os_scheduling(plat) {
		os_scheduled = native_schedule_notification(opts, resolved_id, clean_sched, trigger_at)
	}
	if !os_scheduled && platform_supports_os_scheduling(plat) {
		warnings << 'OS scheduler unavailable in current host environment; stored in pending registry'
	}

	pending_entry := PendingNotification{
		id:           resolved_id
		title:        opts.title
		body:         opts.body
		channel_id:   opts.channel_id.trim_space()
		group:        opts.group.trim_space()
		schedule:     clean_sched
		trigger_at:   trigger_at
		os_scheduled: os_scheduled
	}
	m.mu.lock()
	m.pending[resolved_id] = pending_entry
	m.persist_state_locked()
	m.mu.unlock()

	return NotificationDeliveryResult{
		id:                 resolved_id
		state:              'scheduled'
		scheduled:          true
		trigger_at:         trigger_at
		os_scheduled:       os_scheduled
		unsupported_fields: unsup
		warnings:           warnings
	}
}

// list_pending returns all currently pending scheduled notifications sorted by trigger time.
pub fn (mut m NotificationManager) list_pending() []PendingNotification {
	m.mu.lock()
	mut out := []PendingNotification{cap: m.pending.len}
	for _, p in m.pending {
		out << p
	}
	m.mu.unlock()
	out.sort(a.trigger_at < b.trigger_at)
	return out
}

// cancel cancels pending notifications matching `ids` and returns the count cancelled.
pub fn (mut m NotificationManager) cancel(ids []string) int {
	m.mu.lock()
	cancel_hook := m.cancel_os_fn
	mut removed := 0
	for raw_id in ids {
		id := raw_id.trim_space()
		if id == '' {
			continue
		}
		if id in m.pending {
			m.pending.delete(id)
			removed++
		}
		if f := cancel_hook {
			_ = f(id)
		} else {
			_ = native_cancel_pending(id)
		}
	}
	if removed > 0 {
		m.persist_state_locked()
	}
	m.mu.unlock()
	return removed
}

// cancel_all cancels every pending scheduled notification and returns the count cancelled.
pub fn (mut m NotificationManager) cancel_all() int {
	m.mu.lock()
	ids := m.pending.keys()
	m.mu.unlock()
	return m.cancel(ids)
}

// list_delivered returns active/delivered notifications sorted by delivery time.
pub fn (mut m NotificationManager) list_delivered() []DeliveredNotification {
	m.mu.lock()
	mut out := []DeliveredNotification{cap: m.delivered.len}
	for _, d in m.delivered {
		out << d
	}
	m.mu.unlock()
	out.sort(a.delivered_at < b.delivered_at)
	return out
}

// remove_delivered removes delivered notifications matching `ids` from the OS
// notification center and local tracking, returning the count removed.
pub fn (mut m NotificationManager) remove_delivered(ids []string) int {
	m.mu.lock()
	dismiss_hook := m.dismiss_fn
	mut removed := 0
	for raw_id in ids {
		id := raw_id.trim_space()
		if id == '' {
			continue
		}
		if id in m.delivered {
			m.delivered.delete(id)
			removed++
		}
		if f := dismiss_hook {
			_ = f(id)
		} else {
			_ = native_remove_delivered(id)
		}
	}
	if removed > 0 {
		m.persist_state_locked()
	}
	m.mu.unlock()
	return removed
}

// remove_all_delivered removes every tracked delivered notification.
pub fn (mut m NotificationManager) remove_all_delivered() int {
	m.mu.lock()
	ids := m.delivered.keys()
	m.mu.unlock()
	return m.remove_delivered(ids)
}

// create_channel creates or updates a notification channel (native on Android,
// tracked cross-platform for capability/channel inspection).
pub fn (mut m NotificationManager) create_channel(ch NotificationChannel) !NotificationChannel {
	clean := validate_channel(ch)!
	m.mu.lock()
	ch_hook := m.channel_os_fn
	m.mu.unlock()
	if f := ch_hook {
		_ = f(clean)!
	} else {
		_ = native_create_channel(clean)
	}
	m.mu.lock()
	m.channels[clean.id] = clean
	m.persist_state_locked()
	m.mu.unlock()
	return clean
}

// list_channels returns all registered notification channels sorted by ID.
pub fn (mut m NotificationManager) list_channels() []NotificationChannel {
	m.mu.lock()
	mut out := []NotificationChannel{cap: m.channels.len}
	for _, ch in m.channels {
		out << ch
	}
	m.mu.unlock()
	out.sort(a.id < b.id)
	return out
}

// remove_channel deletes a notification channel by `id`.
pub fn (mut m NotificationManager) remove_channel(id string) !bool {
	trimmed := id.trim_space()
	if trimmed == '' || trimmed.contains('\0') {
		return InvalidNotificationError{
			message: 'notification: channel id must not be empty'
		}
	}
	m.mu.lock()
	rem_hook := m.remove_ch_os_fn
	existed := trimmed in m.channels
	if existed {
		m.channels.delete(trimmed)
		m.persist_state_locked()
	}
	m.mu.unlock()
	if f := rem_hook {
		_ = f(trimmed)
	} else {
		_ = native_remove_channel(trimmed)
	}
	return existed
}

// register_action_types registers one or more notification action categories
// (supporting buttons and inline text replies) on the OS and local registry.
pub fn (mut m NotificationManager) register_action_types(types []ActionType) ![]ActionType {
	if types.len == 0 {
		return InvalidNotificationError{
			message: 'notification: register_action_types requires at least one ActionType'
		}
	}
	mut clean := []ActionType{cap: types.len}
	for at in types {
		clean << validate_action_type(at)!
	}
	m.mu.lock()
	act_hook := m.action_os_fn
	m.mu.unlock()
	if f := act_hook {
		_ = f(clean)!
	} else {
		_ = native_register_action_types(clean)
	}
	m.mu.lock()
	for at in clean {
		m.action_types[at.id] = at
	}
	m.persist_state_locked()
	m.mu.unlock()
	return clean
}

// list_action_types returns all registered action types sorted by ID.
pub fn (mut m NotificationManager) list_action_types() []ActionType {
	m.mu.lock()
	mut out := []ActionType{cap: m.action_types.len}
	for _, at in m.action_types {
		out << at
	}
	m.mu.unlock()
	out.sort(a.id < b.id)
	return out
}

fn (mut m NotificationManager) persist_state_locked() {
	if m.state_path == '' {
		return
	}
	mut pend := []PendingNotification{cap: m.pending.len}
	for _, v in m.pending {
		pend << v
	}
	mut deliv := []DeliveredNotification{cap: m.delivered.len}
	for _, v in m.delivered {
		deliv << v
	}
	mut chs := []NotificationChannel{cap: m.channels.len}
	for _, v in m.channels {
		chs << v
	}
	mut ats := []ActionType{cap: m.action_types.len}
	for _, v in m.action_types {
		ats << v
	}
	snapshot := PersistedNotificationState{
		pending:      pend
		delivered:    deliv
		channels:     chs
		action_types: ats
	}
	os.mkdir_all(os.dir(m.state_path)) or { return }
	os.write_file(m.state_path, json2.encode(snapshot)) or {}
}

fn (mut m NotificationManager) load_persisted_state() {
	if m.state_path == '' || !os.is_file(m.state_path) {
		return
	}
	raw := os.read_file(m.state_path) or { return }
	snapshot := json2.decode[PersistedNotificationState](raw) or { return }
	for p in snapshot.pending {
		if p.id != '' {
			m.pending[p.id] = p
		}
	}
	for d in snapshot.delivered {
		if d.id != '' {
			m.delivered[d.id] = d
		}
	}
	for ch in snapshot.channels {
		if ch.id != '' {
			m.channels[ch.id] = ch
		}
	}
	for at in snapshot.action_types {
		if at.id != '' {
			m.action_types[at.id] = at
		}
	}
}
