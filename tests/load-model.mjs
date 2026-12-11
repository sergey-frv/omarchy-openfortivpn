// Loads a module of model/ into node, which does not know the `.import` lines
// of QML: the modules it names are loaded first and passed in under their names.
import { readFileSync } from "node:fs"
import vm from "node:vm"

const loaded = {}

export function loadModel(name) {
  if (loaded[name]) return loaded[name]
  const imports = []
  const code = readFileSync(new URL(`../model/${name}.js`, import.meta.url), "utf8")
    .replace(/^\.import "(\w+)\.js" as \1$/gm, (line, other) => { imports.push(other); return "" })
  const names = [...code.matchAll(/^(?:var|function) (\w+)/gm)].map(match => match[1])
  const run = vm.compileFunction(`${code}\nreturn { ${names.join(", ")} }`, imports, { filename: `model/${name}.js` })
  return loaded[name] = run(...imports.map(loadModel))
}
