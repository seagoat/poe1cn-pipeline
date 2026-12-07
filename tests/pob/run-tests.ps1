# Offline test suite for the PoB export (A line) and the source update helper (B line).
# ASCII only, PowerShell 5.1 compatible. Exit code 0 = all green.
#
# Run:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\pob\run-tests.ps1
#
# The tests use the real snapshot data/snapshots/20261202-121412 and a fixed
# fake translation table, so they never touch the network. A second block uses
# the local offline translation bootstrap (PoeCharm zh-rCN CSV + PoB data) and
# compares the generated tree/skills/items against the real PoeCharm build
# file sigua.xml when that file is present.

$ErrorActionPreference = "Stop"

$testScriptDir = $PSScriptRoot
if (-not $testScriptDir) { $testScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = Split-Path -Parent (Split-Path -Parent $testScriptDir)
$outRoot = Join-Path -Path $env:TEMP -ChildPath ("poe1cn-pob-tests-" + [string]$PID)
$cleanupTempOutput = $true

$script:PassCount = 0
$script:FailCount = 0
$script:FailMessages = New-Object System.Collections.Generic.List[string]

function Write-Section {
    param([string]$Name)
    Write-Host ""
    Write-Host ("=== " + $Name + " ===")
}

function Assert-True {
    param([string]$Name, [bool]$Condition, [string]$Detail = "")
    if ($Condition) {
        $script:PassCount++
        Write-Host ("PASS  " + $Name)
    } else {
        $script:FailCount++
        $script:FailMessages.Add($Name + $(if ($Detail) { " :: " + $Detail } else { "" }))
        Write-Host ("FAIL  " + $Name + $(if ($Detail) { " :: " + $Detail } else { "" }))
    }
}

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    $exp = if ($null -eq $Expected) { "<null>" } else { [string]$Expected }
    $act = if ($null -eq $Actual) { "<null>" } else { [string]$Actual }
    Assert-True -Name $Name -Condition ($exp -eq $act) -Detail ("expected=[" + $exp + "] actual=[" + $act + "]")
}

function Test-HasCjk {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    return ($Text -match '[\u2E80-\u9FFF\uF900-\uFAFF]')
}

function Normalize-Key {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    $s = $Text.Trim()
    $s = $s.Replace([char]0xFF08, "(").Replace([char]0xFF09, ")")
    $s = $s.Replace([char]0xFF1A, ":").Replace([char]0xFF0C, ",")
    $s = [regex]::Replace($s, "\s+", " ")
    return $s
}

function Remove-CnGemSuffix {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    return ([regex]::Replace([string]$Text, '[\uFF08][^\uFF09]*[\uFF09]$', "")).Trim()
}

function Read-TestGemRecords {
    <#
    .SYNOPSIS
        Independent minimal parser for a PoB Data/Gems.lua file. Returns
        @{ ByGameId = @{ gameId = @(records) }; All = @(records) } where each
        record is @{ Key; Name; VariantId; GrantedEffectId; GameId }.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    $byGameId = @{}
    $all = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $t = $line.Trim()
        $m = [regex]::Match($t, '^\["(Metadata/Items/Gems/[^"]+)"\] = \{$')
        if ($m.Success) {
            if ($null -ne $current) {
                $all.Add($current)
                if (-not $byGameId.ContainsKey($current.GameId)) { $byGameId[$current.GameId] = New-Object System.Collections.Generic.List[object] }
                $byGameId[$current.GameId].Add($current)
            }
            $current = @{ Key = $m.Groups[1].Value; Name = ""; VariantId = ""; GrantedEffectId = ""; GameId = "" }
            continue
        }
        if ($null -eq $current) { continue }
        $f = [regex]::Match($t, '^(\w+) = "(.*)",$')
        if (-not $f.Success) { continue }
        switch ($f.Groups[1].Value) {
            "name" { $current.Name = $f.Groups[2].Value }
            "variantId" { $current.VariantId = $f.Groups[2].Value }
            "grantedEffectId" { $current.GrantedEffectId = $f.Groups[2].Value }
            "gameId" { $current.GameId = $f.Groups[2].Value }
        }
    }
    if ($null -ne $current) {
        $all.Add($current)
        if (-not $byGameId.ContainsKey($current.GameId)) { $byGameId[$current.GameId] = New-Object System.Collections.Generic.List[object] }
        $byGameId[$current.GameId].Add($current)
    }
    return @{ ByGameId = $byGameId; All = $all.ToArray() }
}

function Get-TestGemRecordFor {
    <#
    .SYNOPSIS
        Validate one XML Gem node against the independent Gems.lua parse.
        Returns the matching record or $null.
    #>
    param($GemRecords, [string]$GemId, [string]$VariantId, [string]$NameSpec)
    if ([string]::IsNullOrWhiteSpace($GemId)) { return $null }
    if (-not $GemRecords.ByGameId.ContainsKey($GemId)) { return $null }
    foreach ($record in $GemRecords.ByGameId[$GemId]) {
        if ($record.VariantId -ne $VariantId) { continue }
        if ($record.Name -ne $NameSpec) { continue }
        return $record
    }
    return $null
}

function Get-SnapshotId {
    param([Parameter(Mandatory = $true)][string]$SnapshotDir)
    return [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
}

function Read-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    return ([IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
}

function Get-ModFieldLines {
    <#
    .SYNOPSIS
        Enumerate every mod line of a raw item the same way PoB.ps1 does.
    #>
    param([Parameter(Mandatory = $true)]$RawItem)
    $fields = @("enchantMods", "implicitMods", "craftedMods", "fracturedMods", "explicitMods", "utilityMods", "veiledMods", "desecratedMods")
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($field in $fields) {
        $prop = $RawItem.PSObject.Properties[$field]
        if ($null -eq $prop -or $null -eq $prop.Value) { continue }
        foreach ($entry in @($prop.Value)) {
            if ($null -eq $entry) { continue }
            $text = $entry
            if ($null -ne $entry.PSObject.Properties["description"]) { $text = [string]$entry.description }
            foreach ($single in ([string]$text -split "\r?\n")) {
                if ([string]::IsNullOrWhiteSpace($single)) { continue }
                $result.Add($single)
            }
        }
    }
    return $result.ToArray()
}

function Get-SnapshotRawModel {
    <#
    .SYNOPSIS
        Load the raw snapshot pieces used to build expectations.
    #>
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][string]$SnapshotDir)
    $normalized = Read-JsonFile -Path (Join-Path -Path (Join-Path -Path $SnapshotDir -ChildPath "normalized") -ChildPath "items.json")
    $summary = Read-JsonFile -Path (Join-Path -Path (Join-Path -Path $SnapshotDir -ChildPath "normalized") -ChildPath "summary.json")
    $rawItems = Read-JsonFile -Path (Join-Path -Path (Join-Path -Path $SnapshotDir -ChildPath "raw") -ChildPath "items.json")
    $rawPassives = Read-JsonFile -Path (Join-Path -Path (Join-Path -Path $SnapshotDir -ChildPath "raw") -ChildPath "passives.json")
    $equipmentNormalized = @($normalized.items | Where-Object { $_.locationKind -eq "equipment" })
    $treeNormalized = @($normalized.items | Where-Object { $_.locationKind -eq "tree" })
    $rawItemList = @($rawItems.items)
    $equipmentRaw = New-Object System.Collections.Generic.List[object]
    foreach ($item in $equipmentNormalized) {
        $index = [int]$item.rawIndex
        if ($index -ge 0 -and $index -lt $rawItemList.Count) { $equipmentRaw.Add($rawItemList[$index]) }
    }
    $treeRaw = @($rawPassives.items)
    return @{
        Normalized = $normalized
        Summary = $summary
        EquipmentNormalized = $equipmentNormalized
        TreeNormalized = $treeNormalized
        RawItems = $rawItemList
        EquipmentRaw = $equipmentRaw.ToArray()
        RawPassives = $rawPassives
        TreeRaw = $treeRaw
    }
}

function Get-AbyssJewelsOf {
    param($RawItem)
    $prop = $RawItem.PSObject.Properties["socketedItems"]
    if ($null -eq $prop -or $null -eq $prop.Value) { return @() }
    return @(@($prop.Value) | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties["abyssJewel"] -and $_.abyssJewel })
}

function Get-NormalGemsOf {
    param($RawItem)
    $prop = $RawItem.PSObject.Properties["socketedItems"]
    if ($null -eq $prop -or $null -eq $prop.Value) { return @() }
    return @(@($prop.Value) | Where-Object { $null -ne $_ -and -not ($null -ne $_.PSObject.Properties["abyssJewel"] -and $_.abyssJewel) })
}

function New-FakeTranslationTable {
    <#
    .SYNOPSIS
        Deterministic ASCII fake table: every CN name/line maps to a synthetic
        ASCII value so the generated build file can be asserted to be fully
        translated (no CJK residue).
    #>
    param([Parameter(Mandatory = $true)]$Model)
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    $table = @{
        Source = "fake-test-table"
        BaseMap = @{}
        UniqueMap = @{}
        GemMap = @{}
        ModMap = @{}
        ModTemplates = @{}
        TreeNameMap = @{}
    }
    $baseCounter = 0
    $uniqueCounter = 0
    $gemCounter = 0
    $modCounter = 0

    function Resolve-FakeBase([string]$cnBase) {
        if ([string]::IsNullOrWhiteSpace($cnBase)) { return "Test Item" }
        if ($cnBase -match '[\u5927][^\u4E00-\u9FFF]*[\u661F]') { return "Large Cluster Jewel" }
        if ($cnBase -match '[\u5C0F][^\u4E00-\u9FFF]*[\u661F]') { return "Small Cluster Jewel" }
        if ($cnBase -match '[\u661F][\u56E2][\u73E0][\u5B9D]') { return "Medium Cluster Jewel" }
        if ($cnBase -match '[\u82CD][\u767D]') { return "Ghastly Eye Jewel" }
        $script:FakeBaseCounter = $script:FakeBaseCounter + 1
        return "Test Base " + [string]$script:FakeBaseCounter
    }
    $script:FakeBaseCounter = 0

    $allItems = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($Model.EquipmentRaw)) { $allItems.Add($item) }
    foreach ($item in @($Model.TreeRaw)) { $allItems.Add($item) }
    foreach ($item in @($Model.EquipmentRaw)) {
        foreach ($abyss in @(Get-AbyssJewelsOf -RawItem $item)) { $allItems.Add($abyss) }
    }

    foreach ($item in $allItems) {
        $cnBase = ""
        if ($null -ne $item.PSObject.Properties["baseType"]) { $cnBase = [string]$item.baseType }
        if ([string]::IsNullOrWhiteSpace($cnBase) -and $null -ne $item.PSObject.Properties["typeLine"]) { $cnBase = [string]$item.typeLine }
        $baseKey = Normalize-Key -Text $cnBase
        if ($baseKey.Length -gt 0 -and -not $table.BaseMap.ContainsKey($baseKey)) { $table.BaseMap[$baseKey] = Resolve-FakeBase $cnBase }
        $rarity = ""
        if ($null -ne $item.PSObject.Properties["frameTypeId"]) { $rarity = [string]$item.frameTypeId }
        if ($rarity -eq "Unique") {
            $cnName = [string]$item.name
            $uniqueCounter++
            $enName = "Test Unique " + [string]$uniqueCounter
            $nameKey = Normalize-Key -Text $cnName
            if ($cnName.StartsWith($c.Foulborn)) {
                # only map the stripped name so the exporter's Foulborn path is exercised
                $restKey = Normalize-Key -Text ($cnName.Substring($c.Foulborn.Length).Trim())
                if ($restKey.Length -gt 0 -and -not $table.UniqueMap.ContainsKey($restKey)) { $table.UniqueMap[$restKey] = $enName }
            } elseif ($nameKey.Length -gt 0 -and -not $table.UniqueMap.ContainsKey($nameKey)) {
                $table.UniqueMap[$nameKey] = $enName
            }
        }
        foreach ($gem in @(Get-NormalGemsOf -RawItem $item)) {
            $cnGem = ""
            if ($null -ne $gem.PSObject.Properties["typeLine"]) { $cnGem = [string]$gem.typeLine }
            $gemCounter++
            $enGem = "Fireball"
            $gemKey = Normalize-Key -Text $cnGem
            if ($gemKey.Length -gt 0 -and -not $table.GemMap.ContainsKey($gemKey)) { $table.GemMap[$gemKey] = $enGem }
            $strippedKey = Normalize-Key -Text (Remove-CnGemSuffix $cnGem)
            if ($strippedKey.Length -gt 0 -and -not $table.GemMap.ContainsKey($strippedKey)) { $table.GemMap[$strippedKey] = $enGem }
        }
        foreach ($modLine in @(Get-ModFieldLines -RawItem $item)) {
            $replaced = [regex]::Replace([string]$modLine, '\[[^\]]*\|([^\]]*)\]', '$1')
            $key = Normalize-Key -Text $replaced
            if ($key.Length -eq 0) { continue }
            $modCounter++
            if (-not $table.ModMap.ContainsKey($key)) { $table.ModMap[$key] = "Test Mod " + [string]$modCounter }
            # cluster jewel lines: the exporter asks the ModMap for the inner stat too
            $grantPrefixKey = Normalize-Key -Text $c.GrantPrefix
            $alsoPrefixKey = Normalize-Key -Text $c.AlsoPrefix
            if ($key.StartsWith($grantPrefixKey)) {
                $inner = Normalize-Key -Text ($key.Substring($grantPrefixKey.Length).Trim())
                if ($inner.Length -gt 0 -and -not $table.ModMap.ContainsKey($inner)) { $table.ModMap[$inner] = "Test Mod Inner " + [string]$modCounter }
            } elseif ($key.StartsWith($alsoPrefixKey)) {
                $inner = Normalize-Key -Text ($key.Substring($alsoPrefixKey.Length).Trim())
                if ($inner.Length -gt 0 -and -not $table.ModMap.ContainsKey($inner)) { $table.ModMap[$inner] = "Test Mod Inner " + [string]$modCounter }
            }
        }
    }
    return $table
}

function Get-ExpectedModel {
    <#
    .SYNOPSIS
        Derive the expected counts/values from the raw snapshot + PoB tree data.
    #>
    param([Parameter(Mandatory = $true)]$Model, [Parameter(Mandatory = $true)][string]$Root)
    $hashes = New-Object System.Collections.Generic.List[int]
    foreach ($h in @($Model.RawPassives.hashes)) {
        $value = 0
        if ([int]::TryParse([string]$h, [ref]$value)) { if (-not $hashes.Contains($value)) { $hashes.Add($value) } }
    }
    $masteryPairs = New-Object System.Collections.Generic.List[string]
    $masteries = $Model.RawPassives.mastery_effects
    if ($null -ne $masteries) {
        $ids = New-Object System.Collections.Generic.List[int]
        foreach ($prop in $masteries.PSObject.Properties) {
            $nodeId = 0
            if ([int]::TryParse([string]$prop.Name, [ref]$nodeId)) { $ids.Add($nodeId) }
        }
        $ids.Sort()
        foreach ($nodeId in $ids) {
            $effectId = 0
            if ([int]::TryParse([string]$masteries.PSObject.Properties[[string]$nodeId].Value, [ref]$effectId)) {
                $masteryPairs.Add("{" + $nodeId + "," + $effectId + "}")
            }
        }
    }
    $treeData = Get-Poe1CnPobTreeData -Root $Root -TreeVersion "3_30"
    $treeSockets = New-Object System.Collections.Generic.List[object]
    $extraNodes = New-Object System.Collections.Generic.List[int]
    foreach ($jewel in @($Model.TreeRaw)) {
        $x = 0
        if ($null -ne $jewel.PSObject.Properties["x"]) { $x = [int]$jewel.x }
        $nodeId = 0
        if ($treeData.Ok -and $x -ge 0 -and $x -lt $treeData.JewelSlots.Count) { $nodeId = [int]$treeData.JewelSlots[$x] }
        if ($nodeId -gt 0) {
            $treeSockets.Add([pscustomobject]@{ NodeId = $nodeId; UniqueId = [string]$jewel.id })
            if (-not $hashes.Contains($nodeId) -and -not $extraNodes.Contains($nodeId)) { $extraNodes.Add($nodeId) }
        }
    }
    $abyssCount = 0
    $gemCount = 0
    $skillSlots = New-Object System.Collections.Generic.List[string]
    $slotMap = @{
        "Weapon" = "Weapon 1"; "Offhand" = "Weapon 2"; "Weapon2" = "Weapon 1 Swap"; "Offhand2" = "Weapon 2 Swap";
        "Helm" = "Helmet"; "BodyArmour" = "Body Armour"; "Gloves" = "Gloves"; "Boots" = "Boots";
        "Amulet" = "Amulet"; "Ring" = "Ring 1"; "Ring2" = "Ring 2"; "Ring3" = "Ring 3"; "Belt" = "Belt"
    }
    foreach ($item in @($Model.EquipmentRaw)) {
        $inv = [string]$item.inventoryId
        $abyssCount += @(Get-AbyssJewelsOf -RawItem $item).Count
        $gems = @(Get-NormalGemsOf -RawItem $item)
        $gemCount += $gems.Count
        if ($gems.Count -gt 0) {
            $slotName = ""
            if ($inv -eq "Flask") {
                $slotName = "Flask " + [string]([int]$item.x + 1)
            } elseif ($slotMap.ContainsKey($inv)) {
                $slotName = $slotMap[$inv]
            }
            if ($slotName.Length -gt 0 -and -not $skillSlots.Contains($slotName)) { $skillSlots.Add($slotName) }
        }
    }
    return @{
        Hashes = $hashes.ToArray()
        MasteryEffects = ($masteryPairs -join ",")
        TreeDataOk = $treeData.Ok
        TreeDataPath = $treeData.Path
        TreeSockets = $treeSockets.ToArray()
        ExtraNodes = $extraNodes.ToArray()
        AbyssCount = $abyssCount
        GemCount = $gemCount
        SkillSlots = $skillSlots.ToArray()
        EquipmentCount = $Model.EquipmentRaw.Count
        TreeJewelCount = $Model.TreeRaw.Count
    }
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

Write-Host "PoB export tests"
Write-Host ("root      : " + $root)
Write-Host ("powershell: " + $PSVersionTable.PSVersion.ToString())

foreach ($required in @("lib\Util.ps1", "lib\PoB.ps1", "tools\pob-update.ps1", "data\snapshots\20261202-121412\normalized\items.json")) {
    $path = Join-Path -Path $root -ChildPath $required
    if (-not (Test-Path -Path $path)) {
        Write-Host ("FATAL: missing " + $path)
        exit 1
    }
}

Write-Section "load modules"
. (Join-Path -Path $root -ChildPath "lib\Util.ps1")
. (Join-Path -Path $root -ChildPath "lib\PoB.ps1")
Initialize-Poe1CnPobConstants
$cnConst = $script:Poe1CnPobConst
Assert-True "PoB.ps1 exposes Export-Poe1CnPoB" ($null -ne (Get-Command -Name "Export-Poe1CnPoB" -ErrorAction SilentlyContinue))
Assert-True "PoB.ps1 exposes ConvertTo-Poe1CnPobItemText" ($null -ne (Get-Command -Name "ConvertTo-Poe1CnPobItemText" -ErrorAction SilentlyContinue))
Assert-True "base64 constant decoded" ($cnConst.GrantPrefix.Length -gt 0)

# .ps1 sources must be pure ASCII
$ps1Files = @(Get-ChildItem -Path (Join-Path -Path $root -ChildPath "lib") -Filter "PoB.ps1" -File)
$ps1Files += @(Get-ChildItem -Path (Join-Path -Path $root -ChildPath "tools") -Filter "pob-update.ps1" -File)
$ps1Files += @(Get-ChildItem -Path $testScriptDir -Filter "*.ps1" -File)
foreach ($file in $ps1Files) {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $nonAscii = 0
    foreach ($b in $bytes) { if ($b -gt 127) { $nonAscii++ } }
    Assert-True ("ASCII only: " + $file.Name) ($nonAscii -eq 0) ("non-ascii bytes=" + $nonAscii)
}

$snapshotDir = Join-Path -Path $root -ChildPath "data\snapshots\20261202-121412"
$snapshotId = Get-SnapshotId -SnapshotDir $snapshotDir
Write-Host ("snapshot  : " + $snapshotDir)

Write-Section "prepare fake translation table + expectations"
$model = Get-SnapshotRawModel -Root $root -SnapshotDir $snapshotDir
$characterName = [string]$model.Summary.character.name
$fakeTable = New-FakeTranslationTable -Model $model
$expected = Get-ExpectedModel -Model $model -Root $root
Write-Host ("base map  : " + $fakeTable.BaseMap.Count)
Write-Host ("unique map: " + $fakeTable.UniqueMap.Count)
Write-Host ("gem map   : " + $fakeTable.GemMap.Count)
Write-Host ("mod map   : " + $fakeTable.ModMap.Count)
Write-Host ("tree data : " + $(if ($expected.TreeDataOk) { $expected.TreeDataPath } else { "NOT FOUND" }))
Write-Host ("expected  : hashes=" + $expected.Hashes.Count + " extraNodes=" + $expected.ExtraNodes.Count + " equipment=" + $expected.EquipmentCount + " gems=" + $expected.GemCount + " abyss=" + $expected.AbyssCount)
Assert-True "snapshot has 17 equipment slots" ($expected.EquipmentCount -eq 17) ([string]$expected.EquipmentCount)
Assert-True "snapshot has 116 passive nodes" ($expected.Hashes.Count -eq 116) ([string]$expected.Hashes.Count)
Assert-True "snapshot has 7 tree jewels" ($expected.TreeJewelCount -eq 7) ([string]$expected.TreeJewelCount)
Assert-True "snapshot has 27 socketed gems" ($expected.GemCount -eq 27) ([string]$expected.GemCount)
Assert-True "snapshot has 2 abyss jewels" ($expected.AbyssCount -eq 2) ([string]$expected.AbyssCount)
Assert-True "PoB tree data found for the test machine" ($expected.TreeDataOk)
Assert-True "fake table covers all base types" ($fakeTable.BaseMap.Count -gt 10)
Assert-True "fake table covers all gems" ($fakeTable.GemMap.Count -gt 20)

if (Test-Path -Path $outRoot) { Remove-Item -Path $outRoot -Recurse -Force }
[void][IO.Directory]::CreateDirectory($outRoot)

Write-Section "A. export XML with fake table"
$outXml = Join-Path -Path $outRoot -ChildPath "xml"
$xmlResult = Export-Poe1CnPoB -Root $root -SnapshotDir $snapshotDir -OutDir $outXml -Table $fakeTable
Assert-Equal "result Format" "xml" $xmlResult.Format
Assert-Equal "result SnapshotId" $snapshotId $xmlResult.SnapshotId
Assert-True "result Path exists" (Test-Path -Path $xmlResult.Path) $xmlResult.Path
Assert-True "path is under OutDir" ($xmlResult.Path.StartsWith($outXml)) $xmlResult.Path
Assert-True "path file name is <character>.xml" ((Split-Path -Leaf $xmlResult.Path) -eq ($characterName + ".xml")) (Split-Path -Leaf $xmlResult.Path)
Assert-Equal "path parent dir is the requested OutDir" (Split-Path -Leaf $outXml) (Split-Path -Leaf (Split-Path -Parent $xmlResult.Path))
Assert-Equal "result ItemsExported" ([string]($expected.EquipmentCount + $expected.TreeJewelCount + $expected.AbyssCount)) ([string]$xmlResult.ItemsExported)
Assert-Equal "result GemsSkipped" "0" ([string]$xmlResult.GemsSkipped)
Assert-Equal "result TranslatedPct (fake table)" "100" ([string]$xmlResult.TranslatedPct)
Assert-True "result has warnings" (@($xmlResult.Warnings).Count -gt 0)
Assert-Equal "warnings never contain empty strings" "0" ([string]@($xmlResult.Warnings | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) }).Count)
Assert-True "no untranslated-base warning" (-not (@($xmlResult.Warnings) -match "untranslated base type"))
Assert-True "cluster jewel limitation is warned" (@($xmlResult.Warnings) -match "cluster jewel").Count -gt 0
Assert-True "export info sidecar exists" (Test-Path -Path $xmlResult.InfoPath) $xmlResult.InfoPath

$xmlText = [IO.File]::ReadAllText($xmlResult.Path, [System.Text.Encoding]::UTF8)
$xml = New-Object System.Xml.XmlDocument
$xml.LoadXml($xmlText)
Assert-Equal "XML root element" "PathOfBuilding" $xml.DocumentElement.Name

$ns = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
$buildNode = $xml.SelectSingleNode("/PathOfBuilding/Build")
Assert-True "Build node present" ($null -ne $buildNode)
if ($null -ne $buildNode) {
    Assert-Equal "Build className" "Witch" $buildNode.GetAttribute("className")
    Assert-Equal "Build ascendClassName" "Necromancer" $buildNode.GetAttribute("ascendClassName")
    Assert-Equal "Build level" "94" $buildNode.GetAttribute("level")
    Assert-Equal "Build bandit" "None" $buildNode.GetAttribute("bandit")
    Assert-Equal "Build targetVersion" "3_0" $buildNode.GetAttribute("targetVersion")
    $mainGroup = 0
    [void][int]::TryParse($buildNode.GetAttribute("mainSocketGroup"), [ref]$mainGroup)
    Assert-True "Build mainSocketGroup > 0" ($mainGroup -gt 0) $buildNode.GetAttribute("mainSocketGroup")
}

$specNode = $xml.SelectSingleNode("/PathOfBuilding/Tree/Spec")
Assert-True "Tree/Spec node present" ($null -ne $specNode)
if ($null -ne $specNode) {
    Assert-Equal "Spec treeVersion" "3_30" $specNode.GetAttribute("treeVersion")
    Assert-Equal "Spec classId" "3" $specNode.GetAttribute("classId")
    Assert-Equal "Spec ascendClassId" "3" $specNode.GetAttribute("ascendClassId")
    Assert-Equal "Spec secondaryAscendClassId" "0" $specNode.GetAttribute("secondaryAscendClassId")
    Assert-Equal "Spec clusterHashFormatVersion" "2" $specNode.GetAttribute("clusterHashFormatVersion")
    $expectedNodeCount = $expected.Hashes.Count + $expected.ExtraNodes.Count
    $nodeIds = @($specNode.GetAttribute("nodes") -split "," | Where-Object { $_.Length -gt 0 } | ForEach-Object { [int]$_ })
    Assert-Equal "Spec node count" ([string]$expectedNodeCount) ([string]$nodeIds.Count)
    $missingNodes = @($expected.Hashes | Where-Object { $nodeIds -notcontains $_ })
    Assert-Equal "all snapshot hashes present in Spec" "0" ([string]$missingNodes.Count)
    Assert-Equal "Spec masteryEffects" $expected.MasteryEffects $specNode.GetAttribute("masteryEffects")
    # socketed tree jewels
    $socketNodes = @($xml.SelectNodes("/PathOfBuilding/Tree/Spec/Sockets/Socket"))
    Assert-Equal "Spec Sockets count" ([string]$expected.TreeSockets.Count) ([string]$socketNodes.Count)
    $actualSocketNodeIds = @($socketNodes | ForEach-Object { [int]$_.GetAttribute("nodeId") } | Sort-Object)
    $expectedSocketNodeIds = @($expected.TreeSockets | ForEach-Object { [int]$_.NodeId } | Sort-Object)
    Assert-Equal "Spec Sockets nodeIds" (($expectedSocketNodeIds -join ",")) (($actualSocketNodeIds -join ","))
}

$itemNodes = @($xml.SelectNodes("/PathOfBuilding/Items/Item"))
$expectedItemCount = $expected.EquipmentCount + $expected.TreeJewelCount + $expected.AbyssCount
Assert-Equal "Items/Item count" ([string]$expectedItemCount) ([string]$itemNodes.Count)
$slotNodes = @($xml.SelectNodes("/PathOfBuilding/Items/ItemSet/Slot"))
$expectedSlotCount = $expected.EquipmentCount + $expected.AbyssCount
Assert-Equal "Items/ItemSet/Slot count" ([string]$expectedSlotCount) ([string]$slotNodes.Count)
$gemNodes = @($xml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill/Gem"))
Assert-Equal "Skills/Gem count" ([string]$expected.GemCount) ([string]$gemNodes.Count)
$skillSlotNames = @($xml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill") | ForEach-Object { $_.GetAttribute("slot") } | Sort-Object -Unique)
$expectedSkillSlots = @($expected.SkillSlots | Sort-Object -Unique)
Assert-Equal "Skills slot names" (($expectedSkillSlots -join ",")) (($skillSlotNames -join ","))

# every gem node must carry a nameSpec; the 6-link body armour group must keep
# the snapshot gem levels / qualities and be selected as mainSocketGroup
$emptyGemNames = 0
foreach ($gemNode in $gemNodes) { if ([string]::IsNullOrWhiteSpace($gemNode.GetAttribute("nameSpec"))) { $emptyGemNames++ } }
Assert-Equal "gem nameSpec never empty" "0" ([string]$emptyGemNames)
# the fake table maps every CN gem to "Fireball", so the gemId must resolve to
# Fireball's Gems.lua gameId (not the table key name)
$unexpectedFakeGemIds = @($gemNodes | Where-Object { $_.GetAttribute("gemId") -ne "Metadata/Items/Gems/SkillGemFireball" })
Assert-Equal "fake-table gems resolve to Fireball gameId" "0" ([string]$unexpectedFakeGemIds.Count)
$bodyRaw = $null
foreach ($rawCandidate in @($model.EquipmentRaw)) { if ([string]$rawCandidate.inventoryId -eq "BodyArmour") { $bodyRaw = $rawCandidate } }
if ($null -ne $bodyRaw) {
    $expectedBodyGems = New-Object System.Collections.Generic.List[object]
    foreach ($gemRaw in @($bodyRaw.socketedItems)) {
        if ($null -eq $gemRaw) { continue }
        $level = 0
        $quality = 0
        foreach ($propRaw in @($gemRaw.properties)) {
            if ($null -eq $propRaw) { continue }
            $propName = Convert-Poe1CnPobPropertyName -Name ([string]$propRaw.name)
            $valuesRaw = @($propRaw.values)
            if ($valuesRaw.Count -eq 0) { continue }
            $numRaw = [regex]::Match([string]@($valuesRaw[0])[0], "\d+")
            if (-not $numRaw.Success) { continue }
            if ($propName -eq "Level") { $level = [int]$numRaw.Value }
            elseif ($propName -eq "Quality") { $quality = [int]$numRaw.Value }
        }
        $expectedBodyGems.Add([pscustomobject]@{ Level = $level; Quality = $quality })
    }
    $bodySkill = $null
    foreach ($skillNode in @($xml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill"))) {
        if ($skillNode.GetAttribute("slot") -eq "Body Armour") { $bodySkill = $skillNode }
    }
    Assert-True "body armour skill group present" ($null -ne $bodySkill)
    if ($null -ne $bodySkill) {
        $bodyGemNodes = @($bodySkill.SelectNodes("Gem"))
        Assert-Equal "6-link gem count" ([string]$expectedBodyGems.Count) ([string]$bodyGemNodes.Count)
        for ($gi = 0; $gi -lt $bodyGemNodes.Count; $gi++) {
            $gemNode = $bodyGemNodes[$gi]
            $expectedGem = $expectedBodyGems[$gi]
            Assert-Equal ("6-link gem " + [string]($gi + 1) + " level") ([string]$expectedGem.Level) ([string]$gemNode.GetAttribute("level"))
            Assert-Equal ("6-link gem " + [string]($gi + 1) + " quality") ([string]$expectedGem.Quality) ([string]$gemNode.GetAttribute("quality"))
        }
    }
    $mainGroupIndex = [int]$buildNode.GetAttribute("mainSocketGroup")
    $allSkillNodes = @($xml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill"))
    if ($mainGroupIndex -ge 1 -and $mainGroupIndex -le $allSkillNodes.Count) {
        $mainSkillNode = $allSkillNodes[$mainGroupIndex - 1]
        Assert-Equal "mainSocketGroup points at the 6-link body armour" "Body Armour" $mainSkillNode.GetAttribute("slot")
    } else {
        Assert-True "mainSocketGroup in range" $false ([string]$mainGroupIndex)
    }
}

# item text sanity: key lines of the unique body armour
$bodyItemText = $null
foreach ($node in $itemNodes) {
    $textValue = $node.InnerText
    if ($textValue -match "Foulborn Test Unique") { $bodyItemText = $textValue }
}
Assert-True "Foulborn unique title translated" ($null -ne $bodyItemText)
if ($null -ne $bodyItemText) {
    Assert-True "body armour has Sockets line" ($bodyItemText -match "(?m)^Sockets: W-B-W-W-G-W$")
    Assert-True "body armour has Quality line" ($bodyItemText -match "(?m)^Quality: 20$")
    Assert-True "body armour has Item Level line" ($bodyItemText -match "(?m)^Item Level: 84$")
    Assert-True "body armour has Implicits line" ($bodyItemText -match "(?m)^Implicits: \d+$")
}
Assert-True "XML item text has no CJK residue" (-not (Test-HasCjk -Text $xmlText))

$infoJson = Read-JsonFile -Path $xmlResult.InfoPath
Assert-Equal "info snapshotId" $snapshotId ([string]$infoJson.snapshotId)
Assert-Equal "info itemsExported" ([string]$expectedItemCount) ([string]$infoJson.itemsExported)
Assert-Equal "info treeNodes" ([string]($expected.Hashes.Count + $expected.ExtraNodes.Count)) ([string]$infoJson.treeNodes)
Assert-Equal "info translatedPct" "100" ([string]$infoJson.translatedPct)
Assert-Equal "info treeVersion" "3_30" ([string]$infoJson.treeVersion)
Assert-True "info warnings contain cluster note" (@($infoJson.warnings) -match "cluster jewel").Count -gt 0

Write-Section "B. export dev-mode JSON"
$outJson = Join-Path -Path $outRoot -ChildPath "json"
$jsonResult = Export-Poe1CnPoB -Root $root -SnapshotDir $snapshotDir -OutDir $outJson -Table $fakeTable -Format json
Assert-Equal "json result Format" "json" $jsonResult.Format
Assert-True "json file exists" (Test-Path -Path $jsonResult.Path) $jsonResult.Path
Assert-True "json path ends with .pob-dev.json" ($jsonResult.Path.EndsWith(".pob-dev.json"))
$devText = [IO.File]::ReadAllText($jsonResult.Path, [System.Text.Encoding]::UTF8)
$dev = $devText | ConvertFrom-Json
Assert-True "dev json has character" ($null -ne $dev.character)
Assert-Equal "dev character level" "94" ([string]$dev.character.level)
Assert-Equal "dev character class" "Necromancer" ([string]$dev.character.class)
Assert-Equal "dev equipment count" ([string]$expected.EquipmentCount) ([string]$dev.character.equipment.Count)
Assert-Equal "dev passives hashes" ([string]$expected.Hashes.Count) ([string]$dev.character.passives.hashes.Count)
Assert-Equal "dev jewels count" ([string]$expected.TreeJewelCount) ([string]$dev.character.jewels.Count)
$devCjk = 0
foreach ($equipment in @($dev.character.equipment)) {
    if (Test-HasCjk -Text ([string]$equipment.name)) { $devCjk++ }
    if (Test-HasCjk -Text ([string]$equipment.typeLine)) { $devCjk++ }
    if (Test-HasCjk -Text ([string]$equipment.baseType)) { $devCjk++ }
}
Assert-Equal "dev equipment names/types are English" "0" ([string]$devCjk)

Write-Section "C. export without cluster jewels"
$outNc = Join-Path -Path $outRoot -ChildPath "nocluster"
$ncResult = Export-Poe1CnPoB -Root $root -SnapshotDir $snapshotDir -OutDir $outNc -Table $fakeTable -NoClusterJewels -Open -NoOpen
Assert-Equal "nocluster ItemsExported" ([string]($expectedItemCount - 2)) ([string]$ncResult.ItemsExported)
Assert-True "nocluster warns about skipped cluster jewels" (@($ncResult.Warnings) -match "cluster jewel skipped").Count -gt 0
Assert-True "-Open -NoOpen never launches PoB" (-not [bool]$ncResult.Opened)
$ncXml = New-Object System.Xml.XmlDocument
$ncXml.Load($ncResult.Path)
$ncSockets = @($ncXml.SelectNodes("/PathOfBuilding/Tree/Spec/Sockets/Socket"))
Assert-Equal "nocluster Spec Sockets count" ([string]($expected.TreeSockets.Count - 2)) ([string]$ncSockets.Count)

Write-Section "D. default output directory"
# Exercise the default OutDir against a throw-away root (config.json copy) so
# the real delivery folder under pob/ is never touched by the tests.
$defaultRoot = Join-Path -Path $env:TEMP -ChildPath ("poe1cn-pob-defaultroot-" + [string]$PID)
if (Test-Path -Path $defaultRoot) { Remove-Item -Path $defaultRoot -Recurse -Force }
[void][IO.Directory]::CreateDirectory($defaultRoot)
Copy-Item -Path (Join-Path -Path $root -ChildPath "config.json") -Destination (Join-Path -Path $defaultRoot -ChildPath "config.json") -Force
$expectedDefaultOut = Join-Path -Path $defaultRoot -ChildPath ("pob\" + $snapshotId)
$defaultResult = Export-Poe1CnPoB -Root $defaultRoot -SnapshotDir $snapshotDir -Table $fakeTable
Assert-Equal "default OutputDir" $expectedDefaultOut $defaultResult.OutputDir
Assert-True "default output file exists" (Test-Path -Path $defaultResult.Path) $defaultResult.Path
Assert-True "default file is pob/<snapshotId>/<character>.xml" ((Split-Path -Leaf $defaultResult.Path) -eq ($characterName + ".xml")) (Split-Path -Leaf $defaultResult.Path)
Assert-Equal "default file parent dir is the snapshotId" $snapshotId (Split-Path -Leaf (Split-Path -Parent $defaultResult.Path))
Assert-True "default OutDir is under the (temporary) root" ($defaultResult.OutputDir.StartsWith($defaultRoot)) $defaultResult.OutputDir
Remove-Item -Path $defaultRoot -Recurse -Force -ErrorAction SilentlyContinue

Write-Section "E. tools/pob-update.ps1"
$updateScript = Join-Path -Path $root -ChildPath "tools\pob-update.ps1"
$updateOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $updateScript -DryRun -Offline 2>&1
$updateExit = $LASTEXITCODE
$updateText = (($updateOutput | ForEach-Object { [string]$_ }) -join "`n")
Assert-Equal "pob-update -DryRun -Offline exit code" "0" ([string]$updateExit)
Assert-True "pob-update reports manifest version" ($updateText -match "manifest version\s*:\s*\d+\.\d+\.\d+")
Assert-True "pob-update reports TreeData 3_30" ($updateText -match "TreeData latest\s*:\s*3_30")
Assert-True "pob-update reports fast-forward status" ($updateText -match "fast-forwardable")
Assert-True "pob-update reports headless conclusion" ($updateText -match "conclusion\s+:")
Assert-True "pob-update never applies without -Apply" ($updateText -notmatch "fast-forward applied")
$jsonUpdateOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $updateScript -DryRun -Offline -Json 2>&1
$jsonUpdateExit = $LASTEXITCODE
Assert-Equal "pob-update -Json exit code" "0" ([string]$jsonUpdateExit)
$updateJson = (($jsonUpdateOutput | ForEach-Object { [string]$_ }) -join "`n") | ConvertFrom-Json
Assert-Equal "pob-update json TreeDataLatest" "3_30" ([string]$updateJson.TreeDataLatest)
Assert-True "pob-update json headless feasible=false" (-not [bool]$updateJson.Headless.Feasible)
Assert-Equal "pob-update json work tree clean" "True" ([string]$updateJson.WorkTreeClean)

Write-Section "F. real offline translation bootstrap + golden build comparison"
$csvDir = "D:\PoeCharm\Data\Translate\zh-rCN"
$tradeStatsLua = "D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\TradeSiteStats.lua"
$siguaPath = $null
$buildsRoot = "D:\PoeCharm\PathOfBuildingCommunity-Portable\Builds"
if (Test-Path -Path $buildsRoot) {
    $candidate = Get-ChildItem -Path $buildsRoot -Recurse -Filter "sigua.xml" -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $candidate) { $siguaPath = $candidate.FullName }
}
$haveRealSources = (Test-Path -Path (Join-Path -Path $csvDir -ChildPath "Items_Armour.txt.csv")) -and (Test-Path -Path $tradeStatsLua)
if (-not $haveRealSources) {
    Write-Host "SKIP  real translation sources not installed on this machine"
} else {
    $config = Get-Poe1CnPobConfig -Root $root
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $local = New-Poe1CnPobLocalTable -Root $root -Config $config
    $stopwatch.Stop()
    Write-Host ("local table build: " + [string]$stopwatch.ElapsedMilliseconds + " ms, source=" + $local.Table.Source)
    Assert-True "local bootstrap table has base map" ($local.Table.BaseMap.Count -gt 1000) ([string]$local.Table.BaseMap.Count)
    Assert-True "local bootstrap table has gem map" ($local.Table.GemMap.Count -gt 1000) ([string]$local.Table.GemMap.Count)
    Assert-True "local bootstrap table has mod templates" ($local.Table.ModTemplates.Count -gt 1000) ([string]$local.Table.ModTemplates.Count)
    Assert-True "local bootstrap table has tree name map" ($local.Table.TreeNameMap.Count -gt 1000) ([string]$local.Table.TreeNameMap.Count)

    $outReal = Join-Path -Path $outRoot -ChildPath "real"
    $realStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $realResult = Export-Poe1CnPoB -Root $root -SnapshotDir $snapshotDir -OutDir $outReal -Table $local.Table
    $realStopwatch.Stop()
    Write-Host ("real export: " + [string]$realStopwatch.ElapsedMilliseconds + " ms, translated=" + [string]$realResult.TranslatedPct + "%, warnings=" + [string]@($realResult.Warnings).Count)
    Assert-Equal "real ItemsExported" ([string]$expectedItemCount) ([string]$realResult.ItemsExported)
    Assert-Equal "real GemsSkipped" "0" ([string]$realResult.GemsSkipped)
    Assert-True "real mod translation coverage >= 95%" ($realResult.TranslatedPct -ge 95) ([string]$realResult.TranslatedPct + "%")
    $untranslatedModWarnings = @($realResult.Warnings | Where-Object { $_ -match "untranslated (mod|implicit mod|enchant mod)" })
    Assert-True "real untranslated mod lines <= 8" ($untranslatedModWarnings.Count -le 8) ([string]$untranslatedModWarnings.Count)
    foreach ($warning in $untranslatedModWarnings) { Write-Host ("  warn: " + $warning) }
    Assert-True "no untranslated base type" (-not (@($realResult.Warnings) -match "untranslated base type"))
    Assert-True "no untranslated gem" (-not (@($realResult.Warnings) -match "untranslated gem"))
    Assert-True "no untranslated unique name" (-not (@($realResult.Warnings) -match "untranslated unique name"))

    $realText = [IO.File]::ReadAllText($realResult.Path, [System.Text.Encoding]::UTF8)
    $realXml = New-Object System.Xml.XmlDocument
    $realXml.LoadXml($realText)
    # every item text still carries its Rarity line
    $realItems = @($realXml.SelectNodes("/PathOfBuilding/Items/Item"))
    $rarityOk = 0
    foreach ($item in $realItems) { if ($item.InnerText -match "(?m)^Rarity: (NORMAL|MAGIC|RARE|UNIQUE|RELIC)$") { $rarityOk++ } }
    Assert-Equal "real export all items have a Rarity line" ([string]$realItems.Count) ([string]$rarityOk)

    # Lines that are confirmed by the current (12/2) CN snapshot data. These are
    # the authoritative checks; the old sigua.xml build was exported on 12/1 and
    # the user has changed gear since, so it is only a structural cross-check.
    $expectedItemLines = @(
        "Foulborn The Covenant",
        "Spidersilk Robe",
        "238% increased Energy Shield",
        "10% increased maximum Life",
        "Socketed Gems are Supported by Level 29 Added Chaos Damage",
        "{mutated}Blood Magic",
        "+119 to maximum Life",
        "30% increased Movement Speed",
        "+15% to all Elemental Resistances",
        "+52 to maximum Life",
        "Allocates Death Attunement",
        "+15 to all Attributes",
        "+1 to Level of all Skill Gems",
        "+24% to Quality of all Skill Gems",
        "93% increased Effect of Socketed Abyss Jewels",
        "Has 1 Abyssal Socket",
        "+43% to Fire Resistance",
        "Void Manipulation",
        "Animate Weapon of Ranged Arms"
    )
    $missingExpectedLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $expectedItemLines) { if (-not $realText.Contains($line)) { $missingExpectedLines.Add($line) } }
    Assert-Equal "current CN data translated to the expected English lines" "0" ([string]$missingExpectedLines.Count)
    foreach ($line in $missingExpectedLines) { Write-Host ("  missing expected line: " + $line) }

    # Validate every generated gem against the installed portable Gems.lua with
    # PoB's real semantics: gemId == record.gameId, variantId == record.variantId,
    # nameSpec == record.name (see SkillsTab:LoadSkill / gemsByGameId).
    $realGemNodes = @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill/Gem"))
    $portableGemsLua = Join-Path -Path (Split-Path -Parent $tradeStatsLua) -ChildPath "Gems.lua"
    Assert-True "portable Data/Gems.lua present" (Test-Path -Path $portableGemsLua) $portableGemsLua
    if (Test-Path -Path $portableGemsLua) {
        $gemRecords = Read-TestGemRecords -Path $portableGemsLua
        Assert-True "portable Data/Gems.lua parsed" ($gemRecords.All.Count -gt 700) ([string]$gemRecords.All.Count)
        $badGems = New-Object System.Collections.Generic.List[string]
        foreach ($gemNode in $realGemNodes) {
            $record = Get-TestGemRecordFor -GemRecords $gemRecords -GemId $gemNode.GetAttribute("gemId") -VariantId $gemNode.GetAttribute("variantId") -NameSpec $gemNode.GetAttribute("nameSpec")
            if ($null -eq $record) {
                $badGems.Add($gemNode.GetAttribute("nameSpec") + " / " + $gemNode.GetAttribute("gemId") + " / " + $gemNode.GetAttribute("variantId"))
            }
        }
        Assert-Equal "all generated gems match a portable Gems.lua (gameId, variantId, name) record" "0" ([string]$badGems.Count)
        foreach ($badGem in $badGems) { Write-Host ("  bad gem: " + $badGem) }
        # The 6-link body armour gem ids are pinned against the real Gems.lua data
        $realBodyForIds = $null
        foreach ($skillNode in @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill"))) {
            if ($skillNode.GetAttribute("slot") -eq "Body Armour") { $realBodyForIds = $skillNode }
        }
        if ($null -ne $realBodyForIds) {
            $expectedBodyGemIds = @(
                "Metadata/Items/Gems/SupportGemVoidManipulation",
                "Metadata/Items/Gems/SupportGemMinionDamage",
                "Metadata/Items/Gems/SupportGemVileToxins",
                "Metadata/Items/Gems/SupportGemUnboundAilments",
                "Metadata/Items/Gems/SkillGemAnimateWeapon",
                "Metadata/Items/Gems/SupportGemHandcastAnticipation"
            )
            $actualBodyGemIds = @($realBodyForIds.SelectNodes("Gem") | ForEach-Object { $_.GetAttribute("gemId") })
            Assert-Equal "6-link gemIds match portable Gems.lua gameIds" (($expectedBodyGemIds -join "|")) (($actualBodyGemIds -join "|"))
            $expectedBodyVariants = @("SupportVoidManipulation", "SupportMinionDamage", "SupportVileToxins", "SupportUnboundAilments", "AnimateWeaponAltY", "SupportUnleash")
            $actualBodyVariants = @($realBodyForIds.SelectNodes("Gem") | ForEach-Object { $_.GetAttribute("variantId") })
            Assert-Equal "6-link variantIds match portable Gems.lua" (($expectedBodyVariants -join "|")) (($actualBodyVariants -join "|"))
        }
    }
    $gemsWithId = @($realGemNodes | Where-Object { -not [string]::IsNullOrWhiteSpace($_.GetAttribute("gemId")) })
    Assert-Equal "real every gem has gemId" ([string]$realGemNodes.Count) ([string]$gemsWithId.Count)
    $gemsWithVariant = @($realGemNodes | Where-Object { -not [string]::IsNullOrWhiteSpace($_.GetAttribute("variantId")) })
    Assert-Equal "real every gem has variantId" ([string]$realGemNodes.Count) ([string]$gemsWithVariant.Count)
    $gemsWithSkill = @($realGemNodes | Where-Object { -not [string]::IsNullOrWhiteSpace($_.GetAttribute("skillId")) })
    Assert-Equal "real every gem has skillId" ([string]$realGemNodes.Count) ([string]$gemsWithSkill.Count)
    $realBodyRaw = $null
    foreach ($rawCandidate in @($model.EquipmentRaw)) { if ([string]$rawCandidate.inventoryId -eq "BodyArmour") { $realBodyRaw = $rawCandidate } }
    $realBodySkill = $null
    foreach ($skillNode in @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill"))) {
        if ($skillNode.GetAttribute("slot") -eq "Body Armour") { $realBodySkill = $skillNode }
    }
    Assert-True "real 6-link body armour group present" ($null -ne $realBodySkill)
    if ($null -ne $realBodySkill -and $null -ne $realBodyRaw) {
        $realBodyGemNodes = @($realBodySkill.SelectNodes("Gem"))
        Assert-Equal "real 6-link gem count" "6" ([string]$realBodyGemNodes.Count)
        $expectedNames = New-Object System.Collections.Generic.List[string]
        $expectedLevels = New-Object System.Collections.Generic.List[int]
        $expectedQualities = New-Object System.Collections.Generic.List[int]
        foreach ($gemRaw in @($realBodyRaw.socketedItems)) {
            if ($null -eq $gemRaw) { continue }
            $gemTranslate = Convert-Poe1CnPobName -Table $local.Table -Text ([string]$gemRaw.typeLine) -Kind "gem"
            $expectedNames.Add([string]$gemTranslate.En)
            $lvl = 0
            $qual = 0
            foreach ($propRaw in @($gemRaw.properties)) {
                if ($null -eq $propRaw) { continue }
                $propName = Convert-Poe1CnPobPropertyName -Name ([string]$propRaw.name)
                $valuesRaw = @($propRaw.values)
                if ($valuesRaw.Count -eq 0) { continue }
                $numRaw = [regex]::Match([string]@($valuesRaw[0])[0], "\d+")
                if (-not $numRaw.Success) { continue }
                if ($propName -eq "Level") { $lvl = [int]$numRaw.Value }
                elseif ($propName -eq "Quality") { $qual = [int]$numRaw.Value }
            }
            $expectedLevels.Add($lvl)
            $expectedQualities.Add($qual)
        }
        $actualNames = New-Object System.Collections.Generic.List[string]
        $actualLevels = New-Object System.Collections.Generic.List[int]
        $actualQualities = New-Object System.Collections.Generic.List[int]
        foreach ($gemNode in $realBodyGemNodes) {
            $actualNames.Add($gemNode.GetAttribute("nameSpec"))
            $actualLevels.Add([int]$gemNode.GetAttribute("level"))
            $actualQualities.Add([int]$gemNode.GetAttribute("quality"))
        }
        Write-Host ("6-link gems : " + ($actualNames -join ", "))
        Write-Host ("6-link ids  : " + (@($realBodyGemNodes | ForEach-Object { $_.GetAttribute("gemId") }) -join ", "))
        Assert-Equal "real 6-link gem names" (($expectedNames.ToArray() -join "|")) (($actualNames.ToArray() -join "|"))
        Assert-Equal "real 6-link gem levels" (($expectedLevels.ToArray() -join ",")) (($actualLevels.ToArray() -join ","))
        Assert-Equal "real 6-link gem qualities" (($expectedQualities.ToArray() -join ",")) (($actualQualities.ToArray() -join ","))
        $mainGroupIndex = [int]$realXml.SelectSingleNode("/PathOfBuilding/Build").GetAttribute("mainSocketGroup")
        $realSkillNodes = @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill"))
        if ($mainGroupIndex -ge 1 -and $mainGroupIndex -le $realSkillNodes.Count) {
            Assert-Equal "real mainSocketGroup is the 6-link" "Body Armour" $realSkillNodes[$mainGroupIndex - 1].GetAttribute("slot")
        }
    }

    if (-not [string]::IsNullOrEmpty($siguaPath) -and (Test-Path -Path $siguaPath)) {
        $goldenText = [IO.File]::ReadAllText($siguaPath, [System.Text.Encoding]::UTF8)
        $golden = New-Object System.Xml.XmlDocument
        $golden.LoadXml($goldenText)
        $goldenSpec = $golden.SelectSingleNode("/PathOfBuilding/Tree/Spec")
        $realSpec = $realXml.SelectSingleNode("/PathOfBuilding/Tree/Spec")
        $goldenNodes = @($goldenSpec.GetAttribute("nodes") -split "," | Where-Object { $_.Length -gt 0 } | ForEach-Object { [int]$_ })
        $realNodes = @($realSpec.GetAttribute("nodes") -split "," | Where-Object { $_.Length -gt 0 } | ForEach-Object { [int]$_ })
        $goldenOnly = @($goldenNodes | Where-Object { $realNodes -notcontains $_ })
        $realOnly = @($realNodes | Where-Object { $goldenNodes -notcontains $_ })
        Write-Host ("golden nodes=" + $goldenNodes.Count + " real nodes=" + $realNodes.Count + " goldenOnly=" + ($goldenOnly -join ",") + " realOnly=" + ($realOnly -join ","))
        Assert-Equal "real node set is a subset of the golden build" "0" ([string]$realOnly.Count)
        $unexpectedGoldenOnly = @($goldenOnly | Where-Object { $_ -ne 54447 -and $_ -ne 60791 -and $_ -lt 65536 })
        Assert-Equal "golden-only nodes are class starts or cluster passives" "0" ([string]$unexpectedGoldenOnly.Count)
        Assert-Equal "real masteryEffects match the golden build" $goldenSpec.GetAttribute("masteryEffects") $realSpec.GetAttribute("masteryEffects")
        $goldenSocketIds = @($golden.SelectNodes("/PathOfBuilding/Tree/Spec/Sockets/Socket") | ForEach-Object { [int]$_.GetAttribute("nodeId") } | Sort-Object)
        $realSocketIds = @($realXml.SelectNodes("/PathOfBuilding/Tree/Spec/Sockets/Socket") | ForEach-Object { [int]$_.GetAttribute("nodeId") } | Sort-Object)
        Assert-Equal "real tree jewel sockets match the golden build" (($goldenSocketIds -join ",")) (($realSocketIds -join ","))

        $goldenGemNames = @($golden.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill/Gem") | ForEach-Object { $_.GetAttribute("nameSpec") } | Sort-Object)
        $realGemNames = @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill/Gem") | ForEach-Object { $_.GetAttribute("nameSpec") } | Sort-Object)
        Write-Host ("golden gems: " + ($goldenGemNames -join ", "))
        Write-Host ("real gems  : " + ($realGemNames -join ", "))
        Assert-Equal "real gem name set matches the golden build" (($goldenGemNames -join "|")) (($realGemNames -join "|"))
        $goldenSlots = @($golden.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill") | ForEach-Object { $_.GetAttribute("slot") } | Sort-Object)
        $realSlots = @($realXml.SelectNodes("/PathOfBuilding/Skills/SkillSet/Skill") | ForEach-Object { $_.GetAttribute("slot") } | Sort-Object)
        Assert-Equal "real skill slot set matches the golden build" (($goldenSlots -join "|")) (($realSlots -join "|"))

        # Compare generated item MOD lines with the golden build item that has
        # the same Unique ID (both describe the same character). Structural
        # lines (quality/sockets/level/percentile/influence) are excluded
        # because they depend on the exporter's formatting choices.
        $structuralPattern = '^(Rarity:|Unique ID:|Item Level:|Quality:|Sockets:|LevelReq:|Implicits:|Armour:|Evasion:|Energy Shield:|Ward:)'
        $influencePattern = '^(Searing Exarch Item|Eater of Worlds Item|Shaper Item|Elder Item|Crusader Item|Redeemer Item|Hunter Item|Warlord Item)$'
        function Test-StructuralLine([string]$Line) {
            $t = $Line.Trim()
            if ($t -match $structuralPattern) { return $true }
            if ($t -match $influencePattern) { return $true }
            if ($t -match 'BasePercentile:') { return $true }
            return $false
        }
        $goldenItemsById = @{}
        foreach ($item in @($golden.SelectNodes("/PathOfBuilding/Items/Item"))) {
            $m = [regex]::Match($item.InnerText, "(?m)^Unique ID: ([0-9a-f]+)\r?$")
            if ($m.Success) { $goldenItemsById[$m.Groups[1].Value] = $item.InnerText }
        }
        $comparedItems = 0
        $matchedLines = 0
        $totalLines = 0
        foreach ($item in $realItems) {
            $m = [regex]::Match($item.InnerText, "(?m)^Unique ID: ([0-9a-f]+)\r?$")
            if (-not $m.Success) { continue }
            $key = $m.Groups[1].Value
            if (-not $goldenItemsById.ContainsKey($key)) { continue }
            $realLines = @($item.InnerText -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 -and -not (Test-StructuralLine $_) })
            $goldenLines = @($goldenItemsById[$key] -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 -and -not (Test-StructuralLine $_) })
            $goldenSet = @{}
            foreach ($line in $goldenLines) { $goldenSet[$line.Trim()] = $true }
            $realSet = @{}
            foreach ($line in $realLines) { $realSet[$line.Trim()] = $true }
            $matched = 0
            foreach ($line in $realLines) { if ($goldenSet.ContainsKey($line.Trim())) { $matched++ } }
            $comparedItems++
            $matchedLines += $matched
            $totalLines += [math]::Max($realLines.Count, $goldenLines.Count)
            if ($matched -lt [math]::Max(1, ($realLines.Count - 1))) {
                Write-Host ("  item diff: " + $key.Substring(0, 8) + " matched " + $matched + "/" + $realLines.Count)
                foreach ($line in $realLines) { if (-not $goldenSet.ContainsKey($line.Trim())) { Write-Host ("    ours only: " + $line) } }
                foreach ($line in $goldenLines) { if (-not $realSet.ContainsKey($line.Trim())) { Write-Host ("    golden only: " + $line) } }
            }
        }
        $lineMatchPct = 0
        if ($totalLines -gt 0) { $lineMatchPct = [math]::Round((100.0 * $matchedLines / $totalLines), 1) }
        # Informational only: sigua.xml is a 12/1 export and the user changed
        # gear on 12/2, so the golden build is NOT a 100% baseline for mod lines.
        Write-Host ("golden item mod-line match (informational, 12/1 build): " + $matchedLines + "/" + $totalLines + " = " + $lineMatchPct + "% over " + $comparedItems + " items")
        Assert-True "golden comparison covered >= 15 items" ($comparedItems -ge 15) ([string]$comparedItems)
        # {mutated} pseudo-tag is supported by PoB (Item.lua lineFlags) - keep it
        $mutatedSeen = $false
        foreach ($item in $realItems) { if ($item.InnerText -match "(?m)^\{mutated\}") { $mutatedSeen = $true } }
        Assert-True "{mutated} pseudo-tag kept on Foulborn item" $mutatedSeen
        Assert-True "no trade-site '(Local)' suffix left in real item text" (-not ($realText -match " \(Local\)"))
        Assert-True "no 'Gain N Charge when' typo left" (-not ($realText -match "Gain \d+ Charge when"))
        Assert-True "no 'Abyssal Sockets' plural typo left" (-not ($realText -match "Has 1 Abyssal Sockets"))
    } else {
        Write-Host "SKIP  golden build file not installed: $siguaPath"
    }
}

Write-Host ""
Write-Host ("RESULT: " + [string]$script:PassCount + " passed, " + [string]$script:FailCount + " failed")
if ($script:FailCount -gt 0) {
    Write-Host "failed checks:"
    foreach ($message in $script:FailMessages) { Write-Host ("  - " + $message) }
    Write-Host ("artifacts kept for debugging: " + $outRoot)
    exit 1
}
if ($cleanupTempOutput -and (Test-Path -Path $outRoot)) {
    Remove-Item -Path $outRoot -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "ALL TESTS PASSED"
exit 0
