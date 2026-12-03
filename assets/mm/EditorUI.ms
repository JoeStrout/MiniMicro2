// EditorUI: everything around the editor's text -- the toolbar, its menus,
// the dialogs, and the Find/Replace panel.  Ported from Mini Micro 1's
// CodeEditorStuff (CodeEditorToolbar.cs, ToolbarMenu.cs, CodeMenu.cs,
// NavigateMenu.cs, FindResultsList.cs and the dialogs), drawn with raylib
// primitives where MM1 had Unity prefabs.
//
// The general widgets (TextField, Button, Menu, ScrollBar, Dialog) and the text helpers
// are in Widgets, shared with DiskBrowser; what is here is the editor's own.
// Widgets know nothing of the editor.  The editor reads input once a frame
// (readInput) and hands it to whichever widget has the mouse or the keyboard;
// toolbar buttons and menu items name an editor command, which the editor
// runs with doCommand.

import "importUtil"
ensureImport ["Display", "color"]
import "Widgets"

rl = raylib
TAB = char(9)
LF = char(10)

// The general widgets and helpers live in Widgets (shared with DiskBrowser);
// these are the names this file uses from it.
UI = Widgets.UI
pal = Widgets.pal
sprites = Widgets.sprites
for _name in ["_min", "_max", "_clamp", "_inRect", "_shade", "keyHit", "chord",
  "isEnter", "readInput", "isTokenChar", "textWidth", "drawText", "drawTextIn",
  "drawTextCentered", "fitRight", "roundRect", "roundRectLines", "drawCheck", "drawCheckbox",
  "drawChecker", "nineSlice"]
	locals[_name] = @Widgets[_name]
end for
TextField = Widgets.TextField
Button = Widgets.Button
Menu = Widgets.Menu
Dialog = Widgets.Dialog

// The scroll bars beside code, and under it: MM1's editor colors, a little
// lighter than the dialogs'.
CodeScrollBar = new Widgets.ScrollBar
CodeScrollBar.track = [243, 244, 243, 255]
CodeScrollBar.thumbColor = [190, 190, 190, 255]

// MM1 drew its UI in Lucida Grande, at two sizes; DejaVuSans is the nearest
// we can ship.  Only code, line numbers and paths are monospaced.
UI.mono = null		// the editor sets this once its own fonts are loaded
UI.monoSize = 17
UI.charW = 10

pal.match = [255, 255, 90, 255]
pal.replaced = [204, 204, 204, 255]
pal.dialogHeader = [150, 150, 150, 255]

loadIcons = function(dir)
	if UI.icons or not rl.IsWindowReady then return
	for n in "Close Save Revert RunButton Undo Redo Cut Copy Paste Find Jump Insert Help SearchOptIcons DialogUI ColorSliders".split
		tex = rl.LoadTexture(dir + n + ".png")
		rl.SetTextureFilter tex, rl.TEXTURE_FILTER_BILINEAR
		UI.icons[n] = tex
	end for
end function

loadFonts = @Widgets.loadFonts

drawMono = function(s, x, y, c=null)
	if c == null then c = pal.text
	if UI.mono then rl.DrawTextEx UI.mono, s, [x, y], UI.monoSize, 0, c
end function

drawMonoIn = function(s, x, r, c=null)
	drawMono s, x, r[1] + floor((r[3] - UI.monoSize) / 2), c
end function

monoWidth = function(s)
	return s.len * UI.charW
end function

// Shorten monospaced s from the left to fit in width w.
fitLeft = function(s, w)
	n = floor(w / UI.charW)
	if s.len <= n then return s
	return "..." + s[s.len - n + 3:]
end function

//----------------------------------------------------------------------
// Toolbar
//----------------------------------------------------------------------

// [command, icon, title, shortcut, center x], as in MM1's scene: from its
// editor panel's left, not ours (see Toolbar.mm1Origin).
_toolDefs = [
  ["close", "Close", "Close", "^W", 22],
  ["save", "Save", "Save", "^S", 62],
  ["revert", "Revert", "Revert", "", 102],
  ["run", "RunButton", "Close & Run", "^R", 162],
  ["undo", "Undo", "Undo", "^Z", 222],
  ["redo", "Redo", "Redo", "Shift-^Z", 262],
  ["cut", "Cut", "Cut", "^X", 322],
  ["copy", "Copy", "Copy", "^C", 362],
  ["paste", "Paste", "Paste", "^V", 402],
  ["find", "Find", "Find/Replace", "^F", 462],
  ["navigate", "Jump", "Navigate", "", 502],
  ["code", "Insert", "Code", "", 542],
  ["help", "Help", "Help", "^?", 946]]

Toolbar = {}
// With the bezel, MM1's editor panel sat 4 pixels left of our screen rect and 3
// above it, so its toolbar positions are offset by this to land on the same
// window pixels.
Toolbar.mm1Origin = [-4, -3]
Toolbar.pathX = 566
Toolbar.autoSaveX = 815
// The icons are drawn at 2x; at exactly half size each screen pixel is an even
// 2x2 block of the art, as in MM1.  MM1 centered them a pixel below the middle
// of its 40-pixel bar.
Toolbar.iconSize = 36

Toolbar.Make = function
	tb = new Toolbar
	tb.buttons = []
	for d in _toolDefs
		b = Button.Make("", "tool")
		b.cmd = d[0]
		b.icon = d[1]
		b.title = d[2]
		b.shortcut = d[3]
		b.cx = d[4]
		tb.buttons.push b
	end for
	tb.autoSave = {"rect": [0, 0, 0, 0], "visible": false}
	tb.hover = null
	tb._canPaste = false
	tb._recheckClip = true
	tb._wasFocused = false
	return tb
end function

Toolbar.layout = function(ed)
	left = Display.screenLeft
	top = Display.screenTop
	s = self.iconSize
	x0 = left + self.mm1Origin[0]
	y0 = top + self.mm1Origin[1]
	for b in self.buttons
		b.rect = [x0 + b.cx - s/2, y0 + 21 - s/2, s, s]
	end for
	self.autoSave.rect = [left + self.autoSaveX, y0 + 10, 106, 20]
	self.autoSave.visible = (ed.path != null and ed.path != "")
end function

Toolbar.refresh = function(ed, inp)
	// Reading the system clipboard is not free, so read it only when it may
	// have changed: another app can change it only while we are in the
	// background, and we only by copying.
	focused = rl.IsWindowFocused
	if focused and not self._wasFocused then self._recheckClip = true
	self._wasFocused = focused
	if self._recheckClip then
		self._recheckClip = false
		clip = rl.GetClipboardText		// null if it holds no text
		self._canPaste = (clip != null and clip != "")
	end if
	for b in self.buttons
		if b.cmd == "undo" then b.enabled = ed.canUndo
		if b.cmd == "redo" then b.enabled = ed.canRedo
		if b.cmd == "cut" or b.cmd == "copy" then b.enabled = ed.hasSelection
		if b.cmd == "paste" then b.enabled = self._canPaste
		if b.cmd == "save" then
			if inp.shift then
				b.title = "Save As"
				b.shortcut = "Shift-^S"
			else
				b.title = "Save"
				b.shortcut = "^S"
			end if
		end if
	end for
end function

// Returns the command clicked, if any.
Toolbar.update = function(ed, inp)
	self.layout ed
	self.refresh ed, inp
	result = null
	self.hover = null
	for b in self.buttons
		if b.handleMouse(inp) then result = b.cmd
		if _inRect(inp.mouse, b.rect) then self.hover = b
	end for
	if self.autoSave.visible and inp.pressed and _inRect(inp.mouse, self.autoSave.rect) then
		ed.setAutoSave not ed.autoSave
	end if
	if result == "save" and inp.shift then result = "saveAs"
	// A copy or cut is handled after this, so look at the clipboard next frame.
	// (The code goes by the key's letter, the fields by its US position.)
	if result == "copy" or result == "cut" then self._recheckClip = true
	if inp.mod and (chord("c") or chord("x") or ed._chord("c") or ed._chord("x")) then self._recheckClip = true
	return result
end function

Toolbar.draw = function(ed)
	left = Display.screenLeft
	top = Display.screenTop
	h = ed.toolbarHeight
	rl.DrawRectangle left, top, Display.screenWidth, h, pal.toolbar
	rl.DrawRectangle left, top + h - 1, Display.screenWidth, 1, pal.divider
	for b in self.buttons
		b.draw
	end for

	pathW = self.autoSaveX - self.pathX - 12
	if not self.autoSave.visible then pathW = 920 - self.pathX
	r = [left + self.pathX, top, pathW, h]
	msg = ed.statusMessage
	if msg then
		if msg[1] then c = pal.error else c = [0, 110, 0, 255]
		drawTextIn fitRight(msg[0], pathW), r[0], r, c
	else if ed.path then
		drawMonoIn fitLeft(ed.path, pathW), r[0], r
	end if

	if self.autoSave.visible then
		ar = self.autoSave.rect
		drawCheckbox ar[0], ar[1] + 2, ed.autoSave
		drawTextIn "Auto-Save", ar[0] + 22, ar, null, UI.smallSize
	end if
end function

// The help tag under the button the mouse is over.
Toolbar.drawTag = function(ed)
	b = self.hover
	if b == null then return
	s = b.title
	if b.shortcut then s += " (" + b.shortcut + ")"
	w = textWidth(s) + 16
	x = b.rect[0] + (b.rect[2] - w) / 2
	x = _clamp(x, Display.screenLeft, Display.screenLeft + Display.screenWidth - w)
	r = [round(x), Display.screenTop + ed.toolbarHeight + 2, w, 24]
	roundRect [r[0] + 2, r[1] + 3, r[2], r[3]], 5, pal.shadow
	roundRect r, 5, pal.tag
	roundRectLines r, 5, pal.border
	drawTextIn s, r[0] + 8, r
end function

//----------------------------------------------------------------------

GoToDialog = new Dialog
GoToDialog.title = "Jump to Line"
GoToDialog.w = 320
GoToDialog.h = 130

GoToDialog.Make = function(ed)
	d = new GoToDialog
	d.layout
	d.field = TextField.Make(str(ed.pos[0] + 1))
	d.field.rect = [d.rect[0] + 140, d.rect[1] + d.headerH + 14, 160, 26]
	d.makeButtons "Go"
	return d
end function

GoToDialog.update = function(ed, inp)
	self.field.handleMouse inp
	which = self.checkButtons(inp, self.field.handleKeys(inp))
	if which == "cancel" then return true
	if which == "ok" then
		n = val(self.field.text)
		if n >= 1 then
			ed.jumpToLine n - 1
			return true
		end if
		self.field.selectAll
	end if
	return false
end function

GoToDialog.draw = function(ed)
	self.drawFrame
	f = self.field.rect
	drawTextIn "Line number:", self.rect[0] + 18, f, null, UI.smallSize
	self.field.draw true
	self.drawButtons
end function

//----------------------------------------------------------------------

SaveAsDialog = new Dialog
SaveAsDialog.title = "Save As"
SaveAsDialog.w = 500
SaveAsDialog.h = 170

SaveAsDialog.Make = function(ed)
	d = new SaveAsDialog
	d.layout
	if ed.path then
		d.dir = file.parent(ed.path)
		name = file.name(ed.path)
	else
		d.dir = file.curdir
		name = "untitled.ms"
	end if
	d.field = TextField.Make(name)
	// Select the name but not its extension, so typing replaces just that.
	dot = name.len - 1
	while dot > 0 and name[dot] != "."
		dot -= 1
	end while
	if dot > 0 then d.field.caret = dot
	d.field.rect = [d.rect[0] + 100, d.rect[1] + d.headerH + 44, d.w - 118, 26]
	d.error = ""
	d.makeButtons "Save"
	return d
end function

SaveAsDialog.update = function(ed, inp)
	self.field.handleMouse inp
	which = self.checkButtons(inp, self.field.handleKeys(inp))
	if which == "cancel" then return true
	if which != "ok" then return false
	name = self.field.text
	if name == "" then
		self.error = "File name required."
		return false
	end if
	if name[0] == "/" then path = name else path = file.child(self.dir, name)
	if file.name(path).indexOf(".") == null then path += ".ms"
	info = file.info(file.parent(path))
	if info == null or not info.isDirectory then
		self.error = "Invalid path."
		return false
	end if
	err = ed.writeFile(path)
	if err then
		self.error = err
		return false
	end if
	return true
end function

SaveAsDialog.draw = function(ed)
	self.drawFrame
	r = self.rect
	y = r[1] + self.headerH + 12
	drawText "Save in:", r[0] + 18, y + 1, null, UI.smallSize
	dir = self.dir
	if dir[-1] != "/" then dir += "/"
	drawMono fitLeft(dir, r[2] - 118), r[0] + 100, y
	drawTextIn "Name:", r[0] + 18, self.field.rect, null, UI.smallSize
	self.field.draw true
	if self.error then drawText fitRight(self.error, r[2] - 210, UI.smallSize), r[0] + 18, r[1] + r[3] - 30, pal.error, UI.smallSize
	self.drawButtons
end function

//----------------------------------------------------------------------

// MM1's palette, in its order: clear first (drawn with an X), then the rest.
_colorNames = ("clear black white gray silver maroon red olive yellow orange " +
  "green lime teal aqua navy blue purple fuchsia brown pink").split

_hex2 = function(n)
	digits = "0123456789ABCDEF"
	return digits[floor(n / 16)] + digits[n % 16]
end function

// Laid out as MM1's InsertColorDialog: four sliders over a preview, the
// color string, then the palette.  Positions are from the dialog's top left.
InsertColorDialog = new Dialog
InsertColorDialog.title = "Insert Color"
InsertColorDialog.w = 240
InsertColorDialog.h = 447
InsertColorDialog.lastRGBA = [255, 255, 255, 255]	// it opens as it was last left
InsertColorDialog.lastName = null
InsertColorDialog.sliderNames = ["Red", "Green", "Blue", "Alpha"]

InsertColorDialog.Make = function(ed)
	d = new InsertColorDialog
	d.layout
	d.rgba = InsertColorDialog.lastRGBA[:]
	d.name = InsertColorDialog.lastName
	d.fields = []
	r = d.rect
	for k in range(0, 3)
		f = TextField.Make("")
		f.rect = [r[0] + 170, r[1] + 50 + k * 48, 45, 26]
		d.fields.push f
	end for
	d.focus = 0
	d.active = -1
	d.makeButtons "Insert"
	d.cancelBtn.rect = [r[0] + 40, r[1] + 415, 72, 20]
	d.okBtn.rect = [r[0] + 128, r[1] + 415, 72, 20]
	d._syncFields
	return d
end function

InsertColorDialog._track = function(k)
	return [self.rect[0] + 29, self.rect[1] + 55 + k * 48, 128, 16]
end function

// The thumb's center x for a value: it travels the track less its ends.
InsertColorDialog._thumbX = function(k, v)
	t = self._track(k)
	return t[0] + 6 + v / 255 * (t[2] - 12)
end function

InsertColorDialog._swatch = function(i)
	r = self.rect
	return [r[0] + 22 + (i % 10) * 20, r[1] + 347 + floor(i / 10) * 20, 16, 16]
end function

InsertColorDialog._syncFields = function
	for k in range(0, 3)
		self.fields[k].setText str(self.rgba[k])
	end for
end function

InsertColorDialog.colorString = function
	if self.name then return self.name
	s = "#"
	for v in self.rgba
		s += _hex2(v)
	end for
	return """" + s + """"
end function

InsertColorDialog.update = function(ed, inp)
	m = inp.mouse
	if inp.pressed then
		for i in _colorNames.indexes
			if _inRect(m, self._swatch(i)) then
				self.rgba = color.toList(color[_colorNames[i]])[:]
				self.name = "color." + _colorNames[i]
				self._syncFields
			end if
		end for
		for k in range(0, 3)
			t = self._track(k)
			if _inRect(m, [t[0], t[1], t[2], t[3] + 10]) then self.active = k
		end for
	end if
	if self.active >= 0 then
		if inp.down then
			t = self._track(self.active)
			self.rgba[self.active] = round(_clamp((m.x - t[0] - 6) / (t[2] - 12), 0, 1) * 255)
			self.name = null
			self.fields[self.active].setText str(self.rgba[self.active])
		else
			self.active = -1
		end if
	end if
	for k in range(0, 3)
		if self.fields[k].handleMouse(inp) then self.focus = k
	end for
	f = self.fields[self.focus]
	fk = f.handleKeys(inp)
	if fk == "changed" then
		self.rgba[self.focus] = _clamp(round(val(f.text)), 0, 255)
		self.name = null
	else if fk == "tab" then
		f.setText str(self.rgba[self.focus])
		if inp.shift then self.focus = (self.focus + 3) % 4 else self.focus = (self.focus + 1) % 4
		self.fields[self.focus].selectAll
	end if
	which = self.checkButtons(inp, fk)
	if which == "cancel" then return true
	if which == "ok" then
		InsertColorDialog.lastRGBA = self.rgba[:]
		InsertColorDialog.lastName = self.name
		ed.setSelText self.colorString
		return true
	end if
	return false
end function

InsertColorDialog.draw = function(ed)
	self.drawFrame
	r = self.rect
	c = self.rgba
	haveArt = UI.icons.hasIndex("ColorSliders") and UI.icons.hasIndex("DialogUI")
	for k in range(0, 3)
		t = self._track(k)
		drawText self.sliderNames[k], t[0], t[1] - 16, pal.text, UI.smallSize
		if haveArt then
			// ColorSliders.png: one 256x32 track per channel, top to bottom.
			rl.DrawTexturePro UI.icons.ColorSliders, [0, k * 32, 256, 32], t, [0, 0], 0, pal.white
		else
			hi = [0, 0, 0, 255]
			hi[k % 3] = 255
			rl.DrawRectangleGradientH t[0], t[1], t[2], t[3], [0, 0, 0, 255], hi
		end if
		x = self._thumbX(k, c[k])
		ts = sprites.thumb[0]
		tw = ts[2] * UI.spriteScale
		th = ts[3] * UI.spriteScale
		if haveArt then
			rl.DrawTexturePro UI.icons.DialogUI, ts, [round(x - tw/2), t[1] + 9, tw, th], [0, 0], 0, pal.white
		else
			rl.DrawTriangle [x, t[1] + 9], [x - 6, t[1] + 9 + th], [x + 6, t[1] + 9 + th], pal.text
		end if
		self.fields[k].draw k == self.focus
	end for

	// Preview: the color over a checkerboard, so alpha shows.
	pv = [r[0] + 20, r[1] + 239, 200, 80]
	drawChecker pv, 8
	rl.DrawRectangleLines pv[0], pv[1], pv[2], pv[3], pal.divider
	rl.DrawRectangle pv[0] + 27, pv[1] + 10, pv[2] - 54, pv[3] - 20, c
	s = self.colorString
	drawText s, r[0] + floor((r[2] - textWidth(s, UI.smallSize)) / 2), r[1] + 324, pal.text, UI.smallSize

	for i in _colorNames.indexes
		sw = self._swatch(i)
		sc = color.toList(color[_colorNames[i]])
		rl.DrawRectangle sw[0], sw[1], sw[2], sw[3], pal.white
		rl.DrawRectangle sw[0], sw[1], sw[2], sw[3], sc
		rl.DrawRectangleLines sw[0], sw[1], sw[2], sw[3], pal.border
		if sc[3] == 0 then
			rl.DrawLine sw[0] + 3, sw[1] + 3, sw[0] + sw[2] - 3, sw[1] + sw[3] - 3, pal.border
			rl.DrawLine sw[0] + sw[2] - 3, sw[1] + 3, sw[0] + 3, sw[1] + sw[3] - 3, pal.border
		end if
	end for
	self.drawButtons
end function

//----------------------------------------------------------------------

_helpRows = [
  ["^S / Shift-^S", "Save / Save As"],
  ["^W", "Close the editor"],
  ["^R", "Close and run"],
  ["^Z / Shift-^Z", "Undo / Redo  (also F1 / Shift-F1)"],
  ["^X ^C ^V", "Cut, Copy, Paste  (also F2, F3, F4)"],
  ["^A", "Select all"],
  ["^F", "Find and replace"],
  ["^J", "Jump to line"],
  ["^/", "Comment or uncomment lines"],
  ["^[  ^]", "Shift lines left or right"],
  ["Shift-Return", "New line, plus the block's ""end"""],
  ["Tab / Shift-Tab", "Next / previous _placeholder_"],
  ["Alt-arrows", "Move by word"],
  ["Double-click", "Select a word, or between brackets"]]

HelpDialog = new Dialog
HelpDialog.title = "Code Editor Help"
HelpDialog.w = 600
HelpDialog.h = 470

HelpDialog.Make = function(ed)
	d = new HelpDialog
	d.layout
	d.makeButtons "OK"
	return d
end function

HelpDialog.update = function(ed, inp)
	return self.checkButtons(inp) != null
end function

HelpDialog.draw = function(ed)
	self.drawFrame
	r = self.rect
	y = r[1] + self.headerH + 12
	for row in _helpRows
		drawText row[0], r[0] + 24, y, [68, 68, 170, 255]
		drawText row[1], r[0] + 210, y
		y += 24
	end for
	drawText "^ means Ctrl, or Cmd on a Mac.", r[0] + 24, y + 6, pal.dimText
	drawText "More: miniscript.org/wiki/Mini_Micro", r[0] + 24, y + 30, pal.dimText
	self.okBtn.draw
end function

//----------------------------------------------------------------------
// FindPanel: Find/Replace, docked under the code (MM1's EditorBottomPanel
// and FindResultsList).  Results start out checked; "Replace N" replaces
// the checked ones.
//----------------------------------------------------------------------

FindPanel = {}
FindPanel.height = 244
FindPanel.rowH = 24
FindPanel.listTop = 40		// from the panel's top
FindPanel.headerH = 22		// the list's column headers
FindPanel.scrollbarSize = 17

FindPanel.Make = function(ed)
	p = new FindPanel
	initial = ""
	if ed.hasSelection and ed.selFirst[0] == ed.selLast[0] then initial = ed.selectedText
	p.findField = TextField.Make(initial)
	p.replField = TextField.Make("")
	p.replField.placeholder = "Enter replacement text..."
	p.field = p.findField
	p.toggles = []
	// From MM1's scene: 64x64 sprites, drawn at 28 (32 for the last) on a
	// bevel whose borders are full size, as far as 34x30 has room for.
	titles = ["Match Case", "Whole Words", "Selection Only"]
	for i in range(0, 2)
		b = Button.Make("", "toggle")
		b.icon = "SearchOptIcons"
		b.src = [i * 64, 0, 64, 64]
		b.iconSize = 28 + 4 * (i == 2)
		b.spriteScale = 1
		b.title = titles[i]
		p.toggles.push b
	end for
	p.replBtn = Button.Make("Replace 0")
	p.results = []
	p.status = "Text"
	p.selRow = -1
	p.scrollBar = CodeScrollBar.Make([0, 0, p.scrollbarSize, 0])
	p.layout
	p.search ed
	return p
end function

FindPanel.top = function
	return Display.screenTop + Display.screenHeight - self.height
end function

FindPanel.layout = function
	left = Display.screenLeft
	t = self.top
	x = left + 9 + textWidth("Find:", UI.smallSize) + 6
	self.findField.rect = [x, t + 8, 334 - 8 - x + left, 24]
	for i in range(0, 2)
		self.toggles[i].rect = [left + 331 + i * 36, t + 6, 34, 30]
	end for
	self.replLabelX = left + 451
	x = self.replLabelX + textWidth("Replace with:", UI.smallSize) + 6
	self.replBtn.rect = [left + 852, t + 8, 102, 24]
	self.replField.rect = [x, t + 8, self.replBtn.rect[0] - 10 - x, 24]
	self.listRect = [left, t + self.listTop, Display.screenWidth, self.height - self.listTop]
	lr = self.listRect
	sb = self.scrollBar
	sb.rect = [lr[0] + lr[2] - self.scrollbarSize, lr[1] + self.headerH, self.scrollbarSize, lr[3] - self.headerH]
	sb.view = sb.rect[3]
	sb.page = sb.view - self.rowH
end function

// The rows' area: the list less its header and scroll bar.
FindPanel.rowsRect = function
	lr = self.listRect
	h = self.headerH
	return [lr[0], lr[1] + h, lr[2] - self.scrollbarSize, lr[3] - h]
end function

FindPanel.checkedCount = function
	n = 0
	for m in self.results
		if m.checked then n += 1
	end for
	return n
end function

FindPanel._typeAt = function(ed, lineNum, idx)
	for tok in ed.tokensAt(lineNum)
		if tok[0] <= idx < tok[1] then
			if tok[2] == "comment" then return "comment"
			if tok[2] == "string" or tok[2] == "openString" then return "string"
			return "code"
		end if
	end for
	return "code"
end function

FindPanel.search = function(ed)
	self.results = []
	self.scrollBar.scroll = 0
	self.scrollBar.content = 0
	self.selRow = -1
	pat = self.findField.text
	if pat == "" then
		self.status = "Text"
		return
	end if
	ignoreCase = not self.toggles[0].on
	wholeWords = self.toggles[1].on
	if ignoreCase then pat = pat.lower
	a = 0
	b = ed.lines.len - 1
	if self.toggles[2].on then
		a = ed.selFirst[0]
		b = ed.selLast[0]
	end if
	isW = @ed.mode.isWordChar
	for i in range(a, b)
		s = ed.lines[i]
		hay = s
		if ignoreCase then hay = s.lower
		start = 0
		while start <= hay.len - pat.len
			if start == 0 then j = hay.indexOf(pat) else j = hay.indexOf(pat, start - 1)
			if j == null then break
			start = j + 1
			if wholeWords then
				if j > 0 and isW(s[j-1]) then continue
				e = j + pat.len
				if e < s.len and isW(s[e]) then continue
			end if
			m = {"line": i, "start": j, "len": pat.len, "text": s, "checked": true, "replaced": false}
			m.type = self._typeAt(ed, i, j)
			self.results.push m
			start = j + pat.len
		end while
	end for
	n = self.results.len
	self.scrollBar.content = n * self.rowH
	self.status = n + " occurrence" + "s" * (n != 1) + " found"
end function

FindPanel.replace = function(ed)
	rep = self.replField.text
	count = 0
	for idx in self.results.indexes
		m = self.results[idx]
		if not m.checked then continue
		m.checked = false
		s = ed.lines[m.line]
		e = m.start + m.len
		// The line may have changed since we searched; skip what no longer matches.
		if s[m.start:e] != m.text[m.start:e] then continue
		if count == 0 then ed.storeUndo
		ns = s[:m.start] + rep + s[e:]
		ed._setLine m.line, ns
		dlen = rep.len - m.len
		m.text = ns
		m.len = rep.len
		m.replaced = true
		for later in self.results[idx+1:]
			if later.line != m.line then break
			later.text = ns
			later.start += dlen
		end for
		count += 1
	end for
	if count then ed.noteEdited
	self.status = count + " occurrence" + "s" * (count != 1) + " replaced"
end function

FindPanel.selectRow = function(ed, i)
	if i < 0 or i >= self.results.len then return
	self.selRow = i
	m = self.results[i]
	ed.jumpToLine m.line - 4
	ed.setSelection [m.line, m.start], [m.line, m.start + m.len]
	self.scrollBar.reveal i * self.rowH, self.rowH		// keep the row in view, too
end function

// Returns true if the mouse was the panel's this frame.
FindPanel.update = function(ed, inp)
	self.layout
	panel = [Display.screenLeft, self.top, Display.screenWidth, self.height]
	inside = _inRect(inp.mouse, panel)
	if self.findField.handleMouse(inp) then
		self.field = self.findField
		ed.focus = "find"
	end if
	if self.replField.handleMouse(inp) then
		self.field = self.replField
		ed.focus = "find"
	end if
	for b in self.toggles
		if b.handleMouse(inp) then
			b.on = not b.on
			self.search ed
		end if
	end for
	self.replBtn.enabled = self.checkedCount > 0
	if self.replBtn.handleMouse(inp) then self.replace ed

	lr = self.listRect
	rows = self.rowsRect
	sb = self.scrollBar
	if _inRect(inp.mouse, lr) and inp.wheel.y != 0 then sb.scrollBy -inp.wheel.y * self.rowH * 2
	// A drag that started on the thumb keeps the mouse wherever it goes.
	if sb.handleMouse(inp) then
		inside = true
	else if inp.pressed and _inRect(inp.mouse, rows) then
		i = floor((inp.mouse.y - rows[1] + sb.scroll) / self.rowH)
		if 0 <= i < self.results.len then
			if inp.mouse.x >= rows[0] + rows[2] - 34 then
				// Shift, alt or cmd-click sets every row the same way, as in MM1.
				v = not self.results[i].checked
				if inp.shift or inp.alt or inp.cmd then
					for m in self.results
						m.checked = v
					end for
				else
					self.results[i].checked = v
				end if
			else
				self.selectRow ed, i
				ed.focus = null
			end if
		end if
	end if
	if inp.pressed and _inRect(inp.mouse, [lr[0] + lr[2] - 34, lr[1], 34, self.headerH]) then
		// The check-mark header toggles them all.
		v = self.checkedCount < self.results.len
		for m in self.results
			m.checked = v
		end for
	end if
	self.replBtn.label = "Replace " + self.checkedCount

	if ed.focus == "find" then
		k = self.field.handleKeys(inp)
		if k == "changed" and self.field == self.findField then self.search ed
		if k == "tab" then
			if self.field == self.findField then self.field = self.replField else self.field = self.findField
			self.field.selectAll
		end if
		if k == "escape" then ed.closeFind
		if k == "enter" then
			if self.field == self.findField then
				if self.selRow < 0 then self.search ed
				if self.results then self.selectRow ed, (self.selRow + 1) % self.results.len
			else if self.replBtn.enabled then
				self.replace ed
			end if
		end if
		if keyHit(rl.KEY_DOWN) then self.selectRow ed, self.selRow + 1
		if keyHit(rl.KEY_UP) then self.selectRow ed, self.selRow - 1
	end if
	return inside
end function

_typeLabels = {"code": "code", "string": """str""", "comment": "// ..."}
_typeColors = {"code": [51, 51, 51, 255], "string": [204, 0, 0, 255], "comment": [102, 102, 102, 255]}

FindPanel.draw = function(ed)
	left = Display.screenLeft
	w = Display.screenWidth
	t = self.top
	rl.DrawRectangle left, t, w, self.listTop, pal.panel
	rl.DrawRectangle left, t, w, 1, pal.border
	drawTextIn "Find:", left + 9, self.findField.rect, null, UI.smallSize
	self.findField.draw ed.focus == "find" and self.field == self.findField
	for b in self.toggles
		b.draw
	end for
	drawTextIn "Replace with:", self.replLabelX, self.replField.rect, null, UI.smallSize
	self.replField.draw ed.focus == "find" and self.field == self.replField
	self.replBtn.draw

	lr = self.listRect
	checkX = lr[0] + lr[2] - self.scrollbarSize - 34
	// Header
	hr = [lr[0], lr[1], lr[2], self.headerH]
	rl.DrawRectangle hr[0], hr[1], hr[2], hr[3], pal.header
	rl.DrawRectangle hr[0], hr[1] + hr[3] - 1, hr[2], 1, pal.divider
	drawTextIn "Line", lr[0] + 3, hr, null, UI.smallSize
	drawTextIn "Type", lr[0] + 62, hr, null, UI.smallSize
	drawTextIn fitRight(self.status, checkX - lr[0] - 128, UI.smallSize), lr[0] + 122, hr, null, UI.smallSize
	drawCheck checkX + 9, hr[1] + 3, 16, pal.text
	for x in [57, 117]
		rl.DrawRectangle lr[0] + x, hr[1], 1, hr[3], pal.divider
	end for
	rl.DrawRectangle checkX, hr[1], 1, hr[3], pal.divider

	// Rows
	rows = self.rowsRect
	scroll = self.scrollBar.scroll
	rl.DrawRectangle rows[0], rows[1], rows[2], rows[3], pal.listBack
	rl.BeginScissorMode rows[0], rows[1], rows[2], rows[3]
	rh = self.rowH
	first = floor(scroll / rh)
	cw = UI.charW
	textX = lr[0] + 122
	maxChars = floor((checkX - textX - 6) / cw)
	for i in range(first, first + ceil(rows[3] / rh))
		if i >= self.results.len then break
		m = self.results[i]
		y = rows[1] + i * rh - scroll
		rr = [rows[0], y, rows[2], rh]
		if i == self.selRow then rl.DrawRectangle rr[0], rr[1], rr[2], rr[3], pal.selection
		num = str(m.line + 1)
		drawMonoIn "0" * _max(0, 4 - num.len) + num, lr[0] + 3, rr
		label = _typeLabels[m.type]
		drawMonoIn label, lr[0] + 87 - monoWidth(label) / 2, rr, _typeColors[m.type]
		// Trim the left of a long line so the match stays in view.
		s = m.text.replace(TAB, " ")
		st = m.start
		trim = _min(st, _max(0, st + m.len - maxChars))
		s = s[trim:trim + maxChars]
		st -= trim
		if m.replaced then hc = pal.replaced else hc = pal.match
		rl.DrawRectangle textX + st * cw, y + 2, m.len * cw, rh - 4, hc
		drawMonoIn s, textX, rr
		drawCheckbox checkX + 9, y + 4, m.checked
	end for
	rl.EndScissorMode
	self.scrollBar.draw
end function

//----------------------------------------------------------------------

EditorUI = {}
EditorUI.UI = UI
EditorUI.pal = pal
EditorUI.loadIcons = @loadIcons
EditorUI.loadFonts = @loadFonts
EditorUI.readInput = @readInput
EditorUI.TextField = TextField
EditorUI.Button = Button
EditorUI.Menu = Menu
EditorUI.CodeScrollBar = CodeScrollBar
EditorUI.Widgets = Widgets
EditorUI.Toolbar = Toolbar
EditorUI.GoToDialog = GoToDialog
EditorUI.SaveAsDialog = SaveAsDialog
EditorUI.InsertColorDialog = InsertColorDialog
EditorUI.HelpDialog = HelpDialog
EditorUI.FindPanel = FindPanel
return EditorUI
