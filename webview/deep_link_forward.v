// Single-instance forwarding of custom URL launches.
module webview

import crypto.sha256
import os

// DeepLinkEventKind classifies a DeepLinkEvent.
pub enum DeepLinkEventKind {
	// received carries a URL that matched the declared route.
	received
	// rejected reports that something arrived but was not delivered.
	rejected
}

// DeepLinkEvent is one observation made by a DeepLinkListener or
// DeepLinkInbox. Receiving an event never changes framework state: the
// application decides what a URL means.
//
// A forged, malformed or foreign delivery is reported as a rejected event
// instead of being dropped silently or treated as the end of anything. The
// framework keeps no authorization flow, so a hostile URL cannot cancel,
// complete or consume a flow the application has pending. Applications must
// keep their own pending-flow state and must only complete a flow when a
// received URL passes their own checks (path, single-use state, PKCE).
pub struct DeepLinkEvent {
pub:
	// kind says whether url is set.
	kind DeepLinkEventKind
	// url is the validated URL for received events and empty otherwise.
	// Rejected input is never echoed back to the application.
	url string
	// reason is a short stable code for rejected events: invalid_url,
	// oversize, incomplete, too_many or foreign_peer.
	reason string
}

const max_forwarded_urls = 32
const forward_payload_cap = 65536
const max_pending_deep_link_events = 64
const max_deep_link_len = 8192

// parse_forward_payload turns one forwarded connection payload into
// events. Each URL is terminated by a newline; unterminated trailing bytes
// are rejected because a truncated URL may still look valid.
fn parse_forward_payload(route DeepLinkRoute, payload string, truncated bool) []DeepLinkEvent {
	mut events := []DeepLinkEvent{}
	if payload == '' && !truncated {
		return events
	}
	mut lines := payload.split('\n')
	// The segment after the last newline is empty for a well-formed payload.
	tail := lines.last()
	lines = lines[..lines.len - 1].clone()
	for line in lines {
		if events.len >= max_forwarded_urls {
			events << DeepLinkEvent{
				kind:   .rejected
				reason: 'too_many'
			}
			return events
		}
		if line.len > max_deep_link_len {
			events << DeepLinkEvent{
				kind:   .rejected
				reason: 'oversize'
			}
		} else if route.accepts(line) {
			events << DeepLinkEvent{
				kind: .received
				url:  line
			}
		} else {
			events << DeepLinkEvent{
				kind:   .rejected
				reason: 'invalid_url'
			}
		}
	}
	if truncated {
		events << DeepLinkEvent{
			kind:   .rejected
			reason: 'oversize'
		}
	} else if tail != '' {
		events << DeepLinkEvent{
			kind:   .rejected
			reason: 'incomplete'
		}
	}
	return events
}

// encode_forward_payload frames URLs for the forwarding channel. It fails
// for URLs that would break framing or exceed the length limit.
fn encode_forward_payload(urls []string) !string {
	if urls.len == 0 || urls.len > max_forwarded_urls {
		return error('deep link: expected 1 to ${max_forwarded_urls} URLs to forward')
	}
	mut payload := ''
	for url in urls {
		if url.len == 0 || url.len > max_deep_link_len {
			return error('deep link: URL length out of range')
		}
		for ch in url {
			if ch <= 32 || ch == 127 {
				return error('deep link: URL contains control characters or whitespace')
			}
		}
		payload += url + '\n'
	}
	return payload
}

// deep_link_channel_dir returns the per-user directory holding the
// forwarding endpoint: a subdirectory of XDG_RUNTIME_DIR on Linux, with a
// uid-scoped fallback. The native layer requires it to be owned by the
// current user and inaccessible to others.
fn deep_link_channel_dir() string {
	runtime := os.getenv('XDG_RUNTIME_DIR').trim_right('/')
	if runtime.len > 1 && runtime[0] == `/` {
		return runtime + '/vulpi'
	}
	return '/tmp/vulpi-deeplinks-${os.getuid()}'
}

// deep_link_channel_name derives a fixed-length endpoint name from the
// application identifier so long identifiers never overflow socket paths.
fn deep_link_channel_name(app_id string) string {
	return 'dl-' + sha256.hexhash(app_id)[..32]
}

// DeepLinkListener receives URLs forwarded by later launches of the same
// application. Create it in the instance that owns the single-instance
// guard and poll take() from the main loop. The endpoint is private to the
// current user: Linux uses a 0600 unix socket in a 0700 directory with a
// peer-uid check, Windows a named pipe whose DACL grants only the current
// user. Other processes of the same user are not defended against.
pub struct DeepLinkListener {
	route DeepLinkRoute
mut:
	handle  voidptr
	pending []DeepLinkEvent
}

// open_deep_link_listener starts accepting forwarded URLs for app_id.
// It fails when another live listener already owns the endpoint. macOS
// delivers URLs to the running instance through open_deep_link_inbox, so
// this is unsupported there.
pub fn open_deep_link_listener(app_id string, route DeepLinkRoute) !&DeepLinkListener {
	validate_instance_id(app_id)!
	route.validate()!
	$if linux || windows {
		handle := native_deep_link_listen(deep_link_channel_dir(), deep_link_channel_name(app_id))!
		return &DeepLinkListener{
			route:  route
			handle: handle
		}
	} $else {
		return error('deep link: use open_deep_link_inbox on this platform')
	}
}

// take returns the next event or none when nothing is waiting. It never
// blocks for longer than a short, fixed read budget per connection.
pub fn (mut l DeepLinkListener) take() ?DeepLinkEvent {
	if l.handle == unsafe { nil } {
		return none
	}
	if l.pending.len == 0 {
		$if linux || windows {
			// Bound the work per call so a connection flood cannot starve
			// the main loop.
			for _ in 0 .. 4 {
				payload, flags, got := native_deep_link_take(l.handle)
				if !got {
					break
				}
				l.enqueue(parse_forward_payload(l.route, payload, flags & 1 != 0))
				if flags & 2 != 0 {
					l.enqueue([
						DeepLinkEvent{
							kind:   .rejected
							reason: 'foreign_peer'
						},
					])
				}
				if l.pending.len > 0 {
					break
				}
			}
		}
	}
	if l.pending.len == 0 {
		return none
	}
	event := l.pending[0]
	l.pending.delete(0)
	return event
}

fn (mut l DeepLinkListener) enqueue(events []DeepLinkEvent) {
	for event in events {
		if l.pending.len >= max_pending_deep_link_events {
			return
		}
		l.pending << event
	}
}

// close stops listening and removes the endpoint. Idempotent.
pub fn (mut l DeepLinkListener) close() {
	if l.handle == unsafe { nil } {
		return
	}
	$if linux || windows {
		native_deep_link_listener_close(l.handle)
	}
	l.handle = unsafe { nil }
	l.pending.clear()
}

// forward_deep_links sends URLs to the running instance of app_id. It fails
// when no trusted listener is reachable, in which case the caller may
// continue as the primary instance. URLs must not contain whitespace or
// control characters. The receiver validates every URL again.
pub fn forward_deep_links(app_id string, urls []string) ! {
	validate_instance_id(app_id)!
	payload := encode_forward_payload(urls)!
	$if linux || windows {
		native_deep_link_send(deep_link_channel_dir(), deep_link_channel_name(app_id), payload)!
	} $else {
		return error('deep link: use open_deep_link_inbox on this platform')
	}
}

// forward_startup_links forwards the launch arguments that match route to
// the running instance. It returns false when there was nothing to forward.
// Typical use: after claim_instance reports acquired=false, call this and
// exit.
pub fn forward_startup_links(app_id string, route DeepLinkRoute) !bool {
	links := route.startup_links()!
	if links.len == 0 {
		return false
	}
	forward_deep_links(app_id, links)!
	return true
}
