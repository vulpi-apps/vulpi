// Module vulpi.plugins.deep_link provides scheme-validated, push-based deep
// link handling with cold-start recording, pre-ready event queuing, and
// zero-polling delivery to V callbacks and webview pages.
module deep_link

import sync

// deep_link_event_name is the bridge event pushed when validated deep links arrive.
pub const deep_link_event_name = 'deep-link'

// max_deep_link_url_len caps a single deep-link URL at 8 KiB.
pub const max_deep_link_url_len = 8192

// max_deep_links_per_batch caps URLs accepted from a single launch or message.
pub const max_deep_links_per_batch = 32

// max_queued_deep_links caps pre-ready queued links before dropping excess entries.
pub const max_queued_deep_links = 64

// SchemeRule declares an allowed custom URL scheme and optional exact authority.
// When `authority` is empty, any valid URL under `<scheme>://` is accepted.
pub struct SchemeRule {
pub:
	// scheme is the lowercase application-owned custom scheme (e.g. `myapp`).
	scheme string
	// authority optionally restricts the host authority (e.g. `callback`).
	authority string
}

// validate verifies RFC 3986 scheme syntax and forbids reserved web/browser schemes.
pub fn (r SchemeRule) validate() ! {
	if r.scheme.len < 2 || r.scheme.len > 64 {
		return error('deep_link: scheme "${r.scheme}" length must be 2..64')
	}
	if r.scheme[0] < `a` || r.scheme[0] > `z` {
		return error('deep_link: scheme "${r.scheme}" must start with lowercase ASCII letter')
	}
	for ch in r.scheme {
		is_ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `+` || ch == `-`
			|| ch == `.`
		if !is_ok {
			return error('deep_link: scheme "${r.scheme}" contains invalid character')
		}
	}
	if r.scheme in ['http', 'https', 'file', 'data', 'javascript', 'about', 'vulpi', 'blob', 'vbscript'] {
		return error('deep_link: reserved scheme "${r.scheme}" cannot be registered')
	}
	if r.authority != '' {
		if r.authority.len > 253 {
			return error('deep_link: authority "${r.authority}" exceeds 253 characters')
		}
		for ch in r.authority {
			is_ok := (ch >= `a` && ch <= `z`) || (ch >= `0` && ch <= `9`) || ch == `-` || ch == `.`
			if !is_ok {
				return error('deep_link: authority "${r.authority}" contains invalid character')
			}
		}
	}
}

// accepts reports whether `url` matches this declared scheme (and optional authority),
// rejecting control characters, whitespace, backslashes, and oversize URLs.
pub fn (r SchemeRule) accepts(url string) bool {
	r.validate() or { return false }
	if url.len == 0 || url.len > max_deep_link_url_len {
		return false
	}
	for ch in url {
		if ch <= 32 || ch == 127 || ch == 92 {
			return false
		}
	}
	scheme_prefix := '${r.scheme}://'
	if !url.starts_with(scheme_prefix) {
		return false
	}
	if r.authority == '' {
		return url.len > scheme_prefix.len
	}
	full_prefix := '${scheme_prefix}${r.authority}'
	if url == full_prefix {
		return true
	}
	if !url.starts_with(full_prefix) || url.len <= full_prefix.len {
		return false
	}
	return url[full_prefix.len] in [`/`, `?`, `#`]
}

// RejectedDeepLink records that an incoming link was refused without echoing
// untrusted payload bytes back to the application.
pub struct RejectedDeepLink {
pub:
	// reason is a short stable code: `undeclared_scheme`, `invalid_url`, `oversize`, `too_many`, or `foreign_peer`.
	reason string
}

// DeepLinkCallback receives a batch of validated deep-link URLs as soon as they arrive.
pub type DeepLinkCallback = fn (urls []string)

// RejectedCallback is notified whenever a forged or undeclared link is rejected.
pub type RejectedCallback = fn (rej RejectedDeepLink)

// Manager validates incoming deep links against declared schemes, tracks
// cold-start URLs for `get_current()`, buffers links arriving before the
// webview page is ready, and pushes `deep-link` events without polling.
@[heap]
pub struct Manager {
mut:
	mu           sync.Mutex
	rules        []SchemeRule
	page_ready   bool
	current_urls []string
	pending      []string
	listeners    []DeepLinkCallback
	page_sinks   []DeepLinkCallback
	rejected_cbs []RejectedCallback
	rejected_cnt int
}

// new_manager creates a `Manager` pre-configured with validated `rules`.
pub fn new_manager(rules []SchemeRule) !&Manager {
	mut m := &Manager{}
	for rule in rules {
		m.register_rule(rule)!
	}
	return m
}

// register_scheme adds a scheme-only rule (e.g. `myapp` for `myapp://...`).
pub fn (mut m Manager) register_scheme(scheme string) ! {
	m.register_rule(SchemeRule{
		scheme: scheme.trim_space().to_lower()
	})!
}

// register_rule validates and adds a `SchemeRule` to the allowed set.
pub fn (mut m Manager) register_rule(rule SchemeRule) ! {
	rule.validate()!
	m.mu.lock()
	defer { m.mu.unlock() }
	for existing in m.rules {
		if existing.scheme == rule.scheme && existing.authority == rule.authority {
			return
		}
	}
	m.rules << rule
}

// rules returns a copy of all declared scheme rules.
pub fn (mut m Manager) rules() []SchemeRule {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.rules.clone()
}

// validate_url checks `url` against all declared rules and returns the
// validated URL or a rejection error.
pub fn (mut m Manager) validate_url(url string) !string {
	if url.len > max_deep_link_url_len {
		return error('deep_link: oversize URL rejected')
	}
	for ch in url {
		if ch <= 32 || ch == 127 || ch == 92 {
			return error('deep_link: invalid URL characters rejected')
		}
	}
	m.mu.lock()
	rules := m.rules.clone()
	m.mu.unlock()
	if rules.len == 0 {
		return error('deep_link: no schemes declared')
	}
	for rule in rules {
		if rule.accepts(url) {
			return url
		}
	}
	return error('deep_link: URL scheme or authority not declared')
}

// extract_from_args extracts and validates URLs from a CLI argument vector.
// Non-URL arguments (flags, file paths) are ignored; URL-like arguments with
// undeclared schemes are rejected and recorded via `record_rejected`.
pub fn (mut m Manager) extract_from_args(args []string) []string {
	mut accepted := []string{}
	mut rejected := []RejectedDeepLink{}
	for arg in args {
		if !arg.contains('://') {
			continue
		}
		if accepted.len >= max_deep_links_per_batch {
			rejected << RejectedDeepLink{
				reason: 'too_many'
			}
			break
		}
		if arg.len > max_deep_link_url_len {
			rejected << RejectedDeepLink{
				reason: 'oversize'
			}
			continue
		}
		if valid := m.validate_url(arg) {
			accepted << valid
		} else {
			rejected << RejectedDeepLink{
				reason: 'undeclared_scheme'
			}
		}
	}
	for rej in rejected {
		m.record_rejected(rej.reason)
	}
	return accepted
}

// record_cold_start inspects cold-start launch arguments, records matching
// validated deep links for `get_current()`, and queues/pushes them as events.
pub fn (mut m Manager) record_cold_start(args []string) []string {
	links := m.extract_from_args(args)
	if links.len == 0 {
		return links
	}
	m.deliver_validated(links, true)
	return links
}

// deliver_urls validates a batch of incoming URLs (for example from a second
// launch or macOS Apple Event) and pushes valid links immediately or queues
// them until the page is ready.
pub fn (mut m Manager) deliver_urls(raw_urls []string) []string {
	mut accepted := []string{}
	mut rejected := []RejectedDeepLink{}
	for raw in raw_urls {
		if accepted.len >= max_deep_links_per_batch {
			rejected << RejectedDeepLink{
				reason: 'too_many'
			}
			break
		}
		if raw.len > max_deep_link_url_len {
			rejected << RejectedDeepLink{
				reason: 'oversize'
			}
			continue
		}
		if valid := m.validate_url(raw) {
			accepted << valid
		} else {
			rejected << RejectedDeepLink{
				reason: 'undeclared_scheme'
			}
		}
	}
	for rej in rejected {
		m.record_rejected(rej.reason)
	}
	if accepted.len > 0 {
		m.deliver_validated(accepted, false)
	}
	return accepted
}

// deliver_from_args extracts declared deep links from second-launch arguments
// and pushes them to listeners/page sinks.
pub fn (mut m Manager) deliver_from_args(args []string) []string {
	links := m.extract_from_args(args)
	if links.len > 0 {
		m.deliver_validated(links, false)
	}
	return links
}

// on_open_url registers a V callback invoked immediately when validated deep
// links arrive. Any queued pre-ready links are flushed immediately to `cb`
// if `flush_queued` is true.
pub fn (mut m Manager) on_open_url(cb DeepLinkCallback) {
	m.mu.lock()
	m.listeners << cb
	queued := m.current_urls.clone()
	m.mu.unlock()
	if queued.len > 0 {
		cb(queued)
	}
}

// set_page_sink attaches a webview bridge sink that pushes `deep-link` events
// to JavaScript.
pub fn (mut m Manager) set_page_sink(cb DeepLinkCallback) {
	m.mu.lock()
	m.page_sinks << cb
	ready := m.page_ready
	mut flush := []string{}
	if ready && m.pending.len > 0 {
		flush = m.pending.clone()
		m.pending.clear()
	}
	m.mu.unlock()
	if flush.len > 0 {
		cb(flush)
	}
}

// on_rejected registers a callback notified when a hostile or undeclared URL is rejected.
pub fn (mut m Manager) on_rejected(cb RejectedCallback) {
	m.mu.lock()
	defer { m.mu.unlock() }
	m.rejected_cbs << cb
}

// mark_page_ready marks the frontend page ready to receive pushed `deep-link`
// events and immediately flushes any links queued before readiness.
pub fn (mut m Manager) mark_page_ready() []string {
	m.mu.lock()
	m.page_ready = true
	flushed := m.pending.clone()
	m.pending.clear()
	sinks := m.page_sinks.clone()
	m.mu.unlock()
	if flushed.len > 0 {
		for sink in sinks {
			sink(flushed)
		}
	}
	return flushed
}

// get_current returns the cold-start / most recent validated deep links and
// marks the page ready so any pending pre-ready links are flushed.
pub fn (mut m Manager) get_current() []string {
	m.mu.lock()
	urls := m.current_urls.clone()
	was_ready := m.page_ready
	m.page_ready = true
	flushed := if !was_ready { m.pending.clone() } else { []string{} }
	if !was_ready {
		m.pending.clear()
	}
	sinks := m.page_sinks.clone()
	m.mu.unlock()
	if flushed.len > 0 {
		for sink in sinks {
			sink(flushed)
		}
	}
	return urls
}

// pending_count returns how many validated links are currently waiting for page readiness.
pub fn (mut m Manager) pending_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.pending.len
}

// rejected_count returns the total number of rejected deep-link deliveries.
pub fn (mut m Manager) rejected_count() int {
	m.mu.lock()
	defer { m.mu.unlock() }
	return m.rejected_cnt
}

// record_rejected records a rejected deep-link reason (such as `foreign_peer`).
pub fn (mut m Manager) record_rejected(reason string) {
	m.mu.lock()
	m.rejected_cnt++
	cbs := m.rejected_cbs.clone()
	m.mu.unlock()
	ev := RejectedDeepLink{
		reason: reason
	}
	for cb in cbs {
		cb(ev)
	}
}

fn (mut m Manager) deliver_validated(links []string, is_cold_start bool) {
	m.mu.lock()
	if is_cold_start || m.current_urls.len == 0 {
		m.current_urls = links.clone()
	} else {
		m.current_urls = links.clone()
	}
	ready := m.page_ready
	listeners := m.listeners.clone()
	sinks := m.page_sinks.clone()
	if !ready {
		for link in links {
			if m.pending.len < max_queued_deep_links {
				m.pending << link
			}
		}
	}
	m.mu.unlock()

	for cb in listeners {
		cb(links)
	}
	if ready {
		for sink in sinks {
			sink(links)
		}
	}
}
