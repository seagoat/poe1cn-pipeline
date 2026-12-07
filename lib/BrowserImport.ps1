# PoE1 CN data pipeline - browser bookmarklet export + bundle import (CONTRACT 19).
# Owner: ux-dev. ASCII only (must stay PS 5.1 safe; no pwsh 7 syntax).
# Dot-source lib/Util.ps1 and lib/Store.ps1 before this file.
#
# Public functions:
#   New-Poe1CnBookmarkletPage -Root [-OutPath] -> @{ Path }
#       Write the Chinese instruction page with a draggable javascript: bookmarklet
#       (default tools/bookmarklet/<localised name>.html).
#   Import-Poe1CnBrowserExport -Root -Path <bundle.json> [-SnapshotId <id>] [-Force]
#       Restore a browser export bundle into a standard snapshot
#       (raw + normalized + history + index, same shape as a fetch snapshot)
#       and return the normalized summary object.
#   New-Poe1CnBrowserExportBundle -Root -SnapshotDir [-OutPath]
#       Helper: rebuild a browser-export style bundle from an existing snapshot
#       (used by tests/ux; also handy to move a snapshot between machines).
#
# Bundle schema (CONTRACT 19, strict):
#   { "schema": "poe1cn-browser-export", "capturedAt": "...", "accountName": "...",
#     "character": "...", "league": "...", "realm": "pc", "baseUrl": "...",
#     "responses": { "characters": ..., "items": ..., "passives": ...,
#                    "stash_tabs": ..., "stash_tab_0": ..., "stash_tab_1": ... } }
#
# The bookmarklet runs on an already logged-in https://poe.game.qq.com tab:
#   GET  /api/profile and /character-window/get-characters
#   -> character picker
#   POST /character-window/get-items        (form: accountName/character/realm=pc)
#   POST /character-window/get-passive-skills
#   POST /character-window/get-stash-items  (form: accountName/league/tabIndex/tabs=1)
#   -> numTabs, then every page with a 800 ms pause, at most 30 pages
#   -> Blob + a[download] bundle file.
# All UI strings of the generated page / bookmarklet are UTF-8 base64 constants
# in this file so the PowerShell source itself stays pure ASCII.

$ErrorActionPreference = "Stop"

# Chinese UI labels, UTF-8 base64 (generated offline from a label table).
$script:Poe1CnBrowserLabels = @{
    pageTitle = "5rWB5pS+MeWbveacjeaVsOaNruW3peWFtyDCtyDmtY/op4jlmajlr7zlh7rkuabnrb4="
    pageHeading = "5rWP6KeI5Zmo5a+85Ye65Lmm562+77yI5peg6ZyAIENvb2tpZSDnmoTlhZzlupXmlrnmoYjvvIk="
    pageIntro = "5b2TIHNlc3Npb24udHh0IOmHjOeahCBQT0VTRVNTSUQg5aSx5pWI5oiW5rKh5pyJ6YWN572u5pe277yM5Y+v5Lul5Zyo5bey55m75b2V55qE5rWP6KeI5Zmo6YeM55So6L+Z5Liq5Lmm562+5a+85Ye65pWw5o2u77yM5YaN5Zue5Yiw5bel5YW356qX5Y+j5a+85YWl5oiQ5qCH5YeG5b+r54Wn44CC"
    stepsTitle = "5L2/55So5q2l6aqk"
    step1 = "MS4g55SoIENocm9tZSAvIEVkZ2Ug5omT5byAIGh0dHBzOi8vcG9lLmdhbWUucXEuY29tIOW5tueZu+W9le+8iOS7u+aEj+mhtemdouWdh+WPr++8ieOAgg=="
    step2 = "Mi4g5oqK5LiL6Z2i6L+Z5Liq5oyJ6ZKu5ouW5Yiw5rWP6KeI5Zmo5Lmm562+5qCP77yI5Lmf5Y+v5Lul5Y+z6ZSu6ZO+5o6l77yM6YCJ5oup4oCc5re75Yqg5Yiw5Lmm562+4oCd77yJ44CC"
    step3 = "My4g5Zyo6K+l5Zu95pyN5a6Y572R6aG16Z2i5LiK54K55Ye75Yia5L+d5a2Y55qE5Lmm562+77yM5Zyo5by55Ye655qE56qX5Y+j6YeM6YCJ5oup6KaB5a+85Ye655qE6KeS6Imy44CC"
    step4 = "NC4g562J5b6F6L+b5bqm5a6M5oiQ77ya5Lya5L6d5qyh5oqT5Y+W6KeS6Imy6KOF5aSH44CB6IOM5YyF44CB5aSp6LWL5ZKM5LuT5bqT5YWo6YOo6aG177yI5q+P6aG16Ze06ZqUIDAuOCDnp5LvvIzmnIDlpJogMzAg6aG177yJ44CC"
    step5 = "NS4g5a6M5oiQ5ZCO5rWP6KeI5Zmo5Lya6Ieq5Yqo5LiL6L29IHBvZTFjbi1icm93c2VyLWV4cG9ydC086KeS6ImyPi085pe26Ze0Pi5qc29uIOaWh+S7tuOAgg=="
    step6 = "Ni4g5Zue5Yiw44CM5rWB5pS+MeWbveacjeaVsOaNruW3peWFt+OAjeeql+WPo++8jOeCueOAjOWvvOWFpea1j+iniOWZqOWvvOWHuuaWh+S7tuOAje+8jOmAieaLqeWImuS4i+i9veeahCBKU09OIOaWh+S7tuOAgg=="
    dragTitle = "5ouW5oiR5Yiw5Lmm562+5qCP"
    dragLink = "5a+85Ye65rWB5pS+MeWbveacjeaVsOaNrg=="
    copyCode = "5aSN5Yi25Lmm562+5Luj56CB"
    copied = "5bey5aSN5Yi25Lmm562+5Luj56CB77yM5Y+v5Zyo5rWP6KeI5Zmo6YeM5paw5bu65Lmm562+5bm25oqK5Luj56CB57KY6LS05Yiw572R5Z2A5qCP"
    copyFailed = "5aSN5Yi25aSx6LSl77ya6K+35Y+z6ZSu5LiK6Z2i55qE6ZO+5o6l77yM6YCJ5oup4oCc5re75Yqg5Yiw5Lmm562+4oCd"
    capabilitiesTitle = "5a+85Ye65YaF5a65"
    capCharacters = "6KeS6Imy5YiX6KGo5LiO6LSm5Y+35ZCN"
    capItems = "5b2T5YmN6KeS6Imy55qE6KOF5aSH44CB6IOM5YyF44CB5aSp6LWL5LiO5pif5Zui54+g5a6d"
    capStash = "5LuT5bqT5YWo6YOo6aG177yI5q+P6aG16Ze06ZqUIDAuOCDnp5LvvIzmnIDlpJogMzAg6aG177yJ"
    capNoCookie = "5Y+q5L2/55So5b2T5YmN5rWP6KeI5Zmo55qE55m75b2V5oCB77yM5LiN6K+75Y+W44CB5LiN5a+85Ye65Lu75L2VIENvb2tpZQ=="
    requirementsTitle = "5L2/55So6KaB5rGC"
    reqLogin = "5rWP6KeI5Zmo5bey55m75b2VIHBvZS5nYW1lLnFxLmNvbe+8iOS4jeiDveaYr+aXoOeXleeql+WPo++8ieOAgg=="
    reqForeground = "5a+85Ye66L+H56iL5Lit6K+35L+d5oyB6aG16Z2i5Zyo5YmN5Y+w77yM5LiN6KaB5YWz6Zet5qCH562+6aG144CC"
    reqDuration = "5LuT5bqT6aG16L6D5aSa5pe25aSn57qm6ZyA6KaBIDEwfjMwIOenkuOAgg=="
    securityTitle = "5a6J5YWo5o+Q56S6"
    secData = "5a+85Ye655qEIEpTT04g5Y+q5YyF5ZCr5ri45oiP5pWw5o2u77yI6KeS6Imy44CB54mp5ZOB44CB5aSp6LWL44CB5LuT5bqT77yJ77yM5LiN5YyF5ZCr6LSm5Y+35a+G56CB5oiWIENvb2tpZeOAgg=="
    secShare = "6K+35Yu/5oqK5a+85Ye65paH5Lu25LiK5Lyg5Yiw5YWs5byA572R57uc44CC"
    notesTitle = "5bi46KeB6Zeu6aKY"
    noteDrag = "5aaC5p6c5peg5rOV5ouW5Yqo6ZO+5o6l77ya5Y+z6ZSu6ZO+5o6l77yM6YCJ5oup4oCc5re75Yqg5Yiw5Lmm562+4oCd77yM5oiW55So44CM5aSN5Yi25Lmm562+5Luj56CB44CN5omL5Yqo5paw5bu65Lmm562+44CC"
    note401 = "5o+Q56S6IDQwMSDmiJbmnKrnmbvlvZXvvJrlhYjlnKjlrpjnvZHph43mlrDnmbvlvZXvvIzlho3ngrnkuabnrb7jgII="
    noteEmpty = "6KeS6Imy5YiX6KGo5Li656m677ya56Gu6K6k55m75b2V55qE5piv5q2j56Gu6LSm5Y+377yM5oiW5Yi35paw6aG16Z2i5ZCO6YeN6K+V44CC"
    formatTitle = "5a+85Ye65paH5Lu25qC85byP77yI5LiO5a+85YWl5Yqf6IO95Lil5qC85a+55bqU77yJ"
    formatNote = "c2NoZW1hIOWbuuWumuS4uiBwb2UxY24tYnJvd3Nlci1leHBvcnTvvJtyZXNwb25zZXMg5YaF55qE5a2X5q615LiO5Zu95pyN5o6l5Y+j5ZON5bqU5LiA6Ie077yM5a+85YWl5ZCO5LiO5oqT5Y+W5b6X5Yiw55qE5b+r54Wn5ZCM5p6E44CC"
    importTitle = "5a+85YWl5Yiw5bel5YW3"
    importLine1 = "5pa55byP5LiA77ya5omT5byA44CM5rWB5pS+MeWbveacjeaVsOaNruW3peWFt+OAjeKGkiDngrnjgIzlr7zlhaXmtY/op4jlmajlr7zlh7rmlofku7bjgI3ihpIg6YCJ5oup5Yia5LiL6L2955qEIEpTT07jgII="
    importLine2 = "5pa55byP5LqM77ya5ZG95Luk6KGM5omn6KGMIFBvRTFDTi5iYXQgaW1wb3J0IC1QYXRoICI85a+85Ye655qEIEpTT04g5paH5Lu2PiLjgII="
    generatedAt = "6aG16Z2i55Sf5oiQ5pe26Ze0"
    footer = "5rWB5pS+MeWbveacjeaVsOaNruW3peWFtyDCtyDmtY/op4jlmajlr7zlh7rkuabnrb4="
    fileName = "5a+85Ye65Zu95pyN5pWw5o2uLmh0bWw="
    bundleExample = "eyJzY2hlbWEiOiJwb2UxY24tYnJvd3Nlci1leHBvcnQiLCJjYXB0dXJlZEF0IjoiMjAyNi0xMi0wMlQxMjozMDowMCswODowMCIsImFjY291bnROYW1lIjoi5biD6JCK5oGpIzUwMTIiLCJjaGFyYWN0ZXIiOiLlj4Hnv7zkuJ3nk5wiLCJsZWFndWUiOiJTMzHotZvlraMiLCJyZWFsbSI6InBjIiwicmVzcG9uc2VzIjp7ImNoYXJhY3RlcnMiOlsuLi5dLCJpdGVtcyI6ey4uLn0sInBhc3NpdmVzIjp7Li4ufSwic3Rhc2hfdGFicyI6ey4uLn0sInN0YXNoX3RhYl8wIjp7Li4ufSwic3Rhc2hfdGFiXzEiOnsuLi59fX0="
    jsLoading = "5q2j5Zyo6I635Y+W6KeS6Imy5YiX6KGoLi4u"
    jsNoCharacters = "5pyq5om+5Yiw6KeS6Imy77yM6K+356Gu6K6k5bey55m75b2V5Zu95pyN5a6Y572RIHBvZS5nYW1lLnFxLmNvbQ=="
    jsNotLoggedIn = "55m75b2V5oCB5bey5aSx5pWI5oiW5pyq55m75b2V77ya6K+35YWI5ZyoIHBvZS5nYW1lLnFxLmNvbSDnmbvlvZXlkI7lho3ngrnkuabnrb7jgII="
    jsPickTitle = "6K+36YCJ5oup6KaB5a+85Ye655qE6KeS6Imy"
    jsStartBtn = "5byA5aeL5a+85Ye6"
    jsCancelBtn = "5Y+W5raI"
    jsFetchingItems = "5q2j5Zyo6I635Y+W6KOF5aSH44CB6IOM5YyF5LiO5aSp6LWLLi4u"
    jsFetchingStash = "5q2j5Zyo5oqT5Y+W5LuT5bqT6aG1Li4u"
    jsStashPage = "5LuT5bqT6aG1"
    jsStashLimit = "5LuT5bqT6aG16LaF6L+HIDMwIOmhte+8jOWPquWvvOWHuuWJjSAzMCDpobU="
    jsDone = "5a+85Ye65a6M5oiQ77yM5bey5byA5aeL5LiL6L295paH5Lu277ya"
    jsDoneAlert = "5a+85Ye65a6M5oiQ77yM5paH5Lu25bey5byA5aeL5LiL6L29"
    jsFailed = "5a+85Ye65aSx6LSl77ya"
    jsLoginExpired = "55m75b2V5bey5aSx5pWI77yINDAx77yJ77yM6K+36YeN5paw55m75b2V5Zu95pyN5a6Y572R5ZCO5YaN6K+V"
    jsRequestFailed = "6K+35rGC5aSx6LSl"
    jsProfileFailed = "6I635Y+W6LSm5Y+35L+h5oGv5aSx6LSl77yM57un57ut5bCd6K+V5a+85Ye6"
    jsStashFailed = "5Lul5LiL5LuT5bqT6aG16I635Y+W5aSx6LSl77yM5bey6Lez6L+H77ya"
    jsPreparing = "5q2j5Zyo5pW055CG5pWw5o2uLi4u"
    jsNoTabs = "5LuT5bqT6aG15pWw6YeP5byC5bi477yM5Y+q5a+85Ye656ysIDAg6aG1"
}

$script:Poe1CnBrowserLabelCache = @{}

# Labels that the bookmarklet JavaScript needs at runtime (decoded with atob).
$script:Poe1CnBrowserJavascriptLabelKeys = @(
    "jsLoading", "jsNoCharacters", "jsNotLoggedIn", "jsPickTitle",
    "jsStartBtn", "jsCancelBtn", "jsFetchingItems", "jsFetchingStash",
    "jsStashPage", "jsStashLimit", "jsDone", "jsDoneAlert", "jsFailed",
    "jsLoginExpired", "jsRequestFailed", "jsProfileFailed", "jsStashFailed",
    "jsPreparing", "jsNoTabs"
)

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

function ConvertFrom-Poe1CnBrowserBase64Utf8 {
    <#
    .SYNOPSIS
        Decode a base64 string that holds UTF-8 text.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Text))
}

function Get-Poe1CnBrowserLabel {
    <#
    .SYNOPSIS
        Return one decoded UI label (empty string when the key is unknown).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Key)
    if (-not $script:Poe1CnBrowserLabels.ContainsKey($Key)) { return "" }
    if ($script:Poe1CnBrowserLabelCache.ContainsKey($Key)) { return $script:Poe1CnBrowserLabelCache[$Key] }
    $text = ConvertFrom-Poe1CnBrowserBase64Utf8 -Text $script:Poe1CnBrowserLabels[$Key]
    $script:Poe1CnBrowserLabelCache[$Key] = $text
    return $text
}

function ConvertTo-Poe1CnBrowserHtmlText {
    <#
    .SYNOPSIS
        Escape a string for use as HTML text content.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text = "")
    if ($null -eq $Text) { return "" }
    return $Text.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace('"', "&quot;")
}

function ConvertTo-Poe1CnBrowserHtmlAttribute {
    <#
    .SYNOPSIS
        Escape a string for use inside a double-quoted HTML attribute.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text = "")
    if ($null -eq $Text) { return "" }
    return $Text.Replace("&", "&amp;").Replace('"', "&quot;").Replace("<", "&lt;").Replace(">", "&gt;")
}

function New-Poe1CnBrowserMessageTable {
    <#
    .SYNOPSIS
        Build a token -> escaped-value table for the HTML page template.
    #>
    [CmdletBinding()]
    param()
    $table = @{}
    foreach ($key in $script:Poe1CnBrowserLabels.Keys) {
        $table[$key] = Get-Poe1CnBrowserLabel -Key $key
    }
    return $table
}

function Expand-Poe1CnBrowserTemplate {
    <#
    .SYNOPSIS
        Replace every {{TOKEN}} placeholder in a template string.
    .DESCRIPTION
        Values are inserted verbatim; callers pre-escape HTML when required.
        Unknown tokens are left untouched so problems are visible.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Template,
        [Parameter(Mandatory = $true)][hashtable]$Values
    )
    $result = $Template
    foreach ($key in $Values.Keys) {
        $result = $result.Replace("{{" + [string]$key + "}}", [string]$Values[$key])
    }
    return $result
}

function Get-Poe1CnBrowserOneLineScript {
    <#
    .SYNOPSIS
        Collapse a multi-line JavaScript template into one line (single spaces).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    $lines = @($Text -split "`r?`n")
    $parts = New-Object System.Collections.ArrayList
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        [void]$parts.Add($trimmed)
    }
    return (@($parts) -join " ")
}

# ---------------------------------------------------------------------------
# Bookmarklet JavaScript (ASCII only; UI strings are decoded from base64)
# ---------------------------------------------------------------------------

$script:Poe1CnBrowserBookmarkletTemplate = @'
(async function () {
function D(b64) {
try {
var bin = atob(b64);
var bytes = new Uint8Array(bin.length);
for (var i = 0; i < bin.length; i++) { bytes[i] = bin.charCodeAt(i); }
if (typeof TextDecoder !== "undefined") { return new TextDecoder("utf-8").decode(bytes); }
var esc = "";
for (var j = 0; j < bytes.length; j++) { esc += "%" + ("0" + bytes[j].toString(16)).slice(-2); }
return decodeURIComponent(esc);
} catch (e) { return b64; }
}
/*__LABELS__*/
var BASE = "https://poe.game.qq.com";
var STASH_DELAY_MS = 800;
var MAX_STASH_PAGES = 30;
function request(path, body) {
var options = { method: body ? "POST" : "GET", credentials: "same-origin", headers: { "X-Requested-With": "XMLHttpRequest" } };
if (body) { options.headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"; options.body = body; }
return fetch(BASE + path, options).then(function (response) {
if (!response.ok) {
if (response.status === 401) { throw new Error(L_jsLoginExpired); }
throw new Error(L_jsRequestFailed + " (" + response.status + ")");
}
var contentType = response.headers.get("content-type") || "";
if (contentType.indexOf("html") >= 0 && contentType.indexOf("json") < 0) { throw new Error(L_jsNotLoggedIn); }
return response.json();
}).then(function (data) {
if (data && data.error) { throw new Error(data.message || String(data.error)); }
return data;
});
}
function formBody(values) {
var params = new URLSearchParams();
for (var key in values) {
var value = values[key];
if (value !== undefined && value !== null && value !== "") { params.set(key, value); }
}
return params.toString();
}
function sleep(ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); }
function pad2(value) { return ("0" + value).slice(-2); }
function stamp() {
var now = new Date();
return String(now.getFullYear()) + pad2(now.getMonth() + 1) + pad2(now.getDate()) + "-" + pad2(now.getHours()) + pad2(now.getMinutes()) + pad2(now.getSeconds());
}
function safeName(text) { return String(text).replace(/[\\/:*?"<>|]/g, "_"); }
function charactersFrom(data) {
if (Array.isArray(data)) { return data; }
if (data && Array.isArray(data.characters)) { return data.characters; }
if (data && data.data && Array.isArray(data.data.characters)) { return data.data.characters; }
return [];
}
var characters = [];
try {
characters = charactersFrom(await request("/character-window/get-characters"));
} catch (errorCharacters) {
alert(L_jsFailed + " " + errorCharacters.message);
return;
}
if (!characters.length) { alert(L_jsNoCharacters); return; }
var accountName = "";
try {
var profile = await request("/api/profile");
if (profile) { accountName = profile.name || profile.accountName || profile.account_name || ""; }
} catch (errorProfile) { accountName = ""; }
var overlay = document.createElement("div");
overlay.style.cssText = "position:fixed;inset:0;background:rgba(0,0,0,0.78);z-index:2147483647;display:flex;align-items:center;justify-content:center;font-family:'Microsoft YaHei UI','Microsoft YaHei',sans-serif;";
var panel = document.createElement("div");
panel.style.cssText = "background:#1e2430;color:#e8eef7;border-radius:10px;padding:22px 24px;width:440px;max-width:92vw;box-shadow:0 18px 48px rgba(0,0,0,0.5);";
var title = document.createElement("div");
title.style.cssText = "font-size:17px;font-weight:600;margin-bottom:14px;";
title.textContent = L_jsPickTitle;
var select = document.createElement("select");
select.style.cssText = "width:100%;padding:9px 10px;font-size:14px;border-radius:6px;border:1px solid #3a4658;background:#151a23;color:#e8eef7;margin-bottom:12px;";
characters.forEach(function (character) {
var option = document.createElement("option");
option.value = character.name;
option.textContent = character.name + " (Lv." + (character.level || "?") + " " + (character.class || character.className || "") + " " + (character.league || "") + ")";
select.appendChild(option);
});
var status = document.createElement("div");
status.style.cssText = "font-size:12px;line-height:1.6;color:#93a4bb;min-height:18px;margin-bottom:14px;word-break:break-all;";
status.textContent = "";
var row = document.createElement("div");
row.style.cssText = "display:flex;gap:10px;justify-content:flex-end;";
var cancelButton = document.createElement("button");
cancelButton.textContent = L_jsCancelBtn;
cancelButton.style.cssText = "padding:8px 16px;border-radius:6px;border:1px solid #3a4658;background:#232b38;color:#c8d4e3;cursor:pointer;font-size:13px;";
var startButton = document.createElement("button");
startButton.textContent = L_jsStartBtn;
startButton.style.cssText = "padding:8px 16px;border-radius:6px;border:none;background:#3b82f6;color:#fff;cursor:pointer;font-size:13px;font-weight:600;";
row.appendChild(cancelButton);
row.appendChild(startButton);
panel.appendChild(title);
panel.appendChild(select);
panel.appendChild(status);
panel.appendChild(row);
overlay.appendChild(panel);
document.body.appendChild(overlay);
cancelButton.onclick = function () { overlay.remove(); };
startButton.onclick = async function () {
startButton.disabled = true;
cancelButton.disabled = true;
startButton.style.opacity = "0.55";
var character = select.value;
var selected = null;
characters.forEach(function (entry) { if (entry.name === character) { selected = entry; } });
var league = (selected && selected.league) ? selected.league : "";
var realm = "pc";
var responses = {};
try {
status.textContent = L_jsFetchingItems;
var body = formBody({ accountName: accountName, character: character, realm: realm });
var itemsResult = await request("/character-window/get-items", body);
var passivesResult = await request("/character-window/get-passive-skills", body);
responses.characters = characters;
responses.items = itemsResult;
responses.passives = passivesResult;
status.textContent = L_jsFetchingStash;
var stashFirst = await request("/character-window/get-stash-items", formBody({ accountName: accountName, league: league, tabIndex: 0, tabs: 1, realm: realm }));
responses.stash_tabs = stashFirst;
responses.stash_tab_0 = stashFirst;
var numTabs = 0;
var tabList = (stashFirst && Array.isArray(stashFirst.tabs)) ? stashFirst.tabs : [];
if (stashFirst && typeof stashFirst.numTabs === "number") { numTabs = stashFirst.numTabs; }
if (!numTabs || numTabs < 1) { numTabs = tabList.length; }
if (!numTabs || numTabs < 1) { numTabs = 1; status.textContent = L_jsNoTabs; }
if (numTabs > MAX_STASH_PAGES) { numTabs = MAX_STASH_PAGES; status.textContent = L_jsStashLimit; }
var failures = [];
for (var tabIndex = 1; tabIndex < numTabs; tabIndex++) {
status.textContent = L_jsFetchingStash + " " + L_jsStashPage + " " + (tabIndex + 1) + "/" + numTabs;
await sleep(STASH_DELAY_MS);
try {
responses["stash_tab_" + tabIndex] = await request("/character-window/get-stash-items", formBody({ accountName: accountName, league: league, tabIndex: tabIndex, tabs: 1, realm: realm }));
} catch (errorTab) { failures.push(tabIndex); }
}
status.textContent = L_jsPreparing;
var bundle = { schema: "poe1cn-browser-export", capturedAt: new Date().toISOString(), accountName: accountName, character: character, league: league, realm: realm, baseUrl: BASE, responses: responses };
var text = JSON.stringify(bundle);
var fileName = "poe1cn-browser-export-" + safeName(character) + "-" + stamp() + ".json";
var blob = new Blob([text], { type: "application/json;charset=utf-8" });
var url = URL.createObjectURL(blob);
var anchor = document.createElement("a");
anchor.href = url;
anchor.download = fileName;
anchor.style.display = "none";
document.body.appendChild(anchor);
anchor.click();
setTimeout(function () { URL.revokeObjectURL(url); if (anchor.parentNode) { anchor.parentNode.removeChild(anchor); } }, 6000);
status.textContent = L_jsDone + " " + fileName;
overlay.remove();
var doneText = L_jsDoneAlert + "\n" + fileName;
if (failures.length) { doneText += "\n" + L_jsStashFailed + " " + failures.join(", "); }
alert(doneText);
} catch (error) {
startButton.disabled = false;
cancelButton.disabled = false;
startButton.style.opacity = "1";
status.textContent = L_jsFailed + " " + error.message;
alert(L_jsFailed + "\n" + error.message);
}
};
})();
'@

# ---------------------------------------------------------------------------
# HTML instruction page template (ASCII only; {{TOKEN}} values are injected)
# ---------------------------------------------------------------------------

$script:Poe1CnBrowserPageTemplate = @'
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{pageTitle}}</title>
<style>
:root { color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; padding: 28px 18px 48px; background: #0f141c; color: #e8eef7;
  font-family: "Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI", sans-serif; line-height: 1.65; }
.wrap { max-width: 980px; margin: 0 auto; }
h1 { font-size: 24px; margin: 0 0 10px; }
h2 { font-size: 17px; margin: 0 0 10px; color: #cfe0ff; }
p { margin: 8px 0; }
.intro { color: #a9b8cc; }
.panel { background: #171e29; border: 1px solid #263244; border-radius: 10px; padding: 18px 20px; margin: 16px 0; }
.panel.warn { border-color: #4a3a1f; background: #1d1a12; }
.download { text-align: center; background: #131b26; }
.bookmarklet { display: inline-block; padding: 14px 26px; border-radius: 8px; background: #2563eb; color: #fff;
  font-size: 17px; font-weight: 600; text-decoration: none; cursor: grab; box-shadow: 0 6px 18px rgba(37, 99, 235, 0.35); }
.bookmarklet:hover { background: #1d4ed8; }
.row { margin-top: 14px; display: flex; gap: 10px; justify-content: center; align-items: center; flex-wrap: wrap; }
button { padding: 7px 16px; border-radius: 6px; border: 1px solid #33415a; background: #1e2736; color: #cfe0ff;
  cursor: pointer; font-size: 13px; }
button:hover { background: #253247; }
code, pre { font-family: Consolas, "Courier New", monospace; }
pre { background: #0b0f15; border: 1px solid #263244; border-radius: 8px; padding: 12px 14px;
  overflow-x: auto; font-size: 12px; line-height: 1.5; white-space: pre-wrap; word-break: break-all; }
ol.steps { margin: 0; padding-left: 22px; }
ol.steps li { margin: 7px 0; }
ul { margin: 0; padding-left: 22px; }
ul li { margin: 6px 0; }
.two-col { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }
.two-col .panel { margin: 0; }
footer { margin-top: 26px; color: #74849b; font-size: 12px; text-align: center; }
.muted { color: #8fa0b8; }
@media (max-width: 760px) { .two-col { grid-template-columns: 1fr; } }
</style>
</head>
<body>
<div class="wrap">
<header>
<h1>{{pageHeading}}</h1>
<p class="intro">{{pageIntro}}</p>
</header>

<section class="panel download">
<h2>{{dragTitle}}</h2>
<a id="bookmarklet-link" class="bookmarklet" href="{{HREF}}" title="{{dragTitle}}" draggable="true">{{dragLink}}</a>
<div class="row">
<button id="copy-code" type="button" data-ok-label="{{copied}}" data-fail-label="{{copyFailed}}">{{copyCode}}</button>
<span id="copy-status" class="muted"></span>
</div>
</section>

<section class="panel">
<h2>{{stepsTitle}}</h2>
<ol class="steps">
<li>{{step1}}</li>
<li>{{step2}}</li>
<li>{{step3}}</li>
<li>{{step4}}</li>
<li>{{step5}}</li>
<li>{{step6}}</li>
</ol>
</section>

<div class="two-col">
<section class="panel">
<h2>{{capabilitiesTitle}}</h2>
<ul>
<li>{{capCharacters}}</li>
<li>{{capItems}}</li>
<li>{{capStash}}</li>
<li>{{capNoCookie}}</li>
</ul>
</section>
<section class="panel">
<h2>{{requirementsTitle}}</h2>
<ul>
<li>{{reqLogin}}</li>
<li>{{reqForeground}}</li>
<li>{{reqDuration}}</li>
</ul>
</section>
</div>

<section class="panel warn">
<h2>{{securityTitle}}</h2>
<ul>
<li>{{secData}}</li>
<li>{{secShare}}</li>
</ul>
</section>

<section class="panel">
<h2>{{notesTitle}}</h2>
<ul>
<li>{{noteDrag}}</li>
<li>{{note401}}</li>
<li>{{noteEmpty}}</li>
</ul>
</section>

<section class="panel">
<h2>{{formatTitle}}</h2>
<p>{{formatNote}}</p>
<pre>{{bundleExample}}</pre>
</section>

<section class="panel">
<h2>{{importTitle}}</h2>
<ul>
<li>{{importLine1}}</li>
<li>{{importLine2}}</li>
</ul>
</section>

<footer>{{generatedAt}} {{generatedAtValue}} &nbsp;|&nbsp; {{footer}}</footer>
</div>
<script>
(function () {
var link = document.getElementById("bookmarklet-link");
var button = document.getElementById("copy-code");
var status = document.getElementById("copy-status");
var okText = button.getAttribute("data-ok-label") || "OK";
var failText = button.getAttribute("data-fail-label") || "FAIL";
function show(text) {
status.textContent = text;
setTimeout(function () { status.textContent = ""; }, 5000);
}
button.addEventListener("click", function () {
var code = link.getAttribute("href") || "";
var copied = false;
try {
if (navigator.clipboard && navigator.clipboard.writeText) {
navigator.clipboard.writeText(code);
copied = true;
}
} catch (error) { copied = false; }
if (!copied) {
try {
var area = document.createElement("textarea");
area.value = code;
area.style.position = "fixed";
area.style.opacity = "0";
document.body.appendChild(area);
area.select();
document.execCommand("copy");
document.body.removeChild(area);
copied = true;
} catch (error2) { copied = false; }
}
show(copied ? okText : failText);
});
})();
</script>
</body>
</html>
'@

# ---------------------------------------------------------------------------
# Bookmarklet page generation
# ---------------------------------------------------------------------------

function Get-Poe1CnBookmarkletJavaScript {
    <#
    .SYNOPSIS
        Return the bookmarklet JavaScript with base64-decoded labels injected.
    #>
    [CmdletBinding()]
    param()
    $labelScript = New-Object System.Text.StringBuilder
    foreach ($key in $script:Poe1CnBrowserJavascriptLabelKeys) {
        if (-not $script:Poe1CnBrowserLabels.ContainsKey($key)) { continue }
        [void]$labelScript.Append('var L_' + $key + '=D("' + $script:Poe1CnBrowserLabels[$key] + '");')
    }
    return $script:Poe1CnBrowserBookmarkletTemplate.Replace("/*__LABELS__*/", $labelScript.ToString())
}

function New-Poe1CnBookmarkletPage {
    <#
    .SYNOPSIS
        Generate the browser-export bookmarklet instruction page (CONTRACT 19).
    .PARAMETER Root
        Pipeline root (the directory that contains config.json / lib / tools).
    .PARAMETER OutPath
        Output HTML path. Relative paths resolve against Root. Defaults to
        tools/bookmarklet/<localised file name>.html.
    .OUTPUTS
        @{ Path }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$OutPath = ""
    )
    $rootFull = [IO.Path]::GetFullPath($Root)
    if (-not [IO.Directory]::Exists($rootFull)) { throw ("INVALID_ARGUMENT: root directory not found: " + $Root) }

    $targetPath = $OutPath
    if ([string]::IsNullOrEmpty($targetPath)) {
        $bookmarkletDir = Join-Poe1CnPath -Root $rootFull -Relative "tools/bookmarklet"
        $targetPath = Join-Path -Path $bookmarkletDir -ChildPath (Get-Poe1CnBrowserLabel -Key "fileName")
    } elseif (-not [IO.Path]::IsPathRooted($targetPath)) {
        $targetPath = Join-Poe1CnPath -Root $rootFull -Relative $targetPath
    }
    $targetPath = [IO.Path]::GetFullPath($targetPath)

    # Build the one-line javascript: URL, HTML-escaped for the href attribute.
    $javascript = Get-Poe1CnBookmarkletJavaScript
    $oneLine = Get-Poe1CnBrowserOneLineScript -Text $javascript
    if ($oneLine.Length -eq 0) { throw "BUNDLE_BUILD_FAILED: bookmarklet script is empty" }
    $href = "javascript:" + (ConvertTo-Poe1CnBrowserHtmlAttribute -Text $oneLine)

    $values = @{}
    foreach ($key in $script:Poe1CnBrowserLabels.Keys) {
        $values[$key] = ConvertTo-Poe1CnBrowserHtmlText -Text (Get-Poe1CnBrowserLabel -Key $key)
    }
    $values["HREF"] = $href
    $values["generatedAtValue"] = [IO.Path]::GetFileName($targetPath) + " | " + (Get-Poe1CnNowIso)
    $html = Expand-Poe1CnBrowserTemplate -Template $script:Poe1CnBrowserPageTemplate -Values $values

    $parent = [IO.Path]::GetDirectoryName($targetPath)
    if (-not [string]::IsNullOrEmpty($parent) -and -not [IO.Directory]::Exists($parent)) {
        [void][IO.Directory]::CreateDirectory($parent)
    }
    [IO.File]::WriteAllText($targetPath, $html, (New-Object System.Text.UTF8Encoding($false)))
    return @{ Path = $targetPath }
}

# ---------------------------------------------------------------------------
# Bundle import
# ---------------------------------------------------------------------------

function Update-Poe1CnBrowserResponseMap {
    <#
    .SYNOPSIS
        Convert a JSON object (PSObject or IDictionary) to an ordered name -> value map.
    #>
    [CmdletBinding()]
    param($Object)
    $map = [ordered]@{}
    if ($null -eq $Object) { return $map }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) {
            $map[[string]$key] = $Object[$key]
        }
        return $map
    }
    if ($Object -is [System.Array]) { return $map }
    foreach ($property in $Object.PSObject.Properties) {
        $map[[string]$property.Name] = $property.Value
    }
    return $map
}

function Import-Poe1CnBrowserExport {
    <#
    .SYNOPSIS
        Import a browser export bundle as a standard snapshot (CONTRACT 19).
    .DESCRIPTION
        Validates the bundle, writes the raw endpoint responses, normalises them,
        appends history/index entries and returns the normalized summary object
        (same shape a fetch snapshot produces). The manifest marks the snapshot
        with source = "browser-export" because no request metadata exists in a
        browser download.
    .PARAMETER Root
        Pipeline root directory.
    .PARAMETER Path
        Path to the poe1cn-browser-export-*.json file.
    .PARAMETER SnapshotId
        Optional snapshot id (letters, digits, dot, underscore, dash). Defaults
        to the current timestamp id.
    .PARAMETER Force
        Replace an existing snapshot directory with the same id.
    .OUTPUTS
        normalized summary object (schema/snapshotId/generatedAt/accountName/
        character/inventory/counts/equipment/stashTabs/passives/warnings).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowEmptyString()][string]$SnapshotId = "",
        [AllowEmptyString()][string]$PrimaryCharacter = "",
        [switch]$Force
    )
    $rootFull = [IO.Path]::GetFullPath($Root)
    if (-not [IO.Directory]::Exists($rootFull)) { throw ("INVALID_ARGUMENT: root directory not found: " + $Root) }
    if (-not [IO.File]::Exists($Path)) { throw ("BUNDLE_NOT_FOUND: " + $Path) }

    $bundleText = ""
    try {
        $bundleText = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    } catch {
        throw ("BUNDLE_READ_FAILED: " + $_.Exception.Message)
    }
    $bundle = $null
    try {
        $bundle = ConvertFrom-Poe1CnJsonText -Text $bundleText
    } catch {
        throw ("INVALID_BUNDLE: not valid JSON (" + $_.Exception.Message + ")")
    }
    if ($null -eq $bundle) { throw "INVALID_BUNDLE: the bundle file is empty" }

    $schema = [string](Get-Poe1CnProp -Object $bundle -Path "schema")
    if ($schema.Length -eq 0) { throw "INVALID_BUNDLE: missing schema (expected poe1cn-browser-export)" }
    if (-not [string]::Equals($schema, "poe1cn-browser-export", [StringComparison]::Ordinal)) {
        throw ("UNSUPPORTED_BUNDLE_SCHEMA: expected 'poe1cn-browser-export', got '" + $schema + "'")
    }
    $responses = Get-Poe1CnProp -Object $bundle -Path "responses"
    if ($null -eq $responses) { throw "INVALID_BUNDLE: missing responses object" }
    if ($responses -is [string]) { throw "INVALID_BUNDLE: responses must be an object" }

    $charactersValue = Get-Poe1CnProp -Object $responses -Path "characters"
    if ($null -eq $charactersValue) { throw "INVALID_BUNDLE: responses.characters missing" }
    if (@($charactersValue).Count -eq 0) { throw "INVALID_BUNDLE: responses.characters is empty" }
    $itemsValue = Get-Poe1CnProp -Object $responses -Path "items"
    if ($null -eq $itemsValue) { throw "INVALID_BUNDLE: responses.items missing" }
    if (-not (Test-Poe1CnProp -Object $itemsValue -Name "items")) {
        throw "INVALID_BUNDLE: responses.items.items array missing"
    }
    $passivesValue = Get-Poe1CnProp -Object $responses -Path "passives"
    if ($null -eq $passivesValue) { throw "INVALID_BUNDLE: responses.passives missing" }
    if (-not (Test-Poe1CnProp -Object $passivesValue -Name "hashes")) {
        throw "INVALID_BUNDLE: responses.passives.hashes array missing"
    }

    $accountName = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "accountName")
    $characterName = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "character")
    $league = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "league")
    $realm = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "realm")
    if ($realm.Length -eq 0) { $realm = "pc" }
    $baseUrl = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "baseUrl")
    if ($baseUrl.Length -eq 0) { $baseUrl = "https://poe.game.qq.com" }
    $capturedAt = ConvertTo-Poe1CnEmptyString -Value (Get-Poe1CnProp -Object $bundle -Path "capturedAt")
    if ($capturedAt.Length -eq 0) { $capturedAt = Get-Poe1CnNowIso }
    $bundleSha256 = ""
    try { $bundleSha256 = Get-Poe1CnSha256File -Path $Path } catch { $bundleSha256 = "" }

    $warnings = New-Object System.Collections.ArrayList

    # ---- stash responses (metadata page + per-tab pages) --------------------
    $responseMap = Update-Poe1CnBrowserResponseMap -Object $responses
    $stashTabsValue = $null
    if ($responseMap.Contains("stash_tabs")) { $stashTabsValue = $responseMap["stash_tabs"] }
    $tabPages = @{}
    foreach ($name in $responseMap.Keys) {
        if ($name -match '^stash_tab_([0-9]+)$') {
            $tabIndex = [int]$Matches[1]
            $tabPages[$tabIndex] = $responseMap[$name]
        }
    }
    if ($null -eq $stashTabsValue -and $tabPages.ContainsKey(0)) {
        $stashTabsValue = $tabPages[0]
        [void]$warnings.Add("responses.stash_tabs missing; using responses.stash_tab_0 as tab metadata")
    }
    if ($null -eq $stashTabsValue -and $tabPages.Count -eq 0) {
        [void]$warnings.Add("bundle has no stash responses; stash data will be empty")
    }

    # ---- create the snapshot and save raw responses ------------------------
    $snap = New-Poe1CnSnapshot -Root $rootFull -SnapshotId $SnapshotId -Force:$Force
    try {
        $rawNames = New-Object System.Collections.ArrayList
        $itemsToSave = [ordered]@{}
        $itemsToSave["characters"] = $charactersValue
        $itemsToSave["items"] = $itemsValue
        $itemsToSave["passives"] = $passivesValue
        if ($null -ne $stashTabsValue) { $itemsToSave["stash_tabs"] = $stashTabsValue }
        foreach ($name in $itemsToSave.Keys) {
            $content = ConvertTo-Poe1CnJsonText -Data $itemsToSave[$name]
            [void](Save-Poe1CnRaw -Root $rootFull -SnapshotDir $snap.Dir -Name $name -Content $content)
            [void]$rawNames.Add($name)
        }
        $sortedTabIndexes = @($tabPages.Keys | Sort-Object)
        foreach ($tabIndex in $sortedTabIndexes) {
            $content = ConvertTo-Poe1CnJsonText -Data $tabPages[$tabIndex]
            [void](Save-Poe1CnRaw -Root $rootFull -SnapshotDir $snap.Dir -Name ("stash_tab_" + [string]$tabIndex) -Content $content)
            [void]$rawNames.Add("stash_tab_" + [string]$tabIndex)
        }

        # ---- normalize / history / manifest / index ------------------------
        $summary = ConvertTo-Poe1CnNormalized -Root $rootFull -SnapshotDir $snap.Dir `
            -AccountName $accountName -CharacterName $characterName -League $league -Realm $realm
        $counts = [ordered]@{
            characters = 0; equipment = 0; inventory = 0; treeJewels = 0; stashTabs = 0
            stashTabMetadata = 0; stashTabFiles = 0; stashItems = 0; passiveNodes = 0
        }
        $summaryCounts = Get-Poe1CnProp -Object $summary -Path "counts"
        if ($null -ne $summaryCounts) {
            foreach ($key in @("characters", "equipment", "inventory", "treeJewels", "stashTabs", "stashTabMetadata", "stashTabFiles", "stashItems", "passiveNodes")) {
                $value = Get-Poe1CnProp -Object $summaryCounts -Path $key
                if ($null -ne $value) { $counts[$key] = [int]$value }
            }
        }
        $summaryWarnings = @(Get-Poe1CnProp -Object $summary -Path "warnings")
        foreach ($warningText in $summaryWarnings) {
            if ($null -ne $warningText) { [void]$warnings.Add([string]$warningText) }
        }
        [void](Add-Poe1CnHistory -Root $rootFull -SnapshotDir $snap.Dir)
        $finishedAt = Get-Poe1CnNowIso
        $manifest = [ordered]@{
            schema        = 2
            snapshotId    = $snap.Id
            startedAt     = $capturedAt
            finishedAt    = $finishedAt
            baseUrl       = $baseUrl
            accountName   = $accountName
            characterName = $characterName
            league        = $league
            realm         = $realm
            ok            = $true
            source        = "browser-export"
            requests      = @()
            counts        = $counts
            errors        = @()
            warnings      = @($warnings)
            bundle        = [ordered]@{
                fileName  = [IO.Path]::GetFileName($Path)
                sha256    = $bundleSha256
                capturedAt = $capturedAt
            }
        }
        [void](Write-Poe1CnManifest -Root $rootFull -SnapshotDir $snap.Dir -Manifest $manifest)
        $indexEntry = [ordered]@{
            snapshotId    = $snap.Id
            startedAt     = $capturedAt
            finishedAt    = $finishedAt
            ok            = $true
            characterName = $characterName
            accountName   = $accountName
            league        = $league
            counts        = $counts
            errors        = @()
        }
        [void](Add-Poe1CnIndexEntry -Root $rootFull -Entry $indexEntry -PrimaryCharacter $PrimaryCharacter)
        Write-Poe1CnLog -Root $rootFull -Message ("browser import done snapshot=" + $snap.Id +
            " equipment=" + [string]$counts["equipment"] + " stashItems=" + [string]$counts["stashItems"] +
            " tabs=" + [string]$counts["stashTabs"])
        return $summary
    } catch {
        $message = $_.Exception.Message
        Write-Poe1CnLog -Root $rootFull -Message ("browser import FAILED snapshot=" + $snap.Id + " error=" + $message) -Level Error
        throw
    }
}

function New-Poe1CnBrowserExportBundle {
    <#
    .SYNOPSIS
        Build a browser-export bundle from an existing snapshot directory.
    .DESCRIPTION
        Reads raw/{characters,items,passives,stash_tabs,stash_tab_N}.json of a
        snapshot and writes one poe1cn-browser-export JSON file. Raw response
        texts are embedded verbatim. Used by tests/ux to cover the import path
        and useful to transfer a snapshot as a single file.
    .PARAMETER SnapshotDir
        Snapshot directory path or id (including "latest").
    .PARAMETER OutPath
        Output path. Defaults to data/exports/poe1cn-browser-export-<snapshotId>.json.
    .OUTPUTS
        @{ Path; SnapshotId; AccountName; Character; League; TabCount; Responses }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SnapshotDir,
        [AllowEmptyString()][string]$OutPath = ""
    )
    $rootFull = [IO.Path]::GetFullPath($Root)
    if (-not [IO.Directory]::Exists($rootFull)) { throw ("INVALID_ARGUMENT: root directory not found: " + $Root) }
    $snapshotFull = [IO.Path]::GetFullPath($SnapshotDir)
    if (-not [IO.Directory]::Exists($snapshotFull)) {
        $snapshotFull = Get-Poe1CnSnapshotDir -Root $rootFull -SnapshotId $SnapshotDir
    }
    $rawDir = Join-Poe1CnPath -Root $snapshotFull -Relative "raw"
    if (-not [IO.Directory]::Exists($rawDir)) { throw ("SNAPSHOT_NOT_FOUND: raw directory missing in " + $snapshotFull) }
    $snapshotId = [IO.Path]::GetFileName($snapshotFull.TrimEnd("\", "/"))

    $manifest = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $rawDir -Relative "manifest.json")
    $summary = Read-Poe1CnJson -Path (Join-Poe1CnPath -Root $snapshotFull -Relative "normalized/summary.json")
    $accountName = ""
    $characterName = ""
    $league = ""
    $baseUrl = "https://poe.game.qq.com"
    $capturedAt = Get-Poe1CnNowIso
    if ($null -ne $manifest) {
        $value = Get-Poe1CnProp -Object $manifest -Path "accountName"
        if ($null -ne $value) { $accountName = [string]$value }
        $value = Get-Poe1CnProp -Object $manifest -Path "characterName"
        if ($null -ne $value) { $characterName = [string]$value }
        $value = Get-Poe1CnProp -Object $manifest -Path "league"
        if ($null -ne $value) { $league = [string]$value }
        $value = Get-Poe1CnProp -Object $manifest -Path "baseUrl"
        if ($null -ne $value -and ([string]$value).Length -gt 0) { $baseUrl = [string]$value }
        $value = Get-Poe1CnProp -Object $manifest -Path "finishedAt"
        if ($null -ne $value -and ([string]$value).Length -gt 0) { $capturedAt = [string]$value }
    }
    if ($null -ne $summary) {
        if ($accountName.Length -eq 0) {
            $value = Get-Poe1CnProp -Object $summary -Path "accountName"
            if ($null -ne $value) { $accountName = [string]$value }
        }
        if ($characterName.Length -eq 0) {
            $value = Get-Poe1CnProp -Object $summary -Path "character.name"
            if ($null -ne $value) { $characterName = [string]$value }
        }
        if ($league.Length -eq 0) {
            $value = Get-Poe1CnProp -Object $summary -Path "character.league"
            if ($null -ne $value) { $league = [string]$value }
        }
    }

    $responseParts = New-Object System.Collections.ArrayList
    $responseNames = New-Object System.Collections.ArrayList
    foreach ($name in @("characters", "items", "passives")) {
        $filePath = Join-Poe1CnPath -Root $rawDir -Relative ($name + ".json")
        if (-not [IO.File]::Exists($filePath)) { throw ("SNAPSHOT_NOT_FOUND: raw/" + $name + ".json missing in " + $snapshotFull) }
        $text = [IO.File]::ReadAllText($filePath, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Trim()
        if ($text.Length -eq 0) { throw ("SNAPSHOT_NOT_FOUND: raw/" + $name + ".json is empty in " + $snapshotFull) }
        [void]$responseParts.Add('"' + $name + '":' + $text)
        [void]$responseNames.Add($name)
    }

    $numTabs = 0
    $stashTabsPath = Join-Poe1CnPath -Root $rawDir -Relative "stash_tabs.json"
    if ([IO.File]::Exists($stashTabsPath)) {
        $text = [IO.File]::ReadAllText($stashTabsPath, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Trim()
        if ($text.Length -gt 0) {
            [void]$responseParts.Add('"stash_tabs":' + $text)
            [void]$responseNames.Add("stash_tabs")
            try {
                $stashObject = ConvertFrom-Poe1CnJsonText -Text $text
                $numTabsValue = ConvertTo-Poe1CnIntValue -Value (Get-Poe1CnProp -Object $stashObject -Path "numTabs")
                if ($null -ne $numTabsValue) { $numTabs = [int]$numTabsValue }
            } catch {
                $numTabs = 0
            }
        }
    }
    $pageFiles = @{}
    foreach ($file in @(Get-ChildItem -LiteralPath $rawDir -File -ErrorAction SilentlyContinue)) {
        if ($file.Name -match '^stash_tab_([0-9]+)\.json$') {
            $pageFiles[[int]$Matches[1]] = $file.FullName
        }
    }
    if ($numTabs -le 0) {
        $highest = -1
        foreach ($pageIndex in $pageFiles.Keys) {
            if ([int]$pageIndex -gt $highest) { $highest = [int]$pageIndex }
        }
        if ($highest -ge 0) { $numTabs = $highest + 1 }
    }
    for ($tabIndex = 0; $tabIndex -lt $numTabs; $tabIndex++) {
        if (-not $pageFiles.ContainsKey($tabIndex)) { continue }
        $text = [IO.File]::ReadAllText($pageFiles[$tabIndex], [Text.Encoding]::UTF8).TrimStart([char]0xFEFF).Trim()
        if ($text.Length -eq 0) { continue }
        $pageName = "stash_tab_" + [string]$tabIndex
        [void]$responseParts.Add('"' + $pageName + '":' + $text)
        [void]$responseNames.Add($pageName)
    }

    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('{')
    [void]$builder.Append('"schema":' + (ConvertTo-Poe1CnJsonText -Data "poe1cn-browser-export") + ',')
    [void]$builder.Append('"capturedAt":' + (ConvertTo-Poe1CnJsonText -Data $capturedAt) + ',')
    [void]$builder.Append('"accountName":' + (ConvertTo-Poe1CnJsonText -Data $accountName) + ',')
    [void]$builder.Append('"character":' + (ConvertTo-Poe1CnJsonText -Data $characterName) + ',')
    [void]$builder.Append('"league":' + (ConvertTo-Poe1CnJsonText -Data $league) + ',')
    [void]$builder.Append('"realm":"pc",')
    [void]$builder.Append('"baseUrl":' + (ConvertTo-Poe1CnJsonText -Data $baseUrl) + ',')
    [void]$builder.Append('"responses":{' + (@($responseParts) -join ',') + '}}')
    $bundleJson = $builder.ToString()
    try {
        [void](ConvertFrom-Poe1CnJsonText -Text $bundleJson)
    } catch {
        throw ("BUNDLE_BUILD_FAILED: generated bundle is not valid JSON (" + $_.Exception.Message + ")")
    }

    $targetPath = $OutPath
    if ([string]::IsNullOrEmpty($targetPath)) {
        $safeCharacter = $snapshotId
        $exportDir = Join-Poe1CnPath -Root $rootFull -Relative "data/exports"
        $targetPath = Join-Path -Path $exportDir -ChildPath ("poe1cn-browser-export-" + $safeCharacter + ".json")
    } elseif (-not [IO.Path]::IsPathRooted($targetPath)) {
        $targetPath = Join-Poe1CnPath -Root $rootFull -Relative $targetPath
    }
    $targetPath = [IO.Path]::GetFullPath($targetPath)
    $parent = [IO.Path]::GetDirectoryName($targetPath)
    if (-not [string]::IsNullOrEmpty($parent) -and -not [IO.Directory]::Exists($parent)) {
        [void][IO.Directory]::CreateDirectory($parent)
    }
    [IO.File]::WriteAllText($targetPath, $bundleJson, (New-Object System.Text.UTF8Encoding($false)))
    return @{
        Path        = $targetPath
        SnapshotId  = $snapshotId
        AccountName = $accountName
        Character   = $characterName
        League      = $league
        TabCount    = $numTabs
        Responses   = @($responseNames)
    }
}
