# Known Issues

Things that are missing or wrong in Mini Micro 2, and not yet scheduled.

## Disks

- **Image disks.**  Mini Micro 1 can mount a `.png` with a disk embedded in
  it.  Mini Micro 2 cannot yet: decoding one needs host help, since the
  trusted interpreter may not call methods on `RawData`.
- **The drive list is untested on Windows and Linux.**  The file dialog's
  "Computer" view lists `env.drives`; only macOS has been tried.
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

- **`env.shell` is ignored.**  Mini Micro 1 runs the program it names
  whenever another program ends (or exits), until the shell program itself
  exits (`Shell.cs`, `LaunchShellProgram`).  We seed `env.shell` but never
  read it.
- **`http` methods.**  The host has only `http.post`; `http.get` and the rest
  are still to come.

## Code

- **The code editor's find panel has its own scroll bar.**  It could use the
  shared `ScrollBar` in `mm/Widgets.ms` instead.
