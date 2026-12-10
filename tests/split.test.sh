#!/usr/bin/env bash
# shellcheck disable=SC2016 # the code in single quotes is expanded by the child bash

# Tests for the parser and the editing functions of the profile file, system/openfortivpn-profiles.sh.
# Run: bash tests/split.test.sh
# Plain bash, no framework. Every case runs in a child `bash -c` with `set -euo pipefail`, as in install.sh, that
# sources the parser and gets the profile file on stdin.
# The harness itself runs without `set -e` and counts the failures.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILES_LIB="$ROOT/system/openfortivpn-profiles.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=tests/assert.sh
source "$ROOT/tests/assert.sh"

# A UTF-8 locale in which the ranges A-Z, a-z and 0-9 of a bash regex match more than ASCII
UTF8_LOCALE=en_US.utf8
# Letters, digits and a space outside ASCII: Latin with an accent, a superscript, an Arabic-Indic digit, a
# fullwidth letter, an em space
NON_ASCII=(é ² ٣ ａ $' ')

# ────────────────────────────────────────────────────────────────────────────────
#  Running one case
# ────────────────────────────────────────────────────────────────────────────────

# run_case <body> [profile file text] [argument of the body, $1]
# Sets OUT (stdout and stderr together) and STATUS
run_case() {
  OUT="$(printf '%s' "${2:-}" | bash -c '
    set -euo pipefail
    source "$1" || exit 99
    body="$2"
    set -- "$3"
    eval "$body"
  ' split-test "$PROFILES_LIB" "$1" "${3:-}" 2>&1)"
  STATUS=$?
}

# Prints what profiles_parse found: "<name> <host> <port> <realm>" per profile, with - for an empty value,
# then the warnings and the error
DUMP_ALL='
  rc=0
  profiles_parse || rc=$?
  if ((rc == 0)); then
    for i in "${!PROFILES_NAMES[@]}"; do
      printf "%s %s %s %s\n" "${PROFILES_NAMES[i]}" "${PROFILES_HOSTS[i]}" "${PROFILES_PORTS[i]:--}" \
        "${PROFILES_REALMS[i]:--}"
    done
  fi
  for warning in "${PROFILES_WARNINGS[@]}"; do printf "warning %s\n" "$warning"; done
  ((rc == 0)) || printf "error %s\n" "$PROFILES_ERROR"
  exit "$rc"
'

# Prints what profile_settings found for the profile $1: "found=<1 or nothing> split=<value>", a line per route,
# then the warnings and the error
DUMP_ONE='
  rc=0
  profile_settings "$1" || rc=$?
  if ((rc == 0)); then
    printf "found=%s split=%s\n" "${PROFILE_LINE:+1}" "$PROFILE_SPLIT"
    for route in "${PROFILE_ROUTES[@]}"; do printf "route %s\n" "$route"; done
  fi
  for warning in "${PROFILES_WARNINGS[@]}"; do printf "warning %s\n" "$warning"; done
  ((rc == 0)) || printf "error %s\n" "$PROFILES_ERROR"
  exit "$rc"
'

# assert_file <name> <profile file text> <expected output of DUMP_ALL>
assert_file() {
  run_case "$DUMP_ALL" "$2"
  assert_eq "$1" "0 $3" "$STATUS $OUT"
}

# assert_file_error <name> <profile file text> <expected error>
assert_file_error() {
  run_case "$DUMP_ALL" "$2"
  assert_eq "$1" "1 error $3" "$STATUS $OUT"
}

# assert_settings <name> <profile> <profile file text> <expected output of DUMP_ONE>
assert_settings() {
  run_case "$DUMP_ONE" "$3" "$2"
  assert_eq "$1" "0 $4" "$STATUS $OUT"
}

# assert_settings_error <name> <profile> <profile file text> <expected error>
assert_settings_error() {
  run_case "$DUMP_ONE" "$3" "$2"
  assert_eq "$1" "1 error $4" "$STATUS $OUT"
}

# ────────────────────────────────────────────────────────────────────────────────
#  The whole file: profiles_parse
# ────────────────────────────────────────────────────────────────────────────────

WORK='work | vpn.example.com:443 |'

test_old_format() {
  assert_file "empty file: no profiles" "" ""
  assert_file "name, host, port, realm" \
    $'work | vpn.example.com:443 |\nwork-old | vpn-old.example.com:10443/staff |\nlab_2|192.0.2.1|\n' \
    $'work vpn.example.com 443 -\nwork-old vpn-old.example.com 10443 staff\nlab_2 192.0.2.1 - -'
  assert_file "comments, empty lines and whitespace" \
    $'# comment | with | bars\n\n   \n\t# indented\n \t work\t|  vpn.example.com:443  | \n' "work vpn.example.com 443 -"
  assert_file "no trailing | and no newline at the end" "work | vpn.example.com" "work vpn.example.com - -"
  assert_file "extra arguments: a warning" "work | vpn.example.com | --trusted-cert x | y" \
    $'work vpn.example.com - -\nwarning 1: extra arguments \'--trusted-cert x | y\' are ignored; the service takes only host, port and realm'
}

test_old_errors() {
  assert_file_error "bad profile name" "my work | vpn.example.com |" \
    "1: profile name 'my work' must match ^[A-Za-z0-9_-]+\$"
  assert_file_error "empty profile name" $'\n| vpn.example.com |' "2: profile name '' must match ^[A-Za-z0-9_-]+\$"
  assert_file_error "profile defined twice" "$WORK"$'\n'"$WORK" "2: profile 'work' is defined twice"
  assert_file_error "bad realm" "work | vpn.example.com/a/b |" "1: invalid realm 'a/b'"
  assert_file_error "bad port" "work | vpn.example.com:https |" "1: invalid port 'https'"
  assert_file_error "bad host" "work | vpn_example |" "1: invalid host 'vpn_example'"
  assert_file_error "name without a host" "work" "1: invalid host ''"
  run_case "$DUMP_ALL" $'a | vpn.example.com | x |\nb | |'
  assert_eq "a warning before the error is kept" \
    "1 warning 1: extra arguments 'x' are ignored; the service takes only host, port and realm"$'\n'"error 2: invalid host ''" \
    "$STATUS $OUT"
}

test_settings_in_file() {
  assert_file "split and route lines do not change the profiles" \
    "$WORK"$'\nsplit = true\nroute = corp.example.com\nroute=10.0.0.0/16\n\n# c\n  route =  192.0.2.10  \n\nold | vpn-old.example.com |\nsplit=false\n' \
    $'work vpn.example.com 443 -\nold vpn-old.example.com - -'
  assert_file "split once in each of two profiles" $'a | a.example.com |\nsplit = true\nb | b.example.com |\nsplit = true' \
    $'a a.example.com - -\nb b.example.com - -'
  assert_file "route without split" "$WORK"$'\nroute = corp.example.com' "work vpn.example.com 443 -"

  assert_file_error "split before the first profile" $'split = true\n'"$WORK" "1: 'split' before the first profile"
  assert_file_error "route before the first profile" $'# c\nroute = corp.example.com\n'"$WORK" \
    "2: 'route' before the first profile"
  assert_file_error "split twice" "$WORK"$'\nsplit = true\nsplit = true' "3: 'split' is set twice in the profile"
  assert_file_error "split takes true or false" "$WORK"$'\nsplit = yes' "2: invalid split 'yes': expected true or false"
  assert_file_error "empty split" "$WORK"$'\nsplit =' "2: invalid split '': expected true or false"
  assert_file_error "bad route" "$WORK"$'\nroute = *.example.com' \
    "2: invalid route '*.example.com': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet"
  assert_file_error "empty route" "$WORK"$'\nroute =' \
    "2: invalid route '': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet"
  assert_file_error "unknown key" "$WORK"$'\nrout = corp.example.com' "2: unknown setting 'rout': expected split or route"
  assert_file_error "keys are lowercase" "$WORK"$'\nSplit = true' "2: unknown setting 'Split': expected split or route"
  assert_file_error "a setting with a | is a profile line" "$WORK"$'\nsplit = true |' \
    "2: profile name 'split = true' must match ^[A-Za-z0-9_-]+\$"
}

test_crlf() {
  assert_file "CRLF: profiles" $'work | vpn.example.com:443 |\r\n\r\nsplit = true\r\nroute = corp.example.com\r\n' \
    "work vpn.example.com 443 -"
  assert_settings "CRLF: settings" work \
    $'work | vpn.example.com:443 |\r\n\r\nsplit = true\r\nroute = corp.example.com\r\nroute = 10.0.0.0/16\r' \
    $'found=1 split=true\nroute corp.example.com\nroute 10.0.0.0/16'
}

# ────────────────────────────────────────────────────────────────────────────────
#  One profile: profile_settings
# ────────────────────────────────────────────────────────────────────────────────

test_profile_settings() {
  local file=$'a | a.example.com |\nsplit = true\nroute = corp.example.com\nroute = 10.0.0.0/16\n\nb | b.example.com |\nroute = 192.0.2.10\nc | c.example.com |\nsplit = false\n'
  assert_settings "split = true with routes, in the order of the file" a "$file" \
    $'found=1 split=true\nroute corp.example.com\nroute 10.0.0.0/16'
  assert_settings "route without split" b "$file" $'found=1 split=\nroute 192.0.2.10'
  assert_settings "split = false" c "$file" "found=1 split=false"
  assert_settings "no section" d "$file" "found= split="
  assert_settings "empty file" a "" "found= split="
  assert_settings "a name is not a pattern" '*' "$file" "found= split="
  assert_settings "a profile without settings" work "$WORK" "found=1 split="
  run_case 'profile_settings a <<<"$1"; profile_settings none <<<"$1"
    printf "%s" "[$PROFILE_LINE] [$PROFILE_SPLIT] [${PROFILE_ROUTES[*]}]"' "" "$file"
  assert_eq "a second call forgets the first" "0 [] [] []" "$STATUS $OUT"
}

test_profile_settings_errors() {
  assert_settings_error "bad split in the section" work "$WORK"$'\nsplit = 1' \
    "2: invalid split '1': expected true or false"
  assert_settings_error "split twice in the section" work "$WORK"$'\nsplit = true\nsplit = false' \
    "3: 'split' is set twice in the profile"
  assert_settings_error "bad route in the section" work "$WORK"$'\nroute = 10.0.0.1/16' \
    "2: invalid route '10.0.0.1/16': host bits are set, the subnet is 10.0.0.0/16"

  assert_settings "errors of other sections do not matter" b \
    $'split = x\nroute = y\na | |\nsplit = 1\nsplit = 2\nroute = -\nfoo = 1\nb | b.example.com |\nsplit = true\nc | c.example.com |\nroute = z' \
    "found=1 split=true"
  assert_settings "settings after a bad profile line do not go to the profile above" a \
    $'a | a.example.com |\nsplit = true\nb b | b.example.com |\nsplit = false\nroute = 10.0.0.0/16' "found=1 split=true"
  assert_settings "settings after a profile line without a name do not go to the profile above" a \
    $'a | a.example.com |\n| b.example.com |\nroute = 10.0.0.0/16' "found=1 split="
  assert_settings "a bad host in its own profile line does not matter" a $'a | ? |\nsplit = true' "found=1 split=true"

  assert_settings "an unknown line in the section: a warning" a \
    $'a | a.example.com |\nsplit = true\nrout = 10.0.0.0/16\njunk\nb | b.example.com |\njunk' \
    $'found=1 split=true\nwarning 3: \'rout = 10.0.0.0/16\' is ignored: expected split = … or route = …\nwarning 4: \'junk\' is ignored: expected split = … or route = …'

  assert_settings "a repeated profile line without settings" a \
    $'a | a.example.com |\nsplit = true\na | a.example.com |\n' "found=1 split=true"
  assert_settings_error "settings under a repeated profile line" a \
    $'a | a.example.com |\nsplit = true\nb | b.example.com |\na | a.example.com |\nroute = 10.0.0.0/16' \
    "5: profile 'a' is defined twice"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Values: check_route
# ────────────────────────────────────────────────────────────────────────────────

CHECK_ROUTE='if check_route "$1"; then printf "%s" "$ROUTE_KIND"; else printf "%s" "$ROUTE_ERROR"; exit 1; fi'

# assert_route <value> <expected kind>
assert_route() {
  run_case "$CHECK_ROUTE" "" "$1"
  assert_eq "route '$1': $2" "0 $2" "$STATUS $OUT"
}

# assert_not_route <value> [expected reason; none: not a name, an address or a subnet]
assert_not_route() {
  local reason="${2:-expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet}"
  run_case "$CHECK_ROUTE" "" "$1"
  assert_eq "route $(printf '%q' "${1:0:80}"): rejected" "1 invalid route '$1': $reason" "$STATUS $OUT"
}

test_route_names() {
  local label63 value name253
  label63="$(printf 'a%.0s' {1..63})"
  name253="$label63.$label63.$label63.${label63:2}"
  for value in example.com corp.example.com a.b x-1.example.com 1.example.com 10.0.0.x 3com.example xn--e1afmkfd.xn--p1ai \
    host.local a--b.example.c0m "$label63.example.com" "$name253"; do
    assert_route "$value" name
  done
  for value in example Corp.example.com corp.example.COM '*.example.com' corp.example.com. .example.com \
    corp..example.com -x.example.com x-.example.com corp.example.-com corp.example.com- corp_1.example.com \
    corp.example.123 corp.example.com:443 https://corp.example.com 'corp.example.com evil' \
    corp.example.com/24 "a$label63.example.com" "a$name253" 2001:db8::1; do
    assert_not_route "$value"
  done
}

test_route_addresses() {
  local value
  for value in 10.0.0.0 192.0.2.10 1.2.3.4 126.255.255.255 128.0.0.1 169.253.255.255 169.255.0.0 223.255.255.255; do
    assert_route "$value" address
  done
  for value in 10.0.0.256 10.0.0.999 10.0.0 10.0.0.0.0 10.0.0. 08.0.0.1 10.0.0.08 10.0.0.00 010.0.0.1 10.0.0.-1 \
    10.0.0.+1 0x0a.0.0.1 10.0.0.1234 167772161; do
    assert_not_route "$value"
  done
}

test_route_subnets() {
  local value
  for value in 10.0.0.0/8 10.0.0.0/16 192.0.2.0/24 192.0.2.10/32 192.0.2.128/25 192.0.2.2/31 128.0.0.0/8 \
    223.255.255.0/24 169.253.0.0/16 168.0.0.0/8 170.0.0.0/8; do
    assert_route "$value" subnet
  done

  assert_not_route 0.0.0.0/0 "the prefix must be from /8 to /32"
  assert_not_route 10.0.0.0/7 "the prefix must be from /8 to /32"
  assert_not_route 10.0.0.0/33 "the prefix must be from /8 to /32"
  assert_not_route 10.0.0.0/99 "the prefix must be from /8 to /32"
  for value in 10.0.0.0/ 10.0.0.0/08 10.0.0.0/016 10.0.0.0/-8 10.0.0.0/+8 10.0.0.0/a 10.0.0.0/255.0.0.0 10.0.0.0/8/8 \
    '10.0.0.0/ 8' 10.0/16 10.0.0.256/32 10.0.0.0/18446744073709551624; do
    assert_not_route "$value"
  done

  assert_not_route 10.0.0.1/8 "host bits are set, the subnet is 10.0.0.0/8"
  assert_not_route 10.0.1.0/16 "host bits are set, the subnet is 10.0.0.0/16"
  assert_not_route 192.0.2.11/31 "host bits are set, the subnet is 192.0.2.10/31"
}

test_route_reserved() {
  local value range
  while read -r value range; do
    assert_not_route "$value" "overlaps the reserved range $range"
  done <<'END'
0.0.0.0 0.0.0.0/8
0.0.0.0/8 0.0.0.0/8
0.1.2.3 0.0.0.0/8
127.0.0.1 127.0.0.0/8
127.0.0.0/8 127.0.0.0/8
127.255.255.255/32 127.0.0.0/8
169.254.0.0 169.254.0.0/16
169.254.169.254 169.254.0.0/16
169.254.0.0/16 169.254.0.0/16
169.254.128.0/17 169.254.0.0/16
169.254.0.0/15 169.254.0.0/16
169.0.0.0/8 169.254.0.0/16
224.0.0.0 224.0.0.0/3
224.0.0.0/8 224.0.0.0/3
239.255.255.250 224.0.0.0/3
240.0.0.0/8 224.0.0.0/3
255.255.255.255 224.0.0.0/3
END
}

# ────────────────────────────────────────────────────────────────────────────────
#  Hostile input
# ────────────────────────────────────────────────────────────────────────────────

# bash evaluates array subscripts inside (( )), a command substitution in them included: a value must not get there
# before the regex has passed it whole
test_route_commands() {
  local proof="$TMP/executed" inject value
  for inject in 'a[$(touch PROOF)]' '$(touch PROOF)' '`touch PROOF`' 'PATH[$(touch PROOF)]' '8+a[$(touch PROOF)]'; do
    inject="${inject//PROOF/$proof}"
    for value in "$inject.0.0.1" "10.$inject.0.1" "10.0.0.$inject" "10.0.0.0/$inject" "$inject.example.com" "$inject"; do
      assert_not_route "$value"
      run_case "$DUMP_ALL" "$WORK"$'\nroute = '"$value"
      assert_eq "file with the route '$value': rejected" 1 "$STATUS"
      run_case "$DUMP_ONE" "$WORK"$'\nsplit = '"$value" work
      assert_eq "file with the split '$value': rejected" 1 "$STATUS"
    done
    run_case "$DUMP_ALL" "$inject | $inject:$inject/$inject | $inject"
    assert_eq "file with the profile '$inject': rejected" 1 "$STATUS"
    run_case "$DUMP_ALL" "work | vpn.example.com:$inject |"
    assert_eq "file with the port '$inject': rejected" 1 "$STATUS"
  done
  if [[ -e "$proof" ]]; then
    fail "no command from the file is executed" "$proof exists"
  else
    pass "no command from the file is executed"
  fi
}

test_route_hostile() {
  local value
  for value in - -- -n --help '-10.0.0.1' '-x.example.com' $'10.0.0.1\n10.0.0.2' $'10.0.0.1\n' $'a.example.com\nb' \
    $'\e[31m.example.com' '10.0.0.0;id' "10.0.0.1 '" '~' '*' '10.0.0.*'; do
    assert_not_route "$value"
  done
}

test_file_hostile() {
  run_case "$DUMP_ALL" "$WORK"$'\nroute = \e]0;title\a.example.com'
  assert_eq "control characters in an error are replaced" \
    "1 error 2: invalid route '?]0;title?.example.com': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet" \
    "$STATUS $OUT"

  # 64 KiB, the most the root script reads, on one line
  run_case 'printf -v long "%065536d" 0
    for value in "${long//0/a}" "${long//0/a.}" "10.0.0.$long" "10.0.0.0/$long"; do
      ! check_route "$value" || printf "accepted %s\n" "${value:0:20}"
    done'
  assert_eq "a very long value: rejected" "0 " "$STATUS $OUT"

  # The root script reads the file while it holds its lock: a line of whitespace must not keep it busy
  local space
  printf -v space '%30000s' ""
  run_case "$DUMP_ONE" "work$space| vpn.example.com |"$'\n'"${space}split$space=${space}true$space" work
  assert_eq "long whitespace is dropped" "0 found=1 split=true" "$STATUS $OUT"
  run_case 'profile_settings work; ((SECONDS < 3)) && echo fast' \
    "work |"$'\n'"split = ${space}true$space" work
  assert_eq "long whitespace takes no time" fast "$OUT"
}

test_non_ascii() {
  local char value
  # Without this the cases below would pass in any locale
  run_case "LC_ALL=$UTF8_LOCALE"'; [[ "é²" =~ ^[a-z][0-9]$ ]] && echo wide'
  assert_eq "the locale $UTF8_LOCALE is installed, and its ranges a-z and 0-9 match é and ²" wide "$OUT"

  for char in "${NON_ASCII[@]}"; do
    for value in "a$char.example.com" "10.0.0.$char" "10.0.0.0/1$char" "corp.example.com$char"; do
      run_case "LC_ALL=$UTF8_LOCALE; $CHECK_ROUTE" "" "$value"
      assert_eq "route '$value' in $UTF8_LOCALE: rejected" 1 "$STATUS"
      run_case "LC_ALL=$UTF8_LOCALE; $DUMP_ALL" "$WORK"$'\nroute = '"$value"
      assert_eq "file with the route '$value' in $UTF8_LOCALE: rejected, the value is shown" \
        "1 error 2: invalid route '$value': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet" \
        "$STATUS $OUT"
    done
    run_case "LC_ALL=$UTF8_LOCALE; $DUMP_ALL" "$WORK"$'\nsplit = true'"$char"
    assert_eq "file with 'split = true$char' in $UTF8_LOCALE: rejected" 1 "$STATUS"
  done

  run_case "LC_ALL=$UTF8_LOCALE; $DUMP_ONE" "# caf"$'\xe9\n'"$WORK"$'\n# комментарий\nsplit = true' work
  assert_eq "comments in any encoding" "0 found=1 split=true" "$STATUS $OUT"
  run_case "LC_ALL=$UTF8_LOCALE"'; profiles_parse; profile_settings work; check_route a.example.com
    [[ $LC_ALL == '"$UTF8_LOCALE"' && é =~ ^.$ ]] && echo kept'
  assert_eq "the locale of the caller is kept" kept "$OUT"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Editing the file
# ────────────────────────────────────────────────────────────────────────────────

# The file sits alone in its directory, so a leftover temporary file is seen
EDIT_DIR="$TMP/edit"
EDIT_FILE="$EDIT_DIR/profiles.conf"

# run_edit <profile file text> <body>: runs the body, in which $1 is the file and `edit <function> <arguments>` calls
# a function and prints "changed=<PROFILES_CHANGED>", or the error and exits with 1.
# Sets OUT, STATUS and TEXT, the file afterwards with a final x that keeps the newlines at its end
run_edit() {
  rm -rf "$EDIT_DIR"
  mkdir "$EDIT_DIR"
  printf '%s' "$1" >"$EDIT_FILE"
  run_edit_again "$2"
}

# run_edit_again <body>: the same for the file as it is
run_edit_again() {
  run_case '
    edit() {
      "$@" || { printf "error %s\n" "$PROFILES_ERROR"; exit 1; }
      printf "changed=%s\n" "$PROFILES_CHANGED"
    }
    '"$1" "" "$EDIT_FILE"
  TEXT="$(cat "$EDIT_FILE" && printf x)"
}

# assert_edit <name> <text before> <body> <text after>: the file is changed
assert_edit() {
  run_edit "$2" "$3"
  assert_eq "$1" "0 changed=1 $4x" "$STATUS $OUT $TEXT"
  assert_eq "$1: no temporary file is left" profiles.conf "$(ls -A "$EDIT_DIR")"
}

# assert_same <name> <text> <body>: success, the file is not written
assert_same() {
  local inode
  run_edit "$2" 'stat -c %i "$1"; '"$3"
  inode="$(stat -c %i "$EDIT_FILE")"
  assert_eq "$1" "0 $inode"$'\n'"changed= $2x" "$STATUS $OUT $TEXT"
}

# assert_edit_error <name> <text> <body> <expected error>: the file is kept
assert_edit_error() {
  run_edit "$2" "$3"
  assert_eq "$1" "1 error $4" "$STATUS $OUT"
  assert_eq "$1: the file is kept" "$2x" "$TEXT"
  assert_eq "$1: no temporary file is left" profiles.conf "$(ls -A "$EDIT_DIR")"
}

# Two profiles with comments, empty lines and uneven whitespace
EDITED='# My profiles

work | vpn.example.com:443 |
  split=true
# the office
route = 10.0.0.0/16
	route =  corp.example.com

# the old one
work-old|vpn-old.example.com:10443/staff|
route = 10.0.0.0/16
# the end
'

test_edit_add() {
  assert_edit "add a route: after the last setting of the profile" "$EDITED" \
    'edit profiles_add_route "$1" work 192.0.2.10' \
    "${EDITED/$'corp.example.com\n'/$'corp.example.com\nroute = 192.0.2.10\n'}"
  assert_edit "add a route to the last profile" "$EDITED" 'edit profiles_add_route "$1" work-old a.example.com' \
    "${EDITED/$'\n# the end'/$'\nroute = a.example.com\n# the end'}"
  assert_edit "add the first route: after split" $'work | a |\n\nsplit = true\n\nlab | b |\n' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' \
    $'work | a |\n\nsplit = true\nroute = 10.0.0.0/8\n\nlab | b |\n'
  assert_edit "add the first route: after split that stands below the routes" \
    $'work | a |\nroute = 10.0.0.0/8\nsplit = true\n' 'edit profiles_add_route "$1" work a.example.com' \
    $'work | a |\nroute = 10.0.0.0/8\nsplit = true\nroute = a.example.com\n'
  assert_edit "add a route to a profile without settings" $'work | a |\n# note\nlab | b |\n' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' $'work | a |\nroute = 10.0.0.0/8\n# note\nlab | b |\n'
  assert_edit "add a route to a file without a newline at the end" 'work | a |' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' $'work | a |\nroute = 10.0.0.0/8'
  assert_edit "add a route to a file with CRLF" $'work | a |\r\nsplit = true\r\n' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' $'work | a |\r\nsplit = true\r\nroute = 10.0.0.0/8\r\n'
  assert_edit "add a route: an error in another section does not matter" \
    $'lab | b |\nsplit = maybe\nwork | a |\nbad name | c |\nroute = x\n' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' \
    $'lab | b |\nsplit = maybe\nwork | a |\nroute = 10.0.0.0/8\nbad name | c |\nroute = x\n'
  assert_same "add a route the profile has: nothing to change" "$EDITED" \
    'edit profiles_add_route "$1" work corp.example.com'
}

test_edit_remove() {
  assert_edit "remove a route: only from this profile" "$EDITED" 'edit profiles_remove_route "$1" work 10.0.0.0/16' \
    "${EDITED/$'office\nroute = 10.0.0.0/16\n'/$'office\n'}"
  assert_edit "remove a route from the last profile" "$EDITED" \
    'edit profiles_remove_route "$1" work-old 10.0.0.0/16' "${EDITED/$'|\nroute = 10.0.0.0/16\n'/$'|\n'}"
  assert_edit "remove a route that is listed twice: both lines" \
    $'work | a |\nroute = 10.0.0.0/8\nroute = a.example.com\nroute=10.0.0.0/8\n' \
    'edit profiles_remove_route "$1" work 10.0.0.0/8' $'work | a |\nroute = a.example.com\n'
  assert_edit "remove the last line of a file without a newline at the end" $'work | a |\nroute = 10.0.0.0/8' \
    'edit profiles_remove_route "$1" work 10.0.0.0/8' 'work | a |'
  assert_edit_error "remove a route the profile does not have" "$EDITED" \
    'edit profiles_remove_route "$1" work-old corp.example.com' \
    "'corp.example.com' is not in the routes of the profile 'work-old'"
  assert_edit_error "remove a part of a route" "$EDITED" 'edit profiles_remove_route "$1" work example.com' \
    "'example.com' is not in the routes of the profile 'work'"
  assert_edit_error "remove a pattern" "$EDITED" 'edit profiles_remove_route "$1" work "*"' \
    "'*' is not in the routes of the profile 'work'"
}

test_edit_split() {
  assert_edit "split on: after the profile line" $'work | a |\n# note\nroute = 10.0.0.0/8\nlab | b |\n' \
    'edit profiles_set_split "$1" work true' \
    $'work | a |\nsplit = true\n# note\nroute = 10.0.0.0/8\nlab | b |\n'
  assert_edit "split off: the line keeps its form" "$EDITED" 'edit profiles_set_split "$1" work false' \
    "${EDITED/split=true/split=false}"
  assert_edit "split on in a file with CRLF" $'work | a |\r\nsplit = false\r\n' \
    'edit profiles_set_split "$1" work true' $'work | a |\r\nsplit = true\r\n'
  assert_edit "split off without a split line" $'work | a |\r\n' \
    'edit profiles_set_split "$1" work false' $'work | a |\r\nsplit = false\r\n'
  assert_same "split on when it is on: nothing to change" "$EDITED" 'edit profiles_set_split "$1" work true'
  assert_edit_error "split with another value" "$EDITED" 'edit profiles_set_split "$1" work yes' \
    "invalid split 'yes': expected true or false"
}

test_edit_bytes() {
  local bytes="" code
  for ((code = 1; code < 256; code++)); do
    ((code == 10)) || printf -v bytes '%s\\x%02x' "$bytes" "$code"
  done
  printf -v bytes '%b' "$bytes"
  local LC_ALL=C
  assert_edit "every byte of a comment is kept" $'work | a |\n# '"$bytes"$'\n\n\n' \
    "LC_ALL=$UTF8_LOCALE"'; edit profiles_add_route "$1" work 10.0.0.0/8' \
    $'work | a |\nroute = 10.0.0.0/8\n# '"$bytes"$'\n\n\n'

  # bash drops NUL bytes when it reads a file
  rm -rf "$EDIT_DIR"
  mkdir "$EDIT_DIR"
  printf 'work | a |\n# \0 x\n' >"$EDIT_FILE"
  cp "$EDIT_FILE" "$TMP/nul"
  run_case 'profiles_add_route "$1" work 10.0.0.0/8 || printf "%s" "$PROFILES_ERROR"' "" "$EDIT_FILE"
  assert_eq "a file with a NUL byte: rejected" "$EDIT_FILE holds a NUL byte" "$OUT"
  assert_eq "a file with a NUL byte: kept" 0 "$(cmp "$EDIT_FILE" "$TMP/nul" >/dev/null; echo $?)"
}

test_edit_attributes() {
  local mode
  for mode in 600 644 660; do
    run_edit "$EDITED" "chmod $mode"' "$1"; umask 077; edit profiles_add_route "$1" work 192.0.2.10
      edit profiles_restore "$1"; stat -c %a "$1"'
    assert_eq "mode $mode is kept by a change and by its undo" "0 changed=1"$'\nchanged=\n'"$mode" "$STATUS $OUT"
  done
}

test_edit_symlink() {
  rm -rf "$EDIT_DIR" "$TMP/dotfiles"
  mkdir "$EDIT_DIR" "$TMP/dotfiles"
  printf 'work | a |\n' >"$TMP/dotfiles/real.conf"
  ln -s ../dotfiles/real.conf "$EDIT_FILE"
  run_edit_again 'edit profiles_set_split "$1" work true'
  assert_eq "a symlink: its target is changed" $'0 changed=1 work | a |\nsplit = true\nx' "$STATUS $OUT $TEXT"
  assert_eq "a symlink stays" ../dotfiles/real.conf "$(readlink "$EDIT_FILE")"
  run_edit_again 'profiles_set_split "$1" work false; edit profiles_restore "$1"'
  assert_eq "a symlink: the undo changes its target" $'0 changed= work | a |\nsplit = true\nx' "$STATUS $OUT $TEXT"
  assert_eq "a symlink stays after the undo" ../dotfiles/real.conf "$(readlink "$EDIT_FILE")"
  assert_eq "a symlink: no temporary file is left" "profiles.conf real.conf" \
    "$(ls -A "$EDIT_DIR") $(ls -A "$TMP/dotfiles")"

  rm "$TMP/dotfiles/real.conf"
  run_case 'profiles_set_split "$1" work true || printf "%s" "$PROFILES_ERROR"' "" "$EDIT_FILE"
  assert_eq "a symlink to nothing: an error" "$EDIT_FILE: no such file" "$OUT"
}

test_edit_errors() {
  assert_edit_error "no such profile" "$EDITED" 'edit profiles_add_route "$1" lab 10.0.0.0/8' \
    "no profile 'lab' in $EDIT_FILE"
  assert_edit_error "an empty file" "" 'edit profiles_set_split "$1" work true' "no profile 'work' in $EDIT_FILE"
  assert_edit_error "an invalid route" "$EDITED" 'edit profiles_add_route "$1" work 10.0.0.1/8' \
    "$(run_case 'check_route "$1" || printf "%s" "$ROUTE_ERROR"' "" 10.0.0.1/8; printf '%s' "$OUT")"
  run_edit "$EDITED" 'edit profiles_add_route "$1" work $'"'10.0.0.0/8\nroute = a.example.com'"
  assert_eq "a route with a newline: rejected" "1 ${EDITED}x" "$STATUS $TEXT"
  assert_edit_error "an error in the section" $'work | a |\nsplit = maybe\n' \
    'edit profiles_add_route "$1" work 10.0.0.0/8' "$EDIT_FILE:2: invalid split 'maybe': expected true or false"

  assert_edit_error "a read-only file" "$EDITED" 'chmod 444 "$1"; edit profiles_set_split "$1" work false' \
    "cannot write $EDIT_FILE: it is read-only"
  assert_edit_error "an unreadable file" "$EDITED" '
    chmod 200 "$1"; trap "chmod 600 \"$1\"" EXIT; edit profiles_set_split "$1" work false' \
    "$EDIT_FILE cannot be read"
  assert_edit_error "a read-only directory" "$EDITED" '
    chmod 555 "${1%/*}"; trap "chmod 755 \"${1%/*}\"" EXIT; edit profiles_set_split "$1" work false' \
    "cannot write $EDIT_FILE: Permission denied"

  rm "$EDIT_FILE"
  run_case 'profiles_set_split "$1" work true || printf "%s" "$PROFILES_ERROR"' "" "$EDIT_FILE"
  assert_eq "no file: an error" "$EDIT_FILE: no such file" "$OUT"
  mkfifo "$EDIT_FILE"
  run_case 'profiles_set_split "$1" work true || printf "%s" "$PROFILES_ERROR"' "" "$EDIT_FILE"
  assert_eq "a FIFO: an error, no waiting" "$EDIT_FILE: not a regular file" "$OUT"
}

test_edit_failures() {
  local long command
  # The limit of 1 KiB for a file breaks the write in the middle, as a full disk does
  printf -v long '%2000s' ""
  long="$EDITED#${long// /x}"$'\n'
  assert_edit_error "the write fails in the middle" "$long" '
    trap "" XFSZ; ulimit -f 1; edit profiles_set_split "$1" work false' \
    "cannot write $EDIT_FILE: File too large"
  for command in mktemp cp sync mv; do
    assert_edit_error "$command fails" "$EDITED" "$command"'() { echo "'"$command"': No space left on device" >&2; return 1; }
      edit profiles_set_split "$1" work false' "cannot write $EDIT_FILE: No space left on device"
  done
  for command in cp sync mv; do
    run_edit "$EDITED" "$command"'() { kill -KILL $$ $BASHPID; }; edit profiles_set_split "$1" work false'
    assert_eq "killed at $command: the file is kept" "137 ${EDITED}x" "$STATUS $TEXT"
  done
  run_edit "$EDITED" 'trap "" INT TERM HUP
    sync() { kill -INT $$ $BASHPID; kill -TERM $$ $BASHPID; kill -HUP $$ $BASHPID; command sync "$@"; }
    edit profiles_set_split "$1" work false'
  assert_eq "signals the caller ignores do not break the change" \
    "0 changed=1 ${EDITED/split=true/split=false}x" "$STATUS $OUT $TEXT"

  # An editor saves the file while the change is being written
  run_edit "$EDITED" 'sync() { printf "lab | b |\n" >"$FILE"; }; FILE="$1"; edit profiles_set_split "$1" work false'
  assert_eq "the file is changed by an editor meanwhile: an error, the text of the editor is kept" \
    "1 error $EDIT_FILE was changed by another program and is left as it is lab | b |"$'\nx' "$STATUS $OUT $TEXT"
  assert_eq "the file is changed by an editor meanwhile: no temporary file is left" profiles.conf \
    "$(ls -A "$EDIT_DIR")"
}

test_edit_restore() {
  local change
  for change in 'profiles_add_route "$1" work 192.0.2.10' 'profiles_remove_route "$1" work 10.0.0.0/16' \
    'profiles_set_split "$1" work false'; do
    run_edit "$EDITED" "$change"'; ! cmp -s "$1" <(printf "%s" "$PROFILES_BEFORE"); edit profiles_restore "$1"'
    assert_eq "undo of $change" "0 changed= ${EDITED}x" "$STATUS $OUT $TEXT"
    assert_eq "undo of $change: no temporary file is left" profiles.conf "$(ls -A "$EDIT_DIR")"
  done

  run_edit "$EDITED" 'profiles_set_split "$1" work false; printf "# mine\n" >>"$1"; edit profiles_restore "$1"'
  assert_eq "undo after another change: the file is left" \
    "1 error $EDIT_FILE was changed by another program and is left as it is ${EDITED/split=true/split=false}# mine"$'\nx' \
    "$STATUS $OUT $TEXT"
  run_edit "$EDITED" 'profiles_set_split "$1" work false; mv "$1" "$1.old"; profiles_restore "$1" || echo "$PROFILES_ERROR"
    ls -A "${1%/*}"; mv "$1.old" "$1"'
  assert_eq "undo after the file is gone: it is not created" \
    "cannot write $EDIT_FILE: No such file or directory"$'\nprofiles.conf.old' "$OUT"
  run_edit "$EDITED" 'profiles_set_split "$1" work false; mv() { echo "mv: Input/output error" >&2; return 1; }
    edit profiles_restore "$1"'
  assert_eq "undo fails: the changed file stays whole" \
    "1 error cannot write $EDIT_FILE: Input/output error ${EDITED/split=true/split=false}x" "$STATUS $OUT $TEXT"

  assert_same "undo of a change that changed nothing" "$EDITED" \
    'profiles_set_split "$1" work true; edit profiles_restore "$1"'
  run_edit "$EDITED" 'profiles_set_split "$1" work false; profiles_set_split "$1" lab false || edit profiles_restore "$1"'
  assert_eq "undo of a change that failed: the change before it stays" \
    "0 changed= ${EDITED/split=true/split=false}x" "$STATUS $OUT $TEXT"
}

# ────────────────────────────────────────────────────────────────────────────────

test_old_format
test_old_errors
test_settings_in_file
test_crlf
test_profile_settings
test_profile_settings_errors
test_route_names
test_route_addresses
test_route_subnets
test_route_reserved
test_route_commands
test_route_hostile
test_file_hostile
test_non_ascii
test_edit_add
test_edit_remove
test_edit_split
test_edit_bytes
test_edit_attributes
test_edit_symlink
test_edit_errors
test_edit_failures
test_edit_restore

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
