#!/usr/bin/env bash

# Tests for bin/fortivpn. Run: bash tests/fortivpn.test.sh
# Plain bash, no framework. Every case runs in a child `bash -c` that sources bin/fortivpn,
# so the code under test runs with `set -euo pipefail` as in production and an `exit` ends only that case.
# The harness itself runs without `set -e` and counts the failures.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORTIVPN="$ROOT/bin/fortivpn"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

passed=0
failed=0

# ────────────────────────────────────────────────────────────────────────────────
#  Assertions
# ────────────────────────────────────────────────────────────────────────────────

pass() {
  passed=$((passed + 1))
  printf 'ok    %s\n' "$1"
}

fail() {
  failed=$((failed + 1))
  printf 'FAIL  %s\n' "$1"
  shift
  local line
  for line in "$@"; do
    printf '      %s\n' "$line"
  done
}

# assert_eq <name> <expected> <actual>
assert_eq() {
  if [[ "$2" == "$3" ]]; then
    pass "$1"
  else
    fail "$1" "expected: $(printf '%q' "$2")" "actual:   $(printf '%q' "$3")"
  fi
}

# assert_contains <name> <needle> <haystack>
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then
    pass "$1"
  else
    fail "$1" "expected to contain: $(printf '%q' "$2")" "actual: $(printf '%q' "$3")"
  fi
}

# assert_not_contains <name> <needle> <haystack>
assert_not_contains() {
  if [[ "$3" != *"$2"* ]]; then
    pass "$1"
  else
    fail "$1" "expected not to contain: $(printf '%q' "$2")" "actual: $(printf '%q' "$3")"
  fi
}

# ────────────────────────────────────────────────────────────────────────────────
#  Running one case
# ────────────────────────────────────────────────────────────────────────────────

# run_case <body> [stdin file]
# Runs <body> in a child bash that sourced bin/fortivpn, with a fixed environment:
# INTERACTIVE empty, no graphical or SSH session, no proxy, OSC 52 replaced by a stub.
# Sets OUT (stdout and stderr together) and STATUS. CASE_DIR is a fresh directory of the case;
# stubs write their calls to $CASE_DIR/calls, which CALLS holds afterwards.
run_case() {
  local body="$1" input="${2:-/dev/null}"
  CASE_DIR="$(mktemp -d "$TMP/case.XXXXXX")"
  : >"$CASE_DIR/calls"
  OUT="$(
    env -u WAYLAND_DISPLAY -u SSH_CONNECTION \
      -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      CASE_DIR="$CASE_DIR" \
      bash -c '
        source "$1" || exit 99
        INTERACTIVE=""
        copy_to_terminal_clipboard() { printf "osc52 %s\n" "$*" >>"$CASE_DIR/calls"; }
        eval "$2"
      ' fortivpn-test "$FORTIVPN" "$body" <"$input" 2>&1
  )"
  STATUS=$?
  CALLS="$(<"$CASE_DIR/calls")"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Source guard
# ────────────────────────────────────────────────────────────────────────────────

test_source_guard() {
  run_case 'declare -F list_profiles'
  assert_eq "sourcing defines the functions and runs no command" "list_profiles" "$OUT"
  assert_eq "sourcing exits 0" 0 "$STATUS"
}

test_help() {
  local out status

  out="$("$FORTIVPN" --help 2>&1 </dev/null)"
  status=$?
  assert_contains "--help run directly prints the usage" "Usage: fortivpn" "$out"
  assert_eq "--help run directly exits 0" 0 "$status"

  mkdir -p "$TMP/link"
  ln -s "$FORTIVPN" "$TMP/link/fortivpn"
  out="$("$TMP/link/fortivpn" --help 2>&1 </dev/null)"
  status=$?
  assert_contains "--help through a symlink prints the usage" "Usage: fortivpn" "$out"
  assert_eq "--help through a symlink exits 0" 0 "$status"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Parsing the pasted redirect
# ────────────────────────────────────────────────────────────────────────────────

# assert_redirect_id <name> <line> <expected id>
assert_redirect_id() {
  run_case "saml_redirect_id $(printf '%q' "$2")"
  assert_eq "$1: prints the id" "$3" "$OUT"
  assert_eq "$1: returns 0" 0 "$STATUS"
}

# assert_not_redirect <name> <line>
assert_not_redirect() {
  run_case "saml_redirect_id $(printf '%q' "$2")"
  assert_eq "$1: prints nothing" "" "$OUT"
  assert_eq "$1: returns 1" 1 "$STATUS"
}

test_saml_redirect_id_accepts() {
  local long_id
  long_id="$(printf 'a%.0s' {1..1023})"

  assert_redirect_id "full URL" "http://127.0.0.1:8020/?id=abc123XYZ" "abc123XYZ"
  assert_redirect_id "localhost" "http://localhost:8020/?id=abc123" "abc123"
  assert_redirect_id "no scheme" "127.0.0.1:8020/?id=abc123" "abc123"
  assert_redirect_id "no scheme, localhost" "localhost:8020/?id=abc123" "abc123"
  assert_redirect_id "surrounding whitespace" $'  \thttp://127.0.0.1:8020/?id=abc123 \r' "abc123"
  assert_redirect_id "parameters after the id" "http://127.0.0.1:8020/?id=abc123&foo=bar&x=1" "abc123"
  assert_redirect_id "id with -" "http://127.0.0.1:8020/?id=ab-12-CD" "ab-12-CD"
  assert_redirect_id "id of 1023 characters" "http://127.0.0.1:8020/?id=$long_id" "$long_id"
}

test_saml_redirect_id_rejects() {
  local too_long_id
  too_long_id="$(printf 'a%.0s' {1..1024})"

  assert_not_redirect "other host" "http://10.0.0.1:8020/?id=abc123"
  assert_not_redirect "other port" "http://127.0.0.1:8021/?id=abc123"
  assert_not_redirect "https" "https://127.0.0.1:8020/?id=abc123"
  assert_not_redirect "other path" "http://127.0.0.1:8020/login?id=abc123"
  assert_not_redirect "no path" "http://127.0.0.1:8020?id=abc123"
  assert_not_redirect "empty id" "http://127.0.0.1:8020/?id="
  assert_not_redirect "empty id before parameters" "http://127.0.0.1:8020/?id=&foo=bar"
  assert_not_redirect "_ in the id" "http://127.0.0.1:8020/?id=abc_123"
  assert_not_redirect "% in the id" "http://127.0.0.1:8020/?id=abc%20123"
  assert_not_redirect "id of 1024 characters" "http://127.0.0.1:8020/?id=$too_long_id"
  assert_not_redirect "login URL of the gateway" "https://vpn.example.com:443/remote/saml/start?redirect=1"
  assert_not_redirect "text around the URL" "see http://127.0.0.1:8020/?id=abc123"
  assert_not_redirect "empty line" ""
  assert_not_redirect "whitespace only" "   "
}

# ────────────────────────────────────────────────────────────────────────────────
#  Delivering the id to openfortivpn
# ────────────────────────────────────────────────────────────────────────────────

# Stubs of curl and sleep for the child. curl records its arguments and stdin, counts its calls in
# $CASE_DIR/curl-count and exits with the status the list CURL_RESULTS gives for that call (the last one repeats).
# sleep only records its argument.
DELIVER_STUBS='
curl() {
  local n results
  n=$(($(cat "$CASE_DIR/curl-count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$CASE_DIR/curl-count"
  printf "curl %s\n" "$*" >>"$CASE_DIR/calls"
  cat >>"$CASE_DIR/curl-stdin"
  read -ra results <<<"${CURL_RESULTS:-0}"
  ((n <= ${#results[@]})) || n=${#results[@]}
  return "${results[n - 1]}"
}
sleep() { printf "sleep %s\n" "$*" >>"$CASE_DIR/calls"; }
'

# count_lines <prefix> <text>: the number of lines of <text> that start with <prefix>
count_lines() {
  grep -c "^$1" <<<"$2"
}

test_deliver_saml_id_request() {
  local stdin
  run_case "$DELIVER_STUBS"'
    deliver_saml_id ab-12-CD'
  stdin="$(cat "$CASE_DIR/curl-stdin" 2>/dev/null)"
  assert_eq "deliver: returns 0 when openfortivpn answered" 0 "$STATUS"
  assert_eq "deliver: curl is called once" 1 "$(count_lines curl "$CALLS")"
  assert_contains "deliver: the URL arrives on curl's stdin" "http://127.0.0.1:8020/?id=ab-12-CD" "$stdin"
  assert_not_contains "deliver: the id is not among curl's arguments" "ab-12-CD" "$CALLS"
  assert_contains "deliver: curl reads its config from stdin" "--config -" "$CALLS"
  assert_contains "deliver: curl bypasses any proxy" "--noproxy *" "$CALLS"
  assert_eq "deliver: prints nothing" "" "$OUT"
}

test_deliver_saml_id_retries() {
  run_case "$DELIVER_STUBS"'
    CURL_RESULTS="7 7 0"
    deliver_saml_id abc123'
  assert_eq "deliver after two refusals: returns 0" 0 "$STATUS"
  assert_eq "deliver after two refusals: curl is called three times" 3 "$(count_lines curl "$CALLS")"
  assert_eq "deliver after two refusals: waits 0.5 s between the calls" $'sleep 0.5\nsleep 0.5' \
    "$(grep '^sleep' <<<"$CALLS")"
  assert_eq "deliver after two refusals: prints nothing" "" "$OUT"
}

test_deliver_saml_id_refused() {
  run_case "$DELIVER_STUBS"'
    CURL_RESULTS="7"
    deliver_saml_id abc123'
  assert_eq "deliver to a closed port: returns 1" 1 "$STATUS"
  assert_eq "deliver to a closed port: gives up after 10 calls, about 5 s" 10 "$(count_lines curl "$CALLS")"
  assert_eq "deliver to a closed port: no wait after the last call" 9 "$(count_lines sleep "$CALLS")"
}

test_deliver_saml_id_other_error() {
  run_case "$DELIVER_STUBS"'
    CURL_RESULTS="28"
    deliver_saml_id abc123'
  assert_eq "deliver on another curl error: returns 1" 1 "$STATUS"
  assert_eq "deliver on another curl error: no retry" 1 "$(count_lines curl "$CALLS")"
}

test_deliver_saml_id_invalid() {
  run_case "$DELIVER_STUBS"'
    deliver_saml_id "abc\" -H x"'
  assert_eq "deliver of an invalid id: returns 1" 1 "$STATUS"
  assert_eq "deliver of an invalid id: curl is not called" "" "$CALLS"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Opening the browser and copying the URL
# ────────────────────────────────────────────────────────────────────────────────

LOGIN_URL="https://vpn.example.com/remote/saml/start?redirect=1"

# Stubs of the browser launchers and the clipboard for the child; each records its call.
# systemctl exits with GRAPHICAL_SESSION_RC (default 1: no graphical session), omarchy-launch-browser with
# BROWSER_RC, wl-copy with WL_COPY_RC
BROWSER_STUBS='
omarchy-launch-browser() { printf "omarchy-launch-browser %s\n" "$*" >>"$CASE_DIR/calls"; return "${BROWSER_RC:-0}"; }
systemctl() { printf "systemctl %s\n" "$*" >>"$CASE_DIR/calls"; return "${GRAPHICAL_SESSION_RC:-1}"; }
systemd-run() { printf "systemd-run %s\n" "$*" >>"$CASE_DIR/calls"; }
wl-copy() { printf "wl-copy %s\n" "$*" >>"$CASE_DIR/calls"; return "${WL_COPY_RC:-0}"; }
'

test_open_saml_browser_wayland() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    open_saml_browser "'"$LOGIN_URL"'"'
  assert_eq "browser with WAYLAND_DISPLAY: returns 0" 0 "$STATUS"
  assert_eq "browser with WAYLAND_DISPLAY: launched directly" "omarchy-launch-browser $LOGIN_URL" "$CALLS"
  assert_eq "browser with WAYLAND_DISPLAY: prints nothing" "" "$OUT"
}

test_open_saml_browser_wayland_fails() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    BROWSER_RC=3
    open_saml_browser "'"$LOGIN_URL"'"'
  assert_eq "browser launcher failing: returns non-zero" 3 "$STATUS"
}

test_open_saml_browser_user_manager() {
  run_case "$BROWSER_STUBS"'
    GRAPHICAL_SESSION_RC=0
    open_saml_browser "'"$LOGIN_URL"'"'
  assert_eq "browser through the user manager: returns 0" 0 "$STATUS"
  assert_contains "browser through the user manager: checks the graphical session" \
    "systemctl --user is-active --quiet graphical-session.target" "$CALLS"
  assert_contains "browser through the user manager: systemd-run --user" \
    "systemd-run --user --quiet --collect " "$CALLS"
  assert_contains "browser through the user manager: the launcher resolved inside the unit" \
    "omarchy-launch-browser \"\$1\" sh $LOGIN_URL" "$CALLS"
  assert_eq "browser through the user manager: no direct launch" 0 \
    "$(count_lines omarchy-launch-browser "$CALLS")"
}

test_open_saml_browser_no_session() {
  run_case "$BROWSER_STUBS"'
    open_saml_browser "'"$LOGIN_URL"'"'
  assert_eq "browser without a graphical session: returns 1" 1 "$STATUS"
  assert_eq "browser without a graphical session: no direct launch" 0 \
    "$(count_lines omarchy-launch-browser "$CALLS")"
  assert_eq "browser without a graphical session: no systemd-run" 0 "$(count_lines systemd-run "$CALLS")"
}

test_copy_saml_url_wayland() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    copy_saml_url "'"$LOGIN_URL"'"'
  assert_eq "copy with WAYLAND_DISPLAY: returns 0" 0 "$STATUS"
  assert_eq "copy with WAYLAND_DISPLAY: wl-copy and OSC 52" \
    "wl-copy -- $LOGIN_URL"$'\n'"osc52 $LOGIN_URL" "$CALLS"
}

test_copy_saml_url_no_wayland() {
  run_case "$BROWSER_STUBS"'
    copy_saml_url "'"$LOGIN_URL"'"'
  assert_eq "copy without WAYLAND_DISPLAY: returns 0" 0 "$STATUS"
  assert_eq "copy without WAYLAND_DISPLAY: OSC 52 only" "osc52 $LOGIN_URL" "$CALLS"
}

test_copy_saml_url_wl_copy_fails() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    WL_COPY_RC=1
    copy_saml_url "'"$LOGIN_URL"'"'
  assert_eq "copy with a failing wl-copy: returns 0" 0 "$STATUS"
  assert_contains "copy with a failing wl-copy: OSC 52 still sent" "osc52 $LOGIN_URL" "$CALLS"
}

test_show_saml_url_interactive() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    INTERACTIVE=1
    show_saml_url "'"$LOGIN_URL"'"'
  assert_eq "show on a terminal: returns 0" 0 "$STATUS"
  assert_eq "show on a terminal: launches the browser" 1 "$(count_lines omarchy-launch-browser "$CALLS")"
  assert_eq "show on a terminal: copies with wl-copy" 1 "$(count_lines wl-copy "$CALLS")"
  assert_eq "show on a terminal: copies with OSC 52" 1 "$(count_lines osc52 "$CALLS")"
  assert_eq "show on a terminal: prints the URL on its own line" 1 "$(grep -cxF "$LOGIN_URL" <<<"$OUT")"
}

test_show_saml_url_detached() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    show_saml_url "'"$LOGIN_URL"'"'
  assert_eq "show detached: returns 0" 0 "$STATUS"
  assert_eq "show detached: launches the browser" 1 "$(count_lines omarchy-launch-browser "$CALLS")"
  assert_eq "show detached: prints the URL on its own line" 1 "$(grep -cxF "$LOGIN_URL" <<<"$OUT")"
  assert_eq "show detached: no wl-copy" 0 "$(count_lines wl-copy "$CALLS")"
  assert_eq "show detached: no OSC 52" 0 "$(count_lines osc52 "$CALLS")"
}

test_show_saml_url_no_session() {
  run_case "$BROWSER_STUBS"'
    INTERACTIVE=1
    show_saml_url "'"$LOGIN_URL"'"
    echo "still running"'
  assert_eq "show without a graphical session: returns 0" 0 "$STATUS"
  assert_eq "show without a graphical session: prints the URL on its own line" 1 \
    "$(grep -cxF "$LOGIN_URL" <<<"$OUT")"
  assert_contains "show without a graphical session: does not end the CLI" "still running" "$OUT"
  assert_eq "show without a graphical session: launches nothing" 0 \
    "$(count_lines 'omarchy-launch-browser\|systemd-run' "$CALLS")"
}

test_show_saml_url_ignores_ssh() {
  run_case "$BROWSER_STUBS"'
    SSH_CONNECTION="10.0.0.2 50000 10.0.0.1 22"
    WAYLAND_DISPLAY=wayland-1
    show_saml_url "'"$LOGIN_URL"'"'
  assert_eq "show over SSH with a graphical session: launches the browser" 1 \
    "$(count_lines omarchy-launch-browser "$CALLS")"
  assert_not_contains "show over SSH: no port-forward box" "ssh -L" "$OUT"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Reading the paste while waiting for the tunnel
# ────────────────────────────────────────────────────────────────────────────────

REDIRECT="http://127.0.0.1:8020/?id=abc123"
PASTE_INSTRUCTION="paste that address here and press Enter"

# Stub of deliver_saml_id for the child: records the id and exits with DELIVER_RC (default 0)
PASTE_STUBS='
deliver_saml_id() { printf "deliver %s\n" "$*" >>"$CASE_DIR/calls"; return "${DELIVER_RC:-0}"; }
'

test_handle_paste_delivered() {
  run_case "$PASTE_STUBS"'
    handle_paste " '"$REDIRECT"' "'
  assert_eq "paste of a redirect: returns 0" 0 "$STATUS"
  assert_eq "paste of a redirect: delivers the id" "deliver abc123" "$CALLS"
  assert_contains "paste of a redirect: says the login is handed over" "handed to openfortivpn" "$OUT"
}

test_handle_paste_invalid() {
  run_case "$PASTE_STUBS"'
    handle_paste "'"$LOGIN_URL"'"'
  assert_eq "paste of another URL: returns 1" 1 "$STATUS"
  assert_eq "paste of another URL: no delivery" "" "$CALLS"
  assert_eq "paste of another URL: explains the expected line" \
    "Not a redirect URL: expected http://127.0.0.1:8020/?id=…" "$OUT"
}

test_handle_paste_empty() {
  run_case "$PASTE_STUBS"'
    handle_paste ""'
  assert_eq "paste of an empty line: returns 1" 1 "$STATUS"
  assert_eq "paste of an empty line: silent" "" "$OUT"
  assert_eq "paste of an empty line: no delivery" "" "$CALLS"

  run_case "$PASTE_STUBS"'
    handle_paste "  "'
  assert_eq "paste of whitespace: returns 1" 1 "$STATUS"
  assert_eq "paste of whitespace: silent" "" "$OUT"
}

test_handle_paste_not_listening() {
  run_case "$PASTE_STUBS"'
    DELIVER_RC=1
    handle_paste "'"$REDIRECT"'"'
  assert_eq "paste when openfortivpn does not listen: returns 1" 1 "$STATUS"
  assert_eq "paste when openfortivpn does not listen: tried to deliver" "deliver abc123" "$CALLS"
  assert_contains "paste when openfortivpn does not listen: says so" "openfortivpn is not listening" "$OUT"
  assert_contains "paste when openfortivpn does not listen: asks to paste again" "paste the redirect again" "$OUT"
}

test_show_saml_url_paste_instruction() {
  run_case "$BROWSER_STUBS"'
    INTERACTIVE=1
    show_saml_url "'"$LOGIN_URL"'"'
  assert_contains "show on a terminal: prints the paste instruction" "$PASTE_INSTRUCTION" "$OUT"

  run_case "$BROWSER_STUBS"'
    show_saml_url "'"$LOGIN_URL"'"'
  assert_not_contains "show detached: no paste instruction" "$PASTE_INSTRUCTION" "$OUT"
}

# Stubs for follow_invocation in the child, on top of the browser and delivery stubs:
# journalctl prints the line of the SAML URL and ends; unit_property reports ActiveState `activating`
# ACTIVATING_PASSES times (default 5), then `active`; sleep returns at once; handle_paste records each line
# it gets and runs the real one. The body ends with the rest of stdin, after `rest:`
FOLLOW_STUBS="$BROWSER_STUBS$PASTE_STUBS"'
journalctl() { printf "%s\n" "Authenticate at '"'$LOGIN_URL'"'"; }
unit_property() {
  local n
  [[ "$2" == ActiveState ]] || return 0
  n=$(($(cat "$CASE_DIR/state-count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$CASE_DIR/state-count"
  if ((n <= ${ACTIVATING_PASSES:-5})); then echo activating; else echo active; fi
}
sleep() { :; }
eval "real_$(declare -f handle_paste)"
handle_paste() { printf "handle_paste %s\n" "$1" >>"$CASE_DIR/calls"; real_handle_paste "$@"; }
INTERACTIVE=1
'

# follow_case <stdin text>: runs follow_invocation with the stubs, stdin from a pipe that gives <stdin text>
follow_case() {
  run_case "$FOLLOW_STUBS"'
    follow_invocation openfortivpn@work.service inv-1
    echo "returned $?"
    printf "rest: %s\n" "$(cat)"' <(printf '%s' "$1")
}

test_follow_invocation_paste_delivered() {
  follow_case "$REDIRECT"$'\nsecond line\n'
  assert_eq "follow with a pasted redirect: returns 0" 0 "$STATUS"
  assert_contains "follow with a pasted redirect: loop returns 0" "returned 0" "$OUT"
  assert_contains "follow with a pasted redirect: shows the URL" "$LOGIN_URL" "$OUT"
  assert_eq "follow with a pasted redirect: delivered once" "deliver abc123" "$(grep '^deliver' <<<"$CALLS")"
  assert_eq "follow with a pasted redirect: only the first line handled" "handle_paste $REDIRECT" \
    "$(grep '^handle_paste' <<<"$CALLS")"
  assert_contains "follow with a pasted redirect: the second line is not read" "rest: second line" "$OUT"
  assert_contains "follow with a pasted redirect: waits for the tunnel" "Tunnel is up" "$OUT"
}

test_follow_invocation_paste_invalid() {
  follow_case $'garbage\n'
  assert_eq "follow with an invalid paste: returns 0" 0 "$STATUS"
  assert_contains "follow with an invalid paste: explains" "Not a redirect URL" "$OUT"
  assert_eq "follow with an invalid paste: no delivery" 0 "$(count_lines deliver "$CALLS")"
  assert_contains "follow with an invalid paste: runs to the tunnel" "Tunnel is up" "$OUT"
  assert_contains "follow with an invalid paste: loop returns 0" "returned 0" "$OUT"
}

test_follow_invocation_paste_after_invalid() {
  follow_case $'garbage\n'"$REDIRECT"$'\n'
  assert_eq "follow with a paste after an invalid one: delivered once" "deliver abc123" \
    "$(grep '^deliver' <<<"$CALLS")"
  assert_contains "follow with a paste after an invalid one: runs to the tunnel" "Tunnel is up" "$OUT"
}

test_follow_invocation_end_of_input() {
  follow_case ""
  assert_eq "follow at end of input: returns 0" 0 "$STATUS"
  assert_contains "follow at end of input: loop returns 0" "returned 0" "$OUT"
  assert_contains "follow at end of input: runs to the tunnel" "Tunnel is up" "$OUT"
  assert_eq "follow at end of input: stops reading after the end" 1 "$(count_lines handle_paste "$CALLS")"
  assert_eq "follow at end of input: no delivery" 0 "$(count_lines deliver "$CALLS")"
}

test_follow_invocation_last_line_without_newline() {
  follow_case "$REDIRECT"
  assert_eq "follow with a last line without a newline: delivered" "deliver abc123" \
    "$(grep '^deliver' <<<"$CALLS")"
  assert_contains "follow with a last line without a newline: loop returns 0" "returned 0" "$OUT"
  assert_eq "follow with a last line without a newline: read once" 1 "$(count_lines handle_paste "$CALLS")"
}

test_follow_invocation_detached() {
  run_case "$FOLLOW_STUBS"'
    INTERACTIVE=""
    follow_invocation openfortivpn@work.service inv-1
    echo "returned $?"
    printf "rest: %s\n" "$(cat)"' <(printf '%s\n' "$REDIRECT")
  assert_contains "follow detached: loop returns 0" "returned 0" "$OUT"
  assert_eq "follow detached: stdin is not read" 0 "$(count_lines handle_paste "$CALLS")"
  assert_contains "follow detached: stdin left as it is" "rest: $REDIRECT" "$OUT"
}

test_usage_names_the_paste() {
  local out
  out="$("$FORTIVPN" --help 2>&1 </dev/null)"
  assert_contains "usage names the paste" "paste the address its browser ends on" "$out"
  assert_not_contains "usage no longer says the URL is printed only over SSH" "Over SSH" "$out"
  assert_contains "usage keeps the port forward as the alternative" "ssh -L 8020:127.0.0.1:8020" "$out"
}

# ────────────────────────────────────────────────────────────────────────────────

test_source_guard
test_help
test_saml_redirect_id_accepts
test_saml_redirect_id_rejects
test_deliver_saml_id_request
test_deliver_saml_id_retries
test_deliver_saml_id_refused
test_deliver_saml_id_other_error
test_deliver_saml_id_invalid
test_open_saml_browser_wayland
test_open_saml_browser_wayland_fails
test_open_saml_browser_user_manager
test_open_saml_browser_no_session
test_copy_saml_url_wayland
test_copy_saml_url_no_wayland
test_copy_saml_url_wl_copy_fails
test_show_saml_url_interactive
test_show_saml_url_detached
test_show_saml_url_no_session
test_show_saml_url_ignores_ssh
test_handle_paste_delivered
test_handle_paste_invalid
test_handle_paste_empty
test_handle_paste_not_listening
test_show_saml_url_paste_instruction
test_follow_invocation_paste_delivered
test_follow_invocation_paste_invalid
test_follow_invocation_paste_after_invalid
test_follow_invocation_end_of_input
test_follow_invocation_last_line_without_newline
test_follow_invocation_detached
test_usage_names_the_paste

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
