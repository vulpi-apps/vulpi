// Ready-to-use in-app Updater runtime layer for vulpi.updater.
// Connects build-time config (`vulpi.config.json`), ordered templated endpoints,
// Ed25519 VerifyPolicy verification, streaming downloads with progress and
// cancellation, install-format strategies, relaunch, and crash-recovery health
// confirmation.
module updater

import json2
import net.http as nethttp
import net.mbedtls
import net.urllib
import os
import sync
import time

// EndpointVars supplies template substitutions for endpoint URLs:
// `{{target}}`, `{{arch}}`, `{{current_version}}`, and `{{channel}}`.
pub struct EndpointVars {
pub:
	// target is the manifest OS name (`linux`, `darwin`, `windows`).
	target string
	// arch is the manifest CPU architecture (`x86_64`, `aarch64`).
	arch string
	// current_version is the running SemVer string (e.g. `1.0.0`).
	current_version string
	// channel is the active release channel (e.g. `stable`, `beta`).
	channel string
}

// expand_endpoint_template substitutes `{{target}}`, `{{arch}}`,
// `{{current_version}}`, and `{{channel}}` into `template` and verifies
// the resulting URL uses HTTPS with no control characters or unresolved tokens.
pub fn expand_endpoint_template(template string, vars EndpointVars) !string {
	trimmed := template.trim_space()
	if trimmed == '' {
		return error('updater: endpoint template must not be empty')
	}
	expanded := trimmed
		.replace('{{target}}', vars.target)
		.replace('{{arch}}', vars.arch)
		.replace('{{current_version}}', vars.current_version)
		.replace('{{channel}}', vars.channel)
	if expanded.contains('{{') || expanded.contains('}}') {
		return error('updater: endpoint "${expanded}" contains unresolved template placeholder')
	}
	if !expanded.starts_with('https://') || expanded.len == 'https://'.len {
		return error('updater: endpoint "${expanded}" must use https')
	}
	for ch in expanded {
		if ch <= ` ` || ch == 0x7f {
			return error('updater: endpoint contains whitespace or control characters')
		}
	}
	return expanded
}

// ManifestFetchRequest carries parameters for fetching a remote update manifest.
pub struct ManifestFetchRequest {
pub:
	// url is the expanded HTTPS endpoint URL.
	url string
	// headers carries optional custom HTTP request headers.
	headers map[string]string
	// proxy_url optionally routes the request through an HTTP/HTTPS proxy.
	proxy_url string
	// timeout_ms bounds connect/read/write waits in milliseconds.
	timeout_ms int = default_download_timeout_ms
}

// UpdaterTransport abstracts HTTPS manifest fetching and artifact streaming so
// production uses `NetUpdaterTransport` while tests can inject loopback or mock
// transports deterministically.
pub interface UpdaterTransport {
	// fetch_manifest fetches the raw manifest JSON document from `req.url`.
	fetch_manifest(req ManifestFetchRequest) !string
	// stream_get streams an update artifact from `url` over HTTPS into `on_chunk`.
	stream_get(url string, timeout_ms int, on_chunk ChunkReceiver) !int
}

// NetUpdaterTransport is the production HTTPS transport backed by `net.http.fetch`
// with TLS certificate validation, custom headers, optional proxy, and optional
// pinned CA certificate PEM (`verify_ca_pem`, useful for private CAs and tests).
pub struct NetUpdaterTransport {
pub:
	// headers supplies default custom HTTP headers sent with every request.
	headers map[string]string
	// proxy_url optionally routes manifest and artifact requests through a proxy.
	proxy_url string
	// verify_ca_pem optionally provides an in-memory PEM CA certificate for TLS verification.
	verify_ca_pem string
}

// fetch_manifest fetches a manifest over HTTPS with certificate validation enabled.
pub fn (t NetUpdaterTransport) fetch_manifest(req ManifestFetchRequest) !string {
	if !req.url.starts_with('https://') || req.url.len == 'https://'.len {
		return error('updater: manifest url "${req.url}" must use https')
	}
	if t.verify_ca_pem.trim_space() != '' {
		mut merged := t.headers.clone()
		for k, v in req.headers {
			merged[k] = v
		}
		if 'Accept' !in merged && 'accept' !in merged {
			merged['Accept'] = 'application/json'
		}
		mut body_chunks := []u8{}
		body_ptr := &body_chunks
		status := mbedtls_https_get(req.url, t.verify_ca_pem, merged, fn [body_ptr] (chunk []u8, _total i64, _status int) ! {
			unsafe {
				(*body_ptr) << chunk
			}
		})!
		if status < 200 || status >= 300 {
			return error('updater: manifest endpoint returned HTTP ${status}')
		}
		return body_chunks.bytestr()
	}
	timeout := if req.timeout_ms > 0 {
		i64(req.timeout_ms) * time.millisecond
	} else {
		i64(default_download_timeout_ms) * time.millisecond
	}
	mut hdr := nethttp.new_header(key: .accept, value: 'application/json')
	for k, v in t.headers {
		hdr.add_custom(k, v) or {}
	}
	for k, v in req.headers {
		hdr.add_custom(k, v) or {}
	}
	eff_proxy := if req.proxy_url.trim_space() != '' {
		req.proxy_url.trim_space()
	} else {
		t.proxy_url.trim_space()
	}
	mut cfg := nethttp.FetchConfig{
		url:            req.url
		method:         .get
		header:         hdr
		user_agent:     'vulpi-updater/1.0'
		validate:       true
		allow_redirect: true
		max_retries:    0
		read_timeout:   timeout
		write_timeout:  timeout
		on_redirect:    fn (_req &nethttp.Request, nredirects int, new_url string) ! {
			if nredirects > max_https_redirects {
				return error('updater: exceeded maximum HTTPS redirects (${max_https_redirects})')
			}
			if !new_url.starts_with('https://') || new_url.len == 'https://'.len {
				return error('updater: insecure redirect to "${new_url}" denied')
			}
		}
	}
	if eff_proxy != '' {
		cfg.proxy = nethttp.new_http_proxy(eff_proxy)!
	}
	if t.verify_ca_pem.trim_space() != '' {
		cfg.verify = t.verify_ca_pem
		cfg.in_memory_verification = true
	}
	resp := nethttp.fetch(cfg)!
	if resp.status_code < 200 || resp.status_code >= 300 {
		return error('updater: manifest endpoint returned HTTP ${resp.status_code}')
	}
	return resp.body
}

// stream_get streams an artifact over HTTPS with certificate validation, custom
// headers, optional proxy, and HTTPS-only redirect protection.
pub fn (t NetUpdaterTransport) stream_get(url string, timeout_ms int, on_chunk ChunkReceiver) !int {
	if !url.starts_with('https://') || url.len == 'https://'.len {
		return error('updater.download: url "${url}" must use https')
	}
	if t.verify_ca_pem.trim_space() != '' {
		status := mbedtls_https_get(url, t.verify_ca_pem, t.headers, on_chunk)!
		if status >= 400 {
			return error('updater.download: server returned HTTP ${status}')
		}
		return status
	}
	timeout := if timeout_ms > 0 {
		i64(timeout_ms) * time.millisecond
	} else {
		i64(default_download_timeout_ms) * time.millisecond
	}
	mut hdr := nethttp.new_header()
	for k, v in t.headers {
		hdr.add_custom(k, v) or {}
	}
	mut cfg := nethttp.FetchConfig{
		url:                          url
		method:                       .get
		header:                       hdr
		user_agent:                   'vulpi-updater/1.0'
		validate:                     true
		allow_redirect:               true
		max_retries:                  0
		enable_http2:                 t.verify_ca_pem.trim_space() == ''
		read_timeout:                 timeout
		write_timeout:                timeout
		stop_copying_limit:           1
		max_total_decompressed_bytes: 0
		on_redirect:                  fn (_req &nethttp.Request, nredirects int, new_url string) ! {
			if nredirects > max_https_redirects {
				return error('updater.download: exceeded maximum HTTPS redirects (${max_https_redirects})')
			}
			if !new_url.starts_with('https://') || new_url.len == 'https://'.len {
				return error('updater.download: insecure redirect to "${new_url}" denied')
			}
		}
		on_progress_body:             fn [on_chunk] (_req &nethttp.Request, chunk []u8, _body_read_so_far u64, body_expected_size u64, status_code int) ! {
			if status_code >= 300 && status_code < 400 {
				return
			}
			if status_code >= 400 {
				return error('updater.download: server returned HTTP ${status_code}')
			}
			on_chunk(chunk, i64(body_expected_size), status_code)!
		}
	}
	if t.proxy_url.trim_space() != '' {
		cfg.proxy = nethttp.new_http_proxy(t.proxy_url.trim_space())!
	}
	if t.verify_ca_pem.trim_space() != '' {
		cfg.verify = t.verify_ca_pem
		cfg.in_memory_verification = true
	}
	resp := nethttp.fetch(cfg)!
	if resp.status_code >= 400 {
		return error('updater.download: server returned HTTP ${resp.status_code}')
	}
	return resp.status_code
}

// UpdaterConfig configures an in-app `Updater`. Public keys (`pubkey` /
// `trusted_keys`) MUST originate from build-time embedded config or compiled V
// code and must never be accepted from web page input.
pub struct UpdaterConfig {
pub:
	// current_version is the running SemVer application version.
	current_version string
	// channel is the release channel expected by the running build.
	channel string = 'stable'
	// endpoints is the ordered list of HTTPS manifest endpoint URLs or templates.
	endpoints []string
	// pubkey is an optional single raw hex Ed25519 public key (indexed automatically by key_id).
	pubkey string
	// trusted_keys maps `key_id` to hex-encoded raw Ed25519 public keys.
	trusted_keys map[string]string
	// target_platform overrides `current_platform()` (empty uses running OS).
	target_platform string
	// target_arch overrides `current_arch()` (empty uses running CPU arch).
	target_arch string
	// headers supplies optional custom HTTP headers for manifest/download requests.
	headers map[string]string
	// proxy_url optionally configures an HTTP/HTTPS proxy URL.
	proxy_url string
	// timeout_ms bounds network operations in milliseconds.
	timeout_ms int = default_download_timeout_ms
	// max_download_bytes caps streamed artifact size in bytes.
	max_download_bytes i64 = default_max_download_bytes
	// max_validity_sec caps `expires_at - issued_at` on v2 manifests (0 disables cap).
	max_validity_sec i64
	// allow_legacy opts into legacy v1 manifests (false by default: v2 required).
	allow_legacy bool
	// auto_check reflects the `updater.auto_check` setting from `vulpi.config.json`.
	auto_check bool = true
	// dialog reflects the `updater.dialog` setting from `vulpi.config.json`.
	dialog bool
	// staging_dir is where verified update artifacts are staged prior to install.
	staging_dir string
	// state_dir is where `rollback.json` and helper swap scripts are persisted.
	state_dir string
	// target_path is the installed executable or `.app` bundle to replace.
	target_path string
	// now_override fixes the verifier clock in Unix seconds (0 uses system clock).
	now_override i64
	// install_format_override optionally overrides detected install format (for tests).
	install_format_override ?InstallFormatInfo
}

// config_from_embedded builds a validated `UpdaterConfig` from build-time
// embedded `vulpi.config.json` updater fields.
pub fn config_from_embedded(current_version string, endpoints []string, pubkey string, trusted_keys map[string]string, channel string, auto_check bool, dialog bool) !UpdaterConfig {
	eff_channel := if channel.trim_space() != '' { channel.trim_space() } else { 'stable' }
	cfg := UpdaterConfig{
		current_version: current_version.trim_space()
		channel:         eff_channel
		endpoints:       endpoints.clone()
		pubkey:          pubkey.trim_space()
		trusted_keys:    trusted_keys.clone()
		auto_check:      auto_check
		dialog:          dialog
	}
	_ = cfg.resolved_trusted_keys()!
	return cfg
}

// config_from_vulpi_json parses the `updater` section of a `vulpi.config.json`
// document into an `UpdaterConfig`, ensuring the config section takes effect
// end-to-end without requiring the caller to parse JSON manually.
pub fn config_from_vulpi_json(raw_json string, current_version string) !UpdaterConfig {
	root_any := json2.decode[json2.Any](raw_json.trim_space()) or {
		return error('updater: invalid vulpi.config.json: ${err.msg()}')
	}
	root := root_any.as_map()
	upd_any := root['updater'] or {
		return error('updater: vulpi.config.json has no "updater" section')
	}
	upd := upd_any.as_map()

	mut endpoints := []string{}
	if ep_any := upd['endpoints'] {
		for item in ep_any.as_array() {
			if item is string && item.trim_space() != '' {
				endpoints << item.trim_space()
			}
		}
	}
	mut pubkey := ''
	if pk := upd['pubkey'] {
		if pk is string {
			pubkey = pk.trim_space()
		}
	}
	if pubkey == '' {
		if pk := upd['public_key'] {
			if pk is string {
				pubkey = pk.trim_space()
			}
		}
	}
	mut trusted := map[string]string{}
	if tk_any := upd['trusted_keys'] {
		if tk_any is map[string]json2.Any {
			for k, v in tk_any {
				if v is string {
					trusted[k] = v.trim_space()
				}
			}
		}
	}
	mut channel := 'stable'
	if ch := upd['channel'] {
		if ch is string && ch.trim_space() != '' {
			channel = ch.trim_space()
		}
	}
	mut auto_check := true
	if ac := upd['auto_check'] {
		if ac is bool {
			auto_check = ac
		}
	}
	mut dialog := false
	if dlg := upd['dialog'] {
		if dlg is bool {
			dialog = dlg
		}
	}
	mut ver := current_version.trim_space()
	if ver == '' {
		if v := root['version'] {
			if v is string {
				ver = v.trim_space()
			}
		}
	}
	return config_from_embedded(ver, endpoints, pubkey, trusted, channel, auto_check, dialog)
}

// resolved_trusted_keys merges `cfg.trusted_keys` and `cfg.pubkey`, validating
// every public key and key_id. Fails closed if no trusted keys are configured.
pub fn (cfg UpdaterConfig) resolved_trusted_keys() !map[string]string {
	mut out := map[string]string{}
	for kid, pub_hex in cfg.trusted_keys {
		derived := key_id_for_public_key(pub_hex)!
		if derived != kid {
			return error('updater: trusted key_id "${kid}" does not match public key "${derived}"')
		}
		out[kid] = pub_hex.trim_space()
	}
	if cfg.pubkey.trim_space() != '' {
		derived := key_id_for_public_key(cfg.pubkey.trim_space())!
		out[derived] = cfg.pubkey.trim_space()
	}
	if out.len == 0 {
		return error('updater: at least one build-time trusted public key is required')
	}
	return out
}

// verify_policy constructs the verifier-side `VerifyPolicy` derived from the
// running build configuration.
pub fn (cfg UpdaterConfig) verify_policy() VerifyPolicy {
	return VerifyPolicy{
		channel:          if cfg.channel.trim_space() != '' {
			cfg.channel.trim_space()
		} else {
			'stable'
		}
		platform:         if cfg.target_platform.trim_space() != '' {
			cfg.target_platform.trim_space()
		} else {
			current_platform()
		}
		arch:             if cfg.target_arch.trim_space() != '' {
			cfg.target_arch.trim_space()
		} else {
			current_arch()
		}
		now:              cfg.now_override
		max_validity_sec: cfg.max_validity_sec
		allow_legacy:     cfg.allow_legacy
	}
}

// AvailableUpdate describes the verified result of `Updater.check()`.
pub struct AvailableUpdate {
pub:
	// available is true when a verified newer update was found.
	available bool
	// current_version is the running application version.
	current_version string
	// version is the available target version (empty if up to date).
	version string
	// channel is the verified release channel.
	channel string
	// url is the verified HTTPS artifact download URL for the running platform/arch.
	url string
	// sha256 is the verified expected SHA-256 hex digest of the artifact.
	sha256 string
	// platform is the verified target OS.
	platform string
	// arch is the verified target CPU architecture.
	arch string
	// notes holds optional release notes from the manifest.
	notes string
	// pub_date holds optional publication date metadata from the manifest.
	pub_date string
	// endpoint is the expanded endpoint URL that returned the manifest.
	endpoint string
	// manifest is the verified selected `UpdateManifest` (platform-specific when applicable).
	manifest UpdateManifest
	// format describes the detected installation format and update strategy.
	format InstallFormatInfo
}

// UpdateProgressEvent reports download lifecycle and progress notifications.
pub struct UpdateProgressEvent {
pub:
	// event is one of `'started'`, `'progress'`, `'finished'`, or `'cancelled'`.
	event string
	// downloaded is the cumulative bytes written so far.
	downloaded i64
	// total is the expected total bytes (or 0 when unknown).
	total i64
	// version is the target version being downloaded.
	version string
}

// UpdateProgressCallback receives structured download progress events.
pub type UpdateProgressCallback = fn (ev UpdateProgressEvent)

// InstallResult summarizes applying a staged update.
pub struct InstallResult {
pub:
	// installed is true when the update was applied or scheduled for swap.
	installed bool
	// version is the newly installed version.
	version string
	// previous_version is the version running prior to installation.
	previous_version string
	// strategy is the install strategy used (`atomic_swap`, `app_bundle_swap`,
	// `appimage_replace`, `windows_helper_swap`, `installer_exec`, `system_package_manager`).
	strategy string
	// requires_relaunch is true when the app should relaunch to run the new version.
	requires_relaunch bool
	// managed_by_package_manager is true when the OS package manager owns updates.
	managed_by_package_manager bool
	// detail describes the outcome or refusal reason.
	detail string
	// windows_swap_plan is populated on Windows standalone swaps.
	windows_swap_plan ?WindowsSwapPlan
	// installer_plan is populated for Windows NSIS/MSI installer updates.
	installer_plan ?InstallerPlan
}

// CheckOptions overrides per-check request headers, proxy, or timeout without
// ever allowing callers to override build-time public keys or verify policy.
@[params]
pub struct CheckOptions {
pub:
	// headers adds per-request custom HTTP headers.
	headers map[string]string
	// proxy_url optionally overrides the proxy URL for this check.
	proxy_url string
	// timeout_ms optionally overrides the request timeout in milliseconds.
	timeout_ms int
}

// Updater orchestrates end-to-end signed update checking, streaming downloads
// with progress and cancellation, format-aware installation, relaunch, and
// crash-recovery rollback confirmation.
@[heap]
pub struct Updater {
	cfg       UpdaterConfig
	trusted   map[string]string
	transport UpdaterTransport
mut:
	mu        sync.Mutex
	cancelled bool
}

// new_updater creates a production `Updater` backed by `NetUpdaterTransport`.
pub fn new_updater(cfg UpdaterConfig) !&Updater {
	return new_updater_with_transport(cfg, NetUpdaterTransport{
		headers:   cfg.headers.clone()
		proxy_url: cfg.proxy_url
	})
}

// new_updater_with_transport creates an `Updater` using an explicit `transport`.
pub fn new_updater_with_transport(cfg UpdaterConfig, transport UpdaterTransport) !&Updater {
	if !is_semver(cfg.current_version) {
		return error('updater: current_version "${cfg.current_version}" is not semver-ish')
	}
	if cfg.endpoints.len == 0 {
		return error('updater: at least one HTTPS endpoint is required')
	}
	trusted := cfg.resolved_trusted_keys()!
	policy := cfg.verify_policy()
	vars := EndpointVars{
		target:          policy.platform
		arch:            policy.arch
		current_version: cfg.current_version
		channel:         policy.channel
	}
	// Validate all endpoint templates up front so bad config fails early.
	for ep in cfg.endpoints {
		_ = expand_endpoint_template(ep, vars)!
	}
	return &Updater{
		cfg:       cfg
		trusted:   trusted
		transport: transport
	}
}

// config returns a read-only copy of the updater's configuration.
pub fn (u &Updater) config() UpdaterConfig {
	return u.cfg
}

// cancel marks any active download as cancelled so it aborts on the next chunk
// and cleans up its temporary `.part` file.
pub fn (mut u Updater) cancel() {
	u.mu.lock()
	defer { u.mu.unlock() }
	u.cancelled = true
}

// reset_cancel clears the cancellation flag before starting a new download.
pub fn (mut u Updater) reset_cancel() {
	u.mu.lock()
	defer { u.mu.unlock() }
	u.cancelled = false
}

// is_cancelled reports whether `cancel()` has been requested.
pub fn (mut u Updater) is_cancelled() bool {
	u.mu.lock()
	defer { u.mu.unlock() }
	return u.cancelled
}

// detect_format resolves the running installation format and update strategy.
pub fn (u &Updater) detect_format() InstallFormatInfo {
	if ov := u.cfg.install_format_override {
		return ov
	}
	exe := if u.cfg.target_path.trim_space() != '' {
		u.cfg.target_path.trim_space()
	} else {
		os.executable()
	}
	return detect_install_format(exe)
}

// check queries the configured ordered endpoints, verifies the signed manifest
// against the build-derived `VerifyPolicy` and embedded trusted keys, and
// returns an `AvailableUpdate`. Transport failures fail over to the next
// endpoint; cryptographic, platform, downgrade, and expiry failures fail closed
// immediately.
pub fn (mut u Updater) check(opts CheckOptions) !AvailableUpdate {
	policy := u.cfg.verify_policy()
	vars := EndpointVars{
		target:          policy.platform
		arch:            policy.arch
		current_version: u.cfg.current_version
		channel:         policy.channel
	}
	fmt_info := u.detect_format()
	mut merged_headers := u.cfg.headers.clone()
	for k, v in opts.headers {
		merged_headers[k] = v
	}
	timeout_ms := if opts.timeout_ms > 0 { opts.timeout_ms } else { u.cfg.timeout_ms }
	proxy_url := if opts.proxy_url.trim_space() != '' {
		opts.proxy_url.trim_space()
	} else {
		u.cfg.proxy_url
	}

	mut last_fetch_err := ''
	for raw_ep in u.cfg.endpoints {
		url := expand_endpoint_template(raw_ep, vars)!
		body := u.transport.fetch_manifest(ManifestFetchRequest{
			url:        url
			headers:    merged_headers
			proxy_url:  proxy_url
			timeout_ms: timeout_ms
		}) or {
			last_fetch_err = err.msg()
			continue
		}
		// Security & policy verification fails closed immediately (never falls over to another endpoint).
		has_update := verify_manifest_json_with(u.cfg.current_version, body, u.trusted, policy)!
		selected, notes, pub_date := select_platform_manifest(body, policy)!
		if !has_update {
			return AvailableUpdate{
				available:       false
				current_version: u.cfg.current_version
				version:         selected.version
				channel:         selected.channel
				platform:        policy.platform
				arch:            policy.arch
				notes:           notes
				pub_date:        pub_date
				endpoint:        url
				manifest:        selected
				format:          fmt_info
			}
		}
		return AvailableUpdate{
			available:       true
			current_version: u.cfg.current_version
			version:         selected.version
			channel:         selected.channel
			url:             selected.url
			sha256:          selected.sha256.trim_space().to_lower()
			platform:        policy.platform
			arch:            policy.arch
			notes:           notes
			pub_date:        pub_date
			endpoint:        url
			manifest:        selected
			format:          fmt_info
		}
	}
	return error('updater: all ${u.cfg.endpoints.len} endpoint(s) failed: ${last_fetch_err}')
}

// download streams, SHA-256-verifies, and stages the artifact for `update`,
// invoking `on_progress` with lifecycle events and honoring `cancel()`.
pub fn (mut u Updater) download(update AvailableUpdate, on_progress ?UpdateProgressCallback) !StagedUpdate {
	if !update.available {
		return error('updater: no update available to download')
	}
	// Defense in depth: re-verify the manifest against policy and embedded trusted keys.
	policy := u.cfg.verify_policy()
	has_update := verify_signed_with(u.cfg.current_version, update.manifest, u.trusted, policy)!
	if !has_update {
		return error('updater: manifest version ${update.manifest.version} is not newer than ${u.cfg.current_version}')
	}

	u.reset_cancel()
	stage_dir := u.resolved_staging_dir()
	os.mkdir_all(stage_dir)!
	artifact_name := sanitize_artifact_filename(update.url, update.version)
	dl_path := os.join_path(stage_dir, 'dl-${artifact_name}')

	if cb := on_progress {
		cb(UpdateProgressEvent{
			event:      'started'
			downloaded: 0
			total:      0
			version:    update.version
		})
	}

	cancel_transport := CancellableTransport{
		inner:   u.transport
		updater: u
	}
	res := download_with_transport(DownloadConfig{
		url:             update.manifest.url
		expected_sha256: update.manifest.sha256
		dest_path:       dl_path
		timeout_ms:      u.cfg.timeout_ms
		max_bytes:       if u.cfg.max_download_bytes > 0 {
			u.cfg.max_download_bytes
		} else {
			default_max_download_bytes
		}
		on_progress:     fn [on_progress, update] (downloaded i64, total i64) {
			if cb := on_progress {
				cb(UpdateProgressEvent{
					event:      'progress'
					downloaded: downloaded
					total:      total
					version:    update.version
				})
			}
		}
	}, cancel_transport) or {
		if u.is_cancelled() {
			if cb := on_progress {
				cb(UpdateProgressEvent{
					event:      'cancelled'
					downloaded: 0
					total:      0
					version:    update.version
				})
			}
			return error('updater: download cancelled')
		}
		return err
	}

	staged := stage_update(res.path, os.join_path(stage_dir, 'staged'), update.version,
		update.manifest.sha256)!
	os.rm(res.path) or {}
	if cb := on_progress {
		cb(UpdateProgressEvent{
			event:      'finished'
			downloaded: res.bytes_written
			total:      res.bytes_written
			version:    update.version
		})
	}
	return staged
}

// install applies `staged` using the strategy appropriate for the detected
// install format, returning a clear `managed_by_package_manager` result for
// `.deb`, `.rpm`, Flatpak, and Snap installations.
pub fn (mut u Updater) install(staged StagedUpdate) !InstallResult {
	fmt_info := u.detect_format()
	if fmt_info.managed_by_package_manager || !fmt_info.self_updatable {
		return InstallResult{
			installed:                  false
			version:                    staged.version
			previous_version:           u.cfg.current_version
			strategy:                   'system_package_manager'
			requires_relaunch:          false
			managed_by_package_manager: true
			detail:                     fmt_info.reason
		}
	}
	state_dir := u.resolved_state_dir()
	target_path := if u.cfg.target_path.trim_space() != '' {
		u.cfg.target_path.trim_space()
	} else {
		fmt_info.install_root
	}

	if fmt_info.format in [.windows_nsis, .windows_msi] {
		lower_art := staged.artifact_path.to_lower()
		if lower_art.ends_with('.msi') || lower_art.ends_with('.exe') {
			plan := build_installer_plan(staged.artifact_path)!
			return InstallResult{
				installed:                  true
				version:                    staged.version
				previous_version:           u.cfg.current_version
				strategy:                   'installer_exec'
				requires_relaunch:          true
				managed_by_package_manager: false
				detail:                     'prepared ${fmt_info.format} installer plan'
				installer_plan:             plan
			}
		}
	}

	if fmt_info.strategy == 'windows_helper_swap' {
		$if windows {
			os.mkdir_all(state_dir)!
			plan := build_windows_swap_plan(staged.artifact_path, target_path, state_dir,
				os.getpid(), true)!
			os.write_file(plan.helper_script, plan.script_body)!
			// Also persist rollback marker so post-swap crash triggers recovery.
			marker := RollbackMarker{
				previous_version:  u.cfg.current_version
				new_version:       staged.version
				target_path:       target_path
				backup_path:       plan.backup_exe
				pending_verify:    true
				boot_attempts:     0
				max_boot_attempts: 1
				created_at_unix:   time.now().unix()
			}
			os.write_file(os.join_path(state_dir, rollback_marker_file), json2.encode(marker,
				prettify:      true
				indent_string: '  '
			))!
			return InstallResult{
				installed:                  true
				version:                    staged.version
				previous_version:           u.cfg.current_version
				strategy:                   'windows_helper_swap'
				requires_relaunch:          true
				managed_by_package_manager: false
				detail:                     'prepared Windows locked-exe helper swap plan'
				windows_swap_plan:          plan
			}
		}
	}

	_ = apply_atomic_swap(staged, target_path, u.cfg.current_version, state_dir)!
	return InstallResult{
		installed:                  true
		version:                    staged.version
		previous_version:           u.cfg.current_version
		strategy:                   fmt_info.strategy
		requires_relaunch:          true
		managed_by_package_manager: false
		detail:                     'applied update ${staged.version} via ${fmt_info.strategy}'
	}
}

// download_and_install downloads, verifies, stages, and installs `update` in one call.
pub fn (mut u Updater) download_and_install(update AvailableUpdate, on_progress ?UpdateProgressCallback) !InstallResult {
	staged := u.download(update, on_progress)!
	return u.install(staged)
}

// check_startup_rollback inspects the rollback marker in `state_dir` at startup
// and restores the previous version if the prior boot failed health confirmation.
pub fn (u &Updater) check_startup_rollback() !RollbackRecoveryResult {
	return check_and_recover_rollback(u.resolved_state_dir())
}

// confirm_healthy marks the newly launched version healthy, clearing the
// rollback marker and backup artifact.
pub fn (u &Updater) confirm_healthy() ! {
	confirm_update_healthy(u.resolved_state_dir())!
}

// build_relaunch_command returns the executable and argv used to relaunch the
// updated application.
pub fn (u &Updater) build_relaunch_command() ![]string {
	fmt_info := u.detect_format()
	target := if u.cfg.target_path.trim_space() != '' {
		u.cfg.target_path.trim_space()
	} else if fmt_info.install_root != '' {
		fmt_info.install_root
	} else {
		os.executable()
	}
	if target == '' {
		return error('updater: cannot determine executable path for relaunch')
	}
	if fmt_info.format == .macos_app_bundle && target.to_lower().ends_with('.app') {
		return ['open', '-n', target]
	}
	return [target]
}

// relaunch starts a detached instance of the updated application binary/bundle.
pub fn (u &Updater) relaunch() ! {
	cmd := u.build_relaunch_command()!
	mut p := os.new_process(cmd[0])
	if cmd.len > 1 {
		p.set_args(cmd[1..])
	}
	p.run()
}

fn (u &Updater) resolved_staging_dir() string {
	if u.cfg.staging_dir.trim_space() != '' {
		return u.cfg.staging_dir.trim_space()
	}
	return os.join_path(os.temp_dir(), 'vulpi-updater-stage')
}

fn (u &Updater) resolved_state_dir() string {
	if u.cfg.state_dir.trim_space() != '' {
		return u.cfg.state_dir.trim_space()
	}
	return os.join_path(os.temp_dir(), 'vulpi-updater-state')
}

struct CancellableTransport {
	inner UpdaterTransport
mut:
	updater &Updater
}

fn (t CancellableTransport) stream_get(url string, timeout_ms int, on_chunk ChunkReceiver) !int {
	mut upd := t.updater
	return t.inner.stream_get(url, timeout_ms, fn [mut upd, on_chunk] (chunk []u8, total i64, status_code int) ! {
		if upd.is_cancelled() {
			return error('updater: download cancelled')
		}
		on_chunk(chunk, total, status_code)!
	})
}

fn select_platform_manifest(manifest_json string, policy VerifyPolicy) !(UpdateManifest, string, string) {
	m := json2.decode[UpdateManifest](manifest_json) or {
		return error('updater: invalid manifest JSON: ${err.msg()}')
	}
	root_any := json2.decode[json2.Any](manifest_json.trim_space()) or {
		return error('updater: invalid manifest JSON: ${err.msg()}')
	}
	root := root_any.as_map()
	notes := if n := root['notes'] {
		if n is string { n } else { '' }
	} else {
		''
	}
	pub_date := if pd := root['pub_date'] {
		if pd is string { pd } else { '' }
	} else {
		''
	}
	if m.format_version == manifest_format_v2 {
		if m.platform == policy.platform && m.arch == policy.arch {
			return m, notes, pub_date
		}
		if plats_any := root['platforms'] {
			key := '${policy.platform}-${policy.arch}'
			entries := plats_any.as_map()
			if entry := entries[key] {
				pm_obj := entry.as_map()
				plat_ch := if ch := pm_obj['channel'] {
					if ch is string && ch.trim_space() != '' { ch } else { m.channel }
				} else {
					m.channel
				}
				pm := platform_entry_manifest(m, key, pm_obj, plat_ch)!
				return pm, notes, pub_date
			}
		}
		return error('updater: manifest has no artifact for ${policy.platform}-${policy.arch}')
	}
	// Legacy v1 manifest: prefer matching platform entry if present.
	if plats_any := root['platforms'] {
		key := '${policy.platform}-${policy.arch}'
		entries := plats_any.as_map()
		if entry := entries[key] {
			pm_obj := entry.as_map()
			plat_ch := if ch := pm_obj['channel'] {
				if ch is string && ch.trim_space() != '' { ch } else { m.channel }
			} else {
				m.channel
			}
			pm := platform_entry_manifest(m, key, pm_obj, plat_ch)!
			return pm, notes, pub_date
		}
	}
	return m, notes, pub_date
}

fn sanitize_artifact_filename(url string, version string) string {
	no_query := url.all_before('?')
	base := no_query.all_after_last('/')
	mut clean := []u8{}
	for ch in base {
		is_ok := (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || (ch >= `0` && ch <= `9`)
			|| ch == `.` || ch == `-` || ch == `_`
		if is_ok {
			clean << ch
		}
	}
	name := clean.bytestr().trim('.')
	if name == '' {
		return 'update-${version}.bin'
	}
	return name
}

// mbedtls_https_get performs a TLS-verified HTTPS/1.1 GET against a pinned PEM
// CA certificate using mbedTLS directly so custom CAs work uniformly across
// Linux, macOS, and Windows (where SChannel ignores in-memory PEM roots).
fn mbedtls_https_get(raw_url string, ca_pem string, headers map[string]string, on_chunk ChunkReceiver) !int {
	parsed := urllib.parse(raw_url)!
	if parsed.scheme != 'https' {
		return error('updater: url "${raw_url}" must use https')
	}
	host := parsed.hostname()
	if host == '' {
		return error('updater: url "${raw_url}" has empty host')
	}
	port_str := parsed.port()
	port := if port_str != '' { port_str.int() } else { 443 }
	mut target := parsed.path
	if target == '' {
		target = '/'
	}
	if parsed.raw_query != '' {
		target = '${target}?${parsed.raw_query}'
	}
	host_hdr := if port_str != '' { '${host}:${port}' } else { host }

	mut conn := mbedtls.new_ssl_conn(mbedtls.SSLConnectConfig{
		verify:                 ca_pem
		validate:               true
		in_memory_verification: true
	})!
	conn.dial(host, port)!
	defer { conn.shutdown() or {} }

	mut req_buf := 'GET ${target} HTTP/1.1\r\nHost: ${host_hdr}\r\nUser-Agent: vulpi-updater/1.0\r\nConnection: close\r\n'
	for k, v in headers {
		req_buf += '${k}: ${v}\r\n'
	}
	req_buf += '\r\n'
	conn.write_string(req_buf)!

	mut raw_hdr := []u8{}
	mut initial_body := []u8{}
	mut hdr_done := false
	mut buf := []u8{len: 16384}
	for !hdr_done {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		raw_hdr << buf[..n]
		hdr_text := raw_hdr.bytestr()
		if sep := hdr_text.index('\r\n\r\n') {
			initial_body = raw_hdr[sep + 4..].clone()
			raw_hdr = raw_hdr[..sep].clone()
			hdr_done = true
			break
		}
		if raw_hdr.len > 65536 {
			return error('updater: HTTP response header exceeds 64 KiB')
		}
	}
	if !hdr_done {
		return error('updater: incomplete HTTP response header')
	}
	status_code, resp_headers := parse_http_response_headers(raw_hdr.bytestr())!
	if status_code >= 400 {
		return error('updater: server returned HTTP ${status_code}')
	}
	total := if cl := resp_headers['content-length'] { cl.i64() } else { i64(0) }
	if initial_body.len > 0 {
		on_chunk(initial_body, total, status_code)!
	}
	for {
		n := conn.read(mut buf) or { break }
		if n <= 0 {
			break
		}
		on_chunk(buf[..n], total, status_code)!
	}
	return status_code
}
