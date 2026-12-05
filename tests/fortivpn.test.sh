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

test_follow_invocation_paste_not_listening() {
  run_case "$FOLLOW_STUBS"'
    DELIVER_RC=1
    follow_invocation openfortivpn@work.service inv-1
    echo "returned $?"' <(printf '%s\n' "$REDIRECT" "$REDIRECT")
  assert_contains "follow when openfortivpn does not listen: asks to paste again" "paste the redirect again" "$OUT"
  assert_eq "follow when openfortivpn does not listen: the paste again is delivered too" 2 \
    "$(count_lines deliver "$CALLS")"
  assert_contains "follow when openfortivpn does not listen: runs to the tunnel" "Tunnel is up" "$OUT"
  assert_contains "follow when openfortivpn does not listen: loop returns 0" "returned 0" "$OUT"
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
#  Wrapper that restarts the SAML listener
# ────────────────────────────────────────────────────────────────────────────────

WRAPPER="$ROOT/system/openfortivpn-saml"
FAKE="$TMP/fake-openfortivpn"

LISTENING="INFO:   Listening for SAML login on port 8020"
GIVE_UP="ERROR:  Finally failed to retrieve SAML authentication token"
TUNNEL_UP="INFO:   Tunnel is up and running."
CLOSED="INFO:   Closed connection to gateway."

# The fake openfortivpn the wrapper runs through OPENFORTIVPN_BIN. The lines it prints are the ones above.
cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
# Fake openfortivpn for the tests of system/openfortivpn-saml.
# FAKE_RUNS lists the behaviour of each run, the last one repeats; the counter FAKE_DIR/count tells the runs
# apart. Every run appends its arguments to FAKE_DIR/args. A run that waits writes "<its PID> <parent PID>"
# to FAKE_DIR/ready and waits until FAKE_DIR/release exists, at most 10 s.

LISTENING="INFO:   Listening for SAML login on port 8020"
GIVE_UP="ERROR:  Finally failed to retrieve SAML authentication token"
TUNNEL_UP="INFO:   Tunnel is up and running."
CLOSED="INFO:   Closed connection to gateway."

n=$(($(cat "$FAKE_DIR/count" 2>/dev/null || echo 0) + 1))
echo "$n" >"$FAKE_DIR/count"
printf '%s\n' "$*" >>"$FAKE_DIR/args"
read -ra runs <<<"$FAKE_RUNS"
((n <= ${#runs[@]})) || n=${#runs[@]}

wait_for_release() {
  local i
  echo "$$ $PPID" >"$FAKE_DIR/ready.tmp"
  mv "$FAKE_DIR/ready.tmp" "$FAKE_DIR/ready"
  for ((i = 0; i < 100; i++)); do
    [[ -e "$FAKE_DIR/release" ]] && return 0
    sleep 0.1
  done
  exit 99
}

case "${runs[n - 1]}" in
  give-up)
    printf '%s\n' "$LISTENING" "$GIVE_UP"
    exit 1
    ;;
  tunnel)
    printf '%s\n' "$LISTENING" "  two leading spaces" 'a back\slash \n' "$TUNNEL_UP"
    printf '%s' "last line without a newline"
    exit 0
    ;;
  error)
    printf '%s\n' "ERROR:  Could not authenticate to gateway."
    exit 3
    ;;
  up-then-give-up)
    printf '%s\n' "$TUNNEL_UP" "$GIVE_UP"
    exit 1
    ;;
  up-until-term)
    trap 'printf "%s\n" "$CLOSED"; exit 2' TERM
    printf '%s\n' "$TUNNEL_UP"
    wait_for_release
    exit 0
    ;;
  give-up-on-term)
    trap 'printf "%s\n" "$GIVE_UP"; exit 1' TERM
    printf '%s\n' "$LISTENING"
    wait_for_release
    exit 0
    ;;
  close-then-exit-5)
    exec >&- 2>&-
    wait_for_release
    exit 5
    ;;
  wait-for-login)
    printf '%s\n' "$LISTENING"
    wait_for_release
    exit 0
    ;;
esac
EOF
chmod +x "$FAKE"

# start_wrapper <profile> <fake runs>: starts the wrapper against the fake in the background, inside a child
# bash that ends the output with "status N" and reports on stderr when the wrapper was killed by a signal.
# Sets WRAPPER_DIR, the state of the fake and the output of the case, and WRAPPER_RUNNER, the child bash
start_wrapper() {
  WRAPPER_DIR="$(mktemp -d "$TMP/wrapper.XXXXXX")"
  FAKE_PID=""
  WRAPPER_PID=""
  env OPENFORTIVPN_BIN="$FAKE" FAKE_DIR="$WRAPPER_DIR" FAKE_RUNS="$2" \
    bash -c '"$1" "$2"; echo "status $?"' wrapper-test "$WRAPPER" "$1" \
    >"$WRAPPER_DIR/out" 2>"$WRAPPER_DIR/err" </dev/null &
  WRAPPER_RUNNER=$!
}

# runs_program <pid> <path>: the process <pid> runs the script <path>
runs_program() {
  [[ "$(tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null)" == *"$2"* ]]
}

# wait_ready: waits at most 5 s until a waiting run of the fake is ready; sets FAKE_PID and WRAPPER_PID.
# Returns 1 when it is not ready, or when the processes are not the fake and the wrapper of this case,
# so a test never signals a process it did not start
wait_ready() {
  local i fake wrapper
  for ((i = 0; i < 50; i++)); do
    if [[ -s "$WRAPPER_DIR/ready" ]]; then
      read -r fake wrapper <"$WRAPPER_DIR/ready"
      runs_program "$fake" "$FAKE" && runs_program "$wrapper" "$WRAPPER" || return 1
      FAKE_PID="$fake"
      WRAPPER_PID="$wrapper"
      return 0
    fi
    sleep 0.1
  done
  return 1
}

# finish_wrapper <name>: lets a waiting fake go and waits for the child bash at most 10 s; kills what is left
# of the case after that. Sets OUT (the wrapper's output), STATUS (its exit status), ERR (stderr of the child
# bash) and RUNS (the number of runs of the fake)
finish_wrapper() {
  local i pid
  : >"$WRAPPER_DIR/release"
  for ((i = 0; i < 100; i++)); do
    kill -0 "$WRAPPER_RUNNER" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$WRAPPER_RUNNER" 2>/dev/null; then
    fail "$1: the wrapper ends within 10 s"
    for pid in $(pgrep -P "$WRAPPER_RUNNER"); do
      pkill -KILL -P "$pid"
      kill -KILL "$pid"
    done
    kill -KILL "$WRAPPER_RUNNER"
  fi
  wait "$WRAPPER_RUNNER" 2>/dev/null
  OUT="$(sed '$d' "$WRAPPER_DIR/out")"
  STATUS="$(tail -n 1 "$WRAPPER_DIR/out" | sed -n 's/^status //p')"
  ERR="$(<"$WRAPPER_DIR/err")"
  RUNS="$(cat "$WRAPPER_DIR/count" 2>/dev/null || echo 0)"
}

# lines <line>...: the lines joined as the output of a command
lines() {
  printf '%s\n' "$@"
}

test_wrapper_restarts_after_give_up() {
  local name="wrapper after two give-ups"
  start_wrapper work "give-up give-up tunnel"
  finish_wrapper "$name"
  assert_eq "$name: three runs" 3 "$RUNS"
  assert_eq "$name: every line passed through unchanged and in order" \
    "$(lines "$LISTENING" "$GIVE_UP" "$LISTENING" "$GIVE_UP" \
      "$LISTENING" "  two leading spaces" 'a back\slash \n' "$TUNNEL_UP" "last line without a newline")" \
    "$OUT"
  assert_eq "$name: exits with the status of the last run" 0 "$STATUS"
  assert_eq "$name: every run gets the profile's config and --saml-login" \
    "-c /etc/openfortivpn/work.conf --saml-login" "$(sort -u "$WRAPPER_DIR/args")"
  assert_eq "$name: nothing on stderr" "" "$ERR"
}

test_wrapper_other_error() {
  local name="wrapper on another error"
  start_wrapper work "error tunnel"
  finish_wrapper "$name"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_eq "$name: exits with the status of openfortivpn" 3 "$STATUS"
  assert_eq "$name: passes the error through" "ERROR:  Could not authenticate to gateway." "$OUT"
}

test_wrapper_give_up_after_tunnel() {
  local name="wrapper on a give-up line after the tunnel came up"
  start_wrapper work "up-then-give-up tunnel"
  finish_wrapper "$name"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_eq "$name: exits with the status of openfortivpn" 1 "$STATUS"
  assert_eq "$name: passes the lines through" "$(lines "$TUNNEL_UP" "$GIVE_UP")" "$OUT"
}

test_wrapper_term_while_up() {
  local name="wrapper on SIGTERM while the tunnel is up"
  start_wrapper work "up-until-term tunnel"
  if wait_ready; then
    kill -TERM "$WRAPPER_PID" "$FAKE_PID"
  else
    fail "$name: the fake gets ready"
  fi
  finish_wrapper "$name"
  assert_eq "$name: passes the shutdown line through" "$(lines "$TUNNEL_UP" "$CLOSED")" "$OUT"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_eq "$name: exits with the status of openfortivpn" 2 "$STATUS"
  assert_not_contains "$name: not killed by the signal" "Terminated" "$ERR"
}

test_wrapper_term_then_give_up() {
  local name="wrapper on SIGTERM followed by the give-up line"
  start_wrapper work "give-up-on-term tunnel"
  if wait_ready; then
    kill -TERM "$WRAPPER_PID" "$FAKE_PID"
  else
    fail "$name: the fake gets ready"
  fi
  finish_wrapper "$name"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_eq "$name: exits with the status of openfortivpn" 1 "$STATUS"
  assert_eq "$name: passes the lines through" "$(lines "$LISTENING" "$GIVE_UP")" "$OUT"
}

test_wrapper_term_during_wait() {
  local name="wrapper on SIGTERM after openfortivpn closed its output"
  start_wrapper work "close-then-exit-5"
  if wait_ready; then
    # Time for the wrapper to see the end of the output and wait for the exit status
    sleep 0.2
    kill -TERM "$WRAPPER_PID"
    sleep 0.2
  else
    fail "$name: the fake gets ready"
  fi
  finish_wrapper "$name"
  assert_eq "$name: exits with the status of openfortivpn" 5 "$STATUS"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_not_contains "$name: not killed by the signal" "Terminated" "$ERR"
}

test_wrapper_openfortivpn_killed() {
  local name

  name="wrapper when SIGTERM kills openfortivpn during the login"
  start_wrapper work "wait-for-login tunnel"
  if wait_ready; then
    kill -TERM "$WRAPPER_PID" "$FAKE_PID"
  else
    fail "$name: the fake gets ready"
  fi
  finish_wrapper "$name"
  assert_contains "$name: ends by SIGTERM itself" "Terminated" "$ERR"
  assert_eq "$name: the parent sees the status of SIGTERM" 143 "$STATUS"
  assert_eq "$name: one run" 1 "$RUNS"
  assert_eq "$name: passes the lines through" "$LISTENING" "$OUT"

  name="wrapper when only openfortivpn is killed by SIGTERM"
  start_wrapper work "wait-for-login tunnel"
  if wait_ready; then
    kill -TERM "$FAKE_PID"
  else
    fail "$name: the fake gets ready"
  fi
  finish_wrapper "$name"
  assert_contains "$name: ends by SIGTERM itself" "Terminated" "$ERR"
  assert_eq "$name: one run" 1 "$RUNS"
}

test_wrapper_invalid_profile() {
  local profile
  for profile in "bad/name" "../work" "a b" ""; do
    start_wrapper "$profile" "tunnel"
    finish_wrapper "wrapper with the profile '$profile'"
    assert_eq "wrapper with the profile '$profile': prints the error as openfortivpn does" \
      "ERROR:  invalid profile '$profile'" "$OUT"
    assert_eq "wrapper with the profile '$profile': exits 1" 1 "$STATUS"
    assert_eq "wrapper with the profile '$profile': openfortivpn is not run" 0 "$RUNS"
  done
}

# ────────────────────────────────────────────────────────────────────────────────
#  Installing and removing the wrapper
# ────────────────────────────────────────────────────────────────────────────────

SAML_CONF="$ROOT/system/saml.conf"
INSTALL="$ROOT/install.sh"
UNINSTALL="$ROOT/uninstall.sh"

# script_var <file> <name>: the value of the top-level assignment <name>=<value> in <file>
script_var() {
  sed -n "s/^$2=//p" "$1"
}

test_wrapper_paths_match() {
  local exec_start installed removed
  # The last non-empty ExecStart= of the drop-in, without the arguments
  exec_start="$(sed -n 's/^ExecStart=\([^ ]\+\).*/\1/p' "$SAML_CONF" | tail -n 1)"
  installed="$(script_var "$INSTALL" SAML_WRAPPER)"
  removed="$(script_var "$UNINSTALL" SAML_WRAPPER)"

  assert_eq "drop-in runs the wrapper" "/usr/local/lib/openfortivpn-saml" "$exec_start"
  assert_contains "drop-in passes the profile to the wrapper" "ExecStart=$exec_start %i" "$(<"$SAML_CONF")"
  assert_eq "install.sh installs the wrapper where the drop-in runs it" "$exec_start" "$installed"
  assert_eq "uninstall.sh removes the wrapper the drop-in runs" "$exec_start" "$removed"
  assert_contains "install.sh installs the wrapper root-owned, mode 755" \
    'sudo install -D -m 755 -o root -g root "$PLUGIN_DIR/system/openfortivpn-saml" "$SAML_WRAPPER"' "$(<"$INSTALL")"
  assert_contains "install.sh requires the wrapper" "system/openfortivpn-saml" \
    "$(grep '^for f in ' "$INSTALL")"
  assert_contains "uninstall.sh removes the wrapper" 'sudo rm -f "$SAML_WRAPPER"' "$(<"$UNINSTALL")"
}

test_wrapper_installed_before_dropin() {
  local wrapper_line dropin_line
  wrapper_line="$(grep -n 'system/openfortivpn-saml" "\$SAML_WRAPPER"' "$INSTALL" | cut -d: -f1)"
  dropin_line="$(grep -n 'system/saml.conf" /etc/systemd' "$INSTALL" | cut -d: -f1)"
  if [[ -n "$wrapper_line" && -n "$dropin_line" ]] && ((wrapper_line < dropin_line)); then
    pass "install.sh installs the wrapper before the drop-in that runs it"
  else
    fail "install.sh installs the wrapper before the drop-in that runs it" \
      "wrapper at line '$wrapper_line', drop-in at line '$dropin_line'"
  fi
}

test_saml_conf_settings() {
  local conf
  conf="$(<"$SAML_CONF")"
  assert_contains "drop-in accepts READY=1 from a child of the wrapper" $'\nNotifyAccess=all\n' "$conf"
  assert_contains "drop-in keeps the journal tag of openfortivpn" $'\nSyslogIdentifier=openfortivpn\n' "$conf"
  assert_contains "drop-in keeps Restart=no" $'\nRestart=no\n' "$conf"
  assert_contains "drop-in keeps the 5 minutes" $'\nTimeoutStartSec=5min\n' "$conf"
  assert_not_contains "drop-in no longer runs openfortivpn directly" "ExecStart=/usr/bin/openfortivpn" "$conf"
}

test_scripts_parse() {
  local f out
  for f in install.sh uninstall.sh bin/fortivpn system/openfortivpn-saml; do
    out="$(bash -n "$ROOT/$f" 2>&1)"
    assert_eq "bash -n $f" "" "$out"
  done
}

test_wrapper_mode() {
  assert_eq "system/openfortivpn-saml is executable in git" 100755 \
    "$(git -C "$ROOT" ls-files -s system/openfortivpn-saml | cut -d' ' -f1)"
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
test_follow_invocation_paste_not_listening
test_follow_invocation_end_of_input
test_follow_invocation_last_line_without_newline
test_follow_invocation_detached
test_usage_names_the_paste
test_wrapper_restarts_after_give_up
test_wrapper_other_error
test_wrapper_give_up_after_tunnel
test_wrapper_term_while_up
test_wrapper_term_then_give_up
test_wrapper_term_during_wait
test_wrapper_openfortivpn_killed
test_wrapper_invalid_profile
test_wrapper_paths_match
test_wrapper_installed_before_dropin
test_saml_conf_settings
test_scripts_parse
test_wrapper_mode

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
