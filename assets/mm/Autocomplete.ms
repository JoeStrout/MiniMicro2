// Autocomplete: the port of Mini Micro 1's Autocomplete.cs.
//
// Given the partial command line, suggest the text that would complete the
// identifier (or dot chain) at its end: the longest common prefix of every name
// that could go there, minus what is already typed.  Console.ms shows it faded
// ahead of the cursor, and Tab accepts it.
//
// The names come from the child interpreter's globals (Shell passes in
// interp.globalMap), up each map's __isa chain, plus intrinsics and keywords at
// global scope.

Autocomplete = {}

// MiniScript 2's reserved words, which include Mini Micro 1's specialGlobals
// (self, super, globals, locals, outer).
_keywords = ["and", "break", "continue", "else", "end", "false", "for",
  "function", "globals", "if", "in", "isa", "locals", "new", "not", "null",
  "or", "outer", "return", "self", "super", "then", "true", "while"]

// Intrinsics that Mini Micro 1 would call when one appears mid-chain, as in
// `file.` or `string.`.  It called any intrinsic at all; these are the ones
// here that take no arguments, have no side effects, and return a map.
_mapIntrinsics = ["file", "http", "raylib", "physicsCore", "version",
  "intrinsics", "Interp", "string", "list", "map", "number", "funcRef"]

_isChainChar = function(c)
	if c >= "a" and c <= "z" then return true
	if c >= "A" and c <= "Z" then return true
	if c >= "0" and c <= "9" then return true
	return c == "_" or c == "." or c == "(" or c == ")" or c.code > 127
end function

_commonPrefix = function(a, b)
	if a == null then return b
	i = 0
	while i < a.len and i < b.len and a[i] == b[i]
		i += 1
	end while
	return a[:i]
end function

// Look a key up in a map, following __isa, without invoking anything.
_lookup = function(m, key, depth=100)
	while m isa map and depth > 0
		if m.hasIndex(key) then return @m[key]
		if not m.hasIndex("__isa") then return null
		m = @m.__isa
		depth -= 1
	end while
	return null
end function

// Add to matches every name in m (and up its __isa chain) starting with prefix.
_gatherMatches = function(m, prefix, matches, depth=100)
	if depth < 1 then return
	for k in m.indexes
		if not k isa string or k == "" then continue
		if k == "__isa" then
			if @m.__isa isa map then _gatherMatches m.__isa, prefix, matches, depth-1
		else if k[0] != "_" and k.indexOf(prefix) == 0 then
			matches.push k
		end if
	end for
end function

// Return the completion for partialInput, or null if there is none.
Autocomplete.suggest = function(globalMap, partialInput)
	if not partialInput or partialInput[-1] == "." then return null

	// Back up to the start of the identifier, or chain of them joined by dots.
	start = partialInput.len - 1
	while start > 0 and _isChainChar(partialInput[start-1])
		start -= 1
	end while
	parts = partialInput[start:].split(".")

	// Each part must name a map exactly, except the last, which we complete.
	m = globalMap
	firstPart = 0
	if parts[0].len > 9 and parts[0][:8] == "display(" and parts[0][-1] == ")" then
		n = parts[0][8:-1]
		if str(n.val) != n or n.val > 7 then return null
		m = display(n.val)
		firstPart = 1
	else if parts[0] == "globals" or parts[0] == "locals" or parts[0] == "outer" then
		// Without a running stack frame, globals is all we can offer for these.
		firstPart = 1
	end if

	for i in range(firstPart, parts.len - 2, 1)
		v = _lookup(m, parts[i])
		if v == null and refEquals(m, globalMap) and
		  _mapIntrinsics.indexOf(parts[i]) != null then
			v = intrinsics[parts[i]]
		end if
		if not v isa map then return null
		m = v
	end for
	prefix = parts[-1]

	matches = []
	_gatherMatches m, prefix, matches
	if refEquals(m, globalMap) then
		for name in intrinsics.indexes
			if name[0] != "_" and name.indexOf(prefix) == 0 then matches.push name
		end for
		for name in _keywords
			if name.indexOf(prefix) == 0 then matches.push name
		end for
	end if

	suggestion = null
	for name in matches
		suggestion = _commonPrefix(suggestion, name)
		if suggestion == "" then return null
	end for
	if suggestion != null and suggestion.len > prefix.len then
		return suggestion[prefix.len:]
	end if
	return null
end function

return Autocomplete
