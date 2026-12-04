# Known Issues

Things that are missing or wrong in Mini Micro 2, and not yet scheduled.

## Disks

- **Removable drives on headless Linux.**  The drive list shows what is
  mounted under `/media`, `/run/media` or `/mnt`, which a desktop's
  automounter (udisks) takes care of.  A system without one -- such as a
  Raspberry Pi-based Mini Micro, where a USB drive is the only writable
  storage -- needs its image to automount (udisks2, or a udev rule), or the
  host to do it.
- **The Computer favorite moved.**  It used to be `volumesDir` (`/Volumes`,
  `/`); it is now the drive list.  An existing `favorites.txt` keeps the old
  path as a plain folder favorite.
- **A stray `null` folder in the app data folder.**  An empty folder named
  `null` appeared in `~/Library/Application Support/Mini Micro/` during
  development.  It is harmless, but its cause was never found; if the app made
  it, something is passing a null path.

## Shell and commands

- **IMPORTANT: a slow expression at the prompt loses its echo.**  A bare
  `findFile` prints nothing, though `x = findFile` gets the path.  The shell
  runs a line with `interp.replLine line, 0.05`, then finishes it with
  `runUntilDone` slices (`Shell.ms`).  Only `REPL` captures the implicit
  result, and it captures on a time-limit break too, getting null; the later
  slices never capture.  So anything that runs past 50 ms -- a dialog, a
  `wait` -- echoes nothing.  The fix: defer the capture until the line's run
  actually ends (in MiniScript 2's `Interpreter.REPL`, or in the host's
  `Interp`); see the note in `../raylib-miniscript/notes/HOSTING_MS.md`.
- **A bare `import` echoes the whole module.**  The host's `import` now
  returns the module map (as MS2 does, so `m = import("foo")` works), and the
  REPL echoes the return value of a bare call.  MM1's `import` returned null.
  Either the host suppresses the value when `import` is a statement, or the
  REPL skips echoing one.
- **`http` methods.**  The host has only `http.post`; `http.get` and the rest
  are still to come.

## Code

- **Stand-ins for Unity's built-in sprites.**  MM1 used Unity's `UISprite`
  (fileID 10905, a 9-sliced rounded box) and `Checkmark` (10901) in places;
  they are not files in the MM1 project, so we draw substitutes.  Either
  export them from Unity or draw lookalikes as PNGs in `/hw`.  Where:
  - checkboxes (Auto-Save, the find results list): `Widgets.drawCheckbox`
    draws a hard-edged square and a two-line tick;
  - the toolbar's help tag (`UISprite` tinted yellow), drawn as a rounded rect.

## Packaging

- We need to work out how to package up Mini Micro so it looks like a single,
simple executable with a proper app icon, on all three platforms.
  - Mac: an app bundle, which will need to be code-signed.  The payload goes
    in `Contents/Resources/assets`, with a symlink `Contents/MacOS/assets ->
    ../Resources/assets` so the host finds it beside the executable; tried
    with an ad-hoc signature, which signs, passes `codesign --verify
    --strict`, and boots.  Copy the assets with no extended attributes
    (`xattr -cr`), or codesign refuses ("resource fork, Finder information,
    or similar detritus").
  - Windows: a folder, zipped (and later an installer if wanted):
    `Mini Micro.exe` with `assets/` beside it, which the host already finds
    (`exeDir/assets/main.ms`).  `assets/` can't live inside the .exe, so
    "single executable" here means one obvious thing to double-click; mark
    `assets` hidden in the zip if the clutter bothers us.
    - Icon: an `.ico` embedded as a resource.  Since the host binary is
      generic, patch it after building with `rcedit` (or `llvm-rc` + relink
      in a Mini Micro-specific build), also setting version info/product
      name.  The window icon at runtime is separate: `SetWindowIcon`.
    - Link as a GUI-subsystem app (`-mwindows`/`WIN32_EXECUTABLE`), or a
      console window opens beside ours.  Then stderr goes nowhere, so the
      `[fs]` diagnostics want a log file in the app data dir.
    - The zig `windows-gnu` build seems to need no DLLs (none in the build
      dir); confirm on a clean Windows machine.
    - Signing: unsigned works, but SmartScreen warns "unknown publisher"
      until the download builds reputation.  An Authenticode cert (or
      Azure Trusted Signing, cheaper) makes that go away; optional at first.
    - Installer, if any: Inno Setup is the simple choice -- Start menu
      shortcut, uninstaller, per-user install with no admin prompt.
  - Linux: an AppImage -- one executable file, which is as close as Linux
    gets to "a single, simple executable" and runs on most distros.  It is
    a squashfs of an AppDir: `AppRun` (or the binary), `assets/`, a
    `.desktop` file, and a PNG icon; `appimagetool` builds it.
    - The host finds `assets/` beside the executable, which inside the
      mounted AppImage is right; the AppImage itself is read-only, which
      suits `/hw` and `/sys`.  App data goes to `~/.local/share`-style
      paths, untouched by any of this.
    - Dependencies: the binary links glibc (pinned by the sysroot's
      `LINUX_GLIBC`, so build against an old one), libcurl, X11 and GL.
      Bundle libcurl in the AppDir (or link it statically); leave X11, GL
      and glibc to the system, as everyone does.
    - Wayland-only systems: raylib's GLFW is X11 here, so it runs through
      XWayland; fine for now.
    - Icon: the AppImage shows none in a file manager until integrated
      (AppImageLauncher, or our own "install" that writes a `.desktop` file
      into `~/.local/share/applications`).  Also keep a plain `.tar.gz`
      of the same AppDir for people who dislike AppImages; Flatpak/Snap
      only if someone asks, as their sandboxes fight our disk mounting.
    - x86_64 only for now; arm64 (e.g. Raspberry Pi) in the future.
