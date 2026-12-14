module window

fn test_center() {
	s := Size{
		width:  1920
		height: 1080
	}
	w := Size{
		width:  800
		height: 600
	}
	p := center(s, w)
	assert p.x == 560
	assert p.y == 240
}

fn test_center_oversized_window_is_pinned() {
	// A window larger than the screen must not get a negative origin.
	p := center(Size{
		width:  800
		height: 600
	}, Size{
		width:  1000
		height: 900
	})
	assert p == Point{ x: 0, y: 0 }
}

fn test_center_negative_dimensions_are_zero() {
	p := center(Size{}, Size{
		width:  100
		height: 100
	})
	assert p == Point{ x: 0, y: 0 }
}

fn test_center_matches_center_in_at_origin() {
	s := Size{
		width:  1920
		height: 1080
	}
	w := Size{
		width:  800
		height: 600
	}
	assert center(s, w) == center_in(Rect{
		width:  1920
		height: 1080
	}, w)
}

fn test_center_in_negative_origin_monitor() {
	// A monitor to the left of the primary display has a negative origin.
	area := Rect{
		x:      -1920
		width:  1920
		height: 1080
	}
	p := center_in(area, Size{
		width:  800
		height: 600
	})
	assert p == Point{ x: -1360, y: 240 }
}

fn test_clamp() {
	s := Size{
		width:  1920
		height: 1080
	}
	w := Size{
		width:  800
		height: 600
	}
	// off-screen top-left gets pinned
	assert clamp(s, w, Point{ x: -10, y: -5 }) == Point{ x: 0, y: 0 }
	// too far bottom-right gets clamped to max
	assert clamp(s, w, Point{ x: 2000, y: 2000 }) == Point{ x: 1120, y: 480 }
	// in-bounds stays
	assert clamp(s, w, Point{ x: 100, y: 200 }) == Point{ x: 100, y: 200 }
}

fn test_clamp_oversized_window() {
	s := Size{
		width:  800
		height: 600
	}
	w := Size{
		width:  1000
		height: 900
	}
	assert clamp(s, w, Point{ x: 50, y: 50 }) == Point{ x: 0, y: 0 }
}

fn test_clamp_negative_dimensions_are_zero() {
	// Negative dimensions must behave like an empty screen and window,
	// not widen the allowed origin.
	assert clamp(Size{
		width:  -100
		height: -100
	}, Size{
		width:  -10
		height: -10
	}, Point{ x: 5, y: 5 }) == Point{ x: 0, y: 0 }
}

fn test_clamp_matches_clamp_in_at_origin() {
	s := Size{
		width:  1920
		height: 1080
	}
	w := Size{
		width:  800
		height: 600
	}
	p := Point{ x: 2000, y: -20 }
	assert clamp(s, w, p) == clamp_in(Rect{
		width:  1920
		height: 1080
	}, w, p)
}

fn test_clamp_in_negative_origin_monitor() {
	area := Rect{
		x:      -1920
		width:  1920
		height: 1080
	}
	w := Size{
		width:  800
		height: 600
	}
	// A window must stay on the secondary display instead of being pulled
	// to x = 0 (the primary display's left edge).
	assert clamp_in(area, w, Point{ x: -2000, y: -10 }) == Point{ x: -1920, y: 0 }
	assert clamp_in(area, w, Point{ x: 0, y: 0 }) == Point{ x: -800, y: 0 }
	// in-bounds stays
	assert clamp_in(area, w, Point{ x: -1000, y: 200 }) == Point{ x: -1000, y: 200 }
}

fn test_clamp_in_oversized_window_pins_to_area_origin() {
	area := Rect{
		x:      -1920
		y:      -200
		width:  800
		height: 600
	}
	assert clamp_in(area, Size{
		width:  1000
		height: 900
	}, Point{ x: 50, y: 50 }) == Point{ x: -1920, y: -200 }
}
