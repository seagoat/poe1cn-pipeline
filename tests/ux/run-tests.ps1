# PoE1 CN browser export / import + GUI tool window offline tests (CONTRACT 19).
# Owner: ux-dev. ASCII only. Windows PowerShell 5.1 / PowerShell 7.
#
# Run:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\ux\run-tests.ps1
#
# Exit code 0 = all green, 1 = at least one FAIL. Prints PASS: / FAIL: / SKIP: lines.
#
# What it covers (fully offline; the only filesystem writes are a throw-away
# temp pipeline root under %TEMP% plus the tool's default generated bookmarklet
# page in tools/bookmarklet/):
#   1) New-Poe1CnBrowserExportBundle: rebuild a browser-export bundle from a real
#      snapshot's raw responses (newest complete snapshot; fixture fallback)
#   2) Import-Poe1CnBrowserExport: snapshot dir + raw files + manifest
#      (source=browser-export) + normalized counts that match the fetch snapshot
#      (equipment 17 / inventory 3 / stash items / tabs 22) + history + index
#   3) bundle validation errors (missing schema / wrong version / missing fields)
#      and re-import behaviour (SNAPSHOT_EXISTS, -Force)
#   4) New-Poe1CnBookmarkletPage: Chinese instruction page with a draggable
#      javascript: bookmarklet link (ASCII-only javascript payload, bundle schema,
#      stash pagination constants, default output path)
#   5) PoE1CN-Tool.ps1: PowerShell parser syntax check + source assertions only;
#      the GUI is never launched by this test.

param(
    [switch]$KeepArtifacts
)

$ErrorActionPreference = "Stop"

$testsRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($testsRoot)) { $testsRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
$pipelineRoot = Split-Path -Parent (Split-Path -Parent $testsRoot)

$script:PassCount = 0
$script:FailCount = 0
$script:SkipCount = 0
$script:Failures = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------------------
# Test harness
# ---------------------------------------------------------------------------

function Write-PassTest {
    param([string]$Name)
    $script:PassCount = $script:PassCount + 1
    Write-Host ("PASS: " + $Name) -ForegroundColor Green
}

function Write-FailTest {
    param([string]$Name, [string]$Reason)
    $script:FailCount = $script:FailCount + 1
    [void]$script:Failures.Add($Name + " -> " + $Reason)
    Write-Host ("FAIL: " + $Name + " -> " + $Reason) -ForegroundColor Red
}

function Write-SkipTest {
    param([string]$Name, [string]$Reason)
    $script:SkipCount = $script:SkipCount + 1
    Write-Host ("SKIP: " + $Name + " -> " + $Reason) -ForegroundColor Yellow
}

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        Write-PassTest $Name
    } catch {
        Write-FailTest $Name $_.Exception.Message
    }
}

function Assert-True {
    param($Condition, [string]$Message = "expected a true condition")
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param($Condition, [string]$Message = "expected a false condition")
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = "values differ")
    if ($null -eq $Expected -and $null -eq $Actual) { return }
    if ($Expected -ne $Actual) {
        throw ($Message + " (expected=[" + [string]$Expected + "] actual=[" + [string]$Actual + "])")
    }
}

function Assert-Contains {
    param([string]$Haystack, [string]$Needle, [string]$Message = "text not found")
    if ($null -eq $Haystack) { throw ($Message + " (haystack is null)") }
    if ($Haystack.IndexOf($Needle, [StringComparison]::Ordinal) -lt 0) {
        throw ($Message + " (needle=[" + $Needle + "])")
    }
}

function Assert-FileExists {
    param([string]$Path, [string]$Message = "file does not exist")
    if (-not [IO.File]::Exists($Path)) { throw ($Message + " (" + $Path + ")") }
}

function Assert-DirectoryExists {
    param([string]$Path, [string]$Message = "directory does not exist")
    if (-not [IO.Directory]::Exists($Path)) { throw ($Message + " (" + $Path + ")") }
}

function Get-UiText {
    param([string]$Base64)
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Base64))
}

function Get-TestFileText {
    param([string]$Path)
    return [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
}

function Test-AsciiFile {
    param([string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        throw ("file has a UTF-8 BOM: " + $Path)
    }
    for ($index = 0; $index -lt $bytes.Length; $index++) {
        if ($bytes[$index] -gt 127) {
            throw ("non-ASCII byte " + [string]$bytes[$index] + " at offset " + [string]$index + " in " + $Path)
        }
    }
}

function Test-ScriptSyntax {
    param([string]$Path)
    Assert-FileExists -Path $Path
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.PSParser]::Tokenize((Get-TestFileText -Path $Path), [ref]$errors)
    if ($null -ne $errors -and $errors.Count -gt 0) {
        $firstMessage = [string]$errors[0].Message
        throw ("syntax errors in " + $Path + ": " + $firstMessage)
    }
}

function Get-CompressedJsonText {
    param([string]$Path)
    $data = ConvertFrom-Poe1CnJsonText -Text (Get-TestFileText -Path $Path)
    return (ConvertTo-Poe1CnJsonText -Data $data -Compress)
}

# ---------------------------------------------------------------------------
# Localised expected strings (base64 so this test file stays ASCII)
# ---------------------------------------------------------------------------
$expectedTitle = Get-UiText "5rWB5pS+MeWbveacjeaVsOaNruW3peWFtw=="          # tool window title
$expectedFileName = Get-UiText "5a+85Ye65Zu95pyN5pWw5o2uLmh0bWw="          # default bookmarklet page name
$wordBookmark = Get-UiText "5Lmm562+"                                        # bookmark
$wordBrowser = Get-UiText "5rWP6KeI5Zmo"                                     # browser
$wordStash = Get-UiText "5LuT5bqT"                                           # stash
$wordImport = Get-UiText "5a+85YWl"                                          # import
$wordDragHint = Get-UiText "5ouW5Yiw5rWP6KeI5Zmo5Lmm562+5qCP"               # drag-to-bookmarks hint
$wordUsage = Get-UiText "5L2/55So5q2l6aqk"                                   # usage steps
$wordSecurity = Get-UiText "5a6J5YWo5o+Q56S6"                                # security notice
$wordCharacter = Get-UiText "6KeS6Imy"                                       # character
$wordExportDone = Get-UiText "5a+85Ye65a6M5oiQ"                              # export finished

# ---------------------------------------------------------------------------
# Setup: modules + temporary pipeline root
# ---------------------------------------------------------------------------
$script:TempRoot = Join-Path ([IO.Path]::GetTempPath()) ("poe1cn-ux-tests-" + [Guid]::NewGuid().ToString("N"))
$script:ExitCode = 0
$script:SourceInfo = $null
$script:ExpectedCounts = $null
$script:BundlePath = ""
$script:ImportRoot = Join-Path $script:TempRoot "pipeline"
$script:ImportSnapshotId = "browserimport-001"
$bookmarkletPagePath = ""
$bookmarkletDefaultPath = ""

try {
    [void][IO.Directory]::CreateDirectory($script:TempRoot)
    [void][IO.Directory]::CreateDirectory($script:ImportRoot)

    . (Join-Path (Join-Path $pipelineRoot "lib") "Util.ps1")
    . (Join-Path (Join-Path $pipelineRoot "lib") "Store.ps1")
    . (Join-Path (Join-Path $pipelineRoot "lib") "BrowserImport.ps1")

    # The test harness must keep going after a failed assertion.
    $ErrorActionPreference = "Continue"

    Test-Case "modules loaded: Import-Poe1CnBrowserExport" {
        Assert-True ($null -ne (Get-Command Import-Poe1CnBrowserExport -ErrorAction SilentlyContinue)) "function missing"
    }
    Test-Case "modules loaded: New-Poe1CnBookmarkletPage" {
        Assert-True ($null -ne (Get-Command New-Poe1CnBookmarkletPage -ErrorAction SilentlyContinue)) "function missing"
    }
    Test-Case "modules loaded: New-Poe1CnBrowserExportBundle" {
        Assert-True ($null -ne (Get-Command New-Poe1CnBrowserExportBundle -ErrorAction SilentlyContinue)) "function missing"
    }
    Test-Case "localised label table decodes" {
        $fileNameLabel = Get-Poe1CnBrowserLabel -Key "fileName"
        Assert-Equal $expectedFileName $fileNameLabel "fileName label decode"
        Assert-True ((Get-Poe1CnBrowserLabel -Key "jsDone").Length -gt 0) "jsDone label is empty"
    }

    # -----------------------------------------------------------------------
    # Pick a source snapshot: newest complete snapshot with raw responses,
    # otherwise the shared partial fixture tests/fixtures/snapshot-sample.
    # -----------------------------------------------------------------------
    $sourceSnapshotId = ""
    $sourceSnapshotDir = ""
    $sourceRawDir = ""
    $sourceNumTabs = 0
    $sourceIsComplete = $false
    $sourceSummary = $null
    $sourceIndexCounts = $null

    try {
        $indexEntries = @(Get-Poe1CnSnapshotList -Root $pipelineRoot -Limit 0)
    } catch {
        $indexEntries = @()
    }
    foreach ($indexEntry in $indexEntries) {
        if ($null -eq $indexEntry) { continue }
        if (-not [bool](Get-Poe1CnProp -Object $indexEntry -Path "ok")) { continue }
        $candidateId = [string](Get-Poe1CnProp -Object $indexEntry -Path "snapshotId")
        $candidateDir = Join-Path (Join-Path (Join-Path $pipelineRoot "data") "snapshots") $candidateId
        $candidateRaw = Join-Path $candidateDir "raw"
        $requiredFilesOk = $true
        foreach ($requiredName in @("characters", "items", "passives", "stash_tabs", "stash_tab_0")) {
            if (-not [IO.File]::Exists((Join-Path $candidateRaw ($requiredName + ".json")))) {
                $requiredFilesOk = $false
                break
            }
        }
        if (-not $requiredFilesOk) { continue }
        $candidateNumTabs = 0
        try {
            $stashData = ConvertFrom-Poe1CnJsonText -Text (Get-TestFileText -Path (Join-Path $candidateRaw "stash_tabs.json"))
            $candidateNumTabs = [int](Get-Poe1CnProp -Object $stashData -Path "numTabs")
        } catch {
            $candidateNumTabs = 0
        }
        if ($candidateNumTabs -le 0) { continue }
        $candidateComplete = $true
        for ($tabIndex = 0; $tabIndex -lt $candidateNumTabs; $tabIndex++) {
            if (-not [IO.File]::Exists((Join-Path $candidateRaw ("stash_tab_" + [string]$tabIndex + ".json")))) {
                $candidateComplete = $false
                break
            }
        }
        if (-not $candidateComplete) { continue }
        $sourceSnapshotId = $candidateId
        $sourceSnapshotDir = $candidateDir
        $sourceRawDir = $candidateRaw
        $sourceNumTabs = $candidateNumTabs
        $sourceIsComplete = $true
        $sourceIndexCounts = Get-Poe1CnProp -Object $indexEntry -Path "counts"
        $sourceSummaryPath = Join-Path $candidateDir "normalized\summary.json"
        if ([IO.File]::Exists($sourceSummaryPath)) { $sourceSummary = Read-Poe1CnJson -Path $sourceSummaryPath }
        break
    }
    if ($sourceSnapshotId.Length -eq 0) {
        $fixtureDir = Join-Path (Join-Path $pipelineRoot "tests\fixtures") "snapshot-sample"
        $fixtureRaw = Join-Path $fixtureDir "raw"
        if ([IO.File]::Exists((Join-Path $fixtureRaw "items.json"))) {
            $sourceSnapshotDir = $fixtureDir
            $sourceRawDir = $fixtureRaw
            $sourceNumTabs = 22
            $fixtureStashPath = Join-Path $fixtureRaw "stash_tabs.json"
            if ([IO.File]::Exists($fixtureStashPath)) {
                try {
                    $fixtureStash = ConvertFrom-Poe1CnJsonText -Text (Get-TestFileText -Path $fixtureStashPath)
                    $fixtureNumTabs = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $fixtureStash -Path "numTabs")
                    if ($null -ne $fixtureNumTabs) { $sourceNumTabs = [int]$fixtureNumTabs }
                } catch { }
            }
            $sourceIsComplete = $false
            $sourceSummaryPath = Join-Path $fixtureDir "normalized\summary.json"
            if ([IO.File]::Exists($sourceSummaryPath)) { $sourceSummary = Read-Poe1CnJson -Path $sourceSummaryPath }
            $sourceIndexCounts = $null
        }
    }

    $script:SourceInfo = @{
        Id = $sourceSnapshotId
        Dir = $sourceSnapshotDir
        RawDir = $sourceRawDir
        NumTabs = $sourceNumTabs
        Complete = $sourceIsComplete
    }

    if ($sourceSnapshotDir.Length -eq 0) {
        Write-SkipTest "source snapshot available" "no complete snapshot in data/snapshots and no tests/fixtures/snapshot-sample"
    } else {
        if ($sourceIsComplete) {
            Write-PassTest ("source snapshot available: " + $sourceSnapshotId + " (complete, " + [string]$sourceNumTabs + " stash tabs)")
        } else {
            Write-PassTest "source snapshot available: tests/fixtures/snapshot-sample (partial fixture)"
        }

        # -------------------------------------------------------------------
        # Build the bundle fixture from the real snapshot raw responses.
        # -------------------------------------------------------------------
        $script:BundlePath = Join-Path $script:TempRoot "poe1cn-browser-export-test.json"
        $bundleInfo = $null
        Test-Case "New-Poe1CnBrowserExportBundle writes a bundle" {
            $script:BundleInfo = New-Poe1CnBrowserExportBundle -Root $pipelineRoot -SnapshotDir $sourceSnapshotDir -OutPath $script:BundlePath
            Assert-FileExists -Path $script:BundlePath
            Assert-True ((Get-Item -LiteralPath $script:BundlePath).Length -gt 10000) "bundle is suspiciously small"
        }
        $bundleInfo = $script:BundleInfo
        $bundleData = $null
        if ($null -ne $bundleInfo) {
            $bundleData = ConvertFrom-Poe1CnJsonText -Text (Get-TestFileText -Path $script:BundlePath)
        }
        Test-Case "bundle schema is poe1cn-browser-export" {
            Assert-True ($null -ne $bundleData) "bundle did not parse"
            Assert-Equal "poe1cn-browser-export" ([string](Get-Poe1CnProp -Object $bundleData -Path "schema")) "schema"
        }
        Test-Case "bundle has responses object with required endpoints" {
            Assert-True ($null -ne (Get-Poe1CnProp -Object $bundleData -Path "responses")) "responses missing"
            Assert-True ($null -ne (Get-Poe1CnProp -Object $bundleData -Path "responses.characters")) "responses.characters missing"
            Assert-True ($null -ne (Get-Poe1CnProp -Object $bundleData -Path "responses.items")) "responses.items missing"
            Assert-True ($null -ne (Get-Poe1CnProp -Object $bundleData -Path "responses.passives")) "responses.passives missing"
            Assert-True ($null -ne (Get-Poe1CnProp -Object $bundleData -Path "responses.stash_tabs")) "responses.stash_tabs missing"
        }
        Test-Case "bundle has every stash tab page" {
            $pageCount = 0
            for ($tabIndex = 0; $tabIndex -lt $sourceNumTabs; $tabIndex++) {
                if ($null -ne (Get-Poe1CnProp -Object $bundleData -Path ("responses.stash_tab_" + [string]$tabIndex))) { $pageCount++ }
            }
            Assert-Equal $sourceNumTabs $pageCount "stash page count"
        }
        Test-Case "bundle carries account / character / league metadata" {
            $bundleAccount = [string](Get-Poe1CnProp -Object $bundleData -Path "accountName")
            $bundleCharacter = [string](Get-Poe1CnProp -Object $bundleData -Path "character")
            $bundleLeague = [string](Get-Poe1CnProp -Object $bundleData -Path "league")
            Assert-True ($bundleAccount.Length -gt 0) "accountName empty"
            Assert-True ($bundleCharacter.Length -gt 0) "character empty"
            Assert-True ($bundleLeague.Length -gt 0) "league empty"
        }
        Test-Case "New-Poe1CnBrowserExportBundle rejects a missing snapshot" {
            $threw = $false
            try {
                [void](New-Poe1CnBrowserExportBundle -Root $pipelineRoot -SnapshotDir "definitely-not-a-snapshot-xyz" -OutPath (Join-Path $script:TempRoot "nope.json"))
            } catch {
                $threw = $true
                Assert-Contains $_.Exception.Message "SNAPSHOT_NOT_FOUND" "error kind"
            }
            Assert-True $threw "no exception raised"
        }

        # -------------------------------------------------------------------
        # Import the bundle into a throw-away pipeline root.
        # -------------------------------------------------------------------
        $summary = $null
        $snapshotDir = ""
        Test-Case "Import-Poe1CnBrowserExport returns a normalized summary" {
            $script:ImportSummary = Import-Poe1CnBrowserExport -Root $script:ImportRoot -Path $script:BundlePath -SnapshotId $script:ImportSnapshotId
            Assert-True ($null -ne $script:ImportSummary) "summary is null"
        }
        $summary = $script:ImportSummary
        if ($null -ne $summary) {
            $snapshotDir = Join-Path (Join-Path (Join-Path $script:ImportRoot "data") "snapshots") $script:ImportSnapshotId
            $rawDir = Join-Path $snapshotDir "raw"
            $normalizedDir = Join-Path $snapshotDir "normalized"
            $counts = Get-Poe1CnProp -Object $summary -Path "counts"
            $importedCharacter = [string](Get-Poe1CnProp -Object $summary -Path "character.name")

            Test-Case "import created the snapshot directory tree" {
                Assert-DirectoryExists -Path $snapshotDir
                Assert-DirectoryExists -Path $rawDir
                Assert-DirectoryExists -Path $normalizedDir
            }
            Test-Case "import wrote required raw responses" {
                foreach ($requiredName in @("characters", "items", "passives", "stash_tabs")) {
                    Assert-FileExists -Path (Join-Path $rawDir ($requiredName + ".json")) "missing raw response"
                }
            }
            Test-Case "import wrote every stash tab page" {
                $writtenPages = 0
                for ($tabIndex = 0; $tabIndex -lt $sourceNumTabs; $tabIndex++) {
                    if ([IO.File]::Exists((Join-Path $rawDir ("stash_tab_" + [string]$tabIndex + ".json")))) { $writtenPages++ }
                }
                Assert-Equal $sourceNumTabs $writtenPages "stash tab page file count"
            }
            Test-Case "import wrote raw/manifest.json with source=browser-export" {
                $manifestPath = Join-Path $rawDir "manifest.json"
                Assert-FileExists -Path $manifestPath
                $manifest = Read-Poe1CnJson -Path $manifestPath
                Assert-Equal 2 ([string](Get-Poe1CnProp -Object $manifest -Path "schema")) "manifest schema"
                Assert-Equal "browser-export" ([string](Get-Poe1CnProp -Object $manifest -Path "source")) "manifest source"
                Assert-Equal $script:ImportSnapshotId ([string](Get-Poe1CnProp -Object $manifest -Path "snapshotId")) "manifest snapshotId"
                Assert-Equal $true ([bool](Get-Poe1CnProp -Object $manifest -Path "ok")) "manifest ok"
            }
            Test-Case "import wrote normalized/items.json + summary.json" {
                Assert-FileExists -Path (Join-Path $normalizedDir "items.json") "normalized items.json"
                Assert-FileExists -Path (Join-Path $normalizedDir "summary.json") "normalized summary.json"
                $storedSummary = Read-Poe1CnJson -Path (Join-Path $normalizedDir "summary.json")
                Assert-Equal $script:ImportSnapshotId ([string](Get-Poe1CnProp -Object $storedSummary -Path "snapshotId")) "stored summary snapshotId"
            }
            Test-Case "imported character matches the bundle" {
                $bundleCharacter = [string](Get-Poe1CnProp -Object $bundleData -Path "character")
                Assert-True ($importedCharacter.Length -gt 0) "character name empty"
                Assert-Equal $bundleCharacter $importedCharacter "character name"
            }
            Test-Case "imported snapshot is indexed under its character channel" {
                $index = Read-Poe1CnJson -Path (Join-Path (Join-Path $script:ImportRoot "data") "index.json")
                $entry = $null
                foreach ($row in @(Get-Poe1CnProp -Object $index -Path "snapshots")) {
                    if ([string](Get-Poe1CnProp -Object $row -Path "snapshotId") -eq $script:ImportSnapshotId) { $entry = $row; break }
                }
                Assert-True ($null -ne $entry) "index entry missing"
                Assert-Equal $importedCharacter ([string](Get-Poe1CnProp -Object $entry -Path "characterName")) "index characterName"
                $latestMap = Get-Poe1CnProp -Object $index -Path "latestByCharacter"
                Assert-Equal $script:ImportSnapshotId ([string](Get-Poe1CnProp -Object $latestMap -Path $importedCharacter)) "index latestByCharacter"
                Assert-Equal $script:ImportSnapshotId ([IO.File]::ReadAllText((Join-Path (Join-Path $script:ImportRoot "data") "latest.txt"), [Text.Encoding]::UTF8)).Trim() "latest.txt after import"
            }
            Test-Case "normalized equipment count == 17" {
                Assert-Equal 17 ([int](Get-Poe1CnProp -Object $counts -Path "equipment")) "equipment count"
            }
            Test-Case "normalized inventory count matches the source snapshot" {
                $expectedInventory = 3
                $sourceSummaryPath = Join-Path (Join-Path $sourceSnapshotDir "normalized") "summary.json"
                if ([IO.File]::Exists($sourceSummaryPath)) {
                    $sourceSummary = Read-Poe1CnJson -Path $sourceSummaryPath
                    $sourceCounts = Get-Poe1CnProp -Object $sourceSummary -Path "counts"
                    if ($null -ne $sourceCounts) {
                        $value = Get-Poe1CnProp -Object $sourceCounts -Path "inventory"
                        if ($null -ne $value) { $expectedInventory = [int]$value }
                    }
                }
                Assert-Equal $expectedInventory ([int](Get-Poe1CnProp -Object $counts -Path "inventory")) "inventory count"
            }
            Test-Case "normalized stash tab count == 22" {
                Assert-Equal 22 ([int](Get-Poe1CnProp -Object $counts -Path "stashTabs")) "stash tab count"
            }

            # Expected counts come from the source snapshot itself (fetch result)
            # so the assertions keep working when the account data changes.
            $expected = $null
            if ($sourceIsComplete) {
                if ($null -ne $sourceSummary) {
                    $expected = Get-Poe1CnProp -Object $sourceSummary -Path "counts"
                } elseif ($null -ne $sourceIndexCounts) {
                    $expected = $sourceIndexCounts
                }
            } else {
                $expected = @{
                    characters = 4; equipment = 17; inventory = 3; treeJewels = 7
                    stashTabs = 22; stashTabMetadata = 18; stashTabFiles = 4
                    stashItems = 344; passiveNodes = 116
                }
            }
            $script:ExpectedCounts = $expected
            if ($null -ne $expected) {
                Test-Case "normalized counts match the fetch snapshot (all keys)" {
                    foreach ($countKey in @("characters", "equipment", "inventory", "treeJewels", "stashTabs", "stashTabMetadata", "stashTabFiles", "stashItems", "passiveNodes")) {
                        $expectedValue = Get-Poe1CnProp -Object $expected -Path $countKey
                        if ($null -eq $expectedValue) { continue }
                        $actualValue = Get-Poe1CnProp -Object $counts -Path $countKey
                        Assert-Equal ([int]$expectedValue) ([int]$actualValue) ("counts." + $countKey)
                    }
                }
                Test-Case "stash item count matches the fetch snapshot" {
                    $expectedStash = [int](Get-Poe1CnProp -Object $expected -Path "stashItems")
                    $actualStash = [int](Get-Poe1CnProp -Object $counts -Path "stashItems")
                    Assert-Equal $expectedStash $actualStash "stashItems"
                    if ($sourceIsComplete) { Write-Host ("    stashItems = " + [string]$actualStash + " (source snapshot " + $sourceSnapshotId + ")") }
                }
                Test-Case "total items == equipment + inventory + tree jewels + stash items" {
                    $totalExpected = [int](Get-Poe1CnProp -Object $counts -Path "equipment") +
                        [int](Get-Poe1CnProp -Object $counts -Path "inventory") +
                        [int](Get-Poe1CnProp -Object $counts -Path "treeJewels") +
                        [int](Get-Poe1CnProp -Object $counts -Path "stashItems")
                    Assert-Equal $totalExpected ([int](Get-Poe1CnProp -Object $counts -Path "totalItems")) "totalItems"
                }
            }
            Test-Case "raw responses round-trip semantically" {
                foreach ($responseName in @($bundleInfo.Responses)) {
                    $sourceFile = Join-Path $sourceRawDir ([string]$responseName + ".json")
                    $importedFile = Join-Path $rawDir ([string]$responseName + ".json")
                    Assert-FileExists -Path $importedFile "missing imported raw file"
                    if (-not [IO.File]::Exists($sourceFile)) { continue }
                    $sourceText = Get-CompressedJsonText -Path $sourceFile
                    $importedText = Get-CompressedJsonText -Path $importedFile
                    if ($sourceText -ne $importedText) { throw ("raw/" + [string]$responseName + ".json differs from the source snapshot") }
                }
            }
            Test-Case "index entry + latest.txt updated" {
                $indexPath = Join-Path (Join-Path $script:ImportRoot "data") "index.json"
                Assert-FileExists -Path $indexPath
                $index = Get-Poe1CnSnapshotIndex -Root $script:ImportRoot
                $entries = @(Get-Poe1CnProp -Object $index -Path "snapshots")
                Assert-Equal 1 $entries.Count "index entry count"
                $entry = $entries[0]
                Assert-Equal $script:ImportSnapshotId ([string](Get-Poe1CnProp -Object $entry -Path "snapshotId")) "index snapshotId"
                Assert-Equal $true ([bool](Get-Poe1CnProp -Object $entry -Path "ok")) "index ok"
                $latestPath = Join-Path (Join-Path $script:ImportRoot "data") "latest.txt"
                Assert-FileExists -Path $latestPath
                Assert-Equal $script:ImportSnapshotId ((Get-TestFileText -Path $latestPath).Trim()) "latest.txt"
            }
            Test-Case "history/character.jsonl appended" {
                $historyPath = Join-Path (Join-Path (Join-Path $script:ImportRoot "data") "history") "character.jsonl"
                Assert-FileExists -Path $historyPath
                Assert-Contains (Get-TestFileText -Path $historyPath) $script:ImportSnapshotId "history line"
            }
            Test-Case "re-import without -Force fails with SNAPSHOT_EXISTS" {
                $threw = $false
                try {
                    [void](Import-Poe1CnBrowserExport -Root $script:ImportRoot -Path $script:BundlePath -SnapshotId $script:ImportSnapshotId)
                } catch {
                    $threw = $true
                    Assert-Contains $_.Exception.Message "SNAPSHOT_EXISTS" "error kind"
                }
                Assert-True $threw "no exception raised"
            }
            Test-Case "-Force replaces the snapshot with identical counts" {
                $reimportSummary = Import-Poe1CnBrowserExport -Root $script:ImportRoot -Path $script:BundlePath -SnapshotId $script:ImportSnapshotId -Force
                $reimportCounts = Get-Poe1CnProp -Object $reimportSummary -Path "counts"
                Assert-Equal ([int](Get-Poe1CnProp -Object $counts -Path "equipment")) ([int](Get-Poe1CnProp -Object $reimportCounts -Path "equipment")) "equipment after force"
                Assert-Equal ([int](Get-Poe1CnProp -Object $counts -Path "stashItems")) ([int](Get-Poe1CnProp -Object $reimportCounts -Path "stashItems")) "stashItems after force"
            }
        } else {
            Write-SkipTest "import assertions" "Import-Poe1CnBrowserExport returned no summary"
        }

        # -------------------------------------------------------------------
        # Bundle validation errors (clear messages for bad input).
        # -------------------------------------------------------------------
        $badBundleDir = Join-Path $script:TempRoot "bad-bundles"
        [void][IO.Directory]::CreateDirectory($badBundleDir)
        $validateRoot = Join-Path $script:TempRoot "validation-root"
        [void][IO.Directory]::CreateDirectory($validateRoot)
        function Test-BadBundle {
            param([string]$Name, [string]$Json, [string]$Pattern)
            $path = Join-Path $badBundleDir ($Name + ".json")
            [IO.File]::WriteAllText($path, $Json, (New-Object Text.UTF8Encoding($false)))
            $threw = $false
            $message = ""
            try {
                [void](Import-Poe1CnBrowserExport -Root $validateRoot -Path $path -SnapshotId ("bad-" + $Name))
            } catch {
                $threw = $true
                $message = $_.Exception.Message
            }
            Assert-True $threw "import accepted an invalid bundle"
            Assert-Contains $message $Pattern "error message"
        }
        Test-Case "invalid bundle: not valid JSON" {
            Test-BadBundle -Name "notjson" -Json "{this is not json" -Pattern "INVALID_BUNDLE"
        }
        Test-Case "invalid bundle: missing schema" {
            Test-BadBundle -Name "noschema" -Json '{"capturedAt":"2026-01-01T00:00:00+08:00","responses":{}}' -Pattern "INVALID_BUNDLE: missing schema"
        }
        Test-Case "invalid bundle: unsupported schema version" {
            Test-BadBundle -Name "wrongschema" -Json '{"schema":"poe1cn-fetch-snapshot","responses":{}}' -Pattern "UNSUPPORTED_BUNDLE_SCHEMA"
        }
        Test-Case "invalid bundle: missing responses" {
            Test-BadBundle -Name "noresponses" -Json '{"schema":"poe1cn-browser-export","capturedAt":"2026-01-01T00:00:00+08:00"}' -Pattern "INVALID_BUNDLE: missing responses"
        }
        Test-Case "invalid bundle: missing characters response" {
            Test-BadBundle -Name "nocharacters" -Json '{"schema":"poe1cn-browser-export","responses":{"items":{"items":[]},"passives":{"hashes":[]}}}' -Pattern "INVALID_BUNDLE: responses.characters"
        }
        Test-Case "invalid bundle: missing items response" {
            Test-BadBundle -Name "noitems" -Json '{"schema":"poe1cn-browser-export","responses":{"characters":[{"name":"x"}],"passives":{"hashes":[]}}}' -Pattern "INVALID_BUNDLE: responses.items"
        }
        Test-Case "invalid bundle: missing passives response" {
            Test-BadBundle -Name "nopassives" -Json '{"schema":"poe1cn-browser-export","responses":{"characters":[{"name":"x"}],"items":{"items":[]}}}' -Pattern "INVALID_BUNDLE: responses.passives"
        }
        Test-Case "invalid bundle: missing file" {
            $missingPath = Join-Path $badBundleDir "does-not-exist.json"
            $threw = $false
            try {
                [void](Import-Poe1CnBrowserExport -Root $validateRoot -Path $missingPath)
            } catch {
                $threw = $true
                Assert-Contains $_.Exception.Message "BUNDLE_NOT_FOUND" "error kind"
            }
            Assert-True $threw "no exception raised"
        }
    }

    # -----------------------------------------------------------------------
    # Bookmarklet page generation (offline, no network).
    # -----------------------------------------------------------------------
    Test-Case "New-Poe1CnBookmarkletPage returns @{ Path }" {
        $script:BookmarkletPagePath = Join-Path (Join-Path $script:TempRoot "bookmarklet") "page.html"
        $pageResult = New-Poe1CnBookmarkletPage -Root $pipelineRoot -OutPath $script:BookmarkletPagePath
        Assert-True ($null -ne (Get-Poe1CnProp -Object $pageResult -Path "Path")) "result.Path missing"
        Assert-FileExists -Path $script:BookmarkletPagePath
    }
    $bookmarkletPagePath = $script:BookmarkletPagePath
    $pageHtml = ""
    if ([IO.File]::Exists($bookmarkletPagePath)) { $pageHtml = Get-TestFileText -Path $bookmarkletPagePath }
    Test-Case "bookmarklet page is non-trivial and UTF-8 without BOM" {
        Assert-True ($pageHtml.Length -gt 5000) "page is suspiciously small"
        $pageBytes = [IO.File]::ReadAllBytes($bookmarkletPagePath)
        Assert-False (($pageBytes.Length -ge 3) -and ($pageBytes[0] -eq 0xEF) -and ($pageBytes[1] -eq 0xBB) -and ($pageBytes[2] -eq 0xBF)) "page has a UTF-8 BOM"
    }
    Test-Case "bookmarklet page contains the Chinese instruction text" {
        foreach ($expectedWord in @($wordBookmark, $wordBrowser, $wordStash, $wordImport, $wordUsage, $wordSecurity)) {
            Assert-Contains $pageHtml $expectedWord "Chinese instruction text"
        }
        Assert-Contains $pageHtml $wordDragHint "drag hint"
        Assert-Contains $pageHtml $expectedTitle "tool window name"
    }
    Test-Case "bookmarklet page contains a draggable javascript: link" {
        Assert-Contains $pageHtml 'id="bookmarklet-link"' "bookmarklet link id"
        Assert-Contains $pageHtml 'draggable="true"' "draggable attribute"
        Assert-Contains $pageHtml 'href="javascript:' "javascript href"
    }
    Test-Case "bookmarklet payload documents the bundle contract" {
        Assert-Contains $pageHtml "poe1cn-browser-export" "bundle schema"
        Assert-Contains $pageHtml "https://poe.game.qq.com" "base url"
        Assert-Contains $pageHtml "poe1cn-browser-export-" "download file prefix"
        Assert-Contains $pageHtml ("poe1cn-browser-export-&lt;" + $wordCharacter + "&gt;") "download file name pattern"
    }
    Test-Case "bookmarklet payload covers the CN endpoints" {
        foreach ($endpoint in @("/character-window/get-characters", "/character-window/get-items",
                "/character-window/get-passive-skills", "/character-window/get-stash-items", "/api/profile")) {
            Assert-Contains $pageHtml $endpoint "endpoint used by the bookmarklet"
        }
    }
    Test-Case "bookmarklet payload has stash pagination constants (0.8s / max 30)" {
        Assert-Contains $pageHtml "STASH_DELAY_MS" "stash delay constant"
        Assert-Contains $pageHtml "= 800" "stash delay value"
        Assert-Contains $pageHtml "MAX_STASH_PAGES" "max pages constant"
        Assert-Contains $pageHtml "= 30" "max pages value"
        Assert-Contains $pageHtml "numTabs" "numTabs usage"
        Assert-Contains $pageHtml "Blob" "blob download"
        Assert-Contains $pageHtml "download" "anchor download"
    }
    Test-Case "bookmarklet javascript payload is pure ASCII" {
        $hrefMatch = [regex]::Match($pageHtml, 'href="(javascript:[^"]*)"')
        Assert-True $hrefMatch.Success "javascript href not found"
        $encodedHref = $hrefMatch.Groups[1].Value
        $decodedHref = $encodedHref.Replace("&quot;", '"').Replace("&lt;", "<").Replace("&gt;", ">").Replace("&amp;", "&")
        Assert-True ($decodedHref.Length -gt 4000) "bookmarklet payload is short"
        foreach ($character in $decodedHref.ToCharArray()) {
            if ([int]$character -gt 127) { throw "bookmarklet payload contains a non-ASCII character" }
        }
        Assert-Contains $decodedHref "JSON.stringify" "bundle serialisation"
    }
    Test-Case "default bookmarklet output path uses the localised file name" {
        $script:BookmarkletDefaultPath = (New-Poe1CnBookmarkletPage -Root $pipelineRoot).Path
        Assert-True ($script:BookmarkletDefaultPath.EndsWith($expectedFileName)) ("default path should end with " + $expectedFileName)
        Assert-DirectoryExists -Path (Split-Path -Parent $script:BookmarkletDefaultPath)
        Assert-FileExists -Path $script:BookmarkletDefaultPath
    }
    $bookmarkletDefaultPath = $script:BookmarkletDefaultPath

    # -----------------------------------------------------------------------
    # Bookmarklet JavaScript runtime checks (optional: only when node exists).
    # node --check parses the extracted bookmarklet; bookmarklet-sim.js runs it
    # against offline fetch/DOM stubs and returns a machine readable result.
    # -----------------------------------------------------------------------
    $script:BookmarkletJsPath = Join-Path $script:TempRoot "bookmarklet.js"
    Test-Case "bookmarklet javascript extracted from the page" {
        $hrefMatch = [regex]::Match($pageHtml, 'href="(javascript:[^"]*)"')
        Assert-True $hrefMatch.Success "javascript href not found"
        $encodedHref = $hrefMatch.Groups[1].Value
        $decodedHref = $encodedHref.Replace("&quot;", '"').Replace("&lt;", "<").Replace("&gt;", ">").Replace("&amp;", "&")
        $javascript = $decodedHref.Substring("javascript:".Length)
        Assert-True ($javascript.Length -gt 4000) "bookmarklet payload is short"
        [IO.File]::WriteAllText($script:BookmarkletJsPath, $javascript, (New-Object Text.UTF8Encoding($false)))
        Assert-FileExists -Path $script:BookmarkletJsPath
    }
    $nodeCommand = Get-Command node -ErrorAction SilentlyContinue
    if ($null -eq $nodeCommand) {
        Write-SkipTest "bookmarklet javascript passes node --check" "node is not installed"
        Write-SkipTest "bookmarklet simulated export flow" "node is not installed"
    } else {
        $nodeExe = [string]$nodeCommand.Source
        Test-Case "bookmarklet javascript passes node --check" {
            Assert-FileExists -Path $script:BookmarkletJsPath
            $checkOutput = & $nodeExe --check $script:BookmarkletJsPath 2>&1 | Out-String
            Assert-Equal 0 $LASTEXITCODE ("node --check failed: " + $checkOutput)
        }
        Test-Case "bookmarklet simulated export flow (offline fetch/DOM stubs)" {
            $simPath = Join-Path $testsRoot "bookmarklet-sim.js"
            Assert-FileExists -Path $simPath
            $simOutput = & $nodeExe $simPath $script:BookmarkletJsPath 2>&1 | Out-String
            Assert-Equal 0 $LASTEXITCODE ("node simulation failed: " + $simOutput)
            $resultLine = ""
            foreach ($outputLine in ($simOutput -split "`r?`n")) {
                if ($outputLine.StartsWith("RESULT:", [StringComparison]::Ordinal)) { $resultLine = $outputLine; break }
            }
            Assert-True ($resultLine.Length -gt 0) "simulation did not print a RESULT line"
            $simResult = ConvertFrom-Poe1CnJsonText -Text $resultLine.Substring("RESULT:".Length)
            Assert-True ($null -ne $simResult) "simulation result did not parse"
            Assert-Equal 0 (@($simResult.Errors).Count) ("simulation errors: " + (@($simResult.Errors) -join "; "))
            Assert-Equal 2 ([int]$simResult.ButtonCount) "selection/start buttons"
            Assert-Equal 7 ([int]$simResult.FetchCount) "fetch call count"
            Assert-Equal 3 ([int]$simResult.StashFetchCount) "stash page fetch count (numTabs=3)"
            $callsText = (@($simResult.Calls) -join "`n")
            Assert-Contains $callsText "GET /character-window/get-characters" "get-characters request"
            Assert-Contains $callsText "GET /api/profile" "profile request"
            Assert-Contains $callsText "POST /character-window/get-items" "get-items request"
            Assert-Contains $callsText "POST /character-window/get-passive-skills" "get-passive-skills request"
            Assert-Contains $callsText "POST /character-window/get-stash-items" "get-stash-items request"
            Assert-True ([bool]$simResult.BundlePresent) "bundle missing"
            Assert-Equal "poe1cn-browser-export" ([string]$simResult.Schema) "bundle schema"
            Assert-Equal "Hero" ([string]$simResult.Character) "bundle character"
            Assert-Equal "acct#1234" ([string]$simResult.AccountName) "bundle accountName"
            Assert-Equal "S31" ([string]$simResult.League) "bundle league"
            Assert-Equal "pc" ([string]$simResult.Realm) "bundle realm"
            Assert-True (([string]$simResult.CapturedAt).Length -gt 0) "bundle capturedAt"
            Assert-Equal "stash_tab_0,stash_tab_1,stash_tab_2" ((@($simResult.StashPageKeys)) -join ",") "stash page keys"
            Assert-True ([bool]$simResult.HasStashTabs) "stash_tabs response missing"
            Assert-Equal 1 ([int]$simResult.DownloadCount) "download count"
            Assert-True (([string]$simResult.FileName) -match '^poe1cn-browser-export-Hero-[0-9]{8}-[0-9]{6}\.json$') ("download file name pattern: " + [string]$simResult.FileName)
            $lastAlert = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$simResult.LastAlert))
            Assert-Contains $lastAlert $wordExportDone "done alert text"
            Assert-Contains $lastAlert ([string]$simResult.FileName) "done alert contains the file name"
        }
        Test-Case "bookmarklet simulation script source is pure ASCII" {
            Test-AsciiFile -Path (Join-Path $testsRoot "bookmarklet-sim.js")
        }
    }

    # -----------------------------------------------------------------------
    # GUI tool window: syntax check only (never launched by this test).
    # -----------------------------------------------------------------------
    $toolScriptPath = Join-Path $pipelineRoot "PoE1CN-Tool.ps1"
    $browserImportPath = Join-Path (Join-Path $pipelineRoot "lib") "BrowserImport.ps1"
    Test-Case "PoE1CN-Tool.ps1 passes the PowerShell parser" {
        Test-ScriptSyntax -Path $toolScriptPath
    }
    Test-Case "BrowserImport.ps1 passes the PowerShell parser" {
        Test-ScriptSyntax -Path $browserImportPath
    }
    Test-Case "PoE1CN-Tool.ps1 source is pure ASCII without BOM" {
        Test-AsciiFile -Path $toolScriptPath
    }
    Test-Case "BrowserImport.ps1 source is pure ASCII without BOM" {
        Test-AsciiFile -Path $browserImportPath
    }
    Test-Case "tests/ux/run-tests.ps1 source is pure ASCII without BOM" {
        Test-AsciiFile -Path $PSCommandPath
    }
    $toolSource = Get-TestFileText -Path $toolScriptPath
    Test-Case "tool window title is stored as base64 and decodes correctly" {
        $titleBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($expectedTitle))
        Assert-Contains $toolSource ('windowTitle = "' + $titleBase64 + '"') "base64 windowTitle label"
        Assert-False ($toolSource.IndexOf($expectedTitle, [StringComparison]::Ordinal) -ge 0) "tool source contains the raw Chinese title"
    }
    Test-Case "tool window has the required status rows" {
        foreach ($labelKey in @("statusLastFetch", "statusSnapshots", "statusTranslate", "statusUnknown",
                "statusSession", "statusWarehouse")) {
            Assert-Contains $toolSource ($labelKey + ' = "') ("label key " + $labelKey)
        }
        Assert-Contains $toolSource "Get-Poe1CnTranslateStatus" "translate status function"
        Assert-Contains $toolSource "Get-Poe1CnUnknownSummary" "unknown summary function"
        Assert-Contains $toolSource "Get-Poe1CnSessionInfo" "session info function"
        Assert-Contains $toolSource "Get-Poe1CnWarehouseStatus" "warehouse status function"
    }
    Test-Case "tool window has the nine required action buttons" {
        foreach ($labelKey in @("btnUpdate", "btnSyncTranslate", "btnOpenReport", "btnBookmarklet",
                "btnImport", "btnExportCsv", "btnRebuildDb", "btnOpenData", "btnOpenPob")) {
            Assert-Contains $toolSource ($labelKey + ' = "') ("label key " + $labelKey)
        }
        Assert-Contains $toolSource "sync-translate" "sync-translate verb"
        Assert-Contains $toolSource "warehouse" "warehouse verb"
        Assert-Contains $toolSource "-RebuildDb" "rebuild database switch"
        Assert-Contains $toolSource "-ExportCsv" "export csv switch"
        Assert-Contains $toolSource "OpenFileDialog" "import file dialog"
    }
    Test-Case "tool window runs verbs as a background Windows PowerShell process" {
        Assert-Contains $toolSource "-NoProfile" "no profile flag"
        Assert-Contains $toolSource "-ExecutionPolicy Bypass" "execution policy flag"
        Assert-Contains $toolSource "-File" "file invocation"
        Assert-Contains $toolSource "PoE1CN.ps1" "pipeline entry script"
        Assert-Contains $toolSource "System.Diagnostics.Process" "background process launch"
        Assert-Contains $toolSource "System.Windows.Forms" "WinForms"
        Assert-Contains $toolSource "Import-Poe1CnBrowserExport" "in-process browser import fallback"
        Assert-Contains $toolSource "New-Poe1CnBookmarkletPage" "bookmarklet page generation"
        Assert-Contains $toolSource "Test-Poe1CnToolImportVerb" "import verb detection"
        Assert-Contains $toolSource '"import"' "import verb name"
        Assert-Contains $toolSource '"sync-translate"' "sync-translate verb name"
    }
} catch {
    Write-Host ("FATAL: " + $_.Exception.Message) -ForegroundColor Red
    $script:FailCount = $script:FailCount + 1
    [void]$script:Failures.Add("FATAL -> " + $_.Exception.Message)
} finally {
    if (-not $KeepArtifacts) {
        try {
            if ([IO.Directory]::Exists($script:TempRoot)) {
                Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    } else {
        Write-Host ("artifacts kept in: " + $script:TempRoot)
    }
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host ("Passed: " + [string]$script:PassCount + "   Failed: " + [string]$script:FailCount +
    "   Skipped: " + [string]$script:SkipCount)
if ($script:FailCount -gt 0) {
    Write-Host "Failures:"
    foreach ($failure in $script:Failures) { Write-Host ("  - " + $failure) }
    exit 1
}
Write-Host "ALL TESTS PASSED"
exit 0
