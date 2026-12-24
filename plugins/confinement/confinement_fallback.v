// Fail-closed fallback for OS confinement on non-desktop platforms
// (such as Android and iOS, where the mobile OS app sandbox owns containment).
module confinement

$if !linux && !macos && !windows {
	// platform_capabilities reports unsupported kernel confinement primitives on mobile targets.
	fn platform_capabilities() ConfinementCapabilities {
		os_label := $if android {
			'android'
		} $else $if ios {
			'ios'
		} $else {
			'unknown'
		}
		return ConfinementCapabilities{
			os:                     os_label
			app_container_strategy: 'mobile_os_sandbox'
		}
	}

	// platform_validate_policy performs fallback platform policy validation.
	fn platform_validate_policy(_policy ConfinementPolicy) ! {}

	// platform_check_policy_support fails closed when mandatory confinement is requested on mobile targets.
	fn platform_check_policy_support(policy ConfinementPolicy, _caps ConfinementCapabilities) ! {
		if policy.mandatory {
			return IError(ConfinementError{
				reason:  .unsupported_os
				message: 'vulpi.plugins.confinement: process confinement is unsupported on this host OS'
			})
		}
	}

	// platform_apply_current_process fails closed on platforms without desktop confinement APIs.
	fn platform_apply_current_process(_policy ConfinementPolicy) !ConfinementReport {
		return IError(ConfinementError{
			reason:  .unsupported_os
			message: 'vulpi.plugins.confinement: process confinement is unsupported on this host OS'
		})
	}

	// platform_terminate_process_group fails closed on platforms without desktop process-group termination.
	fn platform_terminate_process_group(_pgid int) ! {
		return IError(ConfinementError{
			reason:  .unsupported_os
			message: 'vulpi.plugins.confinement: process group termination is unsupported on this host OS'
		})
	}
}
