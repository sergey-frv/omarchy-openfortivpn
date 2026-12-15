// The profiles: `fortivpn profiles --json` and the list the panel shows.
.import "Values.js" as Values

var MAX_PROFILES = 100

// `fortivpn profiles --json`: an array of names. Invalid names are dropped,
// duplicates folded, and the list bounded.
function parseProfiles(raw) {
  var text = typeof raw === "string" ? raw.trim() : ""
  if (text === "" || text.length > Values.MAX_RAW) return { ok: false, profiles: [] }
  var data
  try {
    data = JSON.parse(text)
  } catch (e) {
    return { ok: false, profiles: [] }
  }
  if (!Array.isArray(data)) return { ok: false, profiles: [] }
  var result = []
  for (var i = 0; i < data.length && result.length < MAX_PROFILES; i++) {
    var name = Values.validProfile(data[i])
    if (name !== "" && result.indexOf(name) === -1) result.push(name)
  }
  return { ok: true, profiles: result }
}

// The list the panel shows: the CLI's profiles, plus the current one if the
// list has not caught up with it. Both have passed parseProfiles and
// parseStatus.
function displayProfiles(profiles, current) {
  return current !== "" && profiles.indexOf(current) === -1 ? [current].concat(profiles) : profiles
}
