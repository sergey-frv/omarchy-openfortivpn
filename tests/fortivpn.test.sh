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

test_source_guard
test_help
test_saml_redirect_id_accepts
test_saml_redirect_id_rejects

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
