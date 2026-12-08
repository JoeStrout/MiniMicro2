// Shell: the Mini Micro command line.
//
// The port of Mini Micro 1's Shell.cs, and the other half of Console.ms: the
// console turns keystrokes into a line of text, and the shell decides what a
// committed line means.
//
// The piece that cannot be MiniScript is compiling and running MiniScript, and
// the host provides exactly that and nothing more -- the `Interp` class, a
// handle on a second interpreter we seed, feed lines to, and step one time
// slice per frame.  See ../../raylib-miniscript/notes/HOSTING_MS.md.
//
// Everything a user program can see lives in that child: its globals are a
// copy of ours made at boot, so the values (text, gfx, key, ...) are the same
// heap objects and shared state is genuinely shared, but a program that
// rebinds a name -- or dies with an error -- cannot disturb the shell itself.
// Mini Micro 1 has no such boundary; the shell and user code share one globals
// map and live with the consequences.

import "importUtil"
ensureImport ["Console", "key"]
import "Editor"
import "Autocomplete"

_EOL = char(13)
_TAB = char(9)

// The one shell, for the callbacks the console invokes with itself as `self`.
_theShell = null

//----------------------------------------------------------------------
// Functions seeded into the child, shadowing intrinsics of the same name.
//
// These are compiled here but *run* in the child's VM, so their free variables
// -- text, _req -- resolve in the child's globals, not ours.  That is what
// makes them work at all: `text` is whatever the running program has made it.
//----------------------------------------------------------------------

// yield hands the frame back to the shell, which is where drawing belongs --
// so unlike the shell's own `yield`, it must NOT render a frame itself.
_childYield = @intrinsics.yield

_childWait = function(duration=1)
	endTime = time + duration
	while time < endTime
		yield
	end while
end function

// input needs no host support: set a flag on the request map and yield.  The
// shell -- still running, frame after frame -- runs the line editor for as long
// as it takes and drops the answer back in the map.
_childInput = function(prompt="")
	_req.result = null
	_req.prompt = prompt
	_req.action = "input"
	while _req.action
		yield
	end while
	return _req.result
end function

// The hooks /sys/startup.ms calls: in Mini Micro 1 these were intrinsics that
// set a flag on the host, and here they are the same thing with the request
// map standing in for the host.
_childRun = function
	_req.action = "run"
	yield
end function

_childEdit = function
	_req.action = "edit"
	yield
end function

// reboot is the host's restart.  Called in the child it only stops the child
// and leaves a request (Interp.restartRequested), which _afterSlice carries out.
_childReboot = @intrinsics.restart

// Host intrinsics /sys/startup.ms expects, which Mini Micro 1 provides from
// Shell.cs and MiniMicroAPI.cs.  Ours are shims: the file module already does
// the real work, and the editor does not exist yet.
_childFileReadLines = @file.readLines

_childResetEditorScrollPos = function
	_req.resetEditor = true
end function

// The boot chime belongs to /sys/startup.ms (it is under env.bootOpts there),
// so main.ms loads the sound but does not play it.  Nested, because a function
// seeded into the child resolves its free variables in the *child's* globals,
// where the sound deliberately is not -- only a closure can carry it across.
_makeStartupChime = function(snd)
	return function
		if snd != null then raylib.PlaySound snd
	end function
end function

// Names the shell keeps to itself.  Seeding copies our whole globals map, which
// is the point -- the child gets the entire library layer -- but it would also
// hand a user program the shell's own console, interpreter, and boot-time
// resources.  So they are filtered out of the seed rather than seeded and then
// cleared: the Interp API has setGlobal but no removeGlobal, and setting them
// to null would leave sixteen junk names in the child's globals -- visible to
// `globals`, to pprint, and to the snapshot /sys/startup.ms takes for `wtf`.
_privateNames = ["shell", "console", "bootDir", "bootupSound", "bezelTexture",
   "bezelColor", "stickerTexture", "screenCamera", "updateCallbacks", "_update",
   "_makeDiskPump", "_pumpDiskMessages", "_diskSource", "_devArg", "_kv", "_quitAt",
   "_consoleUpdate", "Console", "Shell", "Autocomplete"]

//----------------------------------------------------------------------

Shell = {}

Shell.console = null
Shell.interp = null			// the child Interp we run everything in
Shell.env = null			// the `env` map, shared with the child
Shell.req = null			// the request map, ditto
Shell.bootChime = null		// sound for _startupChime; loaded by main.ms

Shell.editor = null			// the open Editor, if any; main.ms draws it
Shell._editorView = null	// [anc, pos, scrollX, scrollY] when it last closed
Shell._flushKeys = false
Shell._runAfterEdit = false

Shell.paused = false		// a disk menu or dialog is up; see diskMessage
Shell._errShown = false		// interp.error survives until the next line; print it once
Shell._exiting = false
Shell._bootStage = 0		// 0: /sys/startup.ms, 1: /usr/startup.ms, 2: at the prompt

// env.shell, as in Mini Micro 1 (Shell.cs: doLaunchShell, isRunningShell).
// Pending from boot, and again whenever a program other than the shell ends
// normally or anything calls exit; an error or a break cancels it.
Shell._shellPending = true
Shell._inShell = false		// the program running is env.shell itself

Shell.Make = function(console, bootChime=null)
	noob = new Shell
	noob.console = console
	noob.bootChime = bootChime
	noob.env = Shell._makeEnv
	noob.req = {"action": null, "prompt": "", "result": null, "resetEditor": false}
	console.controlCHandler = @_controlCHandler
	outer._theShell = noob
	noob.reset
	return noob
end function

Shell._makeEnv = function
	usrMounted = file.exists("/usr")
	env = {}
	if usrMounted then env.curdir = "/usr" else env.curdir = "/sys/demo"
	env.home = "/usr"
	env.prompt = "]"
	env.morePrompt = "...]"
	env.shell = ""
	env.importPaths = [".", "/usr/lib", "/sys/lib"]
	// Read by /sys/startup.ms's _startup.  cmdLineArgs is empty because the host
	// does not hand argv to script at all yet; bootOpts is the hook for turning
	// the chime and the welcome banner off.
	env.cmdLineArgs = []
	env.bootOpts = {}
	return env
end function

// Build (or rebuild) the child interpreter and seed it with our globals.
Shell.reset = function
	if self.interp != null then
		self.interp.stop
		self.interp.dispose
	end if
	self.interp = Interp.create
	// The child's output -- what it prints, and a REPL command's result -- goes
	// straight to the display, as it is made.
	shell = self
	out = function(s, lineBreak)
		shell._childOutput s, lineBreak
	end function
	self.interp.standardOutput = @out
	self.interp.implicitOutput = @out
	seed = {}
	for kv in globals
		if _privateNames.indexOf(kv.key) == null then seed[kv.key] = @kv.value
	end for
	self.interp.setGlobals seed
	self.interp.setGlobal "env", self.env
	self.interp.setGlobal "_req", self.req
	// Each VM gets its own copy of `file` from the host, so the child's lacks
	// what lib/Image.ms added to ours.  Add them to the child's own copy, which
	// it builds when first asked; this must run before the sandbox latch,
	// which freezes it.
	self.interp.replLine "_file = intrinsics.file"
	childFile = self.interp.getGlobal("_file")
	self.interp.globalMap.remove "_file"
	childFile.loadImage = @file.loadImage
	childFile.saveImage = @file.saveImage
	self.interp.setGlobal "input", @_childInput
	self.interp.setGlobal "yield", @_childYield
	self.interp.setGlobal "wait", @_childWait
	self.interp.setGlobal "_run", @_childRun
	self.interp.setGlobal "_edit", @_childEdit
	self.interp.setGlobal "reboot", @_childReboot
	self.interp.setGlobal "_fileReadLines", @_childFileReadLines
	self.interp.setGlobal "_resetEditorScrollPos", @_childResetEditorScrollPos
	self.interp.setGlobal "_startupChime", _makeStartupChime(self.bootChime)
	self._errShown = false
end function

// The display the shell prints to: whatever the child's `text` is right now, as
// in Mini Micro 1 (Shell.cs, DefaultTextDisplay).  Otherwise a program that
// rebinds `text` leaves its output on one display and the prompt on another.
// On a switch, the slot goes back to text mode, again as Mini Micro 1 does.
// Only called between input lines, so the console never changes displays
// under a line in progress.
Shell.display = function
	con = self.console
	t = self.interp.getGlobal("text")
	if t isa TextDisplay and not refEquals(t, con.display) then
		con.display.hideCursor
		con.display = t
		if t.index != null then t.mode = displayMode.text
	end if
	return con.display
end function

Shell.printLine = function(s="")
	self.display.print s
end function

// Output from the child goes to its own `text`, whatever that is at the
// moment, as print always has.  Called while the child runs, so unlike
// `display` above, it leaves the console alone.
Shell._childOutput = function(s, lineBreak)
	t = self.interp.getGlobal("text")
	if not t isa TextDisplay then t = self.console.display
	if lineBreak then t.print s else t.print s, ""
end function

//----------------------------------------------------------------------
// The frame loop
//----------------------------------------------------------------------

Shell.run = function
	while not self._exiting
		self.update
		yield
	end while
end function

// One frame of shell.  Mirrors Shell.cs's Update: whatever state we are in,
// this returns promptly, and the caller draws the frame.
Shell.update = function
	if self.paused then return
	con = self.console

	if self.editor != null then return self._updateEditor
	if self._flushKeys then
		// Whatever the console picked up while the editor had the keyboard.
		while key.keyQueue
			key.keyQueue.pull
		end while
		self._flushKeys = false
		// Close & Run types "run" at the prompt, as Mini Micro 1 does.
		if self._runAfterEdit then
			self._runAfterEdit = false
			self.doBreak true
			self.console.typeInput "run" + char(10)
		end if
	end if

	// A committed line goes to whoever was waiting for one.
	if con.lineReady then
		self._handleLine con.takeLine
		return
	end if

	if self.req.action then
		self._serveRequest
	else if not self.interp.done then
		self.interp.runUntilDone 0.03
		self._afterSlice
	else if self._bootStage < 2 then
		self._nextBootStage
	else if self._shellPending then
		self._launchShell
	else if not con.inputInProgress then
		self._startPrompt
	end if
end function

//----------------------------------------------------------------------
// Boot
//----------------------------------------------------------------------

// Two startup scripts, in Mini Micro 1's order (Shell.cs, Start()):
//
//   /sys/startup.ms   the rest of the shell, really -- load, run, save, source,
//                     clear, reset and welcome are all defined there, not here.
//   /usr/startup.ms   the user's, run as a program if their disk has one.
//
// Both are global-scope code in the child, so both go through the same call;
// neither can be run inline, since either may yield, wait, or ask for input,
// and the frame loop is what keeps the screen alive while it does.
Shell._nextBootStage = function
	stage = self._bootStage
	self._bootStage = stage + 1
	if stage == 0 then
		self._loadFile "/sys/startup.ms"
	else if stage == 1 then
		self._loadFile "/usr/startup.ms"
	end if
end function

// Hand the child a whole file to run, keeping its globals -- which is the point
// for /sys/startup.ms, whose whole job is to define them.  Missing is not an
// error: /usr may be unmounted, or simply have no startup script.
Shell._loadFile = function(path)
	if not file.exists(path) then return
	lines = file.readLines(path)
	if lines isa error then
		self.printLine "Unable to read " + path
		return
	end if
	self._errShown = false
	self.interp.loadKeepingGlobals lines.join(char(10))
	self._afterSlice
end function

Shell._handleLine = function(line)
	if self.req.action == "input" then
		self.req.result = line
		self.req.action = null
		return
	end if
	self._errShown = false
	summarize = not self.interp.needMoreInput and _isBareImport(line)
	self.interp.replLine line, 0.05, summarize
	self._afterSlice
end function

// Whether a REPL line is just `import "name"` or `import("name")`, perhaps
// with a comment after.  Its result is the whole module, which the user rarely
// wants dumped on the screen; replLine summarizes it instead (and `_` holds it).
_isBareImport = function(line)
	n = line.len
	i = _skipSpace(line, 0)
	if line[i:i+6] != "import" then return false
	i += 6
	i = _skipSpace(line, i)
	paren = i < n and line[i] == "("
	if paren then
		i += 1
		i = _skipSpace(line, i)
	end if
	if i >= n or line[i] != """" then return false
	i += 1
	while true
		if i >= n then return false
		if line[i] == """" then
			if i+1 < n and line[i+1] == """" then
				i += 2
				continue
			end if
			i += 1
			break
		end if
		i += 1
	end while
	i = _skipSpace(line, i)
	if paren then
		if i >= n or line[i] != ")" then return false
		i += 1
		i = _skipSpace(line, i)
	end if
	return i == n or line[i:i+2] == "//"
end function

_skipSpace = function(s, i)
	while i < s.len and (s[i] == " " or s[i] == _TAB)
		i += 1
	end while
	return i
end function

// Act on how the child's slice ended, and report an error if it hit one.
// Called after every slice; cheap when there is nothing to say.
Shell._afterSlice = function
	// reboot (or restart) in the child: restart the whole host, as Mini Micro 1
	// reloaded its scene.  Nothing after this line runs.
	if self.interp.restartRequested then restart

	// As in Mini Micro 1, keys typed at a program that exits do not spill
	// onto the command line.  exit anywhere but in the shell itself -- even
	// at the prompt -- goes (back) to the shell.
	if self.interp.exitRequested and self.interp.done then
		key.clear
		self._shellPending = not self._inShell
	end if

	err = self.interp.error
	if err == null then
		self._errShown = false
	else if not self._errShown then
		self._shellPending = false
		self._errShown = true
		self.printLine err
		trace = self.interp.stackTrace
		if trace then
			for line in trace
				self.printLine _TAB + line
			end for
		end if
	end if
end function

Shell._startPrompt = function
	self._inShell = false
	d = self.display
	if d.column != 0 then d.nextLine
	if self.interp.needMoreInput then
		d.print self.env.morePrompt, ""
	else
		d.print self.env.prompt, ""
	end if
	self.console.autocompleteCallback = @_autocomplete
	self.console.startInput
end function

// Act on whatever the child asked for by setting req.action and yielding.
Shell._serveRequest = function
	action = self.req.action

	if action == "input" then
		// Stay in this state until the line is committed; _handleLine above is
		// what ends it.
		if not self.console.inputInProgress then
			if self.req.prompt != "" then self.display.print self.req.prompt, ""
			self.console.autocompleteCallback = null
			self.console.startInput
		end if
		return
	end if

	self.req.action = null

	if action == "run" then
		src = self.interp.getGlobal("_source")
		if src isa list then src = src.join(_EOL)
		if src == null then src = ""
		// What runs now is not the shell, even if the shell ran it.  (Mini Micro
		// 1 left isRunningShell set here, so such a program's exit went to the
		// prompt instead of back to the shell.)
		self._inShell = false
		self._shellPending = true
		self._errShown = false
		// Keep the globals: a program's variables are still there at the prompt
		// when it ends, which is how Mini Micro has always worked.
		self.interp.loadKeepingGlobals src
		self._afterSlice
	else if action == "edit" then
		self._openEditor
	end if
end function

// Run env.shell, if set, keeping globals like any program.  Unlike run, it does
// not touch _source: the program the user loaded is still there afterward.
Shell._launchShell = function
	self._shellPending = false
	path = self.env.shell
	if path == null or path == "" then return
	path = str(path)
	if path.len < 3 or path[-3:] != ".ms" then path = path + ".ms"
	lines = null
	if file.exists(path) then lines = file.readLines(path)
	if not lines isa list then
		self.printLine "Invalid env.shell path: " + path
		return
	end if
	self._inShell = true
	self._errShown = false
	self.interp.loadKeepingGlobals lines.join(char(10))
	self._afterSlice
end function

//----------------------------------------------------------------------
// The editor
//----------------------------------------------------------------------

// Edit the child's _source, as Mini Micro 1 does (Shell.cs, Edit).  The view
// comes back where it was unless a load has reset it since.
Shell._openEditor = function
	src = self.interp.getGlobal("_source")
	if src isa string then src = src.split(_EOL)
	if not src isa list then src = []
	saved = self.interp.getGlobal("_sourceSaved")
	ed = Editor.Make(src, self.interp.getGlobal("_sourceFile"), saved == null or saved)
	v = self._editorView
	if v != null and not self.req.resetEditor then
		ed.anc = v[0]
		ed.pos = v[1]
		ed._load ed.lines		// clamps the positions to the text
		ed.scrollX = v[2]
		ed.scrollY = v[3]
	end if
	self.req.resetEditor = false
	self.editor = ed
end function

Shell._updateEditor = function
	ed = self.editor
	ed.update
	if not ed.done then return
	self.interp.setGlobal "_source", ed.lines
	if ed.path then self.interp.setGlobal "_sourceFile", ed.path
	if ed.modified or not ed.dirty then self.interp.setGlobal "_sourceSaved", not ed.dirty
	self._editorView = [ed.anc, ed.pos, ed.scrollX, ed.scrollY]
	self.editor = null
	self._flushKeys = true
	self._runAfterEdit = (ed.result == "run")
end function

//----------------------------------------------------------------------
// Disks
//----------------------------------------------------------------------

// A message from mm/DiskBrowser.ms, by way of main.ms.  While it is modal the
// program waits, as it did in Mini Micro 1 (which blocked on its dialog); the
// program could not see any input then anyway.
Shell.diskMessage = function(msg)
	if msg == "modal on" then
		self.paused = true
	else if msg == "modal off" then
		self.paused = false
	else if msg == "ready" then
		// The disks are in, so boot can begin.
		if file.exists("/usr") then file.setdir "/usr"
		self.paused = false
	else
		parts = msg.split(" ")
		if parts[0] == "mounted" or parts[0] == "unmounted" then self._fixCurdir parts[1]
	end if
end function

// The disk we were in is gone, or is a different disk now: move to the top of
// the slot if there is still a disk in it, or to the root if not.
Shell._fixCurdir = function(slot)
	root = "/" + slot
	cwd = file.curdir
	if cwd != root and cwd.indexOf(root + "/") != 0 then return
	if file.exists(cwd) then return
	if file.exists(root) then file.setdir root else file.setdir "/"
end function

//----------------------------------------------------------------------
// Break
//----------------------------------------------------------------------

// Control-C.  The console calls this with itself as self, so it can only be a
// plain function; the shell it belongs to is the module-level one.
_autocomplete = function(partial)
	return Autocomplete.suggest(_theShell.interp.globalMap, partial)
end function

_controlCHandler = function
	return _theShell.doBreak
end function

// (Shell.cs calls this Break; `break` is a keyword here, so it cannot be a
// member name.)
Shell.doBreak = function(silent=false)
	wasRunning = not self.interp.done or self.req.action != null
	self.interp.stop
	self.console.abortInput
	key.clear
	self.req.action = null
	self._errShown = true		// a stopped program is not an error to report
	self._shellPending = false
	self._inShell = false
	if wasRunning and not silent then
		d = self.display
		if d.column != 0 then d.nextLine
		self.printLine "BREAK"
	end if
	return true
end function

//----------------------------------------------------------------------

if locals == globals then
	print "Shell.ms is not a standalone program; import it from main.ms."
	exit
else
	return Shell
end if
