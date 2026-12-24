module confinement

import os
import sync

#flag windows -ladvapi32
#include <windows.h>

const job_object_extended_limit_info = 9
const job_object_limit_process_time = u32(0x00000002)
const job_object_limit_active_process = u32(0x00000008)
const job_object_limit_process_memory = u32(0x00000100)
const job_object_limit_kill_on_job_close = u32(0x00002000)
const process_all_access_win = u32(0x001f0fff)
const token_duplicate_win = u32(0x0002)
const token_impersonate_win = u32(0x0004)
const token_query_win = u32(0x0008)
const token_adjust_privileges_win = u32(0x0020)
const disable_max_privilege_win = u32(0x0001)

@[typedef]
struct C.JOBOBJECT_BASIC_LIMIT_INFORMATION {
mut:
	PerProcessUserTimeLimit i64
	PerJobUserTimeLimit     i64
	LimitFlags              u32
	MinimumWorkingSetSize   uint
	MaximumWorkingSetSize   uint
	ActiveProcessLimit      u32
	Affinity                uint
	PriorityClass           u32
	SchedulingClass         u32
}

@[typedef]
struct C.IO_COUNTERS {
mut:
	ReadOperationCount  u64
	WriteOperationCount u64
	OtherOperationCount u64
	ReadTransferCount   u64
	WriteTransferCount  u64
	OtherTransferCount  u64
}

@[typedef]
struct C.JOBOBJECT_EXTENDED_LIMIT_INFORMATION {
mut:
	BasicLimitInformation C.JOBOBJECT_BASIC_LIMIT_INFORMATION
	IoInfo                C.IO_COUNTERS
	ProcessMemoryLimit    uint
	JobMemoryLimit        uint
	PeakProcessMemoryUsed uint
	PeakJobMemoryUsed     uint
}

fn C.CreateJobObjectW(lpJobAttributes voidptr, lpName &u16) voidptr
fn C.SetInformationJobObject(hJob voidptr, JobObjectInformationClass i32, lpJobObjectInformation voidptr, cbJobObjectInformationLength u32) bool
fn C.AssignProcessToJobObject(hJob voidptr, hProcess voidptr) bool
fn C.TerminateJobObject(hJob voidptr, uExitCode u32) bool
fn C.TerminateProcess(hProcess voidptr, uExitCode u32) bool
fn C.OpenProcess(dwDesiredAccess u32, bInheritHandle bool, dwProcessId u32) voidptr
fn C.GetCurrentProcess() voidptr
fn C.OpenProcessToken(ProcessHandle voidptr, DesiredAccess u32, TokenHandle &voidptr) bool
fn C.AdjustTokenPrivileges(TokenHandle voidptr, DisableAllPrivileges bool, NewState voidptr, BufferLength u32, PreviousState voidptr, ReturnLength &u32) bool
fn C.CreateRestrictedToken(ExistingTokenHandle voidptr, Flags u32, DisableSidCount u32, SidsToDisable voidptr, DeletePrivilegeCount u32, PrivilegesToDelete voidptr, RestrictedSidCount u32, SidsToRestrict voidptr, NewTokenHandle &voidptr) bool
fn C.ImpersonateLoggedOnUser(hToken voidptr) bool
fn C.CloseHandle(hObject voidptr) bool
fn C.GetLastError() u32

@[heap]
struct WinJobRegistry {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	jobs map[int]voidptr
}

const g_win_jobs = &WinJobRegistry{
	mu: sync.new_mutex()
}

// platform_capabilities reports Windows Job Object and restricted-token support.
fn platform_capabilities() ConfinementCapabilities {
	return ConfinementCapabilities{
		os:                     'windows'
		process_groups:         true
		job_objects:            true
		restricted_token:       true
		app_container_strategy: 'win32_job_kill_on_close+restricted_token'
	}
}

// platform_validate_policy performs Windows-specific policy validation.
fn platform_validate_policy(_policy ConfinementPolicy) ! {}

// platform_check_policy_support verifies Windows confinement capabilities.
fn platform_check_policy_support(policy ConfinementPolicy, caps ConfinementCapabilities) ! {
	if policy.mandatory && !caps.job_objects {
		return IError(ConfinementError{
			reason:  .unsupported_os
			message: 'vulpi.plugins.confinement: mandatory confinement requires Windows Job Objects'
		})
	}
	for rule in expand_path_rules(policy) {
		if rule.required && !os.exists(rule.path) {
			return IError(ConfinementError{
				reason:  .rule_path_missing
				path:    rule.path
				message: 'vulpi.plugins.confinement: required confinement path does not exist: "${rule.path}"'
			})
		}
	}
}

// platform_terminate_process_group terminates the Windows Job Object tracked for
// `pgid` via `TerminateJobObject`, falling back to `OpenProcess` + `TerminateProcess`
// only when no tracked job handle exists or `TerminateJobObject` fails.
fn platform_terminate_process_group(pgid int) ! {
	mut reg := unsafe { g_win_jobs }
	reg.mu.lock()
	job := reg.jobs[pgid] or { unsafe { nil } }
	if !isnil(job) {
		reg.jobs.delete(pgid)
	}
	reg.mu.unlock()
	if !isnil(job) {
		ok := C.TerminateJobObject(job, 1)
		err_code := C.GetLastError()
		C.CloseHandle(job)
		if ok {
			return
		}
		proc := C.OpenProcess(process_all_access_win, false, u32(pgid))
		if isnil(proc) {
			return error('vulpi.plugins.confinement: TerminateJobObject(${pgid}) failed: win32 error ${err_code}')
		}
		defer { C.CloseHandle(proc) }
		if !C.TerminateProcess(proc, 1) {
			return error('vulpi.plugins.confinement: TerminateProcess(${pgid}) failed: win32 error ${C.GetLastError()}')
		}
		return
	}
	proc := C.OpenProcess(process_all_access_win, false, u32(pgid))
	if isnil(proc) {
		return error('vulpi.plugins.confinement: OpenProcess(${pgid}) failed: win32 error ${C.GetLastError()}')
	}
	defer { C.CloseHandle(proc) }
	if !C.TerminateProcess(proc, 1) {
		return error('vulpi.plugins.confinement: TerminateProcess(${pgid}) failed: win32 error ${C.GetLastError()}')
	}
}

fn apply_windows_restricted_token() ! {
	mut proc_tok := unsafe { nil }
	access := token_adjust_privileges_win | token_duplicate_win | token_query_win | token_impersonate_win
	if !C.OpenProcessToken(C.GetCurrentProcess(), access, &proc_tok) {
		return error('vulpi.plugins.confinement: OpenProcessToken failed: win32 error ${C.GetLastError()}')
	}
	defer { C.CloseHandle(proc_tok) }

	mut restricted_tok := unsafe { nil }
	if !C.CreateRestrictedToken(proc_tok, disable_max_privilege_win, 0, unsafe { nil }, 0,
		unsafe { nil }, 0, unsafe { nil }, &restricted_tok)
	{
		return error('vulpi.plugins.confinement: CreateRestrictedToken failed: win32 error ${C.GetLastError()}')
	}
	defer { C.CloseHandle(restricted_tok) }

	mut ret_len := u32(0)
	if !C.AdjustTokenPrivileges(proc_tok, true, unsafe { nil }, 0, unsafe { nil }, &ret_len) {
		return error('vulpi.plugins.confinement: AdjustTokenPrivileges failed: win32 error ${C.GetLastError()}')
	}
	if !C.ImpersonateLoggedOnUser(restricted_tok) {
		return error('vulpi.plugins.confinement: ImpersonateLoggedOnUser failed: win32 error ${C.GetLastError()}')
	}
}

// platform_apply_current_process binds the calling process into a tracked Windows Job
// Object configured with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` and optional
// memory/process/CPU limits, and applies a restricted token via `CreateRestrictedToken`.
fn platform_apply_current_process(policy ConfinementPolicy) !ConfinementReport {
	mut job_applied := false
	mut limits_applied := false
	mut isolated_pgid := 0
	job := C.CreateJobObjectW(unsafe { nil }, unsafe { nil })
	if isnil(job) {
		if policy.mandatory {
			return error('vulpi.plugins.confinement: CreateJobObjectW failed: win32 error ${C.GetLastError()}')
		}
	} else {
		mut info := C.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
		info.BasicLimitInformation.LimitFlags = job_object_limit_kill_on_job_close
		if policy.max_memory_bytes > 0 {
			info.BasicLimitInformation.LimitFlags |= job_object_limit_process_memory
			info.ProcessMemoryLimit = uint(policy.max_memory_bytes)
		}
		if policy.max_processes > 0 {
			info.BasicLimitInformation.LimitFlags |= job_object_limit_active_process
			info.BasicLimitInformation.ActiveProcessLimit = u32(policy.max_processes)
		}
		if policy.max_cpu_seconds > 0 {
			info.BasicLimitInformation.LimitFlags |= job_object_limit_process_time
			info.BasicLimitInformation.PerProcessUserTimeLimit = i64(policy.max_cpu_seconds) * 10000000
		}
		if !C.SetInformationJobObject(job, i32(job_object_extended_limit_info), &info, u32(sizeof(C.JOBOBJECT_EXTENDED_LIMIT_INFORMATION))) {
			err_code := C.GetLastError()
			C.CloseHandle(job)
			if policy.mandatory {
				return error('vulpi.plugins.confinement: SetInformationJobObject failed: win32 error ${err_code}')
			}
		} else if !C.AssignProcessToJobObject(job, C.GetCurrentProcess()) {
			err_code := C.GetLastError()
			C.CloseHandle(job)
			if policy.mandatory {
				return error('vulpi.plugins.confinement: AssignProcessToJobObject failed: win32 error ${err_code}')
			}
		} else {
			pid := os.getpid()
			mut reg := unsafe { g_win_jobs }
			reg.mu.lock()
			if prev := reg.jobs[pid] {
				if !isnil(prev) && prev != job {
					C.CloseHandle(prev)
				}
			}
			reg.jobs[pid] = job
			reg.mu.unlock()
			job_applied = true
			isolated_pgid = pid
			limits_applied = policy.max_memory_bytes > 0 || policy.max_processes > 0
				|| policy.max_cpu_seconds > 0
		}
	}

	apply_windows_restricted_token() or {
		if policy.mandatory {
			return err
		}
	}

	_ = job_applied
	return ConfinementReport{
		os:               'windows'
		enforced_rlimits: limits_applied
		isolated_pgid:    isolated_pgid
	}
}
