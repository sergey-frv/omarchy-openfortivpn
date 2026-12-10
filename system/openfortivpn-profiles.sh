# shellcheck shell=bash
# shellcheck disable=SC2034 # the results are read by the scripts that source this file

# Parser of the profile file ~/.config/openfortivpn-profiles.conf, sourced by install.sh and by every other script
# that reads the file. Defines functions and constants only.
#
#   work | vpn.example.com:443/realm |
#   split = true
#   route = corp.example.com
#   route = 10.0.0.0/16
#
# A line with a | starts the section of a profile, the split and route lines below it belong to that profile.
# Empty lines and lines that start with # are skipped, whitespace around names and values and a CR at the end of a
# line are dropped.
#
# The user writes the file and root reads it, so its content is hostile input: a value reaches arithmetic, an array
# subscript or the caller only after a regex of listed ASCII characters has matched it whole, and nothing from the
# file is ever executed. bash evaluates subscripts inside (( )): 10.0.0.0/a[$(command)] would run the command.
#
# The functions:
#   profiles_parse             checks the whole file and lists the profiles
#   profile_settings <name>    reads split and route of one profile, the rest of the file may be invalid
#   check_route <value>        checks one value of route
# They return 0, or 1 with the reason in a variable, print nothing, start no process, never exit, keep the locale of
# the caller and work with and without `set -euo pipefail`. The results are global variables: call the functions in
# the shell that needs the results, not in a pipeline or a command substitution. After a return of 1 only the
# variables with the reason and the warnings are meaningful.

# ASCII letters and digits, listed one by one: in a UTF-8 locale the ranges A-Z, a-z and 0-9 of a bash regex also
# match letters and digits such as é or ²
ASCII_LOWER='abcdefghijklmnopqrstuvwxyz'
ASCII_DIGITS='0123456789'
ASCII_ALNUM="${ASCII_DIGITS}ABCDEFGHIJKLMNOPQRSTUVWXYZ${ASCII_LOWER}"

# An octet without leading zeros: bash reads 010 as octal, other programs as 10
ROUTE_OCTET_RE="(0|[123456789][$ASCII_DIGITS]{0,2})"
ROUTE_IPV4_RE="^$ROUTE_OCTET_RE\\.$ROUTE_OCTET_RE\\.$ROUTE_OCTET_RE\\.$ROUTE_OCTET_RE"
ROUTE_IPV4_RE+="(/(0|[123456789][$ASCII_DIGITS]?))?\$"
# Two or more labels of at most 63 characters
ROUTE_LABEL_RE="[$ASCII_LOWER$ASCII_DIGITS]([$ASCII_LOWER$ASCII_DIGITS-]{0,61}[$ASCII_LOWER$ASCII_DIGITS])?"
ROUTE_NAME_RE="^($ROUTE_LABEL_RE\\.)+$ROUTE_LABEL_RE\$"
ROUTE_NAME_MAX=253 # the longest name DNS can carry

# profiles_trim <text>: sets TRIMMED to the text without the whitespace around it. A regex and not the usual
# ${1%%[![:space:]]*}: that one takes 20 s for a line of 64 KiB. Called with LC_ALL=C, which makes any byte a character
profiles_trim() {
  TRIMMED=""
  [[ ! "$1" =~ [^[:space:]](.*[^[:space:]])? ]] || TRIMMED="${BASH_REMATCH[0]}"
}

# profiles_error <line number> <reason>: sets PROFILES_ERROR and returns 1. Control characters of the file never
# reach a terminal or the journal
profiles_error() {
  PROFILES_ERROR="$1: ${2//[[:cntrl:]]/?}"
  return 1
}

# profiles_warning <line number> <text>: adds to PROFILES_WARNINGS
profiles_warning() {
  PROFILES_WARNINGS+=("$1: ${2//[[:cntrl:]]/?}")
}

# check_route <value>: whether the value may stand in a route line.
# Returns 0 and sets ROUTE_KIND:
#   name      a lowercase ASCII host name of two or more labels
#   address   an IPv4 address without a prefix
#   subnet    an IPv4 subnet /8 to /32 without host bits
# Returns 1 and sets ROUTE_ERROR to the reason, which repeats the value as it is. Addresses and subnets that overlap
# 0.0.0.0/8, 127.0.0.0/8, 169.254.0.0/16 or 224.0.0.0/3 are rejected.
# An accepted value holds only a-z, 0-9, '.', '-' and '/', and starts with a letter or a digit
check_route() {
  local value="$1" prefix octet address mask reserved=""
  local LC_ALL=C
  ROUTE_KIND=""
  ROUTE_ERROR="invalid route '$value': expected a name such as corp.example.com, an IPv4 address or an IPv4 subnet"

  # First the length: everything below is bounded by it
  ((${#value} <= ROUTE_NAME_MAX)) || return 1

  if [[ ! "$value" =~ $ROUTE_IPV4_RE ]]; then
    # The last label holds a letter: 10.0.0.256 is not a name
    [[ "$value" =~ $ROUTE_NAME_RE && "${value##*.}" == *["$ASCII_LOWER"]* ]] || return 1
    ROUTE_KIND=name
    ROUTE_ERROR=""
    return 0
  fi

  address=0
  for octet in "${BASH_REMATCH[@]:1:4}"; do
    ((10#$octet <= 255)) || return 1
    address=$((address << 8 | 10#$octet))
  done
  prefix="${BASH_REMATCH[6]:-32}"
  if ((10#$prefix < 8 || 10#$prefix > 32)); then
    ROUTE_ERROR="invalid route '$value': the prefix must be from /8 to /32"
    return 1
  fi
  mask=$((0xffffffff << (32 - 10#$prefix) & 0xffffffff))

  # The prefix is /8 or longer, so only 169.254.0.0/16 can also lie inside the subnet
  case $((address >> 24)) in
  0) reserved=0.0.0.0/8 ;;
  127) reserved=127.0.0.0/8 ;;
  169) (((address ^ 0xa9fe0000) & mask & 0xffff0000)) || reserved=169.254.0.0/16 ;;
  *) ((address < 0xe0000000)) || reserved=224.0.0.0/3 ;;
  esac
  if [[ -n "$reserved" ]]; then
    ROUTE_ERROR="invalid route '$value': overlaps the reserved range $reserved"
    return 1
  fi

  if (((address & mask) != address)); then
    address=$((address & mask))
    ROUTE_ERROR="invalid route '$value': host bits are set, the subnet is"
    ROUTE_ERROR+=" $((address >> 24)).$((address >> 16 & 255)).$((address >> 8 & 255)).$((address & 255))/$prefix"
    return 1
  fi

  ROUTE_KIND=address
  [[ "$value" != */* ]] || ROUTE_KIND=subnet
  ROUTE_ERROR=""
}

# profiles_setting <line number> <key> <value>: a split or route line of the current section. Adds it to
# PROFILE_SPLIT and PROFILE_ROUTES; an invalid one sets PROFILES_ERROR and returns 1
profiles_setting() {
  if [[ "$2" == route ]]; then
    check_route "$3" || profiles_error "$1" "$ROUTE_ERROR" || return 1
    PROFILE_ROUTES+=("$3")
  elif [[ "$3" != true && "$3" != false ]]; then
    profiles_error "$1" "invalid split '$3': expected true or false"
  elif [[ -n "$PROFILE_SPLIT" ]]; then
    profiles_error "$1" "'split' is set twice in the profile"
  else
    PROFILE_SPLIT="$3"
  fi
}

# profiles_parse: checks the whole file on stdin, the split and route lines included, up to the first error.
# Returns 0 and sets the parallel arrays PROFILES_NAMES, PROFILES_HOSTS, PROFILES_PORTS and PROFILES_REALMS, in the
# order of the file; a port or a realm the file does not name is empty.
# Returns 1 and sets PROFILES_ERROR to "<line number>: <reason>": with "<file>:" in front it names the place.
# PROFILES_WARNINGS holds messages of the same form for the caller to print, after an error also those before it
profiles_parse() {
  local LC_ALL=C
  local line lineno=0 key name target extra host_port host port realm
  local -A seen=()
  PROFILES_NAMES=() PROFILES_HOSTS=() PROFILES_PORTS=() PROFILES_REALMS=()
  PROFILES_WARNINGS=() PROFILES_ERROR=""

  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    [[ ! "$line" =~ ^[[:space:]]*(#|$) ]] || continue

    if [[ "$line" == *=* && "$line" != *"|"* ]]; then
      profiles_trim "${line%%=*}"
      key="$TRIMMED"
      profiles_trim "${line#*=}"
      if [[ "$key" != split && "$key" != route ]]; then
        profiles_error "$lineno" "unknown setting '$key': expected split or route" || return 1
      elif ((${#PROFILES_NAMES[@]} == 0)); then
        profiles_error "$lineno" "'$key' before the first profile" || return 1
      fi
      profiles_setting "$lineno" "$key" "$TRIMMED" || return 1
      continue
    fi

    IFS='|' read -r name target extra <<<"$line"
    profiles_trim "$name"
    name="$TRIMMED"
    profiles_trim "$target"
    target="$TRIMMED"
    profiles_trim "$extra"
    extra="$TRIMMED"

    [[ "$name" =~ ^[${ASCII_ALNUM}_-]+$ ]] ||
      profiles_error "$lineno" "profile name '$name' must match ^[A-Za-z0-9_-]+\$" || return 1
    [[ -z "${seen[$name]:-}" ]] || profiles_error "$lineno" "profile '$name' is defined twice" || return 1
    seen[$name]=1

    host_port="${target%%/*}"
    realm=""
    if [[ "$target" == */* ]]; then
      realm="${target#*/}"
      [[ "$realm" =~ ^[^[:space:]/]+$ ]] || profiles_error "$lineno" "invalid realm '$realm'" || return 1
    fi
    host="${host_port%%:*}"
    port=""
    if [[ "$host_port" == *:* ]]; then
      port="${host_port#*:}"
      [[ "$port" =~ ^[$ASCII_DIGITS]+$ ]] || profiles_error "$lineno" "invalid port '$port'" || return 1
    fi
    [[ "$host" =~ ^[${ASCII_ALNUM}.-]+$ ]] || profiles_error "$lineno" "invalid host '$host'" || return 1
    [[ -z "$extra" ]] || profiles_warning "$lineno" \
      "extra arguments '$extra' are ignored; the service takes only host, port and realm"

    PROFILES_NAMES+=("$name") PROFILES_HOSTS+=("$host") PROFILES_PORTS+=("$port") PROFILES_REALMS+=("$realm")
    PROFILE_SPLIT="" PROFILE_ROUTES=()
  done
}

# profile_settings <name>: the split and route lines of one profile of the file on stdin. Only these lines are
# checked: errors in other sections and in the profile lines do not matter. Every line with a |, also an invalid one,
# ends the section above it.
# Returns 0 and sets
#   PROFILE_FOUND    1 when the file has the section, empty otherwise
#   PROFILE_SPLIT    true, false, or empty without a split line
#   PROFILE_ROUTES   the values of the route lines in the order of the file, repeats included, all of them passed
#                    check_route; they are set whatever PROFILE_SPLIT is
# Returns 1 for an invalid split or route of the profile, or one under a second profile line of the same name, and
# sets PROFILES_ERROR as profiles_parse does. Any other line in the section is ignored with a message in
# PROFILES_WARNINGS
profile_settings() {
  local LC_ALL=C
  local line lineno=0 key section="" # own: the section of the profile, repeated: a second one of the same name
  PROFILE_FOUND="" PROFILE_SPLIT="" PROFILE_ROUTES=()
  PROFILES_WARNINGS=() PROFILES_ERROR=""

  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    [[ ! "$line" =~ ^[[:space:]]*(#|$) ]] || continue

    if [[ "$line" == *"|"* ]]; then
      profiles_trim "${line%%|*}"
      if [[ "$TRIMMED" != "$1" ]]; then
        section=""
      elif [[ -z "$PROFILE_FOUND" ]]; then
        section=own
        PROFILE_FOUND=1
      else
        section=repeated
      fi
      continue
    fi
    [[ -n "$section" ]] || continue

    key=""
    if [[ "$line" == *=* ]]; then
      profiles_trim "${line%%=*}"
      key="$TRIMMED"
    fi
    if [[ "$key" != split && "$key" != route ]]; then
      profiles_trim "$line"
      profiles_warning "$lineno" "'$TRIMMED' is ignored: expected split = … or route = …"
    elif [[ "$section" == repeated ]]; then
      profiles_error "$lineno" "profile '$1' is defined twice" || return 1
    else
      profiles_trim "${line#*=}"
      profiles_setting "$lineno" "$key" "$TRIMMED" || return 1
    fi
  done
}
