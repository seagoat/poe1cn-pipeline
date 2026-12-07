# PoB source update / inspection helper (B line) + headless feasibility probe.
# Owner: pob-dev. ASCII only, PowerShell 5.1 compatible.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\pob-update.ps1
#       Fetch origin dev (read only), compare local vs remote, print versions
#       and the headless feasibility probe. Never merges anything.
#   powershell ... -File tools\pob-update.ps1 -Apply
#       Fast-forward local dev to origin/dev (only when it is a pure
#       fast-forward and the working tree is clean).
#   -DryRun   : same as the default (inspect only); exists for test scripts.
#   -Offline  : never touch the network (no git fetch).
#   -Json     : print a compact JSON result instead of the human report.
#
# Exit code is 0 when the inspection completed (even if an update is
# available), and 1 only for hard local errors (missing repo / git / manifest).

$ErrorActionPreference = "Stop"

function Write-Step([string]$Text) { Write-Host $Text }

function Get-ScriptRootApp {
    <#
    .SYNOPSIS
        Directory holding this script.
    #>
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    return (Get-Location).Path
}

function Invoke-GitText {
    <#
    .SYNOPSIS
        Run a git command in the given repo and return @{ Ok; Code; Text }.
    #>
    param([Parameter(Mandatory = $true)][string]$Repo, [Parameter(Mandatory = $true)][string[]]$Arguments)
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $output = & git -C $Repo @Arguments 2>&1
        $code = $LASTEXITCODE
    } catch {
        return @{ Ok = $false; Code = -1; Text = $_.Exception.Message }
    } finally {
        $ErrorActionPreference = $previous
    }
    $text = ($output | ForEach-Object { [string]$_ }) -join "`n"
    return @{ Ok = ($code -eq 0); Code = $code; Text = $text.Trim() }
}

function Get-CommandPathOrNull {
    <#
    .SYNOPSIS
        Resolve a command to its path, or $null when missing.
    #>
    param([Parameter(Mandatory = $true)][string]$Name)
    $cmd = Get-Command -Name $Name -ErrorAction SilentlyContinue
    if ($null -eq $cmd) { return $null }
    return [string]$cmd.Source
}

function Get-FirstVersionLine {
    <#
    .SYNOPSIS
        Return the first non-empty line of a text file ("" when missing).
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return "" }
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $t = $line.Trim()
        if ($t.Length -gt 0) { return $t }
    }
    return ""
}

function Get-ManifestVersion {
    <#
    .SYNOPSIS
        Read the Version number attribute of a PoB manifest.xml, or "".
    #>
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return "" }
    $text = [IO.File]::ReadAllText($Path)
    $m = [regex]::Match($text, '<Version\s+number="([^"]+)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return ""
}

function Get-LatestTreeDataVersion {
    <#
    .SYNOPSIS
        Find the highest TreeData/<version> directory in a PoB install.
    #>
    param([Parameter(Mandatory = $true)][string]$Repo)
    $treeDataRoot = [IO.Path]::Combine($Repo, "TreeData")
    if (-not [IO.Directory]::Exists($treeDataRoot)) {
        $treeDataRoot = [IO.Path]::Combine($Repo, "src", "TreeData")
    }
    if (-not [IO.Directory]::Exists($treeDataRoot)) {
        return @{ Root = $treeDataRoot; Version = ""; All = @() }
    }
    $dirs = @(Get-ChildItem -Path $treeDataRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d+_\d+' })
    $names = @($dirs | ForEach-Object { $_.Name })
    $best = ""
    $bestMajor = -1
    $bestMinor = -1
    foreach ($name in $names) {
        $m = [regex]::Match($name, '^(\d+)_(\d+)')
        if (-not $m.Success) { continue }
        $major = [int]$m.Groups[1].Value
        $minor = [int]$m.Groups[2].Value
        if ($major -gt $bestMajor -or ($major -eq $bestMajor -and $minor -gt $bestMinor)) {
            $bestMajor = $major
            $bestMinor = $minor
            $best = $name
        }
    }
    return @{ Root = $treeDataRoot; Version = $best; All = $names }
}

function Test-PythonLupa {
    <#
    .SYNOPSIS
        Check whether python is installed and whether the lupa module imports.
    #>
    param()
    $result = @{ Python = $null; PythonVersion = ""; Lupa = $false; LupaVersion = ""; Error = "" }
    $python = Get-CommandPathOrNull "python"
    if ($null -eq $python) { return $result }
    $result.Python = $python
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $version = & python --version 2>&1
        $result.PythonVersion = (($version | ForEach-Object { [string]$_ }) -join " ").Trim()
        $lupaCheck = & python -c "import lupa; print(lupa.__version__)" 2>&1
        if ($LASTEXITCODE -eq 0) {
            $result.Lupa = $true
            $result.LupaVersion = (($lupaCheck | ForEach-Object { [string]$_ }) -join " ").Trim()
        }
    } catch {
        $result.Error = $_.Exception.Message
    } finally {
        $ErrorActionPreference = $previous
    }
    return $result
}

function Find-LuaRuntimeFiles {
    <#
    .SYNOPSIS
        Look for CLI Lua/LuaJIT executables or embeddable lua DLLs under the
        given roots (no downloads, read only).
    #>
    param([string[]]$Roots)
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($root in $Roots) {
        if ([string]::IsNullOrEmpty($root) -or -not [IO.Directory]::Exists($root)) { continue }
        $files = @()
        try {
            $files = @(Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue -Include "luajit*.exe", "lua*.exe", "lua51.dll", "lua5*.dll")
        } catch {
            continue
        }
        foreach ($file in $files) { $found.Add([pscustomobject]@{ Path = $file.FullName; Name = $file.Name; Bytes = $file.Length }) }
    }
    return $found.ToArray()
}

function Get-HeadlessProbe {
    <#
    .SYNOPSIS
        Probe the machine for a way to run PoB's HeadlessWrapper.lua and give a
        concrete feasibility conclusion (never downloads anything).
    #>
    param([Parameter(Mandatory = $true)][string]$Repo, [string]$PortableDir)
    $probe = [ordered]@{}
    $probe.Luajit = Get-CommandPathOrNull "luajit"
    $probe.Lua = Get-CommandPathOrNull "lua"
    $probe.Lua51 = Get-CommandPathOrNull "lua51"
    $probe.Lua5 = Get-CommandPathOrNull "lua5.1"
    $probe.Python = Test-PythonLupa
    $searchRoots = @()
    if (-not [string]::IsNullOrEmpty($Repo)) { $searchRoots += $Repo }
    if (-not [string]::IsNullOrEmpty($PortableDir)) { $searchRoots += $PortableDir }
    $probe.RuntimeFiles = Find-LuaRuntimeFiles -Roots $searchRoots
    $probe.HeadlessWrapper = [IO.File]::Exists([IO.Path]::Combine($Repo, "src", "HeadlessWrapper.lua"))
    $probe.ChangesFile = [IO.File]::Exists([IO.Path]::Combine($Repo, "changelog.txt"))
    $cliAvailable = ($null -ne $probe.Luajit -or $null -ne $probe.Lua -or $null -ne $probe.Lua51 -or $null -ne $probe.Lua5 -or $probe.Python.Lupa)
    $notes = New-Object System.Collections.Generic.List[string]
    if (-not $probe.HeadlessWrapper) { $notes.Add("repo/src/HeadlessWrapper.lua missing (is -Repo correct?)") }
    if ($null -eq $probe.Luajit) { $notes.Add("no luajit executable on PATH") }
    if ($null -eq $probe.Lua -and $null -eq $probe.Lua51 -and $null -eq $probe.Lua5) { $notes.Add("no CLI lua interpreter on PATH") }
    if (-not $probe.Python.Lupa) {
        if ($null -ne $probe.Python.Python) {
            $notes.Add("python is installed but the lupa module is not (installing it would be a heavy dependency)")
        } else {
            $notes.Add("python is not installed")
        }
    }
    if ($probe.RuntimeFiles.Count -gt 0) {
        $names = @($probe.RuntimeFiles | ForEach-Object { $_.Name } | Sort-Object -Unique)
        $notes.Add("found lua runtime files: " + ($names -join ", ") + " (embedding DLLs / loader, not a CLI interpreter)")
    } else {
        $notes.Add("no LuaJIT/Lua runtime files found in the repo or the portable install")
    }
    $probe.Feasible = [bool]$cliAvailable
    $probe.Notes = $notes.ToArray()
    if ($cliAvailable) {
        $probe.Conclusion = "Headless run is possible: point a Lua 5.1/JIT interpreter at src/HeadlessWrapper.lua from the PathOfBuilding/src directory."
    } else {
        $probe.Conclusion = "Headless run is NOT possible with the currently installed toolchain (no LuaJIT/Lua CLI, no python lupa). Do not download unknown binaries; validate the exported build by opening it in the installed portable PoB instead."
    }
    return $probe
}

function Get-PobUpdateReport {
    <#
    .SYNOPSIS
        Build the full update/inspection report object.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        [string]$PortableDir,
        [switch]$Offline
    )
    $report = [ordered]@{}
    $gitPresent = $null -ne (Get-CommandPathOrNull "git")
    $report.GitPresent = $gitPresent
    $report.Repo = $Repo
    $report.RepoExists = [IO.Directory]::Exists($Repo)
    if (-not $report.RepoExists) {
        $report.Error = "PathOfBuilding repo not found: $Repo"
        return $report
    }
    $report.ManifestVersion = Get-ManifestVersion -Path ([IO.Path]::Combine($Repo, "manifest.xml"))
    $report.ChangelogVersion = Get-FirstVersionLine -Path ([IO.Path]::Combine($Repo, "changelog.txt"))
    $tree = Get-LatestTreeDataVersion -Repo $Repo
    $report.TreeDataRoot = $tree.Root
    $report.TreeDataLatest = $tree.Version
    $report.TreeDataVersions = $tree.Available
    if (-not $gitPresent) {
        $report.Error = "git executable not found"
        return $report
    }
    $branch = Invoke-GitText -Repo $Repo -Arguments @("branch", "--show-current")
    $report.Branch = $branch.Text
    $status = Invoke-GitText -Repo $Repo -Arguments @("status", "--porcelain")
    $report.WorkTreeClean = ($status.Ok -and $status.Text.Length -eq 0)
    $local = Invoke-GitText -Repo $Repo -Arguments @("log", "-1", "--format=%H%x09%s")
    if ($local.Ok) {
        $parts = $local.Text -split "`t", 2
        $report.LocalCommit = $parts[0]
        if ($parts.Length -gt 1) { $report.LocalSubject = $parts[1] }
    }
    $remoteExists = (Invoke-GitText -Repo $Repo -Arguments @("remote", "get-url", "origin")).Ok
    $report.RemoteExists = $remoteExists
    if (-not $remoteExists) {
        $report.Error = "git remote 'origin' not configured"
        return $report
    }
    if ($Offline) {
        $report.Fetch = "skipped (offline)"
    } else {
        $fetch = Invoke-GitText -Repo $Repo -Arguments @("fetch", "origin", "dev")
        $report.Fetch = "ok($($fetch.Code))"
        if (-not $fetch.Ok) { $report.Fetch = "failed($($fetch.Code)): $($fetch.Text)" }
    }
    $remote = Invoke-GitText -Repo $Repo -Arguments @("log", "-1", "--format=%H%x09%s", "origin/dev")
    if ($remote.Ok) {
        $parts = $remote.Text -split "`t", 2
        $report.RemoteCommit = $parts[0]
        if ($parts.Length -gt 1) { $report.RemoteSubject = $parts[1] }
    }
    $counts = Invoke-GitText -Repo $Repo -Arguments @("rev-list", "--left-right", "--count", "HEAD...origin/dev")
    if ($counts.Ok) {
        $pair = @($counts.Text -split "\s+")
        if ($pair.Count -ge 2) {
            $report.Ahead = [int]$pair[0]
            $report.Behind = [int]$pair[1]
        }
    }
    if ($null -eq $report.Ahead) { $report.Ahead = 0; $report.Behind = 0 }
    $ff = Invoke-GitText -Repo $Repo -Arguments @("merge-base", "--is-ancestor", "HEAD", "origin/dev")
    $report.FastForward = ($ff.Ok -and $report.Behind -gt 0)
    $report.UpdateAvailable = ($report.Behind -gt 0)
    $report.Headless = Get-HeadlessProbe -Repo $Repo -PortableDir $PortableDir
    return $report
}

function Apply-PobFastForward {
    <#
    .SYNOPSIS
        Fast-forward the local dev branch to origin/dev (only when safe).
    #>
    param([Parameter(Mandatory = $true)][string]$Repo)
    $ff = Invoke-GitText -Repo $Repo -Arguments @("merge", "--ff-only", "origin/dev")
    return $ff
}

function Write-PobUpdateReport {
    <#
    .SYNOPSIS
        Print the human readable report.
    #>
    param([Parameter(Mandatory = $true)]$Report)
    Write-Step "== Path of Building source update (B line) =="
    Write-Step ("repo              : " + $Report.Repo)
    if ($Report.Contains("Error") -and $Report.Error) { Write-Step ("ERROR             : " + $Report.Error) }
    Write-Step ("manifest version  : " + $Report.ManifestVersion)
    Write-Step ("changelog version : " + $Report.ChangelogVersion)
    Write-Step ("TreeData root     : " + $Report.TreeDataRoot)
    Write-Step ("TreeData latest   : " + $Report.TreeDataLatest)
    if ($Report.Contains("TreeDataVersions") -and $Report.TreeDataVersions.Count -gt 0) {
        Write-Step ("TreeData versions : " + (($Report.TreeDataVersions | Sort-Object) -join ", "))
    }
    if ($Report.Contains("Branch") -and $Report.Branch) {
        Write-Step ("branch            : " + $Report.Branch)
        Write-Step ("work tree clean   : " + [string]$Report.WorkTreeClean)
        Write-Step ("local commit      : " + $Report.LocalCommit + " " + $Report.LocalSubject)
        Write-Step ("remote commit     : " + $Report.RemoteCommit + " " + $Report.RemoteSubject)
        Write-Step ("fetch             : " + $Report.Fetch)
        Write-Step ("behind / ahead    : " + [string]$Report.Behind + " / " + [string]$Report.Ahead)
        Write-Step ("fast-forwardable  : " + [string]$Report.FastForward)
        Write-Step ("update available  : " + [string]$Report.UpdateAvailable)
    }
    Write-Step ""
    Write-Step "== headless feasibility probe =="
    $h = $Report.Headless
    Write-Step ("luajit            : " + $(if ($null -ne $h.Luajit) { $h.Luajit } else { "NOT FOUND" }))
    Write-Step ("lua / lua51       : " + $(if ($null -ne $h.Lua) { $h.Lua } else { "NOT FOUND" }) + " / " + $(if ($null -ne $h.Lua51) { $h.Lua51 } else { "NOT FOUND" }))
    Write-Step ("python            : " + $h.Python.PythonVersion + $(if ($h.Python.Lupa) { " (lupa " + $h.Python.LupaVersion + ")" } else { " (no lupa module)" }))
    Write-Step ("HeadlessWrapper   : " + [string]$h.HeadlessWrapper)
    if ($h.RuntimeFiles.Count -gt 0) {
        foreach ($file in $h.RuntimeFiles) { Write-Step ("lua runtime file  : " + $file.Path + " (" + [string]$file.Bytes + " bytes)") }
    }
    Write-Step ("feasible now      : " + [string]$h.Feasible)
    Write-Step ("conclusion        : " + $h.Conclusion)
    foreach ($note in $h.Notes) { Write-Step ("note              : " + $note) }
}

# ---------------------------------------------------------------------------
# entry point
# ---------------------------------------------------------------------------

$pipelineRoot = $null
$scriptDir = Get-ScriptRootApp
if ($scriptDir) { $pipelineRoot = Split-Path -Parent $scriptDir }
$defaultRepo = $null
if ($pipelineRoot) {
    $workspace = Split-Path -Parent (Split-Path -Parent $pipelineRoot)
    if ($workspace) { $defaultRepo = [IO.Path]::Combine($workspace, "PathOfBuilding") }
}
$defaultPortable = "D:\PoeCharm\PathOfBuildingCommunity-Portable"

$options = @{
    Repo = $defaultRepo
    PortableDir = $defaultPortable
    Apply = $false
    DryRun = $false
    Offline = $false
    Json = $false
}
$i = 0
while ($i -lt $args.Count) {
    $arg = [string]$args[$i]
    switch -Regex ($arg) {
        '^-Repo$' { $i++; $options.Repo = [string]$args[$i] }
        '^-PortableDir$' { $i++; $options.PortableDir = [string]$args[$i] }
        '^-Apply$' { $options.Apply = $true }
        '^-DryRun$' { $options.DryRun = $true }
        '^-Offline$' { $options.Offline = $true }
        '^-Json$' { $options.Json = $true }
        default {
            Write-Host ("unknown argument: " + $arg)
            exit 1
        }
    }
    $i++
}

$exitCode = 0
try {
    $report = Get-PobUpdateReport -Repo $options.Repo -PortableDir $options.PortableDir -Offline:$options.Offline
} catch {
    Write-Host ("pob-update failed: " + $_.Exception.Message)
    exit 1
}
if ($options.Json) {
    $report | ConvertTo-Json -Depth 8
} else {
    Write-PobUpdateReport -Report $report
}
if ($report.Contains("Error") -and $report.Error -and -not $report.RepoExists) { $exitCode = 1 }
if ($report.Contains("Error") -and $report.Error -and -not $report.GitPresent) { $exitCode = 1 }

if ($options.Apply) {
    if (-not $report.UpdateAvailable) {
        Write-Step "nothing to apply (local is up to date with origin/dev)"
    } elseif (-not $report.FastForward) {
        Write-Step "refusing to apply: local dev has diverged from origin/dev (not a fast-forward)"
        $exitCode = 1
    } elseif (-not $report.WorkTreeClean) {
        Write-Step "refusing to apply: working tree is not clean"
        $exitCode = 1
    } else {
        $apply = Apply-PobFastForward -Repo $report.Repo
        if ($apply.Ok) {
            Write-Step "fast-forward applied:"
            Write-Step $apply.Text
        } else {
            Write-Step ("fast-forward failed (" + [string]$apply.Code + "): " + $apply.Text)
            $exitCode = 1
        }
    }
} elseif ($report.Contains("UpdateAvailable") -and $report.UpdateAvailable) {
    Write-Step ""
    Write-Step "A newer origin/dev exists. Re-run with -Apply to fast-forward (no merge commit is created)."
}

exit $exitCode
