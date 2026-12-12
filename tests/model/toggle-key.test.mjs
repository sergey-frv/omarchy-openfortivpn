// Tests for model/ToggleKey.js: the toggle key in Hyprland.
import { test } from "node:test"
import assert from "node:assert/strict"
import { loadModel } from "../load-model.mjs"

const ToggleKey = loadModel("ToggleKey")

test("validKeyChord accepts Hyprland chords and rejects anything that could leave the Lua string", () => {
  assert.equal(ToggleKey.validKeyChord("SUPER + ALT + V"), "SUPER + ALT + V")
  assert.equal(ToggleKey.validKeyChord("super+alt+v"), "super + alt + v")
  assert.equal(ToggleKey.validKeyChord("SUPER + code:55"), "")
  assert.equal(ToggleKey.validKeyChord('SUPER + V") os.execute("x'), "")
  assert.equal(ToggleKey.validKeyChord(""), "")
  assert.equal(ToggleKey.validKeyChord(null), "")
})

test("toggleBindArgv replaces the plugin's bind, or only removes it without a key", () => {
  const bind = ToggleKey.toggleBindArgv("SUPER + ALT + V")
  assert.deepEqual(bind.slice(0, 2), ["hyprctl", "eval"])
  assert.match(bind[2], /old:remove\(\)/)
  assert.match(bind[2], /hl\.bind\("SUPER \+ ALT \+ V", hl\.dsp\.event\("sergey-frv\.openfortivpn:toggle"\)/)
  const off = ToggleKey.toggleBindArgv("")
  assert.match(off[2], /old:remove\(\)/)
  assert.doesNotMatch(off[2], /hl\.bind/)
})

test("panelBindArgv opens the panel through the shell, in a bind of its own", () => {
  const bind = ToggleKey.panelBindArgv("SUPER + SHIFT + V")
  assert.match(bind[2], /_G\.sergey_frv_openfortivpn_panel = hl\.bind\("SUPER \+ SHIFT \+ V", hl\.dsp\.exec_cmd\("omarchy-shell shell toggle sergey-frv\.openfortivpn"\)/)
  assert.doesNotMatch(bind[2], /_toggle/)
  const off = ToggleKey.panelBindArgv("")
  assert.match(off[2], /old:remove\(\)/)
  assert.doesNotMatch(off[2], /hl\.bind/)
  // A chord that could leave the Lua string binds nothing
  assert.doesNotMatch(ToggleKey.panelBindArgv('SUPER + V") os.execute("x')[2], /hl\.bind/)
})

test("toggleKeyConflict names another global bind on the chord and ignores the plugin's own", () => {
  const binds = JSON.stringify([
    { key: "V", modmask: 72, submap: "", description: "OpenFortiVPN: toggle", dispatcher: "__lua", arg: "" },
    { key: "V", modmask: 65, submap: "", description: "OpenFortiVPN: panel", dispatcher: "__lua", arg: "" },
    { key: "v", modmask: 68, submap: "", description: "Clipboard", dispatcher: "__lua", arg: "" },
    { key: "V", modmask: 72, submap: "resize", description: "In a submap", dispatcher: "__lua", arg: "" },
    { key: "B", modmask: 72, submap: "", description: "", dispatcher: "exec", arg: "brave" },
  ])
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + ALT + V", binds), "")
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + SHIFT + V", binds), "")
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + CTRL + V", binds), "Clipboard")
  assert.equal(ToggleKey.toggleKeyConflict("super + alt + b", binds), "exec brave")
  assert.equal(ToggleKey.toggleKeyConflict("SUPER + ALT + V", "not json"), "")
  assert.equal(ToggleKey.toggleKeyConflict("HYPER + V", binds), "")
})
