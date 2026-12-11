#!/usr/bin/env bash

# Tests for bin/fortivpn, the SAML wrapper system/openfortivpn-saml (run against a fake openfortivpn named by
# OPENFORTIVPN_BIN and a fake openfortivpn-split named by OPENFORTIVPN_SPLIT), the settings of the systemd units and
# install.sh/uninstall.sh (run on a temporary directory in place of /, with stubs for the system commands).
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

# The programs of /usr/bin install.sh and uninstall.sh may really run: all they change is in the temporary HOME
SCRIPT_PROGRAMS=(awk basename bash cmp date dirname head id ln mkdir mktemp mv rm sleep stat)

# link_programs <directory> <program>...: links to programs of /usr/bin
link_programs() {
  local program
  for program in "${@:2}"; do ln -s "/usr/bin/$program" "$1/$program"; done
}

# write_stub <file>: an executable bash script with the text of stdin
write_stub() {
  { printf '#!/usr/bin/bash\n' && cat; } >"$1"
  chmod +x "$1"
}

# script_setup [file to remove from the plugin copy] [profile file]
# A temporary machine for install.sh and uninstall.sh. PLUGIN is a copy of the plugin in the temporary HOME, SYSTEM
# stands for /: in the copies of the two scripts every path in /etc, /usr and /run starts with it. [profile file] is
# the text of ~/.config/openfortivpn-profiles.conf; without it there is none.
# Nothing can reach the real system: PATH holds only the stubs and links to SCRIPT_PROGRAMS, and a command that has
# neither fails the test. The stub of sudo runs install, rm and rmdir on paths in the directory of the case, does
# nothing for systemctl and refuses everything else
script_setup() {
  local cmd unwanted="${1:-}"
  SCRIPT_DIR="$(mktemp -d "$TMP/script.XXXXXX")"
  SCRIPT_HOME="$SCRIPT_DIR/home"
  SYSTEM="$SCRIPT_DIR/system"
  PLUGIN="$SCRIPT_HOME/.config/omarchy/plugins/sergey-frv.openfortivpn"
  STUB_ENV=()
  mkdir -p "$SCRIPT_DIR/stubs" "$SCRIPT_DIR/tmp" "$SYSTEM" "$PLUGIN"
  cp -a "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/manifest.json" "$ROOT/bin" "$ROOT/system" "$PLUGIN/"
  sed -i -E "2,\$s#(^|[^[:alnum:]_.~}/-])/(etc|usr|run)/#\1$SYSTEM/\2/#g" "$PLUGIN/install.sh" "$PLUGIN/uninstall.sh"
  [[ -z "$unwanted" ]] || rm -f "${PLUGIN:?}/${unwanted:?}"
  [[ -z "${2:-}" ]] || printf '%s\n' "$2" >"$SCRIPT_HOME/.config/openfortivpn-profiles.conf"

  link_programs "$SCRIPT_DIR/stubs" "${SCRIPT_PROGRAMS[@]}"
  for cmd in omarchy omarchy-plugin-list; do
    write_stub "$SCRIPT_DIR/stubs/$cmd" <<<"printf '%s\n' \"$cmd \$*\" >>\"\$SCRIPT_DIR/log\"; exit \"\${OMARCHY_RC:-0}\""
  done
  # As without a running shell
  write_stub "$SCRIPT_DIR/stubs/omarchy-shell" <<<'exit 1'
  write_stub "$SCRIPT_DIR/stubs/systemctl" <<'STUB'
printf '%s\n' "systemctl $*" >>"$SCRIPT_DIR/log"
[[ "$1" != list-units ]] || printf '%s' "${UNITS:-}"
STUB
  write_stub "$SCRIPT_DIR/stubs/sudo" <<'STUB'
refuse() {
  printf '%s\n' "$1" >>"$SCRIPT_DIR/refused"
  exit 97
}
line="sudo $*"
printf '%s\n' "$line" >>"${SCRIPT_DIR:?}/log"
# SUDO_CALLS=<n>: the script is interrupted after <n> calls
printf x >>"$SCRIPT_DIR/calls"
calls="$(<"$SCRIPT_DIR/calls")"
((${#calls} <= ${SUDO_CALLS:-1000})) || exit 1
command="$1"
shift
case "$command" in
systemctl) exit 0 ;;
# Only root can give files away
install) [[ "$*" != *" -o root -g root "* ]] || set -- "${@:1:3}" "${@:8}" ;;
rm | rmdir) ;;
*) refuse "$line" ;;
esac
for arg in "$@"; do
  [[ "$arg" != *..* && ("$arg" != */* || "$arg" == "$SCRIPT_DIR"/*) ]] || refuse "$line"
done
exec "/usr/bin/$command" "$@"
STUB
}

# script_run <install.sh|uninstall.sh>
# Runs the script on the machine of script_setup with an environment of only HOME, the XDG directories in it, PATH
# and the array STUB_ENV. Sets OUT, STATUS and LOG, the calls of the stubs as "<name> <arguments>" without the prefix
# SYSTEM
script_run() {
  : >"$SCRIPT_DIR/log"
  rm -f "${SCRIPT_DIR:?}/calls" "${SCRIPT_DIR:?}/refused"
  # bash calls the function for a command it does not find, also when the script hides the message
  # shellcheck disable=SC2016 # expanded by the script
  OUT="$(cd "$SCRIPT_DIR" && env -i HOME="$SCRIPT_HOME" XDG_CONFIG_HOME="$SCRIPT_HOME/.config" \
    XDG_STATE_HOME="$SCRIPT_HOME/.local/state" PATH="$SCRIPT_DIR/stubs" TMPDIR="$SCRIPT_DIR/tmp" \
    SCRIPT_DIR="$SCRIPT_DIR" \
    'BASH_FUNC_command_not_found_handle%%=() { printf "%s\n" "no stub: $*" >>"$SCRIPT_DIR/refused"; return 127; }' \
    "${STUB_ENV[@]}" /usr/bin/bash "$PLUGIN/$1" </dev/null 2>&1)"
  STATUS=$?
  LOG="$(<"$SCRIPT_DIR/log")"
  LOG="${LOG//"$SYSTEM"/}"
  [[ ! -e "$SCRIPT_DIR/refused" ]] ||
    fail "$1 runs only commands the test knows, on paths of the test" "$(<"$SCRIPT_DIR/refused")"
}

# script_case <install.sh|uninstall.sh> [file to remove from the plugin copy] [profile file] [locale]
script_case() {
  script_setup "${2:-}" "${3:-}"
  [[ -z "${4:-}" ]] || STUB_ENV=(LC_ALL="$4")
  script_run "$1"
}

# The profiles of the tests: one without and one with a split line
PROFILES=$'test-full | vpn.example.com |\n\ntest-split | 192.0.2.1 |\nsplit = true\nroute = 10.0.0.0/16'

# Where install.sh puts the files of system/, with their modes
declare -A TARGETS=(
  [openfortivpn-profiles.sh]="644 /usr/local/lib/openfortivpn-profiles.sh"
  [openfortivpn-split]="755 /usr/local/lib/openfortivpn-split"
  [openfortivpn-split@.service]="644 /etc/systemd/system/openfortivpn-split@.service"
  [openfortivpn-split-refresh@.service]="644 /etc/systemd/system/openfortivpn-split-refresh@.service"
  [openfortivpn-split-refresh@.timer]="644 /etc/systemd/system/openfortivpn-split-refresh@.timer"
  [openfortivpn-saml]="755 /usr/local/lib/openfortivpn-saml"
  [saml.conf]="644 /etc/systemd/system/openfortivpn@.service.d/saml.conf"
  [50-openfortivpn.rules]="644 /etc/polkit-1/rules.d/50-openfortivpn.rules"
)
SPLIT_SOURCE=/etc/openfortivpn/split-source

# installed_files: "<mode> <path>" of every file on the temporary machine, sorted by path
installed_files() {
  find "$SYSTEM" -type f -printf '%m /%P\n' | LC_ALL=C sort -k 2
}

# run_installed <command> <profile>: runs the installed openfortivpn-split as the wrapper and the units do, with stubs
# for what needs root or would touch the network. Sets OUT, STATUS and LOG
run_installed() {
  local stubs="$TMP/root-stubs" cmd
  if [[ ! -d "$stubs" ]]; then
    mkdir "$stubs"
    link_programs "$stubs" flock head id mkdir rm timeout
    for cmd in ip resolvectl setpriv systemctl; do
      write_stub "$stubs/$cmd" <<<"printf '%s\n' \"$cmd \$*\" >>\"\$SCRIPT_DIR/log\""
    done
    # shellcheck disable=SC2016 # expanded by the stub
    printf '%s\n' 'while [[ "$1" != -- ]]; do shift; done' 'shift' 'exec "$@"' >>"$stubs/setpriv"
  fi
  : >"$SCRIPT_DIR/log"
  OUT="$(env -i PATH="$stubs" SCRIPT_DIR="$SCRIPT_DIR" INVOCATION_ID=1 \
    OPENFORTIVPN_RUN_DIR="$SYSTEM/run/openfortivpn-split" OPENFORTIVPN_ETC_DIR="$SYSTEM/etc/openfortivpn" \
    OPENFORTIVPN_PROFILES_LIB="$SYSTEM/usr/local/lib/openfortivpn-profiles.sh" \
    /usr/bin/bash "$SYSTEM/usr/local/lib/openfortivpn-split" "$@" </dev/null 2>&1)"
  STATUS=$?
  LOG="$(<"$SCRIPT_DIR/log")"
}

# install_previous: the files of the version before split tunnels, for an upgrade
install_previous() {
  local file mode target
  for file in openfortivpn-saml saml.conf 50-openfortivpn.rules; do
    read -r mode target <<<"${TARGETS[$file]}"
    mkdir -p "$(dirname "$SYSTEM$target")"
    printf 'previous %s\n' "$file" >"$SYSTEM$target"
    chmod "$mode" "$SYSTEM$target"
  done
}

# is_current <file of system/>: whether this version of the file is installed
is_current() {
  cmp -s "$ROOT/system/$1" "$SYSTEM${TARGETS[$1]#* }"
}

# broken_links: what the installed files of this version need and is not there; nothing when an interrupted install or
# removal has left a machine on which a profile without a split line connects and the polkit rule is safe
broken_links() {
  local file needed
  local -A needs=(
    [openfortivpn-split]="openfortivpn-profiles.sh"
    [openfortivpn-split@.service]="openfortivpn-split"
    [openfortivpn-split-refresh@.service]="openfortivpn-split"
    [openfortivpn-saml]="openfortivpn-split"
    [saml.conf]="openfortivpn-saml openfortivpn-split openfortivpn-split-refresh@.service
      openfortivpn-split-refresh@.timer"
    [50-openfortivpn.rules]="openfortivpn-split@.service"
  )
  for file in "${!needs[@]}"; do
    is_current "$file" || continue
    for needed in ${needs[$file]}; do
      is_current "$needed" || printf '%s needs %s\n' "$file" "$needed"
    done
  done
  if is_current openfortivpn-saml; then
    run_installed prepare test-full
    [[ "$STATUS $OUT" == "0 legacy" ]] || printf 'prepare of a profile without split: %s %s\n' "$STATUS" "$OUT"
  fi
}

test_install_files() {
  local file mode target expected
  script_case install.sh "" "$PROFILES"
  assert_eq "install.sh with stubs: exits 0" 0 "$STATUS"

  # Owners, modes and order. First what others need: the scripts, the source file and the units before the wrapper and
  # the drop-in, the polkit rule last, when systemd knows the units
  expected="sudo install -D -m 644 -o root -g root TMP/test-full.conf /etc/openfortivpn/test-full.conf
sudo install -D -m 644 -o root -g root TMP/test-split.conf /etc/openfortivpn/test-split.conf
sudo install -D -m 644 -o root -g root PLUGIN/openfortivpn-profiles.sh /usr/local/lib/openfortivpn-profiles.sh
sudo install -D -m 755 -o root -g root PLUGIN/openfortivpn-split /usr/local/lib/openfortivpn-split
sudo install -D -m 644 -o root -g root TMP/split-source $SPLIT_SOURCE"
  for file in openfortivpn-split@.service openfortivpn-split-refresh@.service openfortivpn-split-refresh@.timer; do
    expected+=$'\n'"sudo install -D -m 644 -o root -g root PLUGIN/$file /etc/systemd/system/$file"
  done
  expected+="
sudo install -D -m 755 -o root -g root PLUGIN/openfortivpn-saml /usr/local/lib/openfortivpn-saml
sudo install -D -m 644 PLUGIN/saml.conf /etc/systemd/system/openfortivpn@.service.d/saml.conf
sudo systemctl daemon-reload
sudo install -D -m 644 PLUGIN/50-openfortivpn.rules /etc/polkit-1/rules.d/50-openfortivpn.rules"
  assert_eq "install.sh: owners, modes and order of the files, no other systemctl call" "$expected" \
    "$(grep -E '^(sudo|systemctl)' <<<"$LOG" | sed -E "s#$SCRIPT_DIR/tmp/[^/]+/#TMP/#; s#$PLUGIN/system/#PLUGIN/#")"
  assert_eq "install.sh asks for the packages openfortivpn and bind before it changes anything" \
    "omarchy pkg add openfortivpn bind" "$(head -n 1 <<<"$LOG")"

  expected="644 /etc/openfortivpn/test-full.conf
644 /etc/openfortivpn/test-split.conf
644 $SPLIT_SOURCE"
  for file in "${!TARGETS[@]}"; do
    read -r mode target <<<"${TARGETS[$file]}"
    expected+=$'\n'"$mode $target"
    if is_current "$file"; then
      pass "install.sh installs system/$file as $target"
    else
      fail "install.sh installs system/$file as $target"
    fi
  done
  assert_eq "install.sh: these files and no other" "$(LC_ALL=C sort -k 2 <<<"$expected")" "$(installed_files)"
  assert_eq "split-source: the user and the profile file" \
    "$(id -un)"$'\n'"$SCRIPT_HOME/.config/openfortivpn-profiles.conf" "$(cat "$SYSTEM$SPLIT_SOURCE" 2>&1)"

  # The installed files work together, and the root script understands split-source
  run_installed prepare test-full
  assert_eq "installed script: a profile without split" "0 legacy" "$STATUS $OUT"
  assert_contains "installed script: reads the profile file as the user" "setpriv --reuid=$(id -un) " "$LOG"
  run_installed prepare test-split
  assert_eq "installed script: a profile with split" "0 managed" "$STATUS $OUT"

  script_case install.sh
  assert_eq "install.sh without a profile file: exits 0" 0 "$STATUS"
  run_installed prepare test-full
  assert_eq "install.sh without a profile file: the installed script accepts it" "0 legacy" "$STATUS $OUT"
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
    script_case install.sh "" "$line" "$UTF8_LOCALE"
    assert_eq "$name: exits 1" 1 "$STATUS"
    assert_contains "$name: says why" "${lines[$line]}" "$OUT"
    assert_eq "$name: installs nothing" "" "$(grep '^sudo' <<<"$LOG")"
  done

  script_case install.sh "" "work-2_x | vpn.example.com:443 |" "$UTF8_LOCALE"
  assert_eq "install.sh in $UTF8_LOCALE with an ASCII profile: exits 0" 0 "$STATUS"
  assert_contains "install.sh in $UTF8_LOCALE with an ASCII profile: writes it" "/etc/openfortivpn/work-2_x.conf" "$LOG"
}

test_install_profiles() {
  local file conf message
  file=$'# comment\ntest-full | vpn.example.com:10443/staff | --extra\n\ntest-split | 192.0.2.1 |\nsplit = true\nroute = corp.example.com\nroute = 10.0.0.0/16'
  script_case install.sh "" "$file"
  assert_eq "install.sh with split and route lines: exits 0" 0 "$STATUS"
  conf="$(tail -n +3 "$SYSTEM/etc/openfortivpn/test-full.conf" 2>&1)"
  assert_eq "install.sh writes host, port and realm of a profile" \
    $'host = vpn.example.com\nport = 10443\nrealm = staff' "$conf"
  conf="$(tail -n +3 "$SYSTEM/etc/openfortivpn/test-split.conf" 2>&1)"
  assert_eq "install.sh writes no split and route into the config of openfortivpn" "host = 192.0.2.1" "$conf"
  assert_contains "install.sh names both profiles" "Profiles: test-full test-split." "$OUT"
  assert_contains "install.sh warns about extra arguments with the file and the line" \
    "openfortivpn-profiles.conf:2: extra arguments '--extra' are ignored" "$OUT"

  message="openfortivpn-profiles.conf:3: invalid route '10.0.0.1/16': host bits are set"
  script_case install.sh "" $'test-split | 192.0.2.1 |\nsplit = true\nroute = 10.0.0.1/16'
  assert_eq "install.sh with a bad route: exits 1" 1 "$STATUS"
  assert_contains "install.sh with a bad route: names the file, the line and the reason" "$message" "$OUT"
  assert_eq "install.sh with a bad route: installs nothing" "" "$(grep '^sudo' <<<"$LOG")"

  # The root script refuses a longer file, also for a profile without a split line: nothing would connect
  printf -v file '%*s' 65536 ""
  file=$'test-full | vpn.example.com |\n#'"${file// /x}"
  script_case install.sh "" "${file:0:65535}"
  assert_eq "install.sh with a profile file of 64 KiB: exits 0" 0 "$STATUS"
  run_installed prepare test-full
  assert_eq "install.sh with a profile file of 64 KiB: the installed script accepts it" "0 legacy" "$STATUS $OUT"
  script_case install.sh "" "${file:0:65534}é"
  assert_eq "install.sh with a longer profile file: exits 1" 1 "$STATUS"
  assert_contains "install.sh with a longer profile file: says why" \
    "openfortivpn-profiles.conf is longer than 64 KiB, the limit of the file" "$OUT"
  assert_eq "install.sh with a longer profile file: installs nothing" "" "$(grep '^sudo' <<<"$LOG")"

  # It refuses a NUL byte too, which bash skips when it reads a line
  script_setup "" $'test-split | 192.0.2.1 |\nsplit = true'
  sed -i 's/tr/&\x00/' "$SCRIPT_HOME/.config/openfortivpn-profiles.conf"
  script_run install.sh
  assert_eq "install.sh with a NUL byte in the profile file: exits 1, installs nothing" "1 " \
    "$STATUS $(grep '^sudo' <<<"$LOG")"
  assert_contains "install.sh with a NUL byte in the profile file: says why" "openfortivpn-profiles.conf holds a NUL byte" "$OUT"
}

test_install_missing_file() {
  local file
  for file in "${!TARGETS[@]}"; do
    script_case install.sh "system/$file" "$PROFILES"
    assert_eq "install.sh without system/$file: exits 1, changes nothing" "1 " "$STATUS $LOG"
    assert_contains "install.sh without system/$file: names it" "system/$file not found" "$OUT"
  done

  script_setup "" "$PROFILES"
  STUB_ENV=(OMARCHY_RC=1)
  script_run install.sh
  assert_eq "install.sh without the packages: exits 1, changes nothing" "1 omarchy pkg add openfortivpn bind" \
    "$STATUS $LOG"
}

# With a relative path or a second line in split-source no profile would connect
test_install_config_home() {
  local path
  for path in .config $'/tmp/a\nb'; do
    script_setup
    STUB_ENV=(XDG_CONFIG_HOME="$path")
    script_run install.sh
    assert_eq "install.sh with XDG_CONFIG_HOME=${path@Q}: exits 1, changes nothing" "1 " "$STATUS $LOG"
    assert_contains "install.sh with XDG_CONFIG_HOME=${path@Q}: says why" "XDG_CONFIG_HOME" "$OUT"
  done

  script_setup "" "$PROFILES"
  mkdir "$SCRIPT_HOME/other dir"
  mv "$SCRIPT_HOME/.config/openfortivpn-profiles.conf" "$SCRIPT_HOME/other dir/"
  STUB_ENV=(XDG_CONFIG_HOME="$SCRIPT_HOME/other dir")
  script_run install.sh
  run_installed prepare test-split
  assert_eq "install.sh with another XDG_CONFIG_HOME: the installed script reads the file there" "0 managed" \
    "$STATUS $OUT"
}

# A rerun and an upgrade while the tunnel is up
test_install_again() {
  local before state file
  script_case install.sh "" "$PROFILES"
  state="$SYSTEM/run/openfortivpn-split/test-split"
  mkdir -p "$state"
  echo "managed 1" >"$state/mode"
  before="$(installed_files)"
  script_run install.sh
  assert_eq "install.sh again: exits 0" 0 "$STATUS"
  assert_eq "install.sh again: the same files, the state of the tunnel included" "$before" "$(installed_files)"
  assert_eq "install.sh again: stops, starts and restarts nothing" "sudo systemctl daemon-reload" \
    "$(grep systemctl <<<"$LOG")"
  assert_not_contains "install.sh again: unchanged profiles are not written" "test-full.conf" "$LOG"

  setup_upgrade
  # bash reads a running script piece by piece: the wrapper of the open tunnel must keep its old text
  ln "$SYSTEM/usr/local/lib/openfortivpn-saml" "$SCRIPT_DIR/running"
  script_run install.sh
  assert_eq "upgrade: exits 0" 0 "$STATUS"
  assert_eq "upgrade: stops, starts and restarts nothing" "sudo systemctl daemon-reload" "$(grep systemctl <<<"$LOG")"
  assert_eq "upgrade: the running wrapper is not changed" "previous openfortivpn-saml" "$(<"$SCRIPT_DIR/running")"
  for file in "${!TARGETS[@]}"; do
    is_current "$file" || fail "upgrade: $file is replaced"
  done

  # The tunnel of the previous version has no state
  run_installed up test-split
  assert_eq "upgrade: up for a login that began before it" "0  resolvectl domain ppp0 ~." "$STATUS $OUT $LOG"
  run_installed down test-split
  assert_eq "upgrade: down for a tunnel that came up before it" "0 " "$STATUS $OUT"
}

setup_new() { script_setup "" "$PROFILES"; }
setup_upgrade() {
  script_setup "" "$PROFILES"
  install_previous
}
setup_installed() {
  script_setup "" "$PROFILES"
  script_run install.sh
  mkdir -p "$SYSTEM/run/openfortivpn-split/test-split"
  touch "$SYSTEM/run/openfortivpn-split/.lock" "$SYSTEM/run/openfortivpn-split/test-split/mode"
}

# interrupted <install.sh|uninstall.sh> <setup function>: stops the script at each of its sudo calls in turn, on a new
# machine each time, and runs uninstall.sh after that. Prints what was wrong in between and every file that is left;
# the last line is the number of sudo calls of a complete run
interrupted() {
  local calls problems
  for ((calls = 0; calls < 40; calls++)); do
    "$2"
    STUB_ENV=(SUDO_CALLS="$calls")
    script_run "$1"
    ((STATUS)) || break
    problems="$(broken_links)"
    STUB_ENV=()
    script_run uninstall.sh
    ((STATUS == 0)) || problems+=" uninstall.sh: $STATUS $OUT"
    problems+="$(installed_files)"
    [[ -z "$problems" ]] || printf 'after %s calls: %s\n' "$calls" "$problems"
  done
  grep -c '^sudo' <<<"$LOG"
}

test_interrupted() {
  # 2 profiles, 8 files of system/, split-source and daemon-reload
  assert_eq "install.sh stopped at any call: profiles without split connect, uninstall.sh removes everything" 12 \
    "$(interrupted install.sh setup_new)"
  assert_eq "upgrade stopped at any call: profiles without split connect, uninstall.sh removes everything" 12 \
    "$(interrupted install.sh setup_upgrade)"
  # 2 profiles, 8 files of system/, split-source, the directories of the drop-in and of the state, 3 calls of systemctl
  assert_eq "uninstall.sh stopped at any call: no file needs a removed one, a rerun removes the rest" 16 \
    "$(interrupted uninstall.sh setup_installed)"
}

test_uninstall() {
  local tunnel_line first_line
  setup_installed
  # Not generated by install.sh, not ours
  echo "host = vpn.example.com" | tee "$SYSTEM/etc/openfortivpn/own.conf" >"$SYSTEM/etc/openfortivpn/config"
  touch "$SYSTEM/etc/systemd/system/openfortivpn-other.service"
  STUB_ENV=(UNITS="openfortivpn@test-split.service loaded active running VPN")
  script_run uninstall.sh
  assert_eq "uninstall.sh with stubs: exits 0" 0 "$STATUS"
  assert_eq "uninstall.sh removes its files and keeps all others" "/etc/openfortivpn/config
/etc/openfortivpn/own.conf
/etc/systemd/system/openfortivpn-other.service" "$(installed_files | cut -d ' ' -f 2)"
  assert_eq "uninstall.sh removes the state and the directory of the drop-in" "" \
    "$(find "$SYSTEM" -name openfortivpn-split -o -name 'openfortivpn@.service.d')"
  assert_eq "uninstall.sh keeps the profile file" "$PROFILES" "$(<"$SCRIPT_HOME/.config/openfortivpn-profiles.conf")"
  assert_eq "uninstall.sh removes the package openfortivpn and keeps bind" "omarchy pkg drop openfortivpn" \
    "$(grep 'omarchy pkg' <<<"$LOG")"

  tunnel_line="$(grep -n 'systemctl .*stop openfortivpn@test-split.service$' <<<"$LOG" | cut -d: -f1)"
  first_line="$(grep -n -m 1 '^sudo' <<<"$LOG" | cut -d: -f1)"
  if [[ -n "$tunnel_line" ]] && ((tunnel_line < first_line)); then
    pass "uninstall.sh stops the tunnel before it removes anything: the stop needs the files"
  else
    fail "uninstall.sh stops the tunnel before it removes anything: the stop needs the files" "calls: $LOG"
  fi
  assert_contains "uninstall.sh waits until polkit has dropped the rule, the units are still there" \
    $'sudo rm -f /etc/polkit-1/rules.d/50-openfortivpn.rules\nsudo systemctl reload polkit\n' "$LOG"
  assert_contains "uninstall.sh forgets the failed units" \
    $'sudo systemctl daemon-reload\nsudo systemctl reset-failed openfortivpn@* openfortivpn-split*' "$LOG"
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
TimeoutStartSec=45s
SyslogLevel=notice
LogLevelMax=notice'

  assert_settings openfortivpn-split-refresh@.timer Unit 'Description=Refresh the split tunnel addresses of %i regularly
BindsTo=openfortivpn@%i.service
After=openfortivpn@%i.service'
  assert_settings openfortivpn-split-refresh@.timer Timer 'OnActiveSec=45s
OnUnitActiveSec=45s
AccuracySec=5s'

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

# What systemd itself says about the units, as copies whose programs exist
test_units_verify() {
  local dir="$TMP/units" unit
  if ! command -v systemd-analyze >/dev/null; then
    printf 'SKIP  systemd-analyze is missing: the units are not verified\n'
    return
  fi
  mkdir -p "$dir/openfortivpn@.service.d"
  printf '[Service]\nType=notify\nExecStart=/usr/bin/true\n' >"$dir/openfortivpn@.service"
  cp "$ROOT"/system/*.{service,timer} "$dir"
  cp "$SAML_CONF" "$dir/openfortivpn@.service.d"
  sed -i 's#=/usr/local/lib/openfortivpn-[a-z]*#=/usr/bin/true#' "$dir"/*.{service,timer} "$dir"/*.d/*.conf
  for unit in openfortivpn@work-old.service openfortivpn-split@work-old.service \
    openfortivpn-split-refresh@work-old.{service,timer}; do
    assert_eq "systemd-analyze verify $unit" "0 " \
      "$(out="$(systemd-analyze verify --man=no "$dir/$unit" 2>&1)"; echo "$? $out")"
  done
}

# seconds <file> <setting>: its number, of several the largest
seconds() { sed -nE "s/^ *$2[=:] *([0-9]+).*/\\1/p" "$ROOT/$1" | sort -n | tail -n 1; }

# Time limits in one file that rely on those in another
test_time_limits() {
  local split=system/openfortivpn-split unit stop lock change profiles panel refresh
  lock="$(seconds $split LOCK_TIMEOUT)"
  change=$((lock + $(seconds $split SOURCE_TIMEOUT) + $(seconds $split DNS_TIMEOUT)))
  stop="$(seconds system/saml.conf TimeoutStopSec)"
  profiles="$(seconds bin/fortivpn PROFILES_LOCK_TIMEOUT)"
  panel="$(($(seconds Service.qml timeoutMs) / 1000))"
  for unit in system/openfortivpn-split@.service system/openfortivpn-split-refresh@.service; do
    unit="$(seconds "$unit" TimeoutStartSec)"
    assert_eq "the unit waits for the lock, the file and DNS: $unit > $change" 1 "$((unit > change))"
    assert_eq "a command waits for the change of another one: $profiles > $unit" 1 "$((profiles > unit))"
    assert_eq "the panel waits for both: $panel > $profiles + $unit" 1 "$((panel > profiles + unit))"
  done
  assert_eq "disconnecting waits for the lock: $stop > $lock" 1 "$((stop > lock))"
  # The timer tells why: pppd gives up after 4 echoes, one every 30 s
  refresh=$(($(seconds system/openfortivpn-split-refresh@.timer OnUnitActiveSec) +
    $(seconds system/openfortivpn-split-refresh@.timer AccuracySec)))
  assert_eq "the refresh comes before half of the time pppd waits: $refresh < 60" 1 "$((refresh < 4 * 30 / 2))"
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
#  Split tunnel list
# ────────────────────────────────────────────────────────────────────────────────

# The programs of /usr/bin fortivpn and the root script may really run in these tests
CLI_PROGRAMS=(awk basename bash cat cmp cp date dirname flock grep head id jq mkdir mktemp mv paste realpath rm sleep sort
  sync tail timeout)
# One profile without a split line, one with it
CLI_PROFILES=$'# my profiles\nwork | vpn.example.com |\n\nlab | 192.0.2.1 |\nsplit = true\nroute = corp.example.com\nroute = 10.0.0.0/16'

# cli_setup [profile file]: a temporary machine on which install.sh of script_setup has run, for `fortivpn` started
# through the link in ~/.local/bin. The paths in /etc, /usr and /run are those of the machine. As in script_setup, a
# command without a stub fails the test, so the real systemctl is out of reach.
# The stub of systemctl knows one tunnel, see tunnel, and runs openfortivpn-split@<profile>.service with the functions
# of the installed root script: it reads the profile file, writes the state and reports errors as the real one does,
# only the routes are missing. The file on-apply is executed before that: `fail <reason>` in it fails the unit
cli_setup() {
  script_setup "" "${1-$CLI_PROFILES}"
  sed -i -E "2,\$s#(^|[^[:alnum:]_.~}/-])/(etc|usr|run)/#\1$SYSTEM/\2/#g" "$PLUGIN/bin/fortivpn"
  script_run install.sh
  ((STATUS == 0)) || fail "install.sh for the tests of the list" "$OUT"
  CONFIG="$SCRIPT_HOME/.config/openfortivpn-profiles.conf"
  STATE="$SYSTEM/run/openfortivpn-split"
  STUB_ENV=()
  mkdir "$SCRIPT_DIR/cli"
  : >"$SCRIPT_DIR/unit"
  link_programs "$SCRIPT_DIR/cli" "${CLI_PROGRAMS[@]}"
  # shellcheck disable=SC2016 # expanded by the stub
  write_stub "$SCRIPT_DIR/cli/setpriv" <<<'while [[ "$1" != -- ]]; do shift; done; shift; exec "$@"'
  write_stub "$SCRIPT_DIR/cli/ip" <<<"printf '%s' '[{\"addr_info\":[{\"local\":\"192.0.2.99\"}]}]'"
  # shellcheck disable=SC2016 # expanded by the stub
  write_stub "$SCRIPT_DIR/cli/journalctl" <<'STUB'
id="${*: -1}" id="${id#*=}"
# Only the last run of a unit, as --since with the time of its start gives
[[ "$id" != openfortivpn-split@* || "$*" == *" --since @"[0-9]* ]] || printf '%s\n' "journalctl $*" >>"$SCRIPT_DIR/refused"
cat "$SCRIPT_DIR/journal.$id" 2>/dev/null
STUB
  write_stub "$SCRIPT_DIR/cli/systemctl" <<'STUB'
refuse() {
  printf '%s\n' "systemctl $*" >>"$SCRIPT_DIR/refused"
  exit 97
}
[[ "$1" != --no-ask-password ]] || shift
profile="" state=""
read -r profile state <"$SCRIPT_DIR/unit"
unit="${*: -1}"
case "$1" in
list-units)
  [[ -z "$profile" ]] || echo "openfortivpn@$profile.service loaded $state running VPN"
  ;;
show)
  case "$unit $3" in
  "openfortivpn@$profile.service ActiveState") echo "$state" ;;
  "openfortivpn@$profile.service InvocationID") echo run-1 ;;
  "openfortivpn@$profile.service ActiveEnterTimestamp") echo @1700000000 ;;
  openfortivpn-split@*" InvocationID") cat "$SCRIPT_DIR/apply-run" 2>/dev/null ;;
  openfortivpn-split@*" Result") echo "${RESULT:-exit-code}" ;;
  *" ActiveState") echo inactive ;;
  *" InvocationID" | *" Result") echo ;;
  *) refuse "$@" ;;
  esac
  ;;
start)
  echo "start $unit" >>"$SCRIPT_DIR/log"
  [[ "$unit" == openfortivpn-split@*.service && $# == 2 ]] || refuse "$@"
  if [[ -n "${START_ERROR:-}" ]]; then
    printf '%s\n' "$START_ERROR" >&2
    exit 1
  fi
  echo "apply-$$" >"$SCRIPT_DIR/apply-run"
  (
    export OPENFORTIVPN_RUN_DIR="$SYSTEM/run/openfortivpn-split" OPENFORTIVPN_ETC_DIR="$SYSTEM/etc/openfortivpn"
    export OPENFORTIVPN_PROFILES_LIB="$SYSTEM/usr/local/lib/openfortivpn-profiles.sh"
    source "$SYSTEM/usr/local/lib/openfortivpn-split"
    [[ ! -e "$SCRIPT_DIR/on-apply" ]] || source "$SCRIPT_DIR/on-apply"
    name="${unit#*@}" name="${name%.service}"
    use_profile "$name"
    STATE_DIR="$RUN_DIR/$name"
    for value in "${LIST[@]}"; do
      check_route "$value"
      [[ "$ROUTE_KIND" != name ]] || NAMES+=("$value") ADDRESSES[$value]="192.0.2.30 192.0.2.4"
    done
    write_applied
  ) 2>"$SCRIPT_DIR/journal.apply-$$" 9>/dev/null
  status=$?
  cp "$SCRIPT_DIR/journal.apply-$$" "$SCRIPT_DIR/journal.$unit"
  ((status == 0)) || {
    echo "Job for $unit failed because the control process exited with error code." >&2
    echo "See \"systemctl status $unit\" and \"journalctl -xeu $unit\" for details." >&2
    exit 1
  }
  ;;
*) refuse "$@" ;;
esac
STUB
}

# tunnel <profile> <ActiveState> [mode] [lines of applied]: the state of the VPN. mode is the line of the file mode,
# the run of the unit is run-1
tunnel() {
  echo "$1 $2" >"$SCRIPT_DIR/unit"
  rm -rf "${STATE:?}"/*/
  [[ -n "${3:-}" ]] || return 0
  mkdir -p "$STATE/$1"
  echo "$3" >"$STATE/$1/mode"
  [[ -n "${4:-}" ]] || return 0
  echo 198.51.100.1 >"$STATE/$1/gateway"
  printf '%s\n' "$4" >"$STATE/$1/applied"
}

# What is applied when the profile lab of CLI_PROFILES is connected
APPLIED=$'split true\nroute corp.example.com\nroute 10.0.0.0/16\naddress corp.example.com 192.0.2.30\naddress corp.example.com 192.0.2.4'
tunnel_lab() { tunnel lab active "managed run-1" "$APPLIED"; }

# cli <argument>...: runs fortivpn. Sets OUT, ERR, STATUS, LOG (the units it started) and FILE, the profile file after
# that. The paths are those of a real machine: without the prefix of the temporary one
cli() {
  : >"$SCRIPT_DIR/log"
  cli_exec "$@" >"$SCRIPT_DIR/out" 2>"$SCRIPT_DIR/err"
  STATUS=$?
  cli_results
}

CLI_PREFIX=()
cli_exec() {
  # shellcheck disable=SC2016 # expanded by the script
  "${CLI_PREFIX[@]}" env -i --default-signal=INT,TERM,HUP HOME="$SCRIPT_HOME" XDG_CONFIG_HOME="$SCRIPT_HOME/.config" \
    PATH="$SCRIPT_DIR/cli" TMPDIR="$SCRIPT_DIR/tmp" SCRIPT_DIR="$SCRIPT_DIR" SYSTEM="$SYSTEM" \
    'BASH_FUNC_command_not_found_handle%%=() { printf "%s\n" "no stub: $*" >>"$SCRIPT_DIR/refused"; return 127; }' \
    "${STUB_ENV[@]}" /usr/bin/bash "$SCRIPT_HOME/.local/bin/fortivpn" "$@" </dev/null
}

cli_results() {
  OUT="$(<"$SCRIPT_DIR/out")" ERR="$(<"$SCRIPT_DIR/err")" LOG="$(<"$SCRIPT_DIR/log")" FILE=""
  [[ -p "$CONFIG" ]] || FILE="$(cat "$CONFIG" 2>&1)"
  OUT="${OUT//"$SYSTEM"/}" ERR="${ERR//"$SYSTEM"/}"
  OUT="${OUT//"$SCRIPT_HOME"/\~}" ERR="${ERR//"$SCRIPT_HOME"/\~}"
  [[ ! -e "$SCRIPT_DIR/refused" ]] || {
    fail "fortivpn runs only commands the test knows" "$(<"$SCRIPT_DIR/refused")"
    rm -f "$SCRIPT_DIR/refused"
  }
}

# assert_refused <name> <reason>: the last cli failed with this one line and changed and started nothing
assert_refused() {
  assert_eq "$1: exits 1 with one reason" "1 Error: $2" "$STATUS $ERR"
  assert_eq "$1: prints no result, starts no unit" "|" "$OUT|$LOG"
  assert_eq "$1: the file is unchanged" "$CLI_PROFILES" "$FILE"
}

APPLY_LAB="start openfortivpn-split@lab.service"

test_routes_profile() {
  cli_setup
  cli routes list
  assert_refused "routes list with two profiles, none connected" "Several profiles, name one: lab work"
  cli routes add --profile other 10.1.0.0/16
  assert_refused "routes add to an unknown profile" "Unknown profile 'other'. Available: lab work"
  cli routes add --profile "" 10.1.0.0/16
  assert_refused "an empty --profile does not mean the default one" "Unknown profile ''. Available: lab work"
  cli routes list --profile
  assert_refused "--profile without a name" "--profile needs a profile"

  tunnel work active
  cli routes list --json
  assert_eq "without --profile: the connected profile" work "$(jq -r .profile <<<"$OUT")"
  tunnel lab activating
  cli routes list --json
  assert_eq "without --profile: the profile that connects" lab "$(jq -r .profile <<<"$OUT")"
  cli routes list --profile work --json
  assert_eq "--profile wins over the connected one" work "$(jq -r .profile <<<"$OUT")"
  tunnel lab failed
  cli routes list
  assert_refused "a failed profile is not the connected one" "Several profiles, name one: lab work"

  cli_setup 'only | vpn.example.com |'
  cli routes list --json
  assert_eq "without --profile: the only profile" only "$(jq -r .profile <<<"$OUT")"

  # shellcheck disable=SC2016 # expanded by the case
  run_case '
    PROFILE_DIR="$CASE_DIR"; touch "$CASE_DIR/lab.conf" "$CASE_DIR/work.conf"
    INTERACTIVE=1; has_gum() { true; }; current_instance() { :; }
    gum() { printf "gum %s\n" "$*" >>"$CASE_DIR/calls"; echo work; }
    parse_args --; select_profile; echo "$PROFILE"'
  assert_eq "on a terminal: the user chooses" "work gum choose --header Select profile lab work" "$OUT $CALLS"
}

test_routes_arguments() {
  local -a args
  local line reason name
  cli_setup
  while IFS='|' read -r line reason; do
    read -ra args <<<"$line"
    name="fortivpn $line"
    cli "${args[@]}"
    assert_refused "$name" "$reason"
  done <<'END'
routes|Usage: fortivpn routes list|add|remove|apply, see fortivpn --help
routes show|Usage: fortivpn routes list|add|remove|apply, see fortivpn --help
routes add --profile lab|Usage: fortivpn routes add [--profile <profile>] <name, IPv4 address, subnet or URL>
routes add --profile lab a.example.com b.example.com|Usage: fortivpn routes add [--profile <profile>] <name, IPv4 address, subnet or URL>
routes remove --profile lab|Usage: fortivpn routes remove [--profile <profile>] <value>
routes list lab|Usage: fortivpn routes list [--profile <profile>] [--json]
routes apply lab|Usage: fortivpn routes apply [--profile <profile>]
routes add --profile lab --force a.example.com|Unknown option '--force'
routes add --profile lab --json a.example.com|Unknown option '--json'
split|Usage: fortivpn split on|off [--profile <profile>]
split --profile lab|Usage: fortivpn split on|off [--profile <profile>]
split true --profile lab|Usage: fortivpn split on|off [--profile <profile>]
split on off --profile lab|Usage: fortivpn split on|off [--profile <profile>]
END

  # The panel passes what the user typed after --
  cli routes add --profile lab -- --profile
  assert_contains "a value after -- is not an option" "invalid route '--profile'" "$ERR"
  assert_eq "a value after -- is not an option: exits 1, the file is unchanged" "1 $CLI_PROFILES" "$STATUS $FILE"
  cli routes add -- 10.1.0.0/16 --profile lab
  assert_refused "nothing after -- is an option" \
    "Usage: fortivpn routes add [--profile <profile>] <name, IPv4 address, subnet or URL>"
}

test_routes_list() {
  local empty='"routes":[]}'
  local disconnected='{"value":"corp.example.com","kind":"name","addresses":[]},{"value":"10.0.0.0/16","kind":"subnet","addresses":[]}]}'
  local connected='{"value":"corp.example.com","kind":"name","addresses":["192.0.2.4","192.0.2.30"]},{"value":"10.0.0.0/16","kind":"subnet","addresses":[]}]}'
  cli_setup

  cli routes list --profile lab --json
  assert_eq "list, disconnected: the list without addresses, nothing pending" \
    '0 {"profile":"lab","split":true,"pending":"","routes":['"$disconnected" "$STATUS $OUT$ERR"
  cli routes list --profile work --json
  assert_eq "list, no split line" '0 {"profile":"work","split":false,"pending":"",'"$empty" "$STATUS $OUT$ERR"
  cli routes list --profile lab
  assert_eq "list as text" $'0 lab: split tunnel on\n  corp.example.com\n  10.0.0.0/16' "$STATUS $OUT$ERR"
  cli routes list --profile work
  assert_eq "an empty list as text" $'0 work: split tunnel off\n  The list is empty' "$STATUS $OUT$ERR"

  tunnel_lab
  cli routes list --json
  assert_eq "list, connected: the addresses in order" \
    '0 {"profile":"lab","split":true,"pending":"","routes":['"$connected" "$STATUS $OUT$ERR"
  cli routes list
  assert_eq "list as text, connected" \
    $'0 lab: split tunnel on\n  corp.example.com  192.0.2.4 192.0.2.30\n  10.0.0.0/16' "$STATUS $OUT$ERR"
  assert_eq "list starts no unit" "" "$LOG"
  cli routes list --profile work --json
  assert_eq "list of another profile while one is connected" \
    '{"profile":"work","split":false,"pending":"",'"$empty" "$OUT"

  # All kinds, a repeated line and a file edited by hand
  printf '%s\n' "$CLI_PROFILES" 'route = 192.0.2.10' 'route = 10.0.0.0/16' 'rout = 10.2.0.0/16' >"$CONFIG"
  cli routes list --json
  assert_eq "an edited file: pending apply, a repeated line is shown once" \
    'apply corp.example.com:name 10.0.0.0/16:subnet 192.0.2.10:address' \
    "$(jq -r '.pending + " " + ([.routes[] | .value + ":" + .kind] | join(" "))' <<<"$OUT")"
  assert_eq "an unknown line is a warning with its place" \
    "0 Warning: ~/.config/openfortivpn-profiles.conf:10: 'rout = 10.2.0.0/16' is ignored: expected split = … or route = …" \
    "$STATUS $ERR"
  cli routes list
  assert_contains "an edited file as text: says how to apply it" "fortivpn routes apply --profile lab" "$OUT"

  printf '%s\n' "$CLI_PROFILES" 'route = 10.0.0.1/16' >"$CONFIG"
  cli routes list --json
  assert_eq "an invalid line: its place and the reason" "1  Error: ~/.config/openfortivpn-profiles.conf:8: invalid \
route '10.0.0.1/16': host bits are set, the subnet is 10.0.0.0/16" "$STATUS $OUT $ERR"
  chmod 000 "$CONFIG"
  cli routes list --json
  assert_eq "a file without access" "1  Error: ~/.config/openfortivpn-profiles.conf cannot be read" "$STATUS $OUT $ERR"
  rm -f "$CONFIG"
  mkfifo "$CONFIG"
  cli routes list --json
  assert_eq "a FIFO in place of the file" 1 "$STATUS"
  rm -f "$CONFIG"

  # The root script takes a missing file and a missing profile for a full tunnel
  cli routes list --json
  assert_eq "no profile file, the tunnel still has its list" \
    '{"profile":"lab","split":false,"pending":"apply",'"$empty" "$OUT"
  tunnel "" ""
  cli routes list --profile work --json
  assert_eq "no profile file, disconnected" '{"profile":"work","split":false,"pending":"",'"$empty" "$OUT"
}

# pending_is <name> <expected> [profile]
pending_is() {
  cli routes list --profile "${3:-lab}" --json
  assert_eq "pending, $1" "0 $2" "$STATUS $(jq -r .pending <<<"$OUT")"
}

test_routes_pending() {
  cli_setup
  tunnel lab active
  pending_is "connected before the update of the plugin" reconnect
  tunnel lab active "legacy run-1"
  pending_is "connected without a split line, the file has one" reconnect
  tunnel work active "legacy run-1"
  pending_is "connected without a split line, the file has none either" "" work
  tunnel lab active "managed run-0" "$APPLIED"
  pending_is "the state belongs to another run" reconnect
  tunnel lab active "managed run-1" "${APPLIED/true/false}"
  pending_is "split differs" apply
  tunnel lab active "managed run-1" "${APPLIED/10.0.0.0\/16/10.1.0.0/16}"
  pending_is "a route differs" apply
  tunnel work active "managed run-1" "split false"
  pending_is "the split line was removed: the full tunnel goes on" "" work
  tunnel lab activating "managed run-1"
  pending_is "connecting, the file is read later" ""
  tunnel lab activating "legacy run-1"
  pending_is "connecting without a split line, the file has one now" reconnect
  # up has read the file and is still at work
  tunnel lab activating "managed run-1"
  echo 198.51.100.1 >"$STATE/lab/gateway"
  pending_is "the tunnel is coming up" ""
}

# The line the tests add, after the list of lab
ADDED="$CLI_PROFILES"$'\nroute = 10.1.0.0/16'

test_routes_change() {
  local before
  cli_setup
  cli routes add --profile lab 10.1.0.0/16
  assert_eq "add, disconnected: exits 0, starts nothing" "0  " "$STATUS $ERR $LOG"
  assert_eq "add: the line goes to the profile, the rest of the file stays" "$ADDED" "$FILE"
  assert_eq "add, disconnected: says when it takes effect" \
    $'Added 10.1.0.0/16 to lab\nIt takes effect when lab connects' "$OUT"

  before="$(stat -c '%i %y' "$CONFIG")"
  cli routes add --profile lab 10.1.0.0/16
  assert_eq "add again: exits 0 and says so" "0 10.1.0.0/16 is already in the list of lab" "$STATUS ${OUT%%$'\n'*}$ERR"
  assert_eq "add again: the file is not written" "$before" "$(stat -c '%i %y' "$CONFIG")"

  cli routes remove --profile lab 10.1.0.0/16
  assert_eq "remove: exits 0, the line is gone" "0 $CLI_PROFILES" "$STATUS $FILE"
  assert_contains "remove: says so" "Removed 10.1.0.0/16 from lab" "$OUT"
  cli routes remove --profile lab 10.1.0.0/16
  assert_refused "remove what is not there" "'10.1.0.0/16' is not in the routes of the profile 'lab'"

  tunnel lab activating "managed run-1"
  cli routes add 10.1.0.0/16
  assert_eq "add while connecting: saved, not applied" "0  It takes effect when lab connects" \
    "$STATUS $LOG ${OUT##*$'\n'}"
  assert_eq "add while connecting: the file" "$ADDED" "$FILE"

  cli_setup
  tunnel lab active "legacy run-1"
  cli routes add 10.1.0.0/16
  assert_eq "add to a tunnel without the split mode: saved, not applied" "0 $ADDED" "$STATUS $LOG$FILE"
  assert_eq "add to a tunnel without the split mode: asks for a reconnect" "Added 10.1.0.0/16 to lab
Not used by the current connection, reconnect: fortivpn down && fortivpn up lab" "$OUT"

  cli_setup
  tunnel_lab
  cli routes add 10.1.0.0/16
  assert_eq "add to a connected split tunnel: applied" "0 $APPLY_LAB" "$STATUS $LOG$ERR"
  assert_eq "add to a connected split tunnel: says so" $'Added 10.1.0.0/16 to lab\nApplied to the tunnel' "$OUT"
  assert_contains "add to a connected split tunnel: the root script got the new list" $'\nroute 10.1.0.0/16\n' \
    "$(<"$STATE/lab/applied")"
  pending_is "after the change" ""
  cli routes remove corp.example.com
  assert_eq "remove from a connected split tunnel: applied" "0 $APPLY_LAB" "$STATUS $LOG$ERR"
  assert_not_contains "remove from a connected split tunnel: the new list" corp.example.com "$(<"$STATE/lab/applied")"

  # up has read the file already: without a start of the unit the change would be missed
  cli_setup
  tunnel lab activating "managed run-1"
  echo 198.51.100.1 >"$STATE/lab/gateway"
  cli routes add 10.1.0.0/16
  assert_eq "add while the tunnel is coming up: applied after it" "0 $APPLY_LAB" "$STATUS $LOG$ERR"

  # A change of a profile that is not connected does not touch the tunnel of another one
  tunnel_lab
  cli routes add --profile work 10.1.0.0/16
  assert_eq "add to another profile: exits 0, starts nothing" "0 " "$STATUS $LOG$ERR"
  assert_eq "add to a profile without split: says that the list is not used" "Added 10.1.0.0/16 to work
The split tunnel of work is off, the list is not used. Turn it on: fortivpn split on --profile work" "$OUT"
}

test_routes_values() {
  local value expected kelvin=$'K'
  cli_setup
  while read -r value expected; do
    printf '%s\n' "$CLI_PROFILES" >"$CONFIG"
    cli routes add --profile lab "$value"
    assert_eq "add $value" "0 route = $expected" "$STATUS $(tail -n 1 <<<"$FILE")"
    cli routes remove --profile lab "$value"
    assert_eq "remove $value" "0 $CLI_PROFILES" "$STATUS $FILE"
  done <<'END'
Git.Example.COM git.example.com
192.0.2.10 192.0.2.10
https://git.example.com git.example.com
HTTPS://Git.Example.com:8443/a/b?c=d#e git.example.com
https://user:secret@git.example.com/?next=https://x@other.example.com git.example.com
https://git.example.com\@other.example.com/ git.example.com
http://192.0.2.10:8080/ 192.0.2.10
ssh://git@git.example.com:22/repo git.example.com
Git.example.com:8443 git.example.com
192.0.2.10:22 192.0.2.10
END

  while read -r value expected; do
    cli routes add --profile lab "$value"
    assert_eq "add $value: exits 1, the file is unchanged" "1 $CLI_PROFILES" "$STATUS $FILE"
    assert_contains "add $value: says why" "$expected" "$ERR"
    assert_not_contains "add $value: does not print a password or parameters" secret "$ERR"
  done <<'END'
10.0.0.1/16 host bits are set, the subnet is 10.0.0.0/16
127.0.0.1 overlaps the reserved range 127.0.0.0/8
*.example.com invalid route '*.example.com'
intranet invalid route 'intranet'
https://user:secret@intranet/?token=secret invalid route 'intranet'
https://user:secret@[2001:db8::1]:443/ IPv6 is not supported
2001:db8::1 invalid route '2001:db8::1'
git.example.com:https invalid route 'git.example.com:https'
10.0.0.0/16:443 invalid route '10.0.0.0/16:443'
https:// invalid route ''
10.0.0.0/a[$(touch${IFS}/tmp/x)] invalid route '10.0.0.0/a[$(touch${ifs}/tmp/x)]'
END

  STUB_ENV=(LC_ALL="$UTF8_LOCALE")
  cli routes add --profile lab "wor${kelvin}.example.com"
  assert_eq "a letter that becomes ASCII in lower case is not accepted" "1 $CLI_PROFILES" "$STATUS $FILE"
}

test_split_command() {
  local off="${CLI_PROFILES/split = true/split = false}"
  cli_setup
  cli split on --profile work
  assert_eq "split on: exits 0, starts nothing" "0 " "$STATUS $LOG$ERR"
  assert_eq "split on: adds the line" "${CLI_PROFILES/|$'\n\n'/|$'\nsplit = true\n\n'}" "$FILE"
  assert_eq "split on: says so" $'The split tunnel of work is on\nIt takes effect when work connects' "$OUT"
  cli split on --profile work
  assert_eq "split on again" "0 The split tunnel of work is already on" "$STATUS ${OUT%%$'\n'*}"

  cli_setup
  tunnel work active "legacy run-1"
  cli split on
  assert_eq "split on for a tunnel without the split mode: exits 0, starts nothing" "0 " "$STATUS $LOG$ERR"
  assert_contains "split on for a tunnel without the split mode: asks for a reconnect" \
    "reconnect: fortivpn down && fortivpn up work" "$OUT"

  cli_setup
  tunnel work active "legacy run-1"
  cli split off
  assert_eq "split off for a tunnel without the split mode and a file without the line: nothing is left to do" \
    "0 The split tunnel of work is already off $CLI_PROFILES" "$STATUS $LOG$ERR$OUT $FILE"
  cli split on

  # The mode of the run is fixed before the login
  tunnel work activating "legacy run-1"
  cli split off
  assert_contains "split during a login without the split mode: asks for a reconnect" \
    "reconnect: fortivpn down && fortivpn up work" "$OUT"

  tunnel_lab
  cli split --profile lab off
  assert_eq "split off for a connected split tunnel: applied" "0 $APPLY_LAB" "$STATUS $LOG$ERR"
  assert_eq "split off: says so" $'The split tunnel of lab is off\nApplied to the tunnel' "$OUT"
  assert_eq "split off: the root script got it" "split false" "$(head -n 1 "$STATE/lab/applied")"
  assert_contains "split off: changes the line" "${off#*$'\n\n'}" "$FILE"
}

test_routes_apply_fails() {
  cli_setup
  tunnel_lab
  echo 'fail "10.1.0.0/16 already has another route: 10.1.0.0/16 dev docker0"' >"$SCRIPT_DIR/on-apply"
  cli routes add 10.1.0.0/16
  assert_eq "the tunnel refuses the list: exits 1 with one reason" "1 Error: Could not apply the change to the tunnel: \
10.1.0.0/16 already has another route: 10.1.0.0/16 dev docker0. The profile file is as it was before" "$STATUS $ERR"
  assert_eq "the tunnel refuses the list: the file is as before, no result" "$CLI_PROFILES " "$FILE $OUT"
  pending_is "after a change that was refused" ""

  # The reason is the last ERROR line: after a failed rollback it also asks for a reconnect
  printf '%s\n' 'message ERROR first' 'message ERROR "last, reconnect the VPN"' 'warn later' 'exit 1' >"$SCRIPT_DIR/on-apply"
  cli split off
  assert_contains "the last ERROR line is the reason" "to the tunnel: last, reconnect the VPN. The" "$ERR"
  assert_eq "split off refused: the file is as before" "1 $CLI_PROFILES" "$STATUS $FILE"

  echo 'exit 1' >"$SCRIPT_DIR/on-apply"
  cli routes remove corp.example.com
  assert_contains "nothing in the journal: the result of the unit" "to the tunnel: Unit result: exit-code. The" "$ERR"
  STUB_ENV=(RESULT=timeout)
  cli routes remove corp.example.com
  assert_contains "a timeout" "to the tunnel: it took too long. The" "$ERR"

  # The unit did not run: the journal of an earlier run is not the reason
  STUB_ENV=(START_ERROR=$'Failed to start openfortivpn-split@lab.service: Access denied\nSee system logs for details.')
  cli routes add 10.1.0.0/16
  assert_eq "the unit may not be started: the reason of systemctl" "1 Error: Could not apply the change to the tunnel: \
Failed to start openfortivpn-split@lab.service: Access denied. The profile file is as it was before" "$STATUS $ERR"
  assert_eq "the unit may not be started: the file is as before" "$CLI_PROFILES" "$FILE"

  # An editor saves while the list is being applied
  STUB_ENV=()
  printf '%s\n' 'echo "route = 10.3.0.0/16" >>"$HOME/.config/openfortivpn-profiles.conf"' 'fail "no"' \
    >"$SCRIPT_DIR/on-apply"
  cli routes add 10.1.0.0/16
  assert_eq "the file was edited meanwhile: it stays" "1 $ADDED"$'\nroute = 10.3.0.0/16' "$STATUS $FILE"
  assert_eq "the file was edited meanwhile: says so" "Error: Could not apply the change to the tunnel: no. \
~/.config/openfortivpn-profiles.conf was changed by another program and is left as it is" "$ERR"
  pending_is "after that" apply
}

# What the root script could not do for a name does not fail the change, but the user has to know
test_routes_warnings() {
  cli_setup
  tunnel_lab
  printf '%s\n' 'warn "git.example.com has no address: only DNS lookups"' \
    'warn "192.0.2.4 of corp.example.com already has another route: 192.0.2.4 dev docker0"' >"$SCRIPT_DIR/on-apply"
  cli routes add git.example.com
  assert_eq "add, the tunnel takes it with warnings: exits 0, prints them" \
    "0 Warning: git.example.com has no address: only DNS lookups
Warning: 192.0.2.4 of corp.example.com already has another route: 192.0.2.4 dev docker0" "$STATUS $ERR"
  assert_eq "add, the tunnel takes it with warnings: the result" $'Added git.example.com to lab\nApplied to the tunnel' "$OUT"
  cli routes apply
  assert_contains "apply with warnings" "Warning: git.example.com has no address" "$ERR"
  cli routes list
  assert_eq "list has no warnings of the last change" "" "$ERR"

  rm "$SCRIPT_DIR/on-apply"
  echo 'rout = 10.2.0.0/16' >>"$CONFIG"
  cli routes apply
  assert_eq "a line of the file both scripts warn about: one warning" 1 "$(grep -c ^Warning <<<"$ERR")"
}

test_routes_apply() {
  local changed="$CLI_PROFILES"$'\nroute = 10.4.0.0/16'
  cli_setup
  printf '%s\n' "$changed" >"$CONFIG"
  cli routes apply --profile lab
  assert_eq "apply, disconnected" "0 It takes effect when lab connects" "$STATUS $LOG$ERR$OUT"
  cli routes apply --profile work
  assert_contains "apply without a split line: the list is not used" "0 The split tunnel of work is off" "$STATUS $OUT"
  tunnel lab active "legacy run-1"
  cli routes apply
  assert_contains "apply to a tunnel without the split mode: asks for a reconnect" "reconnect" "$OUT"
  assert_eq "apply to a tunnel without the split mode: starts nothing" "0 " "$STATUS $LOG$ERR"

  tunnel_lab
  cli routes apply
  assert_eq "apply: starts the unit" "0 $APPLY_LAB Applied to the tunnel" "$STATUS $LOG $ERR$OUT"
  pending_is "after apply" ""

  echo 'fail "no DNS"' >"$SCRIPT_DIR/on-apply"
  printf '%s\n' "$changed" "route = 10.5.0.0/16" >"$CONFIG"
  cli routes apply
  assert_eq "apply fails: exits 1 with the reason" \
    "1 Error: Could not apply the profile file to the tunnel: no DNS" "$STATUS $ERR$OUT"
  assert_eq "apply fails: the file stays as the user wrote it" "$changed"$'\nroute = 10.5.0.0/16' "$FILE"
  pending_is "after a failed apply" apply

  printf '%s\n' "$changed" "route = 10.5.0.1/16" >"$CONFIG"
  cli routes apply
  assert_contains "apply of an invalid file: the place" "openfortivpn-profiles.conf:9: invalid route" "$ERR"
  assert_eq "apply of an invalid file: exits 1, starts nothing" "1 " "$STATUS $LOG"
}

# A system part of another version would reject the file or ignore it
test_routes_system_part() {
  local file target reason
  cli_setup
  tunnel_lab
  for file in "${!TARGETS[@]}"; do
    # Users may not read the directory of the polkit rules
    [[ "$file" != 50-openfortivpn.rules ]] || continue
    target="${TARGETS[$file]#* }"
    reason="$target is not that of this version of the plugin, run \
~/.config/omarchy/plugins/sergey-frv.openfortivpn/install.sh"
    mv "$SYSTEM$target" "$SCRIPT_DIR/kept"
    cli routes add 10.1.0.0/16
    assert_refused "$file is not installed" "$reason"
    echo "previous" >"$SYSTEM$target"
    cli split off
    assert_refused "$file differs from the plugin" "$reason"
    mv -f "$SCRIPT_DIR/kept" "$SYSTEM$target"
  done
  cli routes remove corp.example.com
  assert_eq "the files are the same again: exits 0" "0 " "$STATUS $ERR"

  # Otherwise the change goes to one file and root applies another
  cli_setup
  echo "elsewhere" >>"$SYSTEM$SPLIT_SOURCE"
  reason="$SPLIT_SOURCE does not name ~/.config/openfortivpn-profiles.conf, run \
~/.config/omarchy/plugins/sergey-frv.openfortivpn/install.sh"
  cli routes add --profile lab 10.1.0.0/16
  assert_refused "root reads another profile file" "$reason"
  cli routes apply --profile lab
  assert_refused "routes apply when root reads another profile file" "$reason"
  cli routes list --profile lab --json
  assert_eq "routes list needs no system part" 0 "$STATUS"
}

# cli_start <argument>...: starts fortivpn in a process group of its own, CLI_PID
cli_start() {
  : >"$SCRIPT_DIR/log"
  CLI_PREFIX=(exec setsid)
  cli_exec "$@" >"$SCRIPT_DIR/out" 2>"$SCRIPT_DIR/err" &
  CLI_PID=$!
  CLI_PREFIX=()
}

# until_true <command>...: waits for the command to succeed, at most 10 s
until_true() {
  local i
  for ((i = 0; i < 500; i++)); do
    ! "$@" || return 0
    sleep 0.02
  done
  fail "the test waited in vain for: $*"
}

# Makes the next change wait in the unit until the file release exists, or until an interrupted test has removed the
# directory
hold_apply() {
  rm -f "${SCRIPT_DIR:?}/applying" "${SCRIPT_DIR:?}/release"
  # shellcheck disable=SC2016 # expanded by the stub
  echo ': >"$SCRIPT_DIR/applying"
    while [[ -e "$SCRIPT_DIR/applying" && ! -e "$SCRIPT_DIR/release" ]]; do sleep 0.02; done' >"$SCRIPT_DIR/on-apply"
}

waits_for_lock() { pgrep -s "$1" -x flock >/dev/null; }

finish_cli() {
  wait "$CLI_PID"
  STATUS=$?
  cli_results
}

test_routes_signals() {
  local signal
  for signal in INT TERM HUP; do
    cli_setup
    tunnel_lab
    hold_apply
    cli_start routes add 10.1.0.0/16
    until_true test -e "$SCRIPT_DIR/applying"
    # As Ctrl+C does: to all processes of the terminal
    kill -s "$signal" -- "-$CLI_PID"
    sleep 0.1
    touch "$SCRIPT_DIR/release"
    finish_cli
    assert_eq "SIG$signal while the list is being applied: the command ends as usual" \
      "0 Applied to the tunnel" "$STATUS ${OUT##*$'\n'}$ERR"
    pending_is "after SIG$signal" ""

    cli_setup
    tunnel_lab
    hold_apply
    echo 'fail "refused"' >>"$SCRIPT_DIR/on-apply"
    cli_start routes add 10.1.0.0/16
    until_true test -e "$SCRIPT_DIR/applying"
    kill -s "$signal" -- "-$CLI_PID"
    sleep 0.1
    touch "$SCRIPT_DIR/release"
    finish_cli
    assert_eq "SIG$signal, then the tunnel refuses the list: the file is as before" "1 $CLI_PROFILES" "$STATUS $FILE"

    # While it waits for its turn nothing has changed yet, so the command just ends
    cli_setup
    tunnel_lab
    mkdir -p "$SCRIPT_HOME/.local/state/fortivpn"
    exec 8>"$SCRIPT_HOME/.local/state/fortivpn/profiles.lock"
    flock 8
    cli_start routes add 10.1.0.0/16 8>&-
    until_true waits_for_lock "$CLI_PID"
    kill -s "$signal" -- "-$CLI_PID"
    finish_cli 2>/dev/null
    exec 8>&-
    assert_eq "SIG$signal while waiting for another command: ends, changes nothing" "ended  $CLI_PROFILES" \
      "$( ((STATUS > 0)) && echo ended) $LOG $FILE"
  done

  # SIGKILL for fortivpn alone, as the panel does after its timeout: the systemctl it has started still holds the lock
  cli_setup
  tunnel_lab
  hold_apply
  cli_start routes add 10.1.0.0/16
  until_true test -e "$SCRIPT_DIR/applying"
  kill -KILL "$CLI_PID"
  wait "$CLI_PID" 2>/dev/null
  cli_start routes add 10.2.0.0/16
  until_true waits_for_lock "$CLI_PID"
  touch "$SCRIPT_DIR/release"
  finish_cli
  assert_eq "a command after SIGKILL: waits for the change that is still running" \
    "0 $ADDED"$'\nroute = 10.2.0.0/16' "$STATUS$ERR $FILE"
  pending_is "after a command that followed SIGKILL" ""

  # SIGKILL cannot be ignored: the file is ahead of the tunnel, and the lock is free again
  cli_setup
  tunnel_lab
  hold_apply
  cli_start routes add 10.1.0.0/16
  until_true test -e "$SCRIPT_DIR/applying"
  kill -KILL -- "-$CLI_PID"
  finish_cli 2>/dev/null
  pending_is "after SIGKILL" apply
  rm "$SCRIPT_DIR/on-apply"
  cli routes add 10.1.0.0/16
  assert_contains "the same command after SIGKILL: says that the file is not applied" \
    "fortivpn routes apply --profile lab" "$OUT"
  cli routes apply
  pending_is "after SIGKILL and routes apply" ""
}

test_routes_lock() {
  local first line
  cli_setup
  tunnel_lab
  hold_apply
  cli_start routes add 10.1.0.0/16
  first="$CLI_PID"
  until_true test -e "$SCRIPT_DIR/applying"
  cli_start routes add 10.2.0.0/16
  until_true waits_for_lock "$CLI_PID"
  assert_eq "a second command waits: the file has only the first change" "$ADDED" "$(<"$CONFIG")"
  touch "$SCRIPT_DIR/release"
  wait "$first"
  assert_eq "the first command: exits 0" 0 "$?"
  finish_cli
  assert_eq "the second command: exits 0, the file has both changes" "0 $ADDED"$'\nroute = 10.2.0.0/16' "$STATUS $FILE"
  pending_is "after two commands" ""

  # routes apply waits as well, routes list does not
  sed -i 's/^PROFILES_LOCK_TIMEOUT=60/PROFILES_LOCK_TIMEOUT=0.1/' "$PLUGIN/bin/fortivpn"
  exec 8>"$SCRIPT_HOME/.local/state/fortivpn/profiles.lock"
  flock 8
  for line in "routes add 10.4.0.0/16" "routes apply" "split off"; do
    # shellcheck disable=SC2086 # several words
    cli $line 8>&-
    assert_eq "$line, the lock stays busy: exits 1, starts nothing" \
      "1  Error: Another fortivpn command is still changing the profiles, try again later" "$STATUS $LOG $ERR"
    assert_not_contains "$line, the lock stays busy: the file is unchanged" 10.4.0.0/16 "$FILE"
  done
  cli routes list --json 8>&-
  assert_eq "routes list does not wait" 0 "$STATUS"
  exec 8>&-

  rm -rf "${SCRIPT_HOME:?}/.local/state/fortivpn"
  touch "$SCRIPT_HOME/.local/state/fortivpn"
  cli routes apply
  assert_eq "no place for the lock" "1 Error: Cannot open ~/.local/state/fortivpn/profiles.lock" "$STATUS $ERR"
}

test_status_mode() {
  local before='"profile":"lab","state":"up","url":null,"message":null,"ip":"192.0.2.99","since":1700000000'
  cli_setup
  cli status --json
  assert_eq "status --json, disconnected: mode is null" \
    '{"profile":null,"state":"down","url":null,"message":null,"ip":null,"since":null,"mode":null}' "$OUT"
  tunnel lab activating "managed run-1"
  cli status --json
  assert_eq "status --json, connecting: mode is null" null "$(jq -r .mode <<<"$OUT")"
  tunnel_lab
  cli status --json
  assert_eq "status --json, split tunnel" "{$before,\"mode\":\"split\"}" "$OUT"
  tunnel lab active "managed run-1" "split false"
  cli status --json
  assert_eq "status --json, split = false" "{$before,\"mode\":\"full\"}" "$OUT"
  tunnel lab active "legacy run-1"
  cli status --json
  assert_eq "status --json, no split line" "{$before,\"mode\":\"full\"}" "$OUT"
  tunnel lab active
  cli status --json
  assert_eq "status --json, connected before the update of the plugin" "{$before,\"mode\":\"full\"}" "$OUT"
  tunnel lab active "managed run-0" "$APPLIED"
  cli status --json
  assert_eq "status --json, the state belongs to another run" full "$(jq -r .mode <<<"$OUT")"
  cli status
  assert_eq "status as text has no new line" $'VPN is up: lab\nAddress: 192.0.2.99' "$(head -n 2 <<<"$OUT")"
  assert_eq "status as text: three lines" 3 "$(wc -l <<<"$OUT")"
}

test_usage_split() {
  local command
  run_case usage
  for command in "routes list" "routes add" "routes remove" "routes apply" "split on|off" "--profile <profile>"; do
    assert_contains "the help names $command" "$command" "$OUT"
  done
}

# ────────────────────────────────────────────────────────────────────────────────
#  Checking an address through the VPN
# ────────────────────────────────────────────────────────────────────────────────

# check_setup: the machine of cli_setup with the profile lab connected, two DNS servers of the VPN and stubs for the
# network. Where the packets really go is checked in split-netns.test.sh. The stubs write their arguments to the file
# calls and read these files:
#   ppp0                the address of the tunnel, no file without the interface
#   direct              the addresses whose route is not through ppp0, one per line
#   dns/<server>/<name>.<A|AAAA>    the status and the records of the answer, no file: the server is silent
#   tcp/<address>       ok, held (the connection stays open until --max-time), or the error of connect(); no file: a
#                       timeout
#   on-<dig|curl>       is executed before the answer
check_setup() {
  cli_setup
  tunnel_lab
  mkdir -p "$SCRIPT_DIR"/{tcp,dns/10.0.0.53,dns/10.0.0.54}
  : >"$SCRIPT_DIR/direct"
  echo 192.0.2.99 >"$SCRIPT_DIR/ppp0"
  write_stub "$SCRIPT_DIR/cli/ip" <<'STUB'
printf '%s\n' "ip $*" >>"$SCRIPT_DIR/calls"
address="$(cat "$SCRIPT_DIR/ppp0" 2>/dev/null)"
case "$*" in
"-j -4 addr show dev ppp0")
  [[ -n "$address" ]] || exit 1
  printf '[{"addr_info":[{"local":"%s"}]}]' "$address"
  ;;
"-4 route get "*)
  [[ $# == 4 || "$5 $6" == "from $address" ]] || { echo "RTNETLINK answers: Network is unreachable" >&2; exit 2; }
  if [[ -z "$address" ]] || grep -Fqx "$4" "$SCRIPT_DIR/direct"; then
    printf '%s via 198.51.100.1 dev eth0 src 198.51.100.2 uid 1000 \n    cache \n' "$4"
  else
    printf '%s dev ppp0 src %s uid 1000 \n    cache \n' "$4" "$address"
  fi
  ;;
*) printf '%s\n' "ip $*" >>"$SCRIPT_DIR/refused" ;;
esac
STUB
  write_stub "$SCRIPT_DIR/cli/resolvectl" <<'STUB'
[[ "$*" == "dns ppp0" ]] || printf '%s\n' "resolvectl $*" >>"$SCRIPT_DIR/refused"
echo "Link 7 (ppp0): ${DNS-10.0.0.53
                     10.0.0.54}"
STUB
  write_stub "$SCRIPT_DIR/cli/dig" <<'STUB'
printf '%s\n' "dig $*" >>"$SCRIPT_DIR/calls"
[[ ! -e "$SCRIPT_DIR/on-dig" ]] || source "$SCRIPT_DIR/on-dig"
[[ "$*" =~ ^-r\ -b\ 192\.0\.2\.99\ @([0-9.]+)\ \+time=2\ \+tries=1\ \+noall\ \+comments\ \+answer\ -q\ ([a-z0-9.-]+)\ -t\ (A|AAAA)$ ]] ||
  printf '%s\n' "dig $*" >>"$SCRIPT_DIR/refused"
server="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}" type="${BASH_REMATCH[3]}"
if ! { read -r status; mapfile -t records; } 2>/dev/null <"$SCRIPT_DIR/dns/$server/$name.$type"; then
  printf ';; communications error to %s#53: timed out\n;; no servers could be reached\n' "$server"
  exit 9
fi
printf ';; Got answer:\n;; ->>HEADER<<- opcode: QUERY, status: %s, id: 4242\n' "$status"
printf ';; flags: qr rd ra; QUERY: 1, ANSWER: 2, AUTHORITY: 0, ADDITIONAL: 1\n\n;; ANSWER SECTION:\n'
((${#records[@]} == 0)) || printf '%s.\t60\tIN\tCNAME\talias.example.com.\n' "$name"
for record in "${records[@]}"; do printf 'alias.example.com.\t60\tIN\t%s\t%s\n' "$type" "$record"; done
STUB
  write_stub "$SCRIPT_DIR/cli/curl" <<'STUB'
printf '%s\n' "curl $*" >>"$SCRIPT_DIR/calls"
[[ ! -e "$SCRIPT_DIR/on-curl" ]] || source "$SCRIPT_DIR/on-curl"
[[ "$1" == -q* && "$LC_ALL" == C && " $* " == *" --interface if!ppp0 --noproxy * --connect-timeout 5 --max-time 6 -t NONE=1 "* &&
  "${*: -1}" =~ ^telnet://([0-9.]+):[0-9]+$ ]] || printf '%s\n' "curl $*" >>"$SCRIPT_DIR/refused"
address="${BASH_REMATCH[1]}" format=""
while (($#)); do [[ "$1" != -w ]] || format="$2"; shift; done
result() { printf "${format//'%{time_connect}'/%s}" "$1"; exit "$2"; }
echo "*   Trying $address:443..." >&2
[[ -e "$SCRIPT_DIR/ppp0" ]] || {
  echo "* Could not bind to interface 'ppp0' with errno 19: No such device" >&2
  echo "* connect to $address port 443 from  port 0 failed: Success" >&2
  result 0.000000 45
}
answer="$(cat "$SCRIPT_DIR/tcp/$address" 2>/dev/null)"
case "$answer" in
ok)
  echo "curl: (48) Unknown telnet option NONE=1" >&2
  result 0.000064 48
  ;;
held) result 0.000064 28 ;;
"")
  echo "* Connection timed out after 5001 milliseconds" >&2
  result 0.000000 28
  ;;
*)
  echo "* connect to $address port 443 from 192.0.2.99 port 42914 failed: $answer" >&2
  echo "curl: (7) Failed to connect to $address:443 after 1 ms: Could not connect to server" >&2
  result 0.000000 7
  ;;
esac
STUB
}

# answer <name> <status> [IPv4 address]...: the answer of the first DNS server
answer() {
  printf '%s\n' "${@:2}" >"$SCRIPT_DIR/dns/10.0.0.53/$1.A"
  echo "$2" >"$SCRIPT_DIR/dns/10.0.0.53/$1.AAAA"
}

# check <argument>...: runs fortivpn check, sets CALLS to all calls and SENT to those that send packets. No check may
# change the profile file or start a unit
check() {
  : >"$SCRIPT_DIR/calls"
  cli check "$@"
  CALLS="$(<"$SCRIPT_DIR/calls")"
  SENT="$(grep -v '^ip ' <<<"$CALLS")"
  [[ "$FILE|$LOG" == "$CLI_PROFILES|" ]] || fail "check changes no file and starts no unit" "$FILE" "$LOG"
}

# check_fails <name> <reason>: the last check failed without a result
check_fails() { assert_eq "$1: exits 1 with one reason, no result" "1  Error: $2" "$STATUS $OUT $ERR"; }

CHECK_EXPECTED="Expected a name such as git.example.com or an IPv4 address, with :port if needed, or a URL"

test_check_target() {
  local input host port
  check_setup
  answer git.example.com NOERROR 10.2.0.10
  echo ok | tee "$SCRIPT_DIR/tcp/10.2.0.10" >"$SCRIPT_DIR/tcp/192.0.2.10"
  while read -r input host port; do
    check --json "$input"
    assert_eq "check $input: the target" "0 $host:$port $host $port" \
      "$STATUS$ERR $(jq -r '"\(.target) \(.host) \(.port)"' <<<"$OUT")"
    assert_contains "check $input: connects to the port" "10:$port" "$SENT"
    assert_not_contains "check $input: login, path and query reach no program and no output" secret "$CALLS$OUT$ERR"
    check "$input"
    assert_not_contains "check $input as text: login, path and query are not printed" secret "$CALLS$OUT$ERR"
  done <<'END'
git.example.com git.example.com 443
Git.Example.COM git.example.com 443
git.example.com:8443 git.example.com 8443
git.example.com:0022 git.example.com 22
192.0.2.10 192.0.2.10 443
192.0.2.10:22 192.0.2.10 22
https://git.example.com git.example.com 443
http://git.example.com/secret git.example.com 80
HTTP://192.0.2.10 192.0.2.10 80
http://git.example.com:8080?secret git.example.com 8080
https://git.example.com:/#secret git.example.com 443
https://user:secret@git.example.com:8443/secret/b?token=secret#secret git.example.com 8443
https://secret:80@git.example.com/?next=https://x@other.example.com git.example.com 443
https://git.example.com\@other.example.com/ git.example.com 443
ssh://secret@git.example.com:22/repo git.example.com 22
END

  while IFS='|' read -r input host; do
    check --json "$input"
    check_fails "check $input" "$host"
    assert_eq "check $input: nothing is sent" "" "$SENT"
  done <<END
|$CHECK_EXPECTED
intranet|$CHECK_EXPECTED
*.example.com|$CHECK_EXPECTED
10.0.0.0/16|$CHECK_EXPECTED
10.0.0.256|$CHECK_EXPECTED
git.example.com/secret|$CHECK_EXPECTED
user:secret@git.example.com|$CHECK_EXPECTED
https://secret|$CHECK_EXPECTED
https://user:sec/ret@git.example.com/|$CHECK_EXPECTED
https://|$CHECK_EXPECTED
git.example.com secret|$CHECK_EXPECTED
10.0.0.0/a[\$(touch /tmp/x)]|$CHECK_EXPECTED
git.example.com:443:1|The port must be from 1 to 65535
git.example.com:secret|The port must be from 1 to 65535
git.example.com:0|The port must be from 1 to 65535
git.example.com:65536|The port must be from 1 to 65535
git.example.com:99999999999999999999|The port must be from 1 to 65535
git.example.com:a[\$(id)]|The port must be from 1 to 65535
127.0.0.1|The address overlaps the reserved range 127.0.0.0/8
http://169.254.1.1/secret|The address overlaps the reserved range 169.254.0.0/16
2001:db8::1|IPv6 is not supported
[2001:db8::1]:443|IPv6 is not supported
https://user:secret@[2001:db8::1]/|IPv6 is not supported
END

  STUB_ENV=(LC_ALL="$UTF8_LOCALE")
  check $'wor\xe2\x84\xaa.example.com'
  check_fails "a letter that becomes ASCII in lower case" "$CHECK_EXPECTED"
  check $'git.example.com:4\xc2\xb2'
  check_fails "a digit outside ASCII in the port" "The port must be from 1 to 65535"
  check git.example.com
  assert_eq "check works in a UTF-8 locale" 0 "$STATUS"
}

test_check_arguments() {
  local usage="Usage: fortivpn check [--profile <profile>] <name, IPv4 address, host:port or URL> [--json]"
  check_setup
  check
  check_fails "check without an address" "$usage"
  check a.example.com b.example.com
  check_fails "check with two addresses" "$usage"
  check --force a.example.com
  check_fails "check with an unknown option" "Unknown option '--force'"
  check --json -- --json
  check_fails "a value after -- is not an option" "$CHECK_EXPECTED"
  run_case usage
  assert_contains "the help names check" "check <name, IPv4 address, host:port or URL>" "$OUT"
}

# In the result tests git.example.com is the name that is asked for. The list of lab does not cover it, but that of
# list_git does
list_git() { sed -i 's/corp\.example\.com/example.com/' "$STATE/lab/applied"; }
check_git() { check --json git.example.com; }

test_check_result() {
  local start='{"target":"git.example.com:443","host":"git.example.com","port":443,"dns":'
  local servers='"servers":["10.0.0.53","10.0.0.54"]'
  local dig="dig -r -b 192.0.2.99 @10.0.0.53 +time=2 +tries=1 +noall +comments +answer -q git.example.com -t"
  check_setup
  list_git
  answer git.example.com NOERROR 10.2.0.10
  echo ok >"$SCRIPT_DIR/tcp/10.2.0.10"

  # The stub ends with code 48 and a non-zero time_connect, as the real curl does
  check_git
  assert_eq "check, through the VPN" "0 $start"'{"status":"NOERROR",'"$servers"',"addresses":["10.2.0.10"]},"tcp":{"ok":true,"address":"10.2.0.10","error":null},"path":"vpn","listed":true,"fix":null}' \
    "$STATUS $OUT$ERR"
  assert_eq "check: asks from the address of the tunnel" "$dig A"$'\n'"$dig AAAA" "$(grep ^dig <<<"$SENT")"
  assert_eq "check: one connection" 1 "$(grep -c ^curl <<<"$SENT")"
  check git.example.com
  assert_eq "check as text, through the VPN" "0 git.example.com:443
DNS of the VPN: NOERROR, 10.2.0.10
TCP through the VPN: connected to 10.2.0.10
Route now: through the VPN" "$STATUS $OUT$ERR"

  echo 10.2.0.10 >"$SCRIPT_DIR/direct"
  check_git
  assert_eq "check, an address outside the list: the path is direct" "0 true direct true add" \
    "$STATUS$ERR $(jq -r '"\(.tcp.ok) \(.path) \(.listed) \(.fix)"' <<<"$OUT")"
  check git.example.com
  assert_eq "check as text, direct: names the command that adds it" "0 git.example.com:443
DNS of the VPN: NOERROR, 10.2.0.10
TCP through the VPN: connected to 10.2.0.10
Route now: direct, not through the VPN
Add it to the list: fortivpn routes add --profile lab git.example.com" "$STATUS $OUT$ERR"

  # An address needs no DNS
  check --json 10.2.0.10:22
  assert_eq "check of an address" '0 {"target":"10.2.0.10:22","host":"10.2.0.10","port":22,"dns":{"status":null,"servers":[],"addresses":[]},"tcp":{"ok":true,"address":"10.2.0.10","error":null},"path":"direct","listed":null,"fix":"add"}' "$STATUS $OUT$ERR"
  assert_not_contains "check of an address: no DNS query" dig "$SENT"
  check 10.2.0.10:22
  assert_eq "check of an address as text" "0 10.2.0.10:22
TCP through the VPN: connected to 10.2.0.10
Route now: direct, not through the VPN
Add it to the list: fortivpn routes add --profile lab 10.2.0.10" "$STATUS $OUT$ERR"
  : >"$SCRIPT_DIR/direct"

  echo "Connection refused" >"$SCRIPT_DIR/tcp/10.2.0.10"
  check_git
  assert_eq "check, the connection is refused" "1 $start"'{"status":"NOERROR",'"$servers"',"addresses":["10.2.0.10"]},"tcp":{"ok":false,"address":"10.2.0.10","error":"Connection refused"},"path":"vpn","listed":true,"fix":null}' \
    "$STATUS $OUT$ERR"
  check git.example.com
  assert_eq "check as text, the connection is refused" \
    "1 TCP through the VPN: 10.2.0.10: Connection refused" "$STATUS $(sed -n 3p <<<"$OUT")"
  # A curl that accepts the unknown option
  echo held >"$SCRIPT_DIR/tcp/10.2.0.10"
  check_git
  assert_eq "check, curl holds the connection open: success" "0 true" "$STATUS$ERR $(jq -r .tcp.ok <<<"$OUT")"
  rm "$SCRIPT_DIR/tcp/10.2.0.10"
  check_git
  assert_eq "check, the connection times out" "1 10.2.0.10 Connection timed out" \
    "$STATUS$ERR $(jq -r '"\(.tcp.address) \(.tcp.error)"' <<<"$OUT")"
}

# What the applied list and the profile file mean for a name
test_check_list() {
  local mode host add="Add it to the list: fortivpn routes add --profile lab"
  local apply="It is in the list already, apply the list again: fortivpn routes apply --profile lab"
  check_setup
  answer git.example.com NOERROR 10.0.0.10
  answer corp.example.com NOERROR 10.2.0.10
  answer a.corp.example.com NOERROR 10.0.0.10
  answer notcorp.example.com NOERROR 10.0.0.10
  echo ok | tee "$SCRIPT_DIR/tcp/10.2.0.10" >"$SCRIPT_DIR/tcp/10.0.0.10"

  # The subnet of the list holds the address, but applications look the name up elsewhere
  check_git
  assert_eq "check, only the address is in the list" "0 vpn false add" \
    "$STATUS$ERR $(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
  check git.example.com
  assert_eq "check as text, only the address is in the list" "0 Route now: through the VPN
The applied list does not cover the name: applications do not ask the DNS of the VPN for it
$add git.example.com" "$STATUS$ERR $(tail -n 3 <<<"$OUT")"
  check --json notcorp.example.com
  assert_eq "check, a name that only ends like one of the list" "false add" "$(jq -r '"\(.listed) \(.fix)"' <<<"$OUT")"
  check --json a.corp.example.com
  assert_eq "check, a subdomain of a name of the list" "vpn true null" \
    "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
  check --json 10.0.0.10
  assert_eq "check, an address needs no DNS" "vpn null null" "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"

  # The name has got a new address, and the refresh has not come yet
  printf '%s\n' 10.2.0.10 10.0.0.10 >"$SCRIPT_DIR/direct"
  check --json corp.example.com
  assert_eq "check, a name of the list with a new address" "direct true apply" \
    "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
  check corp.example.com
  assert_eq "check as text, a name of the list with a new address" "0 Route now: direct, not through the VPN
$apply" "$STATUS$ERR $(tail -n 2 <<<"$OUT")"
  check a.corp.example.com
  assert_eq "check as text, the list does not cover the addresses of a subdomain" \
    "Route now: direct, not through the VPN"$'\n'"$add a.corp.example.com" "$(tail -n 2 <<<"$OUT")"
  check git.example.com
  assert_eq "check as text, neither the name nor the address is in the list" \
    "Route now: direct, not through the VPN"$'\n'"$add git.example.com" "$(tail -n 2 <<<"$OUT")"

  # The file is ahead of the tunnel: adding the name once more would change nothing
  sed -i 's/corp\.example\.com/other.example.com/' "$STATE/lab/applied"
  check --json corp.example.com
  assert_eq "check, the file has the name, the tunnel does not" "false apply" "$(jq -r '"\(.listed) \(.fix)"' <<<"$OUT")"
  : >"$SCRIPT_DIR/direct"
  check corp.example.com
  assert_eq "check as text, the file has the name, the tunnel has only the address" "0 Route now: through the VPN
The tunnel does not use the name yet: applications do not ask the DNS of the VPN for it
$apply" "$STATUS$ERR $(tail -n 3 <<<"$OUT")"
  check a.corp.example.com
  assert_eq "check as text, the file covers the name, the tunnel has only the address" "0 Route now: through the VPN
The applied list does not cover the name: applications do not ask the DNS of the VPN for it
$add a.corp.example.com" "$STATUS$ERR $(tail -n 3 <<<"$OUT")"
  printf '%s\n' 10.2.0.10 10.0.0.10 >"$SCRIPT_DIR/direct"

  # No list in use. A direct route belongs to another network: neither adding nor applying would change it
  for mode in "managed run-1" "legacy run-1"; do
    tunnel lab active "$mode" "split false"
    for host in corp.example.com git.example.com 10.2.0.10; do
      check --json "$host"
      assert_eq "check of $host, direct with a full tunnel, ${mode% *}: nothing to offer" "direct null null" \
        "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
      check "$host"
      assert_eq "check of $host as text, direct with a full tunnel, ${mode% *}" "Route now: direct, not through the VPN" \
        "$(tail -n 1 <<<"$OUT")"
    done
  done

  # DNS of every name goes through the VPN
  : >"$SCRIPT_DIR/direct"
  tunnel lab active "managed run-1" "split false"
  check_git
  assert_eq "check with a full tunnel" "vpn null null" "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
  tunnel lab active "legacy run-1"
  check_git
  assert_eq "check with a tunnel without the split mode" "vpn null null" \
    "$(jq -r '"\(.path) \(.listed) \(.fix)"' <<<"$OUT")"
}

# A profile file with a mistake does not prevent a check
test_check_invalid_file() {
  check_setup
  list_git
  answer git.example.com NOERROR 10.2.0.10
  echo 10.2.0.10 >"$SCRIPT_DIR/direct"
  echo 'route = 10.0.0.1/16' >>"$CONFIG"
  cli check --json git.example.com
  assert_eq "check, the profile file is invalid" " direct add" "$ERR $(jq -r '"\(.path) \(.fix)"' <<<"$OUT")"
}

test_check_dns() {
  local empty='"servers":["10.0.0.53","10.0.0.54"],"addresses":[]},"tcp":{"ok":false,"address":null,"error":"No address to connect to"},"path":null,"listed":false,"fix":null}'
  local status
  check_setup
  answer git.example.com NXDOMAIN
  check_git
  assert_eq "check, NXDOMAIN" \
    '1 {"target":"git.example.com:443","host":"git.example.com","port":443,"dns":{"status":"NXDOMAIN",'"$empty" "$STATUS $OUT$ERR"
  assert_eq "check, NXDOMAIN: both servers are asked, nothing is connected" 2 "$(wc -l <<<"$SENT")"
  check git.example.com
  assert_eq "check as text, NXDOMAIN" $'1 git.example.com:443\nDNS of the VPN: NXDOMAIN' "$STATUS $OUT$ERR"

  answer git.example.com NOERROR
  check_git
  assert_contains "check, a name without an address" '"dns":{"status":"NOERROR",'"$empty" "$OUT"
  check git.example.com
  assert_eq "check as text, a name without an address" \
    $'1 git.example.com:443\nDNS of the VPN: NOERROR, no IPv4 address' "$STATUS $OUT$ERR"
  printf '%s\n' NOERROR 2001:db8::1 >"$SCRIPT_DIR/dns/10.0.0.53/git.example.com.AAAA"
  check_git
  assert_eq "check, only an IPv6 address: a warning, code 1" "1 Warning: git.example.com also has IPv6 addresses: \
applications may use them, and then they bypass the VPN" "$STATUS $ERR"
  assert_contains "check, only an IPv6 address: it is not in the result" '"addresses":[]' "$OUT"

  # Silent servers
  rm "$SCRIPT_DIR"/dns/*/*
  check_git
  assert_contains "check, DNS is silent" '"dns":{"status":"TIMEOUT",'"$empty" "$OUT"
  assert_eq "check, DNS is silent: exits 1 after both servers" "1 10.0.0.53 10.0.0.54 " \
    "$STATUS$ERR $(grep -o '@[0-9.]*' <<<"$SENT" | tr -d @ | tr '\n' ' ')"
  check git.example.com
  assert_eq "check as text, DNS is silent" $'1 git.example.com:443\nDNS of the VPN: no answer' "$STATUS $OUT$ERR"
  printf '%s\n' NOERROR 10.2.0.10 >"$SCRIPT_DIR/dns/10.0.0.54/git.example.com.A"
  echo ok >"$SCRIPT_DIR/tcp/10.2.0.10"
  check_git
  assert_eq "check, the second DNS server answers" "0 NOERROR 10.2.0.10" \
    "$STATUS$ERR $(jq -r '"\(.dns.status) \(.dns.addresses[])"' <<<"$OUT")"
  echo SERVFAIL >"$SCRIPT_DIR/dns/10.0.0.53/git.example.com.A"
  check_git
  assert_eq "check, the first DNS server fails, the second answers" "0 NOERROR" "$STATUS$ERR $(jq -r .dns.status <<<"$OUT")"
  rm "$SCRIPT_DIR/dns/10.0.0.54/git.example.com.A"
  check_git
  assert_eq "check, one DNS server fails, the other is silent" "1 SERVFAIL" "$STATUS$ERR $(jq -r .dns.status <<<"$OUT")"

  # As openfortivpn-split: the first server with an address counts. Applications may ask the other one
  for status in NXDOMAIN NOERROR; do
    answer git.example.com "$status"
    printf '%s\n' NOERROR 10.2.0.10 >"$SCRIPT_DIR/dns/10.0.0.54/git.example.com.A"
    check_git
    assert_eq "check, $status without an address, the second DNS server has one" "0 NOERROR 10.2.0.10 vpn Warning: the \
VPN DNS server 10.0.0.53 has no IPv4 address for git.example.com, 10.0.0.54 has one: applications may not get it" \
      "$STATUS $(jq -r '"\(.dns.status) \(.dns.addresses[]) \(.path)"' <<<"$OUT") $ERR"
    echo SERVFAIL >"$SCRIPT_DIR/dns/10.0.0.54/git.example.com.A"
    check_git
    assert_eq "check, $status without an address, the second DNS server fails: the first answer counts" "1 $status" \
      "$STATUS$ERR $(jq -r .dns.status <<<"$OUT")"
  done
  printf '%s\n' NOERROR 2001:db8::1 >"$SCRIPT_DIR/dns/10.0.0.53/git.example.com.AAAA"
  check_git
  assert_contains "check, only an IPv6 address: the server that gave the answer is asked" "also has IPv6 addresses" "$ERR"

  STUB_ENV=(DNS="")
  check_git
  check_fails "check, the VPN gave no DNS server" "The VPN has no IPv4 DNS server to ask for the name"
  STUB_ENV=(DNS="2001:db8::53 10.0.0.53")
  answer git.example.com NXDOMAIN
  check_git
  assert_eq "check, an IPv6 DNS server is left out" '1 ["10.0.0.53"]' "$STATUS$ERR $(jq -c .dns.servers <<<"$OUT")"
  rm "$SCRIPT_DIR/cli/dig"
  check_git
  check_fails "check without dig" "dig is missing, install the package bind"
}

test_check_addresses() {
  check_setup
  answer git.example.com NOERROR 10.2.0.1 10.2.0.2 10.2.0.3
  echo "No route to host" >"$SCRIPT_DIR/tcp/10.2.0.1"
  echo ok | tee "$SCRIPT_DIR/tcp/10.2.0.3" >"$SCRIPT_DIR/tcp/10.2.0.2"
  check_git
  assert_eq "check, the second address connects: success" '0 {"ok":true,"address":"10.2.0.2","error":null}' \
    "$STATUS$ERR $(jq -c .tcp <<<"$OUT")"
  assert_eq "check, the second address connects: the third is not tried" 2 "$(grep -c ^curl <<<"$SENT")"
  echo 10.2.0.1 >"$SCRIPT_DIR/direct"
  check_git
  assert_eq "check, one address of three is direct: the path is direct" direct "$(jq -r .path <<<"$OUT")"

  # 127.0.0.1 as an answer is an address of this machine
  answer git.example.com NOERROR 127.0.0.1 0.0.0.0 10.2.1.1 10.2.1.2 10.2.1.3 10.2.1.4 10.2.1.5
  echo ok >"$SCRIPT_DIR/tcp/10.2.1.5"
  echo "Connection refused" >"$SCRIPT_DIR/tcp/10.2.1.4"
  check_git
  assert_eq "check, many addresses: the first four usable ones are tried" "10.2.1.1 10.2.1.2 10.2.1.3 10.2.1.4" \
    "$(grep -o 'telnet://[0-9.]*' <<<"$SENT" | cut -c10- | paste -sd' ')"
  assert_eq "check, many addresses: the last one tried is reported" '1 {"ok":false,"address":"10.2.1.4","error":"Connection refused"}' \
    "$STATUS$ERR $(jq -c .tcp <<<"$OUT")"
  assert_eq "check, many addresses: the answer is shown as it is" 7 "$(jq '.dns.addresses | length' <<<"$OUT")"

  answer git.example.com NOERROR 127.0.0.1
  check_git
  assert_eq "check, no usable address: nothing is connected, no path" "1 No address to connect to null 0" \
    "$STATUS$ERR $(jq -r '"\(.tcp.error) \(.path)"' <<<"$OUT") $(grep -c ^curl <<<"$SENT")"
}

test_check_tunnel() {
  local state
  check_setup
  answer git.example.com NOERROR 10.2.0.10
  echo ok >"$SCRIPT_DIR/tcp/10.2.0.10"

  for state in activating failed; do
    tunnel lab "$state"
    check_git
    check_fails "check while the VPN is $state" "VPN is not connected"
    assert_eq "check while the VPN is $state: nothing is sent" "" "$SENT"
  done
  # Another profile has another network, which must not learn the name
  tunnel_lab
  check --profile lab git.example.com
  assert_eq "check --profile with the connected profile" 0 "$STATUS"
  for state in work nope ""; do
    check --json --profile "$state" -- git.example.com
    check_fails "check --profile '$state' while lab is connected" "The connected profile is 'lab', not '$state'"
    assert_eq "check --profile '$state' while lab is connected: nothing is sent" "" "$SENT"
  done

  tunnel "" ""
  check 10.2.0.10
  check_fails "check without a tunnel" "VPN is not connected"
  assert_eq "check without a tunnel: nothing is sent" "" "$SENT"
  tunnel work active
  check git.example.com
  assert_eq "check with a tunnel without the split mode" 0 "$STATUS"
  rm "$SCRIPT_DIR/ppp0"
  check_git
  check_fails "check, the unit is active, ppp0 is gone" "VPN is not connected"
  assert_eq "check, the unit is active, ppp0 is gone: nothing is sent" "" "$SENT"

  echo 192.0.2.99 >"$SCRIPT_DIR/ppp0"
  echo 10.0.0.53 >"$SCRIPT_DIR/direct"
  check_git
  check_fails "check, the route of the DNS server is not through ppp0" \
    "The VPN DNS server 10.0.0.53 is not reached through ppp0, the query was not sent"
  assert_eq "check, the route of the DNS server is not through ppp0: nothing is sent" "" "$SENT"
  : >"$SCRIPT_DIR/direct"

  # ppp0 disappears in the middle: what follows is not a result
  # shellcheck disable=SC2016 # expanded by the stubs
  for state in 'rm -f "$SCRIPT_DIR/ppp0"; exit 9' 'echo 192.0.2.98 >"$SCRIPT_DIR/ppp0"'; do
    echo 192.0.2.99 >"$SCRIPT_DIR/ppp0"
    echo "$state" >"$SCRIPT_DIR/on-dig"
    check_git
    check_fails "check, ppp0 changes during the DNS query" "The VPN went down during the check"
    assert_eq "check, ppp0 changes during the DNS query: nothing more is sent" 1 "$(wc -l <<<"$SENT")"
  done
  rm "$SCRIPT_DIR/on-dig"
  echo 192.0.2.99 >"$SCRIPT_DIR/ppp0"
  # shellcheck disable=SC2016 # expanded by the stub
  echo 'rm -f "$SCRIPT_DIR/ppp0"' >"$SCRIPT_DIR/on-curl"
  check_git
  check_fails "check, ppp0 disappears before the connection" "The VPN went down during the check"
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
test_install_files
test_install_non_ascii_profile
test_install_profiles
test_install_missing_file
test_install_config_home
test_install_again
test_interrupted
test_uninstall
test_split_units
test_units_verify
test_time_limits
test_scripts_parse
test_wrapper_mode
test_routes_profile
test_routes_arguments
test_routes_list
test_routes_pending
test_routes_change
test_routes_values
test_split_command
test_routes_apply_fails
test_routes_warnings
test_routes_apply
test_routes_system_part
test_routes_signals
test_routes_lock
test_status_mode
test_usage_split
test_check_target
test_check_arguments
test_check_result
test_check_list
test_check_invalid_file
test_check_dns
test_check_addresses
test_check_tunnel

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
