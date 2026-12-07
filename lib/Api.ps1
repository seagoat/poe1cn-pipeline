# PoE1 CN data pipeline - HTTP client (curl.exe) and endpoint wrappers.
# Owner: fetcher-dev. ASCII only. Must stay compatible with Windows PowerShell 5.1
# and PowerShell 7 (no ??, no ?., no ternary, no PS7-only cmdlets/parameters).
# Contract: _bdanalysis/poe1_cn/docs/CONTRACT.md v2 sections 4, 5, 11.
# Requires lib/Util.ps1 to be dot-sourced first.
#
# Real-world notes (measured by Lead, 2026-12-02):
#   - Only POESESSID is required by the CN backend. Measured with curl: a cookie
#     header with just "POESESSID=..." returns 200; a POETOKEN-only header 401.
#     Therefore Api extracts POESESSID from the session text and sends only that.
#     POETOKEN (JWT) is optional; its exp is shown as reference information.
#   - The CN backend rejects the .NET HttpClient / Invoke-WebRequest request
#     fingerprint with 401; curl.exe returns 200 (root cause: the .NET cookie
#     container swallows the raw Cookie header - use UseCookies=false if ever
#     switching back). Keep using curl.exe.
#   - All endpoints are POST form-urlencoded under /character-window/.
#   - Rate limits are per policy: character endpoints 10/60s (Account),
#     stash endpoints 30/60s (Account). Pre-emptive sleeps keep us under them.

# ---------------------------------------------------------------------------
# Module state
# ---------------------------------------------------------------------------
# NOTE: this is a hashtable in the script scope of the caller that dot-sourced
# this file. It is reset every time the file is dot-sourced. Offline tests use
# $script:Poe1CnApiState.Transport / RetryBaseSec / RetryAfterFallbackSec.
$script:Poe1CnApiState = @{
    # Offline test hook. When set to a scriptblock it replaces the curl.exe call.
    # The scriptblock receives one hashtable request object and must return a
    # hashtable/object with keys: Status (int), Content (string), Headers (hashtable),
    # Error (string, optional, simulates a network failure), Ms (int, optional).
    Transport = $null
    # baseUrl -> [DateTime] UTC of the last request start (global request interval).
    LastRequestAt = @{}
    # policy -> System.Collections.ArrayList of [DateTime] UTC request starts.
    Requests = @{}
    # policy -> hashtable @{ Rules = <array of triples>; PolicyName = string;
    #                      ServerState = <array of state triples>; ServerStateAt = [DateTime] }
    RateLimit = @{}
    # Fallback rules used until the server tells us its real limits (CONTRACT 5.3).
    DefaultRules = @{
        "character" = @(
            @{ Max = 10; WindowSec = 60; PenaltySec = 60 },
            @{ Max = 50; WindowSec = 1800; PenaltySec = 600 }
        )
        "item" = @(
            @{ Max = 30; WindowSec = 60; PenaltySec = 60 },
            @{ Max = 100; WindowSec = 1800; PenaltySec = 600 }
        )
    }
    # Exponential backoff base in seconds: 2, 4, 8 (overridden by tests to 0).
    RetryBaseSec = 2
    # 429 without a usable Retry-After header: wait this long (CONTRACT 5.3).
    RetryAfterFallbackSec = 60
    # Safety cap for a single pre-emptive rate-limit sleep.
    MaxRateLimitSleepSec = 300
    # Resolved curl.exe path (cached).
    CurlPath = $null
}
$script:Poe1CnApiState.Requests["character"] = New-Object System.Collections.ArrayList
$script:Poe1CnApiState.Requests["item"] = New-Object System.Collections.ArrayList

# Default request header values (CONTRACT 5).
$script:Poe1CnApiDefaultAccept = "application/json, text/javascript, */*; q=0.01"
$script:Poe1CnApiDefaultAcceptLanguage = "zh-CN,zh;q=0.9,en;q=0.8"
$script:Poe1CnApiDefaultUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36"
$script:Poe1CnApiDefaultContentType = "application/x-www-form-urlencoded; charset=UTF-8"

# ---------------------------------------------------------------------------
# Small internal helpers
# ---------------------------------------------------------------------------

function Get-Poe1CnPolicyForPath {
    <#
    .SYNOPSIS
        Map an endpoint path to the server rate-limit policy group.
    .DESCRIPTION
        CONTRACT 5.3: /get-stash-items uses the item policy, every other
        character-window endpoint uses the character policy.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path
    )
    if ($Path -match "get-stash-items") { return "item" }
    return "character"
}

function Copy-Poe1CnHashtable {
    <#
    .SYNOPSIS
        Shallow copy of a hashtable (case-insensitive, string keys).
    #>
    [CmdletBinding()]
    param(
        $Source
    )
    $copy = @{}
    if ($null -eq $Source) { return $copy }
    if ($Source -is [System.Collections.IDictionary]) {
        foreach ($key in $Source.Keys) {
            $copy[[string]$key] = $Source[$key]
        }
        return $copy
    }
    foreach ($prop in $Source.PSObject.Properties) {
        $copy[[string]$prop.Name] = $prop.Value
    }
    return $copy
}

function Get-Poe1CnHeaderValue {
    <#
    .SYNOPSIS
        Case-insensitive header lookup. Returns $null when absent.
    #>
    [CmdletBinding()]
    param(
        $Headers,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if ($null -eq $Headers) { return $null }
    if ($Headers -is [System.Collections.IDictionary]) {
        foreach ($key in $Headers.Keys) {
            if ([string]::Equals([string]$key, $Name, [StringComparison]::OrdinalIgnoreCase)) {
                return $Headers[$key]
            }
        }
        return $null
    }
    foreach ($prop in $Headers.PSObject.Properties) {
        if ([string]::Equals($prop.Name, $Name, [StringComparison]::OrdinalIgnoreCase)) {
            return $prop.Value
        }
    }
    return $null
}

function ConvertTo-Poe1CnHeaderTable {
    <#
    .SYNOPSIS
        Normalise an arbitrary header container into a hashtable with lowercase keys.
    .DESCRIPTION
        Multiple values for the same header are joined with ", ".
    #>
    [CmdletBinding()]
    param(
        $Headers
    )
    $table = @{}
    if ($null -eq $Headers) { return $table }
    if ($Headers -is [System.Collections.IDictionary]) {
        foreach ($key in $Headers.Keys) {
            $lower = ([string]$key).ToLowerInvariant()
            $value = $Headers[$key]
            if ($null -eq $value) { continue }
            if ($table.ContainsKey($lower)) {
                $table[$lower] = ([string]$table[$lower]) + ", " + ([string]$value)
            } else {
                $table[$lower] = [string]$value
            }
        }
        return $table
    }
    foreach ($prop in $Headers.PSObject.Properties) {
        $lower = ([string]$prop.Name).ToLowerInvariant()
        if ($null -eq $prop.Value) { continue }
        $table[$lower] = [string]$prop.Value
    }
    return $table
}

function Protect-Poe1CnErrorText {
    <#
    .SYNOPSIS
        Return a single-line error string with any secret value redacted.
    .DESCRIPTION
        Cookie values must never appear in logs or exception messages
        (CONTRACT 2.6). Secrets shorter than 8 chars are still redacted.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [object[]]$Secrets = @()
    )
    if ($null -eq $Text) { return "" }
    $out = $Text
    foreach ($secret in @($Secrets)) {
        if ($null -eq $secret) { continue }
        $s = [string]$secret
        if ($s.Length -eq 0) { continue }
        if ($out.IndexOf($s, [StringComparison]::Ordinal) -ge 0) {
            $out = $out.Replace($s, "<redacted>")
        }
        # Also redact individual cookie pairs (POESESSID=..., POETOKEN=...).
        foreach ($part in $s.Split(";")) {
            $p = $part.Trim()
            if ($p.Length -ge 8 -and $out.IndexOf($p, [StringComparison]::Ordinal) -ge 0) {
                $out = $out.Replace($p, "<redacted>")
            }
            $eq = $p.IndexOf("=")
            if ($eq -gt 0) {
                $val = $p.Substring($eq + 1).Trim()
                if ($val.Length -ge 8 -and $out.IndexOf($val, [StringComparison]::Ordinal) -ge 0) {
                    $out = $out.Replace($val, "<redacted>")
                }
            }
        }
    }
    $out = $out.Replace("`r", " ").Replace("`n", " ")
    $out = $out.Trim()
    if ($out.Length -gt 400) { $out = $out.Substring(0, 400) + "..." }
    return $out
}

function ConvertTo-Poe1CnFormBody {
    <#
    .SYNOPSIS
        Encode a hashtable as an application/x-www-form-urlencoded body.
    .DESCRIPTION
        Keys are sorted for deterministic output. $null values are skipped; an
        empty realm value is skipped (CONTRACT 5: realm is omitted when empty).
        Both keys and values are UTF-8 percent-encoded via Util.
    #>
    [CmdletBinding()]
    param(
        [hashtable]$Form = @{}
    )
    if ($null -eq $Form -or $Form.Count -eq 0) { return "" }
    $keys = @($Form.Keys | ForEach-Object { [string]$_ } | Sort-Object)
    $parts = New-Object System.Collections.ArrayList
    foreach ($key in $keys) {
        $value = $Form[$key]
        if ($null -eq $value) { continue }
        $text = [string]$value
        if ($key -ieq "realm" -and $text.Length -eq 0) { continue }
        [void]$parts.Add((ConvertTo-Poe1CnUrlEncoded -Text $key) + "=" + (ConvertTo-Poe1CnUrlEncoded -Text $text))
    }
    return ($parts -join "&")
}

function Get-Poe1CnRetryAfterSeconds {
    <#
    .SYNOPSIS
        Parse a Retry-After header into whole seconds. Returns $null when absent
        or unparseable.
    #>
    [CmdletBinding()]
    param(
        $Headers
    )
    $raw = Get-Poe1CnHeaderValue -Headers $Headers -Name "retry-after"
    if ($null -eq $raw) { return $null }
    $text = ([string]$raw).Trim()
    if ($text.Length -eq 0) { return $null }
    $seconds = 0
    if ([int]::TryParse($text, [ref]$seconds)) {
        if ($seconds -lt 0) { return 0 }
        return $seconds
    }
    $date = [DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse($text, [ref]$date)) {
        $delta = ($date - [DateTimeOffset]::UtcNow).TotalSeconds
        if ($delta -lt 0) { return 0 }
        return [int][Math]::Ceiling($delta)
    }
    return $null
}

function ConvertFrom-Poe1CnUnixSeconds {
    <#
    .SYNOPSIS
        Unix seconds -> local DateTimeOffset (never throws).
    #>
    [CmdletBinding()]
    param(
        $Seconds
    )
    if ($null -eq $Seconds) { return $null }
    $value = 0L
    if (-not [long]::TryParse([string]$Seconds, [ref]$value)) { return $null }
    try {
        return [DateTimeOffset]::FromUnixTimeSeconds($value)
    } catch {
        $epoch = New-Object DateTimeOffset(1970, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
        return $epoch.AddSeconds([double]$value)
    }
}

# ---------------------------------------------------------------------------
# Session file / JWT
# ---------------------------------------------------------------------------

function Get-Poe1CnCookieHeader {
    <#
    .SYNOPSIS
        Build the Cookie request header from the raw session text.
    .DESCRIPTION
        CONTRACT 4: only POESESSID is required. session.txt may contain just
        "POESESSID=..." or the full cookie line / a cURL -b value. Extract
        POESESSID=... with a regex and send only that; when the regex does not
        match, pass the whole trimmed text through unchanged.
        The value is never logged.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$SessionText
    )
    if ($null -eq $SessionText) { return "" }
    $text = $SessionText.Trim()
    if ($text.Length -eq 0) { return "" }
    $match = [regex]::Match($text, "POESESSID=([^;\s]+)", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($match.Success) {
        return "POESESSID=" + $match.Groups[1].Value.Trim()
    }
    return $text
}

function Get-Poe1CnSessionInfo {
    <#
    .SYNOPSIS
        Inspect <Root>/session.txt and report whether POESESSID/POETOKEN exist.
    .DESCRIPTION
        CONTRACT 4: session.txt holds the cookie material (a bare
        "POESESSID=..." line or a full cookie line). POESESSID is the only
        required credential; POETOKEN is optional. Its JWT exp is reported as
        reference information only (HoursLeft) and is NOT used to decide that a
        session is invalid.
        Cookie values are never returned, logged or included in message text.
        Returns: @{ HasPoesessid; HasPoetoken; CookieCount; ExpiresAt; HoursLeft; Message }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$SessionFile = "session.txt"
    )
    $result = @{
        HasPoesessid = $false
        HasPoetoken = $false
        CookieCount = 0
        ExpiresAt = $null
        HoursLeft = $null
        Message = ""
    }
    $path = Join-Poe1CnPath -Root $Root -Relative $SessionFile
    if (-not [IO.File]::Exists($path)) {
        $result.Message = "session file not found: " + $SessionFile
        return $result
    }
    $text = ""
    try {
        $text = [IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8).Trim()
    } catch {
        $result.Message = "session file could not be read"
        return $result
    }
    $text = $text.TrimStart([char]0xFEFF).Trim()
    if ($text.Length -eq 0) {
        $result.Message = "session file is empty"
        return $result
    }
    # Cookie line: a single line, pairs separated by ";".
    $pairs = @($text -split ";")
    $token = $null
    $cookieCount = 0
    foreach ($pair in $pairs) {
        $p = $pair.Trim()
        if ($p.Length -eq 0) { continue }
        $eq = $p.IndexOf("=")
        if ($eq -le 0) { continue }
        $name = $p.Substring(0, $eq).Trim()
        $value = $p.Substring($eq + 1).Trim()
        $cookieCount++
        if ([string]::Equals($name, "POESESSID", [StringComparison]::OrdinalIgnoreCase) -and $value.Length -gt 0) {
            $result.HasPoesessid = $true
        }
        if ([string]::Equals($name, "POETOKEN", [StringComparison]::OrdinalIgnoreCase) -and $value.Length -gt 0) {
            $result.HasPoetoken = $true
            $token = $value
        }
    }
    $result.CookieCount = $cookieCount
    $expiresAt = $null
    $hoursLeft = $null
    if ($result.HasPoetoken -and $null -ne $token) {
        $expiresAt = $null
        try {
            $segments = $token.Split(".")
            if ($segments.Length -ge 2) {
                $payload = $segments[1].Replace("-", "+").Replace("_", "/")
                switch ($payload.Length % 4) {
                    2 { $payload = $payload + "==" }
                    3 { $payload = $payload + "=" }
                    1 { throw "bad base64url payload" }
                }
                $bytes = [Convert]::FromBase64String($payload)
                $json = [System.Text.Encoding]::UTF8.GetString($bytes)
                $payloadObject = ConvertFrom-Poe1CnJsonText -Text $json
                $expSeconds = Get-Poe1CnProp -Object $payloadObject -Path "exp"
                $expiresAt = ConvertFrom-Poe1CnUnixSeconds -Seconds $expSeconds
            }
        } catch {
            $expiresAt = $null
        }
        if ($null -ne $expiresAt) {
            $result.ExpiresAt = $expiresAt.ToLocalTime().ToString("yyyy-MM-ddTHH:mm:sszzz")
            $hoursLeft = [Math]::Round(($expiresAt - [DateTimeOffset]::UtcNow).TotalHours, 1)
            $result.HoursLeft = $hoursLeft
        }
    }
    if (-not $result.HasPoesessid) {
        $result.Message = "POESESSID absent from " + $SessionFile + "; a POESESSID cookie is required"
    } elseif ($result.HasPoetoken) {
        $result.Message = "POESESSID present; POETOKEN present (optional)"
    } else {
        $result.Message = "POESESSID present; POETOKEN absent (optional)"
    }
    return $result
}

# ---------------------------------------------------------------------------
# Rate limit parsing / prediction (CONTRACT 5.3)
# ---------------------------------------------------------------------------

function ConvertTo-Poe1CnLimitTriples {
    <#
    .SYNOPSIS
        Parse "a:b:c,d:e:f" rate-limit header values into an array of hashtables.
    .DESCRIPTION
        Returns @( @{ Max = a; WindowSec = b; PenaltySec = c }, ... ) for limit
        headers, and @( @{ Used = a; WindowSec = b; PenaltySec = c }, ... ) when
        -State is specified (first number means "used", not "max").
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Text,
        [switch]$State
    )
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $Text) { return @() }
    foreach ($chunk in $Text.Split(",")) {
        $part = $chunk.Trim()
        if ($part.Length -eq 0) { continue }
        $bits = $part.Split(":")
        if ($bits.Length -lt 3) { continue }
        $first = 0
        $window = 0
        $penalty = 0
        if (-not [int]::TryParse($bits[0].Trim(), [ref]$first)) { continue }
        if (-not [int]::TryParse($bits[1].Trim(), [ref]$window)) { continue }
        if (-not [int]::TryParse($bits[2].Trim(), [ref]$penalty)) { $penalty = 0 }
        if ($State) {
            [void]$out.Add(@{ Used = $first; WindowSec = $window; PenaltySec = $penalty })
        } else {
            [void]$out.Add(@{ Max = $first; WindowSec = $window; PenaltySec = $penalty })
        }
    }
    return @($out)
}

function Get-Poe1CnRateLimitMap {
    <#
    .SYNOPSIS
        Parse PoE rate-limit response headers into a structured object.
    .DESCRIPTION
        Input is any header container (hashtable / pscustomobject / curl header
        table, keys case-insensitive). Returns:
          @{ Policy; RulesRaw; HasRateLimit; Rules = @( @{ Name; Limits; State } );
             Account; AccountState; Ip; IpState }
        Invoke-Poe1CnApi stores this object under Result.Headers["ratelimit"] so
        the CLI/report can show request budget usage (Lead request, 2026-12-02).
    #>
    [CmdletBinding()]
    param(
        $Headers
    )
    $policy = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-policy"
    $map = @{
        Policy = $null
        RulesRaw = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-rules"
        HasRateLimit = $false
        Rules = @()
        Account = @()
        AccountState = @()
        Ip = @()
        IpState = @()
    }
    if ($null -ne $policy) { $map.Policy = [string]$policy }
    $accountRaw = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-account"
    $accountStateRaw = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-account-state"
    $ipRaw = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-ip"
    $ipStateRaw = Get-Poe1CnHeaderValue -Headers $Headers -Name "x-rate-limit-ip-state"
    $account = ConvertTo-Poe1CnLimitTriples -Text ([string]$accountRaw) -State:$false
    $accountState = ConvertTo-Poe1CnLimitTriples -Text ([string]$accountStateRaw) -State:$true
    $ip = ConvertTo-Poe1CnLimitTriples -Text ([string]$ipRaw) -State:$false
    $ipState = ConvertTo-Poe1CnLimitTriples -Text ([string]$ipStateRaw) -State:$true
    $map.Account = $account
    $map.AccountState = $accountState
    $map.Ip = $ip
    $map.IpState = $ipState
    $rules = New-Object System.Collections.ArrayList
    if ($account.Count -gt 0 -or $accountState.Count -gt 0) {
        [void]$rules.Add(@{ Name = "Account"; Limits = $account; State = $accountState })
    }
    if ($ip.Count -gt 0 -or $ipState.Count -gt 0) {
        [void]$rules.Add(@{ Name = "Ip"; Limits = $ip; State = $ipState })
    }
    $map.Rules = @($rules)
    if ($account.Count -gt 0 -or $ip.Count -gt 0 -or $null -ne $policy) { $map.HasRateLimit = $true }
    return $map
}

function Get-Poe1CnRateLimitDelayMs {
    <#
    .SYNOPSIS
        Predicted pre-request sleep (ms) for one rate-limit policy.
    .DESCRIPTION
        CONTRACT 5.3: sleep until the oldest in-window request slides out of the
        window when the 60s window is within 2 requests of its limit, or the
        1800s window is within 5 requests of its limit.
        -RequestTimes: [DateTime] UTC starts already made by this process.
        -Rules: array of @{ Max; WindowSec; PenaltySec }.
        -ServerState: array of @{ Used; WindowSec; PenaltySec } taken from the
                      last response's X-Rate-Limit-*-State header.
        -ServerStateAt: [DateTime] UTC when that state was captured.
        Returns 0 when no sleep is needed. Testable without waiting.
    #>
    [CmdletBinding()]
    param(
        [object[]]$RequestTimes = @(),
        [object[]]$Rules = @(),
        [object[]]$ServerState = @(),
        $ServerStateAt = $null,
        $Now = $null
    )
    if ($null -eq $Now) { $Now = [DateTime]::UtcNow }
    $delayMs = 0.0
    $times = @($RequestTimes | Where-Object { $null -ne $_ } | Sort-Object)
    foreach ($rule in @($Rules)) {
        if ($null -eq $rule) { continue }
        $max = [int]$rule["Max"]
        $windowSec = [int]$rule["WindowSec"]
        if ($max -le 0 -or $windowSec -le 0) { continue }
        $safety = 2
        if ($windowSec -gt 120) { $safety = 5 }
        $threshold = $max - $safety
        if ($threshold -lt 0) { $threshold = 0 }
        $inWindow = @($times | Where-Object { ($Now - $_).TotalSeconds -lt $windowSec })
        if ($inWindow.Count -ge $threshold -and $inWindow.Count -gt 0) {
            $oldest = $inWindow[0]
            $wait = (($oldest.AddSeconds($windowSec)) - $Now).TotalMilliseconds
            if ($wait -gt $delayMs) { $delayMs = $wait }
        }
    }
    if ($null -ne $ServerStateAt -and @($ServerState).Count -gt 0) {
        foreach ($state in @($ServerState)) {
            if ($null -eq $state) { continue }
            $used = [int]$state["Used"]
            $windowSec = [int]$state["WindowSec"]
            if ($windowSec -le 0) { continue }
            $matchedRule = $null
            foreach ($rule in @($Rules)) {
                if ($null -eq $rule) { continue }
                if ([int]$rule["WindowSec"] -eq $windowSec) { $matchedRule = $rule; break }
            }
            if ($null -eq $matchedRule) { continue }
            $safety = 2
            if ($windowSec -gt 120) { $safety = 5 }
            $threshold = [int]$matchedRule["Max"] - $safety
            if ($threshold -lt 0) { $threshold = 0 }
            if ($used -ge $threshold) {
                $wait = (($ServerStateAt.AddSeconds($windowSec)) - $Now).TotalMilliseconds
                if ($wait -gt $delayMs) { $delayMs = $wait }
            }
        }
    }
    if ($delayMs -lt 0) { $delayMs = 0 }
    return $delayMs
}

function Update-Poe1CnRateLimitState {
    <#
    .SYNOPSIS
        Store the parsed rate-limit rules/state of the last response for a policy.
    .DESCRIPTION
        Account rules win over Ip rules because this pipeline is authenticated
        with an account cookie. Never throws.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Policy,
        $Map
    )
    if ($null -eq $Map) { return }
    $state = $script:Poe1CnApiState
    $entry = $state.RateLimit[$Policy]
    if ($null -eq $entry) {
        $entry = @{ Rules = @(); PolicyName = $null; ServerState = @(); ServerStateAt = $null }
        $state.RateLimit[$Policy] = $entry
    }
    if ($null -ne $Map.Policy) { $entry["PolicyName"] = [string]$Map.Policy }
    $accountLimits = @($Map.Account)
    $ipLimits = @($Map.Ip)
    if ($accountLimits.Count -gt 0) {
        $entry["Rules"] = $accountLimits
    } elseif ($ipLimits.Count -gt 0) {
        $entry["Rules"] = $ipLimits
    }
    $accountState = @($Map.AccountState)
    $ipState = @($Map.IpState)
    if ($accountState.Count -gt 0) {
        $entry["ServerState"] = $accountState
    } elseif ($ipState.Count -gt 0) {
        $entry["ServerState"] = $ipState
    }
    $entry["ServerStateAt"] = [DateTime]::UtcNow
}

function Register-Poe1CnRequestStart {
    <#
    .SYNOPSIS
        Record one request start for interval + rate-limit bookkeeping.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$Policy
    )
    $state = $script:Poe1CnApiState
    $now = [DateTime]::UtcNow
    $state.LastRequestAt[$BaseUrl] = $now
    $list = $state.Requests[$Policy]
    if ($null -eq $list) {
        $list = New-Object System.Collections.ArrayList
        $state.Requests[$Policy] = $list
    }
    [void]$list.Add($now)
    # Drop entries older than the largest known window (1800s); keep 1900s.
    $cutoff = $now.AddSeconds(-1900)
    $remove = 0
    while ($remove -lt $list.Count -and $list[$remove] -lt $cutoff) { $remove++ }
    if ($remove -gt 0) { $list.RemoveRange(0, $remove) }
}

# ---------------------------------------------------------------------------
# Transport: curl.exe (real) or offline test hook
# ---------------------------------------------------------------------------

function Resolve-Poe1CnCurl {
    <#
    .SYNOPSIS
        Locate curl.exe, caching the resolved path.
    .DESCRIPTION
        CONTRACT 2.3: curl.exe is required. Throws an English error code when
        missing so the CLI can turn it into a Chinese hint.
    #>
    [CmdletBinding()]
    param()
    $state = $script:Poe1CnApiState
    if (-not [string]::IsNullOrEmpty($state.CurlPath)) {
        if (-not [IO.File]::Exists($state.CurlPath)) {
            throw "CURL_NOT_FOUND: configured curl path does not exist"
        }
        return $state.CurlPath
    }
    $command = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($null -eq $command) {
        throw "CURL_NOT_FOUND: curl.exe is required; Windows 10/11 ships it in C:\Windows\System32\curl.exe"
    }
    if (-not [IO.File]::Exists($command.Source)) {
        throw "CURL_NOT_FOUND: curl.exe could not be resolved to a file path"
    }
    $state.CurlPath = $command.Source
    return $command.Source
}

function ConvertFrom-Poe1CnHeaderFile {
    <#
    .SYNOPSIS
        Parse a curl -D header dump into a lowercase-keyed hashtable.
    .DESCRIPTION
        Handles multiple header blocks (redirects, 100-continue) by letting later
        blocks override earlier ones; values of duplicate headers are joined.
    #>
    [CmdletBinding()]
    param(
        [string]$Path
    )
    $table = @{}
    if (-not [IO.File]::Exists($Path)) { return $table }
    $text = ""
    try {
        $text = [IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    } catch {
        return $table
    }
    $lines = @($text -split "`r?`n")
    foreach ($line in $lines) {
        if ($null -eq $line) { continue }
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        if ($trimmed.StartsWith("HTTP/")) { continue }
        $idx = $trimmed.IndexOf(":")
        if ($idx -le 0) { continue }
        $name = $trimmed.Substring(0, $idx).Trim().ToLowerInvariant()
        $value = $trimmed.Substring($idx + 1).Trim()
        if ($table.ContainsKey($name)) {
            $table[$name] = ([string]$table[$name]) + ", " + $value
        } else {
            $table[$name] = $value
        }
    }
    return $table
}

function Format-Poe1CnCurlFailure {
    <#
    .SYNOPSIS
        Build a readable curl failure detail from the captured streams.
    .DESCRIPTION
        Never returns the old opaque "no detail": when LASTEXITCODE is missing it
        says so explicitly, and when every stream is empty it adds a likely cause.
        The response body is capped so a huge HTML page cannot flood the log.
    #>
    [CmdletBinding()]
    param(
        [object[]]$OutputLines = @(),
        $ExitCode,
        [int]$Status = 0,
        [AllowEmptyString()][string]$Content = "",
        [AllowEmptyString()][string]$Caught = ""
    )
    $exitText = "curl exit unknown (LASTEXITCODE empty)"
    if ($null -ne $ExitCode -and ([string]$ExitCode).Length -gt 0) {
        $number = 0
        if ([int]::TryParse([string]$ExitCode, [ref]$number)) { $exitText = "curl exit " + $number }
        else { $exitText = "curl exit " + [string]$ExitCode }
    }
    $candidates = New-Object System.Collections.ArrayList
    if (-not [string]::IsNullOrWhiteSpace($Caught)) { [void]$candidates.Add($Caught.Trim()) }
    foreach ($line in @($OutputLines)) {
        $text = ([string]$line).Trim()
        if ($text.Length -eq 0) { continue }
        if ($text -match '^\s*\d{3}\s+[0-9]+(?:\.[0-9]+)?\s*$') { continue }
        [void]$candidates.Add($text)
    }
    if (-not [string]::IsNullOrWhiteSpace($Content)) {
        $flat = (([string]$Content).Trim()) -replace '\s+', ' '
        if ($flat.Length -gt 0) {
            if ($flat.Length -gt 240) { $flat = $flat.Substring(0, 240) + "..." }
            [void]$candidates.Add("body: " + $flat)
        }
    }
    $detail = ""
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace([string]$candidate)) { $detail = [string]$candidate; break }
    }
    if ([string]::IsNullOrWhiteSpace($detail)) {
        $detail = "no output from curl"
        if ($Status -gt 0) { $detail = $detail + " (HTTP " + $Status + ")" }
        $detail = $detail + "; check network / proxy / DNS / firewall"
    }
    return ($exitText + ": " + $detail)
}

function Send-Poe1CnCurlRequest {
    <#
    .SYNOPSIS
        Execute one curl.exe POST form request and read the response.
    .DESCRIPTION
        All arguments are passed through a PowerShell array splat (never through
        cmd), so Chinese / quoting never reach a command line parser.
        Body and headers are written to temporary files under <Root>/.tmp.
        Returns @{ Status; Content; Headers; Error; Ms }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$FormBody,
        [Parameter(Mandatory = $true)][hashtable]$Headers,
        [int]$TimeoutSec = 40
    )
    $curl = Resolve-Poe1CnCurl
    $timeout = $TimeoutSec
    if ($timeout -lt 1) { $timeout = 1 }
    $tmpDir = Join-Poe1CnPath -Root $Root -Relative ".tmp"
    if (-not [IO.Directory]::Exists($tmpDir)) { [void][IO.Directory]::CreateDirectory($tmpDir) }
    $id = [Guid]::NewGuid().ToString("N")
    $formPath = Join-Path -Path $tmpDir -ChildPath ("form-" + $id + ".txt")
    $bodyPath = Join-Path -Path $tmpDir -ChildPath ("body-" + $id + ".json")
    $headerPath = Join-Path -Path $tmpDir -ChildPath ("hdr-" + $id + ".txt")
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $result = @{
        Status = 0
        Content = $null
        Headers = @{}
        Error = $null
        Ms = 0
    }
    try {
        [IO.File]::WriteAllText($formPath, $FormBody, $utf8)
        $arguments = New-Object System.Collections.ArrayList
        [void]$arguments.Add("-sS")
        [void]$arguments.Add("--compressed")
        [void]$arguments.Add("--max-time")
        [void]$arguments.Add([string]$timeout)
        [void]$arguments.Add("--connect-timeout")
        [void]$arguments.Add([string]([Math]::Min(10, $timeout)))
        [void]$arguments.Add("-o")
        [void]$arguments.Add($bodyPath)
        [void]$arguments.Add("-D")
        [void]$arguments.Add($headerPath)
        [void]$arguments.Add("-w")
        [void]$arguments.Add('%{http_code} %{time_total}')
        [void]$arguments.Add("-X")
        [void]$arguments.Add("POST")
        foreach ($key in $Headers.Keys) {
            $value = $Headers[$key]
            if ($null -eq $value) { continue }
            [void]$arguments.Add("-H")
            [void]$arguments.Add(([string]$key) + ": " + ([string]$value))
        }
        [void]$arguments.Add("--data-binary")
        [void]$arguments.Add("@" + $formPath)
        [void]$arguments.Add($Url)
        $savedPreference = $ErrorActionPreference
        $caughtText = ""
        $exitCode = $null
        $rawOutput = @()
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            # A native command writing to stderr becomes a terminating error when
            # the caller runs with $ErrorActionPreference = 'Stop'. Capture it as
            # a normal result instead, keeping the real stderr text for the log.
            $ErrorActionPreference = "Continue"
            $rawOutput = & $curl @arguments 2>&1
            $exitCode = $LASTEXITCODE
        } catch {
            $caughtText = $_.Exception.Message
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $savedPreference
        }
        $stopwatch.Stop()
        $lines = @($rawOutput | ForEach-Object { [string]$_ })
        $status = 0
        $transferMs = -1
        foreach ($line in $lines) {
            if ($line -match '^\s*(\d{3})\s+([0-9]+(?:\.[0-9]+)?)\s*$') {
                $status = [int]$Matches[1]
                $transferMs = [int][Math]::Round(([double]$Matches[2]) * 1000.0)
            }
        }
        $result.Status = $status
        $result.Ms = $stopwatch.ElapsedMilliseconds
        if ($transferMs -ge 0) { $result.Ms = $transferMs }
        $result.Headers = ConvertFrom-Poe1CnHeaderFile -Path $headerPath
        if ([IO.File]::Exists($bodyPath)) {
            $content = [IO.File]::ReadAllText($bodyPath, [System.Text.Encoding]::UTF8)
            $result.Content = $content.TrimStart([char]0xFEFF)
        }
        $exitNumber = 0
        $hasExitCode = $false
        if ($null -ne $exitCode -and ([string]$exitCode).Length -gt 0) {
            if ([int]::TryParse([string]$exitCode, [ref]$exitNumber)) { $hasExitCode = $true }
        }
        $failed = (-not $hasExitCode) -or ($exitNumber -ne 0) -or (-not [string]::IsNullOrWhiteSpace($caughtText))
        if ($failed) {
            if ($hasExitCode -and $exitNumber -eq 28) {
                $result.Error = "Timeout after " + $timeout + "s (curl exit 28)"
            } else {
                $errorExit = $null
                if ($hasExitCode) { $errorExit = $exitNumber }
                $result.Error = Format-Poe1CnCurlFailure -OutputLines $lines -ExitCode $errorExit -Status $status -Content $result.Content -Caught $caughtText
            }
        }
    } finally {
        foreach ($path in @($formPath, $bodyPath, $headerPath)) {
            try {
                if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
            } catch {
                # temp cleanup must never mask the request result
            }
        }
    }
    return $result
}

function Invoke-Poe1CnTransport {
    <#
    .SYNOPSIS
        Send one prepared request through the offline test hook or curl.exe.
    .DESCRIPTION
        The request object passed to the test hook is a hashtable:
          @{ Method; Url; Path; Policy; Form; Body; Headers; Cookie; TimeoutSec; Root }
        A hook response may be a hashtable/pscustomobject with:
          Status (int), Content (string), Headers (hashtable),
          Error (string, optional -> simulated network failure), Ms (int, optional)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Request
    )
    $state = $script:Poe1CnApiState
    $transport = $state.Transport
    if ($null -ne $transport) {
        $raw = & $transport $Request
        $hash = @{}
        if ($null -ne $raw) {
            if ($raw -is [System.Collections.IDictionary]) {
                foreach ($key in $raw.Keys) { $hash[[string]$key] = $raw[$key] }
            } else {
                foreach ($prop in $raw.PSObject.Properties) { $hash[[string]$prop.Name] = $prop.Value }
            }
        }
        $response = @{
            Status = 0
            Content = $null
            Headers = @{}
            Error = $null
            Ms = 0
        }
        if ($hash.ContainsKey("Status")) { $response.Status = [int]$hash["Status"] }
        if ($hash.ContainsKey("Content")) {
            if ($null -ne $hash["Content"]) { $response.Content = [string]$hash["Content"] }
        }
        if ($hash.ContainsKey("Headers")) { $response.Headers = ConvertTo-Poe1CnHeaderTable -Headers $hash["Headers"] }
        if ($hash.ContainsKey("Error")) {
            if ($null -ne $hash["Error"] -and ([string]$hash["Error"]).Length -gt 0) { $response.Error = [string]$hash["Error"] }
        }
        if ($hash.ContainsKey("Ms")) { $response.Ms = [int]$hash["Ms"] }
        return $response
    }
    return (Send-Poe1CnCurlRequest -Root $Request.Root -Url $Request.Url -FormBody $Request.Body -Headers $Request.Headers -TimeoutSec $Request.TimeoutSec)
}

# ---------------------------------------------------------------------------
# Core API call
# ---------------------------------------------------------------------------

function Invoke-Poe1CnApi {
    <#
    .SYNOPSIS
        POST one form to a PoE CN character-window endpoint with retries,
        rate limiting and cookie auth (CONTRACT 5, 5.3, 11).
    .PARAMETER BaseUrl
        e.g. https://poe.game.qq.com
    .PARAMETER Path
        e.g. /character-window/get-items
    .PARAMETER Form
        Form fields as a hashtable (values are URL-encoded internally).
    .PARAMETER SessionId
        Session material from session.txt: a bare "POESESSID=..." line or the
        full cookie line. Only POESESSID is extracted and sent (CONTRACT 4).
        Never logged and never present in Error.
    .PARAMETER Realm
        Realm field ("pc"). Empty string keeps the field out of the form.
    .OUTPUTS
        [pscustomobject] @{ Ok; Status; Content; Json; Headers; Url; Ms; Error; RetryAfter }
        Headers additionally holds a parsed "ratelimit" object produced by
        Get-Poe1CnRateLimitMap.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$Path,
        [hashtable]$Form = @{},
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $state = $script:Poe1CnApiState
    if ([string]::IsNullOrEmpty($BaseUrl)) { throw "INVALID_ARGUMENT: BaseUrl is required" }
    $base = $BaseUrl.TrimEnd("/")
    $apiPath = $Path
    if (-not $apiPath.StartsWith("/")) { $apiPath = "/" + $apiPath }
    $url = $base + $apiPath
    $policy = Get-Poe1CnPolicyForPath -Path $apiPath
    $sessionRaw = $SessionId
    if ($null -eq $sessionRaw) { $sessionRaw = "" }
    $sessionRaw = $sessionRaw.Trim()
    # CONTRACT 4: only POESESSID is sent; POETOKEN is optional and never required.
    $cookieText = Get-Poe1CnCookieHeader -SessionText $sessionRaw

    # Effective form: merge -Realm, drop an empty realm.
    $effectiveForm = Copy-Poe1CnHashtable -Source $Form
    if ($Realm.Length -gt 0) {
        $currentRealm = $effectiveForm["realm"]
        if ($null -eq $currentRealm -or ([string]$currentRealm).Length -eq 0) {
            $effectiveForm["realm"] = $Realm
        }
    }
    $existingRealm = $effectiveForm["realm"]
    if ($null -ne $existingRealm -and ([string]$existingRealm).Length -eq 0) {
        $effectiveForm.Remove("realm")
    }
    $formBody = ConvertTo-Poe1CnFormBody -Form $effectiveForm

    # Header assembly order: defaults -> caller extra headers -> cookie.
    $headers = @{}
    $headers["accept"] = $script:Poe1CnApiDefaultAccept
    $headers["accept-language"] = $script:Poe1CnApiDefaultAcceptLanguage
    $headers["origin"] = $base
    $headers["referer"] = $base + "/"
    $headers["content-type"] = $script:Poe1CnApiDefaultContentType
    $headers["x-requested-with"] = "XMLHttpRequest"
    if ([string]::IsNullOrEmpty($UserAgent)) {
        $headers["user-agent"] = $script:Poe1CnApiDefaultUserAgent
    } else {
        $headers["user-agent"] = $UserAgent
    }
    if ($null -ne $ExtraHeaders) {
        foreach ($key in $ExtraHeaders.Keys) {
            $name = ([string]$key).ToLowerInvariant()
            if ($name -eq "cookie" -or $name -eq "host" -or $name -eq "content-length" -or $name -eq "connection" -or $name -eq "transfer-encoding") { continue }
            $headers[$name] = [string]$ExtraHeaders[$key]
        }
    }
    if ($cookieText.Length -gt 0) { $headers["cookie"] = $cookieText }

    $result = [pscustomobject]@{
        Ok = $false
        Status = 0
        Content = $null
        Json = $null
        Headers = @{}
        Url = $url
        Ms = 0
        Error = $null
        RetryAfter = $null
    }

    $maxAttempts = $MaxRetries + 1
    if ($maxAttempts -lt 1) { $maxAttempts = 1 }
    $secrets = @()
    if ($sessionRaw.Length -gt 0) { $secrets = @($sessionRaw) }
    if ($cookieText.Length -gt 0 -and $cookieText -ne $sessionRaw) { $secrets += $cookieText }
    $attempt = 0
    while ($attempt -lt $maxAttempts) {
        $attempt++
        # ---- pre-request waits: global request interval + predicted rate limit
        if (-not $NoRateLimit) {
            for ($guard = 0; $guard -lt 60; $guard++) {
                $now = [DateTime]::UtcNow
                $waitMs = 0.0
                if ($state.LastRequestAt.ContainsKey($base)) {
                    $gap = $RequestDelayMs - ($now - $state.LastRequestAt[$base]).TotalMilliseconds
                    if ($gap -gt $waitMs) { $waitMs = $gap }
                }
                $rateEntry = $state.RateLimit[$policy]
                $rules = $null
                $serverState = @()
                $serverStateAt = $null
                if ($null -ne $rateEntry) {
                    $rules = @($rateEntry["Rules"])
                    $serverState = @($rateEntry["ServerState"])
                    $serverStateAt = $rateEntry["ServerStateAt"]
                }
                if ($null -eq $rules -or @($rules).Count -eq 0) { $rules = $state.DefaultRules[$policy] }
                $predict = Get-Poe1CnRateLimitDelayMs -RequestTimes @($state.Requests[$policy]) -Rules $rules -ServerState $serverState -ServerStateAt $serverStateAt -Now $now
                if ($predict -gt $waitMs) { $waitMs = $predict }
                if ($waitMs -le 0) { break }
                $cap = [double]$state.MaxRateLimitSleepSec * 1000.0
                if ($waitMs -gt $cap) { $waitMs = $cap }
                $sleepMs = [int][Math]::Ceiling($waitMs)
                if ($sleepMs -le 0) { break }
                Start-Sleep -Milliseconds $sleepMs
            }
        }
        Register-Poe1CnRequestStart -BaseUrl $base -Policy $policy

        $request = @{
            Method = "POST"
            Url = $url
            Path = $apiPath
            Policy = $policy
            Form = $effectiveForm
            Body = $formBody
            Headers = $headers
            Cookie = $cookieText
            TimeoutSec = $TimeoutSec
            Root = $Root
        }
        $response = Invoke-Poe1CnTransport -Request $request
        $status = [int]$response.Status
        $result.Status = $status
        $result.Ms = [int]$response.Ms
        $result.Content = $response.Content
        $result.Headers = ConvertTo-Poe1CnHeaderTable -Headers $response.Headers
        $rateMap = Get-Poe1CnRateLimitMap -Headers $result.Headers
        $result.Headers["ratelimit"] = $rateMap
        Update-Poe1CnRateLimitState -Policy $policy -Map $rateMap
        $retryAfter = Get-Poe1CnRetryAfterSeconds -Headers $result.Headers

        if ($null -ne $response.Error -and ([string]$response.Error).Length -gt 0) {
            $safe = Protect-Poe1CnErrorText -Text ([string]$response.Error) -Secrets $secrets
            $result.Error = "Network error: " + $safe
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " network error: " + $safe) -Level Warn -NoConsole
            if ($attempt -lt $maxAttempts) {
                $backoff = [double]$state.RetryBaseSec * [Math]::Pow(2, $attempt - 1)
                if ($backoff -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Round($backoff * 1000.0)) }
                continue
            }
            $result.Error = "Network error after " + $attempt + " attempts: " + $safe
            break
        }

        if ($status -ge 200 -and $status -lt 300) {
            $result.Ok = $true
            $result.Error = $null
            $result.RetryAfter = $null
            $content = $result.Content
            if ($null -eq $content) { $content = "" }
            $trimmed = $content.Trim()
            if ($trimmed.Length -eq 0) {
                $result.Json = $null
            } else {
                try {
                    $result.Json = ConvertFrom-Poe1CnJsonText -Text $content
                } catch {
                    $result.Ok = $false
                    $result.Json = $null
                    $result.Error = "Invalid JSON response (" + $status + ")"
                    Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " invalid JSON") -Level Warn -NoConsole
                }
            }
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> " + $status + " (" + $result.Ms + "ms)") -Level Info -NoConsole
            break
        }

        if ($status -eq 401) {
            $result.Error = "Unauthorized (401)"
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> 401 unauthorized") -Level Error -NoConsole
            break
        }
        if ($status -eq 403) {
            $result.Error = "Forbidden (403)"
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> 403 forbidden") -Level Error -NoConsole
            break
        }
        if ($status -eq 429) {
            $waitSeconds = $null
            if ($null -ne $retryAfter) { $waitSeconds = $retryAfter } else { $waitSeconds = [int]$state.RetryAfterFallbackSec }
            $result.RetryAfter = [int]$waitSeconds
            $result.Error = "Rate limited (429)"
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> 429, wait " + $waitSeconds + "s") -Level Warn -NoConsole
            if ($attempt -lt $maxAttempts) {
                if ($waitSeconds -gt 0) { Start-Sleep -Seconds ([int]$waitSeconds) }
                continue
            }
            $result.Error = "Rate limited (429) after " + $attempt + " attempts"
            break
        }
        if ($status -ge 500) {
            $result.Error = "Server error (" + $status + ")"
            Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> " + $status) -Level Warn -NoConsole
            if ($attempt -lt $maxAttempts) {
                $backoff = [double]$state.RetryBaseSec * [Math]::Pow(2, $attempt - 1)
                if ($backoff -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Round($backoff * 1000.0)) }
                continue
            }
            $result.Error = "Server error (" + $status + ") after " + $attempt + " attempts"
            break
        }
        # Other 3xx/4xx statuses are not retried.
        $result.Error = "HTTP (" + $status + ")"
        Write-Poe1CnLog -Root $Root -Message ("[api] POST " + $apiPath + " -> " + $status) -Level Error -NoConsole
        break
    }
    return $result
}

# ---------------------------------------------------------------------------
# Endpoint wrappers (CONTRACT 11)
# ---------------------------------------------------------------------------

function Merge-Poe1CnRequestHeaders {
    <#
    .SYNOPSIS
        Copy caller extra headers and add an account-specific Referer default.
    .DESCRIPTION
        CONTRACT 5: referer is
        https://poe.game.qq.com/account/view-profile/<urlenc display account>/characters
        The canonical account name uses "#" (e.g. "Name#1234"); the website
        display form uses "-" (e.g. "Name-1234"), so "#" is replaced with "-" here.
    #>
    [CmdletBinding()]
    param(
        [hashtable]$ExtraHeaders = @{},
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName
    )
    $merged = Copy-Poe1CnHashtable -Source $ExtraHeaders
    $hasReferer = $false
    foreach ($key in $merged.Keys) {
        if ([string]::Equals([string]$key, "referer", [StringComparison]::OrdinalIgnoreCase)) { $hasReferer = $true }
    }
    if (-not $hasReferer -and $AccountName.Length -gt 0) {
        $display = $AccountName.Replace("#", "-")
        $merged["referer"] = $BaseUrl.TrimEnd("/") + "/account/view-profile/" + (ConvertTo-Poe1CnUrlEncoded -Text $display) + "/characters"
    }
    return $merged
}

function New-Poe1CnApiArgumentTable {
    <#
    .SYNOPSIS
        Build the Invoke-Poe1CnApi splat table shared by all wrappers.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$Path,
        [hashtable]$Form = @{},
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $argsTable = @{
        BaseUrl = $BaseUrl
        Path = $Path
        Form = $Form
        SessionId = $SessionId
        Root = $Root
        Realm = $Realm
        RequestDelayMs = $RequestDelayMs
        MaxRetries = $MaxRetries
        TimeoutSec = $TimeoutSec
        UserAgent = $UserAgent
        ExtraHeaders = $ExtraHeaders
    }
    if ($NoRateLimit) { $argsTable["NoRateLimit"] = $true }
    return $argsTable
}

function Get-Poe1CnCharacters {
    <#
    .SYNOPSIS
        GET /character-window/get-characters (POST form) - all characters of an account.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $form = @{ accountName = $AccountName }
    $mergedHeaders = Merge-Poe1CnRequestHeaders -ExtraHeaders $ExtraHeaders -BaseUrl $BaseUrl -AccountName $AccountName
    $argsTable = New-Poe1CnApiArgumentTable -BaseUrl $BaseUrl -Path "/character-window/get-characters" -Form $form -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $mergedHeaders -NoRateLimit:$NoRateLimit
    return (Invoke-Poe1CnApi @argsTable)
}

function Get-Poe1CnItems {
    <#
    .SYNOPSIS
        GET /character-window/get-items (POST form) - equipment + inventory of one character.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$CharacterName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $form = @{ accountName = $AccountName; character = $CharacterName }
    $mergedHeaders = Merge-Poe1CnRequestHeaders -ExtraHeaders $ExtraHeaders -BaseUrl $BaseUrl -AccountName $AccountName
    $argsTable = New-Poe1CnApiArgumentTable -BaseUrl $BaseUrl -Path "/character-window/get-items" -Form $form -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $mergedHeaders -NoRateLimit:$NoRateLimit
    return (Invoke-Poe1CnApi @argsTable)
}

function Get-Poe1CnPassives {
    <#
    .SYNOPSIS
        GET /character-window/get-passive-skills (POST form) - passive tree, tree jewels.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$CharacterName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $form = @{ accountName = $AccountName; character = $CharacterName }
    $mergedHeaders = Merge-Poe1CnRequestHeaders -ExtraHeaders $ExtraHeaders -BaseUrl $BaseUrl -AccountName $AccountName
    $argsTable = New-Poe1CnApiArgumentTable -BaseUrl $BaseUrl -Path "/character-window/get-passive-skills" -Form $form -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $mergedHeaders -NoRateLimit:$NoRateLimit
    return (Invoke-Poe1CnApi @argsTable)
}

function Get-Poe1CnStashTabs {
    <#
    .SYNOPSIS
        GET /character-window/get-stash-items?tabIndex=0&tabs=1 (POST form).
    .DESCRIPTION
        Returns the tab 0 response which carries numTabs/tabs metadata; the entry
        script saves it as raw/stash_tabs.json (page 0 is not requested twice).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$League,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $form = @{ accountName = $AccountName; league = $League; tabIndex = "0"; tabs = "1" }
    $mergedHeaders = Merge-Poe1CnRequestHeaders -ExtraHeaders $ExtraHeaders -BaseUrl $BaseUrl -AccountName $AccountName
    $argsTable = New-Poe1CnApiArgumentTable -BaseUrl $BaseUrl -Path "/character-window/get-stash-items" -Form $form -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $mergedHeaders -NoRateLimit:$NoRateLimit
    return (Invoke-Poe1CnApi @argsTable)
}

function Get-Poe1CnStashTab {
    <#
    .SYNOPSIS
        GET /character-window/get-stash-items?tabIndex=<n>&tabs=1 (POST form).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$League,
        [Parameter(Mandatory = $true)][int]$TabIndex,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    if ($TabIndex -lt 0) { throw "INVALID_ARGUMENT: TabIndex must be >= 0" }
    $form = @{ accountName = $AccountName; league = $League; tabIndex = [string]$TabIndex; tabs = "1" }
    $mergedHeaders = Merge-Poe1CnRequestHeaders -ExtraHeaders $ExtraHeaders -BaseUrl $BaseUrl -AccountName $AccountName
    $argsTable = New-Poe1CnApiArgumentTable -BaseUrl $BaseUrl -Path "/character-window/get-stash-items" -Form $form -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $mergedHeaders -NoRateLimit:$NoRateLimit
    return (Invoke-Poe1CnApi @argsTable)
}

function Test-Poe1CnSession {
    <#
    .SYNOPSIS
        Validate the session by fetching the account character list.
    .OUTPUTS
        @{ Ok; Message; Status; CharacterCount; CharacterNames; SessionInfo }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$AccountName,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][string]$Root,
        [AllowEmptyString()][string]$Realm = "",
        [int]$RequestDelayMs = 800,
        [int]$MaxRetries = 3,
        [int]$TimeoutSec = 40,
        [string]$UserAgent = "",
        [hashtable]$ExtraHeaders = @{},
        [switch]$NoRateLimit
    )
    $sessionInfo = Get-Poe1CnSessionInfo -Root $Root
    $response = Get-Poe1CnCharacters -BaseUrl $BaseUrl -AccountName $AccountName -SessionId $SessionId -Root $Root -Realm $Realm -RequestDelayMs $RequestDelayMs -MaxRetries $MaxRetries -TimeoutSec $TimeoutSec -UserAgent $UserAgent -ExtraHeaders $ExtraHeaders -NoRateLimit:$NoRateLimit
    $result = @{
        Ok = $false
        Message = ""
        Status = [int]$response.Status
        CharacterCount = 0
        CharacterNames = @()
        SessionInfo = $sessionInfo
    }
    if (-not $response.Ok) {
        $result.Message = [string]$response.Error
        if ([string]::IsNullOrEmpty($result.Message)) { $result.Message = "session validation failed" }
        return $result
    }
    $characters = @()
    if ($null -ne $response.Json) { $characters = @($response.Json) }
    $names = New-Object System.Collections.ArrayList
    foreach ($character in $characters) {
        if ($null -eq $character) { continue }
        $name = Get-Poe1CnProp -Object $character -Path "name"
        if ($null -ne $name -and ([string]$name).Length -gt 0) { [void]$names.Add([string]$name) }
    }
    $result.CharacterCount = $characters.Count
    $result.CharacterNames = @($names)
    $result.Ok = $true
    $result.Message = "OK"
    return $result
}
