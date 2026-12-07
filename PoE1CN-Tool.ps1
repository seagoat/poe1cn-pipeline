# PoE1 CN data pipeline - WinForms tool window (CONTRACT 19/20).
# Owner: ux-dev. ASCII only (PS 5.1 reads non-BOM UTF-8 scripts as ANSI, so every
# Chinese UI string below is a UTF-8 base64 constant decoded at runtime).
#
# Launch:
#   PoE1CN.bat tool
#   powershell -NoProfile -ExecutionPolicy Bypass -File PoE1CN-Tool.ps1
# Diagnostic (builds the form without showing it; used for smoke checks):
#   powershell -NoProfile -ExecutionPolicy Bypass -File PoE1CN-Tool.ps1 -NoGui
#
# The window shows the pipeline status (last fetch / snapshot count / translate
# table / pending translations / POESESSID / warehouse rows) and offers buttons
# for the common actions. Long-running verbs are executed in the background via:
#   powershell -NoProfile -ExecutionPolicy Bypass -File PoE1CN.ps1 <verb>
# (through a small .cmd wrapper so the output can be streamed into the log area).
# Browser bundle import uses the entry "import" verb in the background when it
# exists (in-process fallback otherwise); bookmarklet page generation is an
# in-process offline operation implemented in lib/BrowserImport.ps1.

[CmdletBinding()]
param(
    [switch]$NoGui
)

$ErrorActionPreference = "Stop"

$script:ToolRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($script:ToolRoot)) {
    $script:ToolRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$script:ToolRoot = [IO.Path]::GetFullPath($script:ToolRoot)
$script:ToolEntryScript = Join-Path $script:ToolRoot "PoE1CN.ps1"
$script:ToolConfigPath = Join-Path $script:ToolRoot "config.json"

# Chinese UI labels, UTF-8 base64 (generated offline from a label table).
$script:Poe1CnToolLabels = @{
    windowTitle = "5rWB5pS+MeWbveacjeaVsOaNruW3peWFtw=="
    statusGroup = "54q25oCB"
    statusLastFetch = "5pyA5ZCO5oqT5Y+W"
    statusSnapshots = "5b+r54Wn5pWw"
    statusTranslate = "57+76K+R6KGo"
    statusUnknown = "5b6F6KGl5p2h5pWw"
    statusSession = "UE9FU0VTU0lE"
    statusWarehouse = "5pWw5o2u5LuT5bqT"
    actionsGroup = "5pON5L2c"
    btnUpdate = "5pu05paw5pWw5o2u5bm25omT5byA5oql5ZGK"
    btnSyncTranslate = "5ZCM5q2l57+76K+R6KGo"
    btnOpenReport = "5omT5byA5pyA5paw5oql5ZGK"
    btnBookmarklet = "55Sf5oiQ5rWP6KeI5Zmo5a+85Ye65Lmm562+"
    btnImport = "5a+85YWl5rWP6KeI5Zmo5a+85Ye65paH5Lu2"
    btnExportCsv = "5a+85Ye6IENTVg=="
    btnRebuildDb = "6YeN5bu65pWw5o2u5bqT"
    btnOpenData = "5omT5byA5pWw5o2u55uu5b2V"
    btnOpenPob = "5omT5byAIFBvQg=="
    logGroup = "5pel5b+X"
    btnClearLog = "5riF56m65pel5b+X"
    btnRefresh = "5Yi35paw54q25oCB"
    statusReady = "5bCx57uq"
    statusRunning = "5q2j5Zyo5omn6KGM"
    statusDone = "5a6M5oiQ77yM6YCA5Ye656CB"
    statusFailed = "5aSx6LSl77yM6YCA5Ye656CB"
    notInstalledPrefix = "5pyq5a6J6KOF77yI"
    notInstalledSuffix = "77yJ"
    moduleTranslate = "bGliL1RyYW5zbGF0ZS5wczE="
    moduleWarehouse = "bGliL1dhcmVob3VzZS5wczE="
    moduleSession = "bGliL0FwaS5wczE="
    moduleBrowser = "bGliL0Jyb3dzZXJJbXBvcnQucHMx"
    moduleReport = "bGliL1JlcG9ydC5wczE="
    neverSynced = "5bCa5pyq5ZCM5q2l"
    neverFetched = "5bCa5pyq5oqT5Y+W"
    configured = "5bey6YWN572u"
    notConfigured = "5pyq6YWN572u"
    noPoessidHint = "6K+35ZyoIHNlc3Npb24udHh0IOS4reWhq+WFpSBQT0VTRVNTSUQ="
    tokenLeft = "UE9FVE9LRU4g5Ymp5L2Z"
    hoursUnit = "5bCP5pe2"
    itemsUnit = "5p2h"
    rowsUnit = "6KGM"
    snapshotsUnit = "5Lu9"
    successWord = "5oiQ5Yqf"
    totalWord = "5YWx"
    translateSynced = "5ZCM5q2l5LqO"
    translateItems = "54mp5ZOB6KGo"
    translateStats = "6K+N57yA6KGo"
    translateStatic = "6Z2Z5oCB6KGo"
    csvOk = "Q1NWIOWPr+eUqA=="
    csvMissing = "Q1NWIOe8uuWksQ=="
    unknownPending = "5b6F6KGl"
    warehouseItems = "54mp5ZOB"
    warehouseEvents = "5LqL5Lu2"
    warehouseSnapshots = "5b+r54Wn"
    warehouseDb = "5pWw5o2u5bqT"
    warehouseDbMissing = "5pWw5o2u5bqT5pyq55Sf5oiQ"
    unknownWord = "5pyq55+l"
    importDialogTitle = "6YCJ5oup5rWP6KeI5Zmo5a+85Ye655qEIEpTT04g5paH5Lu2"
    importFilter = "5rWP6KeI5Zmo5a+85Ye6IEpTT04g5paH5Lu2ICgqLmpzb24p"
    importRunning = "5q2j5Zyo5a+85YWl5rWP6KeI5Zmo5a+85Ye65paH5Lu2Li4u"
    importOkTitle = "5a+85YWl5a6M5oiQ"
    importOkBody = "5bey5LuO5rWP6KeI5Zmo5a+85Ye65paH5Lu25Yib5bu65b+r54Wn"
    importCounts = "6K6h5pWw"
    importFailedTitle = "5a+85YWl5aSx6LSl"
    errorTitle = "5Ye66ZSZ5LqG"
    infoTitle = "5o+Q56S6"
    confirmTitle = "56Gu6K6k"
    warnTitle = "5rOo5oSP"
    errNoReport = "5rKh5pyJ5om+5Yiw5oql5ZGK5paH5Lu277yM6K+35YWI54K544CM5pu05paw5pWw5o2u5bm25omT5byA5oql5ZGK44CN44CC"
    errNoPobConfig = "Y29uZmlnLmpzb24g5Lit5rKh5pyJ6YWN572uIHBvYkV4ZeOAgg=="
    errPobMissing = "UG9CIOWPr+aJp+ihjOaWh+S7tuS4jeWtmOWcqO+8mg=="
    errMissingModule = "57y65bCR5qih5Z2X5paH5Lu277ya"
    errRootMissing = "5pWw5o2u55uu5b2V5LiN5a2Y5Zyo77ya"
    jobFailedBody = "5ZG95Luk5omn6KGM5aSx6LSl77yM6YCA5Ye656CB"
    checkLogHint = "77yM6K+35p+l55yL5pel5b+X5Yy644CC"
    busyBody = "5bey5pyJ5Lu75Yqh5q2j5Zyo5omn6KGM77yM6K+3562J5b6F5a6M5oiQ44CC"
    closingTitle = "56Gu6K6k6YCA5Ye6"
    closingBody = "5Lu75Yqh5q2j5Zyo5omn6KGM77yM56Gu5a6a6KaB6YCA5Ye65ZCX77yf"
    logCleared = "5pel5b+X5bey5riF56m6"
    jobStarted = "5byA5aeL5omn6KGM"
    jobExitCode = "6YCA5Ye656CB"
    reportOpened = "5bey5omT5byA5oql5ZGK77ya"
    dataOpened = "5bey5omT5byA5pWw5o2u55uu5b2V"
    pobOpened = "5bey5omT5byAIFBvQg=="
    bookmarkletOpened = "5bey55Sf5oiQ5Lmm562+6aG15bm25omT5byA77ya"
    importSummaryCounts = "6KOF5aSHIC8g6IOM5YyFIC8g5aSp6LWL54+g5a6dIC8g5LuT5bqT54mp5ZOBIC8g5LuT5bqT6aG177ya"
    snapshotWord = "5b+r54Wn"
    noReportFound = "5rKh5pyJ5Y+v5omT5byA55qE5oql5ZGK"
    sessionIdle = "56m66Zey"
    loadModuleFailed = "5qih5Z2X5Yqg6L295aSx6LSl77ya"
    guiReadyLog = "5bel5YW356qX5Y+j5bey5bCx57uq77yM5pWw5o2u55uu5b2V77ya"
}

$script:Poe1CnToolLabelCache = @{}

# ---------------------------------------------------------------------------
# UI state
# ---------------------------------------------------------------------------
$script:ToolForm = $null
$script:ToolLogBox = $null
$script:ToolStatusStripLabel = $null
$script:ToolStatusLabels = @{}
$script:ToolActionButtons = New-Object System.Collections.ArrayList
$script:ToolTimer = $null
$script:ToolProcess = $null
$script:ToolJobRunning = $false
$script:ToolJobOutputPath = ""
$script:ToolJobWrapperPath = ""
$script:ToolJobShownChars = 0
$script:ToolJobLabel = ""
$script:ToolJobKind = "verb"
$script:ToolConsoleEncoding = $null
$script:ToolLastImportDir = ""
$script:ToolModuleErrors = New-Object System.Collections.ArrayList
$script:ToolLoadedModules = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------------------
# Label helpers
# ---------------------------------------------------------------------------

function ConvertFrom-Poe1CnToolBase64Utf8 {
    <#
    .SYNOPSIS
        Decode a base64 string that holds UTF-8 text (tool window labels).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Text))
}

function Get-Poe1CnToolLabel {
    <#
    .SYNOPSIS
        Return one decoded UI label (empty string when the key is unknown).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Key)
    if (-not $script:Poe1CnToolLabels.ContainsKey($Key)) { return "" }
    if ($script:Poe1CnToolLabelCache.ContainsKey($Key)) { return $script:Poe1CnToolLabelCache[$Key] }
    $text = ConvertFrom-Poe1CnToolBase64Utf8 -Text $script:Poe1CnToolLabels[$Key]
    $script:Poe1CnToolLabelCache[$Key] = $text
    return $text
}

# ---------------------------------------------------------------------------
# General helpers
# ---------------------------------------------------------------------------

function Show-Poe1CnToolMessage {
    <#
    .SYNOPSIS
        Show a modal message box with a localised title.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text = "",
        [string]$TitleKey = "infoTitle",
        [ValidateSet("Information", "Warning", "Error")][string]$Icon = "Information"
    )
    $iconValue = [System.Windows.Forms.MessageBoxIcon]::Information
    if ($Icon -eq "Warning") { $iconValue = [System.Windows.Forms.MessageBoxIcon]::Warning }
    elseif ($Icon -eq "Error") { $iconValue = [System.Windows.Forms.MessageBoxIcon]::Error }
    $title = Get-Poe1CnToolLabel -Key $TitleKey
    [void][System.Windows.Forms.MessageBox]::Show($Text, $title, [System.Windows.Forms.MessageBoxButtons]::OK, $iconValue)
}

function Show-Poe1CnToolConfirm {
    <#
    .SYNOPSIS
        Yes/No confirmation box; returns $true when the user chose Yes.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text = "",
        [string]$TitleKey = "confirmTitle"
    )
    $result = [System.Windows.Forms.MessageBox]::Show($Text, (Get-Poe1CnToolLabel -Key $TitleKey),
        [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
    return ($result -eq [System.Windows.Forms.DialogResult]::Yes)
}

function Add-Poe1CnToolLogRaw {
    <#
    .SYNOPSIS
        Append text to the log area without adding a timestamp prefix.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ($null -eq $script:ToolLogBox) { return }
    if ([string]::IsNullOrEmpty($Text)) { return }
    try {
        [void]$script:ToolLogBox.AppendText($Text)
        $script:ToolLogBox.SelectionStart = $script:ToolLogBox.TextLength
        $script:ToolLogBox.ScrollToCaret()
    } catch {
        # logging must never break the UI
    }
}

function Add-Poe1CnToolLog {
    <#
    .SYNOPSIS
        Append one timestamped line to the log area.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ($null -eq $script:ToolLogBox) { return }
    $line = "[" + (Get-Date).ToString("HH:mm:ss") + "] " + $Text
    Add-Poe1CnToolLogRaw -Text ($line + [Environment]::NewLine)
}

function Set-Poe1CnToolStatusValue {
    <#
    .SYNOPSIS
        Set the text of one status value label (no-op when the form is absent).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [AllowEmptyString()][string]$Value = ""
    )
    if (-not $script:ToolStatusLabels.ContainsKey($Key)) { return }
    $label = $script:ToolStatusLabels[$Key]
    if ($null -eq $label) { return }
    $label.Text = $Value
}

function Set-Poe1CnToolBusy {
    <#
    .SYNOPSIS
        Enable/disable the action buttons and update the status strip.
    #>
    [CmdletBinding()]
    param(
        [bool]$Busy = $false,
        [AllowEmptyString()][string]$Label = ""
    )
    foreach ($button in $script:ToolActionButtons) {
        if ($null -ne $button) { $button.Enabled = -not $Busy }
    }
    if ($null -ne $script:ToolStatusStripLabel) {
        if ($Busy) {
            $script:ToolStatusStripLabel.Text = (Get-Poe1CnToolLabel -Key "statusRunning") + ": " + $Label
        } else {
            $script:ToolStatusStripLabel.Text = Get-Poe1CnToolLabel -Key "statusReady"
        }
    }
}

function Get-Poe1CnToolPowerShellExe {
    <#
    .SYNOPSIS
        Absolute path of Windows PowerShell 5.1 (fallback: "powershell.exe").
    #>
    [CmdletBinding()]
    param()
    $windowsDir = $env:windir
    if ([string]::IsNullOrEmpty($windowsDir)) { $windowsDir = $env:SystemRoot }
    if (-not [string]::IsNullOrEmpty($windowsDir)) {
        $candidate = Join-Path $windowsDir "System32\WindowsPowerShell\v1.0\powershell.exe"
        if ([IO.File]::Exists($candidate)) { return $candidate }
    }
    return "powershell.exe"
}

function Get-Poe1CnToolConsoleEncoding {
    <#
    .SYNOPSIS
        Encoding the child PowerShell uses for redirected output (probed once).
    .DESCRIPTION
        Windows PowerShell 5.1 writes redirected stdout/stderr using the console
        code page (for this machine cp936). Probe it with a tiny child process so
        the log area shows Chinese output correctly instead of mojibake.
    #>
    [CmdletBinding()]
    param()
    if ($null -ne $script:ToolConsoleEncoding) { return $script:ToolConsoleEncoding }
    $encoding = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Get-Poe1CnToolPowerShellExe
        $psi.Arguments = '-NoProfile -Command "[Console]::OutputEncoding.CodePage"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $probe = [System.Diagnostics.Process]::Start($psi)
        $text = $probe.StandardOutput.ReadToEnd()
        [void]$probe.WaitForExit(8000)
        try { $probe.Dispose() } catch { }
        $codePage = 0
        $parsed = [int]::TryParse(([string]$text).Trim(), [ref]$codePage)
        if ($parsed -and $codePage -gt 0) {
            $encoding = [Text.Encoding]::GetEncoding($codePage)
        }
    } catch {
        $encoding = $null
    }
    if ($null -eq $encoding) {
        try {
            $encoding = [Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        } catch {
            $encoding = [Text.Encoding]::UTF8
        }
    }
    $script:ToolConsoleEncoding = $encoding
    return $encoding
}

function Format-Poe1CnToolSize {
    <#
    .SYNOPSIS
        Human readable byte size (ASCII units).
    #>
    [CmdletBinding()]
    param([AllowNull()]$Bytes = 0)
    $value = 0.0
    try { $value = [double]$Bytes } catch { $value = 0.0 }
    if ($value -lt 1024) { return ([string][Math]::Round($value)) + " B" }
    if ($value -lt 1048576) { return ([string][Math]::Round($value / 1024.0, 1)) + " KB" }
    if ($value -lt 1073741824) { return ([string][Math]::Round($value / 1048576.0, 1)) + " MB" }
    return ([string][Math]::Round($value / 1073741824.0, 2)) + " GB"
}

function Get-Poe1CnToolSummaryCount {
    <#
    .SYNOPSIS
        Safely read a numeric property from an object/hashtable ($null -> 0).
    #>
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    $value = $null
    if ($null -ne $Object) { $value = Get-Poe1CnProp -Object $Object -Path $Name }
    if ($null -eq $value) { return 0 }
    return $value
}

# ---------------------------------------------------------------------------
# Status refresh
# ---------------------------------------------------------------------------

function Update-Poe1CnToolStatus {
    <#
    .SYNOPSIS
        Refresh every status row from the on-disk pipeline state.
    .DESCRIPTION
        Never throws: a missing module or a broken data file is shown as
        "not installed" / "unknown" in the corresponding row.
    #>
    [CmdletBinding()]
    param()
    $notInstalledSuffix = Get-Poe1CnToolLabel -Key "notInstalledSuffix"
    $notInstalledPrefix = Get-Poe1CnToolLabel -Key "notInstalledPrefix"

    # ---- last fetch + snapshot count --------------------------------------
    $lastFetchText = Get-Poe1CnToolLabel -Key "neverFetched"
    $snapshotText = Get-Poe1CnToolLabel -Key "unknownWord"
    try {
        if ($null -eq (Get-Command Get-Poe1CnSnapshotList -ErrorAction SilentlyContinue)) {
            $lastFetchText = $notInstalledPrefix + "lib/Store.ps1" + $notInstalledSuffix
            $snapshotText = $lastFetchText
        } else {
            $entries = @(Get-Poe1CnSnapshotList -Root $script:ToolRoot -Limit 0)
            $totalCount = $entries.Count
            $okCount = 0
            $latestOk = $null
            foreach ($entry in $entries) {
                if ($null -eq $entry) { continue }
                $okValue = Get-Poe1CnProp -Object $entry -Path "ok"
                if ($okValue -eq $true) {
                    $okCount++
                    if ($null -eq $latestOk) { $latestOk = $entry }
                }
            }
            $snapshotText = (Get-Poe1CnToolLabel -Key "totalWord") + " " + [string]$totalCount + " " +
                (Get-Poe1CnToolLabel -Key "snapshotsUnit") + "  |  " +
                (Get-Poe1CnToolLabel -Key "successWord") + " " + [string]$okCount + " " +
                (Get-Poe1CnToolLabel -Key "snapshotsUnit")
            if ($null -ne $latestOk) {
                $finishedAt = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $latestOk -Path "finishedAt")
                $latestId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $latestOk -Path "snapshotId")
                $lastFetchText = $finishedAt + "  [" + $latestId + "]"
            } else {
                $lastFetchText = Get-Poe1CnToolLabel -Key "neverFetched"
            }
        }
    } catch {
        $lastFetchText = (Get-Poe1CnToolLabel -Key "unknownWord") + ": " + $_.Exception.Message
        $snapshotText = $lastFetchText
    }
    Set-Poe1CnToolStatusValue -Key "lastFetch" -Value $lastFetchText
    Set-Poe1CnToolStatusValue -Key "snapshots" -Value $snapshotText

    # ---- translation table + pending count --------------------------------
    $translateText = $notInstalledPrefix + (Get-Poe1CnToolLabel -Key "moduleTranslate") + $notInstalledSuffix
    $unknownText = $translateText
    $translateStatus = $null
    $translateInstalled = $false
    if ($null -ne (Get-Command Get-Poe1CnTranslateStatus -ErrorAction SilentlyContinue)) {
        try {
            $translateStatus = Get-Poe1CnTranslateStatus -Root $script:ToolRoot
            $translateInstalled = $true
            if ($null -eq $translateStatus) {
                $translateText = Get-Poe1CnToolLabel -Key "unknownWord"
            } elseif (-not [bool](Get-Poe1CnProp -Object $translateStatus -Path "Installed")) {
                $translateText = Get-Poe1CnToolLabel -Key "neverSynced"
            } else {
                $syncedAt = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $translateStatus -Path "SyncedAt")
                $itemsCount = Get-Poe1CnToolSummaryCount -Object $translateStatus -Name "ItemsCount"
                $statsCount = Get-Poe1CnToolSummaryCount -Object $translateStatus -Name "StatsCount"
                $translateText = (Get-Poe1CnToolLabel -Key "translateSynced") + " " + $syncedAt + "  |  " +
                    (Get-Poe1CnToolLabel -Key "translateItems") + " " + [string]$itemsCount + "  |  " +
                    (Get-Poe1CnToolLabel -Key "translateStats") + " " + [string]$statsCount
                $csvOk = Get-Poe1CnProp -Object $translateStatus -Path "CsvOk"
                if ($csvOk -eq $true) {
                    $translateText = $translateText + "  |  " + (Get-Poe1CnToolLabel -Key "csvOk")
                } else {
                    $translateText = $translateText + "  |  " + (Get-Poe1CnToolLabel -Key "csvMissing")
                }
            }
        } catch {
            $translateText = (Get-Poe1CnToolLabel -Key "unknownWord") + ": " + $_.Exception.Message
        }
    }
    if ($null -ne (Get-Command Get-Poe1CnUnknownSummary -ErrorAction SilentlyContinue)) {
        try {
            $unknownSummary = Get-Poe1CnUnknownSummary -Root $script:ToolRoot
            $unknownTotal = 0
            $countsObject = Get-Poe1CnProp -Object $unknownSummary -Path "Counts"
            if ($null -ne $countsObject) {
                if ($countsObject -is [System.Collections.IDictionary]) {
                    foreach ($countKey in $countsObject.Keys) {
                        $unknownTotal += [int]$countsObject[$countKey]
                    }
                } else {
                    foreach ($countProperty in $countsObject.PSObject.Properties) {
                        if ($null -ne $countProperty.Value) { $unknownTotal += [int]$countProperty.Value }
                    }
                }
            }
            $unknownText = (Get-Poe1CnToolLabel -Key "unknownPending") + " " + [string]$unknownTotal + " " +
                (Get-Poe1CnToolLabel -Key "itemsUnit")
        } catch {
            $unknownText = (Get-Poe1CnToolLabel -Key "unknownWord") + ": " + $_.Exception.Message
        }
    } elseif ($translateInstalled -and $null -ne $translateStatus) {
        $unknownCountValue = Get-Poe1CnProp -Object $translateStatus -Path "UnknownCount"
        if ($null -ne $unknownCountValue) {
            $unknownText = (Get-Poe1CnToolLabel -Key "unknownPending") + " " + [string]$unknownCountValue + " " +
                (Get-Poe1CnToolLabel -Key "itemsUnit")
        } else {
            $unknownText = Get-Poe1CnToolLabel -Key "unknownWord"
        }
    }
    Set-Poe1CnToolStatusValue -Key "translate" -Value $translateText
    Set-Poe1CnToolStatusValue -Key "unknown" -Value $unknownText

    # ---- POESESSID --------------------------------------------------------
    $sessionText = $notInstalledPrefix + (Get-Poe1CnToolLabel -Key "moduleSession") + $notInstalledSuffix
    if ($null -ne (Get-Command Get-Poe1CnSessionInfo -ErrorAction SilentlyContinue)) {
        try {
            $sessionInfo = Get-Poe1CnSessionInfo -Root $script:ToolRoot
            if ([bool](Get-Poe1CnProp -Object $sessionInfo -Path "HasPoesessid")) {
                $sessionText = Get-Poe1CnToolLabel -Key "configured"
                $hoursLeft = Get-Poe1CnProp -Object $sessionInfo -Path "HoursLeft"
                if ($null -ne $hoursLeft) {
                    $sessionText = $sessionText + "  |  " + (Get-Poe1CnToolLabel -Key "tokenLeft") + " " +
                        [string]$hoursLeft + " " + (Get-Poe1CnToolLabel -Key "hoursUnit")
                }
            } else {
                $sessionText = (Get-Poe1CnToolLabel -Key "notConfigured") + "  |  " + (Get-Poe1CnToolLabel -Key "noPoessidHint")
            }
        } catch {
            $sessionText = (Get-Poe1CnToolLabel -Key "unknownWord") + ": " + $_.Exception.Message
        }
    }
    Set-Poe1CnToolStatusValue -Key "session" -Value $sessionText

    # ---- warehouse --------------------------------------------------------
    $warehouseText = $notInstalledPrefix + (Get-Poe1CnToolLabel -Key "moduleWarehouse") + $notInstalledSuffix
    if ($null -ne (Get-Command Get-Poe1CnWarehouseStatus -ErrorAction SilentlyContinue)) {
        try {
            $warehouseStatus = Get-Poe1CnWarehouseStatus -Root $script:ToolRoot
            $itemsCount = Get-Poe1CnToolSummaryCount -Object $warehouseStatus -Name "Items"
            $eventsCount = Get-Poe1CnToolSummaryCount -Object $warehouseStatus -Name "Events"
            $snapshotsCount = Get-Poe1CnToolSummaryCount -Object $warehouseStatus -Name "Snapshots"
            $warehouseText = (Get-Poe1CnToolLabel -Key "warehouseItems") + " " + [string]$itemsCount + " " +
                (Get-Poe1CnToolLabel -Key "rowsUnit") + "  |  " +
                (Get-Poe1CnToolLabel -Key "warehouseEvents") + " " + [string]$eventsCount + " " +
                (Get-Poe1CnToolLabel -Key "rowsUnit") + "  |  " +
                (Get-Poe1CnToolLabel -Key "warehouseSnapshots") + " " + [string]$snapshotsCount + " " +
                (Get-Poe1CnToolLabel -Key "snapshotsUnit")
            $dbSize = Get-Poe1CnProp -Object $warehouseStatus -Path "DbSize"
            $dbValue = 0
            if ($null -ne $dbSize) { $dbValue = $dbSize }
            if ([double]$dbValue -gt 0) {
                $warehouseText = $warehouseText + "  |  " + (Get-Poe1CnToolLabel -Key "warehouseDb") + " " +
                    (Format-Poe1CnToolSize -Bytes $dbValue)
            } else {
                $warehouseText = $warehouseText + "  |  " + (Get-Poe1CnToolLabel -Key "warehouseDbMissing")
            }
        } catch {
            $warehouseText = (Get-Poe1CnToolLabel -Key "unknownWord") + ": " + $_.Exception.Message
        }
    }
    Set-Poe1CnToolStatusValue -Key "warehouse" -Value $warehouseText
}

# ---------------------------------------------------------------------------
# Background verb jobs
# ---------------------------------------------------------------------------

function Update-Poe1CnToolJobOutput {
    <#
    .SYNOPSIS
        Stream the bytes appended to the job output file into the log area.
    #>
    [CmdletBinding()]
    param()
    $path = $script:ToolJobOutputPath
    if ([string]::IsNullOrEmpty($path)) { return }
    if (-not [IO.File]::Exists($path)) { return }
    $bytes = $null
    $stream = $null
    try {
        $stream = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $memory = New-Object System.IO.MemoryStream
        try {
            $stream.CopyTo($memory)
            $bytes = $memory.ToArray()
        } finally {
            $memory.Dispose()
        }
    } catch {
        return
    } finally {
        if ($null -ne $stream) {
            try { $stream.Dispose() } catch { }
        }
    }
    if ($null -eq $bytes -or $bytes.Length -eq 0) { return }
    $encoding = Get-Poe1CnToolConsoleEncoding
    $text = $encoding.GetString($bytes)
    if ($text.Length -le $script:ToolJobShownChars) { return }
    $chunk = $text.Substring($script:ToolJobShownChars)
    $script:ToolJobShownChars = $text.Length
    Add-Poe1CnToolLogRaw -Text $chunk
}

function Update-Poe1CnToolJobTick {
    <#
    .SYNOPSIS
        WinForms timer tick: pump job output and detect process exit.
    #>
    [CmdletBinding()]
    param()
    if (-not $script:ToolJobRunning) {
        if ($null -ne $script:ToolTimer) { $script:ToolTimer.Stop() }
        return
    }
    Update-Poe1CnToolJobOutput
    $exited = $true
    if ($null -ne $script:ToolProcess) {
        try { $exited = $script:ToolProcess.HasExited } catch { $exited = $true }
    }
    if (-not $exited) { return }
    Update-Poe1CnToolJobOutput
    $exitCode = $null
    try { $exitCode = $script:ToolProcess.ExitCode } catch { $exitCode = $null }
    try { $script:ToolProcess.Dispose() } catch { }
    $script:ToolProcess = $null
    $script:ToolJobRunning = $false
    if ($null -ne $script:ToolTimer) { $script:ToolTimer.Stop() }
    $outputPath = $script:ToolJobOutputPath
    $wrapperPath = $script:ToolJobWrapperPath
    $jobKind = $script:ToolJobKind
    $exitText = "?"
    if ($null -ne $exitCode) { $exitText = [string]$exitCode }
    if ($null -ne $exitCode -and $exitCode -ne 0) {
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "statusFailed") + " " + $exitText)
        Set-Poe1CnToolBusy -Busy $false
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text (
            (Get-Poe1CnToolLabel -Key "jobFailedBody") + $exitText + (Get-Poe1CnToolLabel -Key "checkLogHint"))
    } else {
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "statusDone") + " " + $exitText)
        Set-Poe1CnToolBusy -Busy $false
        if ($jobKind -eq "import") { Show-Poe1CnToolImportResult }
    }
    $script:ToolJobLabel = ""
    $script:ToolJobKind = "verb"
    $script:ToolJobOutputPath = ""
    $script:ToolJobWrapperPath = ""
    $script:ToolJobShownChars = 0
    Update-Poe1CnToolStatus
    try {
        if (-not [string]::IsNullOrEmpty($outputPath) -and [IO.File]::Exists($outputPath)) {
            Remove-Item -LiteralPath $outputPath -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    try {
        if (-not [string]::IsNullOrEmpty($wrapperPath) -and [IO.File]::Exists($wrapperPath)) {
            Remove-Item -LiteralPath $wrapperPath -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Show-Poe1CnToolImportResult {
    <#
    .SYNOPSIS
        Log + message box the newest snapshot after a background import job.
    #>
    [CmdletBinding()]
    param()
    $latest = $null
    try {
        if ($null -ne (Get-Command Get-Poe1CnLatestSnapshot -ErrorAction SilentlyContinue)) {
            $latest = Get-Poe1CnLatestSnapshot -Root $script:ToolRoot
        }
    } catch {
        $latest = $null
    }
    $message = Get-Poe1CnToolLabel -Key "importOkBody"
    if ($null -ne $latest) {
        $snapshotId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $latest -Path "snapshotId")
        $counts = Get-Poe1CnProp -Object $latest -Path "counts"
        $countLine = (Get-Poe1CnToolLabel -Key "importSummaryCounts") + " " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "equipment") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "inventory") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "treeJewels") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "stashItems") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "stashTabs")
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "importOkBody") + " " + $snapshotId + "  (" + $countLine + ")")
        $message = $message + " " + $snapshotId + [Environment]::NewLine + $countLine
    }
    Show-Poe1CnToolMessage -TitleKey "importOkTitle" -Text $message
}

function Test-Poe1CnToolImportVerb {
    <#
    .SYNOPSIS
        $true when PoE1CN.ps1 has an "import" verb (CONTRACT 20) so the GUI can
        run the import in the background instead of blocking the UI.
    #>
    [CmdletBinding()]
    param()
    if (-not [IO.File]::Exists($script:ToolEntryScript)) { return $false }
    try {
        $entryText = [IO.File]::ReadAllText($script:ToolEntryScript, [Text.Encoding]::UTF8)
        if ($entryText -match '(?im)^\s*"import"\s*\{') { return $true }
    } catch {
        return $false
    }
    return $false
}

function Start-Poe1CnToolJob {
    <#
    .SYNOPSIS
        Run one PoE1CN.ps1 verb in a background process and stream its output.
    .DESCRIPTION
        The child is launched through a small .cmd wrapper:
            powershell -NoProfile -ExecutionPolicy Bypass -File PoE1CN.ps1 <verb> > <temp log> 2>&1
        so output can be streamed while the UI stays responsive.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [ValidateSet("verb", "import")][string]$Kind = "verb"
    )
    if ($script:ToolJobRunning) {
        Show-Poe1CnToolMessage -TitleKey "infoTitle" -Text (Get-Poe1CnToolLabel -Key "busyBody")
        return
    }
    if (-not [IO.File]::Exists($script:ToolEntryScript)) {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text (
            (Get-Poe1CnToolLabel -Key "errRootMissing") + " " + $script:ToolEntryScript)
        return
    }
    $tempDir = Join-Path $script:ToolRoot ".tmp"
    try {
        if (-not [IO.Directory]::Exists($tempDir)) { [void][IO.Directory]::CreateDirectory($tempDir) }
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
        return
    }
    $jobId = [Guid]::NewGuid().ToString("N")
    $outputPath = Join-Path $tempDir ("tool-job-" + $jobId + ".log")
    $wrapperPath = Join-Path $tempDir ("tool-job-" + $jobId + ".cmd")
    $argumentText = ""
    $argumentParts = New-Object System.Collections.ArrayList
    foreach ($argument in $Arguments) {
        $value = [string]$argument
        if ($value.IndexOf(" ") -ge 0 -or $value.IndexOf('"') -ge 0) {
            $value = '"' + $value.Replace('"', '\"') + '"'
        }
        [void]$argumentParts.Add($value)
    }
    if ($argumentParts.Count -gt 0) { $argumentText = @($argumentParts) -join " " }
    $commandLine = '"' + (Get-Poe1CnToolPowerShellExe) + '" -NoProfile -ExecutionPolicy Bypass -File "' +
        $script:ToolEntryScript + '"'
    if ($argumentText.Length -gt 0) { $commandLine = $commandLine + " " + $argumentText }
    $wrapperText = "@echo off" + "`r`n" + $commandLine + ' > "' + $outputPath + '" 2>&1' + "`r`n" + "exit /b %errorlevel%" + "`r`n"
    try {
        [IO.File]::WriteAllText($wrapperPath, $wrapperText, [Text.Encoding]::ASCII)
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
        return
    }
    $comspec = $env:ComSpec
    if ([string]::IsNullOrEmpty($comspec)) { $comspec = Join-Path $env:windir "System32\cmd.exe" }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $comspec
    $psi.Arguments = '/c ""' + $wrapperPath + '""'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $script:ToolRoot
    try {
        $process = [System.Diagnostics.Process]::Start($psi)
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
        try { Remove-Item -LiteralPath $wrapperPath -Force -ErrorAction SilentlyContinue } catch { }
        return
    }
    $script:ToolProcess = $process
    $script:ToolJobRunning = $true
    $script:ToolJobOutputPath = $outputPath
    $script:ToolJobWrapperPath = $wrapperPath
    $script:ToolJobShownChars = 0
    $script:ToolJobLabel = $Label
    $script:ToolJobKind = $Kind
    Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "jobStarted") + ": " + $Label)
    Add-Poe1CnToolLogRaw -Text ("  " + $commandLine + [Environment]::NewLine)
    Set-Poe1CnToolBusy -Busy $true -Label $Label
    if ($null -ne $script:ToolTimer) { $script:ToolTimer.Start() }
}

# ---------------------------------------------------------------------------
# Simple actions
# ---------------------------------------------------------------------------

function Open-Poe1CnToolLatestReport {
    <#
    .SYNOPSIS
        Open the newest HTML report in reports/ (or explain that none exists).
    #>
    [CmdletBinding()]
    param()
    $reportsDir = Join-Path $script:ToolRoot "reports"
    $reportFile = $null
    try {
        $reportFile = Get-ChildItem -LiteralPath $reportsDir -Filter "*.html" -File -ErrorAction SilentlyContinue |
            Sort-Object -Property LastWriteTime -Descending | Select-Object -First 1
    } catch {
        $reportFile = $null
    }
    if ($null -eq $reportFile) {
        Show-Poe1CnToolMessage -TitleKey "infoTitle" -Text (Get-Poe1CnToolLabel -Key "errNoReport")
        return
    }
    try {
        Start-Process -FilePath $reportFile.FullName
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "reportOpened") + " " + $reportFile.FullName)
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
    }
}

function Open-Poe1CnToolBookmarkletPage {
    <#
    .SYNOPSIS
        Generate the browser-export bookmarklet page and open it in the browser.
    #>
    [CmdletBinding()]
    param()
    if ($null -eq (Get-Command New-Poe1CnBookmarkletPage -ErrorAction SilentlyContinue)) {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text (
            (Get-Poe1CnToolLabel -Key "errMissingModule") + " " + (Get-Poe1CnToolLabel -Key "moduleBrowser"))
        return
    }
    try {
        $result = New-Poe1CnBookmarkletPage -Root $script:ToolRoot
        Start-Process -FilePath $result.Path
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "bookmarkletOpened") + " " + $result.Path)
    } catch {
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "errorTitle") + ": " + $_.Exception.Message)
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
    }
}

function Import-Poe1CnToolBundleFile {
    <#
    .SYNOPSIS
        Pick a browser export bundle and import it as a snapshot.
    .DESCRIPTION
        Runs in the background through the PoE1CN.ps1 "import" verb when that
        verb exists (the UI keeps streaming the log); otherwise falls back to an
        in-process call of Import-Poe1CnBrowserExport.
    #>
    [CmdletBinding()]
    param()
    if ($null -eq (Get-Command Import-Poe1CnBrowserExport -ErrorAction SilentlyContinue)) {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text (
            (Get-Poe1CnToolLabel -Key "errMissingModule") + " " + (Get-Poe1CnToolLabel -Key "moduleBrowser"))
        return
    }
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = Get-Poe1CnToolLabel -Key "importDialogTitle"
    $dialog.Filter = Get-Poe1CnToolLabel -Key "importFilter"
    $dialog.CheckFileExists = $true
    $dialog.Multiselect = $false
    if (-not [string]::IsNullOrEmpty($script:ToolLastImportDir) -and [IO.Directory]::Exists($script:ToolLastImportDir)) {
        $dialog.InitialDirectory = $script:ToolLastImportDir
    }
    $dialogResult = [System.Windows.Forms.DialogResult]::Cancel
    if ($null -ne $script:ToolForm) {
        $dialogResult = $dialog.ShowDialog($script:ToolForm)
    } else {
        $dialogResult = $dialog.ShowDialog()
    }
    if ($dialogResult -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $path = $dialog.FileName
    $script:ToolLastImportDir = [IO.Path]::GetDirectoryName($path)
    if (Test-Poe1CnToolImportVerb) {
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "importRunning") + " " + $path)
        Start-Poe1CnToolJob -Label (Get-Poe1CnToolLabel -Key "importRunning") -Kind "import" -Arguments @("import", "-Path", $path)
        return
    }
    Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "importRunning") + " " + $path)
    $oldCursor = $null
    try {
        if ($null -ne $script:ToolForm) {
            $oldCursor = $script:ToolForm.Cursor
            $script:ToolForm.UseWaitCursor = $true
            $script:ToolForm.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        }
        $summary = Import-Poe1CnBrowserExport -Root $script:ToolRoot -Path $path
        $counts = Get-Poe1CnProp -Object $summary -Path "counts"
        $snapshotId = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $summary -Path "snapshotId")
        $countLine = (Get-Poe1CnToolLabel -Key "importSummaryCounts") + " " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "equipment") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "inventory") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "treeJewels") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "stashItems") + " / " +
            [string](Get-Poe1CnToolSummaryCount -Object $counts -Name "stashTabs")
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "importOkBody") + " " + $snapshotId + "  (" + $countLine + ")")
        Update-Poe1CnToolStatus
        Show-Poe1CnToolMessage -TitleKey "importOkTitle" -Text (
            (Get-Poe1CnToolLabel -Key "importOkBody") + " " + $snapshotId + [Environment]::NewLine + $countLine)
    } catch {
        $message = $_.Exception.Message
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "importFailedTitle") + ": " + $message)
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "importFailedTitle" -Text (
            (Get-Poe1CnToolLabel -Key "importFailedTitle") + [Environment]::NewLine + $message)
    } finally {
        if ($null -ne $script:ToolForm -and $null -ne $oldCursor) {
            $script:ToolForm.UseWaitCursor = $false
            $script:ToolForm.Cursor = $oldCursor
        }
    }
}

function Open-Poe1CnToolDataDir {
    <#
    .SYNOPSIS
        Open the data directory in Explorer.
    #>
    [CmdletBinding()]
    param()
    $dataDir = Join-Path $script:ToolRoot "data"
    if (-not [IO.Directory]::Exists($dataDir)) {
        try {
            [void][IO.Directory]::CreateDirectory($dataDir)
        } catch {
            Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text (
                (Get-Poe1CnToolLabel -Key "errRootMissing") + " " + $dataDir)
            return
        }
    }
    try {
        Start-Process -FilePath "explorer.exe" -ArgumentList ('"' + $dataDir + '"')
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "dataOpened") + " " + $dataDir)
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
    }
}

function Get-Poe1CnToolConfig {
    <#
    .SYNOPSIS
        Read config.json (returns $null when unavailable).
    #>
    [CmdletBinding()]
    param()
    if (-not [IO.File]::Exists($script:ToolConfigPath)) { return $null }
    try {
        if ($null -ne (Get-Command Read-Poe1CnJson -ErrorAction SilentlyContinue)) {
            return (Read-Poe1CnJson -Path $script:ToolConfigPath)
        }
        return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($script:ToolConfigPath, [Text.Encoding]::UTF8)))
    } catch {
        return $null
    }
}

function Open-Poe1CnToolPob {
    <#
    .SYNOPSIS
        Launch the PoB executable configured as pobExe in config.json.
    #>
    [CmdletBinding()]
    param()
    $config = Get-Poe1CnToolConfig
    $pobExe = ""
    if ($null -ne $config) {
        $pobExe = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $config -Path "pobExe")
    }
    if ($pobExe.Length -eq 0) {
        Show-Poe1CnToolMessage -TitleKey "infoTitle" -Text (Get-Poe1CnToolLabel -Key "errNoPobConfig")
        return
    }
    if (-not [IO.File]::Exists($pobExe)) {
        Show-Poe1CnToolMessage -Icon "Warning" -TitleKey "warnTitle" -Text (
            (Get-Poe1CnToolLabel -Key "errPobMissing") + [Environment]::NewLine + $pobExe)
        return
    }
    try {
        Start-Process -FilePath $pobExe
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "pobOpened") + " " + $pobExe)
    } catch {
        Show-Poe1CnToolMessage -Icon "Error" -TitleKey "errorTitle" -Text $_.Exception.Message
    }
}

function Invoke-Poe1CnToolAction {
    <#
    .SYNOPSIS
        Dispatch one tool-window button action.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Action)
    switch ($Action) {
        "refresh-status" {
            Update-Poe1CnToolStatus
        }
        "update" {
            Start-Poe1CnToolJob -Label (Get-Poe1CnToolLabel -Key "btnUpdate") -Arguments @("update")
        }
        "sync-translate" {
            Start-Poe1CnToolJob -Label (Get-Poe1CnToolLabel -Key "btnSyncTranslate") -Arguments @("sync-translate")
        }
        "open-report" {
            Open-Poe1CnToolLatestReport
        }
        "bookmarklet" {
            Open-Poe1CnToolBookmarkletPage
        }
        "import-bundle" {
            Import-Poe1CnToolBundleFile
        }
        "export-csv" {
            Start-Poe1CnToolJob -Label (Get-Poe1CnToolLabel -Key "btnExportCsv") -Arguments @("warehouse", "-ExportCsv")
        }
        "rebuild-db" {
            Start-Poe1CnToolJob -Label (Get-Poe1CnToolLabel -Key "btnRebuildDb") -Arguments @("warehouse", "-RebuildDb")
        }
        "open-data" {
            Open-Poe1CnToolDataDir
        }
        "open-pob" {
            Open-Poe1CnToolPob
        }
        default {
            # unknown action: ignore
        }
    }
}

# ---------------------------------------------------------------------------
# Window construction
# ---------------------------------------------------------------------------

function New-Poe1CnToolForm {
    <#
    .SYNOPSIS
        Build the main tool window (status rows, action buttons, log area).
    #>
    [CmdletBinding()]
    param()
    $form = New-Object System.Windows.Forms.Form
    $form.Text = Get-Poe1CnToolLabel -Key "windowTitle"
    $form.StartPosition = "CenterScreen"
    $form.Size = New-Object System.Drawing.Size(1020, 760)
    $form.MinimumSize = New-Object System.Drawing.Size(900, 640)
    $form.Font = New-Object System.Drawing.Font -ArgumentList @("Microsoft YaHei UI", [float]9)
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Font
    $script:ToolForm = $form

    $root = New-Object System.Windows.Forms.TableLayoutPanel
    $root.Dock = "Fill"
    $root.ColumnCount = 1
    $root.RowCount = 3
    $root.Padding = New-Object System.Windows.Forms.Padding(6)
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, [float]196)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, [float]204)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, [float]100)))

    # ---- status group ------------------------------------------------------
    $statusGroup = New-Object System.Windows.Forms.GroupBox
    $statusGroup.Text = Get-Poe1CnToolLabel -Key "statusGroup"
    $statusGroup.Dock = "Fill"
    $statusGroup.Padding = New-Object System.Windows.Forms.Padding(10)
    $statusTable = New-Object System.Windows.Forms.TableLayoutPanel
    $statusTable.Dock = "Fill"
    $statusTable.ColumnCount = 2
    $statusTable.RowCount = 6
    [void]$statusTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, [float]112)))
    [void]$statusTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, [float]100)))
    for ($rowNumber = 0; $rowNumber -lt 6; $rowNumber++) {
        [void]$statusTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, [float]27)))
    }
    $statusRows = @(
        @{ Key = "lastFetch"; LabelKey = "statusLastFetch" },
        @{ Key = "snapshots"; LabelKey = "statusSnapshots" },
        @{ Key = "translate"; LabelKey = "statusTranslate" },
        @{ Key = "unknown"; LabelKey = "statusUnknown" },
        @{ Key = "session"; LabelKey = "statusSession" },
        @{ Key = "warehouse"; LabelKey = "statusWarehouse" }
    )
    $rowIndex = 0
    foreach ($statusRow in $statusRows) {
        $caption = New-Object System.Windows.Forms.Label
        $caption.Text = Get-Poe1CnToolLabel -Key $statusRow.LabelKey
        $caption.Dock = "Fill"
        $caption.TextAlign = "MiddleLeft"
        $caption.UseMnemonic = $false
        $caption.Font = New-Object System.Drawing.Font -ArgumentList @($form.Font, [System.Drawing.FontStyle]::Bold)
        $value = New-Object System.Windows.Forms.Label
        $value.Text = ""
        $value.Dock = "Fill"
        $value.TextAlign = "MiddleLeft"
        $value.AutoEllipsis = $true
        $value.UseMnemonic = $false
        $value.ForeColor = [System.Drawing.Color]::FromArgb(20, 40, 70)
        $statusTable.Controls.Add($caption, 0, $rowIndex)
        $statusTable.Controls.Add($value, 1, $rowIndex)
        $script:ToolStatusLabels[$statusRow.Key] = $value
        $rowIndex++
    }
    $statusGroup.Controls.Add($statusTable)

    # ---- actions group -----------------------------------------------------
    $actionsGroup = New-Object System.Windows.Forms.GroupBox
    $actionsGroup.Text = Get-Poe1CnToolLabel -Key "actionsGroup"
    $actionsGroup.Dock = "Fill"
    $actionsGroup.Padding = New-Object System.Windows.Forms.Padding(10)
    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Dock = "Fill"
    $flow.AutoScroll = $true
    $flow.Padding = New-Object System.Windows.Forms.Padding(4)
    $actions = @(
        @{ Tag = "update"; LabelKey = "btnUpdate" },
        @{ Tag = "sync-translate"; LabelKey = "btnSyncTranslate" },
        @{ Tag = "open-report"; LabelKey = "btnOpenReport" },
        @{ Tag = "bookmarklet"; LabelKey = "btnBookmarklet" },
        @{ Tag = "import-bundle"; LabelKey = "btnImport" },
        @{ Tag = "export-csv"; LabelKey = "btnExportCsv" },
        @{ Tag = "rebuild-db"; LabelKey = "btnRebuildDb" },
        @{ Tag = "open-data"; LabelKey = "btnOpenData" },
        @{ Tag = "open-pob"; LabelKey = "btnOpenPob" }
    )
    foreach ($actionInfo in $actions) {
        $button = New-Object System.Windows.Forms.Button
        $button.Text = Get-Poe1CnToolLabel -Key $actionInfo.LabelKey
        $button.Tag = $actionInfo.Tag
        $button.Size = New-Object System.Drawing.Size(200, 32)
        $button.Margin = New-Object System.Windows.Forms.Padding(5)
        $button.UseVisualStyleBackColor = $true
        $button.Add_Click({ param($sender, $eventArgs) Invoke-Poe1CnToolAction -Action ([string]$sender.Tag) })
        [void]$flow.Controls.Add($button)
        [void]$script:ToolActionButtons.Add($button)
    }
    $actionsGroup.Controls.Add($flow)

    # ---- log group ---------------------------------------------------------
    $logGroup = New-Object System.Windows.Forms.GroupBox
    $logGroup.Text = Get-Poe1CnToolLabel -Key "logGroup"
    $logGroup.Dock = "Fill"
    $logGroup.Padding = New-Object System.Windows.Forms.Padding(10)
    $logTable = New-Object System.Windows.Forms.TableLayoutPanel
    $logTable.Dock = "Fill"
    $logTable.ColumnCount = 1
    $logTable.RowCount = 2
    [void]$logTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, [float]34)))
    [void]$logTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, [float]100)))
    $logToolbar = New-Object System.Windows.Forms.FlowLayoutPanel
    $logToolbar.Dock = "Fill"
    $logToolbar.FlowDirection = [System.Windows.Forms.FlowDirection]::RightToLeft
    $logToolbar.WrapContents = $false
    $clearButton = New-Object System.Windows.Forms.Button
    $clearButton.Text = Get-Poe1CnToolLabel -Key "btnClearLog"
    $clearButton.Size = New-Object System.Drawing.Size(96, 26)
    $clearButton.Margin = New-Object System.Windows.Forms.Padding(4)
    $clearButton.Add_Click({
        param($sender, $eventArgs)
        if ($null -ne $script:ToolLogBox) {
            $script:ToolLogBox.Clear()
            Add-Poe1CnToolLog -Text (Get-Poe1CnToolLabel -Key "logCleared")
        }
    })
    $refreshButton = New-Object System.Windows.Forms.Button
    $refreshButton.Text = Get-Poe1CnToolLabel -Key "btnRefresh"
    $refreshButton.Size = New-Object System.Drawing.Size(96, 26)
    $refreshButton.Margin = New-Object System.Windows.Forms.Padding(4)
    $refreshButton.Add_Click({ param($sender, $eventArgs) Update-Poe1CnToolStatus })
    [void]$logToolbar.Controls.Add($clearButton)
    [void]$logToolbar.Controls.Add($refreshButton)
    $logBox = New-Object System.Windows.Forms.TextBox
    $logBox.Multiline = $true
    $logBox.ReadOnly = $true
    $logBox.ScrollBars = "Vertical"
    $logBox.WordWrap = $false
    $logBox.Dock = "Fill"
    $logBox.Font = New-Object System.Drawing.Font -ArgumentList @("Consolas", [float]9)
    $logBox.BackColor = [System.Drawing.Color]::FromArgb(250, 251, 253)
    $script:ToolLogBox = $logBox
    $logTable.Controls.Add($logToolbar, 0, 0)
    $logTable.Controls.Add($logBox, 0, 1)
    $logGroup.Controls.Add($logTable)

    [void]$root.Controls.Add($statusGroup, 0, 0)
    [void]$root.Controls.Add($actionsGroup, 0, 1)
    [void]$root.Controls.Add($logGroup, 0, 2)

    $statusStrip = New-Object System.Windows.Forms.StatusStrip
    $script:ToolStatusStripLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
    $script:ToolStatusStripLabel.Text = Get-Poe1CnToolLabel -Key "statusReady"
    [void]$statusStrip.Items.Add($script:ToolStatusStripLabel)

    [void]$form.Controls.Add($root)
    [void]$form.Controls.Add($statusStrip)

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 350
    $timer.Add_Tick({ Update-Poe1CnToolJobTick })
    $script:ToolTimer = $timer

    $form.Add_Shown({
        Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "guiReadyLog") + " " + $script:ToolRoot)
        foreach ($moduleError in $script:ToolModuleErrors) {
            Add-Poe1CnToolLog -Text ((Get-Poe1CnToolLabel -Key "loadModuleFailed") + " " + [string]$moduleError)
        }
        Update-Poe1CnToolStatus
    })
    $form.Add_FormClosing({
        param($sender, $eventArgs)
        if ($script:ToolJobRunning -and $null -ne $script:ToolProcess) {
            $confirmed = Show-Poe1CnToolConfirm -Text (Get-Poe1CnToolLabel -Key "closingBody") -TitleKey "closingTitle"
            if (-not $confirmed) {
                $eventArgs.Cancel = $true
                return
            }
            try { $script:ToolProcess.Kill() } catch { }
        }
        if ($null -ne $script:ToolTimer) {
            $script:ToolTimer.Stop()
            $script:ToolTimer.Dispose()
            $script:ToolTimer = $null
        }
    })
    return $form
}

# ---------------------------------------------------------------------------
# Load WinForms and the pipeline modules (dot-source at script scope)
# ---------------------------------------------------------------------------

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
} catch {
    Write-Host ("ERROR: Windows Forms is not available: " + $_.Exception.Message)
    exit 1
}

$requiredModules = @("Util", "Api", "Store", "BrowserImport")
foreach ($moduleName in $requiredModules) {
    $modulePath = Join-Path (Join-Path $script:ToolRoot "lib") ($moduleName + ".ps1")
    if (-not [IO.File]::Exists($modulePath)) {
        [void]$script:ToolModuleErrors.Add(("lib/" + $moduleName + ".ps1") + " missing")
        continue
    }
    try {
        . $modulePath
        [void]$script:ToolLoadedModules.Add($moduleName)
    } catch {
        [void]$script:ToolModuleErrors.Add(("lib/" + $moduleName + ".ps1") + ": " + $_.Exception.Message)
    }
}
$optionalModules = @("Translate", "Warehouse", "Report", "Query", "PoB")
foreach ($moduleName in $optionalModules) {
    $modulePath = Join-Path (Join-Path $script:ToolRoot "lib") ($moduleName + ".ps1")
    if (-not [IO.File]::Exists($modulePath)) { continue }
    try {
        . $modulePath
        [void]$script:ToolLoadedModules.Add($moduleName)
    } catch {
        [void]$script:ToolModuleErrors.Add(("lib/" + $moduleName + ".ps1") + ": " + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

if ($NoGui) {
    $diagnosticForm = New-Poe1CnToolForm
    Write-Host ("OK title: " + $diagnosticForm.Text)
    Write-Host ("OK buttons: " + [string]$script:ToolActionButtons.Count)
    Write-Host ("OK modules: " + (@($script:ToolLoadedModules) -join ","))
    Update-Poe1CnToolStatus
    foreach ($statusKey in @("lastFetch", "snapshots", "translate", "unknown", "session", "warehouse")) {
        $statusText = ""
        if ($script:ToolStatusLabels.ContainsKey($statusKey)) {
            $statusText = [string]$script:ToolStatusLabels[$statusKey].Text
        }
        Write-Host ("status " + $statusKey + " = " + $statusText)
    }
    $diagnosticForm.Dispose()
    exit 0
}

[System.Windows.Forms.Application]::EnableVisualStyles()
$toolForm = New-Poe1CnToolForm
[System.Windows.Forms.Application]::Run($toolForm)
