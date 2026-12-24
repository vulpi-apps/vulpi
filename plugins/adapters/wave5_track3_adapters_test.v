module adapters

import json2
import os
import time
import vulpi.capabilities
import vulpi.ipc
import vulpi.plugins.fs
import vulpi.plugins.log
import vulpi.plugins.nfc
import vulpi.plugins.notification as notif_plugin

fn test_wave5_track3_deny_by_default() ! {
	root := os.join_path(os.temp_dir(), 'vulpi_w5t3_deny_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)
	ads := new_adapters(scoped, mut logger, capabilities.new_permission_set(), 'main', '')
	mut router := ipc.new_router()
	ads.register(mut router)

	for spec in wave5_track3_command_specs() {
		mut denied := false
		router.dispatch(ipc.new_message('d', spec.command, '{}')) or {
			denied = err.msg().contains('capability denied')
		}
		assert denied, 'expected capability denied for ${spec.command}'
	}
}

fn test_wave5_track3_nfc_and_rich_notification_adapters() ! {
	root := os.join_path(os.temp_dir(), 'vulpi_w5t3_ok_${os.getpid()}')
	os.rmdir_all(root) or {}
	defer { os.rmdir_all(root) or {} }
	os.mkdir_all(root)!
	scoped := fs.new_scoped_fs(root)!
	mut logger := log.new_logger(.debug)

	mut perms := capabilities.new_permission_set()
	for spec in wave5_track3_command_specs() {
		perms.grant(capabilities.Capability{
			window:  'main'
			command: spec.command
		})
	}
	ads := new_adapters(scoped, mut logger, perms, 'main', '')
	mut router := ipc.new_router()
	ads.register(mut router)

	// 1. NFC adapters with deterministic driver.
	nfc.set_driver_for_test(fn () nfc.NfcAvailability {
		return nfc.NfcAvailability{
			available:      true
			enabled:        true
			status:         'available'
			supports_read:  true
			supports_write: true
		}
	}, fn (_opts nfc.NfcScanOptions) !nfc.NfcTag {
		return nfc.NfcTag{
			id:        '04deface'
			tech_list: ['Ndef']
			writable:  true
			max_size:  256
			records:   [nfc.new_uri_record('https://vulpi.dev')]
		}
	}, fn (_opts nfc.NfcWriteOptions, enc []u8) !nfc.NfcWriteResult {
		return nfc.NfcWriteResult{
			written:       true
			bytes_written: enc.len
			tag_id:        '04deface'
		}
	}, fn () !bool {
		return true
	})
	defer { nfc.set_driver_for_test(none, none, none, none) }

	av_raw := router.dispatch(ipc.new_message('n1', command_nfc_is_available, ''))!
	av := json2.decode[nfc.NfcAvailability](av_raw)!
	assert av.available && av.status == 'available'

	scan_raw := router.dispatch(ipc.new_message('n2', command_nfc_scan, '{"timeout_ms":4000}'))!
	tag := json2.decode[nfc.NfcTag](scan_raw)!
	assert tag.id == '04deface' && tag.records.len == 1 && tag.records[0].uri == 'https://vulpi.dev'

	wr_raw := router.dispatch(ipc.new_message('n3', command_nfc_write, '{"records":[{"text":"Badge","language":"en"}]}'))!
	wr := json2.decode[nfc.NfcWriteResult](wr_raw)!
	assert wr.written && wr.bytes_written > 0

	cn_raw := router.dispatch(ipc.new_message('n4', command_nfc_cancel, ''))!
	assert cn_raw.contains('"cancelled":true')

	// 2. Rich Notifications adapters (send, schedule, pending, cancel, active, channels, action types).
	mut nmgr := notif_plugin.new_manager(os.join_path(root, 'notifs'))
	nmgr.set_platform_for_test('linux')
	ads.set_notification_manager(nmgr)

	send_raw := router.dispatch(ipc.new_message('r1', command_notification_send,
		'{"id":"notif-rich-1","title":"Deploy","body":"Done","sound":"complete","image":"/tmp/a.png","group":"ops","channel_id":"ops_ch"}'))!
	send_res := json2.decode[notif_plugin.NotificationDeliveryResult](send_raw)!
	assert send_res.id == 'notif-rich-1' && send_res.state == 'submitted'
	assert 'channel_id' in send_res.unsupported_fields

	active_raw := router.dispatch(ipc.new_message('r2', command_notification_active, ''))!
	active := json2.decode[[]notif_plugin.DeliveredNotification](active_raw)!
	assert active.len == 1 && active[0].id == 'notif-rich-1'

	rem_raw := router.dispatch(ipc.new_message('r3', command_notification_remove_active,
		'{"ids":["notif-rich-1"]}'))!
	assert rem_raw.contains('"removed":1')

	rem_all_raw := router.dispatch(ipc.new_message('r4', command_notification_remove_all_active, ''))!
	assert rem_all_raw.contains('"removed":0')

	future := time.now().unix_milli() + 180_000
	sched_raw := router.dispatch(ipc.new_message('r5', command_notification_schedule,
		'{"id":"sched-1","title":"Reminder","body":"Standup","schedule":{"at":${future}}}'))!
	sched_res := json2.decode[notif_plugin.NotificationDeliveryResult](sched_raw)!
	assert sched_res.scheduled && sched_res.trigger_at == future

	pend_raw := router.dispatch(ipc.new_message('r6', command_notification_pending, ''))!
	pend := json2.decode[[]notif_plugin.PendingNotification](pend_raw)!
	assert pend.len == 1 && pend[0].id == 'sched-1'

	c1_raw := router.dispatch(ipc.new_message('r7', command_notification_cancel,
		'{"ids":["sched-1"]}'))!
	assert c1_raw.contains('"cancelled":1')

	c2_raw := router.dispatch(ipc.new_message('r8', command_notification_cancel_all, ''))!
	assert c2_raw.contains('"cancelled":0')

	ch_raw := router.dispatch(ipc.new_message('r9', command_notification_create_channel,
		'{"id":"alerts","name":"Alerts","importance":"high","vibration":true}'))!
	ch := json2.decode[notif_plugin.NotificationChannel](ch_raw)!
	assert ch.id == 'alerts' && ch.importance == 'high'

	lch_raw := router.dispatch(ipc.new_message('r10', command_notification_list_channels, ''))!
	lch := json2.decode[[]notif_plugin.NotificationChannel](lch_raw)!
	assert lch.len == 1

	rch_raw := router.dispatch(ipc.new_message('r11', command_notification_remove_channel,
		'{"id":"alerts"}'))!
	assert rch_raw.contains('"removed":true')

	at_raw := router.dispatch(ipc.new_message('r12', command_notification_register_action_types,
		'{"types":[{"id":"dm_reply","actions":[{"id":"reply","title":"Reply","input":true,"input_placeholder":"Type reply"}]}]}'))!
	ats := json2.decode[[]notif_plugin.ActionType](at_raw)!
	assert ats.len == 1 && ats[0].actions[0].input
}
