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

// Rect is a screen work area: an origin plus a size, in physical pixels.
// The origin may be negative on a multi-monitor desktop (a monitor left of
// or above the primary display), matching `webview.MonitorInfo`.
pub struct Rect {
pub mut:
	x      int
	y      int
	width  int
	height int
}

// non_negative_dim returns `value` when positive and zero otherwise, so a
// mis-measured screen or window cannot flip the arithmetic.
fn non_negative_dim(value int) int {
	return if value > 0 { value } else { 0 }
}

// non_negative_size returns `s` with negative dimensions replaced by zero.
fn non_negative_size(s Size) Size {
	return Size{
		width:  non_negative_dim(s.width)
		height: non_negative_dim(s.height)
	}
}

// center returns the top-left coordinate that centers a window of `win`
// size on a screen of `screen` size, equivalent to `center_in` over an area
// at the origin.
pub fn center(screen Size, win Size) Point {
	return center_in(Rect{
		width:  screen.width
		height: screen.height
	}, win)
}

// center_in returns the top-left coordinate that centers a window of `win`
// size inside `area`. The result is clamped to `area`: a window larger than
// the area is pinned to the area origin instead of receiving an offset
// outside it. `area` may have a negative origin.
pub fn center_in(area Rect, win Size) Point {
	w := non_negative_size(win)
	return clamp_in(area, w, Point{
		x: area.x + (non_negative_dim(area.width) - w.width) / 2
		y: area.y + (non_negative_dim(area.height) - w.height) / 2
	})
}

// clamp keeps `p` so that a window of `win` size stays fully on a screen of
// `screen` size, equivalent to `clamp_in` over an area at the origin.
pub fn clamp(screen Size, win Size, p Point) Point {
	return clamp_in(Rect{
		width:  screen.width
		height: screen.height
	}, win, p)
}

// clamp_in keeps `p` so that a window of `win` size stays fully inside
// `area`. A window larger than the area is pinned to the area origin, and
// negative dimensions are treated as zero. `area` may have a negative
// origin, in which case the returned point may be negative too.
pub fn clamp_in(area Rect, win Size, p Point) Point {
	w := non_negative_size(win)
	max_x := area.x + if non_negative_dim(area.width) > w.width {
		non_negative_dim(area.width) - w.width
	} else {
		0
	}
	max_y := area.y + if non_negative_dim(area.height) > w.height {
		non_negative_dim(area.height) - w.height
	} else {
		0
	}
	mut x := p.x
	mut y := p.y
	if x < area.x {
		x = area.x
	}
	if y < area.y {
		y = area.y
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
