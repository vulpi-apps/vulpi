module runtime

fn weekday_rule() ScheduleRule {
	return ScheduleRule{
		name:       'work'
		days:       [1, 2, 3, 4, 5]
		start_hour: 9
		end_hour:   17
		limit:      100
	}
}

fn test_active_at_basic_window() {
	r := weekday_rule()
	assert r.active_at(1, 9, 0)
	assert r.active_at(1, 12, 30)
	assert !r.active_at(1, 8, 59)
	assert !r.active_at(1, 17, 0)
	assert !r.active_at(0, 12, 0) // sunday is not in days
}

fn test_active_at_wraps_midnight() {
	r := ScheduleRule{
		name:       'night'
		start_hour: 22
		end_hour:   6
		limit:      50
	}
	assert r.active_at(3, 23, 0)
	assert r.active_at(3, 2, 0)
	assert !r.active_at(3, 12, 0)
	assert !r.active_at(3, 6, 0)
}

fn test_active_at_after_midnight_belongs_to_previous_day() {
	// The window starts on Monday and ends Tuesday 02:00.
	r := ScheduleRule{
		name:       'monday-night'
		days:       [1]
		start_hour: 22
		end_hour:   2
		limit:      50
	}
	assert r.active_at(1, 23, 0)
	assert r.active_at(2, 1, 0) // Tuesday 01:00 is still Monday's window
	assert !r.active_at(2, 23, 0)
	assert !r.active_at(0, 23, 0) // Sunday is not in days
}

fn test_active_at_disabled_or_empty_window() {
	r := ScheduleRule{
		start_hour: 0
		end_hour:   23
		end_min:    59
		limit:      10
		enabled:    false
	}
	assert !r.active_at(1, 12, 0)
	empty := ScheduleRule{
		start_hour: 10
		end_hour:   10
		limit:      10
	}
	assert !empty.active_at(1, 10, 0)
}

fn test_active_at_ignores_limit() {
	// limit is an action value, not part of the time window.
	r := ScheduleRule{
		start_hour: 9
		end_hour:   17
	}
	assert r.active_at(1, 10, 0)
}

fn test_active_rules_preserves_input_order() {
	r1 := ScheduleRule{
		name:       'a'
		start_hour: 9
		end_hour:   17
		limit:      100
	}
	r2 := ScheduleRule{
		name:       'b'
		start_hour: 12
		end_hour:   13
		limit:      50
	}
	rules := [r1, r2]
	assert active_rules(rules, 1, 10, 0).len == 1
	both := active_rules(rules, 1, 12, 30)
	assert both.len == 2
	assert both[0].name == 'a'
	assert both[1].name == 'b'
}

fn test_most_restrictive() {
	r1 := ScheduleRule{
		name:       'a'
		start_hour: 9
		end_hour:   17
		limit:      100
	}
	r2 := ScheduleRule{
		name:       'b'
		start_hour: 12
		end_hour:   13
		limit:      50
	}
	unlimited := ScheduleRule{
		name:       'unlimited'
		start_hour: 12
		end_hour:   13
	}
	rules := [r1, r2, unlimited]
	mr := most_restrictive(rules, 1, 12, 30) or { ScheduleRule{} }
	assert mr.name == 'b'
	assert mr.limit == 50
	assert most_restrictive(rules, 1, 8, 0) == none
}

fn test_most_restrictive_none_when_only_unlimited() {
	r := ScheduleRule{
		start_hour: 0
		end_hour:   23
	}
	assert most_restrictive([r], 1, 12, 0) == none
}
