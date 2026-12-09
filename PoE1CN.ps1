# PoE1 CN data pipeline - CLI entry
# Owner: Lead. ASCII only (PS 5.1 safe).
#
# Usage (this machine has only Windows PowerShell 5.1; run via PoE1CN.bat or powershell -File):
#   .\PoE1CN.bat validate
#   .\PoE1CN.bat fetch [-NoStash] [-Snapshot <id>] [-CharacterName <name>]
#   .\PoE1CN.bat watch [-IntervalMinutes 30] [-Runs 0]
#   .\PoE1CN.bat report [-Snapshot latest] [-Open]
#   .\PoE1CN.bat query -Text "<substring>" [-Kind stash] [-Tab <name>] [-Rarity unique] [-Limit 50] [-Regex]
#   .\PoE1CN.bat history [-ItemKey <hex>] [-Text <name>] [-Limit 200]
#   .\PoE1CN.bat list [-Limit 20]
#   .\PoE1CN.bat diff [-From <id>] [-To latest]
#   .\PoE1CN.bat show [-Snapshot latest]
#   .\PoE1CN.bat clean [-Keep 30] [-DryRun]
#   .\PoE1CN.bat pob [-Snapshot latest] [-Format xml] [-CharacterName <name>]
#   .\PoE1CN.bat import -Path "<bundle.json>"

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Verb = "help",
    [Parameter(Position = 1)][string]$Arg1 = "",
    [string]$ConfigPath = "",
    [string]$Snapshot = "latest",
    [string]$From = "",
    [string]$To = "latest",
    [string]$Text = "",
    [string]$ItemKey = "",
    [string]$Kind = "",
    [string]$Tab = "",
    [string]$Rarity = "",
    [int]$MinIlvl = -1,
    [int]$MaxIlvl = -1,
    [int]$Limit = 100,
    [int]$Keep = -1,
    [int]$IntervalMinutes = 30,
    [int]$Runs = 0,
    [switch]$Open,
    [switch]$NoStash,
    [switch]$DryRun,
    [switch]$Regex,
    [switch]$UpdateAll,
    [switch]$RebuildDb,
    [switch]$ExportCsv,
    [switch]$Force,
    [switch]$Offline,
    [string]$Path = "",
    [string]$Format = "xml",
    [string]$CharacterName = ""
)

$ErrorActionPreference = "Stop"
$script:Root = $PSScriptRoot

function Write-CnError {
    param([string]$Message)
    Write-Host ("[ERROR] " + $Message) -ForegroundColor Red
}

function Write-CnInfo {
    param([string]$Message)
    Write-Host $Message
}

function Get-CnConfig {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { $Path = Join-Path $script:Root "config.json" }
    if (-not [IO.File]::Exists($Path)) { throw ("Config file not found: " + $Path) }
    $cfg = Read-Poe1CnJson -Path $Path
    if ($cfg -eq $null) { throw ("Config file is not valid JSON: " + $Path) }
    # accountName is deliberately NOT required: it is not an input, it is a fact the
    # API hands back for the cookie in session.txt (/api/profile). An entry here only
    # overrides that resolution for the multi-account case. Requiring it forced every
    # install to seed a placeholder that the first get-characters then rejected (403).
    foreach ($req in @("baseUrl", "sessionFile")) {
        if (-not (Test-Poe1CnProp -Object $cfg -Name $req) -or [string]::IsNullOrEmpty([string](Get-Poe1CnProp -Object $cfg -Path $req))) {
            throw ("Config missing required key: " + $req)
        }
    }
    return $cfg
}

function Get-CnSession {
    param($Config)
    $sessionPath = Join-Path $script:Root ([string]$Config.sessionFile)
    if (-not [IO.File]::Exists($sessionPath)) {
        throw ("Session file not found: " + $sessionPath + ". Paste the full Cookie header line (POESESSID=...; POETOKEN=...) into it.")
    }
    $txt = [IO.File]::ReadAllText($sessionPath, [Text.Encoding]::UTF8)
    $txt = $txt.Trim().TrimStart([char]0xFEFF).Trim()
    if ($txt.Length -eq 0) { throw ("Session file is empty: " + $sessionPath) }
    return $txt
}

function Write-CnSessionStatus {
    if (-not (Get-Command Get-Poe1CnSessionInfo -ErrorAction SilentlyContinue)) { return }
    $si = Get-Poe1CnSessionInfo -Root $script:Root
    Write-CnInfo ("session: POESESSID present=" + [string]$si.HasPoesessid + ", POETOKEN present=" + [string]$si.HasPoetoken + " (optional)")
    if (-not $si.HasPoesessid) {
        Write-CnInfo "  warning: no POESESSID found in session.txt. Only POESESSID is required - copy it from the browser."
    }
}

function Get-CnExtraHeaders {
    param($Config)
    $extra = @{}
    $src = Get-Poe1CnProp -Object $Config -Path "extraHeaders"
    if ($src -ne $null) {
        if ($src -is [System.Collections.IDictionary]) {
            foreach ($k in $src.Keys) { $extra[[string]$k] = [string]$src[$k] }
        } else {
            foreach ($p in $src.PSObject.Properties) { $extra[[string]$p.Name] = [string]$p.Value }
        }
    }
    return $extra
}

function New-CnApiSplat {
    param($Config, [string]$SessionId)
    $splat = @{
        BaseUrl        = [string]$Config.baseUrl
        SessionId      = $SessionId
        Root           = $script:Root
        Realm          = [string](Get-Poe1CnProp -Object $Config -Path "realm")
        RequestDelayMs = [int](Get-Poe1CnProp -Object $Config -Path "requestDelayMs")
        MaxRetries     = [int](Get-Poe1CnProp -Object $Config -Path "maxRetries")
        TimeoutSec     = [int](Get-Poe1CnProp -Object $Config -Path "timeoutSec")
        UserAgent      = [string](Get-Poe1CnProp -Object $Config -Path "userAgent")
        ExtraHeaders   = (Get-CnExtraHeaders -Config $Config)
    }
    if ([string]::IsNullOrEmpty([string]$splat.Realm)) { $splat.Realm = "pc" }
    if ($splat.RequestDelayMs -le 0) { $splat.RequestDelayMs = 800 }
    if ($splat.MaxRetries -le 0) { $splat.MaxRetries = 3 }
    if ($splat.TimeoutSec -le 0) { $splat.TimeoutSec = 40 }
    return $splat
}

function Save-CnApiRaw {
    param(
        [Parameter(Mandatory = $true)]$Requests,
        [Parameter(Mandatory = $true)]$ApiResult,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$SnapshotDir
    )
    $content = [string]$ApiResult.Content
    if ($content.Length -eq 0) { throw ("Empty response body for " + $Name) }
    $saved = Save-Poe1CnRaw -Root $script:Root -SnapshotDir $SnapshotDir -Name $Name -Content $content
    $bytes = [Text.Encoding]::UTF8.GetByteCount($content)
    $sha = Get-Poe1CnSha256 -Text $content
    $entry = [pscustomobject]@{
        name    = $Name
        url     = [string]$ApiResult.Url
        status  = [int]$ApiResult.Status
        bytes   = $bytes
        ms      = [int]$ApiResult.Ms
        sha256  = $sha
        savedAs = [string]$saved.RelativePath
    }
    [void]$Requests.Add($entry)
    return $saved
}

function Get-CnFriendlyError {
    param([string]$Message)
    if ($Message -match "401") {
        return ("Unauthorized (401). POESESSID/POETOKEN is invalid or expired. " +
            "Log in at https://poe.game.qq.com in the browser, copy the new full Cookie line " +
            "(POESESSID=...; POETOKEN=...) and overwrite session.txt.")
    }
    if ($Message -match "403") {
        return ("Forbidden (403). The session is valid but the request was rejected. Check config " +
            "accountName (canonical form: name#1234) and realm.")
    }
    if ($Message -match "429") {
        return ("Rate limited (429). Wait a minute and retry, or increase config.requestDelayMs.")
    }
    return $Message
}

function Write-CnSummary {
    param($Summary, [string]$Label = "")
    if ($Summary -eq $null) { return }
    if ($Label -ne "") { Write-CnInfo $Label }
    $ch = Get-Poe1CnProp -Object $Summary -Path "character"
    $counts = Get-Poe1CnProp -Object $Summary -Path "counts"
    $inv = Get-Poe1CnProp -Object $Summary -Path "inventory"
    if ($ch -ne $null) {
        Write-CnInfo ("  character : {0}  Lv{1}  {2}  [{3}]" -f (Get-Poe1CnProp -Object $ch -Path "name"),
            (Get-Poe1CnProp -Object $ch -Path "level"), (Get-Poe1CnProp -Object $ch -Path "class"),
            (Get-Poe1CnProp -Object $ch -Path "league"))
    }
    if ($inv -ne $null) {
        Write-CnInfo ("  gold      : {0}" -f (Get-Poe1CnProp -Object $inv -Path "gold"))
    }
    if ($counts -ne $null) {
        Write-CnInfo ("  equipment : {0}   inventory: {1}   tree jewels: {2}   passive nodes: {3}" -f
            (Get-Poe1CnProp -Object $counts -Path "equipment"), (Get-Poe1CnProp -Object $counts -Path "inventory"),
            (Get-Poe1CnProp -Object $counts -Path "treeJewels"), (Get-Poe1CnProp -Object $counts -Path "passiveNodes"))
        Write-CnInfo ("  stash     : {0} tabs ({1} named) / {2} files / {3} items" -f
            (Get-Poe1CnProp -Object $counts -Path "stashTabs"), (Get-Poe1CnProp -Object $counts -Path "stashTabMetadata"),
            (Get-Poe1CnProp -Object $counts -Path "stashTabFiles"), (Get-Poe1CnProp -Object $counts -Path "stashItems"))
    }
    $warnings = Get-Poe1CnProp -Object $Summary -Path "warnings"
    if ($warnings -ne $null) {
        foreach ($w in @($warnings)) { Write-CnInfo ("  warning   : " + [string]$w) }
    }
}

function New-CnEmptySnapshotState {
    return @{
        Counts  = [ordered]@{ characters = 0; equipment = 0; inventory = 0; treeJewels = 0; stashTabs = 0; stashTabMetadata = 0; stashTabFiles = 0; stashItems = 0; passiveNodes = 0 }
        Errors  = (New-Object System.Collections.ArrayList)
        Request = (New-Object System.Collections.ArrayList)
    }
}

function Invoke-CnFetch {
    param(
        $Config,
        [string]$SessionId,
        [string]$SnapshotId,
        [switch]$NoStash,
        [AllowEmptyString()][string]$CharacterName = ""
    )
    $startedAt = Get-Poe1CnNowIso
    $state = New-CnEmptySnapshotState
    $stale = @(Remove-Poe1CnIncompleteSnapshots -Root $script:Root)
    if ($stale.Count -gt 0) {
        Write-CnInfo ("Cleaned " + $stale.Count + " incomplete snapshot(s) before fetch: " + ($stale -join ", "))
    }
    $snap = New-Poe1CnSnapshot -Root $script:Root -SnapshotId $SnapshotId
    Write-CnInfo ("Snapshot: " + $snap.Id)
    Write-Poe1CnLog -Root $script:Root -Message ("fetch start snapshot=" + $snap.Id)

    $api = New-CnApiSplat -Config $Config -SessionId $SessionId
    $accountName = [string]$Config.accountName
    $wantName = [string](Get-Poe1CnProp -Object $Config -Path "characterName")
    if (-not [string]::IsNullOrWhiteSpace($CharacterName)) { $wantName = $CharacterName }
    $wantLeague = [string](Get-Poe1CnProp -Object $Config -Path "league")

    $charName = $wantName
    $league = $wantLeague
    $summary = $null
    try {
        # 1) characters
        Write-CnInfo "[1/5] get-characters"
        $res = Get-Poe1CnCharacters @api -AccountName $accountName
        if (-not $res.Ok) { throw (Get-CnFriendlyError -Message ([string]$res.Error)) }
        [void](Save-CnApiRaw -Requests $state.Request -ApiResult $res -Name "characters" -SnapshotDir $snap.Dir)
        $chars = @($res.Json)
        $state.Counts.characters = $chars.Count
        $target = $null
        foreach ($c in $chars) {
            if ([string](Get-Poe1CnProp -Object $c -Path "name") -eq $wantName) { $target = $c; break }
        }
        if ($target -eq $null -and $chars.Count -eq 1) { $target = $chars[0] }
        if ($target -eq $null) {
            $list = @($chars | ForEach-Object { [string](Get-Poe1CnProp -Object $_ -Path "name") })
            throw ("Character '" + $wantName + "' not found. Available: " + ($list -join ", "))
        }
        $charName = [string](Get-Poe1CnProp -Object $target -Path "name")
        $charLeague = [string](Get-Poe1CnProp -Object $target -Path "league")
        if (-not [string]::IsNullOrEmpty($charLeague)) { $league = $charLeague }
        if ($league -ne $wantLeague) {
            Write-CnInfo ("  note: league from API is '" + $league + "' (config says '" + $wantLeague + "')")
        }
        Write-CnInfo ("  character: " + $charName + " Lv" + [string](Get-Poe1CnProp -Object $target -Path "level") +
            " " + [string](Get-Poe1CnProp -Object $target -Path "class") + " [" + $league + "]")

        # 2) items
        Write-CnInfo "[2/5] get-items"
        $res = Get-Poe1CnItems @api -AccountName $accountName -CharacterName $charName
        if (-not $res.Ok) { throw (Get-CnFriendlyError -Message ([string]$res.Error)) }
        [void](Save-CnApiRaw -Requests $state.Request -ApiResult $res -Name "items" -SnapshotDir $snap.Dir)
        $itemsContainer = $res.Json
        $allItems = @(Get-Poe1CnProp -Object $itemsContainer -Path "items")
        $equipCount = 0
        $bagCount = 0
        foreach ($it in $allItems) {
            $invId = [string](Get-Poe1CnProp -Object $it -Path "inventoryId")
            if ($invId -eq "MainInventory") { $bagCount++ } else { $equipCount++ }
        }
        $state.Counts.equipment = $equipCount
        $state.Counts.inventory = $bagCount
        Write-CnInfo ("  items: " + $allItems.Count + " (equipment " + $equipCount + ", inventory " + $bagCount + ")")

        # 3) passives
        Write-CnInfo "[3/5] get-passive-skills"
        $res = Get-Poe1CnPassives @api -AccountName $accountName -CharacterName $charName
        if (-not $res.Ok) { throw (Get-CnFriendlyError -Message ([string]$res.Error)) }
        [void](Save-CnApiRaw -Requests $state.Request -ApiResult $res -Name "passives" -SnapshotDir $snap.Dir)
        $hashes = @(Get-Poe1CnProp -Object $res.Json -Path "hashes")
        $treeJewels = @(Get-Poe1CnProp -Object $res.Json -Path "items")
        $state.Counts.passiveNodes = $hashes.Count
        $state.Counts.treeJewels = $treeJewels.Count
        Write-CnInfo ("  passive nodes: " + $hashes.Count + ", tree jewels: " + $treeJewels.Count)

        # 4) stash tab metadata (+ tab 0 content)
        if (-not $NoStash) {
            Write-CnInfo "[4/5] get-stash-items (tab metadata)"
            $res = Get-Poe1CnStashTabs @api -AccountName $accountName -League $league
            if (-not $res.Ok) {
                [void]$state.Errors.Add(("stash metadata failed: " + [string]$res.Error))
                Write-CnInfo ("  warning: stash metadata failed: " + [string]$res.Error)
            } else {
                [void](Save-CnApiRaw -Requests $state.Request -ApiResult $res -Name "stash_tabs" -SnapshotDir $snap.Dir)
                [void](Save-CnApiRaw -Requests $state.Request -ApiResult $res -Name "stash_tab_0" -SnapshotDir $snap.Dir)
                $tabsMeta = @(Get-Poe1CnProp -Object $res.Json -Path "tabs")
                $numTabs = [int](Get-Poe1CnProp -Object $res.Json -Path "numTabs")
                if ($numTabs -le 0) { $numTabs = $tabsMeta.Count }
                $state.Counts.stashTabs = $numTabs
                $state.Counts.stashTabMetadata = $tabsMeta.Count
                $items0 = @(Get-Poe1CnProp -Object $res.Json -Path "items")
                $state.Counts.stashItems += $items0.Count
                $state.Counts.stashTabFiles = 1
                Write-CnInfo ("  tabs: " + $numTabs + " (metadata " + $tabsMeta.Count + ")")
                Write-CnInfo ("[5/5] fetching " + $numTabs + " stash tabs")
                for ($i = 1; $i -lt $numTabs; $i++) {
                    $tabName = "(tab #" + $i + ")"
                    foreach ($t in $tabsMeta) {
                        if ([int](Get-Poe1CnProp -Object $t -Path "i") -eq $i) {
                            $tabName = [string](Get-Poe1CnProp -Object $t -Path "n")
                            break
                        }
                    }
                    $page = Get-Poe1CnStashTab @api -AccountName $accountName -League $league -TabIndex $i
                    if (-not $page.Ok) {
                        [void]$state.Errors.Add(("stash tab " + $i + " failed: " + [string]$page.Error))
                        Write-CnInfo ("  [stash] " + ($i + 1) + "/" + $numTabs + " " + $tabName + " FAILED: " + [string]$page.Error)
                        continue
                    }
                    [void](Save-CnApiRaw -Requests $state.Request -ApiResult $page -Name ("stash_tab_" + $i) -SnapshotDir $snap.Dir)
                    $pageItems = @(Get-Poe1CnProp -Object $page.Json -Path "items")
                    $state.Counts.stashItems += $pageItems.Count
                    $state.Counts.stashTabFiles++
                    Write-CnInfo ("  [stash] " + ($i + 1) + "/" + $numTabs + " " + $tabName + " " + $pageItems.Count + " items")
                }
            }
        } else {
            Write-CnInfo "[4/5] stash skipped (-NoStash)"
        }

        # 5) normalize + history + index
        Write-CnInfo "[normalize] building normalized data"
        $summary = ConvertTo-Poe1CnNormalized -Root $script:Root -SnapshotDir $snap.Dir -AccountName $accountName `
            -CharacterName $charName -League $league -Realm ([string]$api.Realm)
        if ($summary -ne $null) {
            $sc = Get-Poe1CnProp -Object $summary -Path "counts"
            if ($sc -ne $null) {
                foreach ($k in @("characters", "equipment", "inventory", "treeJewels", "stashTabs", "stashTabMetadata", "stashTabFiles", "stashItems", "passiveNodes")) {
                    $v = Get-Poe1CnProp -Object $sc -Path $k
                    if ($v -ne $null) { $state.Counts[$k] = [int]$v }
                }
            }
        }
        $prevEntry = Get-Poe1CnLatestSnapshot -Root $script:Root -CharacterName $charName
        $hist = Add-Poe1CnHistory -Root $script:Root -SnapshotDir $snap.Dir
        $finishedAt = Get-Poe1CnNowIso
        $ok = ($state.Errors.Count -eq 0)
        $manifest = [ordered]@{
            schema        = 2
            snapshotId    = $snap.Id
            startedAt     = $startedAt
            finishedAt    = $finishedAt
            baseUrl       = [string]$api.BaseUrl
            accountName   = $accountName
            characterName = $charName
            league        = $league
            realm         = [string]$api.Realm
            ok            = $ok
            requests      = @($state.Request)
            counts        = $state.Counts
            errors        = @($state.Errors)
        }
        [void](Write-Poe1CnManifest -Root $script:Root -SnapshotDir $snap.Dir -Manifest $manifest)
        $indexEntry = [ordered]@{
            snapshotId    = $snap.Id
            startedAt     = $startedAt
            finishedAt    = $finishedAt
            ok            = $ok
            characterName = $charName
            accountName   = $accountName
            league        = $league
            counts        = $state.Counts
            errors        = @($state.Errors)
        }
        [void](Add-Poe1CnIndexEntry -Root $script:Root -Entry $indexEntry -PrimaryCharacter ([string](Get-Poe1CnProp -Object $Config -Path "characterName")))

        if ($prevEntry -ne $null) {
            try {
                $fromDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId ([string]$prevEntry.snapshotId)
                $cmp = Compare-Poe1CnSnapshots -FromDir $fromDir -ToDir $snap.Dir
                $added = @(Get-Poe1CnProp -Object $cmp -Path "Added")
                $removed = @(Get-Poe1CnProp -Object $cmp -Path "Removed")
                $changed = @(Get-Poe1CnProp -Object $cmp -Path "Changed")
                Write-CnInfo ("[diff] vs " + [string]$prevEntry.snapshotId + ": +" + $added.Count + " / -" + $removed.Count + " / ~" + $changed.Count)
            } catch {
                Write-CnInfo ("[diff] skipped: " + $_.Exception.Message)
            }
        }

        $maxSnapshots = [int](Get-Poe1CnProp -Object $Config -Path "maxSnapshots")
        if ($maxSnapshots -gt 0) {
            try { [void](Remove-Poe1CnOldSnapshots -Root $script:Root -Keep $maxSnapshots) } catch { }
        }

        # ---- Phase 2 post-fetch hooks (warehouse / translate / compression); failures never block ----
        if (Get-Command Update-Poe1CnWarehouse -ErrorAction SilentlyContinue) {
            try {
                $wh = Update-Poe1CnWarehouse -Root $script:Root -SnapshotDir $snap.Dir
                Write-CnInfo ("[warehouse] +" + [string]$wh.AppendedItems + " items, +" + [string]$wh.AppendedEvents +
                    " events (total items " + [string]$wh.TotalItems + ")")
                $autoDb = Get-Poe1CnProp -Object $Config -Path "warehouse.autoBuildDb"
                if ($autoDb -ne $null -and [bool]$autoDb) {
                    $db = Build-Poe1CnWarehouseDb -Root $script:Root
                    if ($db.Ok) {
                        Write-CnInfo ("[warehouse] sqlite rebuilt/incremental: rows " + (ConvertTo-Poe1CnJsonText -Data $db.Rows -Compress) + " in " + [string]$db.Ms + " ms")
                    } else {
                        Write-CnInfo ("[warehouse] sqlite skipped: " + [string]$db.Error)
                    }
                }
                $autoCsv = Get-Poe1CnProp -Object $Config -Path "warehouse.autoExportCsv"
                if ($autoCsv -ne $null -and [bool]$autoCsv) {
                    $csv = Export-Poe1CnTables -Root $script:Root
                    Write-CnInfo ("[warehouse] csv exported: " + @($csv.Files).Count + " file(s)")
                }
            } catch {
                Write-CnInfo ("[warehouse] warning: " + $_.Exception.Message)
            }
        }
        $compressAfter = Get-Poe1CnProp -Object $Config -Path "snapshotRetention.compressAfter"
        if ($compressAfter -ne $null -and [int]$compressAfter -gt 0 -and (Get-Command Compress-Poe1CnOldSnapshots -ErrorAction SilentlyContinue)) {
            try {
                $compressed = @(Compress-Poe1CnOldSnapshots -Root $script:Root -KeepRecent ([int]$compressAfter))
                if ($compressed.Count -gt 0) { Write-CnInfo ("[compress] zipped raw dirs of " + $compressed.Count + " old snapshot(s)") }
            } catch {
                Write-CnInfo ("[compress] warning: " + $_.Exception.Message)
            }
        }
        if (Get-Command Sync-Poe1CnCatalog -ErrorAction SilentlyContinue) {
            try {
                $sync = Sync-Poe1CnCatalog -Root $script:Root -Config $Config
                if ($sync -ne $null) {
                    Write-CnInfo ("[translate] catalog sync: updated=" + [string]$sync.Updated + " notModified=" + [string]$sync.NotModified +
                        " skipped=" + [string]$sync.SkippedReason)
                }
            } catch {
                Write-CnInfo ("[translate] warning: " + $_.Exception.Message)
            }
        }

        Write-CnInfo ""
        Write-CnInfo ("Snapshot saved: " + $snap.Dir)
        Write-CnSummary -Summary $summary
        if ($state.Errors.Count -gt 0) {
            Write-CnInfo ("Completed with " + $state.Errors.Count + " error(s):")
            foreach ($e in $state.Errors) { Write-CnInfo ("  - " + [string]$e) }
            return $false
        }
        Write-Poe1CnLog -Root $script:Root -Message ("fetch done snapshot=" + $snap.Id)
        return $true
    } catch {
        $finishedAt = Get-Poe1CnNowIso
        $msg = $_.Exception.Message
        [void]$state.Errors.Add($msg)
        $manifest = [ordered]@{
            schema        = 2
            snapshotId    = $snap.Id
            startedAt     = $startedAt
            finishedAt    = $finishedAt
            baseUrl       = [string]$api.BaseUrl
            accountName   = $accountName
            characterName = $charName
            league        = $league
            realm         = [string]$api.Realm
            ok            = $false
            requests      = @($state.Request)
            counts        = $state.Counts
            errors        = @($state.Errors)
        }
        try { [void](Write-Poe1CnManifest -Root $script:Root -SnapshotDir $snap.Dir -Manifest $manifest) } catch { }
        $cleanup = $null
        try {
            $cleanup = Complete-Poe1CnFailedSnapshot -Root $script:Root -SnapshotDir $snap.Dir -Manifest $manifest
        } catch {
            $cleanup = @{ Removed = $false; FailureRecord = $null; Error = $_.Exception.Message }
        }
        Write-Poe1CnLog -Root $script:Root -Message ("fetch FAILED snapshot=" + $snap.Id + " error=" + $msg) -Level Error
        Write-CnError ("Fetch failed: " + $msg)
        if ($cleanup -ne $null -and $cleanup.Removed) {
            Write-CnInfo ("Removed incomplete snapshot: " + $snap.Dir)
            if ($cleanup.FailureRecord -ne $null) { Write-CnInfo ("Failure record: " + [string]$cleanup.FailureRecord) }
        } else {
            $why = ""
            if ($cleanup -ne $null) { $why = [string]$cleanup.Error }
            Write-CnInfo ("Incomplete snapshot kept (cleanup failed): " + $snap.Dir + " " + $why)
        }
        return $false
    }
}

function Show-CnHelp {
    Write-CnInfo "PoE1 CN data pipeline"
    Write-CnInfo ""
    Write-CnInfo "  validate                 Check session cookie + list account characters"
    Write-CnInfo "  fetch [-NoStash] [-CharacterName <name>]  Fetch a full snapshot (default: config character; alt = its own channel)"
    Write-CnInfo "  update [-NoStash] [-CharacterName <name>]  Fetch a new snapshot, then build and open the HTML report (one-shot)"
    Write-CnInfo "  watch [-IntervalMinutes] [-Runs]   Fetch repeatedly on an interval (Runs=0 = forever)"
    Write-CnInfo "  report [-Snapshot id] [-Open]      Build the self-contained HTML report"
    Write-CnInfo "  query -Text <text> [-Kind equipment|inventory|stash|tree] [-Tab <name|index>] [-Rarity] [-MinIlvl] [-MaxIlvl] [-Limit] [-Regex]"
    Write-CnInfo "  history [-ItemKey <hex>] [-Text <name>] [-Limit]      Item / character history"
    Write-CnInfo "  list [-Limit]            List snapshots"
    Write-CnInfo "  diff [-From <id>] [-To latest]   Compare two snapshots"
    Write-CnInfo "  show [-Snapshot latest]  Print snapshot summary"
    Write-CnInfo "  clean [-Keep n] [-DryRun]        Delete old snapshots"
    Write-CnInfo "  warehouse [-UpdateAll] [-RebuildDb] [-ExportCsv]   Long term data warehouse (JSONL/SQLite/CSV)"
    Write-CnInfo "  compress [-KeepRecent n] [-DryRun]  Zip raw dirs of old snapshots"
    Write-CnInfo "  sync-translate [-Force] [-Offline]  Refresh the local translation catalog (3 conditional GETs)"
    Write-CnInfo "  translate-status         Translation catalog / unknown queue status"
    Write-CnInfo "  pob [-Snapshot latest] [-Format xml|json] [-CharacterName <name>] [-Open]   Export a PoB build file"
    Write-CnInfo "  import -Path <bundle.json>          Import a browser bookmarklet export bundle (own character channel)"
    Write-CnInfo "  tool                     Launch the WinForms GUI tool"
    Write-CnInfo ""
    Write-CnInfo "Files: config.json, session.txt (full Cookie line), data/, reports/, logs/"
}

# ---- dot-source modules ----
$libDir = Join-Path $script:Root "lib"
foreach ($required in @("Util", "Api", "Store")) {
    $p = Join-Path $libDir ($required + ".ps1")
    if (-not [IO.File]::Exists($p)) {
        Write-CnError ("Missing module: " + $p)
        Write-CnInfo "Run the build/implementation task first, or check the Agent Teams task board."
        exit 1
    }
    . $p
}
foreach ($optional in @("Report", "Query", "PoB", "Warehouse", "Translate", "BrowserImport")) {
    $p = Join-Path $libDir ($optional + ".ps1")
    if (-not [IO.File]::Exists($p)) { continue }
    $parseError = $null
    try { $null = [ScriptBlock]::Create((Get-Content -Raw -Encoding UTF8 $p)) } catch { $parseError = $_.Exception.Message }
    if ($parseError -ne $null) {
        Write-CnInfo ("[warn] optional module has a syntax error, skipped: " + $optional + ".ps1 -> " + $parseError)
        continue
    }
    try { . $p } catch { Write-CnInfo ("[warn] optional module failed to load, skipped: " + $optional + ".ps1 -> " + $_.Exception.Message) }
}

function Assert-CnCommand {
    param([string]$Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw ("Function not available: " + $Name + " (module not implemented yet)")
    }
}

function Resolve-CnAccountFromProfile {
    <#
    .SYNOPSIS
        Resolve the account name the session actually belongs to.
    .DESCRIPTION
        The account name is not a user input: session.txt already carries the cookie of
        exactly one account, and /api/profile answers which one. config.accountName is
        only an override for the multi-account case (a cookie for an account other than
        the one the config targets). Without this, a placeholder or a single wrong
        character in the name made get-characters answer 403 "session is valid but the
        request was rejected", which reads like an expired cookie.
    .OUTPUTS
        The config object, with accountName set to the profile name when it resolves.
    #>
    param($Config, [AllowEmptyString()][string]$Session)
    try {
        $cookie = Get-Poe1CnCookieHeader -SessionText $Session
        if ([string]::IsNullOrEmpty($cookie)) { return $Config }
        $base = [string](Get-Poe1CnProp -Object $Config -Path "baseUrl")
        if ([string]::IsNullOrWhiteSpace($base)) { $base = "https://poe.game.qq.com" }
        $raw = (& curl.exe -s --max-time 20 -H "Cookie: $cookie" -H "Accept: application/json" (($base.TrimEnd("/")) + "/api/profile")) -join ""
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Config }
        $profile = $raw | ConvertFrom-Json
        $name = [string](Get-Poe1CnProp -Object $profile -Path "name")
        if ([string]::IsNullOrWhiteSpace($name)) { return $Config }
        $configured = [string](Get-Poe1CnProp -Object $Config -Path "accountName")
        if ($configured -ne $name) {
            Write-CnInfo ("account: " + $name + " (from /api/profile; config had " + $configured + ")")
            $Config | Add-Member -NotePropertyName accountName -NotePropertyValue $name -Force
        }
        return $Config
    } catch {
        Write-CnInfo ("account: profile lookup failed, keeping config value (" + $_.Exception.Message + ")")
        return $Config
    }
}

try {
    switch ($Verb.ToLowerInvariant()) {
        "help" {
            Show-CnHelp
            exit 0
        }
        "validate" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $session = Get-CnSession -Config $cfg
            $cfg = Resolve-CnAccountFromProfile -Config $cfg -Session $session
            if (Get-Command Get-Poe1CnSessionInfo -ErrorAction SilentlyContinue) {
                Write-CnSessionStatus
            }
            $api = New-CnApiSplat -Config $cfg -SessionId $session
            $res = Get-Poe1CnCharacters @api -AccountName ([string]$cfg.accountName)
            if (-not $res.Ok) { throw (Get-CnFriendlyError -Message ([string]$res.Error)) }
            $chars = @($res.Json)
            Write-CnInfo ("OK: " + $chars.Count + " character(s) on " + [string]$cfg.accountName)
            foreach ($c in $chars) {
                $isTarget = ""
                if ([string](Get-Poe1CnProp -Object $c -Path "name") -eq [string](Get-Poe1CnProp -Object $cfg -Path "characterName")) { $isTarget = "  <== target" }
                Write-CnInfo ("  {0,-16} Lv{1,-4} {2,-14} [{3}]{4}" -f
                    [string](Get-Poe1CnProp -Object $c -Path "name"), [string](Get-Poe1CnProp -Object $c -Path "level"),
                    [string](Get-Poe1CnProp -Object $c -Path "class"), [string](Get-Poe1CnProp -Object $c -Path "league"), $isTarget)
            }
            exit 0
        }
        "fetch" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $session = Get-CnSession -Config $cfg
            $cfg = Resolve-CnAccountFromProfile -Config $cfg -Session $session
            Write-CnSessionStatus
            $snapshotId = "latest"
            if ($Snapshot -ne "latest") { $snapshotId = $Snapshot } else { $snapshotId = New-Poe1CnTimestamp }
            $ok = Invoke-CnFetch -Config $cfg -SessionId $session -SnapshotId $snapshotId -NoStash:$NoStash -CharacterName $CharacterName
            if ($ok) { exit 0 } else { exit 2 }
        }
        "update" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $session = Get-CnSession -Config $cfg
            $cfg = Resolve-CnAccountFromProfile -Config $cfg -Session $session
            Write-CnSessionStatus
            $snapshotId = New-Poe1CnTimestamp
            $ok = Invoke-CnFetch -Config $cfg -SessionId $session -SnapshotId $snapshotId -NoStash:$NoStash -CharacterName $CharacterName
            if (-not $ok) { exit 2 }
            Assert-CnCommand "New-Poe1CnReport"
            $snapDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $snapshotId
            $result = New-Poe1CnReport -Root $script:Root -SnapshotDir $snapDir -OutDir (Join-Path $script:Root "reports") -Open
            Write-CnInfo ("Report: " + [string]$result.Path)
            exit 0
        }
        "watch" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $session = Get-CnSession -Config $cfg
            $cfg = Resolve-CnAccountFromProfile -Config $cfg -Session $session
            Write-CnSessionStatus
            $n = 0
            while ($true) {
                $n++
                $snapshotId = New-Poe1CnTimestamp
                Write-CnInfo ("=== watch run #" + $n + " " + (Get-Poe1CnNowIso) + " ===")
                try {
                    [void](Invoke-CnFetch -Config $cfg -SessionId $session -SnapshotId $snapshotId)
                } catch {
                    Write-CnError ("Watch run failed: " + $_.Exception.Message)
                }
                if ($Runs -gt 0 -and $n -ge $Runs) { break }
                Write-CnInfo ("Sleeping " + $IntervalMinutes + " minute(s)...")
                Start-Sleep -Seconds ($IntervalMinutes * 60)
            }
            exit 0
        }
        "report" {
            Assert-CnCommand "New-Poe1CnReport"
            $cfg = Get-CnConfig -Path $ConfigPath
            $snapDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $Snapshot
            $outDir = Join-Path $script:Root "reports"
            $result = New-Poe1CnReport -Root $script:Root -SnapshotDir $snapDir -OutDir $outDir -Open:$Open
            Write-CnInfo ("Report: " + [string]$result.Path)
            exit 0
        }
        "query" {
            Assert-CnCommand "Find-Poe1CnItems"
            if ([string]::IsNullOrEmpty($Text)) { throw "query requires -Text <substring or regex>" }
            $cfg = Get-CnConfig -Path $ConfigPath
            $params = @{
                Root       = $script:Root
                SnapshotId = $Snapshot
                Text       = $Text
                Limit      = $Limit
            }
            if (-not [string]::IsNullOrEmpty($Kind)) { $params.Kind = $Kind }
            if (-not [string]::IsNullOrEmpty($Tab)) { $params.Tab = $Tab }
            if (-not [string]::IsNullOrEmpty($Rarity)) { $params.Rarity = $Rarity }
            if ($MinIlvl -ge 0) { $params.MinIlvl = $MinIlvl }
            if ($MaxIlvl -ge 0) { $params.MaxIlvl = $MaxIlvl }
            if ($Regex) { $params.Regex = $true }
            $found = @(Find-Poe1CnItems @params)
            Write-CnInfo ("Matches: " + $found.Count)
            foreach ($it in $found) {
                $loc = [string](Get-Poe1CnProp -Object $it -Path "locationKind")
                if ($loc -eq "equipment") { $loc = "equip:" + [string](Get-Poe1CnProp -Object $it -Path "slot") }
                elseif ($loc -eq "stash") { $loc = "stash:" + [string](Get-Poe1CnProp -Object $it -Path "tabName") + "#" + [string](Get-Poe1CnProp -Object $it -Path "tabIndex") }
                Write-CnInfo ("  [{0}] {1} | {2} | ilvl {3} | {4} | {5}" -f
                    [string](Get-Poe1CnProp -Object $it -Path "rarity"), [string](Get-Poe1CnProp -Object $it -Path "name"),
                    [string](Get-Poe1CnProp -Object $it -Path "typeLine"), [string](Get-Poe1CnProp -Object $it -Path "ilvl"), $loc,
                    (([string](Get-Poe1CnProp -Object $it -Path "itemKey"))))
                $lines = @(Get-Poe1CnProp -Object $it -Path "MatchedLines")
                foreach ($l in $lines) { Write-CnInfo ("      " + [string]$l) }
            }
            exit 0
        }
        "history" {
            Assert-CnCommand "Get-Poe1CnItemHistory"
            $cfg = Get-CnConfig -Path $ConfigPath
            if (-not [string]::IsNullOrEmpty($ItemKey)) {
                $ev = @(Get-Poe1CnItemHistory -Root $script:Root -ItemKey $ItemKey -Limit $Limit)
            } elseif (-not [string]::IsNullOrEmpty($Text)) {
                $ev = @(Get-Poe1CnItemHistory -Root $script:Root -Name $Text -Limit $Limit)
            } else {
                $ev = @(Get-Poe1CnCharacterHistory -Root $script:Root -Limit $Limit)
            }
            Write-CnInfo ("History entries: " + $ev.Count)
            foreach ($e in $ev) { Write-CnInfo ("  " + (ConvertTo-Poe1CnJsonText -Data $e -Compress)) }
            exit 0
        }
        "list" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $list = @(Get-Poe1CnSnapshotList -Root $script:Root -Limit $Limit)
            Write-CnInfo ("Snapshots: " + $list.Count)
            foreach ($s in $list) {
                Write-CnInfo ("  {0}  ok={1}  {2}" -f [string](Get-Poe1CnProp -Object $s -Path "snapshotId"),
                    [string](Get-Poe1CnProp -Object $s -Path "ok"), [string](Get-Poe1CnProp -Object $s -Path "finishedAt"))
            }
            exit 0
        }
        "diff" {
            $cfg = Get-CnConfig -Path $ConfigPath
            if ([string]::IsNullOrEmpty($From)) {
                $list = @(Get-Poe1CnSnapshotList -Root $script:Root -Limit 2)
                if ($list.Count -lt 2) { throw "Need at least 2 snapshots, or pass -From <id>" }
                $From = [string](Get-Poe1CnProp -Object $list[1] -Path "snapshotId")
                $To = [string](Get-Poe1CnProp -Object $list[0] -Path "snapshotId")
            }
            $fromDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $From
            $toDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $To
            $cmp = Compare-Poe1CnSnapshots -FromDir $fromDir -ToDir $toDir
            Write-CnInfo ("Diff " + $From + " -> " + $To)
            foreach ($k in @("Added", "Removed", "Changed")) {
                $arr = @(Get-Poe1CnProp -Object $cmp -Path $k)
                Write-CnInfo ("  " + $k + ": " + $arr.Count)
                foreach ($x in $arr) { Write-CnInfo ("    " + (ConvertTo-Poe1CnJsonText -Data $x -Compress)) }
            }
            exit 0
        }
        "show" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $snapDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $Snapshot
            $summary = Read-Poe1CnJson -Path (Join-Path $snapDir "normalized\summary.json")
            if ($summary -eq $null) { throw ("No normalized summary in " + $snapDir) }
            Write-CnInfo ("Snapshot: " + [string](Get-Poe1CnProp -Object $summary -Path "snapshotId"))
            Write-CnSummary -Summary $summary
            exit 0
        }
        "clean" {
            $cfg = Get-CnConfig -Path $ConfigPath
            $invalid = @(Remove-Poe1CnIncompleteSnapshots -Root $script:Root -DryRun:$DryRun)
            Write-CnInfo (("Incomplete snapshots: " + $invalid.Count) + $(if ($DryRun) { " (dry run)" } else { "" }))
            foreach ($id in $invalid) { Write-CnInfo ("  " + [string]$id) }
            $keep = $Keep
            if ($keep -lt 0) { $keep = [int](Get-Poe1CnProp -Object $cfg -Path "maxSnapshots") }
            if ($keep -le 0) { $keep = 30 }
            $removed = @(Remove-Poe1CnOldSnapshots -Root $script:Root -Keep $keep -DryRun:$DryRun)
            Write-CnInfo (("Removed " + $removed.Count + " snapshot(s)") + $(if ($DryRun) { " (dry run)" } else { "" }))
            foreach ($id in $removed) { Write-CnInfo ("  " + [string]$id) }
            exit 0
        }
        "warehouse" {
            Assert-CnCommand "Update-Poe1CnWarehouse"
            $cfg = Get-CnConfig -Path $ConfigPath
            if ($UpdateAll) {
                $r = Update-Poe1CnWarehouse -Root $script:Root -SnapshotDir "all"
                Write-CnInfo ("warehouse update-all: +" + [string]$r.AppendedItems + " items, +" + [string]$r.AppendedEvents + " events")
            }
            if ($RebuildDb) {
                $db = Build-Poe1CnWarehouseDb -Root $script:Root -Rebuild
                if ($db.Ok) {
                    Write-CnInfo ("db rebuilt: " + (ConvertTo-Poe1CnJsonText -Data $db.Rows -Compress) + " in " + [string]$db.Ms + " ms")
                } else {
                    Write-CnInfo ("db error: " + [string]$db.Error)
                }
            }
            if ($ExportCsv) {
                $csv = Export-Poe1CnTables -Root $script:Root
                Write-CnInfo ("csv exported: " + @($csv.Files).Count + " file(s), rows " + (ConvertTo-Poe1CnJsonText -Data $csv.Rows -Compress))
            }
            $st = Get-Poe1CnWarehouseStatus -Root $script:Root
            Write-CnInfo ("warehouse: snapshots=" + [string]$st.Snapshots + " characters=" + [string]$st.Characters + " items=" + [string]$st.Items + " events=" + [string]$st.Events)
            Write-CnInfo ("  dir: " + [string]$st.Dir)
            Write-CnInfo ("  db : " + [string]$st.DbPath + " (" + [string]$st.DbSize + " bytes)")
            exit 0
        }
        "compress" {
            Assert-CnCommand "Compress-Poe1CnOldSnapshots"
            $cfg = Get-CnConfig -Path $ConfigPath
            $keepRecent = $Keep
            if ($keepRecent -lt 0) { $keepRecent = [int](Get-Poe1CnProp -Object $cfg -Path "snapshotRetention.compressAfter") }
            if ($keepRecent -le 0) { $keepRecent = 30 }
            $ids = @(Compress-Poe1CnOldSnapshots -Root $script:Root -KeepRecent $keepRecent -DryRun:$DryRun)
            Write-CnInfo ("compress (keep recent " + $keepRecent + "): " + $ids.Count + " snapshot(s)" + $(if ($DryRun) { " (dry run)" } else { "" }))
            foreach ($id in $ids) { Write-CnInfo ("  " + [string]$id) }
            exit 0
        }
        "sync-translate" {
            Assert-CnCommand "Sync-Poe1CnCatalog"
            $cfg = Get-CnConfig -Path $ConfigPath
            $res = Sync-Poe1CnCatalog -Root $script:Root -Config $cfg -Force:$Force -Offline:$Offline
            Write-CnInfo ("translate sync: ok=" + [string]$res.Ok + " updated=" + [string]$res.Updated + " notModified=" + [string]$res.NotModified + " skipped=" + [string]$res.SkippedReason)
            if ($res.Error) { Write-CnInfo ("  error: " + [string]$res.Error) }
            exit 0
        }
        "translate-status" {
            Assert-CnCommand "Get-Poe1CnTranslateStatus"
            $st = Get-Poe1CnTranslateStatus -Root $script:Root
            Write-CnInfo (ConvertTo-Poe1CnJsonText -Data $st)
            if (Get-Command Get-Poe1CnUnknownSummary -ErrorAction SilentlyContinue) {
                $u = Get-Poe1CnUnknownSummary -Root $script:Root
                Write-CnInfo ("unknown queue: " + (ConvertTo-Poe1CnJsonText -Data $u.Counts -Compress))
            }
            exit 0
        }
        "import" {
            Assert-CnCommand "Import-Poe1CnBrowserExport"
            if ([string]::IsNullOrEmpty($Path)) { throw "import requires -Path <bundle.json>" }
            $cfg = Get-CnConfig -Path $ConfigPath
            $summary = Import-Poe1CnBrowserExport -Root $script:Root -Path $Path -PrimaryCharacter ([string](Get-Poe1CnProp -Object $cfg -Path "characterName"))
            Write-CnInfo ("imported snapshot: " + [string](Get-Poe1CnProp -Object $summary -Path "snapshotId"))
            Write-CnInfo ("imported character: " + [string](Get-Poe1CnProp -Object $summary -Path "character.name"))
            Write-CnInfo ("imported league: " + [string](Get-Poe1CnProp -Object $summary -Path "character.league"))
            Write-CnSummary -Summary $summary
            exit 0
        }
        "tool" {
            $toolPath = Join-Path $script:Root "PoE1CN-Tool.ps1"
            if (-not (Test-Path $toolPath)) { throw ("GUI tool not found: " + $toolPath) }
            Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ("`"" + $toolPath + "`""))
            Write-CnInfo ("tool launched: " + $toolPath)
            exit 0
        }
        "pob" {
            Assert-CnCommand "Export-Poe1CnPoB"
            $cfg = Get-CnConfig -Path $ConfigPath
            $snapshotArg = $Snapshot
            if (-not [string]::IsNullOrWhiteSpace($CharacterName) -and [string]::Equals($snapshotArg, "latest", [StringComparison]::OrdinalIgnoreCase)) {
                $target = Get-Poe1CnLatestSnapshot -Root $script:Root -CharacterName $CharacterName
                if ($null -eq $target) { throw ("NO_SNAPSHOT: no snapshot for character '" + $CharacterName + "'") }
                $snapshotArg = [string](Get-Poe1CnProp -Object $target -Path "snapshotId")
            }
            $snapDir = Get-Poe1CnSnapshotDir -Root $script:Root -SnapshotId $snapshotArg
            $outDir = Join-Path $script:Root "pob"
            $result = Export-Poe1CnPoB -Root $script:Root -SnapshotDir $snapDir -OutDir $outDir -Format $Format -NoOpen
            Write-CnInfo ("PoB export: " + [string]$result.Path + " (format " + [string]$result.Format + ", mods translated " + [string]$result.TranslatedPct + "%)")
            $warnList = @()
            $metaPath = [string]$result.Path + ".export.json"
            if (Test-Path -LiteralPath $metaPath) {
                $meta = Read-Poe1CnJson -Path $metaPath
                $warnList = @(Get-Poe1CnProp -Object $meta -Path "warnings")
            }
            if ($warnList.Count -eq 0) { $warnList = @(Get-Poe1CnProp -Object $result -Path "Warnings") }
            foreach ($w in $warnList) {
                if (-not [string]::IsNullOrEmpty([string]$w)) { Write-CnInfo ("  warning: " + [string]$w) }
            }
            # Publish into the user's PoB Builds folder so it shows up in File > Open Build
            $buildDir = [string](Get-Poe1CnProp -Object $cfg -Path "pobBuildsDir")
            $published = ""
            if (-not [string]::IsNullOrEmpty($buildDir) -and (Test-Path -LiteralPath ([string]$result.Path))) {
                try {
                    if (-not (Test-Path -LiteralPath $buildDir)) { [void](New-Item -ItemType Directory -Force -Path $buildDir) }
                    $dest = Join-Path $buildDir ([IO.Path]::GetFileName([string]$result.Path))
                    Copy-Item -LiteralPath ([string]$result.Path) -Destination $dest -Force
                    $published = $dest
                    Write-CnInfo ("published to PoB Builds: " + $dest)
                } catch {
                    Write-CnInfo ("[warn] copy to PoB Builds failed: " + $_.Exception.Message)
                }
            }
            if ($Open) {
                $pobExe = [string](Get-Poe1CnProp -Object $cfg -Path "pobExe")
                if (-not [string]::IsNullOrEmpty($pobExe) -and (Test-Path -LiteralPath $pobExe)) {
                    try {
                        Start-Process -FilePath $pobExe | Out-Null
                        Write-CnInfo "PoB launched. In PoB use File > Open Build and pick the generated build from the Builds folder."
                    } catch {
                        Write-CnInfo ("[warn] launch PoB failed: " + $_.Exception.Message)
                    }
                } else {
                    Write-CnInfo "[warn] config.pobExe not found; open the build manually in PoB."
                }
            }
            if ($published -ne "") {
                Write-CnInfo "Tip: cluster jewels are socketed but their passive nodes need manual allocation in PoB (see warnings above)."
            }
            exit 0
        }
        default {
            Write-CnError ("Unknown verb: " + $Verb)
            Show-CnHelp
            exit 1
        }
    }
} catch {
    Write-CnError $_.Exception.Message
    exit 1
}
