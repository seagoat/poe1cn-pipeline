            $warmJson4 = '{"itemKey":"warmup4","locationKind":"equipment","inventoryId":"BodyArmour","slot":"BodyArmour","x":0,"y":0,"name":"","typeLine":"","baseType":"","rarity":"rare","frameType":2,"ilvl":84,"corrupted":false,"identified":true,"mutated":false,"sockets":"W-W","links":2,"socketGroups":[{"group":0,"colours":["W","W"],"size":2}],"gems":[{"name":"g","typeLine":"g","support":true,"level":20,"quality":8,"socket":0,"colour":"I","modsText":["a"]}],"implicitMods":[],"enchantMods":[],"explicitMods":["+28 intelligence"],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[],"modsText":["+28 intelligence"],"properties":[{"name":"Quality","value":"+20%"}],"requirements":[{"name":"Level","value":"72"}],"stackSize":1,"flavourText":["a","b"],"rawPath":"raw/items.json","rawIndex":0}'
            $warmJson5 = '{"itemKey":"warmup5","locationKind":"stash","inventoryId":"Stash1","slot":null,"tabIndex":1,"tabName":"t","x":0,"y":0,"name":"","typeLine":"","baseType":"","rarity":"unique","frameType":3,"ilvl":84,"corrupted":false,"identified":true,"mutated":false,"sockets":"","links":0,"socketGroups":[],"gems":[],"implicitMods":[],"enchantMods":[],"explicitMods":["+28 intelligence"],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[],"modsText":[],"properties":[],"requirements":[],"stackSize":1,"flavourText":null,"rawPath":"raw/stash_tab_1.json","rawIndex":0}'
# PoE1 CN data pipeline - translation tables (contract v3 section 16).
# Owner: translate-dev. ASCII only (must stay PS 5.1 safe).
# Dot-source order: lib/Util.ps1 first, then this file.
#
# Public functions:
#   Sync-Poe1CnCatalog           -Root -Config [-Force] [-Offline]
#   Get-Poe1CnTranslateStatus    -Root [-Config]
#   Get-Poe1CnTranslationTable   -Root [-Config] [-Refresh]
#   ConvertTo-Poe1CnEnglishItem  -Item <normalized item> -Table [-Root]
#   Register-Poe1CnUnknown       -Root -Kind -Text [-ItemKey] [-Context]
#   Get-Poe1CnUnknownSummary     -Root
#
# Design notes:
# - Official CN trade catalog (items/stats/static) is cached under
#   data/translate/catalog with conditional GET support (If-Modified-Since).
#   data/probe/trade-catalog is accepted as an offline seed when the cache is
#   empty (used by the offline test suite and by fresh checkouts).
# - English stat templates are taken offline from the PoB 3_30 data file
#   Data\TradeSiteStats.lua (18k ids) and joined to the CN catalog by stat id.
#   If an intl stats JSON (same shape as the CN one) is dropped at
#   data/translate/catalog/intl-stats.json, it is preferred over the lua file.
# - Base/unique/gem CN->EN maps come from the PoeCharm zh-rCN CSVs; the whole
#   table is cached in data/translate/cache and revalidated by a fingerprint
#   (catalog file size/mtime, CSV file size/mtime, template source, rules
#   version). Nothing here fetches per item: Sync only does the 3 public GETs.
# - Chinese literals never appear in this file: label/rule data is stored as
#   UTF-8 base64 literals and decoded at load time (see the B64 block below).
# - PS 5.1 compatible: no ??, no ?., no ternary, no -AsHashtable, no
#   ConvertFrom-Json -Depth, no using namespace.

$ErrorActionPreference = "Stop"

if (-not (Get-Command Join-Poe1CnPath -ErrorAction SilentlyContinue)) {
    throw "lib/Translate.ps1 requires lib/Util.ps1 to be dot-sourced first."
}

# ---------------------------------------------------------------------------
# Module constants
# ---------------------------------------------------------------------------
$script:Poe1CnTranslateModulePath = ""
try { $script:Poe1CnTranslateModulePath = [IO.Path]::GetFullPath($MyInvocation.MyCommand.Path) } catch { }
$script:Poe1CnTranslateTableSchema = "poe1cn-translate-table-1"
$script:Poe1CnTranslateRulesVersion = 4
$script:Poe1CnTranslateCacheSchema = 1
$script:Poe1CnCatalogMetaSchema = 1
$script:Poe1CnCatalogNames = @("items", "stats", "static")
$script:Poe1CnBaseCsvNames = @(
    "Items_Armour.txt.csv",
    "Items_Weapons.txt.csv",
    "Items_Accessories.txt.csv",
    "Items_Jewels.txt.csv",
    "Items_Flasks.txt.csv"
)
$script:Poe1CnUniqueCsvName = "Uniques.txt.csv"
$script:Poe1CnGemCsvNames = @("Items_Gems.txt.csv", "Gems_data.txt.csv")
$script:Poe1CnStatDescCsvName = "statDescriptions.csv"
$script:Poe1CnRequiredCsvNames = @(
    "Items_Armour.txt.csv",
    "Items_Weapons.txt.csv",
    "Items_Accessories.txt.csv",
    "Items_Jewels.txt.csv",
    "Items_Flasks.txt.csv",
    "Uniques.txt.csv",
    "Items_Gems.txt.csv",
    "Gems_data.txt.csv",
    "statDescriptions.csv"
)
# Default offline English template source (PoB 3_30 portable data).
$script:Poe1CnDefaultTradeSiteStatsLua = "D:\PoeCharm\PathOfBuildingCommunity-Portable\Data\TradeSiteStats.lua"
# Offline seed catalog (downloaded by the researchers, read-only for this module).
$script:Poe1CnProbeCatalogRelative = "data/probe/trade-catalog"
# Compiled regexes reused on the hot path. Constructing Regex objects inside the
# per-line code made the first table build take minutes in PS 5.1.
$script:Poe1CnTranslateTokenRegex = New-Object System.Text.RegularExpressions.Regex("\(\s*(\d+(?:\.\d+)?)\s*-\s*(\d+(?:\.\d+)?)\s*\)|\{\d+\}|(\d+(?:\.\d+)?)", [System.Text.RegularExpressions.RegexOptions]::Compiled)
$script:Poe1CnTranslateWhitespaceRegex = New-Object System.Text.RegularExpressions.Regex("\s+", [System.Text.RegularExpressions.RegexOptions]::Compiled)
$script:Poe1CnTranslateRefRegex = New-Object System.Text.RegularExpressions.Regex("\[[^\]]*\|([^\]]*)\]", [System.Text.RegularExpressions.RegexOptions]::Compiled)
$script:Poe1CnTranslateBareRefRegex = New-Object System.Text.RegularExpressions.Regex("\[([^\]\|]*)\]", [System.Text.RegularExpressions.RegexOptions]::Compiled)
# Optional compiled helper for the very hot paths (normalisation, tokenisation,
# CSV parsing, cache map IO). PowerShell 5.1 advanced-function call overhead is
# roughly 1ms per call, which made 100k+ calls dominate the build; the same work
# in compiled methods takes microseconds. The pure PowerShell code below stays
# as a fallback so the module still works when Add-Type is unavailable.
$script:Poe1CnTranslateNativeSource = @'
using System;
using System.Collections;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

public static class Poe1CnTranslateNative
{
    private static readonly Regex TokenRe = new Regex(@"\(\s*(\d+(?:\.\d+)?)\s*-\s*(\d+(?:\.\d+)?)\s*\)|\{\d+\}|(\d+(?:\.\d+)?)", RegexOptions.Compiled);

    public static string Normalize(string s)
    {
        if (s == null) return "";
        int len = s.Length;
        StringBuilder conv = new StringBuilder(len);
        for (int i = 0; i < len; i++)
        {
            char c = s[i];
            char n = c;
            if (c == (char)0xFF08) n = '(';
            else if (c == (char)0xFF09) n = ')';
            else if (c == (char)0xFF1A) n = ':';
            else if (c == (char)0xFF0C) n = ',';
            conv.Append(n);
        }
        string work = conv.ToString();
        StringBuilder outp = new StringBuilder(work.Length);
        bool pendingSpace = false;
        for (int i = 0; i < work.Length; i++)
        {
            char c = work[i];
            bool isWs = (c == ' ' || c == '\t' || c == '\n' || c == '\r');
            if (isWs) { if (outp.Length > 0) pendingSpace = true; continue; }
            if (pendingSpace) { outp.Append(' '); pendingSpace = false; }
            outp.Append(c);
        }
        return outp.ToString();
    }

    public static string[] Tokenize(string text, bool splitRanges)
    {
        if (string.IsNullOrEmpty(text)) return new string[] { "", "", "" };
        MatchCollection matches = TokenRe.Matches(text);
        if (matches.Count == 0) return new string[] { Normalize(text), "", "" };
        StringBuilder sb = new StringBuilder(text.Length);
        List<string> tokens = new List<string>();
        bool hasRange = false;
        int pos = 0;
        foreach (Match m in matches)
        {
            if (m.Index > pos) sb.Append(text, pos, m.Index - pos);
            if (m.Groups[1].Success)
            {
                hasRange = true;
                string a = m.Groups[1].Value;
                string b = m.Groups[2].Value;
                if (splitRanges) { tokens.Add(a); tokens.Add(b); sb.Append("(#-#)"); }
                else { tokens.Add(a + "-" + b); sb.Append("(#)"); }
            }
            else if (m.Groups[3].Success) { tokens.Add(m.Groups[3].Value); sb.Append('#'); }
            else { sb.Append('#'); }
            pos = m.Index + m.Length;
        }
        if (pos < text.Length) sb.Append(text, pos, text.Length - pos);
        string skeleton = Normalize(sb.ToString());
        string alt = "";
        if (hasRange && !splitRanges)
        {
            string cand = skeleton.Replace("(#)", "#");
            if (cand != skeleton) alt = cand;
        }
        return new string[] { skeleton, alt, string.Join("\u0001", tokens.ToArray()) };
    }

    public static int CountHash(string s)
    {
        if (string.IsNullOrEmpty(s)) return 0;
        int n = 0;
        for (int i = 0; i < s.Length; i++) { if (s[i] == '#') n++; }
        return n;
    }

    public static string Format(string pattern, string[] tokens)
    {
        if (string.IsNullOrEmpty(pattern)) return "";
        StringBuilder sb = new StringBuilder(pattern.Length + 16);
        int idx = 0;
        int n = tokens == null ? 0 : tokens.Length;
        for (int i = 0; i < pattern.Length; i++)
        {
            char c = pattern[i];
            if (c == '#' && idx < n)
            {
                string t = tokens[idx];
                idx++;
                if (t.IndexOf('-') > 0) { sb.Append('(').Append(t).Append(')'); }
                else sb.Append(t);
            }
            else sb.Append(c);
        }
        return sb.ToString();
    }

    private static string[] SplitCsvLineText(string line)
    {
        string first;
        string rest;
        if (line.Length > 0 && line[0] == '"')
        {
            int i = line.IndexOf('"', 1);
            while (i >= 0 && i + 1 < line.Length && line[i + 1] == '"') i = line.IndexOf('"', i + 2);
            if (i < 0)
            {
                int comma0 = line.IndexOf(',');
                if (comma0 < 0) return null;
                return new string[] { line.Substring(0, comma0).Trim(), line.Substring(comma0 + 1).Trim() };
            }
            first = line.Substring(1, i - 1).Replace("\"\"", "\"");
            rest = line.Substring(i + 1);
            if (rest.StartsWith(",")) rest = rest.Substring(1);
        }
        else
        {
            int comma0 = line.IndexOf(',');
            if (comma0 < 0) return null;
            first = line.Substring(0, comma0).Trim();
            rest = line.Substring(comma0 + 1);
        }
        string second = rest.Trim();
        if (second.Length >= 2 && second[0] == '"' && second[second.Length - 1] == '"')
        {
            second = second.Substring(1, second.Length - 2).Replace("\"\"", "\"");
        }
        return new string[] { first, second };
    }

    public static string[] SplitCsvText(string text)
    {
        if (string.IsNullOrEmpty(text)) return new string[0];
        List<string> result = new List<string>();
        int len = text.Length;
        int start = 0;
        for (int i = 0; i <= len; i++)
        {
            if (i == len || text[i] == '\n')
            {
                int end = i;
                if (end > start && text[end - 1] == '\r') end--;
                if (end > start)
                {
                    string line = text.Substring(start, end - start);
                    if (line.Trim().Length > 0)
                    {
                        string[] f = SplitCsvLineText(line);
                        if (f != null) { result.Add(f[0]); result.Add(f[1]); }
                    }
                }
                start = i + 1;
            }
        }
        return result.ToArray();
    }

    private static readonly Regex RefRe = new Regex(@"\[[^\]]*\|([^\]]*)\]", RegexOptions.Compiled);
    private static readonly Regex BareRefRe = new Regex(@"\[([^\]\|]*)\]", RegexOptions.Compiled);

    public static string ExpandRefs(string s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        if (s.IndexOf('[') < 0) return s;
        string r = RefRe.Replace(s, "$1");
        if (r.IndexOf('[') >= 0) r = BareRefRe.Replace(r, "$1");
        return r;
    }

    private static string SkeletonOnly(string text)
    {
        if (string.IsNullOrEmpty(text)) return "";
        MatchCollection matches = TokenRe.Matches(text);
        if (matches.Count == 0) return Normalize(text);
        StringBuilder sb = new StringBuilder(text.Length);
        int pos = 0;
        foreach (Match m in matches)
        {
            if (m.Index > pos) sb.Append(text, pos, m.Index - pos);
            if (m.Groups[1].Success) sb.Append("(#)");
            else sb.Append('#');
            pos = m.Index + m.Length;
        }
        if (pos < text.Length) sb.Append(text, pos, text.Length - pos);
        return Normalize(sb.ToString());
    }

    // Flattened [cnSkeleton, enSkeleton] pairs for the given parallel arrays.
    public static string[] BuildSkeletons(string[] cnTexts, string[] enTexts)
    {
        if (cnTexts == null || enTexts == null) return new string[0];
        int n = Math.Min(cnTexts.Length, enTexts.Length);
        List<string> result = new List<string>(n * 2);
        for (int i = 0; i < n; i++)
        {
            string cn = cnTexts[i];
            string en = enTexts[i];
            if (string.IsNullOrEmpty(cn) || string.IsNullOrEmpty(en)) continue;
            string cnSkel = SkeletonOnly(cn);
            string enSkel = SkeletonOnly(en);
            if (cnSkel.Length == 0 || enSkel.Length == 0) continue;
            result.Add(cnSkel);
            result.Add(enSkel);
        }
        return result.ToArray();
    }

    // Same for a flat [en, cn, en, cn, ...] array coming from SplitCsvText.
    public static string[] BuildSkeletonsFromFlat(string[] flat)
    {
        if (flat == null) return new string[0];
        int n = flat.Length / 2;
        List<string> result = new List<string>(n * 2);
        for (int i = 0; i + 1 < flat.Length; i += 2)
        {
            string en = flat[i];
            string cn = flat[i + 1];
            if (string.IsNullOrEmpty(cn) || string.IsNullOrEmpty(en)) continue;
            string cnSkel = SkeletonOnly(cn);
            string enSkel = SkeletonOnly(en);
            if (cnSkel.Length == 0 || enSkel.Length == 0) continue;
            result.Add(cnSkel);
            result.Add(enSkel);
        }
        return result.ToArray();
    }
    public static string JsonEscape(string s)
    {
        if (s == null) return "";
        StringBuilder sb = new StringBuilder(s.Length + 8);
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            if (c == '\\') sb.Append("\\\\");
            else if (c == '"') sb.Append("\\\"");
            else if (c == '\n') sb.Append("\\n");
            else if (c == '\r') sb.Append("\\r");
            else if (c == '\t') sb.Append("\\t");
            else if (c < ' ') sb.Append("\\u").Append(((int)c).ToString("x4"));
            else sb.Append(c);
        }
        return sb.ToString();
    }

    public static string BuildCacheMapText(IDictionary map)
    {
        if (map == null) return "";
        bool useTsv = false;
        foreach (object k in map.Keys)
        {
            string key = k as string;
            if (key == null || key.Length == 0) continue;
            if (key.IndexOf('=') >= 0 || key.IndexOf('\t') >= 0 || key.IndexOf('\n') >= 0 ||
                key.IndexOf('\r') >= 0 || key[0] == '#') { useTsv = true; break; }
        }
        StringBuilder sb = new StringBuilder(map.Count * 32);
        foreach (object k in map.Keys)
        {
            string key = k as string;
            if (key == null || key.Length == 0) continue;
            string value = map[k] as string;
            if (value == null) value = Convert.ToString(map[k]);
            if (useTsv)
            {
                sb.Append(key).Append('\t').Append(value).Append('\n');
            }
            else
            {
                sb.Append(key).Append('=').Append(value.Replace("\\", "\\\\")).Append('\n');
            }
        }
        return sb.ToString();
    }

    public static IDictionary ParseCacheMapText(string text)
    {
        Hashtable map = new Hashtable();
        if (string.IsNullOrEmpty(text)) return map;
        bool tsv = text.IndexOf('\t') >= 0;
        int len = text.Length;
        int start = 0;
        for (int i = 0; i <= len; i++)
        {
            if (i == len || text[i] == '\n')
            {
                int end = i;
                if (end > start && text[end - 1] == '\r') end--;
                if (end > start)
                {
                    string line = text.Substring(start, end - start);
                    int sep = tsv ? line.IndexOf('\t') : line.IndexOf('=');
                    if (sep >= 1)
                    {
                        string key = line.Substring(0, sep);
                        string value = line.Substring(sep + 1);
                        if (!tsv) value = value.Replace("\\\\", "\\");
                        map[key] = value;
                    }
                }
                start = i + 1;
            }
        }
        return map;
    }
}
public class Poe1CnModRenderer
{
    private readonly IDictionary statByCn;
    private readonly IDictionary templateByEn;
    private readonly Hashtable lineCache;

    public Poe1CnModRenderer(IDictionary statIdByCn, IDictionary statTemplateByEn)
    {
        statByCn = statIdByCn;
        templateByEn = statTemplateByEn;
        lineCache = new Hashtable(4096);
    }

    // Cached single-line render: returns [okFlag, en] or null.
    private string[] RenderCached(string text, string category)
    {
        string key = category + "\u0001" + (text == null ? "" : text);
        object cached = lineCache[key];
        if (cached != null) return (string[])cached;
        string[] result = Render(text, category);
        string[] stored = new string[] { result[0], result[1] };
        if (lineCache.Count > 150000) lineCache.Clear();
        lineCache[key] = stored;
        return stored;
    }

    // Batch render: texts/categories parallel arrays -> flattened [ok, en] pairs.
    public string[] RenderBatch(string[] texts, string[] categories)
    {
        if (texts == null) return new string[0];
        int n = texts.Length;
        string[] result = new string[n * 2];
        for (int i = 0; i < n; i++)
        {
            string category = (categories != null && i < categories.Length) ? categories[i] : "explicit";
            string[] one = RenderCached(texts[i], category);
            if (one == null) { result[i * 2] = "0"; result[i * 2 + 1] = ""; }
            else { result[i * 2] = one[0]; result[i * 2 + 1] = one[1]; }
        }
        return result;
    }

    private static string TypedCategory(string category)
    {
        if (category == "implicit") return "implicit";
        if (category == "enchant") return "enchant";
        if (category == "explicit") return "explicit";
        if (category == "crafted") return "crafted";
        if (category == "fractured") return "fractured";
        if (category == "veiled") return "veiled";
        return "";
    }

    private string TryMatch(string skeleton, List<string> tokens, string typed)
    {
        if (string.IsNullOrEmpty(skeleton)) return null;
        if (!statByCn.Contains(skeleton)) return null;
        string packed = statByCn[skeleton] as string;
        if (string.IsNullOrEmpty(packed)) return null;
        string[] candidates = packed.Split('\u0001');
        string[] passes = new string[] { "typed", "official", "pseudo" };
        foreach (string pass in passes)
        {
            List<string> matchedIds = new List<string>();
            List<string> matchedPatterns = new List<string>();
            bool isTypedPass = (pass == "typed");
            bool isOfficialPass = (pass == "official");
            foreach (string candidate in candidates)
            {
                if (string.IsNullOrEmpty(candidate)) continue;
                int sep = candidate.IndexOf('|');
                if (sep < 1) continue;
                string type = candidate.Substring(0, sep);
                string id = candidate.Substring(sep + 1);
                bool isPseudo = (type == "description" || type == "custom");
                if (isTypedPass)
                {
                    if (typed.Length == 0 || type != typed) continue;
                }
                else if (isOfficialPass)
                {
                    if (isPseudo) continue;
                    if (typed.Length > 0 && type == typed) continue;
                }
                else
                {
                    if (!isPseudo) continue;
                }
                if (!templateByEn.Contains(id)) continue;
                string pattern = templateByEn[id] as string;
                if (pattern == null) continue;
                if (Poe1CnTranslateNative.CountHash(pattern) != tokens.Count) continue;
                matchedIds.Add(id);
                matchedPatterns.Add(pattern);
            }
            if (matchedIds.Count > 0)
            {
                string rendered = Poe1CnTranslateNative.Format(matchedPatterns[0], tokens.ToArray());
                bool differing = false;
                for (int i = 1; i < matchedPatterns.Count; i++)
                {
                    string other = Poe1CnTranslateNative.Format(matchedPatterns[i], tokens.ToArray());
                    if (!string.Equals(other, rendered, StringComparison.Ordinal)) { differing = true; break; }
                }
                if (!differing) return rendered;
            }
        }
        return null;
    }

    private static List<string> TokensFrom(string joined)
    {
        List<string> tokens = new List<string>();
        if (string.IsNullOrEmpty(joined)) return tokens;
        string[] parts = joined.Split('\u0001');
        foreach (string part in parts) tokens.Add(part);
        return tokens;
    }

    // Returns [okFlag, enLine, sourcePass] (okFlag "1"/"0").
    public string[] Render(string text, string category)
    {
        string[] fail = new string[] { "0", "", "" };
        string expanded = Poe1CnTranslateNative.ExpandRefs(text);
        if (expanded == null) return fail;
        expanded = expanded.Trim();
        if (expanded.Length == 0) return fail;
        string typed = TypedCategory(category);
        string[] parts = Poe1CnTranslateNative.Tokenize(expanded, false);
        List<string> tokens = TokensFrom(parts[2]);
        string rendered = TryMatch(parts[0], tokens, typed);
        if (rendered == null && parts[1].Length > 0) rendered = TryMatch(parts[1], tokens, typed);
        if (rendered == null && parts[1].Length > 0)
        {
            parts = Poe1CnTranslateNative.Tokenize(expanded, true);
            tokens = TokensFrom(parts[2]);
            rendered = TryMatch(parts[0], tokens, typed);
        }
        if (rendered == null) return fail;
        return new string[] { "1", rendered, typed };
    }
}
'@

$script:Poe1CnTranslateNativeReady = $false

function Initialize-Poe1CnTranslateNative {
    <#
    .SYNOPSIS
        Compile (once per session) the optional C# helper used on hot paths.
    #>
    [CmdletBinding()]
    param()
    if ($script:Poe1CnTranslateNativeReady) { return $true }
    try {
        $existing = [System.Management.Automation.PSTypeName]"Poe1CnModRenderer"
        if ($existing.Type -eq $null) {
            Add-Type -TypeDefinition $script:Poe1CnTranslateNativeSource -Language CSharp
        }
        $script:Poe1CnTranslateNativeReady = $true
    } catch {
        $script:Poe1CnTranslateNativeReady = $false
    }
    return $script:Poe1CnTranslateNativeReady
}

# Chinese data used by the rules below, stored as UTF-8 base64 literals so this
# file stays pure ASCII (PS 5.1 reads non-BOM UTF-8 scripts as ANSI).
#   cluster prefix variants: "<cn>=<en-prefix>"
#   custom CN/EN mod template pairs: "<cn-template>|<en-template>"
$script:Poe1CnTranslateB64 = @{
    # Each entry is "<base64 of CN text>|<ASCII English text>" so the source stays pure ASCII.
    ClusterPrefixes = @(
        "5aKe5Yqg55qE5bCP5aSp6LWL6I635b6X|Added Small Passive Skills grant:",
        "5aKe5Yqg55qE5bCP5aSp6LWL6L+Y6I635b6X|Added Small Passive Skills also grant:"
    )
    CustomPairs = @(
        "6L+36Liq54q25oCB|Phasing",
        "5rib5bCRIDYwJSDkvaDouqvkuIrnmoTlhrvnu5PmlYjmnpw=|60% reduced Freeze Duration on you",
        "5YeP5bCRIDYwJSDkvaDouqvkuIrnmoTlhrvnu5PmlYjmnpw=|60% reduced Freeze Duration on you",
        "55Sf5pWI5pyf6Ze06Iul5L2g6KKr5pmV55yp77yM5YiZ5L2g5LiN5Lya5YaN5qyh6KKr5pmV55yp|Cannot be Stunned during Effect",
        "55Sf5pWI5pe26Ze057yp55+tICMl|#% reduced Duration",
        "5pWI5p6c6ZmN5L2OICMl|#% reduced Effect",
        "55Sf5pWI5pyf6Ze05YWN55ar5Ya757uT5ZKM5Yaw57yT|Immunity to Freeze and Chill during Flask effect",
        "55Sf5pWI5pyf6Ze05YWN55ar5Lit5q+S|Immunity to Poison during Flask effect",
        "55Sf5pWI5pyf6Ze05YWN55ar54K554eD|Immunity to Ignite during Flask effect",
        "55Sf5pWI5pyf6Ze05YWN55ar5rWB6KGA5ZKM6IWQ5YyW5LmL6KGA|Immunity to Bleeding and Corrupted Blood during Flask effect",
        "5L2g5Y+X5Yiw55qE5rWB6KGA5oyB57ut5pe26Ze057yp55+tICMl|#% reduced Bleed Duration on you",
        "5L2g5Y+X5Yiw55qE5Lit5q+S5oyB57ut5pe26Ze057yp55+tICMl|#% reduced Poison Duration on you",
        "5L2/55So5pe256e76Zmk6K+F5ZKS|Removes Curses on use",
        "5L2/55So5pe256e76Zmk54eD54On5pWI5p6c|Removes Burning on use",
        "5pyA5aSn5YWF6IO9ICsj|+# to Maximum Charges",
        "5L2g5L2/55So5oqA6IO95pe26Kem5Y+R5LiA5Liq5o+S5YWl55qE5rOV5pyv77yM5a6D5pyJICMg56eS5Ya35Y205pe26Ze0|Trigger a Socketed Spell when you Use a Skill, with a # second Cooldown",
        "55Sf5pWI5pyf6Ze077yM5oqk55Sy5o+Q6auYICMl|#% increased Armour during Effect",
        "55Sf5pWI5pyf6Ze077yM6Zeq6YG/5YC85o+Q6auYICMl|#% increased Evasion Rating during Effect",
        "55Sf5pWI5pyf6Ze077yM56e75Yqo6YCf5bqm5Yqg5b+rICMl|#% increased Movement Speed during Effect",
        "55Sf5pWI5pyf6Ze077yM5qC85oyh5Y+K5pmV55yp5Zue5aSN5o+Q6auYICMl|#% increased Block and Stun Recovery during Effect",
        "55Sf5pWI5pyf6Ze077yM5L2g5Y+X5Yiw55qE6K+F5ZKS5pWI5p6c6ZmN5L2OICMl|#% reduced Effect of Curses on you during Effect",
        "55Sf5pWI5pyf6Ze077yM5oqk55Sy5LiO6Zeq6YG/5o+Q6auYICMl|#% increased Armour and Evasion Rating during Effect",
        "55Sf5pWI5pyf6Ze077yM6IO96YeP5oqk55u+5o+Q6auYICMl|#% increased Energy Shield during Effect"
    )
}

# Lazily decoded rule tables (script scope, per dot-source).
$script:Poe1CnTranslateRuleCache = @{
    ClusterPrefixes = $null
    CustomPairs = $null
}

function ConvertFrom-Poe1CnTranslateBase64 {
    <#
    .SYNOPSIS
        Decode a base64 string that holds UTF-8 text (ASCII-safe source pattern).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text = "")
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Text))
}

function Get-Poe1CnTranslateB64Data {
    <#
    .SYNOPSIS
        Decode (and cache) the Chinese rule data embedded as base64 literals.
    #>
    [CmdletBinding()]
    param()
    if ($script:Poe1CnTranslateRuleCache.CustomPairs -ne $null) {
        return $script:Poe1CnTranslateRuleCache
    }
    $customPairs = [System.Collections.ArrayList]::new()
    foreach ($b64 in $script:Poe1CnTranslateB64.CustomPairs) {
        $sep = $b64.IndexOf("|")
        if ($sep -lt 1) { continue }
        $cn = ConvertFrom-Poe1CnTranslateBase64 -Text $b64.Substring(0, $sep)
        $en = $b64.Substring($sep + 1)
        [void]$customPairs.Add([pscustomobject]@{ Cn = $cn; En = $en })
    }
    $cluster = [System.Collections.ArrayList]::new()
    foreach ($b64 in $script:Poe1CnTranslateB64.ClusterPrefixes) {
        $sep = $b64.IndexOf("|")
        if ($sep -lt 1) { continue }
        $cn = ConvertFrom-Poe1CnTranslateBase64 -Text $b64.Substring(0, $sep)
        $en = $b64.Substring($sep + 1)
        [void]$cluster.Add([pscustomobject]@{ Cn = $cn; En = $en })
    }
    $script:Poe1CnTranslateRuleCache.CustomPairs = $customPairs
    $script:Poe1CnTranslateRuleCache.ClusterPrefixes = $cluster
    return $script:Poe1CnTranslateRuleCache
}
function Get-Poe1CnTranslatePaths {
    <#
    .SYNOPSIS
        Resolve every path used by the translation module for one pipeline root.
    #>
    param([string]$Root)
    $rootFull = [IO.Path]::GetFullPath($Root)
    $dataDir = Join-Poe1CnPath -Root $rootFull -Relative "data/translate"
    $catalogDir = Join-Poe1CnPath -Root $rootFull -Relative "data/translate/catalog"
    $cacheDir = Join-Poe1CnPath -Root $rootFull -Relative "data/translate/cache"
    return @{
        Root        = $rootFull
        DataDir     = $dataDir
        CatalogDir  = $catalogDir
        CacheDir    = $cacheDir
        MetaPath    = [IO.Path]::Combine($catalogDir, "catalog-meta.json")
        UnknownPath = [IO.Path]::Combine($dataDir, "unknown.jsonl")
        ProbeDir    = Join-Poe1CnPath -Root $rootFull -Relative $script:Poe1CnProbeCatalogRelative
    }
}

function Get-Poe1CnTranslateConfig {
    <#
    .SYNOPSIS
        Return the config object to use: the caller supplied one or <Root>/config.json.
    #>
    [CmdletBinding()]
    param([string]$Root, $Config)
    if ($Config -ne $null) { return $Config }
    if ([string]::IsNullOrEmpty($Root)) { return $null }
    $configPath = Join-Poe1CnPath -Root $Root -Relative "config.json"
    return (Read-Poe1CnJson -Path $configPath)
}

function Get-Poe1CnTranslateCfgValue {
    <#
    .SYNOPSIS
        Tolerant config getter with a default value.
    #>
    param($Config, [string]$Path, $Default)
    $value = Get-Poe1CnProp -Object $Config -Path $Path
    if ($value -eq $null) { return $Default }
    return $value
}

function Get-Poe1CnTranslateCsvDir {
    <#
    .SYNOPSIS
        Resolve the PoeCharm zh-rCN CSV directory from config.
    #>
    param($Config)
    $translateCfg = Get-Poe1CnTranslateCfgValue -Config $Config -Path "translate" -Default $null
    $dir = Get-Poe1CnTranslateCfgValue -Config $translateCfg -Path "csvDir" -Default $null
    if ($null -eq $dir) { return "" }
    return [string]$dir
}

function Get-Poe1CnTranslateCsvSignature {
    <#
    .SYNOPSIS
        Stable signature of the CSV inputs (name|bytes|mtime for every required file).
    #>
    [CmdletBinding()]
    param([string]$CsvDir)
    $parts = [System.Collections.ArrayList]::new()
    foreach ($name in $script:Poe1CnRequiredCsvNames) {
        $path = [IO.Path]::Combine($CsvDir, $name)
        if ([IO.File]::Exists($path)) {
            $info = New-Object IO.FileInfo($path)
            [void]$parts.Add($name + "|" + $info.Length + "|" + $info.LastWriteTimeUtc.Ticks)
        } else {
            [void]$parts.Add($name + "|missing")
        }
    }
    return ($parts -join ";")
}

# ---------------------------------------------------------------------------
# Tolerant JSON -> hashtable conversion (used for the mutable meta file)
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnTranslateHashtable {
    <#
    .SYNOPSIS
        Convert a JSON-decoded object graph into nested hashtables/arrays.
    #>
    param($Object)
    if ($Object -eq $null) { return $null }
    if ($Object -is [string] -or $Object -is [ValueType]) { return $Object }
    if ($Object -is [System.Collections.IDictionary]) {
        $out = @{}
        foreach ($key in $Object.Keys) { $out[[string]$key] = ConvertTo-Poe1CnTranslateHashtable -Object $Object[$key] }
        return $out
    }
    if ($Object -is [System.Collections.IList]) {
        $arr = [System.Collections.ArrayList]::new()
        foreach ($item in $Object) { [void]$arr.Add((ConvertTo-Poe1CnTranslateHashtable -Object $item)) }
        return ,$arr
    }
    $props = $Object.PSObject.Properties
    if ($props -ne $null -and $props.Count -gt 0 -and $props.Match("Count").Count -eq 0) {
        $out = @{}
        foreach ($prop in $props) { $out[$prop.Name] = ConvertTo-Poe1CnTranslateHashtable -Object $prop.Value }
        return $out
    }
    return $Object
}
function Read-Poe1CnTranslateJsonFile {
    <#
    .SYNOPSIS
        Read a UTF-8 JSON file into a nested hashtable; $null when absent/invalid.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null }
    try {
        $obj = Read-Poe1CnJson -Path $Path
        if ($obj -eq $null) { return $null }
        return (ConvertTo-Poe1CnTranslateHashtable -Object $obj)
    } catch {
        return $null
    }
}

function Write-Poe1CnTranslateJsonFile {
    <#
    .SYNOPSIS
        Write a nested hashtable as UTF-8 (no BOM) JSON.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path, $Data)
    Write-Poe1CnJson -Path $Path -Data $Data | Out-Null
}

# ---------------------------------------------------------------------------
# CSV helpers (PoeCharm zh-rCN: two columns, no header, UTF-8 no BOM)
# ---------------------------------------------------------------------------

function Split-Poe1CnTranslateCsvLine {
    <#
    .SYNOPSIS
        Parse one two-column CSV line. Returns the first two fields as strings.
    #>
    param([string]$Line)
    $tmp = [System.Collections.ArrayList]::new()
    [void]$tmp.Add("")
    [void]$tmp.Add("")
    if ($Line.Length -eq 0) { return ,$tmp }
    $first = ""
    $rest = ""
    if ($Line[0] -eq [char]'"') {
        $i = $Line.IndexOf([char]'"', 1)
        while ($i -ge 0 -and ($i + 1) -lt $Line.Length -and $Line[$i + 1] -eq [char]'"') {
            $i = $Line.IndexOf([char]'"', $i + 2)
        }
        if ($i -lt 0) {
            $comma = $Line.IndexOf([char]',')
            if ($comma -lt 0) { $tmp[0] = $Line.Trim(); return ,$tmp }
            $tmp[0] = $Line.Substring(0, $comma).Trim()
            $tmp[1] = $Line.Substring($comma + 1).Trim()
            return ,$tmp
        }
        $first = $Line.Substring(1, $i - 1).Replace('""', '"')
        $rest = $Line.Substring($i + 1)
        if ($rest.StartsWith(",")) { $rest = $rest.Substring(1) }
    } else {
        $comma = $Line.IndexOf([char]',')
        if ($comma -lt 0) { $tmp[0] = $Line.Trim(); return ,$tmp }
        $first = $Line.Substring(0, $comma).Trim()
        $rest = $Line.Substring($comma + 1)
    }
    $second = $rest.Trim()
    if ($second.Length -ge 2 -and $second[0] -eq [char]'"' -and $second[$second.Length - 1] -eq [char]'"') {
        $second = $second.Substring(1, $second.Length - 2).Replace('""', '"')
    }
    $tmp[0] = $first
    $tmp[1] = $second
    return ,$tmp
}
function Read-Poe1CnTranslateCsvPairs {
    <#
    .SYNOPSIS
        Read a two-column PoeCharm CSV into a list of @{ En; Cn } objects.
    #>
    param([string]$Path)
    $result = [System.Collections.ArrayList]::new()
    if (-not [IO.File]::Exists($Path)) { return ,$result }
    $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    if ($script:Poe1CnTranslateNativeReady) {
        $flat = [Poe1CnTranslateNative]::SplitCsvText($text)
        $count = $flat.Length
        for ($i = 0; $i + 1 -lt $count; $i += 2) {
            $en = [string]$flat[$i]
            $cn = [string]$flat[$i + 1]
            if ($en.Length -eq 0 -or $cn.Length -eq 0) { continue }
            [void]$result.Add([pscustomobject]@{ En = $en; Cn = $cn })
        }
        return ,$result
    }
    $fileLines = $text -split "\r?\n"
    foreach ($line in $fileLines) {
        if ($line.Length -eq 0) { continue }
        if ($line.Trim().Length -eq 0) { continue }
        $fields = Split-Poe1CnTranslateCsvLine -Line $line
        $en = ([string]$fields[0]).Trim()
        $cn = ([string]$fields[1]).Trim()
        if ($en.Length -eq 0 -or $cn.Length -eq 0) { continue }
        [void]$result.Add([pscustomobject]@{ En = $en; Cn = $cn })
    }
    return ,$result
}
function ConvertTo-Poe1CnTranslateNormalizedCn {
    <#
    .SYNOPSIS
        Normalise CN text for map keys: full-width brackets/colon/comma to ASCII,
        collapse whitespace, trim.
    #>
    param([string]$Text)
    if ($null -eq $Text) { return "" }
    if ($script:Poe1CnTranslateNativeReady) { return [Poe1CnTranslateNative]::Normalize($Text) }
    $s = $Text
    if ($s.IndexOf([char]0xFF08) -ge 0) { $s = $s.Replace([char]0xFF08, [char]'(') }
    if ($s.IndexOf([char]0xFF09) -ge 0) { $s = $s.Replace([char]0xFF09, [char]')') }
    if ($s.IndexOf([char]0xFF1A) -ge 0) { $s = $s.Replace([char]0xFF1A, [char]':') }
    if ($s.IndexOf([char]0xFF0C) -ge 0) { $s = $s.Replace([char]0xFF0C, [char]',') }
    if ($s.IndexOf("  ") -ge 0 -or $s.IndexOf([char]"`t") -ge 0 -or $s.IndexOf([char]"`n") -ge 0 -or $s.IndexOf([char]"`r") -ge 0) {
        $s = $script:Poe1CnTranslateWhitespaceRegex.Replace($s, " ")
    }
    return $s.Trim()
}
function Expand-Poe1CnModTextRefs {
    <#
    .SYNOPSIS
        Replace in-game "[id|display]" references (and "[id]") with their display text.
    #>
    param([string]$Text)
    if ($null -eq $Text) { return "" }
    $s = $Text
    if ($s.IndexOf([char]'[') -lt 0) { return $s }
    $s = $script:Poe1CnTranslateRefRegex.Replace($s, '$1')
    if ($s.IndexOf([char]'[') -ge 0) {
        $s = $script:Poe1CnTranslateBareRefRegex.Replace($s, '$1')
    }
    return $s
}
function New-Poe1CnTranslateTokenList {
    [CmdletBinding()]
    param()
    return ,([System.Collections.ArrayList]::new())
}

function Get-Poe1CnTranslateTokenizeResult {
    <#
    .SYNOPSIS
        Tokenise a CN or EN mod line into a normalised template skeleton plus the
        ordered numeric/range tokens.
    .DESCRIPTION
        Numbers and (a-b) ranges become a single "#" placeholder in the skeleton.
        In single-range mode a range "(a-b)" keeps its parentheses in the
        skeleton ("(#)") and yields one token "a-b"; the caller may also test a
        paren-free skeleton variant. In split-range mode "(a-b)" becomes "(#-#)"
        with tokens "a" and "b" (statDescriptions-style {0}-{1} templates).
        Placeholders written as {0}..{9} also become "#".
    #>
    param([string]$Text, [switch]$SplitRanges)
    if ($null -eq $Text) { return @{ Skeleton = ""; Tokens = @(); AltSkeleton = ""; HasRange = $false } }
    if ($Text.Length -eq 0) { return @{ Skeleton = ""; Tokens = @(); AltSkeleton = ""; HasRange = $false } }
    if ($script:Poe1CnTranslateNativeReady) {
        $parts = [Poe1CnTranslateNative]::Tokenize($Text, [bool]$SplitRanges.IsPresent)
        $joined = [string]$parts[2]
        $tokenArray = @()
        if ($joined.Length -gt 0) { $tokenArray = $joined.Split([char]1) }
        return @{ Skeleton = [string]$parts[0]; Tokens = $tokenArray; AltSkeleton = [string]$parts[1]; HasRange = (([string]$parts[1]).Length -gt 0) }
    }
    $tokens = [System.Collections.ArrayList]::new()
    $matchList = $script:Poe1CnTranslateTokenRegex.Matches($Text)
    if ($matchList.Count -eq 0) {
        return @{ Skeleton = (ConvertTo-Poe1CnTranslateNormalizedCn -Text $Text); Tokens = @(); AltSkeleton = ""; HasRange = $false }
    }
    $sb = [System.Text.StringBuilder]::new()
    $hasRange = $false
    $pos = 0
    foreach ($m in $matchList) {
        if ($m.Index -gt $pos) { [void]$sb.Append($Text, $pos, $m.Index - $pos) }
        if ($m.Groups[1].Success) {
            $hasRange = $true
            $a = $m.Groups[1].Value
            $b = $m.Groups[2].Value
            if ($SplitRanges) {
                [void]$tokens.Add($a)
                [void]$tokens.Add($b)
                [void]$sb.Append("(#-#)")
            } else {
                [void]$tokens.Add($a + "-" + $b)
                [void]$sb.Append("(#)")
            }
        } elseif ($m.Groups[3].Success) {
            [void]$tokens.Add($m.Groups[3].Value)
            [void]$sb.Append("#")
        } else {
            [void]$sb.Append("#")
        }
        $pos = $m.Index + $m.Length
    }
    if ($pos -lt $Text.Length) { [void]$sb.Append($Text, $pos, $Text.Length - $pos) }
    $skeleton = ConvertTo-Poe1CnTranslateNormalizedCn -Text $sb.ToString()
    $altSkeleton = ""
    if ($hasRange -and -not $SplitRanges) {
        $alt = $skeleton.Replace("(#)", "#")
        if ($alt -ne $skeleton) { $altSkeleton = $alt }
    }
    return @{ Skeleton = $skeleton; Tokens = $tokens.ToArray(); AltSkeleton = $altSkeleton; HasRange = $hasRange }
}

function Get-Poe1CnTranslateSkeleton {
    <#
    .SYNOPSIS
        Normalised template skeleton for CN map keys (numbers -> #).
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $parts = Get-Poe1CnTranslateTokenizeResult -Text $Text
    return $parts.Skeleton
}

function Test-Poe1CnTranslateAsciiOnly {
    <#
    .SYNOPSIS
        $true when the string contains only ASCII code points.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return $false }
    foreach ($ch in $Text.ToCharArray()) {
        if ([int][char]$ch -gt 127) { return $false }
    }
    return $true
}

# ---------------------------------------------------------------------------
# Catalog file resolution / meta helpers
# ---------------------------------------------------------------------------

function Resolve-Poe1CnCatalogFile {
    <#
    .SYNOPSIS
        Resolve one catalog file: data/translate/catalog first, then the offline
        data/probe/trade-catalog seed. Returns a descriptor hashtable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $candidates = @(
        @{ Path = [IO.Path]::Combine($paths.CatalogDir, $Name + ".json"); Source = "cache" },
        @{ Path = [IO.Path]::Combine($paths.ProbeDir, $Name + ".json"); Source = "probe" }
    )
    foreach ($candidate in $candidates) {
        if ([IO.File]::Exists($candidate.Path)) {
            $info = New-Object IO.FileInfo($candidate.Path)
            return @{
                Name   = $Name
                Path   = $candidate.Path
                Source = $candidate.Source
                Exists = $true
                Bytes  = $info.Length
                Ticks  = $info.LastWriteTimeUtc.Ticks
                Sha256 = ""
            }
        }
    }
    return @{ Name = $Name; Path = ""; Source = "none"; Exists = $false; Bytes = 0; Ticks = 0; Sha256 = "" }
}

function Read-Poe1CnCatalogMeta {
    <#
    .SYNOPSIS
        Read data/translate/catalog/catalog-meta.json as a nested hashtable.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $meta = Read-Poe1CnTranslateJsonFile -Path $paths.MetaPath
    if ($meta -eq $null) { return $null }
    if ($meta.schema -ne $script:Poe1CnCatalogMetaSchema) { return $null }
    return $meta
}

function Write-Poe1CnCatalogMeta {
    <#
    .SYNOPSIS
        Persist catalog-meta.json (UTF-8 no BOM).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, $Meta)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    if (-not [IO.Directory]::Exists($paths.CatalogDir)) {
        [void][IO.Directory]::CreateDirectory($paths.CatalogDir)
    }
    Write-Poe1CnTranslateJsonFile -Path $paths.MetaPath -Data $Meta
}

function Get-Poe1CnCatalogMetaFileEntry {
    [CmdletBinding()]
    param($Meta, [string]$Name)
    if ($Meta -eq $null) { return $null }
    if (-not ($Meta -is [System.Collections.IDictionary])) { return $null }
    if (-not $Meta.Contains("files")) { return $null }
    $files = $Meta["files"]
    if (-not ($files -is [System.Collections.IDictionary])) { return $null }
    if (-not $files.Contains($Name)) { return $null }
    return $files[$Name]
}

function Get-Poe1CnCatalogEntryCount {
    <#
    .SYNOPSIS
        Count catalog entries: items/stats sum group entries, static counts result.
    #>
    param($Data, [string]$Name)
    if ($Data -eq $null) { return 0 }
    $count = 0
    if ($Name -eq "static") {
        $result = Get-Poe1CnProp -Object $Data -Path "result"
        if ($result -ne $null) { $count = @($result).Count }
        return $count
    }
    $groups = Get-Poe1CnProp -Object $Data -Path "result"
    if ($groups -eq $null) { return 0 }
    foreach ($group in @($groups)) {
        $entries = Get-Poe1CnProp -Object $group -Path "entries"
        if ($entries -ne $null) { $count += @($entries).Count }
    }
    return $count
}

# ---------------------------------------------------------------------------
# curl.exe GET (catalog sync only; the module never fetches per item)
# ---------------------------------------------------------------------------

function Get-Poe1CnCurlExePath {
    <#
    .SYNOPSIS
        Locate curl.exe; throws a clear error when missing.
    #>
    [CmdletBinding()]
    param()
    $cmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($cmd -eq $null) {
        throw "curl.exe not found. This pipeline requires Windows curl.exe for HTTP (CONTRACT section 2.3)."
    }
    return $cmd.Source
}

function Invoke-Poe1CnCatalogGet {
    <#
    .SYNOPSIS
        One conditional GET with curl.exe. Writes the body and headers to temp
        files and returns status/lastModified/error information.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$UserAgent,
        [int]$TimeoutSec = 40,
        [string]$IfModifiedSince = "",
        [Parameter(Mandatory = $true)][string]$BodyPath,
        [Parameter(Mandatory = $true)][string]$HeaderPath
    )
    $curlexe = Get-Poe1CnCurlExePath
    $curlArgs = [System.Collections.ArrayList]::new()
    [void]$curlArgs.Add("-sS")
    [void]$curlArgs.Add("--compressed")
    [void]$curlArgs.Add("--max-time")
    [void]$curlArgs.Add([string]$TimeoutSec)
    [void]$curlArgs.Add("-A")
    [void]$curlArgs.Add($UserAgent)
    [void]$curlArgs.Add("-H")
    [void]$curlArgs.Add("accept: application/json, text/javascript, */*; q=0.01")
    if (-not [string]::IsNullOrEmpty($IfModifiedSince)) {
        [void]$curlArgs.Add("-H")
        [void]$curlArgs.Add("If-Modified-Since: " + $IfModifiedSince)
    }
    [void]$curlArgs.Add("-o")
    [void]$curlArgs.Add($BodyPath)
    [void]$curlArgs.Add("-D")
    [void]$curlArgs.Add($HeaderPath)
    [void]$curlArgs.Add("-w")
    [void]$curlArgs.Add("%{http_code}")
    [void]$curlArgs.Add($Url)

    $result = @{ Status = 0; Error = $null; Ms = 0; LastModified = ""; BodyBytes = 0; Raw = "" }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $rawLines = @()
    try {
        $rawLines = & $curlexe @curlArgs 2>&1 | ForEach-Object { [string]$_ }
    } catch {
        $result.Error = "curl failed to start: " + $_.Exception.Message
        return $result
    }
    $exitCode = $LASTEXITCODE
    $sw.Stop()
    $result.Ms = [int]$sw.ElapsedMilliseconds
    $rawText = ($rawLines -join " ")
    $result.Raw = $rawText
    if ($exitCode -ne 0) {
        $result.Error = "curl exit " + $exitCode + ": " + $rawText.Trim()
        return $result
    }
    $status = 0
    if ($rawText -match "(\d{3})\s*$") {
        $status = [int]$Matches[1]
    }
    $result.Status = $status
    if ([IO.File]::Exists($HeaderPath)) {
        try {
            $headerLines = [IO.File]::ReadAllLines($HeaderPath, [Text.Encoding]::UTF8)
            foreach ($headerLine in $headerLines) {
                if ($headerLine -match "(?i)^Last-Modified:\s*(.+?)\s*$") {
                    $result.LastModified = $Matches[1]
                }
            }
        } catch {
            # header parsing is best effort
        }
    }
    if ([IO.File]::Exists($BodyPath)) {
        try { $result.BodyBytes = (New-Object IO.FileInfo($BodyPath)).Length } catch { $result.BodyBytes = 0 }
    }
    if ($status -eq 0) {
        $result.Error = "curl returned no HTTP status: " + $rawText.Trim()
    }
    return $result
}

# ---------------------------------------------------------------------------
# Sync-Poe1CnCatalog
# ---------------------------------------------------------------------------

function Test-Poe1CnCatalogBodyLooksValid {
    <#
    .SYNOPSIS
        Cheap sanity check that a downloaded catalog body looks like JSON.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $false }
    $info = New-Object IO.FileInfo($Path)
    if ($info.Length -lt 8) { return $false }
    try {
        $stream = [IO.File]::OpenRead($Path)
        try {
            $buffer = New-Object byte[] 64
            $read = $stream.Read($buffer, 0, $buffer.Length)
        } finally {
            $stream.Dispose()
        }
    } catch {
        return $false
    }
    $text = [Text.Encoding]::UTF8.GetString($buffer, 0, $read).TrimStart([char]0xFEFF)
    $text = $text.Trim()
    if ($text.Length -eq 0) { return $false }
    if ($text[0] -eq [char]'{' -or $text[0] -eq [char]'[') { return $true }
    return $false
}

function Sync-Poe1CnCatalog {
    <#
    .SYNOPSIS
        Synchronise the official CN trade catalog (items/stats/static) into
        data/translate/catalog with conditional GET, frequency control and
        offline fallback (CONTRACT section 16).
    .OUTPUTS
        @{ Ok; Synced; Updated; NotModified; SkippedReason; Error; Status }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config,
        [switch]$Force,
        [switch]$Offline
    )
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    [void](Initialize-Poe1CnTranslateNative)
    $configData = Get-Poe1CnTranslateConfig -Root $Root -Config $Config
    $translateCfg = Get-Poe1CnTranslateCfgValue -Config $configData -Path "translate" -Default $null
    $autoHours = [double](Get-Poe1CnTranslateCfgValue -Config $translateCfg -Path "autoSyncHours" -Default 24)
    $urls = Get-Poe1CnTranslateCfgValue -Config $translateCfg -Path "catalogUrls" -Default $null
    $userAgent = [string](Get-Poe1CnTranslateCfgValue -Config $configData -Path "userAgent" -Default "")
    if ($userAgent.Length -eq 0) {
        $userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36"
    }
    $timeoutSec = [int](Get-Poe1CnTranslateCfgValue -Config $configData -Path "timeoutSec" -Default 40)
    if ($timeoutSec -le 0) { $timeoutSec = 40 }

    $meta = Read-Poe1CnCatalogMeta -Root $Root
    $result = @{
        Ok            = $false
        Synced        = $false
        Updated       = 0
        NotModified   = 0
        SkippedReason = $null
        Error         = $null
        Status        = $null
    }

    $localInstalled = $true
    foreach ($name in $script:Poe1CnCatalogNames) {
        $resolved = Resolve-Poe1CnCatalogFile -Root $Root -Name $name
        if ($resolved.Source -ne "cache") { $localInstalled = $false }
    }

    if ($Offline) {
        $result.SkippedReason = "offline"
        $result.Ok = $localInstalled
        if (-not $localInstalled) {
            $result.Error = "catalog cache is incomplete and -Offline was requested"
        }
        $result.Status = Get-Poe1CnTranslateStatus -Root $Root -Config $configData
        return $result
    }

    $lastSync = $null
    if ($meta -ne $null -and $meta.Contains("fetchedAt")) {
        $rawSync = [string]$meta["fetchedAt"]
        if ($rawSync.Length -gt 0) {
            try { $lastSync = [DateTime]::Parse($rawSync, $null, [System.Globalization.DateTimeStyles]::RoundtripKind) } catch { $lastSync = $null }
        }
    }
    if (-not $Force -and $lastSync -ne $null) {
        $ageHours = ((Get-Date) - $lastSync.ToLocalTime()).TotalHours
        if ($ageHours -lt $autoHours) {
            $result.SkippedReason = "within-window"
            $result.Ok = $localInstalled
            if (-not $localInstalled) {
                $result.Error = "catalog cache is incomplete and the last sync is still inside autoSyncHours"
            }
            $result.Status = Get-Poe1CnTranslateStatus -Root $Root -Config $configData
            return $result
        }
    }

    # Make sure curl.exe exists before touching the network.
    try {
        [void](Get-Poe1CnCurlExePath)
    } catch {
        $result.Error = $_.Exception.Message
        $result.Ok = $localInstalled
        $result.Status = Get-Poe1CnTranslateStatus -Root $Root -Config $configData
        return $result
    }

    if (-not [IO.Directory]::Exists($paths.CatalogDir)) {
        [void][IO.Directory]::CreateDirectory($paths.CatalogDir)
    }

    $nowIso = Get-Poe1CnNowIso
    $updated = 0
    $notModified = 0
    $contacted = $false
    $errorMessages = [System.Collections.ArrayList]::new()

    foreach ($name in $script:Poe1CnCatalogNames) {
        $url = ""
        if ($urls -ne $null) { $url = [string](Get-Poe1CnProp -Object $urls -Path $name) }
        if ([string]::IsNullOrWhiteSpace($url)) {
            [void]$errorMessages.Add($name + ": no catalog URL configured")
            continue
        }
        $urlSchemeOk = $false
        try {
            $uri = [Uri]$url
            if ($uri.Scheme -eq "http" -or $uri.Scheme -eq "https") { $urlSchemeOk = $true }
        } catch {
            $urlSchemeOk = $false
        }
        if (-not $urlSchemeOk) {
            [void]$errorMessages.Add($name + ": invalid catalog URL")
            continue
        }
        $finalPath = [IO.Path]::Combine($paths.CatalogDir, $name + ".json")
        $bodyTmp = [IO.Path]::Combine($paths.CatalogDir, ".tmp-" + $name + ".body")
        $hdrTmp = [IO.Path]::Combine($paths.CatalogDir, ".tmp-" + $name + ".headers")
        $ifModifiedSince = ""
        $existing = Get-Poe1CnCatalogMetaFileEntry -Meta $meta -Name $name
        if ($existing -ne $null) {
            if ($existing -is [System.Collections.IDictionary]) {
                if ($existing.Contains("lastModified")) { $ifModifiedSince = [string]$existing["lastModified"] }
            }
        }
        if ([string]::IsNullOrEmpty($ifModifiedSince) -and [IO.File]::Exists($finalPath)) {
            # Fall back to the file's own timestamp so servers that honour
            # If-Modified-Since can still answer 304 after a lost meta file.
            try {
                $localInfo = New-Object IO.FileInfo($finalPath)
                $ifModifiedSince = $localInfo.LastWriteTimeUtc.ToString("r")
            } catch {
                $ifModifiedSince = ""
            }
        }
        $response = Invoke-Poe1CnCatalogGet -Url $url -UserAgent $userAgent -TimeoutSec $timeoutSec -IfModifiedSince $ifModifiedSince -BodyPath $bodyTmp -HeaderPath $hdrTmp
        $requestedAt = Get-Poe1CnNowIso
        if ($response.Error -ne $null -and $response.Error.Length -gt 0) {
            [void]$errorMessages.Add($name + ": " + $response.Error)
            foreach ($tmp in @($bodyTmp, $hdrTmp)) { try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { } }
            continue
        }
        $contacted = $true
        $status = [int]$response.Status
        if ($status -eq 304) {
            $notModified++
            if ($meta -eq $null) { $meta = New-Object System.Collections.Hashtable; $meta["schema"] = $script:Poe1CnCatalogMetaSchema; $meta["files"] = @{} }
            if (-not $meta.Contains("files") -or -not ($meta["files"] -is [System.Collections.IDictionary])) { $meta["files"] = @{} }
            $files = $meta["files"]
            $entry = Get-Poe1CnCatalogMetaFileEntry -Meta $meta -Name $name
            if ($entry -eq $null -or -not ($entry -is [System.Collections.IDictionary])) { $entry = @{} }
            $entry["url"] = $url
            $entry["status"] = 304
            $entry["fetchedAt"] = $requestedAt
            if (-not [string]::IsNullOrEmpty($ifModifiedSince)) { $entry["lastModified"] = $ifModifiedSince }
            if ($response.LastModified.Length -gt 0) { $entry["lastModified"] = $response.LastModified }
            if (-not $entry.Contains("sha256") -and [IO.File]::Exists($finalPath)) {
                $entry["sha256"] = Get-Poe1CnSha256File -Path $finalPath
                $entry["bytes"] = (New-Object IO.FileInfo($finalPath)).Length
            }
            $files[$name] = $entry
            foreach ($tmp in @($bodyTmp, $hdrTmp)) { try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { } }
            continue
        }
        if ($status -eq 200) {
            $valid = Test-Poe1CnCatalogBodyLooksValid -Path $bodyTmp
            $entryCount = 0
            if ($valid) {
                try {
                    $bodyText = [IO.File]::ReadAllText($bodyTmp, [Text.Encoding]::UTF8)
                    $bodyData = ConvertFrom-Poe1CnJsonText -Text $bodyText
                    if ($bodyData -eq $null) { $valid = $false }
                    else { $entryCount = Get-Poe1CnCatalogEntryCount -Data $bodyData -Name $name }
                } catch {
                    $valid = $false
                }
            }
            if (-not $valid) {
                [void]$errorMessages.Add($name + ": response body is not a valid catalog JSON")
                foreach ($tmp in @($bodyTmp, $hdrTmp)) { try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { } }
                continue
            }
            $sha = Get-Poe1CnSha256File -Path $bodyTmp
            $bytes = (New-Object IO.FileInfo($bodyTmp)).Length
            [IO.File]::Copy($bodyTmp, $finalPath, $true)
            try { [IO.File]::Delete($bodyTmp) } catch { }
            try { [IO.File]::Delete($hdrTmp) } catch { }
            $updated++
            if ($meta -eq $null) { $meta = New-Object System.Collections.Hashtable; $meta["schema"] = $script:Poe1CnCatalogMetaSchema; $meta["files"] = @{} }
            if (-not $meta.Contains("files") -or -not ($meta["files"] -is [System.Collections.IDictionary])) { $meta["files"] = @{} }
            $files = $meta["files"]
            $entry = @{
                url          = $url
                status       = 200
                fetchedAt    = $requestedAt
                lastModified = $response.LastModified
                sha256       = $sha
                bytes        = $bytes
                entries      = $entryCount
            }
            $files[$name] = $entry
            continue
        }
        # Any other status: keep the local copy, surface the failure.
        [void]$errorMessages.Add($name + ": unexpected HTTP status " + $status)
        foreach ($tmp in @($bodyTmp, $hdrTmp)) { try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { } }
    }

    $result.Updated = $updated
    $result.NotModified = $notModified
    $result.Synced = $contacted
    if ($contacted) {
        if ($meta -eq $null) { $meta = New-Object System.Collections.Hashtable; $meta["schema"] = $script:Poe1CnCatalogMetaSchema; $meta["files"] = @{} }
        $meta["schema"] = $script:Poe1CnCatalogMetaSchema
        if (-not $meta.Contains("files") -or -not ($meta["files"] -is [System.Collections.IDictionary])) { $meta["files"] = @{} }
        $meta["fetchedAt"] = $nowIso
        try {
            Write-Poe1CnCatalogMeta -Root $Root -Meta $meta
        } catch {
            [void]$errorMessages.Add("failed to write catalog meta: " + $_.Exception.Message)
        }
    }
    if ($errorMessages.Count -gt 0) {
        $result.Error = ($errorMessages -join "; ")
    }
    $installedAfter = $true
    foreach ($name in $script:Poe1CnCatalogNames) {
        $resolvedAfter = Resolve-Poe1CnCatalogFile -Root $Root -Name $name
        if ($resolvedAfter.Source -ne "cache") { $installedAfter = $false }
    }
    $result.Ok = $installedAfter
    $result.Status = Get-Poe1CnTranslateStatus -Root $Root -Config $configData
    try {
        Write-Poe1CnLog -Root $Root -Message ("translate sync: updated=" + $updated + " notModified=" + $notModified + " ok=" + $result.Ok) -NoConsole
    } catch { }
    return $result
}

# ---------------------------------------------------------------------------
# Get-Poe1CnTranslateStatus
# ---------------------------------------------------------------------------

function Get-Poe1CnTranslateStatus {
    <#
    .SYNOPSIS
        Translation layer status for the GUI / CLI (CONTRACT section 16).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config
    )
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    try { [void](Flush-Poe1CnUnknownBuffer -Root $Root) } catch { }
    $configData = Get-Poe1CnTranslateConfig -Root $Root -Config $Config
    $meta = Read-Poe1CnCatalogMeta -Root $Root

    $installed = $true
    $sources = [System.Collections.ArrayList]::new()
    $hashes = [System.Collections.ArrayList]::new()
    $sourceKinds = [System.Collections.ArrayList]::new()
    foreach ($name in $script:Poe1CnCatalogNames) {
        $resolved = Resolve-Poe1CnCatalogFile -Root $Root -Name $name
        if (-not $resolved.Exists) {
            $installed = $false
            [void]$sources.Add($name + "=missing")
            [void]$sourceKinds.Add("none")
            continue
        }
        [void]$sources.Add($name + "=" + $resolved.Source)
        [void]$sourceKinds.Add($resolved.Source)
        $sha = ""
        $entry = Get-Poe1CnCatalogMetaFileEntry -Meta $meta -Name $name
        if ($entry -ne $null -and $entry -is [System.Collections.IDictionary] -and $resolved.Source -eq "cache") {
            if ($entry.Contains("sha256")) { $sha = [string]$entry["sha256"] }
        }
        if ([string]::IsNullOrEmpty($sha)) {
            try { $sha = Get-Poe1CnSha256File -Path $resolved.Path } catch { $sha = "" }
        }
        [void]$hashes.Add($name + "=" + $sha)
    }
    $catalogHash = $null
    if ($hashes.Count -gt 0) {
        $catalogHash = Get-Poe1CnSha256 -Text ($hashes -join ";")
        if ($hashes.Count -ne 3 -or -not $installed) { $catalogHash = $null }
    }

    $syncedAt = $null
    $staleHours = $null
    if ($meta -ne $null -and $meta.Contains("fetchedAt")) {
        $rawSync = [string]$meta["fetchedAt"]
        if ($rawSync.Length -gt 0) {
            try {
                $syncedAt = $rawSync
                $syncDate = [DateTime]::Parse($rawSync, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)
                $staleHours = [math]::Round(((Get-Date) - $syncDate.ToLocalTime()).TotalHours, 1)
            } catch {
                $syncedAt = $null
                $staleHours = $null
            }
        }
    }

    $counts = @{ items = 0; stats = 0; static = 0 }
    if ($meta -ne $null -and $meta.Contains("files") -and $meta["files"] -is [System.Collections.IDictionary]) {
        foreach ($name in $script:Poe1CnCatalogNames) {
            $entry = Get-Poe1CnCatalogMetaFileEntry -Meta $meta -Name $name
            if ($entry -ne $null -and $entry -is [System.Collections.IDictionary] -and $entry.Contains("entries")) {
                try { $counts[$name] = [int]$entry["entries"] } catch { $counts[$name] = 0 }
            }
        }
    }

    $csvDir = Get-Poe1CnTranslateCsvDir -Config $configData
    $csvOk = $false
    $csvFiles = 0
    if ($csvDir.Length -gt 0 -and [IO.Directory]::Exists($csvDir)) {
        $csvOk = $true
        foreach ($name in $script:Poe1CnRequiredCsvNames) {
            if ([IO.File]::Exists([IO.Path]::Combine($csvDir, $name))) { $csvFiles++ } else { $csvOk = $false }
        }
    }

    $unknownCount = 0
    if ([IO.File]::Exists($paths.UnknownPath)) {
        try {
            $unknownLines = [IO.File]::ReadAllLines($paths.UnknownPath, [Text.Encoding]::UTF8)
            foreach ($line in $unknownLines) { if ($line.Trim().Length -gt 0) { $unknownCount++ } }
        } catch {
            $unknownCount = 0
        }
    }

    $status = @{
        Installed    = $installed
        SyncedAt     = $syncedAt
        StaleHours   = $staleHours
        ItemsCount   = $counts["items"]
        StatsCount   = $counts["stats"]
        StaticCount  = $counts["static"]
        CsvDir       = $csvDir
        CsvOk        = $csvOk
        CsvFileCount = $csvFiles
        UnknownCount = $unknownCount
        CatalogHash  = $catalogHash
        CatalogSource = ($sourceKinds -join ",")
        CatalogMetaPath = $paths.MetaPath
        CacheDir     = $paths.CacheDir
    }
    return $status
}

# ---------------------------------------------------------------------------
# English stat template source (offline PoB data / optional intl JSON)
# ---------------------------------------------------------------------------

function Resolve-Poe1CnIntlTemplateSource {
    <#
    .SYNOPSIS
        Decide where the English stat templates come from:
        intl stats JSON (if dropped locally) > PoB TradeSiteStats.lua > none.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, $Config)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $translateCfg = Get-Poe1CnTranslateCfgValue -Config $Config -Path "translate" -Default $null
    $candidates = [System.Collections.ArrayList]::new()
    $cfgJson = [string](Get-Poe1CnTranslateCfgValue -Config $translateCfg -Path "intlStatsJson" -Default "")
    if ($cfgJson.Length -gt 0) { [void]$candidates.Add(@{ Kind = "json"; Path = $cfgJson }) }
    [void]$candidates.Add(@{ Kind = "json"; Path = [IO.Path]::Combine($paths.CatalogDir, "intl-stats.json") })
    $cfgLua = [string](Get-Poe1CnTranslateCfgValue -Config $translateCfg -Path "intlStatsLua" -Default "")
    if ($cfgLua.Length -gt 0) { [void]$candidates.Add(@{ Kind = "lua"; Path = $cfgLua }) }
    [void]$candidates.Add(@{ Kind = "lua"; Path = $script:Poe1CnDefaultTradeSiteStatsLua })
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrEmpty($candidate.Path)) { continue }
        if (-not [IO.File]::Exists($candidate.Path)) { continue }
        $info = New-Object IO.FileInfo($candidate.Path)
        return @{
            Kind  = $candidate.Kind
            Path  = $candidate.Path
            Bytes = $info.Length
            Ticks = $info.LastWriteTimeUtc.Ticks
        }
    }
    return @{ Kind = "none"; Path = ""; Bytes = 0; Ticks = 0 }
}

function Read-Poe1CnIntlStatTemplates {
    <#
    .SYNOPSIS
        Read stat id -> English template from intl stats JSON or PoB lua data.
    #>
    [CmdletBinding()]
    param($Source)
    $map = @{}
    if ($Source -eq $null) { return $map }
    $kind = [string]$Source.Kind
    $path = [string]$Source.Path
    if ($kind -eq "json" -and [IO.File]::Exists($path)) {
        $data = $null
        try { $data = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)) } catch { $data = $null }
        if ($data -ne $null) {
            $groups = Get-Poe1CnProp -Object $data -Path "result"
            if ($groups -ne $null) {
                foreach ($group in @($groups)) {
                    $entries = Get-Poe1CnProp -Object $group -Path "entries"
                    if ($entries -eq $null) { continue }
                    foreach ($entry in @($entries)) {
                        $id = [string](Get-Poe1CnProp -Object $entry -Path "id")
                        $text = [string](Get-Poe1CnProp -Object $entry -Path "text")
                        if ($id.Length -gt 0 -and $text.Length -gt 0) { $map[$id] = $text }
                    }
                }
            }
        }
        return $map
    }
    if ($kind -eq "lua" -and [IO.File]::Exists($path)) {
        $text = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
        $blockRe = New-Object System.Text.RegularExpressions.Regex('"id"\] = "([^"]+)",\s*\r?\n\s*\["text"\] = "([^"]*)"')
        foreach ($m in $blockRe.Matches($text)) {
            $map[$m.Groups[1].Value] = $m.Groups[2].Value
        }
        return $map
    }
    return $map
}

# ---------------------------------------------------------------------------
# Translation table build / cache
# ---------------------------------------------------------------------------

function Add-Poe1CnStatCandidate {
    <#
    .SYNOPSIS
        Register one CN skeleton -> stat id candidate plus its EN render pattern.
    .DESCRIPTION
        StatIdByCn values are packed strings: "<type>|<id>" entries joined with
        [char]1. That keeps the disk cache small and loads fast (see the text-map
        cache reader) while preserving candidate order for conversion.
    #>
    param($Table, [string]$Skeleton, [string]$Id, [string]$Type, [string]$EnPattern)
    if ($Skeleton.Length -eq 0) { return }
    if ($EnPattern.Length -eq 0) { return }
    $entry = $Type + "|" + $Id
    if ($Table.StatIdByCn.ContainsKey($Skeleton)) {
        $Table.StatIdByCn[$Skeleton] = [string]$Table.StatIdByCn[$Skeleton] + [string][char]1 + $entry
    } else {
        $Table.StatIdByCn[$Skeleton] = $entry
    }
    $Table.StatTemplateByEn[$Id] = $EnPattern
}

function New-Poe1CnTranslationTable {
    <#
    .SYNOPSIS
        Build the full CN->EN translation table from catalog + CSV + templates.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config,
        $Signature
    )
    [void](Initialize-Poe1CnTranslateNative)
    $native = $script:Poe1CnTranslateNativeReady
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $table = @{
        Schema            = $script:Poe1CnTranslateTableSchema
        BaseMap           = @{}
        UniqueMap         = @{}
        GemMap            = @{}
        StatIdByCn        = @{}
        StatTemplateByEn  = @{}
        Meta              = @{}
    }
    $warnings = [System.Collections.ArrayList]::new()
    $csvDir = Get-Poe1CnTranslateCsvDir -Config $Config
    $csvPairs = 0
    $baseConflicts = 0
    $uniqueConflicts = 0

    # ---- 1) base / unique / gem maps from the PoeCharm CSVs ----
    foreach ($name in $script:Poe1CnBaseCsvNames) {
        $path = [IO.Path]::Combine($csvDir, $name)
        if (-not [IO.File]::Exists($path)) { [void]$warnings.Add("missing csv: " + $name); continue }
        $pairs = Read-Poe1CnTranslateCsvPairs -Path $path
        foreach ($pair in $pairs) {
            $csvPairs++
            $key = [Poe1CnTranslateNative]::Normalize($pair.Cn)
            if ($key.Length -eq 0) { continue }
            if ($table.BaseMap.ContainsKey($key)) {
                if ($table.BaseMap[$key] -ne $pair.En) { $baseConflicts++ }
            } else {
                $table.BaseMap[$key] = $pair.En
            }
            $rawKey = $pair.Cn.Trim()
            if ($rawKey.Length -gt 0 -and $rawKey -cne $key -and -not $table.BaseMap.ContainsKey($rawKey)) {
                $table.BaseMap[$rawKey] = $pair.En
            }
        }
    }
    $uniquePath = [IO.Path]::Combine($csvDir, $script:Poe1CnUniqueCsvName)
    if ([IO.File]::Exists($uniquePath)) {
        $pairs = Read-Poe1CnTranslateCsvPairs -Path $uniquePath
        foreach ($pair in $pairs) {
            $csvPairs++
            $key = [Poe1CnTranslateNative]::Normalize($pair.Cn)
            if ($key.Length -eq 0) { continue }
            if ($table.UniqueMap.ContainsKey($key)) {
                if ($table.UniqueMap[$key] -ne $pair.En) { $uniqueConflicts++ }
            } else {
                $table.UniqueMap[$key] = $pair.En
            }
            $rawKey = $pair.Cn.Trim()
            if ($rawKey.Length -gt 0 -and $rawKey -cne $key -and -not $table.UniqueMap.ContainsKey($rawKey)) {
                $table.UniqueMap[$rawKey] = $pair.En
            }
        }
    } else {
        [void]$warnings.Add("missing csv: " + $script:Poe1CnUniqueCsvName)
    }
    $fullSupportSuffix = [string][char]0xFF08 + [char]0x8F85 + [string][char]0xFF09
    $fullAwakenedSuffix = [string][char]0xFF08 + [char]0x5F3A + [char]0x8F85 + [string][char]0xFF09
    $supportSuffix = [string][char]40 + [char]0x8F85 + [string][char]41
    $awakenedSuffix = [string][char]40 + [char]0x5F3A + [char]0x8F85 + [string][char]41
    foreach ($name in $script:Poe1CnGemCsvNames) {
        $path = [IO.Path]::Combine($csvDir, $name)
        if (-not [IO.File]::Exists($path)) { [void]$warnings.Add("missing csv: " + $name); continue }
        $pairs = Read-Poe1CnTranslateCsvPairs -Path $path
        foreach ($pair in $pairs) {
            $csvPairs++
            $key = [Poe1CnTranslateNative]::Normalize($pair.Cn)
            if ($key.Length -eq 0) { continue }
            if (-not $table.GemMap.ContainsKey($key)) { $table.GemMap[$key] = $pair.En }
            $strippedKey = $key
            if ($strippedKey.EndsWith($awakenedSuffix)) {
                $strippedKey = $strippedKey.Substring(0, $strippedKey.Length - $awakenedSuffix.Length)
            } elseif ($strippedKey.EndsWith($supportSuffix)) {
                $strippedKey = $strippedKey.Substring(0, $strippedKey.Length - $supportSuffix.Length)
            }
            $strippedKey = $strippedKey.Trim()
            if ($strippedKey.Length -gt 0 -and $strippedKey -ne $key -and -not $table.GemMap.ContainsKey($strippedKey)) {
                $table.GemMap[$strippedKey] = $pair.En
            }
            $rawKey = $pair.Cn.Trim()
            if ($rawKey.Length -gt 0 -and $rawKey -cne $key -and -not $table.GemMap.ContainsKey($rawKey)) {
                $table.GemMap[$rawKey] = $pair.En
            }
            $rawStripped = $rawKey
            if ($rawStripped.EndsWith($fullAwakenedSuffix)) {
                $rawStripped = $rawStripped.Substring(0, $rawStripped.Length - $fullAwakenedSuffix.Length)
            } elseif ($rawStripped.EndsWith($fullSupportSuffix)) {
                $rawStripped = $rawStripped.Substring(0, $rawStripped.Length - $fullSupportSuffix.Length)
            }
            $rawStripped = $rawStripped.Trim()
            if ($rawStripped.Length -gt 0 -and $rawStripped -cne $rawKey -and -not $table.GemMap.ContainsKey($rawStripped)) {
                $table.GemMap[$rawStripped] = $pair.En
            }
        }
    }

    # ---- 2) official CN stats <-> EN templates (exact join by stat id) ----
    $enTemplates = @{}
    $templateSource = Resolve-Poe1CnIntlTemplateSource -Root $Root -Config $Config
    if ($templateSource.Kind -ne "none") { $enTemplates = Read-Poe1CnIntlStatTemplates -Source $templateSource }
    if ($enTemplates.Count -eq 0) {
        [void]$warnings.Add("no English stat template source available (PoB TradeSiteStats.lua missing)")
    }
    $officialCount = 0
    $officialJoined = 0
    $officialMissingEn = 0
    $cnStatsResolved = Resolve-Poe1CnCatalogFile -Root $Root -Name "stats"
    if ($cnStatsResolved.Exists) {
        $cnStatsData = $null
        try { $cnStatsData = ConvertFrom-Poe1CnJsonText -Text ([IO.File]::ReadAllText($cnStatsResolved.Path, [Text.Encoding]::UTF8)) } catch { $cnStatsData = $null }
        if ($cnStatsData -ne $null) {
            $groups = Get-Poe1CnProp -Object $cnStatsData -Path "result"
            if ($groups -ne $null) {
                $idList = [System.Collections.ArrayList]::new()
                $cnList = [System.Collections.ArrayList]::new()
                $enList = [System.Collections.ArrayList]::new()
                $typeList = [System.Collections.ArrayList]::new()
                foreach ($group in @($groups)) {
                    $type = [string]$group.id
                    if ($type -eq "pseudo") { continue }
                    $entries = $group.entries
                    if ($entries -eq $null) { continue }
                    foreach ($entry in @($entries)) {
                        $id = [string]$entry.id
                        $cnText = [string]$entry.text
                        if ($id.Length -eq 0 -or $cnText.Length -eq 0) { continue }
                        $officialCount++
                        $enText = ""
                        if ($enTemplates.ContainsKey($id)) { $enText = [string]$enTemplates[$id] }
                        if ($enText.Length -eq 0) { $officialMissingEn++; continue }
                        [void]$idList.Add($id)
                        [void]$typeList.Add($type)
                        [void]$cnList.Add($cnText)
                        [void]$enList.Add($enText)
                    }
                }
                if ($idList.Count -gt 0) {
                    $paired = [Poe1CnTranslateNative]::BuildSkeletons([string[]]$cnList.ToArray(), [string[]]$enList.ToArray())
                    $pairIndex = 0
                    $pairCount = $paired.Length / 2
                    for ($pi = 0; $pi -lt $pairCount; $pi++) {
                        $cnSkeleton = [string]$paired[$pairIndex]
                        $enPattern = [string]$paired[$pairIndex + 1]
                        $pairIndex += 2
                        if ($cnSkeleton.Length -eq 0) { continue }
                        $statId = [string]$idList[$pi]
                        $statType = [string]$typeList[$pi]
                        $entry = $statType + "|" + $statId
                        if ($table.StatIdByCn.ContainsKey($cnSkeleton)) {
                            $table.StatIdByCn[$cnSkeleton] = [string]$table.StatIdByCn[$cnSkeleton] + [string][char]1 + $entry
                        } else {
                            $table.StatIdByCn[$cnSkeleton] = $entry
                        }
                        $table.StatTemplateByEn[$statId] = $enPattern
                        $officialJoined++
                    }
                }
            }
        } else {
            [void]$warnings.Add("failed to parse CN stats catalog")
        }
    } else {
        [void]$warnings.Add("CN stats catalog missing (sync never ran and no probe seed)")
    }

    # ---- 3) custom CN/EN mod pairs (flask / utility / ambiguity overrides) ----
    $ruleData = Get-Poe1CnTranslateB64Data
    $customCount = 0
    $customIndex = 0
    foreach ($pair in $ruleData.CustomPairs) {
        $customIndex++
        $cnParts = Get-Poe1CnTranslateTokenizeResult -Text $pair.Cn
        $enParts = Get-Poe1CnTranslateTokenizeResult -Text $pair.En
        if ($cnParts.Skeleton.Length -eq 0 -or $enParts.Skeleton.Length -eq 0) { continue }
        $customId = "custom:" + $customIndex
        $entry = "custom|" + $customId
        if ($table.StatIdByCn.ContainsKey($cnParts.Skeleton)) {
            $table.StatIdByCn[$cnParts.Skeleton] = [string]$table.StatIdByCn[$cnParts.Skeleton] + [string][char]1 + $entry
        } else {
            $table.StatIdByCn[$cnParts.Skeleton] = $entry
        }
        $table.StatTemplateByEn[$customId] = $enParts.Skeleton
        $customCount++
    }

    # ---- 4) statDescriptions.csv fallback (batched skeleton build) ----
    $sdPath = [IO.Path]::Combine($csvDir, $script:Poe1CnStatDescCsvName)
    $sdPairsRead = 0
    $sdAdded = 0
    $sdSkippedOfficial = 0
    if ([IO.File]::Exists($sdPath)) {
        $sdText = [IO.File]::ReadAllText($sdPath, [Text.Encoding]::UTF8)
        if ($sdText.Length -gt 0 -and $sdText[0] -eq [char]0xFEFF) { $sdText = $sdText.Substring(1) }
        $sdFlat = [Poe1CnTranslateNative]::SplitCsvText($sdText)
        $sdPairsRead = $sdFlat.Length / 2
        $sdPaired = [Poe1CnTranslateNative]::BuildSkeletonsFromFlat($sdFlat)
        $sdRowIndex = 0
        $sdPairIndex = 0
        $sdPairCount = $sdPaired.Length / 2
        for ($si = 0; $si -lt $sdPairCount; $si++) {
            $sdRowIndex++
            $cnSkeleton = [string]$sdPaired[$sdPairIndex]
            $enPattern = [string]$sdPaired[$sdPairIndex + 1]
            $sdPairIndex += 2
            if ($cnSkeleton.Length -eq 0) { continue }
            if ($table.StatIdByCn.ContainsKey($cnSkeleton)) { $sdSkippedOfficial++; continue }
            $sdId = "sd:" + $sdRowIndex
            $table.StatIdByCn[$cnSkeleton] = "description|" + $sdId
            $table.StatTemplateByEn[$sdId] = $enPattern
            $sdAdded++
        }
    } else {
        [void]$warnings.Add("missing csv: " + $script:Poe1CnStatDescCsvName)
    }

    $sw.Stop()
    $catalogSource = ""
    foreach ($name in $script:Poe1CnCatalogNames) {
        $resolved = Resolve-Poe1CnCatalogFile -Root $Root -Name $name
        $catalogSource += $name + "=" + $resolved.Source + ";"
    }
    $table.Meta = @{
        Schema                 = $script:Poe1CnTranslateTableSchema
        RulesVersion           = $script:Poe1CnTranslateRulesVersion
        BuiltAt                = Get-Poe1CnNowIso
        Root                   = [IO.Path]::GetFullPath($Root)
        CsvDir                 = $csvDir
        CatalogSource          = $catalogSource
        CatalogSignature       = $Signature.Hash
        TemplateSourceKind     = [string]$templateSource.Kind
        TemplateSourcePath     = [string]$templateSource.Path
        BaseMapCount           = $table.BaseMap.Count
        BaseConflicts          = $baseConflicts
        UniqueMapCount         = $table.UniqueMap.Count
        UniqueConflicts        = $uniqueConflicts
        GemMapCount            = $table.GemMap.Count
        CsvPairs               = $csvPairs
        OfficialStatCount      = $officialCount
        OfficialJoinedCount    = $officialJoined
        OfficialMissingEnCount = $officialMissingEn
        StatIdByCnCount        = $table.StatIdByCn.Count
        StatTemplateByEnCount  = $table.StatTemplateByEn.Count
        StatDescriptionPairs   = $sdPairsRead
        StatDescriptionAdded   = $sdAdded
        StatDescriptionSkipped = $sdSkippedOfficial
        CustomPairCount        = $customCount
        BuildMs                = [int]$sw.ElapsedMilliseconds
        CacheHit               = $false
        Warnings               = @($warnings)
    }
    return $table
}
function Get-Poe1CnTranslateTableSignature {
    <#
    .SYNOPSIS
        Fingerprint of every input the translation table is built from.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, $Config)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $csvDir = Get-Poe1CnTranslateCsvDir -Config $Config
    $parts = [System.Collections.ArrayList]::new()
    [void]$parts.Add("schema=" + $script:Poe1CnTranslateTableSchema)
    [void]$parts.Add("rules=" + $script:Poe1CnTranslateRulesVersion)
    if ($script:Poe1CnTranslateModulePath.Length -gt 0 -and [IO.File]::Exists($script:Poe1CnTranslateModulePath)) {
        $moduleInfo = New-Object IO.FileInfo($script:Poe1CnTranslateModulePath)
        [void]$parts.Add("module=" + $moduleInfo.Length + "|" + $moduleInfo.LastWriteTimeUtc.Ticks)
    }
    [void]$parts.Add("csvdir=" + $csvDir)
    foreach ($name in $script:Poe1CnCatalogNames) {
        $resolved = Resolve-Poe1CnCatalogFile -Root $Root -Name $name
        [void]$parts.Add($name + "=" + $resolved.Path + "|" + $resolved.Bytes + "|" + $resolved.Ticks + "|" + $resolved.Source)
    }
    [void]$parts.Add("csv=" + (Get-Poe1CnTranslateCsvSignature -CsvDir $csvDir))
    $templateSource = Resolve-Poe1CnIntlTemplateSource -Root $Root -Config $Config
    [void]$parts.Add("templates=" + [string]$templateSource.Kind + "|" + [string]$templateSource.Path + "|" + $templateSource.Bytes + "|" + $templateSource.Ticks)
    $signatureText = ($parts -join "`n")
    return @{ Hash = Get-Poe1CnSha256 -Text $signatureText; Text = $signatureText }
}

function Write-Poe1CnTranslateCacheMap {
    <#
    .SYNOPSIS
        Write one hashtable to a flat text cache file ("key=value" lines).
    #>
    param([string]$Path, $Map)
    if ($script:Poe1CnTranslateNativeReady) {
        $text = [Poe1CnTranslateNative]::BuildCacheMapText($Map)
        [IO.File]::WriteAllText($Path, $text, (New-Object System.Text.UTF8Encoding($false)))
        return
    }
    $sb = [System.Text.StringBuilder]::new()
    $useTsv = $false
    foreach ($key in $Map.Keys) {
        $keyText = [string]$key
        if ($keyText.Length -eq 0) { continue }
        if ($keyText.IndexOf([char]'=') -ge 0 -or $keyText.IndexOf([char]9) -ge 0 -or
            $keyText.IndexOf([char]"`n") -ge 0 -or $keyText.IndexOf([char]"`r") -ge 0 -or
            $keyText[0] -eq [char]'#') {
            $useTsv = $true
            break
        }
    }
    if ($useTsv) {
        foreach ($key in $Map.Keys) {
            $keyText = [string]$key
            if ($keyText.Length -eq 0) { continue }
            [void]$sb.Append($keyText).Append([char]9).Append([string]$Map[$key]).Append([char]10)
        }
    } else {
        foreach ($key in $Map.Keys) {
            $keyText = [string]$key
            if ($keyText.Length -eq 0) { continue }
            $value = [string]$Map[$key]
            $escaped = $value.Replace("\", "\\")
            [void]$sb.Append($keyText).Append([char]'=').Append($escaped).Append([char]10)
        }
    }
    [IO.File]::WriteAllText($Path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

function Read-Poe1CnTranslateCacheMap {
    <#
    .SYNOPSIS
        Load one flat text cache map written by Write-Poe1CnTranslateCacheMap.
    #>
    param([string]$Path)
    $map = @{}
    if (-not [IO.File]::Exists($Path)) { return $map }
    $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    if ($text.Length -eq 0) { return $map }
    if ($script:Poe1CnTranslateNativeReady) {
        $parsed = [Poe1CnTranslateNative]::ParseCacheMapText($text)
        foreach ($key in $parsed.Keys) { $map[[string]$key] = [string]$parsed[$key] }
        return $map
    }
    if ($text.IndexOf([char]9) -ge 0) {
        foreach ($line in ($text -split "\r?\n")) {
            if ($line.Length -eq 0) { continue }
            $tab = $line.IndexOf([char]9)
            if ($tab -lt 1) { continue }
            $map[$line.Substring(0, $tab)] = $line.Substring($tab + 1)
        }
        return $map
    }
    try {
        $parsed = ConvertFrom-StringData -StringData $text
        foreach ($key in $parsed.Keys) { $map[[string]$key] = [string]$parsed[$key] }
        return $map
    } catch {
        foreach ($line in ($text -split "\r?\n")) {
            if ($line.Length -eq 0) { continue }
            $eq = $line.IndexOf([char]'=')
            if ($eq -lt 1) { continue }
            $map[$line.Substring(0, $eq)] = $line.Substring($eq + 1)
        }
        return $map
    }
}
function Read-Poe1CnTranslationTableCache {
    <#
    .SYNOPSIS
        Load the cached table when the fingerprint still matches (<2s budget).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Signature)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $metaPath = [IO.Path]::Combine($paths.CacheDir, "table-meta.json")
    $meta = Read-Poe1CnTranslateJsonFile -Path $metaPath
    if ($meta -eq $null) { return $null }
    if ([string]$meta["schema"] -ne $script:Poe1CnTranslateTableSchema) { return $null }
    if ([string]$meta["format"] -ne "textmap-1") { return $null }
    if ([string]$meta["signature"] -ne $Signature.Hash) { return $null }
    $fileNames = @("base.txt", "unique.txt", "gem.txt", "stats.txt", "templates.txt")
    $filePaths = @{}
    foreach ($name in $fileNames) {
        $filePath = [IO.Path]::Combine($paths.CacheDir, $name)
        if (-not [IO.File]::Exists($filePath)) { return $null }
        $filePaths[$name] = $filePath
    }
    $table = @{
        Schema           = $script:Poe1CnTranslateTableSchema
        BaseMap          = (Read-Poe1CnTranslateCacheMap -Path $filePaths["base.txt"])
        UniqueMap        = (Read-Poe1CnTranslateCacheMap -Path $filePaths["unique.txt"])
        GemMap           = (Read-Poe1CnTranslateCacheMap -Path $filePaths["gem.txt"])
        StatIdByCn       = (Read-Poe1CnTranslateCacheMap -Path $filePaths["stats.txt"])
        StatTemplateByEn = (Read-Poe1CnTranslateCacheMap -Path $filePaths["templates.txt"])
        Meta             = @{}
    }
    if ($meta.Contains("meta") -and ($meta["meta"] -is [System.Collections.IDictionary])) {
        $table.Meta = $meta["meta"]
    }
    $table.Meta["CacheHit"] = $true
    $table.Meta["CacheLoadMs"] = 0
    return $table
}

function Write-Poe1CnTranslationTableCache {
    <#
    .SYNOPSIS
        Persist the built table as compact flat text maps (best effort).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Signature, $Table)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    try {
        if (-not [IO.Directory]::Exists($paths.CacheDir)) {
            [void][IO.Directory]::CreateDirectory($paths.CacheDir)
        }
        Write-Poe1CnTranslateCacheMap -Path ([IO.Path]::Combine($paths.CacheDir, "base.txt")) -Map $Table.BaseMap
        Write-Poe1CnTranslateCacheMap -Path ([IO.Path]::Combine($paths.CacheDir, "unique.txt")) -Map $Table.UniqueMap
        Write-Poe1CnTranslateCacheMap -Path ([IO.Path]::Combine($paths.CacheDir, "gem.txt")) -Map $Table.GemMap
        Write-Poe1CnTranslateCacheMap -Path ([IO.Path]::Combine($paths.CacheDir, "stats.txt")) -Map $Table.StatIdByCn
        Write-Poe1CnTranslateCacheMap -Path ([IO.Path]::Combine($paths.CacheDir, "templates.txt")) -Map $Table.StatTemplateByEn
        $meta = @{
            schema    = $script:Poe1CnTranslateTableSchema
            format    = "textmap-1"
            cache     = $script:Poe1CnTranslateCacheSchema
            signature = $Signature.Hash
            builtAt   = [string]$Table.Meta["BuiltAt"]
            counts    = @{
                base    = $Table.BaseMap.Count
                unique  = $Table.UniqueMap.Count
                gem     = $Table.GemMap.Count
                statId  = $Table.StatIdByCn.Count
                statTpl = $Table.StatTemplateByEn.Count
            }
            meta      = $Table.Meta
        }
        Write-Poe1CnTranslateJsonFile -Path ([IO.Path]::Combine($paths.CacheDir, "table-meta.json")) -Data $meta
        # remove the legacy large CliXml cache if a previous version wrote one
        foreach ($legacy in @("table-data.clixml", "table-data.clixml.tmp")) {
            $legacyPath = [IO.Path]::Combine($paths.CacheDir, $legacy)
            try { if ([IO.File]::Exists($legacyPath)) { [IO.File]::Delete($legacyPath) } } catch { }
        }
        return $true
    } catch {
        try { Write-Poe1CnLog -Root $Root -Level Warn -Message ("translate table cache write failed: " + $_.Exception.Message) -NoConsole } catch { }
        return $false
    }
}
function Initialize-Poe1CnTranslateHotPath {
    <#
    .SYNOPSIS
        Compile/warm the native renderer once per process so the first batch
        conversion does not pay the .NET JIT cost.
    #>
    param($Table)
    if (-not $script:Poe1CnTranslateNativeReady) { return }
    try {
        if (-not $Table.ContainsKey("__renderer")) {
            $Table["__renderer"] = [Poe1CnModRenderer]::new($Table.StatIdByCn, $Table.StatTemplateByEn)
        }
        [void]([Poe1CnTranslateNative]::Normalize("warmup"))
        [void]$Table["__renderer"].RenderBatch([string[]]@("warmup"), [string[]]@("explicit"))
        $warmItem = @{
            itemKey = "warmup"; rarity = "rare"; baseType = ""; typeLine = ""; name = ""; locationKind = "equipment"
            implicitMods = @(); explicitMods = @(); craftedMods = @(); fracturedMods = @(); utilityMods = @()
        }
        $script:Poe1CnTranslateSuppressRegistration = $true
        try {
            [void](ConvertTo-Poe1CnEnglishItem -Item $warmItem -Table $Table)
            $warmJson = '{"itemKey":"warmup","rarity":"rare","baseType":"","typeLine":"","name":"","locationKind":"equipment","implicitMods":[],"enchantMods":[],"explicitMods":["+28 intelligence"],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[]}'
            $warmJson2 = '{"itemKey":"warmup2","rarity":"unique","baseType":"","typeLine":"","name":"warm","locationKind":"equipment","implicitMods":[],"enchantMods":[],"explicitMods":[],"craftedMods":[],"fracturedMods":[],"utilityMods":[]}'
            $warmJson3 = '{"itemKey":"warmup3","rarity":"gem","baseType":"","typeLine":"warm","name":"","locationKind":"stash","implicitMods":[],"enchantMods":[],"explicitMods":["warm"],"craftedMods":[],"fracturedMods":[],"utilityMods":[]}'
            $warmJson4 = '{"itemKey":"warmup4","locationKind":"equipment","inventoryId":"BodyArmour","slot":"BodyArmour","x":0,"y":0,"name":"","typeLine":"","baseType":"","rarity":"rare","frameType":2,"ilvl":84,"corrupted":false,"identified":true,"mutated":false,"sockets":"W-W","links":2,"socketGroups":[{"group":0,"colours":["W","W"],"size":2}],"gems":[{"name":"g","typeLine":"g","support":true,"level":20,"quality":8,"socket":0,"colour":"I","modsText":["a"]}],"implicitMods":[],"enchantMods":[],"explicitMods":["+28 intelligence"],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[],"modsText":["+28 intelligence"],"properties":[{"name":"Quality","value":"+20%"}],"requirements":[{"name":"Level","value":"72"}],"stackSize":1,"flavourText":["a","b"],"rawPath":"raw/items.json","rawIndex":0}'
            $warmJson5 = '{"itemKey":"warmup5","locationKind":"stash","inventoryId":"Stash1","slot":null,"tabIndex":1,"tabName":"t","x":0,"y":0,"name":"","typeLine":"","baseType":"","rarity":"unique","frameType":3,"ilvl":84,"corrupted":false,"identified":true,"mutated":false,"sockets":"","links":0,"socketGroups":[],"gems":[],"implicitMods":[],"enchantMods":[],"explicitMods":["+28 intelligence"],"craftedMods":[],"fracturedMods":[],"utilityMods":[],"veiledMods":[],"desecratedMods":[],"modsText":[],"properties":[],"requirements":[],"stackSize":1,"flavourText":null,"rawPath":"raw/stash_tab_1.json","rawIndex":0}'
            foreach ($warmJsonText in @($warmJson, $warmJson2, $warmJson3, $warmJson4, $warmJson5)) {
                $warmObj = ConvertFrom-Poe1CnJsonText -Text $warmJsonText
                for ($wi = 0; $wi -lt 5; $wi++) { [void](ConvertTo-Poe1CnEnglishItem -Item $warmObj -Table $Table) }
            }
        } finally {
            $script:Poe1CnTranslateSuppressRegistration = $false
        }
    } catch { }
}
    try {
        # exercise the Chinese-text render/normalise paths once
        $warmKeys = @($Table.StatIdByCn.Keys)
        $warmCount = $warmKeys.Count
        if ($warmCount -gt 400) { $warmCount = 400 }
        $warmTexts = New-Object System.Collections.ArrayList
        $warmCats = New-Object System.Collections.ArrayList
        for ($wk = 0; $wk -lt $warmCount; $wk++) {
            [void]$warmTexts.Add([string]$warmKeys[$wk])
            [void]$warmCats.Add("explicit")
        }
        if ($warmTexts.Count -gt 0) {
            [void]$Table["__renderer"].RenderBatch([string[]]$warmTexts.ToArray(), [string[]]$warmCats.ToArray())
        }
        $warmItemObj = [pscustomobject]@{
            itemKey = "warmup4"; rarity = "rare"; baseType = ""; typeLine = ""; name = ""; locationKind = "equipment";
            implicitMods = @(); enchantMods = @(); craftedMods = @(); fracturedMods = @(); utilityMods = @(); veiledMods = @(); desecratedMods = @();
            explicitMods = @($warmKeys[0], $warmKeys[1], $warmKeys[2], $warmKeys[3], $warmKeys[4], $warmKeys[5])
        }
        [void](ConvertTo-Poe1CnEnglishItem -Item $warmItemObj -Table $Table)
        $warmGemKeys = @($Table.GemMap.Keys)
        $gemWarmCount = $warmGemKeys.Count
        if ($gemWarmCount -gt 50) { $gemWarmCount = 50 }
        for ($gk = 0; $gk -lt $gemWarmCount; $gk++) { [void](Resolve-Poe1CnGemName -Table $Table -Name ([string]$warmGemKeys[$gk])) }
    } catch { }

function Get-Poe1CnTranslationTable {
    <#
    .SYNOPSIS
        Return the merged CN->EN translation table (cached when unchanged).
    .OUTPUTS
        @{ BaseMap; UniqueMap; GemMap; StatIdByCn; StatTemplateByEn; StatTypeById; Meta }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        $Config,
        [switch]$Refresh
    )
    $configData = Get-Poe1CnTranslateConfig -Root $Root -Config $Config
    [void](Initialize-Poe1CnTranslateNative)
    $signature = Get-Poe1CnTranslateTableSignature -Root $Root -Config $configData
    if (-not $Refresh) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $cached = Read-Poe1CnTranslationTableCache -Root $Root -Signature $signature
        if ($cached -ne $null) {
            $sw.Stop()
            $cached["Meta"]["CacheLoadMs"] = [int]$sw.ElapsedMilliseconds
            Initialize-Poe1CnTranslateHotPath -Table $cached
            return $cached
        }
    }
    $table = New-Poe1CnTranslationTable -Root $Root -Config $configData -Signature $signature
    [void](Write-Poe1CnTranslationTableCache -Root $Root -Signature $signature -Table $table)
    Initialize-Poe1CnTranslateHotPath -Table $table
    return $table
}

# ---------------------------------------------------------------------------
# Mod line translation
# ---------------------------------------------------------------------------

function Get-Poe1CnStatTypeForField {
    <#
    .SYNOPSIS
        Map a normalized item mod field name to the official stat category.
    #>
    param([string]$Category)
    switch ($Category) {
        "implicit" { return "implicit" }
        "enchant" { return "enchant" }
        "explicit" { return "explicit" }
        "crafted" { return "crafted" }
        "fractured" { return "fractured" }
        "veiled" { return "veiled" }
        default { return "" }
    }
}

function Format-Poe1CnModTemplate {
    <#
    .SYNOPSIS
        Fill the "#" placeholders of an EN render pattern with the CN line tokens.
    #>
    param(
        [string]$Pattern,
        $Tokens
    )
    if ($Pattern.Length -eq 0) { return "" }
    if ($script:Poe1CnTranslateNativeReady) {
        return [Poe1CnTranslateNative]::Format($Pattern, [string[]]$Tokens)
    }
    $sb = [System.Text.StringBuilder]::new()
    $idx = 0
    $count = $Tokens.Count
    foreach ($ch in $Pattern.ToCharArray()) {
        if ($ch -eq [char]'#' -and $idx -lt $count) {
            $token = [string]$Tokens[$idx]
            $idx++
            if ($token.IndexOf([char]'-') -gt 0) {
                [void]$sb.Append([char]'(').Append($token).Append([char]')')
            } else {
                [void]$sb.Append($token)
            }
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function Get-Poe1CnPatternSlotCount {
    param([string]$Pattern)
    if ($Pattern.Length -eq 0) { return 0 }
    if ($script:Poe1CnTranslateNativeReady) { return [Poe1CnTranslateNative]::CountHash($Pattern) }
    return ($Pattern.Split([char]'#').Length - 1)
}
function Find-Poe1CnRenderedModLine {
    <#
    .SYNOPSIS
        Try the candidate stat ids for one skeleton; return the first renderable one.
    #>
    param(
        $Table,
        [string]$Skeleton,
        [string]$Category,
        $Tokens
    )
    if ($Skeleton.Length -eq 0) { return $null }
    if (-not $Table.StatIdByCn.ContainsKey($Skeleton)) { return $null }
    $packed = [string]$Table.StatIdByCn[$Skeleton]
    if ($packed.Length -eq 0) { return $null }
    $typed = Get-Poe1CnStatTypeForField -Category $Category
    $tokenCount = $Tokens.Count
    $passes = @("typed", "official", "pseudo")
    foreach ($pass in $passes) {
        $matchesPass = [System.Collections.ArrayList]::new()
        foreach ($candidate in $packed.Split([string][char]1)) {
            if ($candidate.Length -eq 0) { continue }
            $sep = $candidate.IndexOf("|")
            if ($sep -lt 1) { continue }
            $type = $candidate.Substring(0, $sep)
            $id = $candidate.Substring($sep + 1)
            $isPseudo = ($type -eq "description" -or $type -eq "custom")
            if ($pass -eq "typed") {
                if ($typed.Length -eq 0 -or $type -ne $typed) { continue }
            } elseif ($pass -eq "official") {
                if ($isPseudo) { continue }
                if ($typed.Length -gt 0 -and $type -eq $typed) { continue }
            } else {
                if (-not $isPseudo) { continue }
            }
            if (-not $Table.StatTemplateByEn.ContainsKey($id)) { continue }
            $pattern = [string]$Table.StatTemplateByEn[$id]
            if ((Get-Poe1CnPatternSlotCount -Pattern $pattern) -ne $tokenCount) { continue }
            [void]$matchesPass.Add(@{ Id = $id; Pattern = $pattern; Type = $type })
        }
        if ($matchesPass.Count -gt 0) {
            $chosen = $matchesPass[0]
            $rendered = Format-Poe1CnModTemplate -Pattern ([string]$chosen.Pattern) -Tokens $Tokens
            # Precision over coverage: when several exact CN templates for the same
            # skeleton would render different English (i.e. the stat id is genuinely
            # ambiguous), do not guess - leave the line unmatched.
            $differing = $false
            for ($mi = 1; $mi -lt $matchesPass.Count; $mi++) {
                $other = Format-Poe1CnModTemplate -Pattern ([string]$matchesPass[$mi].Pattern) -Tokens $Tokens
                if ($other -cne $rendered) { $differing = $true; break }
            }
            if (-not $differing) {
                return @{
                    Ok        = $true
                    En        = $rendered
                    Id        = [string]$chosen.Id
                    Source    = [string]$chosen.Type
                    Ambiguous = ($matchesPass.Count -gt 1)
                }
            }
            # Differing English templates for the same CN skeleton: keep trying
            # the lower-priority passes (custom overrides live there) instead of
            # guessing which stat id was meant.
        }
    }
    return $null
}
function ConvertTo-Poe1CnClusterJewelLine {
    <#
    .SYNOPSIS
        Compose "Added Small Passive Skills grant: ..." lines whose CN prefix is
        followed by already-English or translatable remainder text.
    #>
    param(
        $Table,
        [string]$Text,
        [int]$Depth = 0
    )
    if ($Depth -gt 1) { return $null }
    $ruleData = Get-Poe1CnTranslateB64Data
    $norm = ConvertTo-Poe1CnTranslateNormalizedCn -Text $Text
    if ($norm.Length -eq 0) { return $null }
    foreach ($prefixPair in $ruleData.ClusterPrefixes) {
        $cnPrefix = ConvertTo-Poe1CnTranslateNormalizedCn -Text $prefixPair.Cn
        if (-not $norm.StartsWith($cnPrefix)) { continue }
        $rest = $norm.Substring($cnPrefix.Length)
        $rest = $rest.TrimStart([char]':').Trim()
        if ($rest.Length -eq 0) { continue }
        if (Test-Poe1CnTranslateAsciiOnly -Text $rest) {
            return ([string]$prefixPair.En + " " + $rest)
        }
        $nested = Convert-Poe1CnModLine -Table $Table -Text $rest -Category "enchant" -Depth ($Depth + 1)
        if ($nested -ne $null -and $nested.Ok) {
            return ([string]$prefixPair.En + " " + [string]$nested.En)
        }
    }
    return $null
}

function Convert-Poe1CnModLine {
    <#
    .SYNOPSIS
        Translate one CN mod line to English. Returns $null when no template fits.
    .OUTPUTS
        @{ Ok; En; Source; Id; Warning }
    #>
    param($Table, [string]$Text, [string]$Category, [int]$Depth = 0)
    if ($null -eq $Text) { return $null }
    $trimmed = ([string]$Text).Trim()
    if ($trimmed.Length -eq 0) { return $null }
    if ($script:Poe1CnTranslateNativeReady) {
        if (-not $Table.ContainsKey("__renderer")) {
            $Table["__renderer"] = [Poe1CnModRenderer]::new($Table.StatIdByCn, $Table.StatTemplateByEn)
        }
        $renderer = $Table["__renderer"]
        $rendered = $renderer.Render($trimmed, $Category)
        if ([string]$rendered[0] -eq "1") {
            return @{ Ok = $true; En = [string]$rendered[1]; Source = "template"; Id = ""; Warning = "" }
        }
    } else {
        # pure PowerShell fallback (native helper unavailable)
        $expanded = Expand-Poe1CnModTextRefs -Text $trimmed
        $single = Get-Poe1CnTranslateTokenizeResult -Text $expanded
        $found = Find-Poe1CnRenderedModLine -Table $Table -Skeleton $single.Skeleton -Category $Category -Tokens $single.Tokens
        if ($found -eq $null -and $single.AltSkeleton.Length -gt 0) {
            $found = Find-Poe1CnRenderedModLine -Table $Table -Skeleton $single.AltSkeleton -Category $Category -Tokens $single.Tokens
        }
        if ($found -eq $null -and $single.HasRange) {
            $split = Get-Poe1CnTranslateTokenizeResult -Text $expanded -SplitRanges
            $found = Find-Poe1CnRenderedModLine -Table $Table -Skeleton $split.Skeleton -Category $Category -Tokens $split.Tokens
        }
        if ($found -ne $null) {
            $warning = ""
            if ($found.Ambiguous) { $warning = "ambiguous-template" }
            return @{ Ok = $true; En = $found.En; Source = $found.Source; Id = $found.Id; Warning = $warning }
        }
    }
    # compositional rule: cluster jewel "Added Small Passive Skills grant: ..." lines
    $cluster = ConvertTo-Poe1CnClusterJewelLine -Table $Table -Text $trimmed -Depth $Depth
    if ($cluster -ne $null) {
        return @{ Ok = $true; En = $cluster; Source = "cluster"; Id = ""; Warning = "" }
    }
    return $null
}
# Process-wide memo for translated mod lines (category + line -> result).
$script:Poe1CnTranslateLineMemo = @{}
$script:Poe1CnTranslateLineMemoCap = 60000

$script:Poe1CnTranslateFieldSpecs = @(
    @{ In = "implicitMods"; Out = "ImplicitMods"; Cat = "implicit" },
    @{ In = "enchantMods"; Out = "EnchantMods"; Cat = "enchant" },
    @{ In = "explicitMods"; Out = "ExplicitMods"; Cat = "explicit" },
    @{ In = "craftedMods"; Out = "CraftedMods"; Cat = "crafted" },
    @{ In = "fracturedMods"; Out = "FracturedMods"; Cat = "fractured" },
    @{ In = "utilityMods"; Out = "UtilityMods"; Cat = "utility" },
    @{ In = "veiledMods"; Out = "VeiledMods"; Cat = "veiled" },
    @{ In = "desecratedMods"; Out = "DesecratedMods"; Cat = "desecrated" }
)
$script:Poe1CnTranslateFieldNames = @("implicitMods", "enchantMods", "explicitMods", "craftedMods", "fracturedMods", "utilityMods", "veiledMods", "desecratedMods")
$script:Poe1CnTranslateFieldSet = @{ implicitMods = $true; enchantMods = $true; explicitMods = $true; craftedMods = $true; fracturedMods = $true; utilityMods = $true; veiledMods = $true; desecratedMods = $true }

function Get-Poe1CnUnknownDedupeKey {
    param([string]$Kind, [string]$Text, [string]$ItemKey)
    if ($null -eq $Kind) { $Kind = "" }
    if ($null -eq $Text) { $Text = "" }
    if ($null -eq $ItemKey) { $ItemKey = "" }
    return ($Kind + [char]1 + $Text + [char]1 + $ItemKey)
}

$script:Poe1CnTranslateSuppressRegistration = $false
$script:Poe1CnUnknownSeen = @{}

function Initialize-Poe1CnUnknownSeen {
    <#
    .SYNOPSIS
        Load the existing unknown keys once per session so appends stay unique.
    #>
    param([string]$Root)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    if ($script:Poe1CnUnknownSeen.ContainsKey($paths.UnknownPath)) { return }
    $seen = @{}
    if ([IO.File]::Exists($paths.UnknownPath)) {
        try {
            $lines = [IO.File]::ReadAllLines($paths.UnknownPath, [Text.Encoding]::UTF8)
            foreach ($line in $lines) {
                if ($line.Trim().Length -eq 0) { continue }
                $obj = $null
                try { $obj = ConvertFrom-Poe1CnJsonText -Text $line } catch { $obj = $null }
                if ($obj -eq $null) { continue }
                $key = Get-Poe1CnUnknownDedupeKey -Kind ([string](Get-Poe1CnProp -Object $obj -Path "kind")) -Text ([string](Get-Poe1CnProp -Object $obj -Path "text")) -ItemKey ([string](Get-Poe1CnProp -Object $obj -Path "itemKey"))
                $seen[$key] = $true
            }
        } catch {
            # a corrupt registry must not break conversion
        }
    }
    $script:Poe1CnUnknownSeen[$paths.UnknownPath] = $seen
}

# Buffered JSONL appender state: key -> ArrayList of JSON lines. Writing every
# unmatched row straight to disk made bulk conversion slow; rows are flushed when
# the buffer grows past a threshold and by the public read/status helpers.
$script:Poe1CnUnknownBuffers = @{}
$script:Poe1CnUnknownFlushThreshold = 128

function Flush-Poe1CnUnknownBuffer {
    <#
    .SYNOPSIS
        Persist buffered unknown.jsonl rows for one pipeline root (best effort).
    #>
    param([string]$Root)
    if ([string]::IsNullOrEmpty($Root)) { return $false }
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    if (-not $script:Poe1CnUnknownBuffers.ContainsKey($paths.UnknownPath)) { return $false }
    $buffer = $script:Poe1CnUnknownBuffers[$paths.UnknownPath]
    if ($buffer -eq $null -or $buffer.Count -eq 0) { return $false }
    try {
        if (-not [IO.Directory]::Exists($paths.DataDir)) {
            [void][IO.Directory]::CreateDirectory($paths.DataDir)
        }
        $sb = [System.Text.StringBuilder]::new()
        foreach ($line in $buffer) { [void]$sb.Append([string]$line).Append([Environment]::NewLine) }
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::AppendAllText($paths.UnknownPath, $sb.ToString(), $encoding)
        $buffer.Clear()
        return $true
    } catch {
        return $false
    }
}

function Register-Poe1CnUnknown {
    <#
    .SYNOPSIS
        Append one unmatched CN text to data/translate/unknown.jsonl (deduplicated).
    .DESCRIPTION
        Rows are buffered in memory and written in batches (threshold 128) to keep
        bulk conversion fast. Get-Poe1CnUnknownSummary / Get-Poe1CnTranslateStatus
        and Flush-Poe1CnUnknownBuffer force a flush; empty texts are ignored.
    #>
    param(
        [string]$Root,
        [string]$Kind,
        [string]$Text,
        [string]$ItemKey = "",
        [string]$Context = ""
    )
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    Initialize-Poe1CnUnknownSeen -Root $Root
    $seen = $script:Poe1CnUnknownSeen[$paths.UnknownPath]
    $key = Get-Poe1CnUnknownDedupeKey -Kind $Kind -Text $Text -ItemKey $ItemKey
    if ($seen.ContainsKey($key)) { return $false }
    $entry = @{
        time    = Get-Poe1CnNowIso
        kind    = $Kind
        text    = $Text
        itemKey = $ItemKey
        context = $Context
    }
    $line = ""
    if ($script:Poe1CnTranslateNativeReady) {
        $line = '{"time":"' + [string]$entry["time"] + '","kind":"' + [string]$entry["kind"] + '","text":"' + [Poe1CnTranslateNative]::JsonEscape([string]$entry["text"]) + '","itemKey":"' + [Poe1CnTranslateNative]::JsonEscape([string]$entry["itemKey"]) + '","context":"' + [Poe1CnTranslateNative]::JsonEscape([string]$entry["context"]) + '"}'
    } else {
        $line = ConvertTo-Poe1CnJsonText -Data $entry -Compress
    }
    if (-not $script:Poe1CnUnknownBuffers.ContainsKey($paths.UnknownPath)) {
        $script:Poe1CnUnknownBuffers[$paths.UnknownPath] = [System.Collections.ArrayList]::new()
    }
    [void]$script:Poe1CnUnknownBuffers[$paths.UnknownPath].Add($line)
    $seen[$key] = $true
    if ($script:Poe1CnUnknownBuffers[$paths.UnknownPath].Count -ge $script:Poe1CnUnknownFlushThreshold) {
        [void](Flush-Poe1CnUnknownBuffer -Root $Root)
    }
    return $true
}
function Get-Poe1CnUnknownSummary {
    <#
    .SYNOPSIS
        Summarise the unmatched registry: counts per kind + the most recent rows.
    #>
    param([string]$Root)
    [void](Flush-Poe1CnUnknownBuffer -Root $Root)
    $paths = Get-Poe1CnTranslatePaths -Root $Root
    $counts = @{ base = 0; unique = 0; gem = 0; mod = 0 }
    $recent = [System.Collections.ArrayList]::new()
    $total = 0
    if ([IO.File]::Exists($paths.UnknownPath)) {
        try {
            $lines = [IO.File]::ReadAllLines($paths.UnknownPath, [Text.Encoding]::UTF8)
            foreach ($line in $lines) {
                if ($line.Trim().Length -eq 0) { continue }
                $obj = $null
                try { $obj = ConvertFrom-Poe1CnJsonText -Text $line } catch { $obj = $null }
                if ($obj -eq $null) { continue }
                $text = [string](Get-Poe1CnProp -Object $obj -Path "text")
                if ($text.Trim().Length -eq 0) { continue }
                $total++
                $kind = [string](Get-Poe1CnProp -Object $obj -Path "kind")
                if ($counts.ContainsKey($kind)) { $counts[$kind] = $counts[$kind] + 1 }
                else { $counts[$kind] = 1 }
                [void]$recent.Add($obj)
                if ($recent.Count -gt 20) { $recent.RemoveAt(0) }
            }
        } catch {
            # keep whatever was parsed
        }
    }
    return @{
        Counts = $counts
        Total  = $total
        Recent = @($recent)
        Path   = $paths.UnknownPath
    }
}
function Get-Poe1CnTranslateItemValue {
    # Simple (non-advanced) accessor used on the conversion hot path.
    param($Item, [string]$Name)
    if ($null -eq $Item) { return $null }
    if ($Item -is [System.Collections.IDictionary]) {
        if ($Item.Contains($Name)) { return $Item[$Name] }
        return $null
    }
    $prop = $Item.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Resolve-Poe1CnGemName {
    <#
    .SYNOPSIS
        Resolve a CN gem name through GemMap, stripping the support suffix.
    #>
    param($Table, [string]$Name)
    if ($null -eq $Name) { return $null }
    $key = ConvertTo-Poe1CnTranslateNormalizedCn -Text $Name
    if ($key.Length -eq 0) { return $null }
    $rawKey = $Name.Trim()
    if ($Table.GemMap.ContainsKey($key)) { return [string]$Table.GemMap[$key] }
    if ($Table.GemMap.ContainsKey($key)) { return [string]$Table.GemMap[$key] }
    $supportSuffix = [string][char]40 + [char]0x8F85 + [string][char]41
    $awakenedSuffix = [string][char]40 + [char]0x5F3A + [char]0x8F85 + [string][char]41
    $stripped = $key
    if ($stripped.EndsWith($awakenedSuffix)) { $stripped = $stripped.Substring(0, $stripped.Length - $awakenedSuffix.Length) }
    elseif ($stripped.EndsWith($supportSuffix)) { $stripped = $stripped.Substring(0, $stripped.Length - $supportSuffix.Length) }
    $stripped = $stripped.Trim()
    if ($stripped.Length -gt 0 -and $Table.GemMap.ContainsKey($stripped)) { return [string]$Table.GemMap[$stripped] }
    return $null
}

function ConvertTo-Poe1CnEnglishItem {
    <#
    .SYNOPSIS
        Translate one normalized item (CONTRACT section 7 structure) to English.
    .DESCRIPTION
        BaseType/TypeLine go through the base map (gems through the gem map),
        unique names through the unique map, and every mod line through the
        exact CN-skeleton -> stat id -> EN-template renderer. Unmatched lines are
        returned in Unmatched[] (empty lines are never included) and registered in
        unknown.jsonl when -Root (or the table root) is available and the item is
        PoB-relevant. TranslatedPct only counts non-empty mod lines.
    #>
    param($Item, $Table, [string]$Root = "")
    if ($Table -eq $null -or -not $Table.ContainsKey("BaseMap")) {
        throw "ConvertTo-Poe1CnEnglishItem requires a table from Get-Poe1CnTranslationTable"
    }
    [void](Initialize-Poe1CnTranslateNative)
    $registerRoot = $Root
    if ([string]::IsNullOrEmpty($registerRoot)) {
        if ($Table.Meta.ContainsKey("Root")) { $registerRoot = [string]$Table.Meta["Root"] }
    }
    $itemKey = ""
    $rarity = ""
    $cnBase = ""
    $cnTypeLine = ""
    $cnName = ""
    $locationKind = ""
    $rawByField = @{}
    if ($Item -is [System.Collections.IDictionary]) {
        if ($Item.Contains("itemKey")) { $itemKey = [string]$Item["itemKey"] }
        if ($Item.Contains("rarity")) { $rarity = [string]$Item["rarity"] }
        if ($Item.Contains("baseType")) { $cnBase = [string]$Item["baseType"] }
        if ($Item.Contains("typeLine")) { $cnTypeLine = [string]$Item["typeLine"] }
        if ($Item.Contains("name")) { $cnName = [string]$Item["name"] }
        if ($Item.Contains("locationKind")) { $locationKind = [string]$Item["locationKind"] }
        foreach ($fieldName in $script:Poe1CnTranslateFieldNames) {
            if ($Item.Contains($fieldName)) { $rawByField[$fieldName] = $Item[$fieldName] }
        }
    } else {
        foreach ($prop in $Item.PSObject.Properties) {
            $propName = $prop.Name
            if ($propName -eq "itemKey") { $itemKey = [string]$prop.Value; continue }
            if ($propName -eq "rarity") { $rarity = [string]$prop.Value; continue }
            if ($propName -eq "baseType") { $cnBase = [string]$prop.Value; continue }
            if ($propName -eq "typeLine") { $cnTypeLine = [string]$prop.Value; continue }
            if ($propName -eq "name") { $cnName = [string]$prop.Value; continue }
            if ($propName -eq "locationKind") { $locationKind = [string]$prop.Value; continue }
            if ($script:Poe1CnTranslateFieldSet.ContainsKey($propName)) { $rawByField[$propName] = $prop.Value }
        }
    }
    if ($cnBase.Length -eq 0) { $cnBase = $cnTypeLine }
    $pobRarities = @("normal", "magic", "rare", "unique", "relic", "gem")
    $pobRelevant = ($pobRarities -contains $rarity)
    $unmatched = [System.Collections.ArrayList]::new()
    $warnings = [System.Collections.ArrayList]::new()
    $native = $script:Poe1CnTranslateNativeReady

    # ---- base type ----
    $enBase = $null
    if ($cnBase.Length -gt 0) {
        if ($native) { $baseKey = [Poe1CnTranslateNative]::Normalize($cnBase) } else { $baseKey = ConvertTo-Poe1CnTranslateNormalizedCn -Text $cnBase }
        if ($baseKey.Length -gt 0 -and $Table.BaseMap.ContainsKey($baseKey)) { $enBase = [string]$Table.BaseMap[$baseKey] }
        if ($enBase -eq $null -and $cnTypeLine.Length -gt 0) {
            if ($native) { $typeLineKey = [Poe1CnTranslateNative]::Normalize($cnTypeLine) } else { $typeLineKey = ConvertTo-Poe1CnTranslateNormalizedCn -Text $cnTypeLine }
            if ($typeLineKey.Length -gt 0 -and $typeLineKey -ne $baseKey -and $Table.BaseMap.ContainsKey($typeLineKey)) {
                $enBase = [string]$Table.BaseMap[$typeLineKey]
            }
        }
    }
    $gemNameEn = $null
    if ($enBase -eq $null -and $rarity -eq "gem") {
        $gemNameEn = Resolve-Poe1CnGemName -Table $Table -Name $cnTypeLine
        if ($gemNameEn -ne $null) { $enBase = $gemNameEn }
    }
    if ($enBase -eq $null -and $rarity -ne "gem") {
        $gemNameEn = Resolve-Poe1CnGemName -Table $Table -Name $cnTypeLine
        if ($gemNameEn -ne $null -and ($cnBase.Length -eq 0 -or $cnBase -eq $cnTypeLine)) {
            $enBase = $gemNameEn
            $rarity = "gem"
        }
    }
    if ($enBase -eq $null) {
        $enBase = $cnBase
        if ($pobRelevant -and $cnBase.Length -gt 0) {
            [void]$warnings.Add("unknown-base: " + $cnBase)
            [void]$unmatched.Add([pscustomobject]@{ Kind = "base"; Field = "baseType"; Text = $cnBase; Reason = "no-base-map" })
        }
    }

    # ---- unique name ----
    $enName = ""
    if ($rarity -eq "unique" -or $rarity -eq "relic") {
        if ($native) { $uniqueKey = [Poe1CnTranslateNative]::Normalize($cnName) } else { $uniqueKey = ConvertTo-Poe1CnTranslateNormalizedCn -Text $cnName }
        if ($uniqueKey.Length -gt 0 -and $Table.UniqueMap.ContainsKey($uniqueKey)) {
            $enName = [string]$Table.UniqueMap[$uniqueKey]
        } elseif ($cnName.Length -gt 0) {
            [void]$warnings.Add("unknown-unique: " + $cnName)
            [void]$unmatched.Add([pscustomobject]@{ Kind = "unique"; Field = "name"; Text = $cnName; Reason = "no-unique-map" })
        }
    }

    # ---- mod lines: gather, batch-render, distribute ----
    # Mod text only makes sense for importable gear (currency/cards/gem
    # descriptions are not PoB mod lines); skipping them keeps conversion <2s.
    $modRelevant = ($rarity -ne "gem") -and $pobRelevant
    $modArrays = @{
        ImplicitMods = @(); ExplicitMods = @(); CraftedMods = @(); FracturedMods = @()
        UtilityMods = @(); EnchantMods = @(); VeiledMods = @(); DesecratedMods = @()
    }
    $totalMods = 0
    $translated = 0
    $pct = 100.0
    if ($modRelevant) {
        $outputs = @{}
        $lineTexts = [System.Collections.ArrayList]::new()
        $lineCats = [System.Collections.ArrayList]::new()
        $lineFields = [System.Collections.ArrayList]::new()
        $lineTargets = [System.Collections.ArrayList]::new()
        foreach ($spec in $script:Poe1CnTranslateFieldSpecs) {
            $raw = $rawByField[$spec.In]
            if ($raw -eq $null) { continue }
            foreach ($rawLine in @($raw)) {
                if ($null -eq $rawLine) { continue }
                $rawText = [string]$rawLine
                if ($rawText.Trim().Length -eq 0) { continue }
                foreach ($lineText in ($rawText -split "\r?\n")) {
                    $line = $lineText.Trim()
                    if ($line.Length -eq 0) { continue }
                    [void]$lineTexts.Add($line)
                    [void]$lineCats.Add([string]$spec.Cat)
                    [void]$lineFields.Add([string]$spec.In)
                    [void]$lineTargets.Add([string]$spec.Out)
                }
            }
        }
        $totalMods = $lineTexts.Count
        if ($totalMods -gt 0) {
            if (-not $Table.ContainsKey("__renderer")) { $Table["__renderer"] = [Poe1CnModRenderer]::new($Table.StatIdByCn, $Table.StatTemplateByEn) }
            if ($script:Poe1CnTranslateNativeReady) {
                $renderedBatch = $Table["__renderer"].RenderBatch([string[]]$lineTexts.ToArray(), [string[]]$lineCats.ToArray())
            } else {
                $renderedBatch = $null
            }
            for ($li = 0; $li -lt $totalMods; $li++) {
                $targetField = [string]$lineTargets[$li]
                $translatedLine = $null
                if ($renderedBatch -ne $null -and [string]$renderedBatch[$li * 2] -eq "1") {
                    $translatedLine = [string]$renderedBatch[$li * 2 + 1]
                } else {
                    $fallback = Convert-Poe1CnModLine -Table $Table -Text ([string]$lineTexts[$li]) -Category ([string]$lineCats[$li])
                    if ($fallback -ne $null -and $fallback.Ok) { $translatedLine = [string]$fallback.En }
                }
                if ($translatedLine -ne $null) {
                    $translated++
                    if (-not $outputs.ContainsKey($targetField)) { $outputs[$targetField] = [System.Collections.ArrayList]::new() }
                    [void]$outputs[$targetField].Add($translatedLine)
                } else {
                    [void]$unmatched.Add([pscustomobject]@{ Kind = "mod"; Field = [string]$lineFields[$li]; Text = [string]$lineTexts[$li]; Reason = "no-template" })
                }
            }
        }
        foreach ($modKey in @($modArrays.Keys)) {
            if ($outputs.ContainsKey($modKey)) { $modArrays[$modKey] = @($outputs[$modKey]) }
        }
    }
    if ($totalMods -gt 0) { $pct = [math]::Round((100.0 * $translated / [double]$totalMods), 1) }

    # ---- register unmatched (PoB-relevant items only) ----
    if (-not $script:Poe1CnTranslateSuppressRegistration -and $pobRelevant -and -not [string]::IsNullOrEmpty($registerRoot) -and $unmatched.Count -gt 0) {
        foreach ($entry in $unmatched) {
            try {
                $regContext = [string]$entry.Field + "@" + $cnTypeLine
                [void](Register-Poe1CnUnknown -Root $registerRoot -Kind ([string]$entry.Kind) -Text ([string]$entry.Text) -ItemKey $itemKey -Context $regContext)
            } catch { }
        }
    }

    return @{
        BaseType        = $enBase
        Name            = $enName
        TypeLine        = $enBase
        Rarity          = $rarity
        ImplicitMods    = @($modArrays["ImplicitMods"])
        ExplicitMods    = @($modArrays["ExplicitMods"])
        CraftedMods     = @($modArrays["CraftedMods"])
        FracturedMods   = @($modArrays["FracturedMods"])
        UtilityMods     = @($modArrays["UtilityMods"])
        Unmatched       = @($unmatched)
        Warnings        = @($warnings)
        TranslatedPct   = $pct
        EnchantMods     = @($modArrays["EnchantMods"])
        VeiledMods      = @($modArrays["VeiledMods"])
        DesecratedMods  = @($modArrays["DesecratedMods"])
        ItemKey         = $itemKey
        LocationKind    = $locationKind
        PoBRelevant     = $pobRelevant
    }
}
