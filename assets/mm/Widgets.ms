// Widgets: the general-purpose UI pieces -- text helpers, TextField, Button,
// Menu, ScrollBar, and a Dialog frame -- shared by the code editor (EditorUI)
// and the disk dialogs (DiskBrowser).  Ported from Mini Micro 1's Unity UI,
// drawn with raylib primitives and MM1's DialogUI.png sprites.
//
// This file must stay self-contained: raw raylib and intrinsics only, nothing
// from lib/ and no imports.  DiskBrowser runs in the trusted interpreter, which
// cannot import and must share no object with any other VM, so main.ms hands
// it a private copy of this source instead (see _diskSource there).

rl = raylib
LF = char(10)

// The shared state: fonts, art, and the area menus and dialogs keep within.
// Clients set what applies to them; nothing here is required before drawing.
UI = {}
UI.fontPath = "/hw/fonts/DejaVuSans.ttf"
UI.size = 18			// the default text size
UI.smallSize = 16		// dialog labels, list headers, buttons, fields
UI.icons = {}			// textures, by name; DialogUI is the sprite sheet below
UI.spriteScale = 0.5	// DialogUI is drawn at this scale by default
UI.bounds = [0, 0, rl.GetScreenWidth, rl.GetScreenHeight]	// left, top, width, height
UI.fonts = {}			// size -> font

pal = {}
pal.text = [45, 45, 45, 255]
pal.dimText = [150, 150, 150, 255]
pal.toolbar = [196, 197, 196, 255]
pal.panel = [206, 206, 206, 255]
pal.listBack = [226, 226, 226, 255]
pal.header = [214, 214, 214, 255]
pal.white = [255, 255, 255, 255]
pal.border = [110, 110, 110, 255]
pal.divider = [170, 170, 170, 255]
pal.fieldBorder = [140, 140, 140, 255]
pal.focusRing = [90, 140, 240, 255]
pal.selection = [168, 200, 255, 255]
pal.hilite = [70, 110, 220, 255]
pal.error = [204, 0, 0, 255]
pal.tag = [255, 255, 225, 255]
pal.shadow = [0, 0, 0, 60]
pal.scrim = [0, 0, 0, 40]
pal.scrollTrack = [226, 226, 226, 255]
pal.scrollThumb = [170, 170, 170, 255]

_min = function(a, b)
	if a < b then return a else return b
end function

_max = function(a, b)
	if a > b then return a else return b
end function

_clamp = function(x, lo, hi)
	if x < lo then return lo
	if x > hi then return hi
	return x
end function

_inRect = function(p, r)
	return r[0] <= p.x < r[0] + r[2] and r[1] <= p.y < r[1] + r[3]
end function

// m[k], or a default when m has no such key.
_get = function(m, k, default=null)
	if m.hasIndex(k) then return m[k]
	return default
end function

keyHit = function(k)
	return rl.IsKeyPressed(k) or rl.IsKeyPressedRepeat(k)
end function

// A letter chord: the letter's key, pressed this frame (with a modifier the
// caller checks).
chord = function(letter)
	return rl.IsKeyPressed(rl["KEY_" + letter.upper])
end function

isEnter = function
	return rl.IsKeyPressed(rl.KEY_ENTER) or rl.IsKeyPressed(rl.KEY_KP_ENTER)
end function

// Host file names and editor text can be anything, so fonts carry Latin-1
// and the typographic punctuation, not just ASCII.
_codepoints = range(32, 126) + range(160, 383) + [8211, 8212, 8216, 8217, 8220, 8221, 8226, 8230]

// The UI font at a size (rasterized per size, since scaling one blurs it), or
// null before there is a window to load it into.
fontFor = function(size)
	if UI.fonts.hasIndex(size) then return UI.fonts[size]
	if not rl.IsWindowReady then return null
	f = rl.LoadFontEx(UI.fontPath, size, _codepoints, _codepoints.len)
	rl.SetTextureFilter f.texture, rl.TEXTURE_FILTER_BILINEAR
	UI.fonts[size] = f
	return f
end function

loadFonts = function
	fontFor UI.size
	fontFor UI.smallSize
end function

// Everything a frame's widgets may want, read once: typed characters come
// from a queue, so only one reader may drain it.
readInput = function
	inp = {}
	inp.shift = rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT)
	inp.ctrl = rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL)
	inp.cmd = rl.IsKeyDown(rl.KEY_LEFT_SUPER) or rl.IsKeyDown(rl.KEY_RIGHT_SUPER)
	inp.alt = rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT)
	inp.mod = inp.cmd or inp.ctrl
	// A chord may also deliver a character; ignore it.  So do the Private Use
	// codes some platforms send for function keys.
	inp.chars = []
	while true
		c = rl.GetCharPressed
		if c == 0 then break
		if inp.mod or c < 32 or 57344 <= c <= 63743 then continue
		inp.chars.push char(c)
	end while
	inp.mouse = rl.GetMousePosition
	inp.pressed = rl.IsMouseButtonPressed(0)
	inp.down = rl.IsMouseButtonDown(0)
	inp.wheel = rl.GetMouseWheelMoveV
	return inp
end function

// MM1's IsTokenChar: what option-arrow skips over.  The dot counts only
// within a number.
isTokenChar = function(c, state)
	if c == "." then return state.numeric
	if "0" <= c <= "9" then
		state.numeric = true
		return true
	end if
	if c <= "/" or ":" <= c <= "@" or "{" <= c <= "~" then return false
	return true
end function

// Remembers the last click, so the next can tell whether it doubles it.
// `what` names the thing clicked: a click on something else is not a double.
_lastClick = {"what": null, "time": -99}
isDoubleClick = function(what)
	if what isa map then same = refEquals(_lastClick.what, what) else same = (_lastClick.what == what)
	result = (same and time - _lastClick.time < 0.4)
	_lastClick.what = what
	_lastClick.time = time
	if result then _lastClick.what = null	// (a third click starts over)
	return result
end function

//----------------------------------------------------------------------
// Drawing helpers.  A null size is UI.size.
//----------------------------------------------------------------------

textWidth = function(s, size=null)
	if size == null then size = UI.size
	f = fontFor(size)
	if f then return rl.MeasureTextEx(f, s, size, 0).x
	return s.len * size * 0.55
end function

drawText = function(s, x, y, c=null, size=null)
	if c == null then c = pal.text
	if size == null then size = UI.size
	f = fontFor(size)
	if f then rl.DrawTextEx f, s, [round(x), round(y)], size, 0, c
end function

// Text vertically centered in a rect's height, at x.
drawTextIn = function(s, x, r, c=null, size=null)
	if size == null then size = UI.size
	drawText s, x, r[1] + floor((r[3] - size) / 2), c, size
end function

// Text centered both ways in a rect.
drawTextCentered = function(s, r, c=null, size=null)
	drawTextIn s, r[0] + floor((r[2] - textWidth(s, size)) / 2), r, c, size
end function

// Shorten proportional s from the right to fit in width w.
fitRight = function(s, w, size=null)
	if textWidth(s, size) <= w then return s
	while s and textWidth(s + "…", size) > w
		s = s[:-1]
	end while
	return s + "…"
end function

// Break s into lines no wider than w, at spaces.
wrapText = function(s, w, size=null)
	lines = []
	line = ""
	for word in s.split(" ")
		if line == "" then t = word else t = line + " " + word
		if line != "" and textWidth(t, size) > w then
			lines.push line
			line = word
		else
			line = t
		end if
	end for
	lines.push line
	return lines
end function

roundRect = function(r, radius, c)
	m = _min(r[2], r[3])
	if m > 0 then rl.DrawRectangleRounded r, _min(1, radius * 2 / m), 8, c
end function

roundRectLines = function(r, radius, c, thick=1)
	m = _min(r[2], r[3])
	if m > 0 then rl.DrawRectangleRoundedLinesEx r, _min(1, radius * 2 / m), 8, thick, c
end function

drawCheck = function(x, y, size, c)
	rl.DrawLineEx [x + size*0.2, y + size*0.5], [x + size*0.42, y + size*0.75], 2, c
	rl.DrawLineEx [x + size*0.42, y + size*0.75], [x + size*0.82, y + size*0.22], 2, c
end function

drawCheckbox = function(x, y, checked)
	rl.DrawRectangle x, y, 16, 16, pal.white
	rl.DrawRectangleLines x, y, 16, 16, pal.border
	if checked then drawCheck x, y, 16, pal.text
end function

drawChecker = function(r, cell=8)
	rl.DrawRectangle r[0], r[1], r[2], r[3], pal.white
	for y in range(0, r[3] - 1, cell)
		for x in range(0, r[2] - 1, cell)
			if (x/cell + y/cell) % 2 then
				rl.DrawRectangle r[0] + x, r[1] + y, _min(cell, r[2] - x), _min(cell, r[3] - y), [200, 200, 200, 255]
			end if
		end for
	end for
end function

// A texture stretched into a rect.
drawIcon = function(tex, r, tint=null)
	if tint == null then tint = pal.white
	rl.DrawTexturePro tex, [0, 0, tex.width, tex.height], r, [0, 0], 0, tint
end function

// Mini Micro 1's dialog art (UI.icons.DialogUI): [source rect, borders as
// [left, top, right, bottom]], from the sprite sheet's Unity import settings
// (whose rects count from the bottom; these are flipped).
sprites = {}
sprites.dialog = [[0, 0, 256, 144], [35, 53, 40, 45]]
sprites.button = [[0, 144, 128, 48], [35, 23, 34, 24]]
sprites.listHeader = [[131, 145, 48, 47], [20, 20, 20, 20]]
sprites.bevelUp = [[0, 193, 64, 63], [21, 20, 21, 19]]
sprites.bevelDown = [[65, 193, 64, 63], [19, 20, 19, 19]]
sprites.thumb = [[206, 142, 25, 30], [0, 0, 0, 0]]

// Draw a nine-slice sprite: corners keep their size (at scale sc), edges and
// middle stretch.  Borders shrink, as in Unity, when dest is too small.
nineSlice = function(sprite, dest, tint, sc=null)
	if not UI.icons.hasIndex("DialogUI") then return
	tex = UI.icons.DialogUI
	if sc == null then sc = UI.spriteScale
	src = sprite[0]
	b = sprite[1]
	if b[1] + b[3] > 0 then sc = _min(sc, dest[3] / (b[1] + b[3]))
	if b[0] + b[2] > 0 then sc = _min(sc, dest[2] / (b[0] + b[2]))
	sx = [src[0], src[0] + b[0], src[0] + src[2] - b[2], src[0] + src[2]]
	sy = [src[1], src[1] + b[1], src[1] + src[3] - b[3], src[1] + src[3]]
	dx = [dest[0], dest[0] + b[0]*sc, dest[0] + dest[2] - b[2]*sc, dest[0] + dest[2]]
	dy = [dest[1], dest[1] + b[1]*sc, dest[1] + dest[3] - b[3]*sc, dest[1] + dest[3]]
	for i in range(0, 2)
		for j in range(0, 2)
			w = sx[i+1] - sx[i]
			h = sy[j+1] - sy[j]
			if w <= 0 or h <= 0 or dx[i+1] <= dx[i] or dy[j+1] <= dy[j] then continue
			rl.DrawTexturePro tex, [sx[i], sy[j], w, h], [dx[i], dy[j], dx[i+1] - dx[i], dy[j+1] - dy[j]], [0, 0], 0, tint
		end for
	end for
end function

// Multiply a color by a factor (Unity's button state tints work this way).
_shade = function(c, f, alpha=null)
	if alpha == null then alpha = c[3]
	return [round(c[0] * f), round(c[1] * f), round(c[2] * f), alpha]
end function

//----------------------------------------------------------------------
// TextField: a one-line text input
//----------------------------------------------------------------------

TextField = {}
TextField.text = ""
TextField.caret = 0
TextField.anchor = 0
TextField.scroll = 0
TextField.rect = [0, 0, 100, 24]
TextField.placeholder = ""
TextField.size = null		// text size; null for UI.smallSize
TextField.inset = 4			// from the left edge to the text
TextField.focusRing = true
TextField._dragging = false

TextField.Make = function(text="")
	f = new self
	f.text = text
	f.selectAll
	return f
end function

TextField.setText = function(s)
	self.text = s
	self.selectAll
end function

TextField.selectAll = function
	self.anchor = 0
	self.caret = self.text.len
end function

TextField._size = function
	if self.size == null then return UI.smallSize
	return self.size
end function

TextField._selRange = function
	if self.anchor < self.caret then return [self.anchor, self.caret]
	return [self.caret, self.anchor]
end function

TextField._replaceSel = function(s)
	r = self._selRange
	self.text = self.text[:r[0]] + s + self.text[r[1]:]
	self.caret = r[0] + s.len
	self.anchor = self.caret
end function

TextField._moveTo = function(p, extend)
	self.caret = _clamp(p, 0, self.text.len)
	if not extend then self.anchor = self.caret
end function

// Where option-arrow goes from the caret: past any non-token characters,
// then past the token, as the editor does.
TextField._wordFrom = function(d)
	s = self.text
	i = self.caret
	st = {"numeric": false}
	if d < 0 then
		while i > 0 and not isTokenChar(s[i-1], st)
			i -= 1
		end while
		while i > 0 and isTokenChar(s[i-1], st)
			i -= 1
		end while
	else
		while i < s.len and not isTokenChar(s[i], st)
			i += 1
		end while
		while i < s.len and isTokenChar(s[i], st)
			i += 1
		end while
	end if
	return i
end function

TextField._step = function(d, inp)
	if self.anchor != self.caret and not inp.shift and not inp.mod then
		r = self._selRange
		if d < 0 then self._moveTo r[0], false else self._moveTo r[1], false
	else if inp.cmd then
		if d < 0 then self._moveTo 0, inp.shift else self._moveTo self.text.len, inp.shift
	else if inp.alt or inp.ctrl then
		self._moveTo self._wordFrom(d), inp.shift
	else
		self._moveTo self.caret + d, inp.shift
	end if
end function

// Keys, for the field that has the keyboard.  Returns "enter", "escape",
// "tab", "changed", or null.
TextField.handleKeys = function(inp)
	before = self.text
	for c in inp.chars
		self._replaceSel c
	end for
	byWord = inp.alt or inp.ctrl
	if keyHit(rl.KEY_BACKSPACE) then
		if self.anchor == self.caret then
			if byWord then self.anchor = self._wordFrom(-1) else self.anchor = _max(0, self.caret - 1)
		end if
		self._replaceSel ""
	end if
	if keyHit(rl.KEY_DELETE) then
		if self.anchor == self.caret then
			if byWord then self.anchor = self._wordFrom(1) else self.anchor = _min(self.text.len, self.caret + 1)
		end if
		self._replaceSel ""
	end if
	if keyHit(rl.KEY_LEFT) then self._step -1, inp
	if keyHit(rl.KEY_RIGHT) then self._step 1, inp
	if rl.IsKeyPressed(rl.KEY_HOME) then self._moveTo 0, inp.shift
	if rl.IsKeyPressed(rl.KEY_END) then self._moveTo self.text.len, inp.shift
	if inp.mod then
		r = self._selRange
		if chord("a") then self.selectAll
		if (chord("c") or chord("x")) and r[0] < r[1] then
			rl.SetClipboardText self.text[r[0]:r[1]]
			if chord("x") then self._replaceSel ""
		end if
		if chord("v") then
			s = rl.GetClipboardText
			if s then self._replaceSel s.replace(char(13), LF).split(LF)[0]
		end if
	end if
	if isEnter then return "enter"
	if rl.IsKeyPressed(rl.KEY_ESCAPE) then return "escape"
	if rl.IsKeyPressed(rl.KEY_TAB) then return "tab"
	if self.text != before then return "changed"
	return null
end function

// Proportional text, so positions are measured, not counted.
TextField._xOf = function(i)
	return textWidth(self.text[:i], self._size)
end function

TextField._indexAtX = function(x)
	if self.text == "" then return 0
	x = x - self.rect[0] - self.inset + self.scroll
	prev = 0
	for i in range(1, self.text.len)
		w = self._xOf(i)
		if w >= x then
			if x - prev < w - x then return i - 1 else return i
		end if
		prev = w
	end for
	return self.text.len
end function

// True if the mouse is this field's business this frame (so it takes focus).
// A double click selects it all.
TextField.handleMouse = function(inp)
	if inp.pressed and _inRect(inp.mouse, self.rect) then
		if isDoubleClick(self) then
			self.selectAll
			return true
		end if
		self._moveTo self._indexAtX(inp.mouse.x), inp.shift
		self._dragging = true
		return true
	end if
	if self._dragging then
		if inp.down then self.caret = self._indexAtX(inp.mouse.x) else self._dragging = false
		return true
	end if
	return false
end function

TextField.draw = function(focused)
	r = self.rect
	rl.DrawRectangle r[0], r[1], r[2], r[3], pal.white
	if focused and self.focusRing then
		rl.DrawRectangleLinesEx r, 2, pal.focusRing
	else
		rl.DrawRectangleLines r[0], r[1], r[2], r[3], pal.fieldBorder
	end if
	size = self._size
	inner = r[2] - self.inset * 2 - 2
	cx = self._xOf(self.caret)
	if cx - self.scroll > inner then self.scroll = cx - inner
	if cx < self.scroll then self.scroll = cx
	if self._xOf(self.text.len) < inner then self.scroll = 0
	x0 = r[0] + self.inset - self.scroll
	rl.BeginScissorMode r[0] + 2, r[1] + 2, r[2] - 4, r[3] - 4
	sr = self._selRange
	if focused and sr[0] < sr[1] then
		sx = self._xOf(sr[0])
		rl.DrawRectangle x0 + sx, r[1] + 3, self._xOf(sr[1]) - sx, r[3] - 6, pal.selection
	end if
	if self.text == "" and not focused then
		drawTextIn self.placeholder, r[0] + self.inset, r, pal.dimText, size
	else
		drawTextIn self.text, x0, r, null, size
	end if
	if focused and sr[0] == sr[1] and time % 1 < 0.6 then
		rl.DrawRectangle x0 + cx - 1, r[1] + 4, 2, r[3] - 8, pal.text
	end if
	rl.EndScissorMode
end function

//----------------------------------------------------------------------
// Button: "push" (a labeled pill), "tool" (a toolbar icon), "bevel" (an icon
// on MM1's square bevel), "toggle" (a bevel that stays down while on), or
// "flat" (a plain white box, with an icon or a label)
//----------------------------------------------------------------------

Button = {}
Button.rect = [0, 0, 80, 24]
Button.label = ""
Button.style = "push"
Button.icon = null			// key into UI.icons
Button.src = null			// part of the icon texture, or null for all of it
Button.iconInset = 0		// bevel and flat buttons: from the edge to the icon
Button.iconSize = null		// bevels: a centered square this size instead
Button.iconTint = null		// null for white (as the icon was drawn)
Button.enabled = true
Button.tint = [255, 255, 255, 255]	// for push buttons; dialogs use a light blue
Button.size = null			// label size; null for UI.smallSize
Button.dimColor = pal.dimText	// the label, when disabled
Button.spriteScale = null	// null for UI.spriteScale
Button.on = false
Button.cmd = null			// the editor command a toolbar button runs
Button.title = ""			// for the help tag
Button.shortcut = ""
Button._pressed = false

Button.Make = function(label, style="push")
	b = new self
	b.label = label
	b.style = style
	return b
end function

// True when clicked: released over the button after pressing on it.
Button.handleMouse = function(inp)
	if not self.enabled then
		self._pressed = false
		return false
	end if
	over = _inRect(inp.mouse, self.rect)
	if inp.pressed and over then
		self._pressed = true
		return false
	end if
	if self._pressed and not inp.down then
		self._pressed = false
		return over
	end if
	return false
end function

Button._drawIcon = function(r)
	if not UI.icons.hasIndex(self.icon) then return
	tex = UI.icons[self.icon]
	src = self.src
	if src == null then src = [0, 0, tex.width, tex.height]
	tint = self.iconTint
	if tint == null then tint = pal.white
	if not self.enabled then tint = [tint[0], tint[1], tint[2], 80]
	rl.DrawTexturePro tex, src, r, [0, 0], 0, tint
end function

Button.draw = function
	r = self.rect
	over = _inRect(rl.GetMousePosition, r)
	down = self._pressed and over
	if self.style == "push" then
		// MM1's "Button Rounded" sprite; Unity darkens it to 78% when pressed,
		// and to 78% at half opacity when disabled.
		c = self.tint
		if not self.enabled then
			c = _shade(c, 0.784, 128)
		else if down then
			c = _shade(c, 0.784)
		end if
		if UI.icons.hasIndex("DialogUI") then
			nineSlice sprites.button, r, c, self.spriteScale
		else
			roundRect r, r[3] / 2, c
			roundRectLines r, r[3] / 2, pal.border
		end if
		if self.enabled then tc = pal.text else tc = self.dimColor
		size = self.size
		if size == null then size = UI.smallSize
		drawTextCentered self.label, r, tc, size
		return
	end if
	if self.style == "flat" then
		if down then c = [225, 225, 225, 255] else c = pal.white
		rl.DrawRectangle r[0], r[1], r[2], r[3], c
		rl.DrawRectangleLines r[0], r[1], r[2], r[3], [190, 190, 190, 255]
		if self.icon then
			s = _min(r[2], r[3]) - self.iconInset * 2
			self._drawIcon [r[0] + floor((r[2] - s) / 2), r[1] + floor((r[3] - s) / 2), s, s]
		end if
		if self.enabled then tc = pal.text else tc = self.dimColor
		if self.label then drawTextCentered self.label, r, tc, self.size
		return
	end if
	if self.style == "bevel" or self.style == "toggle" then
		// MM1's ToggleButton swapped in the down sprite while on; Unity's
		// color tint dims either to 96% under the mouse and 78% pressed.
		if self.style == "toggle" then sunk = self.on else sunk = down
		if sunk then sp = sprites.bevelDown else sp = sprites.bevelUp
		c = pal.white
		if not self.enabled then
			c = [255, 255, 255, 128]
		else if down then
			c = _shade(c, 0.784)
		else if over and self.style == "toggle" then
			c = _shade(c, 0.96)
		end if
		nineSlice sp, r, c, self.spriteScale
		if self.icon then
			if self.iconSize then
				s = self.iconSize
				self._drawIcon [r[0] + floor((r[2] - s) / 2), r[1] + floor((r[3] - s) / 2), s, s]
			else
				i = self.iconInset
				self._drawIcon [r[0] + i, r[1] + i, r[2] - i*2, r[3] - i*2]
			end if
		end if
		if self.enabled then tc = pal.text else tc = self.dimColor
		if self.label then drawTextCentered self.label, r, tc, self.size
		return
	end if
	if self.enabled and over then
		if self._pressed then c = [0, 0, 0, 40] else c = [255, 255, 255, 90]
		roundRect r, 6, c
	end if
	self._drawIcon r
end function

//----------------------------------------------------------------------
// Menu: a list of items, dropped from whatever opened it.  Items are maps
// with text (and optionally shortcut, and enabled, default true), plus
// whatever the caller wants back; text "-" is a separator.
//----------------------------------------------------------------------

Menu = {}
Menu.itemH = 22
Menu.maxH = 600
Menu.padY = 4			// above the first item and below the last
Menu.textX = 14			// from the left edge to the text
Menu.size = null		// text size; null for UI.size
Menu.back = [236, 236, 236, 255]
Menu.textColor = pal.text
Menu.hiliteColor = pal.hilite
Menu.hiliteText = pal.white

Menu.Make = function(items, x, y)
	m = new self
	m.items = items
	w = 60
	for it in items
		if it.text == "-" then continue
		extra = 36
		if _get(it, "shortcut") then extra = 76
		w = _max(w, textWidth(it.text, m.size) + extra)
	end for
	h = _min(items.len * m.itemH + m.padY * 2, m.maxH)
	b = UI.bounds
	x = _min(x, b[0] + b[2] - w - 4)
	m.rect = [x, y, w, h]
	m.scroll = 0
	m.hover = -1
	return m
end function

Menu.enabled = function(i)
	it = self.items[i]
	return it.text != "-" and _get(it, "enabled", true)
end function

Menu._step = function(d)
	n = self.items.len
	i = self.hover
	if i < 0 and d < 0 then i = n
	for k in range(1, n)
		i = (i + d + n) % n
		if self.enabled(i) then break
	end for
	if not self.enabled(i) then return
	self.hover = i
	y = i * self.itemH
	if y < self.scroll then self.scroll = y
	view = self.rect[3] - self.padY * 2
	if y + self.itemH > self.scroll + view then self.scroll = y + self.itemH - view
end function

// Null while the menu stays open; otherwise the chosen item, or "close".
Menu.update = function(inp)
	r = self.rect
	ih = self.itemH
	inside = _inRect(inp.mouse, r)
	maxScroll = _max(0, self.items.len * ih + self.padY * 2 - r[3])
	if inside and inp.wheel.y != 0 then self.scroll = _clamp(self.scroll - inp.wheel.y * ih, 0, maxScroll)
	if inside and maxScroll > 0 then
		// Resting near either end scrolls, as in MM1.
		if inp.mouse.y < r[1] + 14 then self.scroll = _max(0, self.scroll - 4)
		if inp.mouse.y > r[1] + r[3] - 14 then self.scroll = _min(maxScroll, self.scroll + 4)
	end if
	// The mouse sets the highlight only when it moves, so the arrow keys can.
	if inp.mouse.x != self._lastX or inp.mouse.y != self._lastY then
		i = floor((inp.mouse.y - r[1] - self.padY + self.scroll) / ih)
		if inside and 0 <= i < self.items.len and self.enabled(i) then self.hover = i else self.hover = -1
	end if
	self._lastX = inp.mouse.x
	self._lastY = inp.mouse.y
	if keyHit(rl.KEY_DOWN) then self._step 1
	if keyHit(rl.KEY_UP) then self._step -1
	if rl.IsKeyPressed(rl.KEY_ESCAPE) then return "close"
	if isEnter and self.hover >= 0 then return self.items[self.hover]
	if inp.pressed then
		if not inside then return "close"
		self._armed = true
	end if
	if self._armed and not inp.down then
		self._armed = false
		if inside and self.hover >= 0 then return self.items[self.hover]
	end if
	return null
end function
Menu._lastX = -1
Menu._lastY = -1
Menu._armed = false

Menu.drawFrame = function
	r = self.rect
	rl.DrawRectangle r[0] + 3, r[1] + 4, r[2], r[3], pal.shadow
	rl.DrawRectangle r[0], r[1], r[2], r[3], self.back
	rl.DrawRectangleLines r[0], r[1], r[2], r[3], pal.border
end function

Menu.draw = function
	self.drawFrame
	r = self.rect
	ih = self.itemH
	rl.BeginScissorMode r[0], r[1] + 1, r[2], r[3] - 2
	for i in self.items.indexes
		y = r[1] + self.padY + i * ih - self.scroll
		if y + ih < r[1] or y > r[1] + r[3] then continue
		it = self.items[i]
		if it.text == "-" then
			rl.DrawRectangle r[0] + 6, y + ih/2, r[2] - 12, 1, pal.divider
			continue
		end if
		tc = self.textColor
		if not self.enabled(i) then tc = pal.dimText
		if i == self.hover then
			rl.DrawRectangle r[0] + 2, y, r[2] - 4, ih, self.hiliteColor
			tc = self.hiliteText
		end if
		row = [r[0], y, r[2], ih]
		drawTextIn it.text, r[0] + self.textX, row, tc, self.size
		if _get(it, "shortcut") then
			sc = "^" + it.shortcut
			drawTextIn sc, r[0] + r[2] - 12 - textWidth(sc, self.size), row, tc, self.size
		end if
	end for
	rl.EndScissorMode
	// Arrows where there is more to scroll to.
	maxScroll = self.items.len * ih + self.padY * 2 - r[3]
	cx = r[0] + r[2] / 2
	if self.scroll > 0 then rl.DrawTriangle [cx, r[1] + 3], [cx - 6, r[1] + 10], [cx + 6, r[1] + 10], pal.border
	if self.scroll < maxScroll then
		b = r[1] + r[3]
		rl.DrawTriangle [cx - 6, b - 10], [cx, b - 3], [cx + 6, b - 10], pal.border
	end if
end function

//----------------------------------------------------------------------
// ScrollBar: for content longer than its view, vertical or horizontal.  The
// owner sets rect (the track), content and view (lengths), and reads scroll.
//----------------------------------------------------------------------

ScrollBar = {}
ScrollBar.rect = [0, 0, 16, 100]
ScrollBar.horizontal = false
ScrollBar.content = 0
ScrollBar.view = 100
ScrollBar.scroll = 0
ScrollBar.page = null		// how far a click in the track goes; null for a view
ScrollBar.minThumb = 20
ScrollBar.thumbInset = 3
ScrollBar.track = pal.scrollTrack
ScrollBar.thumbColor = pal.scrollThumb
ScrollBar._drag = null

ScrollBar.Make = function(rect, horizontal=false)
	sb = new self
	sb.rect = rect
	sb.horizontal = horizontal
	sb.view = rect[3 - horizontal]
	return sb
end function

ScrollBar.maxScroll = function
	return _max(0, self.content - self.view)
end function

ScrollBar.scrollBy = function(d)
	self.scroll = _clamp(self.scroll + d, 0, self.maxScroll)
end function

ScrollBar.dragging = function
	return self._drag != null
end function

// Scroll just enough to show content from y to y + h.
ScrollBar.reveal = function(y, h)
	if y < self.scroll then self.scroll = y
	if y + h > self.scroll + self.view then self.scroll = y + h - self.view
	self.scrollBy 0
end function

// The thumb's rect, or null when everything fits.  (Its owner may scroll past
// the end, as the editor does to show the caret; the thumb stops there.)
ScrollBar.thumbRect = function
	t = self.rect
	if self.content <= self.view then return null
	a = 1 - self.horizontal		// the axis it runs along: 0 for x, 1 for y
	len = t[a + 2]
	th = _max(self.minThumb, len * self.view / self.content)
	pos = t[a] + (len - th) * _min(1, self.scroll / self.maxScroll)
	i = self.thumbInset
	if self.horizontal then return [pos, t[1] + i, th, t[3] - i*2]
	return [t[0] + i, pos, t[2] - i*2, th]
end function

// Drag the thumb, or click the track to page.  True if it has the mouse.
ScrollBar.handleMouse = function(inp)
	if self.horizontal then m = inp.mouse.x else m = inp.mouse.y
	a = 1 - self.horizontal
	if self._drag then
		if not inp.down then
			self._drag = null
		else
			thumb = self.thumbRect
			if thumb then
				span = self.rect[a + 2] - thumb[a + 2]
				self.scroll = _clamp(self._drag[1] + (m - self._drag[0]) * self.maxScroll / span, 0, self.maxScroll)
			end if
		end if
		return true
	end if
	if not inp.pressed or not _inRect(inp.mouse, self.rect) then return false
	thumb = self.thumbRect
	if thumb == null then return true
	page = self.page
	if page == null then page = self.view
	if m < thumb[a] then
		self.scrollBy -page
	else if m >= thumb[a] + thumb[a + 2] then
		self.scrollBy page
	else
		self._drag = [m, self.scroll]
	end if
	return true
end function

ScrollBar.draw = function
	t = self.rect
	rl.DrawRectangle t[0], t[1], t[2], t[3], self.track
	thumb = self.thumbRect
	if thumb then roundRect thumb, _min(thumb[2], thumb[3]) / 2, self.thumbColor
end function

//----------------------------------------------------------------------
// Dialog: a modal panel, centered in UI.bounds.  While one is up it gets all
// the input.  Subclasses set the size and title, make their controls, and
// supply update and draw.
//----------------------------------------------------------------------

Dialog = {}
Dialog.title = ""
Dialog.w = 400
Dialog.h = 200
Dialog.yOffset = -40		// from centered
Dialog.headerH = 24		// the frame sprite's title bar, at half size
Dialog.tint = [215, 236, 255, 255]
Dialog.buttonTint = [209, 230, 255, 255]

Dialog.layout = function
	b = UI.bounds
	x = b[0] + (b[2] - self.w) / 2
	y = b[1] + (b[3] - self.h) / 2 + self.yOffset
	self.rect = [round(x), round(y), self.w, self.h]
end function

// Cancel and OK buttons, at the bottom right.
Dialog.makeButtons = function(okLabel)
	r = self.rect
	self.cancelBtn = Button.Make("Cancel")
	self.okBtn = Button.Make(okLabel)
	self.cancelBtn.tint = self.buttonTint
	self.okBtn.tint = self.buttonTint
	y = r[1] + r[3] - 34
	self.okBtn.rect = [r[0] + r[2] - 96, y, 80, 22]
	self.cancelBtn.rect = [r[0] + r[2] - 184, y, 80, 22]
end function

// "ok", "cancel", or null, from the buttons, Return and Escape.  A disabled
// OK button takes no Return either.
Dialog.checkButtons = function(inp, fieldKey=null)
	if fieldKey == "escape" or rl.IsKeyPressed(rl.KEY_ESCAPE) then return "cancel"
	if (fieldKey == "enter" or isEnter) and self.okBtn.enabled then return "ok"
	if self.cancelBtn.handleMouse(inp) then return "cancel"
	if self.okBtn.handleMouse(inp) then return "ok"
	return null
end function

Dialog.drawFrame = function
	b = UI.bounds
	rl.DrawRectangle b[0], b[1], b[2], b[3], pal.scrim
	r = self.rect
	if UI.icons.hasIndex("DialogUI") then
		// The sprite carries its own drop shadow: 16 pixels either side and
		// 32 below, at full size.
		m = 16 * UI.spriteScale
		nineSlice sprites.dialog, [r[0] - m, r[1], r[2] + m*2, r[3] + m*2], self.tint
	else
		roundRect r, 10, pal.white
		roundRectLines r, 10, pal.border, 1.5
	end if
	hr = [r[0], r[1], r[2], self.headerH]
	drawTextCentered self.title, hr, pal.white, UI.smallSize
end function

Dialog.drawButtons = function
	self.cancelBtn.draw
	self.okBtn.draw
end function

//----------------------------------------------------------------------

Widgets = {}
Widgets.UI = UI
Widgets.pal = pal
Widgets.sprites = sprites
for name in ["_min", "_max", "_clamp", "_inRect", "_shade", "_get", "keyHit", "chord",
  "isEnter", "isDoubleClick", "fontFor", "loadFonts", "readInput", "isTokenChar",
  "textWidth", "drawText", "drawTextIn", "drawTextCentered", "fitRight",
  "wrapText", "roundRect", "roundRectLines", "drawCheck", "drawCheckbox",
  "drawChecker", "drawIcon", "nineSlice"]
	Widgets[name] = @locals[name]
end for
Widgets.TextField = TextField
Widgets.Button = Button
Widgets.Menu = Menu
Widgets.ScrollBar = ScrollBar
Widgets.Dialog = Dialog
return Widgets
