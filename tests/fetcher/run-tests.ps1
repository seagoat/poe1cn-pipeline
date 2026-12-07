# PoE1 CN fetcher test suite (Api.ps1 + Store.ps1), fully offline.
# Owner: fetcher-dev. ASCII only. Windows PowerShell 5.1 / PowerShell 7.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\fetcher\run-tests.ps1
# Exit code 0 = all green. Output: PASS / FAIL / SKIP lines.
#
# What it covers:
#   - URL/form encoding (Chinese account/character/league, "#" -> %23)
#   - Api.ps1 with an offline mock transport: URL/body/header assembly,
#     Cookie (POESESSID only), 401/403/429/5xx/network classification, retries,
#     Retry-After, per-policy rate limiting and interval pacing, session info/JWT,
#     rate-limit header parsing, curl-not-found handling
#   - Api.ps1 against a real local fake HTTP server on 127.0.0.1 (curl.exe path):
#     POST form encoding, header set, UTF-8 decoding, 401/429/500/timeout cases
#   - Store.ps1 against tests\fixtures\snapshot-sample (real CN data when available):
#     raw save/sha256/BOM, manifest, normalisation counts/classification/itemKey/
#     sockets/gems/properties/mod flattening, first-snapshot history, two-snapshot
#     diff (appeared/disappeared/moved), index/latest/list, retention, compare,
#     character history, idempotent history appends
#   - The suite never contacts the internet; 127.0.0.1 is the only network peer.

$testsRoot = $PSScriptRoot
$toolRoot = Split-Path -Parent (Split-Path -Parent $testsRoot)

. (Join-Path $toolRoot "lib\Util.ps1")
. (Join-Path $toolRoot "lib\Api.ps1")
. (Join-Path $toolRoot "lib\Store.ps1")

# Test harness must keep going after a failed assertion.
$ErrorActionPreference = "Continue"

# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------
$script:PassCount = 0
$script:FailCount = 0
$script:SkipCount = 0

function Write-PassTest {
    param([string]$Name)
    $script:PassCount = $script:PassCount + 1
    Write-Host ("PASS: " + $Name)
}

function Write-FailTest {
    param([string]$Name, [string]$Why)
    $script:FailCount = $script:FailCount + 1
    Write-Host ("FAIL: " + $Name + " -> " + $Why)
}

function Write-SkipTest {
    param([string]$Name, [string]$Why)
    $script:SkipCount = $script:SkipCount + 1
    Write-Host ("SKIP: " + $Name + " -> " + $Why)
}

function Assert-TrueTest {
    param($Condition, [string]$Name)
    if ($Condition) { Write-PassTest $Name } else { Write-FailTest $Name "expected true, got false" }
}

function Assert-FalseTest {
    param($Condition, [string]$Name)
    if (-not $Condition) { Write-PassTest $Name } else { Write-FailTest $Name "expected false, got true" }
}

function Assert-EqualTest {
    param($Expected, $Actual, [string]$Name)
    if ($null -eq $Expected -and $null -eq $Actual) { Write-PassTest $Name; return }
    if ($null -eq $Expected -or $null -eq $Actual) {
        Write-FailTest $Name ("expected [" + [string]$Expected + "] actual [" + [string]$Actual + "]")
        return
    }
    if ($Expected -eq $Actual) {
        Write-PassTest $Name
    } else {
        Write-FailTest $Name ("expected [" + [string]$Expected + "] actual [" + [string]$Actual + "]")
    }
}

function Assert-MatchTest {
    param([string]$Text, [string]$Pattern, [string]$Name)
    if ($null -ne $Text -and $Text -match $Pattern) { Write-PassTest $Name }
    else { Write-FailTest $Name ("text [" + [string]$Text + "] did not match /" + $Pattern + "/") }
}

function Assert-NotMatchTest {
    param([string]$Text, [string]$Pattern, [string]$Name)
    if ($null -eq $Text -or $Text -notmatch $Pattern) { Write-PassTest $Name }
    else { Write-FailTest $Name ("text [" + [string]$Text + "] unexpectedly matched /" + $Pattern + "/") }
}

function Assert-AtLeastTest {
    param($Actual, $Minimum, [string]$Name)
    if ($null -ne $Actual -and $Actual -ge $Minimum) { Write-PassTest $Name }
    else { Write-FailTest $Name ("expected >= " + [string]$Minimum + ", got " + [string]$Actual) }
}

function Assert-ContainsTest {
    param($Collection, [string]$Needle, [string]$Name)
    $found = $false
    foreach ($entry in @($Collection)) {
        if ($null -eq $entry) { continue }
        if ([string]$entry -match [regex]::Escape($Needle)) { $found = $true; break }
    }
    if ($found) { Write-PassTest $Name }
    else { Write-FailTest $Name ("collection does not contain [" + $Needle + "]") }
}

function Invoke-TestSection {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
    } catch {
        Write-FailTest ($Name + " (unhandled exception)") $_.Exception.Message
    }
}

# ---------------------------------------------------------------------------
# Test data root + localised strings (no CJK literals: source must stay ASCII)
# ---------------------------------------------------------------------------
$tempBase = Join-Path $testsRoot ".tmp"
if (-not [IO.Directory]::Exists($tempBase)) { [void][IO.Directory]::CreateDirectory($tempBase) }
$script:RunRoot = Join-Path $tempBase ("run-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + "-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
[void][IO.Directory]::CreateDirectory($script:RunRoot)

$script:AccountName = (-join @([char]0x5E03, [char]0x840A, [char]0x6069)) + "#5012"          # account #5012
$script:CharacterName = -join @([char]0x53C1, [char]0x7FFC, [char]0x4E1D, [char]0x74DC)        # character name
$script:LeagueName = "S31" + (-join @([char]0x8D5B, [char]0x5B63))                             # league
$script:TabGem = -join @([char]0x5B9D, [char]0x77F3)                                            # tab "gems"
$script:TabCurrency2 = (-join @([char]0x901A, [char]0x8D27)) + "2"                              # tab "currency2"
$script:TabLegend = -join @([char]0x4F20, [char]0x5947)                                         # tab "legend"
$script:ArmourTypeLine = -join @([char]0x86DB, [char]0x4E1D, [char]0x4E4B, [char]0x888D)        # armour type line
$script:PropQuality = -join @([char]0x54C1, [char]0x8D28)                                       # "quality"
$script:PropEnergyShield = -join @([char]0x80FD, [char]0x91CF, [char]0x62A4, [char]0x76FE)      # "energy shield"
$script:ModWisdom = "+28 " + (-join @([char]0x667A, [char]0x6167))                              # "+28 wisdom"
$script:ModFireRes = "+33% " + (-join @([char]0x706B, [char]0x7130, [char]0x6297, [char]0x6027))# "+33% fire res"

# Fixtures (real CN capture preferred; a tiny built-in fallback keeps the suite runnable).
$sharedFixtureRaw = Join-Path $toolRoot "tests\fixtures\snapshot-sample\raw"
$script:HasSharedFixture = (Test-Path (Join-Path $sharedFixtureRaw "items.json"))
$script:FixtureRaw = $sharedFixtureRaw
if (-not $script:HasSharedFixture) {
    $script:FixtureRaw = Join-Path $script:RunRoot "fixture\raw"
    [void][IO.Directory]::CreateDirectory($script:FixtureRaw)
    $fallbackCharacter = -join @([char]0x53C1, [char]0x7FFC, [char]0x4E1D, [char]0x74DC)
    $fallbackLeague = "S31" + (-join @([char]0x8D5B, [char]0x5B63))
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "characters.json"),
        ('[{"name":"' + $fallbackCharacter + '","realm":"pc","class":"Necromancer","league":"' + $fallbackLeague + '","level":94,"lastLoginTime":1796142291}]'), $utf8)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "items.json"),
        ('{"items":[{"id":"' + ('a' * 64) + '","inventoryId":"Helm","frameType":2,"frameTypeId":"Rare","ilvl":80,"name":"","typeLine":"X","baseType":"X","explicitMods":[{"description":"+1 life"}],"x":0,"y":0},{"id":"' + ('b' * 64) + '","inventoryId":"MainInventory","frameType":5,"frameTypeId":"Currency","ilvl":0,"name":"","typeLine":"Orb","baseType":"Orb","stackSize":3,"x":0,"y":0}],"character":{"name":"' + $fallbackCharacter + '","class":"Necromancer","league":"' + $fallbackLeague + '","level":94,"lastLoginTime":1796142291},"inventory":{"gold":5,"extra_columns":2}}'), $utf8)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "passives.json"), '{"hashes":[1,2,3],"items":[],"ascendancy":3}', $utf8)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "stash_tabs.json"), '{"numTabs":2,"tabs":[{"i":0,"n":"A","type":"NormalStash","colour":{"r":1,"g":2,"b":3}},{"i":1,"n":"B","type":"NormalStash","colour":{"r":4,"g":5,"b":6}}],"items":[]}', $utf8)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "stash_tab_0.json"), '{"numTabs":2,"tabs":[{"i":0,"n":"A","type":"NormalStash"}],"items":[]}', $utf8)
    [IO.File]::WriteAllText((Join-Path $script:FixtureRaw "stash_tab_1.json"),
        ('{"numTabs":2,"tabs":[{"i":1,"n":"B","type":"NormalStash"}],"items":[{"id":"' + ('c' * 64) + '","inventoryId":"Stash2","frameType":5,"frameTypeId":"Currency","ilvl":0,"name":"","typeLine":"Orb2","baseType":"Orb2","stackSize":1,"x":0,"y":0}]}'), $utf8)
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------------------
# Mock transport for Api.ps1 (no network, no curl)
# ---------------------------------------------------------------------------
$script:MockPlan = @()
$script:MockIndex = 0
$script:MockCalls = New-Object System.Collections.ArrayList
$script:MockTransport = {
    param($Request)
    [void]$script:MockCalls.Add($Request)
    $plan = @($script:MockPlan)
    if ($plan.Count -eq 0) { return @{ Status = 200; Content = '{"ok":true}'; Headers = @{} } }
    $index = $script:MockIndex
    if ($index -gt ($plan.Count - 1)) { $index = $plan.Count - 1 }
    $script:MockIndex = $script:MockIndex + 1
    return $plan[$index]
}

function Reset-MockTransport {
    param([object[]]$Plan = @())
    $script:MockPlan = @($Plan)
    $script:MockIndex = 0
    $script:MockCalls.Clear()
}

function Reset-ApiState {
    $script:Poe1CnApiState.LastRequestAt = @{}
    $script:Poe1CnApiState.Requests["character"] = New-Object System.Collections.ArrayList
    $script:Poe1CnApiState.Requests["item"] = New-Object System.Collections.ArrayList
    $script:Poe1CnApiState.RateLimit = @{}
    $script:Poe1CnApiState.RetryBaseSec = 2
    $script:Poe1CnApiState.RetryAfterFallbackSec = 60
    $script:Poe1CnApiState.CurlPath = $null
    $script:Poe1CnApiState.Transport = $script:MockTransport
}

function Invoke-MockApi {
    param(
        [string]$Path,
        [hashtable]$Form = @{},
        [string]$Realm = "",
        [int]$MaxRetries = 3,
        [int]$RequestDelayMs = 0,
        [hashtable]$ExtraHeaders = @{},
        [string]$UserAgent = "",
        [string]$SessionId = "POESESSID=test-po-sess",
        [switch]$NoRateLimit
    )
    $arguments = @{
        BaseUrl = "https://poe.game.qq.com"
        Path = $Path
        Form = $Form
        SessionId = $SessionId
        Root = $script:RunRoot
        Realm = $Realm
        RequestDelayMs = $RequestDelayMs
        MaxRetries = $MaxRetries
        TimeoutSec = 5
        UserAgent = $UserAgent
        ExtraHeaders = $ExtraHeaders
    }
    if ($NoRateLimit) { $arguments["NoRateLimit"] = $true }
    return (Invoke-Poe1CnApi @arguments)
}

# ---------------------------------------------------------------------------
# Fixture helpers
# ---------------------------------------------------------------------------
function Get-FixtureExpectedCounts {
    param([string]$RawDir)
    $result = @{
        characters = 0; equipment = 0; inventory = 0; treeJewels = 0
        stashTabs = 0; stashTabMetadata = 0; stashTabFiles = 0; stashItems = 0
        totalItems = 0; passiveNodes = 0
    }
    $slotNames = @("Weapon", "Offhand", "Weapon2", "Offhand2", "Helm", "BodyArmour", "Gloves", "Boots", "Amulet", "Ring", "Ring2", "Belt", "Flask", "Flask2", "Flask3", "Flask4", "Flask5", "Trinket", "Tincture")
    $charactersPath = Join-Path $RawDir "characters.json"
    if ([IO.File]::Exists($charactersPath)) {
        $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($charactersPath, [Text.Encoding]::UTF8))
        $result.characters = @($data).Count
    }
    $itemsPath = Join-Path $RawDir "items.json"
    if ([IO.File]::Exists($itemsPath)) {
        $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($itemsPath, [Text.Encoding]::UTF8))
        foreach ($item in @($data.items)) {
            if ($null -eq $item) { continue }
            if ($slotNames -contains [string]$item.inventoryId) { $result.equipment = $result.equipment + 1 }
            else { $result.inventory = $result.inventory + 1 }
        }
    }
    $passivesPath = Join-Path $RawDir "passives.json"
    if ([IO.File]::Exists($passivesPath)) {
        $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($passivesPath, [Text.Encoding]::UTF8))
        $result.treeJewels = @($data.items).Count
        $result.passiveNodes = @($data.hashes).Count
    }
    $stashPath = Join-Path $RawDir "stash_tabs.json"
    if ([IO.File]::Exists($stashPath)) {
        $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($stashPath, [Text.Encoding]::UTF8))
        if ($null -ne $data.numTabs) { $result.stashTabs = [int]$data.numTabs }
        $result.stashTabMetadata = @($data.tabs).Count
    }
    $files = @(Get-ChildItem -LiteralPath $RawDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^stash_tab_[0-9]+\.json$' })
    $result.stashTabFiles = $files.Count
    $stashItems = 0
    foreach ($file in $files) {
        $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8))
        $stashItems = $stashItems + @($data.items).Count
    }
    $result.stashItems = $stashItems
    $result.totalItems = $result.equipment + $result.inventory + $result.treeJewels + $stashItems
    return $result
}

function New-SnapshotFromFixture {
    param([string]$SnapshotId)
    $snapshot = New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId $SnapshotId
    $files = @(Get-ChildItem -LiteralPath $script:FixtureRaw -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*.json" -and $_.Name -ne "manifest.json" })
    foreach ($file in $files) {
        $name = $file.Name.Substring(0, $file.Name.Length - 5)
        $content = [IO.File]::ReadAllText($file.FullName, [Text.Encoding]::UTF8)
        [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Name $name -Content $content)
    }
    $manifestPath = Join-Path $script:FixtureRaw "manifest.json"
    if ([IO.File]::Exists($manifestPath)) {
        $manifest = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8))
        $manifest.snapshotId = $SnapshotId
        [void](Write-Poe1CnManifest -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Manifest $manifest)
    }
    [void](ConvertTo-Poe1CnNormalized -Root $script:RunRoot -SnapshotDir $snapshot.Dir -AccountName $script:AccountName -CharacterName $script:CharacterName -League $script:LeagueName -Realm "pc")
    return $snapshot
}

function Get-NormalizedItems {
    param([string]$SnapshotDir)
    $document = Read-Poe1CnJson -Path (Join-Path $SnapshotDir "normalized\items.json")
    if ($null -eq $document) { return @() }
    return @($document.items)
}

# ---------------------------------------------------------------------------
# Fake HTTP server (child process, 127.0.0.1 only)
# ---------------------------------------------------------------------------
$script:ServerProcess = $null
$script:ServerBaseUrl = $null
$script:ServerPortFile = $null

function Start-FakeServer {
    $serverScript = Join-Path $testsRoot "fake-server.ps1"
    $portFile = Join-Path $script:RunRoot ("server-port-" + [Guid]::NewGuid().ToString("N") + ".txt")
    $stdoutFile = Join-Path $script:RunRoot "fake-server.out.txt"
    $stderrFile = Join-Path $script:RunRoot "fake-server.err.txt"
    $processArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $serverScript, "-Port", "0", "-PortFile", $portFile)
    try {
        $process = Start-Process -FilePath "powershell.exe" -ArgumentList $processArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile
    } catch {
        return $false
    }
    $port = 0
    for ($i = 0; $i -lt 150; $i++) {
        if ([IO.File]::Exists($portFile)) {
            $text = ([IO.File]::ReadAllText($portFile, [Text.Encoding]::UTF8)).Trim()
            if ($text -match '^[0-9]+$') { $port = [int]$text; break }
            if ($text -match '^ERROR:') { break }
        }
        Start-Sleep -Milliseconds 100
    }
    if ($port -le 0) {
        try { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue } catch { }
        return $false
    }
    $script:ServerProcess = $process
    $script:ServerPortFile = $portFile
    $script:ServerBaseUrl = "http://127.0.0.1:" + $port
    return $true
}

function Stop-FakeServer {
    if ($null -ne $script:ServerProcess) {
        try { Stop-Process -Id $script:ServerProcess.Id -Force -ErrorAction SilentlyContinue } catch { }
        $script:ServerProcess = $null
    }
    $script:ServerBaseUrl = $null
}

function Invoke-RealApi {
    param(
        [string]$Path,
        [hashtable]$Form = @{},
        [string]$Realm = "",
        [int]$MaxRetries = 0,
        [int]$TimeoutSec = 10,
        [hashtable]$ExtraHeaders = @{},
        [string]$UserAgent = "",
        [string]$SessionId = "POESESSID=test-po-sess; POETOKEN=fake-token",
        [switch]$NoRateLimit
    )
    $arguments = @{
        BaseUrl = $script:ServerBaseUrl
        Path = $Path
        Form = $Form
        SessionId = $SessionId
        Root = $script:RunRoot
        Realm = $Realm
        RequestDelayMs = 0
        MaxRetries = $MaxRetries
        TimeoutSec = $TimeoutSec
        UserAgent = $UserAgent
        ExtraHeaders = $ExtraHeaders
    }
    if ($NoRateLimit) { $arguments["NoRateLimit"] = $true }
    return (Invoke-Poe1CnApi @arguments)
}

# ---------------------------------------------------------------------------
# 1. Encoding: URL + form body
# ---------------------------------------------------------------------------
Invoke-TestSection "encoding" {
    Assert-EqualTest "%E5%B8%83%E8%90%8A%E6%81%A9%235012" (ConvertTo-Poe1CnUrlEncoded -Text $script:AccountName) "encoding.account # -> %23"
    Assert-EqualTest "%E5%8F%81%E7%BF%BC%E4%B8%9D%E7%93%9C" (ConvertTo-Poe1CnUrlEncoded -Text $script:CharacterName) "encoding.character utf8"
    Assert-EqualTest "S31%E8%B5%9B%E5%AD%A3" (ConvertTo-Poe1CnUrlEncoded -Text $script:LeagueName) "encoding.league utf8"
    Assert-EqualTest "aZ0._-~" (ConvertTo-Poe1CnUrlEncoded -Text "aZ0._-~") "encoding.unreserved preserved"
    Assert-EqualTest "%20%2B%2F%3F%26%3D" (ConvertTo-Poe1CnUrlEncoded -Text " +/?&=") "encoding.reserved escaped"
    $form = @{ accountName = $script:AccountName; character = $script:CharacterName; realm = "pc" }
    $body = ConvertTo-Poe1CnFormBody -Form $form
    $expectedOrder = "accountName=%E5%B8%83%E8%90%8A%E6%81%A9%235012&character=%E5%8F%81%E7%BF%BC%E4%B8%9D%E7%93%9C&realm=pc"
    Assert-EqualTest $expectedOrder $body "encoding.form body sorted+encoded"
    $bodyNoRealm = ConvertTo-Poe1CnFormBody -Form @{ accountName = "x"; realm = "" }
    Assert-FalseTest ($bodyNoRealm -match "realm=") "encoding.empty realm omitted"
    Assert-EqualTest "" (ConvertTo-Poe1CnFormBody -Form @{}) "encoding.empty form -> empty body"
    Assert-EqualTest "POESESSID=abc123" (Get-Poe1CnCookieHeader -SessionText "POESESSID=abc123; POETOKEN=tok.value.sig") "encoding.cookie extracts POESESSID only"
    Assert-EqualTest "POESESSID=abc123" (Get-Poe1CnCookieHeader -SessionText "POESESSID=abc123") "encoding.cookie bare line"
    Assert-EqualTest "raw-value" (Get-Poe1CnCookieHeader -SessionText "raw-value") "encoding.cookie fallback passes through"
}

# ---------------------------------------------------------------------------
# 2. Rate-limit header parsing + prediction (pure functions)
# ---------------------------------------------------------------------------
Invoke-TestSection "ratelimit" {
    $headers = @{
        "x-rate-limit-policy" = "backend-character-request-limit"
        "x-rate-limit-rules" = "Account,Ip"
        "x-rate-limit-account" = "10:60:60,50:1800:600"
        "x-rate-limit-account-state" = "1:60:0,26:1800:0"
        "x-rate-limit-ip" = "30:60:120,120:1800:600"
        "x-rate-limit-ip-state" = "2:60:0,40:1800:0"
    }
    $map = Get-Poe1CnRateLimitMap -Headers $headers
    Assert-EqualTest "backend-character-request-limit" $map.Policy "ratelimit.policy parsed"
    Assert-EqualTest 2 @($map.Account).Count "ratelimit.account limits count"
    Assert-EqualTest 10 $map.Account[0].Max "ratelimit.account 60s max"
    Assert-EqualTest 60 $map.Account[0].WindowSec "ratelimit.account 60s window"
    Assert-EqualTest 1 $map.AccountState[0].Used "ratelimit.account state used"
    Assert-EqualTest 2 @($map.Ip).Count "ratelimit.ip limits count"
    Assert-TrueTest $map.HasRateLimit "ratelimit.has flag"
    $rules = @(
        @{ Max = 10; WindowSec = 60; PenaltySec = 60 },
        @{ Max = 50; WindowSec = 1800; PenaltySec = 600 }
    )
    $now = [DateTime]::UtcNow
    $times7 = @()
    for ($i = 0; $i -lt 7; $i++) { $times7 += $now.AddSeconds(-5 - $i) }
    Assert-EqualTest 0 ([int](Get-Poe1CnRateLimitDelayMs -RequestTimes $times7 -Rules $rules -Now $now)) "ratelimit.no sleep below threshold"
    $times8 = @()
    for ($i = 0; $i -lt 8; $i++) { $times8 += $now.AddSeconds(-5 - $i) }
    Assert-AtLeastTest ([int](Get-Poe1CnRateLimitDelayMs -RequestTimes $times8 -Rules $rules -Now $now)) 1 "ratelimit.sleep near 60s limit"
    $serverState = @(@{ Used = 28; WindowSec = 60; PenaltySec = 60 })
    $itemRules = @(
        @{ Max = 30; WindowSec = 60; PenaltySec = 60 },
        @{ Max = 100; WindowSec = 1800; PenaltySec = 600 }
    )
    Assert-AtLeastTest ([int](Get-Poe1CnRateLimitDelayMs -RequestTimes @() -Rules $itemRules -ServerState $serverState -ServerStateAt $now -Now $now)) 1 "ratelimit.server state triggers sleep"
    $timesOld = @()
    for ($i = 0; $i -lt 30; $i++) { $timesOld += $now.AddSeconds(-1900 - $i) }
    Assert-EqualTest 0 ([int](Get-Poe1CnRateLimitDelayMs -RequestTimes $timesOld -Rules $itemRules -Now $now)) "ratelimit.ignores old requests"
}

# ---------------------------------------------------------------------------
# 3. Session info / JWT
# ---------------------------------------------------------------------------
Invoke-TestSection "session" {
    $sessionRoot = Join-Path $script:RunRoot "session"
    [void][IO.Directory]::CreateDirectory($sessionRoot)
    function ConvertTo-Base64UrlTest {
        param([byte[]]$Bytes)
        return ([Convert]::ToBase64String($Bytes)).TrimEnd("=").Replace("+", "-").Replace("/", "_")
    }
    $epoch = New-Object DateTimeOffset(1970, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
    $expSeconds = [long](([DateTimeOffset]::UtcNow.AddHours(8) - $epoch).TotalSeconds)
    $jwtHeader = ConvertTo-Base64UrlTest -Bytes ([Text.Encoding]::UTF8.GetBytes('{"alg":"none","typ":"JWT"}'))
    $jwtPayload = ConvertTo-Base64UrlTest -Bytes ([Text.Encoding]::UTF8.GetBytes('{"sub":"test","exp":' + $expSeconds + '}'))
    $fakeJwt = $jwtHeader + "." + $jwtPayload + ".signature"
    [IO.File]::WriteAllText((Join-Path $sessionRoot "session.txt"), "POESESSID=0123456789abcdef0123456789abcdef; POETOKEN=" + $fakeJwt, $utf8NoBom)
    $info = Get-Poe1CnSessionInfo -Root $sessionRoot
    Assert-TrueTest $info.HasPoesessid "session.poesessid detected"
    Assert-TrueTest $info.HasPoetoken "session.poetoken detected"
    Assert-EqualTest 2 $info.CookieCount "session.cookie count"
    Assert-TrueTest ($null -ne $info.ExpiresAt) "session.expiresAt parsed"
    Assert-AtLeastTest $info.HoursLeft 7 "session.hoursLeft ~8"
    Assert-MatchTest $info.Message "POESESSID present" "session.message poesessid"
    [IO.File]::WriteAllText((Join-Path $sessionRoot "session.txt"), "POESESSID=0123456789abcdef0123456789abcdef", $utf8NoBom)
    $info2 = Get-Poe1CnSessionInfo -Root $sessionRoot
    Assert-FalseTest $info2.HasPoetoken "session.poetoken absent"
    Assert-EqualTest $null $info2.HoursLeft "session.hoursLeft null without token"
    Assert-MatchTest $info2.Message "POETOKEN absent" "session.message token optional"
    [IO.File]::WriteAllText((Join-Path $sessionRoot "session.txt"), "POETOKEN=" + $fakeJwt, $utf8NoBom)
    $info3 = Get-Poe1CnSessionInfo -Root $sessionRoot
    Assert-FalseTest $info3.HasPoesessid "session.poesessid absent"
    Assert-MatchTest $info3.Message "POESESSID absent" "session.message missing poesessid"
    [IO.File]::Delete((Join-Path $sessionRoot "session.txt"))
    $info4 = Get-Poe1CnSessionInfo -Root $sessionRoot
    Assert-FalseTest $info4.HasPoesessid "session.missing file"
    Assert-MatchTest $info4.Message "not found" "session.missing file message"
}

# ---------------------------------------------------------------------------
# 4. Api.ps1 with mock transport: classification, retries, assembly
# ---------------------------------------------------------------------------
Invoke-TestSection "api-mock-basic" {
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true,"value":42}'; Headers = @{ "content-type" = "application/json" } })
    $response = Invoke-MockApi -Path "/character-window/get-characters" -Form @{ accountName = $script:AccountName } -Realm "pc" -NoRateLimit
    Assert-TrueTest $response.Ok "api.200 ok"
    Assert-EqualTest 200 $response.Status "api.200 status"
    Assert-EqualTest 42 $response.Json.value "api.200 json parsed"
    Assert-EqualTest $null $response.Error "api.200 no error"
    Assert-EqualTest "https://poe.game.qq.com/character-window/get-characters" $response.Url "api.url assembled"
    Assert-EqualTest 1 @($script:MockCalls).Count "api.200 one request"
    Assert-TrueTest ($null -ne $response.Headers["ratelimit"]) "api.headers ratelimit object attached"
    Assert-EqualTest "POESESSID=test-po-sess" $script:MockCalls[0].Headers["cookie"] "api.cookie is POESESSID only"
    Assert-EqualTest "POST" $script:MockCalls[0].Method "api.method POST"
    Assert-MatchTest $script:MockCalls[0].Body "accountName=%E5%B8%83%E8%90%8A%E6%81%A9%235012" "api.form body encodes account"
    Assert-MatchTest $script:MockCalls[0].Body "realm=pc" "api.form body realm"
    Assert-EqualTest "application/x-www-form-urlencoded; charset=UTF-8" $script:MockCalls[0].Headers["content-type"] "api.content-type header"
    Assert-EqualTest "XMLHttpRequest" $script:MockCalls[0].Headers["x-requested-with"] "api.x-requested-with header"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $response4010 = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 3 -NoRateLimit
    Assert-TrueTest $response4010.Ok "api.realm-empty ok"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 401; Content = '{"error":"unauthorized"}'; Headers = @{} })
    $response401 = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 3 -NoRateLimit
    Assert-FalseTest $response401.Ok "api.401 not ok"
    Assert-EqualTest "Unauthorized (401)" $response401.Error "api.401 error text"
    Assert-EqualTest 1 @($script:MockCalls).Count "api.401 no retry"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 403; Content = '{"error":"forbidden"}'; Headers = @{} })
    $response403 = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 3 -NoRateLimit
    Assert-FalseTest $response403.Ok "api.403 not ok"
    Assert-EqualTest "Forbidden (403)" $response403.Error "api.403 error text"
    Assert-EqualTest 1 @($script:MockCalls).Count "api.403 no retry"
}

Invoke-TestSection "api-mock-retries" {
    Reset-ApiState
    $script:Poe1CnApiState.RetryBaseSec = 0
    Reset-MockTransport -Plan @(
        @{ Status = 500; Content = '{"error":"server"}'; Headers = @{} },
        @{ Status = 200; Content = '{"ok":true}'; Headers = @{} }
    )
    $response = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 2 -NoRateLimit
    Assert-TrueTest $response.Ok "api.5xx retried then ok"
    Assert-EqualTest 2 @($script:MockCalls).Count "api.5xx two attempts"

    Reset-ApiState
    $script:Poe1CnApiState.RetryBaseSec = 0
    Reset-MockTransport -Plan @(
        @{ Status = 500; Content = '{"error":"server"}'; Headers = @{} },
        @{ Status = 500; Content = '{"error":"server"}'; Headers = @{} },
        @{ Status = 500; Content = '{"error":"server"}'; Headers = @{} }
    )
    $response = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 2 -NoRateLimit
    Assert-FalseTest $response.Ok "api.5xx exhausted not ok"
    Assert-MatchTest $response.Error "Server error \(500\)" "api.5xx exhausted error"
    Assert-EqualTest 3 @($script:MockCalls).Count "api.5xx exhausted attempts = MaxRetries+1"

    Reset-ApiState
    $script:Poe1CnApiState.RetryBaseSec = 0
    Reset-MockTransport -Plan @(
        @{ Error = "connection reset by peer"; Headers = @{} },
        @{ Status = 200; Content = '{"ok":true}'; Headers = @{} }
    )
    $response = Invoke-MockApi -Path "/character-window/get-items" -MaxRetries 2 -NoRateLimit
    Assert-TrueTest $response.Ok "api.network retried then ok"
    Assert-EqualTest 2 @($script:MockCalls).Count "api.network two attempts"

    Reset-ApiState
    $script:Poe1CnApiState.RetryBaseSec = 0
    Reset-MockTransport -Plan @(@{ Error = "Name or service not known"; Headers = @{} })
    $response = Invoke-MockApi -Path "/character-window/get-items" -MaxRetries 0 -NoRateLimit
    Assert-FalseTest $response.Ok "api.network exhausted not ok"
    Assert-MatchTest $response.Error "Network error" "api.network error text"
    Assert-EqualTest 1 @($script:MockCalls).Count "api.network MaxRetries 0 -> one attempt"

    Reset-ApiState
    Reset-MockTransport -Plan @(
        @{ Status = 429; Content = ""; Headers = @{ "retry-after" = "1" } },
        @{ Status = 200; Content = '{"ok":true}'; Headers = @{} }
    )
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $response = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 1 -NoRateLimit
    $watch.Stop()
    Assert-TrueTest $response.Ok "api.429 retried then ok"
    Assert-EqualTest 2 @($script:MockCalls).Count "api.429 two attempts"
    Assert-AtLeastTest $watch.ElapsedMilliseconds 900 "api.429 honoured Retry-After"

    Reset-ApiState
    $script:Poe1CnApiState.RetryAfterFallbackSec = 0
    Reset-MockTransport -Plan @(
        @{ Status = 429; Content = ""; Headers = @{} },
        @{ Status = 200; Content = '{"ok":true}'; Headers = @{} }
    )
    $response = Invoke-MockApi -Path "/character-window/get-stash-items" -MaxRetries 1 -NoRateLimit
    Assert-TrueTest $response.Ok "api.429 fallback retried then ok"
    Assert-EqualTest $null $response.RetryAfter "api.429 RetryAfter cleared on success"

    Reset-ApiState
    $script:Poe1CnApiState.RetryAfterFallbackSec = 0
    Reset-MockTransport -Plan @(@{ Status = 429; Content = ""; Headers = @{} })
    $response = Invoke-MockApi -Path "/character-window/get-stash-items" -MaxRetries 1 -NoRateLimit
    Assert-FalseTest $response.Ok "api.429 fallback exhausted not ok"
    Assert-EqualTest 0 $response.RetryAfter "api.429 fallback RetryAfter recorded"
    Assert-MatchTest $response.Error "Rate limited \(429\) after" "api.429 exhausted error"
}

Invoke-TestSection "api-mock-json" {
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = "{not valid json"; Headers = @{} })
    $response = Invoke-MockApi -Path "/character-window/get-items" -NoRateLimit
    Assert-FalseTest $response.Ok "api.invalid json not ok"
    Assert-MatchTest $response.Error "Invalid JSON" "api.invalid json error"
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = ""; Headers = @{} })
    $response = Invoke-MockApi -Path "/character-window/get-items" -NoRateLimit
    Assert-TrueTest $response.Ok "api.empty body still ok"
    Assert-EqualTest $null $response.Json "api.empty body Json null"
}

Invoke-TestSection "api-mock-wrappers" {
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '[{"name":"a"},{"name":"b"}]'; Headers = @{} })
    $response = Get-Poe1CnCharacters -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -SessionId "POESESSID=test-po-sess" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-TrueTest $response.Ok "api.wrapper characters ok"
    $call = $script:MockCalls[0]
    Assert-EqualTest "https://poe.game.qq.com/character-window/get-characters" $call.Url "api.wrapper characters url"
    Assert-MatchTest ([string]$call.Headers["referer"]) "/account/view-profile/" "api.wrapper referer includes profile"
    Assert-MatchTest ([string]$call.Headers["referer"]) "%E5%B8%83%E8%90%8A%E6%81%A9-5012" "api.wrapper referer uses display account (dash)"
    Assert-EqualTest "https://poe.game.qq.com" $call.Headers["origin"] "api.wrapper origin"
    Assert-MatchTest ([string]$call.Headers["accept"]) "application/json" "api.wrapper accept header"
    Assert-TrueTest ($null -ne $call.Headers["user-agent"]) "api.wrapper user-agent default"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $response = Get-Poe1CnItems -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -CharacterName $script:CharacterName -SessionId "POESESSID=x" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-TrueTest $response.Ok "api.wrapper items ok"
    $call = $script:MockCalls[0]
    Assert-EqualTest "https://poe.game.qq.com/character-window/get-items" $call.Url "api.wrapper items url"
    Assert-MatchTest $call.Body "character=%E5%8F%81%E7%BF%BC%E4%B8%9D%E7%93%9C" "api.wrapper items character encoded"
    Assert-EqualTest "character" $call.Policy "api.wrapper items policy = character"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $response = Get-Poe1CnPassives -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -CharacterName $script:CharacterName -SessionId "POESESSID=x" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-EqualTest "https://poe.game.qq.com/character-window/get-passive-skills" $script:MockCalls[0].Url "api.wrapper passives url"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"numTabs":3}'; Headers = @{} })
    $response = Get-Poe1CnStashTabs -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -League $script:LeagueName -SessionId "POESESSID=x" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-EqualTest "https://poe.game.qq.com/character-window/get-stash-items" $script:MockCalls[0].Url "api.wrapper stash tabs url"
    Assert-MatchTest $script:MockCalls[0].Body "tabIndex=0" "api.wrapper stash tabs tabIndex 0"
    Assert-MatchTest $script:MockCalls[0].Body "tabs=1" "api.wrapper stash tabs tabs=1"
    Assert-MatchTest $script:MockCalls[0].Body "league=S31%E8%B5%9B%E5%AD%A3" "api.wrapper stash league encoded"
    Assert-EqualTest "item" $script:MockCalls[0].Policy "api.wrapper stash policy = item"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $response = Get-Poe1CnStashTab -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -League $script:LeagueName -TabIndex 13 -SessionId "POESESSID=x" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-MatchTest $script:MockCalls[0].Body "tabIndex=13" "api.wrapper stash tab 13"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '[{"name":"A"},{"name":"B"}]'; Headers = @{} })
    $test = Test-Poe1CnSession -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -SessionId "POESESSID=x" -Root $script:RunRoot -Realm "pc" -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-TrueTest $test.Ok "api.TestSession ok"
    Assert-EqualTest 2 $test.CharacterCount "api.TestSession character count"
    Assert-EqualTest 2 @($test.CharacterNames).Count "api.TestSession names count"
    Assert-EqualTest 200 $test.Status "api.TestSession status"
    Assert-TrueTest ($null -ne $test.SessionInfo) "api.TestSession session info"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 401; Content = '{"error":"unauthorized"}'; Headers = @{} })
    $test = Test-Poe1CnSession -BaseUrl "https://poe.game.qq.com" -AccountName $script:AccountName -SessionId "POESESSID=bad" -Root $script:RunRoot -RequestDelayMs 0 -MaxRetries 0 -NoRateLimit
    Assert-FalseTest $test.Ok "api.TestSession 401 not ok"
    Assert-MatchTest $test.Message "Unauthorized" "api.TestSession 401 message"
}

Invoke-TestSection "api-mock-ratelimit-state" {
    Reset-ApiState
    $limitHeaders = @{
        "x-rate-limit-policy" = "backend-character-request-limit"
        "x-rate-limit-account" = "10:60:60,50:1800:600"
        "x-rate-limit-account-state" = "1:60:0,26:1800:0"
    }
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = $limitHeaders })
    $response = Invoke-MockApi -Path "/character-window/get-characters" -NoRateLimit
    Assert-TrueTest $response.Ok "api.ratelimit headers call ok"
    Assert-EqualTest "backend-character-request-limit" $response.Headers["ratelimit"].Policy "api.ratelimit parsed into Headers"
    Assert-EqualTest 10 $response.Headers["ratelimit"].Account[0].Max "api.ratelimit account max in Headers"
    Assert-EqualTest 10 $script:Poe1CnApiState.RateLimit["character"].Rules[0].Max "api.ratelimit state stored per policy"
    Assert-EqualTest 1 @($script:Poe1CnApiState.Requests["character"]).Count "api.ratelimit request logged to character policy"
    Assert-EqualTest 0 @($script:Poe1CnApiState.Requests["item"]).Count "api.ratelimit item policy untouched"

    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    [void](Invoke-MockApi -Path "/character-window/get-stash-items" -NoRateLimit)
    Assert-EqualTest 1 @($script:Poe1CnApiState.Requests["item"]).Count "api.ratelimit stash logged to item policy"
    Assert-EqualTest 0 @($script:Poe1CnApiState.Requests["character"]).Count "api.ratelimit character policy untouched"
}

Invoke-TestSection "api-mock-interval" {
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    [void](Invoke-MockApi -Path "/character-window/get-characters" -RequestDelayMs 250)
    [void](Invoke-MockApi -Path "/character-window/get-characters" -RequestDelayMs 250)
    $watch.Stop()
    Assert-AtLeastTest $watch.ElapsedMilliseconds 230 "api.interval enforces RequestDelayMs"
    Reset-ApiState
    Reset-MockTransport -Plan @(@{ Status = 200; Content = '{"ok":true}'; Headers = @{} })
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    [void](Invoke-MockApi -Path "/character-window/get-characters" -RequestDelayMs 800 -NoRateLimit)
    [void](Invoke-MockApi -Path "/character-window/get-characters" -RequestDelayMs 800 -NoRateLimit)
    $watch.Stop()
    Assert-FalseTest ($watch.ElapsedMilliseconds -ge 700) "api.interval NoRateLimit skips delay"
}

Invoke-TestSection "api-mock-redaction" {
    Reset-ApiState
    $secret = "POESESSID=supersecretvalue123; POETOKEN=anothertoken456"
    Reset-MockTransport -Plan @(@{ Error = "cookie rejected: POESESSID=supersecretvalue123"; Headers = @{} })
    $response = Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 0 -NoRateLimit -SessionId $secret
    Assert-FalseTest $response.Ok "api.redaction not ok"
    Assert-NotMatchTest $response.Error "supersecretvalue123" "api.redaction hides cookie value"
    Assert-MatchTest $response.Error "redacted" "api.redaction marks redacted"
    Reset-ApiState
    $script:Poe1CnApiState.Transport = $null
    $script:Poe1CnApiState.CurlPath = "C:\definitely-missing\curl.exe"
    $threw = $false
    try {
        [void](Invoke-MockApi -Path "/character-window/get-characters" -MaxRetries 0 -NoRateLimit)
    } catch {
        $threw = $true
        Assert-MatchTest $_.Exception.Message "CURL_NOT_FOUND" "api.curl not found error code"
    }
    Assert-TrueTest $threw "api.curl not found throws"
}

# ---------------------------------------------------------------------------
# 5. Api.ps1 against the real local fake HTTP server (curl.exe end to end)
# ---------------------------------------------------------------------------
$script:ServerReady = $false
Invoke-TestSection "api-real-server-start" {
    Reset-ApiState
    $script:Poe1CnApiState.Transport = $null
    $script:Poe1CnApiState.CurlPath = $null
    $script:ServerReady = Start-FakeServer
    Assert-TrueTest $script:ServerReady ("api.real server started on " + [string]$script:ServerBaseUrl)
}

if ($script:ServerReady) {
    Invoke-TestSection "api-real-echo" {
        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $form = @{ accountName = $script:AccountName; character = $script:CharacterName; realm = "pc" }
        $headers = @{ "X-Test-Header" = "custom-value"; "accept-language" = "zh-CN,zh;q=0.9,en;q=0.8" }
        $response = Invoke-RealApi -Path "/echo" -Form $form -Realm "pc" -ExtraHeaders $headers -UserAgent "UnitTestAgent/1.0" -NoRateLimit
        Assert-TrueTest $response.Ok "real.echo ok"
        Assert-EqualTest 200 $response.Status "real.echo status"
        Assert-EqualTest "POST" $response.Json.method "real.echo method"
        Assert-EqualTest $script:AccountName $response.Json.form.accountName "real.echo form account decoded (utf8)"
        Assert-EqualTest $script:CharacterName $response.Json.form.character "real.echo form character decoded (utf8)"
        Assert-EqualTest "pc" $response.Json.form.realm "real.echo form realm"
        Assert-MatchTest $response.Json.body "accountName=%E5%B8%83%E8%90%8A%E6%81%A9%235012" "real.echo raw body percent-encoded"
        Assert-MatchTest $response.Json.body "%23" "real.echo raw body hash encoded"
        Assert-EqualTest "POESESSID=test-po-sess" $response.Json.headers.cookie "real.echo cookie header POESESSID only"
        Assert-EqualTest "UnitTestAgent/1.0" $response.Json.headers.userAgent "real.echo user-agent header"
        Assert-EqualTest "XMLHttpRequest" $response.Json.headers.requestedWith "real.echo x-requested-with header"
        Assert-MatchTest $response.Json.headers.contentType "application/x-www-form-urlencoded" "real.echo content-type header"
        Assert-EqualTest $script:ServerBaseUrl $response.Json.headers.origin "real.echo origin header"
        Assert-EqualTest ($script:ServerBaseUrl + "/") $response.Json.headers.referer "real.echo default referer"
        Assert-EqualTest "custom-value" $response.Json.headers.custom "real.echo extra header"
        Assert-AtLeastTest ([int]$response.Ms) 0 "real.echo Ms field"

        $response2 = Invoke-RealApi -Path "/character-window/get-characters" -Form @{ accountName = $script:AccountName; realm = "pc" } -Realm "pc" -NoRateLimit
        Assert-TrueTest $response2.Ok "real.characters ok"
        Assert-EqualTest 1 @($response2.Json).Count "real.characters count"
        Assert-EqualTest $script:CharacterName $response2.Json[0].name "real.characters name decoded (utf8)"
        Assert-EqualTest 94 $response2.Json[0].level "real.characters level"
        Assert-EqualTest $script:LeagueName $response2.Json[0].league "real.characters league decoded (utf8)"
        Assert-TrueTest ($response2.Content.IndexOf($script:CharacterName, [StringComparison]::Ordinal) -ge 0) "real.characters Content utf8 decoded"
    }

    Invoke-TestSection "api-real-errors" {
        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $response = Invoke-RealApi -Path "/err/401" -MaxRetries 3 -NoRateLimit
        Assert-FalseTest $response.Ok "real.401 not ok"
        Assert-EqualTest 401 $response.Status "real.401 status"
        Assert-EqualTest "Unauthorized (401)" $response.Error "real.401 error"
        Assert-FalseTest ($null -ne $response.Json) "real.401 json not parsed as ok"

        $response = Invoke-RealApi -Path "/err/403" -MaxRetries 3 -NoRateLimit
        Assert-FalseTest $response.Ok "real.403 not ok"
        Assert-EqualTest "Forbidden (403)" $response.Error "real.403 error"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $response = Invoke-RealApi -Path "/err/429-once" -MaxRetries 1 -NoRateLimit
        $watch.Stop()
        Assert-TrueTest $response.Ok "real.429 retried then ok"
        Assert-AtLeastTest $watch.ElapsedMilliseconds 900 "real.429 honoured Retry-After"
        Assert-EqualTest 2 $response.Json.routeCount "real.429 two requests reached server"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $script:Poe1CnApiState.RetryBaseSec = 0
        $response = Invoke-RealApi -Path "/err/500-once" -MaxRetries 1 -NoRateLimit
        Assert-TrueTest $response.Ok "real.500 retried then ok"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $script:Poe1CnApiState.RetryBaseSec = 0
        $response = Invoke-RealApi -Path "/err/500-always" -MaxRetries 1 -NoRateLimit
        Assert-FalseTest $response.Ok "real.500 exhausted not ok"
        Assert-EqualTest 500 $response.Status "real.500 status"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $response = Invoke-RealApi -Path "/slow" -MaxRetries 0 -TimeoutSec 1 -NoRateLimit
        Assert-FalseTest $response.Ok "real.timeout not ok"
        Assert-MatchTest $response.Error "Timeout|curl exit 28" "real.timeout error"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $response = Invoke-RealApi -Path "/err/401" -MaxRetries 0 -NoRateLimit -SessionId ""
        Assert-FalseTest $response.Ok "real.no session still not ok"
        Assert-EqualTest 401 $response.Status "real.no session status"

        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $arguments = @{
            BaseUrl = "http://127.0.0.1:1"
            Path = "/character-window/get-characters"
            Form = @{ accountName = "x" }
            SessionId = "POESESSID=x"
            Root = $script:RunRoot
            RequestDelayMs = 0
            MaxRetries = 0
            TimeoutSec = 2
            NoRateLimit = $true
        }
        $response = Invoke-Poe1CnApi @arguments
        Assert-FalseTest $response.Ok "real.connection refused not ok"
        Assert-MatchTest $response.Error "Network error" "real.connection refused error"
        Assert-MatchTest $response.Error "curl exit 7" "real.connection refused exit code"
        Assert-MatchTest $response.Error "Failed to connect|Could not connect" "real.connection refused detail"
        Assert-NotMatchTest $response.Error "no detail" "real.connection refused never says no detail"

        $oldPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = "Stop"
            $responseStop = Invoke-Poe1CnApi @arguments
            Assert-FalseTest $responseStop.Ok "real.connection refused under Stop not ok"
            Assert-MatchTest $responseStop.Error "curl exit 7" "real.connection refused under Stop keeps detail"
        } catch {
            Write-FailTest "real.connection refused under Stop does not throw" $_.Exception.Message
        } finally {
            $ErrorActionPreference = $oldPreference
        }
    }

    Invoke-TestSection "api-real-ratelimit-headers" {
        Reset-ApiState
        $script:Poe1CnApiState.Transport = $null
        $response = Invoke-RealApi -Path "/ratelimit-headers" -NoRateLimit
        Assert-TrueTest $response.Ok "real.ratelimit headers ok"
        Assert-EqualTest "backend-character-request-limit" $response.Headers["ratelimit"].Policy "real.ratelimit policy parsed from headers"
        Assert-EqualTest 10 $response.Headers["ratelimit"].Account[0].Max "real.ratelimit account max parsed"
        Assert-EqualTest 2 $response.Headers["ratelimit"].AccountState.Count "real.ratelimit account state parsed"
    }
} else {
    Write-SkipTest "api-real-*" "local fake server could not start"
}

Stop-FakeServer

# ---------------------------------------------------------------------------
# 6. Store.ps1: raw files / manifest / normalisation on real fixtures
# ---------------------------------------------------------------------------
$script:SnapA = $null
$script:SnapB = $null
$script:ExpectedCounts = $null
$script:HistA = $null

Invoke-TestSection "store-raw-manifest" {
    $snapshot = New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "20261101-000000"
    Assert-TrueTest ([IO.Directory]::Exists($snapshot.Dir)) "store.snapshot dir created"
    Assert-TrueTest ([IO.Directory]::Exists($snapshot.RawDir)) "store.snapshot raw dir created"
    Assert-TrueTest ([IO.Directory]::Exists($snapshot.NormalizedDir)) "store.snapshot normalized dir created"
    $content = (-join @([char]0x86DB, [char]0x4E1D)) + " raw content line`r`nsecond line"
    $bomChar = [string][char]0xFEFF
    $saved = Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Name "characters" -Content ($bomChar + $content)
    Assert-EqualTest "raw/characters.json" $saved.RelativePath "store.raw relative path"
    Assert-TrueTest ([IO.File]::Exists($saved.Path)) "store.raw file exists"
    Assert-EqualTest ([IO.File]::ReadAllText($saved.Path, [Text.Encoding]::UTF8)) $content "store.raw content round-trip (BOM stripped)"
    Assert-EqualTest ([System.Text.Encoding]::UTF8.GetByteCount($content)) $saved.Bytes "store.raw bytes match"
    $fileBytes = [IO.File]::ReadAllBytes($saved.Path)
    $hasBom = ($fileBytes.Length -ge 3 -and $fileBytes[0] -eq 0xEF -and $fileBytes[1] -eq 0xBB -and $fileBytes[2] -eq 0xBF)
    Assert-FalseTest $hasBom "store.raw written without BOM"
    Assert-EqualTest (Get-Poe1CnSha256File -Path $saved.Path) $saved.Sha256 "store.raw sha256 matches file"
    Assert-EqualTest (Get-Poe1CnSha256File -Path $saved.Path) (Get-Poe1CnSha256 -Text $content) "store.raw sha256 matches content utf8"
    $savedTab = Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Name "stash_tab_3" -Content "{}"
    Assert-EqualTest "raw/stash_tab_3.json" $savedTab.RelativePath "store.raw stash_tab_3 name"
    $manifest = @{ schema = 2; snapshotId = "20261101-000000"; startedAt = "2026-11-01T00:00:00+08:00"; finishedAt = "2026-11-01T00:00:30+08:00"; ok = $true; counts = @{ characters = 1 }; errors = @() }
    $manifestPath = Write-Poe1CnManifest -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Manifest $manifest
    Assert-TrueTest ([IO.File]::Exists($manifestPath)) "store.manifest file exists"
    $manifestBack = Read-Poe1CnJson -Path $manifestPath
    Assert-EqualTest 2 $manifestBack.schema "store.manifest schema"
    Assert-EqualTest "20261101-000000" $manifestBack.snapshotId "store.manifest snapshotId"
    Assert-TrueTest $manifestBack.ok "store.manifest ok"
    try {
        [void](New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "20261101-000000")
        Write-FailTest "store.snapshot exists protection" "expected a throw"
    } catch {
        Assert-MatchTest $_.Exception.Message "SNAPSHOT_EXISTS" "store.snapshot exists protection"
    }
    $recreated = New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "20261101-000000" -Force
    Assert-TrueTest ([IO.Directory]::Exists($recreated.Dir)) "store.snapshot -Force recreates"
    try {
        [void](New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "bad id/slash")
        Write-FailTest "store.snapshot id validation" "expected a throw"
    } catch {
        Assert-MatchTest $_.Exception.Message "INVALID_ARGUMENT" "store.snapshot id validation"
    }
}

Invoke-TestSection "store-normalize-fixture" {
    $script:ExpectedCounts = Get-FixtureExpectedCounts -RawDir $script:FixtureRaw
    $script:SnapA = New-SnapshotFromFixture -SnapshotId "20261202-112500"
    $summary = ConvertTo-Poe1CnNormalized -Root $script:RunRoot -SnapshotDir $script:SnapA.Dir -AccountName $script:AccountName -CharacterName $script:CharacterName -League $script:LeagueName -Realm "pc"
    Assert-TrueTest ($null -ne $summary) "store.normalize returns summary"
    Assert-EqualTest $script:ExpectedCounts.characters $summary.counts.characters "store.counts.characters"
    Assert-EqualTest $script:ExpectedCounts.equipment $summary.counts.equipment "store.counts.equipment"
    Assert-EqualTest $script:ExpectedCounts.inventory $summary.counts.inventory "store.counts.inventory"
    Assert-EqualTest $script:ExpectedCounts.treeJewels $summary.counts.treeJewels "store.counts.treeJewels"
    Assert-EqualTest $script:ExpectedCounts.stashTabs $summary.counts.stashTabs "store.counts.stashTabs = numTabs"
    Assert-EqualTest $script:ExpectedCounts.stashTabMetadata $summary.counts.stashTabMetadata "store.counts.stashTabMetadata"
    Assert-EqualTest $script:ExpectedCounts.stashTabFiles $summary.counts.stashTabFiles "store.counts.stashTabFiles"
    Assert-EqualTest $script:ExpectedCounts.stashItems $summary.counts.stashItems "store.counts.stashItems"
    Assert-EqualTest $script:ExpectedCounts.totalItems $summary.counts.totalItems "store.counts.totalItems"
    Assert-EqualTest $script:ExpectedCounts.passiveNodes $summary.counts.passiveNodes "store.counts.passiveNodes"
    Assert-EqualTest $script:AccountName $summary.accountName "store.summary accountName"
    Assert-EqualTest $script:CharacterName $summary.character.name "store.summary character name"
    Assert-EqualTest $script:LeagueName $summary.character.league "store.summary character league"
    Assert-TrueTest ($null -ne $summary.character.level) "store.summary character level"
    Assert-TrueTest ($null -ne $summary.inventory) "store.summary inventory object"
    Assert-EqualTest $script:ExpectedCounts.stashTabs @($summary.stashTabs).Count "store.summary stashTabs array covers numTabs"
    Assert-TrueTest (@($summary.warnings).Count -gt 0) "store.summary warnings recorded"
    Assert-EqualTest (@($summary.equipment).Count) $script:ExpectedCounts.equipment "store.summary equipment array"
    Assert-EqualTest $script:ExpectedCounts.passiveNodes $summary.passives.nodeCount "store.summary passive nodeCount"
    Assert-EqualTest $script:ExpectedCounts.passiveNodes @($summary.passives.hashes).Count "store.summary passive hashes"
    $items = Get-NormalizedItems -SnapshotDir $script:SnapA.Dir
    Assert-EqualTest $script:ExpectedCounts.totalItems $items.Count "store.normalized items total"
    $kinds = @{}
    foreach ($item in $items) {
        $kind = [string]$item.locationKind
        if (-not $kinds.ContainsKey($kind)) { $kinds[$kind] = 0 }
        $kinds[$kind] = $kinds[$kind] + 1
    }
    Assert-EqualTest $script:ExpectedCounts.equipment $kinds["equipment"] "store.normalized equipment kind count"
    Assert-EqualTest $script:ExpectedCounts.inventory $kinds["inventory"] "store.normalized inventory kind count"
    Assert-EqualTest $script:ExpectedCounts.stashItems $kinds["stash"] "store.normalized stash kind count"
    Assert-EqualTest $script:ExpectedCounts.treeJewels $kinds["tree"] "store.normalized tree kind count"
    $itemKeysOk = $true
    foreach ($item in $items) {
        $key = [string]$item.itemKey
        if ($key -notmatch '^[0-9a-f]{40}$' -and $key -notmatch '^[0-9a-f]{64}$') { $itemKeysOk = $false; break }
    }
    Assert-TrueTest $itemKeysOk "store.normalized itemKey is sha1 or instance id"
    $normalizedPath = Join-Path $script:SnapA.Dir "normalized\items.json"
    $summaryPath = Join-Path $script:SnapA.Dir "normalized\summary.json"
    Assert-TrueTest ([IO.File]::Exists($normalizedPath)) "store.normalized items.json written"
    Assert-TrueTest ([IO.File]::Exists($summaryPath)) "store.normalized summary.json written"
    $normalizedBytes = [IO.File]::ReadAllBytes($normalizedPath)
    Assert-FalseTest ($normalizedBytes.Length -ge 3 -and $normalizedBytes[0] -eq 0xEF -and $normalizedBytes[1] -eq 0xBB -and $normalizedBytes[2] -eq 0xBF) "store.normalized items.json no BOM"
    Assert-TrueTest ($normalizedBytes.Length -gt 1000) "store.normalized items.json has content"
}

if ($script:HasSharedFixture -and $null -ne $script:SnapA) {
    Invoke-TestSection "store-normalize-real-details" {
        $summary = Read-Poe1CnJson -Path (Join-Path $script:SnapA.Dir "normalized\summary.json")
        $items = Get-NormalizedItems -SnapshotDir $script:SnapA.Dir
        $equipment = @($items | Where-Object { $_.locationKind -eq "equipment" })
        $armour = @($equipment | Where-Object { $_.slot -eq "BodyArmour" })
        Assert-EqualTest 1 $armour.Count "store.detail body armour present"
        if ($armour.Count -eq 1) {
            $armourItem = $armour[0]
            Assert-EqualTest $script:ArmourTypeLine $armourItem.typeLine "store.detail armour typeLine"
            Assert-EqualTest "unique" $armourItem.rarity "store.detail armour rarity lowercase"
            Assert-EqualTest 3 $armourItem.frameType "store.detail armour frameType"
            Assert-EqualTest 84 $armourItem.ilvl "store.detail armour ilvl"
            Assert-TrueTest $armourItem.mutated "store.detail mutated flag"
            Assert-EqualTest "W-B-W-W-G-W" $armourItem.sockets "store.detail sockets text"
            Assert-EqualTest 6 $armourItem.links "store.detail links = largest group"
            Assert-EqualTest 1 @($armourItem.socketGroups).Count "store.detail socketGroups count"
            Assert-EqualTest 6 $armourItem.socketGroups[0].size "store.detail socketGroups size"
            Assert-EqualTest 6 @($armourItem.gems).Count "store.detail gems count"
            $gem0 = @($armourItem.gems)[0]
            Assert-TrueTest $gem0.support "store.detail gem support flag"
            Assert-EqualTest 20 $gem0.level "store.detail gem level parsed"
            Assert-EqualTest 8 $gem0.quality "store.detail gem quality parsed"
            Assert-EqualTest 0 $gem0.socket "store.detail gem socket index"
            Assert-EqualTest "D" $gem0.colour "store.detail gem colour"
            $gemLevels = @($armourItem.gems | ForEach-Object { $_.level })
            $gemQualities = @($armourItem.gems | ForEach-Object { $_.quality })
            Assert-TrueTest ($gemLevels -contains 20) "store.detail gems contain level 20"
            Assert-TrueTest ($gemLevels -contains 21) "store.detail gems contain level 21"
            Assert-TrueTest ($gemQualities -contains 8) "store.detail gems contain quality 8"
            Assert-TrueTest ($gemQualities -contains 16) "store.detail gems contain quality 16"
            Assert-TrueTest ($gemQualities -contains 20) "store.detail gems contain quality 20"
            $gemNamesOk = $true
            $gemModsOk = $true
            foreach ($gemEntry in @($armourItem.gems)) {
                if ([string]::IsNullOrEmpty([string]$gemEntry.name)) { $gemNamesOk = $false }
                if ([string]$gemEntry.name -ne [string]$gemEntry.typeLine) { $gemNamesOk = $false }
                if (@($gemEntry.modsText).Count -eq 0) { $gemModsOk = $false }
            }
            Assert-TrueTest $gemNamesOk "store.detail gem name falls back to typeLine"
            Assert-TrueTest $gemModsOk "store.detail gem modsText lines"
            Assert-EqualTest 5 @($armourItem.explicitMods).Count "store.detail explicit mods count"
            Assert-TrueTest ((@($armourItem.modsText) -join "`n").IndexOf($script:ModWisdom, [StringComparison]::Ordinal) -ge 0) "store.detail modsText contains explicit mod"
            Assert-EqualTest 2 @($armourItem.properties).Count "store.detail properties count"
            Assert-EqualTest $script:PropQuality $armourItem.properties[0].name "store.detail property name"
            Assert-EqualTest "+20%" $armourItem.properties[0].value "store.detail property value flattened"
            Assert-EqualTest "418" $armourItem.properties[1].value "store.detail property numeric value"
            Assert-EqualTest 3 @($armourItem.requirements).Count "store.detail requirements count"
            Assert-EqualTest "72" $armourItem.requirements[0].value "store.detail requirement value"
            Assert-EqualTest 0 $armourItem.rawIndex "store.detail rawIndex"
            Assert-EqualTest "raw/items.json" $armourItem.rawPath "store.detail rawPath"
            $flavour = @($armourItem.flavourText)
            Assert-EqualTest 2 $flavour.Count "store.detail flavourText lines"
            Assert-FalseTest ($flavour[0].EndsWith("`r")) "store.detail flavourText CR stripped"
        }
        $boots = @($equipment | Where-Object { $_.slot -eq "Boots" })
        Assert-EqualTest 1 $boots.Count "store.detail boots present"
        if ($boots.Count -eq 1) {
            Assert-EqualTest 1 @($boots[0].craftedMods).Count "store.detail crafted mods extracted"
            Assert-TrueTest ((@($boots[0].craftedMods) -join "").IndexOf("+33%", [StringComparison]::Ordinal) -ge 0) "store.detail crafted mod text"
            Assert-EqualTest 6 @($boots[0].explicitMods).Count "store.detail crafted mod removed from explicit"
        }
        $flasks = @($equipment | Where-Object { $_.slot -eq "Flask" })
        Assert-EqualTest 5 $flasks.Count "store.detail flasks mapped to Flask slot"
        $inventoryItems = @($items | Where-Object { $_.locationKind -eq "inventory" })
        Assert-EqualTest 3 $inventoryItems.Count "store.detail inventory items"
        $mainInventory = @($inventoryItems | Where-Object { $_.inventoryId -eq "MainInventory" })
        Assert-EqualTest 3 $mainInventory.Count "store.detail MainInventory id preserved"
        $stacked = @($mainInventory | Where-Object { $_.stackSize -eq 24 })
        Assert-EqualTest 1 $stacked.Count "store.detail stackSize parsed"
        Assert-EqualTest "currency" $stacked[0].rarity "store.detail currency rarity"
        $treeItems = @($items | Where-Object { $_.locationKind -eq "tree" })
        Assert-EqualTest $script:ExpectedCounts.treeJewels $treeItems.Count "store.detail tree jewels count"
        Assert-EqualTest "PassiveJewels" $treeItems[0].inventoryId "store.detail tree jewel inventoryId"
        Assert-EqualTest $null $treeItems[0].slot "store.detail tree jewel slot null"
        Assert-EqualTest "raw/passives.json" $treeItems[0].rawPath "store.detail tree jewel rawPath"
        $tab1 = @($items | Where-Object { $_.locationKind -eq "stash" -and $_.tabIndex -eq 1 })
        Assert-EqualTest 22 $tab1.Count "store.detail stash tab 1 item count"
        Assert-EqualTest $script:TabCurrency2 $tab1[0].tabName "store.detail stash tab 1 name"
        Assert-EqualTest "raw/stash_tab_1.json" $tab1[0].rawPath "store.detail stash tab 1 rawPath"
        $tab16 = @($items | Where-Object { $_.locationKind -eq "stash" -and $_.tabIndex -eq 16 })
        Assert-EqualTest 284 $tab16.Count "store.detail stash tab 16 item count"
        Assert-EqualTest $script:TabGem $tab16[0].tabName "store.detail stash tab 16 name"
        Assert-EqualTest "gem" $tab16[0].rarity "store.detail stash gem rarity"
        $tabSummary = @($summary.stashTabs | Where-Object { $_.index -eq 16 })
        Assert-EqualTest "638000" $tabSummary[0].colour "store.detail tab colour hex"
        Assert-EqualTest 284 $tabSummary[0].itemCount "store.detail tab itemCount"
        Assert-TrueTest $tabSummary[0].hasRawFile "store.detail tab hasRawFile true"
        $missingMetadata = @($summary.stashTabs | Where-Object { $_.index -eq 17 })
        Assert-EqualTest $null $missingMetadata[0].name "store.detail missing metadata name null"
        Assert-FalseTest $missingMetadata[0].hasRawFile "store.detail missing raw hasRawFile false"
        Assert-EqualTest 0 $missingMetadata[0].itemCount "store.detail missing raw itemCount 0"
        Assert-ContainsTest $summary.warnings "stash tab metadata missing for index 17" "store.detail warning metadata missing"
        Assert-ContainsTest $summary.warnings "stash raw file missing for index 2" "store.detail warning raw missing"
        $flaskWarning = @($summary.warnings | Where-Object { $_ -match "metadata count" })
        Assert-TrueTest ($flaskWarning.Count -ge 1) "store.detail warning metadata count"
    }

    Invoke-TestSection "store-itemkey-rules" {
        $base = @{
            inventoryId = "Helm"; frameType = 2; frameTypeId = "Rare"; ilvl = 84
            typeLine = "Test Type"; baseType = "Test Type"; name = "Test Name"
            explicitMods = @("+10 life", "+20 fire resistance")
            x = 0; y = 0
        }
        $item1 = ConvertTo-Poe1CnNormalizedItem -RawItem $base -LocationKind "equipment" -Slot "Helm" -RawPath "raw/items.json" -RawIndex 0
        $moved = Copy-Poe1CnHashtable -Source $base
        $moved["x"] = 7
        $moved["y"] = 3
        $moved["inventoryId"] = "Stash"
        $item2 = ConvertTo-Poe1CnNormalizedItem -RawItem $moved -LocationKind "stash" -TabIndex 4 -TabName "T" -RawPath "raw/stash_tab_4.json" -RawIndex 0
        Assert-EqualTest $item1.itemKey $item2.itemKey "store.itemKey ignores position/inventory"
        $changed = Copy-Poe1CnHashtable -Source $base
        $changed["ilvl"] = 85
        $item3 = ConvertTo-Poe1CnNormalizedItem -RawItem $changed -LocationKind "equipment" -Slot "Helm" -RawPath "raw/items.json" -RawIndex 0
        Assert-FalseTest ($item3.itemKey -eq $item1.itemKey) "store.itemKey changes with ilvl"
        $withFlags = Copy-Poe1CnHashtable -Source $base
        $withFlags["explicitMods"] = @(@{ description = "+10 life" }, @{ description = "+30 life"; flags = @{ crafted = $true } })
        $item4 = ConvertTo-Poe1CnNormalizedItem -RawItem $withFlags -LocationKind "equipment" -Slot "Helm" -RawPath "raw/items.json" -RawIndex 0
        Assert-EqualTest 1 @($item4.craftedMods).Count "store.itemKey crafted extraction"
        Assert-EqualTest 1 @($item4.explicitMods).Count "store.itemKey crafted removed from explicit"
        $withId = Copy-Poe1CnHashtable -Source $base
        $withId["id"] = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
        $item5 = ConvertTo-Poe1CnNormalizedItem -RawItem $withId -LocationKind "equipment" -Slot "Helm" -RawPath "raw/items.json" -RawIndex 0
        Assert-EqualTest "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff" $item5.itemKey "store.itemKey prefers instance id"
    }

    Invoke-TestSection "store-normalize-missing-raw" {
        $snapshot = New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "20261202-130000"
        $charactersContent = [IO.File]::ReadAllText((Join-Path $script:FixtureRaw "characters.json"), [Text.Encoding]::UTF8)
        [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshot.Dir -Name "characters" -Content $charactersContent)
        $summary = ConvertTo-Poe1CnNormalized -Root $script:RunRoot -SnapshotDir $snapshot.Dir -AccountName $script:AccountName -CharacterName $script:CharacterName -League $script:LeagueName -Realm "pc"
        Assert-TrueTest ($null -ne $summary) "store.missing raw does not throw"
        Assert-ContainsTest $summary.warnings "raw/items.json missing" "store.missing raw items warning"
        Assert-ContainsTest $summary.warnings "raw/passives.json missing" "store.missing raw passives warning"
        Assert-EqualTest 0 $summary.counts.equipment "store.missing raw counts equipment 0"
        Assert-EqualTest 0 $summary.counts.stashItems "store.missing raw counts stash 0"
        Assert-TrueTest ([IO.File]::Exists((Join-Path $snapshot.Dir "normalized\items.json"))) "store.missing raw still writes items.json"
        Assert-TrueTest ([IO.File]::Exists((Join-Path $snapshot.Dir "normalized\summary.json"))) "store.missing raw still writes summary.json"
        $items = Get-NormalizedItems -SnapshotDir $snapshot.Dir
        Assert-EqualTest 0 @($items).Count "store.missing raw empty items"
        [void](Remove-Item -LiteralPath $snapshot.Dir -Recurse -Force -ErrorAction SilentlyContinue)
    }

    Invoke-TestSection "store-history-first" {
        $script:HistA = Add-Poe1CnHistory -Root $script:RunRoot -SnapshotDir $script:SnapA.Dir
        Assert-TrueTest ($null -ne $script:HistA.CharacterLine) "store.history first character line"
        Assert-EqualTest 0 @($script:HistA.Events).Count "store.history first snapshot has no item events"
        Assert-EqualTest "20261202-112500" $script:HistA.CharacterLine.snapshotId "store.history first snapshotId"
        Assert-EqualTest 94 $script:HistA.CharacterLine.level "store.history first level"
        Assert-EqualTest "Necromancer" $script:HistA.CharacterLine.className "store.history first className"
        Assert-EqualTest $script:ExpectedCounts.stashItems $script:HistA.CharacterLine.stashItemCount "store.history first stashItemCount"
        Assert-EqualTest $script:ExpectedCounts.passiveNodes $script:HistA.CharacterLine.passiveNodeCount "store.history first passiveNodeCount"
        Assert-EqualTest 13 @($script:HistA.CharacterLine.equipmentKeys.Keys).Count "store.history first equipmentKeys unique slots"
        $characterFile = Join-Path $script:RunRoot "data\history\character.jsonl"
        Assert-TrueTest ([IO.File]::Exists($characterFile)) "store.history character.jsonl written"
        Assert-EqualTest 1 @([IO.File]::ReadAllLines($characterFile, [Text.Encoding]::UTF8)).Count "store.history one character line"
        $script:HistA2 = Add-Poe1CnHistory -Root $script:RunRoot -SnapshotDir $script:SnapA.Dir
        Assert-EqualTest 1 @([IO.File]::ReadAllLines($characterFile, [Text.Encoding]::UTF8)).Count "store.history idempotent character append"
        Assert-EqualTest 0 @($script:HistA2.Events).Count "store.history idempotent no events"
    }

    Invoke-TestSection "store-index-latest" {
        [void](Add-Poe1CnIndexEntry -Root $script:RunRoot -Entry @{ snapshotId = "20261202-112500"; startedAt = "2026-12-02T11:20:00+08:00"; finishedAt = "2026-12-02T11:20:40+08:00"; ok = $true; counts = (Get-FixtureExpectedCounts -RawDir $script:FixtureRaw); errors = @() })
        $index = Get-Poe1CnSnapshotIndex -Root $script:RunRoot
        Assert-EqualTest 1 @($index.snapshots).Count "store.index one entry"
        Assert-EqualTest 2 $index.schema "store.index schema"
        $latestPath = Join-Path $script:RunRoot "data\latest.txt"
        Assert-EqualTest "20261202-112500" ([IO.File]::ReadAllText($latestPath, [Text.Encoding]::UTF8)).Trim() "store.latest.txt written"
        $latest = Get-Poe1CnLatestSnapshot -Root $script:RunRoot
        Assert-EqualTest "20261202-112500" $latest.snapshotId "store.latest snapshot"
        $list = Get-Poe1CnSnapshotList -Root $script:RunRoot
        Assert-EqualTest 1 @($list).Count "store.list count"
        Assert-EqualTest (Get-Poe1CnSnapshotDir -Root $script:RunRoot -SnapshotId "latest") (Join-Path $script:RunRoot "data\snapshots\20261202-112500") "store.latest dir resolution"
        try {
            [void](Get-Poe1CnSnapshotDir -Root $script:RunRoot -SnapshotId "20990101-000000")
            Write-FailTest "store.dir missing throws" "expected a throw"
        } catch {
            Assert-MatchTest $_.Exception.Message "SNAPSHOT_NOT_FOUND" "store.dir missing throws"
        }
        $index2 = Add-Poe1CnIndexEntry -Root $script:RunRoot -Entry @{ snapshotId = "20261202-112500"; ok = $true; counts = @{}; errors = @() }
        Assert-EqualTest 1 @($index2.snapshots).Count "store.index replace same id"
    }
}

# ---------------------------------------------------------------------------
# 7. Store.ps1: diff / history events / compare / retention
# ---------------------------------------------------------------------------
Invoke-TestSection "store-diff-and-compare" {
    if (-not $script:HasSharedFixture -or $null -eq $script:SnapA) {
        Write-SkipTest "store-diff-and-compare" "real fixture not available"
        return
    }
    $movedId = $null
    $removedId = $null
    $syntheticId = ("a" * 64)
    $snapshotB = New-Poe1CnSnapshot -Root $script:RunRoot -SnapshotId "20261202-120000"
    foreach ($name in @("characters", "passives", "stash_tabs")) {
        $content = [IO.File]::ReadAllText((Join-Path $script:FixtureRaw ($name + ".json")), [Text.Encoding]::UTF8)
        [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name $name -Content $content)
    }
    $itemsDocument = Read-Poe1CnJson -Path (Join-Path $script:FixtureRaw "items.json")
    $kept = New-Object System.Collections.ArrayList
    foreach ($item in @($itemsDocument.items)) {
        if ([string]$item.inventoryId -eq "BodyArmour") { $removedId = [string]$item.id; continue }
        [void]$kept.Add($item)
    }
    $tab1Document = Read-Poe1CnJson -Path (Join-Path $script:FixtureRaw "stash_tab_1.json")
    $tab1Items = @($tab1Document.items)
    $movedItem = $tab1Items[0]
    $movedId = [string]$movedItem.id
    $movedCopy = ConvertFrom-Poe1CnJsonText -Text (ConvertTo-Poe1CnJsonText -Data $movedItem)
    $movedCopy | Add-Member -NotePropertyName inventoryId -NotePropertyValue "MainInventory" -Force
    $movedCopy | Add-Member -NotePropertyName x -NotePropertyValue 7 -Force
    $movedCopy | Add-Member -NotePropertyName y -NotePropertyValue 3 -Force
    [void]$kept.Add($movedCopy)
    $itemsDocument.items = @($kept)
    [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name "items" -Content (ConvertTo-Poe1CnJsonText -Data $itemsDocument))
    $tab1Kept = New-Object System.Collections.ArrayList
    for ($i = 1; $i -lt $tab1Items.Count; $i++) { [void]$tab1Kept.Add($tab1Items[$i]) }
    $tab1Document.items = @($tab1Kept)
    [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name "stash_tab_1" -Content (ConvertTo-Poe1CnJsonText -Data $tab1Document))
    $tab13Content = [IO.File]::ReadAllText((Join-Path $script:FixtureRaw "stash_tab_13.json"), [Text.Encoding]::UTF8)
    [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name "stash_tab_13" -Content $tab13Content)
    $tab16Document = Read-Poe1CnJson -Path (Join-Path $script:FixtureRaw "stash_tab_16.json")
    $tab16Items = @($tab16Document.items)
    $tab16Kept = New-Object System.Collections.ArrayList
    for ($i = 1; $i -lt $tab16Items.Count; $i++) { [void]$tab16Kept.Add($tab16Items[$i]) }
    $tab16Document.items = @($tab16Kept)
    [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name "stash_tab_16" -Content (ConvertTo-Poe1CnJsonText -Data $tab16Document))
    $tab0Document = Read-Poe1CnJson -Path (Join-Path $script:FixtureRaw "stash_tab_0.json")
    $synthetic = @{ id = $syntheticId; name = ""; typeLine = "SYNTHETIC JEWEL"; baseType = "SYNTHETIC JEWEL"; frameType = 2; frameTypeId = "Rare"; ilvl = 83; identified = $true; inventoryId = "Stash1"; x = 0; y = 0 }
    $tab0Document.items = @(@($tab0Document.items) + @($synthetic))
    [void](Save-Poe1CnRaw -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -Name "stash_tab_0" -Content (ConvertTo-Poe1CnJsonText -Data $tab0Document))

    $summaryB = ConvertTo-Poe1CnNormalized -Root $script:RunRoot -SnapshotDir $snapshotB.Dir -AccountName $script:AccountName -CharacterName $script:CharacterName -League $script:LeagueName -Realm "pc"
    Assert-TrueTest ($null -ne $summaryB) "store.diff snapshot B normalized"
    [void](Add-Poe1CnIndexEntry -Root $script:RunRoot -Entry @{ snapshotId = "20261202-120000"; startedAt = "2026-12-02T12:00:00+08:00"; finishedAt = "2026-12-02T12:00:40+08:00"; ok = $true; counts = $summaryB.counts; errors = @() })
    $historyB = Add-Poe1CnHistory -Root $script:RunRoot -SnapshotDir $snapshotB.Dir
    $events = @($historyB.Events)
    Assert-EqualTest 4 $events.Count "store.diff event count"
    $appeared = @($events | Where-Object { $_.event -eq "appeared" })
    $disappeared = @($events | Where-Object { $_.event -eq "disappeared" })
    $moved = @($events | Where-Object { $_.event -eq "moved" })
    Assert-EqualTest 1 $appeared.Count "store.diff appeared count"
    Assert-EqualTest 2 $disappeared.Count "store.diff disappeared count"
    Assert-EqualTest 1 $moved.Count "store.diff moved count"
    if ($appeared.Count -eq 1) {
        Assert-EqualTest $syntheticId $appeared[0].itemKey "store.diff appeared itemKey"
        Assert-EqualTest "stash" $appeared[0].to.kind "store.diff appeared to stash"
        Assert-EqualTest 0 $appeared[0].to.tabIndex "store.diff appeared tab 0"
        Assert-EqualTest 1 $appeared[0].delta "store.diff appeared delta"
        Assert-EqualTest $null $appeared[0].from "store.diff appeared from null"
    }
    if ($moved.Count -eq 1) {
        Assert-EqualTest $movedId $moved[0].itemKey "store.diff moved itemKey"
        Assert-EqualTest "stash" $moved[0].from.kind "store.diff moved from kind"
        Assert-EqualTest 1 $moved[0].from.tabIndex "store.diff moved from tab 1"
        Assert-EqualTest "inventory" $moved[0].to.kind "store.diff moved to kind"
        Assert-EqualTest "MainInventory" $moved[0].to.inventoryId "store.diff moved to inventory id"
    }
    $removedEvents = @($disappeared | Where-Object { $_.itemKey -eq $removedId })
    Assert-EqualTest 1 $removedEvents.Count "store.diff removed armour event"
    if ($removedEvents.Count -eq 1) {
        Assert-EqualTest "equipment" $removedEvents[0].from.kind "store.diff removed armour from equipment"
        Assert-EqualTest "BodyArmour" $removedEvents[0].from.slot "store.diff removed armour slot"
    }
    $charLines = @([IO.File]::ReadAllLines((Join-Path $script:RunRoot "data\history\character.jsonl"), [Text.Encoding]::UTF8))
    Assert-EqualTest 2 $charLines.Count "store.diff character history lines"
    $itemsLines = @([IO.File]::ReadAllLines((Join-Path $script:RunRoot "data\history\items.jsonl"), [Text.Encoding]::UTF8))
    Assert-EqualTest 4 $itemsLines.Count "store.diff items history lines"
    $historyBAgain = Add-Poe1CnHistory -Root $script:RunRoot -SnapshotDir $snapshotB.Dir
    Assert-EqualTest 4 @([IO.File]::ReadAllLines((Join-Path $script:RunRoot "data\history\items.jsonl"), [Text.Encoding]::UTF8)).Count "store.diff history idempotent"
    Assert-EqualTest 0 @($historyBAgain.Events | Where-Object { $_.event -eq "appeared" -and $_.itemKey -ne $syntheticId }).Count "store.diff reappears stable"

    $compare = Compare-Poe1CnSnapshots -FromDir $script:SnapA.Dir -ToDir $snapshotB.Dir
    Assert-EqualTest 1 @($compare.Equipment).Count "store.compare equipment changes"
    Assert-EqualTest "BodyArmour" $compare.Equipment[0].slot "store.compare equipment slot"
    Assert-EqualTest $null $compare.Equipment[0].to "store.compare equipment removed to null"
    Assert-TrueTest (@($compare.Inventory).Count -ge 1) "store.compare inventory changes"
    $mainChange = @($compare.Inventory | Where-Object { $_.inventoryId -eq "MainInventory" })
    Assert-EqualTest 1 $mainChange.Count "store.compare inventory MainInventory change"
    Assert-EqualTest 1 $mainChange[0].delta "store.compare inventory delta"
    $tab0Change = @($compare.Stash | Where-Object { $_.tabIndex -eq 0 })
    Assert-EqualTest 1 $tab0Change.Count "store.compare stash tab 0 change"
    Assert-EqualTest 1 $tab0Change[0].delta "store.compare stash tab 0 delta"
    Assert-EqualTest 1 @($compare.Added).Count "store.compare added count"
    Assert-EqualTest $syntheticId $compare.Added[0].itemKey "store.compare added itemKey"
    Assert-EqualTest 2 @($compare.Removed).Count "store.compare removed count"
    Assert-EqualTest 1 @($compare.Changed).Count "store.compare changed count"
    Assert-EqualTest $movedId $compare.Changed[0].itemKey "store.compare changed itemKey"
    Assert-EqualTest "stash" $compare.Changed[0].from.kind "store.compare changed from"
    Assert-EqualTest "inventory" $compare.Changed[0].to.kind "store.compare changed to"
}

Invoke-TestSection "store-history-reader" {
    $history = Get-Poe1CnCharacterHistory -Root $script:RunRoot
    if ($script:HasSharedFixture) {
        Assert-EqualTest 2 @($history).Count "store.history reader count"
        Assert-EqualTest "20261202-112500" @($history)[0].snapshotId "store.history reader order"
        $limited = Get-Poe1CnCharacterHistory -Root $script:RunRoot -Limit 1
        Assert-EqualTest 1 @($limited).Count "store.history reader limit"
        Assert-EqualTest "20261202-120000" @($limited)[0].snapshotId "store.history reader limit newest"
    }
    $missing = Get-Poe1CnCharacterHistory -Root (Join-Path $script:RunRoot "no-such-root")
    Assert-EqualTest 0 @($missing).Count "store.history reader missing root -> empty"
}

Invoke-TestSection "store-retention" {
    $retRoot = Join-Path $script:RunRoot ("retention-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    [void][IO.Directory]::CreateDirectory($retRoot)
    $firstId = "20260101-000000"
    $secondId = "20260102-000000"
    $thirdId = "20260103-000000"
    foreach ($pair in @(@{ id = $firstId; ok = $true }, @{ id = $secondId; ok = $true }, @{ id = $thirdId; ok = $true })) {
        $snapshot = New-Poe1CnSnapshot -Root $retRoot -SnapshotId $pair.id
        $summaryPath = Join-Path $snapshot.Dir "normalized\summary.json"
        [void](Write-Poe1CnJson -Path $summaryPath -Data @{ schema = 2; snapshotId = $pair.id; counts = @{ equipment = 0 }; warnings = @() })
        [void](Add-Poe1CnIndexEntry -Root $retRoot -Entry @{ snapshotId = $pair.id; startedAt = "2026-01-01T00:00:00+08:00"; ok = $pair.ok; counts = @{}; errors = @() })
    }
    $latest = Get-Poe1CnLatestSnapshot -Root $retRoot
    Assert-EqualTest $thirdId $latest.snapshotId "store.retention latest before prune"
    $dryRun = Remove-Poe1CnOldSnapshots -Root $retRoot -Keep 2 -DryRun
    Assert-EqualTest 1 @($dryRun).Count "store.retention dry-run count"
    Assert-EqualTest $firstId @($dryRun)[0] "store.retention dry-run id"
    Assert-TrueTest ([IO.Directory]::Exists((Join-Path $retRoot ("data\snapshots\" + $firstId)))) "store.retention dry-run keeps dir"
    Assert-EqualTest 3 @((Get-Poe1CnSnapshotIndex -Root $retRoot).snapshots).Count "store.retention dry-run keeps index"
    $deleted = Remove-Poe1CnOldSnapshots -Root $retRoot -Keep 2
    Assert-EqualTest 1 @($deleted).Count "store.retention deleted count"
    Assert-EqualTest $firstId @($deleted)[0] "store.retention deleted id"
    Assert-FalseTest ([IO.Directory]::Exists((Join-Path $retRoot ("data\snapshots\" + $firstId)))) "store.retention dir removed"
    $indexAfter = Get-Poe1CnSnapshotIndex -Root $retRoot
    Assert-EqualTest 2 @($indexAfter.snapshots).Count "store.retention index pruned"
    Assert-EqualTest $thirdId ((Get-Poe1CnLatestSnapshot -Root $retRoot).snapshotId) "store.retention latest after prune"
    Assert-EqualTest $thirdId ([IO.File]::ReadAllText((Join-Path $retRoot "data\latest.txt"), [Text.Encoding]::UTF8)).Trim() "store.retention latest.txt after prune"
    $listAfter = Get-Poe1CnSnapshotList -Root $retRoot
    Assert-EqualTest $thirdId @($listAfter)[0].snapshotId "store.retention list newest first"
    Assert-EqualTest $secondId @($listAfter)[1].snapshotId "store.retention list order"
    $deletedAll = Remove-Poe1CnOldSnapshots -Root $retRoot -Keep 0
    Assert-EqualTest 2 @($deletedAll).Count "store.retention keep 0 deletes all"
    Assert-EqualTest $null (Get-Poe1CnLatestSnapshot -Root $retRoot) "store.retention no snapshots -> latest null"
    [void](Remove-Item -LiteralPath $retRoot -Recurse -Force -ErrorAction SilentlyContinue)
}

Invoke-TestSection "store-multi-character-latest" {
    $mRoot = Join-Path $script:RunRoot ("multi-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    [void][IO.Directory]::CreateDirectory($mRoot)
    $main = "MainChar"
    $alt = "AltChar"
    $main1 = "20260101-010101"
    $alt1 = "20260102-020202"
    $main2 = "20260103-030303"

    function Add-TestSnapshotWithCharacter([string]$id, [string]$name) {
        $snap = New-Poe1CnSnapshot -Root $mRoot -SnapshotId $id
        [void](Write-Poe1CnJson -Path (Join-Path $snap.Dir "normalized\summary.json") -Data @{
            schema = 2; snapshotId = $id; character = @{ name = $name; league = "S31" }; counts = @{}; warnings = @()
        })
        [void](Write-Poe1CnManifest -Root $mRoot -SnapshotDir $snap.Dir -Manifest @{
            schema = 2; snapshotId = $id; ok = $true; characterName = $name; accountName = "acct"; league = "S31"; counts = @{}; errors = @()
        })
    }

    Add-TestSnapshotWithCharacter -id $main1 -name $main
    [void](Add-Poe1CnIndexEntry -Root $mRoot -Entry @{ snapshotId = $main1; ok = $true; characterName = $main; accountName = "acct"; league = "S31"; counts = @{}; errors = @() } -PrimaryCharacter $main)
    Add-TestSnapshotWithCharacter -id $alt1 -name $alt
    $mid = Add-Poe1CnIndexEntry -Root $mRoot -Entry @{ snapshotId = $alt1; ok = $true; characterName = $alt; accountName = "acct"; league = "S31"; counts = @{}; errors = @() } -PrimaryCharacter $main
    Assert-EqualTest $main1 $mid.latestByCharacter[$main] "store.multi alt fetch keeps main channel"
    Assert-EqualTest $alt1 $mid.latestByCharacter[$alt] "store.multi alt fetch adds alt channel"
    Assert-EqualTest $main1 ([IO.File]::ReadAllText((Join-Path $mRoot "data\latest.txt"), [Text.Encoding]::UTF8)).Trim() "store.multi alt fetch does not move latest.txt"
    Add-TestSnapshotWithCharacter -id $main2 -name $main
    $idx = Add-Poe1CnIndexEntry -Root $mRoot -Entry @{ snapshotId = $main2; ok = $true; characterName = $main; accountName = "acct"; league = "S31"; counts = @{}; errors = @() } -PrimaryCharacter $main

    Assert-EqualTest $main2 $idx.latestByCharacter[$main] "store.multi main channel after main fetch"
    Assert-EqualTest $alt1 $idx.latestByCharacter[$alt] "store.multi alt channel"
    Assert-EqualTest $main2 ([IO.File]::ReadAllText((Join-Path $mRoot "data\latest.txt"), [Text.Encoding]::UTF8)).Trim() "store.multi latest.txt stays on primary"
    Assert-EqualTest $main2 (Get-Poe1CnLatestSnapshot -Root $mRoot).snapshotId "store.multi global latest = primary latest"
    Assert-EqualTest $alt1 (Get-Poe1CnLatestSnapshot -Root $mRoot -CharacterName $alt).snapshotId "store.multi explicit alt latest"
    Assert-EqualTest $main2 (Get-Poe1CnLatestSnapshot -Root $mRoot -CharacterName $main).snapshotId "store.multi explicit main latest"

    # Pruning old snapshots must keep the channel map and the primary pointer.
    $deleted = @(Remove-Poe1CnOldSnapshots -Root $mRoot -Keep 2)
    Assert-EqualTest $main1 @($deleted)[0] "store.multi retention removed oldest"
    $after = Get-Poe1CnSnapshotIndex -Root $mRoot
    Assert-EqualTest 2 @($after.snapshots).Count "store.multi retention entries"
    Assert-EqualTest $main2 $after.latestByCharacter[$main] "store.multi retention keeps primary channel"
    Assert-EqualTest $alt1 $after.latestByCharacter[$alt] "store.multi retention keeps alt channel"
    Assert-EqualTest $main2 ([IO.File]::ReadAllText((Join-Path $mRoot "data\latest.txt"), [Text.Encoding]::UTF8)).Trim() "store.multi retention latest.txt primary"
    [void](Remove-Item -LiteralPath $mRoot -Recurse -Force -ErrorAction SilentlyContinue)
}

Invoke-TestSection "store-history-character-filter" {
    $hRoot = Join-Path $script:RunRoot ("hist-char-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    [void][IO.Directory]::CreateDirectory($hRoot)
    function Add-TestHistorySnapshot([string]$id, [string]$name, [string]$itemKey) {
        $snap = New-Poe1CnSnapshot -Root $hRoot -SnapshotId $id
        [void](Write-Poe1CnJson -Path (Join-Path $snap.Dir "normalized\summary.json") -Data @{
            schema = 2; snapshotId = $id; generatedAt = "2026-01-01T00:00:00+08:00";
            character = @{ name = $name; level = 90; class = "Witch"; league = "S31" };
            counts = @{ inventory = 0; stashItems = 0; passiveNodes = 0 }; equipment = @(); warnings = @()
        })
        [void](Write-Poe1CnJson -Path (Join-Path $snap.Dir "normalized\items.json") -Data @{
            schema = 2; snapshotId = $id; items = @(@{ itemKey = $itemKey; locationKind = "equipment"; slot = "Weapon" })
        })
        [void](Add-Poe1CnIndexEntry -Root $hRoot -Entry @{ snapshotId = $id; ok = $true; characterName = $name; counts = @{}; errors = @() } -PrimaryCharacter "MainChar")
    }
    Add-TestHistorySnapshot -id "20260101-010101" -name "MainChar" -itemKey "main-weapon"
    Add-TestHistorySnapshot -id "20260102-020202" -name "AltChar" -itemKey "alt-weapon"
    Add-TestHistorySnapshot -id "20260103-030303" -name "MainChar" -itemKey "main-weapon"
    $main1 = Add-Poe1CnHistory -Root $hRoot -SnapshotDir (Join-Path $hRoot "data\snapshots\20260101-010101")
    $alt1 = Add-Poe1CnHistory -Root $hRoot -SnapshotDir (Join-Path $hRoot "data\snapshots\20260102-020202")
    $main2 = Add-Poe1CnHistory -Root $hRoot -SnapshotDir (Join-Path $hRoot "data\snapshots\20260103-030303")
    Assert-EqualTest 0 @($main1.Events).Count "store.history main first no events"
    Assert-EqualTest 0 @($alt1.Events).Count "store.history alt first snapshot does not diff against main"
    Assert-EqualTest 0 @($main2.Events).Count "store.history main same items no events"
    $characterLines = @(Get-Content (Join-Path $hRoot "data\history\character.jsonl") -Encoding UTF8 | Where-Object { $_.Trim() })
    Assert-EqualTest 3 $characterLines.Count "store.history character rows for both characters"
    [void](Remove-Item -LiteralPath $hRoot -Recurse -Force -ErrorAction SilentlyContinue)
}

Invoke-TestSection "store-incomplete-snapshot-cleanup" {
    $cleanRoot = Join-Path $script:RunRoot ("cleanup-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
    [void][IO.Directory]::CreateDirectory($cleanRoot)
    $badId = "20260101-111111"
    $bad = New-Poe1CnSnapshot -Root $cleanRoot -SnapshotId $badId
    [void](Write-Poe1CnManifest -Root $cleanRoot -SnapshotDir $bad.Dir -Manifest @{
        schema = 2; snapshotId = $badId; ok = $false; counts = @{}; errors = @("Network error: curl exit 6: Could not resolve host")
    })
    $goodId = "20260102-222222"
    $good = New-Poe1CnSnapshot -Root $cleanRoot -SnapshotId $goodId
    [void](Write-Poe1CnManifest -Root $cleanRoot -SnapshotDir $good.Dir -Manifest @{ schema = 2; snapshotId = $goodId; ok = $true; counts = @{}; errors = @() })
    [void](Write-Poe1CnJson -Path (Join-Path $good.Dir "normalized\items.json") -Data @{ schema = 2; items = @() })
    [void](Write-Poe1CnJson -Path (Join-Path $good.Dir "normalized\summary.json") -Data @{ schema = 2; snapshotId = $goodId; counts = @{}; warnings = @() })

    $dry = @(Remove-Poe1CnIncompleteSnapshots -Root $cleanRoot -DryRun)
    Assert-EqualTest 1 @($dry).Count "store.cleanup dry-run count"
    Assert-EqualTest $badId @($dry)[0] "store.cleanup dry-run id"
    Assert-TrueTest ([IO.Directory]::Exists($bad.Dir)) "store.cleanup dry-run keeps dir"

    $removed = @(Remove-Poe1CnIncompleteSnapshots -Root $cleanRoot)
    Assert-EqualTest 1 @($removed).Count "store.cleanup removed count"
    Assert-EqualTest $badId @($removed)[0] "store.cleanup removed id"
    Assert-FalseTest ([IO.Directory]::Exists($bad.Dir)) "store.cleanup failed dir removed"
    Assert-TrueTest ([IO.Directory]::Exists($good.Dir)) "store.cleanup valid dir kept"

    $recordPath = Join-Path $cleanRoot ("data\failed\" + $badId + ".json")
    Assert-TrueTest ([IO.File]::Exists($recordPath)) "store.cleanup failure record written"
    $record = Read-Poe1CnJson -Path $recordPath
    Assert-EqualTest $true (Get-Poe1CnProp -Object $record -Path "failedFetchRecord") "store.cleanup failure record flag"
    Assert-TrueTest ($null -ne (Get-Poe1CnProp -Object $record -Path "removedAt")) "store.cleanup failure record removedAt"
    Assert-EqualTest "Network error: curl exit 6: Could not resolve host" @(Get-Poe1CnProp -Object $record -Path "errors")[0] "store.cleanup failure record keeps error"

    $emptyId = "20260103-333333"
    $empty = New-Poe1CnSnapshot -Root $cleanRoot -SnapshotId $emptyId
    $removedEmpty = @(Remove-Poe1CnIncompleteSnapshots -Root $cleanRoot)
    Assert-EqualTest 1 @($removedEmpty).Count "store.cleanup empty dir removed count"
    Assert-EqualTest $emptyId @($removedEmpty)[0] "store.cleanup empty dir removed id"
    Assert-FalseTest ([IO.Directory]::Exists($empty.Dir)) "store.cleanup empty dir gone"

    # A partial snapshot with ok=false but real normalized items must be kept
    # (only hard failures without usable data are deleted).
    $partialId = "20260104-444444"
    $partial = New-Poe1CnSnapshot -Root $cleanRoot -SnapshotId $partialId
    [void](Write-Poe1CnManifest -Root $cleanRoot -SnapshotDir $partial.Dir -Manifest @{ schema = 2; snapshotId = $partialId; ok = $false; counts = @{}; errors = @("stash tab 3 failed") })
    [void](Write-Poe1CnJson -Path (Join-Path $partial.Dir "normalized\items.json") -Data @{ schema = 2; items = @(@{ itemKey = "abc"; locationKind = "equipment" }) })
    $removedPartial = @(Remove-Poe1CnIncompleteSnapshots -Root $cleanRoot)
    Assert-EqualTest 0 @($removedPartial).Count "store.cleanup partial ok=false with items kept"
    Assert-TrueTest ([IO.Directory]::Exists($partial.Dir)) "store.cleanup partial dir kept"

    $outside = Join-Path $cleanRoot "outside"
    [void][IO.Directory]::CreateDirectory($outside)
    $guard = Complete-Poe1CnFailedSnapshot -Root $cleanRoot -SnapshotDir $outside -Manifest @{ ok = $false }
    Assert-TrueTest (-not [string]::IsNullOrWhiteSpace([string]$guard.Error)) "store.cleanup refuses outside dir"
    Assert-TrueTest ([IO.Directory]::Exists($outside)) "store.cleanup keeps outside dir"
    [void](Remove-Item -LiteralPath $cleanRoot -Recurse -Force -ErrorAction SilentlyContinue)
}

Invoke-TestSection "api-curl-failure-detail" {
    $unknown = Format-Poe1CnCurlFailure -OutputLines @() -ExitCode $null -Status 0 -Content "" -Caught ""
    Assert-MatchTest $unknown "curl exit unknown" "api.failure unknown exit code named"
    Assert-NotMatchTest $unknown "no detail" "api.failure never says no detail"
    Assert-MatchTest $unknown "check network" "api.failure suggests cause"

    $dns = Format-Poe1CnCurlFailure -OutputLines @("curl: (6) Could not resolve host: poe.game.qq.com") -ExitCode 6 -Status 0 -Content ""
    Assert-MatchTest $dns "curl exit 6" "api.failure keeps exit code"
    Assert-MatchTest $dns "Could not resolve host" "api.failure keeps stderr detail"

    $body = Format-Poe1CnCurlFailure -OutputLines @("000 0.001") -ExitCode 7 -Status 0 -Content '{"error":"boom"}'
    Assert-MatchTest $body "curl exit 7" "api.failure body exit code"
    Assert-MatchTest $body "body: .*boom" "api.failure includes body snippet"

    $trimmed = Format-Poe1CnCurlFailure -OutputLines @() -ExitCode 7 -Status 0 -Content ("x" * 500)
    Assert-TrueTest ($trimmed.Length -lt 320) "api.failure caps body snippet"
}

# ---------------------------------------------------------------------------
# Summary + cleanup
# ---------------------------------------------------------------------------
Stop-FakeServer
if ($env:POE1CN_KEEP_TEST_DATA -ne "1") {
    try { Remove-Item -LiteralPath $script:RunRoot -Recurse -Force -ErrorAction SilentlyContinue } catch { }
} else {
    Write-Host ("Test data kept at: " + $script:RunRoot)
}

Write-Host ""
Write-Host ("RESULT: " + $script:PassCount + " passed, " + $script:FailCount + " failed, " + $script:SkipCount + " skipped")
if ($script:FailCount -gt 0) { exit 1 }
exit 0
