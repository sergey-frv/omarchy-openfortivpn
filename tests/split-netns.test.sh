#!/usr/bin/env bash

# Tests for the root script system/openfortivpn-split with the real kernel, ip, dig, ss, curl, flock and sysctl, in a
# network namespace of its own. tests/split.test.sh covers the branches of the script with stubs; this one checks where
# the packets really go. `fortivpn check` runs here as well: it must send nothing through the physical interface.
# Run: bash tests/split-netns.test.sh
# No root is needed. Exit code 77: skipped, the line SKIP names the reason.
#
#                      ┌─ phys0 ── p0   "physical": the local network, the internet and the VPN gateway
#   the tested machine ┼─ ppp0 ─── t0   "vpn": the corporate network
#                      └─ cable0 ─ c0   "cable": a second way to the internet, in test_second_uplink only
#
# All ends answer on every address, so a packet that takes the wrong way is not lost: the answer names the end, and
# the end counts it. resolvectl, systemctl and setpriv are stubs: the namespace separates the network, not D-Bus, and
# it has only one user. DNS routing in systemd-resolved is therefore not tested here.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF="$ROOT/tests/split-netns.test.sh"
SPLIT="$ROOT/system/openfortivpn-split"
WRAPPER="$ROOT/system/openfortivpn-saml"
FORTIVPN="$ROOT/bin/fortivpn"
SKIPPED=77

# shellcheck source=tests/assert.sh
source "$ROOT/tests/assert.sh"

# ────────────────────────────────────────────────────────────────────────────────
#  Entering the namespace
# ────────────────────────────────────────────────────────────────────────────────

skip() {
  printf 'SKIP: %s\n' "$1"
  exit "$SKIPPED"
}

# enter: runs the tests in new user, network, process and mount namespaces. With the process namespace nothing that
# the tests start outlives them
enter() {
  local cmd reason
  local -a unshare=(unshare -Urnpf --mount-proc --kill-child)
  command -v dig >/dev/null || skip "dig is missing, it is in the Arch package bind"
  for cmd in unshare nsenter ip ss sysctl curl flock pgrep python3 jq; do
    command -v "$cmd" >/dev/null || skip "$cmd is missing"
  done
  reason="$("${unshare[@]}" true 2>&1)" || skip "no permission to create a network namespace: $reason"

  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  "${unshare[@]}" bash "$SELF" --inside "$(readlink /proc/self/ns/net)" "$TMP"
}

# check_namespace <namespace of the caller>: ends the script unless it runs in a new, empty network namespace. The
# tests add and delete routes: they must never do that to the machine
check_namespace() {
  local here
  here="$(readlink /proc/self/ns/net)"
  if [[ -z "$here" || -z "${1:-}" || "$here" == "$1" ]]; then
    echo "REFUSED: this is the network namespace of the caller"
    exit 1
  elif [[ -n "$(ip -4 route show table all 2>&1)" ]]; then
    echo "REFUSED: the network namespace is in use, it has routes"
    exit 1
  fi
}

# ────────────────────────────────────────────────────────────────────────────────
#  The stand
# ────────────────────────────────────────────────────────────────────────────────

# 203.0.113.0/24 is the internet here, 10.0.0.0/8 the corporate network
GATEWAY=203.0.113.5
INTERNET=203.0.113.80
ROUTER=192.0.2.1
NEW_ROUTER=192.0.2.254
NEIGHBOUR=192.0.2.77
VPN_DNS=10.0.0.53
CORP=10.2.0.10
NEW_CORP=10.2.0.11
SUBNET_HOST=10.1.2.3
UNLISTED=10.3.0.1
CABLE_ROUTER=198.18.0.1

RUN=0123456789abcdef0123456789abcdef
LIST='split = true
route = corp.example.com
route = 10.1.0.0/16'
GATEWAY_ROUTE="$GATEWAY via $ROUTER dev phys0"
LIST_ROUTES="$VPN_DNS dev ppp0 scope link
10.1.0.0/16 dev ppp0 scope link
$CORP dev ppp0 scope link
$GATEWAY_ROUTE"
LIST_DNS="no ~corp.example.com"
FULL='split = false
route = corp.example.com
route = 10.1.0.0/16'
FULL_ROUTES="0.0.0.0/1 dev ppp0 scope link
128.0.0.0/1 dev ppp0 scope link
$GATEWAY_ROUTE"
FULL_DNS="yes ~."

make_programs() {
  STUBS="$TMP/stubs"
  mkdir "$STUBS" "$TMP/dns.physical" "$TMP/dns.vpn" "$TMP/dns.cable" "$TMP/link" "$TMP/etc"

  # side.py <name> <interface> <address of its DNS server> <directory with the answers>
  # HTTP on every address: / gives the name of the side, /packets "<destination> <count>" of the IPv4 packets that
  # came in since the last call. Port 443 echoes. The DNS server gives the addresses in the file <name> behind an
  # alias, NXDOMAIN without a file; it has no AAAA records
  cat >"$TMP/side.py" <<'PYTHON'
import collections, http.server, os, socket, socketserver, struct, sys, threading, time

side, interface, dns_address, answers = sys.argv[1:]
IPV4 = 0x0800
sniffer = socket.socket(socket.AF_PACKET, socket.SOCK_DGRAM, socket.htons(IPV4))
sniffer.bind((interface, IPV4))
sniffer.setblocking(False)
sniffer.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
lock = threading.Lock()
packets = collections.Counter()


def count():
    with lock:
        while True:
            try:
                packets[socket.inet_ntoa(sniffer.recv(65535)[16:20])] += 1
            except OSError:
                # Nothing more to read, or the interface has just disappeared
                return


def count_all():
    while True:
        count()
        time.sleep(0.05)


class Http(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = side
        if self.path == "/packets":
            count()
            with lock:
                body = "\n".join(f"{address} {number}" for address, number in sorted(packets.items()))
                packets.clear()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args):
        pass


class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            while data := self.request.recv(100):
                self.request.sendall(data)
        except ConnectionResetError:
            pass


class Dns(socketserver.BaseRequestHandler):
    def handle(self):
        query, server = self.request
        labels, i = [], 12
        while query[i]:
            labels.append(query[i + 1 : i + 1 + query[i]].decode())
            i += query[i] + 1
        question = query[12 : i + 5]
        path = os.path.join(answers, ".".join(labels))
        if not os.path.exists(path):
            server.sendto(query[:2] + b"\x81\x83" + struct.pack(">4H", 1, 0, 0, 0) + question, self.client_address)
            return
        with open(path) as file:
            addresses = file.read().split() if question[-4:-2] == b"\x00\x01" else []
        alias = b"\x05alias\xc0\x0c"
        reply = query[:2] + b"\x81\x80" + struct.pack(">4H", 1, 1 + len(addresses), 0, 0) + question
        reply += b"\xc0\x0c" + struct.pack(">HHIH", 5, 1, 60, len(alias))
        pointer = struct.pack(">H", 0xC000 | len(reply))
        reply += alias
        for address in addresses:
            reply += pointer + struct.pack(">HHIH", 1, 1, 60, 4) + socket.inet_aton(address)
        server.sendto(reply, self.client_address)


socketserver.ThreadingTCPServer.daemon_threads = True
socketserver.ThreadingTCPServer.request_queue_size = 50
servers = [
    socketserver.ThreadingTCPServer(("", 443), Echo),
    socketserver.UDPServer((dns_address, 53), Dns),
    socketserver.ThreadingTCPServer(("", 80), Http),
]
threading.Thread(target=count_all, daemon=True).start()
for server in servers[:-1]:
    threading.Thread(target=server.serve_forever, daemon=True).start()
servers[-1].serve_forever()
PYTHON

  # The stand-in for openfortivpn keeps one connection to the gateway and never opens a second one: a byte every
  # 0.5 ms, so that a wrong route shows even when it is there only between two calls of ip. Each echo adds a byte to the
  # file echoes. Like the real one it also has a loopback connection, the SAML login
  cat >"$TMP/openfortivpn" <<'PYTHON'
#!/usr/bin/env python3
import os, socket, time

with open("/proc/self/comm", "w") as comm:
    comm.write("openfortivpn")
listener = socket.create_server(("127.0.0.1", 8020))
login = socket.create_connection(("127.0.0.1", 8020))
accepted = listener.accept()
gateway = socket.create_connection((os.environ["GATEWAY"], 443))
with open(os.environ["ECHOES"], "ab", buffering=0) as echoes:
    while True:
        gateway.sendall(b"x")
        if not (data := gateway.recv(1)):
            break
        echoes.write(data)
        time.sleep(0.0005)
PYTHON

  # The settings are the files dns, domain and default-route in link/. AT_DOMAIN=fail|term: the first change of the
  # domains fails, or the script gets SIGTERM during it
  cat >"$STUBS/resolvectl" <<'STUB'
#!/bin/bash
link="${0%/*}/../link"
[[ "$1" != -- ]] || shift
verb="$1"
[[ "$verb" != flush-caches ]] || exit 0
[[ "$verb" =~ ^(dns|domain|default-route)$ && "$2" == ppp0 ]] || exit 1
[[ -e /proc/sys/net/ipv4/conf/ppp0 ]] || { echo 'Failed to resolve interface "ppp0": No such device' >&2; exit 1; }
shift 2
(($#)) || { echo "Link 7 (ppp0): $(<"$link/$verb")"; exit; }
if [[ "$verb" == domain && -n "${AT_DOMAIN:-}" && ! -e "$link/stopped" ]]; then
  touch "$link/stopped"
  [[ "$AT_DOMAIN" == term ]] || { echo "Failed to set domain" >&2; exit 1; }
  kill -TERM "$(<"$link/pid")"
fi
printf '%s\n' "$*" >"$link/$verb"
STUB
  cat >"$STUBS/systemctl" <<'STUB'
#!/bin/bash
case "$*" in
"show -P MainPID openfortivpn@work.service") cat "${0%/*}/../wrapper.pid" ;;
"list-units openfortivpn@* --all --plain --no-legend --no-pager")
  echo "openfortivpn@work.service loaded active running VPN"
  ;;
"show -p ActiveState -p InvocationID openfortivpn@work.service")
  printf 'ActiveState=active\nInvocationID=%s\n' "$INVOCATION_ID"
  ;;
*) exit 1 ;;
esac
STUB
  cat >"$STUBS/setpriv" <<'STUB'
#!/bin/bash
[[ "$1 $2 $3 $4 $5" == "--reuid=root --regid=0 --init-groups --inh-caps=-all --" ]] || exit 127
shift 5
exec "$@"
STUB
  chmod +x "$TMP/openfortivpn" "$STUBS"/*

  local cmd
  export PATH="$STUBS:$PATH"
  for cmd in resolvectl systemctl setpriv; do
    # The real resolvectl would change the DNS settings of the machine
    [[ "$(command -v "$cmd")" == "$STUBS/$cmd" ]] || {
      echo "REFUSED: $cmd is not replaced by its stub"
      exit 1
    }
  done

  printf 'root\n%s\n' "$TMP/profiles.conf" >"$TMP/etc/split-source"
  echo 203.0.113.99 >"$TMP/dns.physical/corp.example.com"
  export OPENFORTIVPN_RUN_DIR="$TMP/run" OPENFORTIVPN_ETC_DIR="$TMP/etc" INVOCATION_ID="$RUN"
  export OPENFORTIVPN_PROFILES_LIB="$ROOT/system/openfortivpn-profiles.sh"
}

# wait_for <command>...: until the command succeeds, for up to 10 s
wait_for() {
  local deadline=$((SECONDS + 10))
  until "$@" &>/dev/null; do
    ((SECONDS < deadline)) || return 1
    sleep 0.05
  done
}

# new_side: a network namespace for one end, sets SIDE to the process that keeps it
new_side() {
  unshare -n sleep infinity &
  SIDE=$!
  wait_for new_namespace "$SIDE" || { echo "cannot create a namespace"; exit 1; }
  in_side "$SIDE" ip link set lo up
  # Every address is local. The connection to the gateway exists on the physical side only: the other one counts its
  # packets and drops them, a reset would end the connection
  in_side "$SIDE" ip route add local default dev lo
  in_side "$SIDE" sysctl -qw net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.default.rp_filter=0
}
new_namespace() { [[ "$(readlink "/proc/$1/ns/net")" != "$(readlink /proc/self/ns/net)" ]]; }
in_side() { nsenter -t "$1" -n "${@:2}"; }

# start_side <process> <name> <interface>: the servers of the end, sets SERVER to their process
start_side() {
  # Not in_side: $! would be a subshell around it
  nsenter -t "$1" -n python3 -I "$TMP/side.py" "$2" "$3" "$VPN_DNS" "$TMP/dns.$2" &
  SERVER=$!
  wait_for in_side "$1" curl -qsf --noproxy '*' --max-time 1 http://127.0.0.1/ || { echo "no server on $3"; exit 1; }
}

make_physical() {
  ip link set lo up
  new_side
  PHYSICAL="$SIDE"
  ip link add phys0 type veth peer name p0 netns "$PHYSICAL"
  in_side "$PHYSICAL" ip addr add "$ROUTER/24" dev p0
  in_side "$PHYSICAL" ip addr add "$NEIGHBOUR/24" dev p0
  # Only its own addresses answer ARP: a router that is gone must be gone
  in_side "$PHYSICAL" sysctl -qw net.ipv4.conf.all.arp_ignore=1 net.ipv4.conf.p0.promote_secondaries=1
  in_side "$PHYSICAL" ip link set p0 up
  # Stays while set_router replaces the address: without a route back the answers would go to this side itself, and
  # its reset would end the connection to the gateway. The second one is for the time when p0 is down
  in_side "$PHYSICAL" ip route add 192.0.2.2 dev p0
  in_side "$PHYSICAL" ip route add blackhole 192.0.2.2 metric 1000
  # As on a machine with ufw. ppp0 gets the strict default and the script has to change it
  sysctl -qw net.ipv4.conf.all.rp_filter=1 net.ipv4.conf.default.rp_filter=1 net.ipv4.conf.phys0.rp_filter=2 \
    net.ipv4.conf.phys0.promote_secondaries=1
  ip addr add 192.0.2.2/24 dev phys0
  ip link set phys0 up
  ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
  start_side "$PHYSICAL" physical p0
  ORIGINAL="$(all_routes)"
}

set_list() { printf 'work | vpn.example.com |\n%s\n' "$1" >"$TMP/profiles.conf"; }
set_answer() { printf '%s\n' "$@" >"$TMP/dns.vpn/corp.example.com"; }

# run_split <command>: runs the script for the profile work, sets OUT and STATUS
run_split() {
  rm -f "$TMP/link/stopped"
  OUT="$(bash -c 'echo "$$" >"$1"; exec "$2" "$3" work' split-test "$TMP/link/pid" "$SPLIT" "$1" 2>&1)"
  STATUS=$?
}

# apply <settings>: writes the list and applies it
apply() {
  set_list "$1"
  run_split apply
}

# connect <settings>: the start of the unit: the wrapper with prepare and the tunnel, then up. Sets CONNECTED, all
# routes before up
connect() {
  set_list "$1"
  set_answer "$CORP"

  : >"$TMP/echoes"
  GATEWAY="$GATEWAY" ECHOES="$TMP/echoes" OPENFORTIVPN_BIN="$TMP/openfortivpn" OPENFORTIVPN_SPLIT="$SPLIT" \
    "$WRAPPER" work &
  TUNNEL_PID=$!
  echo "$TUNNEL_PID" >"$TMP/wrapper.pid"
  wait_for test -s "$TMP/echoes" || { echo "no connection to the gateway"; exit 1; }
  assert_eq "prepare: a managed tunnel" "managed $RUN" "$(<"$TMP/run/work/mode")"

  new_side
  VPN="$SIDE"
  # Like PPP, the link asks for no hardware address. With the same one on both ends the packets still arrive
  ip link add ppp0 address 02:00:00:00:00:01 type veth peer name t0 address 02:00:00:00:00:01 netns "$VPN"
  ip link set ppp0 arp off
  ip addr add 198.51.100.2 peer 198.51.100.1 dev ppp0
  in_side "$VPN" ip link set t0 arp off up
  in_side "$VPN" ip route add 198.51.100.2 dev t0
  in_side "$VPN" ip route add table local blackhole "$GATEWAY"
  ip link set ppp0 up
  printf '%s\n' "$VPN_DNS" >"$TMP/link/dns"
  printf 'example.com\n' >"$TMP/link/domain"
  printf 'yes\n' >"$TMP/link/default-route"
  start_side "$VPN" vpn t0
  take_packets
  CONNECTED="$(all_routes)"
  run_split up
}

# drop_tunnel: openfortivpn ends and ppp0 disappears with it
drop_tunnel() {
  pkill -P "$TUNNEL_PID"
  kill "$SERVER"
  wait "$TUNNEL_PID" "$SERVER" 2>/dev/null
  # The tests of `fortivpn check` may have removed it already
  [[ ! -e /proc/sys/net/ipv4/conf/ppp0 ]] || ip link del ppp0
  kill "$VPN"
  wait "$VPN" 2>/dev/null
}

# disconnect: the tunnel ends, then ExecStopPost
disconnect() {
  drop_tunnel
  run_split down
  assert_eq "$1: down succeeds" "0 " "$STATUS $OUT"
  assert_eq "$1: after the end of ppp0 and down the routes are the original ones" "$ORIGINAL" "$(all_routes)"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Observing
# ────────────────────────────────────────────────────────────────────────────────

all_routes() { ip -4 route show table all; }
own_routes() { ip -4 route show proto 213; }
foreign_routes() { all_routes | grep -v ' proto 213'; }
dns_settings() { echo "$(<"$TMP/link/default-route") $(<"$TMP/link/domain")"; }

# observe: prints everything the script can change; remember keeps it in BEFORE
observe() { echo "$(all_routes)|$(dns_settings)|$(<"$TMP/run/work/applied")"; }
remember() { BEFORE="$(observe)"; }

# way <address> [curl option]...: prints the end that answers a TCP connection to the address
way() { curl -qsS --noproxy '*' --max-time 3 "${@:2}" "http://$1/" 2>&1; }

# assert_ways <name> <address>=<end>...
assert_ways() {
  local pair
  for pair in "${@:2}"; do assert_eq "$1: ${pair%=*} answers from" "${pair#*=}" "$(way "${pair%=*}")"; done
}

# take_packets: sets PHYSICAL_PACKETS and VPN_PACKETS, lines of "<destination> <count>" since the last call
take_packets() {
  PHYSICAL_PACKETS="$(in_side "$PHYSICAL" curl -qsS --noproxy '*' http://127.0.0.1/packets)"
  VPN_PACKETS="$(in_side "$VPN" curl -qsS --noproxy '*' http://127.0.0.1/packets)"
}

# destinations <packets>: the addresses in one line
destinations() { cut -d' ' -f1 <<<"$1" | paste -sd' '; }

# is_echoing <size>: whether the file echoes has grown by a few bytes since it had this size
is_echoing() { (($(stat -c %s "$TMP/echoes") > $1 + 2)); }

# assert_connected <name>: the gateway still answers on the first and only connection
assert_connected() {
  if wait_for is_echoing "$(stat -c %s "$TMP/echoes")"; then
    pass "$1: the connection to the gateway is alive"
  else
    fail "$1: the connection to the gateway is alive" "$(ss -Htn)"
  fi
}

# assert_set <name> <own routes> <DNS settings> [output]: the last command succeeded, the own routes are these and all
# others are as before up
assert_set() {
  assert_eq "$1: succeeds" "0 ${4:-}" "$STATUS $OUT"
  assert_eq "$1: own routes" "$(sort <<<"$2")" "$(own_routes | sed 's/ *$//' | sort)"
  assert_eq "$1: all other routes stay" "$CONNECTED" "$(foreign_routes)"
  assert_eq "$1: DNS" "$3" "$(dns_settings)"
}

# ────────────────────────────────────────────────────────────────────────────────
#  Tests
# ────────────────────────────────────────────────────────────────────────────────

# The inner run of these cases ends before it changes anything
test_guards() {
  local fake="$TMP/fake" cmd out
  out="$(bash "$SELF" --inside "$(readlink /proc/self/ns/net)" "$TMP" 2>&1)"
  assert_eq "in the namespace of the caller: refused" "1 REFUSED: this is the network namespace of the caller" "$? $out"
  out="$(bash "$SELF" --inside "" "$TMP" 2>&1)"
  assert_eq "without the namespace of the caller: refused" \
    "1 REFUSED: this is the network namespace of the caller" "$? $out"
  out="$(bash "$SELF" --inside "net:[1]" "$TMP" 2>&1)"
  assert_eq "in a namespace with routes: refused" "1 REFUSED: the network namespace is in use, it has routes" "$? $out"

  mkdir "$fake"
  printf '#!/bin/bash\necho "unshare: unshare failed: Operation not permitted" >&2\nexit 1\n' >"$fake/unshare"
  chmod +x "$fake/unshare"
  out="$(PATH="$fake:$PATH" bash "$SELF" 2>&1)"
  assert_eq "unshare is not permitted: skipped with its own code" \
    "77 SKIP: no permission to create a network namespace: unshare: unshare failed: Operation not permitted" "$? $out"
  for cmd in bash dirname; do ln -s "$(command -v "$cmd")" "$fake/$cmd"; done
  out="$(PATH="$fake" bash "$SELF" 2>&1)"
  assert_eq "without dig: skipped with the package name" \
    "77 SKIP: dig is missing, it is in the Arch package bind" "$? $out"
}

test_split() {
  connect "$LIST"
  assert_set "split" "$LIST_ROUTES" "$LIST_DNS"
  take_packets
  assert_eq "split: up sends only DNS queries into the tunnel" "$VPN_DNS" "$(destinations "$VPN_PACKETS")"
  assert_eq "split: up sends nothing but the tunnel itself to the physical side" "$GATEWAY" \
    "$(destinations "$PHYSICAL_PACKETS")"

  assert_ways "split" "$SUBNET_HOST=vpn" "$CORP=vpn" \
    "$INTERNET=physical" "$UNLISTED=physical" "$NEIGHBOUR=physical" "$ROUTER=physical"
  take_packets
  assert_eq "split: only the list enters the tunnel" "$SUBNET_HOST $CORP" "$(destinations "$VPN_PACKETS")"
  assert_eq "split: the list does not leave through the physical interface" \
    "$UNLISTED $ROUTER $NEIGHBOUR $GATEWAY $INTERNET" "$(destinations "$PHYSICAL_PACKETS")"

  # What rp_filter=2 is for: the answers come through ppp0 although the route of the address is direct
  assert_eq "split: a socket bound to ppp0 reaches an address outside the list" vpn \
    "$(way "$UNLISTED" --interface 'if!ppp0')"
  assert_connected "split"
  disconnect "split"
}

test_transitions() {
  connect "$LIST"
  take_packets

  apply "$FULL"
  assert_set "split to full" "$FULL_ROUTES" "$FULL_DNS"
  assert_ways "split to full" "$INTERNET=vpn" "$UNLISTED=vpn" "$SUBNET_HOST=vpn" "$CORP=vpn" "$NEIGHBOUR=physical"
  assert_connected "split to full"
  take_packets
  assert_eq "split to full: only the tunnel itself and the local network stay outside" "$NEIGHBOUR $GATEWAY" \
    "$(destinations "$PHYSICAL_PACKETS")"
  assert_not_contains "split to full: the tunnel never carries its own packets" "$GATEWAY" "$VPN_PACKETS"

  apply "$LIST"
  assert_set "full to split" "$LIST_ROUTES" "$LIST_DNS"
  assert_ways "full to split" "$INTERNET=physical" "$UNLISTED=physical" "$SUBNET_HOST=vpn" "$CORP=vpn"
  assert_connected "full to split"

  assert_ways "before refresh" "$NEW_CORP=physical"
  set_answer "$NEW_CORP"
  run_split refresh
  assert_set "refresh after a new DNS answer" "$LIST_ROUTES
$NEW_CORP dev ppp0 scope link" "$LIST_DNS"
  assert_ways "refresh after a new DNS answer" "$NEW_CORP=vpn" "$CORP=vpn"

  apply $'split = true\nroute = 10.1.0.0/16'
  assert_set "the name is removed" "$VPN_DNS dev ppp0 scope link
10.1.0.0/16 dev ppp0 scope link
$GATEWAY_ROUTE" "no "
  assert_ways "the name is removed" "$NEW_CORP=physical" "$CORP=physical" "$SUBNET_HOST=vpn"
  assert_connected "all changes"
  take_packets
  assert_not_contains "all changes: the tunnel never carries its own packets" "$GATEWAY" "$VPN_PACKETS"
  assert_not_contains "all changes: no DNS query leaves through the physical interface" "$VPN_DNS" "$PHYSICAL_PACKETS"
  disconnect "all changes"
}

# set_router <old> <new>: the local network gets another router
set_router() {
  in_side "$PHYSICAL" ip addr add "$2/24" dev p0
  in_side "$PHYSICAL" ip addr del "$1/24" dev p0
  ip route del default via "$1" dev phys0 proto dhcp metric 600
  ip route add default via "$2" dev phys0 proto dhcp metric 600
  ip neigh flush dev phys0
}

loops() {
  take_packets
  [[ "$VPN_PACKETS" == *"$GATEWAY "* ]]
}

test_full_repair() {
  connect "$FULL"
  assert_set "full" "$FULL_ROUTES" "$FULL_DNS"
  assert_ways "full" "$INTERNET=vpn" "$UNLISTED=vpn" "$NEIGHBOUR=physical"
  assert_connected "full"
  take_packets
  assert_not_contains "full: the tunnel never carries its own packets" "$GATEWAY" "$VPN_PACKETS"

  ip route del "$GATEWAY"
  wait_for loops
  assert_contains "without its route the gateway is behind the tunnel" "$GATEWAY " "$VPN_PACKETS"
  run_split refresh
  assert_set "refresh restores the route to the gateway" "$FULL_ROUTES" "$FULL_DNS"
  assert_connected "refresh restores the route to the gateway"

  set_router "$ROUTER" "$NEW_ROUTER"
  CONNECTED="$(foreign_routes)"
  sleep 0.2
  local size
  size="$(stat -c %s "$TMP/echoes")"
  sleep 0.5
  assert_eq "another router: the gateway does not answer" "$size" "$(stat -c %s "$TMP/echoes")"
  take_packets
  run_split refresh
  assert_set "refresh after another router" "${FULL_ROUTES/$ROUTER/$NEW_ROUTER}" "$FULL_DNS"
  assert_connected "refresh after another router"
  assert_ways "refresh after another router" "$INTERNET=vpn"
  take_packets
  assert_not_contains "refresh after another router: the tunnel never carries its own packets" "$GATEWAY" "$VPN_PACKETS"

  set_router "$NEW_ROUTER" "$ROUTER"

  # Wi-Fi lost and back: the kernel drops the routes of phys0, the one to the gateway included
  ip link set phys0 down
  remember
  run_split refresh
  assert_eq "refresh without a physical network: fails and changes nothing" \
    "1 ERROR:  no route to the VPN gateway outside ppp0 $BEFORE" "$STATUS $OUT $(observe)"
  ip link set phys0 up
  ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
  CONNECTED="$(foreign_routes)"
  run_split refresh
  assert_set "refresh after the physical network is back" "$FULL_ROUTES" "$FULL_DNS"
  assert_connected "refresh after the physical network is back"
  disconnect "full"
}

# The gateway is behind another router than the rest of the internet, and the usual router does not know the way
test_gateway_behind_other_router() {
  local original="$ORIGINAL" routes="${FULL_ROUTES/$ROUTER/$NEIGHBOUR}"
  ip route add 203.0.113.0/24 via "$NEIGHBOUR" dev phys0 proto static
  ORIGINAL="$(all_routes)"
  connect "$FULL"
  assert_set "the gateway behind another router" "$routes" "$FULL_DNS"
  ip route del 203.0.113.0/24
  ip route add 203.0.113.0/28 via "$NEIGHBOUR" dev phys0 proto static
  CONNECTED="$(foreign_routes)"
  run_split refresh
  assert_set "the gateway behind another router, refresh" "$routes" "$FULL_DNS"
  assert_connected "the gateway behind another router"
  ip route del 203.0.113.0/28
  ip route add 203.0.113.0/24 via "$NEIGHBOUR" dev phys0 proto static
  disconnect "the gateway behind another router"
  ip route del 203.0.113.0/24
  ORIGINAL="$original"
}

# The address of the machine has no network, so the router is not in one either: the kernel takes it only with onlink
test_onlink_router() {
  local settings name original="$ORIGINAL" routes="$FULL_ROUTES onlink
$ROUTER dev phys0 scope link"
  ip addr del 192.0.2.2/24 dev phys0
  ip addr add 192.0.2.2/32 dev phys0
  ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600 onlink
  ORIGINAL="$(all_routes)"
  connect "$FULL"
  assert_set "a router outside the networks" "$routes" "$FULL_DNS"
  assert_ways "a router outside the networks" "$INTERNET=vpn" "$ROUTER=physical"
  assert_connected "a router outside the networks"
  run_split refresh
  assert_set "a router outside the networks, refresh" "$routes" "$FULL_DNS"
  remember
  apply "$LIST"$'\nroute = 203.0.113.0/24'
  assert_rolled_back "a router outside the networks: a change is undone" "$GATEWAY would be reached through ppp0"

  ip route change default via "$NEIGHBOUR" dev phys0 proto dhcp metric 600 onlink
  CONNECTED="$(foreign_routes)"
  run_split refresh
  assert_set "another router outside the networks" "${routes//$ROUTER/$NEIGHBOUR}" "$FULL_DNS"
  assert_connected "another router outside the networks"
  ip route change default via "$ROUTER" dev phys0 proto dhcp metric 600 onlink

  ip route add 203.0.113.0/28 via "$NEIGHBOUR" dev phys0 proto static onlink
  CONNECTED="$(foreign_routes)"
  run_split refresh
  assert_set "a router outside the networks, the gateway behind another one" \
    "${FULL_ROUTES/$ROUTER/$NEIGHBOUR} onlink
$ROUTER dev phys0 scope link" "$FULL_DNS"
  assert_ways "a router outside the networks, the gateway behind another one" "$INTERNET=vpn" "$ROUTER=physical"
  assert_connected "a router outside the networks, the gateway behind another one"
  ip route del 203.0.113.0/28

  CONNECTED="$(foreign_routes)"
  apply "$LIST"
  assert_set "a router outside the networks, full to split" "$LIST_ROUTES onlink" "$LIST_DNS"
  for settings in "$LIST" "$FULL"; do
    name="a router outside the networks, ${settings%%$'\n'*}, a cable"
    apply "$settings"
    plug_cable
    assert_connected "$name"
    run_split refresh
    assert_contains "$name: the route to the gateway stays" "$GATEWAY_ROUTE onlink" "$STATUS $(own_routes)"
    ip neigh flush dev phys0
    assert_connected "$name, refresh"
    unplug_cable
  done
  disconnect "a router outside the networks"

  ip addr del 192.0.2.2/32 dev phys0
  ip addr add 192.0.2.2/24 dev phys0
  ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
  ORIGINAL="$original"
}

# plug_cable: a second way to the internet with a better metric, in another network. That network does not bring back
# the answers to the address of phys0
plug_cable() {
  new_side
  CABLE="$SIDE"
  ip link add cable0 type veth peer name c0 netns "$CABLE"
  in_side "$CABLE" ip addr add "$CABLE_ROUTER/24" dev c0
  in_side "$CABLE" ip link set c0 up
  ip addr add 198.18.0.2/24 dev cable0
  ip link set cable0 up
  ip route add default via "$CABLE_ROUTER" dev cable0 proto dhcp metric 100
  local server="$SERVER"
  start_side "$CABLE" cable c0
  CABLE_SERVER="$SERVER" SERVER="$server"
  CONNECTED="$(foreign_routes)"
}

unplug_cable() {
  ip link del cable0
  kill "$CABLE_SERVER" "$CABLE"
  wait "$CABLE_SERVER" "$CABLE" 2>/dev/null
  CONNECTED="$(foreign_routes)"
}

has_carrier() { [[ "$(ip link show phys0)" == *LOWER_UP* ]]; }
has_no_carrier() { [[ "$(ip link show phys0)" == *NO-CARRIER* ]]; }

# The connection to the gateway has the address of phys0, so it must stay there as long as phys0 has the address
test_second_uplink() {
  local name settings other routes other_routes dns other_dns internet unpinned
  for settings in "$LIST" "$FULL"; do
    name="${settings%%$'\n'*}"
    if [[ "$settings" == "$LIST" ]]; then
      other="$FULL" routes="$LIST_ROUTES" other_routes="$FULL_ROUTES" dns="$LIST_DNS" other_dns="$FULL_DNS"
      internet=cable unpinned="${LIST_ROUTES%$'\n'*}"
    else
      other="$LIST" routes="$FULL_ROUTES" other_routes="$LIST_ROUTES" dns="$FULL_DNS" other_dns="$LIST_DNS"
      internet=vpn unpinned="${FULL_ROUTES/$GATEWAY_ROUTE/$GATEWAY via $CABLE_ROUTER dev cable0}"
    fi

    connect "$settings"
    plug_cable
    assert_connected "$name, a cable"
    assert_ways "$name, a cable" "$INTERNET=$internet" "$CORP=vpn"
    run_split refresh
    assert_set "$name, a cable, refresh" "$routes" "$dns"
    assert_connected "$name, a cable, refresh"
    apply "$other"
    assert_set "$name, a cable, the other mode" "$other_routes" "$other_dns"
    assert_connected "$name, a cable, the other mode"
    apply "$settings"
    assert_set "$name, a cable, the other mode and back" "$routes" "$dns"
    assert_connected "$name, a cable, the other mode and back"
    unplug_cable
    assert_connected "$name, the cable is gone"
    run_split refresh
    assert_set "$name, the cable is gone, refresh" "$routes" "$dns"
    assert_connected "$name, the cable is gone, refresh"

    # The Wi-Fi breaks off while the cable is there, and comes back with the same address and another router
    plug_cable
    ip link set phys0 down
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name, only the cable is left" "$unpinned" "$dns"
    assert_ways "$name, only the cable is left" "$GATEWAY=cable"
    ip link set phys0 up
    ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
    set_router "$ROUTER" "$NEW_ROUTER"
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name, the Wi-Fi is back" "${routes/$ROUTER/$NEW_ROUTER}" "$dns"
    assert_connected "$name, the Wi-Fi is back"
    set_router "$NEW_ROUTER" "$ROUTER"
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name, the router changes" "$routes" "$dns"
    assert_connected "$name, the router changes"

    # Some network managers leave only one default route
    ip route del default via "$ROUTER" dev phys0
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name, only the cable has a default route" "$routes" "$dns"
    assert_connected "$name, only the cable has a default route"
    ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
    CONNECTED="$(foreign_routes)"

    # The network of phys0 is gone, but the address and the routes are not
    in_side "$PHYSICAL" ip link set p0 down
    wait_for has_no_carrier
    run_split refresh
    assert_ways "$name, phys0 without a carrier" "$GATEWAY=cable"
    in_side "$PHYSICAL" ip link set p0 up
    in_side "$PHYSICAL" ip route add 192.0.2.2 dev p0
    wait_for has_carrier
    run_split refresh
    assert_set "$name, the carrier is back" "$routes" "$dns"
    assert_connected "$name, the carrier is back"

    # phys0 gets another address: the connection is dead, the gateway is not
    ip addr add 192.0.2.3/24 dev phys0
    ip addr del 192.0.2.2/24 dev phys0
    assert_contains "$name, another address: the kernel keeps the route" "$GATEWAY_ROUTE" "$(own_routes)"
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name, another address" "$unpinned" "$dns"
    assert_ways "$name, another address" "$GATEWAY=cable"
    drop_tunnel
    run_split down
    assert_eq "$name, another address: down leaves no route" "0  " "$STATUS $OUT $(own_routes)"

    # The next connection uses the cable
    connect "$settings"
    assert_set "$name, connected through the cable" \
      "${routes/$GATEWAY_ROUTE/$GATEWAY via $CABLE_ROUTER dev cable0}" "$dns"
    assert_connected "$name, connected through the cable"
    drop_tunnel
    run_split down
    unplug_cable
    ip addr del 192.0.2.3/24 dev phys0
    ip addr add 192.0.2.2/24 dev phys0
    ip route add default via "$ROUTER" dev phys0 proto dhcp metric 600
    assert_eq "$name, the cable: down leaves the original routes" "$ORIGINAL" "$(all_routes)"
  done
}

# Wi-Fi and cable in one network, with one router
test_same_network() {
  local settings name routes
  for settings in "$LIST" "$FULL"; do
    name="one network, ${settings%%$'\n'*}"
    routes="$LIST_ROUTES"
    [[ "$settings" == "$LIST" ]] || routes="$FULL_ROUTES"
    connect "$settings"
    ip link add cable0 type veth peer name p1 netns "$PHYSICAL"
    in_side "$PHYSICAL" ip addr add "$ROUTER/32" dev p1
    in_side "$PHYSICAL" ip link set p1 up
    in_side "$PHYSICAL" ip route add 192.0.2.3 dev p1
    ip addr add 192.0.2.3/24 dev cable0
    ip link set cable0 up
    ip route add default via "$ROUTER" dev cable0 proto dhcp metric 100
    CONNECTED="$(foreign_routes)"
    run_split refresh
    assert_set "$name" "$routes" "$([[ "$settings" == "$LIST" ]] && echo "$LIST_DNS" || echo "$FULL_DNS")"
    assert_connected "$name"
    ip route del "$GATEWAY"
    run_split refresh
    assert_contains "$name: the lost route is back" "$GATEWAY_ROUTE" "$STATUS $(own_routes)"
    assert_connected "$name: the lost route is back"
    ip link del cable0
    assert_connected "$name: the cable is gone"
    disconnect "$name"
  done
}

# Somebody else has a route to the gateway
test_foreign_gateway_route() {
  local settings name routes original="$ORIGINAL"
  ip route add "$GATEWAY" via "$NEIGHBOUR" dev phys0 proto static
  ORIGINAL="$(all_routes)"
  for settings in "$LIST" "$FULL"; do
    name="a foreign route to the gateway, ${settings%%$'\n'*}"
    routes="$LIST_ROUTES"
    [[ "$settings" == "$LIST" ]] || routes="$FULL_ROUTES"
    connect "$settings"
    run_split refresh
    assert_set "$name" "${routes%$'\n'*}" "$([[ "$settings" == "$LIST" ]] && echo "$LIST_DNS" || echo "$FULL_DNS")"
    assert_connected "$name"
    disconnect "$name"
  done
  ip route del "$GATEWAY"
  ORIGINAL="$original"
}

# A Docker network, for example, inside a subnet of the list
test_exception() {
  local original="$ORIGINAL"
  ip route add 10.1.5.0/24 via "$NEIGHBOUR" dev phys0 proto static
  ORIGINAL="$(all_routes)"
  connect "$LIST"
  assert_set "a foreign route inside a subnet" "$LIST_ROUTES" "$LIST_DNS" \
    "WARN:   a part of 10.1.0.0/16 has another route and bypasses the VPN: 10.1.5.0/24 via $NEIGHBOUR dev phys0"
  assert_ways "a foreign route inside a subnet" 10.1.5.1=physical "$SUBNET_HOST=vpn"
  disconnect "a foreign route inside a subnet"
  ip route del 10.1.5.0/24
  ORIGINAL="$original"
}

test_cleanup() {
  local settings name before original="$ORIGINAL"
  # Routes of other programs: a network elsewhere, an address the name also has
  ip route add 172.18.0.0/16 via "$NEIGHBOUR" dev phys0 proto static
  ip route add blackhole 10.66.0.0/16
  ip route add "$NEW_CORP" via "$NEIGHBOUR" dev phys0
  ORIGINAL="$(all_routes)"

  for settings in "$LIST" "$FULL"; do
    name="${settings%%$'\n'*}"
    connect "$settings"
    assert_eq "$name: up succeeds" "0 " "$STATUS $OUT"
    # One more on ppp0 itself, in the list as well: the script uses it, it does not own it
    ip route add 10.9.0.0/16 dev ppp0 proto static
    before="$(foreign_routes)"
    set_answer "$CORP" "$NEW_CORP"
    apply "$settings"$'\nroute = 10.9.0.0/16'
    if [[ "$settings" == "$LIST" ]]; then
      assert_eq "$name: an address from DNS with a foreign route is left alone" \
        "0 WARN:   $NEW_CORP of corp.example.com already has another route: $NEW_CORP via $NEIGHBOUR dev phys0" \
        "$STATUS ${OUT% }"
    else
      assert_eq "$name: apply succeeds" "0 " "$STATUS $OUT"
    fi
    assert_eq "$name: foreign routes stay" "$before" "$(foreign_routes)"

    run_split down
    assert_eq "$name: down while ppp0 is there" "0 " "$STATUS $OUT"
    assert_eq "$name: down removes the own routes only" "$before" "$(all_routes)"
    assert_eq "$name: down removes the state" "" "$(ls "$TMP/run")"
    disconnect "$name: a second down"

    connect "$settings"
    drop_tunnel
    before="$(all_routes)"
    run_split refresh
    assert_eq "$name: refresh without ppp0 fails" 1 "$STATUS"
    assert_contains "$name: refresh without ppp0 names the reason" "ERROR:  " "$OUT"
    assert_eq "$name: refresh without ppp0 changes no route" "$before" "$(all_routes)"
    run_split down
    assert_eq "$name: down after ppp0 disappeared" "0 " "$STATUS $OUT"
    assert_eq "$name: ppp0 disappeared: the routes are the original ones" "$ORIGINAL" "$(all_routes)"
  done

  ip route del 172.18.0.0/16
  ip route del blackhole 10.66.0.0/16
  ip route del "$NEW_CORP"
  ORIGINAL="$original"
}

# assert_rolled_back <name> <reason>: the last command failed, and everything is as remember has left it
assert_rolled_back() {
  assert_eq "$1: fails" 1 "$STATUS"
  assert_contains "$1: the reason" "ERROR:  $2" "$OUT"
  assert_not_contains "$1: the rollback is complete" "not fully restored" "$OUT"
  assert_eq "$1: routes, DNS and state are the previous ones" "$BEFORE" "$(observe)"
  assert_connected "$1"
}

test_rollback() {
  local at reason
  connect "$LIST"
  # A route of another program at the end of the list, with a metric the new route would not collide with
  ip route add 10.5.0.0/16 via "$NEIGHBOUR" dev phys0 metric 100
  remember
  apply "$LIST"$'\nroute = 10.4.0.0/16\nroute = 10.5.0.0/16'
  assert_rolled_back "a foreign route" \
    "10.5.0.0/16 already has another route: 10.5.0.0/16 via $NEIGHBOUR dev phys0 metric 100"
  ip route del 10.5.0.0/16
  remember
  apply "$LIST"$'\nroute = 203.0.113.0/24'
  assert_rolled_back "split: the list covers the gateway" "$GATEWAY would be reached through ppp0"

  for at in fail term; do
    reason="'link domain"
    [[ "$at" == fail ]] || reason="stopped by a signal"
    export AT_DOMAIN="$at"
    take_packets
    apply "$FULL"
    assert_rolled_back "split to full, $at" "$reason"
    take_packets
    assert_not_contains "split to full, $at: the tunnel never carries its own packets" "$GATEWAY" "$VPN_PACKETS"
    assert_ways "split to full, $at" "$INTERNET=physical" "$CORP=vpn"
    unset AT_DOMAIN
    apply "$FULL"
    assert_set "split to full after $at" "$FULL_ROUTES" "$FULL_DNS"

    remember
    export AT_DOMAIN="$at"
    apply "$LIST"
    assert_rolled_back "full to split, $at" "$reason"
    assert_ways "full to split, $at" "$INTERNET=vpn"
    unset AT_DOMAIN
    apply "$LIST"$'\nroute = 203.0.113.0/24'
    assert_rolled_back "full to split: the list covers the gateway" "$GATEWAY would be reached through ppp0"
    # The last check fails, when the routes of the full tunnel are gone already
    apply "$LIST"$'\nroute = 192.0.2.0/25'
    assert_rolled_back "full to split: the list covers the router" "$ROUTER would be reached through ppp0"
    assert_ways "full to split: the list covers the router" "$INTERNET=vpn"

    apply "$LIST"
    assert_set "full to split after $at" "$LIST_ROUTES" "$LIST_DNS"
    remember
  done
  disconnect "rollback"

  # The first application: nothing but the tunnel was there before
  ip route add 10.1.0.0/16 via "$NEIGHBOUR" dev phys0
  local original="$ORIGINAL"
  ORIGINAL="$(all_routes)"
  connect "$LIST"
  assert_eq "up with a foreign route: fails" 1 "$STATUS"
  assert_contains "up with a foreign route: the reason" "ERROR:  10.1.0.0/16 already has another route" "$OUT"
  assert_eq "up with a foreign route: routes and DNS are the previous ones" "$CONNECTED|yes example.com" \
    "$(all_routes)|$(dns_settings)"
  disconnect "up with a foreign route"
  ip route del 10.1.0.0/16
  ORIGINAL="$original"
}

# check <argument>...: runs fortivpn check, sets OUT, ERR and STATUS, and PHYSICAL_PACKETS and VPN_PACKETS to what it
# has sent. CHECK_PATH is the PATH of the command
check() {
  take_packets
  env -u XDG_CONFIG_HOME -u XDG_STATE_HOME HOME="$TMP/home" PATH="${CHECK_PATH:-$PATH}" \
    "$FORTIVPN" check "$@" </dev/null >"$TMP/out" 2>"$TMP/err"
  STATUS=$?
  OUT="$(<"$TMP/out")" ERR="$(<"$TMP/err")"
  take_packets
}

# assert_private <name>: the check has sent nothing to the physical side; only the tunnel itself sends there
assert_private() {
  assert_eq "$1: no packet on the physical interface" "$GATEWAY" "$(destinations "$PHYSICAL_PACKETS")"
}

# check_result: the main parts of the JSON result in one line
check_result() { jq -r '"\(.dns.status) \(.dns.addresses | join(",")) \(.tcp.ok) \(.tcp.error) \(.path)"' <<<"$OUT"; }

# check_refused <name>: the check sends no query when the DNS server is not behind ppp0
check_refused() {
  check git.example.com
  assert_eq "$1: refused" \
    "1  Error: The VPN DNS server $VPN_DNS is not reached through ppp0, the query was not sent" "$STATUS $OUT $ERR"
  assert_private "$1"
  assert_eq "$1: nothing in the tunnel either" "" "$VPN_PACKETS"
}

test_check() {
  local files
  mkdir -p "$TMP/home/.config"
  printf 'work | vpn.example.com |\n%s\n' "$LIST" >"$TMP/home/.config/openfortivpn-profiles.conf"
  # The names have other addresses outside: an answer of the wrong server would show
  echo "$UNLISTED" >"$TMP/dns.vpn/git.example.com"
  echo 203.0.113.99 >"$TMP/dns.physical/git.example.com"
  echo 203.0.113.99 >"$TMP/dns.physical/none.example.com"
  connect "$LIST"
  files="$(find "$TMP/home" -type f -exec sha256sum {} +)"
  remember

  # The route of the address is direct, the check goes through ppp0 all the same
  check --json git.example.com
  assert_eq "check, a name outside the list" "0  NOERROR $UNLISTED true null direct" "$STATUS $ERR $(check_result)"
  assert_private "check, a name outside the list"
  assert_eq "check, a name outside the list: DNS and TCP use the tunnel" "$VPN_DNS $UNLISTED" \
    "$(destinations "$VPN_PACKETS")"
  check --json "$UNLISTED:80"
  assert_eq "check, an address outside the list" "0  null  true null direct" "$STATUS $ERR $(check_result)"
  assert_private "check, an address outside the list"
  check --json corp.example.com
  assert_eq "check, a name of the list" "0  NOERROR $CORP true null vpn" "$STATUS $ERR $(check_result)"
  check --json git.example.com:81
  assert_eq "check, no server on the port" "1  NOERROR $UNLISTED false Connection refused direct" \
    "$STATUS $ERR $(check_result)"
  assert_private "check, no server on the port"
  check --json none.example.com
  assert_eq "check, a name the VPN does not know" "1  NXDOMAIN  false No address to connect to null" \
    "$STATUS $ERR $(check_result)"
  assert_private "check, a name the VPN does not know"
  # Not only the stand: without the binding the packets do go to the physical side
  way "$UNLISTED" >/dev/null
  take_packets
  assert_contains "the physical side counts a connection that is not bound" "$UNLISTED " "$PHYSICAL_PACKETS"

  assert_eq "check changes no route and no DNS setting" "$BEFORE" "$(observe)"
  assert_eq "check leaves the profile file as it is and creates no file" "$files" \
    "$(find "$TMP/home" -type f -exec sha256sum {} +)"

  # ppp0 is up, the DNS server is behind the physical interface: for the source address of dig only, then for all
  ip rule add from 198.51.100.2 lookup 100
  ip route add default via "$ROUTER" dev phys0 table 100
  check_refused "check, another DNS route for the address of ppp0"
  ip route del default table 100
  ip rule del lookup 100
  ip route del "$VPN_DNS"
  check_refused "check, the DNS route is gone"
  disconnect "check"
}

# lose_before <dig|curl>: the program of the check starts only after ppp0 has disappeared, sets CHECK_PATH
lose_before() {
  rm -rf "$TMP/lose"
  mkdir "$TMP/lose"
  printf '#!/bin/bash\nip link del ppp0 2>/dev/null\nexec %q "$@"\n' "$(command -v "$1")" >"$TMP/lose/$1"
  chmod +x "$TMP/lose/$1"
  CHECK_PATH="$TMP/lose:$PATH"
}

# lose_after <address>: ppp0 disappears as soon as the VPN side has got a packet for the address
lose_after() {
  (
    wait_for vpn_got "$1"
    ip link del ppp0
  ) &
  LOSER=$!
}
vpn_got() { in_side "$VPN" curl -qsS --noproxy '*' http://127.0.0.1/packets | grep "^$1 "; }

test_check_without_ppp0() {
  local silent=10.1.0.66 when target lost="1  Error: The VPN went down during the check"
  echo "$UNLISTED" >"$TMP/dns.vpn/git.example.com"

  for when in dig curl; do
    connect "$LIST"
    lose_before "$when"
    check git.example.com
    CHECK_PATH=""
    assert_eq "ppp0 disappears right before $when: an error" "$lost" "$STATUS $OUT $ERR"
    assert_private "ppp0 disappears right before $when"
    if [[ "$when" == dig ]]; then
      assert_eq "ppp0 disappears right before dig: nothing in the tunnel" "" "$VPN_PACKETS"
      assert_contains "without ppp0 the route of the DNS server is the physical one" "dev phys0" \
        "$(ip -4 route get "$VPN_DNS")"
      check git.example.com
      assert_eq "check without ppp0: an error" "1  Error: VPN is not connected" "$STATUS $OUT $ERR"
      assert_private "check without ppp0"
    fi
    disconnect "ppp0 disappears before $when"
  done

  # While the program waits: the first packet is out, a repeated one must not take the other way
  for when in dig curl; do
    connect "$LIST"
    in_side "$VPN" ip route add table local blackhole "$silent"
    target="$silent"
    if [[ "$when" == dig ]]; then
      printf '%s\n' "$silent $VPN_DNS" >"$TMP/link/dns"
      target=git.example.com
    fi
    lose_after "$silent"
    check "$target"
    wait "$LOSER"
    assert_eq "ppp0 disappears while $when waits: an error" "$lost" "$STATUS $OUT $ERR"
    assert_private "ppp0 disappears while $when waits"
    assert_eq "ppp0 disappears while $when waits: the address is behind the physical interface then" physical \
      "$(way "$silent")"
    disconnect "ppp0 disappears while $when waits"
  done
}

# lose_at_dig <command>: dig runs the command before its first query, sets CHECK_PATH
lose_at_dig() {
  rm -rf "$TMP/lose"
  mkdir "$TMP/lose"
  printf '#!/bin/bash\nif mkdir %q 2>/dev/null; then %s; fi\nexec %q "$@"\n' "$TMP/lose/done" "$1" "$(command -v dig)" \
    >"$TMP/lose/dig"
  chmod +x "$TMP/lose/dig"
  CHECK_PATH="$TMP/lose:$PATH"
}

# The names of the list must not reach the physical side when the tunnel ends while refresh asks for them
test_refresh_loses_dns() {
  local silent=10.1.0.66 when
  for when in "before the query" "during the query" "before the query, only the route"; do
    connect "$LIST"
    CHECK_PATH="$PATH"
    case "$when" in
    "before the query") lose_at_dig "ip link del ppp0" ;;
    "during the query")
      in_side "$VPN" ip route add table local blackhole "$silent"
      printf '%s\n' "$silent $VPN_DNS" >"$TMP/link/dns"
      take_packets
      lose_after "$silent"
      ;;
    *)
      # The first server is silent, the second is asked when its route has gone
      in_side "$VPN" ip route add table local blackhole "$silent"
      printf '%s\n' "$silent $VPN_DNS" >"$TMP/link/dns"
      lose_at_dig "ip route del $VPN_DNS"
      ;;
    esac
    take_packets
    PATH="$CHECK_PATH" run_split refresh
    CHECK_PATH=""
    if [[ "$when" == *route ]]; then
      assert_eq "ppp0 lost, $when: refresh goes on with the known addresses" "0 " "$STATUS $OUT"
    else
      wait "${LOSER:-}" 2>/dev/null
      assert_eq "ppp0 lost, $when: refresh fails" 1 "$STATUS"
      assert_contains "ppp0 lost, $when: refresh names the reason" "ERROR:  " "$OUT"
    fi
    take_packets
    assert_private "ppp0 lost, $when"
    disconnect "ppp0 lost, $when"
  done
}

# ────────────────────────────────────────────────────────────────────────────────

if [[ "${1:-}" != --inside ]]; then
  enter
  exit
fi

check_namespace "${2:-}"
TMP="$3"
make_programs
make_physical

test_guards
test_split
test_transitions
test_full_repair
test_gateway_behind_other_router
test_onlink_router
test_second_uplink
test_same_network
test_foreign_gateway_route
test_exception
test_cleanup
test_rollback
test_check
test_check_without_ppp0
test_refresh_loses_dns

printf '\n%d passed, %d failed\n' "$passed" "$failed"
((failed == 0))
