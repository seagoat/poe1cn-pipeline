# Offline fake HTTP server for fetcher tests (curl.exe <-> 127.0.0.1 only).
# Owner: fetcher-dev. ASCII only. Windows PowerShell 5.1 / PowerShell 7.
# Started as a child process by run-tests.ps1:
#   powershell -NoProfile -ExecutionPolicy Bypass -File fake-server.ps1 -Port 0 -PortFile <file>
# It binds 127.0.0.1 on -Port (0 = ephemeral), writes the actual port to
# -PortFile and serves HTTP/1.1 requests until killed. Never touches the network.
param(
    [int]$Port = 0,
    [string]$PortFile = ""
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrEmpty($PortFile)) {
    Write-Output "ERROR:PortFile is required"
    exit 2
}

# Localised test strings built from code points (this file must stay pure ASCII).
$zhCharacter = -join @([char]0x53C1, [char]0x7FFC, [char]0x4E1D, [char]0x74DC)   # character name
$zhLeague = "S31" + (-join @([char]0x8D5B, [char]0x5B63))                        # S31 league
$zhTabName = -join @([char]0x4F20, [char]0x5947)                                 # tab display name

$script:RequestNumber = 0
$script:RouteCounts = @{}

function ConvertTo-JsonStringSafe {
    param([string]$Text)
    if ($null -eq $Text) { return "" }
    $out = $Text.Replace("\", "\\").Replace('"', '\"')
    $out = $out.Replace("`r", "\r").Replace("`n", "\n").Replace("`t", "\t")
    return $out
}

function Send-Response {
    param(
        $Stream,
        [int]$Status,
        [string]$Body,
        [string]$ExtraHeaders = ""
    )
    if ($null -eq $Body) { $Body = "" }
    $payload = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $head = "HTTP/1.1 " + $Status + " X`r`n" +
            "Content-Type: application/json; charset=utf-8`r`n" +
            "Content-Length: " + $payload.Length + "`r`n" +
            "Connection: close`r`n" +
            $ExtraHeaders + "`r`n"
    $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($headBytes, 0, $headBytes.Length)
    $Stream.Write($payload, 0, $payload.Length)
    $Stream.Flush()
}

try {
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $actualPort = $listener.LocalEndpoint.Port
    [IO.File]::WriteAllText($PortFile, [string]$actualPort, (New-Object System.Text.UTF8Encoding($false)))
} catch {
    try { [IO.File]::WriteAllText($PortFile, "ERROR:" + $_.Exception.Message) } catch { }
    exit 3
}

while ($true) {
    $client = $null
    try {
        $client = $listener.AcceptTcpClient()
        $client.NoDelay = $true
        $stream = $client.GetStream()
        $stream.ReadTimeout = 15000
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 4096, $true)
        $requestLine = $reader.ReadLine()
        if ($null -eq $requestLine) { continue }
        $headers = @{}
        while ($true) {
            $line = $reader.ReadLine()
            if ($null -eq $line -or $line -eq "") { break }
            $colon = $line.IndexOf(":")
            if ($colon -gt 0) {
                $headerName = $line.Substring(0, $colon).Trim().ToLowerInvariant()
                $headers[$headerName] = $line.Substring($colon + 1).Trim()
            }
        }
        $contentLength = 0
        if ($headers.ContainsKey("content-length")) {
            [void][int]::TryParse([string]$headers["content-length"], [ref]$contentLength)
        }
        $body = ""
        if ($contentLength -gt 0) {
            $buffer = New-Object char[] $contentLength
            $read = 0
            while ($read -lt $contentLength) {
                $count = $reader.Read($buffer, $read, $contentLength - $read)
                if ($count -le 0) { break }
                $read += $count
            }
            if ($read -gt 0) { $body = -join $buffer[0..($read - 1)] }
        }
        $method = "GET"
        $path = "/"
        if ($requestLine -match '^(\S+)\s+(\S+)') {
            $method = $Matches[1]
            $path = $Matches[2]
        }
        if ($path.Contains("?")) { $path = $path.Substring(0, $path.IndexOf("?")) }
        $form = @{}
        if ($body.Length -gt 0) {
            foreach ($pair in $body.Split("&")) {
                if ($pair.Length -eq 0) { continue }
                $eq = $pair.IndexOf("=")
                if ($eq -le 0) { continue }
                $key = [Uri]::UnescapeDataString($pair.Substring(0, $eq))
                $value = [Uri]::UnescapeDataString($pair.Substring($eq + 1))
                $form[$key] = $value
            }
        }
        $script:RequestNumber = $script:RequestNumber + 1
        $routeCount = 0
        if ($script:RouteCounts.ContainsKey($path)) { $routeCount = [int]$script:RouteCounts[$path] }
        $routeCount++
        $script:RouteCounts[$path] = $routeCount
        $responseBody = '{"ok":true}'

        if ($path -eq "/echo") {
            $cookie = ""
            if ($headers.ContainsKey("cookie")) { $cookie = [string]$headers["cookie"] }
            $userAgent = ""
            if ($headers.ContainsKey("user-agent")) { $userAgent = [string]$headers["user-agent"] }
            $accept = ""
            if ($headers.ContainsKey("accept")) { $accept = [string]$headers["accept"] }
            $acceptLanguage = ""
            if ($headers.ContainsKey("accept-language")) { $acceptLanguage = [string]$headers["accept-language"] }
            $origin = ""
            if ($headers.ContainsKey("origin")) { $origin = [string]$headers["origin"] }
            $referer = ""
            if ($headers.ContainsKey("referer")) { $referer = [string]$headers["referer"] }
            $requestedWith = ""
            if ($headers.ContainsKey("x-requested-with")) { $requestedWith = [string]$headers["x-requested-with"] }
            $contentType = ""
            if ($headers.ContainsKey("content-type")) { $contentType = [string]$headers["content-type"] }
            $customHeader = ""
            if ($headers.ContainsKey("x-test-header")) { $customHeader = [string]$headers["x-test-header"] }
            $responseBody = '{"method":"' + (ConvertTo-JsonStringSafe $method) + '"' +
                ',"path":"' + (ConvertTo-JsonStringSafe $path) + '"' +
                ',"body":"' + (ConvertTo-JsonStringSafe $body) + '"' +
                ',"form":' + (ConvertTo-Json -InputObject $form -Compress -Depth 5) + '' +
                ',"headers":{"cookie":"' + (ConvertTo-JsonStringSafe $cookie) + '"' +
                ',"userAgent":"' + (ConvertTo-JsonStringSafe $userAgent) + '"' +
                ',"accept":"' + (ConvertTo-JsonStringSafe $accept) + '"' +
                ',"acceptLanguage":"' + (ConvertTo-JsonStringSafe $acceptLanguage) + '"' +
                ',"origin":"' + (ConvertTo-JsonStringSafe $origin) + '"' +
                ',"referer":"' + (ConvertTo-JsonStringSafe $referer) + '"' +
                ',"requestedWith":"' + (ConvertTo-JsonStringSafe $requestedWith) + '"' +
                ',"contentType":"' + (ConvertTo-JsonStringSafe $contentType) + '"' +
                ',"custom":"' + (ConvertTo-JsonStringSafe $customHeader) + '"}' +
                ',"requestNumber":' + $script:RequestNumber +
                ',"routeCount":' + $routeCount + '}'
            Send-Response -Stream $stream -Status 200 -Body $responseBody
        } elseif ($path -eq "/ratelimit-headers") {
            $extra = "X-Rate-Limit-Policy: backend-character-request-limit`r`n" +
                     "X-Rate-Limit-Rules: Account,Ip`r`n" +
                     "X-Rate-Limit-Account: 10:60:60,50:1800:600`r`n" +
                     "X-Rate-Limit-Account-State: 1:60:0,26:1800:0`r`n" +
                     "X-Rate-Limit-Ip: 30:60:120,120:1800:600`r`n"
            Send-Response -Stream $stream -Status 200 -Body '{"ok":true}' -ExtraHeaders $extra
        } elseif ($path -eq "/err/401") {
            Send-Response -Stream $stream -Status 401 -Body '{"error":"unauthorized"}'
        } elseif ($path -eq "/err/403") {
            Send-Response -Stream $stream -Status 403 -Body '{"error":"forbidden"}'
        } elseif ($path -eq "/err/429-once") {
            if ($routeCount -eq 1) {
                Send-Response -Stream $stream -Status 429 -Body '{"error":"rate limited"}' -ExtraHeaders "Retry-After: 1`r`n"
            } else {
                Send-Response -Stream $stream -Status 200 -Body ('{"ok":true,"routeCount":' + $routeCount + '}')
            }
        } elseif ($path -eq "/err/500-once") {
            if ($routeCount -eq 1) {
                Send-Response -Stream $stream -Status 500 -Body '{"error":"server error"}'
            } else {
                Send-Response -Stream $stream -Status 200 -Body ('{"ok":true,"routeCount":' + $routeCount + '}')
            }
        } elseif ($path -eq "/err/500-always") {
            Send-Response -Stream $stream -Status 500 -Body '{"error":"server error"}'
        } elseif ($path -eq "/slow") {
            Start-Sleep -Milliseconds 3000
            Send-Response -Stream $stream -Status 200 -Body '{"ok":true,"slow":true}'
        } elseif ($path -eq "/character-window/get-characters") {
            $responseBody = '[{"name":"' + (ConvertTo-JsonStringSafe $zhCharacter) + '","realm":"pc","class":"Necromancer","league":"' + (ConvertTo-JsonStringSafe $zhLeague) + '","level":94,"lastLoginTime":1796142291,"pinnable":false}]'
            Send-Response -Stream $stream -Status 200 -Body $responseBody
        } elseif ($path -eq "/character-window/get-items") {
            $responseBody = '{"items":[],"character":{"name":"' + (ConvertTo-JsonStringSafe $zhCharacter) + '","class":"Necromancer","league":"' + (ConvertTo-JsonStringSafe $zhLeague) + '","level":94},"inventory":{"gold":646752,"extra_columns":2}}'
            Send-Response -Stream $stream -Status 200 -Body $responseBody
        } elseif ($path -eq "/character-window/get-passive-skills") {
            Send-Response -Stream $stream -Status 200 -Body '{"hashes":[1,2,3],"items":[],"ascendancy":3}'
        } elseif ($path -eq "/character-window/get-stash-items") {
            $tabIndex = "-1"
            if ($form.ContainsKey("tabIndex")) { $tabIndex = [string]$form["tabIndex"] }
            if ($tabIndex -eq "5" -and $routeCount -eq 1) {
                Send-Response -Stream $stream -Status 429 -Body '{"error":"rate limited"}' -ExtraHeaders "Retry-After: 1`r`n"
            } else {
                $responseBody = '{"numTabs":3,"tabs":[{"i":0,"n":"' + (ConvertTo-JsonStringSafe $zhTabName) + '","type":"NormalStash","selected":true,"colour":{"r":255,"g":128,"b":128}}],"items":[],"echoTabIndex":"' + (ConvertTo-JsonStringSafe $tabIndex) + '","routeCount":' + $routeCount + '}'
                Send-Response -Stream $stream -Status 200 -Body $responseBody
            }
        } else {
            Send-Response -Stream $stream -Status 200 -Body ('{"ok":true,"path":"' + (ConvertTo-JsonStringSafe $path) + '"}')
        }
    } catch {
        # broken pipe after a client timeout must not kill the server
    } finally {
        if ($null -ne $client) {
            try { $client.Close() } catch { }
        }
    }
}
