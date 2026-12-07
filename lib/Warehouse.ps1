# PoE1 CN data pipeline - long term data warehouse (append-only JSONL + SQLite + CSV).
# Owner: warehouse-dev. ASCII only. Must stay compatible with Windows PowerShell 5.1
# and PowerShell 7 (no ??, no ?., no ternary, no PS7-only cmdlets/parameters).
# Contract: _bdanalysis/poe1_cn/docs/CONTRACT.md v3 section 17.
# Requires lib/Util.ps1 to be dot-sourced first. Does NOT require lib/Store.ps1.
#
# Layout (CONTRACT 17):
#   data/warehouse/snapshots.jsonl    one row per snapshot
#   data/warehouse/characters.jsonl   one row per snapshot (character series)
#   data/warehouse/items.jsonl        one row per item instance per snapshot
#                                     (x,y from normalized; w,h from the raw response)
#   data/warehouse/events.jsonl       one row per history event (appeared/disappeared/moved)
#   data/warehouse/poe1cn.db          SQLite mirror (tools/warehouse_db.py import)
#   data/warehouse/poe1cn.db.state.json  importer state (JSONL byte offset + line count)
#   data/exports/*.csv                Excel friendly UTF-8 CSV export
#   data/snapshots/<id>/raw.zip       compressed raw responses (old snapshots)
#
# JSONL tables are append-only and independent from the snapshot retention window:
# Remove-Poe1CnOldSnapshots may delete snapshot dirs, warehouse rows are kept.
# Idempotency: rows are written in this order items -> characters -> events -> snapshots,
# so the snapshots row is the commit marker for a snapshotId. A re-run repairs a
# partially written snapshot instead of duplicating rows (each table checks its
# snapshotId set before appending).
#
# Public functions:
#   Update-Poe1CnWarehouse -Root -SnapshotDir
#   Build-Poe1CnWarehouseDb -Root [-PythonExe python] [-Rebuild]
#   Export-Poe1CnTables -Root [-OutDir data/exports] [-Format csv]
#   Get-Poe1CnWarehouseStatus -Root
#   Compress-Poe1CnOldSnapshots -Root -KeepRecent <n> [-DryRun]
#
# Entry point integration (CONTRACT 20, owned by Lead):
#   - add "Warehouse" to the optional lib dot-source list in PoE1CN.ps1;
#   - fetch: after Add-Poe1CnHistory/Add-Poe1CnIndexEntry call
#       Update-Poe1CnWarehouse -Root $Root -SnapshotDir $SnapshotDir
#     then (config.warehouse.autoBuildDb) Build-Poe1CnWarehouseDb -Root $Root
#     and (config.warehouse.autoExportCsv) Export-Poe1CnTables -Root $Root;
#   - verb "warehouse": Update(-SnapshotDir "all" when the table is empty) ->
#       Build [-Rebuild] -> Export if asked -> Get-Poe1CnWarehouseStatus;
#   - verb "compress": Compress-Poe1CnOldSnapshots -KeepRecent
#       (Get-Poe1CnProp (Get-CnConfig ...) "snapshotRetention.compressAfter" default 30).
#   - One-time backfill of snapshots created before this module existed:
#       Update-Poe1CnWarehouse -Root $Root -SnapshotDir "all"
#   - Recreate items rows with grid placement (x,y,w,h; schema 2): delete
#       data/warehouse/items.jsonl, then run "warehouse -UpdateAll -RebuildDb"
#     (UpdateAll re-appends the items rows of every snapshot; RebuildDb drops the
#     SQLite mirror and importer state so it is imported from the new JSONL).

$script:Poe1CnWarehouseLibDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($script:Poe1CnWarehouseLibDir)) {
    try {
        $script:Poe1CnWarehouseLibDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    } catch {
        $script:Poe1CnWarehouseLibDir = (Get-Location).Path
    }
}
if ([string]::IsNullOrEmpty($script:Poe1CnWarehouseLibDir)) {
    $script:Poe1CnWarehouseLibDir = (Get-Location).Path
}

$script:Poe1CnWarehouseTables = @("snapshots", "characters", "items", "events")
$script:Poe1CnWarehouseSnapshotFields = @(
    "snapshotId", "time", "ok", "characterName", "level", "league", "equipment",
    "inventory", "treeJewels", "stashTabs", "stashItems", "passiveNodes", "gold"
)
$script:Poe1CnWarehouseCharacterFields = @(
    "snapshotId", "time", "characterName", "level", "className", "league", "gold",
    "equipmentKeysJson"
)
$script:Poe1CnWarehouseItemFields = @(
    "snapshotId", "time", "itemKey", "locationKind", "slot", "inventoryId",
    "tabIndex", "tabName", "rarity", "typeLine", "name", "ilvl", "corrupted",
    "links", "stackSize", "modsTextJson", "x", "y", "w", "h"
)
$script:Poe1CnWarehouseEventFields = @(
    "snapshotId", "time", "event", "itemKey", "typeLine", "rarity", "ilvl",
    "fromJson", "toJson", "delta"
)

# ---------------------------------------------------------------------------
# Path + small conversion helpers
# ---------------------------------------------------------------------------

function Get-Poe1CnWarehouseDir {
    <#
    .SYNOPSIS
        Absolute path of data/warehouse under a pipeline root (no directory creation).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    return (Join-Poe1CnPath -Root $Root -Relative "data/warehouse")
}

function Get-Poe1CnWarehouseFilePath {
    <#
    .SYNOPSIS
        Absolute path of one warehouse JSONL file (<name>.jsonl) under data/warehouse.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    return (Join-Poe1CnPath -Root (Get-Poe1CnWarehouseDir -Root $Root) -Relative ($Name + ".jsonl"))
}

function ConvertTo-Poe1CnWarehouseText {
    <#
    .SYNOPSIS
        Null tolerant string conversion used when building JSONL rows.
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) {
        if ($Value) { return "true" }
        return "false"
    }
    return [string]$Value
}

function ConvertTo-Poe1CnWarehouseNullableInt {
    <#
    .SYNOPSIS
        Convert a JSON value to int, or $null when absent/unparsable.
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $null }
    try {
        return [int]$Value
    } catch {
        return $null
    }
}

function ConvertTo-Poe1CnWarehouseNullableBool {
    <#
    .SYNOPSIS
        Convert a JSON value to bool, or $null when absent/unparsable.
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return $null }
    try {
        return [bool]$Value
    } catch {
        return $null
    }
}

function ConvertTo-Poe1CnWarehouseBoolValue {
    <#
    .SYNOPSIS
        Convert a JSON value to bool with a default for missing/null values.
    #>
    [CmdletBinding()]
    param(
        $Value,
        [bool]$Default = $false
    )
    $converted = ConvertTo-Poe1CnWarehouseNullableBool -Value $Value
    if ($null -eq $converted) { return $Default }
    return $converted
}

function ConvertTo-Poe1CnWarehouseCompactJson {
    <#
    .SYNOPSIS
        Compact JSON text of any object ($null -> "null"). Used for *Json columns.
    #>
    [CmdletBinding()]
    param($Data)
    if ($null -eq $Data) { return "null" }
    return (ConvertTo-Poe1CnJsonText -Data $Data -Compress)
}

function Get-Poe1CnWarehouseRowValue {
    <#
    .SYNOPSIS
        Tolerant field access on a parsed JSONL row object.
    #>
    [CmdletBinding()]
    param(
        $Row,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($null -eq $Row) { return $null }
    return (Get-Poe1CnProp -Object $Row -Path $Name)
}

function Get-Poe1CnWarehouseRawItemList {
    <#
    .SYNOPSIS
        Parsed "items" array of one raw response file, cached per raw path.
    .DESCRIPTION
        Used to enrich warehouse item rows with the raw grid size (w/h), which the
        normalized items.json does not carry. Returns $null when the raw file is
        missing (for example an old snapshot whose raw dir was packed into raw.zip)
        or unreadable, so the caller stores NULL coordinates instead of failing.
    .OUTPUTS
        object[] or $null
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [Parameter(Mandatory = $true)][string]$RawPath,
        [Parameter(Mandatory = $true)][hashtable]$Cache
    )
    if ($Cache.ContainsKey($RawPath)) { return $Cache[$RawPath] }
    $list = $null
    try {
        $path = Join-Poe1CnPath -Root $SnapshotDir -Relative $RawPath
        if ([IO.File]::Exists($path)) {
            $document = Read-Poe1CnJson -Path $path
            $itemsValue = Get-Poe1CnProp -Object $document -Path "items"
            if ($null -ne $itemsValue) { $list = @($itemsValue) }
        }
    } catch {
        $list = $null
    }
    $Cache[$RawPath] = $list
    if ($null -eq $list) { return $null }
    return ,$list
}

# ---------------------------------------------------------------------------
# JSONL readers / counters
# ---------------------------------------------------------------------------

function Get-Poe1CnWarehouseFileLineCount {
    <#
    .SYNOPSIS
        Count non-empty lines of a UTF-8 text file with bounded memory (1 MB chunks).
    .DESCRIPTION
        JSONL tables grow for years (items.jsonl can reach hundreds of MB), so this
        uses chunked latin1 decoding + regex counting instead of ReadLines.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not [IO.File]::Exists($Path)) { return 0 }
    $count = 0
    $stream = $null
    try {
        $latin1 = [System.Text.Encoding]::GetEncoding(28591)
        $newlinePattern = [regex]"\n"
        $stream = [IO.File]::OpenRead($Path)
        $buffer = New-Object byte[] 1048576
        $lastByte = -1
        while ($true) {
            $read = $stream.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $text = $latin1.GetString($buffer, 0, $read)
            $count = $count + $newlinePattern.Matches($text).Count
            $lastByte = [int]$buffer[$read - 1]
        }
        # A trailing line without a newline still counts (defensive; writers add one).
        if ($lastByte -ge 0 -and $lastByte -ne 10) { $count = $count + 1 }
    } catch {
        return 0
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
    return $count
}

function Test-Poe1CnWarehouseJsonlSnapshotPresent {
    <#
    .SYNOPSIS
        $true when a JSONL table already contains rows for snapshotId.
    .DESCRIPTION
        Binary chunked search for the line prefix {"snapshotId":"<id>" (rows are always
        written with snapshotId as the first property). Avoids parsing the whole table,
        so incremental updates stay fast as items.jsonl grows to hundreds of MB.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$SnapshotId
    )
    if (-not [IO.File]::Exists($Path)) { return $false }
    if ($SnapshotId.Length -eq 0) { return $false }
    # Fall back to a slow but exact scan when the id contains JSON-escaped characters.
    if ($SnapshotId.IndexOf([char]34) -ge 0 -or $SnapshotId.IndexOf([char]92) -ge 0) {
        foreach ($line in [IO.File]::ReadLines($Path, [System.Text.Encoding]::UTF8)) {
            $trimmed = $line.Trim()
            if ($trimmed.Length -eq 0) { continue }
            if ($trimmed.StartsWith('{"snapshotId":"', [StringComparison]::Ordinal)) {
                if ([string]::Equals((Get-Poe1CnWarehouseSnapshotIdFromLine -Line $trimmed), $SnapshotId, [StringComparison]::Ordinal)) {
                    return $true
                }
            }
        }
        return $false
    }
    $needle = '{"snapshotId":"' + $SnapshotId + '"'
    $needleLength = $needle.Length
    $carry = ""
    $stream = $null
    try {
        $latin1 = [System.Text.Encoding]::GetEncoding(28591)
        $stream = [IO.File]::OpenRead($Path)
        $buffer = New-Object byte[] 1048576
        while ($true) {
            $read = $stream.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $text = $carry + $latin1.GetString($buffer, 0, $read)
            if ($text.IndexOf($needle, [StringComparison]::Ordinal) -ge 0) { return $true }
            if ($text.Length -ge ($needleLength - 1)) {
                $carry = $text.Substring($text.Length - ($needleLength - 1))
            } else {
                $carry = $text
            }
        }
    } catch {
        return $false
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
    return $false
}

function Repair-Poe1CnWarehouseJsonlTail {
    <#
    .SYNOPSIS
        Truncate an unterminated trailing JSONL line (e.g. after a crash mid-append).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not [IO.File]::Exists($Path)) { return }
    $length = [long](Get-Item -LiteralPath $Path).Length
    if ($length -le 0) { return }
    $stream = $null
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read)
        [void]$stream.Seek(-1, [IO.SeekOrigin]::End)
        $last = $stream.ReadByte()
        if ($last -eq 10) { return }
        # Walk backwards to the last newline byte; drop everything after it.
        $chunkSize = 65536
        $position = $length
        $cut = -1
        while ($position -gt 0 -and $cut -lt 0) {
            $readSize = [int][Math]::Min([long]$chunkSize, $position)
            $position = $position - $readSize
            [void]$stream.Seek($position, [IO.SeekOrigin]::Begin)
            $buffer = New-Object byte[] $readSize
            $read = $stream.Read($buffer, 0, $readSize)
            for ($i = $read - 1; $i -ge 0; $i--) {
                if ($buffer[$i] -eq 10) {
                    $cut = $position + $i + 1
                    break
                }
            }
        }
        if ($cut -lt 0) { $cut = 0 }
        $stream.SetLength($cut)
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] truncated incomplete JSONL tail in " + [IO.Path]::GetFileName($Path)) -Level Warn
    } catch {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] cannot repair JSONL tail in " + [IO.Path]::GetFileName($Path)) -Level Warn
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

function Get-Poe1CnWarehouseSnapshotIdFromLine {
    <#
    .SYNOPSIS
        Fast snapshotId extraction from one JSONL line (rows are written with
        snapshotId as the first JSON property; falls back to a full JSON parse).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Line
    )
    if ($Line -match '^\{"snapshotId":"((?:[^"\\]|\\.)*)"') {
        return $Matches[1]
    }
    try {
        $row = ConvertFrom-Poe1CnJsonText -Text $Line
        $id = Get-Poe1CnProp -Object $row -Path "snapshotId"
        if ($null -ne $id) { return [string]$id }
    } catch {
        return ""
    }
    return ""
}

function Get-Poe1CnWarehouseSnapshotIdSet {
    <#
    .SYNOPSIS
        Set (hashtable) of snapshotIds present in a JSONL file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $set = @{}
    if (-not [IO.File]::Exists($Path)) { return $set }
    try {
        foreach ($line in [IO.File]::ReadLines($Path, [System.Text.Encoding]::UTF8)) {
            $trimmed = $line.Trim()
            if ($trimmed.Length -eq 0) { continue }
            $id = Get-Poe1CnWarehouseSnapshotIdFromLine -Line $trimmed
            if ($id.Length -gt 0) { $set[$id] = $true }
        }
    } catch {
        # an unreadable table simply means "nothing known as imported yet"
    }
    return $set
}

function Read-Poe1CnWarehouseJsonlRows {
    <#
    .SYNOPSIS
        Read a JSONL file as parsed objects. Malformed lines are skipped and logged.
    .PARAMETER SnapshotId
        Optional snapshotId filter (fast prefix match first).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$SnapshotId = "",
        [int]$Limit = 0
    )
    $rows = New-Object System.Collections.ArrayList
    if (-not [IO.File]::Exists($Path)) { return @() }
    $filter = $SnapshotId.Trim().Length -gt 0
    try {
        foreach ($line in [IO.File]::ReadLines($Path, [System.Text.Encoding]::UTF8)) {
            $trimmed = $line.Trim()
            if ($trimmed.Length -eq 0) { continue }
            if ($filter) {
                $id = Get-Poe1CnWarehouseSnapshotIdFromLine -Line $trimmed
                if (-not [string]::Equals($id, $SnapshotId, [StringComparison]::Ordinal)) { continue }
            }
            try {
                [void]$rows.Add((ConvertFrom-Poe1CnJsonText -Text $trimmed))
            } catch {
                Write-Poe1CnLog -Root $Root -Message ("[warehouse] skip malformed JSONL line in " + [IO.Path]::GetFileName($Path)) -Level Warn -NoConsole
            }
            if ($Limit -gt 0 -and $rows.Count -ge $Limit) { break }
        }
    } catch {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] read failed: " + [IO.Path]::GetFileName($Path)) -Level Warn -NoConsole
    }
    return @($rows)
}

function Get-Poe1CnWarehouseCharacterHistoryIndex {
    <#
    .SYNOPSIS
        snapshotId -> parsed character history line (data/history/character.jsonl).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $map = @{}
    $path = Join-Poe1CnPath -Root $Root -Relative "data/history/character.jsonl"
    $rows = @(Read-Poe1CnWarehouseJsonlRows -Root $Root -Path $path)
    foreach ($row in $rows) {
        if ($null -eq $row) { continue }
        $id = [string](Get-Poe1CnWarehouseRowValue -Row $row -Name "snapshotId")
        if ($id.Length -eq 0) { continue }
        $map[$id] = $row
    }
    return $map
}

function Get-Poe1CnWarehouseIndexOkMap {
    <#
    .SYNOPSIS
        snapshotId -> ok flag from data/index.json (when present).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $map = @{}
    $path = Join-Poe1CnPath -Root $Root -Relative "data/index.json"
    $index = $null
    try {
        $index = Read-Poe1CnJson -Path $path
    } catch {
        $index = $null
    }
    if ($null -eq $index) { return $map }
    $snapshots = Get-Poe1CnProp -Object $index -Path "snapshots"
    if ($null -eq $snapshots) { return $map }
    foreach ($entry in @($snapshots)) {
        if ($null -eq $entry) { continue }
        $id = [string](Get-Poe1CnProp -Object $entry -Path "snapshotId")
        if ($id.Length -eq 0) { continue }
        $map[$id] = ConvertTo-Poe1CnWarehouseBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $true
    }
    return $map
}

# ---------------------------------------------------------------------------
# Snapshot dir resolution
# ---------------------------------------------------------------------------

function Resolve-Poe1CnWarehouseSnapshotDirs {
    <#
    .SYNOPSIS
        Expand -SnapshotDir into a list of absolute snapshot directories.
    .DESCRIPTION
        A value of "all" (case insensitive) means: every data/snapshots/<id>/normalized
        directory, oldest first. A relative path is resolved against -Root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $result = New-Object System.Collections.ArrayList
    $trimmed = $SnapshotDir.Trim()
    $leaf = [IO.Path]::GetFileName($trimmed.TrimEnd("\", "/"))
    if ([string]::Equals($leaf, "all", [StringComparison]::OrdinalIgnoreCase)) {
        $base = Join-Poe1CnPath -Root $Root -Relative "data/snapshots"
        if (-not [IO.Directory]::Exists($base)) { return @() }
        $dirs = @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue | Sort-Object { $_.Name })
        foreach ($dir in $dirs) {
            if ([IO.Directory]::Exists((Join-Path -Path $dir.FullName -ChildPath "normalized"))) {
                [void]$result.Add($dir.FullName)
            }
        }
        return @($result)
    }
    $path = $trimmed
    if (-not [IO.Path]::IsPathRooted($path)) {
        $path = Join-Poe1CnPath -Root $Root -Relative $path
    }
    [void]$result.Add($path)
    return @($result)
}

# ---------------------------------------------------------------------------
# Update-Poe1CnWarehouse
# ---------------------------------------------------------------------------

function Add-Poe1CnWarehouseSnapshotRows {
    <#
    .SYNOPSIS
        Append the four JSONL tables for one snapshot dir (idempotent per table, the
        snapshots row is appended last and acts as the commit marker).
    .OUTPUTS
        @{ AppendedItems; AppendedEvents }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [Parameter(Mandatory = $true)][string]$WarehouseDir,
        [Parameter(Mandatory = $true)]$CharacterHistory,
        [Parameter(Mandatory = $true)]$IndexOk
    )
    $out = @{ AppendedItems = 0; AppendedEvents = 0 }
    if (-not [IO.Directory]::Exists($SnapshotDir)) {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] snapshot dir missing: " + $SnapshotDir) -Level Warn
        return $out
    }
    $summaryPath = Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/summary.json"
    $itemsPath = Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/items.json"
    $summary = $null
    $itemsDoc = $null
    try {
        $summary = Read-Poe1CnJson -Path $summaryPath
    } catch {
        $summary = $null
    }
    try {
        $itemsDoc = Read-Poe1CnJson -Path $itemsPath
    } catch {
        $itemsDoc = $null
    }
    if ($null -eq $summary -and $null -eq $itemsDoc) {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] no normalized data in: " + $SnapshotDir) -Level Warn
        return $out
    }

    # ---- identity / metadata -------------------------------------------
    $snapshotId = ""
    if ($null -ne $summary) {
        $snapshotId = [string](Get-Poe1CnProp -Object $summary -Path "snapshotId")
    }
    if ($snapshotId.Length -eq 0) {
        $snapshotId = [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
    }
    if ($snapshotId.Length -eq 0) {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] snapshotId unknown for: " + $SnapshotDir) -Level Warn
        return $out
    }
    $snapshotTablePath = Join-Path -Path $WarehouseDir -ChildPath "snapshots.jsonl"
    if (Test-Poe1CnWarehouseJsonlSnapshotPresent -Path $snapshotTablePath -SnapshotId $snapshotId) {
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $snapshotId + " already imported; skip") -NoConsole
        return $out
    }
    $time = ""
    if ($null -ne $summary) {
        $time = [string](Get-Poe1CnProp -Object $summary -Path "generatedAt")
    }
    if ($time.Length -eq 0) { $time = Get-Poe1CnNowIso }
    $counts = $null
    $character = $null
    $inventory = $null
    if ($null -ne $summary) {
        $counts = Get-Poe1CnProp -Object $summary -Path "counts"
        $character = Get-Poe1CnProp -Object $summary -Path "character"
        $inventory = Get-Poe1CnProp -Object $summary -Path "inventory"
    }
    $characterName = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $character -Path "name")
    $level = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $character -Path "level")
    $className = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $character -Path "class")
    $league = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $character -Path "league")
    $gold = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $inventory -Path "gold")
    $ok = $true
    if ($IndexOk.ContainsKey($snapshotId)) {
        $ok = [bool]$IndexOk[$snapshotId]
    } else {
        $manifestPath = Join-Poe1CnPath -Root $SnapshotDir -Relative "raw/manifest.json"
        if ([IO.File]::Exists($manifestPath)) {
            try {
                $manifest = Read-Poe1CnJson -Path $manifestPath
                $ok = ConvertTo-Poe1CnWarehouseBoolValue -Value (Get-Poe1CnProp -Object $manifest -Path "ok") -Default $true
            } catch {
                $ok = $true
            }
        }
    }

    # ---- items (append before the snapshot marker row) ------------------
    $itemsTablePath = Join-Path -Path $WarehouseDir -ChildPath "items.jsonl"
    if (-not (Test-Poe1CnWarehouseJsonlSnapshotPresent -Path $itemsTablePath -SnapshotId $snapshotId)) {
        $items = @()
        if ($null -ne $itemsDoc) {
            $itemsValue = Get-Poe1CnProp -Object $itemsDoc -Path "items"
            if ($null -ne $itemsValue) { $items = @($itemsValue) }
        }
        if ($items.Count -gt 0) {
            $builder = New-Object System.Text.StringBuilder
            # Hot loop: direct property access + bare ConvertTo-Json calls (no helper
            # function calls) keeps one 986 item snapshot around 1.2s on PS 5.1.
            # Raw item arrays are loaded once per rawPath (raw/items.json,
            # raw/stash_tab_<n>.json, raw/passives.json) and cached, because w/h only
            # exist in the raw response; missing raw -> NULL coordinates.
            $rawItemCache = @{}
            foreach ($item in $items) {
                if ($null -eq $item) { continue }
                $slotValue = $null
                if ($null -ne $item.slot) { $slotValue = [string]$item.slot }
                $tabIndexValue = $null
                if ($null -ne $item.tabIndex) { $tabIndexValue = [int]$item.tabIndex }
                $tabNameValue = $null
                if ($null -ne $item.tabName) { $tabNameValue = [string]$item.tabName }
                $nameValue = $null
                if ($null -ne $item.name) { $nameValue = [string]$item.name }
                $ilvlValue = $null
                if ($null -ne $item.ilvl) { $ilvlValue = [int]$item.ilvl }
                $corruptedValue = $null
                if ($null -ne $item.corrupted) { $corruptedValue = [bool]$item.corrupted }
                $linksValue = $null
                if ($null -ne $item.links) { $linksValue = [int]$item.links }
                $stackSizeValue = $null
                if ($null -ne $item.stackSize) { $stackSizeValue = [int]$item.stackSize }
                $modsTextJson = "[]"
                if ($null -ne $item.modsText) {
                    $modsTextJson = ConvertTo-Json -InputObject @($item.modsText) -Depth 100 -Compress
                }
                # Grid placement: x/y come from the normalized item, w/h from the raw item.
                $xValue = $null
                if ($null -ne $item.x) { $xValue = [int]$item.x }
                $yValue = $null
                if ($null -ne $item.y) { $yValue = [int]$item.y }
                $wValue = $null
                $hValue = $null
                if ($null -ne $item.rawPath -and $null -ne $item.rawIndex) {
                    $rawPathValue = [string]$item.rawPath
                    if ($rawPathValue.Length -gt 0) {
                        $rawItems = Get-Poe1CnWarehouseRawItemList -SnapshotDir $SnapshotDir -RawPath $rawPathValue -Cache $rawItemCache
                        if ($null -ne $rawItems) {
                            $rawIndexValue = [int]$item.rawIndex
                            if ($rawIndexValue -ge 0 -and $rawIndexValue -lt $rawItems.Count) {
                                $rawItem = $rawItems[$rawIndexValue]
                                if ($null -ne $rawItem) {
                                    if ($null -ne $rawItem.w) { $wValue = [int]$rawItem.w }
                                    if ($null -ne $rawItem.h) { $hValue = [int]$rawItem.h }
                                }
                            }
                        }
                    }
                }
                $row = [ordered]@{}
                $row["snapshotId"] = $snapshotId
                $row["time"] = $time
                $row["itemKey"] = [string]$item.itemKey
                $row["locationKind"] = [string]$item.locationKind
                $row["slot"] = $slotValue
                $row["inventoryId"] = [string]$item.inventoryId
                $row["tabIndex"] = $tabIndexValue
                $row["tabName"] = $tabNameValue
                $row["rarity"] = [string]$item.rarity
                $row["typeLine"] = [string]$item.typeLine
                $row["name"] = $nameValue
                $row["ilvl"] = $ilvlValue
                $row["corrupted"] = $corruptedValue
                $row["links"] = $linksValue
                $row["stackSize"] = $stackSizeValue
                $row["modsTextJson"] = $modsTextJson
                $row["x"] = $xValue
                $row["y"] = $yValue
                $row["w"] = $wValue
                $row["h"] = $hValue
                [void]$builder.Append((ConvertTo-Json -InputObject $row -Depth 100 -Compress))
                [void]$builder.Append([Environment]::NewLine)
                $out.AppendedItems = $out.AppendedItems + 1
            }
            if ($builder.Length -gt 0) {
                [void](Add-Poe1CnWarehouseTableText -Root $Root -WarehouseDir $WarehouseDir -Name "items" -Text $builder.ToString())
            }
        }
    }

    # ---- characters -----------------------------------------------------
    $charactersTablePath = Join-Path -Path $WarehouseDir -ChildPath "characters.jsonl"
    if (-not (Test-Poe1CnWarehouseJsonlSnapshotPresent -Path $charactersTablePath -SnapshotId $snapshotId)) {
        $historyRow = $null
        if ($CharacterHistory.ContainsKey($snapshotId)) { $historyRow = $CharacterHistory[$snapshotId] }
        $rowTime = $time
        $rowName = $characterName
        $rowLevel = $level
        $rowClass = $className
        $rowLeague = $league
        $equipmentKeys = $null
        if ($null -ne $historyRow) {
            $historyTime = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $historyRow -Path "time")
            if ($null -ne $historyTime -and $historyTime.Length -gt 0) { $rowTime = $historyTime }
            $historyName = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $historyRow -Path "characterName")
            if ($null -ne $historyName) { $rowName = $historyName }
            $historyLevel = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $historyRow -Path "level")
            if ($null -ne $historyLevel) { $rowLevel = $historyLevel }
            $historyClass = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $historyRow -Path "className")
            if ($null -ne $historyClass) { $rowClass = $historyClass }
            $historyLeague = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $historyRow -Path "league")
            if ($null -ne $historyLeague) { $rowLeague = $historyLeague }
            $equipmentKeys = Get-Poe1CnProp -Object $historyRow -Path "equipmentKeys"
        }
        if ($null -eq $equipmentKeys -and $null -ne $summary) {
            $equipmentSummary = Get-Poe1CnProp -Object $summary -Path "equipment"
            if ($null -ne $equipmentSummary) {
                $map = [ordered]@{}
                foreach ($entry in @($equipmentSummary)) {
                    if ($null -eq $entry) { continue }
                    $slot = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $entry -Path "slot")
                    $itemKey = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $entry -Path "itemKey")
                    if ($null -eq $slot -or $slot.Length -eq 0) { continue }
                    if ($null -eq $itemKey -or $itemKey.Length -eq 0) { continue }
                    if (-not $map.Contains($slot)) { $map[$slot] = $itemKey }
                }
                $equipmentKeys = $map
            }
        }
        $equipmentKeysJson = $null
        if ($null -ne $equipmentKeys) {
            $equipmentKeysJson = ConvertTo-Poe1CnWarehouseCompactJson -Data $equipmentKeys
        }
        $row = [ordered]@{}
        $row["snapshotId"] = $snapshotId
        $row["time"] = $rowTime
        $row["characterName"] = $rowName
        $row["level"] = $rowLevel
        $row["className"] = $rowClass
        $row["league"] = $rowLeague
        $row["gold"] = $gold
        $row["equipmentKeysJson"] = $equipmentKeysJson
        $line = (ConvertTo-Poe1CnWarehouseCompactJson -Data $row) + [Environment]::NewLine
        [void](Add-Poe1CnWarehouseTableText -Root $Root -WarehouseDir $WarehouseDir -Name "characters" -Text $line)
    }

    # ---- events (from data/history/items.jsonl, target snapshot only) ----
    $eventsTablePath = Join-Path -Path $WarehouseDir -ChildPath "events.jsonl"
    if (-not (Test-Poe1CnWarehouseJsonlSnapshotPresent -Path $eventsTablePath -SnapshotId $snapshotId)) {
        $eventsPath = Join-Poe1CnPath -Root $Root -Relative "data/history/items.jsonl"
        $eventRows = @(Read-Poe1CnWarehouseJsonlRows -Root $Root -Path $eventsPath -SnapshotId $snapshotId)
        if ($eventRows.Count -gt 0) {
            $builder = New-Object System.Text.StringBuilder
            foreach ($event in $eventRows) {
                if ($null -eq $event) { continue }
                $fromValue = Get-Poe1CnProp -Object $event -Path "from"
                $toValue = Get-Poe1CnProp -Object $event -Path "to"
                $fromJson = $null
                $toJson = $null
                if ($null -ne $fromValue) { $fromJson = ConvertTo-Poe1CnWarehouseCompactJson -Data $fromValue }
                if ($null -ne $toValue) { $toJson = ConvertTo-Poe1CnWarehouseCompactJson -Data $toValue }
                $row = [ordered]@{}
                $row["snapshotId"] = $snapshotId
                $row["time"] = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $event -Path "time")
                $row["event"] = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $event -Path "event")
                $row["itemKey"] = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $event -Path "itemKey")
                $row["typeLine"] = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $event -Path "typeLine")
                $row["rarity"] = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $event -Path "rarity")
                $row["ilvl"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $event -Path "ilvl")
                $row["fromJson"] = $fromJson
                $row["toJson"] = $toJson
                $row["delta"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $event -Path "delta")
                [void]$builder.Append((ConvertTo-Poe1CnWarehouseCompactJson -Data $row))
                [void]$builder.Append([Environment]::NewLine)
                $out.AppendedEvents = $out.AppendedEvents + 1
            }
            if ($builder.Length -gt 0) {
                [void](Add-Poe1CnWarehouseTableText -Root $Root -WarehouseDir $WarehouseDir -Name "events" -Text $builder.ToString())
            }
        }
    }

    # ---- snapshot row (commit marker, appended last) --------------------
    if (-not (Test-Poe1CnWarehouseJsonlSnapshotPresent -Path $snapshotTablePath -SnapshotId $snapshotId)) {
        $row = [ordered]@{}
        $row["snapshotId"] = $snapshotId
        $row["time"] = $time
        $row["ok"] = $ok
        $row["characterName"] = $characterName
        $row["level"] = $level
        $row["league"] = $league
        $row["equipment"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "equipment")
        $row["inventory"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "inventory")
        $row["treeJewels"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "treeJewels")
        $row["stashTabs"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "stashTabs")
        $row["stashItems"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "stashItems")
        $row["passiveNodes"] = ConvertTo-Poe1CnWarehouseNullableInt -Value (Get-Poe1CnProp -Object $counts -Path "passiveNodes")
        $row["gold"] = $gold
        $line = (ConvertTo-Poe1CnWarehouseCompactJson -Data $row) + [Environment]::NewLine
        [void](Add-Poe1CnWarehouseTableText -Root $Root -WarehouseDir $WarehouseDir -Name "snapshots" -Text $line)
    }

    Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $snapshotId + " +" + $out.AppendedItems + " items, +" + $out.AppendedEvents + " events") -NoConsole
    return $out
}

function Add-Poe1CnWarehouseTableText {
    <#
    .SYNOPSIS
        Append UTF-8 (no BOM) text to one warehouse JSONL table, creating directories.
    .DESCRIPTION
        Repairs an unterminated trailing line (crash mid-append) before appending and
        always terminates the appended batch with a newline, so JSONL stays parseable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$WarehouseDir,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    if (-not [IO.Directory]::Exists($WarehouseDir)) {
        [void][IO.Directory]::CreateDirectory($WarehouseDir)
    }
    $path = Join-Path -Path $WarehouseDir -ChildPath ($Name + ".jsonl")
    if ([IO.File]::Exists($path)) {
        Repair-Poe1CnWarehouseJsonlTail -Root $Root -Path $path
    }
    $payload = $Text
    if ($payload.Length -gt 0 -and -not $payload.EndsWith([Environment]::NewLine)) {
        $payload = $payload + [Environment]::NewLine
    }
    [IO.File]::AppendAllText($path, $payload, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}

function Update-Poe1CnWarehouse {
    <#
    .SYNOPSIS
        Append one snapshot (normalized data + history) to the long term JSONL warehouse.
    .DESCRIPTION
        Reads <SnapshotDir>/normalized/{items,summary}.json plus data/history/*.jsonl and
        appends rows to data/warehouse/{snapshots,characters,items,events}.jsonl.
        Idempotent per snapshotId: an already imported snapshot is skipped.
        -SnapshotDir "all" imports every data/snapshots/<id>/normalized snapshot,
        oldest first (useful to initialise the warehouse for existing snapshots).
        Never throws for missing/partial snapshot data; returns zero counters instead.
    .OUTPUTS
        @{ AppendedItems; AppendedEvents; TotalItems; TotalEvents }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $warehouseDir = Get-Poe1CnWarehouseDir -Root $Root
    if (-not [IO.Directory]::Exists($warehouseDir)) {
        [void][IO.Directory]::CreateDirectory($warehouseDir)
    }
    # Recover from a crash in the middle of an append before scanning for idempotency,
    # otherwise a partial trailing line could masquerade as "snapshot already present".
    foreach ($tableName in $script:Poe1CnWarehouseTables) {
        $tablePath = Join-Path -Path $warehouseDir -ChildPath ($tableName + ".jsonl")
        if ([IO.File]::Exists($tablePath)) {
            Repair-Poe1CnWarehouseJsonlTail -Root $Root -Path $tablePath
        }
    }
    $appendedItems = 0
    $appendedEvents = 0
    $characterHistory = Get-Poe1CnWarehouseCharacterHistoryIndex -Root $Root
    $indexOk = Get-Poe1CnWarehouseIndexOkMap -Root $Root
    $dirs = @(Resolve-Poe1CnWarehouseSnapshotDirs -Root $Root -SnapshotDir $SnapshotDir)
    foreach ($dir in $dirs) {
        try {
            $appended = Add-Poe1CnWarehouseSnapshotRows -Root $Root -SnapshotDir $dir -WarehouseDir $warehouseDir -CharacterHistory $characterHistory -IndexOk $indexOk
            $appendedItems = $appendedItems + [int]$appended.AppendedItems
            $appendedEvents = $appendedEvents + [int]$appended.AppendedEvents
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[warehouse] snapshot import failed (" + $dir + "): " + $_.Exception.Message) -Level Warn
        }
    }
    $totalItems = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "items.jsonl")
    $totalEvents = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "events.jsonl")
    return [ordered]@{
        AppendedItems = $appendedItems
        AppendedEvents = $appendedEvents
        TotalItems = $totalItems
        TotalEvents = $totalEvents
    }
}

# ---------------------------------------------------------------------------
# Build-Poe1CnWarehouseDb (delegates to tools/warehouse_db.py)
# ---------------------------------------------------------------------------

function Resolve-Poe1CnWarehousePython {
    <#
    .SYNOPSIS
        Resolve the python executable: explicit path/name -> config.warehouse.pythonExe
        -> "python". Returns @{ Ok; Path; Requested; Error }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$PythonExe = ""
    )
    $requested = $PythonExe.Trim()
    if ($requested.Length -eq 0) {
        $config = $null
        try {
            $config = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $Root -Relative "config.json")
        } catch {
            $config = $null
        }
        $configured = Get-Poe1CnProp -Object $config -Path "warehouse.pythonExe"
        if ($null -ne $configured) { $requested = [string]$configured }
        if ($requested.Trim().Length -eq 0) { $requested = "python" }
    }
    $result = @{ Ok = $false; Path = $null; Requested = $requested; Error = "" }
    if ([IO.File]::Exists($requested)) {
        $result.Ok = $true
        $result.Path = $requested
        return $result
    }
    $command = $null
    try {
        $command = Get-Command -Name $requested -ErrorAction SilentlyContinue
    } catch {
        $command = $null
    }
    if ($null -ne $command) {
        $commandType = [string]$command.CommandType
        $source = [string]$command.Source
        if ($source.Length -eq 0) { $source = [string]$command.Definition }
        if ($commandType -eq "Application" -and $source.Length -gt 0) {
            $result.Ok = $true
            $result.Path = $source
            return $result
        }
    }
    $result.Error = "PYTHON_NOT_FOUND: '" + $requested + "' was not found; install Python 3 or set warehouse.pythonExe in config.json"
    return $result
}

function Build-Poe1CnWarehouseDb {
    <#
    .SYNOPSIS
        Mirror the JSONL warehouse tables into data/warehouse/poe1cn.db (SQLite) via
        tools/warehouse_db.py. Incremental: the state file records JSONL byte offsets.
    .DESCRIPTION
        Never throws. When Python is missing/invalid it returns Ok=$false with a clear
        Error and leaves the existing database untouched.
    .PARAMETER Rebuild
        Drop and recreate the SQLite database, then import every JSONL row again.
    .OUTPUTS
        @{ Ok; DbPath; Rows; Ms; Error }  (Rows = per table counts + total)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$PythonExe = "",
        [switch]$Rebuild
    )
    $warehouseDir = Get-Poe1CnWarehouseDir -Root $Root
    $dbPath = Join-Path -Path $warehouseDir -ChildPath "poe1cn.db"
    $rows = @{}
    $result = @{ Ok = $false; DbPath = $dbPath; Rows = $rows; Ms = 0; Error = $null }

    $toolPath = ""
    if (-not [string]::IsNullOrEmpty($script:Poe1CnWarehouseLibDir)) {
        $candidate = Join-Path -Path (Split-Path -Parent $script:Poe1CnWarehouseLibDir) -ChildPath "tools/warehouse_db.py"
        if ([IO.File]::Exists($candidate)) { $toolPath = $candidate }
    }
    if ($toolPath.Length -eq 0) {
        $candidate = Join-Poe1CnPath -Root $Root -Relative "tools/warehouse_db.py"
        if ([IO.File]::Exists($candidate)) { $toolPath = $candidate }
    }
    if ($toolPath.Length -eq 0) {
        $result.Error = "TOOL_NOT_FOUND: tools/warehouse_db.py (expected next to lib/Warehouse.ps1)"
        return $result
    }

    $python = Resolve-Poe1CnWarehousePython -Root $Root -PythonExe $PythonExe
    if (-not $python.Ok) {
        $result.Error = $python.Error
        return $result
    }
    if (-not [IO.Directory]::Exists($warehouseDir)) {
        try {
            [void][IO.Directory]::CreateDirectory($warehouseDir)
        } catch {
            $result.Error = "DB_IMPORT_FAILED: cannot create " + $warehouseDir + ": " + $_.Exception.Message
            return $result
        }
    }

    $arguments = '"' + $toolPath + '" --root "' + $Root.TrimEnd("\", "/") + '" --json'
    if ($Rebuild) { $arguments = $arguments + " --rebuild" }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $stdout = ""
    $stderr = ""
    $exitCode = -1
    try {
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $python.Path
        $startInfo.Arguments = $arguments
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.CreateNoWindow = $true
        $startInfo.WorkingDirectory = $Root
        try {
            $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
            $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        } catch {
            # .NET 4.x on PS 5.1 supports these; ignore if unavailable
        }
        try {
            $startInfo.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8"
            $startInfo.EnvironmentVariables["PYTHONUTF8"] = "1"
        } catch {
            # ignore
        }
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $startInfo
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        if (-not $process.WaitForExit(120000)) {
            try { $process.Kill() } catch { }
            $stopwatch.Stop()
            $result.Ms = [int]$stopwatch.ElapsedMilliseconds
            $result.Error = "DB_IMPORT_FAILED: python importer timed out after 120s"
            return $result
        }
        $exitCode = $process.ExitCode
        $process.Dispose()
    } catch {
        $stopwatch.Stop()
        $result.Ms = [int]$stopwatch.ElapsedMilliseconds
        $result.Error = "DB_IMPORT_FAILED: cannot start python (" + $python.Path + "): " + $_.Exception.Message
        return $result
    }
    $stopwatch.Stop()
    $result.Ms = [int]$stopwatch.ElapsedMilliseconds

    # The importer prints one JSON object on stdout (also on handled errors).
    $parsed = $null
    $trimmedOut = $stdout.Trim()
    if ($trimmedOut.Length -gt 0) {
        $lines = @($trimmedOut -split "`r?`n")
        for ($i = $lines.Length - 1; $i -ge 0; $i--) {
            $candidateText = $lines[$i].Trim()
            if ($candidateText.Length -eq 0) { continue }
            if (-not $candidateText.StartsWith("{")) { continue }
            try {
                $parsed = ConvertFrom-Poe1CnJsonText -Text $candidateText
                break
            } catch {
                $parsed = $null
            }
        }
    }
    if ($null -ne $parsed) {
        $reportedDb = Get-Poe1CnProp -Object $parsed -Path "db"
        if ($null -ne $reportedDb -and ([string]$reportedDb).Length -gt 0) { $result.DbPath = [string]$reportedDb }
        $parsedOk = ConvertTo-Poe1CnWarehouseBoolValue -Value (Get-Poe1CnProp -Object $parsed -Path "ok") -Default $false
        $reportedRows = Get-Poe1CnProp -Object $parsed -Path "rows"
        if ($null -ne $reportedRows) {
            foreach ($property in $reportedRows.PSObject.Properties) {
                $rows[$property.Name] = ConvertTo-Poe1CnWarehouseNullableInt -Value $property.Value
            }
        }
        if (-not $parsedOk) {
            $parsedError = Get-Poe1CnProp -Object $parsed -Path "error"
            if ($null -ne $parsedError -and ([string]$parsedError).Length -gt 0) {
                $result.Error = [string]$parsedError
            } else {
                $result.Error = "DB_IMPORT_FAILED: python importer reported a failure"
            }
            return $result
        }
        if ($exitCode -ne 0) {
            $result.Error = "DB_IMPORT_FAILED: python importer exit code " + $exitCode
            return $result
        }
        $result.Ok = $true
        $result.Rows = $rows
        return $result
    }
    $detail = $stderr.Trim()
    if ($detail.Length -eq 0) { $detail = $stdout.Trim() }
    $detail = $detail -replace "`r?`n", " | "
    if ($detail.Length -gt 600) { $detail = $detail.Substring(0, 600) }
    $result.Error = "DB_IMPORT_FAILED: exit " + $exitCode + "; " + $detail
    return $result
}

# ---------------------------------------------------------------------------
# Export-Poe1CnTables (UTF-8 CSV for Excel)
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnWarehouseCsvCell {
    <#
    .SYNOPSIS
        RFC4180 style CSV cell quoting (null -> empty cell, bool -> true/false).
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return "" }
    $text = ""
    if ($Value -is [bool]) {
        if ($Value) { $text = "true" } else { $text = "false" }
    } elseif ($Value -is [IFormattable]) {
        $text = $Value.ToString($null, [System.Globalization.CultureInfo]::InvariantCulture)
    } else {
        $text = [string]$Value
    }
    if ($text -match '["\r\n,]') {
        return ('"' + $text.Replace('"', '""') + '"')
    }
    return $text
}

function Get-Poe1CnWarehouseCsvEffectiveFields {
    <#
    .SYNOPSIS
        CSV column list for a table; items.csv replaces the raw modsTextJson column
        with a human readable "modsText" column.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Fields,
        [string]$TableName = ""
    )
    if ($TableName -ne "items") { return $Fields }
    $effective = New-Object System.Collections.ArrayList
    foreach ($field in $Fields) {
        if ($field -eq "modsTextJson") {
            [void]$effective.Add("modsText")
        } else {
            [void]$effective.Add($field)
        }
    }
    return @($effective)
}

function ConvertTo-Poe1CnWarehouseCsvHeaderText {
    <#
    .SYNOPSIS
        CSV header line (CRLF terminated) for a table.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Fields,
        [string]$TableName = ""
    )
    $effectiveFields = Get-Poe1CnWarehouseCsvEffectiveFields -Fields $Fields -TableName $TableName
    $builder = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $effectiveFields.Count; $i++) {
        if ($i -gt 0) { [void]$builder.Append(",") }
        [void]$builder.Append([string]$effectiveFields[$i])
    }
    [void]$builder.Append("`r`n")
    return $builder.ToString()
}

function ConvertFrom-Poe1CnWarehouseJsonlChunk {
    <#
    .SYNOPSIS
        Parse a batch of JSONL lines into objects with ONE ConvertFrom-Json call.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Lines
    )
    if ($Lines.Count -le 0) { return @() }
    $arrayText = "[" + ($Lines -join ",") + "]"
    $parsed = ConvertFrom-Poe1CnJsonText -Text $arrayText
    if ($null -eq $parsed) { return @() }
    return @($parsed)
}

function ConvertTo-Poe1CnWarehouseCsvRowsText {
    <#
    .SYNOPSIS
        CSV data rows (CRLF terminated) for a batch of parsed JSONL rows.
    .DESCRIPTION
        Cell formatting is inlined on purpose: a full items table can hold hundreds of
        thousands of rows, so per-cell helper calls would dominate the runtime.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Fields,
        [object[]]$Rows = @(),
        [string]$TableName = ""
    )
    $effectiveFields = @(Get-Poe1CnWarehouseCsvEffectiveFields -Fields $Fields -TableName $TableName)
    $flattenMods = ($TableName -eq "items")
    $modsLists = $null
    if ($flattenMods -and $Rows.Count -gt 0) {
        $modsParts = New-Object System.Collections.ArrayList
        foreach ($row in $Rows) {
            $modsJson = $null
            if ($null -ne $row) { $modsJson = $row.modsTextJson }
            if ($null -eq $modsJson -or ([string]$modsJson).Trim().Length -eq 0) {
                [void]$modsParts.Add("[]")
            } else {
                [void]$modsParts.Add([string]$modsJson)
            }
        }
        try {
            $combined = "[" + ($modsParts.ToArray() -join ",") + "]"
            $parsedMods = ConvertFrom-Poe1CnJsonText -Text $combined
            if ($null -ne $parsedMods) { $modsLists = @($parsedMods) }
        } catch {
            $modsLists = $null
        }
    }
    $escapeChars = [char[]]@([char]34, [char]44, [char]13, [char]10)
    $builder = New-Object System.Text.StringBuilder
    $rowIndex = 0
    foreach ($row in $Rows) {
        if ($null -eq $row) {
            $rowIndex++
            continue
        }
        for ($fieldIndex = 0; $fieldIndex -lt $effectiveFields.Count; $fieldIndex++) {
            if ($fieldIndex -gt 0) { [void]$builder.Append(",") }
            $fieldName = $effectiveFields[$fieldIndex]
            $value = $null
            if ($flattenMods -and $fieldName -eq "modsText") {
                if ($null -ne $modsLists -and $rowIndex -lt $modsLists.Count) {
                    $modsValue = $modsLists[$rowIndex]
                    if ($null -ne $modsValue) {
                        $value = [string]::Join(" | ", [string[]]@($modsValue))
                    }
                }
                if ($null -eq $value) { $value = "" }
            } else {
                $property = $row.PSObject.Properties[$fieldName]
                if ($null -ne $property) { $value = $property.Value }
            }
            if ($null -eq $value) {
                # empty cell
            } elseif ($value -is [bool]) {
                if ($value) { [void]$builder.Append("true") } else { [void]$builder.Append("false") }
            } else {
                if ($value -is [string]) {
                    $text = [string]$value
                } else {
                    $text = [string]$value
                }
                if ($text.IndexOfAny($escapeChars) -ge 0) {
                    [void]$builder.Append([char]34)
                    [void]$builder.Append($text.Replace('"', '""'))
                    [void]$builder.Append([char]34)
                } else {
                    [void]$builder.Append($text)
                }
            }
        }
        [void]$builder.Append("`r`n")
        $rowIndex++
    }
    return $builder.ToString()
}

function ConvertTo-Poe1CnWarehouseCsvTable {
    <#
    .SYNOPSIS
        Build CSV text (header + CRLF rows) for a list of parsed JSONL rows.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Fields,
        [object[]]$Rows = @(),
        [string]$TableName = ""
    )
    return ((ConvertTo-Poe1CnWarehouseCsvHeaderText -Fields $Fields -TableName $TableName) + (ConvertTo-Poe1CnWarehouseCsvRowsText -Fields $Fields -Rows $Rows -TableName $TableName))
}

function Export-Poe1CnTables {
    <#
    .SYNOPSIS
        Export the JSONL warehouse tables to UTF-8 CSV files (Excel friendly).
    .DESCRIPTION
        Writes snapshots.csv / characters.csv / items.csv / events.csv to -OutDir
        (default <Root>/data/exports). Files use a UTF-8 BOM + CRLF so Excel on a
        Chinese Windows opens them without mojibake. items.csv flattens modsTextJson
        into a readable "modsText" column.
    .OUTPUTS
        @{ Files; Rows }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$OutDir = "",
        [string]$Format = "csv"
    )
    if (-not [string]::Equals($Format.Trim(), "csv", [StringComparison]::OrdinalIgnoreCase)) {
        throw "INVALID_ARGUMENT: unsupported format '" + $Format + "' (supported: csv)"
    }
    $targetDir = $OutDir
    if ($null -eq $targetDir -or $targetDir.Trim().Length -eq 0) {
        $targetDir = Join-Poe1CnPath -Root $Root -Relative "data/exports"
    } elseif (-not [IO.Path]::IsPathRooted($targetDir)) {
        $targetDir = Join-Poe1CnPath -Root $Root -Relative $targetDir
    }
    if (-not [IO.Directory]::Exists($targetDir)) {
        [void][IO.Directory]::CreateDirectory($targetDir)
    }
    $fieldsByTable = @{
        snapshots = $script:Poe1CnWarehouseSnapshotFields
        characters = $script:Poe1CnWarehouseCharacterFields
        items = $script:Poe1CnWarehouseItemFields
        events = $script:Poe1CnWarehouseEventFields
    }
    $files = 0
    $totalRows = 0
    $chunkSize = 500
    foreach ($table in $script:Poe1CnWarehouseTables) {
        $jsonlPath = Join-Path -Path (Get-Poe1CnWarehouseDir -Root $Root) -ChildPath ($table + ".jsonl")
        $fields = $fieldsByTable[$table]
        $csvPath = Join-Path -Path $targetDir -ChildPath ($table + ".csv")
        $writer = New-Object System.IO.StreamWriter($csvPath, $false, (New-Object System.Text.UTF8Encoding($true)))
        $tableRows = 0
        try {
            $writer.Write((ConvertTo-Poe1CnWarehouseCsvHeaderText -Fields $fields -TableName $table))
            if ([IO.File]::Exists($jsonlPath)) {
                $chunk = New-Object System.Collections.ArrayList
                foreach ($line in [IO.File]::ReadLines($jsonlPath, [System.Text.Encoding]::UTF8)) {
                    $trimmed = $line.Trim()
                    if ($trimmed.Length -eq 0) { continue }
                    [void]$chunk.Add($trimmed)
                    if ($chunk.Count -ge $chunkSize) {
                        try {
                            $rows = ConvertFrom-Poe1CnWarehouseJsonlChunk -Lines $chunk.ToArray()
                            if ($rows.Count -gt 0) {
                                $writer.Write((ConvertTo-Poe1CnWarehouseCsvRowsText -Fields $fields -Rows $rows -TableName $table))
                                $tableRows = $tableRows + $rows.Count
                            }
                        } catch {
                            Write-Poe1CnLog -Root $Root -Message ("[warehouse] csv chunk skipped in " + $table + ".jsonl: " + $_.Exception.Message) -Level Warn -NoConsole
                        }
                        $chunk.Clear()
                    }
                }
                if ($chunk.Count -gt 0) {
                    try {
                        $rows = ConvertFrom-Poe1CnWarehouseJsonlChunk -Lines $chunk.ToArray()
                        if ($rows.Count -gt 0) {
                            $writer.Write((ConvertTo-Poe1CnWarehouseCsvRowsText -Fields $fields -Rows $rows -TableName $table))
                            $tableRows = $tableRows + $rows.Count
                        }
                    } catch {
                        Write-Poe1CnLog -Root $Root -Message ("[warehouse] csv tail chunk skipped in " + $table + ".jsonl: " + $_.Exception.Message) -Level Warn -NoConsole
                    }
                }
            }
            $writer.Flush()
        } finally {
            $writer.Dispose()
        }
        $files++
        $totalRows = $totalRows + $tableRows
    }
    return @{ Files = $files; Rows = $totalRows }
}

# ---------------------------------------------------------------------------
# Get-Poe1CnWarehouseStatus
# ---------------------------------------------------------------------------

function Get-Poe1CnWarehouseStatus {
    <#
    .SYNOPSIS
        Row counts, database path/size and last update time of the warehouse.
    .OUTPUTS
        @{ Items; Events; Characters; Snapshots; DbPath; DbSize; LastUpdate; Dir }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $warehouseDir = Get-Poe1CnWarehouseDir -Root $Root
    $items = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "items.jsonl")
    $events = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "events.jsonl")
    $characters = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "characters.jsonl")
    $snapshots = Get-Poe1CnWarehouseFileLineCount -Path (Join-Path -Path $warehouseDir -ChildPath "snapshots.jsonl")
    $dbPath = Join-Path -Path $warehouseDir -ChildPath "poe1cn.db"
    $dbSize = 0
    if ([IO.File]::Exists($dbPath)) {
        try {
            $dbSize = [long](Get-Item -LiteralPath $dbPath).Length
        } catch {
            $dbSize = 0
        }
    }
    $lastUpdate = $null
    $snapshotsPath = Join-Path -Path $warehouseDir -ChildPath "snapshots.jsonl"
    if ([IO.File]::Exists($snapshotsPath)) {
        try {
            $lines = @([IO.File]::ReadAllLines($snapshotsPath, [System.Text.Encoding]::UTF8))
            for ($i = $lines.Length - 1; $i -ge 0; $i--) {
                $trimmed = $lines[$i].Trim()
                if ($trimmed.Length -eq 0) { continue }
                $row = ConvertFrom-Poe1CnJsonText -Text $trimmed
                $lastUpdate = ConvertTo-Poe1CnWarehouseText -Value (Get-Poe1CnProp -Object $row -Path "time")
                break
            }
        } catch {
            $lastUpdate = $null
        }
    }
    return [ordered]@{
        Items = $items
        Events = $events
        Characters = $characters
        Snapshots = $snapshots
        DbPath = $dbPath
        DbSize = $dbSize
        LastUpdate = $lastUpdate
        Dir = $warehouseDir
    }
}

# ---------------------------------------------------------------------------
# Compress-Poe1CnOldSnapshots
# ---------------------------------------------------------------------------

function Compress-Poe1CnOldSnapshots {
    <#
    .SYNOPSIS
        Zip the raw/ directory of old snapshots (keep the newest -KeepRecent raw dirs).
    .DESCRIPTION
        data/snapshots/<id>/raw -> data/snapshots/<id>/raw.zip, then the raw directory is
        removed. normalized/ is kept for reports/warehouse. Idempotent: snapshots that
        already have raw.zip are skipped; the returned list only contains snapshotIds that
        were compressed during this call (or would be compressed with -DryRun).
    .OUTPUTS
        @() of snapshot ids (oldest first)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][int]$KeepRecent,
        [switch]$DryRun
    )
    if ($KeepRecent -lt 0) {
        throw "INVALID_ARGUMENT: KeepRecent must be >= 0"
    }
    $compressed = New-Object System.Collections.ArrayList
    $snapshotRoot = Join-Poe1CnPath -Root $Root -Relative "data/snapshots"
    if (-not [IO.Directory]::Exists($snapshotRoot)) { return @() }
    $dirs = @(Get-ChildItem -LiteralPath $snapshotRoot -Directory -ErrorAction SilentlyContinue | Sort-Object { $_.Name })
    if ($dirs.Count -le $KeepRecent) { return @() }
    $zipReady = $false
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zipReady = ($null -ne [System.IO.Compression.ZipFile])
    } catch {
        $zipReady = $false
    }
    if (-not $zipReady) {
        Write-Poe1CnLog -Root $Root -Message "[warehouse] zip support unavailable; snapshots not compressed" -Level Warn
        return @()
    }
    $oldCount = $dirs.Count - $KeepRecent
    for ($i = 0; $i -lt $oldCount; $i++) {
        $dir = $dirs[$i]
        $rawDir = Join-Path -Path $dir.FullName -ChildPath "raw"
        $zipPath = Join-Path -Path $dir.FullName -ChildPath "raw.zip"
        if (-not [IO.Directory]::Exists($rawDir)) { continue }
        if ([IO.File]::Exists($zipPath)) {
            Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $dir.Name + ": raw.zip exists, skip") -NoConsole
            continue
        }
        if ($DryRun) {
            [void]$compressed.Add([string]$dir.Name)
            continue
        }
        $created = $false
        try {
            [void][System.IO.Compression.ZipFile]::CreateFromDirectory($rawDir, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)
            $created = $true
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $dir.Name + ": zip failed: " + $_.Exception.Message) -Level Warn
            if ([IO.File]::Exists($zipPath)) {
                try { [IO.File]::Delete($zipPath) } catch { }
            }
            continue
        }
        # Verify before deleting the only copy of the raw responses.
        $verified = $false
        try {
            $rawFileCount = [IO.Directory]::GetFiles($rawDir, "*", [IO.SearchOption]::AllDirectories).Length
            $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $verified = ($archive.Entries.Count -ge $rawFileCount)
            } finally {
                $archive.Dispose()
            }
        } catch {
            $verified = $false
        }
        if (-not $verified) {
            Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $dir.Name + ": zip verification failed, keeping raw") -Level Warn
            try { [IO.File]::Delete($zipPath) } catch { }
            continue
        }
        try {
            Remove-Item -LiteralPath $rawDir -Recurse -Force -ErrorAction Stop
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[warehouse] " + $dir.Name + ": raw.zip kept but raw delete failed: " + $_.Exception.Message) -Level Warn
            continue
        }
        [void]$compressed.Add([string]$dir.Name)
        Write-Poe1CnLog -Root $Root -Message ("[warehouse] compressed " + $dir.Name + "/raw -> raw.zip") -NoConsole
    }
    return @($compressed)
}
