# Split tunnel for OpenFortiVPN profiles

## Overview

- A profile gets an optional split tunnel mode: internet traffic goes out directly, the saved corporate destinations go
  through the tunnel.
- Profiles without the `split` setting work as they do now: full tunnel, the same openfortivpn arguments, the same DNS.
- There is one source of settings: `~/.config/openfortivpn-profiles.conf`. The CLI and the panel edit it, the system
  part reads it on connect and on apply.
- New commands: `fortivpn check`, `fortivpn routes list|add|remove|apply`, `fortivpn split on|off`.
- The panel shows the destination list of a profile, switches split on and off, checks an address through the VPN and
  adds it to the profile.

The plan was written without running any code: Bash did not work in the planning session. What has to be confirmed
before the implementation is collected in Task 1. The plan was checked by the plan-review agent, and its 18 remarks have
been incorporated.

## Context (from discovery)

Project files:

- `install.sh:57-95` — the only parser of the profile file. To it, the line `split = true` is an invalid profile name.
- `install.sh:112-113` — an `/etc/openfortivpn/*.conf` that the script did not generate is kept; the CLI shows it as a
  profile (`bin/fortivpn:70-77`), although it has no section in the profile file.
- `system/openfortivpn-saml:37` — runs `openfortivpn -c /etc/openfortivpn/<profile>.conf --saml-login`;
  `OPENFORTIVPN_BIN` replaces the program in the tests.
- `system/saml.conf:25` — `ExecStartPost=-/usr/bin/resolvectl domain ppp0 ~.`: all DNS goes into the tunnel.
- `system/50-openfortivpn.rules` — polkit allows `wheel` only `openfortivpn@*` and only
  `start|stop|restart|reset-failed`.
- `bin/fortivpn` — the CLI, without root; `failure_message` shows the last `ERROR:` line from the journal of the unit's
  run.
- `Model.js:132` — the request for the public IP, not bound to an interface.
- `Service.qml:330-336` — a watchdog timer kills hung CLI processes after 10 s.
- `Panel.qml:142-168` — `pendingService` repeats all properties and functions of the service; new ones are added there
  too.
- `tests/fortivpn.test.sh` (bash, command stubs), `tests/model.test.mjs` (`node --test tests/`).

Behaviour of openfortivpn (sources of the master branch, version 1.24.2; the machine has 1.24.1):

- `set-routes = 1` without routes from the gateway: according to the sources, the main route is deleted and kept only in
  the memory of the process. On the machine it is there while the tunnel is up: next to `default dev ppp0` without a
  metric stands the physical `default … proto dhcp metric 600`.
- `set-routes = 0`: the routing table changes neither on connect nor on disconnect; no route to the gateway is created.
- `set-dns = 1`: the servers are passed through `resolvconf -a ppp0.openfortivpn`, if the build supports it.
- Routes and DNS are set up before `READY=1`, that is, before `ExecStartPost`.

Behaviour of systemd-resolved (man pages):

- A query goes to the interface with the longest matching domain; the domain `~example.com` covers the name itself and
  its subdomains.
- Names in `.local` go to ordinary DNS only if the suffix is set explicitly on the interface.
- The settings of an interface disappear together with it.

System settings:

- `ufw` sets `rp_filter=1` for `all` and `default` (`/etc/ufw/sysctl.conf`), systemd sets `2` for the other interfaces
  (`/usr/lib/sysctl.d/50-default.conf`). The kernel takes the maximum of `all` and the interface.
- The default limit of systemd: 5 starts of a unit in 10 s.

## Development Approach

- **testing approach**: TDD — the tests of the parser, of the route calculation, of applying and of the rollback are
  written before the code
- complete each task fully before moving to the next
- make small, focused changes
- **CRITICAL: every task MUST include new/updated tests** for code changes in that task
- **CRITICAL: all tests must pass before starting next task** - no exceptions
- **CRITICAL: update this plan file when scope changes during implementation**
- the existing tests of the wrapper and the CLI for profiles without `split` keep their expectations; only a substitute
  for `prepare` is added to their environment
- the live VPN and the installed copy of the plugin are not changed without separate permission from the user

## Testing Strategy

- `bash tests/fortivpn.test.sh` — the CLI, the wrapper, install and uninstall, with stubs.
- `bash tests/split.test.sh` (new) — the parser and the root script with stubs of `ip`, `resolvectl`, `dig`, `ss`,
  `sysctl`, `systemctl`, `setpriv`, `id`, `pgrep`.
- `bash tests/split-netns.test.sh` (new) — a separate network namespace through `unshare -Urnpf --mount-proc`.
  Everything the test has started ends together with the process namespace. Code 77 means that the test was skipped.
  - Real: `ip`, `dig`, `curl`, `ss`, `sysctl`.
  - Stubs: `resolvectl`, `systemctl`, `setpriv` (only one user is mapped in the namespace).
  - veth pairs play the physical interface and `ppp0`. A stand-in process for openfortivpn holds a TCP connection, from
    which the script takes the address of the gateway.
  - The stand sets `rp_filter` itself: udev rules have no effect in it. A new namespace inherits the sysctl settings of
    the machine, including `arp_ignore=1`: the server addresses are assigned to the ends of the veth pairs and not to
    `lo`, otherwise nobody would answer ARP.
  - DNS routing in the real resolved is not covered, it is checked on the live tunnel.
- `node --test tests/` — `Model.js`.
- QML: `omarchy plugin validate` and `omarchy agent look plugin`, as the `omarchy-make-plugin` skill describes.

The root script and the wrapper take paths and programs from environment variables, in the manner of
`OPENFORTIVPN_BIN`: the directory `/run`, the directory `/etc/openfortivpn`, the path of the parser and
`openfortivpn-split` itself. The systemd units do not set these variables, so the defaults apply in real use.

## Progress Tracking

- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- update plan if implementation deviates from original scope

## Solution Overview

### Decisions

1. **Subdomains: DNS by suffix, and subnets** (the user's choice). A name in the list sends the DNS lookups for itself
   and all its subdomains to the corporate DNS. Traffic is directed by the saved subnets and by the `/32` addresses of
   the exact names. A subdomain with an address outside the subnets goes out directly until it is added;
   `fortivpn check` shows this.
   Rejected: a DNS proxy that adds a route for every subdomain (one more service and policy routing); exact names only
   (every new subdomain by hand).
2. **Turning split on for the first time takes one reconnect** (the user's choice). A profile that is connected in the
   ordinary mode gets split on the next connect. After that, the mode and the list change on the fly.
   Rejected: handing the routes of all profiles over to the plugin, because this changes the behaviour of existing
   installations.
3. **TDD** (the user's choice).
4. The system part keeps no copy of the list of its own in `/etc`. It reads the user's file on connect and on apply;
   `/run` holds only what is applied now.
5. Only the new script `/usr/local/lib/openfortivpn-split`, which systemd starts, has root rights. The CLI asks systemd
   to start a unit, and polkit allows `wheel` only `start` of this unit.

### Modes of a profile

| In the file | `--set-routes` | Routes | DNS on `ppp0` |
|---|---|---|---|
| no `split` | as now | openfortivpn | `~.`, as now |
| `split = true` | `0` | `/32` to the gateway through the interface of the connection, the saved destinations and the DNS servers of the VPN | suffixes of the list, `default-route no` |
| `split = false` | `0` | `/32` to the gateway through the interface of the connection, `0.0.0.0/1`, `128.0.0.0/1` | `~.`, `default-route yes` |

The first row of the table is the `legacy` mode, the others are `managed`. `split = false` appears after
`fortivpn split off`: a full tunnel that can be switched back on the fly. In the managed modes, the routes that the
gateway sends are not applied.

The mode, `legacy` or `managed`, is fixed before openfortivpn starts and does not change until the disconnect. If
`split` is deleted from the file while a managed tunnel is up, the full managed tunnel is applied.

### Flow of a change

1. The CLI takes the user's lock `~/.local/state/fortivpn/profiles.lock` and holds it until the end of the command. A
   second command waits up to 60 s, then ends with an error.
2. The CLI checks the value and writes the profile file atomically, keeping the comments.
3. The profile is disconnected or waits for the login in `managed` mode: the CLI says that the change will take effect
   on connect.
4. The profile is connected or waits for the login in `legacy` mode: the CLI says that a reconnect is needed. If the
   profile has no `split = true`, `routes add` and `routes remove` say, instead of the messages of steps 3 and 4, that
   the list is not used, and print the command `fortivpn split on`. With `split = false` and `legacy` mode, the message
   about the reconnect stays.
5. The profile is connected in `managed` mode, or its `up` has already read the list: the CLI starts
   `openfortivpn-split@<profile>.service` and waits for the result.
6. If applying failed, the script restores the previous routes and DNS. The CLI compares the file with what it wrote
   itself: if they match, it restores the previous file; if they differ, it leaves the file and says so. Then it prints
   the reason, code 1.

Between steps 2 and 6 the CLI does not react to INT, TERM and HUP. If it was killed all the same, `routes list` shows
`pending: "apply"`. `routes apply` takes the same lock and never restores the file. The root script does not take the
user's lock.

### Why each new file and dependency is needed

- `system/openfortivpn-profiles.sh`: the installer, the CLI and the root script all need the parsing, and at present it
  is built into `install.sh`.
- `system/openfortivpn-split`: the routes change after the connect and while the tunnel is up; during this time the
  wrapper reads the output of openfortivpn.
- `openfortivpn-split@.service`: applying as root without a password and without a restart of the VPN; the existing unit
  can only start and stop the tunnel.
- `openfortivpn-split-refresh@.{service,timer}`: the addresses of names change. Separate from `apply`, so that the timer
  does not apply an unfinished manual edit of the file.
- `/etc/openfortivpn/split-source`: the root script needs the path of the user's file.
- `dig`: the man pages do not say whether `resolvectl query -i ppp0` sends a query for a name outside the domains of the
  interface, and `check` is needed for exactly such names.
- `tests/split.test.sh`, `tests/split-netns.test.sh`: the existing test loads `bin/fortivpn` into every case; the
  network test needs a namespace of its own and a separate code for skipping.
- `tests/assert.sh`: all three bash tests need the `assert_*` checks.

## Out of Scope

Not done:

- Automatic routes for arbitrary subdomains, and interception of DoH.
- IPv6 routing.
- Blocking corporate addresses while the VPN is disconnected.
- Importing the address list from other programs.
- Support for the mask `*.example.com`: a name covers its subdomains anyway.

Not verified during planning:

- Not a single command was run. Function calls were looked for by reading files, without grep: the `Files:` blocks may
  be incomplete, and the calls have to be searched for again before each task.
- `tests/model.test.mjs` was not read.
- The behaviour of systemd, the kernel and bash that the locks, the order of the units and the routes rest on is taken
  from documentation and knowledge, not from a check on the machine.

Risks for the user:

- A mistake in the managed full tunnel can leave the machine without internet until `fortivpn down`.
- A subnet equal to the local network would pull that network into the tunnel. A connected managed tunnel refuses such
  an addition. Without a tunnel the address is saved and the error appears on connect: the VPN does not come up, and
  `fortivpn status` shows the reason.

## Technical Details

### Format of the profile file

```
work | vpn.example.com:443 |
split = true
route = corp.example.com
route = 10.0.0.0/16
route = 192.0.2.10

work-old | vpn-old.example.com:10443/staff |
```

- The `split` and `route` lines belong to the profile above them; before the first profile they are an error.
- Any line with `|` closes the previous section, even if the line itself has an error: its `route` lines do not fall to
  another profile.
- `split` takes `true` or `false` and appears in a profile at most once.
- `route` is a name, an IPv4 address or an IPv4 subnet.
- A name: ASCII, at least two labels, lower case, without `*` and without a trailing dot. A label starts and ends with a
  letter or a digit, the last label contains a letter. A label is at most 63 characters long, a name at most 253.
  `10.0.0.256` and `-x.example.com` are errors.
- A subnet: a prefix from `/8` to `/32`, the host bits are zero. `0.0.0.0/8`, `127.0.0.0/8`, `169.254.0.0/16`,
  `224.0.0.0/3` and the subnets that overlap them are forbidden.
- `route` without `split = true` is kept and not applied.
- A profile has at most 1024 `route` lines, the file is at most 64 KiB long. Both limits are set in the parser. Both
  `install.sh` and the root script reject more lines, a longer file or a NUL byte. The CLI does not write a change that
  would go over either of the limits. The panel accepts the same number of lines and up to 256 addresses for each, which
  is how many the root script keeps for a name.
- `install.sh` checks the whole file. On connect, only the `split` and `route` lines of the connecting profile are
  checked.
- The old `install.sh` will not accept the new format. To go back to an older version, the `split` and `route` lines are
  deleted.

The file is written by the user but also read by root, so a value is first checked as a whole against a regular
expression with the ASCII characters listed one by one, and only then gets into arithmetic, with an explicit base `10#`.
Bash evaluates array indexes inside `(( ))`: without such a check, the string `10.0.0.0/a[$(command)]` would run the
command as root.

### New files of the system part

| File in the project | Installed to | Purpose |
|---|---|---|
| `system/openfortivpn-profiles.sh` | `/usr/local/lib/`, 644 | parser and checks; the CLI and `install.sh` take it from the plugin |
| `system/openfortivpn-split` | `/usr/local/lib/`, 755 | `prepare`, `up`, `apply`, `refresh`, `down` |
| `system/openfortivpn-split@.service` | `/etc/systemd/system/` | oneshot: `apply %i` |
| `system/openfortivpn-split-refresh@.service` | `/etc/systemd/system/` | oneshot: `refresh %i` |
| `system/openfortivpn-split-refresh@.timer` | `/etc/systemd/system/` | every 45 s |
| created by `install.sh` | `/etc/openfortivpn/split-source`, 644 | the user and the path of their profile file |

The root script sources only the copy of the parser in `/usr/local/lib`: the user can change the files of the plugin. It
reads the profile file as the user (`timeout 5 setpriv --reuid=<user> … -- head -c 65537 <file>`): a link to someone
else's file does not get it read with root rights, and a FIFO does not hang the script.

### Units

- Drop-in `saml.conf`: `Wants=openfortivpn-split-refresh@%i.timer` in `[Unit]`,
  `ExecStartPost=/usr/local/lib/openfortivpn-split up %i`, `ExecStopPost=/usr/local/lib/openfortivpn-split down %i`,
  `TimeoutStopSec=20s`: 15 s of waiting for the lock in `down` and time to clean up. The default on Omarchy is 5 s.
- The timer: `BindsTo=openfortivpn@%i.service` and `After=openfortivpn@%i.service`. `Wants=` starts it, `BindsTo=` stops
  it. The interval is 45 s, `AccuracySec=5s`: by default, up to a minute would be added to each interval.
  - pppd closes the tunnel after 4 echo requests without a reply, sent one every 30 s: 120 s after the connection is
    lost.
  - TCP repeats a lost packet with a doubling pause, so after the route is back the tunnel stays silent for up to as
    many seconds again as it has been silent. The route to the gateway has to be back in less than 60 s.
  - In the network namespace: with the route back after 47 s the tunnel revived at second 52, with the route back after
    70 s at second 105.
- `openfortivpn-split-refresh@.service`: `SyslogLevel=notice` and `LogLevelMax=notice`, so that a run every 45 s does
  not fill the journal; the messages of the script stay in it.
- Both oneshot units: `PartOf=` and `After=openfortivpn@%i.service`, `TimeoutStartSec=45s`. Disconnecting the VPN stops
  them first, then the tunnel. They do not get `Requires=` or `BindsTo=`: starting `apply` would bring the VPN up.
- `openfortivpn-split@.service`: `StartLimitIntervalSec=0`, so that a series of `routes add` does not run into the limit
  of 5 starts in 10 s.
- The root script does not call `systemctl start` and `systemctl stop`: inside `ExecStartPost` that is a deadlock.
  `down` of a managed tunnel calls only `systemctl reset-failed` for both oneshot units: a failed change does not stay
  in `systemctl --failed` after the disconnect.

### Commands of the root script

- `prepare <profile>` — called by the wrapper before openfortivpn starts. Removes what is left of the previous run if
  its owner is not active, writes the mode down and prints `legacy` or `managed`.
  - `legacy`: there is no profile file, no section of the profile, or no `split` in the section.
  - Error: the file exists but cannot be read, or the section has an invalid `split` or `route`. A line `ERROR:  …`,
    code 1, the connection does not start.
  - Error: another profile is connecting or connected, and at least one of the two is `managed`. `ppp0` goes to the
    first one, and the `up` of any profile changes `ppp0`. Usually `fortivpn up` stops the other tunnel; two
    `fortivpn up` at the same time or `systemctl start` can start both. All starts go through `prepare` under the lock,
    so the second one sees the state of the first. Two `legacy` profiles start as before.
- `up <profile>` — `ExecStartPost`.
  - `legacy`: the current `resolvectl domain ppp0 ~.`, code 0 whatever its result.
  - `managed`: sets `net.ipv4.conf.ppp0.rp_filter=2`, writes down the address of the VPN gateway and the local address
    of the connection to it, sets `default-route no` at once for split, then applies the list. An error stops the unit
    and is visible in `fortivpn status`.
- `apply <profile>` — applies the file to the active managed tunnel.
- `refresh <profile>` — asks DNS again for the applied list; does not read the user's file. First repairs the `/32` to
  the gateway (step 6 of "Applying"). For `legacy` it does nothing, code 0.
- `down <profile>` — `ExecStopPost`, also after a failed start. Deletes its own routes on all interfaces and the state
  directory. If another active profile owns the routes, deletes only its own directory.

The lock `/run/openfortivpn-split/.lock` (the name with a dot cannot coincide with the directory of a profile called
`lock`):

- All commands wait for it for up to 15 s (`flock -w`). `down` cleans up without it if the wait was in vain. In `legacy`
  mode, `up`, `refresh` and `down` do not take the lock; `apply` takes it and ends with an error, the CLI does not start
  it in this mode.
- The user's file is read under the lock, so that an outdated list is not applied. Child processes do not inherit the
  descriptor of the lock.
- After getting the lock, `apply` and `refresh` compare `InvocationID` and the activity of the unit with the state. If
  they do not match or there is no state, they change nothing, code 1.
- On SIGTERM, `up`, `apply` and `refresh` roll back. After the last check (step 9 below) a signal no longer undoes the
  change.

### Applying

Steps 2–5 concern `split = true`: in full mode names are not asked for.

1. Check the list, take a snapshot of the plugin's routes and of the DNS settings on `ppp0`.
2. Get the DNS servers of `ppp0` from `resolvectl dns ppp0`. If there are names but no servers, that is an error.
3. Set `default-route no`, so that on connect the other names do not go to the VPN while the names are being asked for.
   Add the `/32` to the gateway (step 6) if the interface of the connection has a way to it. Add a `/32` for the DNS
   servers of the VPN: without them, the queries to these servers would leave through the physical interface. On a
   change from full mode, the domain `~.` stays until step 7: until step 8 the `/1` halves are in effect too, so queries
   to a public DNS server of the physical network would go into the tunnel anyway. DNS and traffic leave the VPN
   together, after 10 s at the latest.
4. Ask for the names with `dig -b <address of ppp0> @<server> A +time=2 +tries=1`, for at most 10 s in total. Before
   each query, check that the route to the server goes through `ppp0`; if it does not, the server is not asked. After
   `ppp0` has disappeared, binding to its address fails, and the name does not leave through the physical interface. Up
   to 32 parallel processes share the names, each asks for its own one after another. If no server has replied and the
   name has no addresses yet, the process asks for it again after all its names and until the end of these 10 s: the
   packet may have been lost. If a process has several silent names, there may not be enough time for the rest. The
   first name is chosen at random, so their turn comes in one of the next refreshes. After NXDOMAIN and after an answer
   without an address, the next server is asked: an application may get the answer of any of them. If none of them has
   an address, the question is not repeated. A name without an address gives a warning: a name that was added for the
   sake of its subdomains may have no record of its own.
5. Drop the forbidden ranges, the address of the VPN gateway and the address of the physical gateway from the answers.
6. Add the missing routes. In full mode: the `/32` to the gateway, a check with `ip route get`, then the two `/1`
   halves. The next hop for the `/32` is the one through which packets to the gateway go past `ppp0`: that of the route
   with the longest prefix, except the plugin's routes (`ip route show match <gateway>`). The default route is taken
   when there is no more specific one. The routes of the interface that has the local address of the connection
   (`ip addr show to <address>`) are considered first, except routes with `linkdown`: another network will not bring
   back the answers to this address. If only the plugin's `/32` is left on this interface, it does not change. If even
   that is gone, the connection is interrupted or dead: split removes the `/32`, full mode takes the best of the other
   routes, because without the `/32` the `/1` halves would cover the gateway.
   The `onlink` flag is kept: without it the kernel will not accept a router outside the networks of the interface. If
   the default route has `onlink`, its router needs a `/32` of its own too, even when packets to the gateway go through
   another one: otherwise the `/1` halves would send the packets to it into the tunnel.
7. Set the domains and `default-route` on `ppp0`. If they have changed, flush the cache with `resolvectl flush-caches`.
8. Delete the plugin's routes that are no longer needed. On leaving full mode: first the two `/1` halves, then the `/32`
   to the gateway.
9. Check with `ip route get` that the address of the VPN gateway and the physical gateway do not go through `ppp0`.
10. Write the state. On a failure in steps 2–10, restore the routes and DNS from the snapshot in reverse order.

Routes are added with the command `ip route add <network> dev ppp0 proto 213`, and not with `replace`: `replace` would
overwrite a foreign route, for example that of a Docker network. Before adding, the script looks for a route with the
same prefix and any metric. If there are several such routes, the first one in the output of `ip`, with the lowest
metric, counts: packets follow it.

- the route already goes through `ppp0`, or it is the `/32` to the gateway through any physical interface — it is used
  and not counted as the script's own;
- a foreign route coincides with a subnet or an address from the list — an error with the text of this route;
- a foreign route coincides with an address received from DNS — the address is skipped with a warning;
- a foreign route leads to a part of a subnet from the list (`ip route show root <subnet>`), for example a Docker
  network — the subnet is applied, and the warning names this part: it goes past the VPN. There is no error, otherwise
  the VPN would not connect because of a running container;
- an address from the list belongs to the machine itself — the route is added, and the warning says that the traffic
  does not go through the VPN: the kernel looks at the `local` table before the others.

The address of the VPN gateway is taken from the established TCP connection of the openfortivpn process of this unit
(`ss -Htnp`), without loopback: on `127.0.0.1:8020` openfortivpn accepts the SAML login. The name of the gateway may
resolve to several addresses, so DNS is not suitable for this. The local address of the connection is taken from the
same place.

Both managed modes need the script's own `/32` to the gateway (added after the last code review). If the VPN runs over
Wi-Fi and a cable is plugged in, the default route moves to the cable, while the connection to the gateway stays with
the Wi-Fi address. Without the `/32` its packets go out through the cable, and the tunnel dies although the Wi-Fi works.
Before, split had no such route, and this gave two properties:

- After a change of the router or of the address, the path to the gateway followed the routing table at once. Now it
  does so at the next `refresh` at the latest. When the interface is down or has lost its last address, the kernel
  itself deletes the `/32`.
- A list that covers the gateway was rejected by the last check with `ip route get`. Behind the `/32` it does not see
  such a subnet, so the script looks for the gateway inside every subnet of the list: the rule is the same as before.

The addresses of a name add up until the disconnect or until the name is removed from the list, up to 256 per name. A
change of the DNS answer adds the new address within a minute and does not break the connections to the old one. If DNS
has not replied, the previous addresses stay. When the list with the addresses no longer fits into 2048 routes, the
oldest addresses that are not in the latest DNS answer are deleted. An address shared by several names is counted once.

### `fortivpn check [--profile P] <address> [--json]`

- Accepts a name, an IPv4 address, `host:port` and a URL. The default port is 443, for `http://` it is 80. The user
  name, the path and the parameters of a URL are dropped and not printed.
- Without an active tunnel it ends with an error and sends nothing. With `--profile` also if another profile is
  connected. The panel always passes the profile: between its polls the profile could have been switched in a terminal,
  and the name would go to the DNS servers of another network.
- Asks the DNS servers of `ppp0` for the name. Before the query it checks that
  `ip route get <dns> from <address of ppp0>` shows `ppp0`, and calls `dig -b <address of ppp0>`: after the interface
  has disappeared, binding to its address fails. It asks the servers in turn until one has an address, like the root
  script. If another server before that one answered NXDOMAIN or without an address, it warns: an application may get
  that answer. If none has an address, it shows the first such answer as it is, including NXDOMAIN.
- Checks TCP with `curl --interface 'if!ppp0' --noproxy '*' --connect-timeout 5 --max-time 6 -t NONE=1
  telnet://<IP>:<port> </dev/null`, at most four addresses. The socket is bound to `ppp0`, so the check does not depend
  on the routing table. Success is a non-zero `time_connect` from `-w`, not the exit code; TLS and the certificate are
  not checked.
  - Without `-t`, curl waits after the connection until the server closes it: the end of stdin does not end a telnet
    session.
  - curl rejects an unknown telnet option right after the connection, without having sent any data: code 48,
    `time_connect` is already non-zero. `--max-time` limits the check in case another version of curl behaves
    differently.
  - The answers arrive through `ppp0` while the route to the address goes through the physical interface, so the
    resulting `rp_filter` for `ppp0` must be 2: with 1 the kernel drops the answer, and `check` sees a timeout.
- Shows separately where an ordinary application would go now (`ip route get`). If at least one address goes out
  directly, the result is "direct".
- With split on, it says when the list does not cover the name: applications will not ask the DNS server of the VPN for
  it, even if the address falls into a subnet from the list.
- Does not save a rule. With split on, it prints a ready command if the address goes out directly or the list does not
  cover the name: `fortivpn routes add …`, or, if the value is already in the file, `fortivpn routes apply …`, which
  asks DNS again. In the full tunnel it suggests nothing: the list is not used there.
- JSON: `{target, host, port, dns: {status, servers, addresses}, tcp: {ok, address, error}, path: "vpn"|"direct"|null,
  listed: true|false|null, fix: "add"|"apply"|null}`. `listed` tells whether the applied list covers the name; `null`
  for an address and without split.
- Code 0: TCP is established; 1: it is not, or there was an error.

### `fortivpn routes` and `fortivpn split`

```
fortivpn routes list   [--profile P] [--json]
fortivpn routes add    [--profile P] <name|IPv4|subnet|host:port|URL>
fortivpn routes remove [--profile P] <value>
fortivpn routes apply  [--profile P]      # apply a file that was edited by hand
fortivpn split on|off  [--profile P]
```

- Without `--profile` the active profile is taken, then the only one; otherwise a choice on the terminal or an error.
- Adding a value again does not change the file, code 0. Removing a value that is not there does not change the file,
  code 1.
- After applying, prints the warnings of the root script to stderr (`Warning: …`): a name without an address, a foreign
  route to the address of a name. The code is 0.
- `routes list --json`: `{profile, split, pending, routes: [{value, kind, addresses}]}`. `pending`: `""`, `"apply"` —
  the file differs from what is applied, `"reconnect"` — a reconnect is needed.
- The commands that change the file, and `routes apply`, compare the installed parser, `openfortivpn-split`, wrapper,
  `saml.conf` and new units with the copies in the plugin, and `split-source` with the path of the profile file. If
  there is a difference, they ask to run `install.sh` and neither change nor apply the file.
- `fortivpn status --json` gets the field `mode`: `"full"`, `"split"` or `null`.

### Public IP

In split, the request to Cloudflare goes with `--interface 'if!ppp0'`, the address of the VPN is visible, and the label
in the panel is "Внешний IP через VPN" ("Public IP through the VPN"). In the other modes the request is the same as
before, not bound to an interface.

### Limits

- A profile has at most 1024 `route` lines, the profile file is at most 64 KiB long. Together with the current addresses
  of the names, the DNS servers of the VPN and the route to the gateway, the list gives at most 2048 routes; more is an
  error on connect or apply. To be reconsidered when a list comes close to these numbers.
- A DNS query from the root script and from `check` is bound to the address of `ppp0`, not to the interface. If the
  route to the server disappears while `ppp0` stays, then in the milliseconds between the check of the route and the
  sending the query leaves through the physical interface.
- If another network has announced a name from the list as its DNS domain (NetworkManager accepts a domain from DHCP),
  systemd-resolved asks both its servers and the servers of the VPN for the names of this domain at once and takes the
  first successful answer. If the domain of the network is longer than the name from the list, only its servers are
  asked (man systemd-resolved, "Protocols and Routing"). This cannot be prevented without changing a foreign interface.
  In the full tunnel, also without `split`, the domain `~.` is shorter than any other, so there only the servers of the
  network are asked for its domain. There is no warning: the network may change after the list is applied, and
  `resolvectl domain` shows the domains of all networks. To be reconsidered if the domains of networks begin to coincide
  with the list.
- IPv6 stays direct, as it is now in the full tunnel. If a saved name has an AAAA record, an application may go out
  directly; `check` warns about this. To be reconsidered when corporate names get AAAA records.
- An application with its own DNS or DoH does not see the corporate answers. Subnets work for it, names with different
  internal and external addresses do not.
- If a change of the list or of the mode changes the path to an address, the connections already open to it break.
  Checked in the network namespace when a subnet is added and removed.
- After the tunnel breaks off, corporate addresses go through the physical interface, as without the VPN.
- When the network changes and the local IP is a different one, the connection of the tunnel does not survive in any
  mode, a reconnect is needed. If the address is the same, the managed mode restores the route to the gateway within a
  minute.
- The tunnel does not move from Wi-Fi to a cable: the connection lives as long as the network in which it was
  established is there. After that network disappears, a reconnect is needed, even if another network works.
- If the interface of the connection still has its address but the network behind it does not work, other programs
  cannot reach the address of the gateway either until the tunnel ends (pppd, after 120 s). When the carrier is lost,
  the next `refresh` removes the route.

## What Goes Where

- **Implementation Steps**: the code, the tests and the README of this repository.
- **Post-Completion**: the installation on the machine, the destination list of the profile, the check of the live
  tunnel — only with the user's permission.

The repository is public. Names, addresses and gateways of the real corporate network are not written into the plan, the
code, the tests or the README: the examples use `example.com` and `192.0.2.0/24`. The real values are kept outside the
repository.

## Implementation Steps

### Task 1: Confirm the assumptions on the target machine

**Files:**
- Modify: `docs/plans/20261210-split-tunnel.md`

Only reading and a temporary network namespace; the live tunnel does not change. This needs a session with a working
Bash in the real network namespace of the machine.

- [x] run `bash tests/fortivpn.test.sh` and `node --test tests/`, write down the initial result
- [x] `openfortivpn --version` and `man openfortivpn`: is there an argument `--set-routes=<bool>`; if not, set
  `set-routes = 0` in a separate configuration file in `/run`
- [x] check that `resolvconf` exists and belongs to systemd, and that `resolvectl dns ppp0` shows the servers of the VPN
  (while the tunnel is up)
- [x] check whether `dig` is installed and by which package; that `proto 213` is not taken in `rt_protos`
- [x] while the tunnel is up, check the maximum of `rp_filter` for `all` and `ppp0`: 2 is expected. The value 1 only for
  `all` is no obstacle
- [x] in `unshare -Urn`, check that `curl --interface 'if!…' telnet://…` without root reaches an address without a route
  through this interface, sends no packets through the other one and gives a non-zero `time_connect`
- [x] write the results into this plan without addresses and names of the corporate network, change the affected tasks

Results (2026-12-10, the tunnel is up, mode without `split`):

- Initial tests: `tests/fortivpn.test.sh` — 321 passed, 0 failed; `node --test tests/` — 32 pass, 0 fail.
- `--set-routes=<0|1>` is in `--help` and in the man page of openfortivpn 1.24.1; when it is repeated, the last value
  counts. A separate configuration file in `/run` is not needed.
- `resolvconf` is a link to `resolvectl` from the package `systemd-resolvconf`. openfortivpn passes the servers through
  it, `resolvectl dns ppp0` shows two servers of the VPN, the route to both goes through `ppp0`.
- The gateway sends a DNS suffix too. `resolvectl domain ppp0 …` replaces it: now only `~.` is left on `ppp0`.
- `dig` is not installed, the package `bind` from `extra` provides it. `proto 213` is not taken in `rt_protos`,
  `ip route` adds and selects routes with it.
- `rp_filter`: `all` — 1, `ppp0` — 2, maximum 2.
- `curl --interface 'if!ppp0' telnet://…` without capabilities reaches an address without a route through `ppp0`, 0
  packets on the physical interface, `time_connect` is non-zero. With a maximum `rp_filter` of 1 there is a timeout.
  After `ppp0` is deleted, curl ends with code 45, `dig -b <address of ppp0>` with code 9.
- ⚠️ With `</dev/null`, curl does not end after the connection until `--max-time`. The command in the section
  `fortivpn check` has been changed: `-t NONE=1` and `--max-time` were added.
- ⚠️ While the tunnel is up, the physical default route stays in the table. The Context section has been corrected.

### Task 2: Shared parser of the profile file

**Files:**
- Create: `system/openfortivpn-profiles.sh`
- Create: `tests/split.test.sh`
- Create: `tests/assert.sh`
- Modify: `install.sh`
- Modify: `tests/fortivpn.test.sh`

- [x] write tests: the old format without changes, `split`, `route`, comments, CRLF, a line before the first profile, a
  repeated `split`, an unknown key, `route` after an invalid profile line, a UTF-8 locale with non-ASCII characters
- [x] write tests for the check of values: names, IPv4, the limits of the prefix, host bits, forbidden ranges
- [x] write tests for malicious input: a command substitution in an octet and in a prefix is not executed; a leading
  `-`, `10.0.0.256`, `08`
- [x] move the parser from `install.sh` to `system/openfortivpn-profiles.sh`, add `split` and `route`
- [x] switch `install.sh` to the shared parser; keep the texts of the existing errors
- [x] run tests - must pass before task 3

Results (2026-12-10): `tests/split.test.sh` — 315 passed, `tests/fortivpn.test.sh` — 333 passed,
`node --test tests/` — 32 pass; no failures.

- Functions of the parser: `profiles_parse` (the whole file), `profile_settings <name>` (`split` and `route` of one
  profile), `check_route <value>`. The contract on the results is described at the start of the file and before each
  function.
- The `assert_*` checks were moved from `tests/fortivpn.test.sh` to `tests/assert.sh`: all bash tests need them.
- When one profile is read, an unrelated line in its section gives a warning in `PROFILES_WARNINGS`, and the calling
  command prints it. `split` and `route` under a repeated line of the same profile are an error.
- ⚠️ `head -c 65536` in Task 4 may cut off the last value, and the rest would pass the check: `corp.example.com` would
  become `corp.example.co`. The script reads one byte more and rejects a file longer than 64 KiB.

### Task 3: Changing the profile file

**Files:**
- Modify: `system/openfortivpn-profiles.sh`
- Modify: `tests/split.test.sh`

- [x] write tests: add, remove, switch `split`; the comments, the order, the permissions of the file and the
  neighbouring profiles are kept
- [x] write tests for errors: no profile, the file is not writable, the file is a symbolic link (its target is changed)
- [x] write tests for restoring: the file was not changed — it is restored; somebody else changed it — it is left
- [x] implement the functions that change and restore: a temporary file next to it, `mv`. The calling command holds the
  lock
- [x] run tests - must pass before task 4

Results (2026-12-10): `tests/split.test.sh` — 430 passed, `tests/fortivpn.test.sh` — 333 passed,
`node --test tests/` — 32 pass; no failures.

- Functions: `profiles_add_route`, `profiles_remove_route`, `profiles_set_split` with the arguments
  `<file> <profile> <value>`, and `profiles_restore <file>`. The contract is described before them in the parser file.
- `PROFILES_CHANGED` is empty if the file already was as requested. `profiles_restore` undoes the last call; after a
  call without a change and after an error it does nothing.
- The calling command holds the lock and ignores INT, TERM and HUP (`trap ''`) from the change to the end of the
  restore.
- Instead of `PROFILE_FOUND`, `profile_settings` sets `PROFILE_LINE`: the line number of the profile, empty without a
  section.
- The new text changes places with the file (`mv --exchange`), then the file taken out is compared once more. If an
  editor saved the file between the comparison and the replacement, its text is put back, and the command ends with an
  error. If the file was saved once more during the restore, the new text stays in a temporary file, which the error
  names.
- ⚠️ Where the exchange is not supported (NFS, coreutils older than 9.5), such a save in the milliseconds between the
  comparison and `mv` is lost. The command notices an earlier one and does not touch the file.

### Task 4: Root script — calculation, applying and rollback

**Files:**
- Create: `system/openfortivpn-split`
- Modify: `tests/split.test.sh`

- [x] write tests for the calculation: the set for `split = true` and `split = false`, the filter of DNS answers, a name
  without an address, the accumulation of addresses
- [x] write tests for the order: the `/32` to the gateway before `/1` on entering full mode and after it on leaving, the
  reverse order in a rollback
- [x] write tests for a foreign route: coincides with a subnet — an error, with an address from DNS — a warning, already
  on `ppp0` — accepted
- [x] write tests for the rollback: a failure of each of the `ip` and `resolvectl` commands, the gateway ended up behind
  `ppp0`, SIGTERM in the middle
- [x] write tests for finding the gateway in the output of `ss`: loopback and a foreign process are skipped
- [x] implement the paths from the environment, reading the file as the user, `apply` with a snapshot and a rollback
- [x] run tests - must pass before task 5

Results (2026-12-10): `tests/split.test.sh` — 665 passed, `tests/fortivpn.test.sh` — 333 passed,
`node --test tests/` — 32 pass; no failures.

- The format of the state (`gateway`, `applied`) and the rule "a route with `proto 213` is the script's own" are
  described at the start of the script. The state holds no list of its own routes: after a SIGKILL the next run finds
  them by `proto 213`.
- Before each step the script writes down the command that undoes it. Any exit before the state is written runs these
  commands in reverse order and compares the routes and DNS with the snapshot.
- The rollback test repeats applying for five transitions, and in each of them every call of `ip` and `resolvectl` in
  turn fails, dies after it has done its work, and is met by SIGTERM.
- `OPENFORTIVPN_RUN_DIR`, `OPENFORTIVPN_ETC_DIR`, `OPENFORTIVPN_PROFILES_LIB` set the paths; the programs are taken from
  `PATH`.
- `split-source` has two lines: the user and the absolute path of the profile file (Task 8 creates it like this).
- The script's own route to the gateway through the previous next hop is changed with the command `ip route change`:
  between a deletion and an addition, the packets of the tunnel would go into the tunnel.
- At most 1024 routes are applied (2048 after the external code review), at most 32 names are asked for at the same
  time.
- `find_gateway` is ready and tested, `up` will call it (Task 5). The check of `mode` and `InvocationID` in `apply` is
  Task 5 as well: for now `apply` requires only the file `gateway`.
- One manual run with the real `ip` and `dig` in `unshare -Urn`: the routes, the rollback and a change of the gateway
  work.
- ⚠️ `resolvectl` wraps long output at 80 characters, the script reads all the lines.
- ⚠️ The real `runuser` has not been checked: it needs root. It opens a PAM session on each read of the file. If that is
  a nuisance in the journal or in logind, the replacement is `setpriv --reuid … --init-groups`.

### Task 5: Root script — life cycle of the tunnel

**Files:**
- Modify: `system/openfortivpn-split`
- Modify: `tests/split.test.sh`

- [x] write tests for `prepare`: no file, no section, no `split` — `legacy`; an error in another profile's section does
  not matter; an error in its own section and an unreadable file — code 1; what is left of the previous run is removed
- [x] write tests for `up`: `legacy` ends with code 0 when `resolvectl` fails; `default-route no` before the names are
  asked for; `split` deleted during the login — full managed mode
- [x] write tests for `refresh`: a new address, silent DNS, the repair of the `/32` to the gateway, `legacy`
- [x] write tests for `down`: a repeated run, no state, the owner is another active profile
- [x] write tests for the lock: another `InvocationID`, a lock that is taken, `down` waited in vain, the profile file is
  a FIFO
- [x] implement `prepare`, `up`, `refresh`, `down` and the lock
- [x] run tests - must pass before task 6

Results (2026-12-10): `tests/split.test.sh` — 826 passed, `tests/fortivpn.test.sh` — 333 passed,
`node --test tests/` — 32 pass; no failures.

- A new state file `mode`: `legacy|managed <InvocationID>`. `prepare` and `up` take the ID from the variable
  `INVOCATION_ID`, which systemd sets, `apply` and `refresh` from `systemctl show`.
- The routes belong to the profile that has the file `gateway` and whose run is still going on: the unit is `activating`
  or `active`, `InvocationID` matches. A profile that waits for the login does not own the routes.
- The lock is descriptor 9 of the script. Programs and subshells are started with `9>&-`; the stubs of the tests check
  that they did not get the descriptor. Only root can access the lock file: whoever opened it could hold the lock.
- The user's file is read through `setpriv` and not `runuser`: the latter opens a PAM session, that is, a login of the
  user in logind, the journal and lastlog. `refresh` does not read the file, so the timer would not have created such
  records before either.
- The DNS cache is flushed only after a change of the domains or of `default-route`: an ordinary `refresh` does not
  touch it.
- `default-route no` is set before the names are asked for in any transition to split, not only in `up`.
- One manual run with the real `ip`, `flock`, `setpriv` and `sysctl` in `unshare -Urnm --map-auto`: the full cycle from
  `prepare` to `down`, a link to a file of root is not read.
- ⚠️ `TimeoutStopSec` of the unit on the machine is 5 s, less than the wait for the lock. On SIGTERM `down` stops
  waiting and cleans up at once; another 5 s are left until SIGKILL. Decide in Task 7 whether the drop-in needs a
  `TimeoutStopSec` of its own.
- ⚠️ For Task 7: `prepare` prints only the mode to stdout, the messages go to stderr; the wrapper passes `INVOCATION_ID`
  to it and lets stderr through to the journal. `up` without the file `mode` behaves like `legacy`.
- ⚠️ For Task 8: `split-source` and the parser are installed before the wrapper, without them `prepare` would end with
  an error for profiles without `split` too.
- ⚠️ Not checked: the real `systemctl`, `resolvectl`, `ss -p` and a start from systemd.

### Task 6: Checking the routes in a separate network namespace

**Files:**
- Create: `tests/split-netns.test.sh`
- Modify: `system/openfortivpn-split` (was not needed: the stand found no errors)

- [x] build the stand: a physical interface, `ppp0`, a DNS server and a TCP server on each side, a connection to the
  gateway, packet counters
- [x] check split: the subnet and the name go through `ppp0`, the rest directly, the main route has not changed
- [x] check split → full → split on the fly: the connection to the gateway does not break; a change of the DNS answer
  through `refresh`
- [x] check full mode: delete the `/32` to the gateway, change the physical gateway — `refresh` repairs the route
- [x] check the cleaning up: after `down` and after `ppp0` has disappeared, the table is the same as the initial one, a
  foreign route is in place
- [x] check the rollback on a failure in the middle of applying
- [x] without the right to use `unshare`, the test reports that it was skipped and ends with a separate code
- [x] run tests - must pass before task 7

Results (2026-12-10): `tests/split-netns.test.sh` — 202 passed in 10 s, `tests/split.test.sh` — 826 passed,
`tests/fortivpn.test.sh` — 333 passed, `node --test tests/` — 32 pass; no failures.

- The stand found no errors in `system/openfortivpn-split`, the script was not changed. The sensitivity was checked on
  13 broken copies of the script: the test catches 11, two behave like the original (an order that was the same anyway,
  and `replace` after the check of the table).
- Under load (5 times 24 copies of the test at once) all 120 runs passed.
- Both sides answer on any address and name themselves, so a wrong path is visible from the answer. The stand-in process
  exchanges a byte with the gateway every 0.5 ms: this also shows a route that is wrong only between two calls of `ip`.
- The skip code is 77: no right to use `unshare`, or a program is missing. For `dig` the message names the package
  `bind`.
- The test refuses to work in the network namespace of the caller and in a namespace that already has routes, and also
  if `resolvectl`, `systemctl` or `setpriv` are not replaced: the real `resolvectl` would change the DNS of the machine
  over D-Bus.
- The real `ss -p` and `pgrep` were checked together with the wrapper `openfortivpn-saml`: `find_gateway` finds the
  process under it.
- ⚠️ For Task 7: `connect` in this test calls `prepare` itself, then starts the real wrapper. When the wrapper begins to
  call `prepare`, the test has to pass it the path of the script from the project, and `connect` has to drop its own
  call.
- ⚠️ If the list covers the address of the gateway, the last check rejects the change. Until the end of the rollback the
  packets of the tunnel go into `ppp0` for a few milliseconds; the connection to the gateway survives this.
- ⚠️ Not checked: the real `resolvectl`, `systemctl`, `setpriv`, DNS routing in systemd-resolved and a real PPP
  interface.

### Task 7: Wrapper, units and polkit

**Files:**
- Modify: `system/openfortivpn-saml`
- Modify: `system/saml.conf`
- Modify: `system/50-openfortivpn.rules`
- Create: `system/openfortivpn-split@.service`
- Create: `system/openfortivpn-split-refresh@.service`
- Create: `system/openfortivpn-split-refresh@.timer`
- Modify: `tests/fortivpn.test.sh`
- Modify: `tests/model.test.mjs`
- Modify: `tests/split-netns.test.sh`

- [x] write tests for the wrapper with a replaced `prepare`: `legacy` — the same arguments as before, `managed` —
  `--set-routes=0` is added on every restart, an error of `prepare` — openfortivpn is not started
- [x] write tests for the files: the paths, `%i` instead of `%I`, `ExecStartPost`, `ExecStopPost`, `Wants=` for the
  timer, `BindsTo=` and `After=` of the timer, `PartOf=`, `After=`, `TimeoutStartSec=` of the oneshot units,
  `StartLimitIntervalSec=0`
- [x] write a test for the polkit rule in node: `wheel` can only `start` `openfortivpn-split@<profile>.service`; the
  other new units and actions are not allowed
- [x] change the wrapper, the drop-in and the rule, add the units
- [x] check a temporary copy of the units with `systemd-analyze verify`, with the path of the script from the project
  put in
- [x] run tests - must pass before task 8

Results (2026-12-10): `tests/fortivpn.test.sh` — 374 passed, `tests/split.test.sh` — 826 passed,
`tests/split-netns.test.sh` — 202 passed, `node --test tests/` — 36 pass; no failures.

- The wrapper calls `prepare` once, `OPENFORTIVPN_SPLIT` sets the program. The mode holds for all restarts of
  openfortivpn. Stopping the unit during `prepare` is a clean stop, not a failure; openfortivpn is not started.
- `connect` in `tests/split-netns.test.sh` no longer calls `prepare`: the real wrapper does that.
- `TimeoutStopSec=20s` is needed when the VPN has broken off by itself: `PartOf=` works only when the unit is stopped,
  and `down` may run into a `refresh` that waits for DNS for up to 10 s. According to the journal, openfortivpn stops in
  less than a second, so an ordinary disconnect will not take longer; a hung process will get SIGKILL after 20 s instead
  of 5.
- `systemd-analyze verify` on temporary copies: code 0 and empty output for all four units with the profile `work-old`.
  The debug output confirms `Wants=`, `BindsTo=`, `PartOf=`, `After=`, the timeouts and the profile `work-old` in the
  commands.
- The polkit test checks 19 actions on similar names of both units. The test catches weakened variants of the
  expression.
- ⚠️ For Task 8, the order matters for security. For `StartTransientUnit`, systemd 262 asks polkit with the same name
  and the action `start`. Only as long as the template with this name is installed is the user unable to create a unit
  of their own under an allowed name. `install.sh` installs the units before the polkit rule, `uninstall.sh` deletes the
  rule before the units and calls `systemctl reload polkit` in between: the command ends when polkit has reread the
  rules. polkit itself notices the deletion of the file within about a millisecond, so if this command fails, the
  uninstall goes on.
- ⚠️ Until Task 8, `install.sh` installs the new drop-in without the script it refers to: do not install this version.
- ⚠️ Not checked: starting the units in systemd, the timer firing, the rule in the real polkit.

### Task 8: Install and uninstall

**Files:**
- Modify: `install.sh`
- Modify: `uninstall.sh`
- Modify: `tests/fortivpn.test.sh`

- [x] write tests: the owners and permissions of the new files, the order (the scripts and units before the drop-in and
  the polkit rule; on uninstall the rule before the units), the contents of `split-source`, a repeated run
- [x] `install.sh`: install the new files and the package `bind` (it contains `dig`) if it is missing; do not restart an
  active tunnel
- [x] `uninstall.sh`: delete the new files, the units and `/run/openfortivpn-split`; keep the package `bind`
- [x] write a test for an uninstall after a partial install
- [x] run tests - must pass before task 9

Results (2026-12-10): `tests/fortivpn.test.sh` — 421 passed, `tests/split.test.sh` — 826 passed,
`tests/split-netns.test.sh` — 202 passed, `node --test tests/` — 36 pass; no failures.

- The order of the install: packages, `/etc/openfortivpn/*.conf`, the parser, `openfortivpn-split`, `split-source`, the
  three units, the wrapper, the drop-in, `daemon-reload`, the polkit rule. The uninstall: the tunnel, `*.conf`, the
  rule, the drop-in, the wrapper, the units, `split-source`, `openfortivpn-split`, the parser,
  `/run/openfortivpn-split`, `daemon-reload`, the package `openfortivpn`.
- `install.sh` calls `omarchy pkg add openfortivpn bind`: the command installs only the missing packages. If a package
  was not installed, the script ends before the first change of files.
- Of `systemctl`, `install.sh` calls only `daemon-reload`. The program `install` creates a new file in place of the old
  one, so a running wrapper of the previous version reads its own text to the end.
- `install.sh` rejects a relative `XDG_CONFIG_HOME` and a path with a line break: with such a `split-source` no profile
  would connect.
- The tests run copies of the scripts in which `/etc`, `/usr` and `/run` are replaced with a temporary directory. `PATH`
  contains only stubs and links to 14 harmless programs; a command without a stub is a test failure, even if the script
  hides its output.
- The install, the update and the uninstall are interrupted at every call of `sudo`. After each interruption the
  installed `prepare` accepts a profile without `split`, the polkit rule is not left without the units, and
  `uninstall.sh` deletes all files.
- The test was checked on eight broken copies of the scripts, all were caught.
- ⚠️ For Task 9: the set of files to compare with the plugin is `TARGETS` in `tests/fortivpn.test.sh`.
- ⚠️ If an update is interrupted between the wrapper and the drop-in and a profile already has `split`, the tunnel comes
  up without routes until `install.sh` is run again. This does not concern profiles without `split`.
- ⚠️ Not checked: the real `sudo`, `pacman`, `systemd` and `polkit`, an interruption inside a single call of `install`.

### Task 9: The commands `fortivpn routes` and `fortivpn split`

**Files:**
- Modify: `bin/fortivpn`
- Modify: `tests/fortivpn.test.sh`

- [x] write tests for the choice of the profile and the output of `list`, including JSON and the three values of
  `pending`
- [x] write tests for a change in the states: disconnected, connecting, `legacy`, `managed`
- [x] write tests for failures: applying failed — the file is restored, the reason is printed, code 1; `routes apply`
  does not restore the file; the system part differs from the plugin
- [x] write tests for simultaneous work: two commands, an edit of the file while it is being applied, INT and TERM
  during the wait
- [x] implement the commands, the user's lock, the field `mode` in `status --json` and the help
- [x] run tests - must pass before task 10

Results (2026-12-10): `tests/fortivpn.test.sh` — 706 passed, `tests/split.test.sh` — 826 passed,
`tests/split-netns.test.sh` — 202 passed, `node --test tests/` — 36 pass; no failures.

- The contract for the panel: code 1 — one line `Error: <reason>` in stderr, stdout is empty; code 0 — only lines
  `Warning: <file>:<line>: …` in stderr. After `--` an argument of the command is always a value, not an option.
- `split` in `routes list --json` is `true` or `false`; `false` also without a `split` line. `addresses` are sorted, and
  only the names of a connected managed tunnel have a non-empty list. A repeated `route` line is shown once.
- No profile file or no section of the profile: `routes list` shows an empty list, which is how the root script
  understands them; the commands that change the file end with an error.
- `pending` for `legacy` is `"reconnect"` only if the file has a `split` line. During the login in `legacy` mode it is
  the same: the mode is already fixed.
- `up` has already read the list but the tunnel is still coming up (the file `gateway` exists): the unit applies the
  change, systemd starts it after the connect.
- Besides the files of the system part, `split-source` is compared: otherwise the CLI would change one file and root
  would apply another. `routes apply` makes the same check. The polkit rule is not compared: its directory is closed to
  the user.
- Only the name or the address is taken from a URL; the user name, the port and the path do not get into the file or the
  messages.
- The tests run the CLI through the link in `~/.local/bin` on a temporary machine after the real `install.sh`. The stub
  of `systemctl` runs the functions of the installed root script without routes. Of 22 broken copies of the CLI, all
  were caught.
- ⚠️ If `fortivpn` is killed with SIGKILL, the `systemctl` it has started holds the lock until applying ends. A failure
  of applying after that does not restore the file: `pending` becomes `"apply"`.
- ⚠️ Not checked: the real `systemctl`, polkit and journal, applying by the real root script at the command of the CLI.

### Task 10: The command `fortivpn check`

**Files:**
- Modify: `bin/fortivpn`
- Modify: `tests/fortivpn.test.sh`
- Modify: `tests/split-netns.test.sh`

- [x] write tests for parsing: a name, IPv4, a port, a URL with a user name and parameters, IPv6 and garbage — a clear
  error
- [x] write tests for the result: NXDOMAIN, a DNS timeout, a TCP refusal, success from the second address, curl code 48
  with a non-zero `time_connect` — success, the tunnel is disconnected, DNS does not go through `ppp0` — the query is
  not sent
- [x] implement the command with text output and JSON
- [x] in the network namespace, check an address without a rule: the connection goes through `ppp0`, there is not a
  single packet on the physical interface, neither to the target nor to the corporate DNS; after `ppp0` has disappeared,
  the check ends with an error
- [x] check that the profile file has not changed after `check`
- [x] run tests - must pass before task 11

Results (2026-12-10): `tests/fortivpn.test.sh` — 873 passed, `tests/split.test.sh` — 826 passed,
`tests/split-netns.test.sh` — 250 passed, `node --test tests/` — 36 pass; no failures.

- The contract for the panel: if stdout is not empty, it holds the result, code 0 or 1 tells about TCP, and stderr can
  only hold lines `Warning: …`. If stdout is empty, there is no result: code 1, one line `Error: <reason>` in stderr.
- `target` in JSON is `host:port` and not the text that was entered: that text may contain a password. Error messages do
  not repeat the input.
- `dns.status` is the answer of the server (`NOERROR`, `NXDOMAIN`, `SERVFAIL`) or `TIMEOUT`; for IPv4 it is `null`.
  `path` is `null` if there is nothing to connect to. `tcp.address` on a failure is the last address that was tried.
- The next DNS server is asked if the previous one has no address, also after NXDOMAIN (before the external code review
  NXDOMAIN was a final answer).
- Addresses from the forbidden ranges (`127.0.0.1` in a DNS answer) are visible in `dns.addresses`, no connection is
  made to them.
- The route to the DNS server is checked together with the address of the sender
  (`ip route get <dns> from <address of ppp0>`): otherwise an `ip rule` for this address would lead the query past the
  tunnel. Before each query and before the result is printed, the script compares the address of `ppp0`; another address
  or none is an error.
- The time limit: 4 s for a DNS query (one per server and one AAAA) and 6 s for an address. With two servers and four
  addresses that is 36 s, in practice up to 26 s.
- In the network namespace, `ppp0` is deleted before `dig` and `curl` are started and while they wait; the counter of
  the physical interface sees only the packets of the tunnel itself. Without `-b`, without `--interface` and without the
  check of the route the test fails. Of 21 broken copies of the CLI, all were caught, three of them after checks were
  added.
- ⚠️ `dig` is bound to the address, not to the interface. If the route to the DNS server moves away from `ppp0` while
  `ppp0` itself stays, then in the milliseconds between the check of the route and the sending the query leaves through
  the physical interface. Presumably this happens when a tunnel without `split` is disconnected, if openfortivpn
  restores the routes before `ppp0` disappears; this has been checked neither in the sources nor on the machine.
- ⚠️ `path` tells only about the route. A name outside the list with an address from a saved subnet gets `vpn`, although
  an application will ask ordinary DNS for it and may not get an address. After the code review, the field `listed`
  shows this.
- ⚠️ For Task 11: the timeout of the check process has to be more than 36 s, `pollWatchdog` with its 10 s is not
  suitable. The user's text is passed after `--`. The warning about IPv6 is only in stderr.
- ⚠️ Not checked: a live tunnel, the real `systemctl` and `resolvectl`.

### Task 11: Model and service of the plugin

**Files:**
- Modify: `Model.js`
- Modify: `Service.qml`
- Modify: `i18n/en.json`
- Modify: `i18n/ru.json`
- Modify: `tests/model.test.mjs`

- [x] write tests for parsing `routes list --json`, `check --json` and `mode`: correct output, garbage, output that is
  too large
- [x] write tests for the arguments: a value from the user does not become an option, no shell is used; the public IP is
  requested through `if!ppp0`
- [x] implement the functions in `Model.js`
- [x] add the processes of the list, of a change and of a check to `Service.qml`, with the error text. The process of a
  change does not fall under the poll timer; its timeout is 120 s, more than the wait for the lock and applying together
- [x] run tests - must pass before task 12

Results (2026-12-11): `node --test tests/` — 46 pass, `tests/fortivpn.test.sh` — 873 passed, `tests/split.test.sh` —
826 passed, `tests/split-netns.test.sh` — 250 passed; no failures. Of 20 broken copies of `Model.js`, all were caught.

The contract for the panel (`Service.qml`):

- `tunnelMode` is `"full"`, `"split"`, or `""` if the tunnel is not up.
- `showRoutes(profile)` selects the profile whose list is needed; `showRoutes("")` is called when the screen is closed.
  While a profile is selected, the list is read again with every status.
- `routes` is `{split, pending, routes: [{value, addresses}], warnings}`, or `null` while there is no list. If
  `routesError` is not empty, the last reading failed and `routes` may be outdated.
- `changeRoutes(profile, action, value)` — the actions are `"add"` (the text that was entered), `"remove"` (a value from
  the list), `"apply"`, `"on"`, `"off"`. `false` means that nothing was started: another change is running or the text
  is empty.
- `changing` — a change is running; `changeError` — the reason of a failure, `changeWarnings` — the warnings after a
  success; both refer to the profile `changeProfile`. After a successful change `checkResult` is reset: the route to the
  address may have become a different one. If the screen of this profile is closed by the end of the change, one
  notification reports a failure.
- `checkAddress(profile, text)` starts a check, `false` means that it was not started. `clearCheck()` interrupts it and
  clears the result; the panel calls it on leaving the screen.
- `checking`, `checkResult` — `{port, dns: {status, addresses}, tcp: {ok, address, error}, path, listed, fix, warnings}`
  or `null`. A `null` from JSON becomes `""`, except for `listed`. A failed connection is a result too (`tcp.ok` is
  `false`); `checkError` is the reason why there is no result. `warnings` holds the warning about IPv6. Disconnecting
  the tunnel clears the result.
- The error texts of the CLI are in English, without control characters, but may contain markup: display them only with
  `Text.PlainText`.

Decisions:

- Timeouts: the list — 10 s, a check — 60 s (36 s with two DNS servers, 4 s more for each further one), a change —
  120 s. Each process has its own timer.
- When the plugin is reloaded, Quickshell kills its processes with SIGKILL. The CLI that changes the list is started
  through `setsid --fork --wait`: only `setsid` dies, and the CLI carries the change or its undoing through to the end.
  For the same reason the timeout of 120 s ends only the waiting: `changeError` says that the change took more than two
  minutes and that the list shows its outcome.
- Of an entered URL, also one without `http://`, the scheme, the name and the port get into the command line. A subnet
  is passed as it is.
- A list with an error in even one entry is rejected as a whole, the previous one stays on the screen.
- The functions of `Model.js` (`routesOutcome`, `checkOutcome`, `changeOutcome`, `sameTunnel`, `tunnelMode`) decide what
  the end of a command and a new status mean; they are covered by tests.
- ⚠️ `Service.qml` itself is not covered by automated tests. The real file was run once by hand in a separate Quickshell
  without a screen, with a temporary `HOME` and stubs of the programs: the list, a change of the profile, errors, a
  change, a refusal, timeouts, the cancelling of a check, the end of Quickshell during a change.
- ⚠️ Not checked: the real `fortivpn routes`, `split` and `check` started by the service, and a live tunnel.
- An earlier bug was fixed after the code review: the shared timer `pollWatchdog` fired 10 s after a poll, and with a
  `refreshIntervalSec` of 5 or 10 it hit the start of the next one. Now each poll process has its own timeout.

### Task 12: Panel

**Files:**
- Modify: `Panel.qml`
- Modify: `Model.js`
- Modify: `i18n/en.json`
- Modify: `i18n/ru.json`
- Modify: `tests/model.test.mjs`

- [x] write a test: the key sets of `en.json` and `ru.json` are the same, and they have all the keys from QML
- [x] load the `omarchy-make-plugin` skill; make the input field the same way as in the built-in panels of Omarchy
- [x] add a button "Маршруты" ("Routes") to the profile row: it opens the screen of this profile and does not connect it
- [x] the screen of a profile: the split switch, the list with removal, the messages "a reconnect is needed" and "not
  applied" with the button "Применить" ("Apply"); while a change is running, the other controls are not available
- [x] the field "Проверить через VPN" ("Check through the VPN"): the DNS answer, the TCP result, the current path and a
  separate button "Добавить в <profile>" ("Add to <profile>"); without a tunnel the field is not available
- [x] while the field has the focus, the keys `d`, `r`, `o`, `l`, `c` enter text; `Esc` goes back to the profiles
- [x] add the new properties and functions to `pendingService`
- [x] check the QML: `omarchy plugin validate` — no remarks. `omarchy agent look plugin` did not show the panel: the
  displays are off, and without them it does not draw widgets that have a panel. Instead of it, a separate Quickshell
  without a screen, see below
- [x] run tests - must pass before task 13

Results (2026-12-11): `node --test tests/` — 53 pass, `tests/fortivpn.test.sh` — 873 passed, `tests/split.test.sh` — 826
passed, `tests/split-netns.test.sh` — 250 passed; no failures. The tests catch seven broken copies of the plugin files.

The list of profiles:

- The profile row has a button with the icon `md-routes` and the tooltip "Маршруты" ("Routes"). Keyboard: `→`, then
  `Enter`. A button with text next to "Отключить" ("Disconnect") and "подключается" ("connecting") would leave no room
  for the name.
- With split active, the label of the public address is "Внешний IP через VPN" ("Public IP through the VPN").

The screen of a profile, from top to bottom: the name and the state, errors and warnings, the switch, "reconnect" or
"not applied" with the button "Применить" ("Apply"), the check of an address, the list.

- `↑`/`↓` move through all rows, `Enter` presses, `Delete` or `x` removes a row of the list, `/` goes to the field, `r`
  refreshes, `Esc` goes back to the profiles, also from the field. In the field, `Enter` starts the check.
- Other letters do nothing on the screen: an address typed outside the field would disconnect the VPN at the letter `d`.
- The cursor remembers the value of a row and not its number: the list is read again while the screen is open.
- "Добавить в <profile>" ("Add to <profile>") adds the entered text without a check too: a subnet cannot be checked.
  After a success the field becomes empty, after a refusal the text stays. If the check has shown that the name is in
  the list but its address is not applied yet, the button "Применить список снова" ("Apply the list again") takes the
  place of this one.
- The field is available only if this very profile is connected: the VPN of another profile would answer differently.
  Without a tunnel, an address can be added only with the command `fortivpn routes add`.
- Editing the text interrupts the check and clears the result, and so does closing the panel.

How it was checked: the real `Panel.qml` and `Service.qml` in a separate Quickshell without a screen, with a temporary
`HOME`, stubs of the programs and a replacement for `KeyboardPanel` (the real one needs a layer shell). Screenshots of
18 states in English and 16 in Russian, key presses and mouse clicks. A list of 1024 lines opens in about a second.

- ⚠️ Not checked: the panel on a real screen and in the real shell, the real `KeyboardPanel` (closing with an animation,
  the window focus), rounded corners and light themes, right-to-left languages, the real CLI and a live tunnel.
- ⚠️ An earlier bug, not fixed: the key `l` in the list of profiles does not open the log. `PanelKeyCatcher` takes it
  for "right", and now it selects the button "Маршруты" ("Routes"); `Shift+L` opens the log.

### Task 13: Verify acceptance criteria

- [x] verify all requirements from Overview are implemented
- [x] check a profile without `split` and a profile without a section in the file: the openfortivpn arguments, the
  routes and the DNS command are the same as before the changes
- [x] run full test suite: `bash tests/fortivpn.test.sh`, `bash tests/split.test.sh`, `bash tests/split-netns.test.sh`,
  `node --test tests/`
- [x] check the scripts: `bash -n` and `shellcheck`

Results (2026-12-11): `tests/fortivpn.test.sh` — 873 passed, `tests/split.test.sh` — 826 passed,
`tests/split-netns.test.sh` — 250 passed, `node --test tests/` — 53 pass; no failures. `bash -n` — no errors for all ten
bash files, `shellcheck -x` — 12 SC2016 remarks of the level info.

- The code was compared with Overview, Solution Overview and Technical Details. No defects of the code were found, the
  code was not changed. Text of the plan that had fallen behind was corrected: the messages of the CLI in "Flow of a
  change", the lock in `legacy` mode, SIGTERM, the order of the steps of applying, the check of the route to the DNS
  server, the comparison of `split-source`, the limit of 1024 routes.
- The earlier behaviour was compared by running it: the `Exec*` lines from `saml.conf` of the `main` branch and of this
  branch were executed in identical network namespaces with stubs of openfortivpn, `resolvectl` and `systemctl`. Eight
  cases: no `split`, no section, no profile file, `route` without `split`, a name with a hyphen, two restarts of the
  login, a failed login, a failure of `resolvectl`. The arguments, the variables, the descriptors and the signals of
  openfortivpn, the call of `resolvectl`, all routing tables, `ip rule`, `rp_filter` and the output for the journal were
  the same. The comparison does tell apart a control profile with `split = true`.
- The `install.sh` of both branches creates identical `/etc/openfortivpn/*.conf` from one profile file without `split`.
- Differences for profiles without `split` that follow from the plan: the connection does not start if `prepare` ended
  with an error (the profile file cannot be read, there is no `split-source`, the lock is taken); every 45 s a `refresh`
  runs that does nothing; `TimeoutStopSec` is 20 s, the default on the machine is 5 s.
- The commands of the CLI were checked together with the real root script and the kernel for the first time, in the
  network namespace, once by hand: adding, removing, `split off` and `on`, `routes apply`, `check`, a refusal with the
  file, the routes and DNS restored. The connection to the gateway does not break on switching, `Model.js` parses the
  output of the CLI.
- ⚠️ Only a live tunnel can check: the start of the units and the timer in systemd, the rule in the real polkit, the
  real `resolvectl` and DNS routing in systemd-resolved, `setpriv` as root, `--set-routes=0` with the real openfortivpn,
  the panel in the real shell, sleep and a change of the network.

### Task 14: [Final] Update documentation

**Files:**
- Modify: `README.md`
- Modify: `manifest.json`

- [x] README (in English, as now): the format of the profiles, split, `check`, `routes`, limits, the public IP, the new
  files of install and uninstall, the new tests
- [x] README, the dependency `dig` (package `bind`): in Install — `install.sh` installs the package if it is missing,
  and what it is needed for (queries to the DNS server of the VPN for the names from the list and for `fortivpn check`);
  in Uninstall — the package stays
- [x] raise the version in `manifest.json`
- [x] move this plan to `docs/plans/completed/` (not in this task: the plan is moved after all the checks)

Results (2026-12-11):

- The version is 1.1.0: new features, the existing profiles and commands work without changes.
- The example output of `check` and the messages of the CLI in the README were produced by running the commands with the
  stubs from `tests/fortivpn.test.sh`, the example of the profile file was read with the real parser. The keys were
  compared with `Panel.qml` and `PanelKeyCatcher`.
- The limit about open connections was corrected: before, the plan claimed that they stay on their previous path.
- After the code review the README was extended: the new interval, `listed` and `fix` in `check`, the JSON of the
  commands, the journal of the new units, the overlap with the local network, the full list of what stays after the
  uninstall.
- After the third external review: the ban on a second VPN in `prepare`, `check --profile`, a `/32` to an `onlink`
  router with any path to the gateway, the warning about an address of the machine itself, the counting of shared
  addresses, the NUL byte in `install.sh`. Rejected: removing `~.` before the names are asked for on a change from full
  mode, the reason is in step 3 of "Applying".
- After the last code review: the `/32` to the gateway through the interface of the connection in both managed modes.
  Connecting a second network no longer breaks the tunnel. Checked in the network namespace: a second interface appears
  and disappears, the first one loses its connection and gets it back, changes its router and its address, both are in
  one network, a foreign `/32`, `onlink`. Not checked with real Wi-Fi and a real cable, systemd-networkd and
  NetworkManager. `tests/split.test.sh` — 950 passed, `tests/split-netns.test.sh` — 507, `tests/fortivpn.test.sh` — 944,
  `node --test tests/` — 59; no failures.

## Post-Completion

*Actions on the user's machine, each one only after the user has allowed it.*

**Installation.** Update the copy in `~/.config/omarchy/plugins/sergey-frv.openfortivpn`, run its `install.sh` (needs
sudo).

**The destination list.** The real names and addresses are added to `~/.config/openfortivpn-profiles.conf`, the user
confirms the list. Only an address without a name needs a permanent `/32`: the plugin refreshes the addresses of names
itself.

**Checking the live tunnel.**

1. Save the output of `ip route`, `resolvectl status` and the public IP before the changes.
2. Connect without `split`: the behaviour is the same as before.
3. Turn split on, reconnect. Corporate sites open; the internet and the home network go through the physical interface;
   the public IP in the panel is the address of the VPN.
4. Check that the timer `openfortivpn-split-refresh@<profile>.timer` is active and that `refresh` ends successfully.
5. Add and remove an address on the fly, switch split → full → split, check that the tunnel has not reconnected.
6. With the VPN over Wi-Fi, plug in the cable of another network, wait a minute, unplug the cable: the tunnel is not
   interrupted.
7. Disconnect the VPN, break it off, and check the sleep of the laptop: the routes and DNS are the same as those saved
   in step 1.
