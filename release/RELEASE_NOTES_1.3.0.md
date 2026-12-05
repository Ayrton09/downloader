# Downloader 1.3.0

Map-specific downloads for SourceMod-supported Source engine game servers.

## Install

Extract `downloader-1.3.0.zip` into the game folder. Keep your existing `downloads.txt`; files without sections behave as before.

## Included Files

```text
addons/sourcemod/plugins/downloader.smx
addons/sourcemod/scripting/downloader.sp
addons/sourcemod/configs/downloader/downloads.txt
```

## Changes

- Map sections in `downloads.txt`: entries below a line like `[trade_]` load only on maps whose name starts with one of the listed prefixes. Several prefixes go in one section (`[jb_, ba_jail_]`), a full map name works too, and `[*]` goes back to every map.
- Workshop maps are matched by their display name.
- Each load logs the current map and the number of matched map sections.

## Example

```text
// Every map
models/hl1/kleiner

[trade_]
models/pets/zombie

[*]
sound/extra
```

## Notes

- Built against SourceMod 1.12.0-git7260.
