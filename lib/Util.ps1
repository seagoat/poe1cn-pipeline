# PoE1 CN data pipeline - shared utilities
# Owner: Lead. ASCII only (must stay PS 5.1 safe).
# Dot-source this file before Api.ps1 / Store.ps1 / Report.ps1 / Query.ps1.

$ErrorActionPreference = "Stop"

function Write-Poe1CnLog {
    <#
    .SYNOPSIS
        Append one line to logs/poe1cn-yyyyMMdd.log and echo it to the console.
    .PARAMETER Root
        Pipeline root directory (e.g. ...\_bdanalysis\poe1_cn).
    .PARAMETER Message
        Message text. Keep it ASCII (logs are UTF8 no BOM).
    .PARAMETER Level
        Info | Warn | Error.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet("Info", "Warn", "Error")][string]$Level = "Info",
        [switch]$NoConsole
    )
    $line = "[{0}] [{1}] {2}" -f (Get-Date).ToString("yyyy-MM-dd HH:mm:ss"), $Level, $Message
    try {
        $logDir = Join-Poe1CnPath -Root $Root -Relative "logs"
        if (-not [IO.Directory]::Exists($logDir)) { [void][IO.Directory]::CreateDirectory($logDir) }
        $logPath = Join-Path -Path $logDir -ChildPath ((Get-Date).ToString("yyyyMMdd") + ".log")
        [IO.File]::AppendAllText($logPath, $line + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        # logging must never throw
    }
    if ($NoConsole) { return }
    switch ($Level) {
        "Warn"  { Write-Host $line -ForegroundColor Yellow }
        "Error" { Write-Host $line -ForegroundColor Red }
        default { Write-Host $line }
    }
}

function Join-Poe1CnPath {
    <#
    .SYNOPSIS
        Combine a root directory with a relative path, normalising separators.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Relative
    )
    $rel = $Relative.Replace("/", [string][IO.Path]::DirectorySeparatorChar).Replace("\\", [string][IO.Path]::DirectorySeparatorChar)
    return [IO.Path]::Combine($Root.TrimEnd("\", "/"), $rel)
}

function New-Poe1CnTimestamp {
    <#
    .SYNOPSIS
        Timestamp in local time. Format "id" -> yyyyMMdd-HHmmss, "iso" -> yyyy-MM-ddTHH:mm:sszzz.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet("id", "iso")][string]$Format = "id"
    )
    if ($Format -eq "iso") {
        return (Get-Date).ToString("yyyy-MM-ddTHH:mm:sszzz")
    }
    return (Get-Date).ToString("yyyyMMdd-HHmmss")
}

function Get-Poe1CnNowIso {
    <#
    .SYNOPSIS
        Current local time as ISO 8601 with offset.
    #>
    [CmdletBinding()]
    param()
    return (Get-Date).ToString("yyyy-MM-ddTHH:mm:sszzz")
}

function Test-Poe1CnProp {
    <#
    .SYNOPSIS
        Return $true when the object has the given property/key.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($Object -eq $null) { return $false }
    if ($Object -is [System.Collections.IDictionary]) { return $Object.Contains($Name) }
    if ($Object -is [psobject]) { return ($Object.PSObject.Properties.Match($Name).Count -gt 0) }
    return $false
}

function Get-Poe1CnProp {
    <#
    .SYNOPSIS
        Tolerant dotted-path property getter. Missing / non-container values return $null.
    .EXAMPLE
        Get-Poe1CnProp -Object $tab -Path "colour.r"
    #>
    [CmdletBinding()]
    param(
        $Object,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $current = $Object
    foreach ($segment in $Path.Split(".")) {
        if ($current -eq $null) { return $null }
        if ($segment -match "^\d+$") {
            $idx = [int]$segment
            if ($current -is [System.Array]) {
                if ($idx -lt 0 -or $idx -ge $current.Length) { return $null }
                $current = $current[$idx]
                continue
            }
            return $null
        }
        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($segment)) { return $null }
            $current = $current[$segment]
            continue
        }
        if ($current -is [psobject]) {
            $prop = $current.PSObject.Properties[$segment]
            if ($prop -eq $null) { return $null }
            $current = $prop.Value
            continue
        }
        return $null
    }
    return $current
}

function ConvertTo-Poe1CnUrlEncoded {
    <#
    .SYNOPSIS
        UTF-8 percent-encode a string, keeping A-Z a-z 0-9 . _ ~ - unescaped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $bytes) {
        $c = [char]$b
        if (($b -ge 65 -and $b -le 90) -or ($b -ge 97 -and $b -le 122) -or ($b -ge 48 -and $b -le 57) -or $b -eq 46 -or $b -eq 95 -or $b -eq 126 -or $b -eq 45) {
            [void]$sb.Append($c)
        } else {
            [void]$sb.AppendFormat("%{0:X2}", $b)
        }
    }
    return $sb.ToString()
}

function ConvertTo-Poe1CnJsonText {
    <#
    .SYNOPSIS
        Serialise an object to JSON text (optionally compact). Handles $null and top-level arrays.
    #>
    [CmdletBinding()]
    param(
        $Data,
        [switch]$Compress
    )
    if ($Data -eq $null) { return "null" }
    if ($Compress) {
        return (ConvertTo-Json -InputObject $Data -Depth 100 -Compress)
    }
    return (ConvertTo-Json -InputObject $Data -Depth 100)
}

function ConvertFrom-Poe1CnJsonText {
    <#
    .SYNOPSIS
        Parse JSON text tolerantly. Whitespace-only input returns $null.
        A top-level array is always returned as an array (guards against PS 5.1 single-element unrolling).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if ($Text -eq $null) { return $null }
    $trimmed = $Text.Trim()
    if ($trimmed.Length -eq 0) { return $null }
    $trimmed = $trimmed.TrimStart([char]0xFEFF)
    if ($trimmed.StartsWith("[")) {
        return @(ConvertFrom-Json -InputObject $trimmed)
    }
    return (ConvertFrom-Json -InputObject $trimmed)
}

function Read-Poe1CnJson {
    <#
    .SYNOPSIS
        Read a UTF-8 JSON file and parse it. Returns $null when the file does not exist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    if (-not [IO.File]::Exists($Path)) { return $null }
    $text = [IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return (ConvertFrom-Poe1CnJsonText -Text $text)
}

function Write-Poe1CnJson {
    <#
    .SYNOPSIS
        Write an object as UTF-8 (no BOM) JSON, creating parent directories as needed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        $Data,
        [switch]$Compress
    )
    $dir = [IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($dir) -and -not [IO.Directory]::Exists($dir)) {
        [void][IO.Directory]::CreateDirectory($dir)
    }
    $text = ConvertTo-Poe1CnJsonText -Data $Data -Compress:$Compress
    [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($false)))
    return $Path
}

function Get-Poe1CnSha256 {
    <#
    .SYNOPSIS
        SHA-256 hex (lowercase) of a UTF-8 string.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
}

function Get-Poe1CnSha256File {
    <#
    .SYNOPSIS
        SHA-256 hex (lowercase) of a file's raw bytes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [IO.File]::OpenRead($Path)
        $hash = $sha.ComputeHash($stream)
    } finally {
        if ($stream -ne $null) { $stream.Dispose() }
        $sha.Dispose()
    }
    return (($hash | ForEach-Object { $_.ToString("x2") }) -join "")
}
