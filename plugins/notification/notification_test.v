module notification

import os
import time

fn test_rich_notification_send_delivered_and_unsupported_fields() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_notif_test_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }

	mut mgr := new_manager(tmp)
	mgr.set_platform_for_test('linux')

	mut delivered_ids := []string{}
	delivered_ptr := &delivered_ids
	mgr.set_delivery_hooks(fn [delivered_ptr] (_opts RichNotificationOptions, resolved_id string) !string {
		unsafe {
			(*delivered_ptr) << resolved_id
		}
		return 'submitted'
	}, none)

	res := mgr.send(RichNotificationOptions{
		id:         'msg-1'
		title:      'Build Ready'
		body:       'Artifacts uploaded'
		sound:      'message-new-instant'
		image:      '/tmp/banner.png'
		group:      'ci-builds'
		ongoing:    true
		channel_id: 'ci_alerts'
		subtitle:   'Pipeline'
	})!
	assert res.id == 'msg-1'
	assert res.state == 'submitted'
	assert !res.scheduled
	assert 'channel_id' in res.unsupported_fields
	assert 'subtitle' in res.unsupported_fields
	assert 'sound' !in res.unsupported_fields
	assert 'image' !in res.unsupported_fields
	assert 'group' !in res.unsupported_fields
	assert 'ongoing' !in res.unsupported_fields
	assert delivered_ids == ['msg-1']

	active := mgr.list_delivered()
	assert active.len == 1 && active[0].id == 'msg-1'

	assert mgr.remove_delivered(['msg-1']) == 1
	assert mgr.list_delivered().len == 0
}

fn test_notification_scheduling_persistence_and_cancellation() ! {
	tmp := os.join_path(os.temp_dir(), 'vulpi_notif_sched_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer { os.rmdir_all(tmp) or {} }

	mut mgr := new_manager(tmp)
	mgr.set_platform_for_test('ios')
	mut os_scheduled_ids := []string{}
	sched_ptr := &os_scheduled_ids
	mgr.set_os_hooks(fn [sched_ptr] (_opts RichNotificationOptions, resolved_id string, _trigger_at i64) !bool {
		unsafe {
			(*sched_ptr) << resolved_id
		}
		return true
	}, none, none, none, none)

	future_ms := time.now().unix_milli() + 120_000
	r1 := mgr.schedule(RichNotificationOptions{
		id:       'remind-at'
		title:    'Standup'
		body:     'Join daily sync'
		schedule: NotificationSchedule{
			at: future_ms
		}
	})!
	assert r1.scheduled
	assert r1.os_scheduled
	assert r1.trigger_at == future_ms
	assert os_scheduled_ids == ['remind-at']

	r2 := mgr.schedule(RichNotificationOptions{
		id:       'remind-daily'
		title:    'Daily Check'
		body:     'Review backlog'
		schedule: NotificationSchedule{
			every: 'day'
		}
	})!
	assert r2.scheduled && r2.os_scheduled

	// Reject repeating interval < 60s.
	mut short_rep_rejected := false
	mgr.schedule(RichNotificationOptions{
		title:    'Too Fast'
		schedule: NotificationSchedule{
			interval_ms: 5000
			repeats:     true
		}
	}) or { short_rep_rejected = err is InvalidNotificationError }
	assert short_rep_rejected

	// Simulate app restart: reload persisted pending notifications from disk.
	mut mgr2 := new_manager(tmp)
	pending := mgr2.list_pending()
	assert pending.len == 2
	assert pending[0].id == 'remind-at'
	assert pending[1].id == 'remind-daily'

	assert mgr2.cancel(['remind-at']) == 1
	assert mgr2.list_pending().len == 1
	assert mgr2.cancel_all() == 1
	assert mgr2.list_pending().len == 0
}

fn test_notification_channels_and_inline_reply_action_types() ! {
	mut mgr := new_manager('')
	mgr.set_platform_for_test('android')

	ch := mgr.create_channel(NotificationChannel{
		id:          'messages_urgent'
		name:        'Urgent Messages'
		description: 'Direct messages with sound and vibration'
		importance:  'high'
		sound:       'ping'
		vibration:   true
		lights:      true
		light_color: '#ff0000'
	})!
	assert ch.id == 'messages_urgent'
	assert ch.importance == 'high'
	assert mgr.list_channels().len == 1

	// Invalid importance rejected.
	mut bad_imp := false
	mgr.create_channel(NotificationChannel{
		id:         'bad'
		name:       'Bad'
		importance: 'ultra'
	}) or { bad_imp = err is InvalidNotificationError }
	assert bad_imp

	assert mgr.remove_channel('messages_urgent')!
	assert mgr.list_channels().len == 0

	// Register action type with inline text reply.
	types := mgr.register_action_types([
		ActionType{
			id:      'chat_reply'
			actions: [
				NotificationAction{
					id:                'reply'
					title:             'Reply'
					input:             true
					input_placeholder: 'Write a message...'
				},
				NotificationAction{
					id:          'mute'
					title:       'Mute'
					destructive: true
				},
			]
		},
	])!
	assert types.len == 1
	assert types[0].actions[0].input
	assert types[0].actions[0].input_button_title == 'Send'
	assert mgr.list_action_types().len == 1

	mut got_replies := []string{}
	rep_ptr := &got_replies
	mgr.on_reply(fn [rep_ptr] (ev NotificationReplyEvent) {
		unsafe {
			(*rep_ptr) << '${ev.id}:${ev.action_id}:${ev.input_value}'
		}
	})
	mgr.dispatch_reply(NotificationReplyEvent{
		id:          'msg-9'
		action_id:   'reply'
		input_value: 'Sounds good!'
	})
	assert got_replies == ['msg-9:reply:Sounds good!']
}
