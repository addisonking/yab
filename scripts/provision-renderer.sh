#!/bin/bash
# Runs over SSH. Installs only Yab's profile, not a daemon or login-shell changes.
set -euo pipefail
test "$(uname -s)" = Darwin
test "$(uname -m)" = arm64
xcodebuild -version
xcrun --find actool > /dev/null
version="$(swift --version)"
printf '%s\n' "$version"
major="$(printf '%s\n' "$version" | sed -nE 's/.*Apple Swift version ([0-9]+)\..*/\1/p')"
test "${major:-0}" -ge 6 || { echo 'Swift 6 or newer is required' >&2; exit 1; }
python3 -c 'import json, socket, subprocess, http.server; print("Python stdlib ready")'
test "$(stat -f %Su /dev/console)" = "$(id -un)" || {
  echo 'A console login is required for native browser tests' >&2; exit 1;
}
available="$(df -Pk "$HOME" | awk 'NR == 2 { print $4 }')"
test "$available" -gt 10485760 || { echo 'Need at least 10 GiB free' >&2; exit 1; }
profile="$HOME/.config/yab/remote/renderer-2.env"
if [ -e "$profile" ] && ! grep -q '^# Managed by fast/scripts/remote/provision-renderer.sh$' "$profile"; then
  echo "Existing profile belongs to another setup: $profile" >&2; exit 1
fi
shim="$HOME/.local/share/yab-remote/bin/swift"
if [ -e "$shim" ] && ! grep -q 'scripts/runs/swift\|./runs calm' "$shim"; then
  echo "Existing Swift wrapper belongs to another setup: $shim" >&2; exit 1
fi
umask 077
mkdir -p "${profile%/*}" "${shim%/*}"
temporary="$(mktemp "$profile.XXXXXX")"
cat > "$temporary" <<'PROFILE'
# Managed by fast/scripts/remote/provision-renderer.sh
export PATH="$HOME/.local/share/yab-remote/bin:$PATH"
export YAB_JOBS=2
export YAB_REMOTE_NICE=15
export YAB_REAL_SWIFT=/usr/bin/swift
PROFILE
mv "$temporary" "$profile"
printf 'Profile installed: one lane, two compiler jobs, nice 15\n'
