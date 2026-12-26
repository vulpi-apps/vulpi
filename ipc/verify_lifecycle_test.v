module ipc

import vulpi.capabilities
import x.verify

// MultiWindowIpcState models the finite lifecycle of a Vulpi application with
// two windows (`main` authorized for `app.ping`, `untrusted` never authorized
// for `app.secret`), pending IPC requests, cancellation tombstones, and a
// streaming channel run (`IPC-8`).
enum AppPhase {
	init
	running
	shutting_down
	stopped
}

struct MultiWindowIpcState {
	phase               AppPhase
	main_open           bool
	untrusted_open      bool
	req_pending         bool
	req_cancelled       bool
	stream_active       bool
	stream_terminals    int
	unauthorized_ran    bool
	dispatched_inactive bool
}

enum LifecycleAct {
	start_app
	open_untrusted
	dispatch_main_ping
	dispatch_untrusted_secret
	complete_req
	cancel_req
	begin_stream
	finish_stream
	begin_shutdown
	finish_shutdown
	restart_from_stopped
}

fn ipc_model_init() MultiWindowIpcState {
	return MultiWindowIpcState{
		phase: .init
	}
}

fn ipc_model_actions(_ MultiWindowIpcState) []LifecycleAct {
	return [
		LifecycleAct.start_app,
		.open_untrusted,
		.dispatch_main_ping,
		.dispatch_untrusted_secret,
		.complete_req,
		.cancel_req,
		.begin_stream,
		.finish_stream,
		.begin_shutdown,
		.finish_shutdown,
		.restart_from_stopped,
	]
}

fn ipc_model_perms() capabilities.PermissionSet {
	mut ps := capabilities.new_permission_set()
	ps.grant(capabilities.Capability{
		window:  'main'
		command: 'app.ping'
		scopes:  ['vulpi://app']
	})
	return ps
}

fn ipc_model_step_with(s MultiWindowIpcState, a LifecycleAct, enforce_caps bool, enforce_single_terminal bool) ?MultiWindowIpcState {
	perms := ipc_model_perms()
	match a {
		.start_app {
			if s.phase != .init {
				return none
			}
			return MultiWindowIpcState{
				...s
				phase:     .running
				main_open: true
			}
		}
		.open_untrusted {
			if s.phase != .running || s.untrusted_open {
				return none
			}
			return MultiWindowIpcState{
				...s
				untrusted_open: true
			}
		}
		.dispatch_main_ping {
			if s.phase != .running || !s.main_open || s.req_pending || s.req_cancelled {
				return none
			}
			if enforce_caps && !perms.check('app.ping', 'main', 'vulpi://app') {
				return none
			}
			return MultiWindowIpcState{
				...s
				req_pending: true
			}
		}
		.dispatch_untrusted_secret {
			if s.phase != .running || !s.untrusted_open {
				return none
			}
			allowed := if enforce_caps {
				perms.check('app.secret', 'untrusted', 'vulpi://app')
			} else {
				true
			}
			if !allowed {
				// Rejected cleanly; state unchanged (modelled as disabled transition).
				return none
			}
			return MultiWindowIpcState{
				...s
				unauthorized_ran: true
			}
		}
		.complete_req {
			if !s.req_pending || s.req_cancelled {
				return none
			}
			return MultiWindowIpcState{
				...s
				req_pending: false
			}
		}
		.cancel_req {
			if !s.req_pending && !s.stream_active {
				return none
			}
			mut next_terms := s.stream_terminals
			if s.stream_active {
				next_terms++
			}
			return MultiWindowIpcState{
				...s
				req_pending:      false
				req_cancelled:    s.req_pending || s.req_cancelled
				stream_active:    false
				stream_terminals: next_terms
			}
		}
		.begin_stream {
			if s.phase != .running || s.stream_active || s.stream_terminals > 0 {
				return none
			}
			return MultiWindowIpcState{
				...s
				stream_active: true
			}
		}
		.finish_stream {
			if enforce_single_terminal {
				if !s.stream_active {
					return none
				}
				return MultiWindowIpcState{
					...s
					stream_active:    false
					stream_terminals: s.stream_terminals + 1
				}
			}
			// Mutant: allows a stale completion after stream already terminated.
			if s.stream_terminals == 0 && !s.stream_active {
				return none
			}
			if s.stream_terminals >= 2 {
				return none
			}
			return MultiWindowIpcState{
				...s
				stream_active:    false
				stream_terminals: s.stream_terminals + 1
			}
		}
		.begin_shutdown {
			if s.phase != .running {
				return none
			}
			mut next_terms := s.stream_terminals
			if s.stream_active {
				next_terms++
			}
			return MultiWindowIpcState{
				...s
				phase:            .shutting_down
				req_pending:      false
				stream_active:    false
				stream_terminals: next_terms
			}
		}
		.finish_shutdown {
			if s.phase != .shutting_down {
				return none
			}
			return MultiWindowIpcState{
				...s
				phase:          .stopped
				main_open:      false
				untrusted_open: false
				req_pending:    false
				stream_active:  false
			}
		}
		.restart_from_stopped {
			if s.phase != .stopped {
				return none
			}
			return ipc_model_init()
		}
	}
}

fn ipc_model_step(s MultiWindowIpcState, a LifecycleAct) ?MultiWindowIpcState {
	return ipc_model_step_with(s, a, true, true)
}

fn ipc_model_key(s MultiWindowIpcState) string {
	return '${int(s.phase)},${s.main_open},${s.untrusted_open},${s.req_pending},${s.req_cancelled},${s.stream_active},${s.stream_terminals},${s.unauthorized_ran},${s.dispatched_inactive}'
}

fn ipc_model_check(s MultiWindowIpcState) []string {
	mut violations := []string{}
	if s.unauthorized_ran {
		violations << 'unauthorized command executed across window boundary'
	}
	if s.dispatched_inactive {
		violations << 'command dispatched while app was not running'
	}
	if s.req_pending && s.req_cancelled {
		violations << 'cancelled request remained pending'
	}
	if s.stream_terminals > 1 {
		violations << 'duplicate terminal stream frame emitted (IPC-8 violation)'
	}
	if s.phase == .stopped && (s.main_open || s.untrusted_open || s.req_pending || s.stream_active) {
		violations << 'stopped app retained open window or active IPC work'
	}
	return violations
}

fn test_verify_multi_window_ipc_lifecycle_safety_and_liveness() {
	model := verify.Model[MultiWindowIpcState, LifecycleAct]{
		init:    ipc_model_init
		actions: ipc_model_actions
		step:    ipc_model_step
		key:     ipc_model_key
		check:   ipc_model_check
	}
	// Safety + deadlock-freedom across the entire reachable state space.
	proof := verify.explore(model, verify.Options{
		max_states: 2000
		max_depth:  32
		deadlock:   true
	})
	proof.assert_proved()
	assert proof.stats.states > 10

	// Liveness: under weak fairness, once shutdown begins it always reaches `.stopped`.
	live := verify.liveness(model, verify.leads_to(fn (s MultiWindowIpcState) bool {
		return s.phase == .shutting_down
	}, fn (s MultiWindowIpcState) bool {
		return s.phase == .stopped
	}), verify.LivenessOptions{
		max_states: 2000
		max_depth:  32
		fairness:   .weak
	})
	live.assert_proved()

	// Mutation gate: prove both security and IPC-8 faults are killed.
	mutants := [
		verify.mutate_step(model, 'bypass capability check', fn (s MultiWindowIpcState, a LifecycleAct) ?MultiWindowIpcState {
			return ipc_model_step_with(s, a, false, true)
		}),
		verify.mutate_step(model, 'allow duplicate stream terminal frame', fn (s MultiWindowIpcState, a LifecycleAct) ?MultiWindowIpcState {
			return ipc_model_step_with(s, a, true, false)
		}),
	]
	report := verify.breaks(mutants, verify.Options{
		max_states: 2000
		max_depth:  32
		deadlock:   true
	})
	report.assert_all_killed()
}

fn test_verify_router_matches_single_terminal_and_cancel_invariants() {
	// Exercise the real Router against the exact invariants verified above.
	mut router := new_router()
	tok := router.begin_stream('chan-1')!
	assert router.is_stream_active('chan-1', tok)
	assert router.finish_stream('chan-1', tok, .end)
	assert !router.finish_stream('chan-1', tok, .end)
	assert !router.finish_stream('chan-1', tok, .cancelled)
	assert !router.is_stream_active('chan-1', tok)

	msg := new_message('req-1', 'app.ping', '{}')
	router.track(msg)!
	assert router.cancel('req-1')
	assert !router.is_pending('req-1')
	assert router.is_cancelled('req-1')
	if _ := router.complete(msg) {
		assert false, 'cancelled request must never complete'
	}
}
