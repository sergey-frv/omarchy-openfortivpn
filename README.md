# OpenFortiVPN for Omarchy

An [Omarchy](https://omarchy.org/) bar widget for FortiGate VPNs that log in with SAML through
[openfortivpn](https://github.com/adrienverge/openfortivpn). The widget shows the tunnel state and switches between
profiles. While a login is in progress, it opens the SAML login link. When a connection fails, it shows the log.
The `fortivpn` CLI does the same from a terminal, including over SSH, and accepts the result of a login made in a
browser on another device.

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

1. Installs the `openfortivpn` package.
2. Writes `/etc/openfortivpn/<profile>.conf` for every profile listed in `~/.config/openfortivpn-profiles.conf`.
3. Installs the wrapper `/usr/local/lib/openfortivpn-saml`, owned by root with mode 755. It runs openfortivpn
   with `--saml-login` and starts it again each time openfortivpn gives up waiting for the login, so the login
   can take up to 5 minutes.
4. Installs the drop-in `/etc/systemd/system/openfortivpn@.service.d/saml.conf`, which makes the unit run
   openfortivpn through the wrapper.
5. Installs the polkit rule `/etc/polkit-1/rules.d/50-openfortivpn.rules`, which lets members of `wheel` start and
   stop `openfortivpn@*.service` without a password.
6. Links `~/.local/bin/fortivpn` to `bin/fortivpn` of the plugin.

Rerun `install.sh` after you edit the profile file. Profiles removed from the file lose their generated config.
`install.sh` never overwrites a config in `/etc/openfortivpn` that it did not generate.

`omarchy plugin update sergey-frv.openfortivpn` updates the plugin folder, and with it the widget and the
`fortivpn` CLI, but not the system part. Rerun `install.sh` once after an update that changes files in `system/`,
such as the update that added the wrapper. Until then, the unit runs with the old drop-in: a pasted redirect is
still accepted, but openfortivpn waits for the login only about 50 seconds.

## Profiles

`~/.config/openfortivpn-profiles.conf` has one profile per line:

```
# name | host:port[/realm] |
work     | vpn.example.com:443 |
work-old | vpn-old.example.com:10443/staff |
```

- **name**: ASCII letters, digits, `_` and `-`. It becomes the instance name `openfortivpn@<name>.service`.
- **host:port/realm**: the FortiGate address. The port and the realm are optional.
- **third column**: kept for compatibility. Extra arguments are ignored with a warning, because the service
  passes only the host, the port and the realm.

## Use

- **Bar widget**: a click opens the panel. The panel shows the tunnel state, lists the profiles, and connects or
  disconnects them. While the tunnel is up, the header shows its address and how long it has been up; a click on
  the address, or the `c` key, copies it to the clipboard. Below the header, the panel shows the public IP: the
  address the internet sees you from while the tunnel is up, which a click copies as well. While the SAML login
  is in progress, the panel offers the login link. After a failure, it offers the log. The shield icon is dimmed
  while the tunnel is down, pulses while it connects, and turns red when the connection fails.
- **Public IP**: the widget asks Cloudflare's `https://www.cloudflare.com/cdn-cgi/trace` once when the tunnel
  comes up or switches profile, and again when the panel opens if the last answer is older than a minute. The
  lookup goes by name, like an ordinary site: a network may send traffic to the `1.1.1.1` resolver out of another
  exit, which would show an address other websites do not see. That request shows your address to Cloudflare. To
  switch the lookup off, set `publicIpLookup` to `false` in the widget's settings
  (`omarchy bar set sergey-frv.openfortivpn publicIpLookup false`); the row disappears and no request is made.
- **Notifications**: the widget notifies when the tunnel comes up, when a connection fails, and when the tunnel
  drops without a disconnect from you. The notification about the tunnel coming up can be switched off in the
  widget's settings (`notifyOnConnect`).
- **CLI**:

  ```bash
  fortivpn up [profile]      # connect; asks for the profile when there are several
  fortivpn up --last         # connect the profile of the last `up`
  fortivpn down              # disconnect
  fortivpn toggle            # disconnect when up or connecting, otherwise `up --last`
  fortivpn status [--json]   # down | connecting | up | failed; the address and start time when up
  fortivpn profiles [--json]
  fortivpn log [profile]     # journal of the last connection attempt
  ```

  `fortivpn status --json` prints
  `{"profile", "state", "url", "message", "ip", "since"}`: `url` is the SAML login link while connecting,
  `message` the reason of a failure, `ip` the tunnel's IPv4 address and `since` the Unix time it came up.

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

## Uninstall

```bash
~/.config/omarchy/plugins/sergey-frv.openfortivpn/uninstall.sh
```

The script disconnects the tunnel. It removes the generated profile configs, the drop-in, the wrapper
`/usr/local/lib/openfortivpn-saml`, the polkit rule, the `fortivpn` link, the `openfortivpn` package and the
plugin. The profile file `~/.config/openfortivpn-profiles.conf` stays.

`omarchy plugin remove sergey-frv.openfortivpn` removes only the widget and leaves the system part in place.

## Development

The plugin logic lives in `Model.js`, which runs without Qt. Its tests use the Node.js test runner:

```bash
node --test tests/
```

The tests of the `fortivpn` CLI and the wrapper `system/openfortivpn-saml` are plain bash. They replace the system
commands with stubs and openfortivpn with a fake, so they need neither systemd nor a gateway:

```bash
bash tests/fortivpn.test.sh
```

The shell reloads a plugin when its files change in `~/.config/omarchy/plugins/sergey-frv.openfortivpn`. A copy that lives
elsewhere and is linked into that folder is not reloaded, so run `omarchy restart shell` after every edit. Plugin
validation also rejects symlinks inside the plugin folder.

## License

MIT
