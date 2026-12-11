// Tests for model/PublicIp.js: the public address.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MARKUP } from "../fixtures.mjs"
import { loadModel } from "../load-model.mjs"

const PublicIp = loadModel("PublicIp")
const Values = loadModel("Values")

test("public address: parsed from Cloudflare's trace, validated, refetched after a minute", () => {
  assert.equal(PublicIp.parseTrace("fl=1\nh=1.1.1.1\nip=203.0.113.5\nts=1\n"), "203.0.113.5")
  assert.equal(PublicIp.parseTrace("ip=2001:db8::1\n"), "2001:db8::1")
  for (const raw of ["", "ip=\n", "ip=203.0.113.5; rm -rf /\n", "ip=" + MARKUP, "no ip here", null]) assert.equal(PublicIp.parseTrace(raw), "", String(raw))
  // The list of a split tunnel leads past it: only then the lookup is bound to the tunnel.
  for (const mode of ["full", "", undefined]) {
    assert.deepEqual(PublicIp.publicIpArgv(mode), ["curl", "-fsS", "--max-time", "5", "--", "https://www.cloudflare.com/cdn-cgi/trace"])
  }
  assert.deepEqual(PublicIp.publicIpArgv("split"), ["curl", "-fsS", "--interface", "if!ppp0", "--max-time", "5", "--", "https://www.cloudflare.com/cdn-cgi/trace"])
  assert.deepEqual(Values.copyArgv("2001:db8::1"), ["wl-copy", "--", "2001:db8::1"])
  assert.equal(PublicIp.publicIpStale(0, 1000), true)
  assert.equal(PublicIp.publicIpStale(1000, 30000), false)
  assert.equal(PublicIp.publicIpStale(1000, 62000), true)
  assert.equal(PublicIp.publicIpStale(5000, 1000), true)
})
