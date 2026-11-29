#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/config"

# Stub floating terminal launcher to run the command directly in the test.
cat >"$tmp/bin/omarchy-launch-floating-terminal-with-presentation" <<'SH'
#!/bin/bash
bash -c "$*"
SH
chmod +x "$tmp/bin/omarchy-launch-floating-terminal-with-presentation"

# Stub two memory providers (alpha and beta).
for p in alpha beta; do
  cat >"$tmp/bin/omarchy-memory-$p" <<SH
#!/bin/bash
printf '%s %s\n' "$p" "\$*" >>"$tmp/provider.log"
SH
  chmod +x "$tmp/bin/omarchy-memory-$p"
done

run_cmd() {
  env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" "$@"
}

# 1. Unset by default.
if run_cmd "$ROOT/bin/omarchy-default-memory" >/dev/null 2>&1; then
  fail "expected unset omarchy-default-memory to exit non-zero"
fi

# 2. Reject invalid provider names.
if run_cmd "$ROOT/bin/omarchy-default-memory" "../evil" >/dev/null 2>&1; then
  fail "expected invalid provider name to be rejected"
fi

# 3. Select alpha: persists default and invokes connect.
run_cmd "$ROOT/bin/omarchy-default-memory" alpha
[[ $(run_cmd "$ROOT/bin/omarchy-default-memory") == "alpha" ]] || fail "expected alpha to be active"
grep -qx 'alpha connect' "$tmp/provider.log" || fail "expected alpha connect to run"

# 4. Reconcile wires active provider into an agent home.
run_cmd "$ROOT/bin/omarchy-memory-reconcile" claude "$tmp/claude-work"
grep -qx "alpha install claude $tmp/claude-work" "$tmp/provider.log" || fail "expected alpha install for claude"

# 5. Switching to beta uninstalls alpha first, then connects beta.
run_cmd "$ROOT/bin/omarchy-default-memory" beta
[[ $(run_cmd "$ROOT/bin/omarchy-default-memory") == "beta" ]] || fail "expected beta to be active"
grep -qx 'alpha uninstall-all' "$tmp/provider.log" || fail "expected alpha uninstall-all on switch"
grep -qx 'beta connect' "$tmp/provider.log" || fail "expected beta connect on switch"

# 6. Setting none uninstalls beta and clears default.
run_cmd "$ROOT/bin/omarchy-default-memory" none
if run_cmd "$ROOT/bin/omarchy-default-memory" >/dev/null 2>&1; then
  fail "expected omarchy-default-memory to be unset after none"
fi
grep -qx 'beta uninstall-all' "$tmp/provider.log" || fail "expected beta uninstall-all on none"

pass "omarchy-default-memory and omarchy-memory-reconcile work across set, switch, reconcile, and none"
