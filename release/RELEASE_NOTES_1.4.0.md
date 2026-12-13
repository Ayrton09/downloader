# Downloader 1.4.0

Hardening release for SourceMod-supported Source engine game servers.

## Install

Extract `downloader-1.4.0.zip` into the game folder. Keep your existing `downloads.txt`.

## Included Files

```text
addons/sourcemod/plugins/downloader.smx
addons/sourcemod/scripting/downloader.sp
addons/sourcemod/configs/downloader/downloads.txt
```

## Fixed

- Model companion files are found with their casing on disk, so `Hat.DX90.VTX` or `HAT.VVD` are added with `Hat.mdl` on Linux too. A file named exactly as expected wins over one that differs only in case. A model whose folder cannot be listed is skipped and logged instead of being added without its companions.
- Hidden folders (`.git`, `.svn`, ...) inside listed folders are skipped, and `downloads.txt` paths that name or go through a hidden file or folder are rejected.
- Models and sounds the engine did not precache are logged.
- Paths that do not fit in 255 characters are skipped and logged instead of cut.
- Files that need an engine table the game does not have are skipped instead of added without a capacity check.
- `sm_reload_downloads` reports when `downloads.txt` is missing or unreadable, or when the engine has no download table, instead of a successful reload with 0 files.
- A map section line without a closing `]` skips the entries below it, instead of leaving them in the previous section.
- Map sections accept any number of prefixes (the limit was 16).

## Changed

- The load summary and the reload reply count errors: invalid or missing paths, unreadable folders (also when looking up model files), folders past the depth limit, malformed sections and precache failures.
- Reading the list and walking folders stops once the download table has no room left, and the error log names the line where that happened. A list whose last file takes the last free slot is not reported as cut.
- Each model folder is listed once per load instead of checking every companion file twice.

## Notes

- Built against SourceMod 1.12.0-git7265; also builds on SourceMod 1.13.
