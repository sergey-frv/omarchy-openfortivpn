// What several test files use.
import { readFileSync } from "node:fs"

export const MARKUP = '<img src="https://example.invalid/x">'
export const CLI = "/home/user/.local/bin/fortivpn"

// A file of the repository as text
export function source(name) {
  return readFileSync(new URL("../" + name, import.meta.url), "utf8")
}

// What `fortivpn status --json` prints
export function status(obj) {
  return JSON.stringify(obj)
}

// What a command of the CLI ended with
export function run(change = {}) {
  return { exitCode: 0, timedOut: false, output: "", errors: "", ...change }
}
