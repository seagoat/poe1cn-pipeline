# PoE1 CN data pipeline - offline query / history / saved-query helpers.
# Owner: report-dev. ASCII only (must stay PS 5.1 safe).
#
# Dot-source order: lib/Util.ps1 first, then this file.
# Contract: docs/CONTRACT.md v2 section 11 (lib/Query.ps1).
#
# Public functions:
#   Find-Poe1CnItems            -Root -SnapshotId <id|"latest"> [-SnapshotDir <path>]
#                               [-Text <string>] [-Regex] [-Rarity <string|string[]>]
#                               [-Kind equipment|inventory|stash|tree]
#                               [-Tab <string|int>] [-MinIlvl <int>] [-MaxIlvl <int>] [-Limit 100]
#   Get-Poe1CnItemHistory       -Root [-ItemKey <hex>] [-Name <string>] [-Limit 200]
#   Get-Poe1CnCharacterHistory  -Root [-Limit 200]
#   Get-Poe1CnSavedQueries      -Root
#   Save-Poe1CnQuery            -Root -Name <string> -Filter <hashtable|object> [-Description <string>]
#   Remove-Poe1CnSavedQuery     -Root -Name <string>
#   Invoke-Poe1CnSavedQuery     -Root -Name <string>
#
# Design notes:
# - No network access. Reads normalized/items.json + data/history/*.jsonl only.
# - Missing history files return empty arrays; a missing snapshot / normalized
#   items file throws "SnapshotNotFound:" / "NormalizedItemsMissing:".
# - History lists are returned newest-first (character.jsonl / items.jsonl are
#   appended oldest-first by Store.ps1).
# - queries.json lives at <Root>/queries.json (UTF-8 no BOM), schema 1:
#       { "schema": 1, "queries": [ { name, description, filter, createdAt, updatedAt } ] }

$ErrorActionPreference = "Stop"

function Resolve-Poe1CnQuerySnapshotDir {
    <#
    .SYNOPSIS
        Resolve a snapshot id ("latest", id, relative or absolute dir) to a snapshot directory.
    #>
    [CmdletBinding()]
    param(
        [string]$Root,
        [string]$SnapshotId = "latest",
        [string]$SnapshotDir = ""
    )
    if (-not [string]::IsNullOrWhiteSpace($SnapshotDir)) {
        if ([IO.Directory]::Exists($SnapshotDir)) { return [IO.Path]::GetFullPath($SnapshotDir) }
        if (-not [string]::IsNullOrWhiteSpace($Root)) {
            $alt = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $SnapshotDir)
            if ([IO.Directory]::Exists($alt)) { return [IO.Path]::GetFullPath($alt) }
        }
        throw ("SnapshotNotFound: " + $SnapshotDir)
    }
    if ([string]::IsNullOrWhiteSpace($Root)) { throw "RootRequired" }
    $id = [string]$SnapshotId
    if ($id.Trim().Length -eq 0) { $id = "latest" }
    if ($id -eq "latest") {
        $latestPath = Join-Poe1CnPath -Root $Root -Relative "data/latest.txt"
        if ([IO.File]::Exists($latestPath)) {
            $text = [IO.File]::ReadAllText($latestPath, [Text.Encoding]::UTF8)
            $id = $text.Trim()
        }
        if ($id -eq "latest" -or $id.Length -eq 0) {
            $index = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $Root -Relative "data/index.json")
            $snaps = @()
            if ($null -ne $index) { $snaps = @(Get-Poe1CnProp -Object $index -Path "snapshots") }
            $id = ""
            for ($i = $snaps.Count - 1; $i -ge 0; $i--) {
                $ok = Get-Poe1CnProp -Object $snaps[$i] -Path "ok"
                if ($ok -eq $false) { continue }
                $candidate = [string](Get-Poe1CnProp -Object $snaps[$i] -Path "snapshotId")
                if ($candidate.Length -gt 0) { $id = $candidate; break }
            }
        }
        if ($id -eq "latest" -or $id.Length -eq 0) { throw "NoSnapshotFound" }
    }
    $dir = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $id)
    if ([IO.Directory]::Exists($dir)) { return [IO.Path]::GetFullPath($dir) }
    if ([IO.Directory]::Exists($id)) { return [IO.Path]::GetFullPath($id) }
    throw ("SnapshotNotFound: " + $id)
}

function Get-Poe1CnQueryNormalizedItems {
    <#
    .SYNOPSIS
        Load the normalized items array of a snapshot directory. Returns an array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $path = Join-Path -Path $SnapshotDir -ChildPath (Join-Path "normalized" "items.json")
    if (-not [IO.File]::Exists($path)) { throw ("NormalizedItemsMissing: " + $path) }
    $obj = Read-Poe1CnJson -Path $path
    if ($null -eq $obj) { throw ("NormalizedItemsInvalid: " + $path) }
    $items = Get-Poe1CnProp -Object $obj -Path "items"
    if ($null -eq $items) { return @() }
    return @($items)
}

function Get-Poe1CnQueryStringArray {
    <#
    .SYNOPSIS
        Tolerant array getter used for mods / gem / property lists inside one item.
    #>
    [CmdletBinding()]
    param(
        $Item,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $value = Get-Poe1CnProp -Object $Item -Path $Path
    if ($null -eq $value) { return @() }
    if ($value -is [string]) { if ($value.Length -eq 0) { return @() }; return @($value) }
    return @($value)
}

function Get-Poe1CnQuerySearchLines {
    <#
    .SYNOPSIS
        Build the list of searchable text lines for one normalized item.
        MatchedLines of Find-Poe1CnItems is a subset of these lines.
    #>
    [CmdletBinding()]
    param(
        $Item
    )
    # One item's searchable lines. Every line appears exactly once (first occurrence
    # wins, order preserved): Store.ps1 duplicates all mod lines in modsText, so the
    # per-field arrays come first and modsText only contributes lines not seen yet.
    # Socketed gems contribute their name/typeLine only; their own mod lines are not
    # attributed to the parent item (they are separate gem entities).
    $lines = New-Object System.Collections.ArrayList
    $seen = New-Object "System.Collections.Generic.HashSet[string]" -ArgumentList ([StringComparer]::Ordinal)
    foreach ($f in @("name", "typeLine", "baseType", "tabName", "rarity")) {
        $v = [string](Get-Poe1CnProp -Object $Item -Path $f)
        if ($v.Length -gt 0 -and $seen.Add($v)) { [void]$lines.Add($v) }
    }
    $tabIndex = Get-Poe1CnProp -Object $Item -Path "tabIndex"
    if ($null -ne $tabIndex) {
        $tabLine = "(tab #" + $tabIndex + ")"
        if ($seen.Add($tabLine)) { [void]$lines.Add($tabLine) }
    }
    $modFields = @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods", "modsText")
    foreach ($f in $modFields) {
        foreach ($line in (Get-Poe1CnQueryStringArray -Item $Item -Path $f)) {
            $text = [string]$line
            if ($text.Length -gt 0 -and $seen.Add($text)) { [void]$lines.Add($text) }
        }
    }
    $gems = Get-Poe1CnQueryStringArray -Item $Item -Path "gems"
    foreach ($gem in $gems) {
        if ($null -eq $gem) { continue }
        foreach ($f in @("name", "typeLine", "baseType")) {
            $v = [string](Get-Poe1CnProp -Object $gem -Path $f)
            if ($v.Length -gt 0 -and $seen.Add($v)) { [void]$lines.Add($v) }
        }
    }
    foreach ($f in @("properties", "requirements")) {
        foreach ($prop in (Get-Poe1CnQueryStringArray -Item $Item -Path $f)) {
            if ($null -eq $prop) { continue }
            $name = [string](Get-Poe1CnProp -Object $prop -Path "name")
            $value = [string](Get-Poe1CnProp -Object $prop -Path "value")
            if ($value.Length -gt 0) { $line = ($name + " " + $value).Trim() }
            elseif ($name.Length -gt 0) { $line = $name }
            else { $line = "" }
            if ($line.Length -gt 0 -and $seen.Add($line)) { [void]$lines.Add($line) }
        }
    }
    foreach ($line in (Get-Poe1CnQueryStringArray -Item $Item -Path "flavourText")) {
        $text = [string]$line
        if ($text.Length -gt 0 -and $seen.Add($text)) { [void]$lines.Add($text) }
    }
    return $lines.ToArray()
}

function Find-Poe1CnItems {
    <#
    .SYNOPSIS
        Offline search over one snapshot's normalized item index.
    .DESCRIPTION
        -Text   : case-insensitive substring search across name/typeLine/baseType/tabName,
                  all item mod lines, socketed gem names, property/requirement lines,
                  flavour text. Each item's MatchedLines are de-duplicated and only
                  contain lines of that item (socketed gem mod lines stay with the gem).
        -Regex  : treat -Text as a .NET regular expression (IgnoreCase).
        -Rarity : lowercase rarity names ("rare", "unique", ...); numeric frameType also accepted.
        -Kind   : equipment | inventory | stash | tree.
        -Tab    : stash tab name (exact, falling back to substring) or tab index.
                  Pass an integer to select by index, a string to select by name.
        -MinIlvl/-MaxIlvl : inclusive bounds; items without ilvl are excluded when a bound is set.
        -Limit  : maximum number of results (default 100, <= 0 means no limit).
        Returns an array of item objects (normalized shape) plus a MatchedLines array.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$SnapshotId = "latest",
        [string]$SnapshotDir = "",
        [AllowEmptyString()][string]$Text = "",
        [switch]$Regex,
        [string[]]$Rarity,
        [ValidateSet("equipment", "inventory", "stash", "tree")][string]$Kind = "",
        $Tab,
        [int]$MinIlvl = -1,
        [int]$MaxIlvl = -1,
        [int]$Limit = 100
    )
    $dir = Resolve-Poe1CnQuerySnapshotDir -Root $Root -SnapshotId $SnapshotId -SnapshotDir $SnapshotDir
    $items = @(Get-Poe1CnQueryNormalizedItems -SnapshotDir $dir)

    $hasText = $Text.Length -gt 0
    $regexObj = $null
    if ($hasText -and $Regex) {
        try {
            $regexObj = New-Object System.Text.RegularExpressions.Regex($Text, ([System.Text.RegularExpressions.RegexOptions]::IgnoreCase))
        } catch {
            throw ("InvalidRegex: " + $_.Exception.Message)
        }
    }
    $rarityList = New-Object System.Collections.ArrayList
    if ($null -ne $Rarity) {
        foreach ($r in $Rarity) {
            $t = [string]$r
            if ($t.Trim().Length -gt 0) { [void]$rarityList.Add($t.Trim().ToLowerInvariant()) }
        }
    }

    # Resolve -Tab once: integer -> tab index; string -> tab name (exact preferred, then substring).
    $tabMode = ""
    $tabNameValue = ""
    $tabIndexValue = -1
    if ($null -ne $Tab) {
        if ($Tab -is [int] -or $Tab -is [long] -or $Tab -is [double]) {
            $tabMode = "index"
            $tabIndexValue = [int]$Tab
        } else {
            $tabText = ([string]$Tab).Trim()
            if ($tabText.Length -gt 0) {
                $asInt = 0
                $isInt = [int]::TryParse($tabText, [ref]$asInt)
                if ($isInt -and -not ($tabText -match "^0\d")) {
                    $tabMode = "index"
                    $tabIndexValue = $asInt
                } else {
                    $tabMode = "name"
                    $tabNameValue = $tabText
                }
            }
        }
    }
    if ($tabMode -eq "name") {
        $exact = $false
        foreach ($item in $items) {
            $tn = [string](Get-Poe1CnProp -Object $item -Path "tabName")
            if ($tn -eq $tabNameValue) { $exact = $true; break }
        }
        if (-not $exact) {
            # no exact tab name matched: allow substring matching
            $tabMode = "name-substring"
        }
    }

    $minSet = $MinIlvl -ge 0
    $maxSet = $MaxIlvl -ge 0
    $results = New-Object System.Collections.ArrayList
    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        if ($Kind.Length -gt 0) {
            $ik = [string](Get-Poe1CnProp -Object $item -Path "locationKind")
            if ($ik -ne $Kind) { continue }
        }
        if ($rarityList.Count -gt 0) {
            $hit = $false
            $ir = [string](Get-Poe1CnProp -Object $item -Path "rarity")
            if ($ir.Length -gt 0) {
                if ($rarityList.Contains($ir.ToLowerInvariant())) { $hit = $true }
            }
            if (-not $hit) {
                $ift = Get-Poe1CnProp -Object $item -Path "frameType"
                if ($null -ne $ift) {
                    if ($rarityList.Contains(([string]$ift).ToLowerInvariant())) { $hit = $true }
                }
            }
            if (-not $hit) { continue }
        }
        if ($tabMode.Length -gt 0) {
            $itemTabIndex = Get-Poe1CnProp -Object $item -Path "tabIndex"
            $itemTabName = [string](Get-Poe1CnProp -Object $item -Path "tabName")
            if ($tabMode -eq "index") {
                if ($null -eq $itemTabIndex) { continue }
                if ([int]$itemTabIndex -ne $tabIndexValue) { continue }
            } elseif ($tabMode -eq "name") {
                if ($itemTabName -ne $tabNameValue) { continue }
            } else {
                if ($itemTabName.IndexOf($tabNameValue, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            }
        }
        if ($minSet -or $maxSet) {
            $ilvl = Get-Poe1CnProp -Object $item -Path "ilvl"
            if ($null -eq $ilvl) { continue }
            $iv = [int]$ilvl
            if ($minSet -and $iv -lt $MinIlvl) { continue }
            if ($maxSet -and $iv -gt $MaxIlvl) { continue }
        }
        # MatchedLines: per-item fresh collection, de-duplicated (order preserved).
        # Nothing is shared between results; each result owns its own array.
        $matched = New-Object System.Collections.ArrayList
        if ($hasText) {
            $matchedSeen = New-Object "System.Collections.Generic.HashSet[string]" -ArgumentList ([StringComparer]::Ordinal)
            $lines = @(Get-Poe1CnQuerySearchLines -Item $item)
            foreach ($line in $lines) {
                # NOTE: do not name this $text - PowerShell variable names are
                # case-insensitive and it would shadow the -Text parameter.
                $lineText = [string]$line
                $isMatch = $false
                if ($null -ne $regexObj) {
                    $isMatch = $regexObj.IsMatch($lineText)
                } else {
                    $isMatch = $lineText.IndexOf($Text, [StringComparison]::OrdinalIgnoreCase) -ge 0
                }
                if ($isMatch -and $matchedSeen.Add($lineText)) { [void]$matched.Add($lineText) }
            }
            if ($matched.Count -eq 0) { continue }
        }
        $out = [ordered]@{}
        if ($item -is [System.Collections.IDictionary]) {
            foreach ($k in $item.Keys) { $out[[string]$k] = $item[$k] }
        } else {
            foreach ($p in $item.PSObject.Properties) { $out[$p.Name] = $p.Value }
        }
        $out["MatchedLines"] = @($matched.ToArray())
        [void]$results.Add([pscustomobject]$out)
        if ($Limit -gt 0 -and $results.Count -ge $Limit) { break }
    }
    return @($results.ToArray())
}

function Get-Poe1CnHistoryLines {
    <#
    .SYNOPSIS
        Read one data/history/*.jsonl file and return parsed objects (oldest-first, invalid lines skipped).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$FileName
    )
    $path = Join-Poe1CnPath -Root $Root -Relative ("data/history/" + $FileName)
    if (-not [IO.File]::Exists($path)) { return @() }
    $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $text = $text.TrimStart([char]0xFEFF)
    $out = New-Object System.Collections.ArrayList
    foreach ($line in $text.Split([string[]]@("`n", "`r"), [StringSplitOptions]::RemoveEmptyEntries)) {
        $t = $line.Trim()
        if ($t.Length -eq 0) { continue }
        $obj = $null
        try { $obj = ConvertFrom-Poe1CnJsonText -Text $t } catch { $obj = $null }
        if ($null -ne $obj) { [void]$out.Add($obj) }
    }
    return @($out.ToArray())
}

function Get-Poe1CnItemHistory {
    <#
    .SYNOPSIS
        List item change events from data/history/items.jsonl, newest first.
    .PARAMETER ItemKey
        Exact item instance key (case-insensitive).
    .PARAMETER Name
        Case-insensitive substring against event name / typeLine.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$ItemKey = "",
        [string]$Name = "",
        [int]$Limit = 200
    )
    $events = Get-Poe1CnHistoryLines -Root $Root -FileName "items.jsonl"
    $keyLower = $ItemKey.Trim().ToLowerInvariant()
    $nameLower = $Name.Trim()
    $out = New-Object System.Collections.ArrayList
    foreach ($ev in $events) {
        if ($null -eq $ev) { continue }
        if ($keyLower.Length -gt 0) {
            $ik = [string](Get-Poe1CnProp -Object $ev -Path "itemKey")
            if ($ik.ToLowerInvariant() -ne $keyLower) { continue }
        }
        if ($nameLower.Length -gt 0) {
            $n = [string](Get-Poe1CnProp -Object $ev -Path "name")
            $tl = [string](Get-Poe1CnProp -Object $ev -Path "typeLine")
            $hit = ($n.IndexOf($nameLower, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or ($tl.IndexOf($nameLower, [StringComparison]::OrdinalIgnoreCase) -ge 0)
            if (-not $hit) { continue }
        }
        [void]$out.Add($ev)
    }
    $arr = $out.ToArray()
    [array]::Reverse($arr)
    if ($Limit -gt 0 -and $arr.Length -gt $Limit) { $arr = $arr[0..($Limit - 1)] }
    return @($arr)
}

function Get-Poe1CnCharacterHistory {
    <#
    .SYNOPSIS
        List character history rows from data/history/character.jsonl, newest first.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [int]$Limit = 200
    )
    $rows = Get-Poe1CnHistoryLines -Root $Root -FileName "character.jsonl"
    $arr = @($rows)
    if ($arr.Length -gt 0) { [array]::Reverse($arr) }
    if ($Limit -gt 0 -and $arr.Length -gt $Limit) { $arr = $arr[0..($Limit - 1)] }
    return @($arr)
}

function Get-Poe1CnSavedQueryPath {
    <#
    .SYNOPSIS
        Path of the saved-query file for a pipeline root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    return (Join-Poe1CnPath -Root $Root -Relative "queries.json")
}

function Get-Poe1CnSavedQueries {
    <#
    .SYNOPSIS
        Read queries.json as { schema; queries }. Missing/invalid file yields an empty collection.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $path = Get-Poe1CnSavedQueryPath -Root $Root
    $obj = $null
    if ([IO.File]::Exists($path)) {
        try { $obj = Read-Poe1CnJson -Path $path } catch { $obj = $null }
    }
    $queries = @()
    if ($null -ne $obj) {
        $raw = Get-Poe1CnProp -Object $obj -Path "queries"
        if ($null -ne $raw) { $queries = @($raw) }
    }
    return [pscustomobject]@{
        schema = 1
        queries = @($queries)
    }
}

function ConvertTo-Poe1CnQueryFilterObject {
    <#
    .SYNOPSIS
        Normalise a filter hashtable / object into an ordered dictionary suitable for JSON.
    #>
    [CmdletBinding()]
    param(
        $Filter
    )
    $out = [ordered]@{}
    if ($null -eq $Filter) { return $out }
    if ($Filter -is [System.Collections.IDictionary]) {
        foreach ($k in $Filter.Keys) { $out[[string]$k] = $Filter[$k] }
        return $out
    }
    foreach ($p in $Filter.PSObject.Properties) { $out[$p.Name] = $p.Value }
    return $out
}

function Save-Poe1CnQuery {
    <#
    .SYNOPSIS
        Create or update a named saved query in <Root>/queries.json.
    .DESCRIPTION
        -Filter is a hashtable / object using the Find-Poe1CnItems parameter names
        (Text, Regex, Rarity, Kind, Tab, MinIlvl, MaxIlvl, Limit, SnapshotId, SnapshotDir).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Filter,
        [string]$Description = ""
    )
    $cleanName = $Name.Trim()
    if ($cleanName.Length -eq 0) { throw "QueryNameRequired" }
    $filterObj = ConvertTo-Poe1CnQueryFilterObject -Filter $Filter
    $now = Get-Poe1CnNowIso
    $current = Get-Poe1CnSavedQueries -Root $Root
    $list = New-Object System.Collections.ArrayList
    $found = $false
    foreach ($q in $current.queries) {
        $qn = [string](Get-Poe1CnProp -Object $q -Path "name")
        if ($qn -eq $cleanName) {
            $createdAt = [string](Get-Poe1CnProp -Object $q -Path "createdAt")
            if ($createdAt.Length -eq 0) { $createdAt = $now }
            [void]$list.Add([pscustomobject]@{
                name        = $cleanName
                description = $Description
                filter      = $filterObj
                createdAt   = $createdAt
                updatedAt   = $now
            })
            $found = $true
        } else {
            [void]$list.Add($q)
        }
    }
    if (-not $found) {
        [void]$list.Add([pscustomobject]@{
            name        = $cleanName
            description = $Description
            filter      = $filterObj
            createdAt   = $now
            updatedAt   = $now
        })
    }
    $document = [pscustomobject]@{
        schema  = 1
        queries = @($list.ToArray())
    }
    $path = Get-Poe1CnSavedQueryPath -Root $Root
    Write-Poe1CnJson -Path $path -Data $document
    foreach ($entry in $list) {
        if ([string](Get-Poe1CnProp -Object $entry -Path "name") -eq $cleanName) { return $entry }
    }
    return $null
}

function Remove-Poe1CnSavedQuery {
    <#
    .SYNOPSIS
        Remove a named saved query. Returns $true when removed, $false when it did not exist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $cleanName = $Name.Trim()
    $current = Get-Poe1CnSavedQueries -Root $Root
    $list = New-Object System.Collections.ArrayList
    $removed = $false
    foreach ($q in $current.queries) {
        $qn = [string](Get-Poe1CnProp -Object $q -Path "name")
        if ($qn -eq $cleanName) { $removed = $true; continue }
        [void]$list.Add($q)
    }
    if (-not $removed) { return $false }
    $document = [pscustomobject]@{
        schema  = 1
        queries = @($list.ToArray())
    }
    Write-Poe1CnJson -Path (Get-Poe1CnSavedQueryPath -Root $Root) -Data $document
    return $true
}

function Invoke-Poe1CnSavedQuery {
    <#
    .SYNOPSIS
        Run a saved query through Find-Poe1CnItems.
    .DESCRIPTION
        Filter keys are matched case-insensitively against the Find-Poe1CnItems
        parameters; unknown keys are ignored. When the filter has no SnapshotId /
        SnapshotDir the latest snapshot is used.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $cleanName = $Name.Trim()
    $current = Get-Poe1CnSavedQueries -Root $Root
    $entry = $null
    foreach ($q in $current.queries) {
        if ([string](Get-Poe1CnProp -Object $q -Path "name") -eq $cleanName) { $entry = $q; break }
    }
    if ($null -eq $entry) { throw ("SavedQueryNotFound: " + $cleanName) }
    $filter = Get-Poe1CnProp -Object $entry -Path "filter"
    $allowed = @{
        text        = "Text"
        regex       = "Regex"
        rarity      = "Rarity"
        kind        = "Kind"
        tab         = "Tab"
        minilvl     = "MinIlvl"
        maxilvl     = "MaxIlvl"
        limit       = "Limit"
        snapshotid  = "SnapshotId"
        snapshotdir = "SnapshotDir"
    }
    $params = @{ Root = $Root }
    $pairs = @()
    if ($null -ne $filter) {
        if ($filter -is [System.Collections.IDictionary]) {
            foreach ($k in $filter.Keys) { $pairs += ,@([string]$k, $filter[$k]) }
        } else {
            foreach ($p in $filter.PSObject.Properties) { $pairs += ,@($p.Name, $p.Value) }
        }
    }
    foreach ($pair in $pairs) {
        $key = ([string]$pair[0]).Trim().ToLowerInvariant()
        if (-not $allowed.ContainsKey($key)) { continue }
        $paramName = $allowed[$key]
        $value = $pair[1]
        switch ($paramName) {
            "Text" { $params[$paramName] = [string]$value }
            "Regex" { $params[$paramName] = [bool]$value }
            "Rarity" { $params[$paramName] = @($value | ForEach-Object { [string]$_ }) }
            "Kind" { $params[$paramName] = [string]$value }
            "Tab" { $params[$paramName] = $value }
            "MinIlvl" { $params[$paramName] = [int]$value }
            "MaxIlvl" { $params[$paramName] = [int]$value }
            "Limit" { $params[$paramName] = [int]$value }
            "SnapshotId" { $params[$paramName] = [string]$value }
            "SnapshotDir" { $params[$paramName] = [string]$value }
        }
    }
    return (Find-Poe1CnItems @params)
}
