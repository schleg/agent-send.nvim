#!/usr/bin/env bash
# Live tests for agent-send: real tmux panes and Rex blocks, with fake agents
# that record every byte they receive.
#
# Usage: tests/live/run.sh [tmux|rex|all]     (default: all)
#
# Needs nvim, plus tmux and/or rex. The Rex tests must run inside a Rex block.
# Everything the script makes is removed on exit: a tmux server on its own
# socket, two Rex sessions (never shown in the app), and a temp directory.
# It never types into a block it didn't create.

set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WHAT=${1:-all}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/agent-send-live.XXXXXX")
OUT=$TMP/out
SOCK=agent-send-live-$$
REX_SESSIONS=()
PASSED=0
FAILED=0

cleanup() {
  if command -v tmux >/dev/null; then
    tmux -L "$SOCK" kill-server 2>/dev/null
  fi
  for s in ${REX_SESSIONS[@]+"${REX_SESSIONS[@]}"}; do
    rex kill "$s" >/dev/null 2>&1
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

pass() {
  PASSED=$((PASSED + 1))
  echo "ok    $1"
}
fail() {
  FAILED=$((FAILED + 1))
  echo "FAIL  $1"
  if [ -n "${2:-}" ]; then echo "      $2"; fi
}
# expect NAME ACTUAL EXPECTED
expect() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected: $3 | actual: $2"; fi
}
# Lines in a log that match a pattern (0 when none)
count() { grep -c -- "$1" "$OUT/$2.log" 2>/dev/null || true; }
# Bytes an agent received, or "missing" if it never started
bytes() { if [ -f "$OUT/$1" ]; then wc -c <"$OUT/$1" | tr -d ' '; else echo missing; fi; }
# The pastes an agent received: <END> per paste, <END+ENTER> when Enter followed
markers() {
  if [ ! -f "$OUT/$1" ]; then
    echo missing
    return
  fi
  cat -v "$OUT/$1" | sed 's/\^\[\[201~\^M/<END+ENTER>/g; s/\^\[\[201~/<END>/g' |
    grep -o '<END[^>]*>' | tr '\n' ' ' | sed 's/ $//'
}
# has FILE TEXT: whether an agent received TEXT (as `cat -v` shows it)
has() { cat -v "$OUT/$1" 2>/dev/null | grep -qF -- "$2" && echo yes || echo no; }
# wait_for FILE SECONDS
wait_for() {
  local i=0
  while [ ! -f "$1" ] && [ "$i" -lt $(($2 * 4)) ]; do
    sleep 0.25
    i=$((i + 1))
  done
  [ -f "$1" ]
}
# Report a Neovim run that didn't finish or hit an error
finished() {
  if ! wait_for "$OUT/$1.done" 30; then
    fail "$1: Neovim finished" "no $1.done after 30 s"
    return 1
  fi
  if [ "$(count '^ERROR' "$1")" != 0 ]; then
    fail "$1: no errors" "$(grep '^ERROR' "$OUT/$1.log")"
    return 1
  fi
}
# jget PATH: a value from JSON on stdin, e.g. jget initial_windows.1.block_ids.1
jget() { nvim --headless -u NONE -l "$TMP/jget.lua" "$1"; }

# Fixtures -----------------------------------------------------------------
mkdir -p "$OUT" "$TMP/proj/src" "$TMP/proj/.git" "$TMP/pi/node_modules/.bin"
printf 'def add(a, b):\n    """Add."""\n    return a + b\n\n\nprint(add(1, 2))\n' >"$TMP/proj/src/sample.py"
touch "$TMP/pi/node_modules/.bin/pi" "$TMP/notes.md"
PI_SCRIPT=$TMP/pi/node_modules/.bin/pi

cat >"$TMP/agent.sh" <<'EOF'
#!/bin/bash
# Fake agent. $1 output file, $2 argv0, $3 script path or "", $4 title or "".
# With argv0 "node" and a script, `ps` shows `node - <script>`, like pi.
# Turns on bracketed paste like a real agent, then records every byte.
if [ -n "${4:-}" ]; then printf '\033]2;%s\033\\' "$4"; fi
printf '\033[?2004h'
stty raw -echo
if [ -n "${3:-}" ]; then exec -a "$2" cat - "$3" >"$1"; else exec -a "$2" cat >"$1"; fi
EOF

cat >"$TMP/decoy.sh" <<'EOF'
#!/bin/bash
# Decoy: a program named "pip", which contains "pi"
exec -a pip tail -f "$1"
EOF

cat >"$TMP/jget.lua" <<'EOF'
local data = vim.json.decode(io.read("*a"))
for key in vim.gsplit(arg[1], ".", { plain = true }) do
  data = type(data) == "table" and data[tonumber(key) or key] or nil
end
io.write(data == nil and "" or tostring(data))
EOF

# Neovim running the driver, as one argv: nvim_argv TAG STEPS SCOPE PICK
nvim_argv() {
  NVIM_ARGV=(env "OUT=$OUT" "TAG=$1" "FILE=src/sample.py" "STEPS=$2" "SCOPE=$3" "PICK=$4"
    nvim --headless -u NONE -i NONE --cmd "set rtp+=$ROOT" -S "$ROOT/tests/live/driver.lua")
}

# tmux ---------------------------------------------------------------------
run_tmux() {
  if ! command -v tmux >/dev/null; then
    echo "skip  tmux: not installed"
    return
  fi
  echo "== tmux"
  T() { tmux -L "$SOCK" -f /dev/null "$@"; }
  local q
  # Session "main": a pip decoy and pi. Session "other": a Claude-like agent
  # whose process name isn't "claude" and whose title is a conversation summary.
  T new-session -d -s main -x 200 -y 50 -c "$TMP/proj" "bash $TMP/decoy.sh $TMP/notes.md"
  T split-window -t main -c "$TMP/proj" "bash $TMP/agent.sh $OUT/tmux-pi.bin node $PI_SCRIPT"
  T new-session -d -s other -x 200 -y 50 -c "$HOME" "bash $TMP/agent.sh $OUT/tmux-claude.bin claude '' 'Agent-send Neovim plugin setup'"
  sleep 1

  nvim_argv tmux1 "send,send!,ask,file,file-range,prompt:Explain" session cancel
  printf -v q '%q ' "${NVIM_ARGV[@]}"
  T split-window -t main -c "$TMP/proj" "$q"
  if finished tmux1; then
    expect "tmux: pi found without the picker (scope session)" "$(count '^PICKER' tmux1)" 0
    expect "tmux: pi got 6 pastes, Enter after send!, ask and the prompt" "$(markers tmux-pi.bin)" \
      "<END> <END+ENTER> <END+ENTER> <END> <END> <END+ENTER>"
    expect "tmux: path relative to pi's directory" "$(has tmux-pi.bin '[200~src/sample.py (lines 2-3):')" yes
    expect "tmux: AgentFile with @ and a range" "$(has tmux-pi.bin '[200~@src/sample.py#L2-3 ^[[201~')" yes
    expect "tmux: AgentPrompt Explain" "$(has tmux-pi.bin '[200~Explain what this code does:')" yes
    expect "tmux: every send reported" "$(count '^NOTIFY Sent to pi' tmux1)" 6
    expect "tmux: agent in the other session untouched" "$(bytes tmux-claude.bin)" 0
  fi

  nvim_argv tmux2 "send" all cancel
  printf -v q '%q ' "${NVIM_ARGV[@]}"
  T split-window -t main -c "$TMP/proj" "$q"
  if finished tmux2; then
    expect "tmux: scope all offers both agents, starred (Claude by argv0)" "$(count '^ROW ★' tmux2)" 2
    expect "tmux: cancelled picker sends nothing" "$(bytes tmux-claude.bin)" 0
  fi

  # AgentTarget! to the agent in ~: the path must be absolute
  local claude_pane
  claude_pane=$(T list-panes -t other -F '#{pane_id}')
  nvim_argv tmux3 "target!,send" session "id:$claude_pane"
  printf -v q '%q ' "${NVIM_ARGV[@]}"
  T split-window -t main -c "$TMP/proj" "$q"
  if finished tmux3; then
    expect "tmux: AgentTarget! reached the other session" "$(markers tmux-claude.bin)" "<END>"
    expect "tmux: path absolute for an agent outside the project" \
      "$(cat -v "$OUT/tmux-claude.bin" | grep -o '\[200~[^ ]*' | grep -c '^\[200~/.*/proj/src/sample.py$')" 1
  fi
}

# Rex ----------------------------------------------------------------------
need_block() {
  case "$2" in
  block:*) ;;
  *)
    fail "rex setup: $1" "no block id (got '$2')"
    return 1
    ;;
  esac
}

run_rex() {
  if ! command -v rex >/dev/null; then
    echo "skip  rex: not installed"
    return
  fi
  if [ -z "${REX_BLOCK:-}" ]; then
    echo "skip  rex: not inside a Rex block"
    return
  fi
  echo "== rex"
  local json sa sb decoy shell claude other pid argv0 i

  # Session A, window 1: pip decoy, an interactive shell running pi (so pi can
  # exit back to the shell), and Neovim. Window 2: a Claude-like agent.
  # Session B: another pi.
  json=$(rex new "agent-send-live-a-$$" --json -c "$TMP/proj" -- bash "$TMP/decoy.sh" "$TMP/notes.md")
  sa=$(jget session_id <<<"$json")
  decoy=$(jget initial_windows.1.block_ids.1 <<<"$json")
  [ -n "$sa" ] && REX_SESSIONS+=("$sa")
  json=$(rex new "agent-send-live-b-$$" --json -c "$HOME" -- bash "$TMP/agent.sh" "$OUT/rex-other.bin" node "$PI_SCRIPT")
  sb=$(jget session_id <<<"$json")
  other=$(jget initial_windows.1.block_ids.1 <<<"$json")
  [ -n "$sb" ] && REX_SESSIONS+=("$sb")
  need_block "decoy" "$decoy" || return
  need_block "other session's pi" "$other" || return

  shell=$(rex split -s "$decoy" -b "$decoy" --focus=false --json -c "$TMP/proj" -- bash --norc --noprofile -i | jget block_ids.1)
  claude=$(rex run -s "$sa" --focus=false --json -c "$TMP/proj" -- \
    bash "$TMP/agent.sh" "$OUT/rex-claude.bin" claude "" "Agent-send Neovim plugin setup" | jget block_ids.1)
  need_block "shell" "$shell" || return
  need_block "claude" "$claude" || return
  sleep 1
  rex send -s "$shell" -b "$shell" "bash $TMP/agent.sh $OUT/rex-pi.bin node $PI_SCRIPT" &&
    rex send-key -s "$shell" -b "$shell" enter
  sleep 1
  expect "rex setup: pi in front in its shell" \
    "$(rex block call -s "$shell" -b "$shell" process | jget foreground.argv0)" node

  # 1. Window scope: only pi; four sends
  nvim_argv rex1 "send,send!,ask,file" window cancel
  rex split -s "$decoy" -b "$decoy" --focus=false -c "$TMP/proj" -- "${NVIM_ARGV[@]}" >/dev/null
  if finished rex1; then
    expect "rex: pi found without the picker (scope window)" "$(count '^PICKER' rex1)" 0
    expect "rex: pi got 4 pastes, Enter after send! and ask" "$(markers rex-pi.bin)" \
      "<END> <END+ENTER> <END+ENTER> <END>"
    expect "rex: path relative to pi's directory" "$(has rex-pi.bin '[200~src/sample.py (lines 2-3):')" yes
    expect "rex: claude in window 2 untouched" "$(bytes rex-claude.bin)" 0
  fi

  # 2. Session scope: pi and claude; the picker, cancelled
  nvim_argv rex2 "send" session cancel
  rex split -s "$decoy" -b "$decoy" --focus=false -c "$TMP/proj" -- "${NVIM_ARGV[@]}" >/dev/null
  if finished rex2; then
    expect "rex: scope session offers pi and claude, starred" "$(count '^ROW ★' rex2)" 2
    expect "rex: cancelled picker sends nothing" "$(markers rex-pi.bin) / $(bytes rex-claude.bin)" \
      "<END> <END+ENTER> <END+ENTER> <END> / 0"
  fi

  # 3. AgentTarget!: pick pi in session B, then send to it
  nvim_argv rex3 "target!,send" session "id:$other"
  rex split -s "$decoy" -b "$decoy" --focus=false -c "$TMP/proj" -- "${NVIM_ARGV[@]}" >/dev/null
  if finished rex3; then
    expect "rex: AgentTarget! offered session B's pi" "$(count "^PICKED $other" rex3)" 1
    expect "rex: session B's pi got the paste" "$(markers rex-other.bin)" "<END>"
    expect "rex: path absolute for an agent outside the project" \
      "$(cat -v "$OUT/rex-other.bin" | grep -o '\[200~[^ ]*' | grep -c '^\[200~/.*/proj/src/sample.py$')" 1
  fi

  # 4. pi exits back to its shell between two sends: the second send must not
  # type into the shell
  nvim_argv rex4 "send,mark:sent,wait:killed,send" window cancel
  rex split -s "$decoy" -b "$decoy" --focus=false -c "$TMP/proj" -- "${NVIM_ARGV[@]}" >/dev/null
  if wait_for "$OUT/sent" 30; then
    pid=$(rex block call -s "$shell" -b "$shell" process | jget foreground.pid)
    if [ -n "$pid" ]; then kill "$pid"; fi
    for i in 1 2 3 4 5 6 7 8; do
      argv0=$(rex block call -s "$shell" -b "$shell" process | jget foreground.argv0)
      [ "$argv0" != node ] && break
      sleep 0.25
    done
    touch "$OUT/killed"
  fi
  if finished rex4; then
    expect "rex: first send went to pi" "$(markers rex-pi.bin)" \
      "<END> <END+ENTER> <END+ENTER> <END> <END>"
    expect "rex: after pi exits, the picker instead of the shell" "$(count '^PICKER' rex4) $(count '^ROW ★' rex4)" "1 0"
    expect "rex: only the first send reported" "$(count '^NOTIFY Sent to' rex4)" 1
    if rex capture -s "$shell" -b "$shell" 2>/dev/null | grep -q 'sample.py (lines 2-3)'; then
      fail "rex: nothing typed into the shell" "the paste reached the shell"
    else
      pass "rex: nothing typed into the shell"
    fi
  fi
}

case "$WHAT" in
tmux) run_tmux ;;
rex) run_rex ;;
all)
  run_tmux
  run_rex
  ;;
*)
  echo "usage: $0 [tmux|rex|all]" >&2
  exit 2
  ;;
esac

echo
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
