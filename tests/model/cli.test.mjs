// Tests for model/Cli.js: the CLI as a program.
import { test } from "node:test"
import assert from "node:assert/strict"
import { loadModel } from "../load-model.mjs"

const Cli = loadModel("Cli")

test("CLI path is absolute from HOME and the log command is quoted", () => {
  assert.equal(Cli.cliPath("/home/sf"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Cli.cliPath("/home/sf/"), "/home/sf/.local/bin/fortivpn")
  assert.equal(Cli.cliPath(""), "")
  assert.equal(Cli.cliPath("relative"), "")
  assert.equal(Cli.cliPath(undefined), "")
  assert.deepEqual(Cli.logArgv("/home/sf/.local/bin/fortivpn"), ["omarchy-launch-floating-terminal-with-presentation", "'/home/sf/.local/bin/fortivpn' log"])
  assert.deepEqual(Cli.logArgv("/home/o'brien/.local/bin/fortivpn")[1], "'/home/o'\\''brien/.local/bin/fortivpn' log")
  assert.deepEqual(Cli.logArgv(""), [])
})

test("cliError finds the reason in stderr, cliWarnings the warnings", () => {
  assert.equal(Cli.cliError("Error: VPN is not connected\n", 1), "VPN is not connected")
  assert.equal(Cli.cliError("Warning: a:1: x\nError: the reason\n", 1), "the reason")
  assert.equal(Cli.cliError("bash: line 1: oops\nmore\n", 1), "bash: line 1: oops")
  assert.equal(Cli.cliError("Warning: only this\n", 1), "exit 1")
  assert.equal(Cli.cliError("", 127), "exit 127")
  assert.equal(Cli.cliError(null, 15), "exit 15")
  // The end of a refused change says what became of the file: it stays readable
  const refused = "Could not apply the change to the tunnel: " + "x".repeat(400) + ". The profile file is as it was before"
  assert.equal(Cli.cliError("Error: " + refused, 1), refused)
  assert.ok(Cli.cliError("Error: " + "x".repeat(5000), 1).length <= 1000)
  assert.equal(Cli.cliError("Error: a\u001b[31mb\u0007", 1), "a[31mb")

  assert.deepEqual(Cli.cliWarnings("Warning: first\nnoise\nWarning: sec\u0007ond\nError: x\n"), ["first", "second"])
  assert.deepEqual(Cli.cliWarnings(""), [])
  assert.deepEqual(Cli.cliWarnings(null), [])
  assert.equal(Cli.cliWarnings("Warning: x\n".repeat(5000)).length, 20)
})
