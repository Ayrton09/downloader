#include <sourcemod>
#include <sdktools>

#pragma semicolon 1
#pragma newdecls required
// Folder recursion keeps two path buffers per level; leave room for all 16.
#pragma dynamic 32768

#define PLUGIN_VERSION "1.4.0"
#define MAX_DIRECTORY_DEPTH 16
#define LINE_BUFFER_SIZE 1024
#define MAX_MODEL_COMPANIONS 8

// LoadDownloads() failures.
#define LOAD_NO_LIST -1
#define LOAD_NO_TABLE -2

// Top-level folders that hold server-side files only. A downloads.txt entry
// below any of them is rejected.
static const char g_sBlockedRoots[][] =
{
    "addons",
    "bin",
    "cfg",
    "download",
    "downloadlists",
    "logs",
    "save"
};

// Server-side or sensitive file types that are never offered to clients.
static const char g_sBlockedExtensions[][] =
{
    ".bat",
    ".cfg",
    ".db",
    ".dll",
    ".dylib",
    ".exe",
    ".inc",
    ".ini",
    ".key",
    ".log",
    ".pem",
    ".sh",
    ".smx",
    ".so",
    ".sp",
    ".sq3",
    ".sql",
    ".sqlite",
    ".sqlite3",
    ".vdf"
};

// Compressed FastDL copies, temporary files and backups left next to content.
static const char g_sJunkExtensions[][] =
{
    ".bak",
    ".bz2",
    ".orig",
    ".part",
    ".tmp",
    ".ztmp"
};

// Longer suffixes first, so ".dx90.vtx" is matched before ".vtx".
static const char g_sModelCompanions[][] =
{
    ".sw.vtx",
    ".dx80.vtx",
    ".dx90.vtx",
    ".xbox.vtx",
    ".vtx",
    ".vvd",
    ".phy",
    ".ani"
};

enum SkipReason
{
    Skip_None,
    Skip_Blocked,
    Skip_Junk
};

ConVar g_cvDebug;
ConVar g_cvReserve;
StringMap g_smProcessed;
StringMap g_smResolved;
// Lowercased "folder/file" -> file name as stored on disk, filled one folder
// at a time, so model companions are found with their real casing.
StringMap g_smFolderIndex;
StringMap g_smIndexedFolders;

int g_iDownloadsTable = INVALID_STRING_TABLE;
int g_iModelTable = INVALID_STRING_TABLE;
int g_iSoundTable = INVALID_STRING_TABLE;

bool g_bDownloadsFullReported;
bool g_bModelsFullReported;
bool g_bSoundsFullReported;

int g_iSkippedBlocked;
int g_iSkippedJunk;
int g_iSkippedFull;
int g_iErrors;

// Set when a file could not be added because the download table is out of
// room; the rest of the list is then not read.
bool g_bListCut;
int g_iCurrentLine;
int g_iCutLine;

public Plugin myinfo =
{
    name = "Downloader",
    author = "Ayrton09",
    description = "Recursive download table loader with SourceMod precache support",
    version = PLUGIN_VERSION,
    url = "https://github.com/Ayrton09/downloader"
};

public void OnPluginStart()
{
    RegAdminCmd("sm_reload_downloads", Command_ReloadDownloads, ADMFLAG_CONFIG, "Reloads downloads.txt");
    g_cvDebug = CreateConVar("sm_downloader_debug", "0", "1 = Prints every processed and skipped file to the server console.", _, true, 0.0, true, 1.0);
    g_cvReserve = CreateConVar("sm_downloader_reserve", "10", "Percent of each engine table (downloads, models, sounds) kept free for the map, the game and other plugins.", _, true, 0.0, true, 50.0);
    AutoExecConfig(true, "downloader");

    g_smProcessed = new StringMap();
    g_smResolved = new StringMap();
    g_smFolderIndex = new StringMap();
    g_smIndexedFolders = new StringMap();
}

// Runs after every plugin's OnMapStart, so their precaches are already counted
// when the free room in each table is measured, and after downloader.cfg.
public void OnConfigsExecuted()
{
    LoadDownloads();
}

public Action Command_ReloadDownloads(int client, int args)
{
    int total = LoadDownloads();
    if (total == LOAD_NO_TABLE)
    {
        ReplyToCommand(client, "[SM] Download list not reloaded: the engine has no \"downloadables\" table. See the SourceMod error log.");
        return Plugin_Handled;
    }

    if (total == LOAD_NO_LIST)
    {
        ReplyToCommand(client, "[SM] Download list not reloaded: downloads.txt is missing or could not be read. See the SourceMod error log.");
        return Plugin_Handled;
    }

    ReplyToCommand(client, "[SM] Download list reloaded. Processed files: %d. Skipped: %d blocked, %d junk, %d over engine limits. Errors: %d.",
        total, g_iSkippedBlocked, g_iSkippedJunk, g_iSkippedFull, g_iErrors);
    ReplyToCommand(client, "[SM] Players already connected keep the previous list until the next map change.");
    return Plugin_Handled;
}

// Returns the number of files added, LOAD_NO_TABLE when the engine has no
// download table, or LOAD_NO_LIST when downloads.txt cannot be read.
int LoadDownloads()
{
    g_smProcessed.Clear();
    g_smResolved.Clear();
    g_smFolderIndex.Clear();
    g_smIndexedFolders.Clear();

    g_iDownloadsTable = FindStringTable("downloadables");
    g_iModelTable = FindStringTable("modelprecache");
    g_iSoundTable = FindStringTable("soundprecache");

    g_bDownloadsFullReported = false;
    g_bModelsFullReported = false;
    g_bSoundsFullReported = false;

    g_iSkippedBlocked = 0;
    g_iSkippedJunk = 0;
    g_iSkippedFull = 0;
    g_iErrors = 0;

    g_bListCut = false;
    g_iCurrentLine = 0;
    g_iCutLine = 0;

    if (g_iDownloadsTable == INVALID_STRING_TABLE)
    {
        LogError("[Downloader] Engine table \"downloadables\" not found; nothing was loaded.");
        return LOAD_NO_TABLE;
    }

    if (g_iModelTable == INVALID_STRING_TABLE)
    {
        LogError("[Downloader] Engine table \"modelprecache\" not found; models are skipped.");
    }

    if (g_iSoundTable == INVALID_STRING_TABLE)
    {
        LogError("[Downloader] Engine table \"soundprecache\" not found; sounds under sound/ are skipped.");
    }

    char configPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, configPath, sizeof(configPath), "configs/downloader/downloads.txt");

    if (!FileExists(configPath))
    {
        LogError("[Downloader] File not found: %s", configPath);
        return LOAD_NO_LIST;
    }

    File file = OpenFile(configPath, "r");
    if (file == null)
    {
        LogError("[Downloader] Could not open: %s", configPath);
        return LOAD_NO_LIST;
    }

    char mapName[PLATFORM_MAX_PATH];
    GetCurrentMapName(mapName, sizeof(mapName));

    int total;
    int lineNumber;
    int matchedSections;
    bool sectionActive = true;
    char line[LINE_BUFFER_SIZE];
    char resolvedPath[PLATFORM_MAX_PATH];

    while (!file.EndOfFile() && file.ReadLine(line, sizeof(line)))
    {
        if (g_bListCut)
        {
            break;
        }

        lineNumber++;
        g_iCurrentLine = lineNumber;

        if (IsTruncatedLine(line, sizeof(line)))
        {
            LogError("[Downloader] Line %d is longer than %d characters, skipped.", lineNumber, sizeof(line) - 1);
            g_iErrors++;
            SkipRestOfLine(file);
            continue;
        }

        if (lineNumber == 1)
        {
            StripUTF8BOM(line, sizeof(line));
        }

        StripInlineComment(line);
        TrimString(line);

        if (IsIgnoredLine(line))
        {
            continue;
        }

        if (IsSectionHeader(line))
        {
            bool everyMap;
            sectionActive = SectionMatchesMap(line, mapName, lineNumber, everyMap);
            if (sectionActive && !everyMap)
            {
                matchedSections++;
            }
            continue;
        }

        // A "[" line without its closing "]" would otherwise be read as a path
        // and leave the previous section in effect for the lines below it.
        if (line[0] == '[')
        {
            LogError("[Downloader] Line %d: map section without a closing \"]\"; its entries are skipped until the next section: %s", lineNumber, line);
            g_iErrors++;
            sectionActive = false;
            continue;
        }

        if (!sectionActive)
        {
            continue;
        }

        NormalizeDownloadPath(line, sizeof(line));

        if (strlen(line) >= PLATFORM_MAX_PATH)
        {
            LogError("[Downloader] Line %d: path longer than %d characters, skipped.", lineNumber, PLATFORM_MAX_PATH - 1);
            g_iErrors++;
            continue;
        }

        if (!IsValidRelativePath(line))
        {
            LogError("[Downloader] Line %d: invalid path: %s", lineNumber, line);
            g_iErrors++;
            continue;
        }

        if (HasHiddenSegment(line))
        {
            LogError("[Downloader] Line %d: hidden file or folder, not offered to clients: %s", lineNumber, line);
            g_iSkippedJunk++;
            continue;
        }

        if (IsBlockedRoot(line))
        {
            LogError("[Downloader] Line %d: server-side folder, not offered to clients: %s", lineNumber, line);
            g_iSkippedBlocked++;
            continue;
        }

        if (!ResolvePathCasing(line, resolvedPath, sizeof(resolvedPath)))
        {
            LogError("[Downloader] Line %d: path does not exist: %s", lineNumber, line);
            g_iErrors++;
            continue;
        }

        if (!StrEqual(line, resolvedPath))
        {
            LogMessage("[Downloader] Corrected path casing: %s -> %s", line, resolvedPath);
        }

        if (DirExists(resolvedPath))
        {
            total += ProcessDirectory(resolvedPath, 1);
        }
        else if (FileExists(resolvedPath))
        {
            total += ValidateAndProcessFile(resolvedPath, lineNumber);
        }
        else
        {
            LogError("[Downloader] Line %d: resolved path is not a file or directory: %s", lineNumber, resolvedPath);
            g_iErrors++;
        }
    }

    delete file;

    // Nothing else fits once the download table is out of room, so the rest of
    // the list and of the folder being walked is neither processed nor counted.
    // A list whose last file takes the last free slot is not cut.
    if (g_bListCut)
    {
        LogError("[Downloader] The download table ran out of room while processing line %d; files after that point were not processed or counted.", g_iCutLine);
        g_iErrors++;
    }

    LogMessage("[Downloader] Map %s: %d map sections matched. Processed files: %d. Skipped: %d blocked, %d junk, %d over engine limits. Errors: %d.",
        mapName, matchedSections, total, g_iSkippedBlocked, g_iSkippedJunk, g_iSkippedFull, g_iErrors);

    if ((g_iSkippedBlocked > 0 || g_iSkippedJunk > 0) && !g_cvDebug.BoolValue)
    {
        LogMessage("[Downloader] Set sm_downloader_debug 1 to list every skipped file.");
    }

    return total;
}

int ProcessDirectory(const char[] dir, int depth)
{
    if (depth > MAX_DIRECTORY_DEPTH)
    {
        LogError("[Downloader] Maximum depth of %d directories reached, not descending into: %s", MAX_DIRECTORY_DEPTH, dir);
        g_iErrors++;
        return 0;
    }

    DirectoryListing listing = OpenDirectory(dir);
    if (listing == null)
    {
        LogError("[Downloader] Could not open directory: %s", dir);
        g_iErrors++;
        return 0;
    }

    int total;
    FileType type;
    char entry[PLATFORM_MAX_PATH];
    char fullPath[PLATFORM_MAX_PATH];

    while (listing.GetNext(entry, sizeof(entry), type))
    {
        if (StrEqual(entry, ".") || StrEqual(entry, ".."))
        {
            continue;
        }

        if (g_bListCut)
        {
            break;
        }

        if (!BuildChildPath(dir, entry, fullPath, sizeof(fullPath)))
        {
            LogError("[Downloader] Path longer than %d characters, skipped: %s/%s", sizeof(fullPath) - 1, dir, entry);
            g_iErrors++;
            continue;
        }

        if (type == FileType_Directory)
        {
            // Hidden folders (.git, .svn, ...) hold tool data, not game content.
            if (entry[0] == '.')
            {
                g_iSkippedJunk++;
                if (g_cvDebug.BoolValue)
                {
                    PrintToServer("[Downloader] Skipping hidden folder: %s", fullPath);
                }
                continue;
            }

            total += ProcessDirectory(fullPath, depth + 1);
        }
        else if (type == FileType_File)
        {
            total += ValidateAndProcessFile(fullPath, 0);
        }
    }

    delete listing;
    return total;
}

// lineNumber is the downloads.txt line that lists the file, or 0 when the
// file was found while walking a listed directory.
int ValidateAndProcessFile(const char[] path, int lineNumber)
{
    if (g_smProcessed.ContainsKey(path))
    {
        return 0;
    }

    SkipReason reason = GetSkipReason(path);
    if (reason != Skip_None)
    {
        ReportSkipped(path, reason, lineNumber);
        return 0;
    }

    // Companions of a model in the same folder are added together with the
    // .mdl, so the model and its files are either all added or all skipped.
    if (lineNumber == 0 && IsCompanionOfExistingModel(path))
    {
        return 0;
    }

    if (!FileExists(path))
    {
        LogError("[Downloader] File not found: %s", path);
        g_iErrors++;
        return 0;
    }

    // A file that would need a new download slot when none is left ends the
    // load; this is the first file that does not fit, not just a full table.
    if (IsDownloadTableExhausted() && NeedsTableSlot(g_iDownloadsTable, path))
    {
        if (!g_bListCut)
        {
            g_bListCut = true;
            g_iCutLine = g_iCurrentLine;
        }
        return 0;
    }

    if (HasExtension(path, ".mdl"))
    {
        return ProcessModel(path);
    }

    if (HasExtension(path, ".mp3") || HasExtension(path, ".wav"))
    {
        return ProcessSound(path);
    }

    return AddDownload(path) ? 1 : 0;
}

int ProcessModel(const char[] path)
{
    if (NeedsTableSlot(g_iModelTable, path) && GetTableRoom(g_iModelTable) < 1)
    {
        ReportTableFull("modelprecache", g_iModelTable, g_bModelsFullReported, path);
        return 0;
    }

    // Companions are looked up once, with their casing on disk, and the same
    // list is used to check room and to add them.
    char companions[MAX_MODEL_COMPANIONS][PLATFORM_MAX_PATH];
    int companionCount = FindModelCompanions(path, companions);
    if (companionCount < 0)
    {
        // Without the folder listing the companions cannot be checked, and a
        // model sent without its .vvd/.vtx files is broken for clients.
        LogError("[Downloader] Model skipped, its companion files could not be checked: %s", path);
        g_iErrors++;
        return 0;
    }

    int needed = NeedsTableSlot(g_iDownloadsTable, path) ? 1 : 0;
    for (int i = 0; i < companionCount; i++)
    {
        if (!g_smProcessed.ContainsKey(companions[i]) && NeedsTableSlot(g_iDownloadsTable, companions[i]))
        {
            needed++;
        }
    }

    if (needed > GetTableRoom(g_iDownloadsTable))
    {
        ReportTableFull("downloadables", g_iDownloadsTable, g_bDownloadsFullReported, path);
        return 0;
    }

    if (!AddDownload(path))
    {
        return 0;
    }

    if (PrecacheModel(path, true) == 0)
    {
        LogError("[Downloader] The engine did not precache model: %s", path);
        g_iErrors++;
    }

    int total = 1;
    for (int i = 0; i < companionCount; i++)
    {
        if (AddDownload(companions[i]))
        {
            total++;
        }
    }

    return total;
}

int ProcessSound(const char[] path)
{
    char soundPath[PLATFORM_MAX_PATH];
    if (!GetSoundPath(path, soundPath, sizeof(soundPath)))
    {
        return AddDownload(path) ? 1 : 0;
    }

    if (NeedsTableSlot(g_iSoundTable, soundPath) && GetTableRoom(g_iSoundTable) < 1)
    {
        ReportTableFull("soundprecache", g_iSoundTable, g_bSoundsFullReported, path);
        return 0;
    }

    if (!AddDownload(path))
    {
        return 0;
    }

    if (!PrecacheSound(soundPath, true))
    {
        LogError("[Downloader] The engine did not precache sound: %s", path);
        g_iErrors++;
    }

    return 1;
}

bool AddDownload(const char[] path)
{
    if (g_smProcessed.ContainsKey(path))
    {
        return false;
    }

    if (NeedsTableSlot(g_iDownloadsTable, path) && GetTableRoom(g_iDownloadsTable) < 1)
    {
        ReportTableFull("downloadables", g_iDownloadsTable, g_bDownloadsFullReported, path);
        return false;
    }

    g_smProcessed.SetValue(path, true);

    if (g_cvDebug.BoolValue)
    {
        PrintToServer("[Downloader] Adding download: %s", path);
    }

    AddFileToDownloadsTable(path);
    return true;
}

// Fills companions with the model's existing companion files, spelled as on
// disk ("Hat.DX90.VTX" is found for "Hat.mdl"). Returns how many were found,
// or -1 when the model's folder cannot be listed.
int FindModelCompanions(const char[] modelPath, char companions[MAX_MODEL_COMPANIONS][PLATFORM_MAX_PATH])
{
    char folder[PLATFORM_MAX_PATH];
    char baseName[PLATFORM_MAX_PATH];
    char name[PLATFORM_MAX_PATH];

    SplitFolderAndName(modelPath, folder, sizeof(folder), baseName, sizeof(baseName));

    if (!IndexFolder(folder))
    {
        return -1;
    }

    int dot = FindCharInString(baseName, '.', true);
    if (dot == -1)
    {
        return 0;
    }
    baseName[dot] = '\0';

    int count;
    for (int i = 0; i < sizeof(g_sModelCompanions) && count < MAX_MODEL_COMPANIONS; i++)
    {
        if (strlen(baseName) + strlen(g_sModelCompanions[i]) >= sizeof(name))
        {
            continue;
        }

        FormatEx(name, sizeof(name), "%s%s", baseName, g_sModelCompanions[i]);
        if (FindFileInFolder(folder, name, companions[count], sizeof(companions[])))
        {
            count++;
        }
    }

    return count;
}

bool IsCompanionOfExistingModel(const char[] path)
{
    char folder[PLATFORM_MAX_PATH];
    char name[PLATFORM_MAX_PATH];
    char modelPath[PLATFORM_MAX_PATH];

    SplitFolderAndName(path, folder, sizeof(folder), name, sizeof(name));

    for (int i = 0; i < sizeof(g_sModelCompanions); i++)
    {
        int baseLength = strlen(name) - strlen(g_sModelCompanions[i]);
        if (baseLength <= 0 || !StrEqual(name[baseLength], g_sModelCompanions[i], false))
        {
            continue;
        }

        name[baseLength] = '\0';
        StrCat(name, sizeof(name), ".mdl");
        return FindFileInFolder(folder, name, modelPath, sizeof(modelPath));
    }

    return false;
}

void SplitFolderAndName(const char[] path, char[] folder, int folderLength, char[] name, int nameLength)
{
    int slash = FindCharInString(path, '/', true);
    if (slash == -1)
    {
        folder[0] = '\0';
        strcopy(name, nameLength, path);
        return;
    }

    strcopy(folder, folderLength, path);
    if (slash < folderLength)
    {
        folder[slash] = '\0';
    }
    strcopy(name, nameLength, path[slash + 1]);
}

// Finds a file in folder by name and writes its path with the casing on disk.
// A file named exactly as asked wins; otherwise the match ignores case. The
// folder part of the key is kept as is, so on Linux "Pack" and "pack" stay
// separate folders. Each folder is listed once per load.
bool FindFileInFolder(const char[] folder, const char[] name, char[] path, int maxlen)
{
    if (!IndexFolder(folder))
    {
        return false;
    }

    char key[PLATFORM_MAX_PATH * 2];
    char diskName[PLATFORM_MAX_PATH];

    BuildIndexKey(key, sizeof(key), "e", folder, name);
    if (!g_smFolderIndex.GetString(key, diskName, sizeof(diskName)))
    {
        BuildIndexKey(key, sizeof(key), "i", folder, name);
        if (!g_smFolderIndex.GetString(key, diskName, sizeof(diskName)))
        {
            return false;
        }
    }

    return BuildChildPath(folder, diskName, path, maxlen);
}

// kind "e" keys the exact file name, kind "i" its lowercase form.
void BuildIndexKey(char[] key, int maxlen, const char[] kind, const char[] folder, const char[] name)
{
    char lowerName[PLATFORM_MAX_PATH];
    strcopy(lowerName, sizeof(lowerName), name);
    if (kind[0] == 'i')
    {
        LowercaseString(lowerName);
    }

    FormatEx(key, maxlen, "%s|%s/%s", kind, folder, lowerName);
}

// Returns false when the folder cannot be listed. The result is kept for the
// rest of the load, so a failing folder is reported once, not once per model.
bool IndexFolder(const char[] folder)
{
    bool indexed;
    if (g_smIndexedFolders.GetValue(folder, indexed))
    {
        return indexed;
    }

    DirectoryListing listing = OpenDirectory(folder[0] == '\0' ? "." : folder);
    g_smIndexedFolders.SetValue(folder, listing != null);

    if (listing == null)
    {
        LogError("[Downloader] Could not open directory to look up model files: %s", folder[0] == '\0' ? "." : folder);
        g_iErrors++;
        return false;
    }

    FileType type;
    char entry[PLATFORM_MAX_PATH];
    char key[PLATFORM_MAX_PATH * 2];

    while (listing.GetNext(entry, sizeof(entry), type))
    {
        if (type != FileType_File)
        {
            continue;
        }

        BuildIndexKey(key, sizeof(key), "e", folder, entry);
        g_smFolderIndex.SetString(key, entry);

        // When two files differ only in case, the first one listed answers
        // case-insensitive lookups; an exact name is found by its "e" key.
        BuildIndexKey(key, sizeof(key), "i", folder, entry);
        if (!g_smFolderIndex.ContainsKey(key))
        {
            g_smFolderIndex.SetString(key, entry);
        }
    }

    delete listing;
    return true;
}

void LowercaseString(char[] text)
{
    for (int i = 0; text[i] != '\0'; i++)
    {
        text[i] = CharToLower(text[i]);
    }
}

bool GetSoundPath(const char[] path, char[] soundPath, int maxlen)
{
    if (!StartsWith(path, "sound/", false))
    {
        LogError("[Downloader] Sound not precached; it must be under sound/: %s", path);
        return false;
    }

    strcopy(soundPath, maxlen, path[6]);

    if (soundPath[0] == '\0')
    {
        LogError("[Downloader] Empty sound path: %s", path);
        return false;
    }

    return true;
}

// A missing table has no room, so files that need it are skipped instead of
// being added without a capacity check.
bool NeedsTableSlot(int table, const char[] value)
{
    return table == INVALID_STRING_TABLE || FindStringIndex(table, value) == INVALID_STRING_INDEX;
}

int GetTableRoom(int table)
{
    if (table == INVALID_STRING_TABLE)
    {
        return 0;
    }

    int room = GetStringTableMaxStrings(table) - GetTableReserve(table) - GetStringTableNumStrings(table);
    return room > 0 ? room : 0;
}

bool IsDownloadTableExhausted()
{
    return GetTableRoom(g_iDownloadsTable) < 1;
}

int GetTableReserve(int table)
{
    return GetStringTableMaxStrings(table) * g_cvReserve.IntValue / 100;
}

void ReportTableFull(const char[] name, int table, bool &reported, const char[] path)
{
    g_iSkippedFull++;

    if (reported)
    {
        return;
    }

    reported = true;

    if (table == INVALID_STRING_TABLE)
    {
        LogError("[Downloader] Engine table \"%s\" is not available. %s and every further file that needs it were skipped.", name, path);
        return;
    }

    LogError("[Downloader] Engine table \"%s\" reached its limit (%d of %d entries used, %d kept free by sm_downloader_reserve). %s and every further file that needs it were skipped. Narrow downloads.txt.",
        name, GetStringTableNumStrings(table), GetStringTableMaxStrings(table), GetTableReserve(table), path);
}

SkipReason GetSkipReason(const char[] path)
{
    int slash = FindCharInString(path, '/', true);
    int nameStart = slash + 1;

    if (path[nameStart] == '.')
    {
        return Skip_Junk;
    }

    if (StrEqual(path[nameStart], "Thumbs.db", false) || StrEqual(path[nameStart], "desktop.ini", false))
    {
        return Skip_Junk;
    }

    for (int i = 0; i < sizeof(g_sJunkExtensions); i++)
    {
        if (HasExtension(path, g_sJunkExtensions[i]))
        {
            return Skip_Junk;
        }
    }

    for (int i = 0; i < sizeof(g_sBlockedExtensions); i++)
    {
        if (HasExtension(path, g_sBlockedExtensions[i]))
        {
            return Skip_Blocked;
        }
    }

    return Skip_None;
}

void ReportSkipped(const char[] path, SkipReason reason, int lineNumber)
{
    if (reason == Skip_Blocked)
    {
        g_iSkippedBlocked++;
    }
    else
    {
        g_iSkippedJunk++;
    }

    if (lineNumber > 0)
    {
        LogError("[Downloader] Line %d: %s, not offered to clients: %s",
            lineNumber, reason == Skip_Blocked ? "server-side file type" : "not a client file", path);
    }
    else if (g_cvDebug.BoolValue)
    {
        PrintToServer("[Downloader] Skipping %s file: %s", reason == Skip_Blocked ? "blocked" : "junk", path);
    }
}

// True when any part of the path starts with a dot (".git", ".hidden.vmt").
// "." and ".." segments are rejected earlier as invalid paths.
bool HasHiddenSegment(const char[] path)
{
    if (path[0] == '.')
    {
        return true;
    }

    return StrContains(path, "/.") != -1;
}

bool IsBlockedRoot(const char[] path)
{
    char root[PLATFORM_MAX_PATH];
    strcopy(root, sizeof(root), path);

    int slash = FindCharInString(root, '/');
    if (slash != -1)
    {
        root[slash] = '\0';
    }

    for (int i = 0; i < sizeof(g_sBlockedRoots); i++)
    {
        if (StrEqual(root, g_sBlockedRoots[i], false))
        {
            return true;
        }
    }

    return false;
}

// Map name without the workshop folder and id, e.g. "trade_minecraft".
void GetCurrentMapName(char[] mapName, int maxlen)
{
    char currentMap[PLATFORM_MAX_PATH];
    GetCurrentMap(currentMap, sizeof(currentMap));

    if (!GetMapDisplayName(currentMap, mapName, maxlen))
    {
        strcopy(mapName, maxlen, currentMap);
    }
}

bool IsSectionHeader(const char[] line)
{
    int length = strlen(line);
    return length >= 2 && line[0] == '[' && line[length - 1] == ']';
}

// "[*]" matches every map. "[trade_, jb_]" matches maps whose name starts
// with any of the listed prefixes; a full map name is a prefix of itself.
// There is no limit on the number of prefixes in one section.
bool SectionMatchesMap(const char[] header, const char[] mapName, int lineNumber, bool &everyMap)
{
    char inner[LINE_BUFFER_SIZE];
    strcopy(inner, sizeof(inner), header[1]);
    inner[strlen(inner) - 1] = '\0';
    TrimString(inner);

    everyMap = StrEqual(inner, "*");
    if (everyMap)
    {
        return true;
    }

    char prefix[LINE_BUFFER_SIZE];
    int position;
    int next;
    int valid;

    do
    {
        next = SplitString(inner[position], ",", prefix, sizeof(prefix));
        if (next == -1)
        {
            strcopy(prefix, sizeof(prefix), inner[position]);
        }
        else
        {
            position += next;
        }

        TrimString(prefix);
        if (prefix[0] != '\0')
        {
            valid++;
            if (StartsWith(mapName, prefix, false))
            {
                return true;
            }
        }
    }
    while (next != -1);

    if (valid == 0)
    {
        LogError("[Downloader] Line %d: empty map section, its entries are skipped: %s", lineNumber, header);
        g_iErrors++;
    }

    return false;
}

bool IsIgnoredLine(const char[] line)
{
    return line[0] == '\0'
        || line[0] == '#'
        || line[0] == ';'
        || (line[0] == '/' && line[1] == '/');
}

// "path // note" keeps "path". A "//" with no whitespace before it is part of
// the path and is normalized to a single slash later.
void StripInlineComment(char[] line)
{
    if (line[0] == '\0')
    {
        return;
    }

    for (int i = 1; line[i] != '\0'; i++)
    {
        if (line[i] == '/' && line[i + 1] == '/' && (line[i - 1] == ' ' || line[i - 1] == '\t'))
        {
            line[i] = '\0';
            return;
        }
    }
}

bool IsValidRelativePath(const char[] path)
{
    return path[0] != '\0'
        && path[0] != '/'
        && path[0] != '\\'
        && FindCharInString(path, ':') == -1
        && !HasInvalidSegment(path);
}

// Rejects "." and ".." segments and segments ending in a dot or a space,
// which Windows would silently resolve to a different name.
bool HasInvalidSegment(const char[] path)
{
    int start;
    int i;

    for (i = 0; path[i] != '\0'; i++)
    {
        if (path[i] != '/')
        {
            continue;
        }

        if (IsInvalidSegment(path, start, i))
        {
            return true;
        }

        start = i + 1;
    }

    return IsInvalidSegment(path, start, i);
}

bool IsInvalidSegment(const char[] path, int start, int end)
{
    if (end <= start)
    {
        return true;
    }

    char last = path[end - 1];
    return last == '.' || last == ' ';
}

void NormalizeDownloadPath(char[] path, int maxlen)
{
    ReplaceString(path, maxlen, "\\", "/", false);

    while (ReplaceString(path, maxlen, "//", "/", false) > 0)
    {
    }

    while (ReplaceString(path, maxlen, "/./", "/", false) > 0)
    {
    }

    if (path[0] == '.' && path[1] == '/')
    {
        strcopy(path, maxlen, path[2]);
    }

    int length = strlen(path);
    while (length > 1)
    {
        if (path[length - 1] == '/')
        {
            path[--length] = '\0';
            continue;
        }

        if (path[length - 1] == '.' && path[length - 2] == '/')
        {
            length -= 2;
            path[length] = '\0';
            continue;
        }

        break;
    }
}

bool IsTruncatedLine(const char[] line, int maxlen)
{
    return strlen(line) == maxlen - 1 && StrContains(line, "\n") == -1;
}

void SkipRestOfLine(File file)
{
    char chunk[LINE_BUFFER_SIZE];

    while (!file.EndOfFile() && file.ReadLine(chunk, sizeof(chunk)))
    {
        if (StrContains(chunk, "\n") != -1)
        {
            return;
        }
    }
}

void StripUTF8BOM(char[] line, int maxlen)
{
    if ((line[0] & 0xFF) == 0xEF && (line[1] & 0xFF) == 0xBB && (line[2] & 0xFF) == 0xBF)
    {
        strcopy(line, maxlen, line[3]);
    }
}

bool ResolvePathCasing(const char[] path, char[] resolvedPath, int maxlen)
{
    char remaining[PLATFORM_MAX_PATH];
    char segment[PLATFORM_MAX_PATH];
    char current[PLATFORM_MAX_PATH];
    char parent[PLATFORM_MAX_PATH];

    strcopy(remaining, sizeof(remaining), path);
    parent[0] = '\0';

    int split;
    while ((split = SplitString(remaining, "/", segment, sizeof(segment))) != -1)
    {
        if (segment[0] == '\0' || !ResolvePathSegment(parent, segment, current, sizeof(current)))
        {
            return false;
        }

        strcopy(parent, sizeof(parent), current);
        strcopy(remaining, sizeof(remaining), remaining[split]);
    }

    if (remaining[0] == '\0' || !ResolvePathSegment(parent, remaining, current, sizeof(current)))
    {
        return false;
    }

    strcopy(resolvedPath, maxlen, current);
    return true;
}

bool ResolvePathSegment(const char[] parent, const char[] segment, char[] resolvedPath, int maxlen)
{
    char exactPath[PLATFORM_MAX_PATH];
    if (!BuildChildPath(parent, segment, exactPath, sizeof(exactPath)))
    {
        return false;
    }

    if (g_smResolved.GetString(exactPath, resolvedPath, maxlen))
    {
        return resolvedPath[0] != '\0';
    }

    char match[PLATFORM_MAX_PATH];
    if (!FindDirectoryEntry(parent, segment, match, sizeof(match)))
    {
        if (!FileExists(exactPath) && !DirExists(exactPath))
        {
            g_smResolved.SetString(exactPath, "");
            return false;
        }

        strcopy(match, sizeof(match), segment);
    }

    if (!BuildChildPath(parent, match, resolvedPath, maxlen))
    {
        return false;
    }

    g_smResolved.SetString(exactPath, resolvedPath);
    return true;
}

bool FindDirectoryEntry(const char[] parent, const char[] segment, char[] match, int maxlen)
{
    char openPath[PLATFORM_MAX_PATH];
    if (parent[0] == '\0')
    {
        strcopy(openPath, sizeof(openPath), ".");
    }
    else
    {
        strcopy(openPath, sizeof(openPath), parent);
    }

    DirectoryListing listing = OpenDirectory(openPath);
    if (listing == null)
    {
        return false;
    }

    bool found;
    FileType type;
    char entry[PLATFORM_MAX_PATH];

    while (listing.GetNext(entry, sizeof(entry), type))
    {
        if (StrEqual(entry, ".") || StrEqual(entry, ".."))
        {
            continue;
        }

        if (StrEqual(entry, segment))
        {
            strcopy(match, maxlen, entry);
            found = true;
            break;
        }

        if (!found && StrEqual(entry, segment, false))
        {
            strcopy(match, maxlen, entry);
            found = true;
        }
    }

    delete listing;
    return found;
}

// Returns false, leaving path untouched, when "parent/child" does not fit in
// maxlen; a cut path could name a different file.
bool BuildChildPath(const char[] parent, const char[] child, char[] path, int maxlen)
{
    int length = strlen(child);
    if (parent[0] != '\0')
    {
        length += strlen(parent) + 1;
    }

    if (length >= maxlen)
    {
        return false;
    }

    if (parent[0] == '\0')
    {
        strcopy(path, maxlen, child);
    }
    else
    {
        FormatEx(path, maxlen, "%s/%s", parent, child);
    }

    return true;
}

bool HasExtension(const char[] path, const char[] extension)
{
    int dot = FindCharInString(path, '.', true);
    if (dot == -1)
    {
        return false;
    }

    return StrEqual(path[dot], extension, false);
}

bool StartsWith(const char[] text, const char[] prefix, bool caseSensitive = true)
{
    int length = strlen(prefix);
    return strncmp(text, prefix, length, caseSensitive) == 0;
}
