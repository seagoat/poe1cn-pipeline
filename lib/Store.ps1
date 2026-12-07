# PoE1 CN data pipeline - snapshot storage, normalisation, history, index.
# Owner: fetcher-dev. ASCII only. Must stay compatible with Windows PowerShell 5.1
# and PowerShell 7 (no ??, no ?., no ternary, no PS7-only cmdlets/parameters).
# Contract: _bdanalysis/poe1_cn/docs/CONTRACT.md v2 sections 6-10, 11.
# Requires lib/Util.ps1 to be dot-sourced first.
#
# Layout (CONTRACT 6):
#   data/snapshots/<snapshotId>/raw/{characters,items,passives,stash_tabs,stash_tab_<i>}.json
#   data/snapshots/<snapshotId>/raw/manifest.json
#   data/snapshots/<snapshotId>/normalized/{items,summary}.json
#   data/index.json, data/latest.txt, data/history/{character,items}.jsonl

# Equipment inventoryId -> normalised slot name (CONTRACT 5.2 / 7).
$script:Poe1CnEquipmentSlots = @(
    "Weapon", "Offhand", "Weapon2", "Offhand2",
    "Helm", "BodyArmour", "Gloves", "Boots",
    "Amulet", "Ring", "Ring2", "Belt",
    "Flask", "Flask2", "Flask3", "Flask4", "Flask5",
    "Trinket", "Tincture"
)
$script:Poe1CnEquipmentSlotMap = @{}
foreach ($slotName in $script:Poe1CnEquipmentSlots) {
    $script:Poe1CnEquipmentSlotMap[$slotName] = $slotName
}

# frameType -> rarity fallback (CONTRACT 7: frameTypeId is preferred, this is a fallback).
$script:Poe1CnFrameTypeRarity = @{
    0 = "normal"
    1 = "magic"
    2 = "rare"
    3 = "unique"
    4 = "gem"
    5 = "currency"
    6 = "divination"
    7 = "quest"
    8 = "prophecy"
    9 = "relic"
}

# Chinese full-width comma used to join multi-value property lines (CONTRACT 7).
$script:Poe1CnValueSeparator = [string][char]0xFF0C

# Localised property names used by gem level/quality parsing (ASCII source file:
# the CJK names are built from code points). Parenthesised to avoid array-literal
# parsing surprises with the comma operator.
$script:Poe1CnPropLevelNames = @((-join @([char]0x7B49, [char]0x7EA7)), "Level")
$script:Poe1CnPropQualityNames = @((-join @([char]0x54C1, [char]0x8D28)), "Quality")

# ---------------------------------------------------------------------------
# Small tolerant helpers
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnStoreHashtable {
    <#
    .SYNOPSIS
        Shallow-copy any object/hashtable into a case-insensitive hashtable.
    #>
    [CmdletBinding()]
    param(
        $Source
    )
    $copy = @{}
    if ($null -eq $Source) { return $copy }
    if ($Source -is [System.Collections.IDictionary]) {
        foreach ($key in $Source.Keys) { $copy[[string]$key] = $Source[$key] }
        return $copy
    }
    foreach ($prop in $Source.PSObject.Properties) { $copy[[string]$prop.Name] = $prop.Value }
    return $copy
}

function ConvertTo-Poe1CnIntValue {
    <#
    .SYNOPSIS
        Convert a JSON value to int, or $null when it is missing/unparseable.
    #>
    [CmdletBinding()]
    param(
        $Value
    )
    if ($null -eq $Value) { return $null }
    $number = 0
    if ($Value -is [int] -or $Value -is [long]) { return [int]$Value }
    if ($Value -is [double] -or $Value -is [decimal]) { return [int]$Value }
    if ([int]::TryParse(([string]$Value).Trim(), [ref]$number)) { return $number }
    return $null
}

function ConvertTo-Poe1CnBoolValue {
    <#
    .SYNOPSIS
        Convert a JSON value to bool with an explicit default for missing values.
    #>
    [CmdletBinding()]
    param(
        $Value,
        [bool]$Default = $false
    )
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    if ($Value -is [int] -or $Value -is [long]) { return ([int]$Value -ne 0) }
    $text = ([string]$Value).Trim()
    if ($text -ieq "true") { return $true }
    if ($text -ieq "false") { return $false }
    if ($text -eq "1") { return $true }
    if ($text -eq "0") { return $false }
    return $Default
}

function ConvertTo-Poe1CnStringArray {
    <#
    .SYNOPSIS
        Wrap a JSON value into a string array. Missing values become @().
    #>
    [CmdletBinding()]
    param(
        $Value
    )
    if ($null -eq $Value) { return @() }
    $out = New-Object System.Collections.ArrayList
    if ($Value -is [string]) {
        [void]$out.Add($Value)
        return @($out)
    }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [System.Collections.IDictionary])) {
        foreach ($entry in $Value) {
            if ($null -eq $entry) { continue }
            [void]$out.Add([string]$entry)
        }
        return @($out)
    }
    [void]$out.Add([string]$Value)
    return @($out)
}

function Split-Poe1CnModText {
    <#
    .SYNOPSIS
        Split one mod description into non-empty lines (CONTRACT 7 flattening).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    $lines = New-Object System.Collections.ArrayList
    if ($null -eq $Text) { return @() }
    foreach ($line in $Text.Split("`n")) {
        $clean = $line.Replace("`r", "").Trim()
        if ($clean.Length -gt 0) { [void]$lines.Add($clean) }
    }
    return @($lines)
}

function Get-Poe1CnSha1Hex {
    <#
    .SYNOPSIS
        SHA-1 hex (lowercase) of a UTF-8 string. Fallback itemKey path only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
}

function Read-Poe1CnRawJsonSafe {
    <#
    .SYNOPSIS
        Read+parse a raw JSON file without throwing.
    .OUTPUTS
        @{ Ok; Data; Error }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $result = @{ Ok = $false; Data = $null; Error = $null }
    if (-not [IO.File]::Exists($Path)) {
        $result.Error = "file not found"
        return $result
    }
    try {
        $text = [IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        $result.Data = ConvertFrom-Poe1CnJsonText -Text $text
        $result.Ok = $true
    } catch {
        $result.Error = "invalid JSON"
    }
    return $result
}

function Get-Poe1CnRawItems {
    <#
    .SYNOPSIS
        Tolerant "items" array getter for a raw endpoint response.
    #>
    [CmdletBinding()]
    param(
        $RawObject
    )
    if ($null -eq $RawObject) { return @() }
    $items = Get-Poe1CnProp -Object $RawObject -Path "items"
    if ($null -eq $items) { return @() }
    if ($items -is [System.Collections.IDictionary]) { return @() }
    if ($items -is [string]) { return @() }
    return @($items)
}

function ConvertTo-Poe1CnColourHex {
    <#
    .SYNOPSIS
        Convert a stash tab colour (object {r,g,b} or hex string) to "rrggbb".
    #>
    [CmdletBinding()]
    param(
        $Colour
    )
    if ($null -eq $Colour) { return $null }
    if ($Colour -is [string]) {
        $text = ([string]$Colour).Trim()
        if ($text.Length -eq 0) { return $null }
        return $text.ToLowerInvariant()
    }
    $r = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $Colour -Path "r")
    $g = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $Colour -Path "g")
    $b = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $Colour -Path "b")
    if ($null -eq $r -or $null -eq $g -or $null -eq $b) { return $null }
    if ($r -lt 0) { $r = 0 }
    if ($r -gt 255) { $r = 255 }
    if ($g -lt 0) { $g = 0 }
    if ($g -gt 255) { $g = 255 }
    if ($b -lt 0) { $b = 0 }
    if ($b -gt 255) { $b = 255 }
    return ("{0:x2}{1:x2}{2:x2}" -f [int]$r, [int]$g, [int]$b)
}

function Get-Poe1CnEquipmentSlot {
    <#
    .SYNOPSIS
        Map an inventoryId to a normalised equipment slot, or $null.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$InventoryId
    )
    if ($null -eq $InventoryId) { return $null }
    $id = $InventoryId.Trim()
    if ($id.Length -eq 0) { return $null }
    if ($script:Poe1CnEquipmentSlotMap.ContainsKey($id)) {
        return $script:Poe1CnEquipmentSlotMap[$id]
    }
    return $null
}

function ConvertTo-Poe1CnRarity {
    <#
    .SYNOPSIS
        Normalise rarity to lowercase (CONTRACT 5.2/7: frameTypeId wins).
    #>
    [CmdletBinding()]
    param(
        $RawItem
    )
    $frameTypeId = Get-Poe1CnProp -Object $RawItem -Path "frameTypeId"
    if ($null -ne $frameTypeId) {
        $text = ([string]$frameTypeId).Trim()
        if ($text.Length -gt 0) { return $text.ToLowerInvariant() }
    }
    $rarity = Get-Poe1CnProp -Object $RawItem -Path "rarity"
    if ($null -ne $rarity) {
        $text = ([string]$rarity).Trim()
        if ($text.Length -gt 0) { return $text.ToLowerInvariant() }
    }
    $frameType = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "frameType")
    if ($null -ne $frameType -and $script:Poe1CnFrameTypeRarity.ContainsKey($frameType)) {
        return $script:Poe1CnFrameTypeRarity[$frameType]
    }
    return ""
}

function ConvertTo-Poe1CnItemMods {
    <#
    .SYNOPSIS
        Flatten all mod arrays of a raw item into string arrays (CONTRACT 5.2/7).
    .DESCRIPTION
        Handles both mod shapes: [{description, flags?}] and plain string arrays.
        flags.crafted -> craftedMods, flags.fractured -> fracturedMods,
        flags.mutated -> item mutated=true and the line stays in its source array.
    .OUTPUTS
        @{ implicitMods; enchantMods; explicitMods; craftedMods; fracturedMods;
           utilityMods; veiledMods; desecratedMods; modsText; mutated }
        All mod arrays except modsText are Object[] of strings.
    #>
    [CmdletBinding()]
    param(
        $RawItem
    )
    $fields = @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods")
    $result = @{}
    foreach ($field in $fields) { $result[$field] = New-Object System.Collections.ArrayList }
    $mutated = $false
    foreach ($field in $fields) {
        $raw = Get-Poe1CnProp -Object $RawItem -Path $field
        if ($null -eq $raw) { continue }
        $entries = @()
        if ($raw -is [string]) {
            $entries = @($raw)
        } elseif ($raw -is [System.Collections.IEnumerable] -and -not ($raw -is [System.Collections.IDictionary])) {
            $entries = @($raw)
        } else {
            $entries = @($raw)
        }
        foreach ($entry in $entries) {
            if ($null -eq $entry) { continue }
            $text = $null
            $crafted = $false
            $fractured = $false
            $isMutated = $false
            if ($entry -is [string]) {
                $text = $entry
            } else {
                $textValue = Get-Poe1CnProp -Object $entry -Path "description"
                if ($null -ne $textValue) { $text = [string]$textValue }
                $flags = Get-Poe1CnProp -Object $entry -Path "flags"
                if ($null -ne $flags) {
                    $crafted = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $flags -Path "crafted") -Default $false
                    $fractured = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $flags -Path "fractured") -Default $false
                    $isMutated = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $flags -Path "mutated") -Default $false
                }
            }
            if ($null -eq $text) { continue }
            if ($isMutated) { $mutated = $true }
            $target = $field
            if ($crafted) { $target = "craftedMods" }
            elseif ($fractured) { $target = "fracturedMods" }
            foreach ($line in (Split-Poe1CnModText -Text $text)) {
                [void]$result[$target].Add($line)
            }
        }
    }
    $modsText = New-Object System.Collections.ArrayList
    # CONTRACT 7: modsText holds every mod line (also used by the itemKey fallback).
    foreach ($field in @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods")) {
        foreach ($line in $result[$field]) { [void]$modsText.Add($line) }
    }
    $out = @{}
    foreach ($field in $fields) { $out[$field] = @($result[$field]) }
    $out["modsText"] = @($modsText)
    $out["mutated"] = $mutated
    return $out
}

function ConvertTo-Poe1CnPropertyList {
    <#
    .SYNOPSIS
        Normalise properties/requirements to @( @{ name; value } ) (CONTRACT 7).
    .DESCRIPTION
        value = values[].first-element joined with a CJK comma.
    #>
    [CmdletBinding()]
    param(
        $RawList
    )
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $RawList) { return @() }
    if ($RawList -is [string]) { return @() }
    foreach ($entry in @($RawList)) {
        if ($null -eq $entry) { continue }
        $name = Get-Poe1CnProp -Object $entry -Path "name"
        $nameText = ""
        if ($null -ne $name) { $nameText = [string]$name }
        $texts = New-Object System.Collections.ArrayList
        $values = Get-Poe1CnProp -Object $entry -Path "values"
        if ($null -ne $values) {
            # NOTE: PowerShell unwraps a single-element outer array on function
            # return, so [["+20%",1]] can arrive as @("+20%",1). Detect the
            # all-scalar case and treat it as one value pair.
            $valueArray = @($values)
            if ($valueArray.Count -gt 0) {
                $allScalar = $true
                foreach ($candidate in $valueArray) {
                    if ($null -eq $candidate) { continue }
                    if ($candidate -is [string]) { continue }
                    if ($candidate -is [bool]) { continue }
                    if ($candidate -is [int] -or $candidate -is [long]) { continue }
                    if ($candidate -is [double] -or $candidate -is [decimal]) { continue }
                    if ($candidate -is [System.Collections.IDictionary]) { $allScalar = $false; break }
                    if ($candidate -is [System.Collections.IEnumerable]) { $allScalar = $false; break }
                    $allScalar = $false
                    break
                }
                if ($allScalar) {
                    [void]$texts.Add([string]$valueArray[0])
                } else {
                    foreach ($valueEntry in $valueArray) {
                        if ($null -eq $valueEntry) { continue }
                        $first = $null
                        if ($valueEntry -is [string] -or $valueEntry -is [System.Collections.IDictionary]) {
                            $first = $valueEntry
                        } elseif ($valueEntry -is [System.Collections.IEnumerable]) {
                            $valueItems = @($valueEntry)
                            if ($valueItems.Count -gt 0) { $first = $valueItems[0] }
                        } else {
                            $first = $valueEntry
                        }
                        if ($null -eq $first) { continue }
                        [void]$texts.Add([string]$first)
                    }
                }
            }
        }
        $valueText = ($texts -join $script:Poe1CnValueSeparator)
        [void]$out.Add([pscustomobject]@{ name = $nameText; value = $valueText })
    }
    return @($out)
}

function Get-Poe1CnPropertyValue {
    <#
    .SYNOPSIS
        Find one normalised property value by (localised) property name.
    #>
    [CmdletBinding()]
    param(
        $PropertyList,
        [string[]]$Names = @()
    )
    foreach ($property in @($PropertyList)) {
        if ($null -eq $property) { continue }
        foreach ($name in $Names) {
            if ([string]::Equals([string]$property.name, $name, [StringComparison]::OrdinalIgnoreCase)) {
                return [string]$property.value
            }
        }
    }
    return $null
}

function ConvertTo-Poe1CnSocketInfo {
    <#
    .SYNOPSIS
        Build sockets text / links / socketGroups from raw sockets (CONTRACT 5.2).
    .OUTPUTS
        @{ Sockets = "W-B-W-W"|null; Links = int|null; Groups = @( @{group;colours;size} ) }
    #>
    [CmdletBinding()]
    param(
        $RawItem
    )
    $rawSockets = Get-Poe1CnProp -Object $RawItem -Path "sockets"
    $entries = @()
    if ($null -ne $rawSockets) {
        if ($rawSockets -is [string]) { $entries = @() } else { $entries = @($rawSockets) }
    }
    $result = @{ Sockets = $null; Links = $null; Groups = @() }
    if ($entries.Count -eq 0) { return $result }
    $colours = New-Object System.Collections.ArrayList
    $groups = New-Object System.Collections.ArrayList
    foreach ($entry in $entries) {
        if ($null -eq $entry) { continue }
        $colour = Get-Poe1CnProp -Object $entry -Path "sColour"
        if ($null -eq $colour) { $colour = Get-Poe1CnProp -Object $entry -Path "attr" }
        $colourText = ""
        if ($null -ne $colour) { $colourText = ([string]$colour).Trim() }
        $groupNumber = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $entry -Path "group")
        if ($null -eq $groupNumber) { $groupNumber = 0 }
        [void]$colours.Add($colourText)
        $found = $null
        foreach ($group in $groups) {
            if ([int]$group["group"] -eq [int]$groupNumber) { $found = $group; break }
        }
        if ($null -eq $found) {
            $found = @{ group = [int]$groupNumber; colours = (New-Object System.Collections.ArrayList) }
            [void]$groups.Add($found)
        }
        [void]$found["colours"].Add($colourText)
    }
    if ($colours.Count -eq 0) { return $result }
    $result.Sockets = ($colours -join "-")
    $maxGroup = 0
    $groupOut = New-Object System.Collections.ArrayList
    foreach ($group in $groups) {
        $size = $group["colours"].Count
        if ($size -gt $maxGroup) { $maxGroup = $size }
        [void]$groupOut.Add([pscustomobject]@{
            group = [int]$group["group"]
            colours = @($group["colours"])
            size = $size
        })
    }
    $result.Links = $maxGroup
    $result.Groups = @($groupOut)
    return $result
}

function ConvertTo-Poe1CnGemList {
    <#
    .SYNOPSIS
        Normalise socketedItems[] gems (CONTRACT 5.2/7).
    #>
    [CmdletBinding()]
    param(
        $RawItem
    )
    $out = New-Object System.Collections.ArrayList
    $socketed = Get-Poe1CnProp -Object $RawItem -Path "socketedItems"
    if ($null -eq $socketed) { return @() }
    if ($socketed -is [string]) { return @() }
    foreach ($gem in @($socketed)) {
        if ($null -eq $gem) { continue }
        $gemProperties = ConvertTo-Poe1CnPropertyList -RawList (Get-Poe1CnProp -Object $gem -Path "properties")
        $level = ConvertTo-Poe1CnGemNumber -PropertyList $gemProperties -Names $script:Poe1CnPropLevelNames
        $quality = ConvertTo-Poe1CnGemNumber -PropertyList $gemProperties -Names $script:Poe1CnPropQualityNames
        $gemMods = ConvertTo-Poe1CnItemMods -RawItem $gem
        $name = Get-Poe1CnProp -Object $gem -Path "name"
        $typeLine = Get-Poe1CnProp -Object $gem -Path "typeLine"
        $baseType = Get-Poe1CnProp -Object $gem -Path "baseType"
        $colour = Get-Poe1CnProp -Object $gem -Path "colour"
        # Real CN gems carry an empty "name"; the readable name is in typeLine.
        $gemName = ConvertTo-Poe1CnEmptyString -Value $name
        if ($gemName.Length -eq 0) { $gemName = ConvertTo-Poe1CnEmptyString -Value $typeLine }
        $gemTypeLine = ConvertTo-Poe1CnEmptyString -Value $typeLine
        [void]$out.Add([pscustomobject]@{
            name = $gemName
            typeLine = $gemTypeLine
            baseType = ConvertTo-Poe1CnEmptyString -Value $baseType
            support = (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $gem -Path "support") -Default $false)
            level = $level
            quality = $quality
            corrupted = (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $gem -Path "corrupted") -Default $false)
            socket = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $gem -Path "socket")
            colour = ConvertTo-Poe1CnEmptyString -Value $colour
            modsText = @($gemMods["modsText"])
        })
    }
    return @($out)
}

function ConvertTo-Poe1CnEmptyString {
    <#
    .SYNOPSIS
        Convert a JSON value to string, using "" for missing values.
    #>
    [CmdletBinding()]
    param(
        $Value
    )
    if ($null -eq $Value) { return "" }
    return [string]$Value
}

function ConvertTo-Poe1CnGemNumber {
    <#
    .SYNOPSIS
        Extract the leading integer from a gem property (e.g. a level line such
        as "20 (max)" -> 20, or a quality line "+8%" -> 8). Missing/unparseable
        returns $null.
    #>
    [CmdletBinding()]
    param(
        $PropertyList,
        [string[]]$Names = @()
    )
    $text = Get-Poe1CnPropertyValue -PropertyList $PropertyList -Names $Names
    if ($null -eq $text) { return $null }
    if ($text -match '([0-9]+)') {
        return [int]$Matches[1]
    }
    return $null
}

# ---------------------------------------------------------------------------
# Normalisation of one raw item
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnNormalizedItem {
    <#
    .SYNOPSIS
        Convert one raw PoE API item object into the CONTRACT 7 normalised shape.
    .PARAMETER LocationKind
        equipment | inventory | stash | tree
    .PARAMETER Slot
        Normalised equipment slot (null for other kinds).
    .PARAMETER TabIndex
        Stash tab index (null for other kinds).
    .PARAMETER TabName
        Stash tab display name (may be null when metadata is missing).
    .PARAMETER RawPath
        Relative raw file path, e.g. "raw/items.json".
    .PARAMETER RawIndex
        Index of the item inside that raw file's items array.
    #>
    [CmdletBinding()]
    param(
        $RawItem,
        [string]$LocationKind = "inventory",
        [AllowNull()]$Slot = $null,
        [AllowNull()]$TabIndex = $null,
        [AllowNull()]$TabName = $null,
        [string]$RawPath = "raw/items.json",
        [int]$RawIndex = 0
    )
    $inventoryId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $RawItem -Path "inventoryId")
    $name = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $RawItem -Path "name")
    $typeLine = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $RawItem -Path "typeLine")
    $baseType = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $RawItem -Path "baseType")
    if ($baseType.Length -eq 0) { $baseType = $typeLine }
    $ilvl = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "ilvl")
    $frameType = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "frameType")
    $mods = ConvertTo-Poe1CnItemMods -RawItem $RawItem
    $socketInfo = ConvertTo-Poe1CnSocketInfo -RawItem $RawItem
    $gems = ConvertTo-Poe1CnGemList -RawItem $RawItem
    $properties = ConvertTo-Poe1CnPropertyList -RawList (Get-Poe1CnProp -Object $RawItem -Path "properties")
    $requirements = ConvertTo-Poe1CnPropertyList -RawList (Get-Poe1CnProp -Object $RawItem -Path "requirements")
    $stackSize = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "stackSize")
    if ($null -eq $stackSize) { $stackSize = 1 }
    $x = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "x")
    if ($null -eq $x) { $x = 0 }
    $y = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $RawItem -Path "y")
    if ($null -eq $y) { $y = 0 }
    $flavourLines = ConvertTo-Poe1CnFlavourText -RawItem $RawItem

    # itemKey: instance id first, content hash fallback (CONTRACT 7).
    $itemKey = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $RawItem -Path "id")
    if ($itemKey.Length -eq 0) {
        $sortedMods = @()
        if (@($mods["modsText"]).Count -gt 0) {
            $sortedMods = New-Object System.Collections.ArrayList
            foreach ($line in @($mods["modsText"])) { [void]$sortedMods.Add([string]$line) }
            $sortedMods = @($sortedMods | Sort-Object)
        }
        $ilvlText = ""
        if ($null -ne $ilvl) { $ilvlText = ([int]$ilvl).ToString([System.Globalization.CultureInfo]::InvariantCulture) }
        $socketsText = ""
        if ($null -ne $socketInfo.Sockets) { $socketsText = [string]$socketInfo.Sockets }
        $hashInput = @($typeLine, $name, $ilvlText, ($sortedMods -join "`n"), $socketsText) -join "|"
        $itemKey = Get-Poe1CnSha1Hex -Text $hashInput
    }

    return [pscustomobject]@{
        itemKey = $itemKey
        locationKind = $LocationKind
        inventoryId = $inventoryId
        slot = $Slot
        tabIndex = $TabIndex
        tabName = $TabName
        x = [int]$x
        y = [int]$y
        name = $name
        typeLine = $typeLine
        baseType = $baseType
        rarity = (ConvertTo-Poe1CnRarity -RawItem $RawItem)
        frameType = $frameType
        ilvl = $ilvl
        corrupted = (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $RawItem -Path "corrupted") -Default $false)
        identified = (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $RawItem -Path "identified") -Default $true)
        mutated = [bool]$mods["mutated"]
        sockets = $socketInfo.Sockets
        links = $socketInfo.Links
        socketGroups = @($socketInfo.Groups)
        gems = @($gems)
        implicitMods = @($mods["implicitMods"])
        enchantMods = @($mods["enchantMods"])
        explicitMods = @($mods["explicitMods"])
        craftedMods = @($mods["craftedMods"])
        fracturedMods = @($mods["fracturedMods"])
        utilityMods = @($mods["utilityMods"])
        veiledMods = @($mods["veiledMods"])
        desecratedMods = @($mods["desecratedMods"])
        modsText = @($mods["modsText"])
        properties = @($properties)
        requirements = @($requirements)
        stackSize = [int]$stackSize
        flavourText = $flavourLines
        rawPath = $RawPath
        rawIndex = [int]$RawIndex
    }
}

function ConvertTo-Poe1CnFlavourText {
    <#
    .SYNOPSIS
        Normalise flavourText to a string array with CR characters removed, or null.
    #>
    [CmdletBinding()]
    param(
        $RawItem
    )
    $raw = Get-Poe1CnProp -Object $RawItem -Path "flavourText"
    if ($null -eq $raw) { return $null }
    if ($raw -is [string]) {
        $clean = ([string]$raw).Replace("`r", "").Replace("`n", "").Trim()
        if ($clean.Length -eq 0) { return $null }
        return @($clean)
    }
    $lines = New-Object System.Collections.ArrayList
    foreach ($entry in @($raw)) {
        if ($null -eq $entry) { continue }
        $clean = ([string]$entry).Replace("`r", "").Trim()
        if ($clean.Length -gt 0) { [void]$lines.Add($clean) }
    }
    if ($lines.Count -eq 0) { return $null }
    return @($lines)
}

# ---------------------------------------------------------------------------
# Snapshot directory management
# ---------------------------------------------------------------------------

function New-Poe1CnSnapshot {
    <#
    .SYNOPSIS
        Create (or with -Force recreate) a snapshot directory tree.
    .OUTPUTS
        @{ Id; Dir; RawDir; NormalizedDir }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$SnapshotId = "",
        [switch]$Force
    )
    $id = $SnapshotId.Trim()
    if ($id.Length -eq 0) { $id = New-Poe1CnTimestamp -Format id }
    if ($id -notmatch '^[A-Za-z0-9._-]+$') {
        throw "INVALID_ARGUMENT: SnapshotId may only contain letters, digits, dot, underscore and dash"
    }
    $dir = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $id)
    $rawDir = Join-Poe1CnPath -Root $dir -Relative "raw"
    $normalizedDir = Join-Poe1CnPath -Root $dir -Relative "normalized"
    if ([IO.Directory]::Exists($dir)) {
        if (-not $Force) { throw "SNAPSHOT_EXISTS: " + $id }
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
    }
    [void][IO.Directory]::CreateDirectory($rawDir)
    [void][IO.Directory]::CreateDirectory($normalizedDir)
    return @{ Id = $id; Dir = $dir; RawDir = $rawDir; NormalizedDir = $normalizedDir }
}

function Save-Poe1CnRaw {
    <#
    .SYNOPSIS
        Save one raw endpoint response verbatim (UTF-8, no BOM) under raw/.
    .DESCRIPTION
        CONTRACT 6: raw files are byte-level responses so they can be replayed;
        only a leading UTF-8 BOM is dropped. Name may be "characters", "items",
        "passives", "stash_tabs" or "stash_tab_3" (a trailing .json is accepted).
    .OUTPUTS
        @{ Path; RelativePath; Bytes; Sha256 }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()][AllowEmptyString()][string]$Content
    )
    $cleanName = $Name.Trim()
    if ($cleanName.ToLowerInvariant().EndsWith(".json")) {
        $cleanName = $cleanName.Substring(0, $cleanName.Length - 5)
    }
    if ($cleanName.Length -eq 0 -or $cleanName -notmatch '^[A-Za-z0-9._-]+$') {
        throw "INVALID_ARGUMENT: raw Name may only contain letters, digits, dot, underscore and dash"
    }
    $relative = "raw/" + $cleanName + ".json"
    $path = Join-Poe1CnPath -Root $SnapshotDir -Relative $relative
    $parent = [IO.Path]::GetDirectoryName($path)
    if (-not [string]::IsNullOrEmpty($parent) -and -not [IO.Directory]::Exists($parent)) {
        [void][IO.Directory]::CreateDirectory($parent)
    }
    $text = $Content
    if ($null -eq $text) { $text = "" }
    $text = $text.TrimStart([char]0xFEFF)
    [IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
    $bytes = 0
    $sha = ""
    try {
        $bytes = ([IO.FileInfo]$path).Length
        $sha = Get-Poe1CnSha256File -Path $path
    } catch {
        $bytes = [System.Text.Encoding]::UTF8.GetByteCount($text)
        $sha = Get-Poe1CnSha256 -Text $text
    }
    return @{ Path = $path; RelativePath = $relative; Bytes = $bytes; Sha256 = $sha }
}

function Write-Poe1CnManifest {
    <#
    .SYNOPSIS
        Write raw/manifest.json for a snapshot.
    .OUTPUTS
        Full path of the written manifest file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        $Manifest
    )
    $path = Join-Poe1CnPath -Root $SnapshotDir -Relative "raw/manifest.json"
    [void](Write-Poe1CnJson -Path $path -Data $Manifest)
    return $path
}

function Complete-Poe1CnFailedSnapshot {
    <#
    .SYNOPSIS
        Persist a failed-fetch record and remove the incomplete snapshot tree.
    .DESCRIPTION
        A fetch creates data/snapshots/<id> before the first request, so a network
        failure leaves an empty snapshot directory behind. Tools that pick the
        newest snapshot by directory name (for example the appraisal MCP) would
        then read the empty directory. This copies the manifest to
        data/failed/<id>.json, then deletes the partial snapshot directory.
        Never throws: returns @{ Removed; FailureRecord; SnapshotDir; Error }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        $Manifest
    )
    $out = @{ Removed = $false; FailureRecord = $null; SnapshotDir = $SnapshotDir; Error = $null }
    try {
        $snapshotsRoot = [IO.Path]::GetFullPath((Join-Poe1CnPath -Root $Root -Relative "data/snapshots"))
        $dirFull = [IO.Path]::GetFullPath($SnapshotDir)
        $sep = [string][IO.Path]::DirectorySeparatorChar
        if (-not $dirFull.StartsWith($snapshotsRoot + $sep, [StringComparison]::OrdinalIgnoreCase)) {
            throw ("REFUSED: snapshot dir is outside data/snapshots: " + $dirFull)
        }
        $id = [IO.Path]::GetFileName($dirFull.TrimEnd("\", "/"))
        if ([string]::IsNullOrWhiteSpace($id)) { throw "REFUSED: empty snapshot id" }
        $failedDir = Join-Poe1CnPath -Root $Root -Relative "data/failed"
        if (-not [IO.Directory]::Exists($failedDir)) { [void][IO.Directory]::CreateDirectory($failedDir) }
        $recordPath = Join-Path -Path $failedDir -ChildPath ($id + ".json")
        $payload = [ordered]@{}
        if ($Manifest -is [System.Collections.IDictionary]) {
            foreach ($key in $Manifest.Keys) { $payload[[string]$key] = $Manifest[$key] }
        } elseif ($null -ne $Manifest) {
            foreach ($prop in $Manifest.PSObject.Properties) { $payload[[string]$prop.Name] = $prop.Value }
        }
        $payload["failedFetchRecord"] = $true
        $payload["removedAt"] = Get-Poe1CnNowIso
        [void](Write-Poe1CnJson -Path $recordPath -Data $payload)
        $out.FailureRecord = $recordPath
        if ([IO.Directory]::Exists($dirFull)) {
            Remove-Item -LiteralPath $dirFull -Recurse -Force -ErrorAction Stop
            $out.Removed = $true
        }
    } catch {
        $out.Error = $_.Exception.Message
    }
    return $out
}

function Remove-Poe1CnIncompleteSnapshots {
    <#
    .SYNOPSIS
        Find and remove snapshots left by failed fetches or with no usable data.
    .DESCRIPTION
        A snapshot is incomplete when raw/manifest.json has ok=false, or when
        neither normalized/items.json nor normalized/summary.json exists. The
        manifest (when present) is preserved as data/failed/<id>.json before the
        directory is removed. Returns the affected snapshot ids.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [switch]$DryRun
    )
    $removed = New-Object System.Collections.ArrayList
    $snapshotsRoot = Join-Poe1CnPath -Root $Root -Relative "data/snapshots"
    if (-not [IO.Directory]::Exists($snapshotsRoot)) { return @() }
    $dirs = @(Get-ChildItem -LiteralPath $snapshotsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object Name)
    foreach ($dir in $dirs) {
        $manifestPath = Join-Poe1CnPath -Root $dir.FullName -Relative "raw/manifest.json"
        $manifest = $null
        if ([IO.File]::Exists($manifestPath)) { $manifest = Read-Poe1CnJson -Path $manifestPath }
        $ok = $null
        if ($null -ne $manifest) { $ok = Get-Poe1CnProp -Object $manifest -Path "ok" }
        $itemsPath = Join-Poe1CnPath -Root $dir.FullName -Relative "normalized/items.json"
        $summaryPath = Join-Poe1CnPath -Root $dir.FullName -Relative "normalized/summary.json"
        $hasItems = [IO.File]::Exists($itemsPath)
        $hasSummary = [IO.File]::Exists($summaryPath)
        $incomplete = $false
        if (-not $hasItems -and -not $hasSummary) {
            # Hard-killed or network-failed fetch: the directory has no usable data.
            $incomplete = $true
        } elseif ($null -ne $ok -and $ok -eq $false -and -not $hasItems) {
            # Manifest says failed and there is no normalized item list.
            $incomplete = $true
        }
        if (-not $incomplete) { continue }
        [void]$removed.Add($dir.Name)
        if (-not $DryRun) {
            $result = Complete-Poe1CnFailedSnapshot -Root $Root -SnapshotDir $dir.FullName -Manifest $manifest
            if ($null -ne $result.Error -and ([string]$result.Error).Length -gt 0) {
                Write-Poe1CnLog -Root $Root -Message ("[cleanup] failed to remove incomplete snapshot " + $dir.Name + ": " + [string]$result.Error) -Level Warn -NoConsole
            }
        }
    }
    return @($removed)
}

# ---------------------------------------------------------------------------
# Normalisation: raw -> normalized/items.json + normalized/summary.json
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnNormalized {
    <#
    .SYNOPSIS
        Build normalized/items.json + normalized/summary.json from raw/*.json.
    .DESCRIPTION
        Never throws (CONTRACT 11): missing or unparseable raw files are recorded
        in summary.warnings and the remaining data is still normalised.
        Stash tab metadata may be shorter than numTabs; missing pages get
        name/type/colour = null, hasRawFile = false and a warning.
    .OUTPUTS
        The summary object that was written to normalized/summary.json.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [AllowEmptyString()][string]$AccountName = "",
        [AllowEmptyString()][string]$CharacterName = "",
        [AllowEmptyString()][string]$League = "",
        [AllowEmptyString()][string]$Realm = ""
    )
    $warnings = New-Object System.Collections.ArrayList
    $itemsOut = New-Object System.Collections.ArrayList
    $summary = $null
    try {
        $rawDir = Join-Poe1CnPath -Root $SnapshotDir -Relative "raw"
        $leaf = [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
        $snapshotId = $leaf
        $manifestPath = Join-Poe1CnPath -Root $rawDir -Relative "manifest.json"
        $manifestData = Read-Poe1CnRawJsonSafe -Path $manifestPath
        if ($manifestData.Ok) {
            $manifestId = Get-Poe1CnProp -Object $manifestData.Data -Path "snapshotId"
            if ($null -ne $manifestId -and ([string]$manifestId).Length -gt 0) { $snapshotId = [string]$manifestId }
        }
        $generatedAt = Get-Poe1CnNowIso

        # ---- characters -------------------------------------------------
        $characters = @()
        $charactersSafe = Read-Poe1CnRawJsonSafe -Path (Join-Poe1CnPath -Root $rawDir -Relative "characters.json")
        if (-not $charactersSafe.Ok) {
            [void]$warnings.Add("raw/characters.json missing or unreadable: " + [string]$charactersSafe.Error)
        } elseif ($null -ne $charactersSafe.Data) {
            $characters = @($charactersSafe.Data)
        }

        # ---- items (equipment + inventory) ------------------------------
        $equipmentItems = New-Object System.Collections.ArrayList
        $inventoryItems = New-Object System.Collections.ArrayList
        $characterFromItems = $null
        $inventorySummary = $null
        $itemsSafe = Read-Poe1CnRawJsonSafe -Path (Join-Poe1CnPath -Root $rawDir -Relative "items.json")
        if (-not $itemsSafe.Ok) {
            [void]$warnings.Add("raw/items.json missing or unreadable: " + [string]$itemsSafe.Error)
        } else {
            $rawItems = @(Get-Poe1CnRawItems -RawObject $itemsSafe.Data)
            $rawIndex = 0
            foreach ($rawItem in $rawItems) {
                if ($null -eq $rawItem) { $rawIndex++; continue }
                try {
                    $inventoryId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $rawItem -Path "inventoryId")
                    $slot = Get-Poe1CnEquipmentSlot -InventoryId $inventoryId
                    if ($null -ne $slot) {
                        $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawItem -LocationKind "equipment" -Slot $slot -TabIndex $null -TabName $null -RawPath "raw/items.json" -RawIndex $rawIndex
                        [void]$equipmentItems.Add($item)
                    } elseif ($inventoryId -ieq "PassiveJewels") {
                        $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawItem -LocationKind "tree" -Slot $null -TabIndex $null -TabName $null -RawPath "raw/items.json" -RawIndex $rawIndex
                        [void]$itemsOut.Add($item)
                    } else {
                        $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawItem -LocationKind "inventory" -Slot $null -TabIndex $null -TabName $null -RawPath "raw/items.json" -RawIndex $rawIndex
                        [void]$inventoryItems.Add($item)
                    }
                } catch {
                    [void]$warnings.Add("item parse failed in raw/items.json at index " + $rawIndex)
                }
                $rawIndex++
            }
            $characterFromItems = Get-Poe1CnProp -Object $itemsSafe.Data -Path "character"
            $rawInventory = Get-Poe1CnProp -Object $itemsSafe.Data -Path "inventory"
            if ($null -ne $rawInventory) {
                $inventorySummary = [pscustomobject]@{
                    gold = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $rawInventory -Path "gold")
                    extraColumns = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $rawInventory -Path "extra_columns")
                }
            }
        }
        foreach ($item in $equipmentItems) { [void]$itemsOut.Add($item) }
        foreach ($item in $inventoryItems) { [void]$itemsOut.Add($item) }

        # ---- passives (+ tree jewels) -----------------------------------
        $passiveHashes = @()
        $passiveObject = $null
        $treeItems = New-Object System.Collections.ArrayList
        $passivesSafe = Read-Poe1CnRawJsonSafe -Path (Join-Poe1CnPath -Root $rawDir -Relative "passives.json")
        if (-not $passivesSafe.Ok) {
            [void]$warnings.Add("raw/passives.json missing or unreadable: " + [string]$passivesSafe.Error)
        } else {
            $passiveObject = $passivesSafe.Data
            $hashValue = Get-Poe1CnProp -Object $passiveObject -Path "hashes"
            if ($null -ne $hashValue) { $passiveHashes = @($hashValue) }
            $passiveJewels = Get-Poe1CnProp -Object $passiveObject -Path "items"
            $jewelIndex = 0
            if ($null -ne $passiveJewels) {
                foreach ($rawJewel in @($passiveJewels)) {
                    if ($null -eq $rawJewel) { $jewelIndex++; continue }
                    try {
                        $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawJewel -LocationKind "tree" -Slot $null -TabIndex $null -TabName $null -RawPath "raw/passives.json" -RawIndex $jewelIndex
                        [void]$treeItems.Add($item)
                    } catch {
                        [void]$warnings.Add("tree jewel parse failed in raw/passives.json at index " + $jewelIndex)
                    }
                    $jewelIndex++
                }
            }
            foreach ($item in $treeItems) { [void]$itemsOut.Add($item) }
        }

        # ---- stash tabs -------------------------------------------------
        $tabMetadata = @()
        $numTabs = 0
        $metadataSafe = Read-Poe1CnRawJsonSafe -Path (Join-Poe1CnPath -Root $rawDir -Relative "stash_tabs.json")
        if (-not $metadataSafe.Ok) {
            [void]$warnings.Add("raw/stash_tabs.json missing or unreadable: " + [string]$metadataSafe.Error)
            $fallbackSafe = Read-Poe1CnRawJsonSafe -Path (Join-Poe1CnPath -Root $rawDir -Relative "stash_tab_0.json")
            if ($fallbackSafe.Ok) {
                $metadataSafe = $fallbackSafe
                [void]$warnings.Add("stash tab metadata taken from raw/stash_tab_0.json")
            }
        }
        if ($metadataSafe.Ok -and $null -ne $metadataSafe.Data) {
            $numTabsValue = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $metadataSafe.Data -Path "numTabs")
            if ($null -ne $numTabsValue) { $numTabs = $numTabsValue }
            $tabsValue = Get-Poe1CnProp -Object $metadataSafe.Data -Path "tabs"
            if ($null -ne $tabsValue) { $tabMetadata = @($tabsValue) }
            if ($tabMetadata.Count -gt 0 -and $tabMetadata.Count -lt $numTabs) {
                [void]$warnings.Add("stash tab metadata count " + $tabMetadata.Count + " < numTabs " + $numTabs)
            }
        }
        $tabMetadataMap = @{}
        $maxMetadataIndex = -1
        foreach ($tab in $tabMetadata) {
            if ($null -eq $tab) { continue }
            $index = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $tab -Path "i")
            if ($null -eq $index) { continue }
            $tabMetadataMap[[int]$index] = $tab
            if ([int]$index -gt $maxMetadataIndex) { $maxMetadataIndex = [int]$index }
        }
        # Discover stash tab raw files: raw/stash_tab_<index>.json
        $stashTabItems = New-Object System.Collections.ArrayList
        $stashItemCounts = @{}
        $stashRawIndexes = @{}
        $stashFiles = @()
        if ([IO.Directory]::Exists($rawDir)) {
            foreach ($file in @(Get-ChildItem -LiteralPath $rawDir -File -ErrorAction SilentlyContinue)) {
                if ($file.Name -match '^stash_tab_([0-9]+)\.json$') {
                    $fileIndex = [int]$Matches[1]
                    $stashFiles += @{ Index = $fileIndex; Name = $file.Name }
                }
            }
        }
        $stashFiles = @($stashFiles | Sort-Object { $_.Index })
        foreach ($fileEntry in $stashFiles) {
            $fileIndex = [int]$fileEntry.Index
            $filePath = Join-Poe1CnPath -Root $rawDir -Relative ([string]$fileEntry.Name)
            $tabSafe = Read-Poe1CnRawJsonSafe -Path $filePath
            if (-not $tabSafe.Ok) {
                [void]$warnings.Add("raw/" + [string]$fileEntry.Name + " unreadable: " + [string]$tabSafe.Error)
                continue
            }
            $stashRawIndexes[$fileIndex] = $true
            $tabItems = @(Get-Poe1CnRawItems -RawObject $tabSafe.Data)
            $count = 0
            $rawIndex = 0
            foreach ($rawItem in $tabItems) {
                if ($null -eq $rawItem) { $rawIndex++; continue }
                try {
                    $inventoryId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $rawItem -Path "inventoryId")
                    $tabIndex = $fileIndex
                    if ($inventoryId -match '^Stash([0-9]+)$') {
                        $derived = [int]$Matches[1] - 1
                        if ($derived -ne $fileIndex) {
                            [void]$warnings.Add("stash tab index mismatch in raw/" + [string]$fileEntry.Name + ": inventoryId " + $inventoryId + " implies tab " + $derived)
                        }
                        $tabIndex = $derived
                    }
                    $tabName = $null
                    if ($tabMetadataMap.ContainsKey([int]$tabIndex)) {
                        $tabNameValue = Get-Poe1CnProp -Object $tabMetadataMap[[int]$tabIndex] -Path "n"
                        if ($null -ne $tabNameValue) { $tabName = [string]$tabNameValue }
                    }
                    $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawItem -LocationKind "stash" -Slot $null -TabIndex ([int]$tabIndex) -TabName $tabName -RawPath ("raw/" + [string]$fileEntry.Name) -RawIndex $rawIndex
                    [void]$stashTabItems.Add($item)
                    $count++
                } catch {
                    [void]$warnings.Add("stash item parse failed in raw/" + [string]$fileEntry.Name + " at index " + $rawIndex)
                }
                $rawIndex++
            }
            $stashItemCounts[[int]$fileIndex] = $count
        }
        # Fallback: no page files at all but the tab 0 response carries items.
        if ($stashFiles.Count -eq 0 -and $metadataSafe.Ok -and $null -ne $metadataSafe.Data) {
            $tabZeroItems = @(Get-Poe1CnRawItems -RawObject $metadataSafe.Data)
            if ($tabZeroItems.Count -gt 0) {
                [void]$warnings.Add("no raw/stash_tab_*.json files; items from raw/stash_tabs.json treated as tab 0")
                $rawIndex = 0
                foreach ($rawItem in $tabZeroItems) {
                    if ($null -eq $rawItem) { $rawIndex++; continue }
                    try {
                        $item = ConvertTo-Poe1CnNormalizedItem -RawItem $rawItem -LocationKind "stash" -Slot $null -TabIndex 0 -TabName $null -RawPath "raw/stash_tabs.json" -RawIndex $rawIndex
                        [void]$stashTabItems.Add($item)
                    } catch {
                        [void]$warnings.Add("stash item parse failed in raw/stash_tabs.json at index " + $rawIndex)
                    }
                    $rawIndex++
                }
                $stashItemCounts[0] = $tabZeroItems.Count
                $stashRawIndexes[0] = $true
            }
        }
        if ($numTabs -le 0) {
            $highest = $maxMetadataIndex
            foreach ($fileEntry in $stashFiles) {
                if ([int]$fileEntry.Index -gt $highest) { $highest = [int]$fileEntry.Index }
            }
            $numTabs = $highest + 1
            if ($numTabs -lt 0) { $numTabs = 0 }
        }
        foreach ($item in $stashTabItems) { [void]$itemsOut.Add($item) }

        # ---- stashTabs summary array (all pages 0..numTabs-1) -----------
        $stashTabsSummary = New-Object System.Collections.ArrayList
        for ($index = 0; $index -lt $numTabs; $index++) {
            $metadata = $null
            if ($tabMetadataMap.ContainsKey([int]$index)) { $metadata = $tabMetadataMap[[int]$index] }
            if ($null -eq $metadata) {
                [void]$warnings.Add("stash tab metadata missing for index " + $index)
            }
            $hasRaw = $stashRawIndexes.ContainsKey([int]$index)
            if (-not $hasRaw) {
                [void]$warnings.Add("stash raw file missing for index " + $index)
            }
            $itemCount = 0
            if ($stashItemCounts.ContainsKey([int]$index)) { $itemCount = [int]$stashItemCounts[[int]$index] }
            $tabName = $null
            $tabType = $null
            $tabColour = $null
            $tabHidden = $false
            $tabQuad = $false
            if ($null -ne $metadata) {
                $nameValue = Get-Poe1CnProp -Object $metadata -Path "n"
                if ($null -ne $nameValue) { $tabName = [string]$nameValue }
                $typeValue = Get-Poe1CnProp -Object $metadata -Path "type"
                if ($null -ne $typeValue) { $tabType = [string]$typeValue }
                $tabColour = ConvertTo-Poe1CnColourHex -Colour (Get-Poe1CnProp -Object $metadata -Path "colour")
                $tabHidden = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $metadata -Path "hidden") -Default $false
                # UNVERIFIED: the CN stash tab metadata has no quad flag; infer from quadL if present.
                $quadL = Get-Poe1CnProp -Object $metadata -Path "quadL"
                if ($null -ne $quadL) { $tabQuad = $true }
                $tabQuad = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $metadata -Path "quad") -Default $tabQuad
            }
            [void]$stashTabsSummary.Add([pscustomobject]@{
                index = $index
                name = $tabName
                type = $tabType
                hidden = $tabHidden
                quad = $tabQuad
                itemCount = $itemCount
                colour = $tabColour
                hasRawFile = $hasRaw
            })
        }

        # ---- character / counts / summary -------------------------------
        $characterName = $CharacterName
        $characterLevel = $null
        $characterClass = $null
        $characterLeague = $League
        $lastLoginTime = $null
        $characterSource = $characterFromItems
        if ($null -eq $characterSource -and $characters.Count -gt 0) {
            foreach ($character in $characters) {
                if ($null -eq $character) { continue }
                $nameValue = Get-Poe1CnProp -Object $character -Path "name"
                if ($null -eq $nameValue) { continue }
                if (([string]$nameValue).Length -gt 0) {
                    if ($characterName.Length -eq 0 -or [string]::Equals([string]$nameValue, $characterName, [StringComparison]::Ordinal)) {
                        $characterSource = $character
                        break
                    }
                }
            }
            if ($null -eq $characterSource -and $characters.Count -gt 0) { $characterSource = $characters[0] }
        }
        if ($null -ne $characterSource) {
            $nameValue = Get-Poe1CnProp -Object $characterSource -Path "name"
            if ($null -ne $nameValue -and ([string]$nameValue).Length -gt 0) { $characterName = [string]$nameValue }
            $levelValue = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $characterSource -Path "level")
            if ($null -ne $levelValue) { $characterLevel = $levelValue }
            $classValue = Get-Poe1CnProp -Object $characterSource -Path "class"
            if ($null -ne $classValue) { $characterClass = [string]$classValue }
            $leagueValue = Get-Poe1CnProp -Object $characterSource -Path "league"
            if ($null -ne $leagueValue -and ([string]$leagueValue).Length -gt 0) { $characterLeague = [string]$leagueValue }
            $lastLoginValue = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $characterSource -Path "lastLoginTime")
            if ($null -ne $lastLoginValue) { $lastLoginTime = $lastLoginValue }
        }
        if ($characterName.Length -eq 0) { [void]$warnings.Add("character name unavailable from raw data") }

        $equipmentCount = $equipmentItems.Count
        $inventoryCount = $inventoryItems.Count
        $treeJewelCount = $treeItems.Count
        $stashItemCount = $stashTabItems.Count
        $passiveNodeCount = $passiveHashes.Count
        $counts = [pscustomobject]@{
            characters = $characters.Count
            equipment = $equipmentCount
            inventory = $inventoryCount
            treeJewels = $treeJewelCount
            stashTabs = $numTabs
            stashTabMetadata = $tabMetadata.Count
            stashTabFiles = $stashFiles.Count
            stashItems = $stashItemCount
            totalItems = ($equipmentCount + $inventoryCount + $treeJewelCount + $stashItemCount)
            passiveNodes = $passiveNodeCount
        }

        $equipmentSummary = New-Object System.Collections.ArrayList
        foreach ($item in $equipmentItems) {
            [void]$equipmentSummary.Add([pscustomobject]@{
                slot = $item.slot
                itemKey = $item.itemKey
                name = $item.name
                typeLine = $item.typeLine
                rarity = $item.rarity
                ilvl = $item.ilvl
                links = $item.links
                modsText = @($item.modsText)
            })
        }

        $passiveSummary = [pscustomobject]@{
            nodeCount = $passiveNodeCount
            hashes = @($passiveHashes)
            ascendancy = (Get-Poe1CnProp -Object $passiveObject -Path "ascendancy")
            bandit = (Get-Poe1CnProp -Object $passiveObject -Path "bandit")
            pantheonMajor = (Get-Poe1CnProp -Object $passiveObject -Path "pantheonMajor")
            pantheonMinor = (Get-Poe1CnProp -Object $passiveObject -Path "pantheonMinor")
        }

        $characterSummary = [pscustomobject]@{
            name = $characterName
            level = $characterLevel
            class = $characterClass
            league = $characterLeague
            lastLoginTime = $lastLoginTime
        }

        $itemsDocument = [pscustomobject]@{
            schema = 2
            snapshotId = $snapshotId
            generatedAt = $generatedAt
            items = @($itemsOut)
        }
        $summary = [pscustomobject]@{
            schema = 2
            snapshotId = $snapshotId
            generatedAt = $generatedAt
            accountName = $AccountName
            character = $characterSummary
            inventory = $inventorySummary
            counts = $counts
            equipment = @($equipmentSummary)
            stashTabs = @($stashTabsSummary)
            passives = $passiveSummary
            warnings = @($warnings)
        }
        try {
            [void](Write-Poe1CnJson -Path (Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/items.json") -Data $itemsDocument)
            [void](Write-Poe1CnJson -Path (Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/summary.json") -Data $summary)
        } catch {
            [void]$warnings.Add("failed to write normalized files: " + $_.Exception.Message)
            if ($null -ne $summary) { $summary.warnings = @($warnings) }
        }
    } catch {
        [void]$warnings.Add("normalisation failed: " + $_.Exception.Message)
        $summary = [pscustomobject]@{
            schema = 2
            snapshotId = [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
            generatedAt = (Get-Poe1CnNowIso)
            accountName = $AccountName
            character = [pscustomobject]@{ name = $CharacterName; level = $null; class = $null; league = $League; lastLoginTime = $null }
            inventory = $null
            counts = [pscustomobject]@{ characters = 0; equipment = 0; inventory = 0; treeJewels = 0; stashTabs = 0; stashTabMetadata = 0; stashTabFiles = 0; stashItems = 0; totalItems = 0; passiveNodes = 0 }
            equipment = @()
            stashTabs = @()
            passives = [pscustomobject]@{ nodeCount = 0; hashes = @(); ascendancy = $null; bandit = $null; pantheonMajor = $null; pantheonMinor = $null }
            warnings = @($warnings)
        }
        try {
            $emptyItems = [pscustomobject]@{ schema = 2; snapshotId = $summary.snapshotId; generatedAt = $summary.generatedAt; items = @() }
            [void](Write-Poe1CnJson -Path (Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/items.json") -Data $emptyItems)
            [void](Write-Poe1CnJson -Path (Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/summary.json") -Data $summary)
        } catch {
            # never throw from normalisation
        }
    }
    return $summary
}

# ---------------------------------------------------------------------------
# Location helpers + item diff
# ---------------------------------------------------------------------------

function Get-Poe1CnItemLocation {
    <#
    .SYNOPSIS
        Location object used by history/diff (CONTRACT 9).
    #>
    [CmdletBinding()]
    param(
        $Item
    )
    if ($null -eq $Item) { return $null }
    $kind = [string]$Item.locationKind
    if ($kind -eq "equipment") {
        return [pscustomobject]@{ kind = "equipment"; slot = $Item.slot }
    }
    if ($kind -eq "stash") {
        return [pscustomobject]@{ kind = "stash"; tabIndex = $Item.tabIndex; tabName = $Item.tabName }
    }
    if ($kind -eq "tree") {
        return [pscustomobject]@{ kind = "tree"; inventoryId = "PassiveJewels" }
    }
    return [pscustomobject]@{ kind = "inventory"; inventoryId = $Item.inventoryId }
}

function Get-Poe1CnItemLocationKey {
    <#
    .SYNOPSIS
        Stable string identity of an item location, used for count diffing.
    #>
    [CmdletBinding()]
    param(
        $Item
    )
    if ($null -eq $Item) { return "" }
    $kind = [string]$Item.locationKind
    if ($kind -eq "equipment") { return "equipment:" + [string]$Item.slot }
    if ($kind -eq "stash") { return "stash:" + [string]$Item.tabIndex }
    if ($kind -eq "tree") { return "tree:PassiveJewels" }
    return "inventory:" + [string]$Item.inventoryId
}

function Get-Poe1CnItemEvents {
    <#
    .SYNOPSIS
        Compute appeared/disappeared/moved events between two normalised item lists.
    .DESCRIPTION
        CONTRACT 9: group by itemKey, compare counts of (itemKey, locationKey).
        A single removal + a single addition with the same amount becomes "moved";
        otherwise each side becomes appeared/disappeared with delta = count change.
    #>
    [CmdletBinding()]
    param(
        [object[]]$FromItems = @(),
        [object[]]$ToItems = @(),
        [string]$SnapshotId = "",
        [string]$Time = ""
    )
    $events = New-Object System.Collections.ArrayList
    if ($Time.Length -eq 0) { $Time = Get-Poe1CnNowIso }
    $fromMap = @{}
    $toMap = @{}
    foreach ($item in @($FromItems)) {
        if ($null -eq $item) { continue }
        $key = [string]$item.itemKey
        if ($key.Length -eq 0) { continue }
        $locationKey = Get-Poe1CnItemLocationKey -Item $item
        if (-not $fromMap.ContainsKey($key)) { $fromMap[$key] = @{} }
        $bucket = $fromMap[$key]
        if (-not $bucket.ContainsKey($locationKey)) { $bucket[$locationKey] = @{ Count = 0; Item = $item } }
        $bucket[$locationKey]["Count"] = [int]$bucket[$locationKey]["Count"] + 1
    }
    foreach ($item in @($ToItems)) {
        if ($null -eq $item) { continue }
        $key = [string]$item.itemKey
        if ($key.Length -eq 0) { continue }
        $locationKey = Get-Poe1CnItemLocationKey -Item $item
        if (-not $toMap.ContainsKey($key)) { $toMap[$key] = @{} }
        $bucket = $toMap[$key]
        if (-not $bucket.ContainsKey($locationKey)) { $bucket[$locationKey] = @{ Count = 0; Item = $item } }
        $bucket[$locationKey]["Count"] = [int]$bucket[$locationKey]["Count"] + 1
    }
    $allKeys = New-Object System.Collections.ArrayList
    foreach ($key in $fromMap.Keys) { [void]$allKeys.Add($key) }
    foreach ($key in $toMap.Keys) {
        if (-not $fromMap.ContainsKey($key)) { [void]$allKeys.Add($key) }
    }
    foreach ($key in @($allKeys | Sort-Object)) {
        $fromBucket = $null
        $toBucket = $null
        if ($fromMap.ContainsKey($key)) { $fromBucket = $fromMap[$key] }
        if ($toMap.ContainsKey($key)) { $toBucket = $toMap[$key] }
        $locationKeys = New-Object System.Collections.ArrayList
        if ($null -ne $fromBucket) { foreach ($locationKey in $fromBucket.Keys) { [void]$locationKeys.Add($locationKey) } }
        if ($null -ne $toBucket) {
            foreach ($locationKey in $toBucket.Keys) {
                if (-not ($locationKeys -contains $locationKey)) { [void]$locationKeys.Add($locationKey) }
            }
        }
        $additions = New-Object System.Collections.ArrayList
        $removals = New-Object System.Collections.ArrayList
        foreach ($locationKey in $locationKeys) {
            $fromCount = 0
            $toCount = 0
            $fromItem = $null
            $toItem = $null
            if ($null -ne $fromBucket -and $fromBucket.ContainsKey($locationKey)) {
                $fromCount = [int]$fromBucket[$locationKey]["Count"]
                $fromItem = $fromBucket[$locationKey]["Item"]
            }
            if ($null -ne $toBucket -and $toBucket.ContainsKey($locationKey)) {
                $toCount = [int]$toBucket[$locationKey]["Count"]
                $toItem = $toBucket[$locationKey]["Item"]
            }
            $delta = $toCount - $fromCount
            if ($delta -gt 0) { [void]$additions.Add(@{ Delta = $delta; Item = $toItem; Location = (Get-Poe1CnItemLocation -Item $toItem) }) }
            if ($delta -lt 0) { [void]$removals.Add(@{ Delta = 0 - $delta; Item = $fromItem; Location = (Get-Poe1CnItemLocation -Item $fromItem) }) }
        }
        if ($additions.Count -eq 1 -and $removals.Count -eq 1 -and [int]$additions[0]["Delta"] -eq [int]$removals[0]["Delta"]) {
            $source = $removals[0]["Item"]
            $target = $additions[0]["Item"]
            [void]$events.Add([pscustomobject]@{
                snapshotId = $SnapshotId
                time = $Time
                event = "moved"
                itemKey = $key
                name = (ConvertTo-Poe1CnEmptyString -Value $target.name)
                typeLine = (ConvertTo-Poe1CnEmptyString -Value $target.typeLine)
                rarity = (ConvertTo-Poe1CnEmptyString -Value $target.rarity)
                ilvl = $target.ilvl
                from = $removals[0]["Location"]
                to = $additions[0]["Location"]
                delta = [int]$additions[0]["Delta"]
            })
            continue
        }
        foreach ($addition in $additions) {
            $item = $addition["Item"]
            [void]$events.Add([pscustomobject]@{
                snapshotId = $SnapshotId
                time = $Time
                event = "appeared"
                itemKey = $key
                name = (ConvertTo-Poe1CnEmptyString -Value $item.name)
                typeLine = (ConvertTo-Poe1CnEmptyString -Value $item.typeLine)
                rarity = (ConvertTo-Poe1CnEmptyString -Value $item.rarity)
                ilvl = $item.ilvl
                from = $null
                to = $addition["Location"]
                delta = [int]$addition["Delta"]
            })
        }
        foreach ($removal in $removals) {
            $item = $removal["Item"]
            [void]$events.Add([pscustomobject]@{
                snapshotId = $SnapshotId
                time = $Time
                event = "disappeared"
                itemKey = $key
                name = (ConvertTo-Poe1CnEmptyString -Value $item.name)
                typeLine = (ConvertTo-Poe1CnEmptyString -Value $item.typeLine)
                rarity = (ConvertTo-Poe1CnEmptyString -Value $item.rarity)
                ilvl = $item.ilvl
                from = $removal["Location"]
                to = $null
                delta = [int]$removal["Delta"]
            })
        }
    }
    return @($events)
}

# ---------------------------------------------------------------------------
# History
# ---------------------------------------------------------------------------

function Get-Poe1CnJsonlLastSnapshotId {
    <#
    .SYNOPSIS
        Read the snapshotId of the last non-empty line of a JSONL file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not [IO.File]::Exists($Path)) { return $null }
    try {
        $lines = @([IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8))
    } catch {
        return $null
    }
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
        $line = $lines[$i].Trim()
        if ($line.Length -eq 0) { continue }
        try {
            $data = ConvertFrom-Poe1CnJsonText -Text $line
            $id = Get-Poe1CnProp -Object $data -Path "snapshotId"
            if ($null -ne $id) { return [string]$id }
        } catch {
            return $null
        }
        return $null
    }
    return $null
}

function Add-Poe1CnHistory {
    <#
    .SYNOPSIS
        Append one character history line and item change events for a snapshot.
    .DESCRIPTION
        CONTRACT 9: the first successful snapshot only writes the character line.
        Later snapshots are diffed against the previous ok snapshot from
        data/index.json. The append is idempotent per snapshotId.
    .OUTPUTS
        @{ CharacterLine; Events }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $historyDir = Join-Poe1CnPath -Root $Root -Relative "data/history"
    if (-not [IO.Directory]::Exists($historyDir)) { [void][IO.Directory]::CreateDirectory($historyDir) }
    $characterPath = Join-Path -Path $historyDir -ChildPath "character.jsonl"
    $itemsPath = Join-Path -Path $historyDir -ChildPath "items.jsonl"
    $result = @{ CharacterLine = $null; Events = @() }
    $summaryPath = Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/summary.json"
    $summary = Read-Poe1CnJson -Path $summaryPath
    if ($null -eq $summary) {
        Write-Poe1CnLog -Root $Root -Message "[history] normalized/summary.json missing; history not updated" -Level Warn -NoConsole
        return $result
    }
    $snapshotId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $summary -Path "snapshotId")
    if ($snapshotId.Length -eq 0) {
        $snapshotId = [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
    }
    $time = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $summary -Path "generatedAt")
    if ($time.Length -eq 0) { $time = Get-Poe1CnNowIso }
    $character = Get-Poe1CnProp -Object $summary -Path "character"
    $characterName = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $character -Path "name")
    $level = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $character -Path "level")
    $className = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $character -Path "class")
    $league = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $character -Path "league")
    $equipmentKeys = @{}
    $equipment = Get-Poe1CnProp -Object $summary -Path "equipment"
    if ($null -ne $equipment) {
        foreach ($entry in @($equipment)) {
            if ($null -eq $entry) { continue }
            $slot = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $entry -Path "slot")
            $itemKey = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $entry -Path "itemKey")
            if ($slot.Length -eq 0 -or $itemKey.Length -eq 0) { continue }
            if (-not $equipmentKeys.ContainsKey($slot)) { $equipmentKeys[$slot] = $itemKey }
        }
    }
    $counts = Get-Poe1CnProp -Object $summary -Path "counts"
    $inventoryCount = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $counts -Path "inventory")
    $stashItemCount = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $counts -Path "stashItems")
    $passiveNodeCount = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $counts -Path "passiveNodes")
    if ($null -eq $inventoryCount) { $inventoryCount = 0 }
    if ($null -eq $stashItemCount) { $stashItemCount = 0 }
    if ($null -eq $passiveNodeCount) { $passiveNodeCount = 0 }
    $characterLine = [pscustomobject]@{
        snapshotId = $snapshotId
        time = $time
        characterName = $characterName
        level = $level
        className = $className
        league = $league
        equipmentKeys = $equipmentKeys
        inventoryCount = [int]$inventoryCount
        stashItemCount = [int]$stashItemCount
        passiveNodeCount = [int]$passiveNodeCount
    }
    $result.CharacterLine = $characterLine
    try {
        $lastId = Get-Poe1CnJsonlLastSnapshotId -Path $characterPath
        if (-not [string]::Equals($lastId, $snapshotId, [StringComparison]::Ordinal)) {
            $line = ConvertTo-Poe1CnJsonText -Data $characterLine -Compress
            [IO.File]::AppendAllText($characterPath, $line + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
        }
    } catch {
        Write-Poe1CnLog -Root $Root -Message ("[history] character append failed: " + $_.Exception.Message) -Level Warn -NoConsole
    }

    # ---- item events vs the previous ok snapshot -----------------------
    $events = @()
    $currentItems = @()
    $itemsDocument = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/items.json")
    if ($null -ne $itemsDocument) {
        $itemsValue = Get-Poe1CnProp -Object $itemsDocument -Path "items"
        if ($null -ne $itemsValue) { $currentItems = @($itemsValue) }
    }
    $previousId = $null
    try {
        $index = Get-Poe1CnSnapshotIndex -Root $Root
        $snapshots = @()
        $snapshotsValue = Get-Poe1CnProp -Object $index -Path "snapshots"
        if ($null -ne $snapshotsValue) { $snapshots = @($snapshotsValue) }
        $candidates = New-Object System.Collections.ArrayList
        foreach ($entry in $snapshots) {
            if ($null -eq $entry) { continue }
            $entryId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $entry -Path "snapshotId")
            $entryOk = ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $false
            if ($entryId.Length -eq 0 -or -not $entryOk) { continue }
            if ([string]::Equals($entryId, $snapshotId, [StringComparison]::Ordinal)) { continue }
            # Diff only within the same character channel. Otherwise fetching an
            # alt would emit thousands of bogus appeared/disappeared events.
            if ($characterName.Length -gt 0) {
                $entryCharacter = Get-Poe1CnEntryCharacterName -Root $Root -Entry $entry
                if ($entryCharacter.Length -gt 0 -and -not [string]::Equals($entryCharacter, $characterName, [StringComparison]::Ordinal)) { continue }
            }
            if ([string]::CompareOrdinal($entryId, $snapshotId) -lt 0) { [void]$candidates.Add($entryId) }
        }
        if ($candidates.Count -gt 0) {
            $previousId = [string]$candidates[$candidates.Count - 1]
        }
    } catch {
        Write-Poe1CnLog -Root $Root -Message ("[history] index read failed: " + $_.Exception.Message) -Level Warn -NoConsole
    }
    if ($null -ne $previousId) {
        $previousDir = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $previousId)
        if ([IO.Directory]::Exists($previousDir)) {
            $previousDocument = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $previousDir -Relative "normalized/items.json")
            if ($null -ne $previousDocument) {
                $previousItemsValue = Get-Poe1CnProp -Object $previousDocument -Path "items"
                $previousItems = @()
                if ($null -ne $previousItemsValue) { $previousItems = @($previousItemsValue) }
                $events = @(Get-Poe1CnItemEvents -FromItems $previousItems -ToItems $currentItems -SnapshotId $snapshotId -Time $time)
            }
        } else {
            Write-Poe1CnLog -Root $Root -Message ("[history] previous snapshot dir missing: " + $previousId) -Level Warn -NoConsole
        }
    }
    $result.Events = @($events)
    if ($events.Count -gt 0) {
        try {
            $lastItemsId = Get-Poe1CnJsonlLastSnapshotId -Path $itemsPath
            if (-not [string]::Equals($lastItemsId, $snapshotId, [StringComparison]::Ordinal)) {
                $builder = New-Object System.Text.StringBuilder
                foreach ($event in $events) {
                    [void]$builder.Append((ConvertTo-Poe1CnJsonText -Data $event -Compress))
                    [void]$builder.Append([Environment]::NewLine)
                }
                [IO.File]::AppendAllText($itemsPath, $builder.ToString(), (New-Object System.Text.UTF8Encoding($false)))
            }
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[history] items append failed: " + $_.Exception.Message) -Level Warn -NoConsole
        }
    }
    return $result
}

# ---------------------------------------------------------------------------
# Index / latest / list
# ---------------------------------------------------------------------------

function Get-Poe1CnSnapshotIndex {
    <#
    .SYNOPSIS
        Read data/index.json. Returns @{schema; snapshots; latestByCharacter}
        even when the file is missing (latestByCharacter may be empty).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $path = Join-Poe1CnPath -Root $Root -Relative "data/index.json"
    $data = $null
    if ([IO.File]::Exists($path)) {
        try {
            $data = Read-Poe1CnJson -Path $path
        } catch {
            $data = $null
        }
    }
    $snapshots = @()
    $latestByCharacter = @{}
    if ($null -ne $data) {
        $value = Get-Poe1CnProp -Object $data -Path "snapshots"
        if ($null -ne $value) { $snapshots = @($value) }
        $charValue = Get-Poe1CnProp -Object $data -Path "latestByCharacter"
        if ($null -ne $charValue) {
            if ($charValue -is [System.Collections.IDictionary]) {
                foreach ($key in $charValue.Keys) {
                    $text = ConvertTo-Poe1CnEmptyString -Value $charValue[$key]
                    if ($text.Length -gt 0) { $latestByCharacter[[string]$key] = $text }
                }
            } else {
                foreach ($prop in $charValue.PSObject.Properties) {
                    $text = ConvertTo-Poe1CnEmptyString -Value $prop.Value
                    if ($text.Length -gt 0) { $latestByCharacter[[string]$prop.Name] = $text }
                }
            }
        }
    }
    return [pscustomobject]@{
        schema = 2
        snapshots = @($snapshots)
        latestByCharacter = $latestByCharacter
    }
}

function Get-Poe1CnEntryCharacterName {
    <#
    .SYNOPSIS
        Character name of an index entry; falls back to the snapshot manifest
        for entries written before characterName was stored in the index.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Entry
    )
    if ($null -eq $Entry) { return "" }
    $name = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $Entry -Path "characterName")
    if ($name.Length -gt 0) { return $name }
    $snapshotId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $Entry -Path "snapshotId")
    if ($snapshotId.Length -eq 0) { return "" }
    $manifestPath = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $snapshotId + "/raw/manifest.json")
    if ([IO.File]::Exists($manifestPath)) {
        try {
            $manifest = Read-Poe1CnJson -Path $manifestPath
            $name = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $manifest -Path "characterName")
        } catch {
            $name = ""
        }
    }
    return $name
}

function Write-Poe1CnIndexDocument {
    <#
    .SYNOPSIS
        Write data/index.json + data/latest.txt from a set of entries.
    .DESCRIPTION
        Maintains a per-character channel map (latestByCharacter). latest.txt is
        the newest snapshot of the *primary* character, not simply the newest
        snapshot overall, so fetching an alt does not move the global pointer used
        by appraisal/report/diagnostics tools.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)]$Entries,
        [AllowEmptyString()][string]$PrimaryCharacter = ""
    )
    $list = New-Object System.Collections.ArrayList
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry) { continue }
        $hash = ConvertTo-Poe1CnStoreHashtable -Source $entry
        $id = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $entry -Path "snapshotId")
        if ($id.Length -eq 0) { continue }
        $hash["snapshotId"] = $id
        if (-not $hash.ContainsKey("ok")) { $hash["ok"] = $false }
        $hash["ok"] = ConvertTo-Poe1CnBoolValue -Value $hash["ok"] -Default $false
        [void]$list.Add($hash)
    }
    $sorted = @($list | Sort-Object { [string]$_["snapshotId"] })

    # Recompute the per-character channel map from successful entries, then keep
    # old channels whose target snapshot still exists (entries written before
    # characterName was stored have no characterName; their manifest is used).
    $latestByCharacter = @{}
    $existing = Get-Poe1CnSnapshotIndex -Root $Root
    foreach ($key in $existing.latestByCharacter.Keys) {
        $targetId = [string]$existing.latestByCharacter[$key]
        $stillThere = $false
        foreach ($item in $sorted) {
            if ([string]::Equals([string]$item["snapshotId"], $targetId, [StringComparison]::Ordinal)) { $stillThere = $true; break }
        }
        if ($stillThere) { $latestByCharacter[[string]$key] = $targetId }
    }
    foreach ($item in $sorted) {
        if (-not (ConvertTo-Poe1CnBoolValue -Value $item["ok"] -Default $false)) { continue }
        $name = Get-Poe1CnEntryCharacterName -Root $Root -Entry $item
        if ($name.Length -gt 0) { $latestByCharacter[$name] = [string]$item["snapshotId"] }
    }

    # Primary channel: explicit argument > character of the current latest.txt >
    # character of the newest successful entry.
    $currentLatestId = ""
    $latestPath = Join-Poe1CnPath -Root $Root -Relative "data/latest.txt"
    if ([IO.File]::Exists($latestPath)) {
        try { $currentLatestId = [IO.File]::ReadAllText($latestPath, [System.Text.Encoding]::UTF8).Trim() } catch { $currentLatestId = "" }
    }
    $primary = $PrimaryCharacter
    if ($primary.Length -eq 0 -and $currentLatestId.Length -gt 0) {
        foreach ($item in $sorted) {
            if ([string]::Equals([string]$item["snapshotId"], $currentLatestId, [StringComparison]::Ordinal)) {
                $primary = Get-Poe1CnEntryCharacterName -Root $Root -Entry $item
                break
            }
        }
    }
    if ($primary.Length -eq 0) {
        for ($i = $sorted.Count - 1; $i -ge 0; $i--) {
            if (-not (ConvertTo-Poe1CnBoolValue -Value $sorted[$i]["ok"] -Default $false)) { continue }
            $primary = Get-Poe1CnEntryCharacterName -Root $Root -Entry $sorted[$i]
            if ($primary.Length -gt 0) { break }
        }
    }
    $latestId = $null
    if ($primary.Length -gt 0 -and $latestByCharacter.ContainsKey($primary)) {
        $latestId = [string]$latestByCharacter[$primary]
    } elseif ($primary.Length -gt 0 -and $currentLatestId.Length -gt 0) {
        # Primary character exists but has no snapshot yet: keep the current
        # global pointer instead of letting the alt become latest.txt.
        foreach ($item in $sorted) {
            if ([string]::Equals([string]$item["snapshotId"], $currentLatestId, [StringComparison]::Ordinal)) {
                if (ConvertTo-Poe1CnBoolValue -Value $item["ok"] -Default $false) { $latestId = $currentLatestId }
                break
            }
        }
    }
    if ($null -eq $latestId) {
        for ($i = $sorted.Count - 1; $i -ge 0; $i--) {
            if (ConvertTo-Poe1CnBoolValue -Value $sorted[$i]["ok"] -Default $false) { $latestId = [string]$sorted[$i]["snapshotId"]; break }
        }
    }

    $document = [pscustomobject]@{
        schema = 2
        snapshots = @($sorted)
        latestByCharacter = $latestByCharacter
    }
    [void](Write-Poe1CnJson -Path (Join-Poe1CnPath -Root $Root -Relative "data/index.json") -Data $document)
    if ($null -ne $latestId -and ([string]$latestId).Length -gt 0) {
        [IO.File]::WriteAllText($latestPath, [string]$latestId + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    } elseif ([IO.File]::Exists($latestPath)) {
        [IO.File]::Delete($latestPath)
    }
    return $document
}

function Add-Poe1CnIndexEntry {
    <#
    .SYNOPSIS
        Insert/replace one snapshot entry in data/index.json, refresh
        latestByCharacter and latest.txt (primary character channel).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Entry,
        [AllowEmptyString()][string]$PrimaryCharacter = ""
    )
    if ($null -eq $Entry) { throw "INVALID_ARGUMENT: Entry is required" }
    $entryHash = ConvertTo-Poe1CnStoreHashtable -Source $Entry
    $snapshotId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $Entry -Path "snapshotId")
    if ($snapshotId.Length -eq 0) { throw "INVALID_ARGUMENT: Entry.snapshotId is required" }
    $entryHash["snapshotId"] = $snapshotId
    if (-not $entryHash.ContainsKey("startedAt")) { $entryHash["startedAt"] = $null }
    if (-not $entryHash.ContainsKey("finishedAt")) { $entryHash["finishedAt"] = $null }
    if (-not $entryHash.ContainsKey("ok")) { $entryHash["ok"] = $false }
    $entryHash["ok"] = ConvertTo-Poe1CnBoolValue -Value $entryHash["ok"] -Default $false
    if (-not $entryHash.ContainsKey("counts") -or $null -eq $entryHash["counts"]) {
        $entryHash["counts"] = @{}
    } else {
        $entryHash["counts"] = ConvertTo-Poe1CnStoreHashtable -Source $entryHash["counts"]
    }
    if (-not $entryHash.ContainsKey("errors") -or $null -eq $entryHash["errors"]) {
        $entryHash["errors"] = @()
    } else {
        $entryHash["errors"] = @($entryHash["errors"])
    }
    $index = Get-Poe1CnSnapshotIndex -Root $Root
    $list = New-Object System.Collections.ArrayList
    foreach ($existing in @($index.snapshots)) {
        if ($null -eq $existing) { continue }
        $existingId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $existing -Path "snapshotId")
        if ([string]::Equals($existingId, $snapshotId, [StringComparison]::Ordinal)) { continue }
        [void]$list.Add((ConvertTo-Poe1CnStoreHashtable -Source $existing))
    }
    [void]$list.Add($entryHash)
    return (Write-Poe1CnIndexDocument -Root $Root -Entries @($list) -PrimaryCharacter $PrimaryCharacter)
}

function Get-Poe1CnSnapshotList {
    <#
    .SYNOPSIS
        Return index entries newest-first.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [int]$Limit = 50
    )
    $index = Get-Poe1CnSnapshotIndex -Root $Root
    $entries = @($index.snapshots)
    $sorted = @($entries | Sort-Object { [string](Get-Poe1CnProp -Object $_ -Path "snapshotId") })
    $reversed = New-Object System.Collections.ArrayList
    for ($i = $sorted.Count - 1; $i -ge 0; $i--) { [void]$reversed.Add($sorted[$i]) }
    if ($Limit -gt 0 -and $reversed.Count -gt $Limit) {
        return @($reversed.GetRange(0, $Limit))
    }
    return @($reversed)
}

function Get-Poe1CnSnapshotDir {
    <#
    .SYNOPSIS
        Resolve a snapshot directory by id or by "latest".
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotId
    )
    $id = $SnapshotId.Trim()
    if ([string]::Equals($id, "latest", [StringComparison]::OrdinalIgnoreCase)) {
        $latestPath = Join-Poe1CnPath -Root $Root -Relative "data/latest.txt"
        if ([IO.File]::Exists($latestPath)) {
            try {
                $id = [IO.File]::ReadAllText($latestPath, [System.Text.Encoding]::UTF8).Trim()
            } catch {
                $id = ""
            }
        } else {
            $id = ""
        }
        if ($id.Length -eq 0) {
            $latest = Get-Poe1CnLatestSnapshot -Root $Root
            if ($null -ne $latest) { $id = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $latest -Path "snapshotId") }
        }
        if ($id.Length -eq 0) { throw "NO_SNAPSHOT: no snapshot available" }
    }
    if ($id -notmatch '^[A-Za-z0-9._-]+$') { throw "SNAPSHOT_NOT_FOUND: invalid snapshot id" }
    $dir = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $id)
    if (-not [IO.Directory]::Exists($dir)) { throw "SNAPSHOT_NOT_FOUND: " + $id }
    return $dir
}

function Get-Poe1CnLatestSnapshot {
    <#
    .SYNOPSIS
        Latest ok snapshot, optionally for one character channel.
    .DESCRIPTION
        Without -CharacterName this honors data/latest.txt (the primary character
        channel) and falls back to the newest ok entry. With -CharacterName it
        uses index.latestByCharacter, then scans entries newest-first.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$CharacterName = ""
    )
    $index = Get-Poe1CnSnapshotIndex -Root $Root
    $entries = @($index.snapshots | Sort-Object { [string](Get-Poe1CnProp -Object $_ -Path "snapshotId") })
    if ($CharacterName.Length -gt 0) {
        $mappedId = ""
        if ($index.latestByCharacter.ContainsKey($CharacterName)) { $mappedId = [string]$index.latestByCharacter[$CharacterName] }
        if ($mappedId.Length -gt 0) {
            foreach ($entry in $entries) {
                if (-not [string]::Equals([string](Get-Poe1CnProp -Object $entry -Path "snapshotId"), $mappedId, [StringComparison]::Ordinal)) { continue }
                if (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $false) { return $entry }
            }
        }
        for ($i = $entries.Count - 1; $i -ge 0; $i--) {
            $entry = $entries[$i]
            if (-not (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $false)) { continue }
            if ([string]::Equals((Get-Poe1CnEntryCharacterName -Root $Root -Entry $entry), $CharacterName, [StringComparison]::Ordinal)) { return $entry }
        }
        return $null
    }
    $latestPath = Join-Poe1CnPath -Root $Root -Relative "data/latest.txt"
    if ([IO.File]::Exists($latestPath)) {
        try {
            $latestId = [IO.File]::ReadAllText($latestPath, [System.Text.Encoding]::UTF8).Trim()
        } catch {
            $latestId = ""
        }
        if ($latestId.Length -gt 0) {
            foreach ($entry in $entries) {
                if (-not [string]::Equals([string](Get-Poe1CnProp -Object $entry -Path "snapshotId"), $latestId, [StringComparison]::Ordinal)) { continue }
                if (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $false) { return $entry }
            }
        }
    }
    $latest = $null
    foreach ($entry in $entries) {
        if ($null -eq $entry) { continue }
        if (ConvertTo-Poe1CnBoolValue -Value (Get-Poe1CnProp -Object $entry -Path "ok") -Default $false) { $latest = $entry }
    }
    return $latest
}

# ---------------------------------------------------------------------------
# Snapshot comparison (CONTRACT 9)
# ---------------------------------------------------------------------------

function Read-Poe1CnNormalizedItemsFromDir {
    <#
    .SYNOPSIS
        Read normalized/items.json of a snapshot dir; returns @() when absent.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    if (-not [IO.Directory]::Exists($SnapshotDir)) { return @() }
    $path = Join-Poe1CnPath -Root $SnapshotDir -Relative "normalized/items.json"
    if (-not [IO.File]::Exists($path)) { return @() }
    try {
        $document = Read-Poe1CnJson -Path $path
        $items = Get-Poe1CnProp -Object $document -Path "items"
        if ($null -eq $items) { return @() }
        return @($items)
    } catch {
        return @()
    }
}

function Get-Poe1CnItemSummaryObject {
    <#
    .SYNOPSIS
        Small item descriptor used by Added/Removed entries.
    #>
    [CmdletBinding()]
    param(
        $Item,
        [int]$Delta = 1
    )
    $location = Get-Poe1CnItemLocation -Item $Item
    return [pscustomobject]@{
        itemKey = (ConvertTo-Poe1CnEmptyString -Value $Item.itemKey)
        name = (ConvertTo-Poe1CnEmptyString -Value $Item.name)
        typeLine = (ConvertTo-Poe1CnEmptyString -Value $Item.typeLine)
        rarity = (ConvertTo-Poe1CnEmptyString -Value $Item.rarity)
        ilvl = $Item.ilvl
        locationKind = (ConvertTo-Poe1CnEmptyString -Value $Item.locationKind)
        location = $location
        delta = $Delta
    }
}

function Compare-Poe1CnSnapshots {
    <#
    .SYNOPSIS
        Compare two snapshots through their normalized item indexes.
    .DESCRIPTION
        CONTRACT 9 return shape:
          Equipment : [ {slot, from, to} ]            changed equipment slots
          Inventory : [ {inventoryId, fromCount, toCount, delta} ]
          Stash     : [ {tabIndex, tabName, fromCount, toCount, delta} ]
          Added     : [ {itemKey,name,typeLine,rarity,ilvl,locationKind,location,delta} ]
          Removed   : same shape as Added
          Changed   : [ {itemKey,name,typeLine,rarity,ilvl,from,to} ] (location changes)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$FromDir,
        [Parameter(Mandatory = $true)][string]$ToDir
    )
    $fromItems = @(Read-Poe1CnNormalizedItemsFromDir -SnapshotDir $FromDir)
    $toItems = @(Read-Poe1CnNormalizedItemsFromDir -SnapshotDir $ToDir)
    $emptyResult = @{
        Equipment = @()
        Inventory = @()
        Stash = @()
        Added = @()
        Removed = @()
        Changed = @()
    }
    if ($fromItems.Count -eq 0 -and $toItems.Count -eq 0) { return $emptyResult }

    # ---- group by location for equipment/inventory/stash ----------------
    $fromEquipment = @{}
    $toEquipment = @{}
    $fromInventory = @{}
    $toInventory = @{}
    $fromStash = @{}
    $toStash = @{}
    $fromByKey = @{}
    $toByKey = @{}
    foreach ($item in $fromItems) {
        if ($null -eq $item) { continue }
        $kind = [string]$item.locationKind
        if ($kind -eq "equipment") {
            $slot = [string]$item.slot
            if (-not $fromEquipment.ContainsKey($slot)) { $fromEquipment[$slot] = New-Object System.Collections.ArrayList }
            [void]$fromEquipment[$slot].Add($item)
        } elseif ($kind -eq "stash") {
            $tabIndex = ConvertTo-Poe1CnIntValue -Value $item.tabIndex
            if ($null -eq $tabIndex) { $tabIndex = -1 }
            if (-not $fromStash.ContainsKey([string]$tabIndex)) {
                $fromStash[[string]$tabIndex] = @{ Count = 0; TabName = $item.tabName; Items = New-Object System.Collections.ArrayList }
            }
            $fromStash[[string]$tabIndex]["Count"] = [int]$fromStash[[string]$tabIndex]["Count"] + 1
            if ($null -eq $fromStash[[string]$tabIndex]["TabName"] -and $null -ne $item.tabName) {
                $fromStash[[string]$tabIndex]["TabName"] = $item.tabName
            }
        } elseif ($kind -eq "inventory") {
            $inventoryId = ConvertTo-Poe1CnEmptyString -Value $item.inventoryId
            if (-not $fromInventory.ContainsKey($inventoryId)) { $fromInventory[$inventoryId] = 0 }
            $fromInventory[$inventoryId] = [int]$fromInventory[$inventoryId] + 1
        }
        $key = ConvertTo-Poe1CnEmptyString -Value $item.itemKey
        if ($key.Length -gt 0) {
            if (-not $fromByKey.ContainsKey($key)) { $fromByKey[$key] = New-Object System.Collections.ArrayList }
            [void]$fromByKey[$key].Add($item)
        }
    }
    foreach ($item in $toItems) {
        if ($null -eq $item) { continue }
        $kind = [string]$item.locationKind
        if ($kind -eq "equipment") {
            $slot = [string]$item.slot
            if (-not $toEquipment.ContainsKey($slot)) { $toEquipment[$slot] = New-Object System.Collections.ArrayList }
            [void]$toEquipment[$slot].Add($item)
        } elseif ($kind -eq "stash") {
            $tabIndex = ConvertTo-Poe1CnIntValue -Value $item.tabIndex
            if ($null -eq $tabIndex) { $tabIndex = -1 }
            if (-not $toStash.ContainsKey([string]$tabIndex)) {
                $toStash[[string]$tabIndex] = @{ Count = 0; TabName = $item.tabName }
            }
            $toStash[[string]$tabIndex]["Count"] = [int]$toStash[[string]$tabIndex]["Count"] + 1
            if ($null -eq $toStash[[string]$tabIndex]["TabName"] -and $null -ne $item.tabName) {
                $toStash[[string]$tabIndex]["TabName"] = $item.tabName
            }
        } elseif ($kind -eq "inventory") {
            $inventoryId = ConvertTo-Poe1CnEmptyString -Value $item.inventoryId
            if (-not $toInventory.ContainsKey($inventoryId)) { $toInventory[$inventoryId] = 0 }
            $toInventory[$inventoryId] = [int]$toInventory[$inventoryId] + 1
        }
        $key = ConvertTo-Poe1CnEmptyString -Value $item.itemKey
        if ($key.Length -gt 0) {
            if (-not $toByKey.ContainsKey($key)) { $toByKey[$key] = New-Object System.Collections.ArrayList }
            [void]$toByKey[$key].Add($item)
        }
    }

    # ---- equipment slot changes ----------------------------------------
    $equipmentChanges = New-Object System.Collections.ArrayList
    $slots = New-Object System.Collections.ArrayList
    foreach ($slot in $fromEquipment.Keys) { [void]$slots.Add($slot) }
    foreach ($slot in $toEquipment.Keys) { if (-not ($slots -contains $slot)) { [void]$slots.Add($slot) } }
    foreach ($slot in @($slots | Sort-Object)) {
        $fromList = @()
        $toList = @()
        if ($fromEquipment.ContainsKey($slot)) { $fromList = @($fromEquipment[$slot]) }
        if ($toEquipment.ContainsKey($slot)) { $toList = @($toEquipment[$slot]) }
        $fromKeys = @($fromList | ForEach-Object { [string]$_.itemKey } | Sort-Object)
        $toKeys = @($toList | ForEach-Object { [string]$_.itemKey } | Sort-Object)
        if (($fromKeys -join "`n") -eq ($toKeys -join "`n")) { continue }
        $fromItem = $null
        $toItem = $null
        if ($fromList.Count -gt 0) { $fromItem = $fromList[0] }
        if ($toList.Count -gt 0) { $toItem = $toList[0] }
        $fromSummary = $null
        $toSummary = $null
        if ($null -ne $fromItem) { $fromSummary = Get-Poe1CnItemSummaryObject -Item $fromItem -Delta 0 }
        if ($null -ne $toItem) { $toSummary = Get-Poe1CnItemSummaryObject -Item $toItem -Delta 0 }
        [void]$equipmentChanges.Add([pscustomobject]@{ slot = $slot; from = $fromSummary; to = $toSummary })
    }

    # ---- inventory count changes ---------------------------------------
    $inventoryChanges = New-Object System.Collections.ArrayList
    $inventoryIds = New-Object System.Collections.ArrayList
    foreach ($id in $fromInventory.Keys) { [void]$inventoryIds.Add($id) }
    foreach ($id in $toInventory.Keys) { if (-not ($inventoryIds -contains $id)) { [void]$inventoryIds.Add($id) } }
    foreach ($id in @($inventoryIds | Sort-Object)) {
        $fromCount = 0
        $toCount = 0
        if ($fromInventory.ContainsKey($id)) { $fromCount = [int]$fromInventory[$id] }
        if ($toInventory.ContainsKey($id)) { $toCount = [int]$toInventory[$id] }
        if ($fromCount -eq $toCount) { continue }
        [void]$inventoryChanges.Add([pscustomobject]@{
            inventoryId = $id
            fromCount = $fromCount
            toCount = $toCount
            delta = ($toCount - $fromCount)
        })
    }

    # ---- stash count changes -------------------------------------------
    $stashChanges = New-Object System.Collections.ArrayList
    $tabIndexes = New-Object System.Collections.ArrayList
    foreach ($tabKey in $fromStash.Keys) { [void]$tabIndexes.Add($tabKey) }
    foreach ($tabKey in $toStash.Keys) { if (-not ($tabIndexes -contains $tabKey)) { [void]$tabIndexes.Add($tabKey) } }
    foreach ($tabKey in @($tabIndexes | Sort-Object { [int]$_ })) {
        $fromCount = 0
        $toCount = 0
        $tabName = $null
        if ($fromStash.ContainsKey($tabKey)) {
            $fromCount = [int]$fromStash[$tabKey]["Count"]
            $tabName = $fromStash[$tabKey]["TabName"]
        }
        if ($toStash.ContainsKey($tabKey)) {
            $toCount = [int]$toStash[$tabKey]["Count"]
            if ($null -ne $toStash[$tabKey]["TabName"]) { $tabName = $toStash[$tabKey]["TabName"] }
        }
        if ($fromCount -eq $toCount) { continue }
        [void]$stashChanges.Add([pscustomobject]@{
            tabIndex = [int]$tabKey
            tabName = $tabName
            fromCount = $fromCount
            toCount = $toCount
            delta = ($toCount - $fromCount)
        })
    }

    # ---- added / removed / changed by itemKey --------------------------
    $added = New-Object System.Collections.ArrayList
    $removed = New-Object System.Collections.ArrayList
    $changed = New-Object System.Collections.ArrayList
    $allKeys = New-Object System.Collections.ArrayList
    foreach ($key in $fromByKey.Keys) { [void]$allKeys.Add($key) }
    foreach ($key in $toByKey.Keys) { if (-not $fromByKey.ContainsKey($key)) { [void]$allKeys.Add($key) } }
    foreach ($key in @($allKeys | Sort-Object)) {
        $fromList = @()
        $toList = @()
        if ($fromByKey.ContainsKey($key)) { $fromList = @($fromByKey[$key]) }
        if ($toByKey.ContainsKey($key)) { $toList = @($toByKey[$key]) }
        $fromCount = $fromList.Count
        $toCount = $toList.Count
        if ($toCount -gt $fromCount) {
            [void]$added.Add((Get-Poe1CnItemSummaryObject -Item $toList[0] -Delta ($toCount - $fromCount)))
        } elseif ($fromCount -gt $toCount) {
            [void]$removed.Add((Get-Poe1CnItemSummaryObject -Item $fromList[0] -Delta ($fromCount - $toCount)))
        }
        if ($fromCount -gt 0 -and $toCount -gt 0) {
            $fromLocations = @($fromList | ForEach-Object { Get-Poe1CnItemLocation -Item $_ })
            $toLocations = @($toList | ForEach-Object { Get-Poe1CnItemLocation -Item $_ })
            $fromLocationKeys = @($fromList | ForEach-Object { Get-Poe1CnItemLocationKey -Item $_ } | Sort-Object)
            $toLocationKeys = @($toList | ForEach-Object { Get-Poe1CnItemLocationKey -Item $_ } | Sort-Object)
            if (($fromLocationKeys -join "`n") -ne ($toLocationKeys -join "`n")) {
                $sample = $toList[0]
                $fromLocation = $null
                $toLocation = $null
                foreach ($candidate in $fromLocations) {
                    if (-not ($toLocationKeys -contains (Get-Poe1CnItemLocationKey -Item $candidate))) { $fromLocation = $candidate; break }
                }
                foreach ($candidate in $toLocations) {
                    if (-not ($fromLocationKeys -contains (Get-Poe1CnItemLocationKey -Item $candidate))) { $toLocation = $candidate; break }
                }
                if ($null -eq $fromLocation -and $fromLocations.Count -gt 0) { $fromLocation = $fromLocations[0] }
                if ($null -eq $toLocation -and $toLocations.Count -gt 0) { $toLocation = $toLocations[0] }
                [void]$changed.Add([pscustomobject]@{
                    itemKey = $key
                    name = (ConvertTo-Poe1CnEmptyString -Value $sample.name)
                    typeLine = (ConvertTo-Poe1CnEmptyString -Value $sample.typeLine)
                    rarity = (ConvertTo-Poe1CnEmptyString -Value $sample.rarity)
                    ilvl = $sample.ilvl
                    from = $fromLocation
                    to = $toLocation
                })
            }
        }
    }

    return @{
        Equipment = @($equipmentChanges)
        Inventory = @($inventoryChanges)
        Stash = @($stashChanges)
        Added = @($added)
        Removed = @($removed)
        Changed = @($changed)
    }
}

# ---------------------------------------------------------------------------
# Retention
# ---------------------------------------------------------------------------

function Remove-Poe1CnOldSnapshots {
    <#
    .SYNOPSIS
        Delete the oldest snapshot directories beyond -Keep, prune index entries.
    .OUTPUTS
        @() of snapshot ids that were (or would be, with -DryRun) deleted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][int]$Keep,
        [switch]$DryRun
    )
    if ($Keep -lt 0) { throw "INVALID_ARGUMENT: Keep must be >= 0" }
    $snapshotRoot = Join-Poe1CnPath -Root $Root -Relative "data/snapshots"
    $deleted = New-Object System.Collections.ArrayList
    if (-not [IO.Directory]::Exists($snapshotRoot)) { return @() }
    $dirs = @(Get-ChildItem -LiteralPath $snapshotRoot -Directory -ErrorAction SilentlyContinue)
    $dirs = @($dirs | Sort-Object { $_.Name })
    if ($dirs.Count -le $Keep) { return @() }
    $removeCount = $dirs.Count - $Keep
    $toRemove = @($dirs | Select-Object -First $removeCount)
    foreach ($dir in $toRemove) {
        [void]$deleted.Add([string]$dir.Name)
        if ($DryRun) { continue }
        try {
            Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[retention] failed to delete " + $dir.Name + ": " + $_.Exception.Message) -Level Warn -NoConsole
        }
    }
    if (-not $DryRun -and $deleted.Count -gt 0) {
        # Prune index entries of deleted snapshots and refresh latest.txt /
        # latestByCharacter. Keep the primary character channel stable: alt
        # snapshots must not move the global latest.txt pointer.
        try {
            $currentLatest = Get-Poe1CnLatestSnapshot -Root $Root
            $primary = ""
            if ($null -ne $currentLatest) { $primary = Get-Poe1CnEntryCharacterName -Root $Root -Entry $currentLatest }
            $index = Get-Poe1CnSnapshotIndex -Root $Root
            $remaining = New-Object System.Collections.ArrayList
            foreach ($entry in @($index.snapshots)) {
                if ($null -eq $entry) { continue }
                $entryId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $entry -Path "snapshotId")
                if ($deleted -contains $entryId) { continue }
                [void]$remaining.Add($entry)
            }
            [void](Write-Poe1CnIndexDocument -Root $Root -Entries @($remaining) -PrimaryCharacter $primary)
        } catch {
            Write-Poe1CnLog -Root $Root -Message ("[retention] index prune failed: " + $_.Exception.Message) -Level Warn -NoConsole
        }
    }
    return @($deleted)
}

# ---------------------------------------------------------------------------
# Character history reader
# ---------------------------------------------------------------------------

function Get-Poe1CnCharacterHistory {
    <#
    .SYNOPSIS
        Read data/history/character.jsonl (oldest first). -Limit keeps the newest N.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [int]$Limit = 200
    )
    $path = Join-Poe1CnPath -Root $Root -Relative "data/history/character.jsonl"
    $entries = New-Object System.Collections.ArrayList
    if (-not [IO.File]::Exists($path)) { return @() }
    try {
        $lines = @([IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8))
    } catch {
        return @()
    }
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        try {
            [void]$entries.Add((ConvertFrom-Poe1CnJsonText -Text $trimmed))
        } catch {
            # skip malformed line
        }
    }
    if ($Limit -gt 0 -and $entries.Count -gt $Limit) {
        $start = $entries.Count - $Limit
        $tail = New-Object System.Collections.ArrayList
        for ($i = $start; $i -lt $entries.Count; $i++) { [void]$tail.Add($entries[$i]) }
        return @($tail)
    }
    return @($entries)
}
