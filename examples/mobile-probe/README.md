# mobile-probe (Android, iOS, and Desktop)

Mobile `vulpi.runtime.WebviewBackend` bridge verification fixture.

It serves `vulpi://app/index.html` with inline JavaScript that invokes:

- `window.__vulpi__.invoke('os.info', {})` (granted for `vulpi://app`)
- `window.__vulpi__.invoke('fs.read', { path: '/etc/passwd' })` (denied by the
  default deny-by-default `capabilities.PermissionSet`)
- `window.__vulpi__.invoke('probe.done', ...)` (granted for `vulpi://app`),
  validating the report and printing `MOBILE_PROBE_BRIDGE_OK`

## Compiling & Building

Compile directly on desktop (used by `bin/test`):

```sh
v -no-parallel -o /tmp/vulpi-mobile-probe examples/mobile-probe/
```

To package for Android or iOS with the `vulpi` CLI without adding a nested
`v.mod` inside the `vulpi` repository, stage the fixture into a temporary
project directory with a `v.mod` manifest:

```sh
proj="$(mktemp -d)"
cp -R examples/mobile-probe/* "$proj/"
cat > "$proj/v.mod" <<'EOF'
Module {
	name: 'mobile_probe'
	version: '0.17.0'
	description: 'Vulpi mobile WebviewBackend bridge probe'
	dependencies: []
}
EOF

# Android APK (requires Android SDK/NDK + JDK 11+)
vulpi build --target android "$proj"

# iOS Simulator .app (macOS with Xcode)
vulpi build --target ios-sim "$proj"

# iOS device unsigned/ad-hoc .ipa (macOS with Xcode)
vulpi build --target ios "$proj"

# QR-code mobile dev server plan
vulpi dev --target android --json "$proj"
```
