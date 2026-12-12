// The key that toggles the tunnel. The plugin binds it in Hyprland itself
// (see toggleBindArgv); the bind raises TOGGLE_EVENT, which the service
// handles. The setting value is untrusted: it becomes part of a Lua string.
.import "Strings.js" as Strings

var TOGGLE_EVENT = "sergey-frv.openfortivpn:toggle"
var DEFAULT_TOGGLE_KEY = "SUPER + ALT + V"
// The description of the plugin's bind: tells it apart from other binds in
// `hyprctl binds -j`.
var TOGGLE_DESCRIPTION = "OpenFortiVPN: toggle"
// The key that opens and closes the panel, through the shell as the panels of
// Omarchy are opened.
var DEFAULT_PANEL_KEY = "SUPER + SHIFT + V"
var PANEL_DESCRIPTION = "OpenFortiVPN: panel"
var PANEL_COMMAND = "omarchy-shell shell toggle sergey-frv.openfortivpn"

var MODIFIER_BITS = {
  SHIFT: 1, CAPS: 2, CTRL: 4, CONTROL: 4, ALT: 8, MOD1: 8, MOD2: 16, MOD3: 32,
  SUPER: 64, WIN: 64, LOGO: 64, MOD4: 64, META: 64, MOD5: 128
}

// A Hyprland chord such as "SUPER + ALT + V": up to six parts joined by "+",
// each letters, digits or "_". Anything else, the empty string included,
// is "": no key.
function validKeyChord(value) {
  if (typeof value !== "string") return ""
  var parts = value.split("+").map(function (part) { return part.trim() })
  if (parts.length > 6) return ""
  for (var i = 0; i < parts.length; i++) {
    if (!/^[A-Za-z0-9_]{1,24}$/.test(parts[i])) return ""
  }
  return parts.join(" + ")
}

// hyprctl eval that replaces one of the plugin's binds with one on the chord,
// or only removes it when the chord is "". The bind handle lives in Hyprland's
// Lua state, so a second call (a shell restart, a changed setting) removes the
// first bind instead of adding another. A config reload drops the bind: the
// service calls this again on the configreloaded event.
function bindArgv(name, chord, dispatcher, description) {
  var key = validKeyChord(chord)
  var handle = "_G.sergey_frv_openfortivpn_" + name
  var lua = "local old = " + handle + "; " +
    "if old and tostring(old) ~= \"HL.Keybind(expired)\" then old:remove() end; " +
    handle + " = nil"
  if (key !== "") {
    lua += "; " + handle + " = hl.bind(\"" + key + "\", " + dispatcher + ", { description = \"" + description + "\" })"
  }
  return ["hyprctl", "eval", lua]
}

function toggleBindArgv(chord) {
  return bindArgv("toggle", chord, "hl.dsp.event(\"" + TOGGLE_EVENT + "\")", TOGGLE_DESCRIPTION)
}

function panelBindArgv(chord) {
  return bindArgv("panel", chord, "hl.dsp.exec_cmd(\"" + PANEL_COMMAND + "\")", PANEL_DESCRIPTION)
}

// Another bind of Hyprland on the chord, read from `hyprctl binds -j`: its
// description (or its dispatcher when it has none), "" when the chord is
// free. Binds of a submap other than the global one, and the plugin's own
// two, do not count: the toggle key and the panel key are checked one by one. A bind on a scan code ("code:55") is listed without its key
// and cannot be matched. Output that does not parse counts as free.
function toggleKeyConflict(chord, raw) {
  var key = validKeyChord(chord)
  if (key === "") return ""
  var parts = key.split(" + ")
  var mask = 0
  for (var i = 0; i < parts.length - 1; i++) {
    var bit = MODIFIER_BITS[parts[i].toUpperCase()]
    if (bit === undefined) return ""
    mask |= bit
  }
  var name = parts[parts.length - 1].toLowerCase()
  var binds
  try {
    binds = JSON.parse(String(raw || ""))
  } catch (e) {
    return ""
  }
  if (!Array.isArray(binds)) return ""
  for (var j = 0; j < binds.length; j++) {
    var b = binds[j]
    if (!b || typeof b !== "object") continue
    if (b.description === TOGGLE_DESCRIPTION || b.description === PANEL_DESCRIPTION) continue
    if (b.submap && b.submap !== "") continue
    if (b.mouse === true) continue
    if (b.modmask !== mask || String(b.key || "").toLowerCase() !== name) continue
    var what = Strings.cleanText(String(b.description || ""), 80)
    if (what === "") what = Strings.cleanText(String(b.dispatcher || "") + " " + String(b.arg || ""), 80)
    return what !== "" ? what : "?"
  }
  return ""
}
