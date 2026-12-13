// schedule.v provides a pure evaluator for time-window rules.
//
// There is no clock and no I/O: the caller reads the real time and passes
// day, hour and minute in, which is what makes every rule testable against
// a table of times without a fake clock or a sleep. A rule is a day window
// plus an action value (a limit), and multiple rules may be active at once.
module runtime

// ScheduleRule describes one time window in which an action applies.
pub struct ScheduleRule {
pub mut:
	// name identifies the rule in results and logs.
	name string
	// days lists the weekdays the window starts on, 0 = Sunday through
	// 6 = Saturday. Empty means every day.
	days []int
	// start_hour is the window start hour (0-23).
	start_hour int
	// start_min is the window start minute (0-59).
	start_min int
	// end_hour is the window end hour (0-23), exclusive.
	end_hour int
	// end_min is the window end minute (0-59), exclusive.
	end_min int
	// limit is the action value; 0 means no limit.
	limit int
	// enabled gates the rule without deleting it.
	enabled bool = true
}

// minutes_of converts an hour/minute pair into minutes since midnight.
fn minutes_of(hour int, minute int) int {
	return hour * 60 + minute
}

// in_days reports whether `day` is covered by `r.days` (empty = every day).
fn in_days(r ScheduleRule, day int) bool {
	if r.days.len == 0 {
		return true
	}
	for d in r.days {
		if d == day {
			return true
		}
	}
	return false
}

// previous_day returns the weekday before `day`, wrapping Sunday to
// Saturday.
fn previous_day(day int) int {
	return if day == 0 { 6 } else { day - 1 }
}

// active_at reports whether `r` is enabled and (day, hour, minute) falls
// inside its window. Windows that cross midnight are supported and the
// post-midnight part belongs to the day the window started: a Monday
// 22:00-02:00 window is active on Tuesday at 01:00. A zero-length window
// (start equal to end) is never active.
pub fn (r ScheduleRule) active_at(day int, hour int, minute int) bool {
	if !r.enabled {
		return false
	}
	now := minutes_of(hour, minute)
	start := minutes_of(r.start_hour, r.start_min)
	end := minutes_of(r.end_hour, r.end_min)
	if start <= end {
		return in_days(r, day) && now >= start && now < end
	}
	if now >= start {
		return in_days(r, day)
	}
	if now < end {
		return in_days(r, previous_day(day))
	}
	return false
}

// active_rules returns the rules active at (day, hour, minute), in input
// order.
pub fn active_rules(rules []ScheduleRule, day int, hour int, minute int) []ScheduleRule {
	mut out := []ScheduleRule{}
	for r in rules {
		if r.active_at(day, hour, minute) {
			out << r
		}
	}
	return out
}

// most_restrictive returns the active rule with the smallest positive
// limit, or none when no such rule is active. A rule with limit 0 is
// active by time but imposes no restriction, so it is never returned.
pub fn most_restrictive(rules []ScheduleRule, day int, hour int, minute int) ?ScheduleRule {
	mut best := ScheduleRule{}
	mut found := false
	for r in rules {
		if r.limit <= 0 || !r.active_at(day, hour, minute) {
			continue
		}
		if !found || r.limit < best.limit {
			best = r
			found = true
		}
	}
	if !found {
		return none
	}
	return best
}
