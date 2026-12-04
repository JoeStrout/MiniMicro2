// DiskBrowser: the disk slots, and the dialogs for choosing what goes in them.
//
// This is the trusted half of Mini Micro 2 (see "A trusted interpreter" in
// ../../raylib-miniscript/notes/SANDBOXING.md).  main.ms starts it with
// Interp.createTrusted before the sandbox latch.  From then on it alone can
// see the host file system, which is what lets the user mount a folder of
// their choosing while every program stays on the disks.  So it keeps the
// trusted-code rules:
//
//   - It shares nothing with any other VM, and talks to main.ms only in string
//     messages (env.post).  It never sends a host path out.
//   - It is the only thing that changes what is mounted.  The calls for that
//     (file.mountHost, and unmount, mountDropped and clearDroppedFiles in its
//     private env) are refused to everyone else.
//   - It calls intrinsics and its own functions only, and methods only on
//     objects it made (every VM has its own RawData class), never on one from
//     another VM.  Nothing from lib/, whose objects a user program shares.  `Widgets` is its own private copy
//     of mm/Widgets.ms, which main.ms compiles in ahead of this file.
//   - It shows host paths only while modal, when the screen cannot be read
//     back, and never prints them: its output goes to whoever holds its handle.
//
// The host steps it inside EndDrawing, so whatever it draws lands on top of
// everything else, and nothing a program draws can disguise it.
//
// Messages out: "ready" (the disks are in, at launch), "modal on", "modal off",
// "mounted <slot>", "unmounted <slot>".

rl = raylib
W = Widgets
UI = W.UI

WHITE = [255, 255, 255, 255]
BLACK = [0, 0, 0, 255]

//----------------------------------------------------------------------
// Resources (all from /hw, the one disk trusted code still resolves)
//----------------------------------------------------------------------

artDir = "/hw/images/disks/"

// Most of this art is drawn well under its own size, so it gets mipmaps.
loadTex = function(name)
	tex = rl.LoadTexture(artDir + name + ".png")
	rl.GenTextureMipmaps tex
	rl.SetTextureFilter tex, rl.TEXTURE_FILTER_TRILINEAR
	return tex
end function

slotTex = loadTex("DiskSlot")
diskTex = loadTex("Disk")
noDiskTex = loadTex("NoDisk")
lightOffTex = loadTex("DiskLightOff")
lightTex = {"read": loadTex("DiskLightGreen"), "write": loadTex("DiskLightBlue")}

// The dialog sprite sheet is sliced, so no mipmaps: they would bleed across.
UI.icons.DialogUI = rl.LoadTexture(artDir + "DialogUI.png")
rl.SetTextureFilter UI.icons.DialogUI, rl.TEXTURE_FILTER_BILINEAR
for name in ["folder", "document", "file_minidisk", "file_zip", "file_ms", "file_txt",
  "ComputerIcon", "DesktopIcon", "FolderIcon", "HomeIcon", "ReturnUpIcon",
  "PlusIcon", "DragHandle", "icon_delete"]
	UI.icons[name] = loadTex(name)
end for

insertSound = rl.LoadSound("/hw/sounds/disk-inserted.wav")
ejectSound = rl.LoadSound("/hw/sounds/disk-ejected.wav")

// A zip archive with nothing in it: what New Disk File copies.
blankDisk = "/hw/blank.minidisk"

min = @W._min
max = @W._max
inRect = @W._inRect

//----------------------------------------------------------------------
// Delayed sounds: a disk replaced by another ejects, then inserts.
//----------------------------------------------------------------------

_pendingSounds = []		// [time, sound] pairs

playSound = function(snd, delay=0)
	if delay <= 0 then return rl.PlaySound(snd)
	_pendingSounds.push [time + delay, snd]
end function

updateSounds = function
	i = 0
	while i < _pendingSounds.len
		if time >= _pendingSounds[i][0] then
			rl.PlaySound _pendingSounds[i][1]
			_pendingSounds.remove i
		else
			i += 1
		end if
	end while
end function

//----------------------------------------------------------------------
// Modal state: while a menu or dialog is up, other VMs see no input, and
// the shell stops stepping the program (Mini Micro 1 blocked on its dialog).
//----------------------------------------------------------------------

modal = false

setModal = function(on)
	on = (on != 0)
	if on == modal then return
	globals.modal = on
	env.modal = on
	if on then env.post "modal on" else env.post "modal off"
end function

//----------------------------------------------------------------------
// Feedback ("Not a mountable disk"), shown briefly over the screen.
//----------------------------------------------------------------------

_toast = {"text": "", "start": -100}
toastDuration = 2.5
toastFade = 0.5

showToast = function(msg)
	_toast.text = msg
	_toast.start = time
end function

drawToast = function
	t = time - _toast.start
	if t > toastDuration then return
	alpha = 1
	if t > toastDuration - toastFade then alpha = (toastDuration - t) / toastFade
	size = 20
	w = W.textWidth(_toast.text, size) + 40
	h = size + 20
	r = [512 - w/2, 560, w, h]
	rl.DrawRectangleRounded r, 0.4, 8, rl.Fade([40, 40, 40, 255], 0.85 * alpha)
	W.drawTextCentered _toast.text, r, rl.Fade(WHITE, alpha), size
end function

//----------------------------------------------------------------------
// The slots
//----------------------------------------------------------------------

Slot = {}
Slot.name = "usr"
Slot.rect = [73, 699, 274, 23]
Slot.light = [51, 710]			// center of the activity light
Slot.mounted = false
Slot.activity = ""		// what the light shows: "", "read", or "write"
Slot.activityEnd = 0	// ...until this time

Slot.make = function(name, y)
	noob = new Slot
	noob.name = name
	noob.rect = [73, y, 274, 23]
	noob.light = [51, y + 11]
	noob.mounted = file.isMounted(name)
	return noob
end function

Slot.draw = function
	W.drawIcon slotTex, self.rect
	if self.mounted then W.drawIcon diskTex, self.rect else W.drawIcon noDiskTex, self.rect
	d = 31
	if self.activity then tex = lightTex[self.activity] else tex = lightOffTex
	W.drawIcon tex, [self.light[0] - d/2, self.light[1] - d/2, d, d]
end function

// As in Mini Micro 1: any access lights the light (green to read, blue to
// write) for six frames past the last one.
Slot.updateLight = function
	a = env.diskActivity(self.name)
	if a then
		self.activity = a
		self.activityEnd = time + 0.1
	else if self.activity and time > self.activityEnd then
		self.activity = ""
	end if
end function

// We just put a disk in this slot, from path.  If one was already there, it
// came out first, so it sounds that way.
Slot.noteMounted = function(wasMounted, path="")
	self.remember path
	if wasMounted then
		playSound ejectSound
		playSound insertSound, 0.4
	else
		playSound insertSound
	end if
	self.mounted = true
	env.post "mounted " + self.name
end function

Slot.noteUnmounted = function
	self.remember ""
	playSound ejectSound
	self.mounted = false
	env.post "unmounted " + self.name
end function

// Notice mounts and unmounts we did not make.  No program can (the host removes
// those calls at the latch), but boot can, and a slot should never show a disk
// that is not there.
Slot.sync = function
	m = file.isMounted(self.name)
	if m == self.mounted then return
	self.mounted = m
	if m then self.noteMounted false else self.noteUnmounted
end function

// Mount a host path (a folder, a disk file or an image disk) in this slot.
Slot.mountPath = function(path)
	wasMounted = self.mounted
	if mountDisk(path, self.name) then
		self.noteMounted wasMounted, path
	else if extOf(path) == "png" then
		showToast "Not a valid image disk"
	else
		showToast "Not a mountable disk"
	end if
end function

// Put whatever is at path in a slot; true if it worked.  An image disk mounts
// read-only, from memory.
mountDisk = function(path, slotName)
	if extOf(path) != "png" then return file.mountHost(path, slotName)
	data = imageDiskData(path)
	return data != null and file.mountBytes(data, slotName)
end function

// What each slot holds, kept here rather than by the host (our hostopts.txt
// has rememberDisks=0): the host could not mount an image disk at boot, and
// one place should remember every kind.  "usr=<host path>", a line a slot.
disksPath = ""
remembered = {}

// The disk in this slot, as a path to remember: the canonical one the host
// opened for a folder or zip, else what we were given (an image disk).
Slot.remember = function(path)
	if path then
		src = env.mountSource(self.name)
		if src then path = src.replace("\", "/")
		remembered[self.name] = path
	else
		remembered.remove self.name
	end if
	if not disksPath then return
	lines = []
	for s in slots
		if remembered.hasIndex(s.name) then lines.push s.name + "=" + remembered[s.name]
	end for
	dir = parentPath(disksPath)
	if not file.exists(dir) then file.makedir dir
	file.writeLines disksPath, lines
end function

// Mini Micro 1's image disk: a PNG with a minidisk in the low two bits of each
// pixel's A, R, G and B (A most significant), one byte per pixel from the
// top-left: "MiniDisk", a 4-byte big-endian length, then the zip.  raylib
// decodes the PNG; going through a texture is how its pixels come back as a
// RawData.  Returns the zip as a RawData, or null.
imageDiskData = function(path)
	img = rl.LoadImage(path)
	if img == null or not rl.IsImageValid(img) then return null
	rl.ImageFormat img, rl.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8
	tex = rl.LoadTextureFromImage(img)
	px = rl.rlReadTexturePixels(tex.id, img.width, img.height)
	count = img.width * img.height
	rl.UnloadTexture tex
	rl.UnloadImage img
	if px == null or count < 12 then return null
	bytes = []
	for p in range(0, 11)
		q = p * 4
		bytes.push (px.byte(q+3) % 4) * 64 + (px.byte(q) % 4) * 16 + (px.byte(q+1) % 4) * 4 + px.byte(q+2) % 4
	end for
	tag = ""
	for b in bytes[:8]
		tag += char(b)
	end for
	if tag != "MiniDisk" then return null
	size = ((bytes[8] * 256 + bytes[9]) * 256 + bytes[10]) * 256 + bytes[11]
	if size < 1 or 12 + size > count then return null
	zip = new RawData
	zip.resize size
	q = 48
	for i in range(0, size - 1)
		zip.setByte i, (px.byte(q+3) % 4) * 64 + (px.byte(q) % 4) * 16 + (px.byte(q+1) % 4) * 4 + px.byte(q+2) % 4
		q += 4
	end for
	return zip
end function

slots = [Slot.make("usr", 699), Slot.make("usr2", 735)]

slotNamed = function(name)
	for s in slots
		if s.name == name then return s
	end for
end function

//----------------------------------------------------------------------
// What is up: null, or the one menu or dialog that has the input.  Each has
// update(inp) (may close itself) and draw.
//----------------------------------------------------------------------

ui = null

openUI = function(thing)
	globals.ui = thing
	setModal true
end function

closeUI = function
	globals.ui = null
	setModal false
end function

//----------------------------------------------------------------------
// The slot menu (Mini Micro 1: DiskManager.SlotClicked and UpdateMenu)
//----------------------------------------------------------------------

SlotMenu = new W.Menu
SlotMenu.itemH = 20
SlotMenu.padY = 0
SlotMenu.textX = 16
SlotMenu.size = 19
SlotMenu.back = [196, 197, 196, 255]
SlotMenu.textColor = BLACK
SlotMenu.hiliteColor = [125, 174, 195, 255]
SlotMenu.hiliteText = BLACK
SlotMenu.slot = null

openSlotMenu = function(slot)
	if slot.mounted then
		items = [{"text": "Unmount /" + slot.name, "action": @unmountSlot}]
	else
		items = [{"text": "No disk in /" + slot.name, "enabled": false}]
	end if
	items.push {"text": "Mount Folder...", "action": @mountFolder}
	items.push {"text": "Mount Disk File...", "action": @mountDiskFile}
	items.push {"text": "New Disk File...", "action": @newDiskFile}
	m = SlotMenu.Make(items, 0, 0)
	m.slot = slot
	h = items.len * m.itemH + 3
	// Over the slot, as in Mini Micro 1; kept inside the window for the lower one.
	m.rect = [108, min(slot.rect[1] - 37, 768 - 4 - h), 176, h]
	// The highlight follows the mouse only once it moves.
	mp = rl.GetMousePosition
	m._lastX = mp.x
	m._lastY = mp.y
	openUI m
end function

SlotMenu.update = function(inp)
	choice = super.update(inp)
	if choice == null then return
	closeUI
	if choice isa map then
		f = @choice.action
		f self.slot
	end if
end function

SlotMenu.drawFrame = function
	r = self.rect
	rl.DrawRectangle r[0], r[1], r[2], r[3], [88, 86, 88, 255]
	rl.DrawRectangle r[0] + 1, r[1], r[2] - 2, r[3] - 1, [236, 236, 236, 255]
	rl.DrawRectangle r[0] + 2, r[1] + 1, r[2] - 4, r[3] - 3, self.back
end function

// When nothing is up, a click on a slot (or its light) opens its menu.
checkSlotClicks = function
	if not rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) then return
	mp = rl.GetMousePosition
	for s in slots
		r = s.rect
		if inRect(mp, [r[0] - 40, r[1], r[2] + 40, r[3]]) then return openSlotMenu(s)
	end for
end function

//----------------------------------------------------------------------
// Menu actions
//----------------------------------------------------------------------

unmountSlot = function(slot)
	if env.unmount(slot.name) then slot.noteUnmounted
end function

mountFolder = function(slot)
	openFileDialog slot, "folder"
end function

mountDiskFile = function(slot)
	openFileDialog slot, "file"
end function

newDiskFile = function(slot)
	openFileDialog slot, "save"
end function

//----------------------------------------------------------------------
// Host paths.  Always "/"-separated; a root is "/" (or "C:/").
//----------------------------------------------------------------------

isRoot = function(p)
	return p == "/" or (p.len == 3 and p[1:] == ":/")
end function

trimPath = function(p)
	while p.len > 1 and p[-1] == "/" and not isRoot(p)
		p = p[:-1]
	end while
	return p
end function

joinPath = function(dir, name)
	if dir[-1] == "/" then return dir + name
	return dir + "/" + name
end function

baseName = function(p)
	if isRoot(p) then return p
	return trimPath(p).split("/")[-1]
end function

parentPath = function(p)
	p = trimPath(p)
	if isRoot(p) then return p
	parts = p.split("/")
	result = parts[:-1].join("/")
	if result == "" then return "/"
	if result[-1] == ":" then result += "/"
	return result
end function

isDir = function(p)
	info = file.info(p)
	return info != null and info.isDirectory
end function

extOf = function(name)
	parts = name.split(".")
	if parts.len < 2 then return ""
	return parts[-1].lower
end function

// One of the folders the host told us about (env holds only those it has).
// Windows gives them with backslashes; every path here is /-separated.
envDir = function(key)
	if not env.hasIndex(key) then return ""
	return env[key].replace("\", "/")
end function

isWindows = version.platform[:3] == "Win"

// The Computer view: the drives (env.drives), not any one folder's contents.
// This is no path on any platform, so it cannot be taken for one.
computerDir = ":computer"

drives = function
	if env.hasIndex("drives") then return env.drives
	return [{"path": "/", "name": "/"}]
end function

specialDir = function(key)
	if key == "computer" then return computerDir
	return envDir(key)
end function

// A path as the user sees and types it.  Paths here are /-separated, which
// Windows accepts, but its users expect backslashes.  The Computer view is
// not a path, so it shows as nothing.
shownPath = function(p)
	if p == computerDir then return ""
	if isWindows then return p.replace("/", "\")
	return p
end function

// Its rows, in the host's order: the system disk first.
driveEntries = function
	result = []
	for d in drives
		result.push {"name": d.name, "path": d.path, "isDir": true, "key": d.name.lower,
		  "icon": "folder", "size": "", "date": "", "enabled": true,
		  "shown": W.fitRight(d.name, 400 - 24 - 56, 13)}
	end for
	return result
end function

fmtSize = function(n)
	if n < 1024 then return n + " B"
	for unit in ["KB", "MB", "GB", "TB"]
		n /= 1024
		if n < 1024 or unit == "TB" then
			s = str(round(n, 1))
			if s.indexOf(".") == null then s += ".0"
			return s + " " + unit
		end if
	end for
end function

_fileIcons = {"minidisk": "file_minidisk", "zip": "file_zip", "ms": "file_ms", "txt": "file_txt"}

//----------------------------------------------------------------------
// The file dialog (Mini Micro 1: CustomFileDialog, FDFileRow, FDFavorites).
// Three modes: "folder" (pick a folder to mount), "file" (pick a disk file),
// and "save" (name a new disk file).
//----------------------------------------------------------------------

dlgBorder = [117, 117, 117, 255]
dlgBody = [161, 161, 161, 255]
dlgTitle = [208, 208, 208, 255]
listHeader = [227, 227, 227, 255]
listHeaderLine = [158, 156, 158, 255]
favDivider = [227, 227, 227, 255]
rowSelected = [204, 204, 255, 255]		// MM1's selectedBGColor (0.8, 0.8, 1)
dimText = [128, 128, 128, 255]
defaultTint = [200, 247, 255, 255]		// the default button's blue-green
rowH = 20
favRowH = 40
maxFavorites = 6

lastDir = null		// where the dialog was last; it opens there again

// The favorites on the left: folders the user can jump to, kept (one path a
// line) in the app data folder, so every dialog shares them, and they last.
// Until the user changes them, the folders the host told us about.
favoritesPath = envDir("appDataDir")
if favoritesPath then favoritesPath = joinPath(favoritesPath, "favorites.txt")
_specialDirs = [["computer", "ComputerIcon"], ["homeDir", "HomeIcon"],
  ["documentsDir", "FolderIcon"], ["downloadsDir", "FolderIcon"],
  ["desktopDir", "DesktopIcon"]]

makeFavorite = function(path)
	icon = "FolderIcon"
	label = baseName(path)
	for spec in _specialDirs
		if specialDir(spec[0]) != path then continue
		icon = spec[1]
		if path == computerDir then label = "Computer"
		break
	end for
	return {"path": path, "icon": icon, "label": label}
end function

loadFavorites = function
	paths = null
	if favoritesPath and file.exists(favoritesPath) then paths = file.readLines(favoritesPath)
	if not paths isa list then
		paths = []
		for spec in _specialDirs
			if specialDir(spec[0]) then paths.push specialDir(spec[0])
		end for
	end if
	result = []
	for p in paths
		if p and result.len < maxFavorites then result.push makeFavorite(p)
	end for
	return result
end function

saveFavorites = function
	if not favoritesPath then return
	paths = []
	for f in favorites
		paths.push f.path
	end for
	file.writeLines favoritesPath, paths
end function

favorites = loadFavorites

pushButton = function(label, rect, isDefault)
	b = W.Button.Make(label)
	b.rect = rect
	b.size = 18
	b.spriteScale = 0.67
	b.dimColor = [100, 100, 100, 255]
	if isDefault then b.tint = defaultTint
	return b
end function

textField = function(rect, text)
	f = W.TextField.Make(text)
	f.rect = rect
	f.size = 14
	f.inset = 8
	f.focusRing = false
	return f
end function

FileDialog = new W.Dialog
FileDialog.w = 597
FileDialog.h = 428
FileDialog.yOffset = 0
FileDialog.dir = "/"
FileDialog.alert = null
FileDialog.favPressed = null
FileDialog.editing = false		// editing the favorites: delete, drag to reorder
FileDialog.dragFav = null		// the favorite being dragged, and where it is
FileDialog.dragY = 0

// A rect at x, y within the dialog.
FileDialog.at = function(x, y, w, h)
	return [self.rect[0] + x, self.rect[1] + y, w, h]
end function

openFileDialog = function(slot, mode)
	d = new FileDialog
	d.layout
	d.slot = slot
	d.mode = mode
	ok = "Mount"
	if mode == "folder" then
		d.title = "Select Folder to Mount"
		d.exts = []
	else if mode == "file" then
		d.title = "Select MiniDisk (zip file)"
		d.exts = ["minidisk", "zip", "png"]
	else
		d.title = "Create MiniDisk"
		d.exts = ["minidisk"]
		ok = "Create"
	end if
	d.cancelBtn = pushButton("Cancel", d.at(359, 378, 100, 32), false)
	d.okBtn = pushButton(ok, d.at(479, 378, 100, 32), true)
	d.upBtn = W.Button.Make("", "bevel")
	d.upBtn.icon = "ReturnUpIcon"
	d.upBtn.iconInset = 4
	d.upBtn.rect = d.at(550, 54, 28, 26)
	d.pathField = textField(d.at(20, 54, 523, 26), "")
	d.fields = [d.pathField]
	d.nameField = null
	d.focus = null
	if mode == "save" then
		d.nameField = textField(d.at(76, 382, 261, 26), "Untitled.minidisk")
		d.nameField.caret = "Untitled".len	// selected, but not the extension
		d.fields.push d.nameField
		d.focus = d.nameField
	end if
	d.listRect = d.at(159, 117, 400, 248)
	d.scrollBar = W.ScrollBar.Make(d.at(559, 117, 20, 248))
	d.scrollBar.page = d.listRect[3] - rowH
	d.scrollBar.track = [200, 200, 200, 255]
	d.scrollBar.thumbColor = [244, 244, 244, 255]
	d.scrollBar.thumbInset = 2
	d.addBtn = W.Button.Make("", "flat")
	d.addBtn.icon = "PlusIcon"
	d.addBtn.iconTint = [40, 180, 40, 255]
	d.addBtn.iconInset = 7
	d.addBtn.rect = d.at(19, 335, 60, 30)
	d.editBtn = W.Button.Make("Edit", "flat")
	d.editBtn.size = 13
	d.editBtn.rect = d.at(79, 335, 60, 30)
	start = lastDir
	if start != computerDir and (start == null or not isDir(start)) then start = envDir("homeDir")
	if start != computerDir and not isDir(start) then start = computerDir
	d.setDir start
	openUI d
	return d
end function

// Show a folder's contents; if it cannot be listed, stay where we are.
FileDialog.setDir = function(path, selectName=null)
	path = trimPath(path)
	if path == computerDir then
		entries = driveEntries
	else
		entries = self.listDir(path)
		if entries == null then
			self.showPath
			return
		end if
		entries.sort "key"
	end if
	self.dir = path
	globals.lastDir = path
	self.showPath
	self.entries = entries
	self.sel = null
	self.scrollBar.content = entries.len * rowH
	self.scrollBar.scroll = 0
	if selectName != null then
		for i in entries.indexes
			if entries[i].name == selectName and entries[i].enabled then self.select i
		end for
	end if
end function

FileDialog.showPath = function
	s = shownPath(self.dir)
	self.pathField.text = s
	self.pathField.caret = s.len
	self.pathField.anchor = s.len
end function

// The dialog's rows for a folder's contents, or null if it cannot be listed.
FileDialog.listDir = function(path)
	names = file.children(path)
	if not names isa list then return null
	entries = []
	for n in names
		if n[0] == "." then continue		// hidden, as in MM1
		p = joinPath(path, n)
		info = file.info(p)
		if info == null then continue		// (a broken link)
		e = {"name": n, "path": p, "isDir": info.isDirectory, "key": n.lower}
		if e.isDir then
			e.icon = "folder"
			e.size = ""
			e.date = ""
			e.enabled = true
		else
			ext = extOf(n)
			if _fileIcons.hasIndex(ext) then e.icon = _fileIcons[ext] else e.icon = "document"
			e.size = fmtSize(info.size)
			e.date = info.date[:10]
			e.enabled = self.exts.indexOf(ext) != null
		end if
		e.shown = W.fitRight(n, 400 - 24 - 56, 13)
		entries.push e
	end for
	return entries
end function

// Showing the drives, not a folder: nothing here to mount or save in.
FileDialog.atDriveList = function
	return self.dir == computerDir
end function

FileDialog.select = function(i)
	self.sel = i
	if i == null then return
	e = self.entries[i]
	// Naming a new disk: picking an old one takes its name, ready to edit.
	if self.mode == "save" and not e.isDir then
		self.nameField.text = e.name
		self.nameField.anchor = 0
		self.nameField.caret = e.name.len - ".minidisk".len
	end if
	self.scrollBar.reveal i * rowH, rowH
end function

// The next enabled row up (dir < 0) or down.
FileDialog.step = function(dir)
	n = self.entries.len
	i = self.sel
	if i == null then
		if dir > 0 then i = -1 else i = n
	end if
	while true
		i += dir
		if i < 0 or i >= n then return
		if self.entries[i].enabled then return self.select(i)
	end while
end function

FileDialog.rowAt = function(pt)
	if not inRect(pt, self.listRect) then return null
	i = floor((pt.y - self.listRect[1] + self.scrollBar.scroll) / rowH)
	if i < 0 or i >= self.entries.len then return null
	return i
end function

FileDialog.favRect = function
	return self.at(19, 94, 120, favRowH * maxFavorites)
end function

FileDialog.favAt = function(pt)
	r = self.favRect
	if not inRect(pt, r) then return null
	i = floor((pt.y - r[1]) / favRowH)
	if i >= favorites.len then return null
	return i
end function

// Where a favorite row's trash button is, in edit mode.
FileDialog.favDeleteRect = function(i)
	r = self.favRect
	return [r[0] + r[2] - 36, r[1] + i * favRowH + 6, 28, 28]
end function

// The + button: the folder we are looking at becomes a favorite, if there is
// room and it is not one already.
FileDialog.canAddFavorite = function
	if self.editing or favorites.len >= maxFavorites then return false
	for f in favorites
		if f.path == self.dir then return false
	end for
	return true
end function

FileDialog.addFavorite = function
	if not self.canAddFavorite then return
	favorites.push makeFavorite(self.dir)
	saveFavorites
end function

FileDialog.toggleEditing = function
	self.editing = not self.editing
	self.dragFav = null
	if self.editing then self.editBtn.label = "Done" else self.editBtn.label = "Edit"
end function

// In edit mode, a press on a favorite deletes it (on its trash button) or
// picks it up to drag.
FileDialog.favEditPress = function(i, inp)
	if inRect(inp.mouse, self.favDeleteRect(i)) then
		favorites.remove i
		saveFavorites
		return
	end if
	self.dragFav = i
	self.dragY = inp.mouse.y - (self.favRect[1] + i * favRowH)
end function

// While dragging, the others make room wherever the dragged one is over.
FileDialog.favDrag = function(inp)
	if inp.down then
		r = self.favRect
		top = W._clamp(inp.mouse.y - self.dragY, r[1], r[1] + (favorites.len - 1) * favRowH)
		i = W._clamp(round((top - r[1]) / favRowH), 0, favorites.len - 1)
		if i != self.dragFav then
			f = favorites[self.dragFav]
			favorites.remove self.dragFav
			favorites.insert i, f
			self.dragFav = i
		end if
		return
	end if
	self.dragFav = null
	saveFavorites
end function

// Double-clicked (or Return): into a folder, or done with a file.
FileDialog.open = function(i)
	e = self.entries[i]
	if e.isDir then return self.setDir(e.path)
	if e.enabled then
		self.select i
		self.confirm
	end if
end function

FileDialog.goUp = function
	if self.atDriveList then return
	// A drive's root goes up to the drives (selecting it), as does any root.
	for d in drives
		if trimPath(d.path) == self.dir then return self.setDir(computerDir, d.name)
	end for
	if isRoot(self.dir) then return self.setDir(computerDir)
	self.setDir parentPath(self.dir), baseName(self.dir)
end function

// Return in the path field: go wherever it says.  A file goes to its folder,
// selected; "~" is home; anything relative is relative to here; nothing at
// all is the Computer view.  On Windows, either slash will do.
FileDialog.goTyped = function
	t = self.pathField.text
	if t == "" then return self.setDir(computerDir)
	if isWindows then
		t = t.replace("\", "/")
		if t.len >= 2 and t[1] == ":" then t = t[0].upper + t[1:]
		if t.len == 2 and t[1] == ":" then t += "/"		// (bare "C:" is C:'s working folder)
	end if
	if t == "~" or t[:2] == "~/" then t = envDir("homeDir") + t[1:]
	if t and t[0] != "/" and t.indexOf(":") == null then t = joinPath(self.dir, t)
	info = file.info(t)
	if info == null then
		self.pathField.setText shownPath(self.dir)
		return
	end if
	if info.isDirectory then self.setDir t else self.setDir parentPath(t), baseName(t)
	self.setFocus self.nameField
end function

// Something was dropped on the window: a folder opens, and a file is selected
// in its folder (if it is one this dialog can pick).
FileDialog.goToDropped = function
	path = env.droppedPath(0).replace("\", "/")
	if not path then return
	if isDir(path) then self.setDir path else self.setDir parentPath(path), baseName(path)
	self.setFocus self.nameField
end function

FileDialog.setFocus = function(f)
	// Leaving the path field unentered puts it back the way it was.
	if refEquals(self.focus, self.pathField) and not refEquals(f, self.pathField) then
		self.showPath
	end if
	self.focus = f
end function

FileDialog.okEnabled = function
	if self.mode == "folder" then return self.sel != null or not self.atDriveList
	if self.mode == "file" then return self.sel != null and not self.entries[self.sel].isDir
	if self.atDriveList then return false
	n = self.nameField.text
	ext = ".minidisk"
	return n.len > ext.len and n[-ext.len:] == ext and n.indexOf("/") == null and n.indexOf("\") == null
end function

FileDialog.confirm = function
	if not self.okEnabled then return
	if self.mode == "folder" then
		path = self.dir
		if self.sel != null then path = self.entries[self.sel].path
		return self.finish(path)
	end if
	if self.mode == "file" then return self.finish(self.entries[self.sel].path)
	name = self.nameField.text
	path = joinPath(self.dir, name)
	if file.exists(path) then
		self.alert = ReplaceAlert.Make(self, path, name, baseName(self.dir))
		return
	end if
	self.create path
end function

FileDialog.create = function(path)
	err = file.copy(blankDisk, path)
	if err != null then
		closeUI
		showToast "Could not create that disk file"
		return
	end if
	self.finish path
end function

FileDialog.finish = function(path)
	closeUI
	self.slot.mountPath path
	if self.mode == "save" then followReplaced self.slot
end function

// A new disk file can replace one that is mounted in another slot.  That
// slot works from its own copy of the old archive, so it would go on showing
// the old disk (and write it back on the next save); instead it takes the new
// one too, so what Mini Micro shows matches what is on the host.
followReplaced = function(slot)
	source = env.mountSource(slot.name)
	if not source then return
	for s in slots
		if s.name != slot.name and s.mounted and env.mountSource(s.name) == source then
			s.mountPath source
		end if
	end for
end function

FileDialog.mouseDown = function(inp)
	mp = inp.mouse
	i = self.favAt(mp)
	if i != null then
		if self.editing then return self.favEditPress(i, inp)
		self.favPressed = i
		self.setDir favorites[i].path
		return
	end if
	if not inRect(mp, self.listRect) then return
	if refEquals(self.focus, self.pathField) then self.setFocus self.nameField
	i = self.rowAt(mp)
	if i == null or not self.entries[i].enabled then
		self.sel = null
		return
	end if
	if W.isDoubleClick("row:" + self.entries[i].path) then return self.open(i)
	self.select i
end function

FileDialog.update = function(inp)
	if self.alert != null then return self.alert.update(inp)

	// The mouse
	if inp.wheel.y != 0 and inRect(inp.mouse, self.at(159, 94, 420, 271)) then
		self.scrollBar.scrollBy -inp.wheel.y * rowH * 3
	end if
	if not inp.down then self.favPressed = null
	if self.dragFav != null then
		self.favDrag inp
	else if not self.scrollBar.handleMouse(inp) then
		took = false
		for f in self.fields
			if f.handleMouse(inp) then
				if inp.pressed then self.setFocus f
				took = true
			end if
		end for
		if inp.pressed and not took then self.mouseDown inp
	end if
	self.okBtn.enabled = self.okEnabled
	if self.cancelBtn.handleMouse(inp) then return closeUI
	if self.okBtn.handleMouse(inp) then return self.confirm
	if self.upBtn.handleMouse(inp) then return self.goUp
	self.addBtn.enabled = self.canAddFavorite
	if self.addBtn.handleMouse(inp) then return self.addFavorite
	if self.editBtn.handleMouse(inp) then return self.toggleEditing

	// The keyboard
	k = null
	if self.focus != null then k = self.focus.handleKeys(inp)
	if k == "tab" then
		if refEquals(self.focus, self.pathField) then self.setFocus self.nameField else self.setFocus self.pathField
		return
	end if
	if k == "escape" or (self.focus == null and rl.IsKeyPressed(rl.KEY_ESCAPE)) then return closeUI
	if k == "enter" or (self.focus == null and W.isEnter) then
		if refEquals(self.focus, self.pathField) then return self.goTyped
		if self.mode == "file" and self.sel != null and self.entries[self.sel].isDir then return self.open(self.sel)
		return self.confirm
	end if
	if inp.mod and W.keyHit(rl.KEY_UP) then return self.goUp
	if inp.mod and W.keyHit(rl.KEY_DOWN) then
		if self.sel != null and self.entries[self.sel].isDir then self.open self.sel
		return
	end if
	if W.keyHit(rl.KEY_DOWN) then self.step 1
	if W.keyHit(rl.KEY_UP) then self.step -1
end function

// Mini Micro 1's look: a flat gray panel with a lighter title bar.
FileDialog.drawFrame = function
	r = self.rect
	for i in range(8, 1)
		rl.DrawRectangle r[0] - i + 2, r[1] - i + 6, r[2] + i*2, r[3] + i*2, [0, 0, 0, 9]
	end for
	rl.DrawRectangle r[0], r[1], r[2], r[3], dlgBorder
	rl.DrawRectangle r[0] + 1, r[1] + 1, r[2] - 2, r[3] - 2, dlgBody
	rl.DrawRectangle r[0] + 1, r[1] + 1, r[2] - 2, 27, dlgTitle
	rl.DrawRectangle r[0] + 1, r[1] + 28, r[2] - 2, 1, [140, 140, 140, 255]
	W.drawTextCentered self.title, [r[0], r[1] + 1, r[2], 27], BLACK, 19
end function

FileDialog.drawFavorites = function
	r = self.favRect
	rl.DrawRectangle r[0], r[1], r[2], r[3], WHITE
	for i in favorites.indexes
		if i != self.dragFav then self.drawFavorite i, r[1] + i * favRowH
	end for
	// The one being dragged floats over the rest, where the mouse has it.
	if self.dragFav != null then
		y = W._clamp(rl.GetMousePosition.y - self.dragY, r[1], r[1] + (favorites.len - 1) * favRowH)
		rl.DrawRectangle r[0], r[1] + self.dragFav * favRowH, r[2], favRowH, [240, 240, 240, 255]
		self.drawFavorite self.dragFav, y, true
	end if
	self.addBtn.draw
	self.editBtn.draw
end function

FileDialog.drawFavorite = function(i, y, floating=false)
	f = favorites[i]
	r = self.favRect
	row = [r[0], y, r[2], favRowH]
	if floating then
		rl.DrawRectangle row[0], row[1], row[2], row[3], [255, 255, 255, 220]
		rl.DrawRectangleLines row[0], row[1], row[2], row[3], listHeaderLine
	else if i == self.favPressed then
		rl.DrawRectangle row[0], row[1], row[2], row[3], rowSelected
	end if
	if not floating then rl.DrawRectangle row[0], row[1] + favRowH - 1, row[2], 1, favDivider
	if self.editing then
		W.drawIcon UI.icons.DragHandle, [row[0] + 8, row[1] + 12, 16, 16]
		drawFavLabel f.label, [row[0] + 26, row[1], 58, favRowH]
		d = self.favDeleteRect(i)
		W.drawIcon UI.icons.icon_delete, [d[0] + 6, row[1] + 12, 16, 16]
	else
		W.drawIcon UI.icons[f.icon], [row[0] + 6, row[1] + 10, 20, 20]
		drawFavLabel f.label, [row[0] + 26, row[1], 94, favRowH]
	end if
end function

// A favorite's name, smaller if that makes it fit, and shortened if not.
drawFavLabel = function(label, r)
	w = r[2] - 4
	size = 14
	while size > 11 and W.textWidth(label, size) > w
		size -= 1
	end while
	W.drawTextCentered W.fitRight(label, w, size), r, BLACK, size
end function

FileDialog.drawList = function
	x = self.rect[0]
	rl.DrawRectangle self.rect[0] + 159, self.rect[1] + 94, 420, 271, WHITE
	hr = self.at(159, 94, 400, 23)
	rl.DrawRectangle hr[0], hr[1], hr[2], hr[3], listHeader
	rl.DrawRectangle hr[0], hr[1] + hr[3] - 1, hr[2], 1, listHeaderLine
	for sx in [406, 458, 559]
		rl.DrawRectangle x + sx, hr[1] + 2, 1, hr[3] - 4, [190, 190, 190, 255]
	end for
	W.drawTextIn "Name", x + 167, hr, BLACK, 12
	W.drawTextIn "Size", x + 412, hr, BLACK, 12
	W.drawTextIn "Modified", x + 464, hr, BLACK, 12

	lr = self.listRect
	sb = self.scrollBar
	n = self.entries.len
	first = floor(sb.scroll / rowH)
	last = min(n - 1, floor((sb.scroll + lr[3]) / rowH))
	rl.BeginScissorMode lr[0], lr[1], lr[2], lr[3]
	if first <= last then
		for i in range(first, last)
			e = self.entries[i]
			row = [lr[0], lr[1] + i * rowH - sb.scroll, lr[2], rowH]
			if i == self.sel then rl.DrawRectangle row[0], row[1], row[2], row[3], rowSelected
			if e.enabled then
				c = BLACK
				tint = WHITE
			else
				c = dimText
				tint = [255, 255, 255, 128]
			end if
			W.drawIcon UI.icons[e.icon], [x + 162, row[1] + 2, 16, 16], tint
			W.drawTextIn e.shown, x + 181, row, c, 13
			W.drawTextIn e.size, x + 410, row, c, 11
			W.drawTextIn e.date, x + 462, row, c, 11
		end for
	end if
	rl.EndScissorMode
	sb.draw
end function

FileDialog.draw = function
	self.drawFrame
	r = self.rect
	W.drawText "Directory:", r[0] + 19, r[1] + 38, BLACK, 12
	self.pathField.draw refEquals(self.focus, self.pathField)
	self.upBtn.draw
	self.drawFavorites
	self.drawList
	if self.nameField then
		W.drawTextIn "Save as:", r[0] + 18, self.nameField.rect, BLACK, 12
		self.nameField.draw refEquals(self.focus, self.nameField)
	end if
	self.cancelBtn.draw
	self.okBtn.draw
	if self.alert then self.alert.draw
end function

//----------------------------------------------------------------------
// "Replace?" -- creating a disk file over one that exists.  In Apple's
// manner: the buttons say what they do, and Replace is the default, since
// replacing is what the user just asked for.
//----------------------------------------------------------------------

ReplaceAlert = {}
ReplaceAlert.w = 440

ReplaceAlert.Make = function(dlg, path, name, folder)
	a = new ReplaceAlert
	a.dlg = dlg
	a.path = path
	textW = a.w - 112
	a.titleLines = W.wrapText("“" + name + "” already exists.  Do you want to replace it?", textW, 15)
	a.bodyLines = W.wrapText("A file with the same name already exists in “" + folder +
	  "”.  Replacing it will overwrite its current contents.", textW, 12)
	h = 22 + a.titleLines.len * 20 + 8 + a.bodyLines.len * 16 + 22 + 32 + 16
	x = dlg.rect[0] + round((dlg.rect[2] - a.w) / 2)
	y = dlg.rect[1] + 40
	a.rect = [x, y, a.w, max(h, 150)]
	by = y + a.rect[3] - 48
	a.cancelBtn = pushButton("Cancel", [x + a.w - 236, by, 100, 32], false)
	a.okBtn = pushButton("Replace", [x + a.w - 120, by, 100, 32], true)
	return a
end function

ReplaceAlert.update = function(inp)
	if rl.IsKeyPressed(rl.KEY_ESCAPE) or self.cancelBtn.handleMouse(inp) then
		self.dlg.alert = null
		return
	end if
	if W.isEnter or self.okBtn.handleMouse(inp) then self.dlg.create self.path
end function

ReplaceAlert.draw = function
	d = self.dlg.rect
	rl.DrawRectangle d[0], d[1], d[2], d[3], [0, 0, 0, 40]
	r = self.rect
	for i in range(8, 1)
		rl.DrawRectangle r[0] - i + 2, r[1] - i + 6, r[2] + i*2, r[3] + i*2, [0, 0, 0, 12]
	end for
	rl.DrawRectangle r[0], r[1], r[2], r[3], dlgBorder
	rl.DrawRectangle r[0] + 1, r[1] + 1, r[2] - 2, r[3] - 2, [214, 214, 214, 255]
	W.drawIcon UI.icons.file_minidisk, [r[0] + 24, r[1] + 22, 56, 56]
	x = r[0] + 96
	y = r[1] + 22
	for line in self.titleLines
		W.drawText line, x, y, BLACK, 15
		y += 20
	end for
	y += 8
	for line in self.bodyLines
		W.drawText line, x, y, [40, 40, 40, 255], 12
		y += 16
	end for
	self.cancelBtn.draw
	self.okBtn.draw
end function

//----------------------------------------------------------------------
// Drag and drop
//----------------------------------------------------------------------

// A single item dropped on (or near) the second slot goes there; anything else
// goes to /usr.  Several at once go to /usr then /usr2, as in Mini Micro 1.
// (Modifier keys cannot route a drop: the drag comes from another application,
// so this window has seen no key events.)
slot2DropRect = [0, 729, 400, 39]

handleDrops = function
	dropped = file.droppedFiles
	if not dropped then return
	if modal then
		// An open file dialog goes where the drop came from; otherwise, not
		// now, and not later either, once the dialog has closed.
		if ui isa FileDialog and ui.alert == null then ui.goToDropped
		env.clearDroppedFiles
		return
	end if
	targets = ["usr", "usr2"]
	if dropped.len == 1 and inRect(file.dropPosition, slot2DropRect) then targets = ["usr2"]
	for i in range(0, targets.len - 1)
		if i >= dropped.len then break
		s = slotNamed(targets[i])
		wasMounted = s.mounted
		if extOf(dropped[i].name) == "png" then
			s.mountPath env.droppedPath(i).replace("\", "/")
		else if env.mountDropped(i, s.name) then
			s.noteMounted wasMounted, env.droppedPath(i).replace("\", "/")
		else
			showToast "Not a mountable disk"
		end if
	end for
	// Only after mounting: mountDropped indexes into this same queue.
	env.clearDroppedFiles
end function

//----------------------------------------------------------------------
// Launch: put the disks in.  The shell waits for "ready", so no startup.ms
// runs from a disk about to be replaced.
//----------------------------------------------------------------------

defaultDiskName = "Mini Micro"		// under Documents; made on first run

// A slot the command line filled (-usr, -usr2) keeps that disk, remembered like
// any other choice; any other gets what was remembered.  A remembered disk that
// will not mount stays remembered (an ejected drive should come back), and
// /usr falls back to the default disk, which is never remembered.
mountAtLaunch = function
	globals.disksPath = envDir("appDataDir")
	if disksPath then globals.disksPath = joinPath(disksPath, "disks.txt")
	if disksPath and file.exists(disksPath) then
		for line in file.readLines(disksPath)
			i = line.indexOf("=")
			if i then remembered[line[:i]] = line[i+1:]
		end for
	end if
	for s in slots
		if s.mounted then
			s.remember env.mountSource(s.name)
		else if remembered.hasIndex(s.name) then
			s.mounted = mountDisk(remembered[s.name], s.name)
		end if
	end for
	docs = envDir("documentsDir")
	if slots[0].mounted or not docs then return
	dir = joinPath(docs, defaultDiskName)
	if not file.exists(dir) then file.makedir dir
	slots[0].mounted = file.mountHost(dir, "usr")
end function

mountAtLaunch
env.post "ready"

//----------------------------------------------------------------------
// Main loop: one pass per frame, then yield until the next EndDrawing.
//----------------------------------------------------------------------

// Development only: main.ms defines _shotPath and _testOpen when asked to on
// the command line.  _testOpen is "<what> <slot>", opened at frame 30: what is
// "menu" (with its last item highlighted), "folder", "file", "save", or
// "replace" (the save dialog's Replace alert), or "favedit" (the favorites,
// being edited).  The shot is taken at frame 90.
_frame = 0
devHooks = function
	globals._frame += 1
	if not globals.hasIndex("_testOpen") then return saveShot
	parts = _testOpen.split(" ")
	if _frame == 30 then
		slot = slotNamed(parts[-1])
		if parts[0] == "menu" then
			openSlotMenu slot
		else if parts[0] == "replace" then
			d = openFileDialog(slot, "save")
			d.alert = ReplaceAlert.Make(d, "/nowhere", "Untitled.minidisk", baseName(d.dir))
		else if parts[0] == "favedit" then
			openFileDialog(slot, "folder").toggleEditing
		else
			openFileDialog(slot, parts[0])
			ui.step 1
			ui.step 1
		end if
	end if
	// (Every frame: the real mouse, if it moves, would take the highlight.)
	if _frame > 30 and ui isa SlotMenu then ui.hover = ui.items.len - 1
	saveShot
end function

saveShot = function
	if _frame == 90 and globals.hasIndex("_shotPath") then
		rl.rlDrawRenderBatchActive
		rl.ExportImage rl.LoadImageFromScreen, _shotPath
	end if
end function

while true
	env.takeMessages	// (none defined yet; drained so they cannot pile up)
	handleDrops
	for s in slots; s.sync; s.updateLight; end for
	// Input is read only while something is up: otherwise it is the console's.
	if ui == null then checkSlotClicks else ui.update W.readInput
	updateSounds
	for s in slots; s.draw; end for
	if ui != null then ui.draw
	drawToast
	devHooks
	yield
end while
