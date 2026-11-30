#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/home" "$tmp/claude-a" "$tmp/claude-b" "$tmp/codex-a"

# Fake agent CLIs that record calls and simulate MCP get/list/add/remove.
cat >"$tmp/bin/claude" <<'SH'
#!/bin/bash
printf 'claude[%s] %s\n' "${CLAUDE_CONFIG_DIR:-default}" "$*" >>"$TEST_LOG"
[[ "${1:-}" == "mcp" && "${2:-}" == "get" ]] && exit 1
exit 0
SH

cat >"$tmp/bin/codex" <<'SH'
#!/bin/bash
printf 'codex[%s] %s\n' "${CODEX_HOME:-default}" "$*" >>"$TEST_LOG"
[[ "${1:-}" == "mcp" && "${2:-}" == "get" ]] && exit 1
exit 0
SH

cat >"$tmp/bin/agy" <<'SH'
#!/bin/bash
printf 'agy %s\n' "$*" >>"$TEST_LOG"
[[ "${1:-}" == "mcp" && "${2:-}" == "list" ]] && exit 0
exit 0
SH

cat >"$tmp/bin/uvx" <<'SH'
#!/bin/bash
exit 0
SH

cat >"$tmp/bin/omarchy-agent-account-state" <<SH
#!/bin/bash
if [[ "\${1:-}" == "homes" && "\${2:-}" == "claude" ]]; then
  printf 'main\t%s\t1\t1\nwork\t%s\t0\t0\n' "$tmp/claude-a" "$tmp/claude-b"
elif [[ "\${1:-}" == "homes" && "\${2:-}" == "codex" ]]; then
  printf 'main\t%s\t1\t1\n' "$tmp/codex-a"
fi
SH

chmod +x "$tmp/bin/claude" "$tmp/bin/codex" "$tmp/bin/agy" "$tmp/bin/uvx" "$tmp/bin/omarchy-agent-account-state"

run_cmd() {
  env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config" TEST_LOG="$tmp/agent.log" \
    SUPERMEMORY_API_KEY="sm-test-key" \
    PATH="$tmp/bin:$ROOT/bin:/usr/bin:/bin" "$@"
}

for provider in supermemory basic-memory graphiti; do
  : >"$tmp/agent.log"
  helper="$ROOT/bin/omarchy-memory-$provider"

  # Connect wires all discovered claude/codex homes + agy + opencode.
  run_cmd "$helper" connect >/dev/null
  grep -q "claude\[$tmp/claude-a\] mcp add" "$tmp/agent.log" || fail "$provider: expected claude-a install"
  grep -q "claude\[$tmp/claude-b\] mcp add" "$tmp/agent.log" || fail "$provider: expected claude-b install"
  grep -q "codex\[$tmp/codex-a\] mcp add" "$tmp/agent.log" || fail "$provider: expected codex-a install"
  grep -q "agy mcp add" "$tmp/agent.log" || fail "$provider: expected agy install"
  [[ -f "$tmp/config/opencode/opencode.json" ]] || fail "$provider: expected opencode.json"
  grep -q "\"$provider\"" "$tmp/config/opencode/opencode.json" || fail "$provider: expected opencode entry"

  # status --json reports provider and connected:true.
  status_json=$(run_cmd "$helper" status --json)
  grep -q "\"provider\":\"$provider\"" <<<"$status_json" || fail "$provider: bad status provider: $status_json"
  grep -q '"connected":true' <<<"$status_json" || fail "$provider: expected connected:true: $status_json"

  # uninstall-all removes from every discovered home and opencode.json.
  : >"$tmp/agent.log"
  run_cmd "$helper" uninstall-all
  grep -q "claude\[$tmp/claude-a\] mcp remove" "$tmp/agent.log" || fail "$provider: expected claude-a uninstall"
  grep -q "claude\[$tmp/claude-b\] mcp remove" "$tmp/agent.log" || fail "$provider: expected claude-b uninstall"
  grep -q "codex\[$tmp/codex-a\] mcp remove" "$tmp/agent.log" || fail "$provider: expected codex-a uninstall"
  grep -q "agy mcp remove" "$tmp/agent.log" || fail "$provider: expected agy uninstall"
  if grep -q "\"$provider\"" "$tmp/config/opencode/opencode.json"; then
    fail "$provider: expected opencode entry removed on uninstall-all"
  fi
done

pass "reference memory adapters (supermemory, basic-memory, graphiti) pass connect, status, and uninstall-all"
