// Mini Micro 2 -- main entry point.
//
// The host (raylib-miniscript) runs this file at startup: with no script
// argument it looks for assets/main.ms beside the executable, which is exactly
// where this file sits in a packaged app.
//
// Everything below this file is MiniScript.  lib/ is the engine layer, shared
// with Soda; mm/ is the Mini Micro shell (REPL, editor, file browser); sys/ is
// the /sys disk the user sees from the command line.

rl = raylib

// Import search path.  The first entry is the running script's own directory,
// so a user program can import modules sitting next to it.  The other two must
// NOT be written in terms of $MS_SCRIPT_DIR: the host repoints that variable at
// every script it runs, and running user programs is Mini Micro's whole job.
// So pin them to where this file lives, resolved once, right now.
bootDir = env.MS_SCRIPT_DIR
if bootDir[0] != "/" and bootDir[1] != ":" then  // (":" catches "C:\..." on Windows)
	bootDir = file.curdir + "/" + bootDir  // (relative; make it absolute)
end if
env.MS_IMPORT_PATH = "$MS_SCRIPT_DIR" + ":" + bootDir + "/mm" + ":" + bootDir + "/lib"

// The built-in `version` map is frozen, so shadow it with a global of our own,
// carrying the same keys plus our overrides.  Code shared with Soda can switch
// on version.hostName to tell the two environments apart.
globals.version = version + {
	"host": "2.0",
	"hostName": "Mini Micro",
	"hostInfo": "http://miniscript.org/MiniMicro"}

rl.SetTraceLogLevel rl.LOG_WARNING
rl.InitWindow 1024, 768
rl.SetWindowTitle "Mini Micro 2"
rl.SetTargetFPS 60
rl.SetExitKey 0   // don't auto-quit on any keypress (including ESC)

// Our own resources live on /hw, the hardware disk: the host mounts this
// file's directory there at boot.  These used to be written relative to the
// working directory, which broke for a packaged app launched from the Finder.
// The chime is played by /sys/startup.ms, through the _startupChime the shell
// seeds for it -- that is where env.bootOpts can turn it off.  Loaded here
// because /hw is ours, not the shell's.
bootupSound = rl.LoadSound("/hw/sounds/startup-chime.wav")

bezelTexture = rl.LoadTexture("/hw/images/3DBezel.png")
bezelColor = [218, 208, 185, 255]
stickerTexture = rl.LoadTexture("/hw/images/MiniMicroSticker.png")

import "importUtil"

ensureImport ["color", "Image", "Sound", "Display", "SolidColorDisplay", "PixelDisplay",
  "SpriteDisplay", "TileDisplay", "TextDisplay", "mouse", "key", "Console", "Shell"]

// Our screen is the 960x640 area framed by the bezel, not the whole window.
// Tell the display layer where that is; everything sizes and centers itself
// against these, and _update below translates rendering to match.  (The bezel
// image is 1024x768, with a thicker band at the bottom for the logo -- so the
// insets are NOT symmetrical, and a plain "center it" would land 64px high.)
Display.screenLeft = 32
Display.screenTop = 34
Display.screenWidth = 960
Display.screenHeight = 640

Display.Initialize

// window: query and control the application window.  As in Mini Micro,
// width, height, fullScreen and title are properties you read and assign;
// the assignments are property setters, installed below.
globals.window = {}
window._title = "Mini Micro 2"

window.width = function
	return rl.GetScreenWidth
end function

window.height = function
	return rl.GetScreenHeight
end function

window.fullScreen = function
	return rl.IsWindowFullscreen
end function

window.title = function
	return self._title
end function

window["width="] = function(value)
	rl.SetWindowSize value, rl.GetScreenHeight
end function

window["height="] = function(value)
	rl.SetWindowSize rl.GetScreenWidth, value
end function

// Raylib only offers a toggle, so compare with the current state first.
window["fullScreen="] = function(value)
	if (value != 0) == (rl.IsWindowFullscreen != 0) then return
	rl.ToggleFullscreen
end function

window["title="] = function(value)
	rl.SetWindowTitle value
	self._title = value
end function

// The disk slots, their menus and dialogs, and drag and drop all live in a
// trusted interpreter (mm/DiskBrowser.ms): the one VM that may see the host
// file system after the latch, because nothing else can reach it.  It can be
// created only now, before the latch, and only from source we choose.  It talks
// to us in strings; the handle stays inside this closure, out of globals, so a
// user program seeded from our globals cannot take its messages.
_makeDiskPump = function(diskUI)
	return function
		if not globals.hasIndex("shell") then return	// (messages wait until it exists)
		for msg in diskUI.takeMessages
			shell.diskMessage msg
		end for
		// If it died mid-dialog (the host logs why), the host has already given
		// the input back; the program must not wait on a "modal off" either.
		if diskUI.done then shell.paused = false
	end function
end function
// It cannot import, and must share no object with us, so it gets its own copy
// of the widgets, compiled as import would: the module's body as a function.
// (So line numbers in its errors count these lines too.)
_diskSource = ["_loadWidgets = function"] + file.readLines(bootDir + "/mm/Widgets.ms") +
  ["end function", "Widgets = _loadWidgets"] + file.readLines(bootDir + "/mm/DiskBrowser.ms")
_diskSource = _diskSource.join(char(10))

// Development flags, read here, before the latch, so no program can set them:
//   --diskui-shot <png>   the disk UI saves a finished frame (a program's own
//                         screenshot is taken before it draws, and is refused
//                         while it is modal)
//   --diskui-open <what>  the disk UI opens something by itself: "menu usr", ...
//   --quit-after <secs>   so a test run always ends by itself
_devArg = function(name)
	i = shellArgs.indexOf(name)
	if i == null or i + 1 >= shellArgs.len then return null
	return shellArgs[i + 1]
end function
for _kv in {"--diskui-shot": "_shotPath", "--diskui-open": "_testOpen"}
	if _devArg(_kv.key) == null then continue
	_diskSource = _kv.value + " = """ + _devArg(_kv.key).replace("""", """""") + """" +
	  char(10) + _diskSource
end for
_quitAt = _devArg("--quit-after")
if _quitAt != null then _quitAt = val(_quitAt)
_pumpDiskMessages = _makeDiskPump(Interp.createTrusted(_diskSource, "DiskBrowser.ms"))

// The console owns key input: its update collects keys (with repeat, and with
// the control chords raylib does not report as characters) into key.keyQueue,
// which is why key.update is NOT in the list below -- running both would
// deliver every special key twice.  Mouse update comes first, since the
// console's selection dragging reads mouse.x/y.
globals.console = Console.Make(text)

// The editor, while open, has the keyboard to itself.
_consoleUpdate = function
	if globals.hasIndex("shell") and shell.editor != null then return
	console.update
end function

// updateCallbacks: a list of methods to call on every frame.  This includes standard
// Soda update methods, but you may add your own methods to ensure they are invoked
// at update time as well.
updateCallbacks = [
	@mouse.update,
	@_consoleUpdate,
	@Sound.UpdateAll,
]

// Slide all display rendering into the bezel's opening.  The displays draw
// themselves at 0,0..960,640; this camera is a pure translation by the screen
// rect's top-left corner.  Keep the bracket tight around RenderAll: anything
// that calls BeginTextureMode inside it (PixelDisplay._beginDraw, ttFonts)
// would bake the camera matrix into the render texture.
screenCamera = {"offsetX": Display.screenLeft, "offsetY": Display.screenTop,
   "targetX": 0, "targetY": 0, "rotation": 0, "zoom": 1}

_update = function(beginEndRaylibDrawing = true)
	// PixelDisplay leaves its render texture bound between draw calls (it is
	// much faster), and a program can be time-sliced halfway through one.  So
	// close that bracket for the frame and reopen it after, for whichever
	// display held it, and a suspended draw carries on where it was.
	heldBy = null
	if beginEndRaylibDrawing then
		heldBy = PixelDisplay._bracket.disp
		heldAlpha = PixelDisplay._bracket.alpha
		PixelDisplay._closeBracket
	end if

	// Any framebuffer still bound is one the program opened itself, and it
	// may be mid-draw into it.  Skip the frame; it closes its own bracket
	// within a slice or two, and the next frame draws normally.
	if beginEndRaylibDrawing and rl.rlGetActiveFramebuffer != 0 then
		if heldBy != null then heldBy._beginDraw heldAlpha
		return
	end if

	// Not in updateCallbacks: that is a hook a user program may replace, and
	// the shell has to hear about disks whatever is running.
	_pumpDiskMessages
	if _quitAt != null and time > _quitAt then exit

	// Render all displays.  Clear first: nothing guarantees an opaque layer (a
	// pixel display in slot 7 is mostly transparent), and without this whatever
	// the back buffers last held shows through, alternating as they swap.
	if beginEndRaylibDrawing then
		rl.BeginDrawing
		rl.ClearBackground [0, 0, 0, 255]
	end if
	rl.BeginMode2D screenCamera
	Display.RenderAll
	rl.EndMode2D
	// The editor is not a display; it draws straight to the window, over them.
	if globals.hasIndex("shell") and shell.editor != null then shell.editor.draw
	rl.DrawTexture bezelTexture, 0, 0, bezelColor
	for f in updateCallbacks; f; end for
	rl.DrawTextureEx stickerTexture, 
	  [window.width - 56 - 32, window.height - 42 - 24],
	  0, 64 / stickerTexture.width, rl.WHITE
	if beginEndRaylibDrawing then rl.EndDrawing
	if heldBy != null then heldBy._beginDraw heldAlpha
end function

// Override (actually, shadow) the `yield` intrinsic to do our standard
// update, so that a tight yield loop does not lock up the app.
globals.yield = function
	outer._update
	intrinsics.yield
end function

// And similar for `wait`.
globals.wait = function(duration=1)
	endTime = time + duration
	while time < endTime
		intrinsics.yield
		outer._update
	end while
end function

// The shell seeds a child interpreter from `globals` as it stands right now,
// so anything a user program should be able to see has to exist by this line.
// It must come before the latch, which freezes the child's `file` once the
// shell has added to it; the child runs nothing until shell.run.
globals.shell = Shell.Make(console, bootupSound)
shell.paused = true		// until the disk UI has put the disks in ("ready")

// Lock the file system down.  From here on only mounted disks exist: /sys and
// the hidden /hw, plus whatever the user chooses to mount as /usr or /usr2.
// No path a program can name reaches anything else.
//
// This is deliberately the last thing boot does before handing over to the
// shell, and it is one-way -- there is no intrinsic to leave.  Everything above
// needed the unrestricted host: the import path is built from real directories,
// and the resources above load through /hw only because the host mounted it
// before running this file.
file.enterSandbox

shell.run
