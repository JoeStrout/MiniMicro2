# Known Issues

Things that are missing or wrong in Mini Micro 2, and not yet scheduled.

## Disks

- **Image disks.**  Mini Micro 1 can mount a `.png` with a disk embedded in
  it.  Mini Micro 2 cannot yet: decoding one needs host help, since the
  trusted interpreter may not call methods on `RawData`.
- **No drive list on Windows.**  On Windows, Mini Micro 1's "Computer"
  favorite in the file dialog lists the drives.  Ours has nothing there yet;
  it needs a small host function, and testing on Windows.
- **A stray `null` folder in the app data folder.**  An empty folder named
  `null` appeared in `~/Library/Application Support/Mini Micro/` during
  development.  It is harmless, but its cause was never found; if the app made
  it, something is passing a null path.

## Shell and commands

- **`env.shell` is ignored.**  Mini Micro 1 runs the program it names
  whenever another program ends (or exits), until the shell program itself
  exits (`Shell.cs`, `LaunchShellProgram`).  We seed `env.shell` but never
  read it.
- **`http` methods.**  The host has only `http.post`; `http.get` and the rest
  are still to come.

## Code

- **The code editor's find panel has its own scroll bar.**  It could use the
  shared `ScrollBar` in `mm/Widgets.ms` instead.
