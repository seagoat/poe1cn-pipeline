# PoE1 CN data warehouse tests (offline, Windows PowerShell 5.1 compatible).
# Owner: warehouse-dev.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests\warehouse\run-tests.ps1
# Exit code 0 = all green. Prints PASS: / FAIL: lines and a METRICS: block.
#
# What is covered (CONTRACT.md section 17):
#   - fixture snapshot pipeline (Store normalisation + history + index) -> warehouse JSONL
#   - append-only incremental update, idempotent per snapshotId, "all" import mode
#   - item grid placement x/y (normalized) + w/h (raw response; NULL when raw is gone)
#   - SQLite mirror row counts / columns / indexes / schema 2 (verified with python + sqlite3)
#   - schema 1 -> 2 in place upgrade (ALTER TABLE adds x/y/w/h)
#   - UTF-8 (BOM) CSV export, parseable by Excel/Python, readable mods column
#   - raw/ compression of old snapshots (idempotent, normalised kept)
#   - graceful degradation: missing snapshot dir, missing python, empty warehouse
#   - ASCII-only sources
# No network access is used.

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$script:PassCount = 0
$script:FailCount = 0
$script:Failures = New-Object System.Collections.ArrayList
$script:Metrics = @{}

function Add-TestPass {
    param([string]$Name, [string]$Detail = "")
    $script:PassCount = $script:PassCount + 1
    Write-Host ("PASS: " + $Name + $Detail)
}

function Add-TestFail {
    param([string]$Name, [string]$Detail = "")
    $script:FailCount = $script:FailCount + 1
    [void]$script:Failures.Add($Name)
    Write-Host ("FAIL: " + $Name + " " + $Detail) -ForegroundColor Red
}

function ConvertTo-TestAsciiPreview {
    param($Value)
    if ($null -eq $Value) { return "<null>" }
    $text = [string]$Value
    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $text.ToCharArray()) {
        $code = [int]$character
        if ($code -gt 127) {
            [void]$builder.Append("?")
        } elseif ($code -lt 32) {
            [void]$builder.Append(".")
        } else {
            [void]$builder.Append($character)
        }
    }
    return $builder.ToString()
}

function Assert-True {
    param([string]$Name, $Condition, [string]$Detail = "")
    if ($Condition) {
        Add-TestPass -Name $Name
    } else {
        Add-TestFail -Name $Name -Detail (ConvertTo-TestAsciiPreview -Value $Detail)
    }
}

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    $expectedText = ConvertTo-TestAsciiPreview -Value $Expected
    $actualText = ConvertTo-TestAsciiPreview -Value $Actual
    if ([string]::Equals($expectedText, $actualText, [StringComparison]::Ordinal)) {
        Add-TestPass -Name $Name
    } else {
        Add-TestFail -Name $Name -Detail ("expected=" + $expectedText + " actual=" + $actualText)
    }
}

function Invoke-TestProcess {
    param(
        [Parameter(Mandatory = $true)][string]$FileName,
        [Parameter(Mandatory = $true)][string]$Arguments,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory
    )
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FileName
    $startInfo.Arguments = $Arguments
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.WorkingDirectory = $WorkingDirectory
    try {
        $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    } catch {
        # ignore on hosts without these properties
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
    [void]$process.WaitForExit(120000)
    $result = @{
        ExitCode = $process.ExitCode
        Out = $stdout
        Err = $stderr
        Json = $null
    }
    $process.Dispose()
    $trimmed = $stdout.Trim()
    if ($trimmed.StartsWith("{")) {
        try {
            $result.Json = ConvertFrom-Poe1CnJsonText -Text $trimmed
        } catch {
            $result.Json = $null
        }
    }
    return $result
}

function Test-PythonCheckOutput {
    param([string]$Prefix, $JsonResult)
    if ($null -eq $JsonResult) {
        Assert-True -Name ($Prefix + "_json_output") -Condition $false -Detail "no JSON output from verifier"
        return
    }
    $checks = Get-Poe1CnProp -Object $JsonResult -Path "checks"
    if ($null -eq $checks) {
        Assert-True -Name ($Prefix + "_json_output") -Condition $false -Detail "no checks object"
        return
    }
    foreach ($property in $checks.PSObject.Properties) {
        $entry = $property.Value
        $okValue = Get-Poe1CnProp -Object $entry -Path "ok"
        $detailValue = Get-Poe1CnProp -Object $entry -Path "detail"
        Assert-True -Name ($Prefix + "_" + $property.Name) -Condition ([bool]$okValue) -Detail ([string]$detailValue)
    }
}

# ---------------------------------------------------------------------------
# Environment / paths
# ---------------------------------------------------------------------------
$scriptDir = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptDir)) { $scriptDir = (Get-Location).Path }
$testsDir = Split-Path -Parent $scriptDir
$pipelineRoot = Split-Path -Parent $testsDir
$libDir = Join-Path $pipelineRoot "lib"
$fixtureDir = Join-Path $testsDir "fixtures\snapshot-sample"
$fixtureRawDir = Join-Path $fixtureDir "raw"
$realSnapshotId = "20261202-121412"
$realSnapshotDir = Join-Path $pipelineRoot ("data\snapshots\" + $realSnapshotId)
$realHistoryPath = Join-Path $pipelineRoot "data\history\character.jsonl"
$warehouseDbTool = Join-Path $pipelineRoot "tools\warehouse_db.py"
$verifyTool = Join-Path $scriptDir "verify_artifacts.py"

Write-Host "=== PoE1 CN warehouse tests ==="
Write-Host ("pipeline root: " + $pipelineRoot)

if (-not (Test-Path -LiteralPath (Join-Path $libDir "Warehouse.ps1"))) {
    Write-Host "FAIL: lib/Warehouse.ps1 not found"
    exit 1
}
if (-not (Test-Path -LiteralPath $warehouseDbTool)) {
    Write-Host "FAIL: tools/warehouse_db.py not found"
    exit 1
}

. (Join-Path $libDir "Util.ps1")
. (Join-Path $libDir "Warehouse.ps1")
# Store.ps1 is only used to build realistic snapshot fixtures, never by Warehouse.ps1.
. (Join-Path $libDir "Store.ps1")

$pythonCommand = Get-Command -Name "python" -ErrorAction SilentlyContinue
if ($null -eq $pythonCommand -or [string]$pythonCommand.Source -eq "") {
    Write-Host "FAIL: python 3 is required to run the warehouse tests"
    exit 1
}
$pythonExe = [string]$pythonCommand.Source
Write-Host ("python: " + $pythonExe)

$tempRootBase = Join-Path $scriptDir ".tmp"
if (Test-Path -LiteralPath $tempRootBase) {
    Remove-Item -LiteralPath $tempRootBase -Recurse -Force -ErrorAction SilentlyContinue
}
[void][IO.Directory]::CreateDirectory($tempRootBase)
$workRoot = Join-Path $tempRootBase ("run-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + $PID)
[void][IO.Directory]::CreateDirectory($workRoot)
$mainRoot = Join-Path $workRoot "main"
$compressRoot = Join-Path $workRoot "compress"
$emptyRoot = Join-Path $workRoot "empty"
[void][IO.Directory]::CreateDirectory($mainRoot)
[void][IO.Directory]::CreateDirectory($compressRoot)
[void][IO.Directory]::CreateDirectory($emptyRoot)
Write-Host ("work dir: " + $workRoot)

# ---------------------------------------------------------------------------
# Phase 0: fixture snapshots (real Store pipeline, offline)
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 0: build snapshot fixtures ---"

$script:TrySnapshotId = "20261201-000001"
$fixtureSnap1Dir = Join-Path $mainRoot ("data\snapshots\" + $script:TrySnapshotId)
[void][IO.Directory]::CreateDirectory((Join-Path $fixtureSnap1Dir "raw"))
Copy-Item -Path (Join-Path $fixtureRawDir "*") -Destination (Join-Path $fixtureSnap1Dir "raw") -Force
$fixtureManifest = Read-Poe1CnJson -Path (Join-Path $fixtureSnap1Dir "raw\manifest.json")
$fixtureManifest.snapshotId = $script:TrySnapshotId
$fixtureManifest.startedAt = "2026-12-01T00:00:00+08:00"
$fixtureManifest.finishedAt = "2026-12-01T00:00:20+08:00"
[void](Write-Poe1CnJson -Path (Join-Path $fixtureSnap1Dir "raw\manifest.json") -Data $fixtureManifest)

$normalizeStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$summary1 = ConvertTo-Poe1CnNormalized -Root $mainRoot -SnapshotDir $fixtureSnap1Dir -AccountName "acct" -CharacterName "char" -League "league"
$normalizeStopwatch.Stop()
$script:Metrics["normalize_fixture_ms"] = $normalizeStopwatch.ElapsedMilliseconds
$script:Metrics["fixture_items"] = [int]$summary1.counts.totalItems
Assert-Equal -Name "fixture_normalized_snapshotId" -Expected $script:TrySnapshotId -Actual $summary1.snapshotId
Assert-Equal -Name "fixture_normalized_item_count" -Expected 371 -Actual ([int]$summary1.counts.totalItems)
$indexEntry1 = @{
    snapshotId = $script:TrySnapshotId
    startedAt = "2026-12-01T00:00:00+08:00"
    finishedAt = "2026-12-01T00:00:20+08:00"
    ok = $true
    counts = $summary1.counts
    errors = @()
}
$history1 = Add-Poe1CnHistory -Root $mainRoot -SnapshotDir $fixtureSnap1Dir
[void](Add-Poe1CnIndexEntry -Root $mainRoot -Entry $indexEntry1)
Assert-Equal -Name "fixture_history_character_line" -Expected 1 -Actual (@([IO.File]::ReadAllLines((Join-Path $mainRoot "data\history\character.jsonl"), [System.Text.Encoding]::UTF8)) | Where-Object { $_.Trim().Length -gt 0 }).Count
Assert-Equal -Name "fixture_history_no_events_first_snapshot" -Expected 0 -Actual @($history1.Events).Count

# Snapshot 2 is derived from snapshot 1 with a synthetic item diff so real history
# events are generated by Add-Poe1CnHistory (1 moved + 2 disappeared).
$script:TrySnapshotId2 = "20261201-000002"
$fixtureSnap2Dir = Join-Path $mainRoot ("data\snapshots\" + $script:TrySnapshotId2)
[void][IO.Directory]::CreateDirectory((Join-Path $fixtureSnap2Dir "normalized"))
$itemsDoc1 = Read-Poe1CnJson -Path (Join-Path $fixtureSnap1Dir "normalized\items.json")
$summaryDoc1 = Read-Poe1CnJson -Path (Join-Path $fixtureSnap1Dir "normalized\summary.json")
$items1 = @(Get-Poe1CnProp -Object $itemsDoc1 -Path "items")
$stashIndexes = New-Object System.Collections.ArrayList
for ($i = 0; $i -lt $items1.Count; $i++) {
    if ([string]$items1[$i].locationKind -eq "stash") { [void]$stashIndexes.Add($i) }
}
Assert-True -Name "fixture_synthetic_enough_stash_items" -Condition ($stashIndexes.Count -gt 5) -Detail ([string]$stashIndexes.Count)
$movedIndex = [int]$stashIndexes[$stashIndexes.Count - 3]
$removedIndexA = [int]$stashIndexes[$stashIndexes.Count - 2]
$removedIndexB = [int]$stashIndexes[$stashIndexes.Count - 1]
$movedOriginal = $items1[$movedIndex]
$movedCopy = ConvertFrom-Poe1CnJsonText -Text (ConvertTo-Poe1CnJsonText -Data $movedOriginal -Compress)
$movedCopy.tabIndex = 0
$movedCopy.inventoryId = "Stash1"
$movedCopy.tabName = "tab0"
$movedCopy.x = 0
$movedCopy.y = 0
$newItems = New-Object System.Collections.ArrayList
for ($i = 0; $i -lt $items1.Count; $i++) {
    if ($i -eq $movedIndex) { continue }
    if ($i -eq $removedIndexA) { continue }
    if ($i -eq $removedIndexB) { continue }
    [void]$newItems.Add($items1[$i])
}
[void]$newItems.Add($movedCopy)
$itemsDoc2 = [pscustomobject]@{
    schema = 2
    snapshotId = $script:TrySnapshotId2
    generatedAt = "2026-12-01T00:10:00+08:00"
    items = @($newItems)
}
$summaryDoc2 = ConvertFrom-Poe1CnJsonText -Text (ConvertTo-Poe1CnJsonText -Data $summaryDoc1 -Compress)
$summaryDoc2.snapshotId = $script:TrySnapshotId2
$summaryDoc2.generatedAt = "2026-12-01T00:10:00+08:00"
$summaryDoc2.character.level = 95
$summaryDoc2.counts.totalItems = $newItems.Count
$summaryDoc2.counts.stashItems = [int]$summaryDoc1.counts.stashItems - 2
[void](Write-Poe1CnJson -Path (Join-Path $fixtureSnap2Dir "normalized\items.json") -Data $itemsDoc2)
[void](Write-Poe1CnJson -Path (Join-Path $fixtureSnap2Dir "normalized\summary.json") -Data $summaryDoc2)
$history2 = Add-Poe1CnHistory -Root $mainRoot -SnapshotDir $fixtureSnap2Dir
[void](Add-Poe1CnIndexEntry -Root $mainRoot -Entry @{
    snapshotId = $script:TrySnapshotId2
    startedAt = "2026-12-01T00:09:40+08:00"
    finishedAt = "2026-12-01T00:10:00+08:00"
    ok = $true
    counts = $summaryDoc2.counts
    errors = @()
})
$fixtureEventCount = @($history2.Events).Count
$script:Metrics["fixture_events"] = $fixtureEventCount
$eventTypes = @($history2.Events | ForEach-Object { [string]$_.event } | Sort-Object -Unique)
Assert-True -Name "fixture_history_events_generated" -Condition ($fixtureEventCount -ge 3) -Detail ([string]$fixtureEventCount)
Assert-True -Name "fixture_history_has_disappeared" -Condition ($eventTypes -contains "disappeared") -Detail ($eventTypes -join ",")
Assert-True -Name "fixture_history_has_moved" -Condition ($eventTypes -contains "moved") -Detail ($eventTypes -join ",")
$historyItemsPath = Join-Path $mainRoot "data\history\items.jsonl"
Assert-True -Name "fixture_history_items_jsonl" -Condition (Test-Path -LiteralPath $historyItemsPath)
$historyItemLines = @([IO.File]::ReadAllLines($historyItemsPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
Assert-Equal -Name "fixture_history_items_lines" -Expected $fixtureEventCount -Actual $historyItemLines.Count

# Real snapshot: copy only the normalised output + manifest (no network, no raw pages).
$realTempDir = Join-Path $mainRoot ("data\snapshots\" + $realSnapshotId)
[void][IO.Directory]::CreateDirectory((Join-Path $realTempDir "normalized"))
[void][IO.Directory]::CreateDirectory((Join-Path $realTempDir "raw"))
Copy-Item -LiteralPath (Join-Path $realSnapshotDir "normalized\items.json") -Destination (Join-Path $realTempDir "normalized\items.json") -Force
Copy-Item -LiteralPath (Join-Path $realSnapshotDir "normalized\summary.json") -Destination (Join-Path $realTempDir "normalized\summary.json") -Force
Copy-Item -LiteralPath (Join-Path $realSnapshotDir "raw\manifest.json") -Destination (Join-Path $realTempDir "raw\manifest.json") -Force
$realItemsDoc = Read-Poe1CnJson -Path (Join-Path $realTempDir "normalized\items.json")
$realItemCount = @(Get-Poe1CnProp -Object $realItemsDoc -Path "items").Count
$script:Metrics["real_snapshot_items"] = $realItemCount
Assert-Equal -Name "real_snapshot_item_count" -Expected 986 -Actual $realItemCount
# Append the real per-snapshot character history line (kept as production data).
$realHistoryText = [IO.File]::ReadAllText($realHistoryPath, [System.Text.Encoding]::UTF8)
if ($realHistoryText.Length -gt 0 -and -not $realHistoryText.EndsWith([Environment]::NewLine)) {
    $realHistoryText = $realHistoryText + [Environment]::NewLine
}
[IO.File]::AppendAllText((Join-Path $mainRoot "data\history\character.jsonl"), $realHistoryText, (New-Object System.Text.UTF8Encoding($false)))
$realCharacterTime = ""
$realCharacterLevel = $null
foreach ($line in [IO.File]::ReadAllLines($realHistoryPath, [System.Text.Encoding]::UTF8)) {
    $trimmed = $line.Trim()
    if ($trimmed.Length -eq 0) { continue }
    $row = ConvertFrom-Poe1CnJsonText -Text $trimmed
    if ([string]$row.snapshotId -ne $realSnapshotId) { continue }
    $realCharacterTime = [string]$row.time
    $realCharacterLevel = [int]$row.level
}
Assert-True -Name "real_history_line_found" -Condition ($realCharacterTime.Length -gt 0) -Detail $realCharacterTime

$expectedItems1 = [int]$summary1.counts.totalItems
$expectedItems2 = @($newItems).Count
$expectedItemsTotal = $expectedItems1 + $expectedItems2 + $realItemCount
$script:Metrics["expected_items_total"] = $expectedItemsTotal

# ---------------------------------------------------------------------------
# Phase 1: incremental JSONL update
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 1: JSONL warehouse update (idempotent + incremental) ---"

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$update1 = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir $fixtureSnap1Dir
$stopwatch.Stop()
$script:Metrics["update_snapshot1_ms"] = $stopwatch.ElapsedMilliseconds
Assert-Equal -Name "update1_appended_items" -Expected $expectedItems1 -Actual ([int]$update1.AppendedItems)
Assert-Equal -Name "update1_appended_events" -Expected 0 -Actual ([int]$update1.AppendedEvents)
Assert-Equal -Name "update1_total_items" -Expected $expectedItems1 -Actual ([int]$update1.TotalItems)
Assert-Equal -Name "update1_total_events" -Expected 0 -Actual ([int]$update1.TotalEvents)
$update1Keys = @($update1.Keys | Sort-Object) -join ","
Assert-Equal -Name "update1_return_keys" -Expected "AppendedEvents,AppendedItems,TotalEvents,TotalItems" -Actual $update1Keys

$update1b = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir $fixtureSnap1Dir
Assert-Equal -Name "update1_idempotent_items" -Expected 0 -Actual ([int]$update1b.AppendedItems)
Assert-Equal -Name "update1_idempotent_events" -Expected 0 -Actual ([int]$update1b.AppendedEvents)
Assert-Equal -Name "update1_idempotent_total" -Expected $expectedItems1 -Actual ([int]$update1b.TotalItems)

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$update2 = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir $fixtureSnap2Dir
$stopwatch.Stop()
$script:Metrics["update_snapshot2_ms"] = $stopwatch.ElapsedMilliseconds
Assert-Equal -Name "update2_appended_items" -Expected $expectedItems2 -Actual ([int]$update2.AppendedItems)
Assert-Equal -Name "update2_appended_events" -Expected $fixtureEventCount -Actual ([int]$update2.AppendedEvents)
Assert-Equal -Name "update2_total_items" -Expected ($expectedItems1 + $expectedItems2) -Actual ([int]$update2.TotalItems)
Assert-Equal -Name "update2_total_events" -Expected $fixtureEventCount -Actual ([int]$update2.TotalEvents)
$update2b = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir $fixtureSnap2Dir
Assert-Equal -Name "update2_idempotent_items" -Expected 0 -Actual ([int]$update2b.AppendedItems)

# Build the DB for the first two snapshots (incremental base).
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$build1 = Build-Poe1CnWarehouseDb -Root $mainRoot
$stopwatch.Stop()
$script:Metrics["build_initial_ms"] = $stopwatch.ElapsedMilliseconds
Assert-True -Name "build1_ok" -Condition ([bool]$build1.Ok) -Detail (ConvertTo-TestAsciiPreview $build1.Error)
Assert-Equal -Name "build1_rows_items" -Expected ($expectedItems1 + $expectedItems2) -Actual ([int](Get-Poe1CnProp -Object $build1.Rows -Path "items"))
Assert-Equal -Name "build1_rows_snapshots" -Expected 2 -Actual ([int](Get-Poe1CnProp -Object $build1.Rows -Path "snapshots"))
Assert-Equal -Name "build1_rows_characters" -Expected 2 -Actual ([int](Get-Poe1CnProp -Object $build1.Rows -Path "characters"))
Assert-Equal -Name "build1_rows_events" -Expected $fixtureEventCount -Actual ([int](Get-Poe1CnProp -Object $build1.Rows -Path "events"))
Assert-Equal -Name "build1_rows_prices" -Expected 0 -Actual ([int](Get-Poe1CnProp -Object $build1.Rows -Path "prices"))
Assert-True -Name "build1_db_file" -Condition ([IO.File]::Exists([string]$build1.DbPath)) -Detail $build1.DbPath
Assert-True -Name "build1_ms_positive" -Condition ([int]$build1.Ms -gt 0) -Detail ([string]$build1.Ms)
$build1Verify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $mainRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Test-PythonCheckOutput -Prefix "build1_verify" -JsonResult $build1Verify.Json

# Real snapshot via the "all snapshots" import mode (two old snapshots already imported).
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$updateAll = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir "all"
$stopwatch.Stop()
$script:Metrics["update_real_all_mode_ms"] = $stopwatch.ElapsedMilliseconds
Assert-Equal -Name "update_all_appended_items" -Expected $realItemCount -Actual ([int]$updateAll.AppendedItems)
Assert-Equal -Name "update_all_appended_events" -Expected 0 -Actual ([int]$updateAll.AppendedEvents)
Assert-Equal -Name "update_all_total_items" -Expected $expectedItemsTotal -Actual ([int]$updateAll.TotalItems)
$updateAllAgain = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir "all"
Assert-Equal -Name "update_all_idempotent_items" -Expected 0 -Actual ([int]$updateAllAgain.AppendedItems)
$updateRelative = Update-Poe1CnWarehouse -Root $mainRoot -SnapshotDir ("data/snapshots/" + $script:TrySnapshotId)
Assert-Equal -Name "update_relative_path_idempotent" -Expected 0 -Actual ([int]$updateRelative.AppendedItems)

$warehouseDirMain = Join-Path $mainRoot "data\warehouse"
$itemsJsonlPath = Join-Path $warehouseDirMain "items.jsonl"
$snapshotsJsonlPath = Join-Path $warehouseDirMain "snapshots.jsonl"
$charactersJsonlPath = Join-Path $warehouseDirMain "characters.jsonl"
$eventsJsonlPath = Join-Path $warehouseDirMain "events.jsonl"
$itemsLines = @([IO.File]::ReadAllLines($itemsJsonlPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
$snapshotLines = @([IO.File]::ReadAllLines($snapshotsJsonlPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
$characterLines = @([IO.File]::ReadAllLines($charactersJsonlPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
$eventLines = @([IO.File]::ReadAllLines($eventsJsonlPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
Assert-Equal -Name "jsonl_items_lines" -Expected $expectedItemsTotal -Actual $itemsLines.Count
Assert-Equal -Name "jsonl_snapshots_lines" -Expected 3 -Actual $snapshotLines.Count
Assert-Equal -Name "jsonl_characters_lines" -Expected 3 -Actual $characterLines.Count
Assert-Equal -Name "jsonl_events_lines" -Expected $fixtureEventCount -Actual $eventLines.Count
$script:Metrics["items_jsonl_bytes"] = (Get-Item -LiteralPath $itemsJsonlPath).Length

$itemsRows = @(Read-Poe1CnWarehouseJsonlRows -Root $mainRoot -Path $itemsJsonlPath)
$expectedItemFields = $script:Poe1CnWarehouseItemFields -join ","
$actualItemFields = (@($itemsRows[0].PSObject.Properties | ForEach-Object { $_.Name })) -join ","
Assert-Equal -Name "items_row_fields" -Expected $expectedItemFields -Actual $actualItemFields
Assert-Equal -Name "items_row_first_location" -Expected "equipment" -Actual ([string]$itemsRows[0].locationKind)
Assert-True -Name "items_row_equipment_tabindex_null" -Condition ($null -eq $itemsRows[0].tabIndex) -Detail ([string]$itemsRows[0].tabIndex)
$stashRow = $itemsRows | Where-Object { [string]$_.locationKind -eq "stash" } | Select-Object -First 1
Assert-True -Name "items_row_stash_tabindex_int" -Condition ($null -ne $stashRow -and $null -ne $stashRow.tabIndex) -Detail ([string]$stashRow.tabIndex)
$treeRow = $itemsRows | Where-Object { [string]$_.locationKind -eq "tree" } | Select-Object -First 1
Assert-True -Name "items_row_tree_tabindex_null" -Condition ($null -ne $treeRow -and $null -eq $treeRow.tabIndex) -Detail "tree row"
# Grid placement (schema 2): fixture snapshot 1 has raw responses, so every item row
# must carry x,y (normalized) and w,h (raw). Missing raw -> NULL (asserted below).
$fixture1ItemRows = @($itemsRows | Where-Object { [string]$_.snapshotId -eq $script:TrySnapshotId })
Assert-Equal -Name "items_row_fixture1_count" -Expected $expectedItems1 -Actual $fixture1ItemRows.Count
$fixture1Placed = @($fixture1ItemRows | Where-Object { $null -ne $_.w -and $null -ne $_.h })
Assert-Equal -Name "items_row_fixture1_all_placed" -Expected $expectedItems1 -Actual $fixture1Placed.Count
$fixture1MissingXY = @($fixture1ItemRows | Where-Object { $null -eq $_.x -or $null -eq $_.y }).Count
Assert-Equal -Name "items_row_fixture1_all_have_xy" -Expected 0 -Actual $fixture1MissingXY
$fixture1BadCoords = @($fixture1Placed | Where-Object { ([int]$_.w -lt 1) -or ([int]$_.h -lt 1) -or ([int]$_.x -lt 0) -or ([int]$_.y -lt 0) })
Assert-Equal -Name "items_row_fixture1_coords_valid" -Expected 0 -Actual $fixture1BadCoords.Count
$fixture1ItemsDoc = Read-Poe1CnJson -Path (Join-Path $fixtureSnap1Dir "normalized\items.json")
$fixture1NormItems = @(Get-Poe1CnProp -Object $fixture1ItemsDoc -Path "items")
$fixture1StashRow = $fixture1ItemRows | Where-Object { [string]$_.locationKind -eq "stash" } | Select-Object -First 1
Assert-True -Name "items_row_fixture1_stash_present" -Condition ($null -ne $fixture1StashRow)
$fixture1StashNorm = $fixture1NormItems | Where-Object { [string]$_.itemKey -eq [string]$fixture1StashRow.itemKey } | Select-Object -First 1
Assert-True -Name "items_row_fixture1_stash_normalized_found" -Condition ($null -ne $fixture1StashNorm)
$fixture1RawPath = Join-Poe1CnPath -Root $fixtureSnap1Dir -Relative ([string]$fixture1StashNorm.rawPath)
$fixture1RawDoc = Read-Poe1CnJson -Path $fixture1RawPath
$fixture1RawItems = @(Get-Poe1CnProp -Object $fixture1RawDoc -Path "items")
$fixture1RawItem = $fixture1RawItems[[int]$fixture1StashNorm.rawIndex]
Assert-Equal -Name "items_row_stash_w_from_raw" -Expected ([int]$fixture1RawItem.w) -Actual ([int]$fixture1StashRow.w)
Assert-Equal -Name "items_row_stash_h_from_raw" -Expected ([int]$fixture1RawItem.h) -Actual ([int]$fixture1StashRow.h)
Assert-Equal -Name "items_row_stash_x_from_normalized" -Expected ([int]$fixture1StashNorm.x) -Actual ([int]$fixture1StashRow.x)
Assert-Equal -Name "items_row_stash_y_from_normalized" -Expected ([int]$fixture1StashNorm.y) -Actual ([int]$fixture1StashRow.y)
$fixture2ItemRows = @($itemsRows | Where-Object { [string]$_.snapshotId -eq $script:TrySnapshotId2 })
Assert-Equal -Name "items_row_fixture2_count" -Expected $expectedItems2 -Actual $fixture2ItemRows.Count
$fixture2Placed = @($fixture2ItemRows | Where-Object { $null -ne $_.w -or $null -ne $_.h }).Count
Assert-Equal -Name "items_row_missing_raw_wh_null" -Expected 0 -Actual $fixture2Placed
$realRowsAll = @($itemsRows | Where-Object { [string]$_.snapshotId -eq $realSnapshotId })
$realPlaced = @($realRowsAll | Where-Object { $null -ne $_.w -or $null -ne $_.h }).Count
Assert-Equal -Name "items_row_real_snapshot_no_raw_wh_null" -Expected 0 -Actual $realPlaced
$fixture2PlacedXY = @($fixture2ItemRows | Where-Object { $null -ne $_.x -and $null -ne $_.y }).Count
Assert-Equal -Name "items_row_missing_raw_xy_kept" -Expected $expectedItems2 -Actual $fixture2PlacedXY
$realItemRows = @($itemsRows | Where-Object { [string]$_.snapshotId -eq $realSnapshotId })
Assert-Equal -Name "items_row_real_snapshot_count" -Expected $realItemCount -Actual $realItemRows.Count
$realEquipmentWithMods = $realItemRows | Where-Object { [string]$_.locationKind -eq "equipment" -and ([string]$_.modsTextJson).Length -gt 2 } | Select-Object -First 1
Assert-True -Name "items_row_real_mods_json" -Condition ($null -ne $realEquipmentWithMods) -Detail "equipment row with mods"
$modsParsed = ConvertFrom-Poe1CnJsonText -Text ([string]$realEquipmentWithMods.modsTextJson)
Assert-True -Name "items_row_mods_json_array" -Condition (@($modsParsed).Count -gt 0) -Detail ([string]@($modsParsed).Count)
$nonBoolCorrupted = @($itemsRows | Where-Object { $_.corrupted -isnot [bool] }).Count
Assert-Equal -Name "items_row_corrupted_boolean" -Expected 0 -Actual $nonBoolCorrupted
$emptyKeys = @($itemsRows | Where-Object { [string]$_.itemKey -eq "" }).Count
Assert-Equal -Name "items_row_itemkey_present" -Expected 0 -Actual $emptyKeys

$snapshotRows = @(Read-Poe1CnWarehouseJsonlRows -Root $mainRoot -Path $snapshotsJsonlPath)
Assert-Equal -Name "snapshots_row_fields" -Expected ($script:Poe1CnWarehouseSnapshotFields -join ",") -Actual ((@($snapshotRows[0].PSObject.Properties | ForEach-Object { $_.Name })) -join ",")
$realSnapshotRow = $snapshotRows | Where-Object { [string]$_.snapshotId -eq $realSnapshotId } | Select-Object -First 1
Assert-True -Name "snapshots_row_real_exists" -Condition ($null -ne $realSnapshotRow)
Assert-True -Name "snapshots_row_real_ok" -Condition ([bool]$realSnapshotRow.ok) -Detail ([string]$realSnapshotRow.ok)
Assert-Equal -Name "snapshots_row_real_level" -Expected 94 -Actual ([int]$realSnapshotRow.level)
Assert-Equal -Name "snapshots_row_real_gold" -Expected 646752 -Actual ([int]$realSnapshotRow.gold)
Assert-Equal -Name "snapshots_row_real_stash_items" -Expected 959 -Actual ([int]$realSnapshotRow.stashItems)
Assert-Equal -Name "snapshots_row_real_passive_nodes" -Expected 116 -Actual ([int]$realSnapshotRow.passiveNodes)
Assert-Equal -Name "snapshots_row_real_equipment" -Expected 17 -Actual ([int]$realSnapshotRow.equipment)
Assert-True -Name "snapshots_row_real_character_name" -Condition (([string]$realSnapshotRow.characterName).Length -gt 0) -Detail "character name present"
$fixtureSnapshotRow = $snapshotRows | Where-Object { [string]$_.snapshotId -eq $script:TrySnapshotId } | Select-Object -First 1
Assert-True -Name "snapshots_row_fixture_ok_from_index" -Condition ([bool]$fixtureSnapshotRow.ok)
Assert-Equal -Name "snapshots_row_fixture_level" -Expected 94 -Actual ([int]$fixtureSnapshotRow.level)

$characterRows = @(Read-Poe1CnWarehouseJsonlRows -Root $mainRoot -Path $charactersJsonlPath)
Assert-Equal -Name "characters_row_fields" -Expected ($script:Poe1CnWarehouseCharacterFields -join ",") -Actual ((@($characterRows[0].PSObject.Properties | ForEach-Object { $_.Name })) -join ",")
$realCharacterRow = $characterRows | Where-Object { [string]$_.snapshotId -eq $realSnapshotId } | Select-Object -First 1
Assert-Equal -Name "characters_row_real_time_from_history" -Expected $realCharacterTime -Actual ([string]$realCharacterRow.time)
Assert-Equal -Name "characters_row_real_level" -Expected ([int]$realCharacterLevel) -Actual ([int]$realCharacterRow.level)
Assert-Equal -Name "characters_row_real_class" -Expected "Necromancer" -Actual ([string]$realCharacterRow.className)
$equipmentKeys = ConvertFrom-Poe1CnJsonText -Text ([string]$realCharacterRow.equipmentKeysJson)
Assert-True -Name "characters_row_real_equipment_keys" -Condition ($null -ne $equipmentKeys -and @($equipmentKeys.PSObject.Properties).Count -ge 10) -Detail ([string]@($equipmentKeys.PSObject.Properties).Count)
$snapshot2CharacterRow = $characterRows | Where-Object { [string]$_.snapshotId -eq $script:TrySnapshotId2 } | Select-Object -First 1
Assert-Equal -Name "characters_row_snapshot_series_level" -Expected 95 -Actual ([int]$snapshot2CharacterRow.level)

$eventRows = @(Read-Poe1CnWarehouseJsonlRows -Root $mainRoot -Path $eventsJsonlPath)
Assert-Equal -Name "events_row_fields" -Expected ($script:Poe1CnWarehouseEventFields -join ",") -Actual ((@($eventRows[0].PSObject.Properties | ForEach-Object { $_.Name })) -join ",")
$eventTypesWritten = @($eventRows | ForEach-Object { [string]$_.event } | Sort-Object -Unique)
Assert-True -Name "events_row_contains_disappeared" -Condition ($eventTypesWritten -contains "disappeared") -Detail ($eventTypesWritten -join ",")
Assert-True -Name "events_row_contains_moved" -Condition ($eventTypesWritten -contains "moved") -Detail ($eventTypesWritten -join ",")
$movedRow = $eventRows | Where-Object { [string]$_.event -eq "moved" } | Select-Object -First 1
Assert-True -Name "events_row_moved_has_from_to" -Condition ($null -ne $movedRow -and $null -ne $movedRow.fromJson -and $null -ne $movedRow.toJson) -Detail "moved row json"
$disappearedRow = $eventRows | Where-Object { [string]$_.event -eq "disappeared" } | Select-Object -First 1
Assert-True -Name "events_row_disappeared_has_from_only" -Condition ($null -ne $disappearedRow -and $null -ne $disappearedRow.fromJson -and $null -eq $disappearedRow.toJson) -Detail "disappeared row json"

# ---------------------------------------------------------------------------
# Phase 2: SQLite mirror (incremental import, rebuild, python missing)
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 2: SQLite mirror ---"

# Raw importer run to prove the second build only imported the new snapshot rows.
$importerRun = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $warehouseDbTool + '" --root "' + $mainRoot + '" --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "importer_exit_code" -Expected 0 -Actual $importerRun.ExitCode
Assert-True -Name "importer_json_output" -Condition ($null -ne $importerRun.Json) -Detail (ConvertTo-TestAsciiPreview $importerRun.Err)
$importedItems = [int](Get-Poe1CnProp -Object (Get-Poe1CnProp -Object $importerRun.Json -Path "imported") -Path "items")
Assert-Equal -Name "importer_incremental_items" -Expected $realItemCount -Actual $importedItems
$importedSnapshots = [int](Get-Poe1CnProp -Object (Get-Poe1CnProp -Object $importerRun.Json -Path "imported") -Path "snapshots")
Assert-Equal -Name "importer_incremental_snapshots" -Expected 1 -Actual $importedSnapshots
$importerAgain = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $warehouseDbTool + '" --root "' + $mainRoot + '" --json') -WorkingDirectory $pipelineRoot
$importedNoop = [int](Get-Poe1CnProp -Object (Get-Poe1CnProp -Object $importerAgain.Json -Path "imported") -Path "items")
Assert-Equal -Name "importer_noop_items" -Expected 0 -Actual $importedNoop

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$build2 = Build-Poe1CnWarehouseDb -Root $mainRoot
$stopwatch.Stop()
$script:Metrics["build_incremental_ms"] = $stopwatch.ElapsedMilliseconds
Assert-True -Name "build2_ok" -Condition ([bool]$build2.Ok) -Detail (ConvertTo-TestAsciiPreview $build2.Error)
Assert-Equal -Name "build2_rows_items" -Expected $expectedItemsTotal -Actual ([int](Get-Poe1CnProp -Object $build2.Rows -Path "items"))
Assert-Equal -Name "build2_rows_snapshots" -Expected 3 -Actual ([int](Get-Poe1CnProp -Object $build2.Rows -Path "snapshots"))
Assert-Equal -Name "build2_rows_events" -Expected $fixtureEventCount -Actual ([int](Get-Poe1CnProp -Object $build2.Rows -Path "events"))
Assert-Equal -Name "build2_rows_total" -Expected ($expectedItemsTotal + 3 + 3 + $fixtureEventCount) -Actual ([int](Get-Poe1CnProp -Object $build2.Rows -Path "total"))
Assert-Equal -Name "build2_db_path" -Expected ([IO.Path]::Combine($warehouseDirMain, "poe1cn.db")) -Actual ([string]$build2.DbPath)
$dbSizeAfterBuild2 = (Get-Item -LiteralPath ([string]$build2.DbPath)).Length
$script:Metrics["db_bytes"] = $dbSizeAfterBuild2
Assert-True -Name "build2_db_size" -Condition ($dbSizeAfterBuild2 -gt 0) -Detail ([string]$dbSizeAfterBuild2)
$build2Verify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $mainRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "build2_verify_exit" -Expected 0 -Actual $build2Verify.ExitCode
Test-PythonCheckOutput -Prefix "build2_verify" -JsonResult $build2Verify.Json

# No-op build: nothing new to import, rows unchanged.
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$build3 = Build-Poe1CnWarehouseDb -Root $mainRoot
$stopwatch.Stop()
$script:Metrics["build_noop_ms"] = $stopwatch.ElapsedMilliseconds
Assert-True -Name "build3_ok" -Condition ([bool]$build3.Ok) -Detail (ConvertTo-TestAsciiPreview $build3.Error)
Assert-Equal -Name "build3_rows_items" -Expected $expectedItemsTotal -Actual ([int](Get-Poe1CnProp -Object $build3.Rows -Path "items"))
$build3Verify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $mainRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "build3_verify_exit" -Expected 0 -Actual $build3Verify.ExitCode

# Explicit -PythonExe (resolved absolute path).
$buildExplicit = Build-Poe1CnWarehouseDb -Root $mainRoot -PythonExe $pythonExe
Assert-True -Name "build_explicit_python_ok" -Condition ([bool]$buildExplicit.Ok) -Detail (ConvertTo-TestAsciiPreview $buildExplicit.Error)

# Rebuild drops the DB and imports everything again.
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$buildRebuild = Build-Poe1CnWarehouseDb -Root $mainRoot -Rebuild
$stopwatch.Stop()
$script:Metrics["build_rebuild_ms"] = $stopwatch.ElapsedMilliseconds
Assert-True -Name "build_rebuild_ok" -Condition ([bool]$buildRebuild.Ok) -Detail (ConvertTo-TestAsciiPreview $buildRebuild.Error)
Assert-Equal -Name "build_rebuild_rows_items" -Expected $expectedItemsTotal -Actual ([int](Get-Poe1CnProp -Object $buildRebuild.Rows -Path "items"))
$buildRebuildVerify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $mainRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "build_rebuild_verify_exit" -Expected 0 -Actual $buildRebuildVerify.ExitCode
$rebuildImporter = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $warehouseDbTool + '" --root "' + $mainRoot + '" --json') -WorkingDirectory $pipelineRoot
$rebuildNoop = [int](Get-Poe1CnProp -Object (Get-Poe1CnProp -Object $rebuildImporter.Json -Path "imported") -Path "items")
Assert-Equal -Name "build_rebuild_then_stable" -Expected 0 -Actual $rebuildNoop

# Python missing -> Ok=false, clear error, database untouched, no exception.
$dbSizeBeforeMissing = 0
$dbPathMain = Join-Path $warehouseDirMain "poe1cn.db"
if ([IO.File]::Exists($dbPathMain)) { $dbSizeBeforeMissing = (Get-Item -LiteralPath $dbPathMain).Length }
$missingPython = Build-Poe1CnWarehouseDb -Root $mainRoot -PythonExe "definitely-no-python-xyz-123"
Assert-True -Name "build_missing_python_not_ok" -Condition (-not [bool]$missingPython.Ok)
$missingError = [string]$missingPython.Error
Assert-True -Name "build_missing_python_error" -Condition ($missingError -match "PYTHON_NOT_FOUND") -Detail $missingError
Assert-Equal -Name "build_missing_python_db_untouched" -Expected $dbSizeBeforeMissing -Actual (Get-Item -LiteralPath $dbPathMain).Length
Assert-Equal -Name "build_missing_python_rows_empty" -Expected 0 -Actual ($missingPython.Rows.Count)

# ---------------------------------------------------------------------------
# Phase 2b: schema 1 database upgrade (ALTER TABLE adds x/y/w/h in place)
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 2b: schema 1 -> 2 database migration ---"
$migrateRoot = Join-Path $workRoot "migrate"
$migrateWarehouseDir = Join-Path $migrateRoot "data\warehouse"
[void][IO.Directory]::CreateDirectory($migrateWarehouseDir)
foreach ($table in @("snapshots", "characters", "items", "events")) {
    Copy-Item -LiteralPath (Join-Path $warehouseDirMain ($table + ".jsonl")) -Destination (Join-Path $migrateWarehouseDir ($table + ".jsonl")) -Force
}
$legacyCreate = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $migrateRoot + '" --create-legacy-db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "migrate_legacy_create_exit" -Expected 0 -Actual $legacyCreate.ExitCode
$legacyDbPath = Join-Path $migrateWarehouseDir "poe1cn.db"
Assert-True -Name "migrate_legacy_db_created" -Condition (Test-Path -LiteralPath $legacyDbPath) -Detail $legacyDbPath
$migratedBuild = Build-Poe1CnWarehouseDb -Root $migrateRoot
Assert-True -Name "migrate_build_ok" -Condition ([bool]$migratedBuild.Ok) -Detail (ConvertTo-TestAsciiPreview $migratedBuild.Error)
Assert-Equal -Name "migrate_rows_items" -Expected $expectedItemsTotal -Actual ([int](Get-Poe1CnProp -Object $migratedBuild.Rows -Path "items"))
$migratedVerify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $migrateRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "migrate_verify_exit" -Expected 0 -Actual $migratedVerify.ExitCode
Test-PythonCheckOutput -Prefix "migrate_verify" -JsonResult $migratedVerify.Json
# A second incremental run on the upgraded DB is a no-op (state file created).
$migratedAgain = Build-Poe1CnWarehouseDb -Root $migrateRoot
Assert-True -Name "migrate_second_build_ok" -Condition ([bool]$migratedAgain.Ok) -Detail (ConvertTo-TestAsciiPreview $migratedAgain.Error)
Assert-Equal -Name "migrate_second_build_rows_items" -Expected $expectedItemsTotal -Actual ([int](Get-Poe1CnProp -Object $migratedAgain.Rows -Path "items"))

# ---------------------------------------------------------------------------
# Phase 3: CSV export
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 3: CSV export ---"

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$export1 = Export-Poe1CnTables -Root $mainRoot
$stopwatch.Stop()
$script:Metrics["export_csv_ms"] = $stopwatch.ElapsedMilliseconds
Assert-Equal -Name "export_files" -Expected 4 -Actual ([int]$export1.Files)
Assert-Equal -Name "export_rows" -Expected ($expectedItemsTotal + 3 + 3 + $fixtureEventCount) -Actual ([int]$export1.Rows)
$exportsDir = Join-Path $mainRoot "data\exports"
Assert-True -Name "export_default_dir" -Condition (Test-Path -LiteralPath $exportsDir) -Detail $exportsDir
foreach ($table in @("snapshots", "characters", "items", "events")) {
    $csvPath = Join-Path $exportsDir ($table + ".csv")
    Assert-True -Name ("export_" + $table + "_file") -Condition (Test-Path -LiteralPath $csvPath) -Detail $csvPath
}
$itemsCsvBytes = [IO.File]::ReadAllBytes((Join-Path $exportsDir "items.csv"))
Assert-Equal -Name "export_items_csv_bom" -Expected "239,187,191" -Actual (($itemsCsvBytes[0..2]) -join ",")
$itemsCsvText = [IO.File]::ReadAllText((Join-Path $exportsDir "items.csv"), [System.Text.Encoding]::UTF8)
Assert-True -Name "export_items_csv_crlf" -Condition ($itemsCsvText.Contains("`r`n")) -Detail "crlf"
$itemsCsvHeader = @($itemsCsvText -split "`r?`n")[0]
Assert-True -Name "export_items_csv_mods_column" -Condition ($itemsCsvHeader -match "modsText" -and $itemsCsvHeader -notmatch "modsTextJson") -Detail $itemsCsvHeader
$exportVerify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $mainRoot + '" --check csv --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "export_verify_exit" -Expected 0 -Actual $exportVerify.ExitCode
Test-PythonCheckOutput -Prefix "export_verify" -JsonResult $exportVerify.Json

$customOutDir = Join-Path $workRoot "exports-custom"
$export2 = Export-Poe1CnTables -Root $mainRoot -OutDir $customOutDir -Format csv
Assert-Equal -Name "export_custom_dir_files" -Expected 4 -Actual ([int]$export2.Files)
Assert-Equal -Name "export_custom_dir_rows" -Expected ([int]$export1.Rows) -Actual ([int]$export2.Rows)
Assert-True -Name "export_custom_dir_written" -Condition (Test-Path -LiteralPath (Join-Path $customOutDir "items.csv")) -Detail $customOutDir
$formatRejected = $false
try {
    [void](Export-Poe1CnTables -Root $mainRoot -Format "json")
} catch {
    $formatRejected = ([string]$_.Exception.Message -match "INVALID_ARGUMENT")
}
Assert-True -Name "export_invalid_format_rejected" -Condition $formatRejected

# ---------------------------------------------------------------------------
# Phase 4: status
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 4: status ---"
$status = Get-Poe1CnWarehouseStatus -Root $mainRoot
Assert-Equal -Name "status_items" -Expected $expectedItemsTotal -Actual ([int]$status.Items)
Assert-Equal -Name "status_events" -Expected $fixtureEventCount -Actual ([int]$status.Events)
Assert-Equal -Name "status_characters" -Expected 3 -Actual ([int]$status.Characters)
Assert-Equal -Name "status_snapshots" -Expected 3 -Actual ([int]$status.Snapshots)
Assert-True -Name "status_db_path" -Condition ([string]$status.DbPath -eq $dbPathMain) -Detail $status.DbPath
Assert-True -Name "status_db_size" -Condition ([long]$status.DbSize -gt 0) -Detail ([string]$status.DbSize)
Assert-True -Name "status_last_update" -Condition (([string]$status.LastUpdate).Length -gt 0) -Detail $status.LastUpdate
Assert-True -Name "status_dir" -Condition (Test-Path -LiteralPath ([string]$status.Dir)) -Detail $status.Dir
$statusKeys = (@($status.Keys | Sort-Object)) -join ","
Assert-Equal -Name "status_return_keys" -Expected "Characters,DbPath,DbSize,Dir,Events,Items,LastUpdate,Snapshots" -Actual $statusKeys

# ---------------------------------------------------------------------------
# Phase 5: compress old snapshot raw directories
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 5: compress old snapshots ---"
$compressSnapRoot = Join-Path $compressRoot "data\snapshots"
$compressIds = @(
    "20261101-000001", "20261101-000002", "20261101-000003",
    "20261101-000004", "20261101-000005", "20261101-000006"
)
foreach ($snapshotId in $compressIds) {
    $snapshotDir = Join-Path $compressSnapRoot $snapshotId
    [void][IO.Directory]::CreateDirectory((Join-Path $snapshotDir "raw"))
    [void][IO.Directory]::CreateDirectory((Join-Path $snapshotDir "normalized"))
    for ($fileIndex = 0; $fileIndex -lt 3; $fileIndex++) {
        $content = '{"snapshot":"' + $snapshotId + '","file":' + $fileIndex + '}'
        [IO.File]::WriteAllText((Join-Path $snapshotDir ("raw\file_" + $fileIndex + ".json")), $content, (New-Object System.Text.UTF8Encoding($false)))
    }
    [IO.File]::WriteAllText((Join-Path $snapshotDir "normalized\summary.json"), '{"snapshotId":"' + $snapshotId + '"}', (New-Object System.Text.UTF8Encoding($false)))
}
# Snapshot 2 already has a raw.zip next to a raw dir: it must be skipped.
$alreadyCompressedDir = Join-Path $compressSnapRoot "20261101-000002"
[IO.File]::WriteAllText((Join-Path $alreadyCompressedDir "raw.zip"), "stub-existing-zip", (New-Object System.Text.UTF8Encoding($false)))

$dryRun = @(Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent 3 -DryRun)
Assert-Equal -Name "compress_dryrun_count" -Expected 2 -Actual $dryRun.Count
Assert-Equal -Name "compress_dryrun_ids" -Expected "20261101-000001,20261101-000003" -Actual ($dryRun -join ",")
Assert-True -Name "compress_dryrun_no_files" -Condition ((-not (Test-Path -LiteralPath (Join-Path $compressSnapRoot "20261101-000001\raw.zip"))) -and (Test-Path -LiteralPath (Join-Path $compressSnapRoot "20261101-000001\raw"))) -Detail "dry run left raw untouched"

$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$compressed = @(Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent 3)
$stopwatch.Stop()
$script:Metrics["compress_ms"] = $stopwatch.ElapsedMilliseconds
Assert-Equal -Name "compress_ids" -Expected "20261101-000001,20261101-000003" -Actual ($compressed -join ",")
foreach ($snapshotId in @("20261101-000001", "20261101-000003")) {
    $snapshotDir = Join-Path $compressSnapRoot $snapshotId
    Assert-True -Name ("compress_" + $snapshotId + "_zip_exists") -Condition (Test-Path -LiteralPath (Join-Path $snapshotDir "raw.zip")) -Detail "raw.zip"
    Assert-True -Name ("compress_" + $snapshotId + "_raw_removed") -Condition (-not (Test-Path -LiteralPath (Join-Path $snapshotDir "raw"))) -Detail "raw removed"
    Assert-True -Name ("compress_" + $snapshotId + "_normalized_kept") -Condition (Test-Path -LiteralPath (Join-Path $snapshotDir "normalized\summary.json")) -Detail "normalized kept"
}
Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
$firstZipPath = Join-Path $compressSnapRoot "20261101-000001\raw.zip"
$archive = [System.IO.Compression.ZipFile]::OpenRead($firstZipPath)
try {
    $entryNames = @($archive.Entries | ForEach-Object { $_.FullName } | Sort-Object)
    Assert-Equal -Name "compress_zip_entries" -Expected "file_0.json,file_1.json,file_2.json" -Actual ($entryNames -join ",")
    $entry = $archive.GetEntry("file_1.json")
    $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
    try {
        $entryText = $reader.ReadToEnd()
    } finally {
        $reader.Dispose()
    }
    Assert-Equal -Name "compress_zip_content" -Expected '{"snapshot":"20261101-000001","file":1}' -Actual $entryText
} finally {
    $archive.Dispose()
}
$skippedSnapshot = @(Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent 3)
Assert-Equal -Name "compress_idempotent" -Expected 0 -Actual $skippedSnapshot.Count
Assert-True -Name "compress_zip_skip_kept_raw" -Condition (Test-Path -LiteralPath (Join-Path $compressSnapRoot "20261101-000002\raw")) -Detail "raw dir kept when raw.zip already existed"
$allCompressed = @(Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent 0)
Assert-Equal -Name "compress_keep_zero_count" -Expected 3 -Actual $allCompressed.Count
foreach ($snapshotId in @("20261101-000004", "20261101-000005", "20261101-000006")) {
    Assert-True -Name ("compress_keep_zero_" + $snapshotId) -Condition (Test-Path -LiteralPath (Join-Path $compressSnapRoot ($snapshotId + "\raw.zip"))) -Detail "raw.zip"
}
$keepNegativeRejected = $false
try {
    [void](Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent -1)
} catch {
    $keepNegativeRejected = ([string]$_.Exception.Message -match "INVALID_ARGUMENT")
}
Assert-True -Name "compress_negative_keep_rejected" -Condition $keepNegativeRejected
$noneCompressed = @(Compress-Poe1CnOldSnapshots -Root $compressRoot -KeepRecent 99)
Assert-Equal -Name "compress_keep_all_noop" -Expected 0 -Actual $noneCompressed.Count
$missingCompressRoot = Join-Path $workRoot "no-snapshots-here"
[void][IO.Directory]::CreateDirectory($missingCompressRoot)
$noSnapshots = @(Compress-Poe1CnOldSnapshots -Root $missingCompressRoot -KeepRecent 1)
Assert-Equal -Name "compress_missing_root_noop" -Expected 0 -Actual $noSnapshots.Count

# ---------------------------------------------------------------------------
# Phase 6: graceful degradation on an empty/missing warehouse
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 6: graceful degradation ---"
$missingSnapshotResult = Update-Poe1CnWarehouse -Root $emptyRoot -SnapshotDir (Join-Path $emptyRoot "data\snapshots\does-not-exist")
Assert-Equal -Name "update_missing_snapshot_appended" -Expected 0 -Actual ([int]$missingSnapshotResult.AppendedItems)
Assert-Equal -Name "update_missing_snapshot_total" -Expected 0 -Actual ([int]$missingSnapshotResult.TotalItems)
$missingAllResult = Update-Poe1CnWarehouse -Root $emptyRoot -SnapshotDir "all"
Assert-Equal -Name "update_all_empty_root" -Expected 0 -Actual ([int]$missingAllResult.AppendedItems)
$emptyBuild = Build-Poe1CnWarehouseDb -Root $emptyRoot
Assert-True -Name "empty_root_build_ok" -Condition ([bool]$emptyBuild.Ok) -Detail (ConvertTo-TestAsciiPreview $emptyBuild.Error)
Assert-Equal -Name "empty_root_build_rows" -Expected 0 -Actual ([int](Get-Poe1CnProp -Object $emptyBuild.Rows -Path "items"))
Assert-True -Name "empty_root_db_created" -Condition (Test-Path -LiteralPath ([string]$emptyBuild.DbPath)) -Detail $emptyBuild.DbPath
$emptyDbVerify = Invoke-TestProcess -FileName $pythonExe -Arguments ('"' + $verifyTool + '" --root "' + $emptyRoot + '" --check db --json') -WorkingDirectory $pipelineRoot
Assert-Equal -Name "empty_root_db_verify_exit" -Expected 0 -Actual $emptyDbVerify.ExitCode
$emptyExport = Export-Poe1CnTables -Root $emptyRoot
Assert-Equal -Name "empty_root_export_files" -Expected 4 -Actual ([int]$emptyExport.Files)
Assert-Equal -Name "empty_root_export_rows" -Expected 0 -Actual ([int]$emptyExport.Rows)
$emptyStatus = Get-Poe1CnWarehouseStatus -Root $emptyRoot
Assert-Equal -Name "empty_root_status_items" -Expected 0 -Actual ([int]$emptyStatus.Items)
Assert-True -Name "empty_root_status_db_size" -Condition ([long]$emptyStatus.DbSize -gt 0) -Detail ([string]$emptyStatus.DbSize)

# ---------------------------------------------------------------------------
# Phase 6b: crash recovery (unterminated JSONL tail is repaired, no duplicates)
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 6b: JSONL tail repair ---"
$scratchRoot = Join-Path $workRoot "scratch"
$scratchSnap1 = Join-Path $scratchRoot "data\snapshots\20261201-100001"
[void][IO.Directory]::CreateDirectory((Join-Path $scratchSnap1 "normalized"))
Copy-Item -LiteralPath (Join-Path $fixtureSnap1Dir "normalized\items.json") -Destination (Join-Path $scratchSnap1 "normalized\items.json") -Force
Copy-Item -LiteralPath (Join-Path $fixtureSnap1Dir "normalized\summary.json") -Destination (Join-Path $scratchSnap1 "normalized\summary.json") -Force
$scratchSummary1 = Read-Poe1CnJson -Path (Join-Path $scratchSnap1 "normalized\summary.json")
$scratchSummary1.snapshotId = "20261201-100001"
[void](Write-Poe1CnJson -Path (Join-Path $scratchSnap1 "normalized\summary.json") -Data $scratchSummary1)
$scratchUpdate1 = Update-Poe1CnWarehouse -Root $scratchRoot -SnapshotDir $scratchSnap1
Assert-Equal -Name "repair_setup_items" -Expected $expectedItems1 -Actual ([int]$scratchUpdate1.AppendedItems)
# Simulate a crash in the middle of a JSONL append (unterminated trailing line).
$scratchItemsPath = Join-Path $scratchRoot "data\warehouse\items.jsonl"
[IO.File]::AppendAllText($scratchItemsPath, '{"snapshotId":"20261201-100002","time"', (New-Object System.Text.UTF8Encoding($false)))
$scratchSnap2 = Join-Path $scratchRoot "data\snapshots\20261201-100002"
[void][IO.Directory]::CreateDirectory((Join-Path $scratchSnap2 "normalized"))
Copy-Item -LiteralPath (Join-Path $fixtureSnap1Dir "normalized\items.json") -Destination (Join-Path $scratchSnap2 "normalized\items.json") -Force
Copy-Item -LiteralPath (Join-Path $fixtureSnap1Dir "normalized\summary.json") -Destination (Join-Path $scratchSnap2 "normalized\summary.json") -Force
$scratchSummary2 = Read-Poe1CnJson -Path (Join-Path $scratchSnap2 "normalized\summary.json")
$scratchSummary2.snapshotId = "20261201-100002"
[void](Write-Poe1CnJson -Path (Join-Path $scratchSnap2 "normalized\summary.json") -Data $scratchSummary2)
$scratchUpdate2 = Update-Poe1CnWarehouse -Root $scratchRoot -SnapshotDir $scratchSnap2
Assert-Equal -Name "repair_appended_items" -Expected $expectedItems1 -Actual ([int]$scratchUpdate2.AppendedItems)
$scratchLines = @([IO.File]::ReadAllLines($scratchItemsPath, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
Assert-Equal -Name "repair_line_count" -Expected ($expectedItems1 * 2) -Actual $scratchLines.Count
$scratchBadLines = 0
foreach ($line in $scratchLines) {
    try {
        [void](ConvertFrom-Poe1CnJsonText -Text $line)
    } catch {
        $scratchBadLines++
    }
}
Assert-Equal -Name "repair_all_lines_parse" -Expected 0 -Actual $scratchBadLines
$scratchBuild = Build-Poe1CnWarehouseDb -Root $scratchRoot
Assert-True -Name "repair_build_ok" -Condition ([bool]$scratchBuild.Ok) -Detail (ConvertTo-TestAsciiPreview $scratchBuild.Error)
Assert-Equal -Name "repair_build_rows_items" -Expected ($expectedItems1 * 2) -Actual ([int](Get-Poe1CnProp -Object $scratchBuild.Rows -Path "items"))

# ---------------------------------------------------------------------------
# Phase 7: source hygiene
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "--- phase 7: source hygiene ---"
function Test-AsciiFile {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $false }
    foreach ($byte in [IO.File]::ReadAllBytes($Path)) {
        if ($byte -gt 127) { return $false }
    }
    return $true
}
Assert-True -Name "ascii_lib_warehouse" -Condition (Test-AsciiFile -Path (Join-Path $libDir "Warehouse.ps1")) -Detail "lib/Warehouse.ps1"
Assert-True -Name "ascii_tools_warehouse_db" -Condition (Test-AsciiFile -Path $warehouseDbTool) -Detail "tools/warehouse_db.py"
Assert-True -Name "ascii_tests_run" -Condition (Test-AsciiFile -Path $PSCommandPath) -Detail "tests/warehouse/run-tests.ps1"
Assert-True -Name "ascii_tests_verify" -Condition (Test-AsciiFile -Path $verifyTool) -Detail "tests/warehouse/verify_artifacts.py"
foreach ($functionName in @("Update-Poe1CnWarehouse", "Build-Poe1CnWarehouseDb", "Export-Poe1CnTables", "Get-Poe1CnWarehouseStatus", "Compress-Poe1CnOldSnapshots")) {
    $command = Get-Command -Name $functionName -ErrorAction SilentlyContinue
    Assert-True -Name ("function_" + $functionName) -Condition ($null -ne $command) -Detail "function missing"
}
$pythonSyntaxArguments = '-c "import ast,sys; ast.parse(open(sys.argv[1],encoding=''utf-8'').read()); print(''ok'')" "' + $warehouseDbTool + '"'
$pythonCompile = Invoke-TestProcess -FileName $pythonExe -Arguments $pythonSyntaxArguments -WorkingDirectory $pipelineRoot
Assert-True -Name "python_tool_parses" -Condition ($pythonCompile.Out -match "ok" -and $pythonCompile.ExitCode -eq 0) -Detail (ConvertTo-TestAsciiPreview $pythonCompile.Err)

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host ("JSONL files: snapshots={0} characters={1} items={2} events={3}" -f $snapshotLines.Count, $characterLines.Count, $itemsLines.Count, $eventLines.Count)
Write-Host ("SQLite rows: items={0} snapshots={1} characters={2} events={3} prices={4}" -f (Get-Poe1CnProp -Object $build2.Rows -Path "items"), (Get-Poe1CnProp -Object $build2.Rows -Path "snapshots"), (Get-Poe1CnProp -Object $build2.Rows -Path "characters"), (Get-Poe1CnProp -Object $build2.Rows -Path "events"), (Get-Poe1CnProp -Object $build2.Rows -Path "prices"))
Write-Host ""
Write-Host "METRICS:"
foreach ($metricName in ($script:Metrics.Keys | Sort-Object)) {
    Write-Host ("METRIC " + $metricName + "=" + $script:Metrics[$metricName])
}
Write-Host ""
Write-Host ("Checked: " + ($script:PassCount + $script:FailCount) + " assertions, passed: " + $script:PassCount + ", failed: " + $script:FailCount)
if ($script:FailCount -gt 0) {
    Write-Host ("FAILED: " + ($script:Failures -join "; "))
    Write-Host ("artifacts kept in: " + $workRoot)
    exit 1
}
try {
    Remove-Item -LiteralPath $tempRootBase -Recurse -Force -ErrorAction SilentlyContinue
} catch {
    # leftover temp files are harmless
}
Write-Host "ALL GREEN"
exit 0
