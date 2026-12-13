// positioner.v provides pure screen-placement arithmetic for windows.
//
// Screen and window dimensions are inputs, never queried from the OS, so
// centering and clamping are testable without a display. A native backend
// owns the screen-size query; this file only does the math.
module window

// Point is a top-left screen coordinate in physical pixels.
pub struct Point {
pub mut:
	x int
	y int
}

// Size is a width/height pair in physical pixels.
pub struct Size {
pub mut:
	width  int
	height int
}

// non_negative returns `s` with negative dimensions replaced by zero, so a
// mis-measured screen or window cannot flip the arithmetic.
fn non_negative(s Size) Size {
	return Size{
		width:  if s.width > 0 { s.width } else { 0 }
		height: if s.height > 0 { s.height } else { 0 }
	}
}

// center returns the top-left coordinate that centers a window of `win`
// size on a screen of `screen` size. The result is clamped to the screen:
// a window larger than the screen is pinned to (0, 0) instead of receiving
// a negative origin.
pub fn center(screen Size, win Size) Point {
	s := non_negative(screen)
	w := non_negative(win)
	return clamp(s, w, Point{
		x: (s.width - w.width) / 2
		y: (s.height - w.height) / 2
	})
}

// clamp keeps `p` so that a window of `win` size stays fully on a screen of
// `screen` size. A window larger than the screen is pinned to (0, 0), and
// negative dimensions are treated as zero.
pub fn clamp(screen Size, win Size, p Point) Point {
	s := non_negative(screen)
	w := non_negative(win)
	max_x := if s.width > w.width { s.width - w.width } else { 0 }
	max_y := if s.height > w.height { s.height - w.height } else { 0 }
	mut x := p.x
	mut y := p.y
	if x < 0 {
		x = 0
	}
	if y < 0 {
		y = 0
	}
	if x > max_x {
		x = max_x
	}
	if y > max_y {
		y = max_y
	}
	return Point{
		x: x
		y: y
	}
}
