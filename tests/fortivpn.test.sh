#!/usr/bin/env bash

# Tests for bin/fortivpn, the SAML wrapper system/openfortivpn-saml (run against a fake openfortivpn named by
# OPENFORTIVPN_BIN and a fake openfortivpn-split named by OPENFORTIVPN_SPLIT), the settings of the systemd units and
# install.sh/uninstall.sh (run with every system command replaced by a recording stub).
# Run: bash tests/fortivpn.test.sh
# Plain bash, no framework. Every case runs in a child `bash -c` that sources bin/fortivpn,
# so the code under test runs with `set -euo pipefail` as in production and an `exit` ends only that case.
# The harness itself runs without `set -e` and counts the failures.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FORTIVPN="$ROOT/bin/fortivpn"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=tests/assert.sh
source "$ROOT/tests/assert.sh"
CASE_RUNNER=()

# ────────────────────────────────────────────────────────────────────────────────
#  Running one case
# ────────────────────────────────────────────────────────────────────────────────

# run_case <body> [stdin file]
# Runs <body> in a child bash that sourced bin/fortivpn, with a fixed environment:
# INTERACTIVE empty, no graphical or SSH session, no proxy, OSC 52 replaced by a stub.
# Sets OUT (stdout and stderr together) and STATUS. CASE_DIR is a fresh directory of the case;
# stubs write their calls to $CASE_DIR/calls, which CALLS holds afterwards.
# The command in the array CASE_RUNNER, when set, runs the child bash: see pty_follow_case
run_case() {
  local body="$1" input="${2:-/dev/null}"
  CASE_DIR="$(mktemp -d "$TMP/case.XXXXXX")"
  : >"$CASE_DIR/calls"
  OUT="$(
    env -u WAYLAND_DISPLAY -u SSH_CONNECTION \
      -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      CASE_DIR="$CASE_DIR" \
      "${CASE_RUNNER[@]}" bash -c '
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
  long_id="$(printf 'a%.0s' {1..1013})"

  assert_redirect_id "full URL" "http://127.0.0.1:8020/?id=abc123XYZ" "abc123XYZ"
  assert_redirect_id "localhost" "http://localhost:8020/?id=abc123" "abc123"
  assert_redirect_id "no scheme" "127.0.0.1:8020/?id=abc123" "abc123"
  assert_redirect_id "no scheme, localhost" "localhost:8020/?id=abc123" "abc123"
  assert_redirect_id "surrounding whitespace" $'  \thttp://127.0.0.1:8020/?id=abc123 \r' "abc123"
  assert_redirect_id "parameters after the id" "http://127.0.0.1:8020/?id=abc123&foo=bar&x=1" "abc123"
  assert_redirect_id "id with -" "http://127.0.0.1:8020/?id=ab-12-CD" "ab-12-CD"
  assert_redirect_id "id of 1013 characters, the most openfortivpn reads" "http://127.0.0.1:8020/?id=$long_id" \
    "$long_id"
}

test_saml_redirect_id_rejects() {
  local too_long_id
  too_long_id="$(printf 'a%.0s' {1..1014})"

  assert_not_redirect "other host" "http://10.0.0.1:8020/?id=abc123"
  assert_not_redirect "other port" "http://127.0.0.1:8021/?id=abc123"
  assert_not_redirect "https" "https://127.0.0.1:8020/?id=abc123"
  assert_not_redirect "other path" "http://127.0.0.1:8020/login?id=abc123"
  assert_not_redirect "no path" "http://127.0.0.1:8020?id=abc123"
  assert_not_redirect "empty id" "http://127.0.0.1:8020/?id="
  assert_not_redirect "empty id before parameters" "http://127.0.0.1:8020/?id=&foo=bar"
  assert_not_redirect "_ in the id" "http://127.0.0.1:8020/?id=abc_123"
  assert_not_redirect "% in the id" "http://127.0.0.1:8020/?id=abc%20123"
  assert_not_redirect "id of 1014 characters, cut off by openfortivpn's read" "http://127.0.0.1:8020/?id=$too_long_id"
  assert_not_redirect "login URL of the gateway" "https://vpn.example.com:443/remote/saml/start?redirect=1"
  assert_not_redirect "text around the URL" "see http://127.0.0.1:8020/?id=abc123"
  assert_not_redirect "empty line" ""
  assert_not_redirect "whitespace only" "   "
}

# A UTF-8 locale in which the ranges A-Z, a-z and 0-9 of a bash regex match more than ASCII
UTF8_LOCALE=en_US.utf8
# Letters and digits outside ASCII: Latin with an accent, a titlecase digraph, a superscript, a fraction,
# an Arabic-Indic digit, a fullwidth letter
NON_ASCII=(é Ä ǅ ² ½ ٣ ａ)

# Without this the tests of the non-ASCII names would pass in any locale
test_utf8_locale_ranges() {
  local out
  out="$(LC_ALL="$UTF8_LOCALE" bash -c '[[ "é²" =~ ^[a-z][0-9]$ ]] && echo wide' 2>&1)"
  assert_eq "the locale $UTF8_LOCALE is installed, and its ranges a-z and 0-9 match é and ²" wide "$out"
}

test_saml_redirect_id_non_ascii() {
  local char
  for char in "${NON_ASCII[@]}"; do
    run_case "LC_ALL=$UTF8_LOCALE; saml_redirect_id 'http://127.0.0.1:8020/?id=ab${char}12'"
    assert_eq "id with '$char' in $UTF8_LOCALE: not a redirect" "1 " "$STATUS $OUT"
  done
}

test_list_profiles_non_ascii() {
  run_case '
    LC_ALL='"$UTF8_LOCALE"'
    PROFILE_DIR="$CASE_DIR/profiles"
    mkdir "$PROFILE_DIR"
    touch "$PROFILE_DIR/work.conf" "$PROFILE_DIR/café.conf" "$PROFILE_DIR/work².conf"
    list_profiles
    require_profile café'
  assert_eq "profiles in $UTF8_LOCALE: names outside ASCII are skipped, and require_profile rejects them" \
    $'work\nError: Unknown profile \'café\'. Available: work' "$OUT"
  assert_eq "profiles in $UTF8_LOCALE: require_profile of a name outside ASCII exits 1" 1 "$STATUS"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Delivering the id to openfortivpn
# ────────────────────────────────────────────────────────────────────────────────

# Stubs of curl and sleep for the child. curl records its arguments and stdin, counts its calls in
# $CASE_DIR/curl-count, writes CURL_ERR to stderr when it fails and exits with the status the list CURL_RESULTS
# gives for that call (the last one repeats). sleep only records its argument.
DELIVER_STUBS='
curl() {
  local n results
  n=$(($(cat "$CASE_DIR/curl-count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$CASE_DIR/curl-count"
  printf "curl %s\n" "$*" >>"$CASE_DIR/calls"
  cat >>"$CASE_DIR/curl-stdin"
  read -ra results <<<"${CURL_RESULTS:-0}"
  ((n <= ${#results[@]})) || n=${#results[@]}
  if ((results[n - 1] != 0)) && [[ -n "${CURL_ERR:-}" ]]; then printf "%s\n" "$CURL_ERR" >&2; fi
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
  assert_eq "deliver: returns 0 when the request reached openfortivpn" 0 "$STATUS"
  assert_eq "deliver: curl is called once" 1 "$(count_lines curl "$CALLS")"
  assert_contains "deliver: the URL arrives on curl's stdin" "http://127.0.0.1:8020/?id=ab-12-CD" "$stdin"
  assert_not_contains "deliver: the id is not among curl's arguments" "ab-12-CD" "$CALLS"
  assert_contains "deliver: curl reads its config from stdin" "--config -" "$CALLS"
  assert_contains "deliver: curl bypasses any proxy" "--noproxy *" "$CALLS"
  assert_contains "deliver: a hung listener does not block fortivpn" "--max-time 5" "$CALLS"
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
    CURL_ERR="curl: (7) Failed to connect to 127.0.0.1 port 8020"
    deliver_saml_id abc123'
  assert_eq "deliver to a closed port: returns 1" 1 "$STATUS"
  assert_eq "deliver to a closed port: gives up after 10 calls, about 5 s" 10 "$(count_lines curl "$CALLS")"
  assert_eq "deliver to a closed port: no wait after the last call" 9 "$(count_lines sleep "$CALLS")"
  assert_eq "deliver to a closed port: prints nothing, handle_paste explains" "" "$OUT"
}

test_deliver_saml_id_other_error() {
  local err="curl: (28) Operation timed out after 5000 milliseconds with 0 bytes received"
  run_case "$DELIVER_STUBS"'
    CURL_RESULTS="28"
    CURL_ERR="'"$err"'"
    deliver_saml_id abc123'
  assert_eq "deliver on another curl error: returns 2" 2 "$STATUS"
  assert_eq "deliver on another curl error: no retry" 1 "$(count_lines curl "$CALLS")"
  assert_eq "deliver on another curl error: prints curl's error" \
    "Could not hand the redirect to openfortivpn: $err" "$OUT"

  run_case "$DELIVER_STUBS"'
    CURL_RESULTS="52"
    deliver_saml_id abc123'
  assert_eq "deliver on a silent curl error: names curl's status" \
    "Could not hand the redirect to openfortivpn: curl exit status 52" "$OUT"
}

test_deliver_saml_id_invalid() {
  local too_long_id char
  too_long_id="$(printf 'a%.0s' {1..1014})"

  run_case "$DELIVER_STUBS"'
    deliver_saml_id "abc\" -H x"'
  assert_eq "deliver of an invalid id: returns 2" 2 "$STATUS"
  assert_eq "deliver of an invalid id: curl is not called" "" "$CALLS"
  assert_eq "deliver of an invalid id: says why" "Could not hand the redirect to openfortivpn: invalid id" "$OUT"

  run_case "$DELIVER_STUBS"'
    deliver_saml_id '"$too_long_id"
  assert_eq "deliver of an id longer than openfortivpn reads: returns 2" 2 "$STATUS"
  assert_eq "deliver of an id longer than openfortivpn reads: curl is not called" "" "$CALLS"

  for char in "${NON_ASCII[@]}"; do
    run_case "$DELIVER_STUBS"'
      LC_ALL='"$UTF8_LOCALE"'
      deliver_saml_id ab'"$char"'12'
    assert_eq "deliver of an id with '$char' in $UTF8_LOCALE: returns 2, curl is not called" "2 " "$STATUS $CALLS"
  done
}

# One-shot SAML listener on 127.0.0.1 for the delivery through the real curl: binds a free port (never 8020) and
# prints it, then, as openfortivpn does, reads the request with one read of at most 1023 bytes, writes it to the
# file argv[1] and answers 200 OK. Gives up after 10 s without a connection
LISTENER_PY='
import socket, sys
srv = socket.socket()
srv.bind(("127.0.0.1", 0))
port = srv.getsockname()[1]
if port == 8020:
    sys.exit(1)
srv.listen(1)
srv.settimeout(10)
print(port, flush=True)
conn, _ = srv.accept()
request = conn.recv(1023)
open(sys.argv[1], "wb").write(request)
conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
conn.close()
'

# A port on 127.0.0.1 nothing listens on: bound by the kernel's choice and closed again
closed_port() {
  python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

test_deliver_saml_id_real_curl() {
  local dir port="" dead i listener request
  dir="$(mktemp -d "$TMP/listener.XXXXXX")"
  dead="$(closed_port)"

  : >"$dir/port"
  python3 -I -c "$LISTENER_PY" "$dir/request" >"$dir/port" 2>/dev/null &
  listener=$!
  for ((i = 0; i < 50; i++)); do
    port="$(<"$dir/port")"
    [[ -z "$port" ]] || break
    sleep 0.1
  done
  if [[ -z "$port" || "$port" == 8020 ]]; then
    fail "real curl: the local listener starts"
    kill "$listener" 2>/dev/null
    wait "$listener" 2>/dev/null
    return
  fi

  # A dead proxy in every proxy variable: the request reaches the listener only with --noproxy
  run_case '
    export http_proxy=http://127.0.0.1:'"$dead"' HTTP_PROXY=http://127.0.0.1:'"$dead"'
    export all_proxy=http://127.0.0.1:'"$dead"' ALL_PROXY=http://127.0.0.1:'"$dead"'
    SAML_PORT='"$port"'
    deliver_saml_id ab-12-CD'
  wait "$listener" 2>/dev/null
  request="$(head -n 1 "$dir/request" 2>/dev/null)"
  assert_eq "real curl: returns 0 on the answer of the listener" 0 "$STATUS"
  assert_eq "real curl: prints nothing" "" "$OUT"
  assert_eq "real curl: the listener gets GET /?id=<id>, past the proxy" $'GET /?id=ab-12-CD HTTP/1.1\r' "$request"

  run_case 'sleep() { :; }
    SAML_PORT='"$dead"'
    deliver_saml_id ab-12-CD'
  assert_eq "real curl to a closed port: returns 1" 1 "$STATUS"
  assert_eq "real curl to a closed port: prints nothing" "" "$OUT"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Opening the browser and copying the URL
# ────────────────────────────────────────────────────────────────────────────────

LOGIN_URL="https://vpn.example.com/remote/saml/start?redirect=1"

# Stubs of the browser launchers and the clipboard for the child; each records its call.
# systemctl exits with GRAPHICAL_SESSION_RC (default 1: no graphical session), omarchy-launch-browser with
# BROWSER_RC, wl-copy with WL_COPY_RC. The launchers and wl-copy read their stdin as a program that inherits the
# terminal could, and record what they got as "<name> stdin <text>": they must get nothing of the paste
BROWSER_STUBS='
record_stdin() {
  local text
  text="$(cat)"
  [[ -z "$text" ]] || printf "%s stdin %s\n" "$1" "$text" >>"$CASE_DIR/calls"
}
omarchy-launch-browser() {
  printf "omarchy-launch-browser %s\n" "$*" >>"$CASE_DIR/calls"
  record_stdin omarchy-launch-browser
  return "${BROWSER_RC:-0}"
}
systemctl() { printf "systemctl %s\n" "$*" >>"$CASE_DIR/calls"; return "${GRAPHICAL_SESSION_RC:-1}"; }
systemd-run() { printf "systemd-run %s\n" "$*" >>"$CASE_DIR/calls"; record_stdin systemd-run; }
wl-copy() { printf "wl-copy %s\n" "$*" >>"$CASE_DIR/calls"; record_stdin wl-copy; return "${WL_COPY_RC:-0}"; }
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
  assert_contains "show on a terminal: says the browser is open" "Opened the login in the browser" "$OUT"
  assert_not_contains "show on a terminal: no word of a missing browser" "No browser on this host" "$OUT"
}

test_show_saml_url_launcher_fails() {
  run_case "$BROWSER_STUBS"'
    WAYLAND_DISPLAY=wayland-1
    BROWSER_RC=3
    INTERACTIVE=1
    show_saml_url "'"$LOGIN_URL"'"'
  assert_eq "show with a failing launcher: returns 0" 0 "$STATUS"
  assert_contains "show with a failing launcher: says there is no browser" "No browser on this host" "$OUT"
  assert_not_contains "show with a failing launcher: does not claim the browser is open" \
    "Opened the login in the browser" "$OUT"
  assert_eq "show with a failing launcher: prints the URL on its own line" 1 "$(grep -cxF "$LOGIN_URL" <<<"$OUT")"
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
  assert_contains "show without a graphical session: says there is no browser" "No browser on this host" "$OUT"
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

test_handle_paste_delivery_failed() {
  run_case "$PASTE_STUBS"'
    DELIVER_RC=2
    handle_paste "'"$REDIRECT"'"'
  assert_eq "paste whose delivery failed after connecting: returns 1" 1 "$STATUS"
  assert_eq "paste whose delivery failed after connecting: tried to deliver" "deliver abc123" "$CALLS"
  assert_not_contains "paste whose delivery failed after connecting: does not claim no listener" \
    "is not listening" "$OUT"
  assert_not_contains "paste whose delivery failed after connecting: does not ask to paste again" \
    "paste the redirect again" "$OUT"
  assert_not_contains "paste whose delivery failed after connecting: not handed over" "handed to openfortivpn" "$OUT"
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
# `journalctl -f` prints FOLLOW_JOURNAL (default: the line of the SAML URL) and then blocks, as the real one does,
# so every later pass of the loop ends on the read timeout; it is killed when follow_invocation returns and ends
# by itself after 10 s. journalctl without -f prints the journal of a failed invocation. unit_property reports
# ActiveState `activating` ACTIVATING_PASSES times (default 1), then FINAL_STATE (default `active`);
# in_foreground exits with FOREGROUND_RC (default 0); sleep returns at once; handle_paste records each line it
# gets and runs the real one. The body ends with the rest of stdin, after `rest:`
FAILED_LINE="ERROR:  Could not authenticate to gateway."
FOLLOW_STUBS="$BROWSER_STUBS$PASTE_STUBS"'
journalctl() {
  if [[ " $* " == *" -f "* ]]; then
    printf "%s\n" "${FOLLOW_JOURNAL-Authenticate at '"'$LOGIN_URL'"'}"
    exec sleep 10
  fi
  printf "%s\n" "'"$FAILED_LINE"'"
}
unit_property() {
  local n
  [[ "$2" == ActiveState ]] || return 0
  n=$(($(cat "$CASE_DIR/state-count" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$CASE_DIR/state-count"
  if ((n <= ${ACTIVATING_PASSES:-1})); then echo activating; else echo "${FINAL_STATE:-active}"; fi
}
in_foreground() { return "${FOREGROUND_RC:-0}"; }
sleep() { :; }
eval "real_$(declare -f handle_paste)"
handle_paste() { printf "handle_paste %s\n" "$1" >>"$CASE_DIR/calls"; real_handle_paste "$@"; }
INTERACTIVE=1
'

# follow_case <stdin text> [settings]: runs follow_invocation with the stubs and the shell code [settings],
# stdin from a pipe that gives <stdin text>
follow_case() {
  run_case "$FOLLOW_STUBS${2:-}"'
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

test_follow_invocation_paste_on_timeout_pass() {
  # The URL comes with the first pass; the paste arrives only on the second pass, which ends on the read timeout
  follow_case $'garbage\n'"$REDIRECT"$'\n'
  assert_eq "follow with a paste on a pass after the URL: delivered once" "deliver abc123" \
    "$(grep '^deliver' <<<"$CALLS")"
  assert_eq "follow with a paste on a pass after the URL: both lines handled" \
    "$(printf 'handle_paste %s\n' garbage "$REDIRECT")" "$(grep '^handle_paste' <<<"$CALLS")"
}

test_follow_invocation_journal_gone() {
  # journalctl ends after the URL: the loop keeps watching the unit state and reading the paste
  follow_case "$REDIRECT"$'\n' '
    journalctl() { printf "%s\n" "Authenticate at '"'$LOGIN_URL'"'"; }'
  assert_contains "follow after journalctl ended: loop returns 0" "returned 0" "$OUT"
  assert_eq "follow after journalctl ended: the paste is delivered" "deliver abc123" "$(grep '^deliver' <<<"$CALLS")"
  assert_contains "follow after journalctl ended: runs to the tunnel" "Tunnel is up" "$OUT"
}

test_follow_invocation_no_url_yet() {
  follow_case "$REDIRECT"$'\n' 'FOLLOW_JOURNAL="INFO:   Connecting to gateway"'
  assert_contains "follow before the URL is shown: loop returns 0" "returned 0" "$OUT"
  assert_eq "follow before the URL is shown: stdin is not read" 0 "$(count_lines handle_paste "$CALLS")"
  assert_contains "follow before the URL is shown: stdin left as it is" "rest: $REDIRECT" "$OUT"
}

test_follow_invocation_background() {
  follow_case "$REDIRECT"$'\n' 'FOREGROUND_RC=1'
  assert_contains "follow as a background job: loop returns 0" "returned 0" "$OUT"
  assert_contains "follow as a background job: shows the URL" "$LOGIN_URL" "$OUT"
  assert_eq "follow as a background job: the terminal is not read" 0 "$(count_lines handle_paste "$CALLS")"
  assert_contains "follow as a background job: stdin left as it is" "rest: $REDIRECT" "$OUT"
}

test_follow_invocation_unit_fails() {
  # The unit fails on the second pass, after an invalid paste and while a paste is still awaited
  run_case "$FOLLOW_STUBS"'
    ACTIVATING_PASSES=1
    FINAL_STATE=failed
    follow_invocation openfortivpn@work.service inv-1
    echo "not reached"' <(printf '%s\n' garbage other "never read")
  assert_eq "follow when the unit fails: exits 1" 1 "$STATUS"
  assert_contains "follow when the unit fails: says why" "VPN failed to start (failed): $FAILED_LINE" "$OUT"
  assert_contains "follow when the unit fails: names the log" "Log: fortivpn log work" "$OUT"
  assert_not_contains "follow when the unit fails: does not go on" "not reached" "$OUT"
  assert_eq "follow when the unit fails: stops reading the paste" \
    "$(printf 'handle_paste %s\n' garbage other)" "$(grep '^handle_paste' <<<"$CALLS")"
}

test_follow_invocation_launchers_leave_stdin() {
  follow_case "$REDIRECT"$'\n' '
    WAYLAND_DISPLAY=wayland-1'
  assert_eq "follow with WAYLAND_DISPLAY: the browser and wl-copy are run" 2 \
    "$(count_lines 'omarchy-launch-browser http\|wl-copy --' "$CALLS")"
  assert_eq "follow with WAYLAND_DISPLAY: they read nothing of stdin" 0 "$(grep -c ' stdin ' <<<"$CALLS")"
  assert_eq "follow with WAYLAND_DISPLAY: the paste is delivered" "deliver abc123" "$(grep '^deliver' <<<"$CALLS")"

  follow_case "$REDIRECT"$'\n' '
    GRAPHICAL_SESSION_RC=0'
  assert_eq "follow through the user manager: systemd-run is run" 1 "$(count_lines systemd-run "$CALLS")"
  assert_eq "follow through the user manager: it reads nothing of stdin" 0 "$(grep -c ' stdin ' <<<"$CALLS")"
  assert_eq "follow through the user manager: the paste is delivered" "deliver abc123" \
    "$(grep '^deliver' <<<"$CALLS")"
}

# Runs a command on a pseudo-terminal of its own, in canonical mode as a login shell gets it: argv[1] is the text
# of the output after which the inputs are typed, then the inputs, 1.5 s apart, up to "--", then the command.
# An input takes Python escapes: \n for Enter, \x04 for Ctrl+D. Prints what the terminal showed, without \r.
# Kills the whole session after 8 s and then ends the output with "killed after 8 s"
PTY_PY='
import os, pty, select, signal, sys, time
sep = sys.argv.index("--")
trigger = sys.argv[1].encode()
inputs = [arg.encode().decode("unicode_escape").encode() for arg in sys.argv[2:sep]]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[sep + 1], sys.argv[sep + 1:])
out = b""
typed_at = None
deadline = time.monotonic() + 8
while True:
    if time.monotonic() > deadline:
        os.killpg(pid, signal.SIGKILL)
        out += b"\nkilled after 8 s\n"
        break
    ready, _, _ = select.select([fd], [], [], 0.1)
    if ready:
        try:
            data = os.read(fd, 4096)
        except OSError:  # EIO: nothing holds the terminal any more
            break
        if not data:
            break
        out += data
    if inputs and trigger in out and (typed_at is None or time.monotonic() - typed_at >= 1.5):
        os.write(fd, inputs.pop(0))
        typed_at = time.monotonic()
os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace").replace("\r", ""))
'

# pty_follow_case <activating passes> <input>...: runs follow_invocation with the stubs on a terminal, as
# follow_case does with a pipe; the inputs are typed once the paste instruction is shown
pty_follow_case() {
  local passes="$1"
  shift
  CASE_RUNNER=(python3 -I -c "$PTY_PY" "$PASTE_INSTRUCTION" "$@" --)
  run_case "$FOLLOW_STUBS"'
    ACTIVATING_PASSES='"$passes"'
    follow_invocation openfortivpn@work.service inv-1
    echo "returned $?"'
  CASE_RUNNER=()
}

test_follow_invocation_partial_line_on_terminal() {
  # Ctrl+D after "abc" makes the terminal readable without a newline; the unit becomes active meanwhile
  pty_follow_case 3 'abc\x04'
  assert_not_contains "follow on a terminal after text and Ctrl+D: does not wait for the rest of the line" \
    "killed after 8 s" "$OUT"
  assert_contains "follow on a terminal after text and Ctrl+D: sees the tunnel come up" "Tunnel is up" "$OUT"
  assert_contains "follow on a terminal after text and Ctrl+D: loop returns 0" "returned 0" "$OUT"
  assert_eq "follow on a terminal after text and Ctrl+D: an incomplete line is not handled" 0 \
    "$(count_lines handle_paste "$CALLS")"

  # The rest of the line comes on a later pass: the part read before is kept
  pty_follow_case 5 "${REDIRECT%abc123}"'\x04' 'abc123\n'
  assert_eq "follow on a terminal with a redirect split by Ctrl+D: handled as one line" \
    "handle_paste $REDIRECT" "$(grep '^handle_paste' <<<"$CALLS")"
  assert_eq "follow on a terminal with a redirect split by Ctrl+D: delivered" "deliver abc123" \
    "$(grep '^deliver' <<<"$CALLS")"
  assert_contains "follow on a terminal with a redirect split by Ctrl+D: loop returns 0" "returned 0" "$OUT"

  pty_follow_case 1 "$REDIRECT"'\n'
  assert_eq "follow on a terminal with a pasted redirect: delivered" "deliver abc123" "$(grep '^deliver' <<<"$CALLS")"
}

test_in_foreground() {
  local check out
  check='source "$1"; if in_foreground; then echo "$0 yes"; else echo "$0 no"; fi'
  # script gives the shell a terminal with job control; the job started with & is in the background
  out="$(script -qec "bash -c '$check' foreground '$FORTIVPN'; set -m; bash -c '$check' background '$FORTIVPN' & wait" \
    /dev/null </dev/null 2>&1 | tr -d '\r')"
  assert_contains "in_foreground: true for the foreground job of a terminal" "foreground yes" "$out"
  assert_contains "in_foreground: false for a background job" "background no" "$out"

  out="$(setsid -w bash -c "$check" no-terminal "$FORTIVPN" </dev/null 2>&1)"
  assert_eq "in_foreground: false without a controlling terminal" "no-terminal no" "$out"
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
  assert_contains "usage: the browser opens and the URL is printed also without a terminal" \
    "\`up\` and \`toggle\` open the browser and print the SAML URL; on a terminal they also copy" "$out"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Wrapper that restarts the SAML listener
# ────────────────────────────────────────────────────────────────────────────────

WRAPPER="$ROOT/system/openfortivpn-saml"
FAKE="$TMP/fake-openfortivpn"
FAKE_SPLIT="$TMP/fake-openfortivpn-split"

LISTENING="INFO:   Listening for SAML login on port 8020"
GIVE_UP="ERROR:  Finally failed to retrieve SAML authentication token"
TUNNEL_UP="INFO:   Tunnel is up and running."
CLOSED="INFO:   Closed connection to gateway."

# The fake openfortivpn the wrapper runs through OPENFORTIVPN_BIN. It prints the lines above, which start_wrapper
# passes to it in the environment.
cat >"$FAKE" <<'EOF'
#!/usr/bin/env bash
# Fake openfortivpn for the tests of system/openfortivpn-saml.
# FAKE_RUNS lists the behaviour of each run, the last one repeats; the counter FAKE_DIR/count tells the runs
# apart. Every run appends its arguments to FAKE_DIR/args. A run that waits writes "<its PID> <parent PID>"
# to FAKE_DIR/ready and waits until FAKE_DIR/release exists, at most 10 s.
# LISTENING, GIVE_UP, TUNNEL_UP and CLOSED come from the environment.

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
  give-up-on-stderr)
    printf '%s\n' "$LISTENING"
    printf '%s\n' "$GIVE_UP" >&2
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

# The wrapper runs it through OPENFORTIVPN_SPLIT
cat >"$FAKE_SPLIT" <<'EOF'
#!/usr/bin/env bash
# Fake openfortivpn-split. Every call appends its arguments and the number of runs of openfortivpn so far to
# FAKE_DIR/split. FAKE_MODE is the mode it prints, or
#   error             fails as the real prepare does for an invalid line of the profile file
#   until-term        waits for SIGTERM, then fails as the real prepare does
#   legacy-on-term    waits for SIGTERM, which comes too late to stop it

printf '%s, %s runs\n' "$*" "$(cat "$FAKE_DIR/count" 2>/dev/null || echo 0)" >>"$FAKE_DIR/split"

wait_for_term() {
  local i
  echo "$$ $PPID" >"$FAKE_DIR/ready.tmp"
  mv "$FAKE_DIR/ready.tmp" "$FAKE_DIR/ready"
  for ((i = 0; i < 100; i++)); do sleep 0.1; done
  exit 99
}

case "$FAKE_MODE" in
  error)
    echo "ERROR:  profiles.conf:3: invalid route" >&2
    exit 1
    ;;
  until-term)
    trap 'echo "ERROR:  stopped by a signal" >&2; exit 1' TERM
    wait_for_term
    ;;
  legacy-on-term)
    trap 'echo legacy; exit 0' TERM
    wait_for_term
    ;;
  *) echo "$FAKE_MODE" ;;
esac
EOF
chmod +x "$FAKE" "$FAKE_SPLIT"

# start_wrapper <profile> <fake runs> [mode]: starts the wrapper against the fakes in the background, inside a child
# bash that ends the output with "status N" and reports on stderr when the wrapper was killed by a signal.
# Sets WRAPPER_DIR, the state of the fakes and the output of the case, and WRAPPER_RUNNER, the child bash
start_wrapper() {
  WRAPPER_DIR="$(mktemp -d "$TMP/wrapper.XXXXXX")"
  FAKE_PID=""
  WRAPPER_PID=""
  env OPENFORTIVPN_BIN="$FAKE" OPENFORTIVPN_SPLIT="$FAKE_SPLIT" \
    FAKE_DIR="$WRAPPER_DIR" FAKE_RUNS="$2" FAKE_MODE="${3:-legacy}" \
    LISTENING="$LISTENING" GIVE_UP="$GIVE_UP" TUNNEL_UP="$TUNNEL_UP" CLOSED="$CLOSED" \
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

test_wrapper_give_up_on_stderr() {
  local name="wrapper after a give-up line on stderr"
  start_wrapper work "give-up-on-stderr tunnel"
  finish_wrapper "$name"
  assert_eq "$name: starts openfortivpn again" 2 "$RUNS"
  assert_eq "$name: passes the line through with the rest of the output" \
    "$(lines "$LISTENING" "$GIVE_UP" "$LISTENING")" "$(head -n 3 <<<"$OUT")"
  assert_eq "$name: exits with the status of the last run" 0 "$STATUS"
  assert_eq "$name: nothing on its own stderr" "" "$ERR"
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

# wait_blocked_in_wait <pid>: waits at most 5 s until the process sleeps in the kernel's wait for a child
wait_blocked_in_wait() {
  local i
  for ((i = 0; i < 50; i++)); do
    [[ "$(cat "/proc/$1/wchan" 2>/dev/null)" == do_wait ]] && return 0
    sleep 0.1
  done
  return 1
}

test_wrapper_term_during_wait() {
  local name="wrapper on SIGTERM after openfortivpn closed its output"
  start_wrapper work "close-then-exit-5"
  if ! wait_ready; then
    fail "$name: the fake gets ready"
  elif ! wait_blocked_in_wait "$WRAPPER_PID"; then
    fail "$name: the wrapper waits for the exit status of openfortivpn"
  else
    kill -TERM "$WRAPPER_PID"
    # Time for the trap to run and the wrapper to wait again
    sleep 0.2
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
  assert_eq "$name: the parent sees the status of SIGTERM" 143 "$STATUS"
  assert_eq "$name: one run" 1 "$RUNS"
}

# The exact arguments: a profile without a split line connects as before split tunnels
test_wrapper_legacy() {
  local name="wrapper with a profile in the legacy mode"
  start_wrapper work "give-up tunnel" legacy
  finish_wrapper "$name"
  assert_eq "$name: asks for the mode once, before openfortivpn starts" "prepare work, 0 runs" \
    "$(<"$WRAPPER_DIR/split")"
  assert_eq "$name: the arguments of openfortivpn" \
    "$(lines "-c /etc/openfortivpn/work.conf --saml-login" "-c /etc/openfortivpn/work.conf --saml-login")" \
    "$(<"$WRAPPER_DIR/args")"
  assert_eq "$name: the output is that of openfortivpn" "$(lines "$LISTENING" "$GIVE_UP" "$LISTENING")" \
    "$(head -n 3 <<<"$OUT")"
}

test_wrapper_managed() {
  local name="wrapper with a profile in the managed mode"
  start_wrapper work "give-up give-up tunnel" managed
  finish_wrapper "$name"
  assert_eq "$name: asks for the mode once, before openfortivpn starts" "prepare work, 0 runs" \
    "$(<"$WRAPPER_DIR/split")"
  assert_eq "$name: three runs" 3 "$RUNS"
  assert_eq "$name: no run sets routes" "-c /etc/openfortivpn/work.conf --saml-login --set-routes=0" \
    "$(sort -u "$WRAPPER_DIR/args")"
  assert_eq "$name: exits with the status of the last run" 0 "$STATUS"
  assert_eq "$name: nothing on stderr" "" "$ERR"
}

test_wrapper_prepare_fails() {
  local name="wrapper when the list of the profile is invalid"
  start_wrapper work "tunnel" error
  finish_wrapper "$name"
  assert_eq "$name: openfortivpn is not run" 0 "$RUNS"
  assert_eq "$name: exits 1" 1 "$STATUS"
  assert_eq "$name: the reason is the only message" "ERROR:  profiles.conf:3: invalid route" "$OUT$ERR"

  name="wrapper without openfortivpn-split"
  FAKE_SPLIT="$TMP/missing" start_wrapper work "tunnel"
  finish_wrapper "$name"
  assert_eq "$name: openfortivpn is not run" 0 "$RUNS"
  assert_eq "$name: exits 1" 1 "$STATUS"
  assert_contains "$name: says so" "$TMP/missing: No such file" "$ERR"
}

# systemd stops the unit while the profile file is read: a clean stop, not a failure
test_wrapper_term_during_prepare() {
  local mode name
  for mode in until-term legacy-on-term; do
    name="wrapper on SIGTERM during prepare ($mode)"
    start_wrapper work "wait-for-login tunnel" "$mode"
    if wait_ready; then
      kill -TERM "$WRAPPER_PID" "$FAKE_PID"
    else
      fail "$name: the fake gets ready"
    fi
    finish_wrapper "$name"
    assert_contains "$name: ends by SIGTERM itself" "Terminated" "$ERR"
    assert_eq "$name: the parent sees the status of SIGTERM" 143 "$STATUS"
    assert_eq "$name: openfortivpn is not run" 0 "$RUNS"
  done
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
    assert_eq "wrapper with the profile '$profile': openfortivpn-split is not run" "" \
      "$(cat "$WRAPPER_DIR/split" 2>/dev/null)"
  done

  # systemd passes LANG of locale.conf on to the unit
  for profile in "${NON_ASCII[@]/#/work}"; do
    LC_ALL="$UTF8_LOCALE" start_wrapper "$profile" "tunnel"
    finish_wrapper "wrapper in $UTF8_LOCALE with the profile '$profile'"
    assert_eq "wrapper in $UTF8_LOCALE with the profile '$profile': rejected, openfortivpn is not run" \
      "ERROR:  invalid profile '$profile' 1 0" "$OUT $STATUS $RUNS"
  done
}

test_wrapper_profile_names() {
  local profile name
  # %i of the drop-in keeps "-" as is, see system/saml.conf
  for profile in work-old_2 _ -; do
    name="wrapper with the profile '$profile'"
    start_wrapper "$profile" "tunnel"
    finish_wrapper "$name"
    assert_eq "$name: one run" 1 "$RUNS"
    assert_eq "$name: runs the profile's config" "-c /etc/openfortivpn/$profile.conf --saml-login" \
      "$(cat "$WRAPPER_DIR/args" 2>/dev/null)"
    assert_eq "$name: exits with the status of openfortivpn" 0 "$STATUS"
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
}

# The system commands install.sh and uninstall.sh call. Their stubs record "<name> <arguments>" in $STUB_LOG and
# change nothing: sudo never runs the command it gets. omarchy-shell fails, as without a running shell
SYSTEM_COMMANDS=(sudo omarchy omarchy-shell omarchy-plugin-list systemctl pacman pkexec)

# script_case <install.sh|uninstall.sh> [file to remove from the plugin copy] [profile file] [locale]
# Runs the script from a copy of the plugin in a temporary HOME, with an environment of only HOME, the XDG
# directories in it, a PATH that starts with the stubs and LC_ALL=[locale] when one is given. [profile file] is
# the text of ~/.config/openfortivpn-profiles.conf; without it there is none. Refuses to run when any system
# command resolves to anything but its stub. Sets OUT, STATUS, LOG (the stub calls), PLUGIN (the plugin copy) and
# INSTALLED, a directory with a copy of every file the script handed to `sudo install`
script_case() {
  local dir home stubs cmd resolved
  dir="$(mktemp -d "$TMP/script.XXXXXX")"
  home="$dir/home"
  stubs="$dir/stubs"
  PLUGIN="$home/.config/omarchy/plugins/sergey-frv.openfortivpn"
  mkdir -p "$stubs" "$PLUGIN"
  cp -a "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/manifest.json" "$ROOT/bin" "$ROOT/system" "$PLUGIN/"
  [[ -z "${2:-}" ]] || rm -f "$PLUGIN/$2"
  [[ -z "${3:-}" ]] || printf '%s\n' "$3" >"$home/.config/openfortivpn-profiles.conf"
  for cmd in "${SYSTEM_COMMANDS[@]}"; do
    printf '#!/bin/bash\nprintf "%%s %%s\\n" "%s" "$*" >>"$STUB_LOG"\n' "$cmd" >"$stubs/$cmd"
    [[ "$cmd" != omarchy-shell ]] || printf 'exit 1\n' >>"$stubs/$cmd"
    # shellcheck disable=SC2016 # expanded by the stub
    [[ "$cmd" != sudo ]] ||
      echo 'if [[ "$1" == install ]]; then cp "${@: -2:1}" "$STUB_LOG.d/$(basename "${@: -1}")"; fi' >>"$stubs/$cmd"
    chmod +x "$stubs/$cmd"
  done
  : >"$dir/log"
  INSTALLED="$dir/log.d"
  mkdir "$INSTALLED"

  local -a environment=(HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state"
    PATH="$stubs:/usr/bin" STUB_LOG="$dir/log")
  [[ -z "${4:-}" ]] || environment+=(LC_ALL="$4")
  for cmd in "${SYSTEM_COMMANDS[@]}"; do
    resolved="$(env -i "${environment[@]}" bash -c 'type -P "$1"' resolve "$cmd")"
    if [[ "$resolved" != "$stubs/$cmd" ]]; then
      fail "$1: $cmd resolves to its stub" "resolved: $resolved"
      OUT="" STATUS="" LOG=""
      return 1
    fi
  done

  OUT="$(env -i "${environment[@]}" bash "$PLUGIN/$1" </dev/null 2>&1)"
  STATUS=$?
  LOG="$(<"$dir/log")"
}

test_install_wrapper() {
  local exec_start wrapper_line dropin_line
  exec_start="$(sed -n 's/^ExecStart=\([^ ]\+\).*/\1/p' "$SAML_CONF" | tail -n 1)"
  script_case install.sh || return
  assert_eq "install.sh with stubs: exits 0" 0 "$STATUS"
  wrapper_line="$(grep -nxF "sudo install -D -m 755 -o root -g root $PLUGIN/system/openfortivpn-saml $exec_start" \
    <<<"$LOG" | cut -d: -f1)"
  dropin_line="$(grep -nxF \
    "sudo install -D -m 644 $PLUGIN/system/saml.conf /etc/systemd/system/openfortivpn@.service.d/saml.conf" \
    <<<"$LOG" | cut -d: -f1)"
  if [[ -n "$wrapper_line" ]]; then
    pass "install.sh installs the wrapper root-owned, mode 755, where the drop-in runs it"
  else
    fail "install.sh installs the wrapper root-owned, mode 755, where the drop-in runs it" "calls: $LOG"
  fi
  if [[ -n "$wrapper_line" && -n "$dropin_line" ]] && ((wrapper_line < dropin_line)); then
    pass "install.sh installs the wrapper before the drop-in that runs it"
  else
    fail "install.sh installs the wrapper before the drop-in that runs it" \
      "wrapper at call '$wrapper_line', drop-in at call '$dropin_line'"
  fi
  assert_eq "install.sh installs the wrapper once" 1 "$(grep -c "openfortivpn-saml" <<<"$LOG")"

  script_case install.sh system/openfortivpn-saml || return
  assert_eq "install.sh without the wrapper in the plugin: exits 1" 1 "$STATUS"
  assert_contains "install.sh without the wrapper in the plugin: names it" "system/openfortivpn-saml not found" "$OUT"
  assert_eq "install.sh without the wrapper in the plugin: changes nothing" "" "$LOG"
}

# The profile file is checked before anything is installed
test_install_non_ascii_profile() {
  local -A lines=(
    ["work${NON_ASCII[0]} | vpn.example.com:443 |"]="profile name 'work${NON_ASCII[0]}' must match"
    ["work | vpn.ex${NON_ASCII[1]}mple.com:443 |"]="invalid host 'vpn.ex${NON_ASCII[1]}mple.com'"
    ["work | vpn.example.com:44${NON_ASCII[3]} |"]="invalid port '44${NON_ASCII[3]}'"
  )
  local line name
  for line in "${!lines[@]}"; do
    name="install.sh in $UTF8_LOCALE with the profile line '$line'"
    script_case install.sh "" "$line" "$UTF8_LOCALE" || return
    assert_eq "$name: exits 1" 1 "$STATUS"
    assert_contains "$name: says why" "${lines[$line]}" "$OUT"
    assert_eq "$name: installs nothing" "" "$(grep '^sudo' <<<"$LOG")"
  done

  script_case install.sh "" "work-2_x | vpn.example.com:443 |" "$UTF8_LOCALE" || return
  assert_eq "install.sh in $UTF8_LOCALE with an ASCII profile: exits 0" 0 "$STATUS"
  assert_contains "install.sh in $UTF8_LOCALE with an ASCII profile: writes it" "/etc/openfortivpn/work-2_x.conf" "$LOG"
}

# Profile names that no real /etc/openfortivpn/<name>.conf has: install.sh compares with the installed files
test_install_profiles() {
  local file conf message
  file=$'# comment\ntest-full | vpn.example.com:10443/staff | --extra\n\ntest-split | 192.0.2.1 |\nsplit = true\nroute = corp.example.com\nroute = 10.0.0.0/16'
  script_case install.sh "" "$file" || return
  assert_eq "install.sh with split and route lines: exits 0" 0 "$STATUS"
  conf="$(tail -n +3 "$INSTALLED/test-full.conf" 2>&1)"
  assert_eq "install.sh writes host, port and realm of a profile" \
    $'host = vpn.example.com\nport = 10443\nrealm = staff' "$conf"
  conf="$(tail -n +3 "$INSTALLED/test-split.conf" 2>&1)"
  assert_eq "install.sh writes no split and route into the config of openfortivpn" "host = 192.0.2.1" "$conf"
  assert_contains "install.sh names both profiles" "Profiles: test-full test-split." "$OUT"
  assert_contains "install.sh warns about extra arguments with the file and the line" \
    "openfortivpn-profiles.conf:2: extra arguments '--extra' are ignored" "$OUT"

  message="openfortivpn-profiles.conf:3: invalid route '10.0.0.1/16': host bits are set"
  script_case install.sh "" $'test-split | 192.0.2.1 |\nsplit = true\nroute = 10.0.0.1/16' || return
  assert_eq "install.sh with a bad route: exits 1" 1 "$STATUS"
  assert_contains "install.sh with a bad route: names the file, the line and the reason" "$message" "$OUT"
  assert_eq "install.sh with a bad route: installs nothing" "" "$(grep '^sudo' <<<"$LOG")"

  script_case install.sh system/openfortivpn-profiles.sh || return
  assert_eq "install.sh without the parser in the plugin: exits 1" 1 "$STATUS"
  assert_contains "install.sh without the parser in the plugin: names it" \
    "system/openfortivpn-profiles.sh not found" "$OUT"
  assert_eq "install.sh without the parser in the plugin: changes nothing" "" "$LOG"
}

test_uninstall_wrapper() {
  local exec_start
  exec_start="$(sed -n 's/^ExecStart=\([^ ]\+\).*/\1/p' "$SAML_CONF" | tail -n 1)"
  script_case uninstall.sh || return
  assert_eq "uninstall.sh with stubs: exits 0" 0 "$STATUS"
  assert_eq "uninstall.sh removes the wrapper the drop-in runs" 1 "$(grep -cxF "sudo rm -f $exec_start" <<<"$LOG")"
}

# assert_settings <file> <section> <all settings of the section, in any order>: comments are left out
assert_settings() {
  assert_eq "$1: [$2]" "$(sort <<<"$3")" "$(awk -v section="[$2]" '
    /^#/ || /^$/ { next }
    /^\[/ { current = $0; next }
    current == section' "$ROOT/system/$1" | sort)"
}

# The relations between the units are explained in the units themselves
test_split_units() {
  local unit settings
  assert_settings saml.conf Unit 'Description=OpenFortiVPN for %i
Wants=openfortivpn-split-refresh@%i.timer'
  assert_settings saml.conf Service 'ExecStart=
ExecStart=/usr/local/lib/openfortivpn-saml %i
ExecStartPost=/usr/local/lib/openfortivpn-split up %i
ExecStopPost=/usr/local/lib/openfortivpn-split down %i
NotifyAccess=all
SyslogIdentifier=openfortivpn
Restart=no
TimeoutStartSec=5min
TimeoutStopSec=20s'

  assert_settings openfortivpn-split@.service Unit 'Description=Apply the split tunnel list of %i
PartOf=openfortivpn@%i.service
After=openfortivpn@%i.service
StartLimitIntervalSec=0'
  assert_settings openfortivpn-split@.service Service 'Type=oneshot
ExecStart=/usr/local/lib/openfortivpn-split apply %i
TimeoutStartSec=45s'

  assert_settings openfortivpn-split-refresh@.service Unit 'Description=Refresh the split tunnel addresses of %i
PartOf=openfortivpn@%i.service
After=openfortivpn@%i.service'
  assert_settings openfortivpn-split-refresh@.service Service 'Type=oneshot
ExecStart=/usr/local/lib/openfortivpn-split refresh %i
TimeoutStartSec=45s'

  assert_settings openfortivpn-split-refresh@.timer Unit 'Description=Refresh the split tunnel addresses of %i regularly
BindsTo=openfortivpn@%i.service
After=openfortivpn@%i.service'
  assert_settings openfortivpn-split-refresh@.timer Timer 'OnActiveSec=5min
OnUnitActiveSec=5min
AccuracySec=10s'

  # The VPN starts the timer, nothing else does: no [Install]. %I would turn "-" of a profile name into "/"
  for unit in saml.conf openfortivpn-split@.service openfortivpn-split-refresh@.service \
    openfortivpn-split-refresh@.timer; do
    settings="$(grep -v '^#' "$ROOT/system/$unit")"
    assert_not_contains "$unit: %i, never %I" "%I" "$settings"
    assert_not_contains "$unit: no [Install]" "[Install]" "$settings"
  done

  # shellcheck disable=SC2016 # the text of the wrapper
  assert_contains "the wrapper runs the script of the units" \
    '${OPENFORTIVPN_SPLIT:-/usr/local/lib/openfortivpn-split}' "$(<"$WRAPPER")"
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
  for f in install.sh uninstall.sh bin/fortivpn system/openfortivpn-saml system/openfortivpn-profiles.sh; do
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
test_utf8_locale_ranges
test_saml_redirect_id_non_ascii
test_list_profiles_non_ascii
test_deliver_saml_id_request
test_deliver_saml_id_retries
test_deliver_saml_id_refused
test_deliver_saml_id_other_error
test_deliver_saml_id_invalid
test_deliver_saml_id_real_curl
test_open_saml_browser_wayland
test_open_saml_browser_wayland_fails
test_open_saml_browser_user_manager
test_open_saml_browser_no_session
test_copy_saml_url_wayland
test_copy_saml_url_no_wayland
test_copy_saml_url_wl_copy_fails
test_show_saml_url_interactive
test_show_saml_url_detached
test_show_saml_url_launcher_fails
test_show_saml_url_no_session
test_show_saml_url_ignores_ssh
test_handle_paste_delivered
test_handle_paste_invalid
test_handle_paste_empty
test_handle_paste_not_listening
test_handle_paste_delivery_failed
test_show_saml_url_paste_instruction
test_follow_invocation_paste_delivered
test_follow_invocation_paste_invalid
test_follow_invocation_paste_after_invalid
test_follow_invocation_paste_not_listening
test_follow_invocation_paste_on_timeout_pass
test_follow_invocation_journal_gone
test_follow_invocation_no_url_yet
test_follow_invocation_background
test_follow_invocation_unit_fails
test_follow_invocation_launchers_leave_stdin
test_in_foreground
test_follow_invocation_end_of_input
test_follow_invocation_last_line_without_newline
test_follow_invocation_detached
test_follow_invocation_partial_line_on_terminal
test_usage_names_the_paste
test_wrapper_restarts_after_give_up
test_wrapper_give_up_on_stderr
test_wrapper_other_error
test_wrapper_give_up_after_tunnel
test_wrapper_term_while_up
test_wrapper_term_then_give_up
test_wrapper_term_during_wait
test_wrapper_openfortivpn_killed
test_wrapper_legacy
test_wrapper_managed
test_wrapper_prepare_fails
test_wrapper_term_during_prepare
test_wrapper_invalid_profile
test_wrapper_profile_names
test_wrapper_paths_match
test_install_wrapper
test_install_non_ascii_profile
test_install_profiles
test_uninstall_wrapper
test_split_units
test_saml_conf_settings
test_scripts_parse
test_wrapper_mode

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
