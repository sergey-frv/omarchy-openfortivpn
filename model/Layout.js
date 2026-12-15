// Keys of the panel in the Russian layout. The letters of the panel, and the
// vim keys the shell reads only as Latin letters, mean the same physical key
// in ЙЦУКЕН: о is j, Д is Shift+L, and the key of / gives a dot.
var CYRILLIC = "йцукенгшщзхъфывапролджэячсмитьбюё"
var LATIN = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`"

// The Latin character of the same key, or the text as it is.
function latinKey(text) {
  if (typeof text !== "string" || text.length !== 1) return text
  if (text === ".") return "/"
  var lower = CYRILLIC.indexOf(text)
  if (lower !== -1) return LATIN.charAt(lower)
  var upper = CYRILLIC.toUpperCase().indexOf(text)
  if (upper !== -1) return LATIN.charAt(upper).toUpperCase()
  return text
}
