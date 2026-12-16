// Module vulpi.plugins.power provides battery level, AC power status,
// thermal state, and sleep/wake transition tracking for Vulpi plugins.
//
// On Linux it reads `/sys/class/power_supply` and `/sys/class/thermal`,
// on Windows it queries `GetSystemPowerStatus`, and on macOS it queries
// `pmset -g batt`, returning clean deterministic defaults on headless or
// VM runners that expose no battery hardware.
module power

import os
import time

$if windows {
	@[typedef]
	struct C.SYSTEM_POWER_STATUS {
		ACLineStatus        u8
		BatteryFlag         u8
		BatteryLifePercent  u8
		SystemStatusFlag    u8
		BatteryLifeTime     u32
		BatteryFullLifeTime u32
	}

	fn C.GetSystemPowerStatus(lpSystemPowerStatus &C.SYSTEM_POWER_STATUS) bool
}

// PowerSource identifies the active system power source.
pub enum PowerSource {
	unknown
	ac
	battery
}

// ThermalState classifies device thermal pressure.
pub enum ThermalState {
	unknown
	nominal
	fair
	serious
	critical
}

// PowerEventKind enumerates power and sleep/wake lifecycle transitions.
pub enum PowerEventKind {
	ac_connected
	ac_disconnected
	battery_low
	sleep
	wake
	thermal_changed
}

// PowerEvent records one power or thermal lifecycle transition.
pub struct PowerEvent {
pub:
	// kind identifies the transition event.
	kind PowerEventKind
	// timestamp_unix is the Unix seconds timestamp of the event.
	timestamp_unix i64
	// detail carries optional human-readable context.
	detail string
}

// PowerInfo summarizes current battery, AC, and thermal state.
pub struct PowerInfo {
pub:
	// source is the active power source (`ac`, `battery`, or `unknown`).
	source PowerSource
	// on_battery reports whether the system is currently discharging on battery.
	on_battery bool
	// has_battery reports whether a battery was detected on the host.
	has_battery bool
	// battery_percent is the charge percentage `0..100`, or `-1` if unavailable.
	battery_percent int = -1
	// thermal is the current thermal pressure state.
	thermal ThermalState = .unknown
	// platform_supported reports whether the host OS supports power queries.
	platform_supported bool
}

// power_source_name returns the canonical string name of `source`.
pub fn power_source_name(source PowerSource) string {
	return match source {
		.unknown { 'unknown' }
		.ac { 'ac' }
		.battery { 'battery' }
	}
}

// thermal_state_name returns the canonical string name of `state`.
pub fn thermal_state_name(state ThermalState) string {
	return match state {
		.unknown { 'unknown' }
		.nominal { 'nominal' }
		.fair { 'fair' }
		.serious { 'serious' }
		.critical { 'critical' }
	}
}

// thermal_state_from_millicelsius maps a sysfs millidegree Celsius reading
// into a `ThermalState`.
pub fn thermal_state_from_millicelsius(temp_mc int) ThermalState {
	if temp_mc <= 0 {
		return .unknown
	}
	if temp_mc >= 95_000 {
		return .critical
	}
	if temp_mc >= 80_000 {
		return .serious
	}
	if temp_mc >= 65_000 {
		return .fair
	}
	return .nominal
}

// parse_linux_power_supply builds a `PowerInfo` from sysfs AC/battery strings.
pub fn parse_linux_power_supply(ac_online string, bat_capacity string, bat_status string, thermal ThermalState) PowerInfo {
	mut has_bat := false
	mut pct := -1
	cap_trimmed := bat_capacity.trim_space()
	if cap_trimmed != '' {
		parsed := cap_trimmed.int()
		if parsed >= 0 && parsed <= 100 {
			has_bat = true
			pct = parsed
		}
	}
	status_lower := bat_status.trim_space().to_lower()
	if status_lower != '' {
		has_bat = true
	}
	ac_trimmed := ac_online.trim_space()
	mut source := PowerSource.unknown
	mut on_bat := false
	if ac_trimmed == '1' || status_lower == 'charging' || status_lower == 'full'
		|| status_lower == 'not charging' {
		source = .ac
		on_bat = false
	} else if ac_trimmed == '0' || status_lower == 'discharging' {
		if has_bat {
			source = .battery
			on_bat = true
		}
	}
	return PowerInfo{
		source:             source
		on_battery:         on_bat
		has_battery:        has_bat
		battery_percent:    pct
		thermal:            thermal
		platform_supported: true
	}
}

// parse_pmset_batt parses macOS `pmset -g batt` output into `PowerInfo`.
pub fn parse_pmset_batt(output string) PowerInfo {
	lower := output.to_lower()
	mut source := PowerSource.unknown
	mut on_bat := false
	if lower.contains("from 'ac power'") {
		source = .ac
	} else if lower.contains("from 'battery power'") {
		source = .battery
		on_bat = true
	}
	mut has_bat := false
	mut pct := -1
	if pct_idx := output.index('%') {
		mut start := pct_idx
		for start > 0 && output[start - 1] >= `0` && output[start - 1] <= `9` {
			start--
		}
		if start < pct_idx {
			val := output[start..pct_idx].int()
			if val >= 0 && val <= 100 {
				has_bat = true
				pct = val
			}
		}
	}
	return PowerInfo{
		source:             source
		on_battery:         on_bat
		has_battery:        has_bat
		battery_percent:    pct
		thermal:            .nominal
		platform_supported: true
	}
}

// info queries current AC/battery/thermal state with safe VM/headless fallbacks.
pub fn info() PowerInfo {
	$if linux {
		return query_linux_power()
	} $else $if macos {
		res := os.exec(['pmset', '-g', 'batt'])
		if res.exit_code == 0 {
			return parse_pmset_batt(res.output)
		}
		return PowerInfo{
			platform_supported: true
		}
	} $else $if windows {
		mut sps := C.SYSTEM_POWER_STATUS{}
		if C.GetSystemPowerStatus(&sps) {
			has_bat := (sps.BatteryFlag & 128) == 0 && sps.BatteryFlag != 255
			pct := if sps.BatteryLifePercent <= 100 { int(sps.BatteryLifePercent) } else { -1 }
			source := match sps.ACLineStatus {
				1 { PowerSource.ac }
				0 {
					if has_bat { PowerSource.battery } else { PowerSource.unknown }
				}
				else { PowerSource.unknown }
			}
			return PowerInfo{
				source:             source
				on_battery:         source == .battery
				has_battery:        has_bat
				battery_percent:    pct
				thermal:            .unknown
				platform_supported: true
			}
		}
		return PowerInfo{
			platform_supported: true
		}
	} $else $if android {
		mut pct := -1
		mut charging := 0
		mut low_power := 0
		if unsafe { C.vulpi_power_android_query(&pct, &charging, &low_power) } != 0 {
			has_bat := pct >= 0
			src := if charging != 0 {
				PowerSource.ac
			} else if has_bat {
				PowerSource.battery
			} else {
				PowerSource.unknown
			}
			return PowerInfo{
				source:             src
				on_battery:         src == .battery
				has_battery:        has_bat
				battery_percent:    pct
				thermal:            if low_power != 0 {
					ThermalState.fair
				} else {
					ThermalState.nominal
				}
				platform_supported: true
			}
		}
		return query_linux_power()
	} $else $if ios {
		mut pct := -1
		mut charging := -1
		mut has_bat := 0
		mut thermal_code := 0
		unsafe {
			C.vulpi_power_ios_query(&pct, &charging, &has_bat, &thermal_code)
		}
		src := match charging {
			1 { PowerSource.ac }
			0 { PowerSource.battery }
			else { PowerSource.unknown }
		}
		thermal := match thermal_code {
			1 { ThermalState.nominal }
			2 { ThermalState.fair }
			3 { ThermalState.serious }
			4 { ThermalState.critical }
			else { ThermalState.unknown }
		}
		return PowerInfo{
			source:             src
			on_battery:         src == .battery
			has_battery:        has_bat != 0
			battery_percent:    pct
			thermal:            thermal
			platform_supported: true
		}
	} $else {
		return PowerInfo{}
	}
}

// query_linux_power inspects `/sys/class/power_supply` and `/sys/class/thermal`.
fn query_linux_power() PowerInfo {
	mut ac_online := ''
	mut bat_cap := ''
	mut bat_status := ''
	ps_root := '/sys/class/power_supply'
	if os.is_dir(ps_root) {
		entries := os.ls(ps_root) or { []string{} }
		for entry in entries {
			dir := os.join_path(ps_root, entry)
			kind := (os.read_file(os.join_path(dir, 'type')) or { '' }).trim_space().to_lower()
			if kind == 'mains' || entry.starts_with('AC') || entry.starts_with('ADP') {
				if ac_online == '' {
					ac_online = (os.read_file(os.join_path(dir, 'online')) or { '' }).trim_space()
				}
			} else if kind == 'battery' || entry.starts_with('BAT') {
				if bat_cap == '' {
					bat_cap = (os.read_file(os.join_path(dir, 'capacity')) or { '' }).trim_space()
					bat_status = (os.read_file(os.join_path(dir, 'status')) or { '' }).trim_space()
				}
			}
		}
	}
	mut max_temp_mc := 0
	th_root := '/sys/class/thermal'
	if os.is_dir(th_root) {
		entries := os.ls(th_root) or { []string{} }
		for entry in entries {
			if !entry.starts_with('thermal_zone') {
				continue
			}
			temp_str := (os.read_file(os.join_path(th_root, entry, 'temp')) or { '' }).trim_space()
			if temp_str != '' {
				val := temp_str.int()
				if val > max_temp_mc {
					max_temp_mc = val
				}
			}
		}
	}
	thermal := thermal_state_from_millicelsius(max_temp_mc)
	return parse_linux_power_supply(ac_online, bat_cap, bat_status, thermal)
}

// PowerMonitor tracks power state transitions and explicit sleep/wake events.
pub struct PowerMonitor {
pub:
	// low_battery_threshold triggers `battery_low` when charge drops to or below this percent.
	low_battery_threshold int = 20
pub mut:
	// last holds the most recently observed `PowerInfo`.
	last PowerInfo
	// initialized reports whether `last` has been seeded.
	initialized bool
	// events holds recorded `PowerEvent` items in chronological order.
	events []PowerEvent
}

// new_monitor creates a `PowerMonitor` with `low_battery_threshold` (default 20%).
pub fn new_monitor(low_battery_threshold int) PowerMonitor {
	thresh := if low_battery_threshold > 0 && low_battery_threshold <= 100 {
		low_battery_threshold
	} else {
		20
	}
	return PowerMonitor{
		low_battery_threshold: thresh
	}
}

// update evaluates `next` against the previous state and returns any new events.
pub fn (mut m PowerMonitor) update(next PowerInfo) []PowerEvent {
	now := time.now().unix()
	if !m.initialized {
		m.last = next
		m.initialized = true
		return []PowerEvent{}
	}
	mut emitted := []PowerEvent{}
	if m.last.on_battery != next.on_battery {
		ev := PowerEvent{
			kind:           if next.on_battery {
				PowerEventKind.ac_disconnected
			} else {
				PowerEventKind.ac_connected
			}
			timestamp_unix: now
			detail:         'source=${power_source_name(next.source)}'
		}
		emitted << ev
		m.events << ev
	}
	if next.has_battery && next.on_battery && next.battery_percent >= 0
		&& next.battery_percent <= m.low_battery_threshold
		&& (m.last.battery_percent < 0 || m.last.battery_percent > m.low_battery_threshold) {
		ev := PowerEvent{
			kind:           .battery_low
			timestamp_unix: now
			detail:         'battery=${next.battery_percent}%'
		}
		emitted << ev
		m.events << ev
	}
	if m.last.thermal != next.thermal && next.thermal != .unknown {
		ev := PowerEvent{
			kind:           .thermal_changed
			timestamp_unix: now
			detail:         'thermal=${thermal_state_name(next.thermal)}'
		}
		emitted << ev
		m.events << ev
	}
	m.last = next
	return emitted
}

// record_sleep_wake records an OS sleep or wake lifecycle notification.
pub fn (mut m PowerMonitor) record_sleep_wake(waking bool, detail string) PowerEvent {
	ev := PowerEvent{
		kind:           if waking { PowerEventKind.wake } else { PowerEventKind.sleep }
		timestamp_unix: time.now().unix()
		detail:         detail
	}
	m.events << ev
	return ev
}
