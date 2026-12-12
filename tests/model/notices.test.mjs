// Tests for model/Notices.js: the notifications.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const Notices = loadModel("Notices")

test("notification argv: neutralized, -- before text, never a shell string", () => {
  const G = "\u{F0498}  "
  const argv = Notices.noticeArgv({ kind: "failed", profile: "work", message: MARKUP + " see https://evil.example/" })
  assert.deepEqual(argv.slice(0, 4), ["notify-send", "-a", "OpenFortiVPN", "--"])
  assert.equal(argv[4], G + "VPN work failed")
  assert.doesNotMatch(argv[5], /[<>&]/)
  assert.doesNotMatch(argv[5], /https?:\/\//)
  assert.deepEqual(Notices.noticeArgv({ kind: "connected", profile: "work" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN work connected"])
  assert.deepEqual(Notices.noticeArgv({ kind: "disconnected", profile: "" }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN disconnected"])
  assert.deepEqual(Notices.noticeArgv({ kind: "connected", profile: MARKUP }), ["notify-send", "-a", "OpenFortiVPN", "--", G + "VPN connected"])
  assert.deepEqual(Notices.noticeArgv(null), [])
  assert.deepEqual(Notices.noticeArgv({ kind: "other" }), [])
  assert.deepEqual(Notices.noticeArgv({ kind: "changeFailed", profile: "work", message: "no DNS" }).slice(4),
    [G + "VPN work: the split tunnel change failed", "no DNS"])
  // A message that looks like an option stays after "--".
  const opt = Notices.noticeArgv({ kind: "failed", profile: "a", message: "-u critical" })
  assert.equal(opt[3], "--")
  assert.equal(opt[5], "-u critical")
})

test("noticeArgv for a taken key names the key and the bind that holds it", () => {
  const argv = Notices.noticeArgv({ kind: "keyTaken", key: "SUPER + CTRL + V", by: "Clipboard" }, null)
  assert.equal(argv[0], "notify-send")
  assert.match(argv[4], /SUPER \+ CTRL \+ V/)
  assert.match(argv[5], /Clipboard/)
  assert.match(argv[5], /set sergey-frv\.openfortivpn toggleKey /)
  const panel = Notices.noticeArgv({ kind: "keyTaken", key: "SUPER + SHIFT + V", by: "%2 $1", setting: "panelKey" }, null)
  assert.match(panel[5], /It runs: %2 \$1\. .* panelKey /)
})

test("the connected notification can be switched off; failures and drops cannot", () => {
  assert.equal(Notices.wantsNotice({ kind: "connected", profile: "work" }, false), false)
  assert.equal(Notices.wantsNotice({ kind: "connected", profile: "work" }, true), true)
  assert.equal(Notices.wantsNotice({ kind: "failed", profile: "work", message: "x" }, false), true)
  assert.equal(Notices.wantsNotice({ kind: "disconnected", profile: "work" }, false), true)
  assert.equal(Notices.wantsNotice(null, true), false)
})
