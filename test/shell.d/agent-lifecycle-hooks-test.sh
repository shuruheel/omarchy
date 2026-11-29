#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

require_command jq

# Agent lifecycle events (agent-install, agent-account-add, default-agent-set)
# dispatch through omarchy-hook so user and package drop-ins under
# ~/.config/omarchy/hooks/<event>.d/ run without blocking agent operations.

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/home/.config/omarchy/hooks/agent-install.d" \
  "$tmp/home/.config/omarchy/hooks/default-agent-set.d" \
  "$tmp/home/.config/omarchy/hooks/agent-account-add.d"

# Record every hook invocation, and include a failing hook to verify that hook
# errors never block agent install, account addition, or default selection.
for event in agent-install default-agent-set agent-account-add; do
  cat >"$tmp/home/.config/omarchy/hooks/$event.d/10-record" <<SH
#!/bin/bash
printf '%s %s\n' "$event" "\$*" >>"$tmp/hook.log"
SH
  cat >"$tmp/home/.config/omarchy/hooks/$event.d/20-fail" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$tmp/home/.config/omarchy/hooks/$event.d/10-record" \
    "$tmp/home/.config/omarchy/hooks/$event.d/20-fail"
done

# Stub external commands for omarchy-install-ai-cli, omarchy-default-agent, and
# omarchy-agent-account-add.
for stub in omarchy-agent-account-dispatch omarchy-agent-integrate-herdr \
  omarchy-agent-launcher omarchy-agent-instructions omarchy-install-chromium-claude \
  omarchy-agent-usage-update omarchy-shell; do
  printf '#!/bin/bash\nexit 0\n' >"$tmp/bin/$stub"
  chmod +x "$tmp/bin/$stub"
done

cat >"$tmp/bin/omarchy-i18n" <<'SH'
#!/bin/bash
printf '%s\n' "$*"
SH
chmod +x "$tmp/bin/omarchy-i18n"

cat >"$tmp/bin/omarchy-pkg-add-curated" <<SH
#!/bin/bash
printf '#!/bin/bash\nexit 0\n' >"$tmp/bin/claude"
chmod +x "$tmp/bin/claude"
SH
chmod +x "$tmp/bin/omarchy-pkg-add-curated"

# 1. omarchy-install-ai-cli fires agent-install <agent> after installing.
env HOME="$tmp/home" PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" \
  "$ROOT/bin/omarchy-install-ai-cli" claude
grep -qx 'agent-install claude' "$tmp/hook.log" || fail "expected agent-install hook for claude"

# 2. omarchy-default-agent --select fires default-agent-set <agent>.
env HOME="$tmp/home" PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" \
  "$ROOT/bin/omarchy-default-agent" --select claude
grep -qx 'default-agent-set claude' "$tmp/hook.log" || fail "expected default-agent-set hook for claude"

# 3. omarchy-agent-account-add fires agent-account-add <provider> <home> for
#    every account registered or recovered in announce_added.
cat >"$tmp/bin/omarchy-agent-account-state" <<SH
#!/bin/bash
case "\$1" in
list)
  printf '[{"accounts":[{"home":"%s/.claude","signedIn":true}]}]\n' "\$HOME"
  ;;
recover)
  printf '[{"id":"work","label":"Work","email":"work@example.com","home":"%s/work"},{"id":"side","label":"Side","email":"","home":"%s/side"}]\n' "$tmp" "$tmp"
  ;;
use)
  printf '{"seated":true}\n'
  ;;
esac
SH
chmod +x "$tmp/bin/omarchy-agent-account-state"

env HOME="$tmp/home" PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" \
  "$ROOT/bin/omarchy-agent-account-add" claude >/dev/null
grep -qx "agent-account-add claude $tmp/work" "$tmp/hook.log" || \
  fail "expected agent-account-add hook for first recovered account"
grep -qx "agent-account-add claude $tmp/side" "$tmp/hook.log" || \
  fail "expected agent-account-add hook for second recovered account"

# 4. Primary first sign-in fires agent-account-add for the primary home and
#    default-agent-set when no default agent was chosen yet.
rm -f "$tmp/home/.config/omarchy/defaults/agent" "$tmp/hook.log"
cat >"$tmp/bin/claude" <<SH
#!/bin/bash
touch "$tmp/primary-signed-in"
SH
chmod +x "$tmp/bin/claude"

cat >"$tmp/bin/omarchy-agent-account-state" <<SH
#!/bin/bash
if [[ \$1 == "list" ]]; then
  if [[ -f "$tmp/primary-signed-in" ]]; then
    printf '[{"accounts":[{"home":"%s/.claude","signedIn":true}]}]\n' "\$HOME"
  else
    printf '[{"accounts":[{"home":"%s/.claude","signedIn":false}]}]\n' "\$HOME"
  fi
fi
SH
chmod +x "$tmp/bin/omarchy-agent-account-state"

env HOME="$tmp/home" PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" \
  "$ROOT/bin/omarchy-agent-account-add" claude >/dev/null
grep -qx "agent-account-add claude $tmp/home/.claude" "$tmp/hook.log" || \
  fail "expected agent-account-add hook for primary sign-in"
grep -qx 'default-agent-set claude' "$tmp/hook.log" || \
  fail "expected default-agent-set hook when primary sign-in sets initial default"

pass "agent lifecycle hooks dispatch cleanly"
