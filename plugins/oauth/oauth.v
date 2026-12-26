// Module vulpi.plugins.oauth provides a system-browser OAuth 2.0 PKCE
// (RFC 7636 `S256`) authorization contract and state machine for Vulpi.
//
// Security properties:
//   - Generates cryptographically random `code_verifier` and `state` values.
//   - Derives `code_challenge` with SHA-256 (`code_challenge_method=S256`).
//   - Enforces HTTPS provider endpoints (loopback `http://127.0.0.1` /
//     `http://localhost` permitted for local test providers only).
//   - Enforces loopback redirect URIs (`127.0.0.1`, `[::1]`, `localhost`).
//   - Verifies `state` with constant-time comparison to block CSRF attacks.
module oauth

import crypto.rand
import crypto.subtle
import encoding.base64
import net.urllib
import x.oauth2

// FlowState tracks the lifecycle of an OAuth PKCE authorization session.
pub enum FlowState {
	created
	awaiting_callback
	code_received
	exchanged
	failed
}

// ProviderConfig configures an OAuth 2.0 PKCE provider and loopback redirect.
pub struct ProviderConfig {
pub:
	// client_id is the public OAuth client identifier.
	client_id string
	// auth_endpoint is the authorization URL (https:// required outside loopback).
	auth_endpoint string
	// token_endpoint is the token exchange URL (https:// required outside loopback).
	token_endpoint string
	// redirect_uri is the loopback callback URL (e.g. `http://127.0.0.1:<port>/callback`).
	redirect_uri string
	// scopes lists requested OAuth scopes.
	scopes []string
}

// AuthorizationRequest holds the generated browser URL and PKCE parameters.
pub struct AuthorizationRequest {
pub:
	// url is the complete authorization URL to open in the system browser.
	url string
	// state is the CSRF protection token sent and verified on callback.
	state string
	// code_verifier is the high-entropy PKCE verifier retained locally.
	code_verifier string
	// code_challenge is the SHA-256 base64url digest of `code_verifier`.
	code_challenge string
	// code_challenge_method is always `S256`.
	code_challenge_method string
}

// CallbackResult holds the verified authorization code and state from callback.
pub struct CallbackResult {
pub:
	// code is the authorization code returned by the provider.
	code string
	// state is the verified CSRF state token.
	state string
}

// TokenExchangeRequest describes the payload to exchange `code` at `token_endpoint`.
pub struct TokenExchangeRequest {
pub:
	// grant_type is `authorization_code`.
	grant_type string
	// client_id is the public OAuth client identifier.
	client_id string
	// code is the authorization code received from the callback.
	code string
	// redirect_uri is the exact loopback redirect URI used during authorization.
	redirect_uri string
	// code_verifier is the PKCE verifier paired with `code_challenge`.
	code_verifier string
	// token_endpoint is the validated token endpoint URL.
	token_endpoint string
}

// OAuthFlow implements the PKCE authorization state machine.
pub struct OAuthFlow {
pub:
	// config is the validated OAuth provider configuration.
	config ProviderConfig
pub mut:
	// state tracks the current step of the authorization flow.
	state FlowState = .created
	// expected_state holds the CSRF state token when awaiting callback.
	expected_state string
	// code_verifier holds the secret PKCE verifier for token exchange.
	code_verifier string
	// code_challenge holds the S256 challenge derived from `code_verifier`.
	code_challenge string
	// authorization_code stores the verified code received on callback.
	authorization_code string
	// last_error stores the error description when `state == .failed`.
	last_error string
}

// base64url_no_pad encodes `bytes` using unpadded URL-safe base64 (RFC 7636).
pub fn base64url_no_pad(bytes []u8) string {
	return base64.url_encode(bytes)
}

// compute_s256_challenge computes the RFC 7636 `S256` PKCE challenge for `verifier`
// using V's stdlib `x.oauth2` PKCE implementation.
pub fn compute_s256_challenge(verifier string) string {
	return oauth2.Pkce{
		code_verifier: verifier
	}.challenge()
}

// generate_code_verifier creates a 43-character cryptographically random PKCE verifier
// via `x.oauth2.new_pkce()`.
pub fn generate_code_verifier() !string {
	pkce := oauth2.new_pkce()!
	return pkce.code_verifier
}

// generate_state creates a cryptographically random OAuth CSRF `state` token.
pub fn generate_state() !string {
	bytes := rand.bytes(24)!
	return base64url_no_pad(bytes)
}

// validate_provider_config validates endpoints, client ID, and loopback redirect URI.
pub fn validate_provider_config(cfg ProviderConfig) ! {
	if cfg.client_id.trim_space() == '' {
		return error('vulpi.plugins.oauth: client_id must not be empty')
	}
	validate_endpoint_url(cfg.auth_endpoint, 'auth_endpoint')!
	validate_endpoint_url(cfg.token_endpoint, 'token_endpoint')!
	validate_loopback_redirect_uri(cfg.redirect_uri)!
}

// validate_endpoint_url ensures an OAuth endpoint uses HTTPS (or loopback HTTP for tests).
fn validate_endpoint_url(raw string, label string) ! {
	if raw.trim_space() == '' {
		return error('vulpi.plugins.oauth: ${label} must not be empty')
	}
	u := urllib.parse(raw) or {
		return error('vulpi.plugins.oauth: invalid ${label} URL: ${err.msg()}')
	}
	scheme := u.scheme.to_lower()
	host := u.hostname().to_lower()
	if scheme == 'https' {
		if host == '' {
			return error('vulpi.plugins.oauth: ${label} must include a host')
		}
		return
	}
	if scheme == 'http' && is_loopback_host(host) {
		return
	}
	return error('vulpi.plugins.oauth: ${label} must use https:// (got "${scheme}")')
}

// validate_loopback_redirect_uri ensures `redirect_uri` targets loopback HTTP.
pub fn validate_loopback_redirect_uri(raw string) ! {
	if raw.trim_space() == '' {
		return error('vulpi.plugins.oauth: redirect_uri must not be empty')
	}
	u := urllib.parse(raw) or {
		return error('vulpi.plugins.oauth: invalid redirect_uri: ${err.msg()}')
	}
	scheme := u.scheme.to_lower()
	host := u.hostname().to_lower()
	if scheme != 'http' || !is_loopback_host(host) {
		return error('vulpi.plugins.oauth: redirect_uri must target http://127.0.0.1 or http://localhost') // DevSkim: ignore DS137138 (loopback redirect check)
	}
}

fn is_loopback_host(host string) bool {
	return host == '127.0.0.1' || host == 'localhost' || host == '::1' || host == '[::1]'
}

// new_flow validates `cfg` and returns an `OAuthFlow` in `.created` state.
pub fn new_flow(cfg ProviderConfig) !OAuthFlow {
	validate_provider_config(cfg)!
	return OAuthFlow{
		config: cfg
	}
}

// start_authorization generates PKCE `S256` + CSRF `state` parameters, builds
// the browser authorization URL, and transitions to `.awaiting_callback`.
pub fn (mut f OAuthFlow) start_authorization() !AuthorizationRequest {
	if f.state != .created {
		return error('vulpi.plugins.oauth: flow must be in created state to start authorization')
	}
	verifier := generate_code_verifier()!
	state := generate_state()!
	return f.start_authorization_with(verifier, state)
}

// start_authorization_with initializes the flow with caller-provided PKCE
// `verifier` and `state` (primarily for deterministic testing).
pub fn (mut f OAuthFlow) start_authorization_with(verifier string, state string) !AuthorizationRequest {
	if f.state != .created {
		return error('vulpi.plugins.oauth: flow must be in created state to start authorization')
	}
	if verifier.len < 43 || verifier.len > 128 {
		return error('vulpi.plugins.oauth: PKCE code_verifier length must be 43..128')
	}
	if state.trim_space() == '' {
		return error('vulpi.plugins.oauth: state must not be empty')
	}
	challenge := compute_s256_challenge(verifier)
	f.code_verifier = verifier
	f.code_challenge = challenge
	f.expected_state = state
	f.state = .awaiting_callback

	sep := if f.config.auth_endpoint.contains('?') { '&' } else { '?' }
	mut query_parts := [
		'response_type=code',
		'client_id=${urllib.query_escape(f.config.client_id)}',
		'redirect_uri=${urllib.query_escape(f.config.redirect_uri)}',
		'state=${urllib.query_escape(state)}',
		'code_challenge=${urllib.query_escape(challenge)}',
		'code_challenge_method=S256',
	]
	if f.config.scopes.len > 0 {
		query_parts << 'scope=${urllib.query_escape(f.config.scopes.join(' '))}'
	}
	full_url := '${f.config.auth_endpoint}${sep}${query_parts.join('&')}'
	return AuthorizationRequest{
		url:                   full_url
		state:                 state
		code_verifier:         verifier
		code_challenge:        challenge
		code_challenge_method: 'S256'
	}
}

// handle_callback validates callback query `params` against `expected_state`
// (CSRF check) and captures the authorization `code`.
pub fn (mut f OAuthFlow) handle_callback(params map[string]string) !CallbackResult {
	if f.state != .awaiting_callback {
		return error('vulpi.plugins.oauth: flow is not awaiting callback')
	}
	if err_code := params['error'] {
		desc := params['error_description'] or { err_code }
		f.state = .failed
		f.last_error = desc
		return error('vulpi.plugins.oauth: provider error: ${desc}')
	}
	got_state := params['state'] or { '' }
	if !constant_time_eq(got_state, f.expected_state) {
		f.state = .failed
		f.last_error = 'state mismatch'
		return error('vulpi.plugins.oauth: CSRF state mismatch')
	}
	code := (params['code'] or { '' }).trim_space()
	if code == '' {
		f.state = .failed
		f.last_error = 'missing authorization code'
		return error('vulpi.plugins.oauth: callback missing authorization code')
	}
	f.authorization_code = code
	f.state = .code_received
	return CallbackResult{
		code:  code
		state: got_state
	}
}

// build_token_exchange builds the `TokenExchangeRequest` after callback verification.
pub fn (f OAuthFlow) build_token_exchange() !TokenExchangeRequest {
	if f.state != .code_received {
		return error('vulpi.plugins.oauth: authorization code not received yet')
	}
	return TokenExchangeRequest{
		grant_type:     'authorization_code'
		client_id:      f.config.client_id
		code:           f.authorization_code
		redirect_uri:   f.config.redirect_uri
		code_verifier:  f.code_verifier
		token_endpoint: f.config.token_endpoint
	}
}

// mark_exchanged transitions the flow from `.code_received` to `.exchanged`.
pub fn (mut f OAuthFlow) mark_exchanged() ! {
	if f.state != .code_received {
		return error('vulpi.plugins.oauth: cannot mark exchanged before code_received')
	}
	f.state = .exchanged
}

// constant_time_eq compares two strings in constant time relative to length.
fn constant_time_eq(a string, b string) bool {
	if a.len != b.len || a.len == 0 {
		return false
	}
	return subtle.constant_time_compare(a.bytes(), b.bytes()) == 1
}

// state_name returns the string label of a `FlowState`.
pub fn state_name(s FlowState) string {
	return match s {
		.created { 'created' }
		.awaiting_callback { 'awaiting_callback' }
		.code_received { 'code_received' }
		.exchanged { 'exchanged' }
		.failed { 'failed' }
	}
}
