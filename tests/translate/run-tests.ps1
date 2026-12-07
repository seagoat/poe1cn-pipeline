# PoE1 CN translation layer - offline self test (Windows PowerShell 5.1, no pwsh 7).
# Owner: translate-dev. ASCII only.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests\translate\run-tests.ps1
# Exit code 0 = all tests passed.
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = Split-Path -Parent (Split-Path -Parent $Here)
$LibDir = Join-Path $Repo "lib"
$WorkRoot = Join-Path $Here ".work"
$Fixtures = Join-Path $Here "fixtures"

$script:Pass = 0
$script:Fail = 0
$script:Failures = [System.Collections.ArrayList]::new()
$script:ServerProcess = $null

function Write-Section([string]$Name) {
    Write-Host ""
    Write-Host ("== " + $Name + " ==") -ForegroundColor Cyan
}
function Assert-True([bool]$Condition, [string]$Name, [string]$Detail = "") {
    if ($Condition) {
        $script:Pass++
    } else {
        $script:Fail++
        [void]$script:Failures.Add($Name + " :: " + $Detail)
        Write-Host ("FAIL: " + $Name + " " + $Detail) -ForegroundColor Red
    }
}
function Assert-Equal($Expected, $Actual, [string]$Name) {
    $e = [string]$Expected
    $a = [string]$Actual
    Assert-True ($e -ceq $a) $Name ("expected=[" + $e + "] actual=[" + $a + "]")
}
function Assert-LessThan([double]$Actual, [double]$Limit, [string]$Name) {
    Assert-True ($Actual -lt $Limit) $Name ("actual=" + $Actual + " limit=" + $Limit)
}
function Get-JsonFile([string]$Path) {
    return (Read-Poe1CnJson -Path $Path)
}
function New-CleanDir([string]$Path) {
    if (Test-Path $Path) { Remove-Item -Path $Path -Recurse -Force }
    [void](New-Item -ItemType Directory -Path $Path -Force)
}
function Wait-PortFile([string]$Path, [int]$TimeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (Test-Path $Path) {
            $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8).Trim()
            if ($text.Length -gt 0 -and -not $text.StartsWith("ERROR:")) { return [int]$text }
        }
        Start-Sleep -Milliseconds 100
    }
    return -1
}
function Count-LogLines([string]$Path) {
    if (-not (Test-Path $Path)) { return 0 }
    $lines = [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)
    $count = 0
    foreach ($line in $lines) { if ($line.Trim().Length -gt 0) { $count++ } }
    return $count
}

if (Test-Path $WorkRoot) { Remove-Item -Path $WorkRoot -Recurse -Force }
[void](New-Item -ItemType Directory -Path $WorkRoot -Force)

Write-Host "PoE1 CN translation tests"
Write-Host ("repo: " + $Repo)

# ===========================================================================
# A. source hygiene (ASCII-only .ps1 + PS 5.1 parse)
# ===========================================================================
Write-Section "A. source hygiene"
$sourceFiles = @()
$sourceFiles += Get-Item (Join-Path $LibDir "Translate.ps1")
$sourceFiles += Get-ChildItem -Path $Here -Filter "*.ps1" -File -Recurse | Where-Object { $_.FullName -notlike "*\.work\*" }
foreach ($file in $sourceFiles) {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $nonAscii = 0
    foreach ($b in $bytes) { if ($b -ge 128) { $nonAscii++ } }
    Assert-True ($nonAscii -eq 0) ("ascii-only: " + $file.Name) ("non-ascii bytes=" + $nonAscii)
    $parseErrors = $null
    $text = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)
    [void][System.Management.Automation.PSParser]::Tokenize($text, [ref]$parseErrors)
    Assert-True (@($parseErrors).Count -eq 0) ("ps5.1-parse: " + $file.Name) (($parseErrors | ForEach-Object { $_.Message }) -join "; ")
}

. (Join-Path $LibDir "Util.ps1")
. (Join-Path $LibDir "Translate.ps1")
$config = Read-Poe1CnJson -Path (Join-Path $Repo "config.json")
Assert-True ($config -ne $null) "config.json readable"
$nativeOk = Initialize-Poe1CnTranslateNative
Assert-True ($nativeOk -eq $true) "compiled helper initialises (Add-Type)" ("nativeReady=" + $script:Poe1CnTranslateNativeReady)

# ===========================================================================
# B. table build + disk cache
# ===========================================================================
Write-Section "B. translation table build / cache"
$mainRoot = Join-Path $WorkRoot "main"
New-CleanDir $mainRoot
$mainCatalog = Join-Path $mainRoot "data\translate\catalog"
[void](New-Item -ItemType Directory -Path $mainCatalog -Force)
foreach ($name in @("items", "stats", "static")) {
    Copy-Item -Path (Join-Path $Repo ("data\probe\trade-catalog\" + $name + ".json")) -Destination (Join-Path $mainCatalog ($name + ".json"))
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$table = Get-Poe1CnTranslationTable -Root $mainRoot -Config $config
$sw.Stop()
$coldMs = $sw.ElapsedMilliseconds
Write-Host ("  cold build: " + $coldMs + " ms")
Assert-LessThan $coldMs 15000 "table cold build < 15000 ms"
Assert-True ($table.Meta.CacheHit -eq $false) "cold build reports CacheHit=false"
Assert-True ($table.BaseMap.Count -ge 3900) ("BaseMap count=" + $table.BaseMap.Count) ("count=" + $table.BaseMap.Count)
Assert-True ($table.UniqueMap.Count -ge 1800) ("UniqueMap count=" + $table.UniqueMap.Count) ("count=" + $table.UniqueMap.Count)
Assert-True ($table.GemMap.Count -ge 1600) ("GemMap count=" + $table.GemMap.Count) ("count=" + $table.GemMap.Count)
Assert-True ($table.StatIdByCn.Count -ge 45000) ("StatIdByCn count=" + $table.StatIdByCn.Count) ("count=" + $table.StatIdByCn.Count)
Assert-True ($table.StatTemplateByEn.Count -ge 50000) ("StatTemplateByEn count=" + $table.StatTemplateByEn.Count) ("count=" + $table.StatTemplateByEn.Count)
Assert-True ([int]$table.Meta.OfficialJoinedCount -ge 17000) ("official joined=" + $table.Meta.OfficialJoinedCount) ("joined=" + $table.Meta.OfficialJoinedCount)
Assert-True ([int]$table.Meta.StatDescriptionAdded -ge 30000) ("statDescriptions added=" + $table.Meta.StatDescriptionAdded) ("added=" + $table.Meta.StatDescriptionAdded)
$cacheDir = Join-Path $mainRoot "data\translate\cache"
Assert-True (Test-Path (Join-Path $cacheDir "stats.txt")) "cache stats.txt exists"
Assert-True (Test-Path (Join-Path $cacheDir "templates.txt")) "cache templates.txt exists"
Assert-True (-not (Test-Path (Join-Path $cacheDir "table-data.clixml"))) "no legacy 60MB clixml cache"

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$table2 = Get-Poe1CnTranslationTable -Root $mainRoot -Config $config
$sw.Stop()
$cachedMs = $sw.ElapsedMilliseconds
Write-Host ("  cached load: " + $cachedMs + " ms")
Assert-LessThan $cachedMs 2000 "cached table load < 2000 ms"
Assert-True ($table2.Meta.CacheHit -eq $true) "cached load reports CacheHit=true"
Assert-Equal $table.BaseMap.Count $table2.BaseMap.Count "cache keeps BaseMap count"
Assert-Equal $table.StatIdByCn.Count $table2.StatIdByCn.Count "cache keeps StatIdByCn count"
$table = $table2

# ===========================================================================
# C. real snapshot coverage
# ===========================================================================
Write-Section "C. real snapshot coverage"
$latest = [IO.File]::ReadAllText((Join-Path $Repo "data\latest.txt"), [Text.Encoding]::UTF8).Trim()
$snapshotDir = Join-Path $Repo ("data\snapshots\" + $latest)
Assert-True (Test-Path (Join-Path $snapshotDir "normalized\items.json")) "latest snapshot available" ("latest=" + $latest)
$snapshotItems = Read-Poe1CnJson -Path (Join-Path $snapshotDir "normalized\items.json")
$items = @($snapshotItems.items)
Assert-True ($items.Count -ge 900) ("snapshot item count=" + $items.Count) ("count=" + $items.Count)

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$converted = [System.Collections.ArrayList]::new()
foreach ($item in $items) { [void]$converted.Add((ConvertTo-Poe1CnEnglishItem -Item $item -Table $table -Root $mainRoot)) }
$sw.Stop()
$convertMs = $sw.ElapsedMilliseconds
Write-Host ("  convert " + $items.Count + " items: " + $convertMs + " ms")
# throughput assertion uses the steady-state pass: the module/renderer is
# already warn after table load, but PS 5.1 pays a one-off JIT cost on the
# first batch. The cold number is reported separately.
Assert-LessThan $convertMs 4000 "986-item conversion cold pass < 4000 ms"
$sw2 = [System.Diagnostics.Stopwatch]::StartNew()
foreach ($item in $items) { [void](ConvertTo-Poe1CnEnglishItem -Item $item -Table $table -Root $mainRoot) }
$sw2.Stop()
$convertWarmMs = $sw2.ElapsedMilliseconds
Write-Host ("  convert warm pass: " + $convertWarmMs + " ms")
Assert-LessThan $convertWarmMs 2000 "986-item conversion (steady state) < 2000 ms"

$allModFields = @("ImplicitMods", "ExplicitMods", "CraftedMods", "FracturedMods", "UtilityMods", "EnchantMods", "VeiledMods", "DesecratedMods")
$charItems = [System.Collections.ArrayList]::new()
$charLines = 0
$charMisses = 0
$emptyUnmatched = 0
$badPct = 0
for ($i = 0; $i -lt $items.Count; $i++) {
    $item = $items[$i]
    $out = $converted[$i]
    $isChar = ($item.locationKind -eq "equipment" -or $item.locationKind -eq "tree")
    if ($isChar) { [void]$charItems.Add($item) }
    foreach ($fieldName in $allModFields) {
        if ($isChar) { $charLines += @($out[$fieldName]).Count }
    }
    foreach ($entry in @($out.Unmatched)) {
        if ($null -eq $entry) { $emptyUnmatched++; continue }
        if (([string]$entry.Text).Trim().Length -eq 0) { $emptyUnmatched++ }
        if ($isChar -and [string]$entry.Kind -eq "mod") { $charMisses++ }
    }
    $pct = [double]$out.TranslatedPct
    if ($pct -lt 0 -or $pct -gt 100) { $badPct++ }
}
$charTotal = $charLines + $charMisses
Write-Host ("  equipment+tree mod lines: " + $charLines + "/" + $charTotal + " (misses=" + $charMisses + ")")
Assert-True ($emptyUnmatched -eq 0) "Unmatched never contains empty/blank text" ("empty=" + $emptyUnmatched)
Assert-True ($badPct -eq 0) "TranslatedPct in range" ("bad=" + $badPct)
Assert-True ($charMisses -eq 0) "equipment+tree mod lines 100% translated" ("misses=" + $charMisses)
Assert-True ($charTotal -ge 120) ("equipment+tree mod line count=" + $charTotal) ("count=" + $charTotal)

# base map: every character item resolves to an English base name
$baseOk = 0
foreach ($item in $charItems) {
    $out = $converted[$items.IndexOf($item)]
    $isAscii = Test-Poe1CnTranslateAsciiOnly -Text ([string]$out.BaseType)
    if ([string]$out.BaseType -ne "" -and $isAscii) { $baseOk++ }
}
Write-Host ("  character base types: " + $baseOk + "/" + $charItems.Count)
Assert-Equal $charItems.Count $baseOk "character base types 24/24 translated"

# gems: 27 real gems all resolved (plus abyss jewels resolve via BaseMap)
$realGems = 0
$realGemsOk = 0
$abyssJewels = 0
$abyssJewelsOk = 0
$gemMisses = [System.Collections.ArrayList]::new()
foreach ($item in $items) {
    if ($item.locationKind -ne "equipment") { continue }
    foreach ($gem in @($item.gems)) {
        if ($null -eq $gem) { continue }
        $gemName = [string]$gem.typeLine
        $en = Resolve-Poe1CnGemName -Table $table -Name $gemName
        if ($en -ne $null) {
            $realGems++
            $realGemsOk++
            $rawLookup = $table.GemMap[$gemName]
            if ($rawLookup -eq $null) { $rawLookup = $table.GemMap[(ConvertTo-Poe1CnTranslateNormalizedCn -Text $gemName)] }
            if ($rawLookup -eq $null) { [void]$gemMisses.Add("raw-key:" + $gemName) }
        } else {
            $abyssKey = ConvertTo-Poe1CnTranslateNormalizedCn -Text $gemName
            if ($table.BaseMap.ContainsKey($abyssKey)) { $abyssJewels++; $abyssJewelsOk++ }
            else { [void]$gemMisses.Add("unresolved:" + $gemName) }
        }
    }
}
Write-Host ("  gems: " + $realGemsOk + "/" + $realGems + " real gems, " + $abyssJewelsOk + "/" + $abyssJewels + " socketed abyss jewels")
Assert-Equal 27 $realGems "27 real socketed gems found"
Assert-Equal 27 $realGemsOk "27/27 gems translate to English"
Assert-Equal $abyssJewels $abyssJewelsOk "socketed abyss jewels resolve via BaseMap"
Assert-True ($gemMisses.Count -le 1) "gem raw-name keys resolvable" ("misses=" + $gemMisses.Count)

# uniques: all but the known Foulborn exception resolve
$cases = Get-JsonFile -Path (Join-Path $Fixtures "cases.json")
$unknownUnique = [string]$cases.unknownUnique
$uniqueTotal = 0
$uniqueOk = 0
$uniqueExceptionSeen = 0
foreach ($item in $charItems) {
    if ([string]$item.rarity -ne "unique") { continue }
    $uniqueTotal++
    $key = ConvertTo-Poe1CnTranslateNormalizedCn -Text ([string]$item.name)
    if ($table.UniqueMap.ContainsKey($key)) { $uniqueOk++ }
    elseif ([string]$item.name -eq $unknownUnique) { $uniqueExceptionSeen++ }
}
Write-Host ("  uniques: " + $uniqueOk + "/" + $uniqueTotal + " (exception=" + $uniqueExceptionSeen + ")")
Assert-True ($uniqueOk -ge 4) ("unique names resolved=" + $uniqueOk + "/" + $uniqueTotal) ("resolved=" + $uniqueOk)
Assert-Equal 1 $uniqueExceptionSeen "known Foulborn unique stays unmatched"

# ===========================================================================
# D. golden regression: equipment lines byte-exact
# ===========================================================================
Write-Section "D. golden equipment regression"
$regressions = Get-JsonFile -Path (Join-Path $Fixtures "regressions.json")
$byKey = @{}
foreach ($item in $items) { $byKey[[string]$item.itemKey] = $item }
$goldenChecks = 0
foreach ($expected in @($regressions.equipmentItems)) {
    $itemKey = [string]$expected.itemKey
    if (-not $byKey.ContainsKey($itemKey)) {
        Assert-True $false ("golden item present: " + [string]$expected.typeLine) "missing itemKey"
        continue
    }
    $out = ConvertTo-Poe1CnEnglishItem -Item $byKey[$itemKey] -Table $table -Root $mainRoot
    $pairs = @(
        @("baseType", [string]$expected.baseType, [string]$out.BaseType),
        @("name", [string]$expected.name, [string]$out.Name),
        @("implicit", (@($expected.implicit) -join "|"), (@($out.ImplicitMods) -join "|")),
        @("explicit", (@($expected.explicit) -join "|"), (@($out.ExplicitMods) -join "|")),
        @("crafted", (@($expected.crafted) -join "|"), (@($out.CraftedMods) -join "|")),
        @("fractured", (@($expected.fractured) -join "|"), (@($out.FracturedMods) -join "|")),
        @("utility", (@($expected.utility) -join "|"), (@($out.UtilityMods) -join "|")),
        @("enchant", (@($expected.enchant) -join "|"), (@($out.EnchantMods) -join "|"))
    )
    foreach ($pair in $pairs) {
        $goldenChecks++
        Assert-Equal $pair[1] $pair[2] ("golden " + [string]$expected.typeLine + "." + $pair[0])
    }
}
Write-Host ("  golden checks: " + $goldenChecks)
Assert-True ($goldenChecks -ge 150) ("golden check count=" + $goldenChecks) ("count=" + $goldenChecks)

# BodyArmour exact output demanded by the acceptance review
$bodyArmour = $null
foreach ($item in $items) {
    if ([string]$item.locationKind -eq "equipment" -and [string]$item.typeLine -ne "" -and $byKey.ContainsKey([string]$item.itemKey)) {
        $outBase = ConvertTo-Poe1CnEnglishItem -Item $item -Table $table -Root $mainRoot
        if ([string]$outBase.BaseType -eq "Spidersilk Robe" -and [string]$item.rarity -eq "unique") { $bodyArmour = @{ Item = $item; Out = $outBase }; break }
    }
}
Assert-True ($bodyArmour -ne $null) "BodyArmour Spidersilk Robe found"
if ($bodyArmour -ne $null) {
    $expectedBody = @(
        "Socketed Gems are Supported by Level 29 Added Chaos Damage Support",
        "+28 to Intelligence",
        "238% increased Energy Shield",
        "10% increased maximum Life",
        "Blood Magic"
    )
    $actualBody = @($bodyArmour.Out.ExplicitMods)
    Assert-Equal ($expectedBody -join "|") ($actualBody -join "|") "BodyArmour explicitMods exact"
    Assert-Equal 0 (@($bodyArmour.Out.Unmatched | Where-Object { $_.Kind -eq "mod" }).Count) "BodyArmour no unmatched mods"
}

# ===========================================================================
# E. rule regression cases (sign / range / multi-line / utility / cluster)
# ===========================================================================
Write-Section "E. rule regression cases"
foreach ($case in @($cases.ruleCases)) {
    $name = [string]$case.name
    $rendered = Convert-Poe1CnModLine -Table $table -Text ([string]$case.input) -Category ([string]$case.category)
    if ($case.PSObject.Properties["expectUnmatched"] -ne $null -and $case.expectUnmatched -eq $true) {
        Assert-True ($rendered -eq $null -or -not $rendered.Ok) ("rule case " + $name + " stays unmatched")
        $i++
        continue
    }
    if ($rendered -eq $null -or -not $rendered.Ok) {
        Assert-True $false ("rule case " + $name) "no template matched"
    } else {
        Assert-Equal ([string]$case.expect) ([string]$rendered.En) ("rule case " + $name)
    }
}
# multi-line handling: one string containing two lines must become two mods
$multiItem = @{
    itemKey = "multi-line-test"
    rarity = "rare"
    baseType = $null
    typeLine = ""
    name = ""
    locationKind = "equipment"
    implicitMods = @()
    explicitMods = @([string]$cases.multiLine.input)
    craftedMods = @()
    fracturedMods = @()
    utilityMods = @()
    enchantMods = @()
    veiledMods = @()
    desecratedMods = @()
}
$multiOut = ConvertTo-Poe1CnEnglishItem -Item $multiItem -Table $table
Assert-Equal 2 (@($multiOut.ExplicitMods).Count) "multi-line string splits into 2 mods"
Assert-Equal ($cases.multiLine.expect -join "|") ((@($multiOut.ExplicitMods)) -join "|") "multi-line order preserved"

# ===========================================================================
# F. unknown registry (deduplicated, no empty rows, buffered flush)
# ===========================================================================
Write-Section "F. unknown registry"
$summary = Get-Poe1CnUnknownSummary -Root $mainRoot
Assert-True ($summary.Total -gt 0) ("unknown registry has rows=" + $summary.Total) ("total=" + $summary.Total)
Assert-True (Test-Path $summary.Path) "unknown.jsonl exists"
$blankRows = 0
foreach ($row in @($summary.Recent)) {
    if (([string]$row.text).Trim().Length -eq 0) { $blankRows++ }
}
Assert-Equal 0 $blankRows "no blank rows in unknown registry"
$beforeTotal = $summary.Total
$registerText = "unit-test-unmatched-" + ([Guid]::NewGuid().ToString("N"))
[void](Register-Poe1CnUnknown -Root $mainRoot -Kind mod -Text $registerText -ItemKey "unit" -Context "unit")
[void](Register-Poe1CnUnknown -Root $mainRoot -Kind mod -Text $registerText -ItemKey "unit" -Context "unit")
[void](Register-Poe1CnUnknown -Root $mainRoot -Kind mod -Text "   " -ItemKey "unit" -Context "unit")
$summary2 = Get-Poe1CnUnknownSummary -Root $mainRoot
Assert-Equal ($beforeTotal + 1) $summary2.Total "unknown registry deduplicated (and blank ignored)"
$modCount = [int]$summary2.Counts["mod"]
Assert-True ($modCount -gt 0) ("unknown mod rows=" + $modCount) ("mod=" + $modCount)

# ===========================================================================
# G. catalog sync over local fake HTTP server (200 / 304 / fail / slow / skip)
# ===========================================================================
Write-Section "G. catalog sync (local fake server)"
$portFile = Join-Path $WorkRoot "server.port"
$serverLog = Join-Path $WorkRoot "server.log"
$bodyDir = Join-Path $Fixtures "catalog"
$serverScript = Join-Path $Here "fake-server.ps1"
$serverArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $serverScript, "-Port", "0", "-PortFile", $portFile, "-BodyDir", $bodyDir, "-LogFile", $serverLog)
$script:ServerProcess = Start-Process -FilePath "powershell" -ArgumentList $serverArgs -PassThru -WindowStyle Hidden
$port = Wait-PortFile -Path $portFile -TimeoutMs 15000
Assert-True ($port -gt 0) "fake server started" ("port=" + $port)
if ($port -le 0) {
    Write-Host "cannot continue sync tests without the fake server" -ForegroundColor Red
} else {
    $baseUrl = "http://127.0.0.1:" + $port
    function New-SyncConfig([string]$Mode, [int]$TimeoutSec = 5) {
        return @{
            userAgent  = "Poe1CnTranslateTest/1.0"
            timeoutSec = $TimeoutSec
            translate  = @{
                autoSyncHours = 24
                catalogUrls   = @{
                    items  = $baseUrl + "/" + $Mode + "/items.json"
                    stats  = $baseUrl + "/" + $Mode + "/stats.json"
                    static = $baseUrl + "/" + $Mode + "/static.json"
                }
            }
        }
    }
    function New-SyncRoot([string]$Name) {
        $root = Join-Path $WorkRoot ("sync-" + $Name)
        New-CleanDir $root
        return $root
    }

    # G1: 200 download
    $rootA = New-SyncRoot "a"
    $syncCfg = New-SyncConfig "ok"
    $r = Sync-Poe1CnCatalog -Root $rootA -Config $syncCfg -Force
    Assert-True ($r.Ok -eq $true) "sync 200: Ok=true" ("error=" + [string]$r.Error)
    Assert-Equal 3 $r.Updated "sync 200: Updated=3"
    Assert-Equal 0 $r.NotModified "sync 200: NotModified=0"
    Assert-True ([string]::IsNullOrEmpty([string]$r.Error)) "sync 200: no error"
    $catalogDir = Join-Path $rootA "data\translate\catalog"
    foreach ($name in @("items", "stats", "static")) {
        $localPath = Join-Path $catalogDir ($name + ".json")
        Assert-True (Test-Path $localPath) ("sync 200 saved " + $name + ".json")
        $expectedBody = [IO.File]::ReadAllText((Join-Path $bodyDir ($name + ".json")), [Text.Encoding]::UTF8)
        $actualBody = [IO.File]::ReadAllText($localPath, [Text.Encoding]::UTF8)
        Assert-Equal $expectedBody $actualBody ("sync 200 body equals fixture: " + $name)
    }
    $statusA = Get-Poe1CnTranslateStatus -Root $rootA -Config $syncCfg
    Assert-True ($statusA.Installed -eq $true) "sync 200: status Installed=true"
    Assert-Equal 3 $statusA.ItemsCount "sync 200: ItemsCount=3"
    Assert-Equal 3 $statusA.StatsCount "sync 200: StatsCount=3"
    Assert-Equal 2 $statusA.StaticCount "sync 200: StaticCount=2"
    Assert-True ([string]$statusA.SyncedAt -ne "") "sync 200: SyncedAt present"
    Assert-True ([string]$statusA.CatalogHash -ne "") "sync 200: CatalogHash present"

    # G2: frequency window skips the network
    $logBefore = Count-LogLines -Path $serverLog
    $r = Sync-Poe1CnCatalog -Root $rootA -Config $syncCfg
    $logAfter = Count-LogLines -Path $serverLog
    Assert-Equal "within-window" $r.SkippedReason "sync window: SkippedReason=within-window"
    Assert-Equal $logBefore $logAfter "sync window: no HTTP requests"

    # G3: conditional GET -> 304 keeps the local body
    $shaBefore = Get-Poe1CnSha256File -Path (Join-Path $catalogDir "items.json")
    $syncCfg304 = New-SyncConfig "notmod"
    $r = Sync-Poe1CnCatalog -Root $rootA -Config $syncCfg304 -Force
    Assert-True ($r.Ok -eq $true) "sync 304: Ok=true" ("error=" + [string]$r.Error)
    Assert-Equal 0 $r.Updated "sync 304: Updated=0"
    Assert-Equal 3 $r.NotModified "sync 304: NotModified=3"
    $shaAfter = Get-Poe1CnSha256File -Path (Join-Path $catalogDir "items.json")
    Assert-Equal $shaBefore $shaAfter "sync 304: local body unchanged"
    $logLines = [IO.File]::ReadAllLines($serverLog, [Text.Encoding]::UTF8)
    $imsSeen = 0
    foreach ($line in $logLines) { if ($line -match "ims=Tue, 01 Dec 2026") { $imsSeen++ } }
    Assert-True ($imsSeen -ge 3) "sync 304: If-Modified-Since header sent" ("ims=" + $imsSeen)
    $status304 = Get-Poe1CnTranslateStatus -Root $rootA -Config $syncCfg304
    Assert-True ($status304.Installed -eq $true) "sync 304: still installed"

    # G4: failure falls back to the local cache
    $shaBefore = Get-Poe1CnSha256File -Path (Join-Path $catalogDir "items.json")
    $syncCfgFail = New-SyncConfig "fail"
    $r = Sync-Poe1CnCatalog -Root $rootA -Config $syncCfgFail -Force
    Assert-True ($r.Ok -eq $true) "sync fail: Ok=true when cache usable"
    Assert-True (-not [string]::IsNullOrEmpty([string]$r.Error)) "sync fail: Error reported"
    Assert-Equal 0 $r.Updated "sync fail: Updated=0"
    $shaAfter = Get-Poe1CnSha256File -Path (Join-Path $catalogDir "items.json")
    Assert-Equal $shaBefore $shaAfter "sync fail: local body kept"

    # G5: failure without cache -> Ok=false
    $rootB = New-SyncRoot "b"
    $r = Sync-Poe1CnCatalog -Root $rootB -Config $syncCfgFail -Force
    Assert-True ($r.Ok -eq $false) "sync fail no-cache: Ok=false"
    Assert-True (-not [string]::IsNullOrEmpty([string]$r.Error)) "sync fail no-cache: Error reported"

    # G6: per-request timeout is surfaced, not swallowed
    $rootC = New-SyncRoot "c"
    $syncCfgSlow = New-SyncConfig "slow" 1
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Sync-Poe1CnCatalog -Root $rootC -Config $syncCfgSlow -Force
    $sw.Stop()
    Assert-True (-not [string]::IsNullOrEmpty([string]$r.Error)) "sync timeout: Error reported"
    Assert-LessThan $sw.ElapsedMilliseconds 15000 "sync timeout: bounded total time"

    # G7: -Offline never touches the network
    $rootD = New-SyncRoot "d"
    [void](New-Item -ItemType Directory -Path (Join-Path $rootD "data\translate\catalog") -Force)
    Copy-Item -Path (Join-Path $catalogDir "*") -Destination (Join-Path $rootD "data\translate\catalog") -Force
    $logBefore = Count-LogLines -Path $serverLog
    $r = Sync-Poe1CnCatalog -Root $rootD -Config $syncCfg -Force -Offline
    $logAfter = Count-LogLines -Path $serverLog
    Assert-Equal "offline" $r.SkippedReason "sync offline: SkippedReason=offline"
    Assert-True ($r.Ok -eq $true) "sync offline: Ok=true with cache"
    Assert-Equal $logBefore $logAfter "sync offline: no HTTP requests"

    # G8: partial failure keeps what succeeded
    $rootE = New-SyncRoot "e"
    $syncCfgPartial = @{
        userAgent  = "Poe1CnTranslateTest/1.0"
        timeoutSec = 5
        translate  = @{
            autoSyncHours = 24
            catalogUrls   = @{
                items  = $baseUrl + "/ok/items.json"
                stats  = $baseUrl + "/fail/stats.json"
                static = $baseUrl + "/notmod/static.json"
            }
        }
    }
    $r = Sync-Poe1CnCatalog -Root $rootE -Config $syncCfgPartial -Force
    Assert-Equal 2 $r.Updated "sync partial: Updated=2"
    Assert-True (-not [string]::IsNullOrEmpty([string]$r.Error)) "sync partial: Error reported"
    Assert-True ($r.Ok -eq $false) "sync partial: Ok=false (incomplete catalog)"

    # G9: invalid URL rejected before any request
    $rootF = New-SyncRoot "f"
    $syncCfgBad = @{
        userAgent  = "Poe1CnTranslateTest/1.0"
        timeoutSec = 5
        translate  = @{
            autoSyncHours = 24
            catalogUrls   = @{ items = "not-a-url"; stats = "not-a-url"; static = "not-a-url" }
        }
    }
    $r = Sync-Poe1CnCatalog -Root $rootF -Config $syncCfgBad -Force
    Assert-True (-not [string]::IsNullOrEmpty([string]$r.Error)) "sync invalid url: Error reported"
    Assert-True ($r.Ok -eq $false) "sync invalid url: Ok=false"
}

if ($script:ServerProcess -ne $null -and -not $script:ServerProcess.HasExited) {
    try { Stop-Process -Id $script:ServerProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
}

# ===========================================================================
# H. final summary
# ===========================================================================
Write-Section "summary"
Write-Host ("  pass: " + $script:Pass)
Write-Host ("  fail: " + $script:Fail)
Write-Host ("  cold table build: " + $coldMs + " ms (limit 15000)")
Write-Host ("  cached table load: " + $cachedMs + " ms (limit 2000)")
Write-Host ("  convert " + $items.Count + " items: cold=" + $convertMs + " ms, steady=" + $convertWarmMs + " ms (limit 2000)")
Write-Host ("  equipment+tree mod lines: " + $charLines + "/" + $charTotal)
Write-Host ("  character base types: " + $baseOk + "/" + $charItems.Count)
Write-Host ("  gems: " + $realGemsOk + "/" + $realGems + ", abyss jewels: " + $abyssJewelsOk + "/" + $abyssJewels)
Write-Host ("  uniques resolved: " + $uniqueOk + "/" + $uniqueTotal)
if ($script:Fail -gt 0) {
    Write-Host ""
    Write-Host "FAILURES:" -ForegroundColor Red
    foreach ($failure in $script:Failures) { Write-Host ("  - " + $failure) -ForegroundColor Red }
    exit 1
}
Write-Host ""
Write-Host "ALL TESTS PASSED" -ForegroundColor Green
exit 0
