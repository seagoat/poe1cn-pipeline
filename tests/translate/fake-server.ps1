# Offline fake HTTP server for translation sync tests (curl.exe <-> 127.0.0.1 only).
# Owner: translate-dev. ASCII only. Windows PowerShell 5.1.
# Started as a child process by run-tests.ps1:
#   powershell -NoProfile -ExecutionPolicy Bypass -File fake-server.ps1 -Port 0 -PortFile <f> -BodyDir <dir> -LogFile <f>
# Routes:
#   /ok/<name>.json          -> 200 body from BodyDir, Last-Modified set
#   /notmod/<name>.json      -> 200 first time (no If-Modified-Since), 304 when the
#                               request carries If-Modified-Since
#   /fail/<name>.json        -> 500
#   /slow/<name>.json        -> sleeps, then 200 (timeout tests)
# Request log lines: "<method> <path> ims=<header>"
param(
    [int]$Port = 0,
    [string]$PortFile = "",
    [string]$BodyDir = "",
    [string]$LogFile = ""
)
$ErrorActionPreference = "Stop"
if ([string]::IsNullOrEmpty($PortFile)) { Write-Output "ERROR:PortFile required"; exit 2 }
$script:LastModified = "Tue, 01 Dec 2026 10:00:00 GMT"

function Write-LogLine([string]$Line) {
    if ([string]::IsNullOrEmpty($LogFile)) { return }
    try {
        $enc = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::AppendAllText($LogFile, $Line + [Environment]::NewLine, $enc)
    } catch { }
}

function Send-Response {
    param($Stream, [int]$Status, [string]$Body, [string]$ExtraHeaders = "")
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
        $stream.ReadTimeout = 30000
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII, $false, 4096, $true)
        $requestLine = $reader.ReadLine()
        if ($null -eq $requestLine) { continue }
        $headers = @{}
        while ($true) {
            $line = $reader.ReadLine()
            if ($null -eq $line -or $line -eq "") { break }
            $colon = $line.IndexOf(":")
            if ($colon -gt 0) {
                $headers[$line.Substring(0, $colon).Trim().ToLowerInvariant()] = $line.Substring($colon + 1).Trim()
            }
        }
        $method = "GET"
        $path = "/"
        if ($requestLine -match '^(\S+)\s+(\S+)') { $method = $Matches[1]; $path = $Matches[2] }
        if ($path.Contains("?")) { $path = $path.Substring(0, $path.IndexOf("?")) }
        $ims = ""
        if ($headers.ContainsKey("if-modified-since")) { $ims = [string]$headers["if-modified-since"] }
        Write-LogLine ($method + " " + $path + " ims=" + $ims)
        $parts = $path.TrimStart("/").Split("/")
        $mode = "ok"
        $fileName = ""
        if ($parts.Length -ge 2) { $mode = $parts[0]; $fileName = $parts[1] }
        $body = ""
        if ($fileName.Length -gt 0 -and -not [string]::IsNullOrEmpty($BodyDir)) {
            $bodyPath = [IO.Path]::Combine($BodyDir, $fileName)
            if ([IO.File]::Exists($bodyPath)) {
                $body = [IO.File]::ReadAllText($bodyPath, [Text.Encoding]::UTF8)
            }
        }
        if ($mode -eq "fail") {
            Send-Response -Stream $stream -Status 500 -Body '{"error":"server error"}'
        } elseif ($mode -eq "slow") {
            Start-Sleep -Milliseconds 2500
            Send-Response -Stream $stream -Status 200 -Body $body
        } elseif ($mode -eq "notmod") {
            if ($ims.Length -gt 0) {
                Send-Response -Stream $stream -Status 304 -Body "" -ExtraHeaders ("Last-Modified: " + $script:LastModified + "`r`n")
            } else {
                Send-Response -Stream $stream -Status 200 -Body $body -ExtraHeaders ("Last-Modified: " + $script:LastModified + "`r`n")
            }
        } else {
            Send-Response -Stream $stream -Status 200 -Body $body -ExtraHeaders ("Last-Modified: " + $script:LastModified + "`r`n")
        }
    } catch {
        # broken pipe after a client timeout must not kill the server
    } finally {
        if ($null -ne $client) { try { $client.Close() } catch { } }
    }
}
