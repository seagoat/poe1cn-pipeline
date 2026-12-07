# PoE1 CN report/query offline tests.
# Owner: report-dev. ASCII only (must stay PS 5.1 safe).
#
# Run:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\report\run-tests.ps1
#   (PowerShell 7: pwsh -NoProfile -File tests\report\run-tests.ps1)
#
# Exit code 0 = all green, 1 = at least one FAIL. Prints PASS: / FAIL: / SKIP: lines.
#
# Input fixture resolution (first available wins):
#   1) tests/fixtures/snapshot-sample/normalized/{items,summary}.json  (Lead-provided)
#   2) tests/fixtures/snapshot-sample/raw/*                            (normalised here by
#      tests/report/fixture-builder.ps1, a test-only helper)
# The chosen snapshot is copied into a throw-away pipeline root under %TEMP% together
# with synthetic data/history/*.jsonl + data/index.json + latest.txt.
#
# Optional: -KeepArtifacts keeps the temp root and copies the generated sample report
# to tests/report/artifacts/.

param(
    [switch]$KeepArtifacts
)

$ErrorActionPreference = "Stop"

$script:PassCount = 0
$script:FailCount = 0
$script:SkipCount = 0
$script:Failures = New-Object System.Collections.ArrayList

function Write-Poe1CnTestMessage {
    param([string]$Message, [string]$Color = "Gray")
    Write-Host $Message -ForegroundColor $Color
}

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:PassCount++
        Write-Poe1CnTestMessage ("PASS: " + $Name) "Green"
    } catch {
        $script:FailCount++
        $message = $_.Exception.Message
        [void]$script:Failures.Add($Name + " -> " + $message)
        Write-Poe1CnTestMessage ("FAIL: " + $Name + " -> " + $message) "Red"
    }
}

function Skip-Case {
    param([string]$Name, [string]$Reason)
    $script:SkipCount++
    Write-Poe1CnTestMessage ("SKIP: " + $Name + " -> " + $Reason) "Yellow"
}

function Assert-True {
    param($Condition, [string]$Message = "condition failed")
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param($Condition, [string]$Message = "condition failed")
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = "values differ")
    if ($Expected -ne $Actual) { throw ($Message + " (expected=" + [string]$Expected + ", actual=" + [string]$Actual + ")") }
}

function Assert-Contains {
    param([string]$Haystack, [string]$Needle, [string]$Message = "text not found")
    if ($Haystack.IndexOf($Needle, [StringComparison]::Ordinal) -lt 0) { throw ($Message + " (needle=" + $Needle + ")") }
}

function Get-Poe1CnTestUiText {
    param([string]$Base64)
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Base64))
}

$testsDir = $PSScriptRoot
$poeRoot = Split-Path -Parent (Split-Path -Parent $testsDir)
$libDir = Join-Path -Path $poeRoot -ChildPath "lib"

. (Join-Path -Path $libDir -ChildPath "Util.ps1")
. (Join-Path -Path $libDir -ChildPath "Report.ps1")
. (Join-Path -Path $libDir -ChildPath "Query.ps1")
. (Join-Path -Path $testsDir -ChildPath "fixture-builder.ps1")

$sharedFixture = Join-Path -Path $poeRoot -ChildPath "tests\fixtures\snapshot-sample"
$sharedRaw = Join-Path -Path $sharedFixture -ChildPath "raw"
$sharedNormalized = Join-Path -Path $sharedFixture -ChildPath "normalized"
$hasSharedNormalized = ([IO.File]::Exists((Join-Path $sharedNormalized "items.json"))) -and ([IO.File]::Exists((Join-Path $sharedNormalized "summary.json")))
$hasSharedRaw = [IO.File]::Exists((Join-Path $sharedRaw "items.json"))
$tempRoot = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath ("poe1cn-report-tests-" + [Guid]::NewGuid().ToString("N"))
$reportPath = ""
$snapDir = ""
$setupError = ""

$labelOverview = Get-Poe1CnTestUiText "5qaC6KeI"
$labelEquipment = Get-Poe1CnTestUiText "6KOF5aSH"
$labelInventory = Get-Poe1CnTestUiText "6IOM5YyF"
$labelTreeJewels = Get-Poe1CnTestUiText "5aSp6LWL54+g5a6d"
$labelStash = Get-Poe1CnTestUiText "5LuT5bqT"
$labelPassives = Get-Poe1CnTestUiText "5aSp6LWL"
$labelHistory = Get-Poe1CnTestUiText "5Y6G5Y+y5Y+Y5pu0"
$labelRawData = Get-Poe1CnTestUiText "5Y6f5aeL5pWw5o2u"
$labelNoHistory = Get-Poe1CnTestUiText "5pqC5peg5Y6G5Y+y6K6w5b2V77yI6aaW5qyh5b+r54Wn5oiW5bCa5pyq5YaZ5YWlIGhpc3RvcnnvvIk="
$labelTabMetaMissing = Get-Poe1CnTestUiText "6K+l6aG157y65bCR5YWD5pWw5o2u77yI5peg6aG15ZCN77yJ"
$labelAppeared = Get-Poe1CnTestUiText "5paw5aKe"
$labelShown = Get-Poe1CnTestUiText "5pi+56S6"
$labelItemsUnit = Get-Poe1CnTestUiText "5Lu2"
$labelDataStatus = Get-Poe1CnTestUiText "5pWw5o2u5LiO57+76K+R54q25oCB"
$labelNotInstalled = Get-Poe1CnTestUiText "5pyq5a6J6KOF"
$labelInstalled = Get-Poe1CnTestUiText "5bey5a6J6KOF"
$labelTranslateTable = Get-Poe1CnTestUiText "57+76K+R6KGo"
$labelWarehouse = Get-Poe1CnTestUiText "5pWw5o2u5LuT5bqT"
$labelSnapshotInfo = Get-Poe1CnTestUiText "5b2T5YmN5b+r54Wn"
$labelSnapshotTotal = Get-Poe1CnTestUiText "5b+r54Wn5oC75pWw"
$labelCsvOk = Get-Poe1CnTestUiText "5q2j5bi4"
$labelUnknownTranslate = Get-Poe1CnTestUiText "5b6F6KGl57+76K+R"
$labelWhItems = Get-Poe1CnTestUiText "54mp5ZOB5pWw"
$labelWhSnapshots = Get-Poe1CnTestUiText "5b+r54Wn5pWw"
$labelRawCompressed = Get-Poe1CnTestUiText "5bey5Y6L57yp"
$labelRawCompressedNote = Get-Poe1CnTestUiText "5Y6f5aeL5paH5Lu25bey5Y6L57yp5Li6IHJhdy56aXDvvIjkv53nlZkgbm9ybWFsaXplZCDkvpvmiqXlkYrkvb/nlKjvvInvvIzkuI3lho3mj5DkvpvljZXkvZMgcmF3IOaWh+S7tumTvuaOpQ=="
$labelUnknownKinds = @(
    (Get-Poe1CnTestUiText "5Z+65bqV"),
    (Get-Poe1CnTestUiText "5Lyg5aWH5ZCN56ew"),
    (Get-Poe1CnTestUiText "5a6d55+z"),
    (Get-Poe1CnTestUiText "6K+N57yA")
)

try {
    if (-not $hasSharedNormalized -and -not $hasSharedRaw) {
        throw ("fixture not found: " + $sharedFixture + " (need normalized/ or raw/)")
    }
    [void][IO.Directory]::CreateDirectory($tempRoot)

    # --- determine snapshot id -------------------------------------------------
    $snapshotId = "20261202-113000"
    $manifestProbePath = Join-Path -Path $sharedRaw -ChildPath "manifest.json"
    $manifestProbe = Read-Poe1CnJson -Path $manifestProbePath
    if ($null -ne $manifestProbe) {
        $probeId = [string](Get-Poe1CnProp -Object $manifestProbe -Path "snapshotId")
        if ($probeId.Length -gt 0) { $snapshotId = $probeId }
    }

    # --- build the test snapshot in a temp pipeline root ----------------------
    $snapDir = Join-Path -Path $tempRoot -ChildPath (Join-Path "data\snapshots" $snapshotId)
    [void][IO.Directory]::CreateDirectory($snapDir)
    if ($hasSharedNormalized) {
        Write-Poe1CnTestMessage "[setup] using shared normalized fixture"
        Copy-Item -Path (Join-Path $sharedFixture "*") -Destination $snapDir -Recurse -Force
        $summaryProbe = Read-Poe1CnJson -Path (Join-Path $snapDir "normalized\summary.json")
        if ($null -ne $summaryProbe) {
            $normalizedId = [string](Get-Poe1CnProp -Object $summaryProbe -Path "snapshotId")
            if ($normalizedId.Length -gt 0 -and $normalizedId -ne $snapshotId) {
                $renamedDir = Join-Path -Path $tempRoot -ChildPath (Join-Path "data\snapshots" $normalizedId)
                [IO.Directory]::Move($snapDir, $renamedDir)
                $snapDir = $renamedDir
                $snapshotId = $normalizedId
            }
        }
    } else {
        Write-Poe1CnTestMessage "[setup] normalising shared raw fixture with fixture-builder.ps1"
        [void](Build-Poe1CnTestSnapshot -FixtureDir $sharedFixture -SnapshotDir $snapDir -SnapshotId $snapshotId)
        $summaryProbe = Read-Poe1CnJson -Path (Join-Path $snapDir "normalized\summary.json")
        if ($null -ne $summaryProbe) {
            $normalizedId = [string](Get-Poe1CnProp -Object $summaryProbe -Path "snapshotId")
            if ($normalizedId.Length -gt 0) { $snapshotId = $normalizedId }
        }
    }
    [void](Write-Poe1CnTestHistory -Root $tempRoot -SnapshotDir $snapDir)
    [void](Write-Poe1CnTestIndex -Root $tempRoot -SnapshotDir $snapDir)

    # --- load reference data ---------------------------------------------------
    $itemsDocument = Read-Poe1CnJson -Path (Join-Path $snapDir "normalized\items.json")
    $summaryDocument = Read-Poe1CnJson -Path (Join-Path $snapDir "normalized\summary.json")
    $items = @($itemsDocument.items)
    if (@($items).Count -eq 0) { throw "fixture produced zero normalized items" }
    $equipmentItems = @($items | Where-Object { ([string](Get-Poe1CnProp -Object $_ -Path "locationKind")) -eq "equipment" })
    $inventoryItems = @($items | Where-Object { ([string](Get-Poe1CnProp -Object $_ -Path "locationKind")) -eq "inventory" })
    $stashItems = @($items | Where-Object { ([string](Get-Poe1CnProp -Object $_ -Path "locationKind")) -eq "stash" })
    $treeItems = @($items | Where-Object { ([string](Get-Poe1CnProp -Object $_ -Path "locationKind")) -eq "tree" })
    $counts = Get-Poe1CnProp -Object $summaryDocument -Path "counts"
    $character = Get-Poe1CnProp -Object $summaryDocument -Path "character"
    $characterName = [string](Get-Poe1CnProp -Object $character -Path "name")
    $characterLevel = [int](Get-Poe1CnProp -Object $character -Path "level")
    $summarySnapshotId = [string](Get-Poe1CnProp -Object $summaryDocument -Path "snapshotId")
    $stashTabList = @(Get-Poe1CnProp -Object $summaryDocument -Path "stashTabs")
    $warningsList = @(Get-Poe1CnProp -Object $summaryDocument -Path "warnings")

    # sample item used by search tests (avoid HTML-special characters)
    $sampleItem = $null
    $sampleTypeLine = ""
    foreach ($candidate in $items) {
        $candidateType = [string](Get-Poe1CnProp -Object $candidate -Path "typeLine")
        if ($candidateType.Length -eq 0) { continue }
        if ($candidateType.IndexOf("<") -ge 0) { continue }
        if ($candidateType.IndexOf("&") -ge 0) { continue }
        $sampleItem = $candidate
        $sampleTypeLine = $candidateType
        break
    }
    if ($null -eq $sampleItem) { throw "fixture has no searchable item typeLine" }

    # stash tab with the most items (the biggest group in the real fixture = gem page)
    $tabGroups = @{}
    foreach ($stashItem in $stashItems) {
        $tabIndexValue = Get-Poe1CnProp -Object $stashItem -Path "tabIndex"
        if ($null -eq $tabIndexValue) { continue }
        $tabKey = [string]([int]$tabIndexValue)
        if (-not $tabGroups.ContainsKey($tabKey)) { $tabGroups[$tabKey] = New-Object System.Collections.ArrayList }
        [void]$tabGroups[$tabKey].Add($stashItem)
    }
    $bestTabKey = ""
    $bestTabCount = -1
    foreach ($tabKey in $tabGroups.Keys) {
        $tabCount = $tabGroups[$tabKey].Count
        if ($tabCount -gt $bestTabCount) { $bestTabCount = $tabCount; $bestTabKey = $tabKey }
    }
    $bestTabItems = @()
    $bestTabIndex = -1
    $bestTabName = ""
    if ($bestTabKey.Length -gt 0) {
        $bestTabItems = @($tabGroups[$bestTabKey])
        $bestTabIndex = [int]$bestTabKey
        if ($bestTabItems.Count -gt 0) { $bestTabName = [string](Get-Poe1CnProp -Object $bestTabItems[0] -Path "tabName") }
    }

    # a tab whose name is non-numeric (so -Tab <string> is unambiguous)
    $nameCandidates = @{}
    foreach ($stashItem in $stashItems) {
        $tabName = [string](Get-Poe1CnProp -Object $stashItem -Path "tabName")
        if ($tabName.Length -eq 0) { continue }
        if ($tabName -match "^\d+$") { continue }
        if (-not $nameCandidates.ContainsKey($tabName)) { $nameCandidates[$tabName] = 0 }
        $nameCandidates[$tabName] = [int]$nameCandidates[$tabName] + 1
    }
    $pickTabName = ""
    $pickTabCount = -1
    foreach ($candidateName in $nameCandidates.Keys) {
        $candidateCount = [int]$nameCandidates[$candidateName]
        if ($candidateCount -gt $pickTabCount) { $pickTabName = $candidateName; $pickTabCount = $candidateCount }
    }

    # rarity with the most items
    $rarityCounts = @{}
    foreach ($item in $items) {
        $rarity = ([string](Get-Poe1CnProp -Object $item -Path "rarity")).ToLowerInvariant()
        if ($rarity.Length -eq 0) { $rarity = "unknown" }
        if (-not $rarityCounts.ContainsKey($rarity)) { $rarityCounts[$rarity] = 0 }
        $rarityCounts[$rarity] = [int]$rarityCounts[$rarity] + 1
    }
    $pickRarity = ""
    $pickRarityCount = -1
    foreach ($rarityKey in $rarityCounts.Keys) {
        if ($rarityKey -eq "unknown") { continue }
        $rarityCount = [int]$rarityCounts[$rarityKey]
        if ($rarityCount -gt $pickRarityCount) { $pickRarity = $rarityKey; $pickRarityCount = $rarityCount }
    }

    # ilvl range
    $ilvlValues = New-Object System.Collections.ArrayList
    foreach ($item in $items) {
        $ilvl = Get-Poe1CnProp -Object $item -Path "ilvl"
        if ($null -eq $ilvl) { continue }
        $ilvlInt = 0
        [void][int]::TryParse(([string]$ilvl), [ref]$ilvlInt)
        if ($ilvlInt -gt 0) { [void]$ilvlValues.Add($ilvlInt) }
    }
    $minIlvl = 0
    $maxIlvl = 0
    if ($ilvlValues.Count -gt 0) {
        $minIlvl = ($ilvlValues.ToArray() | Measure-Object -Minimum).Minimum
        $maxIlvl = ($ilvlValues.ToArray() | Measure-Object -Maximum).Maximum
    }

    # history sample rows (written by fixture-builder)
    $eventLines = @([IO.File]::ReadAllLines((Join-Path $tempRoot "data\history\items.jsonl"), [Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
    $characterLines = @([IO.File]::ReadAllLines((Join-Path $tempRoot "data\history\character.jsonl"), [Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
    $firstEvent = $null
    if ($eventLines.Count -gt 0) { $firstEvent = ConvertFrom-Poe1CnJsonText -Text $eventLines[0] }
    $firstCharacterRow = $null
    if ($characterLines.Count -gt 0) { $firstCharacterRow = ConvertFrom-Poe1CnJsonText -Text $characterLines[0] }
    $eventItemKey = ""
    $eventTypeLine = ""
    if ($null -ne $firstEvent) {
        $eventItemKey = [string](Get-Poe1CnProp -Object $firstEvent -Path "itemKey")
        $eventTypeLine = [string](Get-Poe1CnProp -Object $firstEvent -Path "typeLine")
    }

    # a module-free mod line sample for full-text search
    $modSampleLine = ""
    $modSampleItemKey = ""
    foreach ($item in $equipmentItems) {
        $mods = @(Get-Poe1CnProp -Object $item -Path "modsText")
        foreach ($line in $mods) {
            $text = [string]$line
            if ($text.Length -ge 6) {
                $modSampleLine = $text.Substring(0, 6)
                $modSampleItemKey = [string](Get-Poe1CnProp -Object $item -Path "itemKey")
                break
            }
        }
        if ($modSampleLine.Length -gt 0) { break }
    }

    # --- report generation -----------------------------------------------------
    $reportOutDir = Join-Path -Path $tempRoot -ChildPath "reports"
    $reportResult = New-Poe1CnReport -Root $tempRoot -SnapshotDir "latest" -OutDir $reportOutDir
    $reportPath = [string]$reportResult.Path
    $reportHtml = [IO.File]::ReadAllText($reportPath, [Text.Encoding]::UTF8)
    $reportBytes = [IO.File]::ReadAllBytes($reportPath)
    $latestPath = Join-Path -Path $reportOutDir -ChildPath "latest.html"
    $latestHtml = ""
    if ([IO.File]::Exists($latestPath)) { $latestHtml = [IO.File]::ReadAllText($latestPath, [Text.Encoding]::UTF8) }
    $stashItemTotal = @($stashItems).Count
    $tabUniverseCount = @($stashTabList).Count
    $missingMetaTabs = @($stashTabList | Where-Object { $null -ne $_ -and ([string](Get-Poe1CnProp -Object $_ -Path "name")).Length -eq 0 })
    $rawStashCount = 0
    $rawDirPath = Join-Path $snapDir "raw"
    if ([IO.Directory]::Exists($rawDirPath)) { $rawStashCount = @(Get-ChildItem -Path $rawDirPath -Filter "stash_tab_*.json" -File).Count }

    Test-Case "report-returns-object" {
        Assert-True ($reportPath.Length -gt 0) "Path is empty"
        Assert-True ([IO.File]::Exists($reportPath)) "report file missing"
        Assert-Equal ([long]$reportResult.Bytes) ([long]$reportBytes.Length) "Bytes mismatch"
        Assert-True ((@($reportResult.SnapshotId).Count -gt 0)) "SnapshotId missing"
    }

    Test-Case "report-utf8-no-bom" {
        Assert-True ($reportBytes.Length -gt 3) "report too small"
        Assert-False ($reportBytes[0] -eq 0xEF -and $reportBytes[1] -eq 0xBB -and $reportBytes[2] -eq 0xBF) "report starts with UTF-8 BOM"
        Assert-Contains $reportHtml '<meta charset="utf-8">' "missing utf-8 meta"
        Assert-Contains $reportHtml 'lang="zh-CN"' "missing zh-CN lang"
    }

    Test-Case "report-has-sections" {
        Assert-Contains $reportHtml $labelOverview "overview label"
        Assert-Contains $reportHtml $labelEquipment "equipment label"
        Assert-Contains $reportHtml $labelInventory "inventory label"
        Assert-Contains $reportHtml $labelTreeJewels "tree jewel label"
        Assert-Contains $reportHtml $labelStash "stash label"
        Assert-Contains $reportHtml $labelPassives "passives label"
        Assert-Contains $reportHtml $labelHistory "history label"
        Assert-Contains $reportHtml $labelRawData "raw data label"
        Assert-Contains $reportHtml 'panel-overview' "overview panel id"
        Assert-Contains $reportHtml 'panel-stash' "stash panel id"
    }

    Test-Case "report-has-character-data" {
        if ($characterName.Length -gt 0) { Assert-Contains $reportHtml $characterName "character name" }
        Assert-Contains $reportHtml $summarySnapshotId "snapshot id"
        if ($characterLevel -gt 0) { Assert-Contains $reportHtml (">" + $characterLevel + "<") "character level" }
    }

    Test-Case "report-has-item-data" {
        Assert-Contains $reportHtml $sampleTypeLine "sample item typeLine"
        if ($bestTabName.Length -gt 0) { Assert-Contains $reportHtml $bestTabName "stash tab name" }
        $frameTypeIds = @($stashItems | ForEach-Object { [string](Get-Poe1CnProp -Object $_ -Path "frameType") } | Where-Object { $_.Length -gt 0 })
        if ($frameTypeIds.Count -eq 0) {
            Assert-True ($reportHtml.IndexOf("<article class=""item-card") -ge 0) "no item cards rendered"
        }
    }

    Test-Case "report-embeds-normalized-json" {
        $itemsMatch = [regex]::Match($reportHtml, '<script type="application/json" id="p1c-items">(.*?)</script>', [Text.RegularExpressions.RegexOptions]::Singleline)
        Assert-True $itemsMatch.Success "embedded items JSON block missing"
        $embeddedItems = ConvertFrom-Poe1CnJsonText -Text $itemsMatch.Groups[1].Value
        Assert-Equal (@($items).Count) (@($embeddedItems).Count) "embedded item count mismatch"
        $summaryMatch = [regex]::Match($reportHtml, '<script type="application/json" id="p1c-summary">(.*?)</script>', [Text.RegularExpressions.RegexOptions]::Singleline)
        Assert-True $summaryMatch.Success "embedded summary JSON block missing"
        $embeddedSummary = ConvertFrom-Poe1CnJsonText -Text $summaryMatch.Groups[1].Value
        Assert-Equal ((Get-Poe1CnProp -Object $summaryDocument -Path "snapshotId")) ((Get-Poe1CnProp -Object $embeddedSummary -Path "snapshotId")) "embedded summary snapshotId mismatch"
        Assert-Contains $reportHtml 'id="p1c-ui"' "embedded UI JSON block missing"
    }

    Test-Case "report-no-external-refs" {
        $attrPattern = '(?i)(?:\bsrc|\bhref)\s*=\s*["'']\s*(?:https?:)?//'
        Assert-False ([regex]::IsMatch($reportHtml, $attrPattern)) "external src/href attribute found"
        Assert-False ([regex]::IsMatch($reportHtml, '(?i)<link\b')) "link element found"
        Assert-False ([regex]::IsMatch($reportHtml, '(?i)<script[^>]+\bsrc\s*=')) "external script found"
        Assert-False ([regex]::IsMatch($reportHtml, '(?i)@import')) "css @import found"
        Assert-False ([regex]::IsMatch($reportHtml, '(?i)url\(\s*["'']?\s*https?:')) "css external url() found"
        Assert-False ([regex]::IsMatch($reportHtml, '(?i)fonts\.googleapis')) "google fonts reference found"
    }

    Test-Case "report-print-friendly" {
        Assert-Contains $reportHtml '@media print' "print media query"
        Assert-Contains $reportHtml 'page-break-before' "page break rules"
        Assert-Contains $reportHtml 'details' "collapsible raw data blocks"
    }

    Test-Case "report-latest-copy" {
        Assert-True ([IO.File]::Exists($latestPath)) "latest.html missing"
        Assert-Equal ([long]$reportBytes.Length) ([long]([IO.File]::ReadAllBytes($latestPath)).Length) "latest.html size mismatch"
        Assert-Equal (Get-Poe1CnSha256File -Path $reportPath) (Get-Poe1CnSha256File -Path $latestPath) "latest.html content mismatch"
    }

    Test-Case "report-stash-tabs-rendered" {
        $tabChipCount = [regex]::Matches($reportHtml, 'class="tab-chip"').Count
        Assert-True ($tabChipCount -gt 0) "no stash tab chips"
        $expectedTabs = $tabUniverseCount
        $rawTabsDoc = Read-Poe1CnJson -Path (Join-Path $snapDir "raw\stash_tabs.json")
        if ($null -ne $rawTabsDoc) {
            $rawNumTabs = [int](Get-Poe1CnProp -Object $rawTabsDoc -Path "numTabs")
            if ($rawNumTabs -gt $expectedTabs) { $expectedTabs = $rawNumTabs }
        }
        Assert-Equal $expectedTabs $tabChipCount "tab chip count should cover summary.stashTabs (and raw numTabs when larger)"
        $stashCardCount = [regex]::Matches($reportHtml, 'stash-item').Count
        Assert-True ($stashCardCount -ge $stashItemTotal) ("stash item cards rendered=" + $stashCardCount + ", expected at least " + $stashItemTotal)
        Assert-Contains $reportHtml 'id="stashTabSearch"' "tab search input"
        Assert-Contains $reportHtml 'id="stashItemSearch"' "item search input"
    }

    Test-Case "report-missing-metadata-tabs" {
        if ($missingMetaTabs.Count -eq 0) { throw "fixture has no missing-metadata tab to verify (expected in real fixture)" }
        $firstMissingIndex = [int](Get-Poe1CnProp -Object $missingMetaTabs[0] -Path "index")
        Assert-Contains $reportHtml ("(tab #" + $firstMissingIndex + ")") "missing metadata tab fallback label"
        Assert-Contains $reportHtml $labelTabMetaMissing "missing metadata badge"
    }

    Test-Case "report-history-section" {
        if ($eventLines.Count -eq 0) { throw "history fixture has no item events" }
        Assert-Contains $reportHtml $labelAppeared "appeared event label"
        if ($eventTypeLine.Length -gt 0) {
            $escaped = $eventTypeLine
            Assert-Contains $reportHtml $escaped "history item typeLine"
        }
        if ($characterLines.Count -gt 0) {
            $charSnapshotId = [string](Get-Poe1CnProp -Object $firstCharacterRow -Path "snapshotId")
            Assert-Contains $reportHtml $charSnapshotId "character history snapshot id"
        }
        if ($null -ne $firstCharacterRow) {
            $charLevelRow = [string](Get-Poe1CnProp -Object $firstCharacterRow -Path "level")
            Assert-True ($charLevelRow.Length -gt 0) "character history level missing"
        }
    }

    Test-Case "report-raw-files-section" {
        Assert-Contains $reportHtml 'raw/items.json' "raw items link"
        Assert-Contains $reportHtml $labelRawData "raw panel label"
        if ($rawStashCount -gt 0) {
            Assert-Contains $reportHtml 'stash_tab_' "raw stash tab files listed"
        }
    }

    Test-Case "report-status-card-missing-modules" {
        Assert-Contains $reportHtml $labelDataStatus "status box title"
        Assert-Contains $reportHtml $labelNotInstalled "not-installed tag"
        Assert-Contains $reportHtml $labelSnapshotInfo "snapshot info card"
        Assert-Contains $reportHtml $summarySnapshotId "current snapshot id in status card"
        Assert-Contains $reportHtml $labelTranslateTable "translate card"
        Assert-Contains $reportHtml $labelWarehouse "warehouse card"
        # snapshot total comes from data/index.json (this test root has exactly one entry)
        $indexDoc = Read-Poe1CnJson -Path (Join-Path $tempRoot "data\index.json")
        $snapTotal = @(Get-Poe1CnProp -Object $indexDoc -Path "snapshots").Count
        $pattern = [regex]::Escape($labelSnapshotTotal) + '</td><td>' + $snapTotal + '</td>'
        Assert-True ([regex]::IsMatch($reportHtml, $pattern)) "snapshot total from index.json not rendered"
    }

    Test-Case "report-status-card-installed-modules" {
        function global:Get-Poe1CnTranslateStatus {
            param([string]$Root)
            return @{
                Installed    = $true
                SyncedAt     = "2026-12-02T12:57:58+08:00"
                StaleHours   = 0.5
                ItemsCount   = 4567
                StatsCount   = 8901
                StaticCount  = 23
                CsvOk        = $true
                CsvFileCount = 9
                UnknownCount = 9
            }
        }
        function global:Get-Poe1CnUnknownSummary {
            param([string]$Root)
            return @{ Counts = @{ base = 1; unique = 2; gem = 3; mod = 3 }; Total = 9; Recent = @(); Path = "X:\mock\unknown.jsonl" }
        }
        function global:Get-Poe1CnWarehouseStatus {
            param([string]$Root)
            return [ordered]@{
                Items      = 5916
                Events     = 42
                Characters = 6
                Snapshots  = 6
                DbPath     = "X:\mock\data\warehouse\poe1cn.db"
                DbSize     = 3006464
                LastUpdate = "2026-12-02T12:49:46+08:00"
                Dir        = "X:\mock\data\warehouse"
            }
        }
        try {
            $statusOut = Join-Path $tempRoot "reports-status"
            $statusResult = New-Poe1CnReport -Root $tempRoot -SnapshotDir "latest" -OutDir $statusOut
            $statusHtml = [IO.File]::ReadAllText([string]$statusResult.Path, [Text.Encoding]::UTF8)
            Assert-Contains $statusHtml $labelDataStatus "status box title"
            Assert-Contains $statusHtml $labelTranslateTable "translate card"
            Assert-Contains $statusHtml $labelWarehouse "warehouse card"
            Assert-Contains $statusHtml ('<span class="tag tag-ok">' + $labelInstalled + '</span>') "installed tag"
            Assert-Contains $statusHtml $labelCsvOk "csv ok tag"
            Assert-Contains $statusHtml "2026-12-02T12:57:58+08:00" "translate syncedAt"
            Assert-Contains $statusHtml "4,567" "translate items count"
            Assert-Contains $statusHtml "8,901" "translate stats count"
            Assert-Contains $statusHtml $labelUnknownTranslate "unknown queue label"
            foreach ($kindLabel in $labelUnknownKinds) {
                Assert-Contains $statusHtml ([string]$kindLabel) "unknown kind label"
            }
            Assert-Contains $statusHtml "5,916" "warehouse item count"
            Assert-Contains $statusHtml "<td>42</td>" "warehouse event count"
            Assert-Contains $statusHtml "2.87 MB" "database size formatting"
            Assert-Contains $statusHtml "poe1cn.db" "database path"
            Assert-Contains $statusHtml $labelWhItems "warehouse items label"
            Assert-Contains $statusHtml $labelWhSnapshots "warehouse snapshots label"
            $missingTag = '<span class="tag tag-missing">' + $labelNotInstalled + '</span>'
            Assert-False ($statusHtml.IndexOf($missingTag) -ge 0) "installed modules must not render a not-installed tag"
        } finally {
            Remove-Item -Path "function:global:Get-Poe1CnTranslateStatus" -ErrorAction SilentlyContinue
            Remove-Item -Path "function:global:Get-Poe1CnUnknownSummary" -ErrorAction SilentlyContinue
            Remove-Item -Path "function:global:Get-Poe1CnWarehouseStatus" -ErrorAction SilentlyContinue
        }
    }

    Test-Case "report-raw-zip-fallback" {
        $zipSnapshotDir = Join-Path $tempRoot "data\snapshots\zip-001"
        [void][IO.Directory]::CreateDirectory($zipSnapshotDir)
        Copy-Item -Path (Join-Path $snapDir "*") -Destination $zipSnapshotDir -Recurse -Force
        $zipRawDir = Join-Path $zipSnapshotDir "raw"
        $zipArchivePath = Join-Path $zipSnapshotDir "raw.zip"
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        [void][System.IO.Compression.ZipFile]::CreateFromDirectory($zipRawDir, $zipArchivePath, [System.IO.Compression.CompressionLevel]::Optimal, $false)
        Remove-Item -Path $zipRawDir -Recurse -Force
        $zipOutDir = Join-Path $tempRoot "reports-zip"
        $zipResult = New-Poe1CnReport -Root $tempRoot -SnapshotDir $zipSnapshotDir -OutDir $zipOutDir
        Assert-True ([IO.File]::Exists([string]$zipResult.Path)) "zip snapshot report file missing"
        $zipHtml = [IO.File]::ReadAllText([string]$zipResult.Path, [Text.Encoding]::UTF8)
        Assert-Contains $zipHtml "raw.zip" "raw.zip archive name"
        Assert-Contains $zipHtml $labelRawCompressed "compressed tag"
        Assert-Contains $zipHtml $labelRawCompressedNote "compressed note"
        Assert-False ([regex]::IsMatch($zipHtml, 'href="[^"]*raw/')) "compressed snapshot must not link raw/ files"
        Assert-False ([regex]::IsMatch($zipHtml, 'href="[^"]*raw\.zip')) "archive row should not be a dead link"
        Assert-False ([regex]::IsMatch($zipHtml, '(?i)(?:\bsrc|\bhref)\s*=\s*["'']\s*(?:https?:)?//')) "zip report has external refs"
        $zipItemsMatch = [regex]::Match($zipHtml, '<script type="application/json" id="p1c-items">(.*?)</script>', [Text.RegularExpressions.RegexOptions]::Singleline)
        Assert-True $zipItemsMatch.Success "zip report embedded items JSON missing"
        $zipItems = ConvertFrom-Poe1CnJsonText -Text $zipItemsMatch.Groups[1].Value
        Assert-Equal (@($items).Count) (@($zipItems).Count) "zip report embedded item count"
        Assert-Contains $zipHtml $labelDataStatus "zip report still has status card"
    }

    Test-Case "report-without-history" {
        $historyDir = Join-Path $tempRoot "data\history"
        $hiddenHistoryDir = Join-Path $tempRoot "data\history-hidden"
        [IO.Directory]::Move($historyDir, $hiddenHistoryDir)
        $noHistoryOut = Join-Path $tempRoot "reports-nohistory"
        try {
            $result2 = New-Poe1CnReport -Root $tempRoot -SnapshotDir "latest" -OutDir $noHistoryOut
            $html2 = [IO.File]::ReadAllText(([string]$result2.Path), [Text.Encoding]::UTF8)
            Assert-Contains $html2 $labelNoHistory "no-history placeholder"
        } finally {
            [IO.Directory]::Move($hiddenHistoryDir, $historyDir)
        }
    }

    # --- query tests -----------------------------------------------------------
    Test-Case "query-text-search" {
        $results = @(Find-Poe1CnItems -Root $tempRoot -SnapshotId "latest" -Text $sampleTypeLine)
        Assert-True ($results.Count -gt 0) "no results for sample typeLine"
        foreach ($result in $results) {
            $matchedLines = @(Get-Poe1CnProp -Object $result -Path "MatchedLines")
            Assert-True ($matchedLines.Count -gt 0) "MatchedLines empty for matched item"
            $foundLine = $false
            foreach ($line in $matchedLines) {
                if (([string]$line).IndexOf($sampleTypeLine, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $foundLine = $true }
            }
            Assert-True $foundLine "MatchedLines does not contain the search term"
        }
    }

    Test-Case "query-regex-search" {
        $textResults = @(Find-Poe1CnItems -Root $tempRoot -Text $sampleTypeLine)
        $regexPattern = [regex]::Escape($sampleTypeLine)
        $regexResults = @(Find-Poe1CnItems -Root $tempRoot -Text $regexPattern -Regex)
        Assert-Equal $textResults.Count $regexResults.Count "regex result count differs from text result count"
        foreach ($result in $regexResults) {
            Assert-True ((Get-Poe1CnProp -Object $result -Path "MatchedLines").Count -gt 0) "regex MatchedLines empty"
        }
    }

    Test-Case "query-mod-text-search" {
        if ($modSampleLine.Length -eq 0) { throw "no equipment mod line available for search" }
        $results = @(Find-Poe1CnItems -Root $tempRoot -Text $modSampleLine)
        Assert-True ($results.Count -gt 0) "no results for mod substring"
        $keyHit = $false
        foreach ($result in $results) {
            if ([string](Get-Poe1CnProp -Object $result -Path "itemKey") -eq $modSampleItemKey) { $keyHit = $true }
        }
        Assert-True $keyHit "expected item not in mod-text search results"
    }

    Test-Case "query-matchedlines-dedupe-and-ownership" {
        $dupRoot = Join-Path $tempRoot "dup-query-root"
        $dupSnap = Join-Path $dupRoot "data\snapshots\dup-001"
        $dupNorm = Join-Path $dupSnap "normalized"
        [void][IO.Directory]::CreateDirectory($dupNorm)
        $dupGemsA = @()
        $dupGemsB = @([pscustomobject]@{
            name = ""; typeLine = "test-skill"; baseType = "test-skill"; support = $false
            level = 20; quality = 0; corrupted = $false; socket = 0; colour = "B"
            modsText = @("regenerate 5% life per second (gem line)")
        })
        $dupItems = @(
            [pscustomobject]@{
                itemKey = "dup0000000000000000000000000000000000000001"; locationKind = "equipment"; slot = "Helm"
                tabIndex = $null; tabName = $null; name = ""; typeLine = "dup-helm"; baseType = "dup-helm"
                rarity = "rare"; ilvl = 80; implicitMods = @("+10 max life line")
                explicitMods = @("+10 max life line", "+20% fire resistance line")
                craftMods = @(); craftedMods = @(); fracturedMods = @(); enchantMods = @()
                utilityMods = @(); veiledMods = @(); desecratedMods = @()
                modsText = @("+10 max life line", "+20% fire resistance line"); gems = @()
            },
            [pscustomobject]@{
                itemKey = "dup0000000000000000000000000000000000000002"; locationKind = "equipment"; slot = "Boots"
                tabIndex = $null; tabName = $null; name = ""; typeLine = "dup-boots"; baseType = "dup-boots"
                rarity = "magic"; ilvl = 70; implicitMods = @()
                explicitMods = @("+30% movement speed line", "+10 max life line")
                craftedMods = @(); fracturedMods = @(); enchantMods = @()
                utilityMods = @(); veiledMods = @(); desecratedMods = @()
                modsText = @("+30% movement speed line", "+10 max life line"); gems = $dupGemsB
            },
            [pscustomobject]@{
                itemKey = "dup0000000000000000000000000000000000000003"; locationKind = "equipment"; slot = "Ring"
                tabIndex = $null; tabName = $null; name = ""; typeLine = "dup-ring"; baseType = "dup-ring"
                rarity = "rare"; ilvl = 60; implicitMods = @()
                explicitMods = @("ring only line")
                craftedMods = @(); fracturedMods = @(); enchantMods = @()
                utilityMods = @(); veiledMods = @(); desecratedMods = @()
                modsText = @("ring only line"); gems = @()
            },
            [pscustomobject]@{
                itemKey = "dup0000000000000000000000000000000000000004"; locationKind = "stash"; slot = $null
                tabIndex = 0; tabName = "dup-tab"; name = ""; typeLine = "dup-gem"; baseType = "dup-gem"
                rarity = "gem"; ilvl = 0; implicitMods = @()
                explicitMods = @("gem item only line")
                craftedMods = @(); fracturedMods = @(); enchantMods = @()
                utilityMods = @(); veiledMods = @(); desecratedMods = @()
                modsText = @("gem item only line"); gems = @()
            }
        )
        [void](Write-Poe1CnJson -Path (Join-Path $dupNorm "items.json") -Data ([pscustomobject]@{
            schema = 2; snapshotId = "dup-001"; generatedAt = (Get-Poe1CnNowIso); items = @($dupItems)
        }))

        # A line present in several fields of the same item (and in modsText) must be
        # reported once per item, and only by the items that really contain it.
        $shared = @(Find-Poe1CnItems -Root $dupRoot -SnapshotDir $dupSnap -Text "+10 max life line" -Limit 0)
        Assert-Equal 2 $shared.Count "shared line should hit exactly two items"
        foreach ($result in $shared) {
            $ml = @(Get-Poe1CnProp -Object $result -Path "MatchedLines")
            Assert-Equal 1 $ml.Count "shared line must be reported once per item"
            Assert-Equal "+10 max life line" ([string]$ml[0]) "unexpected matched line"
            $uniqueCount = @($ml | Select-Object -Unique).Count
            Assert-Equal $ml.Count $uniqueCount "matched lines must be de-duplicated"
        }

        # Ownership: an item-only line must never show up on a different result.
        $gemOnly = @(Find-Poe1CnItems -Root $dupRoot -SnapshotDir $dupSnap -Text "gem item only line" -Limit 0)
        Assert-Equal 1 $gemOnly.Count "gem-only line should hit exactly one item"
        Assert-Equal 1 (@(Get-Poe1CnProp -Object $gemOnly[0] -Path "MatchedLines")).Count "gem-only matched line count"

        # Socketed gem mod lines stay with the gem, not with the parent item.
        $life = @(Find-Poe1CnItems -Root $dupRoot -SnapshotDir $dupSnap -Text "life" -Limit 0)
        foreach ($result in $life) {
            $typeLine = [string](Get-Poe1CnProp -Object $result -Path "typeLine")
            $ml = @(Get-Poe1CnProp -Object $result -Path "MatchedLines")
            $uniqueCount = @($ml | Select-Object -Unique).Count
            Assert-Equal $ml.Count $uniqueCount ("duplicate matched lines in " + $typeLine)
            foreach ($line in $ml) {
                Assert-False (([string]$line) -eq "regenerate 5% life per second (gem line)") ("socketed gem mod line leaked into " + $typeLine)
            }
        }
        $bootsResult = @($life | Where-Object { [string](Get-Poe1CnProp -Object $_ -Path "typeLine") -eq "dup-boots" })
        Assert-Equal 1 $bootsResult.Count "boots should match the life search"
        Assert-Equal 1 (@(Get-Poe1CnProp -Object $bootsResult[0] -Path "MatchedLines")).Count "boots must report only its own matching line"
    }

    Test-Case "query-rarity-filter" {
        if ($pickRarity.Length -eq 0) { throw "no rarity available" }
        $expected = 0
        foreach ($item in $items) {
            if (([string](Get-Poe1CnProp -Object $item -Path "rarity")).ToLowerInvariant() -eq $pickRarity) { $expected++ }
        }
        $results = @(Find-Poe1CnItems -Root $tempRoot -Rarity $pickRarity -Limit 0)
        Assert-Equal $expected $results.Count "rarity result count"
        foreach ($result in $results) {
            Assert-Equal $pickRarity ([string](Get-Poe1CnProp -Object $result -Path "rarity")).ToLowerInvariant() "rarity mismatch in results"
        }
    }

    Test-Case "query-kind-filter" {
        $cases = @(
            @("equipment", @($equipmentItems).Count),
            @("inventory", @($inventoryItems).Count),
            @("stash", @($stashItems).Count),
            @("tree", @($treeItems).Count)
        )
        foreach ($case in $cases) {
            $kind = [string]$case[0]
            $expected = [int]$case[1]
            $results = @(Find-Poe1CnItems -Root $tempRoot -Kind $kind -Limit 0)
            Assert-Equal $expected $results.Count ("kind=" + $kind + " count")
            foreach ($result in $results) {
                Assert-Equal $kind ([string](Get-Poe1CnProp -Object $result -Path "locationKind")) ("kind=" + $kind + " mismatch")
            }
        }
    }

    Test-Case "query-tab-name-filter" {
        if ($pickTabName.Length -eq 0) { throw "no non-numeric stash tab name available" }
        $expected = 0
        foreach ($item in $stashItems) {
            if ([string](Get-Poe1CnProp -Object $item -Path "tabName") -eq $pickTabName) { $expected++ }
        }
        $results = @(Find-Poe1CnItems -Root $tempRoot -Tab $pickTabName -Limit 0)
        Assert-Equal $expected $results.Count "tab-name result count"
        foreach ($result in $results) {
            Assert-Equal $pickTabName ([string](Get-Poe1CnProp -Object $result -Path "tabName")) "tab name mismatch in results"
        }
    }

    Test-Case "query-tab-index-filter" {
        if ($bestTabIndex -lt 0) { throw "no stash tab index available" }
        $expected = 0
        foreach ($item in $stashItems) {
            $tabIndexValue = Get-Poe1CnProp -Object $item -Path "tabIndex"
            if ($null -eq $tabIndexValue) { continue }
            if ([int]$tabIndexValue -eq $bestTabIndex) { $expected++ }
        }
        $results = @(Find-Poe1CnItems -Root $tempRoot -Tab ([int]$bestTabIndex) -Limit 0)
        Assert-Equal $expected $results.Count "tab-index result count"
        foreach ($result in $results) {
            Assert-Equal $bestTabIndex ([int](Get-Poe1CnProp -Object $result -Path "tabIndex")) "tab index mismatch in results"
        }
    }

    Test-Case "query-ilvl-range" {
        if ($ilvlValues.Count -eq 0) { throw "no item with ilvl" }
        $expected = $ilvlValues.Count
        $results = @(Find-Poe1CnItems -Root $tempRoot -MinIlvl $minIlvl -MaxIlvl $maxIlvl -Limit 0)
        Assert-Equal $expected $results.Count "ilvl full-range count"
        $midIlvl = [int](($minIlvl + $maxIlvl) / 2)
        $expectedAbove = 0
        foreach ($ilvl in $ilvlValues) { if ([int]$ilvl -ge $midIlvl) { $expectedAbove++ } }
        $resultsAbove = @(Find-Poe1CnItems -Root $tempRoot -MinIlvl $midIlvl -Limit 0)
        Assert-Equal $expectedAbove $resultsAbove.Count "ilvl min-range count"
        foreach ($result in $resultsAbove) {
            Assert-True (([int](Get-Poe1CnProp -Object $result -Path "ilvl")) -ge $midIlvl) "ilvl below min bound in results"
        }
    }

    Test-Case "query-limit" {
        $limitResults = @(Find-Poe1CnItems -Root $tempRoot -Kind "equipment" -Limit 5)
        $expectedLimit = 5
        if (@($equipmentItems).Count -lt 5) { $expectedLimit = @($equipmentItems).Count }
        Assert-Equal $expectedLimit $limitResults.Count "limit=5 count"
        $single = @(Find-Poe1CnItems -Root $tempRoot -Kind "stash" -Limit 1)
        Assert-Equal 1 $single.Count "limit=1 count"
        foreach ($result in $single) {
            Assert-True (Test-Poe1CnProp -Object $result -Name "MatchedLines") "MatchedLines property missing"
        }
    }

    Test-Case "query-snapshot-resolution" {
        $byDir = @(Find-Poe1CnItems -Root $tempRoot -SnapshotDir $snapDir -Kind "stash" -Limit 0)
        Assert-Equal (@($stashItems).Count) $byDir.Count "SnapshotDir resolution count"
        $byId = @(Find-Poe1CnItems -Root $tempRoot -SnapshotId $snapshotId -Kind "stash" -Limit 0)
        Assert-Equal (@($stashItems).Count) $byId.Count "SnapshotId resolution count"
        $byLatest = @(Find-Poe1CnItems -Root $tempRoot -SnapshotId "latest" -Kind "stash" -Limit 0)
        Assert-Equal (@($stashItems).Count) $byLatest.Count "latest resolution count"
    }

    Test-Case "query-combined-filters" {
        if ($pickTabName.Length -eq 0) { throw "no tab name available" }
        $expected = 0
        foreach ($item in $stashItems) {
            if ([string](Get-Poe1CnProp -Object $item -Path "tabName") -ne $pickTabName) { continue }
            if (([string](Get-Poe1CnProp -Object $item -Path "rarity")).ToLowerInvariant() -ne "gem") { continue }
            $expected++
        }
        if ($expected -eq 0) { throw "no gem item in picked tab (fixture changed)" }
        $limit = 10
        if ($expected -lt $limit) { $limit = $expected }
        $results = @(Find-Poe1CnItems -Root $tempRoot -Kind "stash" -Tab $pickTabName -Rarity "gem" -Limit $limit)
        Assert-Equal $limit $results.Count "combined filter count"
        foreach ($result in $results) {
            Assert-Equal "stash" ([string](Get-Poe1CnProp -Object $result -Path "locationKind")) "combined kind"
            Assert-Equal $pickTabName ([string](Get-Poe1CnProp -Object $result -Path "tabName")) "combined tab"
            Assert-Equal "gem" (([string](Get-Poe1CnProp -Object $result -Path "rarity")).ToLowerInvariant()) "combined rarity"
        }
    }

    Test-Case "query-invalid-regex-throws" {
        $thrown = $false
        try {
            [void](Find-Poe1CnItems -Root $tempRoot -Text "([unclosed" -Regex)
        } catch {
            $thrown = $true
            Assert-True ($_.Exception.Message.IndexOf("InvalidRegex") -ge 0) "unexpected error message"
        }
        Assert-True $thrown "invalid regex should throw"
    }

    Test-Case "query-missing-snapshot-throws" {
        $thrown = $false
        try {
            [void](Find-Poe1CnItems -Root $tempRoot -SnapshotId "19000101-000000")
        } catch {
            $thrown = $true
            Assert-True ($_.Exception.Message.IndexOf("SnapshotNotFound") -ge 0) "unexpected error message"
        }
        Assert-True $thrown "missing snapshot should throw"
    }

    Test-Case "query-item-history" {
        if ($eventItemKey.Length -eq 0) { throw "history fixture has no events" }
        $byKey = @(Get-Poe1CnItemHistory -Root $tempRoot -ItemKey $eventItemKey -Limit 0)
        Assert-True ($byKey.Count -gt 0) "no events for itemKey"
        foreach ($event in $byKey) {
            Assert-Equal $eventItemKey ([string](Get-Poe1CnProp -Object $event -Path "itemKey")) "itemKey mismatch"
        }
        if ($eventTypeLine.Length -ge 2) {
            $namePart = $eventTypeLine.Substring(0, 2)
            $byName = @(Get-Poe1CnItemHistory -Root $tempRoot -Name $namePart -Limit 0)
            Assert-True ($byName.Count -gt 0) "no events for name filter"
        }
        $limited = @(Get-Poe1CnItemHistory -Root $tempRoot -ItemKey $eventItemKey -Limit 1)
        Assert-Equal 1 $limited.Count "history limit=1"
    }

    Test-Case "query-item-history-newest-first" {
        $all = @(Get-Poe1CnItemHistory -Root $tempRoot -Limit 0)
        Assert-True ($all.Count -ge 2) "need at least two events"
        $firstTime = [string](Get-Poe1CnProp -Object $all[0] -Path "time")
        $lastTime = [string](Get-Poe1CnProp -Object $all[$all.Count - 1] -Path "time")
        Assert-True ($firstTime -ge $lastTime) "history is not newest-first"
    }

    Test-Case "query-character-history" {
        $rows = @(Get-Poe1CnCharacterHistory -Root $tempRoot -Limit 0)
        Assert-True ($rows.Count -gt 0) "character history empty"
        foreach ($row in $rows) {
            Assert-True (([string](Get-Poe1CnProp -Object $row -Path "snapshotId")).Length -gt 0) "character row snapshotId missing"
        }
        $limited = @(Get-Poe1CnCharacterHistory -Root $tempRoot -Limit 1)
        Assert-Equal 1 $limited.Count "character history limit=1"
        $firstTime = [string](Get-Poe1CnProp -Object $rows[0] -Path "time")
        $lastTime = [string](Get-Poe1CnProp -Object $rows[$rows.Count - 1] -Path "time")
        Assert-True ($firstTime -ge $lastTime) "character history is not newest-first"
    }

    Test-Case "query-history-missing-files" {
        $emptyRoot = Join-Path $tempRoot "emptyroot"
        [void][IO.Directory]::CreateDirectory($emptyRoot)
        $itemEvents = @(Get-Poe1CnItemHistory -Root $emptyRoot -Limit 10)
        Assert-Equal 0 $itemEvents.Count "missing items.jsonl should yield no events"
        $charRows = @(Get-Poe1CnCharacterHistory -Root $emptyRoot -Limit 10)
        Assert-Equal 0 $charRows.Count "missing character.jsonl should yield no rows"
    }

    Test-Case "query-saved-queries-crud" {
        $queriesPath = Join-Poe1CnPath -Root $tempRoot -Relative "queries.json"
        if ([IO.File]::Exists($queriesPath)) { Remove-Item -Path $queriesPath -Force }
        $emptyQueries = Get-Poe1CnSavedQueries -Root $tempRoot
        Assert-Equal 1 ([int](Get-Poe1CnProp -Object $emptyQueries -Path "schema")) "empty queries schema"
        Assert-Equal 0 (@(Get-Poe1CnProp -Object $emptyQueries -Path "queries")).Count "empty queries count"

        $filter = @{ Kind = "equipment"; Limit = 7 }
        $saved = Save-Poe1CnQuery -Root $tempRoot -Name "equipment-seven" -Filter $filter -Description "equipment only"
        Assert-True ($null -ne $saved) "Save-Poe1CnQuery returned null"
        Assert-True ([IO.File]::Exists($queriesPath)) "queries.json missing"
        $fileBytes = [IO.File]::ReadAllBytes($queriesPath)
        Assert-False ($fileBytes.Length -ge 3 -and $fileBytes[0] -eq 0xEF -and $fileBytes[1] -eq 0xBB -and $fileBytes[2] -eq 0xBF) "queries.json has BOM"

        $stored = Get-Poe1CnSavedQueries -Root $tempRoot
        Assert-Equal 1 (@(Get-Poe1CnProp -Object $stored -Path "queries")).Count "saved query count"
        $direct = @(Find-Poe1CnItems -Root $tempRoot -Kind "equipment" -Limit 7)
        $invoked = @(Invoke-Poe1CnSavedQuery -Root $tempRoot -Name "equipment-seven")
        Assert-Equal $direct.Count $invoked.Count "invoke saved query result count"

        [void](Save-Poe1CnQuery -Root $tempRoot -Name "equipment-seven" -Filter $filter -Description "equipment only updated")
        $stored = Get-Poe1CnSavedQueries -Root $tempRoot
        Assert-Equal 1 (@(Get-Poe1CnProp -Object $stored -Path "queries")).Count "upsert should keep one entry"
        $updated = @(Get-Poe1CnProp -Object $stored -Path "queries")[0]
        Assert-Equal "equipment only updated" ([string](Get-Poe1CnProp -Object $updated -Path "description")) "description not updated"

        [void](Save-Poe1CnQuery -Root $tempRoot -Name "tree-jewels" -Filter @{ Kind = "tree" })
        $stored = Get-Poe1CnSavedQueries -Root $tempRoot
        Assert-Equal 2 (@(Get-Poe1CnProp -Object $stored -Path "queries")).Count "second saved query"

        $removed = Remove-Poe1CnSavedQuery -Root $tempRoot -Name "equipment-seven"
        Assert-Equal $true $removed "remove should return true"
        $stored = Get-Poe1CnSavedQueries -Root $tempRoot
        Assert-Equal 1 (@(Get-Poe1CnProp -Object $stored -Path "queries")).Count "query count after remove"
        $removedAgain = Remove-Poe1CnSavedQuery -Root $tempRoot -Name "equipment-seven"
        Assert-Equal $false $removedAgain "removing a missing query should return false"

        $thrown = $false
        try {
            [void](Invoke-Poe1CnSavedQuery -Root $tempRoot -Name "equipment-seven")
        } catch {
            $thrown = $true
            Assert-True ($_.Exception.Message.IndexOf("SavedQueryNotFound") -ge 0) "unexpected error message"
        }
        Assert-True $thrown "invoking a missing saved query should throw"
    }

    Test-Case "query-saved-query-type-filters" {
        $queriesPath = Join-Poe1CnPath -Root $tempRoot -Relative "queries.json"
        if ([IO.File]::Exists($queriesPath)) { Remove-Item -Path $queriesPath -Force }
        if ($pickTabName.Length -eq 0) { throw "no tab name available" }
        $filter = @{
            Kind   = "stash"
            Tab    = $pickTabName
            Rarity = @("gem")
            Limit  = 5
        }
        [void](Save-Poe1CnQuery -Root $tempRoot -Name "gem-tab" -Filter $filter)
        $direct = @(Find-Poe1CnItems -Root $tempRoot -Kind "stash" -Tab $pickTabName -Rarity "gem" -Limit 5)
        $invoked = @(Invoke-Poe1CnSavedQuery -Root $tempRoot -Name "gem-tab")
        Assert-Equal $direct.Count $invoked.Count "typed saved query result count"
        Assert-True ($direct.Count -gt 0) "typed saved query returned no results"
    }

    if ($KeepArtifacts) {
        $artifactsDir = Join-Path -Path $testsDir -ChildPath "artifacts"
        [void][IO.Directory]::CreateDirectory($artifactsDir)
        if ($reportPath.Length -gt 0 -and [IO.File]::Exists($reportPath)) {
            $artifactPath = Join-Path -Path $artifactsDir -ChildPath "report-sample.html"
            [IO.File]::Copy($reportPath, $artifactPath, $true)
            [IO.File]::Copy((Join-Path $snapDir "normalized\summary.json"), (Join-Path $artifactsDir "summary-sample.json"), $true)
            Write-Poe1CnTestMessage ("ARTIFACTS: " + $artifactPath) "Cyan"
        }
        Write-Poe1CnTestMessage ("TEMP ROOT: " + $tempRoot) "Cyan"
    }
} catch {
    $setupError = $_.Exception.Message
    $script:FailCount++
    Write-Poe1CnTestMessage ("FAIL: setup -> " + $setupError) "Red"
} finally {
    if (-not $KeepArtifacts -and $tempRoot.Length -gt 0 -and [IO.Directory]::Exists($tempRoot)) {
        try {
            Remove-Item -Path $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        } catch {
        }
    }
}

Write-Poe1CnTestMessage ""
Write-Poe1CnTestMessage ("SUMMARY: PASS=" + $script:PassCount + " FAIL=" + $script:FailCount + " SKIP=" + $script:SkipCount)
if ($script:Failures.Count -gt 0) {
    Write-Poe1CnTestMessage "FAILURES:" "Red"
    foreach ($failure in $script:Failures) { Write-Poe1CnTestMessage ("  - " + $failure) "Red" }
}
if ($script:FailCount -gt 0) { exit 1 }
exit 0
