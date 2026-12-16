// Host-owned custom URL delivery and validation.
module webview

import os

// DeepLinkRoute declares one custom scheme and allowed callback authority.
pub struct DeepLinkRoute {
pub:
	// scheme is a lower-case application-owned custom scheme.
	scheme string
	// authority is an exact lower-case host name, without userinfo or port.
	authority string
}

fn (route DeepLinkRoute) validate() ! {
	if route.scheme.len < 2 || route.scheme.len > 64 || route.authority == ''
		|| route.authority.len > 253 {
		return error('deep link: invalid scheme or authority')
	}
	if route.scheme[0] < `a` || route.scheme[0] > `z` {
		return error('deep link: invalid scheme')
	}
	for ch in route.scheme {
		if !((ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `+`
			|| ch == `-` || ch == `.`) {
			return error('deep link: invalid scheme')
		}
	}
	if route.scheme in ['http', 'https', 'file', 'data', 'javascript', 'about', 'vulpi'] {
		return error('deep link: reserved scheme')
	}
	for ch in route.authority {
		if !((ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `-` || ch == `.`) {
			return error('deep link: invalid authority')
		}
	}
}

// accepts checks the exact declared scheme and authority, rejecting
// control characters, whitespace, backslashes and overlong URLs.
// It does not authenticate the sender or validate OAuth state.
pub fn (route DeepLinkRoute) accepts(url string) bool {
	route.validate() or { return false }
	if url.len > 8192 {
		return false
	}
	for ch in url {
		if ch <= 32 || ch == 127 || ch == 92 {
			return false
		}
	}
	prefix := '${route.scheme}://${route.authority}'
	if url == prefix {
		return true
	}
	if !url.starts_with(prefix) || url.len <= prefix.len {
		return false
	}
	return url[prefix.len] in [`/`, `?`, `#`]
}

// from_args selects matching URLs from an argument vector. No URL is
// opened, evaluated or forwarded to a web page.
pub fn (route DeepLinkRoute) from_args(args []string) ![]string {
	route.validate()!
	mut links := []string{}
	for arg in args {
		if route.accepts(arg) {
			if links.len >= 32 {
				return error('deep link: too many activation URLs')
			}
			links << arg
		}
	}
	return links
}

// startup_links returns matching launch arguments on Linux and Windows.
// On macOS the application should also enable the Apple event inbox.
pub fn (route DeepLinkRoute) startup_links() ![]string {
	return route.from_args(os.args[1..])
}

// DeepLinkDelivery contains a matching URL when available.
pub struct DeepLinkDelivery {
pub:
	// found is true when a URL is available.
	found bool
	// url is the original validated URL.
	url string
}

// DeepLinkInbox owns the macOS application URL-event receiver.
pub struct DeepLinkInbox {
mut:
	handle voidptr
}

// open_deep_link_inbox registers the macOS URL event receiver on the
// main thread. Only one receiver may be active. Linux and Windows use
// startup_links instead of this inbox.
pub fn open_deep_link_inbox() !DeepLinkInbox {
	$if darwin {
		return native_deep_link_inbox()
	} $else {
		return error('deep link: use startup_links on this platform')
	}
}

// take returns the next matching URL or none when the inbox is empty.
// Invalid or undeclared URLs are discarded rather than delivered.
pub fn (inbox DeepLinkInbox) take(route DeepLinkRoute) !DeepLinkDelivery {
	route.validate()!
	if inbox.handle == unsafe { nil } {
		return error('deep link: inbox is closed')
	}
	$if darwin {
		for _ in 0 .. 32 {
			url := native_deep_link_take(inbox.handle) or { return DeepLinkDelivery{} }
			if route.accepts(url) {
				return DeepLinkDelivery{
					found: true
					url:   url
				}
			}
		}
	}
	return DeepLinkDelivery{}
}

// take_event returns the next URL event or none when the inbox is empty
// or closed. Unlike take, a URL that does not match route is reported as a
// rejected event (without echoing it), so a forged URL is observable and
// cannot silently consume the application's pending flow.
pub fn (inbox DeepLinkInbox) take_event(route DeepLinkRoute) ?DeepLinkEvent {
	route.validate() or { return none }
	if inbox.handle == unsafe { nil } {
		return none
	}
	$if darwin {
		url := native_deep_link_take(inbox.handle) or { return none }
		if route.accepts(url) {
			return DeepLinkEvent{
				kind: .received
				url:  url
			}
		}
		return DeepLinkEvent{
			kind:   .rejected
			reason: 'invalid_url'
		}
	}
	return none
}

// close removes the native URL receiver. Idempotent; main thread only.
pub fn (mut inbox DeepLinkInbox) close() {
	if inbox.handle == unsafe { nil } {
		return
	}
	$if darwin {
		native_deep_link_close(inbox.handle)
	}
	inbox.handle = unsafe { nil }
}
