param(
    [string]$ManifestUrl = "https://jla1190.github.io/manafall-website/patch-manifest.json",
    [string]$InstallDir = "",
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Net.Http

if ([string]::IsNullOrWhiteSpace($InstallDir)) {
    $InstallDir = Join-Path ([Environment]::GetFolderPath("Desktop")) "Manafall"
}

function Say([string]$m) { Write-Host $m }
function GB([double]$bytes) { return [math]::Round($bytes / 1GB, 1) }
function MB([double]$bytes) { return [math]::Round($bytes / 1MB) }

Say "Manafall downloader"
Say "This downloads the current full game, joins the parts, and unpacks it."

# 1. Read the current release list.
if (Test-Path -LiteralPath $ManifestUrl) {
    $manifest = Get-Content -LiteralPath $ManifestUrl -Raw | ConvertFrom-Json
} else {
    $manifest = Invoke-RestMethod -UseBasicParsing -Uri ($ManifestUrl + "?t=" + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
}
if ([string]::IsNullOrWhiteSpace([string]$manifest.version) -or [string]::IsNullOrWhiteSpace([string]$manifest.url)) {
    throw "The download list has no game file."
}
$version = ([string]$manifest.version).Trim()
$sha = ([string]$manifest.sha256).Trim().ToLowerInvariant()
$urls = @($manifest.url, $manifest.url2, $manifest.url3) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
Say ("Current game version: " + $version)
Say ("File parts: " + $urls.Count)

$work = Join-Path $env:TEMP ("ManafallDownload-" + $version)
New-Item -ItemType Directory -Force -Path $work | Out-Null

$handler = New-Object System.Net.Http.HttpClientHandler
$handler.AllowAutoRedirect = $true
$client = New-Object System.Net.Http.HttpClient($handler)
$client.Timeout = [TimeSpan]::FromHours(6)

# 2. Look up the size of each part and check free disk space.
$plan = @()
$totalBytes = [int64]0
for ($i = 0; $i -lt $urls.Count; $i++) {
    $url = [string]$urls[$i]
    $head = $client.GetAsync($url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    if (-not $head.IsSuccessStatusCode) {
        throw ("Cannot reach part " + ($i + 1) + " (" + [int]$head.StatusCode + " " + $head.ReasonPhrase + ").")
    }
    $len = $head.Content.Headers.ContentLength
    $head.Dispose()
    if (-not $len -or $len -le 0) { $len = [int64]0 }
    $totalBytes += $len
    $plan += [PSCustomObject]@{ Url = $url; Len = $len; Path = (Join-Path $work ("part." + ($i + 1).ToString("000"))) }
}
$needWork = [int64]($totalBytes * 2.15)
$needInstall = [int64]($totalBytes * 1.7)
$workFree = (Get-PSDrive -Name ([System.IO.Path]::GetPathRoot($work).TrimEnd("\").TrimEnd(":"))).Free
if ($totalBytes -gt 0 -and $workFree -lt $needWork) {
    throw ("Not enough free space on " + [System.IO.Path]::GetPathRoot($work) + ". Free about " + (GB $needWork) + " GB and run this file again.")
}
$installRoot = [System.IO.Path]::GetPathRoot($InstallDir)
$installFree = (Get-PSDrive -Name ($installRoot.TrimEnd("\").TrimEnd(":"))).Free
if ($totalBytes -gt 0 -and $installFree -lt $needInstall) {
    throw ("Not enough free space on " + $installRoot + " for the game folder " + $InstallDir + ". Free about " + (GB $needInstall) + " GB and run this file again.")
}

# 3. Download each part. A finished part is kept so a stopped run can continue.
function Get-Part($part, [int]$index, [int]$count) {
    $resp = $client.GetAsync($part.Url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    if (-not $resp.IsSuccessStatusCode) {
        throw ("Download of part " + $index + " failed (" + [int]$resp.StatusCode + " " + $resp.ReasonPhrase + ").")
    }
    $total = $resp.Content.Headers.ContentLength
    if ($total -and (Test-Path -LiteralPath $part.Path)) {
        if ((Get-Item -LiteralPath $part.Path).Length -eq $total) {
            $resp.Dispose()
            Say ("Part " + $index + " of " + $count + " is already here.")
            return
        }
    }
    Say ("Downloading part " + $index + " of " + $count + " (" + (GB $total) + " GB)...")
    $tmp = $part.Path + ".part"
    $in = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $out = [System.IO.File]::Create($tmp)
    $buf = New-Object byte[] (4MB)
    $done = [int64]0
    $last = [DateTime]::UtcNow
    try {
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n)
            $done += $n
            if (([DateTime]::UtcNow - $last).TotalSeconds -ge 3) {
                $last = [DateTime]::UtcNow
                if ($total) {
                    Say ("  " + (MB $done) + " MB / " + (MB $total) + " MB (" + [math]::Round(100.0 * $done / $total) + "%)")
                } else {
                    Say ("  " + (MB $done) + " MB")
                }
            }
        }
    } finally {
        $out.Close()
        $in.Close()
        $resp.Dispose()
    }
    if ($total -and $done -ne $total) {
        throw ("Part " + $index + " stopped early (" + $done + " of " + $total + " bytes). Run this file again to continue.")
    }
    Move-Item -LiteralPath $tmp -Destination $part.Path -Force
    Say ("Part " + $index + " of " + $count + " done.")
}

for ($i = 0; $i -lt $plan.Count; $i++) {
    Get-Part $plan[$i] ($i + 1) $plan.Count
}

# 4. Join the parts into one zip.
$zip = Join-Path $work ("manafall-" + $version + "-win64.zip")
Say "Joining parts..."
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
$out = [System.IO.File]::Create($zip)
$buf = New-Object byte[] (4MB)
try {
    foreach ($part in $plan) {
        $in = [System.IO.File]::OpenRead($part.Path)
        try {
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $out.Write($buf, 0, $n) }
        } finally { $in.Close() }
    }
} finally { $out.Close() }

if ($sha) {
    Say "Checking the file..."
    $got = (Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash.ToLowerInvariant()
    if ($got -ne $sha) {
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        throw "The download is damaged (hash mismatch). Run this file again to download a clean copy."
    }
}
foreach ($part in $plan) { Remove-Item -LiteralPath $part.Path -Force -ErrorAction SilentlyContinue }

# 5. Unpack the game.
Say ("Unpacking to " + $InstallDir + " ...")
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Expand-Archive -LiteralPath $zip -DestinationPath $InstallDir -Force
Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue

$exe = Join-Path $InstallDir "Manafall.exe"
if (-not (Test-Path -LiteralPath $exe)) {
    throw ("Unpack finished, but Manafall.exe is not in " + $InstallDir + ".")
}
Say ("Manafall " + $version + " is ready in " + $InstallDir)
if (-not $NoLaunch) {
    Say "Starting Manafall..."
    Start-Process -FilePath $exe -WorkingDirectory $InstallDir
}
Say "Done. You can close this window."
