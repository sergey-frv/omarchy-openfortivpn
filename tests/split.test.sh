#!/usr/bin/env bash
# shellcheck disable=SC2016 # the code in single quotes is expanded by the child bash

# Tests for the parser and the editing functions of the profile file, system/openfortivpn-profiles.sh, and for the
# root script system/openfortivpn-split.
# Run: bash tests/split.test.sh
# Plain bash, no framework. Every case of the parser runs in a child `bash -c` with `set -euo pipefail`, as in
# install.sh, that sources the parser and gets the profile file on stdin. The root script runs with stubs only.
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

  assert_file "1024 route lines in each of two profiles" "$(many_routes a 1024)"$'\n'"$(many_routes b 1024)" \
    $'a vpn.example.com - -\nb vpn.example.com - -'
  assert_file_error "1025 route lines" "$(many_routes a 1025)" "1026: more than 1024 routes in the profile"
  assert_settings_error "1025 route lines: the reader of one profile refuses them too" a "$(many_routes a 1025)" \
    "1026: more than 1024 routes in the profile"
}

# many_routes <profile> <count>: a section with so many different names
many_routes() {
  local -a names
  mapfile -t names < <(seq "$2")
  printf '%s | vpn.example.com |\n' "$1"
  printf 'route = h%s.example.com\n' "${names[@]}"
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

# The root script refuses a longer file, and then no profile connects
test_edit_limits() {
  local text=$'work | a |\n# é' pad # é is two bytes, and bytes are what counts
  pad=$((65536 - $(printf '%s\nroute = 10.0.0.0/8' "$text" | wc -c)))
  printf -v pad '%*s' "$pad" ""
  text+="${pad// /x}"
  run_edit "$text" "LC_ALL=$UTF8_LOCALE"'; edit profiles_add_route "$1" work 10.0.0.0/8; wc -c <"$1"'
  assert_eq "a change up to 64 KiB" $'0 changed=1\n65536' "$STATUS $OUT"
  assert_edit_error "a change beyond 64 KiB" "${text}x" \
    "LC_ALL=$UTF8_LOCALE"'; edit profiles_add_route "$1" work 10.0.0.0/8' \
    "$EDIT_FILE would become longer than 64 KiB, the limit of the file"

  text="$(many_routes work 1023)"
  run_edit "$text" 'edit profiles_add_route "$1" work 10.0.0.0/8; edit profiles_add_route "$1" work h1.example.com
    edit profiles_add_route "$1" work 10.0.0.0/9'
  assert_eq "the 1024th route is added, the next one is not" \
    $'1 changed=1\nchanged=\nerror the profile \'work\' has 1024 routes already, the limit of a profile' "$STATUS $OUT"
  assert_eq "the next one is not added: the file is kept" "$text"$'\nroute = 10.0.0.0/8x' "$TEXT"
}

# The editor saves after the last look at the file, right before the file is replaced
test_edit_race() {
  local how name
  # In FILE the text of the editor, written into the file or moved over it
  for how in 'cat "$FILE.new" >"$FILE"; rm "$FILE.new"' 'command mv "$FILE.new" "$FILE"'; do
    name="an editor saves at the last moment, ${how%% *}"
    run_edit "$EDITED" '
      FILE="$1" SAVED=""
      mv() { [[ -n "$SAVED" ]] || { echo "lab | b |" >"$FILE.new"; '"$how"'; SAVED=1; }; command mv "$@"; }
      edit profiles_set_split "$1" work false'
    assert_eq "$name: an error, its text is kept" \
      "1 error $EDIT_FILE was changed by another program and is left as it is lab | b |"$'\nx' "$STATUS $OUT $TEXT"
    assert_eq "$name: no temporary file is left" profiles.conf "$(ls -A "$EDIT_DIR")"
    run_edit "$EDITED" '
      profiles_set_split "$1" work false
      FILE="$1" SAVED=""
      mv() { [[ -n "$SAVED" ]] || { echo "lab | b |" >"$FILE.new"; '"$how"'; SAVED=1; }; command mv "$@"; }
      edit profiles_restore "$1"'
    assert_eq "$name of an undo: an error, its text is kept" \
      "1 error $EDIT_FILE was changed by another program and is left as it is lab | b |"$'\nx' "$STATUS $OUT $TEXT"
  done

  run_edit "$EDITED" '
    FILE="$1" CALLS=0
    mv() {
      CALLS=$((CALLS + 1))
      ((CALLS < 2)) || { echo "mv: Input/output error" >&2; return 1; }
      echo "lab | b |" >"$FILE"
      command mv "$@"
    }
    edit profiles_set_split "$1" work false'
  assert_eq "the text of the editor cannot be put back: the error names the file that holds it" \
    "1 lab | b |" "$STATUS $(cat "$(sed -n "s/^error cannot write .*: the text another program saved meanwhile is in //p" <<<"$OUT")")"

  # And once more while its first text is being put back
  run_edit "$EDITED" '
    FILE="$1" CALLS=0
    mv() { CALLS=$((CALLS + 1)); echo "lab | save $CALLS |" >"$FILE"; command mv "$@"; }
    edit profiles_set_split "$1" work false'
  assert_eq "an editor saves twice at the last moment: the file has the first text" \
    $'1 lab | save 1 |\nx' "$STATUS $TEXT"
  assert_eq "an editor saves twice at the last moment: the error names the file with the second text" "lab | save 2 |" \
    "$(cat "$(sed -n "s/^error cannot write .*: the text another program saved meanwhile is in //p" <<<"$OUT")")"

  # A file system or an mv that cannot exchange two files
  run_edit "$EDITED" '
    mv() { [[ "$1" != --exchange ]] || { echo "mv: cannot exchange: Invalid argument" >&2; return 1; }; command mv "$@"; }
    edit profiles_set_split "$1" work false'
  assert_eq "files cannot be exchanged: the file is replaced" "0 changed=1 ${EDITED/split=true/split=false}x" \
    "$STATUS $OUT $TEXT"
  assert_eq "files cannot be exchanged: no temporary file is left" profiles.conf "$(ls -A "$EDIT_DIR")"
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
#  The root script: system/openfortivpn-split
# ────────────────────────────────────────────────────────────────────────────────

# The script never sees the system: its PATH holds only the stubs and links to the programs of TOOLS, and the paths
# come from the environment. The stubs keep a routing table and the DNS settings of ppp0 in files of the case.
SPLIT="$ROOT/system/openfortivpn-split"
STUBS="$TMP/stubs"
TOOLS="$TMP/tools"

RUN=0123456789abcdef0123456789abcdef # InvocationID of openfortivpn@work.service
GATEWAY=203.0.113.5
PUSHED="pushed.example.net" # the DNS suffix the gateway sent
BASE_ROUTES='10.0.0.2 dev ppp0 proto kernel scope link src 10.0.0.1
172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1 linkdown
192.0.2.0/24 dev wlan0 proto kernel scope link src 192.0.2.2 metric 600
blackhole 10.99.0.0/16 proto static
default via 192.0.2.1 dev wlan0 proto dhcp src 192.0.2.2 metric 600
default via 198.51.100.1 dev eth7 proto dhcp src 198.51.100.2 metric 700'
GATEWAY_ROUTE="$GATEWAY via 192.0.2.1 dev wlan0 proto 213"
# The routes of every split tunnel
SPLIT_ROUTES="10.0.0.53 dev ppp0 proto 213 scope link
10.0.0.54 dev ppp0 proto 213 scope link
$GATEWAY_ROUTE"
FULL_ROUTES="0.0.0.0/1 dev ppp0 proto 213 scope link
128.0.0.0/1 dev ppp0 proto 213 scope link
$GATEWAY_ROUTE"

make_stubs() {
  local tool
  mkdir -p "$STUBS" "$TOOLS"
  for tool in bash timeout head grep mv sort sleep flock mkdir rm; do
    ln -s "$(command -v "$tool")" "$TOOLS/$tool"
  done

  # Sourced by every stub: notes the programs that got the descriptor of the lock
  cat >"$STUBS/common" <<'STUB'
for fd in "/proc/$$/fd"/*; do
  [[ ! "$fd" -ef "$CASE/run/.lock" ]] || echo "${0##*/} $*" >>"$CASE/../leaks"
done
STUB

  # Sourced by the stubs of the commands that run one after another. The call number $FAIL_AT fails, all calls from
  # $FAIL_FROM on fail, $DIE_AT does its work and then fails, $TERM_AT sends SIGTERM to the script and goes on, $KILL_AT
  # does its work after a SIGKILL of the script
  cat >"$STUBS/step" <<'STUB'
source "${0%/*}/common"
calls=0
while IFS= read -r _; do calls=$((calls + 1)); done <"$CASE/calls"
calls=$((calls + 1))
printf '%s\n' "${0##*/} $*" >>"$CASE/calls"
if [[ "$calls" == "${FAIL_AT:-}" ]] || ((calls >= ${FAIL_FROM:-9999})); then
  echo "injected failure" >&2
  exit 1
fi
[[ "$calls" != "${DIE_AT:-}" ]] || trap 'exit 1' EXIT
[[ "$calls" != "${TERM_AT:-}" ]] || kill -TERM "$(<"$CASE/pid")"
[[ "$calls" != "${KILL_AT:-}" ]] || kill -KILL "$(<"$CASE/pid")"
STUB

  # The routing table is the file routes, in the format of `ip route show`. `route get … from` runs in parallel, so it
  # is no numbered call. The file addresses holds "<interface> <address>" of the physical interfaces
  cat >"$STUBS/ip" <<'STUB'
#!/bin/bash
if [[ "$*" == *" from "* ]]; then source "${0%/*}/common"; else source "${0%/*}/step"; fi
die() { echo "RTNETLINK answers: $1" >&2; exit 2; }
if [[ "$*" == "-4 -o addr show dev ppp0" ]]; then
  [[ -n "${NO_ADDRESS:-}" ]] ||
    echo '7: ppp0    inet 10.0.0.1 peer 10.0.0.2/32 scope global ppp0\       valid_lft forever preferred_lft forever'
  exit
fi
if [[ "$*" == "-4 -o addr show to "* ]]; then
  while read -r device address; do
    [[ "$address" != "$6" ]] || printf '3: %s    inet %s/24 scope global dynamic %s\\   valid_lft 1sec\n' "$device" "$6" "$device"
  done <"$CASE/addresses"
  exit
fi
[[ "$1 $2" == "-4 route" ]] || die "Invalid argument"
mapfile -t table <"$CASE/routes"
number() { local IFS=.; set -- $1; echo $(($1 << 24 | $2 << 16 | $3 << 8 | $4)); }

# split_prefix <line of the table>: sets PREFIX, its address, and LENGTH
split_prefix() {
  local type rest
  read -r type rest <<<"$1"
  [[ "$type" == [0-9]* || "$type" == default ]] || read -r type _ <<<"$rest"
  [[ "$type" != default ]] || type=0.0.0.0/0
  [[ "$type" == */* ]] || type+=/32
  PREFIX="${type%/*}" LENGTH="${type#*/}"
}

# inside <address> <prefix address> <length>
inside() { (($(number "$1") >> (32 - $3) == $(number "$2") >> (32 - $3))); }

# The longest prefix, then the first line: sets FOUND
lookup() {
  local line best=-1
  FOUND=""
  for line in "${table[@]}"; do
    [[ "$line" == [0-9d]* ]] || continue
    split_prefix "$line"
    if ((LENGTH > best)) && inside "$1" "$PREFIX" "$LENGTH"; then
      best="$LENGTH"
      FOUND="$line"
    fi
  done
}

verb="$3"
shift 3
case "$verb" in
show)
  if [[ "$1" == match || "$1" == root ]]; then
    for line in "${table[@]}"; do
      split_prefix "$line"
      if [[ "$1" == match ]]; then
        inside "$2" "$PREFIX" "$LENGTH" || continue
      else
        length="${2#*/}"
        ((LENGTH >= length)) && inside "$PREFIX" "${2%/*}" "$length" || continue
      fi
      printf '%s\n' "$line"
    done
    exit
  fi
  if [[ "$*" == "table local type local" ]]; then
    printf 'local %s dev ppp0 proto kernel scope host src 10.0.0.1 \n' 10.0.0.1
    printf 'local %s dev wlan0 proto kernel scope host src 192.0.2.2 \n' 10.9.0.10 192.0.2.2
    exit
  fi
  [[ "$*" == "" || "$*" == "proto 213" ]] || die "Invalid argument"
  for line in "${table[@]}"; do [[ "$line " != *" $*"* ]] || printf '%s\n' "$line"; done
  exit
  ;;
get)
  lookup "$1"
  [[ -n "$FOUND" ]] || die "Network is unreachable"
  hop="${FOUND#* }"
  printf '%s %s src 192.0.2.2 uid 0 \n    cache \n' "$1" "${hop%% proto *}"
  exit
  ;;
esac

if [[ "$verb" == flush ]]; then
  [[ "$*" == "proto 213" ]] || die "Invalid argument"
  for line in "${table[@]}"; do [[ "$line " == *" proto 213 "* ]] || printf '%s\n' "$line"; done >"$CASE/routes"
  exit
fi

# add, del, change <prefix> <hop> proto 213
prefix="$1"
new="$*"
[[ "$new" == *" proto 213" ]] || die "Invalid argument"
[[ "$new" == *" via "* ]] || new+=" scope link"
index=""
for i in "${!table[@]}"; do
  if [[ "${table[i]%% *}" == "$prefix" && "${table[i]}" != *" metric "* ]]; then
    [[ "$verb" == del && "${table[i]}" != "$new" ]] || index="$i"
  fi
done
case "$verb" in
add)
  [[ -z "$index" ]] || die "File exists"
  table+=("$new")
  ;;
del)
  [[ -n "$index" ]] || die "No such process"
  unset "table[index]"
  ;;
change)
  [[ -n "$index" ]] || die "No such file or directory"
  table[index]="$new"
  ;;
*) die "Invalid argument" ;;
esac
printf '%s\n' "${table[@]}" | sort >"$CASE/routes"
# The tunnel must never carry its own packets, not for a moment
lookup "$(<"$CASE/gateway")"
[[ "$FOUND" != *" dev ppp0 "* ]] || echo "$verb $prefix" >>"$CASE/loops"
STUB

  # The files domain, default-route and dns hold one value per line. Like the real one, breaks a long line and, while
  # default-route is auto, not set by anyone, derives it from the domains
  cat >"$STUBS/resolvectl" <<'STUB'
#!/bin/bash
source "${0%/*}/step"
[[ "$1" != -- ]] || shift
verb="$1"
[[ "$verb" != flush-caches || $# != 1 ]] || exit 0
[[ "$verb" =~ ^(dns|domain|default-route)$ && "$2" == ppp0 ]] || { echo "Unknown command" >&2; exit 1; }
shift 2
if (($#)); then
  [[ "$verb" != dns ]] || exit 1
  if [[ "$*" == "" ]]; then : >"$CASE/$verb"; else printf '%s\n' "$@" >"$CASE/$verb"; fi
  exit
fi
if [[ "$verb $(<"$CASE/$verb")" == "default-route auto" ]]; then
  ! grep -q '^~' "$CASE/domain" || { echo 'Link 7 (ppp0): no'; exit; }
  echo 'Link 7 (ppp0): yes'
  exit
fi
printf 'Link 7 (ppp0):'
width=14
while IFS= read -r value; do
  width=$((width + 1 + ${#value}))
  if ((width >= 80)); then printf '\n       '; width=$((8 + ${#value})); fi
  printf ' %s' "$value"
done <"$CASE/$verb"
printf '\n'
STUB

  # Answers are the files dns.d/<server>/<name>; a server without a directory is silent. $DIG_LOST: so many first
  # queries for each name get no reply. $DIG_SILENT: the name that never gets one, which takes a second
  cat >"$STUBS/dig" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
printf '%s\n' "dig $* default-route=$(<"$CASE/default-route")" >>"$CASE/digs"
for arg; do
  [[ "$arg" != @* ]] || server="${arg#@}"
  [[ "$previous" != -q ]] || name="$arg"
  previous="$arg"
done
[[ -z "${DIG_SLEEP:-}" ]] || sleep "$DIG_SLEEP"
[[ -z "${DIG_TERM:-}" ]] || { kill -TERM "$(<"$CASE/pid")"; sleep "$DIG_TERM"; }
[[ "${DIG_SILENT:-}" != "$name" ]] || { sleep 1; server=none; }
if [[ ! -d "$CASE/dns.d/$server" ]] || (($(grep -c -- " -q $name " "$CASE/digs") <= ${DIG_LOST:-0})); then
  echo ";; no servers could be reached"
  exit 9
fi
[[ ! -e "$CASE/dns.d/$server/$name" ]] || printf '%s\n' "$(<"$CASE/dns.d/$server/$name")"
STUB

  cat >"$STUBS/id" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
[[ "$*" == "-g -- alice" ]] || { echo "id: '$3': no such user" >&2; exit 1; }
echo 1234
STUB
  cat >"$STUBS/setpriv" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
printf '%s\n' "setpriv $*" >>"$CASE/setprivs"
[[ "$1 $2 $3 $4 $5" == "--reuid=alice --regid=1234 --init-groups --inh-caps=-all --" ]] || exit 127
shift 5
exec "$@"
STUB

  cat >"$STUBS/ss" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
[[ "$*" == -Htnp && -z "${SS_FAILS:-}" ]] || exit 1
printf '%s\n' "$(<"$CASE/sockets")"
STUB
  # The file units/<profile> holds the properties of the unit; without it the unit never ran
  cat >"$STUBS/systemctl" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
if [[ "$*" =~ ^"show -P MainPID openfortivpn@"(-?work)\.service$ ]]; then
  echo "${MAIN_PID-4000}"
elif [[ "$*" =~ ^"show -p ActiveState -p InvocationID openfortivpn@"([^.]+)\.service$ ]]; then
  [[ -z "${BUS_DOWN:-}" ]] || exit 1
  unit="$CASE/units/${BASH_REMATCH[1]}"
  [[ ! -e "$unit" ]] || { printf '%s\n' "$(<"$unit")"; exit; }
  printf 'ActiveState=inactive\nInvocationID=\n'
elif [[ "$1" == reset-failed ]]; then
  echo "${*:2}" >"$CASE/reset"
else
  echo "systemctl $*" >>"$CASE/calls"
  exit 1
fi
STUB
  cat >"$STUBS/pgrep" <<'STUB'
#!/bin/bash
source "${0%/*}/common"
[[ "$*" == "-P 4000 -x openfortivpn" ]] || exit 1
echo 4001
STUB
  cat >"$STUBS/sysctl" <<'STUB'
#!/bin/bash
source "${0%/*}/step"
[[ "$*" == "-qw net.ipv4.conf.ppp0.rp_filter=2" ]]
STUB
  chmod +x "$STUBS"/*
}

# new_split_case <settings of the profile work>: a managed tunnel right after the start, with nothing applied
new_split_case() {
  CASE="$(mktemp -d "$TMP/split.XXXXXX")"
  mkdir -p "$CASE/run/work" "$CASE/etc" "$CASE/units" "$CASE/dns.d/10.0.0.53" "$CASE/dns.d/10.0.0.54"
  echo "managed $RUN" >"$CASE/run/work/mode"
  set_unit work active "$RUN"
  echo "ESTAB 0 0 192.0.2.2:40000 $GATEWAY:443 users:((\"openfortivpn\",pid=4001,fd=7))" >"$CASE/sockets"
  printf 'alice\n%s\n' "$CASE/profiles.conf" >"$CASE/etc/split-source"
  printf '%s\n' "$GATEWAY 192.0.2.2" >"$CASE/run/work/gateway"
  printf '%s\n' "wlan0 192.0.2.2" "eth7 198.51.100.2" >"$CASE/addresses"
  printf '%s\n' "$GATEWAY" >"$CASE/gateway"
  with_routes >"$CASE/routes"
  printf '%s\n' 10.0.0.53 10.0.0.54 >"$CASE/dns"
  printf '%s\n' "$PUSHED" >"$CASE/domain"
  printf 'yes\n' >"$CASE/default-route"
  set_list "$1"
}

# set_unit <profile> <ActiveState> <InvocationID>
set_unit() { printf 'ActiveState=%s\nInvocationID=%s\n' "$2" "$3" >"$CASE/units/$1"; }

# set_list <settings>: the section of the profile work
set_list() {
  printf 'other | vpn.example.org |\nroute = !\n%s\n%s\n' "$WORK" "$1" >"$CASE/profiles.conf"
}

# set_answer <server> <name> <address>...
set_answer() { printf '%s\n' "${@:3}" >"$CASE/dns.d/$1/$2"; }

# run_split [VAR=value]... -- <command>...: runs the command in the environment of the case.
# Sets OUT, STATUS and, as they are afterwards, TABLE, APPLIED (the state file) and DNS ("<default-route> <domains>").
# CALLS are the calls of ip, resolvectl and sysctl, without the reads
run_split() {
  local -a vars=()
  while [[ "$1" != -- ]]; do
    vars+=("$1")
    shift
  done
  shift
  : >"$CASE/calls"
  : >"$CASE/digs"
  : >"$CASE/loops"
  OUT="$(env -i PATH="$STUBS:$TOOLS" CASE="$CASE" OPENFORTIVPN_RUN_DIR="$CASE/run" OPENFORTIVPN_ETC_DIR="$CASE/etc" \
    OPENFORTIVPN_PROFILES_LIB="$PROFILES_LIB" LC_ALL="$UTF8_LOCALE" INVOCATION_ID="$RUN" "${vars[@]}" \
    bash -c 'echo "$$" >"$CASE/pid"; exec "$@"' split-test "$@" 2>&1 </dev/null)"
  STATUS=$?
  TABLE="$(<"$CASE/routes")"
  APPLIED="$(cat "$CASE/run/work/applied" 2>/dev/null)"
  DNS="$(<"$CASE/default-route") $(paste -sd' ' "$CASE/domain")"
  CALLS="$(grep -vE '^ip -4 (route (show|get)|-o addr)|^resolvectl (dns|domain|default-route) ppp0$' "$CASE/calls")"
}

run_apply() { run_split "$@" -- "$SPLIT" apply work; }

# with_routes <routes>...: BASE_ROUTES and the given lines, as the stub of ip keeps them
with_routes() { printf '%s\n' "$BASE_ROUTES" "$@" | LC_ALL=C sort; }

# add_route <route>: a route of another program
add_route() {
  echo "$1" >>"$CASE/routes"
  LC_ALL=C sort -o "$CASE/routes" "$CASE/routes"
}

# assert_applied <name> <expected own routes> <expected DNS> [expected output]
assert_applied() {
  assert_eq "$1: succeeds" "0 ${4:-}" "$STATUS $OUT"
  assert_eq "$1: routes" "$(with_routes "$2")" "$TABLE"
  assert_eq "$1: DNS" "$3" "$DNS"
  assert_eq "$1: the tunnel never carries its own packets" "" "$(<"$CASE/loops")"
}

# assert_unchanged <name> <expected output>: the script failed, and TABLE, DNS and APPLIED are as remember left them
remember() { BEFORE="$TABLE|$DNS|$APPLIED"; }
assert_unchanged() {
  assert_eq "$1: fails" "1 $2" "$STATUS $OUT"
  assert_eq "$1: routes, DNS and state stay" "$BEFORE" "$TABLE|$DNS|$APPLIED"
}

LIST='split = true
route = corp.example.com
route = 10.1.0.0/16
route = 198.51.100.77
route = 198.51.100.78/32
route = files.example.net'
LIST_ROUTES="10.1.0.0/16 dev ppp0 proto 213 scope link
198.51.100.77 dev ppp0 proto 213 scope link
198.51.100.78 dev ppp0 proto 213 scope link
$SPLIT_ROUTES"
LIST_DNS="no ~corp.example.com ~files.example.net"
NO_ADDRESS_FILES="WARN:   files.example.net has no address: only DNS lookups for it and its subdomains use the VPN"

# The case with LIST applied: corp.example.com has two addresses, files.example.net none
new_applied_case() {
  new_split_case "$LIST"
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.2.0.11
  run_apply
}
CORP_ROUTES='10.2.0.10 dev ppp0 proto 213 scope link
10.2.0.11 dev ppp0 proto 213 scope link'

test_split_set() {
  new_applied_case
  assert_applied "split" "$LIST_ROUTES
$CORP_ROUTES" "$LIST_DNS" "$NO_ADDRESS_FILES"
  assert_eq "split: the state" 'split true
route corp.example.com
route 10.1.0.0/16
route 198.51.100.77
route 198.51.100.78/32
route files.example.net
address corp.example.com 10.2.0.10
address corp.example.com 10.2.0.11' "$APPLIED"
  assert_eq "split: the state is readable for everyone" 644 "$(stat -c %a "$CASE/run/work/applied")"
  assert_eq "split: no temporary file is left" $'applied\ngateway\nmode' "$(ls -A "$CASE/run/work")"
  assert_contains "split: the cache is flushed" "resolvectl flush-caches" "$CALLS"
  assert_eq "split: default-route, the routes to the gateway and the DNS servers, the list, the domains" \
    "default-route $GATEWAY 10.0.0.53 10.0.0.54 10.1.0.0/16 198.51.100.77 198.51.100.78 10.2.0.10 10.2.0.11 domain default-route flush-caches" \
    "$(sed -E 's/^resolvectl (-- )?([^ ]+).*/\2/; s/^ip -4 route add ([^ ]+).*/\1/' <<<"$CALLS" | paste -sd' ')"

  run_apply
  assert_applied "the same list again" "$LIST_ROUTES
$CORP_ROUTES" "$LIST_DNS" "$NO_ADDRESS_FILES"
  assert_eq "the same list again: nothing is changed and the cache stays" "" "$CALLS"

  set_list $'split = true\nroute = 10.1.0.0/16'
  run_apply
  assert_applied "a shorter list: routes and domains removed" "10.1.0.0/16 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no "
  assert_eq "a shorter list: the state" $'split true\nroute 10.1.0.0/16' "$APPLIED"

  new_split_case $'split = true'
  run_apply
  assert_applied "an empty list" "$SPLIT_ROUTES" "no "
  assert_eq "an empty list: the state" "split true" "$APPLIED"

  new_split_case $'split = true\nroute = 10.1.0.0/16\nroute = corp.example.com\nroute = 10.1.0.0/16\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  run_apply
  assert_applied "repeated lines" "10.1.0.0/16 dev ppp0 proto 213 scope link
10.2.0.10 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no ~corp.example.com"
  assert_eq "repeated lines: an address is written once" 1 "$(grep -c ^address <<<"$APPLIED")"

  # resolvectl breaks the line of the old domains at 80 characters
  local -a domains=(~{one,two,three,four,five,six}.long-name.example.com -x.example.com)
  new_split_case 'split = true'
  printf '%s\n' "${domains[@]}" >"$CASE/domain"
  run_split FAIL_AT=1 -- "$SPLIT" apply work
  assert_eq "long list of old domains: in the file" "yes ${domains[*]}" "$DNS"
  run_apply
  local flush
  flush="$(grep -n flush-caches "$CASE/calls" | cut -d: -f1)"
  new_split_case 'split = true'
  printf '%s\n' "${domains[@]}" >"$CASE/domain"
  run_apply FAIL_AT="$flush"
  assert_eq "long list of old domains: all of them come back" "1 yes ${domains[*]}" "$STATUS $DNS"
}

test_full_set() {
  local settings
  for settings in "split = false" "" $'split = false\nroute = corp.example.com\nroute = 10.1.0.0/16'; do
    new_split_case "$settings"
    run_apply
    assert_applied "full tunnel, settings '${settings//$'\n'/, }'" "$FULL_ROUTES" "yes ~."
    assert_eq "full tunnel, settings '${settings//$'\n'/, }': no names are resolved" "" "$(<"$CASE/digs")"
  done
  assert_eq "full tunnel: the state keeps the list" $'split false\nroute corp.example.com\nroute 10.1.0.0/16' "$APPLIED"

  printf 'lab | vpn.example.com |\n' >"$CASE/profiles.conf"
  run_apply
  assert_applied "no section of the profile: full tunnel" "$FULL_ROUTES" "yes ~."
  rm "${CASE:?}/profiles.conf"
  run_apply
  assert_applied "no profile file: full tunnel" "$FULL_ROUTES" "yes ~."

  new_split_case "split = false"
  sed -i 's/^default via 192.0.2.1 dev wlan0 .*/default dev wwan0 scope link/' "$CASE/routes"
  run_apply
  assert_contains "default route without a gateway address" "$GATEWAY dev wwan0 proto 213" "0 $TABLE"
  assert_eq "default route without a gateway address: succeeds" "0 " "$STATUS $OUT"

  new_split_case "split = false"
  sed -i '/^default/d' "$CASE/routes"
  echo "default dev ppp0 scope link" >>"$CASE/routes"
  run_split -- "$SPLIT" apply work
  assert_eq "no physical default route" "1 ERROR:  no route to the VPN gateway outside ppp0" \
    "$STATUS $OUT"
}

test_dns_answers() {
  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com alias.example.com. 10.2.0.10 0.0.0.0 127.0.0.1 169.254.1.1 224.0.0.1 \
    "$GATEWAY" 192.0.2.1 10.2.0.10 '10.2.0.12; reboot' '10.2.0.a[$(echo x >&2)]' 2001:db8::1 999.1.1.1 1.2.3 -h 010.0.0.1
  run_apply
  assert_eq "hostile answers: only the good address is used" \
    "0 $(with_routes "10.2.0.10 dev ppp0 proto 213 scope link" "$SPLIT_ROUTES")" "$STATUS $TABLE"
  assert_eq "hostile answers: the state" \
    $'split true\nroute corp.example.com\naddress corp.example.com 10.2.0.10' "$APPLIED"
  assert_eq "hostile answers: a warning for each address" \
    "0.0.0.0 127.0.0.1 169.254.1.1 224.0.0.1 $GATEWAY 192.0.2.1 999.1.1.1 010.0.0.1" \
    "$(sed -nE 's/^WARN:   the address (.*) of corp\.example\.com is not used$/\1/p' <<<"$OUT" | paste -sd' ')"

  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.54 corp.example.com 10.2.0.10
  run_apply
  assert_contains "no address from the first server: the second is asked" "10.2.0.10 dev ppp0" "$TABLE"
  rmdir "${CASE:?}/dns.d/10.0.0.53"
  run_apply
  assert_contains "the first server is silent: the second is asked" "10.2.0.10 dev ppp0" "$TABLE"

  # A lost packet: both servers are asked again, until the time is over
  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  run_apply DIG_LOST=2
  assert_applied "the first queries are lost: the address is found" "10.2.0.10 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no ~corp.example.com"
  assert_eq "the first queries are lost: both servers, then the first one again" "10.0.0.53 10.0.0.54 10.0.0.53" \
    "$(asked_servers)"
  run_apply DIG_LOST=2
  assert_eq "a name that has an address is asked for once: the next refresh comes soon" "0 10.0.0.53 10.0.0.54" \
    "$STATUS $(asked_servers)"
  new_split_case $'split = true\nroute = corp.example.com'
  run_apply
  assert_eq "no address is an answer, the servers are not asked again" "0 10.0.0.53 10.0.0.54" "$STATUS $(asked_servers)"
  rm -r "${CASE:?}/dns.d/10.0.0.54"
  run_apply
  assert_eq "no address, the second server is silent: no need to ask again" "0 10.0.0.53 10.0.0.54" \
    "$STATUS $(asked_servers)"

  # The addresses add up until the name leaves the list
  new_split_case $'split = true\nroute = corp.example.com'
  rmdir "${CASE:?}/dns.d/10.0.0.53"
  set_answer 10.0.0.54 corp.example.com 10.2.0.10
  run_apply
  set_answer 10.0.0.54 corp.example.com 10.2.0.11
  run_apply
  assert_applied "a new address: the old one stays" "$CORP_ROUTES
$SPLIT_ROUTES" "no ~corp.example.com"
  rm -r "${CASE:?}/dns.d/10.0.0.54"
  run_apply
  assert_applied "silent DNS: the addresses stay" "$CORP_ROUTES
$SPLIT_ROUTES" "no ~corp.example.com"
  set_list $'split = false\nroute = corp.example.com'
  run_apply
  assert_applied "full tunnel after that" "$FULL_ROUTES" "yes ~."
  set_list $'split = true\nroute = corp.example.com'
  run_apply
  assert_applied "split again, silent DNS: the addresses are back" "$CORP_ROUTES
$SPLIT_ROUTES" "no ~corp.example.com"
  set_list $'split = true\nroute = other.example.com'
  apply_silent
  set_list $'split = true\nroute = corp.example.com'
  apply_silent
  assert_applied "the name was removed meanwhile: its addresses are forgotten" "$SPLIT_ROUTES" "no ~corp.example.com" \
    "${NO_ADDRESS_FILES/files.example.net/corp.example.com}"

  # A known address that became the physical gateway
  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 192.0.2.77
  run_apply
  sed -i 's/via 192\.0\.2\.1 /via 192.0.2.77 /' "$CASE/routes"
  rm "${CASE:?}/dns.d/10.0.0.53/corp.example.com"
  run_apply
  assert_eq "a known address became the physical gateway: not used" "0 address corp.example.com 10.2.0.10" \
    "$STATUS $(grep ^address <<<"$APPLIED")"

  # 256 addresses for a name: the oldest go first
  new_split_case $'split = true\nroute = corp.example.com'
  { echo "split true"; printf 'address corp.example.com 10.3.0.%d\n' {0..255}; } >"$CASE/run/work/applied"
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.3.0.1
  run_apply
  assert_eq "257 addresses: the oldest is dropped" "0 256 0 1 1" "$STATUS $(grep -c ^address <<<"$APPLIED") $(
    grep -c ' 10\.3\.0\.0$' <<<"$APPLIED") $(grep -c ' 10\.3\.0\.1$' <<<"$APPLIED") $(
    grep -c ' 10\.2\.0\.10$' <<<"$APPLIED")"

  new_split_case $'split = true\nroute = corp.example.com'
  # shellcheck disable=SC2046 # one word per address
  set_answer 10.0.0.53 corp.example.com $(printf '10.3.%d.1 ' {0..255}) 10.4.0.1
  run_apply
  assert_eq "257 addresses in one answer: 256 are used" "0 256" "$STATUS $(grep -c ^address <<<"$APPLIED")"
}

# The servers of the DNS queries, in their order
asked_servers() { grep -o '@[^ ]*' "$CASE/digs" | tr -d @ | paste -sd' '; }

# run_apply when no DNS server replies: the script asks again for a second, not for ten
apply_silent() { run_split -- bash -c 'source "$1"; DNS_TIMEOUT=1; main apply work' split-test "$SPLIT"; }

# A query must not leave through another interface
test_dns_binding() {
  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  run_apply
  assert_contains "a query is sent from the address of ppp0" " -b 10.0.0.1 " "$(<"$CASE/digs")"
  remember
  run_apply NO_ADDRESS=1
  assert_unchanged "ppp0 without an address" "ERROR:  ppp0 has no IPv4 address"
  assert_eq "ppp0 without an address: no query" "" "$(<"$CASE/digs")"

  new_split_case $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.54 corp.example.com 10.2.0.10
  run_split -- bash -c '
    source "$1"
    eval "original_$(declare -f resolve_names)"
    resolve_names() { ip -4 route del 10.0.0.53 dev ppp0 proto 213 9>&-; original_resolve_names; }
    main apply work' split-test "$SPLIT"
  assert_eq "the route to a DNS server is lost: the other one is asked" "0 10.0.0.54" "$STATUS $(asked_servers)"
}

test_dns_servers() {
  new_split_case $'split = true\nroute = corp.example.com'
  : >"$CASE/dns"
  run_split -- true
  remember
  run_apply
  assert_unchanged "names without DNS servers" \
    "ERROR:  ppp0 has no IPv4 DNS server: the names of the list cannot be resolved"
  assert_eq "names without DNS servers: nothing was changed" "" "$CALLS"

  set_list $'split = true\nroute = 10.1.0.0/16'
  run_apply
  assert_applied "no names and no DNS servers" "10.1.0.0/16 dev ppp0 proto 213 scope link
$GATEWAY_ROUTE" "no "

  new_split_case 'split = true'
  printf '%s\n' 2001:db8::53 10.0.0.53 127.0.0.1 10.0.0.54#dns.example.com >"$CASE/dns"
  run_apply
  assert_applied "servers that are no plain IPv4 address are ignored" "10.0.0.53 dev ppp0 proto 213 scope link
$GATEWAY_ROUTE" "no "
}

# 40 names, more than are asked at once, and a DNS that does not answer in time
test_dns_parallel() {
  local names=({1..40}) started
  names=("${names[@]/%/.example.com}")
  new_split_case "split = true$(printf '\nroute = %s' "${names[@]}")"
  local name
  for name in "${names[@]}"; do set_answer 10.0.0.53 "$name" "10.2.0.${name%%.*}"; done
  started="$EPOCHREALTIME"
  run_apply DIG_SLEEP=0.5
  assert_eq "40 names: all of them are resolved" "0 40" "$STATUS $(grep -c ^address <<<"$APPLIED")"
  assert_eq "40 names: in parallel" 1 "$((${EPOCHREALTIME/./} - ${started/./} < 8000000))"

  started="$EPOCHREALTIME"
  run_split DIG_SLEEP=30 -- bash -c '
    source "$1"
    DNS_TIMEOUT=1
    main apply work' split-test "$SPLIT"
  assert_eq "slow DNS: the time is limited, the addresses stay" "0 40 1" \
    "$STATUS $(grep -c ^address <<<"$APPLIED") $((${EPOCHREALTIME/./} - ${started/./} < 8000000))"

  # The only DNS server never answers for one name, and for the others the first packet is lost
  local dead="${names[0]}"
  rm "${CASE:?}/run/work/applied"
  echo 10.0.0.53 >"$CASE/dns"
  started="$EPOCHREALTIME"
  run_split DIG_SILENT="$dead" DIG_LOST=1 -- bash -c 'source "$1"; DNS_TIMEOUT=5; main apply work' split-test "$SPLIT"
  assert_eq "40 names, one is silent: all the others are resolved" "0 39" "$STATUS $(grep -c ^address <<<"$APPLIED")"
  assert_eq "40 names, one is silent: the only warning" \
    "WARN:   $dead has no address: only DNS lookups for it and its subdomains use the VPN" "$OUT"
  assert_eq "40 names, one is silent: the time is limited" 1 "$((${EPOCHREALTIME/./} - ${started/./} < 8000000))"

  # There is time for one of two names: the second in the list gets its turn too. 20 runs: the order is random
  new_split_case $'split = true\nroute = dead.example.com\nroute = corp.example.com'
  echo 10.0.0.53 >"$CASE/dns"
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  for _ in {1..20}; do
    run_split DIG_SILENT=dead.example.com -- bash -c '
      source "$1"
      DNS_TIMEOUT=1 DNS_PARALLEL=1
      main apply work' split-test "$SPLIT"
    [[ "$APPLIED" != *$'\naddress '* ]] || break
  done
  assert_contains "no time for all names: not always the same ones lose" "address corp.example.com 10.2.0.10" "$APPLIED"
}

test_transitions() {
  # Without the route to the gateway: the interface of the connection was gone for a moment
  new_applied_case
  sed -i "/^$GATEWAY /d" "$CASE/routes"
  set_list "${LIST/true/false}"
  run_apply
  assert_applied "split to full" "$FULL_ROUTES" "yes ~."
  assert_eq "split to full: the gateway route, its check, then the halves" \
    "add $GATEWAY|get $GATEWAY|add 0.0.0.0/1|add 128.0.0.0/1" \
    "$(sed -nE 's/^ip -4 route (add|get) ([^ ]+).*/\1 \2/p' "$CASE/calls" | head -n 4 | paste -sd'|')"
  assert_eq "split to full: added before the DNS change, the rest removed after it" "add dns del" \
    "$(awk '/^ip/ {print $4} /^resolvectl/ {print "dns"}' <<<"$CALLS" | uniq | paste -sd' ')"

  set_list "$LIST"
  cp "$CASE/routes" "$CASE/full"
  run_apply
  assert_applied "full to split" "$LIST_ROUTES
$CORP_ROUTES" "$LIST_DNS" "$NO_ADDRESS_FILES"
  assert_eq "full to split: the gateway route stays" "0.0.0.0/1 128.0.0.0/1" \
    "$(awk '$4 == "del" {print $5}' <<<"$CALLS" | paste -sd' ')"
  cp "$CASE/full" "$CASE/routes"
  : >"$CASE/addresses"
  run_apply
  assert_eq "full to split, the local address is gone: the halves go before the gateway route" "0.0.0.0/1 128.0.0.0/1 $GATEWAY" \
    "$(awk '$4 == "del" {print $5}' <<<"$CALLS" | paste -sd' ')"

  # The physical gateway changed while the full tunnel was up
  new_split_case "split = false"
  run_apply
  sed -i 's/^default via 192\.0\.2\.1 /default via 192.0.2.77 /' "$CASE/routes"
  run_apply
  assert_eq "another physical gateway: one change of the gateway route" "0 ip -4 route change $GATEWAY via 192.0.2.77 dev wlan0 proto 213" \
    "$STATUS $(grep ^ip <<<"$CALLS")"
  assert_contains "another physical gateway: the new route" "$GATEWAY via 192.0.2.77 dev wlan0 proto 213" "$TABLE"
}

test_foreign_routes() {
  local route
  # <prefix of the list> <its route in the table>
  for route in "172.17.0.0/16 dev docker0 proto kernel scope link src 172.17.0.1 linkdown" \
    "192.0.2.0/24 dev wlan0 proto kernel scope link src 192.0.2.2 metric 600"; do
    new_split_case $'split = true\nroute = 10.1.0.0/16\nroute = '"${route%% *}"
    run_split -- true
    remember
    run_apply
    assert_unchanged "foreign route for a subnet of the list, ${route%% *}" \
      "ERROR:  ${route%% *} already has another route: $route"
  done
  new_split_case $'split = true\nroute = 10.99.0.0/16'
  run_split -- true
  remember
  run_apply
  assert_unchanged "foreign blackhole route" \
    "ERROR:  10.99.0.0/16 already has another route: blackhole 10.99.0.0/16 proto static"

  route="10.2.0.10 via 192.0.2.9 dev wlan0 proto static"
  new_split_case $'split = true\nroute = 10.2.0.10'
  add_route "$route"
  run_split -- true
  remember
  run_apply
  assert_unchanged "foreign route for an address of the list" "ERROR:  10.2.0.10 already has another route: $route"

  set_list $'split = true\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.2.0.11
  run_apply
  assert_applied "foreign route for an address from DNS" "$route
10.2.0.11 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no ~corp.example.com" "WARN:   10.2.0.10 of corp.example.com already has another route: $route"
  assert_eq "foreign route for an address from DNS: not in the state" "address corp.example.com 10.2.0.11" \
    "$(grep ^address <<<"$APPLIED")"

  # Two routes of one prefix: the packets follow the one with the lower metric, which the kernel lists first.
  # The stub sorts by text, and so eth7 comes before ppp0 and wlan0 after it
  new_split_case $'split = true\nroute = 10.1.0.0/16'
  add_route "10.1.0.0/16 dev eth7 metric 100"
  add_route "10.1.0.0/16 dev ppp0 metric 200"
  run_split -- true
  remember
  run_apply
  assert_unchanged "two foreign routes, the physical one is in use" \
    "ERROR:  10.1.0.0/16 already has another route: 10.1.0.0/16 dev eth7 metric 100"
  new_split_case $'split = true\nroute = 10.1.0.0/16'
  add_route "10.1.0.0/16 dev ppp0 metric 100"
  add_route "10.1.0.0/16 dev wlan0 metric 200"
  run_split -- true
  route="$TABLE"
  run_apply
  assert_eq "two foreign routes, the one through ppp0 is in use" "0 $(sort <<<"$route"$'\n'"$SPLIT_ROUTES")" \
    "$STATUS $(sort <<<"$TABLE")"

  # Already through ppp0: used, and left when the list no longer needs it
  route="10.1.0.0/16 dev ppp0 proto static scope link"
  new_split_case $'split = true\nroute = 10.1.0.0/16'
  add_route "$route"
  run_apply
  assert_applied "a route through ppp0 exists" "$route
$SPLIT_ROUTES" "no "
  set_list "split = true"
  run_apply
  assert_applied "a route through ppp0 exists: it is not removed" "$route
$SPLIT_ROUTES" "no "

  route="$GATEWAY via 192.0.2.1 dev wlan0 proto static"
  new_split_case "split = false"
  add_route "$route"
  run_apply
  assert_applied "a gateway route with the same next hop exists" "$(grep /1 <<<"$FULL_ROUTES")
$route" "yes ~."
  set_list "split = true"
  run_apply
  assert_applied "a gateway route with the same next hop exists: it is not removed" "$route
$(grep ppp0 <<<"$SPLIT_ROUTES")" "no "

  route="$GATEWAY via 192.0.2.9 dev wlan0 proto static"
  new_split_case "split = false"
  add_route "$route"
  run_apply
  assert_applied "a gateway route with another next hop exists: it is in use" "$(grep /1 <<<"$FULL_ROUTES")
$route" "yes ~."
}

# The connection to the gateway must not move to another router when the script pins its route
test_gateway_hop() {
  local hop="$GATEWAY via 192.0.2.9 dev wlan0 proto 213" route
  new_split_case "split = false"
  add_route "203.0.0.0/16 dev eth7 proto static"
  add_route "203.0.113.0/24 via 192.0.2.9 dev wlan0 proto static"
  add_route "203.0.113.0/25 dev ppp0 proto static"
  add_route "blackhole 203.0.113.4/30 proto static"
  run_apply
  assert_contains "the gateway is behind another router: its route has that next hop" $'\n'"$hop"$'\n' $'0\n'"$TABLE"$'\n'
  run_split -- "$SPLIT" refresh work
  assert_eq "the gateway is behind another router: refresh changes nothing" "0  " "$STATUS $OUT $CALLS"
  sed -i '/^203\.0\.113\.0\/24 /d' "$CASE/routes"
  run_split -- "$SPLIT" refresh work
  assert_contains "the route of that router is gone: refresh follows the next best one of the interface" \
    "$GATEWAY_ROUTE" "$STATUS $TABLE"
  : >"$CASE/addresses"
  run_split -- "$SPLIT" refresh work
  assert_contains "the local address is gone: refresh follows the next best one of all" \
    "$GATEWAY dev eth7 proto 213" "$STATUS $TABLE"

  # The default router is in no network of the computer, and the gateway is behind another one
  new_split_case "split = false"
  sed -i '/^default/d' "$CASE/routes"
  add_route "default via 198.51.100.9 dev wlan0 proto dhcp metric 600 onlink"
  add_route "203.0.113.0/24 via 192.0.2.9 dev wlan0 proto static"
  run_apply
  assert_eq "the gateway is behind another router, the default one is onlink: both have a route" \
    "0 |198.51.100.9 dev wlan0 proto 213 scope link|$hop" \
    "$STATUS $OUT|$(grep '^198.51.100.9 ' <<<"$TABLE")|$(grep "^$GATEWAY " <<<"$TABLE")"

  # Without any default route
  new_split_case "split = false"
  sed -i '/^default/d' "$CASE/routes"
  add_route "203.0.113.0/24 dev wlan0 proto kernel scope link src 203.0.113.9"
  run_apply
  assert_contains "the gateway is in the local network: its route has no router" "$GATEWAY dev wlan0 proto 213" \
    "$STATUS $TABLE"
  assert_eq "the gateway is in the local network, no default route: succeeds" "0 " "$STATUS $OUT"
}

# The connection has the address of wlan0. eth7 becomes the better way to everything else
test_second_uplink() {
  local settings name own foreign left
  # The kernel lists the default routes by metric, the stub by text
  local BASE_ROUTES="${BASE_ROUTES/198.51.100.1 dev eth7 proto dhcp src 198.51.100.2 metric 700/10.77.0.1 dev eth7 proto dhcp src 10.77.0.2 metric 100}"
  BASE_ROUTES+=$'\n''10.77.0.0/24 dev eth7 proto kernel scope link src 10.77.0.2 metric 100'
  for settings in "split = true" "split = false"; do
    name="second uplink, $settings"
    own="$SPLIT_ROUTES" left="$(grep ppp0 <<<"$SPLIT_ROUTES")"
    [[ "$settings" == *true ]] || own="$FULL_ROUTES" left="${FULL_ROUTES/$GATEWAY_ROUTE/$GATEWAY via 10.77.0.1 dev eth7 proto 213}"
    new_split_case "$settings"
    run_apply
    assert_eq "$name: the gateway stays behind wlan0" "0  $(sort <<<"$own")" "$STATUS $OUT $(grep 213 <<<"$TABLE")"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: refresh changes nothing" "0  " "$STATUS $OUT $CALLS"

    printf '%s\n' "eth7 192.0.2.2" "wlan0 192.0.2.2" >"$CASE/addresses"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: eth7 gets the same address, refresh changes nothing" "0  " "$STATUS $OUT $CALLS"
    echo "wlan0 192.0.2.2" >"$CASE/addresses"

    sed -i "/^$GATEWAY /d; /^default .* wlan0 /s/\$/ linkdown/" "$CASE/routes"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: wlan0 has no carrier" "0  $(sort <<<"$left")" "$STATUS $OUT $(grep 213 <<<"$TABLE")"
    sed -i '/^default /s/ linkdown$//' "$CASE/routes"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: the carrier is back" "0  $(sort <<<"$own")" "$STATUS $OUT $(grep 213 <<<"$TABLE" | sort)"
    sed -i '/^default .* wlan0 /d' "$CASE/routes"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: wlan0 has lost its default route, refresh changes nothing" "0  " "$STATUS $OUT $CALLS"
    echo "eth7 10.77.0.2" >"$CASE/addresses"
    run_split -- "$SPLIT" refresh work
    assert_eq "$name: the address is gone" "0  $(sort <<<"$left")" "$STATUS $OUT $(grep 213 <<<"$TABLE")"

    # A state without the local address
    new_split_case "$settings"
    echo "$GATEWAY" >"$CASE/run/work/gateway"
    run_apply
    assert_eq "$name, the local address is not known" "0  $(sort <<<"$left")" "$STATUS $OUT $(grep 213 <<<"$TABLE")"
    run_split -- "$SPLIT" down work
    assert_eq "$name, the local address is not known: down" "0  " "$STATUS $OUT $(grep 213 <<<"$TABLE")"

    # Another program has a route to the gateway, through another interface
    foreign="$GATEWAY via 10.77.0.1 dev eth7 proto static"
    new_split_case "$settings"
    add_route "$foreign"
    run_apply
    assert_eq "$name, a foreign route to the gateway: it stays the only one" "0  $foreign" \
      "$STATUS $OUT $(grep "^$GATEWAY " <<<"$TABLE")"
    run_split -- "$SPLIT" down work
    assert_eq "$name, a foreign route to the gateway: down leaves it" "0  $(with_routes "$foreign")" "$STATUS $OUT $TABLE"
    new_split_case "$settings"
    add_route "$GATEWAY dev ppp0 proto static"
    run_apply
    assert_eq "$name, a foreign route to the gateway through ppp0: fails" 1 "$STATUS"
    assert_contains "$name, a foreign route to the gateway through ppp0: the reason" \
      "ERROR:  $GATEWAY would be reached through ppp0" "$OUT"
  done
}

# A longer prefix wins over the subnet of the list
test_exceptions() {
  local bypass="WARN:   a part of 10.3.0.0/16 has another route and bypasses the VPN:"
  local route="10.3.5.0/24 via 192.0.2.9 dev wlan0 proto static"
  new_split_case $'split = true\nroute = 10.3.0.0/16\nroute = 10.3.0.0/16\nroute = 10.4.0.0/16'
  add_route "$route"
  add_route "10.0.0.0/8 dev eth7 proto static"
  add_route "10.3.6.0/24 dev ppp0 proto static"
  run_apply
  assert_applied "a foreign route inside a subnet of the list" "$route
10.0.0.0/8 dev eth7 proto static
10.3.6.0/24 dev ppp0 proto static
10.3.0.0/16 dev ppp0 proto 213 scope link
10.4.0.0/16 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no " "$bypass 10.3.5.0/24 via 192.0.2.9 dev wlan0"
  add_route "blackhole 10.3.7.0/24 proto static"
  run_apply
  assert_eq "two foreign routes inside a subnet of the list: one warning" \
    "0 $bypass 10.3.5.0/24 via 192.0.2.9 dev wlan0, blackhole 10.3.7.0/24" "$STATUS $OUT"

  # Own routes inside the subnet, the one to the gateway from the full tunnel included
  new_split_case $'split = false\nroute = corp.example.com'
  run_apply
  set_list $'split = true\nroute = corp.example.com\nroute = 10.2.0.0/16'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  run_apply
  run_apply
  assert_eq "own routes inside a subnet of the list: no warning" "0 " "$STATUS $OUT"
}

# The kernel delivers packets to an address of the computer itself before it looks at any route of the list
test_own_address() {
  new_split_case $'split = true\nroute = 10.9.0.10\nroute = 10.9.0.1\nroute = 10.0.0.1/32\nroute = corp.example.com'
  set_answer 10.0.0.53 corp.example.com 192.0.2.2
  run_apply
  assert_applied "an address of the computer in the list" "$(
    printf '%s dev ppp0 proto 213 scope link\n' 10.9.0.10 10.9.0.1 10.0.0.1 192.0.2.2)
$SPLIT_ROUTES" "no ~corp.example.com" "WARN:   10.9.0.10 is an address of this computer and does not go through the VPN
WARN:   10.0.0.1 is an address of this computer and does not go through the VPN"
}

test_gateway_in_tunnel() {
  local subnet
  for subnet in 203.0.113.0/24 "$GATEWAY"; do
    new_split_case "split = true"
    run_apply
    remember
    set_list $'split = true\nroute = '"$subnet"
    run_apply
    assert_unchanged "the list covers the VPN gateway, $subnet" \
      "ERROR:  $GATEWAY would be reached through ppp0: no route of the list may cover the VPN gateway or the gateway of the local network"
    # Without the local address the gateway has no route of its own
    : >"$CASE/addresses"
    run_apply
    assert_eq "the list covers the VPN gateway, $subnet, the local address is gone" 1 "$STATUS"
    assert_contains "the list covers the VPN gateway, $subnet, the local address is gone: the reason" \
      "ERROR:  $GATEWAY would be reached through ppp0" "$OUT"
    echo "wlan0 192.0.2.2" >"$CASE/addresses"
  done
  set_list $'split = true\nroute = 192.0.2.0/25'
  run_apply
  assert_contains "the list covers the gateway of the local network" "1 ERROR:  192.0.2.1 would be reached through ppp0" \
    "$STATUS $OUT"
  assert_eq "the list covers the gateway of the local network: everything is as before" "$BEFORE" "$TABLE|$DNS|$APPLIED"
}

test_rollback() {
  local scenario from to how n total bad command
  # Every call of ip, resolvectl and sysctl fails once, dies after its work once and is met by SIGTERM once
  for scenario in up:split up:full split:full full:split split:shorter; do
    from="${scenario%:*}" to="${scenario#*:}"
    prepare_rollback "$from" "$to"
    command=apply
    [[ "$from" != up ]] || command=up
    run_split -- true
    remember
    cp -a "$CASE" "$CASE.before"
    run_split -- "$SPLIT" "$command" work
    assert_eq "rollback, $scenario: succeeds without a failure" 0 "$STATUS"
    total="$(wc -l <"$CASE/calls")"
    bad=()
    for how in FAIL_AT DIE_AT TERM_AT; do
      for ((n = 1; n <= total; n++)); do
        rm -r "${CASE:?}"
        cp -a "$CASE.before" "$CASE"
        run_split "$how=$n" -- "$SPLIT" "$command" work
        [[ "$STATUS" == 1 && "$TABLE|$DNS|$APPLIED" == "$BEFORE" && "$OUT" == *"ERROR:  "* && ! -s "$CASE/loops" &&
          "$OUT" != *"not fully restored"* ]] || bad+=("$how=$n: $STATUS $OUT $(<"$CASE/loops")")
      done
    done
    if ((${#bad[@]} == 0 && total > 10)); then
      pass "rollback, $scenario: after a failure at each of the $total calls everything is as before"
    else
      fail "rollback, $scenario: after a failure at each of the $total calls everything is as before" "${bad[@]}"
    fi
  done
}

# prepare_rollback <state before> <state asked for>. up: prepare has run, nothing is applied
prepare_rollback() {
  local list=$'route = corp.example.com\nroute = 10.1.0.0/16'
  new_split_case $'split = true\n'"$list"
  set_answer 10.0.0.53 corp.example.com 10.2.0.10
  case "$1" in
  up)
    rm "${CASE:?}/run/work/gateway"
    set_unit work activating "$RUN"
    ;;
  split) run_apply ;;
  full)
    run_apply
    set_list $'split = false\n'"$list"
    run_apply
    ;;
  esac
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.2.0.12
  case "$2" in
  split) set_list $'split = true\n'"$list" ;;
  full) set_list $'split = false\n'"$list" ;;
  shorter) set_list $'split = true\nroute = 10.7.0.0/16\nroute = corp.example.com' ;;
  esac
}

test_rollback_details() {
  local changes total
  prepare_rollback split full
  run_split -- true
  remember
  # The last call is the check of the physical gateway
  run_apply FAIL_AT="$(failing_call split full)"
  changes="$(grep '^ip' <<<"$CALLS" | cut -d' ' -f4,5)"
  assert_eq "rollback: the routes change back in the reverse order" \
    "$(head -n "$(($(wc -l <<<"$changes") / 2))" <<<"$changes" | tac | sed 's/^add/x/; s/^del/add/; s/^x/del/')" \
    "$(tail -n "$(($(wc -l <<<"$changes") / 2))" <<<"$changes")"
  assert_unchanged "rollback of the last step" \
    "ERROR:  cannot find the route to 192.0.2.1: injected failure"

  assert_eq "rollback: the cache is flushed after the DNS settings are back" "resolvectl flush-caches" \
    "$(grep ^resolvectl <<<"$CALLS" | tail -n 1)"

  run_split -- bash -c 'source "$1"; remove_routes() { return 1; }; main apply work' split-test "$SPLIT"
  assert_unchanged "an unexpected error" "ERROR:  unexpected error, code 1"

  run_apply FAIL_FROM="$(failing_call split full)"
  assert_contains "nothing works any more: the reason and the incomplete rollback are in the last line" \
    "ERROR:  cannot find the route to 192.0.2.1: injected failure; the previous routes and DNS settings are not fully restored, reconnect the VPN" \
    "$(tail -n 1 <<<"$OUT")"

  # default-route was never set, so it would change together with the domains
  new_split_case "split = false"
  echo auto >"$CASE/default-route"
  run_apply
  assert_eq "default-route was never set: it does not follow the domains" "yes ~." "$DNS"
  total="$(wc -l <"$CASE/calls")"
  new_split_case "split = false"
  echo auto >"$CASE/default-route"
  run_apply FAIL_AT="$total"
  assert_eq "rollback: default-route is what it was before the domains changed" "1 yes $PUSHED" "$STATUS $DNS"

  # SIGTERM while the names are resolved, and the state directory that cannot be written
  prepare_rollback split shorter
  run_split -- true
  remember
  run_apply DIG_TERM=0.2
  assert_unchanged "SIGTERM while the names are resolved" "ERROR:  stopped by a signal"
  mkdir "$CASE/run/work/applied.new"
  run_apply
  assert_eq "the state cannot be written: fails" 1 "$STATUS"
  assert_contains "the state cannot be written: the reason" "ERROR:  cannot write $CASE/run/work/applied" "$OUT"
  assert_eq "the state cannot be written: everything is as before" "$BEFORE" "$TABLE|$DNS|$APPLIED"
}

# From the last check on, SIGTERM does not undo the change: mv, which writes the state, is a program without a stub
test_signal_at_the_end() {
  prepare_rollback split shorter
  rm "$TOOLS/mv"
  printf '#!/bin/bash\nkill -TERM "$(<"$CASE/pid")"\nsleep 0.1\nexec %q "$@"\n' "$(command -v mv)" >"$TOOLS/mv"
  chmod +x "$TOOLS/mv"
  run_apply
  ln -sf "$(command -v mv)" "$TOOLS/mv"
  assert_eq "SIGTERM while the state is written: succeeds" "0 " "$STATUS $OUT"
  assert_eq "SIGTERM while the state is written: the state and the routes agree" \
    "$(awk '/^(route 10|address)/ {sub("/32$", "", $NF); print $NF}' <<<"$APPLIED" | sort)" \
    "$(awk '/ proto 213 / && !/^10\.0\.0\.5[34] / {print $1}' <<<"$TABLE" | sort)"
}

# SIGKILL cannot be undone by the script itself: the next command puts everything right
test_killed() {
  local scenario n total bad command expected
  for scenario in split:full full:split split:shorter; do
    prepare_rollback "${scenario%:*}" "${scenario#*:}"
    cp -a "$CASE" "$CASE.before"
    run_apply
    total="$(wc -l <"$CASE/calls")"
    expected="$TABLE|$DNS|$APPLIED"
    bad=()
    for ((n = 1; n <= total; n++)); do
      command=apply
      ((n % 2)) || command=down
      rm -r "${CASE:?}"
      cp -a "$CASE.before" "$CASE"
      run_apply KILL_AT="$n"
      [[ "$STATUS" == 137 ]] || bad+=("KILL_AT=$n: not killed, $STATUS")
      run_split -- "$SPLIT" "$command" work
      if [[ "$command" == apply ]]; then
        [[ "$STATUS" == 0 && "$TABLE|$DNS|$APPLIED" == "$expected" ]] || bad+=("KILL_AT=$n, apply: $STATUS $OUT")
      else
        [[ "$STATUS" == 0 && "$TABLE" == "$(with_routes)" ]] || bad+=("KILL_AT=$n, down: $STATUS $OUT")
      fi
    done
    if ((${#bad[@]} == 0 && total > 10)); then
      pass "SIGKILL at each of the $total calls, $scenario: the next apply or down puts everything right"
    else
      fail "SIGKILL at each of the $total calls, $scenario: the next apply or down puts everything right" "${bad[@]}"
    fi
  done
}

# failing_call <state before> <state asked for>: the number of the last call of a run that succeeds
failing_call() (
  prepare_rollback "$1" "$2"
  run_apply
  wc -l <"$CASE/calls"
)

test_too_many_routes() {
  # The longest list a profile may have: it must fit together with the DNS servers and the gateway
  new_split_case "split = true$(printf '\nroute = 10.8.%s' {0..3}.{0..255})"
  run_split -- bash -c 'source "$1"; run() { :; }; main apply work' split-test "$SPLIT"
  assert_eq "1024 routes, the DNS servers and the gateway" "0 " "$STATUS $OUT"

  new_split_case $'split = true\nroute = corp.example.com\nroute = 10.1.0.0/16'
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.2.0.11
  run_split -- true
  remember
  run_split -- bash -c 'source "$1"; MAX_ROUTES=4; main apply work' split-test "$SPLIT"
  assert_unchanged "more routes than allowed" "ERROR:  the list needs more than 4 routes"

  # Addresses that left DNS make room for the list and for what DNS says now, the oldest first
  local few='source "$1"; MAX_ROUTES=9; main "$2" work'
  new_split_case $'split = true\nroute = corp.example.com\nroute = git.example.com'
  printf '%s\n' "split true" "route corp.example.com" "route git.example.com" \
    "address corp.example.com 10.3.0."{1..5} "address git.example.com 10.4.0.1" >"$CASE/run/work/applied"
  set_answer 10.0.0.53 corp.example.com 10.3.0.2 10.3.0.6
  set_answer 10.0.0.53 git.example.com 10.4.0.2
  run_split -- bash -c "$few" split-test "$SPLIT" refresh
  assert_applied "old addresses make room" "$(printf '%s dev ppp0 proto 213 scope link\n' 10.3.0.{2,3,4,5,6} 10.4.0.2)
$SPLIT_ROUTES" "no ~corp.example.com ~git.example.com"
  assert_eq "old addresses make room: the state" "10.3.0.3 10.3.0.4 10.3.0.5 10.3.0.2 10.3.0.6 10.4.0.2" \
    "$(awk '$1 == "address" {print $3}' <<<"$APPLIED" | paste -sd' ')"
  set_list $'split = true\nroute = corp.example.com\nroute = git.example.com'"$(printf '\nroute = 10.1%d.0.0/16' {1..3})"
  run_split -- bash -c "$few" split-test "$SPLIT" apply
  assert_eq "old addresses make room for new subnets" "0  10.3.0.2 10.3.0.6 10.4.0.2" \
    "$STATUS $OUT $(awk '$1 == "address" {print $3}' <<<"$APPLIED" | paste -sd' ')"
  remember
  set_answer 10.0.0.53 git.example.com 10.4.0.3 10.4.0.4
  run_split -- bash -c "$few" split-test "$SPLIT" refresh
  assert_unchanged "the list and the current addresses are too many" "ERROR:  the list needs more than 9 routes"

  # Names that share their addresses, also with the list, share the routes too
  new_split_case $'split = true\nroute = corp.example.com\nroute = git.example.com\nroute = 10.3.0.1'
  printf '%s\n' "split true" "address corp.example.com 10.3.0."{9,1,2,3,4} "address git.example.com 10.3.0."{8,1,2,3,4} \
    >"$CASE/run/work/applied"
  set_answer 10.0.0.53 corp.example.com 10.3.0.{1,2,3,4}
  set_answer 10.0.0.53 git.example.com 10.3.0.{1,2,3,4}
  run_split -- bash -c "$few" split-test "$SPLIT" apply
  assert_eq "9 routes for shared addresses: the old ones stay" "0  corp 10.3.0.9 git 10.3.0.8 9" \
    "$STATUS $OUT $(sed -nE 's/^address (corp|git)\S* (10\.3\.0\.[89])$/\1 \2/p' <<<"$APPLIED" | paste -sd' ') $(
      grep -c 'proto 213' <<<"$TABLE")"
  # An old address that another name still uses makes no room
  set_answer 10.0.0.53 corp.example.com 10.3.0.{1,2,3,4,5}
  set_answer 10.0.0.53 git.example.com 10.3.0.{1,2,3,4,9}
  run_split -- bash -c "$few" split-test "$SPLIT" refresh
  assert_eq "one route too many: the oldest address that no name shares makes room" \
    "0  10.3.0.1 10.3.0.2 10.3.0.3 10.3.0.4 10.3.0.5 10.3.0.9" \
    "$STATUS $OUT $(awk '$1 ~ /^10\.3\./ {print $1}' <<<"$TABLE" | paste -sd' ')"
}

# The profile file is read as the user, and its content is hostile
test_source_file() {
  new_split_case "split = true"
  run_apply
  assert_eq "the profile file is read as the user" \
    "setpriv --reuid=alice --regid=1234 --init-groups --inh-caps=-all -- head -c 65537 -- $CASE/profiles.conf" \
    "$(<"$CASE/setprivs")"
  remember

  set_list $'split = true\nrout = x\nroute = 10.0.0.0/a[$(echo x >"$CASE/pwned")]'
  run_apply
  assert_unchanged "an invalid route: the warnings before it are printed" \
    "WARN:   $CASE/profiles.conf:5: 'rout = x' is ignored: expected split = … or route = …
ERROR:  $CASE/profiles.conf:6: invalid route '10.0.0.0/a[\$(echo x >\"\$CASE/pwned\")]': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet"
  assert_eq "an invalid route: nothing is executed" "" "$(ls "$CASE/pwned" 2>/dev/null)"

  # A file that is one byte too long must not lose the end of its last value
  set_list "split = true"
  local size
  size="$(wc -c <"$CASE/profiles.conf")"
  head -c "$((65536 - size))" /dev/zero | tr '\0' '#' >>"$CASE/profiles.conf"
  run_apply
  assert_eq "a file of 64 KiB is read" "0 " "$STATUS $OUT"
  printf 'm' >>"$CASE/profiles.conf"
  run_apply
  assert_unchanged "a longer file" "ERROR:  $CASE/profiles.conf is longer than 64 KiB"

  set_list "split = true"
  printf 'route = 10.1.0.0\0/16\n' >>"$CASE/profiles.conf"
  run_apply
  assert_unchanged "a NUL byte" "ERROR:  $CASE/profiles.conf holds a NUL byte"

  rm "${CASE:?}/profiles.conf"
  mkdir "$CASE/profiles.conf"
  run_apply
  assert_unchanged "a directory" \
    "ERROR:  cannot read $CASE/profiles.conf: head: error reading '$CASE/profiles.conf': Is a directory"
  rmdir "${CASE:?}/profiles.conf"
  mkfifo "$CASE/profiles.conf"
  run_split -- bash -c 'source "$1"; SOURCE_TIMEOUT=1; main apply work' split-test "$SPLIT"
  assert_unchanged "a FIFO" "ERROR:  cannot read $CASE/profiles.conf: no answer in 1 s"

  local text
  for text in "" "alice" $'alice\nprofiles.conf' $'\n/profiles.conf' $'alice\n/a\n/b'; do
    printf '%s' "$text" >"$CASE/etc/split-source"
    run_apply
    assert_unchanged "split-source '${text//$'\n'/, }'" \
      "ERROR:  $CASE/etc/split-source is invalid: run install.sh of the plugin again"
  done
  printf 'bob\n%s\n' "$CASE/profiles.conf" >"$CASE/etc/split-source"
  run_apply
  assert_unchanged "the user is gone" "ERROR:  cannot read $CASE/profiles.conf: id: 'bob': no such user"
  rm "${CASE:?}/etc/split-source"
  run_apply
  assert_unchanged "no split-source" "ERROR:  $CASE/etc/split-source is missing: run install.sh of the plugin again"
}

test_arguments() {
  local profile
  new_split_case "split = true"
  run_split -- true
  remember
  for profile in "" ../work work/.. "wo rk" é 'a[$(id)]'; do
    run_split -- "$SPLIT" apply "$profile"
    assert_unchanged "profile name '$profile'" "ERROR:  invalid profile '$profile'"
  done
  run_split -- "$SPLIT" apply
  assert_unchanged "no profile" "ERROR:  usage: openfortivpn-split prepare|up|apply|refresh|down <profile>"
  run_split -- "$SPLIT" start work
  assert_unchanged "unknown command" "ERROR:  usage: openfortivpn-split prepare|up|apply|refresh|down <profile>"
  assert_eq "unknown command: nothing is called" "" "$(<"$CASE/calls")"

  run_split -- "$SPLIT" apply lab
  assert_unchanged "a profile without a managed tunnel" "ERROR:  the profile 'lab' is not connected in the managed mode"
  printf 'x\n' >"$CASE/run/work/gateway"
  run_apply
  assert_unchanged "a broken state" "ERROR:  the profile 'work' is not connected in the managed mode"

  # `fortivpn` and install.sh accept a name that starts with a dash
  new_start_case $'split = true\nroute = 10.1.0.0/16'
  sed -i 's/^work |/-work |/' "$CASE/profiles.conf"
  set_unit -work activating "$RUN"
  run_split -- "$SPLIT" prepare -work
  assert_eq "the profile -work: prepare" "0 managed" "$STATUS $OUT"
  run_split -- "$SPLIT" up -work
  assert_applied "the profile -work: up" "10.1.0.0/16 dev ppp0 proto 213 scope link
$SPLIT_ROUTES" "no "
  run_split -- "$SPLIT" down -work
  assert_eq "the profile -work: down" "0  $(with_routes) " "$STATUS $OUT $TABLE $(ls "$CASE/run")"
}

# assert_gateway <name> <expected output> [VAR=value]: find_gateway with the lines of stdin as the output of ss
assert_gateway() {
  cat >"$CASE/sockets"
  run_split "${@:3}" -- bash -c 'source "$1"; find_gateway work; echo "$GATEWAY $LOCAL"' split-test "$SPLIT"
  assert_eq "$1" "$2" "$STATUS $OUT"
}

test_find_gateway() {
  local vpn="ESTAB 0 0 192.0.2.2:40000 $GATEWAY:443 users:((\"openfortivpn\",pid=4001,fd=7))"
  local none="1 ERROR:  openfortivpn of the profile 'work' has no connection to a VPN gateway"
  new_split_case "split = true"

  assert_gateway "the connection of openfortivpn" "0 $GATEWAY 192.0.2.2" <<<"$vpn"
  assert_gateway "the connection is bound to an interface" "0 $GATEWAY 192.0.2.2" <<<"${vpn/:40000/%wlan0:40000}"
  assert_gateway "loopback, other states, other processes and IPv6 are skipped" "0 $GATEWAY 192.0.2.2" <<SOCKETS
ESTAB 0 0 127.0.0.1:8020 127.0.0.1:41000 users:(("openfortivpn",pid=4001,fd=5))
SYN-SENT 0 1 192.0.2.2:40001 198.51.100.11:443 users:(("openfortivpn",pid=4001,fd=8))
ESTAB 0 0 192.0.2.2:40002 198.51.100.12:443
ESTAB 0 0 192.0.2.2:40003 198.51.100.13:443 users:(("firefox",pid=4001,fd=7))
ESTAB 0 0 192.0.2.2:40004 198.51.100.14:443 users:(("openfortivpn",pid=40011,fd=7))
ESTAB 0 0 192.0.2.2:40005 198.51.100.15:443 users:(("openfortivpn",pid=5001,fd=7))
ESTAB 0 0 192.0.2.2:40006 198.51.100.16:443 users:(("a b\",pid=4001,",pid=5002,fd=7))
ESTAB 0 0 [2001:db8::2]:40007 [2001:db8::5]:443 users:(("openfortivpn",pid=4001,fd=9))
$vpn
SOCKETS
  assert_gateway "two connections to the gateway" "0 $GATEWAY 192.0.2.2" <<<"$vpn"$'\n'"${vpn/40000/40001}"
  assert_gateway "connections to two addresses" \
    "1 ERROR:  openfortivpn of the profile 'work' is connected to several addresses" \
    <<<"$vpn"$'\n'"${vpn/$GATEWAY/203.0.113.6}"
  assert_gateway "only loopback" "$none" <<<"${vpn/$GATEWAY/127.0.0.1}"
  assert_gateway "no connections" "$none" <<<""
  assert_gateway "the unit is not running" "1 ERROR:  openfortivpn@work.service is not running" MAIN_PID=0 <<<"$vpn"
  assert_gateway "ss fails" "1 ERROR:  cannot list the TCP connections" SS_FAILS=1 <<<"$vpn"
  assert_gateway "openfortivpn is not running" "1 ERROR:  openfortivpn@work.service is not running" MAIN_PID=4444 \
    <<<"$vpn"
}

# new_start_case <settings>: the unit is starting, the script has not run yet
new_start_case() {
  new_split_case "$1"
  rm -r "${CASE:?}/run"
  set_unit work activating "$RUN"
}

# new_up_case <settings>: prepare has run, the tunnel has just come up
new_up_case() {
  new_start_case "$1"
  run_split -- "$SPLIT" prepare work
}

# add_profile <profile> <mode> <InvocationID in the state>: the state of another profile, as after its `up`
add_profile() {
  mkdir "$CASE/run/$1"
  echo "$2 $3" >"$CASE/run/$1/mode"
  [[ "$2" != managed ]] || echo 203.0.113.9 >"$CASE/run/$1/gateway"
}
OTHER_RUN=fedcba9876543210fedcba9876543210

# run_prepare [VAR=value]...: sets OUT to stdout alone, ERRORS to stderr, MODE_FILE to the state file mode
run_prepare() {
  run_split "$@" -- bash -c '"$1" prepare work 2>"$CASE/errors"' split-test "$SPLIT"
  ERRORS="$(<"$CASE/errors")"
  MODE_FILE="$(cat "$CASE/run/work/mode" 2>/dev/null)"
}

test_prepare() {
  local settings mode
  # <settings> > <mode>
  while IFS='>' read -r settings mode; do
    new_start_case "${settings//;/$'\n'}"
    run_prepare
    assert_eq "prepare, '$settings'" "0 $mode|$mode $RUN|" "$STATUS $OUT|$MODE_FILE|$ERRORS"
    assert_eq "prepare, '$settings': foreign routes and DNS are not touched" "ip -4 route flush proto 213" "$CALLS"
  done <<'CASES'
>legacy
route = 10.1.0.0/16>legacy
split = true>managed
split = true;route = corp.example.com>managed
split = false>managed
CASES
  assert_eq "prepare: the state is readable for everyone, the lock only for root" "755 755 644 600" \
    "$(cd "$CASE/run" && stat -c %a . work work/mode .lock | paste -sd' ')"

  new_start_case ""
  printf 'lab | vpn.example.com |\nsplit = true\n' >"$CASE/profiles.conf"
  run_prepare
  assert_eq "prepare: no section of the profile" "0 legacy|legacy $RUN|" "$STATUS $OUT|$MODE_FILE|$ERRORS"
  rm "${CASE:?}/profiles.conf"
  run_prepare
  assert_eq "prepare: no profile file" "0 legacy|legacy $RUN|" "$STATUS $OUT|$MODE_FILE|$ERRORS"
  run_prepare INVOCATION_ID=
  assert_eq "prepare: legacy does not need the InvocationID" "0 legacy|" "$STATUS $OUT|$ERRORS"

  # Errors stop the start: nothing on stdout, no state
  set_list "split = true"
  run_prepare INVOCATION_ID=
  assert_eq "prepare: managed without the InvocationID" \
    "1 ||ERROR:  INVOCATION_ID is not set: only systemd may start the VPN" "$STATUS $OUT|$MODE_FILE|$ERRORS"
  for settings in "split = maybe" $'split = true\nroute = 10.0.0.1/8' "route = !"; do
    set_list "$settings"
    run_prepare
    assert_eq "prepare, '${settings//$'\n'/;}': fails" "1 |" "$STATUS $OUT|$MODE_FILE"
    assert_contains "prepare, '${settings//$'\n'/;}': the reason" "ERROR:  $CASE/profiles.conf:" "$ERRORS"
  done
  set_list $'split = true\nrout = x'
  run_prepare
  assert_eq "prepare: a warning is not part of the mode" "0 managed" "$STATUS $OUT"
  assert_contains "prepare: a warning" "WARN:   $CASE/profiles.conf:5: 'rout = x' is ignored" "$ERRORS"
  chmod 000 "$CASE/profiles.conf"
  run_prepare
  assert_eq "prepare: an unreadable file" \
    "1 ||ERROR:  cannot read $CASE/profiles.conf: head: cannot open '$CASE/profiles.conf' for reading: Permission denied" \
    "$STATUS $OUT|$MODE_FILE|$ERRORS"
  rm -f "${CASE:?}/profiles.conf"
  mkfifo "$CASE/profiles.conf"
  run_split -- bash -c 'source "$1"; SOURCE_TIMEOUT=1; main prepare work' split-test "$SPLIT"
  assert_eq "prepare: a FIFO" "1 ERROR:  cannot read $CASE/profiles.conf: no answer in 1 s" "$STATUS $OUT"

  new_start_case "split = true"
  sed -i 's/^work |/lock |/' "$CASE/profiles.conf"
  run_split -- "$SPLIT" prepare lock
  assert_eq "prepare: a profile may be called lock" "0 managed" "$STATUS $OUT"
}

SECOND="ERROR:  the VPN of the profile 'lab' is running, disconnect it first: the split tunnel works with one VPN at a \
time"

test_prepare_cleans() {
  local state
  # What a killed run leaves: the state, and routes
  for state in "legacy:" "managed:split = true"; do
    new_split_case "${state#*:}"
    echo "split true" >"$CASE/run/work/applied"
    add_route "$GATEWAY via 192.0.2.1 dev wlan0 proto 213"
    add_route "10.1.0.0/16 dev ppp0 proto 213 scope link"
    add_route "198.51.100.0/24 dev ppp0 proto static scope link"
    add_profile lab managed "$OTHER_RUN"
    add_profile old legacy "$OTHER_RUN"
    run_prepare
    assert_eq "prepare, ${state%%:*}: a dead run is cleaned up, foreign routes stay" \
      "0 ${state%%:*} $(with_routes "198.51.100.0/24 dev ppp0 proto static scope link")" "$STATUS $OUT $TABLE"
    assert_eq "prepare, ${state%%:*}: only the new state is left" $'work\nwork/mode' \
      "$(cd "$CASE/run" && printf '%s\n' ./* ./*/* | sed 's|^\./||')"
  done

  # <ActiveState> <InvocationID> of the other profile
  for state in "active $OTHER_RUN" "activating $OTHER_RUN" "active $RUN" "inactive $OTHER_RUN" "failed $OTHER_RUN" \
    "deactivating $OTHER_RUN"; do
    new_start_case "split = true"
    mkdir "$CASE/run"
    add_profile lab managed "$OTHER_RUN"
    set_unit lab "${state% *}" "${state#* }"
    add_route "$GATEWAY via 192.0.2.1 dev wlan0 proto 213"
    run_prepare
    case "$state" in
    "active $OTHER_RUN" | "activating $OTHER_RUN")
      assert_eq "prepare: the other profile is ${state% *}: its state and the routes stay" \
        "$(with_routes "$GATEWAY via 192.0.2.1 dev wlan0 proto 213") gateway mode" \
        "$TABLE $(cd "$CASE/run/lab" && echo *)"
      assert_eq "prepare: the other profile is ${state% *}: refused" "1 ||$SECOND" "$STATUS $OUT|$MODE_FILE|$ERRORS"
      ;;
    *)
      assert_eq "prepare: the other profile is ${state% *}, run ${state#* }: cleaned up" "0 $(with_routes) gone" \
        "$STATUS $TABLE $([[ -e "$CASE/run/lab" ]] || echo gone)"
      ;;
    esac
  done
}

test_prepare_second() {
  local modes
  for modes in "legacy managed" "managed legacy" "legacy legacy"; do
    new_start_case ""
    [[ "$modes" != *" managed" ]] || set_list "split = false"
    mkdir "$CASE/run"
    add_profile lab "${modes% *}" "$OTHER_RUN"
    set_unit lab activating "$OTHER_RUN"
    run_prepare
    if [[ "$modes" == "legacy legacy" ]]; then
      assert_eq "prepare, two profiles without a split line: as before" "0 legacy|legacy $RUN|" \
        "$STATUS $OUT|$MODE_FILE|$ERRORS"
    else
      assert_eq "prepare, the running profile and this one are $modes: refused" "1 ||$SECOND" \
        "$STATUS $OUT|$MODE_FILE|$ERRORS"
    fi
  done

  # Both start at the same moment, and neither has a tunnel yet: the lock lets only one through
  new_start_case "split = true"
  printf 'lab | vpn.example.com |\nsplit = true\n' >>"$CASE/profiles.conf"
  set_unit lab activating "$RUN"
  run_split -- bash -c '
    "$1" prepare work >"$CASE/work.out" 2>&1 &
    "$1" prepare lab >"$CASE/lab.out" 2>&1
    wait
    states=("$CASE/run"/*/mode)
    printf "%s\n" "$(<"$CASE/work.out")" "$(<"$CASE/lab.out")" "${#states[@]}"' split-test "$SPLIT"
  assert_eq "prepare, two profiles at the same moment: one starts" "managed ERROR 1" \
    "$(sed -E 's/^(ERROR):  the VPN of the profile .* is running, .*/\1/' <<<"$OUT" | LC_ALL=C sort -r | paste -sd' ')"
}

test_up_legacy() {
  local how
  new_up_case ""
  for how in FAIL_AT=0 FAIL_AT=1; do
    run_split "$how" -- "$SPLIT" up work
    assert_eq "up, legacy, $how: code 0" 0 "$STATUS"
    assert_eq "up, legacy, $how: one command, as before" "resolvectl domain ppp0 ~." "$(<"$CASE/calls")"
  done
  assert_eq "up, legacy: the message of resolvectl is passed on" "injected failure" "$OUT"
  assert_eq "up, legacy: the state" mode "$(ls "$CASE/run/work")"
  rm -r "${CASE:?}/run"
  run_split -- "$SPLIT" up work
  assert_eq "up without prepare: as legacy" "0  resolvectl domain ppp0 ~." "$STATUS $OUT $(<"$CASE/calls")"
}

test_up() {
  new_up_case "$LIST"
  set_answer 10.0.0.53 corp.example.com 10.2.0.10 10.2.0.11
  run_split -- "$SPLIT" up work
  assert_applied "up, split" "$LIST_ROUTES
$CORP_ROUTES" "$LIST_DNS" "$NO_ADDRESS_FILES"
  assert_eq "up, split: the state" "applied gateway mode $GATEWAY 192.0.2.2 split true" \
    "$(cd "$CASE/run/work" && echo *) $(<"$CASE/run/work/gateway") $(head -n 1 <<<"$APPLIED")"
  assert_eq "up, split: the filter and default-route first" \
    $'sysctl -qw net.ipv4.conf.ppp0.rp_filter=2\nresolvectl -- default-route ppp0 no' "$(head -n 2 <<<"$CALLS")"
  assert_eq "up, split: default-route is off before the first name is asked" "default-route=no" \
    "$(grep -o 'default-route=.*' "$CASE/digs" | sort -u)"

  new_up_case "split = false"
  run_split -- "$SPLIT" up work
  assert_applied "up, split = false" "$FULL_ROUTES" "yes ~."

  new_up_case "$LIST"
  set_list ""
  run_split -- "$SPLIT" up work
  assert_applied "up, the split line was removed during the login: a managed full tunnel" "$FULL_ROUTES" "yes ~."
  assert_eq "up, the split line was removed during the login: still managed" "managed $RUN" "$(<"$CASE/run/work/mode")"
  set_unit work active "$RUN"
  run_split -- "$SPLIT" refresh work
  assert_eq "up, the split line was removed during the login: refresh works" "0 " "$STATUS $OUT"

  new_up_case "split = true"
  run_split -- true
  remember
  set_list "split = maybe"
  run_split -- "$SPLIT" up work
  assert_unchanged "up, the file became invalid during the login" \
    "ERROR:  $CASE/profiles.conf:4: invalid split 'maybe': expected true or false"
  set_list "split = true"
  run_split MAIN_PID=0 -- "$SPLIT" up work
  assert_unchanged "up, openfortivpn is gone" "ERROR:  openfortivpn@work.service is not running"
  run_split INVOCATION_ID="$OTHER_RUN" -- "$SPLIT" up work
  assert_unchanged "up with the state of another run" "ERROR:  the state of the profile 'work' belongs to another run"

  # `fortivpn` changes the file and looks for gateway: without it, up has to read the new file
  new_up_case "split = true"
  run_split -- bash -c '
    source "$1"
    use_profile() { read -r address _ <"$RUN_DIR/work/gateway" && echo "read after gateway $address"; exit 0; }
    main up work' split-test "$SPLIT"
  assert_eq "up reads the file after it has written gateway" "0 read after gateway $GATEWAY" "$STATUS $OUT"
}

# The name without an address is asked for again as long as no DNS server replies, here for a second
refresh_silent() { run_split -- bash -c 'source "$1"; DNS_TIMEOUT=1; main refresh work' split-test "$SPLIT"; }

test_refresh() {
  new_applied_case
  rm "${CASE:?}/setprivs"
  # An edit of the file that nobody applied, even an invalid one
  set_list $'split = maybe\nroute = 10.7.0.0/16'
  set_answer 10.0.0.53 corp.example.com 10.2.0.12
  local before="$APPLIED"
  run_split -- "$SPLIT" refresh work
  assert_applied "refresh, a new address: added, the old ones stay" "$LIST_ROUTES
$CORP_ROUTES
10.2.0.12 dev ppp0 proto 213 scope link" "$LIST_DNS" "$NO_ADDRESS_FILES"
  assert_eq "refresh, a new address: one route is added, the cache is not flushed" \
    "ip -4 route add 10.2.0.12 dev ppp0 proto 213" "$CALLS"
  assert_eq "refresh: the state keeps the applied list" "$before"$'\naddress corp.example.com 10.2.0.12' "$APPLIED"
  assert_eq "refresh: the profile file is not read" "" "$(ls "$CASE/setprivs" 2>/dev/null)"

  rm -r "${CASE:?}/dns.d"
  remember
  refresh_silent
  assert_eq "refresh, silent DNS: nothing changes" "0 $BEFORE " "$STATUS $TABLE|$DNS|$APPLIED $CALLS"
  sed -i '/^10\.1\.0\.0\/16 /d' "$CASE/routes"
  echo "$PUSHED" >"$CASE/domain"
  refresh_silent
  assert_eq "refresh: a lost route and lost domains come back" "0 $BEFORE" "$STATUS $TABLE|$DNS|$APPLIED"
  assert_contains "refresh: after a change of the domains the cache is flushed" "resolvectl flush-caches" "$CALLS"

  # The full tunnel: the route to the gateway
  new_split_case $'split = false\nroute = corp.example.com'
  run_apply
  sed -i "/^$GATEWAY /d" "$CASE/routes"
  # The stub notes a loop after every change: the first change has to be the repair
  run_split -- "$SPLIT" refresh work
  assert_applied "refresh, full: the lost gateway route is back" "$FULL_ROUTES" "yes ~."
  assert_eq "refresh, full: no names are asked" "" "$(<"$CASE/digs")"
  sed -i 's/^default via 192\.0\.2\.1 /default via 192.0.2.77 /' "$CASE/routes"
  run_split -- "$SPLIT" refresh work
  assert_contains "refresh, full: the gateway route follows the physical gateway" \
    "$GATEWAY via 192.0.2.77 dev wlan0 proto 213" "$STATUS $TABLE"
  sed -i "/^default/d; /^$GATEWAY /d" "$CASE/routes"
  run_split -- true
  remember
  run_split -- "$SPLIT" refresh work
  assert_unchanged "refresh, full: no physical default route" \
    "ERROR:  no route to the VPN gateway outside ppp0"

  new_up_case ""
  run_split -- "$SPLIT" refresh work
  assert_eq "refresh, legacy: nothing happens" "0  " "$STATUS $OUT $(<"$CASE/calls")"
}

test_down() {
  local settings name rest
  for settings in "$LIST" "split = false"; do
    name="down, '${settings%%$'\n'*}'"
    new_split_case "$settings"
    run_apply
    run_split -- "$SPLIT" down work
    assert_eq "$name: the routes and the state are gone" "0  $(with_routes) " \
      "$STATUS $OUT $TABLE $(ls "$CASE/run")"
    assert_eq "$name: the tunnel never carries its own packets" "" "$(<"$CASE/loops")"
    run_split -- "$SPLIT" down work
    assert_eq "$name: again" "0  $(with_routes)" "$STATUS $OUT $TABLE"
    assert_eq "$name: again: only a flush" "ip -4 route flush proto 213" "$CALLS"
    assert_eq "$name: failed changes of the list are forgotten" \
      "openfortivpn-split@work.service openfortivpn-split-refresh@work.service" "$(<"$CASE/reset")"
  done
  rm -r "${CASE:?}/run"
  run_split -- "$SPLIT" down work
  assert_eq "down without any state" "0  $(with_routes)" "$STATUS $OUT $TABLE"

  # ppp0 has taken its routes along
  new_split_case "split = false"
  run_apply
  sed -i '/ dev ppp0 /d' "$CASE/routes"
  rest="$(grep -v " proto 213" "$CASE/routes")"
  run_split -- "$SPLIT" down work
  assert_eq "down after ppp0: the gateway route goes" "0 $rest" "$STATUS $TABLE"

  new_applied_case
  run_split DIE_AT=1 -- "$SPLIT" down work
  assert_eq "down, a route is gone before its turn" "0 $(with_routes)" "$STATUS $TABLE"
  new_split_case $'split = true'
  echo 10.0.0.53 >"$CASE/dns"
  : >"$CASE/addresses"
  run_apply
  run_split FAIL_AT=1 -- "$SPLIT" down work
  assert_eq "down, a route cannot be removed" "1 ERROR:  cannot remove the routes 10.0.0.53" "$STATUS $OUT"
  run_split -- "$SPLIT" down work
  assert_eq "down, a route cannot be removed: the next down removes it" "0 $(with_routes)" "$STATUS $TABLE"

  # Another profile
  new_applied_case
  add_profile lab managed "$OTHER_RUN"
  set_unit lab active "$OTHER_RUN"
  rest="$TABLE"
  run_split -- "$SPLIT" down work
  assert_eq "down, the routes belong to another active profile: only the own state goes" "0 $rest lab" \
    "$STATUS $TABLE $(ls "$CASE/run")"
  new_applied_case
  add_profile lab managed "$OTHER_RUN"
  rm "${CASE:?}/run/lab/gateway"
  set_unit lab activating "$OTHER_RUN"
  run_split -- "$SPLIT" down work
  assert_eq "down, another profile waits for its login: the routes go, its state stays" "0 $(with_routes) lab" \
    "$STATUS $TABLE $(ls "$CASE/run")"

  new_up_case ""
  run_split BUS_DOWN=1 -- "$SPLIT" down work
  assert_eq "down, legacy: only the state goes" "0  " "$STATUS $OUT $(<"$CASE/calls")$(ls "$CASE/run")"
}

# The state belongs to one run of the unit
test_other_run() {
  local command state name
  for command in apply refresh; do
    for state in "active $OTHER_RUN" "inactive " "failed $RUN" "deactivating $RUN"; do
      name="$command, the unit is ${state% *}, run ${state#* }"
      new_applied_case
      set_unit work "${state% *}" "${state#* }"
      remember
      set_list "split = false"
      run_split -- "$SPLIT" "$command" work
      assert_unchanged "$name" "ERROR:  the profile 'work' is not connected in the managed mode"
      assert_eq "$name: nothing is called" "" "$(<"$CASE/calls")"
    done
    rm -r "${CASE:?}/run/work"
    run_split -- "$SPLIT" "$command" work
    assert_eq "$command without a state" "1 ERROR:  the profile 'work' is not connected in the managed mode" "$STATUS $OUT"
  done
  new_applied_case
  remember
  run_split BUS_DOWN=1 -- "$SPLIT" apply work
  assert_unchanged "apply, systemd does not answer" "ERROR:  cannot read the state of openfortivpn@work.service"
  rm "${CASE:?}/run/work/applied"
  run_split -- "$SPLIT" refresh work
  assert_eq "refresh, nothing is applied" "1 ERROR:  nothing is applied to the tunnel of the profile 'work'" "$STATUS $OUT"
  new_up_case ""
  run_split -- "$SPLIT" apply work
  assert_eq "apply, legacy" "1 ERROR:  the profile 'work' is not connected in the managed mode" "$STATUS $OUT"
}

# hold_lock <seconds>: another command that holds the lock, release_lock ends it early
hold_lock() {
  local fd
  exec {fd}>>"$CASE/run/.lock"
  flock "$fd"
  sleep "$1" &
  HOLDER=$!
  exec {fd}>&-
}
release_lock() {
  kill "$HOLDER" 2>/dev/null
  wait "$HOLDER" 2>/dev/null
}

test_lock() {
  local command started busy="another change of the routes is still running"
  for command in prepare up apply refresh; do
    new_applied_case
    set_list "split = false"
    remember
    hold_lock 30
    run_split -- bash -c 'source "$1"; LOCK_TIMEOUT=0.3; main "$2" work' split-test "$SPLIT" "$command"
    release_lock
    assert_unchanged "$command, the lock is busy" "ERROR:  $busy"
    assert_eq "$command, the lock is busy: nothing is called" "" "$(<"$CASE/calls")"
  done

  # The file is read after the wait
  new_applied_case
  set_list $'split = true\nroute = 10.7.0.0/16'
  hold_lock 1
  { sleep 0.5; set_list "split = false"; } &
  run_apply
  wait
  assert_applied "apply waits for the lock and then reads the file" "$FULL_ROUTES" "yes ~."

  new_applied_case
  hold_lock 30
  run_split -- bash -c 'source "$1"; LOCK_TIMEOUT=0.3; main down work' split-test "$SPLIT"
  release_lock
  assert_eq "down, the lock is busy: cleans up without it" \
    "0 WARN:   $busy: cleaning up without waiting for it $(with_routes)" "$STATUS $OUT $TABLE"

  # systemd sends SIGTERM to the script and to flock
  new_applied_case
  hold_lock 30
  {
    sleep 0.5
    kill -TERM "$(<"$CASE/pid")" "$(pgrep -P "$(<"$CASE/pid")" -x flock)"
  } &
  started="$EPOCHREALTIME"
  run_split -- "$SPLIT" down work
  release_lock
  assert_eq "down, SIGTERM while it waits: cleans up at once" "0 $(with_routes) 1" \
    "$STATUS $TABLE $((${EPOCHREALTIME/./} - ${started/./} < 5000000))"

  # Legacy takes no lock after prepare
  new_up_case ""
  hold_lock 30
  for command in up refresh down; do
    run_split -- bash -c 'source "$1"; LOCK_TIMEOUT=0; main "$2" work' split-test "$SPLIT" "$command"
    assert_eq "$command, legacy, the lock is busy" "0 " "$STATUS $OUT"
  done
  release_lock

  # dig goes on for a second after the script has ended
  new_split_case $'split = true\nroute = corp.example.com'
  run_split DIG_TERM=1 -- bash -c '
    bash -c '\''echo "$$" >"$CASE/pid"; exec "$1" apply work'\'' split-test "$1"
    flock -n "$CASE/run/.lock" bash -c "echo free"' split-test "$SPLIT"
  assert_eq "a child that outlives the script does not keep the lock" $'0 ERROR:  stopped by a signal\nfree' "$STATUS $OUT"
}

test_no_leaks() {
  assert_eq "no program got the descriptor of the lock" "" "$(sort -u "$TMP/leaks" 2>/dev/null)"
  new_split_case ""
  run_split -- bash -c 'exec 9>"$CASE/run/.lock"; ip -4 route show >/dev/null'
  assert_eq "the stubs notice the descriptor of the lock" "ip -4 route show" "$(cat "$TMP/leaks" 2>/dev/null)"
}

# Without this a missing stub would reach the real command
test_stubs() {
  local cmd
  new_split_case ""
  for cmd in ip resolvectl dig ss sysctl systemctl id setpriv pgrep; do
    run_split -- bash -c 'command -v "$1"' split-test "$cmd"
    assert_eq "$cmd resolves to its stub" "$STUBS/$cmd" "$OUT"
  done
  run_split -- bash -c 'command -v sudo resolvconf nft pkexec curl runuser'
  assert_eq "the other commands of the system are out of reach" "1 " "$STATUS $OUT"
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
test_edit_limits
test_edit_race
test_edit_restore
make_stubs
test_stubs
test_split_set
test_full_set
test_dns_answers
test_dns_binding
test_dns_servers
test_dns_parallel
test_transitions
test_foreign_routes
test_gateway_hop
test_second_uplink
test_exceptions
test_own_address
test_gateway_in_tunnel
test_rollback
test_rollback_details
test_signal_at_the_end
test_killed
test_too_many_routes
test_source_file
test_arguments
test_find_gateway
test_prepare
test_prepare_cleans
test_prepare_second
test_up_legacy
test_up
test_refresh
test_down
test_other_run
test_lock
test_no_leaks

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
