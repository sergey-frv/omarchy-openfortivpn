// Tests for the polkit rule, system/50-openfortivpn.rules, which is JavaScript.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import vm from "node:vm"

const MANAGE_UNITS = "org.freedesktop.systemd1.manage-units"

function loadPolkitRule() {
  const rules = []
  const polkit = { Result: { YES: "yes", NOT_HANDLED: "not handled" }, addRule: rule => rules.push(rule) }
  vm.runInNewContext(readFileSync(new URL("../system/50-openfortivpn.rules", import.meta.url), "utf8"), { polkit })
  assert.equal(rules.length, 1)
  return rules[0]
}

const polkitRule = loadPolkitRule()

// What polkit answers; details the action does not have are undefined, as in polkit
function polkitAnswer(unit, verb, { id = MANAGE_UNITS, groups = ["wheel"] } = {}) {
  const details = { unit, verb }
  return polkitRule({ id, lookup: key => details[key] }, { isInGroup: group => groups.includes(group) })
}

// Every verb of systemd for manage-units, with none and two that do not exist
const VERBS = ["start", "stop", "restart", "reset-failed", "reload", "try-restart", "reload-or-restart",
  "reload-or-try-restart", "kill", "kill-subgroup", "set-property", "ref", "clean", "freeze", "thaw",
  undefined, "", "Start", "start "]

function allowedVerbs(unit, options) {
  return VERBS.filter(verb => polkitAnswer(unit, verb, options) !== "not handled")
}

test("polkit: wheel starts and stops the VPN, and only starts the unit that applies the list", () => {
  for (const profile of ["work", "work-old_2", "_", "-"]) {
    assert.deepEqual(allowedVerbs(`openfortivpn@${profile}.service`), ["start", "stop", "restart", "reset-failed"])
    assert.deepEqual(allowedVerbs(`openfortivpn-split@${profile}.service`), ["start"])
  }
  assert.equal(polkitAnswer("openfortivpn-split@work.service", "start"), "yes")
})

test("polkit: the refresh units belong to systemd alone", () => {
  for (const unit of ["openfortivpn-split-refresh@work.service", "openfortivpn-split-refresh@work.timer"]) {
    assert.deepEqual(allowedVerbs(unit), [], unit)
  }
})

test("polkit: names that only look like the allowed units are not handled", () => {
  for (const base of ["openfortivpn", "openfortivpn-split"]) {
    const units = [
      `${base}@.service`, `${base}.service`, `${base}@work`, `${base}@work.timer`, `${base}@work.socket`,
      `${base}@workXservice`, `${base}@work.service.timer`, `${base}@work.service.d`, `${base}@work.services`,
      `x${base}@work.service`, ` ${base}@work.service`, `../${base}@work.service`, `system-${base}@work.service`,
      `${base}@work.service\n`, `${base}@work.service `, `${base}@work.service\0`,
      `sshd.service\n${base}@work.service`, `${base}@work.service\nsshd.service`,
      `${base}@work.service sshd.service`, `${base}@work\n.service`, `${base}@a b.service`,
      `${base}@a/b.service`, `${base}@../work.service`, `${base}@a.b.service`, `${base}@a@b.service`,
      `${base}@a:b.service`, `${base}@a\\x2db.service`, `${base}@*.service`, `${base}@%i.service`,
      `${base}@w\u00f6rk.service`, `${base}@work\u00b2.service`, `${base}@w\u043erk.service`,
      `${base.toUpperCase()}@work.service`, `${base}@work.SERVICE`, `${base}\u0040\u200bwork.service`
    ]
    for (const unit of units) assert.deepEqual(allowedVerbs(unit), [], JSON.stringify(unit))
  }
  for (const unit of ["openfortivpn-splitter@work.service", "openfortivpn-saml@work.service",
    "openfortivpn_split@work.service", "openfortivpnXsplit@work.service", "sshd.service", "", undefined]) {
    assert.deepEqual(allowedVerbs(unit), [], JSON.stringify(unit))
  }
})

test("polkit: other users, groups and actions are not handled", () => {
  for (const unit of ["openfortivpn@work.service", "openfortivpn-split@work.service"]) {
    assert.deepEqual(allowedVerbs(unit, { groups: [] }), [])
    assert.deepEqual(allowedVerbs(unit, { groups: ["users", "wheels"] }), [])
    for (const id of ["org.freedesktop.systemd1.manage-unit-files", "org.freedesktop.systemd1.reload-daemon",
      "org.freedesktop.systemd1.set-environment", "org.freedesktop.policykit.exec", MANAGE_UNITS + "x"]) {
      assert.deepEqual(allowedVerbs(unit, { id }), [], id)
    }
  }
})
