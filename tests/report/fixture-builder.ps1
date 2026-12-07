# PoE1 CN report tests - offline snapshot builder.
# Owner: report-dev. ASCII only (must stay PS 5.1 safe).
#
# test-only helper: turns the real raw fixture (tests/fixtures/snapshot-sample/raw)
# into a contract-shaped normalized snapshot so Report.ps1 / Query.ps1 can be
# tested before/without lib/Store.ps1. It deliberately implements only what the
# report and query need; it is NOT the production normalizer.
#
# Requires lib/Util.ps1 to be dot-sourced first.
#
# Public helpers:
#   Build-Poe1CnTestSnapshot -FixtureDir <dir with raw/> -SnapshotDir <new snapshot dir> [-SnapshotId]
#   Write-Poe1CnTestHistory -Root <pipeline root> -SnapshotDir <snapshot dir>
#   Write-Poe1CnTestIndex   -Root <pipeline root> -SnapshotDir <snapshot dir>

$ErrorActionPreference = "Stop"

$script:Poe1CnTestLevelName = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("562J57qn"))
$script:Poe1CnTestQualityName = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("5ZOB6LSo"))
$script:Poe1CnTestComma = [string][char]0xFF0C

function Get-Poe1CnTestModLines {
    <#
    .SYNOPSIS
        Flatten raw mod arrays ([{description}] or string[]) into trimmed lines.
    #>
    [CmdletBinding()]
    param($Mods)
    $lines = New-Object System.Collections.ArrayList
    if ($null -eq $Mods) { return ,@() }
    foreach ($mod in @($Mods)) {
        if ($null -eq $mod) { continue }
        $description = ""
        if ($mod -is [string]) {
            $description = $mod
        } else {
            $description = [string](Get-Poe1CnProp -Object $mod -Path "description")
        }
        if ($description.Length -eq 0) { continue }
        $parts = $description.Split([string[]]@([string][char]10, [string][char]13), [StringSplitOptions]::RemoveEmptyEntries)
        foreach ($part in $parts) {
            $trimmed = $part.Trim()
            if ($trimmed.Length -gt 0) { [void]$lines.Add($trimmed) }
        }
    }
    return ,@($lines.ToArray())
}

function Get-Poe1CnTestFlag {
    <#
    .SYNOPSIS
        Read a raw mod flags.<Name> boolean; returns $false when absent.
    #>
    [CmdletBinding()]
    param($Mod, [string]$Name)
    $flags = Get-Poe1CnProp -Object $Mod -Path "flags"
    if ($null -eq $flags) { return $false }
    $value = Get-Poe1CnProp -Object $flags -Path $Name
    if ($value -eq $true) { return $true }
    return $false
}

function Get-Poe1CnTestPropertyValue {
    <#
    .SYNOPSIS
        Contract property value: values[].map(v => v[0]) joined by the CN comma.
    #>
    [CmdletBinding()]
    param($Property)
    $values = Get-Poe1CnProp -Object $Property -Path "values"
    if ($null -eq $values) { return "" }
    $parts = New-Object System.Collections.ArrayList
    foreach ($value in @($values)) {
        if ($null -eq $value) { continue }
        if ($value -is [System.Array]) {
            if ($value.Length -gt 0) { [void]$parts.Add([string]$value[0]) }
        } elseif ($value -is [string]) {
            [void]$parts.Add($value)
        } else {
            $first = Get-Poe1CnProp -Object $value -Path "0"
            if ($null -ne $first) { [void]$parts.Add([string]$first) }
        }
    }
    return ($parts.ToArray() -join $script:Poe1CnTestComma)
}

function Get-Poe1CnTestNormalizedList {
    <#
    .SYNOPSIS
        Raw properties/requirements -> [{name, value}] list.
    #>
    [CmdletBinding()]
    param($RawItem, [string]$Field)
    $list = New-Object System.Collections.ArrayList
    $rawList = Get-Poe1CnProp -Object $RawItem -Path $Field
    if ($null -eq $rawList) { return ,@() }
    foreach ($entry in @($rawList)) {
        if ($null -eq $entry) { continue }
        $entryName = [string](Get-Poe1CnProp -Object $entry -Path "name")
        $entryValue = Get-Poe1CnTestPropertyValue -Property $entry
        [void]$list.Add(@{ name = $entryName; value = $entryValue })
    }
    return ,@($list.ToArray())
}

function Get-Poe1CnTestRarity {
    <#
    .SYNOPSIS
        Normalised lower-case rarity, preferring frameTypeId.
    #>
    [CmdletBinding()]
    param($RawItem)
    $frameTypeId = [string](Get-Poe1CnProp -Object $RawItem -Path "frameTypeId")
    if ($frameTypeId.Length -gt 0) { return $frameTypeId.ToLowerInvariant() }
    $frameType = Get-Poe1CnProp -Object $RawItem -Path "frameType"
    $map = @{ 0 = "normal"; 1 = "magic"; 2 = "rare"; 3 = "unique"; 4 = "gem"; 5 = "currency"; 6 = "divination"; 7 = "quest" }
    if ($null -ne $frameType) {
        $key = [int]$frameType
        if ($map.ContainsKey($key)) { return $map[$key] }
    }
    return "normal"
}

function Get-Poe1CnTestSocketData {
    <#
    .SYNOPSIS
        Raw sockets[] -> { sockets; links; socketGroups }.
    #>
    [CmdletBinding()]
    param($RawItem)
    $socketArray = Get-Poe1CnProp -Object $RawItem -Path "sockets"
    $groups = @{}
    $order = New-Object System.Collections.ArrayList
    $allColours = New-Object System.Collections.ArrayList
    if ($null -ne $socketArray) {
        foreach ($socket in @($socketArray)) {
            if ($null -eq $socket) { continue }
            $groupKey = "0"
            $groupValue = Get-Poe1CnProp -Object $socket -Path "group"
            if ($null -ne $groupValue) { $groupKey = [string]$groupValue }
            $colour = [string](Get-Poe1CnProp -Object $socket -Path "sColour")
            if ($colour.Length -eq 0) { $colour = [string](Get-Poe1CnProp -Object $socket -Path "attr") }
            $colour = $colour.ToUpperInvariant()
            if (-not $groups.ContainsKey($groupKey)) {
                $groups[$groupKey] = New-Object System.Collections.ArrayList
                [void]$order.Add($groupKey)
            }
            [void]$groups[$groupKey].Add($colour)
            [void]$allColours.Add($colour)
        }
    }
    $socketGroups = New-Object System.Collections.ArrayList
    $maxLinks = 0
    foreach ($groupKey in $order) {
        $colours = @($groups[$groupKey].ToArray())
        [void]$socketGroups.Add(@{ group = (Get-Poe1CnReportIntValueSafe -Value $groupKey); colours = $colours; size = $colours.Length })
        if ($colours.Length -gt $maxLinks) { $maxLinks = $colours.Length }
    }
    return @{
        sockets      = ($allColours.ToArray() -join "-")
        links        = $maxLinks
        socketGroups = @($socketGroups.ToArray())
    }
}

function Get-Poe1CnReportIntValueSafe {
    <#
    .SYNOPSIS
        Small local int parser (fixture-builder must not depend on Report.ps1).
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return 0 }
    try {
        return [int]$Value
    } catch {
        return 0
    }
}

function Get-Poe1CnTestGems {
    <#
    .SYNOPSIS
        socketedItems[] -> contract gems[] list.
    #>
    [CmdletBinding()]
    param($RawItem)
    $gems = New-Object System.Collections.ArrayList
    $socketedItems = Get-Poe1CnProp -Object $RawItem -Path "socketedItems"
    if ($null -eq $socketedItems) { return ,@() }
    $socketIndex = 0
    foreach ($gemItem in @($socketedItems)) {
        if ($null -eq $gemItem) { continue }
        $gemLevel = $null
        $gemQuality = $null
        $properties = Get-Poe1CnProp -Object $gemItem -Path "properties"
        if ($null -ne $properties) {
            foreach ($property in @($properties)) {
                if ($null -eq $property) { continue }
                $propertyName = [string](Get-Poe1CnProp -Object $property -Path "name")
                $propertyValue = Get-Poe1CnTestPropertyValue -Property $property
                if ($propertyName -eq $script:Poe1CnTestLevelName) {
                    $match = [regex]::Match($propertyValue, "\d+")
                    if ($match.Success) { $gemLevel = [int]$match.Value }
                } elseif ($propertyName -eq $script:Poe1CnTestQualityName) {
                    $match = [regex]::Match($propertyValue, "\d+")
                    if ($match.Success) { $gemQuality = [int]$match.Value }
                }
            }
        }
        $support = $false
        $supportValue = Get-Poe1CnProp -Object $gemItem -Path "support"
        if ($supportValue -eq $true) { $support = $true }
        $corrupted = $false
        $corruptedValue = Get-Poe1CnProp -Object $gemItem -Path "corrupted"
        if ($corruptedValue -eq $true) { $corrupted = $true }
        $socketValue = Get-Poe1CnProp -Object $gemItem -Path "socket"
        if ($null -eq $socketValue) { $socketValue = $socketIndex }
        [void]$gems.Add(@{
            name      = [string](Get-Poe1CnProp -Object $gemItem -Path "name")
            typeLine  = [string](Get-Poe1CnProp -Object $gemItem -Path "typeLine")
            baseType  = [string](Get-Poe1CnProp -Object $gemItem -Path "baseType")
            support   = $support
            level     = $gemLevel
            quality   = $gemQuality
            corrupted = $corrupted
            socket    = [int]$socketValue
            colour    = [string](Get-Poe1CnProp -Object $gemItem -Path "colour")
            modsText  = (Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $gemItem -Path "explicitMods"))
        })
        $socketIndex++
    }
    return ,@($gems.ToArray())
}

function Get-Poe1CnTestItemKey {
    <#
    .SYNOPSIS
        item.id when present, else sha1 fallback per CONTRACT 7.
    #>
    [CmdletBinding()]
    param($RawItem, $Normalized)
    $id = [string](Get-Poe1CnProp -Object $RawItem -Path "id")
    if ($id.Length -gt 0) { return $id.ToLowerInvariant() }
    $typeLine = [string](Get-Poe1CnProp -Object $RawItem -Path "typeLine")
    $name = [string](Get-Poe1CnProp -Object $RawItem -Path "name")
    $ilvl = [string](Get-Poe1CnProp -Object $RawItem -Path "ilvl")
    $corrupted = [string](Get-Poe1CnProp -Object $RawItem -Path "corrupted")
    $mods = @($Normalized["modsText"])
    [array]::Sort($mods)
    $sockets = [string]$Normalized["sockets"]
    $seed = $typeLine + "|" + $name + "|" + $ilvl + "|" + $corrupted + "|" + ($mods -join "|") + "|" + $sockets
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($seed))
    } finally {
        $sha.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
}

function New-Poe1CnTestNormalizedItem {
    <#
    .SYNOPSIS
        Build one contract v2 normalized item object.
    #>
    [CmdletBinding()]
    param(
        $RawItem,
        [string]$LocationKind,
        [string]$Slot,
        $TabIndex,
        $TabName,
        [string]$RawPath,
        [int]$RawIndex
    )
    $implicit = Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $RawItem -Path "implicitMods")
    $enchant = Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $RawItem -Path "enchantMods")
    $explicit = New-Object System.Collections.ArrayList
    $crafted = New-Object System.Collections.ArrayList
    $fractured = New-Object System.Collections.ArrayList
    $mutatedFromFlags = $false
    $explicitRaw = Get-Poe1CnProp -Object $RawItem -Path "explicitMods"
    if ($null -ne $explicitRaw) {
        foreach ($mod in @($explicitRaw)) {
            if ($null -eq $mod) { continue }
            $lines = Get-Poe1CnTestModLines -Mods @($mod)
            $isCrafted = Get-Poe1CnTestFlag -Mod $mod -Name "crafted"
            $isFractured = Get-Poe1CnTestFlag -Mod $mod -Name "fractured"
            $isMutated = Get-Poe1CnTestFlag -Mod $mod -Name "mutated"
            if ($isMutated) { $mutatedFromFlags = $true }
            foreach ($line in $lines) {
                if ($isCrafted) { [void]$crafted.Add($line) }
                elseif ($isFractured) { [void]$fractured.Add($line) }
                else { [void]$explicit.Add($line) }
            }
        }
    }
    $utility = Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $RawItem -Path "utilityMods")
    $veiled = Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $RawItem -Path "veiledMods")
    $desecrated = Get-Poe1CnTestModLines -Mods (Get-Poe1CnProp -Object $RawItem -Path "desecratedMods")
    $modsText = New-Object System.Collections.ArrayList
    foreach ($line in $implicit) { [void]$modsText.Add($line) }
    foreach ($line in $enchant) { [void]$modsText.Add($line) }
    foreach ($line in $explicit) { [void]$modsText.Add($line) }
    foreach ($line in $crafted) { [void]$modsText.Add($line) }
    foreach ($line in $fractured) { [void]$modsText.Add($line) }
    foreach ($line in $utility) { [void]$modsText.Add($line) }
    foreach ($line in $veiled) { [void]$modsText.Add($line) }
    foreach ($line in $desecrated) { [void]$modsText.Add($line) }
    $socketData = Get-Poe1CnTestSocketData -RawItem $RawItem
    $mutated = $mutatedFromFlags
    $mutatedRaw = Get-Poe1CnProp -Object $RawItem -Path "mutated"
    if ($mutatedRaw -eq $true) { $mutated = $true }
    $inventoryId = [string](Get-Poe1CnProp -Object $RawItem -Path "inventoryId")
    $identified = $true
    $identifiedValue = Get-Poe1CnProp -Object $RawItem -Path "identified"
    if ($identifiedValue -eq $false) { $identified = $false }
    $corrupted = $false
    $corruptedValue = Get-Poe1CnProp -Object $RawItem -Path "corrupted"
    if ($corruptedValue -eq $true) { $corrupted = $true }
    $stackSize = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $RawItem -Path "stackSize")
    if ($stackSize -le 0) { $stackSize = 1 }
    $flavourText = $null
    $flavourRaw = Get-Poe1CnProp -Object $RawItem -Path "flavourText"
    if ($null -ne $flavourRaw) {
        if ($flavourRaw -is [string]) { $flavourText = $flavourRaw }
        else { $flavourText = (@($flavourRaw) -join "") }
    }
    $normalized = [ordered]@{
        itemKey        = ""
        locationKind   = $LocationKind
        inventoryId    = $inventoryId
        slot           = $Slot
        tabIndex       = $TabIndex
        tabName        = $TabName
        x              = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $RawItem -Path "x")
        y              = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $RawItem -Path "y")
        name           = [string](Get-Poe1CnProp -Object $RawItem -Path "name")
        typeLine       = [string](Get-Poe1CnProp -Object $RawItem -Path "typeLine")
        baseType       = [string](Get-Poe1CnProp -Object $RawItem -Path "baseType")
        rarity         = Get-Poe1CnTestRarity -RawItem $RawItem
        frameType      = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $RawItem -Path "frameType")
        ilvl           = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $RawItem -Path "ilvl")
        corrupted      = $corrupted
        identified     = $identified
        mutated        = $mutated
        sockets        = $socketData["sockets"]
        links          = $socketData["links"]
        socketGroups   = @($socketData["socketGroups"])
        gems           = @(Get-Poe1CnTestGems -RawItem $RawItem)
        implicitMods   = @($implicit)
        enchantMods    = @($enchant)
        explicitMods   = @($explicit.ToArray())
        craftedMods    = @($crafted.ToArray())
        fracturedMods  = @($fractured.ToArray())
        utilityMods    = @($utility)
        veiledMods     = @($veiled)
        desecratedMods = @($desecrated)
        modsText       = @($modsText.ToArray())
        properties     = @(Get-Poe1CnTestNormalizedList -RawItem $RawItem -Field "properties")
        requirements   = @(Get-Poe1CnTestNormalizedList -RawItem $RawItem -Field "requirements")
        stackSize      = $stackSize
        flavourText    = $flavourText
        rawPath        = $RawPath
        rawIndex       = $RawIndex
    }
    $normalized["itemKey"] = Get-Poe1CnTestItemKey -RawItem $RawItem -Normalized $normalized
    return [pscustomobject]$normalized
}

function Build-Poe1CnTestSnapshot {
    <#
    .SYNOPSIS
        Normalise a raw fixture directory into <SnapshotDir>/{raw,normalized}.
        Returns the generated summary object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FixtureDir,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [string]$SnapshotId = "20261202-113000"
    )
    $rawSrc = Join-Path -Path $FixtureDir -ChildPath "raw"
    if (-not [IO.Directory]::Exists($rawSrc)) { throw ("FixtureRawMissing: " + $rawSrc) }
    $rawDest = Join-Path -Path $SnapshotDir -ChildPath "raw"
    $normalizedDest = Join-Path -Path $SnapshotDir -ChildPath "normalized"
    if (-not [IO.Directory]::Exists($rawDest)) { [void][IO.Directory]::CreateDirectory($rawDest) }
    if (-not [IO.Directory]::Exists($normalizedDest)) { [void][IO.Directory]::CreateDirectory($normalizedDest) }
    Copy-Item -Path (Join-Path $rawSrc "*") -Destination $rawDest -Recurse -Force

    $manifest = Read-Poe1CnJson -Path (Join-Path $rawDest "manifest.json")
    $characters = Read-Poe1CnJson -Path (Join-Path $rawDest "characters.json")
    $itemsDocument = Read-Poe1CnJson -Path (Join-Path $rawDest "items.json")
    $passivesDocument = Read-Poe1CnJson -Path (Join-Path $rawDest "passives.json")
    $stashTabsDocument = Read-Poe1CnJson -Path (Join-Path $rawDest "stash_tabs.json")
    $warnings = New-Object System.Collections.ArrayList

    $tabMeta = @{}
    $tabMetaCount = 0
    if ($null -ne $stashTabsDocument) {
        $tabsArray = Get-Poe1CnProp -Object $stashTabsDocument -Path "tabs"
        if ($null -ne $tabsArray) {
            foreach ($tab in @($tabsArray)) {
                if ($null -eq $tab) { continue }
                $indexValue = Get-Poe1CnProp -Object $tab -Path "i"
                if ($null -eq $indexValue) { continue }
                $index = [int]$indexValue
                $colourText = ""
                $colourObject = Get-Poe1CnProp -Object $tab -Path "colour"
                if ($null -ne $colourObject) {
                    $r = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $colourObject -Path "r")
                    $g = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $colourObject -Path "g")
                    $b = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $colourObject -Path "b")
                    $colourText = ("{0:x2}{1:x2}{2:x2}" -f $r, $g, $b)
                }
                $tabMeta[$index] = @{
                    name   = [string](Get-Poe1CnProp -Object $tab -Path "n")
                    type   = [string](Get-Poe1CnProp -Object $tab -Path "type")
                    colour = $colourText
                }
                $tabMetaCount++
            }
        }
    }
    $numTabs = 0
    if ($null -ne $stashTabsDocument) {
        $numTabsValue = Get-Poe1CnProp -Object $stashTabsDocument -Path "numTabs"
        if ($null -ne $numTabsValue) { $numTabs = [int]$numTabsValue }
    }
    if ($numTabs -le 0) { $numTabs = $tabMetaCount }
    if ($numTabs -lt 1) { $numTabs = 1 }

    $normalizedItems = New-Object System.Collections.ArrayList
    $equipmentRows = New-Object System.Collections.ArrayList

    # get-items: equipment + backpack
    $rawItems = @()
    if ($null -ne $itemsDocument) {
        $itemsValue = Get-Poe1CnProp -Object $itemsDocument -Path "items"
        if ($null -ne $itemsValue) { $rawItems = @($itemsValue) }
    }
    $equipmentCount = 0
    $inventoryCount = 0
    for ($i = 0; $i -lt $rawItems.Length; $i++) {
        $rawItem = $rawItems[$i]
        if ($null -eq $rawItem) { continue }
        $inventoryId = [string](Get-Poe1CnProp -Object $rawItem -Path "inventoryId")
        if ($inventoryId -eq "MainInventory") {
            $normalizedItem = New-Poe1CnTestNormalizedItem -RawItem $rawItem -LocationKind "inventory" -Slot $null -TabIndex $null -TabName $null -RawPath "raw/items.json" -RawIndex $i
            [void]$normalizedItems.Add($normalizedItem)
            $inventoryCount++
        } else {
            $normalizedItem = New-Poe1CnTestNormalizedItem -RawItem $rawItem -LocationKind "equipment" -Slot $inventoryId -TabIndex $null -TabName $null -RawPath "raw/items.json" -RawIndex $i
            [void]$normalizedItems.Add($normalizedItem)
            [void]$equipmentRows.Add(@{
                slot     = $inventoryId
                itemKey  = $normalizedItem.itemKey
                name     = $normalizedItem.name
                typeLine = $normalizedItem.typeLine
                rarity   = $normalizedItem.rarity
                ilvl     = $normalizedItem.ilvl
                links    = $normalizedItem.links
                modsText = @($normalizedItem.modsText)
            })
            $equipmentCount++
        }
    }

    # passives: hashes + tree jewels
    $passiveHashes = @()
    $passiveNodeCount = 0
    $treeCount = 0
    if ($null -ne $passivesDocument) {
        $hashesValue = Get-Poe1CnProp -Object $passivesDocument -Path "hashes"
        if ($null -ne $hashesValue) { $passiveHashes = @($hashesValue) }
        $passiveNodeCount = $passiveHashes.Length
        $passiveItems = @()
        $passiveItemsValue = Get-Poe1CnProp -Object $passivesDocument -Path "items"
        if ($null -ne $passiveItemsValue) { $passiveItems = @($passiveItemsValue) }
        for ($i = 0; $i -lt $passiveItems.Length; $i++) {
            $rawItem = $passiveItems[$i]
            if ($null -eq $rawItem) { continue }
            $normalizedItem = New-Poe1CnTestNormalizedItem -RawItem $rawItem -LocationKind "tree" -Slot $null -TabIndex $null -TabName $null -RawPath "raw/passives.json" -RawIndex $i
            [void]$normalizedItems.Add($normalizedItem)
            $treeCount++
        }
    }

    # stash tabs: only files that exist in the fixture
    $stashItemCounts = @{}
    $stashFileCount = 0
    $stashItemTotal = 0
    $stashFiles = @(Get-ChildItem -Path $rawDest -File -Filter "stash_tab_*.json" -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($file in $stashFiles) {
        $indexMatch = [regex]::Match($file.Name, "^stash_tab_(\d+)\.json$")
        if (-not $indexMatch.Success) { continue }
        $tabIndex = [int]$indexMatch.Groups[1].Value
        $stashFileCount++
        $document = Read-Poe1CnJson -Path $file.FullName
        if ($null -eq $document) { continue }
        $tabName = $null
        if ($tabMeta.ContainsKey($tabIndex)) { $tabName = $tabMeta[$tabIndex]["name"] }
        $tabItems = @()
        $tabItemsValue = Get-Poe1CnProp -Object $document -Path "items"
        if ($null -ne $tabItemsValue) { $tabItems = @($tabItemsValue) }
        $stashItemCounts[$tabIndex] = $tabItems.Length
        $stashItemTotal = $stashItemTotal + $tabItems.Length
        for ($i = 0; $i -lt $tabItems.Length; $i++) {
            $rawItem = $tabItems[$i]
            if ($null -eq $rawItem) { continue }
            $normalizedItem = New-Poe1CnTestNormalizedItem -RawItem $rawItem -LocationKind "stash" -Slot $null -TabIndex $tabIndex -TabName $tabName -RawPath $file.Name -RawIndex $i
            [void]$normalizedItems.Add($normalizedItem)
        }
    }

    # stash tab metadata list: 0..numTabs-1, null metadata pages get empty name/type.
    $stashTabs = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $numTabs; $i++) {
        $name = $null
        $type = $null
        $colour = $null
        $hidden = $false
        $quad = $false
        if ($tabMeta.ContainsKey($i)) {
            $name = $tabMeta[$i]["name"]
            $type = $tabMeta[$i]["type"]
            $colour = $tabMeta[$i]["colour"]
        } else {
            [void]$warnings.Add("stash tab metadata missing for index " + $i)
        }
        $hasRawFile = $stashItemCounts.ContainsKey($i)
        if (-not $hasRawFile) { [void]$warnings.Add("stash tab raw file missing for index " + $i) }
        $itemCount = 0
        if ($hasRawFile) { $itemCount = [int]$stashItemCounts[$i] }
        [void]$stashTabs.Add([pscustomobject]@{
            index      = $i
            name       = $name
            type       = $type
            hidden     = $hidden
            quad       = $quad
            itemCount  = $itemCount
            colour     = $colour
            hasRawFile = $hasRawFile
        })
    }
    foreach ($key in $stashItemCounts.Keys) {
        if ([int]$key -ge $numTabs) {
            [void]$stashTabs.Add([pscustomobject]@{
                index      = [int]$key
                name       = $null
                type       = $null
                hidden     = $false
                quad       = $false
                itemCount  = [int]$stashItemCounts[$key]
                colour     = $null
                hasRawFile = $true
            })
        }
    }

    # character
    $characterRaw = $null
    $targetName = ""
    if ($null -ne $manifest) { $targetName = [string](Get-Poe1CnProp -Object $manifest -Path "characterName") }
    if ($null -ne $itemsDocument) {
        $itemsCharacter = Get-Poe1CnProp -Object $itemsDocument -Path "character"
        if ($null -ne $itemsCharacter) { $characterRaw = $itemsCharacter }
    }
    if ($null -eq $characterRaw -and $null -ne $characters) {
        foreach ($candidate in @($characters)) {
            if ($null -eq $candidate) { continue }
            if ($targetName.Length -eq 0 -or ([string](Get-Poe1CnProp -Object $candidate -Path "name")) -eq $targetName) { $characterRaw = $candidate; break }
        }
    }
    $characterName = ""
    $characterLevel = 0
    $characterClass = ""
    $characterLeague = ""
    $lastLoginTime = $null
    if ($null -ne $characterRaw) {
        $characterName = [string](Get-Poe1CnProp -Object $characterRaw -Path "name")
        $characterLevel = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $characterRaw -Path "level")
        $characterClass = [string](Get-Poe1CnProp -Object $characterRaw -Path "class")
        $characterLeague = [string](Get-Poe1CnProp -Object $characterRaw -Path "league")
        $lastLoginTime = Get-Poe1CnProp -Object $characterRaw -Path "lastLoginTime"
    }
    $accountName = ""
    $league = $characterLeague
    if ($null -ne $manifest) {
        $accountName = [string](Get-Poe1CnProp -Object $manifest -Path "accountName")
        if ($league.Length -eq 0) { $league = [string](Get-Poe1CnProp -Object $manifest -Path "league") }
    }
    $gold = $null
    if ($null -ne $itemsDocument) { $gold = Get-Poe1CnProp -Object $itemsDocument -Path "inventory.gold" }
    $extraColumns = $null
    if ($null -ne $itemsDocument) { $extraColumns = Get-Poe1CnProp -Object $itemsDocument -Path "inventory.extra_columns" }

    $totalItems = $equipmentCount + $inventoryCount + $treeCount + $stashItemTotal
    $summary = [pscustomobject][ordered]@{
        schema      = 2
        snapshotId  = $SnapshotId
        generatedAt = (Get-Poe1CnNowIso)
        accountName = $accountName
        character   = [pscustomobject]@{
            name          = $characterName
            level         = $characterLevel
            class         = $characterClass
            league        = $league
            lastLoginTime = $lastLoginTime
        }
        inventory   = [pscustomobject]@{
            gold         = $gold
            extraColumns = $extraColumns
        }
        counts      = [pscustomobject][ordered]@{
            characters       = @($characters).Count
            equipment        = $equipmentCount
            inventory        = $inventoryCount
            treeJewels       = $treeCount
            stashTabs        = $numTabs
            stashTabMetadata = $tabMetaCount
            stashTabFiles    = $stashFileCount
            stashItems       = $stashItemTotal
            totalItems       = $totalItems
            passiveNodes     = $passiveNodeCount
        }
        equipment   = @($equipmentRows.ToArray())
        stashTabs   = @($stashTabs.ToArray())
        passives    = [pscustomobject]@{
            nodeCount     = $passiveNodeCount
            hashes        = @($passiveHashes)
            ascendancy    = (Get-Poe1CnProp -Object $passivesDocument -Path "ascendancy")
            bandit        = $null
            pantheonMajor = $null
            pantheonMinor = $null
        }
        warnings    = @($warnings.ToArray())
    }

    $itemsDocumentOut = [pscustomobject][ordered]@{
        schema      = 2
        snapshotId  = $SnapshotId
        generatedAt = (Get-Poe1CnNowIso)
        items       = @($normalizedItems.ToArray())
    }
    Write-Poe1CnJson -Path (Join-Path $normalizedDest "items.json") -Data $itemsDocumentOut
    Write-Poe1CnJson -Path (Join-Path $normalizedDest "summary.json") -Data $summary
    return $summary
}

function Write-Poe1CnTestHistory {
    <#
    .SYNOPSIS
        Write synthetic data/history/{character,items}.jsonl for the given snapshot.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $summary = Read-Poe1CnJson -Path (Join-Path $SnapshotDir (Join-Path "normalized" "summary.json"))
    $itemsDocument = Read-Poe1CnJson -Path (Join-Path $SnapshotDir (Join-Path "normalized" "items.json"))
    if ($null -eq $summary -or $null -eq $itemsDocument) { throw ("NormalizedDataMissingForHistory: " + $SnapshotDir) }
    $items = @($itemsDocument.items)
    $snapshotId = [string](Get-Poe1CnProp -Object $summary -Path "snapshotId")
    $character = Get-Poe1CnProp -Object $summary -Path "character"
    $counts = Get-Poe1CnProp -Object $summary -Path "counts"
    $characterName = [string](Get-Poe1CnProp -Object $character -Path "name")
    $characterLevel = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $character -Path "level")
    $characterClass = [string](Get-Poe1CnProp -Object $character -Path "class")
    $characterLeague = [string](Get-Poe1CnProp -Object $character -Path "league")
    $historyDir = Join-Path -Path $Root -ChildPath (Join-Path "data" "history")
    if (-not [IO.Directory]::Exists($historyDir)) { [void][IO.Directory]::CreateDirectory($historyDir) }
    $now = Get-Date
    $lines = New-Object System.Collections.ArrayList
    $levelOffsets = @(2, 1, 0)
    for ($i = 0; $i -lt $levelOffsets.Length; $i++) {
        $offset = [int]$levelOffsets[$i]
        $time = $now.AddDays(-1 * (2 - $i)).ToString("yyyy-MM-ddTHH:mm:sszzz")
        $snapId = $now.AddDays(-1 * (2 - $i)).ToString("yyyyMMdd") + "-100000"
        if ($i -eq ($levelOffsets.Length - 1)) { $snapId = $snapshotId }
        $equipmentKeys = [ordered]@{}
        foreach ($item in $items) {
            $kind = [string](Get-Poe1CnProp -Object $item -Path "locationKind")
            if ($kind -ne "equipment") { continue }
            $slot = [string](Get-Poe1CnProp -Object $item -Path "slot")
            if ($slot.Length -gt 0) { $equipmentKeys[$slot] = [string](Get-Poe1CnProp -Object $item -Path "itemKey") }
        }
        $row = [ordered]@{
            snapshotId       = $snapId
            time             = $time
            characterName    = $characterName
            level            = $characterLevel - $offset
            className        = $characterClass
            league           = $characterLeague
            equipmentKeys    = $equipmentKeys
            inventoryCount   = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $counts -Path "inventory")
            stashItemCount   = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $counts -Path "stashItems")
            passiveNodeCount = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $counts -Path "passiveNodes")
        }
        [void]$lines.Add((ConvertTo-Poe1CnJsonText -Data $row -Compress))
    }
    [IO.File]::WriteAllText((Join-Path $historyDir "character.jsonl"), (($lines.ToArray() -join [Environment]::NewLine) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))

    $equipmentItems = @($items | Where-Object { [string](Get-Poe1CnProp -Object $_ -Path "locationKind") -eq "equipment" })
    $stashItems = @($items | Where-Object { [string](Get-Poe1CnProp -Object $_ -Path "locationKind") -eq "stash" })
    $inventoryItems = @($items | Where-Object { [string](Get-Poe1CnProp -Object $_ -Path "locationKind") -eq "inventory" })
    $eventLines = New-Object System.Collections.ArrayList
    $eventCount = 0
    foreach ($item in $equipmentItems) {
        if ($eventCount -ge 3) { break }
        $event = [ordered]@{
            snapshotId = $snapshotId
            time       = $now.AddSeconds($eventCount).ToString("yyyy-MM-ddTHH:mm:sszzz")
            event      = "appeared"
            itemKey    = [string](Get-Poe1CnProp -Object $item -Path "itemKey")
            name       = [string](Get-Poe1CnProp -Object $item -Path "name")
            typeLine   = [string](Get-Poe1CnProp -Object $item -Path "typeLine")
            rarity     = [string](Get-Poe1CnProp -Object $item -Path "rarity")
            ilvl       = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $item -Path "ilvl")
            from       = $null
            to         = [ordered]@{ kind = "stash"; tabIndex = 0; tabName = "first-tab" }
            delta      = 1
        }
        [void]$eventLines.Add((ConvertTo-Poe1CnJsonText -Data $event -Compress))
        $eventCount++
    }
    foreach ($item in $equipmentItems) {
        if ($eventCount -ge 5) { break }
        $slot = [string](Get-Poe1CnProp -Object $item -Path "slot")
        if ($slot.Length -eq 0) { continue }
        $event = [ordered]@{
            snapshotId = $snapshotId
            time       = $now.AddSeconds($eventCount).ToString("yyyy-MM-ddTHH:mm:sszzz")
            event      = "moved"
            itemKey    = [string](Get-Poe1CnProp -Object $item -Path "itemKey")
            name       = [string](Get-Poe1CnProp -Object $item -Path "name")
            typeLine   = [string](Get-Poe1CnProp -Object $item -Path "typeLine")
            rarity     = [string](Get-Poe1CnProp -Object $item -Path "rarity")
            ilvl       = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $item -Path "ilvl")
            from       = [ordered]@{ kind = "stash"; tabIndex = 2; tabName = "some-tab" }
            to         = [ordered]@{ kind = "equipment"; slot = $slot }
            delta      = 1
        }
        [void]$eventLines.Add((ConvertTo-Poe1CnJsonText -Data $event -Compress))
        $eventCount++
    }
    foreach ($item in $inventoryItems) {
        if ($eventCount -ge 7) { break }
        $event = [ordered]@{
            snapshotId = $snapshotId
            time       = $now.AddSeconds($eventCount).ToString("yyyy-MM-ddTHH:mm:sszzz")
            event      = "disappeared"
            itemKey    = [string](Get-Poe1CnProp -Object $item -Path "itemKey")
            name       = [string](Get-Poe1CnProp -Object $item -Path "name")
            typeLine   = [string](Get-Poe1CnProp -Object $item -Path "typeLine")
            rarity     = [string](Get-Poe1CnProp -Object $item -Path "rarity")
            ilvl       = Get-Poe1CnReportIntValueSafe -Value (Get-Poe1CnProp -Object $item -Path "ilvl")
            from       = [ordered]@{ kind = "inventory"; inventoryId = "MainInventory" }
            to         = $null
            delta      = -1
        }
        [void]$eventLines.Add((ConvertTo-Poe1CnJsonText -Data $event -Compress))
        $eventCount++
    }
    if ($eventLines.Count -eq 0) { [void]$eventLines.Add((ConvertTo-Poe1CnJsonText -Data ([ordered]@{ snapshotId = $snapshotId; time = (Get-Poe1CnNowIso); event = "appeared"; itemKey = "none"; name = ""; typeLine = ""; rarity = "normal"; ilvl = 0; from = $null; to = $null; delta = 1 }) -Compress)) }
    [IO.File]::WriteAllText((Join-Path $historyDir "items.jsonl"), (($eventLines.ToArray() -join [Environment]::NewLine) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
    return @{ CharacterLines = $lines.Count; EventLines = $eventLines.Count }
}

function Write-Poe1CnTestIndex {
    <#
    .SYNOPSIS
        Write data/index.json + data/latest.txt for a test snapshot directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $summary = Read-Poe1CnJson -Path (Join-Path $SnapshotDir (Join-Path "normalized" "summary.json"))
    if ($null -eq $summary) { throw ("NormalizedDataMissingForIndex: " + $SnapshotDir) }
    $snapshotId = [string](Get-Poe1CnProp -Object $summary -Path "snapshotId")
    $dataDir = Join-Path -Path $Root -ChildPath "data"
    if (-not [IO.Directory]::Exists($dataDir)) { [void][IO.Directory]::CreateDirectory($dataDir) }
    $entry = [pscustomobject][ordered]@{
        snapshotId  = $snapshotId
        startedAt   = (Get-Poe1CnNowIso)
        finishedAt  = (Get-Poe1CnNowIso)
        ok          = $true
        counts      = (Get-Poe1CnProp -Object $summary -Path "counts")
        errors      = @()
    }
    $index = [pscustomobject][ordered]@{
        schema    = 2
        snapshots = @($entry)
    }
    Write-Poe1CnJson -Path (Join-Path $dataDir "index.json") -Data $index
    [IO.File]::WriteAllText((Join-Path $dataDir "latest.txt"), $snapshotId, (New-Object System.Text.UTF8Encoding($false)))
    return $snapshotId
}
