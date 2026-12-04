# Notes for Claude

## Project Context
This is MiniMicro2 — **Mini Micro 2**, a rewrite of Mini Micro (originally
Unity/C#).  The user (Joe Strout) is the original author of Mini Micro and
MiniScript.

Mini Micro 2 is written in MiniScript, running on the **raylib-miniscript**
host.  There is nothing here to compile.  An earlier C++/Raylib implementation
lived in `src/` and `include/`; it is now in `archive/` and no longer builds.
Don't reach for it except as a reference for how something used to work.

**Reference sources:**
- Unity original: `/Users/jstrout/Documents/svnrepo/miniscript-dev/MiniMicro/`
  (the code editor is in `Assets/Miniscript Code Editor/` and
  `Assets/Scripts/CodeEditorStuff/`)
- The C++ attempt: `archive/` in this repo
- Soda (shares our engine layer): `../soda`
- The host: `../raylib-miniscript` (see its `API_DOC.md` for intrinsics)

## Layout

```
assets/
  main.ms      entry point; the host runs this at startup
  hostopts.txt appId and default disk; read by the host before any script runs
  lib/         -> ../../soda/lib   (symlink; engine layer, SHARED WITH SODA)
  mm/          the Mini Micro shell: REPL, editor, file browser, disk dialogs
  hw/          the /hw disk: images/ sounds/ fonts/ -- our own resources
  sys/         -> ../../minimicro-sysdisk/sys  (symlink; the /sys disk)
archive/       the old C++ implementation; dead
raylib-miniscript -> ../raylib-miniscript/build/mac-arm64/raylib-miniscript  (symlink)
```

`lib`, `sys`, and `raylib-miniscript` are gitignored — the right target differs
per machine.

## Running it

```bash
./raylib-miniscript          # no argument: runs assets/main.ms
```

The host resolves a missing script argument as `assets/main.ms` in the working
directory first, then beside the executable (which is how a packaged app
works).  It opens a window, so run it in the background and kill it rather than
blocking a tool call; `sleep` then check the log for errors.

## Important Technical Details

### The shared engine layer
`assets/lib` is a symlink to Soda's `lib/`.  **Editing anything there changes
Soda too.**  Keep changes no-ops for Soda (sensible defaults that preserve its
current behavior), and put Mini Micro-specific code in `assets/mm/` instead
where you can.  Code that must differ at runtime switches on
`version.hostName` — `"Mini Micro"` here, `"Soda"` there.

### The version map
The host's built-in `version` map is **frozen**, so `main.ms` shadows it with a
global built by merging: `globals.version = version + {...}`.  Soda does the
same in `soda.ms`, guarded so the host application wins if it got there first.

### The file system and the sandbox
Paths are virtual and always `/`-separated.  The host mounts two disks before
running `main.ms`:

- `/hw` — the hardware disk: `assets/hw`, read-only.  Our own resources (bezel,
  sticker, screen font, boot chime) load from `/hw/...`.  It is **hidden**: it
  will not appear in a listing of `/`.  Undocumented, not secret.
- `/sys` — `assets/sys`, read-only.  Ships from the minimicro-sysdisk repo on
  its own release cycle, which is why it is not merged into `/hw`.

Each disk is its own subdirectory of `assets/`, and the host mounts only those
named subdirectories — never `assets/` itself.  That keeps `main.ms`, `mm/`,
and `lib/` off every disk, so a user program cannot read the shell's own source.
Anything put directly in `assets/` is invisible to script; anything dropped in
`assets/hw/` is readable by any program, so put resources there and nothing else.

- `/usr`, `/usr2` — the user disks, writable.  `mm/DiskBrowser.ms` remembers
  what is in each slot, in `<app data dir>/disks.txt` (`usr=<host path>`), and
  puts it back at launch -- or `~/Documents/Mini Micro` in `/usr`, made on first
  run.  The host's own remembering (`prefs.txt`) is off: `assets/hostopts.txt`
  has `rememberDisks=0`, since the host could not restore an image disk at
  boot.  That file also names the app data directory (`appId`); without it we
  would share it with every other raylib-miniscript build.  The shell starts
  paused, and DiskBrowser's `ready` message is what lets boot begin, so no
  `startup.ms` runs from a disk about to be replaced.

Mounting a user disk is always the user's choice, never a program's: user code
has **no control at all** over what is mounted.  `file.enterSandbox` removes
`file.mountAppData`, `file.unmount`, `file.mountDropped` and
`file.clearDroppedFiles` (Soda, which never latches, keeps them).  Everything
that mounts on the user's behalf -- the disk slots, their menus and file
dialogs, drag and drop -- is `mm/DiskBrowser.ms`, run in the **trusted
interpreter** (see below), with its own `env.unmount`, `env.mountDropped` and
`env.clearDroppedFiles`.  `-usr <path>` and `-usr2 <path>` on the command line
are a normal way to choose disks (Linux users rely on them): the host mounts
them at boot, and DiskBrowser, finding a slot already full at launch,
remembers that disk like any other choice.

`main.ms` calls `file.enterSandbox` as its last act of setup, just after
`Shell.Make` (which adds `loadImage`/`saveImage` to the child's own `file`,
and the latch then freezes it; see `Shell.reset`).  That is a
**one-way latch** — there is no intrinsic to leave, and there must never be
one.  Before it, host paths work normally (boot needs that: the import path is
built from real directories).  After it, only mounted disks exist, and any
other path simply does not exist — no distinguishable "permission denied",
because that would let a program map the host file system by probing.

So anything that must touch a real host path has to happen **above** the
`file.enterSandbox` line in `main.ms`.  Rejections are logged to stderr as
`[fs] rejected ...`; check there first when a path mysteriously fails.

The `file` module is fully routed.  Two things differ from Mini Micro 1:
`f.position` is not assignable (MS2 has no assignment hooks) — use `f.seek pos`;
and a file handle buffers in memory, so **an unclosed handle loses its writes**.

The raylib bindings are routed too, and the ones that cannot be made safe —
`GetWorkingDirectory`, `GetApplicationDirectory`, `ChangeDirectory`,
`TakeScreenshot`, `OpenURL`, `LoadDroppedFiles`, the `Set*FileCallback` hooks —
refuse once sandboxed, returning empty rather than raising.  `import` switches
search paths at the latch (see below).  `http.post` accepts only http and https
URLs.

raylib's `LoadDroppedFiles` returns real host paths, so it is refused; the
sandboxed replacement is `file.droppedFiles` (base names and an `isDirectory`
flag, never a path) and `file.dropPosition`, which anyone may read, plus
`env.mountDropped index, "usr"` and `env.clearDroppedFiles`, which only
DiskBrowser has.  The queue
persists until the next drop or an explicit clear, so a handler must clear it or
it will act on the same drop every frame — but **only after mounting**, since
`mountDropped` names an index into that same queue and silently fails (returns
false, as if the disk were unmountable) once it has been cleared.
**Modifier keys are not readable at
drop time** (the drag comes from another application, so this window has had no
key events); position is the only context a drop carries.

### The trusted interpreter: mm/DiskBrowser.ms

`main.ms` starts `mm/DiskBrowser.ms` with `Interp.createTrusted`, before the
latch; see "A trusted interpreter" in `../raylib-miniscript/notes/SANDBOXING.md`.
It is the one VM that sees the host file system afterward, so:

- It shares **nothing** with other VMs: it talks to `main.ms` only in strings
  (`env.post`), and never sends out a host path.  The handle lives in a closure
  (`_makeDiskPump`), not in globals, so no user program can reach it.
- It calls intrinsics and its own code only -- never `lib/` (whose objects user
  programs share).  Methods on a `RawData` or `Matrix` it made itself are fine:
  every VM has its own copy of those classes (the host's `src/HostMap.h`), so
  a program that changes its `RawData` cannot reach the trusted one's.
  It cannot import, so `main.ms` compiles a private copy of `mm/Widgets.ms`
  in ahead of it (as `Widgets`); line numbers in its errors count those lines.
- It draws with raw `raylib` from `/hw` resources, and the host steps it inside
  `EndDrawing`, so it is always on top.  For trusted code only hidden mounts
  (`/hw`) resolve: `/usr` there is the *host's* `/usr`; ask `file.isMounted`.
- Its trusted `env` holds `homeDir`, `documentsDir`, `downloadsDir`,
  `desktopDir`, `volumesDir`, `appDataDir` (no environment variables),
  `mountSource(slot)`, the canonical host path a user disk came from,
  `diskActivity(slot)`, "write", "read" or "" since last asked,
  `droppedPath(index)`, a dropped file's host path (an open file dialog goes
  to a drop rather than mounting it), and `drives`, the `{path, name}` list
  the file dialog's Computer view shows (`":computer"` there, not a path).
  Windows is told apart by `version.platform` starting with "Win".
- While it is modal, other VMs see no input and `Shell.update` does nothing
  (`shell.paused`), as Mini Micro 1 blocked on its dialogs.

Messages out: `modal on`, `modal off`, `mounted <slot>`, `unmounted <slot>`.

Dev flags (read in `main.ms` before the latch): `--diskui-shot <png>` has it
save a full frame at frame 90 (a program's screenshot misses it);
`--diskui-open "<what> usr"` opens something at frame 30 -- `menu`, `folder`,
`file`, `save`, `replace` (the Replace alert), or `favedit` (favorites in edit
mode); `--quit-after <secs>`.

### Widgets: mm/Widgets.ms

The general UI pieces -- text helpers, `TextField`, `Button`, `Menu`,
`ScrollBar`, a `Dialog` frame -- shared by the code editor (`EditorUI.ms`
imports it) and `DiskBrowser.ms` (which gets its own copy; see above).  So it
must stay self-contained: raw `raylib` and intrinsics only, no imports, nothing
from `lib/`.  Clients set `UI.bounds` (the area menus and dialogs keep within),
`UI.icons.DialogUI` (MM1's sprite sheet), and per-widget style fields; text
sizes are explicit (`null` means `UI.size`).  Editor-specific UI stays in
`EditorUI.ms`.

### Import path
There are two, and the latch is the switch between them.

**Before it — boot only.**  `main.ms` sets `MS_IMPORT_PATH` to
`$MS_SCRIPT_DIR : <assets>/mm : <assets>/lib`, real host directories, which is
how the engine layer and the shell get imported at all.  The last two are
absolute paths resolved once at boot, deliberately: the host repoints
`MS_SCRIPT_DIR` at every script it runs.  Watch for shadowing: `$MS_SCRIPT_DIR`
comes first, so a file named after an engine module overrides it, and the
failure surfaces somewhere unrelated.

**After it — everything a program does.**  `import` searches `env.importPaths`,
a list of *virtual* paths, default `[".", "/usr/lib", "/sys/lib"]` (`"."` is the
virtual cwd) — Mini Micro 1's convention, and the shell seeds it in
`Shell._makeEnv`.  Nothing else is searched: `<assets>/lib` is not a disk, so a
user program cannot import the engine layer's *source*, only use the modules the
shell already seeded into its globals.  The list is live rather than frozen,
because a virtual path cannot name anything outside the mounts anyway.

Since it is read from the calling VM's `env`, a child interpreter searches its
own — and a VM whose `env` is still the host intrinsic rather than a map cannot
import at all.  That is fine for `main.ms`, which does all its importing above
the latch, and would bite anything that tried to import below it.

### The screen rect and the bezel
The window is 1024x768; the Mini Micro screen is the 960x640 area inside the
bezel image, at (32, 34).  `Display.screenLeft/screenTop/screenWidth/screenHeight`
carry that; displays size and position themselves against those, never against
`GetScreenWidth`/`GetScreenHeight`.  `_update` wraps `Display.RenderAll` in a
`BeginMode2D` camera that translates by the rect's top-left, and `mouse.update`
applies the inverse.  The bezel's insets are not symmetrical (thicker at the
bottom, for the logo), so anything that centers itself must center on the rect.

Keep the `BeginMode2D` bracket tight around `RenderAll`: `PixelDisplay._beginDraw`
and `ttFonts` call `BeginTextureMode`, which would bake the camera matrix into a
render texture.

### Display conventions (unchanged from Mini Micro)
- **Bottom-up coordinates**: row 0 / y=0 at the bottom
- **68x26 character grid**, 14px column spacing, 24px row spacing
- **Layers 7→0 rendered**, so 0 is on top
- Cell `backColor` defaults to transparent, not black

### Property setters
Mini Micro properties that react to assignment (`.mode`, `.row`, `.column`,
`.extent`, a Sound's synthesis parameters) work by assignment, via MiniScript
2 property setters (a `"x="` member) in the Soda lib.  The old stand-in
methods -- `setMode`, `setCursor`, `setExtent` -- are gone.

## Code Style
- Tabs for indentation
- Concise; minimal comments, and comments say *why*, not *what*
- Don't add emojis unless requested

## Current Status
Smaller gaps and bugs are listed in `docs/KNOWN_ISSUES.md`; add to it rather
than leaving them only in conversation.

- ✅ Host boots `assets/main.ms`; window, bezel, screen rect, camera offset
- ✅ Displays, screen font, input via the shared engine layer
- ✅ The Mini Micro shell (`assets/mm/`): `Console.ms` (line editing) and
  `Shell.ms` (the REPL) work.  The shell runs everything in a child `Interp`
  (a host class; see `../raylib-miniscript/notes/HOSTING_MS.md`) seeded from
  our globals, stepped one 30 ms slice per frame.
- ⏳ Shell: running a program (see below), autocomplete, editor, file browser
- ✅ File system: `/hw` and `/sys` mounted read-only at boot; `file.enterSandbox`
  latched at the end of `main.ms`
- ✅ File system: `/usr` and `/usr2` mountable by drag and drop (onto a slot),
  remembered in `disks.txt`; disk slots drawn by `mm/DiskBrowser.ms`
- ✅ Disk slot menu (click a slot): Unmount, and the Mount Folder / Mount Disk
  File / New Disk File dialogs (MM1's `CustomFileDialog`; New Disk File copies
  `/hw/blank.minidisk`, an empty zip, after a Replace alert if need be; a slot
  that held the replaced file takes the new one too -- `env.mountSource`)
- ✅ File dialog favorites: `+` adds the folder shown, Edit deletes and drags
  to reorder (max 6); kept in `<app data dir>/favorites.txt`, one path a line
- ✅ Disk activity lights: green to read, blue to write, for 0.1 s past the
  last access (MM1's six frames); any user disk, folder or zip
- ✅ `.png` image disks: mounted read-only (dialog or drop), decoded in
  `DiskBrowser.imageDiskData`, remembered like any other disk
- ⏳ Packaging: per-platform app bundles

## Boot and /sys/startup.ms

Mini Micro's own boot is `/sys/startup.ms`, and almost everything a user thinks
of as the shell — `load`, `run`, `save`, `source`, `clear`, `reset`, `welcome` —
is defined there, not in `mm/`.  Mini Micro 1 runs it through the REPL so those
land in globals, then runs `/usr/startup.ms` as a *program* if the disk has one
(`Shell.cs`, `Start()`).  We do the same: `interp.loadKeepingGlobals` for both,
since it is global scope either way.  The MM1 intrinsics it calls (`_run`,
`_edit`, `_fileReadLines`, `_startupChime`, `_resetEditorScrollPos`) are
shims set on the child in `Shell.reset`.

Still missing from what it reaches for:

- `version.buildDate`.
- `http.get` — the host has only `http.post`.  Needed by `loadCodeFromURL`,
  not by boot.

## Reference Files to Check
When implementing a Mini Micro feature, check the Unity version first:
`.../MiniMicro/Assets/Scripts/` — `Shell.cs`, `Console.cs`, `TextDisplay.cs`,
`ScreenFont.cs`.
