# Changelog

## 1.4.0

- Found model companion files with their casing on disk, so `Hat.DX90.VTX` or `HAT.VVD` are added with `Hat.mdl` on Linux too, and each model folder is listed once per load instead of checking every companion twice. A file named exactly as expected wins over one that differs only in case, and folders that differ only in case stay separate. A model whose folder cannot be listed is skipped and logged instead of being added without its companions.
- Skipped hidden folders (`.git`, `.svn`, ...) inside listed folders, and rejected `downloads.txt` paths that name or go through a hidden file or folder.
- Logged models and sounds the engine did not precache.
- Skipped and logged paths that do not fit in 255 characters instead of cutting them.
- Skipped files that need an engine table the game does not have, instead of adding them without a capacity check.
- Reported in `sm_reload_downloads` when `downloads.txt` is missing or unreadable, or when the engine has no download table, instead of a successful reload with 0 files.
- Skipped the entries below a map section line without a closing `]`, which previously stayed in the previous section.
- Removed the limit of 16 prefixes per map section.
- Counted errors (invalid or missing paths, unreadable folders (also when looking up model files), folders past the depth limit, malformed sections, precache failures) in the load summary and the reload reply.
- Stopped reading the list and walking folders once the download table has no room left, and logged the line where that happened. A list whose last file takes the last free slot is not reported as cut.

## 1.3.0

- Added map sections to `downloads.txt`: entries below a line like `[trade_]` load only on maps whose name starts with one of the listed prefixes, and `[*]` goes back to every map.
- Logged the current map and the number of matched map sections with each load.

## 1.2.0

- Checked the download, model precache and sound precache tables before adding a file. A full table now skips the remaining files and logs it, instead of stopping the server with `Host_Error: PrecacheModel overflow` or failing silently.
- Added `sm_downloader_reserve` (default 10) to keep a percent of each table free for the map, the game and other plugins.
- Loaded `downloads.txt` in `OnConfigsExecuted`, after other plugins' `OnMapStart` precaches and after `downloader.cfg` is executed.
- Added a model only when the download table has room for the model and all of its companions.
- Rejected server-side folders (`addons`, `bin`, `cfg`, `download`, `downloadlists`, `logs`, `save`) in `downloads.txt`.
- Never offered server-side file types: configs, databases, plugins, binaries and keys.
- Skipped hidden files, `Thumbs.db`, `desktop.ini`, `.bz2` copies, temporary files and backups found in listed folders.
- Precached `.MDL`, `.MP3` and `.WAV` files regardless of extension casing.
- Added `.ani` to the model companion files.
- Added model companions in a listed folder together with their `.mdl`.
- Accepted file names containing `..`, such as `skin..v2.vmt`. Only `.` and `..` path segments are rejected, as well as segments ending in a dot or a space.
- Supported comments after a path, starting with whitespace and `//`.
- Accepted paths of up to 255 characters on the last line of the file.
- Reported rejected lines with their line number, and the processed and skipped file counts after each load.
- Set read-only permissions and pinned action versions in the compile workflow.

## 1.1.0

- Rejected paths that resolve to the game folder root, which previously added every server file to the download table.
- Limited directory recursion to 16 levels to stop symlink loops.
- Fixed path casing resolution being skipped on case-insensitive filesystems.
- Accepted trailing slashes, duplicate slashes and `.` segments in `downloads.txt` instead of reporting them as missing paths.
- Cached resolved path segments so repeated directory lookups are done once per load.
- Made the `sound/` prefix check case-insensitive so precaching still runs on corrected casing.
- Skipped and reported lines longer than the path buffer instead of processing the remainder as a separate entry.
- Ignored a UTF-8 byte order mark at the start of `downloads.txt`.
- Added `AutoExecConfig` so ConVars persist in `cfg/sourcemod/downloader.cfg`.
- Reported in `sm_reload_downloads` that connected players keep their previous list.

## 1.0.0

- Initial public release.
- Added recursive file and directory processing.
- Added downloads table registration.
- Added model precache support.
- Added automatic model companion file registration.
- Added sound precache support for files under `sound/`.
- Added path normalization for backslashes.
- Added support for paths with spaces.
- Added disk-based path casing resolution.
- Added reload admin command and debug ConVar.
