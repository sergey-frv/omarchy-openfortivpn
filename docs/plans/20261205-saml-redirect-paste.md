# Paste the SAML redirect into fortivpn; wait 5 minutes for the login

## Overview

- `fortivpn up` and `fortivpn toggle` on a terminal accept the redirect URL of the SAML login
  (`http://127.0.0.1:8020/?id=<id>`) as pasted input and hand its `id` to openfortivpn. The login can then finish
  in a browser on any device, with no SSH port forward.
- A wrapper around openfortivpn restarts its SAML listener until `TimeoutStartSec=5min` runs out. openfortivpn
  itself gives up after about 50 seconds.
- The behaviour on a terminal is the same everywhere: open the browser, copy the login URL, wait for the tunnel
  or for a pasted redirect. The check of `SSH_CONNECTION` goes away.
- Without a terminal (widget, toggle key) the behaviour stays as it is: the browser opens, nothing is copied and
  nothing is read. `Panel.qml`, `Service.qml`, `Model.js` and `i18n/` are not touched.

Out of scope, decided in the brainstorm: per-profile login scripts, a paste field in the panel, a `--no-browser`
flag, a cookie mode.

## Context (from discovery)

- Files involved: `bin/fortivpn`, `system/saml.conf`, `install.sh`, `uninstall.sh`, `README.md`; new
  `system/openfortivpn-saml` and `tests/fortivpn.test.sh`.
- `bin/fortivpn`: `follow_invocation` follows the journal of one unit invocation with `read -t 1`, matches
  `SAML_URL_RE`, calls `show_saml_url` and polls `ActiveState`. `show_saml_url` branches on `SSH_CONNECTION`.
  `INTERACTIVE` is set when stdin and stdout are terminals. `toggle` calls `cmd_up --last`, so it shares the
  code path of `up`. The widget and the key run the same `cmd_up` detached, so `show_saml_url` runs there too.
- The file starts with `set -euo pipefail`, `error()` calls `exit 1`, and `INTERACTIVE` and `SYSTEMCTL` are
  computed when the file is read.
- openfortivpn 1.24.1 and upstream master, `src/http_server.c`:
  - the listener binds `127.0.0.1:8020` with `SO_REUSEADDR` and waits at most 5 passes of a 10 s `select`, then
    logs `Finally failed to retrieve SAML authentication token` and exits with an error; no option changes this;
  - a request that does not match costs one of the 5 passes;
  - the only accepted request is `GET /?id=<id>`; the id is alphanumerics and `-`, shorter than 1024 characters;
    the request is read with one `read()` of at most 1023 bytes, which must hold `GET /?id=`, the id and the
    delimiter after it, so an id longer than 1013 characters is rejected;
  - every request read gets `HTTP/1.1 200 OK`, a rejected one too, and the answer comes before openfortivpn
    contacts the gateway;
  - the login URL is the same on every start of a profile;
  - log lines go to stdout and are flushed after each line.
- openfortivpn installs its SIGTERM handler only in the tunnel loop (`src/io.c`). While it waits for the login,
  SIGTERM kills it, and the status seen by a parent shell is 143.
- `SSH_CONNECTION` does not tell a remote session: in a herdr pane attached over SSH it is empty and
  `WAYLAND_DISPLAY` is set.
- A command started with `systemd-run --user` from an environment without graphical variables gets them from
  the user manager and finds `omarchy-launch-browser` in the manager's `PATH` (tested).
- curl sends a request to `127.0.0.1` through `http_proxy` when the variable is set (found by the plan review).
- `omarchy plugin add` and `omarchy plugin update` run no plugin scripts: `install.sh` stays a separate step.
- Tests today: `node --test tests/` for `Model.js` only. bash 5.3; no bats, shellcheck or shfmt on the machine.
- The manifest version stays `1.0.0`; earlier features did not bump it.

## Development Approach

- **Testing approach**: TDD. In every task the failing tests come first, then the code.
- Complete each task fully before moving to the next; make small, focused changes.
- **CRITICAL: every task MUST include new or updated tests** for the code it changes, covering success and error
  cases.
- **CRITICAL: all tests must pass before starting the next task.**
- **CRITICAL: update this plan file when the scope changes during implementation.**
- Work on the branch `saml-redirect-paste`, not on `main`. Commit only when the user asks.
- Comments, messages and documentation are in English, in the style of the files they go into.
- Backward compatibility: `bin/fortivpn` is updated by `omarchy plugin update` alone, the drop-in only after a
  rerun of `install.sh`. The paste must work with the old drop-in too; the window then stays about 50 s.

## Testing Strategy

- **Unit tests**: `tests/fortivpn.test.sh`, plain bash with a small assertion helper, no test framework.
- **One child shell per case.** The harness itself runs without `set -e` and counts failures. Every case runs in
  a child `bash -c` that sources `bin/fortivpn`, so the code under test runs with `set -euo pipefail` in force,
  as in production, and an `exit` inside it ends only that case. The harness checks the child's output and
  status.
- **Fixed environment for every case**: `INTERACTIVE` set explicitly after sourcing; `WAYLAND_DISPLAY`,
  `SSH_CONNECTION`, `http_proxy`, `https_proxy`, `all_proxy` unset unless the case sets them;
  `copy_to_terminal_clipboard` replaced, so a run on a terminal does not write OSC 52 into the developer's
  clipboard. The results must not depend on whether the tests run on a terminal.
- **Stubs**: external commands (`curl`, `wl-copy`, `systemctl`, `systemd-run`, `omarchy-launch-browser`,
  `journalctl`, `sleep`) are shell functions defined in the child after sourcing; they record their arguments
  and stdin in a temp file. Functions are inherited by process substitutions, so `follow_invocation` can run
  against a stubbed `journalctl`.
- **Wrapper**: run as a program against a fake openfortivpn named by `OPENFORTIVPN_BIN`.
- **Terminal and locale**: the reading of a partial line runs `follow_invocation` on a pseudo-terminal of
  python3's `pty` module, since `read -t 0` and Ctrl+D behave differently on a pipe. The checks of ids, profile
  names and hosts outside ASCII run with `LC_ALL=en_US.utf8`, and a test first checks that its ranges match `é`.
- Run: `bash tests/fortivpn.test.sh` and `node --test tests/`. Both must pass after every task.
- No e2e tests in the project. What needs systemd and the real gateway is listed under Post-Completion.

## Progress Tracking

- Mark completed items with `[x]` immediately when done.
- Add newly discovered tasks with the ➕ prefix, blockers with the ⚠️ prefix.
- Keep the plan in sync with the work done.

## Solution Overview

- **One hand-over point.** Whatever produces the id — the browser on this machine, a port forward or a paste —
  it reaches openfortivpn as `GET /?id=<id>` on `127.0.0.1:8020`. `fortivpn` adds a second sender; the unit and
  the widget keep reading the state from systemd.
- **Paste as input, not as an argument.** The redirect is read from the terminal while `fortivpn` waits, so the
  id stays out of the shell history. Only the id is taken from the pasted line; `fortivpn` builds the request
  itself and never forwards a line that failed the check, because a bad request costs openfortivpn a pass.
- **No session detection.** On a terminal both clipboards are tried (`wl-copy` and OSC 52). The browser is
  opened whenever a graphical session exists, also on a machine reached over SSH: its browser may hold the IdP
  cookies, and the login then completes by itself.
- **Wrapper inside the unit.** A restart inside one `ExecStart` keeps one invocation ID, so `fortivpn status`,
  `follow_invocation` and the widget work unchanged. The wrapper restarts openfortivpn only after the give-up
  line and only before the tunnel came up, which keeps the meaning of `Restart=no`.

## Technical Details

### `bin/fortivpn`

- **Source guard** before the CLI dispatch: `[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0`. The CLI is invoked
  through the link `~/.local/bin/fortivpn`; both values are the link path then.
- **`set -e` contract.** The file runs with `set -e`, so a new function that can return non-zero is called only
  in a condition (`if`, `||`). `show_saml_url`, `copy_saml_url` and `open_saml_browser`'s caller never let a
  failure end the CLI: a host without a graphical session still gets the URL printed, an invalid paste does not
  end `fortivpn up`. No function ends with a bare `[[ … ]] && command`.
- **`saml_redirect_id <line>`** prints the id and returns 0, or returns 1. Accepted, after trimming whitespace:
  `[http://](127.0.0.1|localhost):$SAML_PORT/?id=<id>[&…]`, id of ASCII letters, digits and `-`, at most 1013
  characters (`SAML_ID_MAX`). The bracket expressions list the ASCII letters and digits one by one
  (`ASCII_ALNUM`): in a UTF-8 locale such as `en_US.UTF-8` the ranges `A-Z`, `a-z` and `0-9` of a bash regex also
  match `é` or `²`, which openfortivpn rejects after answering 200 OK. `PROFILE_RE`, the profile check of the
  wrapper and the name, host and port checks of `install.sh` list them the same way.
- **`deliver_saml_id <id>`** requests `http://127.0.0.1:$SAML_PORT/?id=<id>` with `curl -sS -o /dev/null
  --max-time 5 --noproxy '*'`. The URL goes through `--config -` on stdin: the id is a bearer token for the
  gateway and must not appear on a command line or reach a proxy. A refused connection is retried every 0.5 s
  for about 5 s. Returns 0 when the request reached the listener (its answer is always 200 OK), 1 when the
  connection is still refused after the retries, 2 for an invalid id or any other curl failure, with
  `Could not hand the redirect to openfortivpn: <reason>` printed.
- **`open_saml_browser <url>`**: `omarchy-launch-browser` directly when `WAYLAND_DISPLAY` is set; otherwise,
  when `systemctl --user is-active --quiet graphical-session.target`, through `systemd-run --user --quiet
  --collect` with the launcher resolved inside the unit (the caller's `PATH` over SSH may lack it); otherwise
  returns 1. stdin and output go to `/dev/null`.
- **`copy_saml_url <url>`**: `wl-copy -- <url>` when `WAYLAND_DISPLAY` is set and `wl-copy` exists, and the
  existing OSC 52 function. Always returns 0.
- **`show_saml_url <url>`** loses the `SSH_CONNECTION` branch. It opens the browser and prints the URL on its
  own line in every case. Only when `INTERACTIVE` it also copies the URL and prints the paste instruction: a
  connect from the widget or the key must not overwrite the clipboard. The `box` helper has no caller left and
  is removed.
- **`handle_paste <line>`**: empty line → nothing; not a redirect → `Not a redirect URL: expected
  http://127.0.0.1:8020/?id=…`; delivered → message, returns 0; port closed after the retries → message that
  openfortivpn is not listening, paste again; any other failed delivery → only the reason from `deliver_saml_id`,
  no request to paste again, since openfortivpn may have the id. Returns 1 in every case but a delivery.
- **`follow_invocation`**: after the URL was shown and while `INTERACTIVE`, every pass in which the process is
  the foreground job of its terminal (`in_foreground`, from `/proc/$$/stat`; a background job that reads the
  terminal is stopped by SIGTTIN) checks stdin with `read -t 0` and reads the line when there is one. The read is
  bounded (`read -t 0.1`): Ctrl+D on a terminal hands over the text typed so far without a newline, and an
  unbounded `read` would wait for the rest of the line and stop watching the unit. A part read before the timeout
  is kept and joined with the rest of its line on a later pass. Two more properties of `read` matter here:
  `read -t 0` also succeeds at end of input, and a last line without a newline makes `read` return 1 with the
  line filled in. So a line is handled whenever `read` does not time out, and reading stops when `read` fails. After a delivery stdin is not read again. Everything else in the loop stays: tunnel up, failure message, Ctrl+C.
- **`usage`**: the two lines about SSH and the port forward are replaced by the paste and the forward as the
  alternative.

### `system/openfortivpn-saml`

- Installed as `/usr/local/lib/openfortivpn-saml`, root-owned, mode 755. Never run from the plugin folder: it is
  writable by the user and the unit runs as root.
- No `set -e`: if the wrapper died while the tunnel is up, openfortivpn would lose the reader of its output.
- Argument: the profile, checked against `^[A-Za-z0-9_-]+$` with the ASCII letters and digits listed one by one,
  since systemd passes the UTF-8 `LANG` of `locale.conf` on to the unit. A bad name ends the wrapper with the line
  `ERROR:  invalid profile '<name>'`, the format `failure_message` of the CLI looks for. The binary is
  `/usr/bin/openfortivpn`; the variable `OPENFORTIVPN_BIN` replaces it in tests.
- Loop:
  - start `openfortivpn -c /etc/openfortivpn/<profile>.conf --saml-login 2>&1` in a process substitution with
    an explicit `exec`, so `$!` is openfortivpn itself;
  - print every line as it is (`IFS= read -r`, `printf '%s\n'`, a last line without a newline included);
    remember whether the give-up line and whether `Tunnel is up and running.` appeared;
  - take the exit status with `wait`, repeated while it reports a signal and the child still exists: a trapped
    SIGTERM interrupts `wait` before the child is gone;
  - start again only when the give-up line appeared, the tunnel never came up and no SIGTERM arrived.
- SIGTERM is trapped, not ignored. systemd signals the whole control group; a wrapper that died first would
  close the pipe under openfortivpn while it takes the tunnel down, and an ignored signal would be inherited by
  openfortivpn. The trap sets a flag and the reading goes on to the end of the output.
- The flag is checked again right after a start; if it is set by then, the wrapper passes SIGTERM on to the new
  child, which did not get the signal systemd sent.
- When openfortivpn was killed by a signal, the wrapper removes its trap and kills itself with the same signal.
  systemd then sees what it saw without the wrapper: a main process ended by SIGTERM during a stop is a clean
  stop, an exit with code 143 would be a failure.

### `system/saml.conf`

- `ExecStart=/usr/local/lib/openfortivpn-saml %i`.
- `NotifyAccess=all`: `READY=1` comes from a child of the main process now.
- `SyslogIdentifier=openfortivpn`: the journal lines keep their tag instead of taking the wrapper's name.
- The comment states what bounds the wait: the wrapper restarts the listener, `TimeoutStartSec` ends the attempt.

## What Goes Where

- **Implementation Steps**: code, tests and documentation in this repository.
- **Post-Completion**: checks under systemd and against the real gateway, and the rerun of `install.sh` on
  each machine.

## Implementation Steps

### Task 1: Test harness and source guard

**Files:**
- Create: `tests/fortivpn.test.sh`
- Modify: `bin/fortivpn`

- [x] create branch `saml-redirect-paste` from `main`
- [x] create `tests/fortivpn.test.sh`: the assertion helper, a failure counter, a non-zero exit on failure, and the helper that runs one case in a child `bash -c` with the fixed environment of the Testing Strategy
- [x] write a test: `bash -c 'source bin/fortivpn; declare -F list_profiles'` prints the function name, nothing else, and exits 0 (without the guard the child prints the usage and exits 1)
- [x] write a test: `bin/fortivpn --help`, run directly and through a symlink in a temp dir, prints the usage and exits 0
- [x] add the source guard before the CLI dispatch in `bin/fortivpn`
- [x] run `bash tests/fortivpn.test.sh` and `node --test tests/` - must pass before task 2

### Task 2: Parse the pasted redirect

**Files:**
- Modify: `tests/fortivpn.test.sh`
- Modify: `bin/fortivpn`

- [x] write tests for accepted lines: full URL, `localhost`, no scheme, surrounding whitespace, parameters after the id, an id with `-`
- [x] write tests for rejected lines: other host, other port, `https://`, other path, empty id, `_` or `%` in the id, an id of 1024 characters, the login URL of the gateway, an empty line
- [x] add `saml_redirect_id` to `bin/fortivpn`, built on `SAML_PORT`
- [x] run tests - must pass before task 3

### Task 3: Deliver the id to openfortivpn

**Files:**
- Modify: `tests/fortivpn.test.sh`
- Modify: `bin/fortivpn`

- [x] write a test with a stubbed `curl`: the URL `http://127.0.0.1:8020/?id=<id>` arrives on stdin, the id is not among the arguments, and `--noproxy '*'` is
- [x] write a test: `curl` refuses twice (exit 7), then succeeds → `deliver_saml_id` returns 0 after three calls
- [x] write a test: `curl` always refuses → returns 1 after the retry limit; `sleep` is stubbed so the test does not wait
- [x] add `deliver_saml_id` to `bin/fortivpn`
- [x] run tests - must pass before task 4

### Task 4: Open the browser and copy the URL without session detection

**Files:**
- Modify: `tests/fortivpn.test.sh`
- Modify: `bin/fortivpn`

- [x] write tests for `open_saml_browser` with stubbed commands: `WAYLAND_DISPLAY` set → direct launch; unset with an active graphical session → `systemd-run --user`; unset without a session → returns 1 and launches nothing
- [x] write tests for `copy_saml_url`: `wl-copy` called with the URL when `WAYLAND_DISPLAY` is set, not called when unset; a failing `wl-copy` still returns 0
- [x] write tests for `show_saml_url`: with `INTERACTIVE` set it launches the browser, copies and prints the URL; with `INTERACTIVE` empty it launches the browser, prints the URL and calls neither `wl-copy` nor the OSC 52 function; without a graphical session it still prints the URL and returns 0
- [x] add `open_saml_browser` and `copy_saml_url` to `bin/fortivpn`
- [x] rewrite `show_saml_url` on top of them, without `SSH_CONNECTION` and the port-forward box; remove the `box` helper
- [x] run tests - must pass before task 5

### Task 5: Read the paste while waiting for the tunnel

**Files:**
- Modify: `tests/fortivpn.test.sh`
- Modify: `bin/fortivpn`

- [x] write tests for `handle_paste` with a stubbed `deliver_saml_id`: valid redirect → delivered, returns 0; invalid line → the message, no delivery, returns 1; empty line → silent, returns 1; delivery failed → the "not listening" message, returns 1
- [x] write tests for `follow_invocation` with `INTERACTIVE=1`, stdin from a pipe, a stubbed `journalctl` that prints the `Authenticate at '…'` line, a stubbed `unit_property` (`activating` a few times, then `active`) and a stubbed `deliver_saml_id`: a valid paste is delivered once and a second line is not read; an invalid paste leaves the loop running to `Tunnel is up`; end of input stops the reading and the loop still returns 0; a last line without a newline is delivered
- [x] write a test: `show_saml_url` prints the paste instruction only when `INTERACTIVE`
- [x] add `handle_paste` to `bin/fortivpn`; print the paste instruction in `show_saml_url`
- [x] read stdin in `follow_invocation` as described in Technical Details
- [x] update `usage` in `bin/fortivpn`
- [x] write a test: the usage text names the paste and no longer says that the URL is printed only over SSH
- [x] run tests - must pass before task 6

### Task 6: Wrapper that restarts the SAML listener

**Files:**
- Create: `system/openfortivpn-saml`
- Modify: `tests/fortivpn.test.sh`

- [x] add a fake openfortivpn to the tests: its behaviour comes from an environment variable, a counter file tells the runs apart
- [x] write a test: two give-ups, then a tunnel → three runs; every line passed through unchanged and in order, including a line with leading spaces and a backslash and a last line without a newline
- [x] write a test: another error → one run, the wrapper exits with the status of openfortivpn
- [x] write a test: the give-up line after `Tunnel is up and running.` → no further run
- [x] write a test: SIGTERM to the wrapper and the fake at once while the tunnel is up → the line the fake prints on shutdown is passed through, no further run, the status of the fake
- [x] write a test: on SIGTERM the fake prints the give-up line and exits 1 → no further run (this fails without the flag)
- [x] write a test: the fake closes its output, sleeps, then exits 5; SIGTERM reaches the wrapper during the sleep → the wrapper exits 5
- [x] write a test: the fake is killed by SIGTERM while it waits for the login → the wrapper ends by SIGTERM itself, not with an exit code (the parent bash reports `Terminated` for it)
- [x] write a test: an invalid profile name → `ERROR:  invalid profile '<name>'`, non-zero exit, openfortivpn not run
- [x] create `system/openfortivpn-saml` (mode 755 in git)
- [x] run tests - must pass before task 7

### Task 7: Install and remove the wrapper

**Files:**
- Modify: `system/saml.conf`
- Modify: `install.sh`
- Modify: `uninstall.sh`
- Modify: `tests/fortivpn.test.sh`

- [x] write a test: the path in `ExecStart` of `system/saml.conf`, the path `install.sh` installs to and the path `uninstall.sh` removes are the same
- [x] write a test: `bash -n` passes for `install.sh`, `uninstall.sh`, `bin/fortivpn` and `system/openfortivpn-saml`
- [x] `system/saml.conf`: `ExecStart` through the wrapper, `NotifyAccess=all`, `SyslogIdentifier=openfortivpn`, the corrected comment
- [x] `install.sh`: add the wrapper to the list of required files; install it root-owned with mode 755 before the drop-in; update the header comment
- [x] `uninstall.sh`: remove the wrapper; update the header comment
- [x] run tests - must pass before task 8

### Task 8: Verify acceptance criteria

- [x] verify every item of the Overview is implemented
- [x] verify the edge cases of Technical Details: invalid paste, closed port, second paste, end of input, old drop-in without the wrapper, a host without a graphical session
- [x] ➕ write a test: in `follow_invocation` a delivery to a closed port keeps the reading on, and the redirect pasted again is delivered (the closed port was tested only in `handle_paste`)
- [x] ➕ list the ASCII letters and digits one by one in the id, profile, host and port checks: in a UTF-8 locale the ranges also match `é` or `²`; tests in `en_US.utf8`
- [x] ➕ bound the read of the paste and keep a partial line: Ctrl+D after typed text made the unbounded `read` block the watch of the unit; test on a pseudo-terminal
- [x] `grep -n -E 'SSH_CONNECTION|box ' bin/fortivpn` finds nothing
- [x] `git diff --stat main` lists no change in `Panel.qml`, `Service.qml`, `Model.js`, `i18n/`
- [x] run the full suite on a terminal and with output piped to a file: `bash tests/fortivpn.test.sh && node --test tests/`; the results are the same

### Task 9: [Final] Update documentation

**Files:**
- Modify: `README.md`

- [x] README, Install: the wrapper among the steps of `install.sh`; after `omarchy plugin update`, one rerun of `install.sh` installs it
- [x] README, Use: `fortivpn up` and `toggle` on a terminal open the browser, copy the URL and accept the pasted redirect
- [x] README: replace "Login over SSH" with a section on logging in from another device: the paste first, the port forward as the alternative, the 5 minutes; a redirect the gateway rejects ends the attempt
- [x] README, same section: an attempt started from the widget or the key takes the paste through `fortivpn up` on a terminal, which attaches to it; `fortivpn toggle` would disconnect it instead
- [x] README, Uninstall and Development: the wrapper in the list of removed files; `bash tests/fortivpn.test.sh`
- [x] no CLAUDE.md in the repository: nothing to update there
- the plan stays in `docs/plans/`: the harness moves it to `docs/plans/completed/` after all phases finish

## Post-Completion

*Manual steps and other systems; informational only.*

**Checks under systemd and against the real gateway**, after `install.sh` on this machine:
- login in the local browser: the tunnel comes up without a paste; `systemctl status` shows the wrapper as the
  main PID and the unit as active, so `READY=1` from the child was accepted;
- login on another device, paste within 50 s;
- paste later than 50 s: the journal shows a second `Listening for SAML login`, the paste is accepted;
- no login at all: the attempt ends after 5 minutes with `Timed out waiting for the SAML login and the tunnel`;
- `fortivpn down` while connecting: before `reset-failed`, `systemctl show -p Result` says `success` and the
  unit is `inactive`;
- `fortivpn down` while up: the unit stops cleanly, routes and DNS are restored;
- `fortivpn log` shows the lines tagged `openfortivpn`, as before;
- through herdr over SSH: the prompt works, and whether OSC 52 reaches the client's clipboard (not known yet);
- a plain SSH session to a machine with a graphical session: the browser opens there through `systemd-run --user`.

**Not covered by the tests**: the wrapper's branch that passes a SIGTERM on to an openfortivpn started after the
signal (`system/openfortivpn-saml`, the `kill -TERM "$child"` after the start). The signal has to arrive between
the restart check and the next start; no deterministic test reaches that window. Check it by reading the code.

**Other machines**: `omarchy plugin update sergey-frv.openfortivpn`, then
`~/.config/omarchy/plugins/sergey-frv.openfortivpn/install.sh` once, to get the wrapper and the new drop-in.
