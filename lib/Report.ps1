# PoE1 CN data pipeline - self-contained HTML report generator.
# Owner: report-dev. ASCII only (must stay PS 5.1 safe).
#
# Dot-source order: lib/Util.ps1 first, then this file.
# Contract: docs/CONTRACT.md v2 section 11 (lib/Report.ps1).
#
# Public function:
#   New-Poe1CnReport -Root <pipeline root> -SnapshotDir <snapshot dir|id|"latest"> \
#                    -OutDir <dir> [-Open] -> [pscustomobject]@{ Path; Bytes; SnapshotId }
#
# Design notes:
# - Single self-contained HTML file: all CSS/JS inline, no CDN / web font / image
#   references. Works offline, print friendly.
# - The file is written as UTF-8 without BOM. Chinese UI strings live in the
#   HTML payload only; the PowerShell source stores them as base64 constants so
#   this file stays pure ASCII (PS 5.1 reads non-BOM UTF-8 scripts as ANSI).
# - normalized/items.json + normalized/summary.json are embedded verbatim as
#   <script type="application/json"> blocks so the front-end can filter items
#   locally. Server-side rendering keeps the report readable without JS.
# - Optional raw/manifest.json is rendered in the "raw data" section; raw file
#   listings are linked with relative hrefs (never absolute web URLs).

$ErrorActionPreference = "Stop"

$script:Poe1CnLabelCache = @{}

# Chinese UI labels, UTF-8 base64 (generated offline from a label table).
$script:Poe1CnLabels = @{
    title = "5rWB5Lqh5LmL6LevIMK3IOWbveacjeinkuiJsuaKpeWRig=="
    brand = "UG9FMSDlm73mnI0="
    genAt = "55Sf5oiQ5pe26Ze0"
    snapshot = "5b+r54Wn"
    account = "6LSm5Y+3"
    character = "6KeS6Imy"
    level = "562J57qn"
    className = "6IGM5Lia"
    league = "6LWb5a2j"
    experience = "57uP6aqM"
    gold = "6YeR5biB"
    overview = "5qaC6KeI"
    equipment = "6KOF5aSH"
    inventory = "6IOM5YyF"
    treeJewels = "5aSp6LWL54+g5a6d"
    stash = "5LuT5bqT"
    passives = "5aSp6LWL"
    history = "5Y6G5Y+y5Y+Y5pu0"
    rawdata = "5Y6f5aeL5pWw5o2u"
    emptySlot = "56m6"
    itemLevel = "54mp5ZOB562J57qn"
    sockets = "5o+S5qe9"
    links = "6ZO+5o6l"
    corrupted = "5bey6IWQ5YyW"
    unidentified = "5pyq6Ym05a6a"
    mutated = "5Y+Y5byC"
    rarity = "56iA5pyJ5bqm"
    quality = "5ZOB6LSo"
    requirements = "6ZyA5rGC"
    properties = "5bGe5oCn"
    gems = "5a6d55+z"
    noItems = "5peg54mp5ZOB"
    totalItems = "54mp5ZOB5oC75pWw"
    equipCount = "6KOF5aSH"
    invCount = "6IOM5YyF"
    treeJewelCount = "5aSp6LWL54+g5a6d"
    stashTabs = "5LuT5bqT6aG1"
    stashItems = "5LuT5bqT54mp5ZOB"
    passiveCount = "5aSp6LWL6IqC54K5"
    historyEvents = "5Y6G5Y+y5LqL5Lu2"
    rarityDist = "56iA5pyJ5bqm5YiG5biD"
    maxIlvl = "5pyA6auY54mp5ZOB562J57qn"
    resist = "5oqX5oCn5Lyw566X"
    resistNote = "55Sx6KOF5aSH6K+N57yA566A5Y2V5rGC5ZKM77yM5LuF5L6b5Y+C6ICD"
    fireRes = "54Gr54Sw5oqX5oCn"
    coldRes = "5Yaw6Zyc5oqX5oCn"
    lightningRes = "6Zeq55S15oqX5oCn"
    chaosRes = "5re35rKM5oqX5oCn"
    equipmentBySlot = "6KOF5aSH5qCP"
    weaponSwap = "5q2m5Zmo5YiH5o2i"
    flasks = "6I2v5YmC"
    searchStashTab = "5pCc57Si5LuT5bqT6aG15ZCN56ew"
    searchItem = "5pCc57Si54mp5ZOB77yI5ZCN56ewIC8g6K+N57yAIC8g57G75Z6L77yJ"
    clear = "5riF6Zmk"
    all = "5YWo6YOo"
    hidden = "6ZqQ6JeP"
    tabIndex = "5bqP5Y+3"
    itemsUnit = "5Lu2"
    shown = "5pi+56S6"
    page = "6aG1"
    tab = "5LuT5bqT6aG1"
    type = "57G75Z6L"
    tabName = "5ZCN56ew"
    passiveNodes = "5aSp6LWL6IqC54K5"
    passiveHashes = "6IqC54K5IGhhc2hlcw=="
    noTreeData = "5q2k5aSE5LuF5ZCr6IqC54K5IGhhc2hlc++8iOemu+e6v+W/q+eFp+S4jeWQq+iKgueCueWQjeensO+8ie+8m+WPr+WkjeWItuWQjueUqOS6juWkqei1i+agkeWvvOWFpQ=="
    bandit = "5by655uX"
    pantheonMajor = "5LiH56We5q6/77yI5Li756We77yJ"
    pantheonMinor = "5LiH56We5q6/77yI5qyh56We77yJ"
    charHistory = "6KeS6Imy5Y6G5Y+y"
    itemEvents = "54mp5ZOB5LqL5Lu2"
    noHistory = "5pqC5peg5Y6G5Y+y6K6w5b2V77yI6aaW5qyh5b+r54Wn5oiW5bCa5pyq5YaZ5YWlIGhpc3RvcnnvvIk="
    event = "5LqL5Lu2"
    time = "5pe26Ze0"
    eventAppeared = "5paw5aKe"
    eventMoved = "56e75Yqo"
    eventDisappeared = "5raI5aSx"
    from = "5p2l5rqQ"
    to = "5Y675ZCR"
    delta = "5Y+Y5YyW"
    rawFiles = "5Y6f5aeL5paH5Lu2"
    rawManifest = "5b+r54Wn5riF5Y2VIG1hbmlmZXN0"
    rawEmbedded = "5YaF5bWMIG5vcm1hbGl6ZWQgSlNPTg=="
    fileSize = "5paH5Lu25aSn5bCP"
    bytes = "5a2X6IqC"
    warnings = "6K2m5ZGK"
    globalSearch = "5YWo5bGA5pCc57Si"
    globalSearchHint = "6L6T5YWl5YWz6ZSu6K+N5pCc57Si5YWo6YOo54mp5ZOB77yI5ZCN56ewIC8g57G75Z6LIC8g6K+N57yAIC8g5LuT5bqT6aG177yJ"
    searchResult = "5pCc57Si57uT5p6c"
    noMatch = "5peg5Yy56YWN57uT5p6c"
    found = "5om+5Yiw"
    resultsUnit = "5p2h57uT5p6c"
    close = "5YWz6Zet"
    location = "5L2N572u"
    kindEquipment = "6KOF5aSH5qCP"
    kindInventory = "6IOM5YyF"
    kindStash = "5LuT5bqT"
    kindTree = "5aSp6LWL5qCR"
    unknown = "5pyq55+l"
    recent = "5pyA6L+R"
    records = "5p2h6K6w5b2V"
    footer = "55SxIFBvRTEg5Zu95pyN5pWw5o2u5rWB5rC057q/56a757q/55Sf5oiQIMK3IOaXoOS7u+S9leWklumDqOi1hOa6kCDCtyDljZXmlofku7blj6/nm7TmjqXliIbkuqs="
    clsWitch = "5aWz5ber"
    clsShadow = "5pqX5b2x"
    clsTemplar = "5Zyj5aCC5q2m5YOn"
    clsRanger = "5ri45L6g"
    clsDuelist = "5Yaz5paX6ICF"
    clsMarauder = "6YeO6Juu5Lq6"
    clsScion = "6LS15peP"
    clsNecromancer = "5q2754G15rOV5biI"
    clsOccultist = "56eY5pyv5biI"
    clsElementalist = "5YWD57Sg5L2/"
    rarNormal = "5pmu6YCa"
    rarMagic = "6a2U5rOV"
    rarRare = "56iA5pyJ"
    rarUnique = "5Lyg5aWH"
    rarGem = "5a6d55+z"
    rarCurrency = "6YCa6LSn"
    rarDivination = "5ZG96L+Q5Y2h"
    rarDivinationcard = "5ZG96L+Q5Y2h"
    rarViscera = "5q6L6aq4"
    rarQuest = "5Lu75Yqh"
    rarRelic = "6YGX54mp"
    rarUnknown = "5pyq55+l"
    slotWeapon = "5Li75omL"
    slotOffhand = "5Ymv5omL"
    slotWeapon2 = "5Li75omL77yI5YiH5o2i77yJ"
    slotOffhand2 = "5Ymv5omL77yI5YiH5o2i77yJ"
    slotHelm = "5aS055uU"
    slotBodyArmour = "6IO455Sy"
    slotGloves = "5omL5aWX"
    slotBoots = "6Z6L5a2Q"
    slotAmulet = "6aG56ZO+"
    slotRing = "5oiS5oyH"
    slotRing2 = "5oiS5oyHIDI="
    slotBelt = "6IWw5bim"
    slotFlask = "6I2v5YmCIDE="
    slotFlask2 = "6I2v5YmCIDI="
    slotFlask3 = "6I2v5YmCIDM="
    slotFlask4 = "6I2v5YmCIDQ="
    slotFlask5 = "6I2v5YmCIDU="
    slotTrinket = "6aWw5ZOB"
    slotTincture = "6YWK5YmC"
    invMainInventory = "5Li76IOM5YyF"
    modImplicit = "5Z+65bqV"
    modEnchant = "6ZmE6a2U"
    modExplicit = "6K+N57yA"
    modCrafted = "5bel6Im6"
    modFractured = "56C06KOC"
    modUtility = "5pWI55So"
    modVeiled = "6ZqQ5Yy/"
    modDesecrated = "5Lq15riO"
    gemLevel = "562J57qn"
    gemQuality = "5ZOB6LSo"
    supportGem = "6L6F5Yqp"
    tabTypeNormalStash = "5pmu6YCa"
    tabTypeCurrencyStash = "6YCa6LSn"
    tabTypeUniqueStash = "5Lyg5aWH"
    tabTypeEssenceStash = "57K+5Y2O"
    tabTypeFragmentStash = "56KO54mH"
    tabTypeDeliriumStash = "5oOK5oK46L+36Zu+"
    tabTypeGemStash = "5a6d55+z"
    tabTypeBreachStash = "6KOC6ZqZ"
    tabTypeMapStash = "5Zyw5Zu+"
    tabTypeDivinationStash = "5ZG96L+Q5Y2h"
    tabTypeDelveStash = "5YyW55+z"
    tabTypeBlightStash = "5p6v6JCO"
    tabTypeMetamorphStash = "5Zmo5a6Y"
    tabTypeFlaskStash = "6I2v5YmC"
    tabTypeIncubatorStash = "5a2V6IKy"
    tabTypeUltimatumStash = "6YCa54mS"
    tabTypeExpeditionStash = "6L+c5b6B"
    tabTypeHeistStash = "5aS65a6d"
    tabTypeRaw = "5Y6f5aeL57G75Z6L"
    tabHidden = "6ZqQ6JeP6aG1"
    quad = "5Zub5YCN6aG1"
    stack = "5aCG5Y+g"
    count = "5pWw6YeP"
    searchMatch = "5Yy56YWN"
    itemCount = "54mp5ZOB5pWw"
    passivesSection = "5aSp6LWL5qCR"
    noStashItems = "6K+l5LuT5bqT6aG15rKh5pyJ54mp5ZOB"
    noEquipment = "6KOF5aSH5qCP5Li656m6"
    tabMetaMissing = "6K+l6aG157y65bCR5YWD5pWw5o2u77yI5peg6aG15ZCN77yJ"
    copy = "5aSN5Yi2"
    copied = "5bey5aSN5Yi2"
    pageCount = "5YWx"
    updateLevel = "562J57qn5o+Q5Y2H"
    firstSnapshot = "6aaW5Liq5b+r54Wn"
    generatedBy = "5oql5ZGK55Sf5oiQ"
    snapshotTime = "5b+r54Wn5pe26Ze0"
    charLevel = "6KeS6Imy562J57qn"
    overviewSummary = "6KeS6Imy5qaC6KaB"
    searchAll = "5YWo6YOo54mp5ZOB"
    filterByTab = "5oyJ5LuT5bqT6aG1562b6YCJ"
    resetFilters = "6YeN572u562b6YCJ"
    stashTabMetaCount = "6aG15YWD5pWw5o2u"
    stashTabFileCount = "5bey5oqT5Y+W6aG1"
    noRawFile = "5pyq5oqT5Y+W6K+l6aG15Y6f5aeL5pWw5o2u"
    missingData = "5pWw5o2u57y65aSx"
    dataStatus = "5pWw5o2u5LiO57+76K+R54q25oCB"
    translateTable = "57+76K+R6KGo"
    installed = "5bey5a6J6KOF"
    notInstalled = "5pyq5a6J6KOF"
    syncedAt = "5ZCM5q2l5pe26Ze0"
    notSynced = "5pyq5ZCM5q2l"
    itemsCatalog = "54mp5ZOB5p2h55uu"
    statsCatalog = "6K+N57yA5p2h55uu"
    staticCatalog = "6Z2Z5oCB5p2h55uu"
    csvCheck = "Q1NWIOagoemqjA=="
    csvOk = "5q2j5bi4"
    csvMissing = "57y65aSx"
    unknownTranslate = "5b6F6KGl57+76K+R"
    unknownTotal = "5b6F6KGl5p2h55uu5oC75pWw"
    kindBase = "5Z+65bqV"
    kindUnique = "5Lyg5aWH5ZCN56ew"
    kindGem = "5a6d55+z"
    kindMod = "6K+N57yA"
    warehouse = "5pWw5o2u5LuT5bqT"
    whSnapshots = "5b+r54Wn5pWw"
    whItems = "54mp5ZOB5pWw"
    whEvents = "5LqL5Lu25pWw"
    whCharacters = "6KeS6Imy6K6w5b2V"
    whDbSize = "5pWw5o2u5bqT5aSn5bCP"
    whDbPath = "5pWw5o2u5bqT6Lev5b6E"
    whLastUpdate = "5pyA6L+R5pu05paw"
    snapshotInfo = "5b2T5YmN5b+r54Wn"
    snapshotTotal = "5b+r54Wn5oC75pWw"
    rawCompressed = "5bey5Y6L57yp"
    rawArchive = "5Y6f5aeL5pWw5o2u5b2S5qGj"
    rawCompressedNote = "5Y6f5aeL5paH5Lu25bey5Y6L57yp5Li6IHJhdy56aXDvvIjkv53nlZkgbm9ybWFsaXplZCDkvpvmiqXlkYrkvb/nlKjvvInvvIzkuI3lho3mj5DkvpvljZXkvZMgcmF3IOaWh+S7tumTvuaOpQ=="
    rawUnavailableNote = "cmF3LyDkuI4gcmF3LnppcCDlnYfkuI3lrZjlnKjvvIzml6Dms5XlsZXnpLrljp/lp4vmlofku7Y="
    statusModuleMissing = "5a+55bqU5Yqf6IO95qih5Z2X5pyq5a6J6KOF"
    statusReadError = "54q25oCB6K+75Y+W5aSx6LSl"
    notAvailable = "5LiN5Y+v55So"
    countUnit = "5p2h"
    updatedAt = "5pu05paw5pe26Ze0"
    statusHint = "54q25oCB5p2l6IeqIGxpYi9UcmFuc2xhdGUucHMxIOS4jiBsaWIvV2FyZWhvdXNlLnBzMe+8m+aooeWdl+e8uuWkseaXtuaYvuekuuacquWuieijhe+8jOS4jeW9seWTjeaKpeWRiuWFtuS7luWMuuWdlw=="
}

function ConvertFrom-Poe1CnBase64Utf8 {
    <#
    .SYNOPSIS
        Decode a base64 string that holds UTF-8 text.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Text))
}

function Get-Poe1CnReportLabel {
    <#
    .SYNOPSIS
        Return one decoded UI label, or $null when the key is unknown.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Key)
    if (-not $script:Poe1CnLabels.ContainsKey($Key)) { return $null }
    if ($script:Poe1CnLabelCache.ContainsKey($Key)) { return $script:Poe1CnLabelCache[$Key] }
    $text = ConvertFrom-Poe1CnBase64Utf8 -Text $script:Poe1CnLabels[$Key]
    $script:Poe1CnLabelCache[$Key] = $text
    return $text
}

function Get-Poe1CnReportLabelTable {
    <#
    .SYNOPSIS
        Decode every known UI label into a hashtable (key -> text).
    #>
    [CmdletBinding()]
    param()
    $table = @{}
    foreach ($key in $script:Poe1CnLabels.Keys) {
        $table[$key] = ConvertFrom-Poe1CnBase64Utf8 -Text $script:Poe1CnLabels[$key]
    }
    return $table
}

function Get-Poe1CnReportMappedLabel {
    <#
    .SYNOPSIS
        Look up "<Prefix><Value>" (also trying a capitalised value) in the label table.
    #>
    [CmdletBinding()]
    param(
        [hashtable]$T,
        [Parameter(Mandatory = $true)][string]$Prefix,
        [string]$Value = "",
        [string]$Fallback = ""
    )
    if ([string]::IsNullOrEmpty($Value)) { return $Fallback }
    $candidates = New-Object System.Collections.ArrayList
    [void]$candidates.Add($Prefix + $Value)
    [void]$candidates.Add($Prefix + $Value.ToLowerInvariant())
    if ($Value.Length -gt 0) {
        [void]$candidates.Add($Prefix + $Value.Substring(0, 1).ToUpperInvariant() + $Value.Substring(1))
    }
    foreach ($key in $candidates) {
        if ($T.ContainsKey($key)) { return $T[$key] }
    }
    if ($Fallback -ne "") { return $Fallback }
    return $Value
}

function Get-Poe1CnReportSlotLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$Slot)
    return (Get-Poe1CnReportMappedLabel -T $T -Prefix "slot" -Value $Slot -Fallback $Slot)
}

function Get-Poe1CnReportRarityLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$Rarity)
    if ([string]::IsNullOrEmpty($Rarity)) { return $T.unknown }
    # Unknown rarity ids fall back to the raw lower-case id instead of "unknown",
    # so future frameType ids stay readable in the report.
    return (Get-Poe1CnReportMappedLabel -T $T -Prefix "rar" -Value $Rarity -Fallback $Rarity)
}

function Get-Poe1CnReportClassLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$ClassName)
    return (Get-Poe1CnReportMappedLabel -T $T -Prefix "cls" -Value $ClassName -Fallback $ClassName)
}

function Get-Poe1CnReportTabTypeLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$TabType)
    return (Get-Poe1CnReportMappedLabel -T $T -Prefix "tabType" -Value $TabType -Fallback $TabType)
}

function Get-Poe1CnReportKindLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$Kind)
    switch ($Kind) {
        "equipment" { return $T.kindEquipment }
        "inventory" { return $T.kindInventory }
        "stash" { return $T.kindStash }
        "tree" { return $T.kindTree }
        default { return $T.unknown }
    }
}

function Get-Poe1CnReportEventLabel {
    [CmdletBinding()]
    param([hashtable]$T, [string]$EventName)
    return (Get-Poe1CnReportMappedLabel -T $T -Prefix "event" -Value $EventName -Fallback $EventName)
}

function ConvertTo-Poe1CnHtmlEncoded {
    <#
    .SYNOPSIS
        Escape text for use inside HTML text nodes and attribute values.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text = "")
    if ($null -eq $Text) { return "" }
    $out = $Text
    $out = $out.Replace("&", "&amp;")
    $out = $out.Replace("<", "&lt;")
    $out = $out.Replace(">", "&gt;")
    $out = $out.Replace('"', "&quot;")
    $out = $out.Replace("'", "&#39;")
    return $out
}

function ConvertTo-Poe1CnJsonForHtml {
    <#
    .SYNOPSIS
        Serialise data as JSON that is safe inside <script type="application/json">.
    #>
    [CmdletBinding()]
    param(
        $Data,
        [switch]$Compress
    )
    $json = ConvertTo-Poe1CnJsonText -Data $Data -Compress:$Compress
    if ($null -eq $json) { return "null" }
    $json = $json.Replace("<", "\u003C")
    $json = $json.Replace(">", "\u003E")
    $json = $json.Replace("&", "\u0026")
    $json = $json.Replace([string][char]0x2028, "\u2028")
    $json = $json.Replace([string][char]0x2029, "\u2029")
    return $json
}

function ConvertTo-Poe1CnReportModText {
    <#
    .SYNOPSIS
        Clean one mod line: strip PoE [id|display] markup, collapse newlines.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text = "")
    if ($null -eq $Text) { return "" }
    $out = $Text
    $out = [regex]::Replace($out, "\[([^\]\|]+)\|([^\]]+)\]", '$2')
    $out = [regex]::Replace($out, "\[([^\]]+)\]", '$1')
    $out = $out.Replace([string][char]13, " ")
    $out = $out.Replace([string][char]10, " ")
    $out = [regex]::Replace($out, "\s+", " ")
    return $out.Trim()
}

function Get-Poe1CnReportArray {
    <#
    .SYNOPSIS
        Tolerant array getter for item / summary fields.
    #>
    [CmdletBinding()]
    param(
        $Object,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $value = Get-Poe1CnProp -Object $Object -Path $Path
    if ($null -eq $value) { return ,@() }
    if ($value -is [string]) {
        if ($value.Length -eq 0) { return ,@() }
        return ,@($value)
    }
    return ,@($value)
}

function Format-Poe1CnReportNumber {
    <#
    .SYNOPSIS
        Format an integer-like value with thousands separators (invariant culture).
    #>
    [CmdletBinding()]
    param($Value)
    if ($null -eq $Value) { return "-" }
    $text = [string]$Value
    if ($text.Length -eq 0) { return "-" }
    try {
        return ([long]$Value).ToString("N0", [Globalization.CultureInfo]::InvariantCulture)
    } catch {
        return $text
    }
}

function Get-Poe1CnReportIntValue {
    <#
    .SYNOPSIS
        Tolerant int conversion with default.
    #>
    [CmdletBinding()]
    param($Value, [int]$Default = 0)
    if ($null -eq $Value) { return $Default }
    try {
        return [int]$Value
    } catch {
        return $Default
    }
}

function Test-Poe1CnReportCommandAvailable {
    <#
    .SYNOPSIS
        True when a cmdlet/function of the given name is loaded (phase-2 modules are optional).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Name)
    return ($null -ne (Get-Command -Name $Name -ErrorAction SilentlyContinue))
}

function Format-Poe1CnReportBytes {
    <#
    .SYNOPSIS
        Human readable byte size: "2.87 MB" / "512.0 KB" / "123 B".
    #>
    [CmdletBinding()]
    param($Bytes)
    if ($null -eq $Bytes) { return "-" }
    $value = 0.0
    try { $value = [double]$Bytes } catch { return ([string]$Bytes) }
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    if ($value -ge 1048576.0) { return (($value / 1048576.0).ToString("N2", $invariant) + " MB") }
    if ($value -ge 1024.0) { return (($value / 1024.0).ToString("N1", $invariant) + " KB") }
    return (([long]$value).ToString("N0", $invariant) + " B")
}

function Get-Poe1CnReportStatusData {
    <#
    .SYNOPSIS
        Collect phase-2 status information for the report status box.
    .DESCRIPTION
        Every phase-2 module is optional: entries are read through a
        Get-Command guard and each call is wrapped in try/catch, so a missing or
        broken lib/Translate.ps1 / lib/Warehouse.ps1 only makes the corresponding
        card show "not installed" instead of failing the report.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $IndexDocument,
        [string]$SnapshotId = "",
        [string]$GeneratedAt = ""
    )
    $data = @{
        TranslateAvailable = $false
        TranslateOk        = $false
        TranslateStatus    = $null
        TranslateError     = ""
        UnknownAvailable   = $false
        UnknownOk          = $false
        UnknownSummary     = $null
        UnknownError       = ""
        WarehouseAvailable = $false
        WarehouseOk        = $false
        WarehouseStatus    = $null
        WarehouseError     = ""
        SnapshotCount      = 0
        SnapshotCountKnown = $false
        CurrentSnapshotId  = $SnapshotId
        CurrentSnapshotTime = $GeneratedAt
    }
    $indexSnapshots = Get-Poe1CnReportArray -Object $IndexDocument -Path "snapshots"
    if ($null -ne $IndexDocument) {
        $data.SnapshotCount = @($indexSnapshots).Count
        $data.SnapshotCountKnown = $true
    }
    if (Test-Poe1CnReportCommandAvailable -Name "Get-Poe1CnTranslateStatus") {
        $data.TranslateAvailable = $true
        try {
            $data.TranslateStatus = Get-Poe1CnTranslateStatus -Root $Root
            $data.TranslateOk = ($null -ne $data.TranslateStatus)
        } catch {
            $data.TranslateError = $_.Exception.Message
        }
    }
    if (Test-Poe1CnReportCommandAvailable -Name "Get-Poe1CnUnknownSummary") {
        $data.UnknownAvailable = $true
        try {
            $data.UnknownSummary = Get-Poe1CnUnknownSummary -Root $Root
            $data.UnknownOk = ($null -ne $data.UnknownSummary)
        } catch {
            $data.UnknownError = $_.Exception.Message
        }
    }
    if (Test-Poe1CnReportCommandAvailable -Name "Get-Poe1CnWarehouseStatus") {
        $data.WarehouseAvailable = $true
        try {
            $data.WarehouseStatus = Get-Poe1CnWarehouseStatus -Root $Root
            $data.WarehouseOk = ($null -ne $data.WarehouseStatus)
        } catch {
            $data.WarehouseError = $_.Exception.Message
        }
    }
    return $data
}

function New-Poe1CnReportStatusBox {
    <#
    .SYNOPSIS
        Render the "data & translation status" box for the overview panel.
    #>
    [CmdletBinding()]
    param([hashtable]$T, [hashtable]$Status, [hashtable]$Stats)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<div class="box status-box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.dataStatus))
    [void]$sb.Append(' <span class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statusHint) + '</span></h3>')
    [void]$sb.Append('<div class="status-grid">')

    # ---- translation table -------------------------------------------------
    [void]$sb.Append('<div class="status-card"><div class="status-card-head"><span>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.translateTable) + '</span>')
    if ($Status.TranslateAvailable -and $Status.TranslateOk) {
        $installedValue = Get-Poe1CnProp -Object $Status.TranslateStatus -Path "Installed"
        if ($installedValue -eq $true) {
            [void]$sb.Append('<span class="tag tag-ok">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.installed) + '</span>')
        } else {
            [void]$sb.Append('<span class="tag tag-missing">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notInstalled) + '</span>')
        }
    } elseif ($Status.TranslateAvailable) {
        [void]$sb.Append('<span class="tag tag-missing">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notAvailable) + '</span>')
    } else {
        [void]$sb.Append('<span class="tag tag-missing">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notInstalled) + '</span>')
    }
    [void]$sb.Append('</div>')
    if ($Status.TranslateAvailable -and $Status.TranslateOk) {
        $translateStatus = $Status.TranslateStatus
        $syncedAt = [string](Get-Poe1CnProp -Object $translateStatus -Path "SyncedAt")
        [void]$sb.Append('<table class="kv">')
        if ($syncedAt.Length -gt 0) {
            [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.syncedAt) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $syncedAt) + '</td></tr>')
        } else {
            [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.syncedAt) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notSynced) + '</td></tr>')
        }
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsCatalog) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $translateStatus -Path "ItemsCount")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statsCatalog) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $translateStatus -Path "StatsCount")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.staticCatalog) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $translateStatus -Path "StaticCount")) + '</td></tr>')
        $csvOkRaw = Get-Poe1CnProp -Object $translateStatus -Path "CsvOk"
        $csvText = $T.csvMissing
        $csvClass = "tag tag-missing"
        if ($csvOkRaw -eq $true) { $csvText = $T.csvOk; $csvClass = "tag tag-ok" }
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.csvCheck) + '</td><td><span class="' + $csvClass + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $csvText) + '</span></td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.unknownTotal) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $translateStatus -Path "UnknownCount")) + '</td></tr>')
        [void]$sb.Append('</table>')
        if ($Status.UnknownAvailable -and $Status.UnknownOk) {
            $unknownCounts = Get-Poe1CnProp -Object $Status.UnknownSummary -Path "Counts"
            if ($null -ne $unknownCounts) {
                [void]$sb.Append('<div class="mini-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.unknownTranslate) + '</div><div class="chips">')
                $kindDefs = @(
                    @("base", $T.kindBase),
                    @("unique", $T.kindUnique),
                    @("gem", $T.kindGem),
                    @("mod", $T.kindMod)
                )
                foreach ($kindDef in $kindDefs) {
                    $kindCount = Get-Poe1CnProp -Object $unknownCounts -Path $kindDef[0]
                    [void]$sb.Append('<span class="chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$kindDef[1])) + ' <b>' + (Format-Poe1CnReportNumber -Value $kindCount) + '</b></span>')
                }
                [void]$sb.Append('</div>')
            }
        }
    } else {
        [void]$sb.Append('<div class="status-note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statusModuleMissing) + '</div>')
        if ($Status.TranslateAvailable -and $Status.TranslateError.Length -gt 0) {
            [void]$sb.Append('<div class="status-note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statusReadError) + ': ' + (ConvertTo-Poe1CnHtmlEncoded -Text $Status.TranslateError) + '</div>')
        }
    }
    [void]$sb.Append('</div>')

    # ---- warehouse ---------------------------------------------------------
    [void]$sb.Append('<div class="status-card"><div class="status-card-head"><span>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.warehouse) + '</span>')
    if ($Status.WarehouseAvailable -and $Status.WarehouseOk) {
        [void]$sb.Append('<span class="tag tag-ok">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.installed) + '</span>')
    } elseif ($Status.WarehouseAvailable) {
        [void]$sb.Append('<span class="tag tag-missing">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notAvailable) + '</span>')
    } else {
        [void]$sb.Append('<span class="tag tag-missing">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notInstalled) + '</span>')
    }
    [void]$sb.Append('</div>')
    if ($Status.WarehouseAvailable -and $Status.WarehouseOk) {
        $warehouseStatus = $Status.WarehouseStatus
        [void]$sb.Append('<table class="kv">')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whSnapshots) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $warehouseStatus -Path "Snapshots")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whItems) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $warehouseStatus -Path "Items")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whEvents) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $warehouseStatus -Path "Events")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whCharacters) + '</td><td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $warehouseStatus -Path "Characters")) + '</td></tr>')
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whDbSize) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Format-Poe1CnReportBytes -Bytes (Get-Poe1CnProp -Object $warehouseStatus -Path "DbSize"))) + '</td></tr>')
        $dbPath = [string](Get-Poe1CnProp -Object $warehouseStatus -Path "DbPath")
        if ($dbPath.Length -gt 0) {
            [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whDbPath) + '</td><td><span class="path">' + (ConvertTo-Poe1CnHtmlEncoded -Text $dbPath) + '</span></td></tr>')
        }
        $lastUpdate = [string](Get-Poe1CnProp -Object $warehouseStatus -Path "LastUpdate")
        if ($lastUpdate.Length -gt 0) {
            [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.whLastUpdate) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $lastUpdate) + '</td></tr>')
        }
        [void]$sb.Append('</table>')
    } else {
        [void]$sb.Append('<div class="status-note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statusModuleMissing) + '</div>')
        if ($Status.WarehouseAvailable -and $Status.WarehouseError.Length -gt 0) {
            [void]$sb.Append('<div class="status-note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.statusReadError) + ': ' + (ConvertTo-Poe1CnHtmlEncoded -Text $Status.WarehouseError) + '</div>')
        }
    }
    [void]$sb.Append('</div>')

    # ---- snapshot ----------------------------------------------------------
    [void]$sb.Append('<div class="status-card"><div class="status-card-head"><span>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshotInfo) + '</span>')
    [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + '</span></div><table class="kv">')
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $Status.CurrentSnapshotId) + '</td></tr>')
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshotTime) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $Status.CurrentSnapshotTime) + '</td></tr>')
    if ($Status.SnapshotCountKnown) {
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshotTotal) + '</td><td>' + (Format-Poe1CnReportNumber -Value $Status.SnapshotCount) + '</td></tr>')
    } else {
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshotTotal) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.notAvailable) + '</td></tr>')
    }
    $rawState = $T.rawFiles
    if ($Stats.ContainsKey("rawArchiveDisplay")) { $rawState = [string]$Stats["rawArchiveDisplay"] }
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawdata) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $rawState) + '</td></tr>')
    [void]$sb.Append('</table></div>')
    [void]$sb.Append('</div></div>')
    return $sb.ToString()
}

function Resolve-Poe1CnReportSnapshotDir {
    <#
    .SYNOPSIS
        Resolve -SnapshotDir (path | snapshot id | "latest") to a full snapshot directory path.
    #>
    [CmdletBinding()]
    param(
        [string]$Root,
        [string]$SnapshotDir = ""
    )
    $value = [string]$SnapshotDir
    if ($value.Trim().Length -gt 0) {
        if ([IO.Directory]::Exists($value)) { return [IO.Path]::GetFullPath($value) }
        if (-not [string]::IsNullOrWhiteSpace($Root)) {
            $alt = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $value)
            if ([IO.Directory]::Exists($alt)) { return [IO.Path]::GetFullPath($alt) }
        }
        if ($value -ne "latest") { throw ("SnapshotNotFound: " + $value) }
    }
    if ([string]::IsNullOrWhiteSpace($Root)) { throw "RootRequired" }
    $id = ""
    $latestPath = Join-Poe1CnPath -Root $Root -Relative "data/latest.txt"
    if ([IO.File]::Exists($latestPath)) {
        $id = ([IO.File]::ReadAllText($latestPath, [Text.Encoding]::UTF8)).Trim()
    }
    if ($id.Length -eq 0) {
        $index = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $Root -Relative "data/index.json")
        $snaps = @()
        if ($null -ne $index) { $snaps = @(Get-Poe1CnProp -Object $index -Path "snapshots") }
        for ($i = $snaps.Count - 1; $i -ge 0; $i--) {
            if ((Get-Poe1CnProp -Object $snaps[$i] -Path "ok") -eq $false) { continue }
            $candidate = [string](Get-Poe1CnProp -Object $snaps[$i] -Path "snapshotId")
            if ($candidate.Length -gt 0) { $id = $candidate; break }
        }
    }
    if ($id.Length -eq 0) { throw "NoSnapshotFound" }
    $dir = Join-Poe1CnPath -Root $Root -Relative ("data/snapshots/" + $id)
    if (-not [IO.Directory]::Exists($dir)) { throw ("SnapshotNotFound: " + $id) }
    return [IO.Path]::GetFullPath($dir)
}

function Get-Poe1CnReportHistoryLines {
    <#
    .SYNOPSIS
        Read one data/history/*.jsonl file. Returns parsed rows oldest-first.
    #>
    [CmdletBinding()]
    param(
        [string]$Root,
        [Parameter(Mandatory = $true)][string]$FileName
    )
    if ([string]::IsNullOrWhiteSpace($Root)) { return ,@() }
    $path = Join-Poe1CnPath -Root $Root -Relative ("data/history/" + $FileName)
    if (-not [IO.File]::Exists($path)) { return ,@() }
    $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $text = $text.TrimStart([char]0xFEFF)
    $out = New-Object System.Collections.ArrayList
    foreach ($line in $text.Split([string[]]@([string][char]10, [string][char]13), [StringSplitOptions]::RemoveEmptyEntries)) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        $obj = $null
        try { $obj = ConvertFrom-Poe1CnJsonText -Text $trimmed } catch { $obj = $null }
        if ($null -ne $obj) { [void]$out.Add($obj) }
    }
    return ,@($out.ToArray())
}

function Get-Poe1CnReportColourHex {
    <#
    .SYNOPSIS
        Normalise a tab colour (hex string or {r,g,b} object) to "rrggbb", or "" when absent.
    #>
    [CmdletBinding()]
    param($Tab)
    $colour = Get-Poe1CnProp -Object $Tab -Path "colour"
    if ($null -eq $colour) { return "" }
    if ($colour -is [string]) {
        $value = $colour.Trim().TrimStart([char]35)
        if ($value -match "^[0-9a-fA-F]{6}$") { return $value.ToLowerInvariant() }
        return ""
    }
    $r = Get-Poe1CnProp -Object $colour -Path "r"
    $g = Get-Poe1CnProp -Object $colour -Path "g"
    $b = Get-Poe1CnProp -Object $colour -Path "b"
    if ($null -eq $r -or $null -eq $g -or $null -eq $b) { return "" }
    try {
        return ("{0:x2}{1:x2}{2:x2}" -f [int]$r, [int]$g, [int]$b)
    } catch {
        return ""
    }
}

function Get-Poe1CnReportKindBuckets {
    <#
    .SYNOPSIS
        Split items into equipment / inventory / stash / tree buckets, inferring a kind when null.
    #>
    [CmdletBinding()]
    param([object[]]$Items)
    $equipment = New-Object System.Collections.ArrayList
    $inventory = New-Object System.Collections.ArrayList
    $stash = New-Object System.Collections.ArrayList
    $tree = New-Object System.Collections.ArrayList
    foreach ($item in $Items) {
        if ($null -eq $item) { continue }
        $kind = ([string](Get-Poe1CnProp -Object $item -Path "locationKind")).ToLowerInvariant()
        if ($kind -eq "equipment") { [void]$equipment.Add($item); continue }
        if ($kind -eq "inventory") { [void]$inventory.Add($item); continue }
        if ($kind -eq "stash") { [void]$stash.Add($item); continue }
        if ($kind -eq "tree") { [void]$tree.Add($item); continue }
        # UNVERIFIED fallback for older normalized files without locationKind
        $tabIndex = Get-Poe1CnProp -Object $item -Path "tabIndex"
        $slot = [string](Get-Poe1CnProp -Object $item -Path "slot")
        if ($null -ne $tabIndex) { [void]$stash.Add($item) }
        elseif ($slot.Length -gt 0) { [void]$equipment.Add($item) }
        else { [void]$inventory.Add($item) }
    }
    $out = @{}
    $out["equipment"] = @($equipment.ToArray())
    $out["inventory"] = @($inventory.ToArray())
    $out["stash"] = @($stash.ToArray())
    $out["tree"] = @($tree.ToArray())
    return $out
}

function New-Poe1CnReportTabEntries {
    <#
    .SYNOPSIS
        Build the complete stash tab list (0..numTabs-1), merging summary.stashTabs,
        raw metadata and normalized stash items. Missing metadata pages get an empty
        name and are rendered as "(tab #N)".
    #>
    [CmdletBinding()]
    param(
        $Summary,
        [object[]]$StashItems,
        [int]$RawNumTabs = 0,
        $Manifest,
        [object[]]$RawTabsMetadata
    )
    $meta = @{}
    $summaryTabs = Get-Poe1CnReportArray -Object $Summary -Path "stashTabs"
    foreach ($tab in $summaryTabs) {
        if ($null -eq $tab) { continue }
        $indexRaw = Get-Poe1CnProp -Object $tab -Path "index"
        if ($null -eq $indexRaw) { continue }
        $index = [int]$indexRaw
        $name = [string](Get-Poe1CnProp -Object $tab -Path "name")
        $type = [string](Get-Poe1CnProp -Object $tab -Path "type")
        $hidden = $false
        $hiddenValue = Get-Poe1CnProp -Object $tab -Path "hidden"
        if ($null -ne $hiddenValue) { $hidden = [bool]$hiddenValue }
        $quad = $false
        $quadValue = Get-Poe1CnProp -Object $tab -Path "quad"
        if ($null -ne $quadValue) { $quad = [bool]$quadValue }
        $itemCountRaw = Get-Poe1CnProp -Object $tab -Path "itemCount"
        $hasRawFile = $false
        $hasRawValue = Get-Poe1CnProp -Object $tab -Path "hasRawFile"
        if ($null -ne $hasRawValue) { $hasRawFile = [bool]$hasRawValue }
        $meta[$index] = @{
            index      = $index
            name       = $name
            type       = $type
            hidden     = $hidden
            quad       = $quad
            colour     = (Get-Poe1CnReportColourHex -Tab $tab)
            itemCount  = $itemCountRaw
            hasRawFile = $hasRawFile
        }
    }
    if ($meta.Count -eq 0 -and $null -ne $RawTabsMetadata) {
        foreach ($tab in $RawTabsMetadata) {
            if ($null -eq $tab) { continue }
            $indexRaw = Get-Poe1CnProp -Object $tab -Path "i"
            if ($null -eq $indexRaw) { continue }
            $index = [int]$indexRaw
            $meta[$index] = @{
                index      = $index
                name       = [string](Get-Poe1CnProp -Object $tab -Path "n")
                type       = [string](Get-Poe1CnProp -Object $tab -Path "type")
                hidden     = $false
                quad       = $false
                colour     = (Get-Poe1CnReportColourHex -Tab $tab)
                itemCount  = $null
                hasRawFile = $true
            }
        }
    }
    $itemsByTab = @{}
    foreach ($item in $StashItems) {
        if ($null -eq $item) { continue }
        $tabIndexRaw = Get-Poe1CnProp -Object $item -Path "tabIndex"
        if ($null -eq $tabIndexRaw) { $tabIndex = -1 } else { $tabIndex = [int]$tabIndexRaw }
        if (-not $itemsByTab.ContainsKey($tabIndex)) { $itemsByTab[$tabIndex] = New-Object System.Collections.ArrayList }
        [void]$itemsByTab[$tabIndex].Add($item)
    }
    $numTabs = $RawNumTabs
    if ($numTabs -le 0) {
        $countValue = Get-Poe1CnProp -Object $Summary -Path "counts.stashTabs"
        if ($null -ne $countValue) { $numTabs = [int]$countValue }
    }
    if ($numTabs -le 0 -and $null -ne $Manifest) {
        $countValue = Get-Poe1CnProp -Object $Manifest -Path "counts.stashTabFiles"
        if ($null -ne $countValue) { $numTabs = [int]$countValue }
    }
    $maxIndex = -1
    foreach ($key in $meta.Keys) { if ([int]$key -gt $maxIndex) { $maxIndex = [int]$key } }
    foreach ($key in $itemsByTab.Keys) { if ([int]$key -gt $maxIndex) { $maxIndex = [int]$key } }
    if (($maxIndex + 1) -gt $numTabs) { $numTabs = $maxIndex + 1 }
    if ($numTabs -lt 1) { $numTabs = 1 }
    $entries = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $numTabs; $i++) {
        $entry = @{
            index      = $i
            name       = ""
            type       = ""
            hidden     = $false
            quad       = $false
            colour     = ""
            itemCount  = $null
            hasRawFile = $false
            missingMeta = $true
            items      = @()
        }
        if ($meta.ContainsKey($i)) {
            $source = $meta[$i]
            $entry["name"] = $source["name"]
            $entry["type"] = $source["type"]
            $entry["hidden"] = $source["hidden"]
            $entry["quad"] = $source["quad"]
            $entry["colour"] = $source["colour"]
            $entry["itemCount"] = $source["itemCount"]
            $entry["hasRawFile"] = $source["hasRawFile"]
            $entry["missingMeta"] = ([string]$source["name"]).Length -eq 0
        }
        $actualCount = 0
        if ($itemsByTab.ContainsKey($i)) { $actualCount = $itemsByTab[$i].Count }
        if ($null -ne $entry["itemCount"]) { $entry["itemCount"] = [int]$entry["itemCount"] } else { $entry["itemCount"] = $actualCount }
        if ($itemsByTab.ContainsKey($i)) { $entry["items"] = @($itemsByTab[$i].ToArray()) }
        [void]$entries.Add($entry)
    }
    # Include any items that point outside 0..numTabs-1 (defensive: never lose data).
    foreach ($key in $itemsByTab.Keys) {
        $tabIndex = [int]$key
        if ($tabIndex -ge 0 -and $tabIndex -lt $numTabs) { continue }
        [void]$entries.Add(@{
            index      = $tabIndex
            name       = ""
            type       = ""
            hidden     = $false
            quad       = $false
            colour     = ""
            itemCount  = $itemsByTab[$key].Count
            hasRawFile = $false
            missingMeta = $true
            items      = @($itemsByTab[$key].ToArray())
        })
    }
    return ,@($entries.ToArray())
}

function Get-Poe1CnReportItemSearchText {
    <#
    .SYNOPSIS
        Build a lower-case, HTML-escaped haystack for one item (used by data-search attributes).
    #>
    [CmdletBinding()]
    param($Item)
    $parts = New-Object System.Collections.ArrayList
    foreach ($field in @("name", "typeLine", "baseType", "tabName", "rarity", "socketGroups")) {
        if ($field -eq "socketGroups") { continue }
        $value = [string](Get-Poe1CnProp -Object $Item -Path $field)
        if ($value.Length -gt 0) { [void]$parts.Add($value) }
    }
    $tabIndex = Get-Poe1CnProp -Object $Item -Path "tabIndex"
    if ($null -ne $tabIndex) { [void]$parts.Add("(tab #" + $tabIndex + ")") }
    foreach ($field in @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods", "modsText")) {
        foreach ($line in (Get-Poe1CnReportArray -Object $Item -Path $field)) {
            if (([string]$line).Length -gt 0) { [void]$parts.Add([string]$line) }
        }
    }
    $gems = Get-Poe1CnReportArray -Object $Item -Path "gems"
    foreach ($gem in $gems) {
        if ($null -eq $gem) { continue }
        foreach ($field in @("name", "typeLine", "baseType")) {
            $value = [string](Get-Poe1CnProp -Object $gem -Path $field)
            if ($value.Length -gt 0) { [void]$parts.Add($value) }
        }
        foreach ($line in (Get-Poe1CnReportArray -Object $gem -Path "modsText")) {
            if (([string]$line).Length -gt 0) { [void]$parts.Add([string]$line) }
        }
    }
    foreach ($field in @("properties", "requirements")) {
        foreach ($prop in (Get-Poe1CnReportArray -Object $Item -Path $field)) {
            if ($null -eq $prop) { continue }
            $propName = [string](Get-Poe1CnProp -Object $prop -Path "name")
            $propValue = [string](Get-Poe1CnProp -Object $prop -Path "value")
            if ($propName.Length -gt 0) { [void]$parts.Add($propName) }
            if ($propValue.Length -gt 0) { [void]$parts.Add($propValue) }
        }
    }
    foreach ($line in (Get-Poe1CnReportArray -Object $Item -Path "flavourText")) {
        if (([string]$line).Length -gt 0) { [void]$parts.Add([string]$line) }
    }
    $text = ($parts.ToArray() -join " ")
    $text = ConvertTo-Poe1CnReportModText -Text $text
    $text = [regex]::Replace($text, "\s+", " ")
    $text = $text.ToLowerInvariant()
    return (ConvertTo-Poe1CnHtmlEncoded -Text $text)
}

function ConvertTo-Poe1CnReportSocketHtml {
    <#
    .SYNOPSIS
        Render socket dots and links for one item.
    #>
    [CmdletBinding()]
    param($Item)
    $groups = New-Object System.Collections.ArrayList
    $socketGroups = Get-Poe1CnReportArray -Object $Item -Path "socketGroups"
    foreach ($group in $socketGroups) {
        $colours = Get-Poe1CnReportArray -Object $group -Path "colours"
        if ($colours.Count -eq 0) { continue }
        [void]$groups.Add(@($colours))
    }
    if ($groups.Count -eq 0) {
        $socketText = [string](Get-Poe1CnProp -Object $Item -Path "sockets")
        if ($socketText.Length -gt 0) {
            foreach ($block in $socketText.Split(" ")) {
                if ($block.Trim().Length -eq 0) { continue }
                [void]$groups.Add(@($block.Split("-")))
            }
        }
    }
    if ($groups.Count -eq 0) { return "" }
    $sb = New-Object System.Text.StringBuilder
    foreach ($colours in $groups) {
        [void]$sb.Append('<span class="socket-group">')
        $count = $colours.Count
        for ($i = 0; $i -lt $count; $i++) {
            $colour = ([string]$colours[$i]).Trim().ToUpperInvariant()
            if ($colour -notmatch "^[RGBWAD]$") { $colour = "W" }
            [void]$sb.Append('<span class="socket socket-' + $colour + '" title="' + $colour + '"></span>')
            if ($i -lt ($count - 1)) { [void]$sb.Append('<span class="socket-link"></span>') }
        }
        [void]$sb.Append('</span>')
    }
    return $sb.ToString()
}

function ConvertTo-Poe1CnReportPropsHtml {
    <#
    .SYNOPSIS
        Render properties / requirements lines of an item.
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Item, [switch]$Compact)
    $sb = New-Object System.Text.StringBuilder
    $props = Get-Poe1CnReportArray -Object $Item -Path "properties"
    $anyProp = $false
    if ($props.Count -gt 0) {
        [void]$sb.Append('<div class="props">')
        foreach ($prop in $props) {
            if ($null -eq $prop) { continue }
            $propName = [string](Get-Poe1CnProp -Object $prop -Path "name")
            $propValue = [string](Get-Poe1CnProp -Object $prop -Path "value")
            if ($Compact) {
                if ($propValue.Length -eq 0) { continue }
                if (-not ($propName -eq $T.gemLevel -or $propName -eq $T.gemQuality)) { continue }
                [void]$sb.Append('<div class="prop"><span class="props-name">' + (ConvertTo-Poe1CnHtmlEncoded -Text $propName) + '</span> <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $propValue) + '</b></div>')
                $anyProp = $true
                continue
            }
            if ($propValue.Length -eq 0) {
                [void]$sb.Append('<div class="prop prop-name-only">' + (ConvertTo-Poe1CnHtmlEncoded -Text $propName) + '</div>')
                $anyProp = $true
                continue
            }
            [void]$sb.Append('<div class="prop"><span class="props-name">' + (ConvertTo-Poe1CnHtmlEncoded -Text $propName) + '</span> <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $propValue) + '</b></div>')
            $anyProp = $true
        }
        [void]$sb.Append('</div>')
    }
    if (-not $Compact) {
        $reqs = Get-Poe1CnReportArray -Object $Item -Path "requirements"
        if ($reqs.Count -gt 0) {
            [void]$sb.Append('<div class="reqs">')
            foreach ($req in $reqs) {
                if ($null -eq $req) { continue }
                $reqName = [string](Get-Poe1CnProp -Object $req -Path "name")
                $reqValue = [string](Get-Poe1CnProp -Object $req -Path "value")
                if ($reqValue.Length -gt 0) {
                    [void]$sb.Append('<span class="req">' + (ConvertTo-Poe1CnHtmlEncoded -Text $reqName) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $reqValue) + '</b></span>')
                } elseif ($reqName.Length -gt 0) {
                    [void]$sb.Append('<span class="req">' + (ConvertTo-Poe1CnHtmlEncoded -Text $reqName) + '</span>')
                }
            }
            [void]$sb.Append('</div>')
        }
    }
    if (-not $anyProp -and $Compact) { return "" }
    return $sb.ToString()
}

function ConvertTo-Poe1CnReportGemsHtml {
    <#
    .SYNOPSIS
        Render socketed gems (equipment cards only).
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Item)
    $gems = Get-Poe1CnReportArray -Object $Item -Path "gems"
    if ($gems.Count -eq 0) { return "" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<div class="gems"><div class="mini-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.gems) + '</div>')
    foreach ($gem in $gems) {
        if ($null -eq $gem) { continue }
        $gemName = [string](Get-Poe1CnProp -Object $gem -Path "typeLine")
        if ($gemName.Length -eq 0) { $gemName = [string](Get-Poe1CnProp -Object $gem -Path "name") }
        $support = $false
        $supportValue = Get-Poe1CnProp -Object $gem -Path "support"
        if ($null -ne $supportValue) { $support = [bool]$supportValue }
        $gemLevel = Get-Poe1CnProp -Object $gem -Path "level"
        $gemQuality = Get-Poe1CnProp -Object $gem -Path "quality"
        $gemCorrupted = $false
        $gemCorruptValue = Get-Poe1CnProp -Object $gem -Path "corrupted"
        if ($null -ne $gemCorruptValue) { $gemCorrupted = [bool]$gemCorruptValue }
        $gemClass = "gem"
        if ($support) { $gemClass = "gem gem-support" }
        [void]$sb.Append('<div class="' + $gemClass + '"><span class="gem-name">' + (ConvertTo-Poe1CnHtmlEncoded -Text $gemName) + '</span>')
        $metaParts = New-Object System.Collections.ArrayList
        if ($null -ne $gemLevel) { [void]$metaParts.Add($T.gemLevel + " " + (Format-Poe1CnReportNumber -Value $gemLevel)) }
        if ($null -ne $gemQuality) { [void]$metaParts.Add($T.gemQuality + " " + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$gemQuality))) }
        if ($support) { [void]$metaParts.Add($T.supportGem) }
        if ($gemCorrupted) { [void]$metaParts.Add($T.corrupted) }
        if ($metaParts.Count -gt 0) {
            [void]$sb.Append('<span class="gem-meta">' + ($metaParts.ToArray() -join " / ") + '</span>')
        }
        [void]$sb.Append('</div>')
    }
    [void]$sb.Append('</div>')
    return $sb.ToString()
}

function ConvertTo-Poe1CnReportModsHtml {
    <#
    .SYNOPSIS
        Render item mod lines, coloured by their source list. Falls back to modsText.
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Item)
    $sections = @(
        @("enchantMods", "enchant"),
        @("implicitMods", "implicit"),
        @("explicitMods", "explicit"),
        @("craftedMods", "crafted"),
        @("fracturedMods", "fractured"),
        @("desecratedMods", "desecrated"),
        @("veiledMods", "veiled"),
        @("utilityMods", "utility")
    )
    $sb = New-Object System.Text.StringBuilder
    $any = $false
    foreach ($section in $sections) {
        $lines = Get-Poe1CnReportArray -Object $Item -Path $section[0]
        foreach ($line in $lines) {
            $text = ConvertTo-Poe1CnReportModText -Text ([string]$line)
            if ($text.Length -eq 0) { continue }
            [void]$sb.Append('<div class="mod mod-' + $section[1] + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $text) + '</div>')
            $any = $true
        }
    }
    if (-not $any) {
        foreach ($line in (Get-Poe1CnReportArray -Object $Item -Path "modsText")) {
            $text = ConvertTo-Poe1CnReportModText -Text ([string]$line)
            if ($text.Length -eq 0) { continue }
            [void]$sb.Append('<div class="mod mod-explicit">' + (ConvertTo-Poe1CnHtmlEncoded -Text $text) + '</div>')
            $any = $true
        }
    }
    if (-not $any) { return "" }
    return ('<div class="mods">' + $sb.ToString() + '</div>')
}

function New-Poe1CnReportItemCard {
    <#
    .SYNOPSIS
        Render one item card (full for equipment / tree jewels, compact for bags / stash).
    #>
    [CmdletBinding()]
    param(
        [hashtable]$T,
        $Item,
        [switch]$Compact,
        [string]$ExtraClass = ""
    )
    $rarity = [string](Get-Poe1CnProp -Object $Item -Path "rarity")
    $rarityKey = $rarity.ToLowerInvariant()
    if ($rarityKey -notmatch "^[a-z0-9_-]+$") { $rarityKey = "unknown" }
    $rarityLabel = Get-Poe1CnReportRarityLabel -T $T -Rarity $rarityKey
    $name = [string](Get-Poe1CnProp -Object $Item -Path "name")
    $typeLine = [string](Get-Poe1CnProp -Object $Item -Path "typeLine")
    if ($typeLine.Length -eq 0) { $typeLine = [string](Get-Poe1CnProp -Object $Item -Path "baseType") }
    $cardClass = "item-card rarity-" + $rarityKey
    if ($Compact) { $cardClass = $cardClass + " compact" }
    if ($ExtraClass.Length -gt 0) { $cardClass = $cardClass + " " + $ExtraClass }
    $search = Get-Poe1CnReportItemSearchText -Item $Item
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<article class="' + $cardClass + '" data-search="' + $search + '">')
    [void]$sb.Append('<div class="item-head">')
    if ($name.Length -gt 0) {
        [void]$sb.Append('<div class="item-name rarity-text-' + $rarityKey + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $name) + '</div>')
    }
    [void]$sb.Append('<div class="item-type rarity-text-' + $rarityKey + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $typeLine) + '</div>')
    [void]$sb.Append('</div>')
    [void]$sb.Append('<div class="item-meta">')
    [void]$sb.Append('<span class="tag rarity-tag rarity-' + $rarityKey + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $rarityLabel) + '</span>')
    $ilvl = Get-Poe1CnProp -Object $Item -Path "ilvl"
    if ($null -ne $ilvl -and (Get-Poe1CnReportIntValue -Value $ilvl -Default 0) -gt 0) {
        [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemLevel) + ' ' + (Format-Poe1CnReportNumber -Value $ilvl) + '</span>')
    }
    $links = Get-Poe1CnProp -Object $Item -Path "links"
    if ($null -ne $links -and (Get-Poe1CnReportIntValue -Value $links -Default 0) -gt 0) {
        [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.links) + ' ' + (Format-Poe1CnReportNumber -Value $links) + '</span>')
    }
    $stackSize = Get-Poe1CnProp -Object $Item -Path "stackSize"
    if ($null -ne $stackSize -and (Get-Poe1CnReportIntValue -Value $stackSize -Default 1) -gt 1) {
        [void]$sb.Append('<span class="tag tag-stack">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stack) + ' ' + (Format-Poe1CnReportNumber -Value $stackSize) + '</span>')
    }
    $corrupted = Get-Poe1CnProp -Object $Item -Path "corrupted"
    if ($corrupted -eq $true) { [void]$sb.Append('<span class="tag tag-corrupt">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.corrupted) + '</span>') }
    $identified = Get-Poe1CnProp -Object $Item -Path "identified"
    if ($identified -eq $false) { [void]$sb.Append('<span class="tag tag-unid">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.unidentified) + '</span>') }
    $mutated = Get-Poe1CnProp -Object $Item -Path "mutated"
    if ($mutated -eq $true) { [void]$sb.Append('<span class="tag tag-mutated">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.mutated) + '</span>') }
    [void]$sb.Append('</div>')
    $socketsHtml = ConvertTo-Poe1CnReportSocketHtml -Item $Item
    if ($socketsHtml.Length -gt 0) {
        [void]$sb.Append('<div class="sockets-row"><span class="mini-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.sockets) + '</span><span class="sockets">' + $socketsHtml + '</span></div>')
    }
    [void]$sb.Append((ConvertTo-Poe1CnReportPropsHtml -T $T -Item $Item -Compact:$Compact))
    if (-not $Compact) {
        [void]$sb.Append((ConvertTo-Poe1CnReportGemsHtml -T $T -Item $Item))
        [void]$sb.Append((ConvertTo-Poe1CnReportModsHtml -T $T -Item $Item))
    } else {
        $showMods = $false
        if ($rarityKey -eq "rare" -or $rarityKey -eq "unique" -or $rarityKey -eq "magic") { $showMods = $true }
        if ($showMods) { [void]$sb.Append((ConvertTo-Poe1CnReportModsHtml -T $T -Item $Item)) }
    }
    [void]$sb.Append('</article>')
    return $sb.ToString()
}

function Get-Poe1CnReportResistSummary {
    <#
    .SYNOPSIS
        Rough resistance summary from equipment mod lines (fire/cold/lightning/chaos).
        Returns an ordered hashtable "fire".."chaos" -> integer, or $null when none found.
        This is a best-effort estimate; single-resistance lines are summed.
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$EquipmentItems)
    $defs = @(
        @("fire", $T.fireRes),
        @("cold", $T.coldRes),
        @("lightning", $T.lightningRes),
        @("chaos", $T.chaosRes)
    )
    $sums = @{ fire = 0; cold = 0; lightning = 0; chaos = 0 }
    $found = $false
    foreach ($item in $EquipmentItems) {
        if ($null -eq $item) { continue }
        $hasArrays = $false
        foreach ($field in @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods")) {
            if ((Get-Poe1CnReportArray -Object $item -Path $field).Count -gt 0) { $hasArrays = $true; break }
        }
        $fields = @("modsText")
        if ($hasArrays) { $fields = @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods") }
        foreach ($field in $fields) {
            foreach ($line in (Get-Poe1CnReportArray -Object $item -Path $field)) {
                $text = ConvertTo-Poe1CnReportModText -Text ([string]$line)
                if ($text.Length -eq 0) { continue }
                foreach ($def in $defs) {
                    $pattern = "([+-]?\d+)\s*%\s*" + [regex]::Escape($def[1])
                    $match = [regex]::Match($text, $pattern)
                    if ($match.Success) {
                        $value = 0
                        [void][int]::TryParse($match.Groups[1].Value, [ref]$value)
                        $sums[$def[0]] = $sums[$def[0]] + $value
                        $found = $true
                    }
                }
            }
        }
    }
    if (-not $found) { return $null }
    $out = [ordered]@{}
    $out["fire"] = $sums["fire"]
    $out["cold"] = $sums["cold"]
    $out["lightning"] = $sums["lightning"]
    $out["chaos"] = $sums["chaos"]
    return $out
}

function New-Poe1CnReportOverviewPanel {
    <#
    .SYNOPSIS
        Render the overview panel.
    #>
    [CmdletBinding()]
    param([hashtable]$T, [hashtable]$Stats)
    $character = $Stats.character
    $charName = [string]$character.name
    $charLevel = $character.level
    $charClass = [string]$character.className
    $charLeague = [string]$character.league
    $classText = Get-Poe1CnReportClassLabel -T $T -ClassName $charClass
    $classLine = (ConvertTo-Poe1CnHtmlEncoded -Text $classText)
    if ($charClass.Length -gt 0 -and $classText -ne $charClass) {
        $classLine = $classLine + ' <span class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $charClass) + '</span>'
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel active" id="panel-overview">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.overview) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + ': ' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$Stats.snapshotId)) + '</span></div>')
    [void]$sb.Append('<div class="stat-grid">')
    $cards = @(
        @($T.character, $charName),
        @($T.level, (Format-Poe1CnReportNumber -Value $charLevel)),
        @($T.className, $classLine),
        @($T.league, (ConvertTo-Poe1CnHtmlEncoded -Text $charLeague)),
        @($T.totalItems, (Format-Poe1CnReportNumber -Value $Stats.totalItems)),
        @($T.equipment, (Format-Poe1CnReportNumber -Value $Stats.equipmentCount)),
        @($T.inventory, (Format-Poe1CnReportNumber -Value $Stats.inventoryCount)),
        @($T.treeJewels, (Format-Poe1CnReportNumber -Value $Stats.treeCount)),
        @($T.stashItems, (Format-Poe1CnReportNumber -Value $Stats.stashItemCount)),
        @($T.stashTabs, (Format-Poe1CnReportNumber -Value $Stats.stashTabCount)),
        @($T.passiveNodes, (Format-Poe1CnReportNumber -Value $Stats.passiveNodeCount)),
        @($T.maxIlvl, (Format-Poe1CnReportNumber -Value $Stats.maxIlvl)),
        @($T.gold, (Format-Poe1CnReportNumber -Value $Stats.gold)),
        @($T.historyEvents, (Format-Poe1CnReportNumber -Value $Stats.historyEventCount))
    )
    foreach ($card in $cards) {
        $label = [string]$card[0]
        $value = [string]$card[1]
        [void]$sb.Append('<div class="stat"><div class="stat-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text $label) + '</div><div class="stat-value">' + $value + '</div></div>')
    }
    [void]$sb.Append('</div>')

    [void]$sb.Append('<div class="grid-2">')
    [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.overviewSummary) + '</h3><table class="kv">')
    $rows = @(
        @($T.character, (ConvertTo-Poe1CnHtmlEncoded -Text $charName)),
        @($T.level, (Format-Poe1CnReportNumber -Value $charLevel)),
        @($T.className, $classLine),
        @($T.league, (ConvertTo-Poe1CnHtmlEncoded -Text $charLeague)),
        @($T.account, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$Stats.accountName))),
        @($T.gold, (Format-Poe1CnReportNumber -Value $Stats.gold)),
        @($T.experience, (Format-Poe1CnReportNumber -Value $character.experience)),
        @($T.snapshot, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$Stats.snapshotId))),
        @($T.genAt, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$Stats.generatedAt)))
    )
    foreach ($row in $rows) {
        [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$row[0])) + '</td><td>' + [string]$row[1] + '</td></tr>')
    }
    [void]$sb.Append('</table></div>')

    [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rarityDist) + '</h3><div class="chips">')
    $rarityCounts = $Stats.rarityCounts
    # Known rarities first (stable order), then any extra rarity id found in the data.
    $rarityOrder = @("unique", "rare", "magic", "normal", "gem", "currency", "divinationcard", "divination", "quest", "relic", "viscera", "unknown")
    $printedRarities = @{}
    $anyRarity = $false
    foreach ($rarityKey in $rarityOrder) {
        if (-not $rarityCounts.ContainsKey($rarityKey)) { continue }
        $count = [int]$rarityCounts[$rarityKey]
        if ($count -le 0) { continue }
        $label = Get-Poe1CnReportRarityLabel -T $T -Rarity $rarityKey
        [void]$sb.Append('<span class="chip"><span class="rarity-text-' + $rarityKey + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $label) + '</span> <b>' + (Format-Poe1CnReportNumber -Value $count) + '</b></span>')
        $printedRarities[$rarityKey] = $true
        $anyRarity = $true
    }
    $otherRarities = @($rarityCounts.Keys | Sort-Object)
    foreach ($rarityKey in $otherRarities) {
        if ($printedRarities.ContainsKey($rarityKey)) { continue }
        $count = [int]$rarityCounts[$rarityKey]
        if ($count -le 0) { continue }
        $label = Get-Poe1CnReportRarityLabel -T $T -Rarity ([string]$rarityKey)
        [void]$sb.Append('<span class="chip"><span class="rarity-text-' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$rarityKey)) + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $label) + '</span> <b>' + (Format-Poe1CnReportNumber -Value $count) + '</b></span>')
        $anyRarity = $true
    }
    if (-not $anyRarity) { [void]$sb.Append('<span class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noItems) + '</span>') }
    [void]$sb.Append('</div>')
    [void]$sb.Append('<h3 class="sub-head">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabFileCount) + '</h3><table class="kv">')
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabs) + '</td><td>' + (Format-Poe1CnReportNumber -Value $Stats.stashTabCount) + '</td></tr>')
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabMetaCount) + '</td><td>' + (Format-Poe1CnReportNumber -Value $Stats.stashMetaCount) + '</td></tr>')
    [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabFileCount) + '</td><td>' + (Format-Poe1CnReportNumber -Value $Stats.stashFileCount) + '</td></tr>')
    [void]$sb.Append('</table></div>')
    [void]$sb.Append('</div>')

    $resist = $Stats.resist
    if ($null -ne $resist) {
        [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.resist) + '</h3><div class="chips">')
        $resistDefs = @(
            @("fire", $T.fireRes),
            @("cold", $T.coldRes),
            @("lightning", $T.lightningRes),
            @("chaos", $T.chaosRes)
        )
        foreach ($def in $resistDefs) {
            $value = [int]$resist[$def[0]]
            $sign = "+"
            if ($value -lt 0) { $sign = "" }
            [void]$sb.Append('<span class="chip"><span class="rarity-text-' + $def[0] + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $def[1]) + '</span> <b>' + $sign + $value + '%</b></span>')
        }
        [void]$sb.Append('</div><div class="note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.resistNote) + '</div></div>')
    }

    $warnings = $Stats.warnings
    if ($null -ne $warnings -and $warnings.Count -gt 0) {
        [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.warnings) + '</h3><ul class="warn-list">')
        foreach ($warning in $warnings) {
            [void]$sb.Append('<li>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$warning)) + '</li>')
        }
        [void]$sb.Append('</ul></div>')
    }

    # Phase-2 status card: translation catalog, warehouse and snapshot overview.
    if ($Stats.ContainsKey("status") -and $null -ne $Stats["status"]) {
        [void]$sb.Append((New-Poe1CnReportStatusBox -T $T -Status $Stats["status"] -Stats $Stats))
    }
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function New-Poe1CnReportEquipmentPanel {
    <#
    .SYNOPSIS
        Render the equipment panel (one card per canonical slot).
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$EquipmentItems)
    $slotOrder = @("Weapon", "Offhand", "Weapon2", "Offhand2", "Helm", "BodyArmour", "Gloves", "Boots", "Amulet", "Ring", "Ring2", "Belt", "Flask", "Flask2", "Flask3", "Flask4", "Flask5", "Trinket", "Tincture")
    $bySlot = @{}
    $extras = New-Object System.Collections.ArrayList
    foreach ($item in $EquipmentItems) {
        if ($null -eq $item) { continue }
        $slot = [string](Get-Poe1CnProp -Object $item -Path "slot")
        if ($slot.Length -gt 0 -and ($slotOrder -contains $slot)) {
            if (-not $bySlot.ContainsKey($slot)) { $bySlot[$slot] = New-Object System.Collections.ArrayList }
            [void]$bySlot[$slot].Add($item)
        } else {
            [void]$extras.Add($item)
        }
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-equipment">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.equipment) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (Format-Poe1CnReportNumber -Value @($EquipmentItems).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span></div>')
    [void]$sb.Append('<div class="items-grid">')
    foreach ($slot in $slotOrder) {
        [void]$sb.Append('<div class="slot-wrap"><div class="slot-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text (Get-Poe1CnReportSlotLabel -T $T -Slot $slot)) + '</div>')
        $found = $false
        if ($bySlot.ContainsKey($slot)) {
            foreach ($item in $bySlot[$slot]) {
                [void]$sb.Append((New-Poe1CnReportItemCard -T $T -Item $item))
                $found = $true
            }
        }
        if (-not $found) {
            [void]$sb.Append('<div class="item-card empty"><span>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.emptySlot) + '</span></div>')
        }
        [void]$sb.Append('</div>')
    }
    foreach ($item in $extras) {
        [void]$sb.Append('<div class="slot-wrap"><div class="slot-label">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.unknown) + '</div>')
        [void]$sb.Append((New-Poe1CnReportItemCard -T $T -Item $item))
        [void]$sb.Append('</div>')
    }
    [void]$sb.Append('</div></section>')
    return $sb.ToString()
}

function New-Poe1CnReportInventoryPanel {
    <#
    .SYNOPSIS
        Render the backpack panel, grouped by inventory id.
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$InventoryItems)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-inventory">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.inventory) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (Format-Poe1CnReportNumber -Value @($InventoryItems).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span></div>')
    if (@($InventoryItems).Count -eq 0) {
        [void]$sb.Append('<div class="box"><div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noItems) + '</div></div>')
        [void]$sb.Append('</section>')
        return $sb.ToString()
    }
    $groups = [ordered]@{}
    foreach ($item in $InventoryItems) {
        if ($null -eq $item) { continue }
        $inventoryId = [string](Get-Poe1CnProp -Object $item -Path "inventoryId")
        if ($inventoryId.Length -eq 0) { $inventoryId = "unknown" }
        if (-not $groups.Contains($inventoryId)) { $groups[$inventoryId] = New-Object System.Collections.ArrayList }
        [void]$groups[$inventoryId].Add($item)
    }
    foreach ($inventoryId in $groups.Keys) {
        $label = $inventoryId
        $mappedKey = "inv" + $inventoryId
        if ($T.ContainsKey($mappedKey)) { $label = $T[$mappedKey] }
        [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $label) + ' <span class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $inventoryId) + ' / ' + (Format-Poe1CnReportNumber -Value $groups[$inventoryId].Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span></h3>')
        [void]$sb.Append('<div class="items-grid compact">')
        foreach ($item in $groups[$inventoryId]) {
            [void]$sb.Append((New-Poe1CnReportItemCard -T $T -Item $item -Compact -ExtraClass "inv-item"))
        }
        [void]$sb.Append('</div></div>')
    }
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function New-Poe1CnReportTreePanel {
    <#
    .SYNOPSIS
        Render the passive-tree jewel panel (locationKind = tree).
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$TreeItems)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-tree">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.treeJewels) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (Format-Poe1CnReportNumber -Value @($TreeItems).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span></div>')
    if (@($TreeItems).Count -eq 0) {
        [void]$sb.Append('<div class="box"><div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noItems) + '</div></div>')
    } else {
        [void]$sb.Append('<div class="items-grid">')
        foreach ($item in $TreeItems) {
            [void]$sb.Append((New-Poe1CnReportItemCard -T $T -Item $item))
        }
        [void]$sb.Append('</div>')
    }
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function New-Poe1CnReportStashPanel {
    <#
    .SYNOPSIS
        Render the stash panel: tab chips + per-tab item groups + client-side filters.
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$TabEntries, [int]$TotalStashItems)
    $metaCount = 0
    $fileCount = 0
    foreach ($entry in $TabEntries) {
        if (-not $entry["missingMeta"]) { $metaCount++ }
        if ($entry["hasRawFile"]) { $fileCount++ }
    }
    if ($fileCount -eq 0) {
        foreach ($entry in $TabEntries) { if (-not $entry["missingMeta"]) { $fileCount++ } }
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-stash">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stash) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (Format-Poe1CnReportNumber -Value @($TabEntries).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabs) + ' / ' + (Format-Poe1CnReportNumber -Value $TotalStashItems) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span></div>')
    [void]$sb.Append('<div class="stash-toolbar">')
    [void]$sb.Append('<input type="search" id="stashTabSearch" placeholder="' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.searchStashTab) + '" autocomplete="off" />')
    [void]$sb.Append('<input type="search" id="stashItemSearch" placeholder="' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.searchItem) + '" autocomplete="off" />')
    [void]$sb.Append('<button type="button" class="btn" id="stashClear">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.clear) + '</button>')
    [void]$sb.Append('<span class="counter">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.shown) + ' <b id="stashVisibleItems">' + (Format-Poe1CnReportNumber -Value $TotalStashItems) + '</b> / ' + (Format-Poe1CnReportNumber -Value $TotalStashItems) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemsUnit) + '</span>')
    [void]$sb.Append('<span class="counter">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stashTabs) + ' <b id="stashVisibleTabs">' + (Format-Poe1CnReportNumber -Value @($TabEntries).Count) + '</b> / ' + (Format-Poe1CnReportNumber -Value @($TabEntries).Count) + '</span>')
    [void]$sb.Append('</div>')
    [void]$sb.Append('<div class="tab-chips">')
    foreach ($entry in $TabEntries) {
        $index = [int]$entry["index"]
        $name = [string]$entry["name"]
        $displayName = $name
        if ($name.Length -eq 0) { $displayName = "(tab #" + $index + ")" }
        $type = [string]$entry["type"]
        $typeLabel = ""
        if ($type.Length -gt 0) { $typeLabel = Get-Poe1CnReportTabTypeLabel -T $T -TabType $type }
        $colour = [string]$entry["colour"]
        $style = ""
        if ($colour.Length -eq 6) { $style = ' style="border-left-color:#' + $colour + '"' }
        $metaText = $type
        if ($metaText.Length -eq 0) { $metaText = $T.missingData }
        $metaText = $metaText + ' / tab #' + $index
        if ($entry["hidden"]) { $metaText = $metaText + ' / ' + $T.hidden }
        [void]$sb.Append('<button type="button" class="tab-chip" data-index="' + $index + '" data-name="' + (ConvertTo-Poe1CnHtmlEncoded -Text $name.ToLowerInvariant()) + '" data-meta="' + (ConvertTo-Poe1CnHtmlEncoded -Text $metaText.ToLowerInvariant()) + '"' + $style + '>')
        [void]$sb.Append('<span class="tab-chip-main"><span class="tab-chip-name">' + (ConvertTo-Poe1CnHtmlEncoded -Text $displayName) + '</span><span class="tab-chip-meta">')
        if ($type.Length -gt 0) { [void]$sb.Append((ConvertTo-Poe1CnHtmlEncoded -Text $typeLabel) + ' / ' + (ConvertTo-Poe1CnHtmlEncoded -Text $type)) } else { [void]$sb.Append((ConvertTo-Poe1CnHtmlEncoded -Text $T.missingData)) }
        if ($entry["hidden"]) { [void]$sb.Append(' / ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.hidden)) }
        [void]$sb.Append('</span></span><span class="tab-chip-count">' + (Format-Poe1CnReportNumber -Value $entry["itemCount"]) + '</span></button>')
    }
    [void]$sb.Append('</div>')
    foreach ($entry in $TabEntries) {
        $index = [int]$entry["index"]
        $name = [string]$entry["name"]
        $displayName = $name
        if ($name.Length -eq 0) { $displayName = "(tab #" + $index + ")" }
        $type = [string]$entry["type"]
        $typeLabel = ""
        if ($type.Length -gt 0) { $typeLabel = Get-Poe1CnReportTabTypeLabel -T $T -TabType $type }
        $colour = [string]$entry["colour"]
        $style = ""
        if ($colour.Length -eq 6) { $style = ' style="border-left-color:#' + $colour + '"' }
        $items = @($entry["items"])
        $metaText = $type
        if ($metaText.Length -eq 0) { $metaText = $T.missingData }
        $metaText = $metaText + ' / tab #' + $index
        if ($entry["hidden"]) { $metaText = $metaText + ' / ' + $T.hidden }
        [void]$sb.Append('<section class="stash-group" data-index="' + $index + '" data-name="' + (ConvertTo-Poe1CnHtmlEncoded -Text $name.ToLowerInvariant()) + '" data-meta="' + (ConvertTo-Poe1CnHtmlEncoded -Text $metaText.ToLowerInvariant()) + '"' + $style + '>')
        [void]$sb.Append('<header class="stash-head"><span class="tab-colour"' + $style.Replace(' style="border-left-color:', ' style="background:') + '></span>')
        [void]$sb.Append('<h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $displayName) + '</h3>')
        [void]$sb.Append('<span class="stash-type">')
        if ($type.Length -gt 0) { [void]$sb.Append((ConvertTo-Poe1CnHtmlEncoded -Text $typeLabel) + ' / ' + (ConvertTo-Poe1CnHtmlEncoded -Text $type)) } else { [void]$sb.Append((ConvertTo-Poe1CnHtmlEncoded -Text $T.missingData)) }
        [void]$sb.Append('</span>')
        [void]$sb.Append('<span class="stash-badges">')
        [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemCount) + ' ' + (Format-Poe1CnReportNumber -Value $entry["itemCount"]) + '</span>')
        [void]$sb.Append('<span class="tag">tab #' + $index + '</span>')
        if ($entry["hidden"]) { [void]$sb.Append('<span class="tag tag-unid">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabHidden) + '</span>') }
        if ($entry["quad"]) { [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.quad) + '</span>') }
        if ($entry["missingMeta"]) { [void]$sb.Append('<span class="tag tag-unid">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabMetaMissing) + '</span>') }
        if (-not $entry["hasRawFile"]) { [void]$sb.Append('<span class="tag">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noRawFile) + '</span>') }
        [void]$sb.Append('</span></header>')
        if ($items.Count -eq 0) {
            [void]$sb.Append('<div class="stash-empty">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noStashItems) + '</div>')
        } else {
            [void]$sb.Append('<div class="items-grid compact">')
            foreach ($item in $items) {
                [void]$sb.Append((New-Poe1CnReportItemCard -T $T -Item $item -Compact -ExtraClass "stash-item"))
            }
            [void]$sb.Append('</div>')
        }
        [void]$sb.Append('</section>')
    }
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function New-Poe1CnReportPassivesPanel {
    <#
    .SYNOPSIS
        Render the passive tree panel (node count + hash list).
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Summary)
    $passives = Get-Poe1CnProp -Object $Summary -Path "passives"
    $nodeCount = 0
    $hashes = @()
    $ascendancy = $null
    $bandit = $null
    $pantheonMajor = $null
    $pantheonMinor = $null
    $nodes = @()
    if ($null -ne $passives) {
        $countValue = Get-Poe1CnProp -Object $passives -Path "nodeCount"
        if ($null -ne $countValue) { $nodeCount = [int]$countValue }
        $hashes = Get-Poe1CnReportArray -Object $passives -Path "hashes"
        $ascendancy = Get-Poe1CnProp -Object $passives -Path "ascendancy"
        $bandit = Get-Poe1CnProp -Object $passives -Path "bandit"
        $pantheonMajor = Get-Poe1CnProp -Object $passives -Path "pantheonMajor"
        $pantheonMinor = Get-Poe1CnProp -Object $passives -Path "pantheonMinor"
        $nodes = Get-Poe1CnReportArray -Object $passives -Path "nodes"
    }
    if ($nodeCount -le 0) { $nodeCount = @($hashes).Count }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-passives">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passivesSection) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passiveHashes) + ': ' + (Format-Poe1CnReportNumber -Value @($hashes).Count) + '</span></div>')
    [void]$sb.Append('<div class="box passives-box"><div class="big-number">' + (Format-Poe1CnReportNumber -Value $nodeCount) + '</div><div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passiveCount) + '</div></div>')
    [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passiveHashes) + '</h3>')
    if (@($hashes).Count -eq 0) {
        [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noItems) + '</div>')
    } else {
        [void]$sb.Append('<div class="hash-grid">')
        foreach ($hash in $hashes) {
            [void]$sb.Append('<span class="hash">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$hash)) + '</span>')
        }
        [void]$sb.Append('</div>')
    }
    [void]$sb.Append('<div class="note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noTreeData) + '</div>')
    $extraRows = New-Object System.Collections.ArrayList
    if ($null -ne $ascendancy) {
        $ascText = ""
        if ($ascendancy -is [string]) { $ascText = $ascendancy } else { $ascText = [string](Get-Poe1CnProp -Object $ascendancy -Path "name") }
        if ($ascText.Length -gt 0) { [void]$extraRows.Add(@($T.className, (ConvertTo-Poe1CnHtmlEncoded -Text $ascText))) }
    }
    if ($null -ne $bandit) { [void]$extraRows.Add(@($T.bandit, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$bandit)))) }
    if ($null -ne $pantheonMajor) { [void]$extraRows.Add(@($T.pantheonMajor, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$pantheonMajor)))) }
    if ($null -ne $pantheonMinor) { [void]$extraRows.Add(@($T.pantheonMinor, (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$pantheonMinor)))) }
    if ($extraRows.Count -gt 0) {
        [void]$sb.Append('<table class="kv">')
        foreach ($row in $extraRows) {
            [void]$sb.Append('<tr><td class="k">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$row[0])) + '</td><td>' + [string]$row[1] + '</td></tr>')
        }
        [void]$sb.Append('</table>')
    }
    [void]$sb.Append('</div>')
    if (@($nodes).Count -gt 0) {
        [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passiveNodes) + '</h3><table class="grid"><thead><tr><th>#</th><th>hash</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabName) + '</th></tr></thead><tbody>')
        $rowIndex = 0
        foreach ($node in $nodes) {
            if ($null -eq $node) { continue }
            $rowIndex++
            $nodeId = [string](Get-Poe1CnProp -Object $node -Path "hash")
            if ($nodeId.Length -eq 0) { $nodeId = [string](Get-Poe1CnProp -Object $node -Path "id") }
            $nodeName = [string](Get-Poe1CnProp -Object $node -Path "name")
            [void]$sb.Append('<tr><td>' + $rowIndex + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $nodeId) + '</td><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text $nodeName) + '</td></tr>')
        }
        [void]$sb.Append('</tbody></table></div>')
    }
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function Get-Poe1CnReportLocationText {
    <#
    .SYNOPSIS
        Human readable location for a history event from/to object.
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Location)
    if ($null -eq $Location) { return "-" }
    $kind = [string](Get-Poe1CnProp -Object $Location -Path "kind")
    $kindLabel = Get-Poe1CnReportKindLabel -T $T -Kind $kind
    switch ($kind) {
        "equipment" {
            $slot = [string](Get-Poe1CnProp -Object $Location -Path "slot")
            if ($slot.Length -gt 0) { return ($kindLabel + " / " + (Get-Poe1CnReportSlotLabel -T $T -Slot $slot)) }
            return $kindLabel
        }
        "stash" {
            $tabName = [string](Get-Poe1CnProp -Object $Location -Path "tabName")
            $tabIndex = Get-Poe1CnProp -Object $Location -Path "tabIndex"
            if ($tabName.Length -gt 0) { return ($kindLabel + " / " + $tabName) }
            if ($null -ne $tabIndex) { return ($kindLabel + " / (tab #" + $tabIndex + ")") }
            return $kindLabel
        }
        "inventory" {
            $inventoryId = [string](Get-Poe1CnProp -Object $Location -Path "inventoryId")
            if ($inventoryId.Length -gt 0) { return ($kindLabel + " / " + $inventoryId) }
            return $kindLabel
        }
        default {
            if ($kind.Length -gt 0) { return $kindLabel }
            return "-"
        }
    }
}

function New-Poe1CnReportHistoryPanel {
    <#
    .SYNOPSIS
        Render the history panel (character rows + item event rows).
    #>
    [CmdletBinding()]
    param([hashtable]$T, [object[]]$CharacterHistory, [object[]]$ItemEvents)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-history">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.history) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (Format-Poe1CnReportNumber -Value @($CharacterHistory).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.records) + ' / ' + (Format-Poe1CnReportNumber -Value @($ItemEvents).Count) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.historyEvents) + '</span></div>')
    [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.charHistory) + '</h3>')
    if (@($CharacterHistory).Count -eq 0) {
        [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noHistory) + '</div>')
    } else {
        [void]$sb.Append('<table class="grid"><thead><tr><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.time) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.level) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.className) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.league) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.equipment) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.inventory) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.stash) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.passiveCount) + '</th></tr></thead><tbody>')
        $maxRows = 60
        $rowCount = 0
        foreach ($row in $CharacterHistory) {
            if ($null -eq $row) { continue }
            $rowCount++
            if ($rowCount -gt $maxRows) { break }
            $level = Get-Poe1CnReportIntValue -Value (Get-Poe1CnProp -Object $row -Path "level") -Default 0
            $levelDelta = 0
            $rowPosition = $rowCount - 1
            if ($rowPosition + 1 -lt @($CharacterHistory).Count) {
                $older = @($CharacterHistory)[$rowPosition + 1]
                $olderLevel = Get-Poe1CnReportIntValue -Value (Get-Poe1CnProp -Object $older -Path "level") -Default 0
                $levelDelta = $level - $olderLevel
            }
            $suffix = ""
            if ($levelDelta -gt 0) { $suffix = ' <span class="tag tag-up">+' + $levelDelta + '</span>' }
            $equipmentKeys = Get-Poe1CnProp -Object $row -Path "equipmentKeys"
            $equipmentCount = 0
            if ($null -ne $equipmentKeys) {
                if ($equipmentKeys -is [System.Collections.IDictionary]) { $equipmentCount = $equipmentKeys.Count }
                elseif ($equipmentKeys -is [string]) { $equipmentCount = 0 }
                else { $equipmentCount = @($equipmentKeys.PSObject.Properties).Count }
            }
            $className = [string](Get-Poe1CnProp -Object $row -Path "className")
            [void]$sb.Append('<tr><td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string](Get-Poe1CnProp -Object $row -Path "snapshotId"))) + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string](Get-Poe1CnProp -Object $row -Path "time"))) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value $level) + $suffix + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Get-Poe1CnReportClassLabel -T $T -ClassName $className)) + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string](Get-Poe1CnProp -Object $row -Path "league"))) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value $equipmentCount) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $row -Path "inventoryCount")) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $row -Path "stashItemCount")) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $row -Path "passiveNodeCount")) + '</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
    }
    [void]$sb.Append('</div>')
    [void]$sb.Append('<div class="box"><h3>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.itemEvents) + '</h3>')
    if (@($ItemEvents).Count -eq 0) {
        [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.noHistory) + '</div>')
    } else {
        [void]$sb.Append('<table class="grid"><thead><tr><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.event) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabName) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rarity) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.from) + '</th><th></th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.to) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.delta) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.time) + '</th></tr></thead><tbody>')
        $maxRows = 200
        $rowCount = 0
        foreach ($event in $ItemEvents) {
            if ($null -eq $event) { continue }
            $rowCount++
            if ($rowCount -gt $maxRows) { break }
            $eventName = [string](Get-Poe1CnProp -Object $event -Path "event")
            $eventLabel = Get-Poe1CnReportEventLabel -T $T -EventName $eventName
            $eventClass = "event"
            $eventKey = $eventName.ToLowerInvariant()
            if ($eventKey -notmatch "^[a-z0-9_-]+$") { $eventKey = "unknown" }
            $eventClass = "event event-" + $eventKey
            $itemName = [string](Get-Poe1CnProp -Object $event -Path "typeLine")
            $itemRawName = [string](Get-Poe1CnProp -Object $event -Path "name")
            if ($itemName.Length -eq 0) { $itemName = $itemRawName }
            $rarity = [string](Get-Poe1CnProp -Object $event -Path "rarity")
            $rarityKey = $rarity.ToLowerInvariant()
            if ($rarityKey -notmatch "^[a-z0-9_-]+$") { $rarityKey = "unknown" }
            $fromLocation = Get-Poe1CnProp -Object $event -Path "from"
            $toLocation = Get-Poe1CnProp -Object $event -Path "to"
            [void]$sb.Append('<tr><td><span class="' + $eventClass + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $eventLabel) + '</span></td>')
            [void]$sb.Append('<td><span class="rarity-text-' + $rarityKey + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text $itemName) + '</span>')
            if ($itemRawName.Length -gt 0) { [void]$sb.Append(' <span class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $itemRawName) + '</span>') }
            [void]$sb.Append('</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Get-Poe1CnReportRarityLabel -T $T -Rarity $rarityKey)) + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Get-Poe1CnReportLocationText -T $T -Location $fromLocation)) + '</td>')
            [void]$sb.Append('<td class="arrow-cell">&rarr;</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Get-Poe1CnReportLocationText -T $T -Location $toLocation)) + '</td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value (Get-Poe1CnProp -Object $event -Path "delta")) + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string](Get-Poe1CnProp -Object $event -Path "time"))) + '</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
    }
    [void]$sb.Append('</div>')
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function New-Poe1CnReportRawPanel {
    <#
    .SYNOPSIS
        Render the raw data panel: manifest summary, raw file list, embedded JSON note.
    #>
    [CmdletBinding()]
    param([hashtable]$T, $Manifest, [object[]]$RawFiles, [object[]]$NormalizedFiles, [string]$SnapshotId, $RawArchive, [bool]$RawDirExists = $false)
    $archiveExists = ($null -ne $RawArchive)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<section class="panel" id="panel-raw">')
    [void]$sb.Append('<div class="section-head"><h2>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawdata) + '</h2>')
    [void]$sb.Append('<span class="section-sub">' + (ConvertTo-Poe1CnHtmlEncoded -Text $SnapshotId) + '</span></div>')
    [void]$sb.Append('<details class="raw-block" open><summary>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawManifest) + '</summary><div class="raw-body">')
    if ($null -eq $Manifest) {
        if ($archiveExists) {
            [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawCompressedNote) + '</div>')
        } else {
            [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.missingData) + '</div>')
        }
    } else {
        $manifestJson = ConvertTo-Poe1CnJsonText -Data $Manifest
        [void]$sb.Append('<pre class="json">' + (ConvertTo-Poe1CnHtmlEncoded -Text $manifestJson) + '</pre>')
    }
    [void]$sb.Append('</div></details>')
    $rawFileCount = @($RawFiles).Count
    $rawSummaryCount = $rawFileCount
    if ($rawSummaryCount -eq 0 -and $archiveExists) { $rawSummaryCount = 1 }
    [void]$sb.Append('<details class="raw-block"><summary>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawFiles) + ' (' + (Format-Poe1CnReportNumber -Value $rawSummaryCount) + ')</summary><div class="raw-body">')
    if ($rawFileCount -eq 0 -and $archiveExists) {
        # Old snapshots may have their raw/ directory archived as raw.zip by
        # Compress-Poe1CnOldSnapshots; show the archive with a "compressed" tag and
        # no file link so the report never contains a dead raw/... link.
        [void]$sb.Append('<table class="grid"><thead><tr><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabName) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.fileSize) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.time) + '</th></tr></thead><tbody>')
        [void]$sb.Append('<tr><td><span class="tag tag-ok">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawCompressed) + '</span> <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$RawArchive["Name"])) + '</b></td>')
        [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text (Format-Poe1CnReportBytes -Bytes $RawArchive["Size"])) + '</td>')
        [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$RawArchive["Modified"])) + '</td></tr>')
        [void]$sb.Append('</tbody></table>')
        [void]$sb.Append('<div class="note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawCompressedNote) + '</div>')
    } elseif ($rawFileCount -eq 0) {
        [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawUnavailableNote) + '</div>')
    } else {
        [void]$sb.Append('<table class="grid"><thead><tr><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabName) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.fileSize) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.time) + '</th></tr></thead><tbody>')
        foreach ($file in $RawFiles) {
            [void]$sb.Append('<tr><td><a href="' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$file["href"])) + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$file["relative"])) + '</a></td>')
            [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value $file["size"]) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.bytes) + '</td>')
            [void]$sb.Append('<td>' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$file["modified"])) + '</td></tr>')
        }
        [void]$sb.Append('</tbody></table>')
        if ($archiveExists) {
            [void]$sb.Append('<div class="note">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawCompressedNote) + '</div>')
        }
    }
    [void]$sb.Append('</div></details>')
    [void]$sb.Append('<details class="raw-block"><summary>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawEmbedded) + '</summary><div class="raw-body">')
    [void]$sb.Append('<div class="muted">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.rawEmbedded) + ' (items.json / summary.json)</div>')
    [void]$sb.Append('<table class="grid"><thead><tr><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.tabName) + '</th><th>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.fileSize) + '</th></tr></thead><tbody>')
    foreach ($file in $NormalizedFiles) {
        [void]$sb.Append('<tr><td><a href="' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$file["href"])) + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$file["relative"])) + '</a></td>')
        [void]$sb.Append('<td>' + (Format-Poe1CnReportNumber -Value $file["size"]) + ' ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.bytes) + '</td></tr>')
    }
    [void]$sb.Append('</tbody></table></div></details>')
    [void]$sb.Append('</section>')
    return $sb.ToString()
}

function Get-Poe1CnReportRelativePath {
    <#
    .SYNOPSIS
        Relative path from a directory to a target path (falls back to a file:// URI
        when the two paths are on different drives). Segments are URI escaped.
    #>
    [CmdletBinding()]
    param([string]$FromDir, [string]$ToPath)
    $from = [IO.Path]::GetFullPath($FromDir).TrimEnd([char]92, [char]47)
    $to = [IO.Path]::GetFullPath($ToPath)
    $sepChars = [char[]]@([char]92, [char]47)
    $fromParts = $from.Split($sepChars, [StringSplitOptions]::RemoveEmptyEntries)
    $toParts = $to.Split($sepChars, [StringSplitOptions]::RemoveEmptyEntries)
    $sameRoot = $false
    if ($fromParts.Count -gt 0 -and $toParts.Count -gt 0) {
        if ($fromParts[0] -ieq $toParts[0]) { $sameRoot = $true }
    }
    if (-not $sameRoot) {
        try { return (New-Object System.Uri($to)).AbsoluteUri } catch { return $to }
    }
    $common = 0
    while ($common -lt $fromParts.Count -and $common -lt $toParts.Count -and ($fromParts[$common] -ieq $toParts[$common])) {
        $common++
    }
    $segments = New-Object System.Collections.ArrayList
    for ($i = $common; $i -lt $fromParts.Count; $i++) { [void]$segments.Add("..") }
    for ($i = $common; $i -lt $toParts.Count; $i++) { [void]$segments.Add([Uri]::EscapeDataString($toParts[$i])) }
    return ($segments.ToArray() -join "/")
}

function Get-Poe1CnReportCss {
    <#
    .SYNOPSIS
        Inline stylesheet (dark PoE-flavoured theme, print friendly, no external assets).
    #>
    [CmdletBinding()]
    param()
    return @'
:root{--bg:#0a0b0e;--bg2:#0e1014;--panel:#14161b;--panel2:#191c22;--line:#272c34;--text:#d9d5c9;--muted:#8a8578;--dim:#6b675d;--gold:#c9a96a;--gold2:#e8d5a6;--accent:#6fa8d6;--shadow:0 2px 14px rgba(0,0,0,.45);--rar-normal:#c8c8c8;--rar-magic:#8888ff;--rar-rare:#ffff77;--rar-unique:#af6025;--rar-gem:#1ba29b;--rar-currency:#aa9e82;--rar-divination:#47b2e8;--rar-quest:#4ae63a;--rar-relic:#e6c27a;--rar-unknown:#9a9a9a;--sock-R:#b53f3f;--sock-G:#3fa53f;--sock-B:#3f6fb5;--sock-W:#c8c8c8;--sock-A:#5b5b5b;--sock-D:#b98ad6}
*{box-sizing:border-box}
html{scroll-behavior:smooth}
body{margin:0;background-color:var(--bg);background-image:radial-gradient(1200px 560px at 50% -220px,#171b22 0%,rgba(10,11,14,0) 62%);background-attachment:fixed;color:var(--text);font-family:"Segoe UI","Microsoft YaHei","PingFang SC","Hiragino Sans GB","Noto Sans CJK SC",sans-serif;font-size:14px;line-height:1.5}
a{color:var(--accent);text-decoration:none}
a:hover{text-decoration:underline}
.muted{color:var(--muted)}
.note{color:var(--dim);font-size:12px;margin-top:8px;line-height:1.45}
.topbar{background:linear-gradient(180deg,rgba(9,10,13,.99),rgba(9,10,13,.94));border-bottom:1px solid var(--line)}
.topbar-inner{max-width:1720px;margin:0 auto;padding:14px 22px 12px;display:flex;flex-wrap:wrap;align-items:center;gap:16px}
.brand{display:flex;align-items:center;gap:12px;min-width:0}
.brand-mark{width:38px;height:38px;flex:0 0 38px;border:1px solid var(--gold);border-radius:2px;display:flex;align-items:center;justify-content:center;color:var(--gold2);font-weight:700;font-size:12px;letter-spacing:.6px;background:linear-gradient(180deg,#201c13,#100e09)}
h1{margin:0;font-size:19px;font-weight:600;letter-spacing:.5px;color:var(--gold2)}
.meta{display:flex;flex-wrap:wrap;gap:6px;margin-top:4px}
.meta-chip{font-size:12px;color:var(--muted);border:1px solid var(--line);padding:2px 9px;border-radius:11px;background:var(--panel);white-space:nowrap}
.meta-chip b{color:var(--text);font-weight:500}
.search-wrap{margin-left:auto;position:relative;flex:0 1 430px;min-width:260px}
.search-wrap input{width:100%;background:var(--panel);border:1px solid var(--line);border-radius:2px;color:var(--text);padding:9px 12px;font-size:13px;font-family:inherit;outline:none}
.search-wrap input:focus{border-color:var(--gold)}
.search-results{display:none;position:absolute;top:calc(100% + 6px);left:0;right:0;max-height:62vh;overflow:auto;background:var(--panel2);border:1px solid var(--line);box-shadow:var(--shadow);z-index:60;border-radius:2px}
.search-results.open{display:block}
.search-head,.search-empty{padding:8px 12px;color:var(--muted);font-size:12px;border-bottom:1px solid var(--line)}
.search-item{display:flex;justify-content:space-between;gap:12px;padding:7px 12px;border-bottom:1px solid #1d2128;cursor:pointer;font-size:13px}
.search-item:hover{background:#20242b}
.search-loc{color:var(--muted);font-size:11.5px;white-space:nowrap}
.tabs{position:sticky;top:0;z-index:40;background:rgba(9,10,13,.97);border-bottom:1px solid var(--line)}
.tabs-inner{max-width:1720px;margin:0 auto;padding:0 14px;display:flex;gap:2px;overflow-x:auto}
.nav-tab{background:none;border:none;border-bottom:2px solid transparent;color:var(--muted);padding:11px 14px;font-size:13px;font-family:inherit;cursor:pointer;white-space:nowrap}
.nav-tab:hover{color:var(--text)}
.nav-tab.active{color:var(--gold2);border-bottom-color:var(--gold)}
.badge{display:inline-block;min-width:18px;padding:0 5px;margin-left:6px;border-radius:9px;background:#262b33;color:var(--muted);font-size:11px;line-height:16px;text-align:center}
.nav-tab.active .badge{background:#3b3323;color:var(--gold2)}
.wrap{max-width:1720px;margin:0 auto;padding:22px}
.panel{display:none}
.panel.active{display:block;animation:fade .16s ease}
@keyframes fade{from{opacity:0;transform:translateY(2px)}to{opacity:1;transform:none}}
.section-head{display:flex;align-items:baseline;gap:12px;flex-wrap:wrap;margin:0 0 16px;padding-bottom:10px;border-bottom:1px solid var(--line)}
.section-head h2{margin:0;font-size:20px;font-weight:600;letter-spacing:.6px;color:var(--gold2)}
.section-sub{color:var(--muted);font-size:12px}
.sub-head{font-size:13px !important;margin-top:14px !important}
.box{background:var(--panel);border:1px solid var(--line);border-radius:2px;padding:14px 16px;margin-bottom:16px;break-inside:avoid}
.box h3{margin:0 0 10px;font-size:14px;font-weight:600;color:var(--gold)}
.chips{display:flex;flex-wrap:wrap;gap:6px}
.chip{border:1px solid var(--line);background:var(--panel2);padding:2px 9px;border-radius:11px;font-size:12px;white-space:nowrap}
.chip b{color:var(--gold2);font-weight:600}
.stat-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(158px,1fr));gap:10px;margin-bottom:16px}
.stat{background:linear-gradient(180deg,var(--panel2),var(--panel));border:1px solid var(--line);border-left:2px solid var(--gold);border-radius:2px;padding:10px 12px;break-inside:avoid}
.stat-label{font-size:11px;color:var(--muted);letter-spacing:.7px}
.stat-value{font-size:20px;font-weight:600;color:var(--text);margin-top:2px;word-break:break-word;line-height:1.3}
.stat-value .muted{font-size:12px;font-weight:400}
.grid-2{display:grid;grid-template-columns:repeat(auto-fit,minmax(430px,1fr));gap:14px}
table.kv{width:100%;border-collapse:collapse;font-size:13px}
table.kv td{padding:5px 8px;border-bottom:1px solid #1e2228;vertical-align:top}
table.kv td.k{color:var(--muted);width:130px;white-space:nowrap}
table.grid{width:100%;border-collapse:collapse;font-size:12.5px}
table.grid th{text-align:left;color:var(--muted);font-weight:500;border-bottom:1px solid var(--line);padding:6px 8px;white-space:nowrap}
table.grid td{padding:5px 8px;border-bottom:1px solid #1b1f25;vertical-align:top}
table.grid tbody tr:hover{background:#191d24}
.arrow-cell{color:var(--dim);text-align:center}
.warn-list{list-style:none;margin:0;padding:0;font-size:12.5px;color:#d8b46a}
.warn-list li{padding:3px 0;border-bottom:1px dotted #2b2a20}
.status-box h3 .muted{font-weight:400;font-size:11.5px}
.status-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:12px;margin-top:4px}
.status-card{background:var(--panel2);border:1px solid var(--line);border-radius:2px;padding:10px 12px;min-width:0}
.status-card-head{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:8px;font-weight:600;color:var(--gold2);font-size:13px}
.status-card table.kv td{padding:3px 6px;font-size:12.5px}
.status-card .path{word-break:break-all;color:#b9c4cf;font-family:Consolas,"Cascadia Mono","Courier New",monospace;font-size:11.5px}
.status-card .chips{margin-top:4px}
.status-note{color:var(--dim);font-size:11.5px;margin-top:6px;line-height:1.45}
.tag-ok{color:#7fc47f;border-color:#2f4a2f;background:#16201a}
.tag-missing{color:#d08a8a;border-color:#4a2a2a;background:#201616}
.items-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(320px,1fr));gap:12px;align-items:start}
.items-grid.compact{grid-template-columns:repeat(auto-fill,minmax(232px,1fr));gap:8px}
.slot-wrap{display:flex;flex-direction:column;gap:5px;min-width:0}
.slot-label{font-size:11px;color:var(--gold);letter-spacing:.9px}
.item-card{background:linear-gradient(180deg,#171a20,#121419);border:1px solid var(--line);border-left:3px solid #555;border-radius:2px;padding:10px 12px;break-inside:avoid;min-width:0}
.item-card.compact{padding:7px 9px}
.item-card.empty{min-height:76px;display:flex;align-items:center;justify-content:center;color:var(--dim);opacity:.6;border-left-color:#333;background:var(--panel)}
.item-head{margin-bottom:2px}
.item-name{font-weight:600;font-size:14px;line-height:1.35;word-break:break-word}
.item-type{font-size:13px;line-height:1.35;word-break:break-word}
.item-meta{display:flex;flex-wrap:wrap;gap:4px;margin:4px 0 5px}
.tag{display:inline-block;font-size:11px;color:var(--muted);border:1px solid var(--line);padding:0 6px;border-radius:9px;background:#14171c;white-space:nowrap}
.tag-up{color:#7fc47f;border-color:#2f4a2f}
.tag-corrupt{color:#e06a6a;border-color:#5a2a2a}
.tag-mutated{color:#b98ad6;border-color:#4a3a5a}
.tag-unid{color:#d8b46a;border-color:#4a4028}
.tag-stack{color:#9fb8cf}
.sockets-row{display:flex;align-items:center;gap:7px;margin:5px 0;flex-wrap:wrap}
.mini-label{font-size:10.5px;color:var(--dim);letter-spacing:.5px;white-space:nowrap}
.sockets{display:inline-flex;align-items:center;flex-wrap:wrap}
.socket-group{display:inline-flex;align-items:center}
.socket{display:inline-block;width:13px;height:13px;border-radius:50%;border:1px solid rgba(0,0,0,.65);box-shadow:inset 0 0 4px rgba(255,255,255,.35);margin:1px}
.socket-link{display:inline-block;width:9px;height:3px;background:#4a4a4a}
.socket-R{background:var(--sock-R)}.socket-G{background:var(--sock-G)}.socket-B{background:var(--sock-B)}.socket-W{background:var(--sock-W)}.socket-A{background:var(--sock-A)}.socket-D{background:var(--sock-D)}
.props{margin:4px 0}
.prop{font-size:12.5px;color:#cfd8e0;line-height:1.4}
.prop b{color:var(--text);font-weight:600}
.prop-name-only{color:var(--muted);font-size:11.5px}
.props-name{color:var(--muted)}
.reqs{display:flex;flex-wrap:wrap;gap:8px;margin:3px 0;font-size:11.5px;color:var(--dim)}
.req b{color:var(--muted);font-weight:500}
.gems{margin:6px 0 0;border-top:1px dotted #262b32;padding-top:5px}
.gem{font-size:12.5px;display:flex;flex-wrap:wrap;gap:6px;align-items:baseline;line-height:1.4}
.gem-support .gem-name{color:#8fb8d8}
.gem-name{color:#d6cfc0}
.gem-meta{color:var(--muted);font-size:11px;white-space:nowrap}
.mods{margin-top:6px;border-top:1px dotted #262b32;padding-top:5px}
.mod{font-size:12.5px;line-height:1.45;white-space:pre-wrap;word-break:break-word}
.mod-implicit{color:#8888ff}
.mod-enchant{color:#b98ad6}
.mod-explicit{color:#c9c5b8}
.mod-crafted{color:#b4b4ff}
.mod-fractured{color:#a29162}
.mod-desecrated{color:#c98a8a}
.mod-veiled{color:#a9a9c9}
.mod-utility{color:#8a8f98}
.rarity-normal{border-left-color:var(--rar-normal)}
.rarity-magic{border-left-color:var(--rar-magic)}
.rarity-rare{border-left-color:var(--rar-rare)}
.rarity-unique{border-left-color:var(--rar-unique)}
.rarity-gem{border-left-color:var(--rar-gem)}
.rarity-currency{border-left-color:var(--rar-currency)}
.rarity-divination{border-left-color:var(--rar-divination)}
.rarity-divinationcard{border-left-color:var(--rar-divination)}
.rarity-viscera{border-left-color:#9a7fb0}
.rarity-quest{border-left-color:var(--rar-quest)}
.rarity-relic{border-left-color:var(--rar-relic)}
.rarity-unknown{border-left-color:var(--rar-unknown)}
.rarity-text-normal{color:var(--rar-normal)}
.rarity-text-magic{color:var(--rar-magic)}
.rarity-text-rare{color:var(--rar-rare)}
.rarity-text-unique{color:var(--rar-unique)}
.rarity-text-gem{color:var(--rar-gem)}
.rarity-text-currency{color:var(--rar-currency)}
.rarity-text-divination{color:var(--rar-divination)}
.rarity-text-divinationcard{color:var(--rar-divination)}
.rarity-text-viscera{color:#b992c9}
.rarity-text-quest{color:var(--rar-quest)}
.rarity-text-relic{color:var(--rar-relic)}
.rarity-text-unknown{color:var(--rar-unknown)}
.stash-toolbar{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-bottom:12px}
.stash-toolbar input{background:var(--panel);border:1px solid var(--line);border-radius:2px;color:var(--text);padding:8px 11px;font-size:13px;font-family:inherit;min-width:230px;outline:none}
.stash-toolbar input:focus{border-color:var(--gold)}
.btn{background:#1c2027;border:1px solid var(--line);border-radius:2px;color:var(--text);padding:8px 13px;font-size:13px;font-family:inherit;cursor:pointer}
.btn:hover{border-color:var(--gold);color:var(--gold2)}
.counter{font-size:12px;color:var(--muted);white-space:nowrap}
.counter b{color:var(--gold2);font-weight:600}
.tab-chips{display:grid;grid-template-columns:repeat(auto-fill,minmax(196px,1fr));gap:7px;margin-bottom:18px}
.tab-chip{display:flex;align-items:center;gap:8px;background:var(--panel);border:1px solid var(--line);border-left:3px solid #555;border-radius:2px;padding:7px 9px;cursor:pointer;text-align:left;color:var(--text);font-family:inherit;min-width:0}
.tab-chip:hover{border-color:var(--gold);background:#1b1f26}
.tab-chip.is-dim{opacity:.42}
.tab-chip.active{border-color:var(--gold);background:#242019;box-shadow:inset 0 0 0 1px var(--gold)}
.tab-chip-main{min-width:0;flex:1}
.tab-chip-name{display:block;font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tab-chip-meta{display:block;font-size:11px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tab-chip-count{font-size:11.5px;color:var(--gold2);white-space:nowrap}
.stash-group{margin-bottom:22px;break-inside:avoid}
.stash-head{display:flex;align-items:baseline;gap:10px;flex-wrap:wrap;border-bottom:1px solid var(--line);padding-bottom:7px;margin-bottom:10px}
.stash-head h3{margin:0;font-size:15px;font-weight:600;color:var(--gold2)}
.stash-type{color:var(--muted);font-size:12px}
.stash-badges{display:flex;flex-wrap:wrap;gap:5px;font-size:11px;color:var(--muted);align-items:center}
.tab-colour{display:inline-block;width:8px;height:18px;border-radius:1px;background:#555;flex:0 0 8px}
.stash-empty{color:var(--dim);font-size:12.5px;padding:8px 10px;border:1px dashed #242932;border-radius:2px}
.is-hidden{display:none !important}
.hidden-item{display:none !important}
.passives-box{display:flex;align-items:baseline;gap:14px}
.big-number{font-size:46px;font-weight:600;line-height:1.05;color:var(--gold2)}
.hash-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(82px,1fr));gap:5px;margin-top:4px}
.hash{background:var(--panel2);border:1px solid var(--line);border-radius:2px;padding:3px 6px;font-size:12px;text-align:center;color:#cfd8e0;font-family:Consolas,"Cascadia Mono","Courier New",monospace}
.event{display:inline-block;font-size:11px;padding:0 7px;border-radius:9px;border:1px solid #444;color:var(--muted)}
.event-appeared{color:#7fc47f;border-color:#2f4a2f;background:#16201a}
.event-disappeared{color:#d08a8a;border-color:#4a2a2a;background:#201616}
.event-moved{color:#8fb8d8;border-color:#2a3a4a;background:#141b22}
details.raw-block{background:var(--panel);border:1px solid var(--line);border-radius:2px;margin-bottom:12px}
details.raw-block>summary{cursor:pointer;padding:10px 14px;color:var(--gold);font-weight:600;font-size:13.5px}
details.raw-block[open]>summary{border-bottom:1px solid var(--line)}
.raw-body{padding:12px 14px;overflow:auto}
pre.json{margin:0;max-height:540px;overflow:auto;background:#0c0e12;border:1px solid var(--line);padding:10px 12px;font-family:Consolas,"Cascadia Mono","Courier New",monospace;font-size:11.5px;line-height:1.5;color:#b9c4cf;white-space:pre;border-radius:2px}
footer.foot{max-width:1720px;margin:8px auto 46px;padding:16px 22px;border-top:1px solid var(--line);color:var(--dim);font-size:12px}
@media (max-width:1100px){.search-wrap{flex:1 1 100%;margin-left:0}.wrap{padding:16px}.items-grid{grid-template-columns:repeat(auto-fill,minmax(280px,1fr))}}
@media print{
@page{margin:12mm}
body{background:#fff !important;color:#111 !important;font-size:11px}
.topbar,.tabs,.stash-toolbar,.tab-chips,footer.foot,.search-wrap{display:none !important}
.wrap{max-width:none;padding:0}
.panel{display:block !important;page-break-before:always}
#panel-overview{page-break-before:avoid}
.panel.active{display:block !important}
.item-card,.box,.stat,.stash-group,.status-card{background:#fff !important;border-color:#bbb !important;box-shadow:none !important;break-inside:avoid}
.item-name,.item-type,.mod,.prop,.stat-value,.section-head h2,.stash-head h3,.box h3,.big-number,.hash{color:#111 !important}
.muted,.tag,.stat-label,.section-sub,.item-meta,.note,.reqs,.gem-meta,.muted span{color:#444 !important}
.tag{border-color:#bbb !important}
.socket{box-shadow:none !important;border:1px solid #333 !important}
.socket-R{background:#c33 !important}.socket-G{background:#393 !important}.socket-B{background:#36c !important}.socket-W{background:#ddd !important}.socket-A,.socket-D{background:#666 !important}
.socket-link,.tab-colour{background:#666 !important}
.arrow-cell{color:#666 !important}
a{color:#111 !important;text-decoration:underline}
.grid-2{grid-template-columns:1fr 1fr}
.items-grid{grid-template-columns:repeat(3,1fr);gap:6px}
.items-grid.compact{grid-template-columns:repeat(4,1fr)}
details.raw-block>summary{color:#111 !important}
details.raw-block[open]>summary{border-color:#ccc !important}
pre.json{max-height:none;color:#111;background:#f5f5f5;border-color:#ccc}
.stash-empty{color:#555 !important;border-color:#ccc !important}
.is-hidden,.hidden-item{display:none !important}
}
'@
}

function Get-Poe1CnReportJs {
    <#
    .SYNOPSIS
        Inline client-side script: tab navigation, global item search (over the
        embedded normalized JSON), stash filters, print helpers. ES5 only, no
        external dependencies.
    #>
    [CmdletBinding()]
    param()
    return @'
(function () {
  'use strict';
  var doc = document;
  function byId(id) { return doc.getElementById(id); }
  function arr(list) { return Array.prototype.slice.call(list); }
  function parseJson(id, fallback) {
    try {
      var node = byId(id);
      if (!node) { return fallback; }
      var text = node.textContent;
      if (!text) { return fallback; }
      var value = JSON.parse(text);
      return value === null ? fallback : value;
    } catch (e) { return fallback; }
  }
  var UI = parseJson('p1c-ui', {});
  var L = UI.labels || {};
  var SLOT_LABELS = UI.slots || {};
  var ITEMS = parseJson('p1c-items', []);
  var searchIndex = null;

  var navButtons = arr(doc.querySelectorAll('.nav-tab'));
  var panels = arr(doc.querySelectorAll('.panel'));
  function activatePanel(panelId) {
    var i;
    for (i = 0; i < navButtons.length; i++) {
      navButtons[i].classList.toggle('active', navButtons[i].getAttribute('data-target') === panelId);
    }
    for (i = 0; i < panels.length; i++) {
      panels[i].classList.toggle('active', panels[i].id === panelId);
    }
    try {
      if (window.history && window.history.replaceState) {
        window.history.replaceState(null, '', '#' + panelId);
      }
    } catch (e) { }
  }
  function bindNav() {
    var i;
    for (i = 0; i < navButtons.length; i++) {
      (function (button) {
        button.addEventListener('click', function () {
          activatePanel(button.getAttribute('data-target'));
          window.scrollTo(0, 0);
        });
      })(navButtons[i]);
    }
    var initial = (window.location.hash || '').replace(/^#/, '');
    if (initial && initial.indexOf('panel-') === 0 && byId(initial)) { activatePanel(initial); }
  }

  function kindText(key) { return L[key] || ''; }
  function slotText(slot) { if (!slot) { return ''; } return SLOT_LABELS[slot] || slot; }
  function safeClass(value) {
    var out = String(value === null || value === undefined ? 'normal' : value).toLowerCase();
    return out.replace(/[^a-z0-9_-]/g, '');
  }
  function locationText(item) {
    var kind = item.locationKind;
    if (kind === 'equipment') {
      var slot = slotText(item.slot);
      return kindText('kindEquipment') + (slot ? ' / ' + slot : '');
    }
    if (kind === 'tree') { return kindText('kindTree'); }
    if (kind === 'stash') {
      var tabName = item.tabName;
      if (!tabName && item.tabIndex !== null && item.tabIndex !== undefined) { tabName = '(tab #' + item.tabIndex + ')'; }
      return kindText('kindStash') + (tabName ? ' / ' + tabName : '');
    }
    return kindText('kindInventory');
  }
  function pushStrings(target, value) {
    if (value === null || value === undefined) { return; }
    if (typeof value === 'string') { if (value) { target.push(value); } return; }
    if (Object.prototype.toString.call(value) === '[object Array]') {
      var i;
      for (i = 0; i < value.length; i++) { pushStrings(target, value[i]); }
      return;
    }
    target.push(String(value));
  }
  function haystack(item) {
    var parts = [];
    pushStrings(parts, item.name);
    pushStrings(parts, item.typeLine);
    pushStrings(parts, item.baseType);
    pushStrings(parts, item.tabName);
    pushStrings(parts, item.rarity);
    pushStrings(parts, item.modsText);
    pushStrings(parts, item.implicitMods);
    pushStrings(parts, item.enchantMods);
    pushStrings(parts, item.explicitMods);
    pushStrings(parts, item.craftedMods);
    pushStrings(parts, item.fracturedMods);
    pushStrings(parts, item.utilityMods);
    pushStrings(parts, item.veiledMods);
    pushStrings(parts, item.desecratedMods);
    if (item.gems) {
      var i;
      for (i = 0; i < item.gems.length; i++) {
        pushStrings(parts, item.gems[i].name);
        pushStrings(parts, item.gems[i].typeLine);
      }
    }
    if (item.properties) {
      var p;
      for (p = 0; p < item.properties.length; p++) {
        pushStrings(parts, item.properties[p].name);
        pushStrings(parts, item.properties[p].value);
      }
    }
    if (item.tabIndex !== null && item.tabIndex !== undefined) { parts.push('(tab #' + item.tabIndex + ')'); }
    return parts.join(' ').toLowerCase();
  }
  function buildIndex() {
    if (searchIndex) { return searchIndex; }
    searchIndex = [];
    var i;
    for (i = 0; i < ITEMS.length; i++) {
      if (ITEMS[i]) { searchIndex.push({ item: ITEMS[i], hay: haystack(ITEMS[i]) }); }
    }
    return searchIndex;
  }
  function clearNode(node) { while (node.firstChild) { node.removeChild(node.firstChild); } }
  function goToItem(item) {
    var globalResults = byId('globalResults');
    var globalInput = byId('globalSearch');
    if (globalResults) { globalResults.classList.remove('open'); }
    if (globalInput) { globalInput.value = ''; }
    var kind = item.locationKind;
    if (kind === 'stash') {
      var input = byId('stashItemSearch');
      if (input) { input.value = item.typeLine || item.baseType || item.name || ''; }
      applyStashFilters();
      activatePanel('panel-stash');
    } else if (kind === 'equipment') {
      activatePanel('panel-equipment');
    } else if (kind === 'tree') {
      activatePanel('panel-tree');
    } else {
      activatePanel('panel-inventory');
    }
  }
  function bindGlobalSearch() {
    var globalInput = byId('globalSearch');
    var globalResults = byId('globalResults');
    if (!globalInput || !globalResults) { return; }
    var timer = null;
    function render() {
      var query = (globalInput.value || '').toLowerCase().replace(/^\s+|\s+$/g, '');
      clearNode(globalResults);
      if (!query) { globalResults.classList.remove('open'); return; }
      var index = buildIndex();
      var total = 0;
      var matches = [];
      var i;
      for (i = 0; i < index.length; i++) {
        if (index[i].hay.indexOf(query) >= 0) {
          total++;
          if (matches.length < 30) { matches.push(index[i].item); }
        }
      }
      if (total === 0) {
        var empty = doc.createElement('div');
        empty.className = 'search-empty';
        empty.textContent = L.noMatch || 'no match';
        globalResults.appendChild(empty);
        globalResults.classList.add('open');
        return;
      }
      var head = doc.createElement('div');
      head.className = 'search-head';
      head.textContent = (L.found || 'found') + ' ' + total + ' ' + (L.resultsUnit || '');
      globalResults.appendChild(head);
      for (i = 0; i < matches.length; i++) {
        (function (item) {
          var row = doc.createElement('div');
          row.className = 'search-item';
          var nameSpan = doc.createElement('span');
          nameSpan.className = 'search-name rarity-text-' + safeClass(item.rarity);
          nameSpan.textContent = item.typeLine || item.baseType || item.name || '';
          var locSpan = doc.createElement('span');
          locSpan.className = 'search-loc';
          locSpan.textContent = locationText(item);
          row.appendChild(nameSpan);
          row.appendChild(locSpan);
          row.addEventListener('click', function () { goToItem(item); });
          globalResults.appendChild(row);
        })(matches[i]);
      }
      globalResults.classList.add('open');
    }
    globalInput.addEventListener('input', function () {
      if (timer) { clearTimeout(timer); }
      timer = setTimeout(render, 120);
    });
    globalInput.addEventListener('keydown', function (event) {
      if (event.key === 'Escape') { globalInput.value = ''; render(); }
    });
    doc.addEventListener('click', function (event) {
      if (!globalResults.classList.contains('open')) { return; }
      if (globalResults.contains(event.target) || event.target === globalInput) { return; }
      globalResults.classList.remove('open');
    });
  }

  var activeTab = null;
  function norm(value) { return String(value === null || value === undefined ? '' : value).toLowerCase().replace(/^\s+|\s+$/g, ''); }
  function applyStashFilters() {
    var groups = arr(doc.querySelectorAll('.stash-group'));
    var chips = arr(doc.querySelectorAll('.tab-chip'));
    var tabSearch = byId('stashTabSearch');
    var itemSearch = byId('stashItemSearch');
    var tabQuery = norm(tabSearch ? tabSearch.value : '');
    var itemQuery = norm(itemSearch ? itemSearch.value : '');
    var shownItems = 0;
    var shownGroups = 0;
    var g;
    for (g = 0; g < groups.length; g++) {
      var group = groups[g];
      var groupIndex = group.getAttribute('data-index');
      var groupName = norm(group.getAttribute('data-name'));
      var groupMeta = norm(group.getAttribute('data-meta'));
      var nameMatch = !tabQuery || groupName.indexOf(tabQuery) >= 0 || groupMeta.indexOf(tabQuery) >= 0;
      var items = arr(group.querySelectorAll('.stash-item'));
      var visible = 0;
      var i;
      for (i = 0; i < items.length; i++) {
        var itemMatch = !itemQuery || norm(items[i].getAttribute('data-search')).indexOf(itemQuery) >= 0;
        var showItem = itemMatch && nameMatch;
        items[i].classList.toggle('hidden-item', !showItem);
        if (showItem) { visible++; }
      }
      var tabOk = (activeTab === null || activeTab === groupIndex);
      var showGroup = tabOk && nameMatch && (itemQuery ? visible > 0 : true);
      group.classList.toggle('is-hidden', !showGroup);
      if (showGroup) { shownGroups++; shownItems += visible; }
    }
    for (g = 0; g < chips.length; g++) {
      var chip = chips[g];
      var chipIndex = chip.getAttribute('data-index');
      var chipName = norm(chip.getAttribute('data-name'));
      var chipMeta = norm(chip.getAttribute('data-meta'));
      var chipMatch = !tabQuery || chipName.indexOf(tabQuery) >= 0 || chipMeta.indexOf(tabQuery) >= 0;
      var chipTabOk = (activeTab === null || activeTab === chipIndex);
      chip.classList.toggle('is-dim', !(chipMatch && chipTabOk));
      chip.classList.toggle('active', activeTab !== null && activeTab === chipIndex);
    }
    var visibleItemsNode = byId('stashVisibleItems');
    var visibleTabsNode = byId('stashVisibleTabs');
    if (visibleItemsNode) { visibleItemsNode.textContent = String(shownItems); }
    if (visibleTabsNode) { visibleTabsNode.textContent = String(shownGroups); }
  }
  function bindStash() {
    var tabSearch = byId('stashTabSearch');
    var itemSearch = byId('stashItemSearch');
    var clearButton = byId('stashClear');
    if (tabSearch) { tabSearch.addEventListener('input', applyStashFilters); }
    if (itemSearch) { itemSearch.addEventListener('input', applyStashFilters); }
    if (clearButton) {
      clearButton.addEventListener('click', function () {
        if (tabSearch) { tabSearch.value = ''; }
        if (itemSearch) { itemSearch.value = ''; }
        activeTab = null;
        applyStashFilters();
      });
    }
    var chips = arr(doc.querySelectorAll('.tab-chip'));
    var c;
    for (c = 0; c < chips.length; c++) {
      (function (chip) {
        chip.addEventListener('click', function () {
          var index = chip.getAttribute('data-index');
          activeTab = (activeTab === index) ? null : index;
          applyStashFilters();
        });
      })(chips[c]);
    }
    applyStashFilters();
  }

  function bindPrint() {
    var detailsNodes = arr(doc.querySelectorAll('details'));
    var savedState = [];
    if (!window.addEventListener) { return; }
    window.addEventListener('beforeprint', function () {
      savedState = [];
      var i;
      for (i = 0; i < detailsNodes.length; i++) { savedState.push(detailsNodes[i].open); detailsNodes[i].open = true; }
    });
    window.addEventListener('afterprint', function () {
      var i;
      for (i = 0; i < detailsNodes.length; i++) { if (savedState.length > i) { detailsNodes[i].open = savedState[i]; } }
    });
  }

  bindNav();
  bindGlobalSearch();
  bindStash();
  bindPrint();
})();
'@
}

function New-Poe1CnReport {
    <#
    .SYNOPSIS
        Generate a single self-contained Chinese HTML report for one snapshot.
    .PARAMETER Root
        Pipeline root (holds data/history, reports/ default output and logs).
    .PARAMETER SnapshotDir
        Snapshot directory, snapshot id or "latest" (default: latest snapshot).
    .PARAMETER OutDir
        Output directory (default: <Root>/reports). A copy named latest.html is written too.
    .PARAMETER Open
        Open the generated report with the default browser.
    .EXAMPLE
        New-Poe1CnReport -Root E:\...\poe1_cn -SnapshotDir latest -OutDir E:\...\poe1_cn\reports
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$SnapshotDir = "",
        [string]$OutDir = "",
        [switch]$Open
    )
    $T = Get-Poe1CnReportLabelTable
    $snapDirPath = Resolve-Poe1CnReportSnapshotDir -Root $Root -SnapshotDir $SnapshotDir
    $itemsPath = Join-Path -Path $snapDirPath -ChildPath (Join-Path "normalized" "items.json")
    $summaryPath = Join-Path -Path $snapDirPath -ChildPath (Join-Path "normalized" "summary.json")
    $itemsDocument = Read-Poe1CnJson -Path $itemsPath
    $summaryDocument = Read-Poe1CnJson -Path $summaryPath
    if ($null -eq $itemsDocument -and $null -eq $summaryDocument) {
        throw ("NormalizedDataMissing: " + $snapDirPath)
    }
    $items = @()
    if ($null -ne $itemsDocument) {
        $rawItems = Get-Poe1CnProp -Object $itemsDocument -Path "items"
        if ($null -ne $rawItems) { $items = @($rawItems) }
    }
    $summary = $summaryDocument
    if ($null -eq $summary) { $summary = [pscustomobject]@{} }
    $indexDocument = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $Root -Relative "data/index.json")

    $rawDir = Join-Path -Path $snapDirPath -ChildPath "raw"
    $manifest = Read-Poe1CnJson -Path (Join-Path -Path $rawDir -ChildPath "manifest.json")
    $rawTabsDocument = Read-Poe1CnJson -Path (Join-Path -Path $rawDir -ChildPath "stash_tabs.json")
    $rawDirExists = [IO.Directory]::Exists($rawDir)
    $rawArchive = $null
    $rawZipPath = Join-Path -Path $snapDirPath -ChildPath "raw.zip"
    if ([IO.File]::Exists($rawZipPath)) {
        try {
            $rawZipInfo = New-Object System.IO.FileInfo($rawZipPath)
            $rawArchive = @{
                Name     = "raw.zip"
                Size     = $rawZipInfo.Length
                Modified = $rawZipInfo.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
            }
        } catch {
            $rawArchive = $null
        }
    }
    $rawNumTabs = 0
    $rawTabsMetadata = @()
    if ($null -ne $rawTabsDocument) {
        $numTabsValue = Get-Poe1CnProp -Object $rawTabsDocument -Path "numTabs"
        if ($null -ne $numTabsValue) { $rawNumTabs = [int]$numTabsValue }
        $tabsValue = Get-Poe1CnProp -Object $rawTabsDocument -Path "tabs"
        if ($null -ne $tabsValue) { $rawTabsMetadata = @($tabsValue) }
    }

    $snapshotId = [string](Get-Poe1CnProp -Object $summary -Path "snapshotId")
    if ($snapshotId.Length -eq 0 -and $null -ne $itemsDocument) { $snapshotId = [string](Get-Poe1CnProp -Object $itemsDocument -Path "snapshotId") }
    if ($snapshotId.Length -eq 0 -and $null -ne $manifest) { $snapshotId = [string](Get-Poe1CnProp -Object $manifest -Path "snapshotId") }
    if ($snapshotId.Length -eq 0) { $snapshotId = Split-Path -Path $snapDirPath -Leaf }

    $buckets = Get-Poe1CnReportKindBuckets -Items $items
    $equipmentItems = @($buckets["equipment"])
    $inventoryItems = @($buckets["inventory"])
    $stashItems = @($buckets["stash"])
    $treeItems = @($buckets["tree"])

    $tabEntries = New-Poe1CnReportTabEntries -Summary $summary -StashItems $stashItems -RawNumTabs $rawNumTabs -Manifest $manifest -RawTabsMetadata $rawTabsMetadata
    $stashMetaCount = 0
    $stashFileCount = 0
    foreach ($entry in $tabEntries) {
        if (-not $entry["missingMeta"]) { $stashMetaCount++ }
        if ($entry["hasRawFile"]) { $stashFileCount++ }
    }
    if ($stashFileCount -eq 0) { $stashFileCount = $stashMetaCount }

    $character = Get-Poe1CnProp -Object $summary -Path "character"
    $characterName = ""
    $characterLevel = 0
    $characterClass = ""
    $characterLeague = ""
    $characterExperience = $null
    if ($null -ne $character) {
        $characterName = [string](Get-Poe1CnProp -Object $character -Path "name")
        $characterLevel = Get-Poe1CnReportIntValue -Value (Get-Poe1CnProp -Object $character -Path "level") -Default 0
        $characterClass = [string](Get-Poe1CnProp -Object $character -Path "class")
        $characterLeague = [string](Get-Poe1CnProp -Object $character -Path "league")
        $characterExperience = Get-Poe1CnProp -Object $character -Path "experience"
    }
    if ($characterName.Length -eq 0 -and $null -ne $manifest) { $characterName = [string](Get-Poe1CnProp -Object $manifest -Path "characterName") }
    if ($characterLevel -le 0 -and $null -ne $manifest) {
        $manifestLevel = Get-Poe1CnProp -Object $manifest -Path "character.level"
        if ($null -ne $manifestLevel) { $characterLevel = [int]$manifestLevel }
    }
    if ($characterLeague.Length -eq 0 -and $null -ne $manifest) { $characterLeague = [string](Get-Poe1CnProp -Object $manifest -Path "league") }
    $accountName = [string](Get-Poe1CnProp -Object $summary -Path "accountName")
    if ($accountName.Length -eq 0 -and $null -ne $manifest) { $accountName = [string](Get-Poe1CnProp -Object $manifest -Path "accountName") }
    $gold = Get-Poe1CnProp -Object $summary -Path "inventory.gold"
    if ($null -eq $gold -and $null -ne $manifest) { $gold = Get-Poe1CnProp -Object $manifest -Path "inventory.gold" }

    $generatedAt = [string](Get-Poe1CnProp -Object $summary -Path "generatedAt")
    if ($generatedAt.Length -eq 0) { $generatedAt = Get-Poe1CnNowIso }

    # Phase-2 status is read through Get-Command guards inside this helper; when the
    # optional Translate/Warehouse modules are not loaded the report still renders.
    $statusData = Get-Poe1CnReportStatusData -Root $Root -IndexDocument $indexDocument -SnapshotId $snapshotId -GeneratedAt $generatedAt
    $rawStateText = $T.rawUnavailableNote
    if ($rawDirExists) { $rawStateText = $T.rawFiles }
    elseif ($null -ne $rawArchive) { $rawStateText = "raw.zip (" + $T.rawCompressed + ")" }

    $passives = Get-Poe1CnProp -Object $summary -Path "passives"
    $passiveNodeCount = 0
    if ($null -ne $passives) {
        $passiveNodeCount = Get-Poe1CnReportIntValue -Value (Get-Poe1CnProp -Object $passives -Path "nodeCount") -Default 0
        if ($passiveNodeCount -le 0) { $passiveNodeCount = (Get-Poe1CnReportArray -Object $passives -Path "hashes").Count }
    }

    $maxIlvl = 0
    $rarityCounts = @{}
    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        $ilvl = Get-Poe1CnProp -Object $item -Path "ilvl"
        if ($null -ne $ilvl -and (Get-Poe1CnReportIntValue -Value $ilvl -Default 0) -gt $maxIlvl) { $maxIlvl = [int]$ilvl }
        $rarity = ([string](Get-Poe1CnProp -Object $item -Path "rarity")).ToLowerInvariant()
        if ($rarity -notmatch "^[a-z0-9_-]+$") { $rarity = "unknown" }
        if ($rarityCounts.ContainsKey($rarity)) { $rarityCounts[$rarity] = [int]$rarityCounts[$rarity] + 1 } else { $rarityCounts[$rarity] = 1 }
    }

    $characterHistory = Get-Poe1CnReportHistoryLines -Root $Root -FileName "character.jsonl"
    $itemEvents = Get-Poe1CnReportHistoryLines -Root $Root -FileName "items.jsonl"
    [array]::Reverse($characterHistory)
    [array]::Reverse($itemEvents)

    $warnings = New-Object System.Collections.ArrayList
    foreach ($warning in (Get-Poe1CnReportArray -Object $summary -Path "warnings")) {
        if (([string]$warning).Length -gt 0) { [void]$warnings.Add([string]$warning) }
    }
    if ($null -ne $manifest) {
        foreach ($manifestWarning in (Get-Poe1CnReportArray -Object $manifest -Path "errors")) {
            if ($null -eq $manifestWarning) { continue }
            $stage = [string](Get-Poe1CnProp -Object $manifestWarning -Path "stage")
            $message = [string](Get-Poe1CnProp -Object $manifestWarning -Path "message")
            if ($message.Length -gt 0) { [void]$warnings.Add(($stage + ": " + $message).Trim()) }
        }
    }

    $stats = @{
        snapshotId       = $snapshotId
        generatedAt      = $generatedAt
        accountName      = $accountName
        gold             = $gold
        character        = @{
            name       = $characterName
            level      = $characterLevel
            className  = $characterClass
            league     = $characterLeague
            experience = $characterExperience
        }
        totalItems       = @($items).Count
        equipmentCount   = @($equipmentItems).Count
        inventoryCount   = @($inventoryItems).Count
        treeCount        = @($treeItems).Count
        stashItemCount   = @($stashItems).Count
        stashTabCount    = @($tabEntries).Count
        stashMetaCount   = $stashMetaCount
        stashFileCount   = $stashFileCount
        passiveNodeCount = $passiveNodeCount
        maxIlvl          = $maxIlvl
        rarityCounts     = $rarityCounts
        resist           = (Get-Poe1CnReportResistSummary -T $T -EquipmentItems $equipmentItems)
        warnings         = @($warnings.ToArray())
        historyEventCount = @($itemEvents).Count
        status           = $statusData
        rawArchiveDisplay = $rawStateText
    }

    $outDirPath = [string]$OutDir
    if ($outDirPath.Trim().Length -eq 0) { $outDirPath = Join-Poe1CnPath -Root $Root -Relative "reports" }
    if (-not [IO.Directory]::Exists($outDirPath)) { [void][IO.Directory]::CreateDirectory($outDirPath) }
    $outDirFull = [IO.Path]::GetFullPath($outDirPath)

    $rawFiles = New-Object System.Collections.ArrayList
    if ([IO.Directory]::Exists($rawDir)) {
        $fileList = @(Get-ChildItem -Path $rawDir -File -ErrorAction SilentlyContinue | Sort-Object Name)
        foreach ($file in $fileList) {
            $relative = "raw/" + $file.Name
            [void]$rawFiles.Add(@{
                relative = $relative
                size     = $file.Length
                modified = $file.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
                href     = (Get-Poe1CnReportRelativePath -FromDir $outDirFull -ToPath $file.FullName)
            })
        }
    }
    $normalizedFiles = New-Object System.Collections.ArrayList
    $normalizedDir = Join-Path -Path $snapDirPath -ChildPath "normalized"
    foreach ($normalizedName in @("items.json", "summary.json")) {
        $normalizedPath = Join-Path -Path $normalizedDir -ChildPath $normalizedName
        if (-not [IO.File]::Exists($normalizedPath)) { continue }
        $info = New-Object System.IO.FileInfo($normalizedPath)
        [void]$normalizedFiles.Add(@{
            relative = "normalized/" + $normalizedName
            size     = $info.Length
            href     = (Get-Poe1CnReportRelativePath -FromDir $outDirFull -ToPath $normalizedPath)
        })
    }

    $overviewHtml = New-Poe1CnReportOverviewPanel -T $T -Stats $stats
    $equipmentHtml = New-Poe1CnReportEquipmentPanel -T $T -EquipmentItems $equipmentItems
    $inventoryHtml = New-Poe1CnReportInventoryPanel -T $T -InventoryItems $inventoryItems
    $treeHtml = New-Poe1CnReportTreePanel -T $T -TreeItems $treeItems
    $stashHtml = New-Poe1CnReportStashPanel -T $T -TabEntries $tabEntries -TotalStashItems @($stashItems).Count
    $passivesHtml = New-Poe1CnReportPassivesPanel -T $T -Summary $summary
    $historyHtml = New-Poe1CnReportHistoryPanel -T $T -CharacterHistory @($characterHistory) -ItemEvents @($itemEvents)
    $rawHtml = New-Poe1CnReportRawPanel -T $T -Manifest $manifest -RawFiles @($rawFiles.ToArray()) -NormalizedFiles @($normalizedFiles.ToArray()) -SnapshotId $snapshotId -RawArchive $rawArchive -RawDirExists $rawDirExists

    $slotLabels = @{}
    foreach ($key in $T.Keys) {
        if ($key.StartsWith("slot") -and $key.Length -gt 4) { $slotLabels[$key.Substring(4)] = $T[$key] }
    }
    $rarityLabels = @{}
    foreach ($rarityKey in @("normal", "magic", "rare", "unique", "gem", "currency", "divination", "divinationcard", "quest", "relic", "viscera")) {
        $mappedKey = "rar" + $rarityKey.Substring(0, 1).ToUpperInvariant() + $rarityKey.Substring(1)
        if ($T.ContainsKey($mappedKey)) { $rarityLabels[$rarityKey] = $T[$mappedKey] }
    }
    $rarityLabels["unknown"] = $T.unknown
    $uiPayload = [pscustomobject]@{
        labels   = $T
        slots    = $slotLabels
        rarities = $rarityLabels
    }

    $classLabel = Get-Poe1CnReportClassLabel -T $T -ClassName $characterClass
    $titleText = $T.title
    if ($characterName.Length -gt 0) { $titleText = $titleText + " - " + $characterName }
    $css = Get-Poe1CnReportCss
    $js = Get-Poe1CnReportJs
    $itemsJson = ConvertTo-Poe1CnJsonForHtml -Data $items -Compress
    $summaryJson = ConvertTo-Poe1CnJsonForHtml -Data $summary -Compress
    $uiJson = ConvertTo-Poe1CnJsonForHtml -Data $uiPayload -Compress

    $html = New-Object System.Text.StringBuilder
    [void]$html.AppendLine("<!DOCTYPE html>")
    [void]$html.AppendLine('<html lang="zh-CN">')
    [void]$html.AppendLine('<head>')
    [void]$html.AppendLine('<meta charset="utf-8">')
    [void]$html.AppendLine('<meta name="viewport" content="width=device-width, initial-scale=1">')
    [void]$html.AppendLine('<meta name="color-scheme" content="dark">')
    [void]$html.AppendLine('<meta name="generator" content="poe1cn-report">')
    [void]$html.AppendLine('<title>' + (ConvertTo-Poe1CnHtmlEncoded -Text $titleText) + '</title>')
    [void]$html.AppendLine('<style>')
    [void]$html.AppendLine($css)
    [void]$html.AppendLine('</style>')
    [void]$html.AppendLine('</head>')
    [void]$html.AppendLine('<body>')

    # Top bar
    [void]$html.AppendLine('<header class="topbar"><div class="topbar-inner">')
    [void]$html.AppendLine('<div class="brand"><div class="brand-mark">PoE</div><div>')
    [void]$html.AppendLine('<h1>' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.title) + '</h1>')
    [void]$html.Append('<div class="meta">')
    [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.character) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $characterName) + '</b></span>')
    [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.level) + ' <b>' + (Format-Poe1CnReportNumber -Value $characterLevel) + '</b></span>')
    if ($characterClass.Length -gt 0) {
        [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.className) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $classLabel) + '</b></span>')
    }
    if ($characterLeague.Length -gt 0) {
        [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.league) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $characterLeague) + '</b></span>')
    }
    [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $snapshotId) + '</b></span>')
    [void]$html.Append('<span class="meta-chip">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.genAt) + ' <b>' + (ConvertTo-Poe1CnHtmlEncoded -Text $generatedAt) + '</b></span>')
    [void]$html.AppendLine('</div></div></div>')
    [void]$html.AppendLine('<div class="search-wrap"><input type="search" id="globalSearch" placeholder="' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.globalSearchHint) + '" autocomplete="off" spellcheck="false" /><div class="search-results" id="globalResults"></div></div>')
    [void]$html.AppendLine('</div></header>')

    # Navigation
    [void]$html.AppendLine('<nav class="tabs"><div class="tabs-inner">')
    $navItems = @(
        @("panel-overview", $T.overview, ""),
        @("panel-equipment", $T.equipment, (Format-Poe1CnReportNumber -Value @($equipmentItems).Count)),
        @("panel-inventory", $T.inventory, (Format-Poe1CnReportNumber -Value @($inventoryItems).Count)),
        @("panel-tree", $T.treeJewels, (Format-Poe1CnReportNumber -Value @($treeItems).Count)),
        @("panel-stash", $T.stash, (Format-Poe1CnReportNumber -Value @($stashItems).Count)),
        @("panel-passives", $T.passives, (Format-Poe1CnReportNumber -Value $passiveNodeCount)),
        @("panel-history", $T.history, (Format-Poe1CnReportNumber -Value @($itemEvents).Count)),
        @("panel-raw", $T.rawdata, (Format-Poe1CnReportNumber -Value @($rawFiles.ToArray()).Count))
    )
    $isFirst = $true
    foreach ($navItem in $navItems) {
        $activeClass = ""
        if ($isFirst) { $activeClass = " active"; $isFirst = $false }
        [void]$html.Append('<button type="button" class="nav-tab' + $activeClass + '" data-target="' + $navItem[0] + '">' + (ConvertTo-Poe1CnHtmlEncoded -Text ([string]$navItem[1])))
        if (([string]$navItem[2]).Length -gt 0) {
            [void]$html.Append('<span class="badge">' + [string]$navItem[2] + '</span>')
        }
        [void]$html.Append('</button>')
    }
    [void]$html.AppendLine('</div></nav>')

    # Panels
    [void]$html.AppendLine('<main class="wrap">')
    [void]$html.AppendLine($overviewHtml)
    [void]$html.AppendLine($equipmentHtml)
    [void]$html.AppendLine($inventoryHtml)
    [void]$html.AppendLine($treeHtml)
    [void]$html.AppendLine($stashHtml)
    [void]$html.AppendLine($passivesHtml)
    [void]$html.AppendLine($historyHtml)
    [void]$html.AppendLine($rawHtml)
    [void]$html.AppendLine('</main>')

    [void]$html.AppendLine('<footer class="foot">' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.footer) + ' / ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.snapshot) + ': ' + (ConvertTo-Poe1CnHtmlEncoded -Text $snapshotId) + ' / ' + (ConvertTo-Poe1CnHtmlEncoded -Text $T.genAt) + ': ' + (ConvertTo-Poe1CnHtmlEncoded -Text $generatedAt) + '</footer>')
    [void]$html.AppendLine('<script type="application/json" id="p1c-items">' + $itemsJson + '</script>')
    [void]$html.AppendLine('<script type="application/json" id="p1c-summary">' + $summaryJson + '</script>')
    [void]$html.AppendLine('<script type="application/json" id="p1c-ui">' + $uiJson + '</script>')
    [void]$html.AppendLine('<script>')
    [void]$html.AppendLine($js)
    [void]$html.AppendLine('</script>')
    [void]$html.AppendLine('</body>')
    [void]$html.AppendLine('</html>')

    $fileName = "report-" + $snapshotId + ".html"
    $reportPath = Join-Path -Path $outDirFull -ChildPath $fileName
    $htmlText = $html.ToString()
    [IO.File]::WriteAllText($reportPath, $htmlText, (New-Object System.Text.UTF8Encoding($false)))
    $latestPath = Join-Path -Path $outDirFull -ChildPath "latest.html"
    if (-not ($reportPath -ieq $latestPath)) {
        [IO.File]::Copy($reportPath, $latestPath, $true)
    }
    $reportInfo = New-Object System.IO.FileInfo($reportPath)
    Write-Poe1CnLog -Root $Root -Message ("report: " + $reportPath + " (" + $reportInfo.Length + " bytes)")
    if ($Open) {
        try {
            Start-Process -FilePath $reportPath | Out-Null
        } catch {
            Write-Poe1CnLog -Root $Root -Level Warn -Message ("report open failed: " + $_.Exception.Message)
        }
    }
    return [pscustomobject]@{
        Path       = $reportPath
        Bytes      = $reportInfo.Length
        SnapshotId = $snapshotId
    }
}
