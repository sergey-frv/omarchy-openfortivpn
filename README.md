# OpenFortiVPN for Omarchy

An [Omarchy](https://omarchy.org/) bar widget for FortiGate VPNs that log in with SAML through
[openfortivpn](https://github.com/adrienverge/openfortivpn). The widget shows the tunnel state and switches between
profiles. While a login is in progress, it opens the SAML login link. When a connection fails, it shows the log.
The `fortivpn` CLI does the same from a terminal, including over SSH, and accepts the result of a login made in a
browser on another device.

By default, the VPN gateway decides what goes through the VPN, and that is usually all traffic. With a
[split tunnel](#split-tunnel), only the destinations you list go through it.

Each profile runs as its own instance of the packaged systemd unit, `openfortivpn@<profile>.service`. The tunnel
therefore survives a shell restart or logout, and its log goes to the journal.

## Install

```bash
omarchy plugin add https://github.com/sergey-frv/omarchy-openfortivpn.git --yes
~/.config/omarchy/plugins/sergey-frv.openfortivpn/install.sh
```

The first command clones the plugin into `~/.config/omarchy/plugins/sergey-frv.openfortivpn`. The second installs the
system part and adds the widget to the right section of the bar. It asks for the sudo password and does the
following:

1. Installs the packages `openfortivpn` and `bind`, unless they are there already. `bind` provides `dig`, which asks
   the DNS servers of the VPN for the names in a split tunnel list and for the address you give to `fortivpn check`.
2. Writes `/etc/openfortivpn/<profile>.conf` for every profile listed in `~/.config/openfortivpn-profiles.conf`.
3. Installs the script `/usr/local/lib/openfortivpn-split`, which sets the routes and the DNS of a
   [split tunnel](#split-tunnel), and `/usr/local/lib/openfortivpn-profiles.sh`, which reads the profile file for it.
   `/etc/openfortivpn/split-source` tells the script whose profile file to read and where it is.
4. Installs the systemd units that run this script: `openfortivpn-split@.service` after a change of the list, and
   `openfortivpn-split-refresh@.timer` with its service regularly while the tunnel is up.
5. Installs the wrapper `/usr/local/lib/openfortivpn-saml`. It runs openfortivpn with `--saml-login` and starts it
   again each time openfortivpn gives up waiting for the login, so the login can take up to 5 minutes.
6. Installs the drop-in `/etc/systemd/system/openfortivpn@.service.d/saml.conf`, which makes the unit run
   openfortivpn through the wrapper and call the split tunnel script when the tunnel comes up and goes down.
7. Installs the polkit rule `/etc/polkit-1/rules.d/50-openfortivpn.rules`, which lets members of `wheel` start and
   stop `openfortivpn@*.service`, and start `openfortivpn-split@*.service`, without a password.
8. Links `~/.local/bin/fortivpn` to `bin/fortivpn` of the plugin.

The scripts in `/usr/local/lib` run as root and are owned by root. The install does not disconnect a tunnel that is up.

Rerun `install.sh` after you add, change or remove a profile in the profile file. The `split` and `route` lines of a
profile do not need that. Profiles removed from the file lose their generated config. `install.sh` never overwrites a
config in `/etc/openfortivpn` that it did not generate.

### Update

```bash
omarchy plugin update sergey-frv.openfortivpn
~/.config/omarchy/plugins/sergey-frv.openfortivpn/install.sh
```

The first command updates the plugin folder, and with it the widget and the `fortivpn` CLI, but not the system part.
Rerun `install.sh` after an update that changes files in `system/`, such as the one that added the split tunnel. Until
then you can connect and disconnect as before, but the split tunnel cannot be changed: `fortivpn` names the outdated
file and asks you to run `install.sh`.

## Profiles

`~/.config/openfortivpn-profiles.conf` has one profile per line, with the optional settings of its split
tunnel below it:

```
# name | host:port[/realm] |
work     | vpn.example.com:443 |
split = true
route = corp.example.com
route = 10.0.0.0/16

work-old | vpn-old.example.com:10443/staff |
```

- **name**: ASCII letters, digits, `_` and `-`. It becomes the instance name `openfortivpn@<name>.service`.
- **host:port/realm**: the FortiGate address. The port and the realm are optional.
- **third column**: kept for compatibility. Extra arguments are ignored with a warning, because the service
  passes only the host, the port and the realm.
- **`split`** and **`route`**: the [split tunnel](#split-tunnel) of the profile above them. `split` is `true` or
  `false` and appears at most once. Each `route` line holds one destination: a name, an IPv4 address or an IPv4 subnet.

The file may be up to 64 KiB long, and a profile may have up to 1024 `route` lines.

You can edit the `split` and `route` lines by hand or leave them to `fortivpn` and the panel, which keep the rest of the
file as it is. An invalid value in one of these lines keeps the profile from connecting; the error names the line.
Versions of the plugin before the split tunnel do not accept these lines: delete them before you go back to such a
version.

## Use

- **Bar widget**: a click opens the panel. The panel shows the tunnel state, lists the profiles, and connects or
  disconnects them. While the tunnel is up, the header shows its address and how long it has been up; a click on
  the address, or the `c` key, copies it to the clipboard. Below the header, the panel shows the public IP: the
  address that websites see when you reach them through the VPN. A click copies it as well. While the SAML login
  is in progress, the panel offers the login link. After a failure, it offers the log. The signpost button of a
  profile opens its [split tunnel](#in-the-panel). The shield icon is dimmed while the tunnel is down, pulses while
  it connects, and turns red when the connection fails.
- **Keys in the panel**: the first arrow key shows the selection, `↑` and `↓` move it, and `Enter` connects the selected
  profile. `→` selects the signpost button of that profile, and `Enter` or `→` again opens its split tunnel. `d`
  disconnects, `r` refreshes, `o` opens the login link, `Shift+L` opens the log, `c` copies the tunnel's address, and
  `Esc` closes the panel. Vim keys work too: `j` and `k` move down and up, `l` and `h` right and left, `gg` goes to the
  first row and `G` to the last.
- **Public IP**: the widget asks Cloudflare's `https://www.cloudflare.com/cdn-cgi/trace` once when the tunnel
  comes up or switches profile, and again when the panel opens if the last answer is older than a minute. With the
  split tunnel on, the request still goes through the VPN, and the row is called `Public IP through the VPN`:
  websites outside your list see your usual address. The lookup goes by name, like an ordinary site: a network may
  send traffic to the `1.1.1.1` resolver out of another exit, which would show an address other websites do not see.
  That request shows the address to Cloudflare. To switch the lookup off, set `publicIpLookup` to `false` in the
  widget's settings (`omarchy bar set sergey-frv.openfortivpn publicIpLookup false`); the row disappears and no
  request is made.
- **Notifications**: the widget notifies when the tunnel comes up, when a connection fails, when the tunnel
  drops without a disconnect from you, and when a change of the split tunnel fails after you closed the panel. The
  notification about the tunnel coming up can be switched off in the widget's settings (`notifyOnConnect`).
- **CLI**:

  ```bash
  fortivpn up [profile]      # connect; asks for the profile when there are several
  fortivpn up --last         # connect the profile of the last `up`
  fortivpn down              # disconnect
  fortivpn toggle            # disconnect when up or connecting, otherwise `up --last`
  fortivpn status [--json]   # down | connecting | up | failed; the address and start time when up
  fortivpn profiles [--json]
  fortivpn log [profile]     # journal of the last connection attempt
  fortivpn check <address>   # test an address through the VPN
  fortivpn routes ...        # the split tunnel list: list, add, remove, apply
  fortivpn split on|off      # turn the split tunnel on or off
  ```

  The last three are described in [Split tunnel](#split-tunnel).

  `fortivpn status --json` prints
  `{"profile", "state", "url", "message", "ip", "since", "mode"}`: `url` is the SAML login link while connecting,
  `message` the reason of a failure, `ip` the tunnel's IPv4 address, `since` the Unix time it came up, and
  `mode` is `full` or `split` while the tunnel is up.

  Every `up` writes its profile to `~/.local/state/fortivpn/last-profile`. Without a remembered profile, or when
  that profile is gone from `/etc/openfortivpn`, `up --last` behaves as `up` without a profile.

  When the gateway asks for the SAML login, `fortivpn up` and `fortivpn toggle` on a terminal open the login in
  the browser, print the login URL and copy it to the clipboard. Then they wait for the tunnel and, at the same
  time, accept the redirect of a login made on another device, pasted into the terminal (see
  [Login on another device](#login-on-another-device)). The browser opens whenever the machine has a graphical
  session, also when `fortivpn` runs over SSH: then it starts through the user's systemd manager. The URL goes to
  the Wayland clipboard when the terminal runs in the graphical session, and with OSC 52 to the clipboard of the
  terminal's device, if the terminal supports it. A connect from the widget or the key has no terminal: it opens
  the browser, but copies nothing and reads no paste.

- **Key**: `Super+Alt+V` disconnects the tunnel when it is up or connecting, and otherwise connects the profile of
  the last `up`. The widget binds the key in Hyprland itself, as the custom event
  `sergey-frv.openfortivpn:toggle`, and binds it again after `hyprctl reload`. Another chord goes to the widget's
  `toggleKey` setting (`omarchy bar set sergey-frv.openfortivpn toggleKey "SUPER + CTRL + V"`); an empty value
  removes the key. When another global bind of Hyprland already holds the chord, the widget leaves that bind alone,
  does not bind its own, and shows a notification that names the other bind; a bind on a scan code (`code:55`) is
  not recognised. The key goes through the widget, so a disconnect from it is not reported as a dropped tunnel.
  Scripts reach the same toggle with `omarchy-shell sergey-frv.openfortivpn toggleVpn`; without a running shell,
  `fortivpn toggle` does it from the command line.
- **Panel key**: `Super+Shift+V` opens and closes the panel, as `omarchy-shell shell toggle sergey-frv.openfortivpn`
  does. It is bound and checked the same way as the toggle key; another chord goes to the `panelKey` setting, and an
  empty value removes it.

### Login on another device

openfortivpn waits for the result of the SAML login on `127.0.0.1:8020` of the machine that runs the tunnel. At the
end of the login, the gateway sends the browser to `http://127.0.0.1:8020/?id=<id>`. A browser on the same machine
reaches openfortivpn there by itself. A browser on another device, such as the computer you connect over SSH from
or a phone, fails to open that address, and the address stays in its address bar.

To log in on another device:

1. Run `fortivpn up` on a terminal of the machine that runs the tunnel, locally or over SSH.
2. Open the printed login URL on the other device and log in.
3. Copy the address the browser ends on, `http://127.0.0.1:8020/?id=…`, paste it into the terminal where
   `fortivpn up` waits, and press Enter.

`fortivpn` takes only the `id` from the pasted line and sends it to openfortivpn the way the browser would. The
address is read as input, not passed as an argument, so it stays out of the shell history. A line that is not
such an address is rejected with `Not a redirect URL: expected http://127.0.0.1:8020/?id=…`, and `fortivpn up`
keeps waiting for another paste. An `id` longer than 1013 characters is rejected the same way: openfortivpn reads
at most 1023 bytes of the request. When the port still refuses the connection after about 5 seconds, `fortivpn`
prints `openfortivpn is not listening on 127.0.0.1:8020; paste the redirect again`. When the connection is made
but the request fails, for example on a 5-second timeout, `fortivpn` prints
`Could not hand the redirect to openfortivpn: <curl error>` and keeps waiting for the tunnel and for another paste.
openfortivpn may already have the `id` then, so paste again only if the tunnel does not come up. After a
delivered paste, `fortivpn` prints `The login is handed to openfortivpn; waiting for the tunnel` and reads no
further input. If the gateway rejects the pasted redirect, openfortivpn exits with an error, and the attempt ends
as a failed connection; start a new one with `fortivpn up`.

`fortivpn up` reads the paste only while it runs in the foreground of the terminal. Started with `&` or moved to
the background with `Ctrl+Z` and `bg`, it keeps waiting for the tunnel but does not read the terminal, since the
terminal would stop it for reading; bring it back with `fg` to paste.

The login can take up to 5 minutes. openfortivpn itself stops waiting after about 50 seconds; the wrapper
`/usr/local/lib/openfortivpn-saml` then starts it again with the same login URL, until the start timeout of the
unit (`TimeoutStartSec=5min`) ends the attempt with `Timed out waiting for the SAML login and the tunnel`.

An attempt started from the widget or the key has no terminal to paste into. Run `fortivpn up` with the same
profile, or `fortivpn up --last`, on a terminal: it prints `Already connecting to <profile>`, attaches to the
attempt in progress, shows the login URL and accepts the paste. Do not use `fortivpn toggle` for this: it
disconnects a tunnel that is connecting.

Instead of the paste, you can forward the port from the device with the browser. The redirect then reaches
openfortivpn through the SSH connection, and the login completes without a paste:

```bash
ssh -L 8020:127.0.0.1:8020 <host>
```

Run `fortivpn up` in that SSH session and open the printed login URL in the local browser.

## Split tunnel

With the split tunnel on, only the destinations in the profile's list go through the VPN. Everything else goes out
directly, as if there were no VPN. Each profile has its own switch and its own list; a profile where you never turned
it on works as before.

To turn it on, fill the list, switch it on and reconnect:

```bash
fortivpn routes add corp.example.com
fortivpn routes add 10.0.0.0/16
fortivpn split on
fortivpn down && fortivpn up
```

The reconnect is needed only after the first `split on`, for a tunnel that came up without the setting. After that,
changes of the list and `split on` or `split off` apply to the running tunnel, without a new login.

`fortivpn split off` sends everything through the VPN again and keeps the list for later.

### What to put in the list

A name and a subnet do different things:

- **A name**, such as `corp.example.com`, sends DNS lookups for that name and all its subdomains to the DNS servers of
  the VPN. It also sends traffic through the VPN, but only to the addresses of exactly that name. New addresses are
  picked up within a minute while the tunnel is up.
- **A subnet**, such as `10.0.0.0/16`, or a single address, such as `192.0.2.10`, sends traffic to these addresses
  through the VPN. It does not affect DNS.

With only `corp.example.com` in the list, `wiki.corp.example.com` gets its address from the VPN, but the traffic to it
still goes out directly. To send it through the VPN, add the subnet its address is in, or add `wiki.corp.example.com`
itself. A list therefore usually holds the company's domain and the subnets of its network.

A name needs at least one dot, such as `example.com`. A single word such as `com` is not accepted: it would send DNS
lookups for every `.com` name to the VPN. A wildcard such as `*.corp.example.com` is not accepted either:
the name already sends DNS lookups for all its subdomains to the VPN, and the traffic to a subdomain goes through the
VPN only when its address is in the list, as the subdomain itself or as a subnet. Of a URL or `host:port`, `routes add`
takes only the host. Subnets run from `/8` to `/32`.

### Find out what is missing

When a site does not open with the split tunnel on, check its address:

```console
$ fortivpn check https://git.example.com/project
git.example.com:443
DNS of the VPN: NOERROR, 10.3.0.10
TCP through the VPN: connected to 10.3.0.10
Route now: direct, not through the VPN
Add it to the list: fortivpn routes add --profile work git.example.com
```

`check` asks the DNS servers of the VPN for the name and connects to the address through the VPN, whatever is in the
list. `Route now` tells which way your applications go at the moment. Here the server answers through the VPN, but
applications go past it, so the name belongs in the list.

A name outside the list can have an address inside a listed subnet. Then the route is `through the VPN`, but
applications still look the name up in your usual DNS and may not find it. `check` says that the applied list does not
cover the name, and suggests to add it in that case too.

When the name is in the list already, but the tunnel does not use it yet, `check` suggests `fortivpn routes apply`
instead: it applies the profile file and looks the addresses up at once. This happens when the name has just got a new
address, or when you added it to the file by hand and have not applied the file.

`check` takes a name, an IPv4 address, `host:port` or a URL. The port is 443 unless you give one, or 80 for `http://`.
It needs a connected tunnel, works in the full tunnel too, and changes nothing. In the full tunnel it suggests no change
of the list, because the list is not used there. The exit code is 0 when the connection succeeds and 1 otherwise.
`--profile <profile>` makes `check` refuse to run while another profile is connected.

When the VPN has several DNS servers, `check` asks them in turn until one has an IPv4 address for the name, as the split
tunnel does. If an earlier server answered without an address, `check` warns about it: applications may get that answer.

For scripts, `--json` prints `{"target", "host", "port", "dns": {"status", "servers", "addresses"},
"tcp": {"ok", "address", "error"}, "path", "listed", "fix"}`:

- `dns.status` is `TIMEOUT` when no server answers, and `null` for an IPv4 address.
- `path` is `vpn`, `direct`, or `null` when there is no address.
- `listed` is `false` when the split tunnel is on and the applied list does not cover the name, and `null` for an IPv4
  address or without the split tunnel.
- `fix` is what makes applications use the VPN: `add` the name to the list, `apply` the list again, or `null`, also
  when the split tunnel is off.

With exit code 1 and an empty output there is no result, and stderr holds the reason.

`fortivpn log` shows only the connection. Messages about changes of the list and about the regular refresh of the
addresses are in the journal of other units:

```bash
journalctl -b -u 'openfortivpn-split@*' -u 'openfortivpn-split-refresh@*'
```

### Commands

```bash
fortivpn routes list [--json]      # the list, with the addresses in use for each name
fortivpn routes add <address>      # a name, an IPv4 address, a subnet, host:port or a URL
fortivpn routes remove <value>     # a value as `routes list` shows it
fortivpn routes apply              # apply the profile file after you edited it by hand
fortivpn split on|off
```

The commands mean the connected profile. Without one, they mean the only profile, or ask which one on a terminal; name
another one with `--profile <profile>`.

A change is applied as a whole or not at all. When the tunnel cannot take it, the command prints the reason and leaves
the profile file and the routes as they were. This happens, for example, when another program, such as Docker, already
has a route for the same subnet, or when a subnet covers the VPN gateway or your router.
When only a name has no address, or another program has a route for its address or for a part of a listed subnet, the
change is made and the command prints a warning.

`routes list --json` prints `{"profile", "split", "pending", "routes": [{"value", "kind", "addresses"}]}`. `pending` is
`""` when the tunnel follows the file, `"apply"` when the file still has to be applied, or `"reconnect"`. `kind` is
`name`, `address` or `subnet`.

### In the panel

The signpost button in a profile's row opens the profile's split tunnel. There you can switch it on and off, remove
destinations, check an address and add it with **Add to \<profile\>**. When a check finds that the list has the name,
but the tunnel does not use the name or its address yet, the button becomes **Apply the list again**. The panel says
when the VPN has to be reconnected, and shows **Apply** when the profile file was edited but not applied.

The address field works only while this profile is connected. Otherwise, add destinations with `fortivpn routes add`.

Keys: `↑` and `↓` (or `j` and `k`) move, `gg` and `G` go to the first and the last row, `Enter` presses the selected
control, `/` goes to the address field, `Delete` or `x` removes the selected destination, `r` refreshes, and `←` (or
`h`) or `Esc` goes back to the profiles. In the address field, `Enter` starts the check and `Esc` leaves the field.

### Limits

- **IPv4 only.** IPv6 traffic never goes through the VPN, with or without the split tunnel. If a listed name also has an
  IPv6 address, an application may use it and go past the VPN; `fortivpn check` warns about such names.
- **Applications with their own DNS.** A browser with DNS over HTTPS does not ask the DNS servers of the VPN, so it may
  not find internal names. Turn DNS over HTTPS off in the browser. Listed subnets and addresses work regardless.
- **Overlapping networks.** The list is checked against the routes of the machine only when it is applied. If the local
  network or Docker uses the same subnet as an entry, an entry covers the VPN gateway or your router, or a DNS server of
  the VPN has the address of your router, the VPN does not connect, and `fortivpn status` shows the reason. Remove the
  entry with `fortivpn routes remove`, or turn the split tunnel off, and connect again. If they use only a part of a
  listed subnet, the VPN connects, but that part stays outside it. `fortivpn routes add` warns about this when the
  profile is connected, and `fortivpn check` shows `Route now: direct` for such an address.
- **One VPN at a time.** `fortivpn up` stops any other tunnel first. If another profile is connecting or connected all
  the same, for example after `systemctl start`, a profile with a `split` line does not connect, and neither does any
  other profile next to it. `fortivpn status` or `fortivpn log <profile>` names the running one.
- **Networks with the same DNS domain.** When the Wi-Fi or another network sets a listed name as its own DNS domain, its
  DNS servers are asked for the names in this domain too, at the same time as those of the VPN, and the first successful
  answer counts. With a subdomain of a listed name, only that network is asked for the names in the subdomain. In the
  full tunnel, only that network is asked in both cases. `resolvectl domain` shows the domains of all networks.
- **Open connections.** When a change moves an address into or out of the VPN, connections already open to it break.
  Open them again.
- **Without the VPN.** When the tunnel is down, listed destinations are not blocked: traffic to them goes out directly.
- **Another network.** The connection to the VPN gateway stays on the network where it was made. A cable you plug in
  while the VPN runs over Wi-Fi does not break it, but the VPN does not move to the cable either: without that Wi-Fi,
  reconnect the VPN. If the same network comes back soon and gives your computer the same address, the VPN recovers by
  itself, usually within a minute. With another address, reconnect the VPN, with or without the split tunnel.
- **Routes from the gateway.** Once a profile has a `split` line, also `split = false`, the routes the VPN gateway sends
  are ignored. To go back to them, delete the `split` line and reconnect.

## Uninstall

```bash
~/.config/omarchy/plugins/sergey-frv.openfortivpn/uninstall.sh
```

The script disconnects the tunnel. It removes the generated profile configs, everything it installed in
`/usr/local/lib`, `/etc/systemd/system` and `/etc/polkit-1/rules.d`, the file `/etc/openfortivpn/split-source`, the
`fortivpn` link, the `openfortivpn` package and the plugin.

These stay:

- the profile file `~/.config/openfortivpn-profiles.conf`;
- `~/.local/state/fortivpn`, with the name of the last profile and a lock file;
- configs in `/etc/openfortivpn` that you wrote yourself;
- the package `bind`, because other programs may use its `dig`. If you do not need it, remove it with
  `omarchy pkg drop bind`.

`omarchy plugin remove sergey-frv.openfortivpn` removes only the widget and leaves the system part in place.

## Development

The plugin logic lives in `model/`, one file for each task, and runs without Qt. Its tests use the Node.js test runner;
they also check the translations and the polkit rule:

```bash
node --test tests/
```

The other tests are plain bash. Two of them replace the system commands with stubs and openfortivpn with a fake, so they
need neither root nor systemd nor a gateway. They do need `jq`, `python3` and the locale `en_US.utf8`:

```bash
bash tests/fortivpn.test.sh   # the CLI, the wrapper, install.sh and uninstall.sh
bash tests/split.test.sh      # the profile file and the split tunnel script
```

The third one checks with the real kernel where the packets go. It creates a network namespace of its own, so it needs
no root and does not touch the routes of the machine:

```bash
bash tests/split-netns.test.sh
```

It needs `dig`, `jq`, `python3` and permission to create user namespaces. When something is missing, it prints `SKIP`
with the reason and exits with code 77.

The shell reloads a plugin when its files change in `~/.config/omarchy/plugins/sergey-frv.openfortivpn`. A copy that
lives elsewhere and is linked into that folder is not reloaded, so run `omarchy restart shell` after every edit. Plugin
validation also rejects symlinks inside the plugin folder.

## License

MIT
