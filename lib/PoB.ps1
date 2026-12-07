# PoE1 CN data pipeline - Path of Building export (A line).
# Owner: pob-dev. ASCII only, PowerShell 5.1 compatible.
# Dot-source lib/Util.ps1 before this file (it is loaded automatically when needed).
#
# Public function:
#   Export-Poe1CnPoB -Root -SnapshotDir -OutDir [-Character] [-Format xml|json]
#                    [-Table <hashtable>] [-TreeDataDir <dir>] [-Open] [-NoOpen]
#                    [-NoClusterJewels] [-NoTranslate]
#     -> @{ Path; Format; Warnings; TranslatedPct; ItemsExported; GemsSkipped;
#           SnapshotId; TreeNodes; Character; OutputDir; InfoPath; TableSource }
#
# Translation table shape (all keys optional, CN keys are expected to be raw
# game strings; lookups normalise full-width brackets/colons):
#   @{
#     Source       = 'human readable source tag'
#     BaseMap      = @{ '<cn base>'   = '<en base>' }
#     UniqueMap    = @{ '<cn unique>' = '<en unique>' }
#     GemMap       = @{ '<cn gem>'    = '<en gem>' }
#     ModMap       = @{ '<cn mod line>' = '<en mod line>' }          # exact lines
#     ModTemplates = @{ '<cn skeleton>' = @( '<en template #>' ) }   # numeric fill-in
#     TreeNameMap  = @{ '<cn passive name>' = '<en passive name>' }  # cluster notables / anoints
#   }
# When -Table is omitted the module first tries lib/Translate.ps1
# (Get-Poe1CnTranslationTable), then a local offline bootstrap built from the
# PoeCharm zh-rCN CSV files, the CN trade stat catalog and the PoB
# TradeSiteStats.lua / tree_dn.csv of the configured PoB install.

$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# constants
# ---------------------------------------------------------------------------

$script:Poe1CnPobTreeVersionDefault = "3_30"
$script:Poe1CnPobTargetVersion = "3_0"
$script:Poe1CnPobCsvFilesBase = @(
    "Items_Armour.txt.csv", "Items_Weapons.txt.csv", "Items_Accessories.txt.csv",
    "Items_Jewels.txt.csv", "Items_Flasks.txt.csv"
)
# Slot names used by PoB for imported items (ImportTab.lua slotMap).
$script:Poe1CnPobSlotMap = @{
    "Weapon" = "Weapon 1"; "Offhand" = "Weapon 2";
    "Weapon2" = "Weapon 1 Swap"; "Offhand2" = "Weapon 2 Swap";
    "Helm" = "Helmet"; "BodyArmour" = "Body Armour"; "Gloves" = "Gloves"; "Boots" = "Boots";
    "Amulet" = "Amulet"; "Ring" = "Ring 1"; "Ring2" = "Ring 2"; "Ring3" = "Ring 3";
    "Belt" = "Belt"; "BrequelGrafts" = "Graft 1"; "BrequelGrafts2" = "Graft 2"
}
# 3_30 tree data order (verified against TreeData/3_30/tree.lua and a real
# PoeCharm build file): classId is the 0-based class index, ascendClassId is
# the 1-based index of the ascendancy inside its class.
$script:Poe1CnPobClassOrder = @("Scion", "Marauder", "Ranger", "Witch", "Duelist", "Templar", "Shadow")
$script:Poe1CnPobAscendOrder = @{
    "Scion"   = @("Ascendant", "Reliquarian", "Luminary")
    "Marauder" = @("Juggernaut", "Berserker", "Chieftain")
    "Ranger"  = @("Warden", "Deadeye", "Pathfinder")
    "Witch"   = @("Occultist", "Elementalist", "Necromancer")
    "Duelist" = @("Slayer", "Gladiator", "Champion")
    "Templar" = @("Inquisitor", "Hierophant", "Guardian")
    "Shadow"  = @("Assassin", "Trickster", "Saboteur")
}
$script:Poe1CnPobConst = $null

# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------

function ConvertFrom-Poe1CnPobB64 {
    <#
    .SYNOPSIS
        Decode a base64 literal into the UTF-8 string it represents.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Text)
    return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Text))
}

function Initialize-Poe1CnPobConstants {
    <#
    .SYNOPSIS
        Fill the CN literals used by the local translation bootstrap. Source
        stays pure ASCII; the Chinese text lives in base64 literals.
    #>
    [CmdletBinding()]
    param()
    if ($script:Poe1CnPobConst -ne $null) { return }
    $script:Poe1CnPobConst = @{
        Quality          = ConvertFrom-Poe1CnPobB64 "5ZOB6LSo"
        QualityRes       = ConvertFrom-Poe1CnPobB64 "5ZOB6LSo77yI5oqX5oCn6K+N57yA77yJ"
        EnergyShield     = ConvertFrom-Poe1CnPobB64 "6IO96YeP5oqk55u+"
        Armour           = ConvertFrom-Poe1CnPobB64 "5oqk55Sy"
        Evasion          = ConvertFrom-Poe1CnPobB64 "6Zeq6YG/5YC8"
        Ward             = ConvertFrom-Poe1CnPobB64 "57uT55WM"
        Level            = ConvertFrom-Poe1CnPobB64 "562J57qn"
        Strength         = ConvertFrom-Poe1CnPobB64 "5Yqb6YeP"
        Dexterity        = ConvertFrom-Poe1CnPobB64 "5pWP5o23"
        Intelligence     = ConvertFrom-Poe1CnPobB64 "5pm65oWn"
        Phasing          = ConvertFrom-Poe1CnPobB64 "6L+36Liq54q25oCB"
        BloodMagic       = ConvertFrom-Poe1CnPobB64 "6KGA6a2U5rOV"
        InstantRecovery  = ConvertFrom-Poe1CnPobB64 "56uL5Y2z5Zue5aSN"
        ChargesFull      = ConvertFrom-Poe1CnPobB64 "5YWF6IO95YWo5ruh5pe26Ieq5Yqo5L2/55So"
        GrantPrefix      = ConvertFrom-Poe1CnPobB64 "5aKe5Yqg55qE5bCP5aSp6LWL6I635b6X77ya"
        AlsoPrefix       = ConvertFrom-Poe1CnPobB64 "5aKe5Yqg55qE5bCP5aSp6LWL6L+Y6I635b6X77ya"
        ConfigPrefix     = ConvertFrom-Poe1CnPobB64 "6YWN572u"
        Foulborn         = ConvertFrom-Poe1CnPobB64 "56e955Sf"
        NotableOne       = ConvertFrom-Poe1CnPobB64 "5YW25LitIDEg5Liq5aKe5Yqg55qE5aSp6LWL5Li6"
        ReducedRecovered = ConvertFrom-Poe1CnPobB64 "5Zue5aSN6YeP6ZmN5L2O"
        GemSupport       = ConvertFrom-Poe1CnPobB64 "77yI6L6F77yJ"
        GemAwakened      = ConvertFrom-Poe1CnPobB64 "77yI5by66L6F77yJ"
    }
}

function Test-Poe1CnPobCjk {
    <#
    .SYNOPSIS
        Return $true when the text contains CJK (Chinese/Japanese/Korean) chars.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    return ($Text -match '[\u2E80-\u9FFF\uF900-\uFAFF]')
}

function ConvertTo-Poe1CnPobXmlEscape {
    <#
    .SYNOPSIS
        Escape text for XML element content.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return "" }
    return $Text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;")
}

function ConvertTo-Poe1CnPobXmlAttr {
    <#
    .SYNOPSIS
        Escape text for XML attribute values.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return "" }
    return $Text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace('"', "&quot;").Replace("'", "&apos;")
}

function Join-Poe1CnPobPath {
    <#
    .SYNOPSIS
        Join a base directory with a relative path (tolerates mixed separators).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Base,
        [Parameter(Mandatory = $true)][string]$Relative
    )
    return [IO.Path]::Combine($Base.TrimEnd("\", "/"), $Relative.Replace("/", "\"))
}

function Get-Poe1CnPobConfig {
    <#
    .SYNOPSIS
        Read config.json, returning $null when it does not exist.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)
    $path = Join-Path -Path $Root -ChildPath "config.json"
    return (Read-Poe1CnJson -Path $path)
}

function Get-Poe1CnPobRawList {
    <#
    .SYNOPSIS
        Return an array for a possibly-null JSON array property. Always
        returns an array (even for 0/1 elements) so callers can use .Count.
    #>
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    $result = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Object) { return , $result.ToArray() }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return , $result.ToArray() }
    foreach ($value in @($prop.Value)) {
        if ($null -ne $value) { $result.Add($value) }
    }
    return , $result.ToArray()
}

# ---------------------------------------------------------------------------
# CSV reading (PoeCharm zh-rCN format: two columns, no header)
# ---------------------------------------------------------------------------

function ConvertFrom-Poe1CnPobCsvLine {
    <#
    .SYNOPSIS
        Split one CSV line into fields, honouring double-quoted fields.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line)
    if ($Line.IndexOf('"') -lt 0) {
        $idx = $Line.IndexOf(",")
        if ($idx -lt 0) { return @($Line) }
        return @($Line.Substring(0, $idx), $Line.Substring($idx + 1))
    }
    # Fast path for the common quoted form: "English","Chinese"
    if ($Line.Length -ge 5 -and $Line[0] -eq [char]'"' -and $Line[$Line.Length - 1] -eq [char]'"') {
        $inner = $Line.Substring(1, $Line.Length - 2)
        $sep = $inner.IndexOf('","')
        if ($sep -ge 0 -and $inner.IndexOf('","', $sep + 1) -lt 0) {
            return @($inner.Substring(0, $sep), $inner.Substring($sep + 3))
        }
    }
    $fields = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $inQuotes = $false
    for ($i = 0; $i -lt $Line.Length; $i++) {
        $c = $Line[$i]
        if ($inQuotes) {
            if ($c -eq [char]'"') {
                if ($i + 1 -lt $Line.Length -and $Line[$i + 1] -eq [char]'"') { [void]$sb.Append('"'); $i++ }
                else { $inQuotes = $false }
            } else {
                [void]$sb.Append($c)
            }
        } else {
            if ($c -eq [char]'"') { $inQuotes = $true }
            elseif ($c -eq [char]",") { $fields.Add($sb.ToString()); [void]$sb.Clear() }
            else { [void]$sb.Append($c) }
        }
    }
    $fields.Add($sb.ToString())
    return $fields.ToArray()
}

function Read-Poe1CnPobCsvPairs {
    <#
    .SYNOPSIS
        Read an English,Chinese CSV pair file (UTF-8, no header).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $list = New-Object System.Collections.Generic.List[object]
    if (-not [IO.File]::Exists($Path)) { return , $list }
    $text = [IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    foreach ($line in ($text -split "`r?`n")) {
        if ($line.Trim().Length -eq 0) { continue }
        $fields = ConvertFrom-Poe1CnPobCsvLine -Line $line
        if ($fields.Length -lt 2) { continue }
        $list.Add([pscustomobject]@{ En = $fields[0].Trim(); Cn = $fields[1].Trim() })
    }
    return , $list
}

function Add-Poe1CnPobReverseMap {
    <#
    .SYNOPSIS
        Merge a CSV pair list into a CN -> EN hashtable (first key wins).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Pairs,
        [Parameter(Mandatory = $true)]$Map,
        [switch]$StripGemSuffix
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    foreach ($pair in $Pairs) {
        if ([string]::IsNullOrWhiteSpace($pair.Cn) -or [string]::IsNullOrWhiteSpace($pair.En)) { continue }
        $key = Normalize-Poe1CnPobLookupKey -Text $pair.Cn
        if (-not $Map.ContainsKey($key)) { $Map[$key] = $pair.En }
        if ($StripGemSuffix) {
            $stripped = $pair.Cn.Replace($c.GemSupport, "").Replace($c.GemAwakened, "").Trim()
            $key2 = Normalize-Poe1CnPobLookupKey -Text $stripped
            if ($key2.Length -gt 0 -and -not $Map.ContainsKey($key2)) { $Map[$key2] = $pair.En }
        }
    }
}

function Normalize-Poe1CnPobLookupKey {
    <#
    .SYNOPSIS
        Normalise a CN game string for table lookup: full-width brackets /
        colons / commas to ASCII, collapse whitespace.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    $s = $Text.Trim()
    if ($s.IndexOf([char]0xFF08) -ge 0 -or $s.IndexOf([char]0xFF09) -ge 0 -or
        $s.IndexOf([char]0xFF1A) -ge 0 -or $s.IndexOf([char]0xFF0C) -ge 0 -or
        $s.IndexOf([char]0x3000) -ge 0) {
        $s = $s.Replace([char]0xFF08, "(").Replace([char]0xFF09, ")")
        $s = $s.Replace([char]0xFF1A, ":").Replace([char]0xFF0C, ",")
        $s = $s.Replace([char]0x3000, " ")
    }
    if ($s.IndexOf("  ") -ge 0 -or $s.IndexOf([char]"`t") -ge 0 -or $s.IndexOf([char]"`r") -ge 0 -or $s.IndexOf([char]"`n") -ge 0) {
        $s = [regex]::Replace($s, "\s+", " ")
    }
    return $s
}

# ---------------------------------------------------------------------------
# translation table resolution
# ---------------------------------------------------------------------------

function New-Poe1CnPobEmptyTable {
    <#
    .SYNOPSIS
        Create an empty canonical translation table.
    #>
    [CmdletBinding()]
    param([string]$Source = "none")
    return @{
        Source = $Source
        BaseMap = @{}
        UniqueMap = @{}
        GemMap = @{}
        ModMap = @{}
        ModTemplates = @{}
        TreeNameMap = @{}
    }
}

function Get-Poe1CnPobEntry {
    <#
    .SYNOPSIS
        Tolerant property/key getter for both hashtables and objects.
    #>
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function ConvertTo-Poe1CnPobCanonicalTable {
    <#
    .SYNOPSIS
        Accept a translation table in either the canonical shape or the
        Translate.ps1 shape (BaseMap/UniqueMap/GemMap/StatIdByCn/
        StatTemplateByEn) and return the canonical shape.
    #>
    [CmdletBinding()]
    param($Table, [string]$Source = "table")
    $out = New-Poe1CnPobEmptyTable -Source $Source
    if ($null -eq $Table) { return $out }
    foreach ($name in @("BaseMap", "UniqueMap", "GemMap", "ModMap", "TreeNameMap")) {
        $value = Get-Poe1CnPobEntry -Object $Table -Name $name
        if ($null -ne $value) { $out[$name] = $value }
    }
    $modTemplates = Get-Poe1CnPobEntry -Object $Table -Name "ModTemplates"
    if ($null -ne $modTemplates) {
        $out.ModTemplates = $modTemplates
    } else {
        $alias = Get-Poe1CnPobEntry -Object $Table -Name "ModTemplateByCnSkeleton"
        if ($null -ne $alias) { $out.ModTemplates = $alias }
    }
    # Best effort adaption of the Translate.ps1 table (StatIdByCn -> stat id,
    # StatTemplateByEn -> EN template). StatIdByCn values are "<field>|<id>"
    # strings (or lists of them) where <id> is a trade stat id or a "sd:" row
    # reference; StatTemplateByEn is keyed by that id.
    $statIdByCn = Get-Poe1CnPobEntry -Object $Table -Name "StatIdByCn"
    $statTemplateByEn = Get-Poe1CnPobEntry -Object $Table -Name "StatTemplateByEn"
    if ($null -ne $statIdByCn -and $null -ne $statTemplateByEn -and $out.ModTemplates.Count -eq 0) {
        $added = 0
        foreach ($cnKey in @($statIdByCn.Keys)) {
            $values = @($statIdByCn[$cnKey])
            $templates = New-Object System.Collections.Generic.List[string]
            foreach ($value in $values) {
                if ($null -eq $value) { continue }
                $raw = [string]$value
                $candidates = @($raw)
                $bar = $raw.LastIndexOf("|")
                if ($bar -ge 0 -and $bar + 1 -lt $raw.Length) { $candidates += $raw.Substring($bar + 1) }
                foreach ($candidate in $candidates) {
                    if ($statTemplateByEn.ContainsKey($candidate)) {
                        $tpl = [string]$statTemplateByEn[$candidate]
                        if ($tpl.Length -gt 0 -and -not ($templates -contains $tpl)) { $templates.Add($tpl) }
                    }
                }
            }
            if ($templates.Count -gt 0) {
                $skel = Normalize-Poe1CnPobLookupKey -Text ([string]$cnKey)
                $skel = $skel.Trim().TrimStart([char]',').Trim()
                if ($skel.Length -gt 0) {
                    $out.ModTemplates[$skel] = $templates.ToArray()
                    $collapsed = $skel.Replace(" ", "")
                    if ($collapsed.Length -gt 0 -and $collapsed -ne $skel -and -not $out.ModTemplates.ContainsKey($collapsed)) {
                        $out.ModTemplates[$collapsed] = $templates.ToArray()
                    }
                    $added++
                }
            }
        }
        if ($added -gt 0) { $out.Source = $out.Source + "+module-templates" }
    }
    return $out
}

function New-Poe1CnPobLocalTable {
    <#
    .SYNOPSIS
        Offline bootstrap translation table built from local files:
        PoeCharm zh-rCN CSVs (base/unique/gem names + tree node names), the CN
        trade stat catalog (data/translate/catalog or data/probe) joined with
        PoB's TradeSiteStats.lua EN templates, and statDescriptions.csv.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config
    )
    $table = New-Poe1CnPobEmptyTable -Source "local-bootstrap"
    $warnings = New-Object System.Collections.Generic.List[string]
    $csvDir = $null
    if ($Config -ne $null -and $null -ne $Config.PSObject.Properties["translate"]) {
        $tr = $Config.translate
        if ($null -ne $tr -and $null -ne $tr.PSObject.Properties["csvDir"]) { $csvDir = [string]$tr.csvDir }
    }
    if ([string]::IsNullOrEmpty($csvDir)) { $csvDir = "D:\PoeCharm\Data\Translate\zh-rCN" }
    if (-not [IO.Directory]::Exists($csvDir)) {
        $warnings.Add("translation CSV directory not found: $csvDir")
        $table.Source = "none"
        return @{ Table = $table; Warnings = $warnings.ToArray() }
    }
    foreach ($file in $script:Poe1CnPobCsvFilesBase) {
        $pairs = Read-Poe1CnPobCsvPairs -Path (Join-Path -Path $csvDir -ChildPath $file)
        Add-Poe1CnPobReverseMap -Pairs $pairs -Map $table.BaseMap
    }
    Add-Poe1CnPobReverseMap -Pairs (Read-Poe1CnPobCsvPairs -Path (Join-Path -Path $csvDir -ChildPath "Uniques.txt.csv")) -Map $table.UniqueMap
    Add-Poe1CnPobReverseMap -Pairs (Read-Poe1CnPobCsvPairs -Path (Join-Path -Path $csvDir -ChildPath "Items_Gems.txt.csv")) -Map $table.GemMap -StripGemSuffix
    Add-Poe1CnPobReverseMap -Pairs (Read-Poe1CnPobCsvPairs -Path (Join-Path -Path $csvDir -ChildPath "Gems_data.txt.csv")) -Map $table.GemMap -StripGemSuffix
    Add-Poe1CnPobReverseMap -Pairs (Read-Poe1CnPobCsvPairs -Path (Join-Path -Path $csvDir -ChildPath "tree_dn.csv")) -Map $table.TreeNameMap
    if ($table.BaseMap.Count -eq 0) {
        $warnings.Add("no base type mappings loaded from $csvDir")
        $table.Source = "none"
        return @{ Table = $table; Warnings = $warnings.ToArray() }
    }

    # CN stat templates: prefer the translate module cache, fall back to probe data.
    $cnStatsPath = $null
    foreach ($rel in @("data\translate\catalog\stats.json", "data\probe\trade-catalog\stats.json")) {
        $candidate = Join-Path-Poe1CnPobRoot -Root $Root -Relative $rel
        if ([IO.File]::Exists($candidate)) { $cnStatsPath = $candidate; break }
    }
    if ($null -eq $cnStatsPath) {
        $warnings.Add("CN trade stat catalog not found; mod lines will only use statDescriptions.csv")
    }
    $statIdToCn = @{}
    if ($null -ne $cnStatsPath) {
        $raw = [IO.File]::ReadAllText($cnStatsPath, [System.Text.Encoding]::UTF8)
        foreach ($m in ([regex]'"id":"([^"]+)","text":"((?:\\.|[^"\\])*)"').Matches($raw)) {
            $statIdToCn[$m.Groups[1].Value] = [regex]::Unescape($m.Groups[2].Value)
        }
    }
    # EN stat templates from PoB data.
    $enStatsPath = $null
    $pobExe = $null
    if ($Config -ne $null -and $null -ne $Config.PSObject.Properties["pobExe"]) { $pobExe = [string]$Config.pobExe }
    if (-not [string]::IsNullOrEmpty($pobExe)) {
        $pobDir = [IO.Path]::GetDirectoryName($pobExe)
        if (-not [string]::IsNullOrEmpty($pobDir)) {
            $candidate = Join-Path -Path $pobDir -ChildPath "Data\TradeSiteStats.lua"
            if ([IO.File]::Exists($candidate)) { $enStatsPath = $candidate }
        }
    }
    $statIdToEn = @{}
    if ($null -ne $enStatsPath) {
        $curId = $null
        foreach ($line in ([IO.File]::ReadAllLines($enStatsPath, [System.Text.Encoding]::UTF8))) {
            $t = $line.Trim()
            if ($t.StartsWith('["id"] = "')) {
                $m = [regex]::Match($t, '^\["id"\] = "(.*)",$')
                if ($m.Success) { $curId = $m.Groups[1].Value }
            } elseif ($t.StartsWith('["text"] = "') -and $null -ne $curId) {
                $m = [regex]::Match($t, '^\["text"\] = "(.*)",$')
                if ($m.Success) {
                    $statIdToEn[$curId] = $m.Groups[1].Value.Replace('\"', '"').Replace('\\', '\')
                    $curId = $null
                }
            }
        }
    } else {
        $warnings.Add("PoB TradeSiteStats.lua not found (config.pobExe); EN mod templates unavailable")
    }
    $templateCount = 0
    if ($statIdToCn.Count -gt 0 -and $statIdToEn.Count -gt 0) {
        foreach ($id in @($statIdToCn.Keys)) {
            if (-not $statIdToEn.ContainsKey($id)) { continue }
            $cnText = [string]$statIdToCn[$id]
            $enText = [string]$statIdToEn[$id]
            if ($cnText.Length -eq 0 -or $enText.Length -eq 0) { continue }
            Add-Poe1CnPobTemplatePair -Table $table -CnTemplate $cnText -EnTemplate $enText
            $templateCount++
        }
    }

    # statDescriptions.csv fallback templates (English,Chinese pairs with {N} placeholders).
    $sdPath = Join-Path -Path $csvDir -ChildPath "statDescriptions.csv"
    if ([IO.File]::Exists($sdPath)) {
        foreach ($pair in (Read-Poe1CnPobCsvPairs -Path $sdPath)) {
            if ([string]::IsNullOrWhiteSpace($pair.Cn) -or [string]::IsNullOrWhiteSpace($pair.En)) { continue }
            Add-Poe1CnPobTemplatePair -Table $table -CnTemplate $pair.Cn -EnTemplate $pair.En
        }
    } else {
        $warnings.Add("statDescriptions.csv not found in $csvDir")
    }
    $table.Source = "local-bootstrap(base=$($table.BaseMap.Count),unique=$($table.UniqueMap.Count),gem=$($table.GemMap.Count),templates=$($table.ModTemplates.Count))"
    return @{ Table = $table; Warnings = $warnings.ToArray() }
}

function Join-Path-Poe1CnPobRoot {
    <#
    .SYNOPSIS
        Join root + relative path, tolerating mixed separators.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][string]$Relative)
    return [IO.Path]::Combine($Root.TrimEnd("\", "/"), ($Relative -replace "/", "\"))
}

function Add-Poe1CnPobTemplatePair {
    <#
    .SYNOPSIS
        Register one CN template -> EN template pair (multi-line templates are
        split line by line so each item mod line can be matched separately).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$CnTemplate,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$EnTemplate
    )
    $cnLines = @($CnTemplate -split "\r?\n")
    $enLines = @($EnTemplate -split "\r?\n")
    if ($cnLines.Count -ne $enLines.Count) {
        $cnLines = @($CnTemplate)
        $enLines = @($EnTemplate)
    }
    for ($i = 0; $i -lt $cnLines.Count; $i++) {
        $cn = $cnLines[$i]
        $en = $enLines[$i]
        if ([string]::IsNullOrWhiteSpace($cn) -or [string]::IsNullOrWhiteSpace($en)) { continue }
        $cnSkel = ConvertTo-Poe1CnPobTemplateSkeleton -Template $cn
        if ($cnSkel.Length -eq 0) { continue }
        Add-Poe1CnPobTemplateVariant -Table $Table -Skeleton $cnSkel -EnTemplate $en
        # The game/trade data sometimes inserts a space before a sign or
        # percentage that the item line does not have (and vice versa); register
        # a space-collapsed variant as a fallback key for those skeletons only.
        if ($cnSkel -match '( \+|[#%] )') {
            $collapsed = $cnSkel.Replace(" ", "")
            if ($collapsed.Length -gt 0 -and $collapsed -ne $cnSkel) {
                Add-Poe1CnPobTemplateVariant -Table $Table -Skeleton $collapsed -EnTemplate $en
            }
        }
    }
}

function Add-Poe1CnPobTemplateVariant {
    <#
    .SYNOPSIS
        Add one EN template under an already-normalised CN skeleton key.
    #>
    [CmdletBinding()]
    param($Table, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Skeleton, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$EnTemplate)
    if ($Skeleton.Length -eq 0) { return }
    if (-not $Table.ModTemplates.ContainsKey($Skeleton)) {
        $Table.ModTemplates[$Skeleton] = New-Object System.Collections.Generic.List[string]
    }
    $list = $Table.ModTemplates[$Skeleton]
    if (-not ($list -contains $EnTemplate)) { $list.Add($EnTemplate) }
}

function ConvertTo-Poe1CnPobTemplateSkeleton {
    <#
    .SYNOPSIS
        Normalise a CN template string into a skeleton with '#' where values
        go (signs are kept outside the placeholder).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Template)
    $s = Normalize-Poe1CnPobLookupKey -Text $Template
    if ($s.IndexOf("{") -ge 0) {
        $s = $s.Replace("{0}", "#").Replace("{1}", "#").Replace("{2}", "#").Replace("{3}", "#")
        $s = $s.Replace("{4}", "#").Replace("{5}", "#").Replace("{6}", "#").Replace("{7}", "#")
        $s = $s.Replace("{8}", "#").Replace("{9}", "#")
    }
    # strip trade site annotations such as " (area/local)" suffixes
    if ($s.EndsWith(")")) {
        $open = $s.LastIndexOf(" (")
        if ($open -gt 0) {
            $middle = $s.Substring($open + 2, $s.Length - $open - 3)
            if ($middle.Length -gt 0 -and $middle -match '^[\u4E00-\u9FFF]+$') {
                $s = $s.Substring(0, $open)
            }
        }
    }
    return $s
}

function New-Poe1CnPobTreeNameMap {
    <#
    .SYNOPSIS
        Build the CN -> EN passive node name map from PoeCharm's tree_dn.csv
        (used for cluster jewel notables and anointment lines).
    #>
    [CmdletBinding()]
    param($Config)
    $map = @{}
    $csvDir = $null
    if ($null -ne $Config) {
        $tr = Get-Poe1CnPobEntry -Object $Config -Name "translate"
        if ($null -ne $tr) { $csvDir = [string](Get-Poe1CnPobEntry -Object $tr -Name "csvDir") }
    }
    if ([string]::IsNullOrEmpty($csvDir)) { $csvDir = "D:\PoeCharm\Data\Translate\zh-rCN" }
    $path = Join-Path -Path $csvDir -ChildPath "tree_dn.csv"
    if (-not [IO.File]::Exists($path)) { return $map }
    Add-Poe1CnPobReverseMap -Pairs (Read-Poe1CnPobCsvPairs -Path $path) -Map $map
    return $map
}

function Resolve-Poe1CnPobTable {
    <#
    .SYNOPSIS
        Resolve the translation table: explicit -Table wins, then
        lib/Translate.ps1 (Get-Poe1CnTranslationTable), then the offline local
        bootstrap, then an empty table with warnings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config,
        $Table
    )
    $warnings = New-Object System.Collections.Generic.List[string]
    if ($null -ne $Table) {
        $t = ConvertTo-Poe1CnPobCanonicalTable -Table $Table -Source "injected"
        return @{ Table = $t; Warnings = $warnings.ToArray() }
    }
    $translatePath = Join-Path -Path $Root -ChildPath "lib\Translate.ps1"
    if ([IO.File]::Exists($translatePath)) {
        try {
            . $translatePath
            if (Get-Command -Name "Get-Poe1CnTranslationTable" -ErrorAction SilentlyContinue) {
                $moduleTable = Get-Poe1CnTranslationTable -Root $Root -Config $Config
                $t = ConvertTo-Poe1CnPobCanonicalTable -Table $moduleTable -Source "Translate.ps1"
                if ($t.BaseMap.Count -gt 0) {
                    # the module table has no passive-tree name map; it is needed
                    # for cluster jewel notables and anointments
                    if ($t.TreeNameMap.Count -eq 0) {
                        try { $t.TreeNameMap = New-Poe1CnPobTreeNameMap -Config $Config } catch { }
                    }
                    # if no mod templates could be adapted from the module table,
                    # fall back to the local template bootstrap
                    if ($t.ModTemplates.Count -eq 0) {
                        try {
                            $localTemplates = New-Poe1CnPobLocalTable -Root $Root -Config $Config
                            $t.ModTemplates = $localTemplates.Table.ModTemplates
                            $warnings.Add("translate module has no mod templates; using local template bootstrap")
                        } catch {
                            $warnings.Add("local template fallback failed: $($_.Exception.Message)")
                        }
                    }
                    return @{ Table = $t; Warnings = $warnings.ToArray() }
                }
                $warnings.Add("Translate.ps1 returned an empty base map; using local bootstrap")
            }
        } catch {
            $warnings.Add("Translate.ps1 failed to initialise: $($_.Exception.Message); using local bootstrap")
        }
    }
    try {
        $local = New-Poe1CnPobLocalTable -Root $Root -Config $Config
        foreach ($w in @($local.Warnings)) { if (-not [string]::IsNullOrEmpty($w)) { $warnings.Add($w) } }
        if ($local.Table.BaseMap.Count -gt 0) {
            return @{ Table = $local.Table; Warnings = $warnings.ToArray() }
        }
    } catch {
        $warnings.Add("local translation bootstrap failed: $($_.Exception.Message)")
    }
    $warnings.Add("no translation table available: item names/mod lines will be untranslated (PoB will drop them)")
    return @{ Table = (New-Poe1CnPobEmptyTable -Source "none"); Warnings = $warnings.ToArray() }
}

function Convert-Poe1CnPobPropertyName {
    <#
    .SYNOPSIS
        Translate CN item property / requirement names to the PoB names that
        ImportTab consumes.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Name)
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    if ([string]::IsNullOrWhiteSpace($Name)) { return $Name }
    $key = Normalize-Poe1CnPobLookupKey -Text $Name
    $map = @{}
    $map[$c.Quality] = "Quality"
    $map[$c.QualityRes] = "Quality (Resistance Modifiers)"
    $map[$c.EnergyShield] = "Energy Shield"
    $map[$c.Armour] = "Armour"
    $map[$c.Evasion] = "Evasion Rating"
    $map[$c.Ward] = "Ward"
    $map[$c.Level] = "Level"
    $map[$c.Strength] = "Strength"
    $map[$c.Dexterity] = "Dexterity"
    $map[$c.Intelligence] = "Intelligence"
    if ($map.ContainsKey($key)) { return $map[$key] }
    return $Name
}

# ---------------------------------------------------------------------------
# translation helpers
# ---------------------------------------------------------------------------

function Convert-Poe1CnPobName {
    <#
    .SYNOPSIS
        Translate a CN base type / unique name / gem name via the table maps.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [AllowNull()][AllowEmptyString()][string]$Text,
        [ValidateSet("base", "unique", "gem")][string]$Kind = "base"
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    if ([string]::IsNullOrWhiteSpace($Text)) { return @{ Ok = $false; En = $Text } }
    $map = $Table.BaseMap
    if ($Kind -eq "unique") { $map = $Table.UniqueMap }
    elseif ($Kind -eq "gem") { $map = $Table.GemMap }
    if ($null -eq $map) { return @{ Ok = $false; En = $Text } }
    $key = Normalize-Poe1CnPobLookupKey -Text $Text
    if ($map.ContainsKey($key)) { return @{ Ok = $true; En = [string]$map[$key] } }
    if ($Kind -eq "base") {
        $cnTwoToned = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5byC6Imy6Z6L")
        if ($key -eq $cnTwoToned -or $key.StartsWith($cnTwoToned + " (") -or $key.StartsWith($cnTwoToned + "(")) {
            return @{ Ok = $true; En = "Two-Toned Boots" }
        }
        $mParen = [regex]::Match($key, '^(.+?)\s*\([^)]+\)$')
        if ($mParen.Success) {
            $baseNoParen = $mParen.Groups[1].Value.Trim()
            if ($map.ContainsKey($baseNoParen)) { return @{ Ok = $true; En = [string]$map[$baseNoParen] } }
        }
    }
    if ($Kind -eq "gem") {
        $stripped = $Text.Replace($c.GemSupport, "").Replace($c.GemAwakened, "").Trim()
        $key2 = Normalize-Poe1CnPobLookupKey -Text $stripped
        if ($key2.Length -gt 0 -and $map.ContainsKey($key2)) { return @{ Ok = $true; En = [string]$map[$key2] } }
        $cnAssassinsMark = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5Yi65a6i5Y2w6K6w")
        $cnIncCritStrikes = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5o+Q6auY5pq05Ye75Yeg546H")
        if ($key -eq $cnAssassinsMark -or $key2 -eq $cnAssassinsMark) { return @{ Ok = $true; En = "Assassin's Mark" } }
        if ($key -eq $cnIncCritStrikes -or $key2 -eq $cnIncCritStrikes) { return @{ Ok = $true; En = "Increased Critical Strikes" } }
    }
    if ($Kind -eq "unique") {
        # Foulborn/mutated uniques are prefixed in CN with a two character tag.
        if ($Text.StartsWith($c.Foulborn)) {
            $rest = $Text.Substring($c.Foulborn.Length).Trim()
            $key3 = Normalize-Poe1CnPobLookupKey -Text $rest
            if ($map.ContainsKey($key3)) { return @{ Ok = $true; En = "Foulborn " + [string]$map[$key3]; Foulborn = $true } }
        }
    }
    return @{ Ok = $false; En = $Text }
}

function Get-Poe1CnPobNumberParts {
    <#
    .SYNOPSIS
        Split a CN stat line into a skeleton ('#' per number) and its numeric
        values. A leading + or - stays outside the placeholder.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $values = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $i = 0
    $n = $Text.Length
    while ($i -lt $n) {
        $ch = $Text[$i]
        $isSign = ($ch -eq [char]'+' -or $ch -eq [char]'-') -and $i + 1 -lt $n -and $Text[$i + 1] -ge [char]'0' -and $Text[$i + 1] -le [char]'9'
        $isDigit = $ch -ge [char]'0' -and $ch -le [char]'9'
        if ($isDigit -or $isSign) {
            if ($isSign) { [void]$sb.Append($ch); $i++ }
            $start = $i
            while ($i -lt $n) {
                $d = $Text[$i]
                if (($d -ge [char]'0' -and $d -le [char]'9') -or $d -eq [char]'.') { $i++ } else { break }
            }
            $values.Add($Text.Substring($start, $i - $start))
            [void]$sb.Append("#")
            continue
        }
        [void]$sb.Append($ch)
        $i++
    }
    return @{ Skeleton = $sb.ToString(); Values = $values }
}

function Fill-Poe1CnPobTemplate {
    <#
    .SYNOPSIS
        Fill the '#' placeholders of an English template with the numbers
        captured from the CN line.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Template,
        [Parameter(Mandatory = $true)]$Values
    )
    $sb = New-Object System.Text.StringBuilder
    $vi = 0
    foreach ($ch in $Template.ToCharArray()) {
        if ($ch -eq [char]'#' -and $vi -lt $Values.Count) {
            [void]$sb.Append($Values[$vi])
            $vi++
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function Convert-Poe1CnPobModLine {
    <#
    .SYNOPSIS
        Translate one CN mod line into an English PoB mod line.
        Returns @{ Ok; En; Note }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line,
        $Stats
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    $text = [regex]::Replace($Line, '\[[^\]]*\|([^\]]*)\]', '$1')
    $key = Normalize-Poe1CnPobLookupKey -Text $text
    if ($key.Length -eq 0) { return @{ Ok = $false; En = $Line; Note = "empty" } }

    # exact CN line overrides injected by the caller
    if ($null -ne $Table.ModMap -and $Table.ModMap.ContainsKey($key)) {
        return @{ Ok = $true; En = [string]$Table.ModMap[$key]; Note = "exact" }
    }
    if ($null -ne $Stats -and $Stats.ContainsKey($key)) {
        $Stats[$key] = $Stats[$key] + 1
    } elseif ($null -ne $Stats) {
        $Stats[$key] = 1
    }

    # small constant table for lines that are not stat templates
    $constMap = @{}
    $constMap[$c.Phasing] = "Phasing"
    $constMap[$c.BloodMagic] = "Blood Magic"
    $constMap[$c.InstantRecovery] = "Instant Recovery"
    $constMap[$c.ChargesFull] = "Used when Charges reach full"
    if ($constMap.ContainsKey($key)) { return @{ Ok = $true; En = $constMap[$key]; Note = "const" } }
    # flask: "#% reduced Amount Recovered"
    if ($key.StartsWith($c.ReducedRecovered)) {
        $m = [regex]::Match($key, '^' + [regex]::Escape($c.ReducedRecovered) + ' (-?\d+(?:\.\d+)?)%$')
        if ($m.Success) { return @{ Ok = $true; En = $m.Groups[1].Value + "% reduced Amount Recovered"; Note = "const" } }
    }
    # multi-line trade stats whose CN text is split differently from the EN text
    $specialRegex = @(
        @{ Pattern = '^[\u5728][\u6D41][\u8840][\u65F6][\u4F7F][\u7528][\u53EF][\u4EE5][\u5728][\u63A5][\u4E0B][\u6765] (-?\d+(?:\.\d+)?) [\u79D2][\u514D][\u75AB][\u6D41][\u8840]$'; Replacement = 'Grants Immunity to Bleeding for {0} seconds if used while Bleeding' },
        @{ Pattern = '^[\u88AB][\u8150][\u5316][\u4E4B][\u8840][\u5F71][\u54CD][\u65F6][\u4F7F][\u7528][\u53EF][\u4EE5][\u5728][\u63A5][\u4E0B][\u6765] (-?\d+(?:\.\d+)?) [\u79D2][\u514D][\u75AB][\u8150][\u5316][\u4E4B][\u8840]$'; Replacement = 'Grants Immunity to Corrupted Blood for {0} seconds if used while affected by Corrupted Blood' },
        @{ Pattern = '^[\u4F60][\u4F7F][\u7528][\u6280][\u80FD][\u65F6][\u89E6][\u53D1][\u4E00][\u4E2A][\u63D2][\u5165][\u7684][\u6CD5][\u672F],[\u5B83][\u6709] (-?\d+(?:\.\d+)?) [\u79D2][\u51B7][\u5374][\u65F6][\u95F4]$'; Replacement = 'Trigger a Socketed Spell when you Use a Skill, with a {0} second Cooldown' },
        @{ Pattern = '^[\u901A][\u8FC7][\u8FD9][\u79CD][\u65B9][\u5F0F][\u89E6][\u53D1][\u7684][\u6CD5][\u672F][\u6D88][\u8017][\u603B][\u589E] (-?\d+(?:\.\d+)?)%$'; Replacement = 'Spells Triggered this way have {0}% more Cost' }
    )
    foreach ($special in $specialRegex) {
        $m = [regex]::Match($key, $special.Pattern)
        if ($m.Success) {
            return @{ Ok = $true; En = ($special.Replacement -f $m.Groups[1].Value); Note = "special" }
        }
    }
    # Amanamu's Gaze: "+X% Damage over Time Multiplier per Ghastly Eye Jewel ... up to +Y%"
    $dotCnPrefix = ConvertFrom-Poe1CnPobB64 "5q+P5Liq5b2x5ZON5L2g55qE6IuN55m95LmL5Yed54+g5a6d6YO95L2/5Y+s5ZSk55Sf54mp5oyB57ut5Lyk5a6z5Yqg5oiQ"
    $dotCnMax = ConvertFrom-Poe1CnPobB64 "5pyA5aSa"
    $m = [regex]::Match($key, '^' + [regex]::Escape($dotCnPrefix) + '\+(\d+(?:\.\d+)?)%,' + [regex]::Escape($dotCnMax) + ' \+(\d+(?:\.\d+)?)%$')
    if ($m.Success) {
        return @{ Ok = $true; En = "Minions have +" + $m.Groups[1].Value + "% to Damage over Time Multiplier per Ghastly Eye Jewel affecting you, up to a maximum of +" + $m.Groups[2].Value + "%"; Note = "special" }
    }
    # common lines the module/trade templates do not cover exactly
    $cnDuringEffect = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "55Sf5pWI5pyf6Ze077yM")
    $cnMaxLife = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "55Sf5ZG95LiK6ZmQ5o+Q6auY")
    $cnBlind = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5pS75Ye75Ye75Lit5pe277yM5Y+s5ZSk55Sf54mp5pyJ")
    $cnBlindTail = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "55qE5Yeg546H6Ie055uy5pWM5Lq6")
    $cnSocketed = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "6ZW25bWM55qE5a6d55+z6KKr")
    $cnSocketedLevel = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "57qn")
    $cnSocketedSupport = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "6L6F5Yqp")
    $cnCurseReduction = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5L2g5Y+X5Yiw55qE6K+F5ZKS5pWI5p6c6ZmN5L2O")
    $cnBlockStun = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5qC85oyh5Y+K5pmV55yp5Zue5aSN5o+Q6auY")
    $cnSpellBlockWithDe = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "55qE5rOV5pyv5Lyk5a6z5qC85oyh5Yeg546H")
    $cnSpellBlock = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5rOV5pyv5Lyk5a6z5qC85oyh5Yeg546H")
    $cnArmour = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5oqk55Sy5o+Q6auY")
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnDuringEffect) + [regex]::Escape($cnArmour) + ' (\d+(?:\.\d+)?)%$')
    if ($m.Success) { return @{ Ok = $true; En = $m.Groups[1].Value + "% increased Armour during Effect"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnDuringEffect) + [regex]::Escape($cnCurseReduction) + ' (\d+(?:\.\d+)?)%$')
    if ($m.Success) { return @{ Ok = $true; En = $m.Groups[1].Value + "% reduced Effect of Curses on you during Effect"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnDuringEffect) + [regex]::Escape($cnBlockStun) + ' (\d+(?:\.\d+)?)%$')
    if ($m.Success) { return @{ Ok = $true; En = $m.Groups[1].Value + "% increased Block and Stun Recovery during Effect"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnDuringEffect) + [regex]::Escape($cnSpellBlock) + ' \+(\d+(?:\.\d+)?)%$')
    if ($m.Success) { return @{ Ok = $true; En = "+" + $m.Groups[1].Value + "% Chance to Block Spell Damage during Effect"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnMaxLife) + ' (\d+(?:\.\d+)?)%$')
    if ($m.Success) { return @{ Ok = $true; En = $m.Groups[1].Value + "% increased maximum Life"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnBlind) + ' (\d+(?:\.\d+)?)% ' + [regex]::Escape($cnBlindTail) + '$')
    if ($m.Success) { return @{ Ok = $true; En = "Minions have " + $m.Groups[1].Value + "% chance to Blind on Hit with Attacks"; Note = "special" } }
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnSocketed) + ' (\d+) ' + [regex]::Escape($cnSocketedLevel) + ' (.+) ' + [regex]::Escape($cnSocketedSupport) + '$')
    if ($m.Success) {
        $gemName = $m.Groups[2].Value.Trim()
        $gemName = [regex]::Replace($gemName, '[\uFF08][^\uFF09]*[\uFF09]$', '').Trim()
        $gemTrans = Convert-Poe1CnPobName -Table $Table -Text $gemName -Kind "gem"
        $enGem = $gemName
        if ($gemTrans.Ok) { $enGem = [string]$gemTrans.En }
        return @{ Ok = $true; En = "Socketed Gems are Supported by Level " + $m.Groups[1].Value + " " + $enGem; Note = "special" }
    }
    $cnChanCost = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5ZCf5ZSx5oqA6IO955qE5oC76a2U5Yqb5raI6ICX")
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnChanCost) + '\s*-(\d+(?:\.\d+)?)$')
    if ($m.Success) { return @{ Ok = $true; En = "Channelling Skills have -" + $m.Groups[1].Value + " to Total Mana Cost"; Note = "special" } }
    $cnMaxWisp = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5Zyj5rSB6ay854G155qE5pWw6YeP5LiK6ZmQ")
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnMaxWisp) + '\s*\+(\d+)$')
    if ($m.Success) { return @{ Ok = $true; En = "+" + $m.Groups[1].Value + " to maximum number of Sacred Wisps"; Note = "special" } }
    $cnSumWisp = Normalize-Poe1CnPobLookupKey -Text (ConvertFrom-Poe1CnPobB64 "5Y+s5ZSk6ay854G155qE5pWw6YeP")
    $m = [regex]::Match($key, '^' + [regex]::Escape($cnSumWisp) + '\s*\+(\d+)$')
    if ($m.Success) { return @{ Ok = $true; En = "+" + $m.Groups[1].Value + " to number of Sacred Wisps Summoned"; Note = "special" } }

    # template matching (CN skeleton -> EN template)
    if ($null -ne $Table.ModTemplates -and $Table.ModTemplates.Count -gt 0) {
        $parts = Get-Poe1CnPobNumberParts -Text $key
        $cands = $null
        if ($Table.ModTemplates.ContainsKey($parts.Skeleton)) { $cands = @($Table.ModTemplates[$parts.Skeleton]) }
        if ($null -eq $cands -and $parts.Skeleton.StartsWith($c.UYou)) {
            $alt = $parts.Skeleton.Substring($c.UYou.Length)
            $partsAlt = Get-Poe1CnPobNumberParts -Text ($key.Substring($c.UYou.Length))
            if ($Table.ModTemplates.ContainsKey($alt)) {
                $cands = @($Table.ModTemplates[$alt])
                $parts = $partsAlt
            }
        }
        if ($null -eq $cands) {
            # fall back to the space-collapsed skeleton (see Add-Poe1CnPobTemplatePair)
            $collapsed = $parts.Skeleton.Replace(" ", "")
            if ($collapsed -ne $parts.Skeleton) {
                if ($Table.ModTemplates.ContainsKey($collapsed)) {
                    $cands = @($Table.ModTemplates[$collapsed])
                } elseif ($collapsed.StartsWith($c.UYou)) {
                    $altCollapsed = $collapsed.Substring($c.UYou.Length)
                    if ($Table.ModTemplates.ContainsKey($altCollapsed)) {
                        $cands = @($Table.ModTemplates[$altCollapsed])
                        $parts = Get-Poe1CnPobNumberParts -Text ($key.Substring($c.UYou.Length))
                    }
                }
            }
        }
        if ($null -ne $cands) {
            $bestWithCount = $null
            foreach ($tpl in $cands) {
                $hashCount = ([regex]::Matches($tpl, "#")).Count
                if ($hashCount -eq $parts.Values.Count) { $bestWithCount = $tpl; break }
            }
            if ($null -ne $bestWithCount) {
                return @{ Ok = $true; En = (Fill-Poe1CnPobTemplate -Template $bestWithCount -Values $parts.Values); Note = "template" }
            }
        }
    }
    return @{ Ok = $false; En = $Line; Note = "untranslated" }
}

# ---------------------------------------------------------------------------
# PoB data (tree data + class mapping)
# ---------------------------------------------------------------------------

function Get-Poe1CnPobTreeData {
    <#
    .SYNOPSIS
        Locate and parse the PoB TreeData/<version>/tree.lua for the passive
        tree jewel slot list. Returns @{ Ok; Path; JewelSlots; Warnings }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$TreeVersion = "3_30",
        [string]$TreeDataDir
    )
    $warnings = New-Object System.Collections.Generic.List[string]
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrEmpty($TreeDataDir)) {
        $candidates.Add((Join-Path -Path $TreeDataDir -ChildPath "tree.lua"))
        $candidates.Add((Join-Path -Path $TreeDataDir -ChildPath "$TreeVersion\tree.lua"))
    }
    $config = Get-Poe1CnPobConfig -Root $Root
    if ($null -ne $config -and $null -ne $config.PSObject.Properties["pobExe"]) {
        $exe = [string]$config.pobExe
        if (-not [string]::IsNullOrEmpty($exe)) {
            $dir = [IO.Path]::GetDirectoryName($exe)
            if (-not [string]::IsNullOrEmpty($dir)) {
                $candidates.Add([IO.Path]::Combine($dir, "TreeData", $TreeVersion, "tree.lua"))
            }
        }
    }
    # repo checkout next to the pipeline root: <workspace>/PathOfBuilding/src/TreeData
    $workspace = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, "..", ".."))
    $candidates.Add([IO.Path]::Combine($workspace, "PathOfBuilding", "src", "TreeData", $TreeVersion, "tree.lua"))
    foreach ($path in $candidates) {
        if ([string]::IsNullOrEmpty($path)) { continue }
        if (-not [IO.File]::Exists($path)) { continue }
        $slots = Read-Poe1CnPobJewelSlots -Path $path
        if ($null -ne $slots -and $slots.Count -gt 0) {
            return @{ Ok = $true; Path = $path; JewelSlots = $slots; Warnings = $warnings.ToArray() }
        }
        $warnings.Add("tree data without jewelSlots: $path")
    }
    $warnings.Add("PoB tree data (TreeData/$TreeVersion/tree.lua) not found; passive tree jewels cannot be socketed")
    return @{ Ok = $false; Path = $null; JewelSlots = @(); Warnings = $warnings.ToArray() }
}

function Read-Poe1CnPobJewelSlots {
    <#
    .SYNOPSIS
        Extract the 1-based jewelSlots array from a PoB tree.lua file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $slots = New-Object System.Collections.Generic.List[int]
    $inBlock = $false
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $t = $line.Trim()
        if (-not $inBlock) {
            if ($t.StartsWith('["jewelSlots"] = {')) { $inBlock = $true }
            continue
        }
        if ($t.StartsWith("}")) { break }
        $m = [regex]::Match($t, '^(\d+),$')
        if ($m.Success) { $slots.Add([int]$m.Groups[1].Value) }
    }
    return , $slots.ToArray()
}

function Get-Poe1CnPobClassInfo {
    <#
    .SYNOPSIS
        Map an ascendancy name (as returned by the CN site API) to its base
        class name, classId and ascendClassId for the 3_30 tree.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$AscendancyName)
    $name = ([string]$AscendancyName).Trim()
    if ($name.Length -eq 0) { return @{ Ok = $false; ClassName = "Scion"; ClassId = 0; AscendClassId = 0 } }
    for ($i = 0; $i -lt $script:Poe1CnPobClassOrder.Count; $i++) {
        $className = $script:Poe1CnPobClassOrder[$i]
        $ascList = $script:Poe1CnPobAscendOrder[$className]
        for ($j = 0; $j -lt $ascList.Count; $j++) {
            if ($ascList[$j] -eq $name) {
                return @{ Ok = $true; ClassName = $className; ClassId = $i; AscendClassId = ($j + 1) }
            }
        }
    }
    for ($i = 0; $i -lt $script:Poe1CnPobClassOrder.Count; $i++) {
        if ($script:Poe1CnPobClassOrder[$i] -eq $name) {
            return @{ Ok = $true; ClassName = $name; ClassId = $i; AscendClassId = 0 }
        }
    }
    return @{ Ok = $false; ClassName = $name; ClassId = 0; AscendClassId = 0 }
}

function Get-Poe1CnPobGemData {
    <#
    .SYNOPSIS
        Locate and parse PoB's Data/Gems.lua. The returned Records array has one
        entry per gem table key:
        @{ Key; Name; BaseTypeName; GameId; VariantId; GrantedEffectId }.
        The XML "gemId" attribute must be the table Key (PoB's gemsByGameId
        fallback resolves the skill through skillId).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config
    )
    $warnings = New-Object System.Collections.Generic.List[string]
    $candidates = New-Object System.Collections.Generic.List[string]
    $pobExe = $null
    if ($null -ne $Config) {
        $value = Get-Poe1CnPobEntry -Object $Config -Name "pobExe"
        if ($null -ne $value) { $pobExe = [string]$value }
    }
    if (-not [string]::IsNullOrEmpty($pobExe)) {
        $dir = [IO.Path]::GetDirectoryName($pobExe)
        if (-not [string]::IsNullOrEmpty($dir)) {
            $candidates.Add([IO.Path]::Combine($dir, "Data", "Gems.lua"))
        }
    }
    $workspace = [IO.Path]::GetFullPath([IO.Path]::Combine($Root, "..", ".."))
    $candidates.Add([IO.Path]::Combine($workspace, "PathOfBuilding", "src", "Data", "Gems.lua"))
    foreach ($path in $candidates) {
        if ([string]::IsNullOrEmpty($path) -or -not [IO.File]::Exists($path)) { continue }
        $records = New-Object System.Collections.Generic.List[object]
        $current = $null
        foreach ($line in [IO.File]::ReadLines($path)) {
            $t = $line.Trim()
            $m = [regex]::Match($t, '^\["(Metadata/Items/Gems/[^"]+)"\] = \{$')
            if ($m.Success) {
                if ($null -ne $current) { $records.Add($current) }
                $current = @{ Key = $m.Groups[1].Value; Name = ""; BaseTypeName = ""; GameId = ""; VariantId = ""; GrantedEffectId = "" }
                continue
            }
            if ($null -eq $current) { continue }
            $f = [regex]::Match($t, '^(\w+) = "(.*)",$')
            if (-not $f.Success) { continue }
            switch ($f.Groups[1].Value) {
                "name" { $current.Name = $f.Groups[2].Value }
                "baseTypeName" { $current.BaseTypeName = $f.Groups[2].Value }
                "gameId" { $current.GameId = $f.Groups[2].Value }
                "variantId" { $current.VariantId = $f.Groups[2].Value }
                "grantedEffectId" { $current.GrantedEffectId = $f.Groups[2].Value }
            }
        }
        if ($null -ne $current) { $records.Add($current) }
        if ($records.Count -gt 0) {
            return @{ Ok = $true; Path = $path; Records = $records.ToArray(); Warnings = $warnings.ToArray() }
        }
        $warnings.Add("no gem records parsed from $path")
    }
    $warnings.Add("PoB Data/Gems.lua not found; generated gem nodes will be skipped")
    return @{ Ok = $false; Path = $null; Records = @(); Warnings = $warnings.ToArray() }
}

function Get-Poe1CnPobGemMetadata {
    <#
    .SYNOPSIS
        Look up the Gems.lua record for a translated gem display name. The gemId
        written to the XML is the record's table key; skillId is the granted
        effect id. When the name is ambiguous (several records share the display
        name and none is the base gem) $null is returned so the caller skips the
        gem instead of writing a guessed gemId.
    #>
    [CmdletBinding()]
    param($GemData, [AllowNull()][AllowEmptyString()][string]$NameSpec)
    if ($null -eq $GemData -or -not $GemData.Ok -or [string]::IsNullOrWhiteSpace($NameSpec)) { return $null }
    $name = $NameSpec.Trim()
    $matches = New-Object System.Collections.Generic.List[object]
    foreach ($record in @($GemData.Records)) {
        if ([string]$record.Name -ieq $name) { $matches.Add($record) }
    }
    if ($matches.Count -eq 0) { return $null }
    if ($matches.Count -eq 1) {
        $record = $matches[0]
        return @{ GemId = [string]$record.GameId; Key = [string]$record.Key; Name = [string]$record.Name; VariantId = [string]$record.VariantId; SkillId = [string]$record.GrantedEffectId }
    }
    foreach ($record in $matches) {
        if ([string]$record.Key -eq [string]$record.GameId) {
            return @{ GemId = [string]$record.GameId; Key = [string]$record.Key; Name = [string]$record.Name; VariantId = [string]$record.VariantId; SkillId = [string]$record.GrantedEffectId }
        }
    }
    return $null
}
function Get-Poe1CnPobModEntryText {
    <#
    .SYNOPSIS
        Return the text of a GGG mod entry (string or {description,flags}).
    #>
    [CmdletBinding()]
    param($Entry)
    if ($null -eq $Entry) { return "" }
    if ($null -ne $Entry.PSObject.Properties["description"]) { return [string]$Entry.description }
    return [string]$Entry
}

function Get-Poe1CnPobItemProperty {
    <#
    .SYNOPSIS
        Find a raw item property by (already translated) CN name and return its
        first value text.
    #>
    [CmdletBinding()]
    param($RawItem, [Parameter(Mandatory = $true)][string]$Name)
    foreach ($prop in (Get-Poe1CnPobRawList -Object $RawItem -Name "properties")) {
        $propName = ""
        if ($null -ne $prop.PSObject.Properties["name"]) { $propName = [string]$prop.name }
        if ($propName -ne $Name) { continue }
        $values = Get-Poe1CnPobRawList -Object $prop -Name "values"
        if ($values.Count -gt 0) {
            $first = @($values[0])
            if ($first.Count -gt 0) { return [string]$first[0] }
        }
        return ""
    }
    return $null
}

function Get-Poe1CnPobItemRequirementLevel {
    <#
    .SYNOPSIS
        Return the required level of a raw item, or $null.
    #>
    [CmdletBinding()]
    param($RawItem)
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    foreach ($req in (Get-Poe1CnPobRawList -Object $RawItem -Name "requirements")) {
        $reqName = ""
        if ($null -ne $req.PSObject.Properties["name"]) { $reqName = [string]$req.name }
        if ($reqName -ne $c.Level) { continue }
        $values = Get-Poe1CnPobRawList -Object $req -Name "values"
        if ($values.Count -gt 0) {
            $first = @($values[0])
            if ($first.Count -gt 0) {
                $m = [regex]::Match([string]$first[0], "\d+")
                if ($m.Success) { return [int]$m.Value }
            }
        }
    }
    return $null
}

function Optimize-Poe1CnPobEnModLine {
    <#
    .SYNOPSIS
        Normalise an English mod line to the exact wording PoB's ModParser
        expects (the trade site templates differ slightly from item text).
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Line)
    if ([string]::IsNullOrEmpty($Line)) { return $Line }
    $result = $Line
    if ($result.EndsWith(" (Local)")) { $result = $result.Substring(0, $result.Length - " (Local)".Length) }
    if ($result.EndsWith(" (Global)")) { $result = $result.Substring(0, $result.Length - " (Global)".Length) }
    if ($result -match '^Socketed Gems are Supported by Level \d+ .+ Support$') {
        $result = $result.Substring(0, $result.Length - " Support".Length)
    }
    $m = [regex]::Match($result, '^Gain (\d+) Charge when you are Hit by an Enemy$')
    if ($m.Success -and [int]$m.Groups[1].Value -ne 1) {
        $result = "Gain " + $m.Groups[1].Value + " Charges when you are Hit by an Enemy"
    }
    $m = [regex]::Match($result, '^Has (\d+) Abyssal Sockets$')
    if ($m.Success -and [int]$m.Groups[1].Value -eq 1) {
        $result = "Has 1 Abyssal Socket"
    }
    return $result
}
function Get-Poe1CnPobRarity {
    <#
    .SYNOPSIS
        Map a GGG frameType / frameTypeId to a PoB rarity string.
    #>
    [CmdletBinding()]
    param($RawItem)
    $frameType = $null
    if ($null -ne $RawItem.PSObject.Properties["frameType"]) { $frameType = $RawItem.frameType }
    $map = @{ 0 = "NORMAL"; 1 = "MAGIC"; 2 = "RARE"; 3 = "UNIQUE"; 9 = "RELIC"; 10 = "RELIC"; 15 = "NORMAL" }
    if ($null -ne $frameType -and $map.ContainsKey([int]$frameType)) { return $map[[int]$frameType] }
    $frameTypeId = ""
    if ($null -ne $RawItem.PSObject.Properties["frameTypeId"]) { $frameTypeId = [string]$RawItem.frameTypeId }
    if ($frameTypeId -match "Unique") { return "UNIQUE" }
    if ($frameTypeId -match "Rare") { return "RARE" }
    if ($frameTypeId -match "Magic") { return "MAGIC" }
    if ($frameTypeId -match "Relic") { return "RELIC" }
    return "NORMAL"
}
function ConvertTo-Poe1CnPobItemText {
    <#
    .SYNOPSIS
        Convert one snapshot item (normalized + raw JSON object) into a PoB
        item text block. Returns @{ Text; Warnings; ModsTotal; ModsTranslated;
        Skipped; Kind; GemGroups; AbyssJewels }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        $NormalizedItem,
        $RawItem,
        [switch]$ClusterJewels,
        $Stats,
        [string]$JewelRadius = ""
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    $warnings = New-Object System.Collections.Generic.List[string]
    $modsTotal = 0
    $modsTranslated = 0
    $lines = New-Object System.Collections.Generic.List[string]

    if ($null -eq $RawItem) { $RawItem = $NormalizedItem }
    $rarity = Get-Poe1CnPobRarity -RawItem $RawItem
    $cnName = ""
    if ($null -ne $RawItem.PSObject.Properties["name"]) { $cnName = [string]$RawItem.name }
    $cnTypeLine = ""
    if ($null -ne $RawItem.PSObject.Properties["typeLine"]) { $cnTypeLine = [string]$RawItem.typeLine }
    $cnBaseType = ""
    if ($null -ne $RawItem.PSObject.Properties["baseType"]) { $cnBaseType = [string]$RawItem.baseType }
    if ([string]::IsNullOrWhiteSpace($cnBaseType)) { $cnBaseType = $cnTypeLine }

    # base type is mandatory: PoB drops the whole item without it
    $baseTranslation = Convert-Poe1CnPobName -Table $Table -Text $cnBaseType -Kind "base"
    if (-not $baseTranslation.Ok) {
        $warnings.Add("untranslated base type '$cnBaseType' -> item dropped")
        return @{
            Text = $null; Warnings = $warnings.ToArray(); ModsTotal = 0; ModsTranslated = 0
            Skipped = $true; GemGroups = @(); AbyssJewels = @()
        }
    }
    $enBase = $baseTranslation.En
    $isCluster = ($enBase -match "Cluster Jewel$")
    $enTitle = $null
    if ($rarity -eq "UNIQUE" -or $rarity -eq "RELIC") {
        $unique = Convert-Poe1CnPobName -Table $Table -Text $cnName -Kind "unique"
        if ($unique.Ok) {
            $enTitle = $unique.En
        } else {
            $enTitle = $cnName
            $warnings.Add("untranslated unique name '$cnName' (kept as-is)")
        }
    } elseif ($rarity -eq "RARE") {
        $enTitle = "Item"
    }

    $lines.Add("Rarity: " + $rarity)
    if ($null -ne $enTitle) {
        $lines.Add($enTitle)
        $lines.Add($enBase)
    } else {
        # normal / magic items: PoB matches the base type by exact/partial name
        $lines.Add($enBase)
    }
    if (-not [string]::IsNullOrWhiteSpace($JewelRadius)) {
        $lines.Add("Radius: " + $JewelRadius)
    }

    # armour / energy shield / evasion values (local base values, mods apply on top)
    $armourValue = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.Armour
    if ($null -ne $armourValue -and $armourValue -ne "") { $lines.Add("Armour: " + $armourValue) }
    $evasionValue = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.Evasion
    if ($null -ne $evasionValue -and $evasionValue -ne "") { $lines.Add("Evasion: " + $evasionValue) }
    $esValue = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.EnergyShield
    if ($null -ne $esValue -and $esValue -ne "") { $lines.Add("Energy Shield: " + $esValue) }
    $wardValue = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.Ward
    if ($null -ne $wardValue -and $wardValue -ne "") { $lines.Add("Ward: " + $wardValue) }

    # influences (display only, but keeps the imported item faithful)
    $influenceFields = @("shaper", "elder", "crusader", "redeemer", "hunter", "warlord")
    $influences = $null
    if ($null -ne $RawItem.PSObject.Properties["influences"]) { $influences = $RawItem.influences }
    if ($null -ne $influences) {
        foreach ($field in $influenceFields) {
            $flag = $null
            if ($influences -is [System.Collections.IDictionary]) {
                if ($influences.Contains($field)) { $flag = $influences[$field] }
            } elseif ($null -ne $influences.PSObject.Properties[$field]) {
                $flag = $influences.PSObject.Properties[$field].Value
            }
            if ($flag) {
                $label = $field.Substring(0, 1).ToUpper() + $field.Substring(1)
                $lines.Add($label + " Item")
            }
        }
    }
    if ($null -ne $RawItem.PSObject.Properties["searing"] -and $RawItem.searing) { $lines.Add("Searing Exarch Item") }
    if ($null -ne $RawItem.PSObject.Properties["tangled"] -and $RawItem.tangled) { $lines.Add("Eater of Worlds Item") }

    $uniqueId = $null
    if ($null -ne $RawItem.PSObject.Properties["id"]) { $uniqueId = [string]$RawItem.id }
    if ([string]::IsNullOrWhiteSpace($uniqueId) -and $null -ne $NormalizedItem -and $null -ne $NormalizedItem.PSObject.Properties["itemKey"]) {
        $uniqueId = [string]$NormalizedItem.itemKey
    }
    if (-not [string]::IsNullOrWhiteSpace($uniqueId)) { $lines.Add("Unique ID: " + $uniqueId) }

    $ilvl = $null
    if ($null -ne $RawItem.PSObject.Properties["ilvl"]) { $ilvl = $RawItem.ilvl }
    if ($null -ne $ilvl -and [int]$ilvl -gt 0) { $lines.Add("Item Level: " + [string]$ilvl) }

    $quality = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.Quality
    if ($null -ne $quality -and $quality -ne "") {
        $qm = [regex]::Match([string]$quality, "\d+")
        if ($qm.Success) { $lines.Add("Quality: " + $qm.Value) }
    }
    $catalystQuality = Get-Poe1CnPobItemProperty -RawItem $RawItem -Name $c.QualityRes
    if ($null -ne $catalystQuality -and $catalystQuality -ne "") {
        $qm = [regex]::Match([string]$catalystQuality, "\d+")
        if ($qm.Success) { $lines.Add("Quality (Resistance Modifiers): " + $qm.Value + "%") }
    }

    # sockets: colors joined by '-' inside a link group, ' ' between groups
    $rawSockets = Get-Poe1CnPobRawList -Object $RawItem -Name "sockets"
    if ($rawSockets.Count -gt 0) {
        $parts = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $rawSockets.Count; $i++) {
            $socket = $rawSockets[$i]
            $colour = "W"
            if ($null -ne $socket.PSObject.Properties["sColour"] -and -not [string]::IsNullOrEmpty([string]$socket.sColour)) {
                $colour = [string]$socket.sColour
            }
            if ($i -gt 0) {
                $prevGroup = 0
                if ($null -ne $rawSockets[$i - 1].PSObject.Properties["group"]) { $prevGroup = [int]$rawSockets[$i - 1].group }
                $curGroup = $prevGroup
                if ($null -ne $socket.PSObject.Properties["group"]) { $curGroup = [int]$socket.group }
                if ($curGroup -eq $prevGroup) { $parts.Add("-") } else { $parts.Add(" ") }
            }
            $parts.Add($colour)
        }
        $lines.Add("Sockets: " + ($parts -join ""))
    }

    # Note: the CN API requirement level includes socketed gems, which PoB
    # cannot trust. Omitting the LevelReq line makes PoB use the base type
    # requirement, which matches the in-game item.
    $reqLevel = $null

    # mod lines: enchant lines (treated as crafted implicits) then implicits,
    # then explicits in PoB's own section order.
    $enchantLines = New-Object System.Collections.Generic.List[object]
    foreach ($rawLine in (Get-Poe1CnPobRawList -Object $RawItem -Name "enchantMods")) {
        $rawText = Get-Poe1CnPobModEntryText -Entry $rawLine
        foreach ($single in ($rawText -split "\r?\n")) {
            if ([string]::IsNullOrWhiteSpace($single)) { continue }
            $modsTotal++
            $converted = $null
            if ($ClusterJewels) {
                $converted = Convert-Poe1CnPobClusterLine -Table $Table -Line $single -Section "enchant" -Stats $Stats
            }
            if ($null -eq $converted) { $converted = Convert-Poe1CnPobModLine -Table $Table -Line $single -Stats $Stats }
            if ($converted.Ok) { $converted.En = Optimize-Poe1CnPobEnModLine -Line $converted.En; $modsTranslated++ } else { $warnings.Add("untranslated enchant mod: $single") }
            $enchantLines.Add($converted.En)
        }
    }
    $implicitLines = New-Object System.Collections.Generic.List[object]
    foreach ($rawLine in (Get-Poe1CnPobRawList -Object $RawItem -Name "implicitMods")) {
        $rawText = Get-Poe1CnPobModEntryText -Entry $rawLine
        foreach ($single in ($rawText -split "\r?\n")) {
            if ([string]::IsNullOrWhiteSpace($single)) { continue }
            $modsTotal++
            $converted = $null
            if ($ClusterJewels) {
                $converted = Convert-Poe1CnPobClusterLine -Table $Table -Line $single -Section "explicit" -Stats $Stats
            }
            if ($null -eq $converted) { $converted = Convert-Poe1CnPobModLine -Table $Table -Line $single -Stats $Stats }
            if ($converted.Ok) { $converted.En = Optimize-Poe1CnPobEnModLine -Line $converted.En; $modsTranslated++ } else { $warnings.Add("untranslated implicit mod: $single") }
            $implicitLines.Add($converted.En)
        }
    }
    $explicitLines = New-Object System.Collections.Generic.List[object]
    $explicitSources = @(
        @{ Field = "craftedMods"; Prefix = "{crafted}" },
        @{ Field = "fracturedMods"; Prefix = "{fractured}" },
        @{ Field = "explicitMods"; Prefix = "" },
        @{ Field = "utilityMods"; Prefix = "" },
        @{ Field = "veiledMods"; Prefix = "{crafted}" },
        @{ Field = "desecratedMods"; Prefix = "" }
    )
    foreach ($source in $explicitSources) {
        foreach ($rawLine in (Get-Poe1CnPobRawList -Object $RawItem -Name $source.Field)) {
            $linePrefix = $source.Prefix
            $lineText = Get-Poe1CnPobModEntryText -Entry $rawLine
            if ($null -ne $rawLine -and $null -ne $rawLine.PSObject.Properties["flags"]) {
                $flags = $rawLine.flags
                if ($null -ne $flags) {
                    if ($null -ne $flags.PSObject.Properties["fractured"] -and $flags.fractured) { $linePrefix = "{fractured}" }
                    if ($null -ne $flags.PSObject.Properties["crafted"] -and $flags.crafted) { $linePrefix = "{crafted}" }
                    if ($null -ne $flags.PSObject.Properties["mutated"] -and $flags.mutated) { $linePrefix = "{mutated}" }
                    if ($null -ne $flags.PSObject.Properties["desecrated"] -and $flags.desecrated) { $linePrefix = "" }
                }
            }
            foreach ($single in ($lineText -split "\r?\n")) {
                if ([string]::IsNullOrWhiteSpace($single)) { continue }
                $modsTotal++
                $converted = $null
                if ($ClusterJewels) {
                    $converted = Convert-Poe1CnPobClusterLine -Table $Table -Line $single -Section "explicit" -Stats $Stats
                }
                if ($null -eq $converted) { $converted = Convert-Poe1CnPobModLine -Table $Table -Line $single -Stats $Stats }
                if ($converted.Ok) { $converted.En = Optimize-Poe1CnPobEnModLine -Line $converted.En; $modsTranslated++ } else { $warnings.Add("untranslated mod: $single") }
                $explicitLines.Add($linePrefix + $converted.En)
            }
        }
    }

    $implicitCount = $enchantLines.Count + $implicitLines.Count
    $lines.Add("Implicits: " + [string]$implicitCount)
    foreach ($line in $enchantLines) { $lines.Add("{crafted}" + $line) }
    foreach ($line in $implicitLines) { $lines.Add($line) }
    foreach ($line in $explicitLines) { $lines.Add($line) }
    if ($null -ne $RawItem.PSObject.Properties["corrupted"] -and $RawItem.corrupted) { $lines.Add("Corrupted") }

    # group socketed items: gems -> skill groups, abyss jewels -> extra items
    $gemGroups = New-Object System.Collections.Generic.List[object]
    $abyssJewels = New-Object System.Collections.Generic.List[object]
    $socketed = Get-Poe1CnPobRawList -Object $RawItem -Name "socketedItems"
    if ($socketed.Count -gt 0) {
        $groupMap = @{}
        foreach ($child in $socketed) {
            $isAbyss = $false
            if ($null -ne $child.PSObject.Properties["abyssJewel"] -and $child.abyssJewel) { $isAbyss = $true }
            if ($isAbyss) {
                $abyssJewels.Add($child)
                continue
            }
            $cnGemName = ""
            if ($null -ne $child.PSObject.Properties["typeLine"]) { $cnGemName = [string]$child.typeLine }
            if ([string]::IsNullOrWhiteSpace($cnGemName) -and $null -ne $child.PSObject.Properties["baseType"]) { $cnGemName = [string]$child.baseType }
            $gemTrans = Convert-Poe1CnPobName -Table $Table -Text $cnGemName -Kind "gem"
            if (-not $gemTrans.Ok) {
                $warnings.Add("untranslated gem '$cnGemName' -> gem skipped")
                continue
            }
            $gemLevel = 1
            $gemQuality = 0
            foreach ($prop in (Get-Poe1CnPobRawList -Object $child -Name "properties")) {
                $propName = ""
                if ($null -ne $prop.PSObject.Properties["name"]) { $propName = [string]$prop.name }
                $propName = Convert-Poe1CnPobPropertyName -Name $propName
                $values = Get-Poe1CnPobRawList -Object $prop -Name "values"
                if ($values.Count -eq 0) { continue }
                $first = @($values[0])
                if ($first.Count -eq 0) { continue }
                $num = [regex]::Match([string]$first[0], "\d+")
                if (-not $num.Success) { continue }
                if ($propName -eq "Level") { $gemLevel = [int]$num.Value }
                elseif ($propName -eq "Quality") { $gemQuality = [int]$num.Value }
            }
            $socketIndex = 0
            if ($null -ne $child.PSObject.Properties["socket"]) { $socketIndex = [int]$child.socket }
            $groupIndex = 0
            if ($socketIndex -ge 0 -and $socketIndex -lt $rawSockets.Count) {
                if ($null -ne $rawSockets[$socketIndex].PSObject.Properties["group"]) { $groupIndex = [int]$rawSockets[$socketIndex].group }
            }
            if (-not $groupMap.ContainsKey($groupIndex)) { $groupMap[$groupIndex] = New-Object System.Collections.Generic.List[object] }
            $groupMap[$groupIndex].Add([pscustomobject]@{ NameSpec = $gemTrans.En; Level = $gemLevel; Quality = $gemQuality; Socket = $socketIndex })
        }
        foreach ($groupIndex in @($groupMap.Keys | Sort-Object)) {
            $gems = @($groupMap[$groupIndex] | Sort-Object -Property Socket)
            if ($gems.Count -eq 0) { continue }
            $gemGroups.Add([pscustomobject]@{ Group = $groupIndex; Gems = $gems })
        }
    }
    return @{
        Text = ($lines -join "`n")
        Warnings = $warnings.ToArray()
        ModsTotal = $modsTotal
        ModsTranslated = $modsTranslated
        Skipped = $false
        IsCluster = $isCluster
        GemGroups = $gemGroups.ToArray()
        AbyssJewels = $abyssJewels.ToArray()
        Rarity = $rarity
        BaseType = $enBase
        UniqueId = $uniqueId
    }
}

function Convert-Poe1CnPobClusterLine {
    <#
    .SYNOPSIS
        Translate one cluster jewel enchant / explicit line. Returns $null when
        the line is not a cluster specific line (caller falls back to generic
        mod translation).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line,
        [ValidateSet("enchant", "explicit")][string]$Section = "explicit",
        $Stats
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    $rawText = $Line
    $text = [regex]::Replace($Line, '\[[^\]]*\|([^\]]*)\]', '$1')
    $key = Normalize-Poe1CnPobLookupKey -Text $text
    $grantPrefix = Normalize-Poe1CnPobLookupKey -Text $c.GrantPrefix
    $alsoPrefix = Normalize-Poe1CnPobLookupKey -Text $c.AlsoPrefix
    $notableOne = Normalize-Poe1CnPobLookupKey -Text $c.NotableOne
    $configPrefix = Normalize-Poe1CnPobLookupKey -Text $c.ConfigPrefix

    function Convert-Poe1CnPobTreeName([string]$CnName) {
        if ([string]::IsNullOrWhiteSpace($CnName)) { return $null }
        if ($null -eq $Table.TreeNameMap) { return $null }
        $nameKey = Normalize-Poe1CnPobLookupKey -Text $CnName
        if ($Table.TreeNameMap.ContainsKey($nameKey)) { return [string]$Table.TreeNameMap[$nameKey] }
        if ($Table.TreeNameMap.ContainsKey($CnName.Trim())) { return [string]$Table.TreeNameMap[$CnName.Trim()] }
        return $null
    }

    if ($key.StartsWith($grantPrefix)) {
        $inner = $key.Substring($grantPrefix.Length).Trim()
        return @{ Ok = $true; En = "Added Small Passive Skills grant: " + (Convert-Poe1CnPobClusterStat -Table $Table -Text $inner -Stats $Stats); Note = "cluster-grant" }
    }
    if ($key.StartsWith($alsoPrefix)) {
        $inner = $key.Substring($alsoPrefix.Length).Trim()
        return @{ Ok = $true; En = "Added Small Passive Skills also grant: " + (Convert-Poe1CnPobClusterStat -Table $Table -Text $inner -Stats $Stats); Note = "cluster-also" }
    }
    $mAdds = [regex]::Match($key, '^[^0-9]*(\d+)\s*' + [regex]::Escape((ConvertFrom-Poe1CnPobB64 "5Liq5aSp6LWL5oqA6IO9")) + '$')
    if ($mAdds.Success) {
        return @{ Ok = $true; En = "Adds " + $mAdds.Groups[1].Value + " Passive Skills"; Note = "cluster-adds" }
    }
    $mSockets = [regex]::Match($key, '^[^0-9]*(\d+)\s*' + [regex]::Escape((ConvertFrom-Poe1CnPobB64 "5Liq5aKe5Yqg55qE5aSp6LWL5Li654+g5a6d5qe9")) + '$')
    if ($mSockets.Success) {
        return @{ Ok = $true; En = $mSockets.Groups[1].Value + " Added Passive Skills are Jewel Sockets"; Note = "cluster-sockets" }
    }
    $mNotable = [regex]::Match($key, '^' + [regex]::Escape($notableOne) + '\s*(.+)$')
    if ($mNotable.Success) {
        $cnName = $mNotable.Groups[1].Value.Trim()
        $enName = Convert-Poe1CnPobTreeName -CnName $cnName
        if ($null -ne $enName -and $enName.Length -gt 0) {
            return @{ Ok = $true; En = "1 Added Passive Skill is " + $enName; Note = "cluster-notable" }
        }
        return $null
    }
    # anointment / "Allocates <passive>" lines on jewellery
    $mAlloc = [regex]::Match($rawText, '^\s*' + [regex]::Escape($c.ConfigPrefix) + '\s*\[[^|\]]*\|([^\]]+)\]\s*$')
    if ($mAlloc.Success) {
        $cnName = $mAlloc.Groups[1].Value.Trim()
        $enName = Convert-Poe1CnPobTreeName -CnName $cnName
        if ($null -ne $enName -and $enName.Length -gt 0) {
            return @{ Ok = $true; En = "Allocates " + $enName; Note = "anoint" }
        }
        return $null
    }
    return $null
}

function Convert-Poe1CnPobClusterStat {
    <#
    .SYNOPSIS
        Translate the stat part of a cluster jewel "Added Small Passive Skills
        grant:" line. English remains English, CN goes through the templates.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        $Stats
    )
    if (-not (Test-Poe1CnPobCjk -Text $Text)) { return $Text }
    $converted = Convert-Poe1CnPobModLine -Table $Table -Line $Text -Stats $Stats
    if ($converted.Ok) { return $converted.En }
    return $Text
}

# ---------------------------------------------------------------------------
# snapshot loading
# ---------------------------------------------------------------------------

function Get-Poe1CnPobSnapshot {
    <#
    .SYNOPSIS
        Load normalized summary/items and the raw snapshot files needed for the
        PoB export.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$SnapshotDir)
    $normalizedDir = Join-Path -Path $SnapshotDir -ChildPath "normalized"
    $rawDir = Join-Path -Path $SnapshotDir -ChildPath "raw"
    $summary = Read-Poe1CnJson -Path (Join-Path -Path $normalizedDir -ChildPath "summary.json")
    $items = Read-Poe1CnJson -Path (Join-Path -Path $normalizedDir -ChildPath "items.json")
    $rawItems = Read-Poe1CnJson -Path (Join-Path -Path $rawDir -ChildPath "items.json")
    $rawPassives = Read-Poe1CnJson -Path (Join-Path -Path $rawDir -ChildPath "passives.json")
    if ($null -eq $summary -or $null -eq $items) {
        throw "snapshot is missing normalized summary.json/items.json: $SnapshotDir"
    }
    return @{
        Summary = $summary
        Items = $items
        RawItems = $rawItems
        RawPassives = $rawPassives
        SnapshotDir = $SnapshotDir
    }
}

function Get-Poe1CnPobSnapshotId {
    <#
    .SYNOPSIS
        Snapshot id from the directory name (fallback: normalized summary).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$SnapshotDir, $Summary)
    $dirName = [IO.Path]::GetFileName($SnapshotDir.TrimEnd("\", "/"))
    if (-not [string]::IsNullOrWhiteSpace($dirName)) { return $dirName }
    if ($null -ne $Summary -and $null -ne $Summary.PSObject.Properties["snapshotId"]) { return [string]$Summary.snapshotId }
    return "unknown"
}

# ---------------------------------------------------------------------------
# build file generation (XML)
# ---------------------------------------------------------------------------

function New-Poe1CnPobXmlBuilder {
    <#
    .SYNOPSIS
        Return a state object used to append XML lines with indentation.
    #>
    [CmdletBinding()]
    param()
    return @{ Lines = (New-Object System.Collections.Generic.List[string]); Depth = 0 }
}

function Add-Poe1CnPobXmlLine {
    <#
    .SYNOPSIS
        Append an indented raw XML line to the builder.
    #>
    [CmdletBinding()]
    param($Builder, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Line)
    $indent = ""
    for ($i = 0; $i -lt $Builder.Depth; $i++) { $indent += "`t" }
    $Builder.Lines.Add($indent + $Line)
}

function New-Poe1CnPobBuildXml {
    <#
    .SYNOPSIS
        Compose the complete PoB build XML text from the prepared build data.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$BuildData)
    $b = New-Poe1CnPobXmlBuilder
    Add-Poe1CnPobXmlLine $b '<?xml version="1.0" encoding="UTF-8"?>'
    Add-Poe1CnPobXmlLine $b '<PathOfBuilding>'

    # Build section
    $b.Depth = 1
    $buildAttrs = New-Object System.Collections.Generic.List[string]
    $buildAttrs.Add('ascendClassName="' + (ConvertTo-Poe1CnPobXmlAttr $BuildData.AscendClassName) + '"')
    $buildAttrs.Add('bandit="None"')
    $buildAttrs.Add('characterLevelAutoMode="false"')
    $buildAttrs.Add('className="' + (ConvertTo-Poe1CnPobXmlAttr $BuildData.ClassName) + '"')
    $buildAttrs.Add('level="' + [string]$BuildData.Level + '"')
    $buildAttrs.Add('mainSocketGroup="' + [string]$BuildData.MainSocketGroup + '"')
    $buildAttrs.Add('pantheonMajorGod="None"')
    $buildAttrs.Add('pantheonMinorGod="None"')
    $buildAttrs.Add('targetVersion="' + $script:Poe1CnPobTargetVersion + '"')
    $buildAttrs.Add('viewMode="SKILLS"')
    Add-Poe1CnPobXmlLine $b ('<Build ' + ($buildAttrs -join " ") + '>')
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '</Build>'

    # Config section (defaults; bandit/pantheon are loaded from Build attributes)
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '<Config activeConfigSet="1">'
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '<ConfigSet id="1" title="Default"/>'
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '</Config>'

    # Import section
    Add-Poe1CnPobXmlLine $b '<Import exportParty="false"/>'

    # Items section
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '<Items activeItemSet="1" showStatDifferences="true" useSecondWeaponSet="false">'
    $b.Depth = 2
    foreach ($item in $BuildData.Items) {
        Add-Poe1CnPobXmlLine $b ('<Item id="' + [string]$item.Id + '">')
        foreach ($textLine in ($item.Text -split "\n")) {
            $b.Lines.Add((ConvertTo-Poe1CnPobXmlEscape $textLine))
        }
        Add-Poe1CnPobXmlLine $b '</Item>'
    }
    Add-Poe1CnPobXmlLine $b '<ItemSet id="1" title="Default" useSecondWeaponSet="false">'
    $b.Depth = 3
    foreach ($slot in $BuildData.Slots) {
        $active = ""
        if ($slot.Active) { $active = ' active="true"' }
        Add-Poe1CnPobXmlLine $b ('<Slot itemId="' + [string]$slot.ItemId + '" itemPbURL="" name="' + (ConvertTo-Poe1CnPobXmlAttr $slot.Name) + '"' + $active + '/>')
    }
    foreach ($jewelSocket in $BuildData.JewelSocketUrls) {
        Add-Poe1CnPobXmlLine $b ('<SocketIdURL itemPbURL="" name="' + (ConvertTo-Poe1CnPobXmlAttr $jewelSocket.Name) + '" nodeId="' + [string]$jewelSocket.NodeId + '"/>')
    }
    Add-Poe1CnPobXmlLine $b '</ItemSet>'
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '<TradeSearchWeights/>'
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '</Items>'

    # Notes / Party
    Add-Poe1CnPobXmlLine $b '<Notes/>'
    Add-Poe1CnPobXmlLine $b '<Party ShowAdvanceTools="false" append="false" destination="All"/>'

    # Skills section
    Add-Poe1CnPobXmlLine $b '<Skills activeSkillSet="1" defaultGemLevel="normalMaximum" defaultGemQuality="0" showLegacyGems="false" showSupportGemTypes="ALL" sortGemsByDPS="true" sortGemsByDPSField="CombinedDPS">'
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '<SkillSet id="1">'
    $b.Depth = 3
    foreach ($group in $BuildData.SkillGroups) {
        Add-Poe1CnPobXmlLine $b ('<Skill enabled="true" includeInFullDPS="nil" mainActiveSkill="1" mainActiveSkillCalcs="1" slot="' + (ConvertTo-Poe1CnPobXmlAttr $group.Slot) + '">')
        $b.Depth = 4
        foreach ($gem in $group.Gems) {
            $gemAttrs = New-Object System.Collections.Generic.List[string]
            if (-not [string]::IsNullOrEmpty([string]$gem.GemId)) {
                $gemAttrs.Add('gemId="' + (ConvertTo-Poe1CnPobXmlAttr $gem.GemId) + '"')
            }
            $gemAttrs.Add('count="1"')
            $gemAttrs.Add('enableGlobal1="true"')
            $gemAttrs.Add('enableGlobal2="false"')
            $gemAttrs.Add('enabled="true"')
            $gemAttrs.Add('level="' + [string]$gem.Level + '"')
            $gemAttrs.Add('nameSpec="' + (ConvertTo-Poe1CnPobXmlAttr $gem.NameSpec) + '"')
            $gemAttrs.Add('quality="' + [string]$gem.Quality + '"')
            if (-not [string]::IsNullOrEmpty([string]$gem.SkillId)) {
                $gemAttrs.Add('skillId="' + (ConvertTo-Poe1CnPobXmlAttr $gem.SkillId) + '"')
            }
            if (-not [string]::IsNullOrEmpty([string]$gem.VariantId)) {
                $gemAttrs.Add('variantId="' + (ConvertTo-Poe1CnPobXmlAttr $gem.VariantId) + '"')
            }
            Add-Poe1CnPobXmlLine $b ('<Gem ' + ($gemAttrs -join " ") + '/>')
        }
        $b.Depth = 3
        Add-Poe1CnPobXmlLine $b '</Skill>'
    }
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '</SkillSet>'
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '</Skills>'

    # Tree section
    Add-Poe1CnPobXmlLine $b '<Tree activeSpec="1">'
    $b.Depth = 2
    $specAttrs = New-Object System.Collections.Generic.List[string]
    $specAttrs.Add('ascendClassId="' + [string]$BuildData.AscendClassId + '"')
    $specAttrs.Add('classId="' + [string]$BuildData.ClassId + '"')
    $specAttrs.Add('clusterHashFormatVersion="2"')
    if (-not [string]::IsNullOrEmpty([string]$BuildData.MasteryEffects)) {
        $specAttrs.Add('masteryEffects="' + (ConvertTo-Poe1CnPobXmlAttr $BuildData.MasteryEffects) + '"')
    }
    $specAttrs.Add('nodes="' + [string]::Join(",", @($BuildData.Nodes)) + '"')
    $specAttrs.Add('secondaryAscendClassId="0"')
    $specAttrs.Add('title="Default"')
    $specAttrs.Add('treeVersion="' + $BuildData.TreeVersion + '"')
    Add-Poe1CnPobXmlLine $b ('<Spec ' + ($specAttrs -join " ") + '>')
    $b.Depth = 3
    Add-Poe1CnPobXmlLine $b '<Sockets>'
    $b.Depth = 4
    foreach ($socket in $BuildData.Sockets) {
        Add-Poe1CnPobXmlLine $b ('<Socket itemId="' + [string]$socket.ItemId + '" nodeId="' + [string]$socket.NodeId + '"/>')
    }
    $b.Depth = 3
    Add-Poe1CnPobXmlLine $b '</Sockets>'
    Add-Poe1CnPobXmlLine $b '<Overrides/>'
    $b.Depth = 2
    Add-Poe1CnPobXmlLine $b '</Spec>'
    $b.Depth = 1
    Add-Poe1CnPobXmlLine $b '</Tree>'

    Add-Poe1CnPobXmlLine $b '<TreeView searchStr="" showStatDifferences="true" zoomLevel="3" zoomX="0" zoomY="0"/>'
    Add-Poe1CnPobXmlLine $b '</PathOfBuilding>'
    return ($b.Lines -join "`n") + "`n"
}

# ---------------------------------------------------------------------------
# dev-mode JSON generation (PoB 2.69 dev build)
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnPobDevItem {
    <#
    .SYNOPSIS
        Clone a raw GGG item object with its name/property/mod strings translated
        to English so PoB's dev-mode JSON import can consume it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Table,
        [Parameter(Mandatory = $true)]$RawItem,
        [switch]$ClusterJewels,
        $Stats
    )
    Initialize-Poe1CnPobConstants
    $c = $script:Poe1CnPobConst
    $copy = ConvertFrom-Poe1CnJsonText -Text ($RawItem | ConvertTo-Json -Depth 20)
    $isGem = ($null -ne $RawItem.PSObject.Properties["support"]) -and ($null -ne $RawItem.PSObject.Properties["socket"])
    $frameTypeId = ""
    if ($null -ne $RawItem.PSObject.Properties["frameTypeId"]) { $frameTypeId = [string]$RawItem.frameTypeId }
    if ($isGem) {
        $gemTrans = Convert-Poe1CnPobName -Table $Table -Text ([string]$copy.typeLine) -Kind "gem"
        if ($gemTrans.Ok) { $copy.typeLine = $gemTrans.En }
        $copy.name = ""
    } else {
        $cnBase = ""
        if ($null -ne $RawItem.PSObject.Properties["baseType"]) { $cnBase = [string]$RawItem.baseType }
        if ([string]::IsNullOrWhiteSpace($cnBase) -and $null -ne $RawItem.PSObject.Properties["typeLine"]) { $cnBase = [string]$RawItem.typeLine }
        $baseTrans = Convert-Poe1CnPobName -Table $Table -Text $cnBase -Kind "base"
        if ($baseTrans.Ok) {
            $copy.baseType = $baseTrans.En
            $copy.typeLine = $baseTrans.En
        }
        $nameText = ""
        if ($null -ne $RawItem.PSObject.Properties["name"]) { $nameText = [string]$RawItem.name }
        if ($frameTypeId -eq "Unique") {
            $nameTrans = Convert-Poe1CnPobName -Table $Table -Text $nameText -Kind "unique"
            if ($nameTrans.Ok) { $copy.name = $nameTrans.En }
        } elseif ($frameTypeId -eq "Rare") {
            # PoB only needs a display title here; keep the file free of CN names
            $copy.name = "Item"
        }
    }
    # translate property / requirement names consumed by ImportItem / ImportSocketedItems
    foreach ($field in @("properties", "requirements")) {
        if ($null -eq $copy.PSObject.Properties[$field]) { continue }
        foreach ($entry in @($copy.$field)) {
            if ($null -eq $entry) { continue }
            if ($null -ne $entry.PSObject.Properties["name"]) {
                $entry.name = Convert-Poe1CnPobPropertyName -Name ([string]$entry.name)
            }
        }
    }
    if ($null -ne $copy.PSObject.Properties["socketedItems"] -and $null -ne $copy.socketedItems) {
        $newChildren = New-Object System.Collections.Generic.List[object]
        foreach ($child in @($copy.socketedItems)) {
            if ($null -eq $child) { continue }
            $childTrans = ConvertTo-Poe1CnPobDevItem -Table $Table -RawItem $child -ClusterJewels:$ClusterJewels -Stats $Stats
            $newChildren.Add($childTrans)
        }
        $copy.socketedItems = $newChildren.ToArray()
    }
    foreach ($field in @("implicitMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods", "enchantMods")) {
        if ($null -eq $copy.PSObject.Properties[$field]) { continue }
        $list = @($copy.$field)
        if ($list.Count -eq 0) { continue }
        $newList = New-Object System.Collections.Generic.List[object]
        foreach ($entry in $list) {
            if ($null -eq $entry) { continue }
            $desc = $entry
            $flags = $null
            if ($null -ne $entry.PSObject.Properties["description"]) { $desc = [string]$entry.description; if ($null -ne $entry.PSObject.Properties["flags"]) { $flags = $entry.flags } }
            $converted = $null
            if ($ClusterJewels) { $converted = Convert-Poe1CnPobClusterLine -Table $Table -Line ([string]$desc) -Section ($(if ($field -eq "enchantMods") { "enchant" } else { "explicit" })) -Stats $Stats }
            if ($null -eq $converted) { $converted = Convert-Poe1CnPobModLine -Table $Table -Line ([string]$desc) -Stats $Stats }
            $newEntry = [pscustomobject]@{ description = $converted.En }
            if ($null -ne $flags) { $newEntry | Add-Member -MemberType NoteProperty -Name "flags" -Value $flags }
            $newList.Add($newEntry)
        }
        $copy.$field = $newList.ToArray()
    }
    return $copy
}

function New-Poe1CnPobDevJson {
    <#
    .SYNOPSIS
        Build the PoB 2.69 dev-mode JSON object ({"character":{...}}).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$BuildData, [Parameter(Mandatory = $true)]$Snapshot)
    $summary = $Snapshot.Summary
    $passives = $Snapshot.RawPassives
    $character = [pscustomobject]@{
        name = [string]$summary.character.name
        class = [string]$summary.character.class
        league = [string]$summary.character.league
        level = [int]$summary.character.level
        experience = 0
        equipment = @($BuildData.DevEquipment)
        guardian = $null
        passives = $passives
        jewels = @($BuildData.DevJewels)
    }
    return ([pscustomobject]@{ character = $character })
}

# ---------------------------------------------------------------------------
# main export function
# ---------------------------------------------------------------------------

function Export-Poe1CnPoB {
    <#
    .SYNOPSIS
        Export a CN snapshot as a Path of Building build file (XML by default)
        or as a dev-mode JSON object.
    .PARAMETER Root
        Pipeline root directory (holds config.json / lib / data).
    .PARAMETER SnapshotDir
        Snapshot directory (data/snapshots/<id>).
    .PARAMETER OutDir
        Output directory. Defaults to <Root>/pob/<snapshotId>.
    .PARAMETER Character
        Optional character name override (defaults to summary.character.name).
    .PARAMETER Format
        xml (default) or json (PoB 2.69 dev-mode {"character":{...}}).
    .PARAMETER Table
        Translation table injection (see file header).
    .PARAMETER TreeDataDir
        Directory containing TreeData/<version>/tree.lua.
    .PARAMETER Open
        Start config.pobExe with the generated XML file after exporting.
    .PARAMETER NoOpen
        Force no launch (wins over -Open).
    .PARAMETER NoClusterJewels
        Do not generate cluster jewel items (keeps the base tree only).
    .PARAMETER NoTranslate
        Skip translation entirely (structure only, PoB will drop CN items).
    .OUTPUTS
        Hashtable: Path/Format/Warnings/TranslatedPct/ItemsExported/GemsSkipped/
        SnapshotId/TreeNodes/Character/OutputDir/InfoPath/TableSource.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [string]$OutDir,
        [string]$Character,
        [ValidateSet("xml", "json")][string]$Format = "xml",
        $Table,
        [string]$TreeDataDir,
        [switch]$Open,
        [switch]$NoOpen,
        [switch]$NoClusterJewels,
        [switch]$NoTranslate
    )
    Initialize-Poe1CnPobConstants
    $Root = [IO.Path]::GetFullPath($Root)
    $SnapshotDir = [IO.Path]::GetFullPath($SnapshotDir)
    $warnings = New-Object System.Collections.Generic.List[string]
    $config = Get-Poe1CnPobConfig -Root $Root
    $snapshot = Get-Poe1CnPobSnapshot -SnapshotDir $SnapshotDir
    $summary = $snapshot.Summary
    $snapshotId = Get-Poe1CnPobSnapshotId -SnapshotDir $SnapshotDir -Summary $summary
    if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path -Path $Root -ChildPath ("pob\" + $snapshotId) }
    if (-not [IO.Directory]::Exists($OutDir)) { [void][IO.Directory]::CreateDirectory($OutDir) }

    $characterName = $Character
    if ([string]::IsNullOrWhiteSpace($characterName) -and $null -ne $summary.character) { $characterName = [string]$summary.character.name }
    if ([string]::IsNullOrWhiteSpace($characterName)) { $characterName = "Poe1CnCharacter" }

    # translation table
    if ($NoTranslate) {
        $resolved = @{ Table = (New-Poe1CnPobEmptyTable -Source "disabled"); Warnings = @() }
    } else {
        $resolved = Resolve-Poe1CnPobTable -Root $Root -Config $config -Table $Table
    }
    $translationTable = $resolved.Table
    foreach ($w in @($resolved.Warnings)) { if (-not [string]::IsNullOrEmpty($w)) { $warnings.Add($w) } }

    # tree data (jewel slot ids) + gem metadata + class mapping
    $treeVersion = $script:Poe1CnPobTreeVersionDefault
    $treeData = Get-Poe1CnPobTreeData -Root $Root -TreeVersion $treeVersion -TreeDataDir $TreeDataDir
    foreach ($w in @($treeData.Warnings)) { if (-not [string]::IsNullOrEmpty($w)) { $warnings.Add($w) } }
    $gemData = Get-Poe1CnPobGemData -Root $Root -Config $config
    foreach ($w in @($gemData.Warnings)) { if (-not [string]::IsNullOrEmpty($w)) { $warnings.Add($w) } }
    $ascendancy = ""
    if ($null -ne $summary.character -and $null -ne $summary.character.PSObject.Properties["class"]) { $ascendancy = [string]$summary.character.class }
    $classInfo = Get-Poe1CnPobClassInfo -AscendancyName $ascendancy
    if (-not $classInfo.Ok) { $warnings.Add("unknown ascendancy '$ascendancy'; tree class ids may be wrong") }

    # passive tree nodes / masteries
    $nodes = New-Object System.Collections.Generic.List[int]
    $masteryParts = New-Object System.Collections.Generic.List[string]
    $passives = $snapshot.RawPassives
    if ($null -ne $passives) {
        foreach ($h in (Get-Poe1CnPobRawList -Object $passives -Name "hashes")) {
            $id = 0
            if ([int]::TryParse([string]$h, [ref]$id) -and $id -gt 0 -and -not $nodes.Contains($id)) { $nodes.Add($id) }
        }
        $masteries = $null
        if ($null -ne $passives.PSObject.Properties["mastery_effects"]) { $masteries = $passives.mastery_effects }
        if ($null -ne $masteries) {
            $masteryIds = New-Object System.Collections.Generic.List[int]
            foreach ($prop in $masteries.PSObject.Properties) {
                $nodeId = 0
                if ([int]::TryParse([string]$prop.Name, [ref]$nodeId)) { $masteryIds.Add($nodeId) }
            }
            $masteryIds.Sort()
            foreach ($nodeId in $masteryIds) {
                $effect = $masteries.PSObject.Properties[[string]$nodeId].Value
                $effectId = 0
                if ([int]::TryParse([string]$effect, [ref]$effectId)) {
                    $masteryParts.Add("{$nodeId,$effectId}")
                }
            }
        }
    } else {
        $p = $null
        if ($null -ne $summary.PSObject.Properties["passives"]) { $p = $summary.passives }
        foreach ($h in (Get-Poe1CnPobRawList -Object $p -Name "hashes")) {
            $id = 0
            if ([int]::TryParse([string]$h, [ref]$id) -and $id -gt 0 -and -not $nodes.Contains($id)) { $nodes.Add($id) }
        }
        $warnings.Add("raw passives.json missing; tree masteries may be incomplete")
    }

    # stat usage counters (for the export info file / coverage report)
    $stats = @{}
    $itemTexts = New-Object System.Collections.Generic.List[object]
    $itemsInfo = New-Object System.Collections.Generic.List[object]
    $slotEntries = New-Object System.Collections.Generic.List[object]
    $skillGroups = New-Object System.Collections.Generic.List[object]
    $specSockets = New-Object System.Collections.Generic.List[object]
    $jewelSocketUrls = New-Object System.Collections.Generic.List[object]
    $modsTotal = 0
    $modsTranslated = 0
    $itemsExported = 0
    $gemsSkipped = 0
    $nextItemId = 1

    $normalizedEquipment = New-Object System.Collections.Generic.List[object]
    $normalizedAll = Get-Poe1CnPobRawList -Object $snapshot.Items -Name "items"
    foreach ($ni in $normalizedAll) {
        if ($null -eq $ni) { continue }
        $kind = ""
        if ($null -ne $ni.PSObject.Properties["locationKind"]) { $kind = [string]$ni.locationKind }
        if ($kind -eq "equipment") { $normalizedEquipment.Add($ni) }
    }
    $rawItems = @()
    if ($null -ne $snapshot.RawItems) { $rawItems = Get-Poe1CnPobRawList -Object $snapshot.RawItems -Name "items" }

    # --- equipment items ---
    foreach ($ni in $normalizedEquipment) {
        $rawItem = $null
        if ($null -ne $ni.PSObject.Properties["rawIndex"]) {
            $rawIndex = [int]$ni.rawIndex
            if ($rawIndex -ge 0 -and $rawIndex -lt $rawItems.Count) { $rawItem = $rawItems[$rawIndex] }
        }
        if ($null -eq $rawItem) {
            $warnings.Add("raw item missing for equipment slot '$([string]$ni.slot)'; item skipped")
            continue
        }
        $converted = ConvertTo-Poe1CnPobItemText -Table $translationTable -NormalizedItem $ni -RawItem $rawItem -ClusterJewels:(-not $NoClusterJewels) -Stats $stats
        foreach ($w in @($converted.Warnings)) { $warnings.Add($w) }
        $modsTotal += $converted.ModsTotal
        $modsTranslated += $converted.ModsTranslated
        if ($converted.Skipped) { continue }
        if ($converted.IsCluster -and $NoClusterJewels) {
            $warnings.Add("cluster jewel skipped (-NoClusterJewels)")
            continue
        }
        $slotName = $null
        $inventoryId = ""
        if ($null -ne $rawItem.PSObject.Properties["inventoryId"]) { $inventoryId = [string]$rawItem.inventoryId }
        if ($inventoryId -eq "Flask") {
            $x = 0
            if ($null -ne $rawItem.PSObject.Properties["x"]) { $x = [int]$rawItem.x }
            $slotName = "Flask " + [string]($x + 1)
        } elseif ($script:Poe1CnPobSlotMap.ContainsKey($inventoryId)) {
            $slotName = $script:Poe1CnPobSlotMap[$inventoryId]
        }
        if ([string]::IsNullOrEmpty($slotName)) {
            $warnings.Add("no PoB slot for inventoryId '$inventoryId'; item not equipped")
            continue
        }
        $itemId = $nextItemId
        $nextItemId++
        $itemTexts.Add([pscustomobject]@{ Id = $itemId; Text = $converted.Text })
        $itemsExported++
        $slotEntries.Add([pscustomobject]@{ Name = $slotName; ItemId = $itemId; Active = ($inventoryId -eq "Flask") })
        $itemsInfo.Add([pscustomobject]@{
            ItemId = $itemId; Slot = $slotName; BaseType = $converted.BaseType;
            ModsTotal = $converted.ModsTotal; ModsTranslated = $converted.ModsTranslated;
            IsCluster = [bool]$converted.IsCluster; UniqueId = $converted.UniqueId
        })
        # socketed gems -> skill groups
        foreach ($group in @($converted.GemGroups)) {
            $gems = New-Object System.Collections.Generic.List[object]
            foreach ($gem in @($group.Gems)) {
                $gems.Add($gem)
            }
            $skillGroups.Add([pscustomobject]@{ Slot = $slotName; Gems = $gems.ToArray() })
        }
        # abyss jewels socketed into this item
        $abyssIndex = 0
        foreach ($abyssRaw in @($converted.AbyssJewels)) {
            $abyssIndex++
            $abyssConverted = ConvertTo-Poe1CnPobItemText -Table $translationTable -NormalizedItem $null -RawItem $abyssRaw -Stats $stats
            foreach ($w in @($abyssConverted.Warnings)) { $warnings.Add($w) }
            $modsTotal += $abyssConverted.ModsTotal
            $modsTranslated += $abyssConverted.ModsTranslated
            if ($abyssConverted.Skipped) { continue }
            $abyssId = $nextItemId
            $nextItemId++
            $itemTexts.Add([pscustomobject]@{ Id = $abyssId; Text = $abyssConverted.Text })
            $itemsExported++
            $abyssSlotName = $slotName + " Abyssal Socket " + [string]$abyssIndex
            $slotEntries.Add([pscustomobject]@{ Name = $abyssSlotName; ItemId = $abyssId; Active = $false })
        }
    }

    # --- tree jewels ---
    $treeJewelNormalized = New-Object System.Collections.Generic.List[object]
    foreach ($ni in $normalizedAll) {
        if ($null -eq $ni) { continue }
        $kind = ""
        if ($null -ne $ni.PSObject.Properties["locationKind"]) { $kind = [string]$ni.locationKind }
        if ($kind -eq "tree") { $treeJewelNormalized.Add($ni) }
    }
    $rawTreeJewels = @()
    if ($null -ne $passives) { $rawTreeJewels = Get-Poe1CnPobRawList -Object $passives -Name "items" }
    $treeJewelRawById = @{}
    foreach ($rawJewel in $rawTreeJewels) {
        if ($null -ne $rawJewel.PSObject.Properties["id"]) { $treeJewelRawById[[string]$rawJewel.id] = $rawJewel }
    }
    foreach ($ni in $treeJewelNormalized) {
        $rawItem = $null
        if ($null -ne $ni.PSObject.Properties["itemKey"]) {
            $key = [string]$ni.itemKey
            if ($treeJewelRawById.ContainsKey($key)) { $rawItem = $treeJewelRawById[$key] }
        }
        if ($null -eq $rawItem) {
            $warnings.Add("raw passive tree jewel missing; jewel skipped")
            continue
        }
        $jewelRadiusLabel = ""
        $jx = -1
        if ($null -ne $rawItem.PSObject.Properties["x"]) { $jx = [int]$rawItem.x }
        if ($jx -ge 0 -and $null -ne $passives -and $null -ne $passives.PSObject.Properties["jewel_data"] -and $null -ne $passives.jewel_data) {
            $jdProp = $passives.jewel_data.PSObject.Properties[[string]$jx]
            if ($null -ne $jdProp -and $null -ne $jdProp.Value -and $null -ne $jdProp.Value.PSObject.Properties["radius"]) {
                $rNum = 0
                if ([int]::TryParse([string]$jdProp.Value.radius, [ref]$rNum) -and $rNum -gt 0) {
                    if ($rNum -le 1000) { $jewelRadiusLabel = "Small" }
                    elseif ($rNum -le 1350) { $jewelRadiusLabel = "Medium" }
                    elseif ($rNum -le 1900) { $jewelRadiusLabel = "Large" }
                    else { $jewelRadiusLabel = "Very Large" }
                }
            }
        }
        $converted = ConvertTo-Poe1CnPobItemText -Table $translationTable -NormalizedItem $ni -RawItem $rawItem -ClusterJewels:(-not $NoClusterJewels) -Stats $stats -JewelRadius $jewelRadiusLabel
        foreach ($w in @($converted.Warnings)) { $warnings.Add($w) }
        $modsTotal += $converted.ModsTotal
        $modsTranslated += $converted.ModsTranslated
        if ($converted.Skipped) { continue }
        if ($converted.IsCluster -and $NoClusterJewels) {
            $warnings.Add("cluster jewel skipped (-NoClusterJewels)")
            continue
        }
        $itemId = $nextItemId
        $nextItemId++
        $itemTexts.Add([pscustomobject]@{ Id = $itemId; Text = $converted.Text })
        $itemsExported++
        # socket placement via PoB tree data jewelSlots[item.x + 1]
        $nodeId = 0
        $x = 0
        if ($null -ne $rawItem.PSObject.Properties["x"]) { $x = [int]$rawItem.x }
        if ($treeData.Ok -and $x -ge 0 -and $x -lt $treeData.JewelSlots.Count) { $nodeId = [int]$treeData.JewelSlots[$x] }
        if ($nodeId -le 0) {
            $warnings.Add("no passive tree jewel slot for jewel (x=$x); jewel not socketed")
        } else {
            $specSockets.Add([pscustomobject]@{ ItemId = $itemId; NodeId = $nodeId })
            $jewelSocketUrls.Add([pscustomobject]@{ Name = "Jewel $nodeId"; NodeId = $nodeId })
            if (-not $nodes.Contains($nodeId)) { $nodes.Add($nodeId) }
        }
        $itemsInfo.Add([pscustomobject]@{
            ItemId = $itemId; Slot = "Jewel $nodeId"; BaseType = $converted.BaseType;
            ModsTotal = $converted.ModsTotal; ModsTranslated = $converted.ModsTranslated;
            IsCluster = [bool]$converted.IsCluster; UniqueId = $converted.UniqueId
        })
        if ($converted.IsCluster -and -not $NoClusterJewels) {
            $notables = @()
            foreach ($line in @($converted.Text -split "\n")) {
                $m = [regex]::Match($line, '^1 Added Passive Skill is (.+)$')
                if ($m.Success) { $notables += $m.Groups[1].Value }
            }
            $notableText = "none translated"
            if ($notables.Count -gt 0) { $notableText = ($notables -join ", ") }
            $warnings.Add("cluster jewel '$($converted.BaseType)' in socket $nodeId socketed but its passive nodes are NOT allocated in this XML (notables: $notableText). Allocate them in PoB's tree (or use the dev-mode JSON / PoeCharm import) for full DPS.")
        }
    }

    $nodes.Sort()

    # Enrich gems with the metadata that PoB's SkillsTab:LoadSkill expects.
    # gemId must be the Gems.lua table key of the record whose name matches the
    # translated gem name and whose variantId matches the granted effect / skill
    # id. When no exact record exists the gem is skipped (never guess a gemId).
    $gemsWithoutMetadata = 0
    $resolvedGroups = New-Object System.Collections.Generic.List[object]
    foreach ($group in $skillGroups) {
        $resolvedGems = New-Object System.Collections.Generic.List[object]
        foreach ($gem in $group.Gems) {
            $meta = Get-Poe1CnPobGemMetadata -GemData $gemData -NameSpec $gem.NameSpec
            if ($null -eq $meta) {
                $gemsWithoutMetadata++
                $warnings.Add("gem metadata not found for '$($gem.NameSpec)' in Data/Gems.lua; gem skipped (no gemId guessed)")
                continue
            }
            $gemIdValue = [string]$meta.GemId; if ([string]::IsNullOrWhiteSpace($gemIdValue)) { $gemIdValue = [string]$meta.Key }; $gem | Add-Member -MemberType NoteProperty -Name "GemId" -Value $gemIdValue -Force
            $gem | Add-Member -MemberType NoteProperty -Name "SkillId" -Value ([string]$meta.SkillId) -Force
            $gem | Add-Member -MemberType NoteProperty -Name "VariantId" -Value ([string]$meta.VariantId) -Force
            $gem | Add-Member -MemberType NoteProperty -Name "NameSpec" -Value ([string]$meta.Name) -Force
            $resolvedGems.Add($gem)
        }
        if ($resolvedGems.Count -gt 0) {
            $group | Add-Member -MemberType NoteProperty -Name "Gems" -Value ($resolvedGems.ToArray()) -Force
            $resolvedGroups.Add($group)
        }
    }
    $skillGroups = $resolvedGroups

    # main socket group: group with the most gems (PoB GuessMainSocketGroup)
    $mainSocketGroup = 1
    $bestSize = 0
    for ($i = 0; $i -lt $skillGroups.Count; $i++) {
        $size = @($skillGroups[$i].Gems).Count
        if ($size -gt $bestSize) { $bestSize = $size; $mainSocketGroup = $i + 1 }
    }
    if ($skillGroups.Count -eq 0) { $warnings.Add("no skill groups were generated (gems untranslated or not socketed)") }
    if ($bestSize -lt 6 -and $skillGroups.Count -gt 0) {
        $warnings.Add("the largest skill group has only $bestSize gem(s); mainSocketGroup points at it anyway (check gem links in PoB)")
    }

    # gems skipped count = untranslated gems + gems without Gems.lua metadata
    $gemsSkipped = $gemsWithoutMetadata
    foreach ($w in $warnings) { if ($w -match "untranslated gem") { $gemsSkipped++ } }

    if ($modsTotal -gt 0) { $translatedPct = [math]::Round((100.0 * $modsTranslated / $modsTotal), 1) } else { $translatedPct = 0 }
    $translatedPct = [double]$translatedPct

    $buildData = [pscustomobject]@{
        ClassName = $classInfo.ClassName
        AscendClassName = $ascendancy
        ClassId = $classInfo.ClassId
        AscendClassId = $classInfo.AscendClassId
        Level = [int]$summary.character.level
        TreeVersion = $treeVersion
        Nodes = $nodes.ToArray()
        MasteryEffects = ($masteryParts -join ",")
        Items = $itemTexts.ToArray()
        Slots = $slotEntries.ToArray()
        JewelSocketUrls = $jewelSocketUrls.ToArray()
        Sockets = $specSockets.ToArray()
        SkillGroups = $skillGroups.ToArray()
        MainSocketGroup = $mainSocketGroup
    }

    # output file name: contract layout is pob/<snapshotId>/<character>.xml
    $safeName = $characterName
    foreach ($ch in [IO.Path]::GetInvalidFileNameChars()) { $safeName = $safeName.Replace([string]$ch, "_") }
    if ([string]::IsNullOrWhiteSpace($safeName)) { $safeName = "Poe1Cn" }
    $baseName = $safeName

    $path = $null
    if (-not [IO.Directory]::Exists($OutDir)) { [void][IO.Directory]::CreateDirectory($OutDir) }
    if ($Format -eq "json") {
        $devEquipment = New-Object System.Collections.Generic.List[object]
        foreach ($rawItem in $rawItems) {
            if ($null -eq $rawItem) { continue }
            $inventoryId = ""
            if ($null -ne $rawItem.PSObject.Properties["inventoryId"]) { $inventoryId = [string]$rawItem.inventoryId }
            if (-not ($script:Poe1CnPobSlotMap.ContainsKey($inventoryId) -or $inventoryId -eq "Flask")) { continue }
            $devEquipment.Add((ConvertTo-Poe1CnPobDevItem -Table $translationTable -RawItem $rawItem -Stats $stats))
        }
        $devJewels = New-Object System.Collections.Generic.List[object]
        foreach ($rawJewel in $rawTreeJewels) {
            if ($null -eq $rawJewel) { continue }
            $devJewels.Add((ConvertTo-Poe1CnPobDevItem -Table $translationTable -RawItem $rawJewel -Stats $stats))
        }
        $buildData | Add-Member -MemberType NoteProperty -Name "DevEquipment" -Value $devEquipment.ToArray()
        $buildData | Add-Member -MemberType NoteProperty -Name "DevJewels" -Value $devJewels.ToArray()
        $jsonObject = New-Poe1CnPobDevJson -BuildData $buildData -Snapshot $snapshot
        $path = Join-Path -Path $OutDir -ChildPath ($baseName + ".pob-dev.json")
        Write-Poe1CnJson -Path $path -Data $jsonObject
        if ($warnings.Count -gt 0) {
            $warnings.Add("dev-mode JSON can only be imported by a PoB running in dev mode (source checkout); the installed portable build is a release build")
        }
    } else {
        $xmlText = New-Poe1CnPobBuildXml -BuildData $buildData
        $path = Join-Path -Path $OutDir -ChildPath ($baseName + ".xml")
        [IO.File]::WriteAllText($path, $xmlText, (New-Object System.Text.UTF8Encoding($false)))
    }

    # export info sidecar
    $finalWarnings = @($warnings | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    $info = [pscustomobject]@{
        schema = 1
        exportedAt = (Get-Poe1CnNowIso)
        snapshotId = $snapshotId
        character = $characterName
        ascendancy = $ascendancy
        className = $classInfo.ClassName
        level = [int]$summary.character.level
        format = $Format
        file = $path
        treeVersion = $treeVersion
        treeDataPath = $treeData.Path
        gemDataPath = $gemData.Path
        treeNodes = $nodes.Count
        classId = $classInfo.ClassId
        ascendClassId = $classInfo.AscendClassId
        itemsExported = $itemsExported
        gemsSkipped = $gemsSkipped
        modsTotal = $modsTotal
        modsTranslated = $modsTranslated
        translatedPct = $translatedPct
        translationSource = $translationTable.Source
        clusterJewelsGenerated = (-not $NoClusterJewels)
        warnings = $finalWarnings
    }
    $infoPath = Join-Path -Path $OutDir -ChildPath ($baseName + "." + $Format + ".export.json")
    if (-not [IO.Directory]::Exists($OutDir)) { [void][IO.Directory]::CreateDirectory($OutDir) }
    Write-Poe1CnJson -Path $infoPath -Data $info

    $launched = $false
    if ($Open -and -not $NoOpen -and $Format -eq "xml") {
        $pobExe = $null
        if ($null -ne $config -and $null -ne $config.PSObject.Properties["pobExe"]) { $pobExe = [string]$config.pobExe }
        if (-not [string]::IsNullOrEmpty($pobExe) -and [IO.File]::Exists($pobExe)) {
            try {
                Start-Process -FilePath $pobExe -ArgumentList ('"' + $path + '"')
                $launched = $true
            } catch {
                $warnings.Add("could not start PoB: $($_.Exception.Message)")
            }
        } else {
            $warnings.Add("config.pobExe not found; cannot open PoB")
        }
    }

    Write-Poe1CnLog -Root $Root -Message ("PoB export {0}: {1} items, {2} nodes, {3}% mods translated -> {4}" -f $snapshotId, $itemsExported, $nodes.Count, $translatedPct, $path) -NoConsole

    return [pscustomobject]@{
        Path = $path
        Format = $Format
        Warnings = $finalWarnings
        TranslatedPct = $translatedPct
        ItemsExported = $itemsExported
        GemsSkipped = $gemsSkipped
        SnapshotId = $snapshotId
        TreeNodes = $nodes.Count
        Character = $characterName
        OutputDir = $OutDir
        InfoPath = $infoPath
        TableSource = $translationTable.Source
        MainSocketGroup = $mainSocketGroup
        Opened = $launched
    }
}
