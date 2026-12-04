# Builds dashboard.html from feeds.json. No installs needed (Windows PowerShell 5.1+).
# Usage:  powershell -ExecutionPolicy Bypass -File build.ps1 [-Open] [-OutFile path] [-ConfigFile path]
param([switch]$Open, [string]$OutFile = 'dashboard.html', [string]$ConfigFile = 'feeds.json')

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root       = $PSScriptRoot
$configPath = if ([IO.Path]::IsPathRooted($ConfigFile)) { $ConfigFile } else { Join-Path $root $ConfigFile }
$configRaw  = Get-Content $configPath -Raw -Encoding UTF8
$config     = $configRaw | ConvertFrom-Json
$maxPer     = if ($null -ne $config.maxPerSource) { [int]$config.maxPerSource } else { 8 }
$maxAge     = if ($null -ne $config.maxAgeDays)   { [double]$config.maxAgeDays } else { 30 }
# Every source always keeps its newest N items, however old, so slow channels never disappear.
$minPer     = if ($null -ne $config.minPerSource) { [int]$config.minPerSource } else { 2 }

$cachePath = Join-Path $root 'channel-cache.json'
$cache     = @{}
if (Test-Path $cachePath) {
    (Get-Content $cachePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value }
}
$ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) PersonalFeedDashboard/1.0'

function Get-Response($url, $depth = 0) {
    try {
        Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $ua -TimeoutSec 20 -Headers @{ 'Accept-Language' = 'en-US' }
    } catch {
        # Windows PowerShell 5.1 does not follow HTTP 308 redirects by itself.
        $r = $_.Exception.Response
        if ($r -and [int]$r.StatusCode -eq 308 -and $depth -lt 5 -and $r.Headers['Location']) {
            return Get-Response ([Uri]::new([Uri]$url, $r.Headers['Location']).AbsoluteUri) ($depth + 1)
        }
        throw
    }
}
function Get-Url($url) { (Get-Response $url).Content }

# Feeds are parsed from raw bytes so the XML's own encoding is honoured (matters for Korean, Japanese, etc.).
function Get-FeedXml($url) {
    $bytes = (Get-Response $url).RawContentStream.ToArray()
    $ms  = New-Object System.IO.MemoryStream(, $bytes)
    $xml = New-Object System.Xml.XmlDocument
    $xml.Load($ms)
    $xml
}

function Resolve-ChannelId($src) {
    if ($src.channelId) { return $src.channelId }
    $key = if ($src.handle) { $src.handle } else { $src.url }
    if ($cache.ContainsKey($key)) { return $cache[$key] }
    $page = if ($src.handle) { "https://www.youtube.com/$($src.handle)" } else { $src.url }
    $html = Get-Url $page
    $m = [regex]::Match($html, '"(?:externalId|channelId)":"(UC[\w-]{22})"')
    if (-not $m.Success) { $m = [regex]::Match($html, 'channel_id=(UC[\w-]{22})') }
    if (-not $m.Success) { throw "Could not find channel id for $key" }
    $cache[$key] = $m.Groups[1].Value
    return $m.Groups[1].Value
}

function Strip-Html($s) {
    if (-not $s) { return '' }
    $t = [regex]::Replace($s, '<[^>]+>', ' ')
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    ([regex]::Replace($t, '\s+', ' ')).Trim()
}

$cutoff = (Get-Date).AddDays(-$maxAge).ToUniversalTime()
$items  = New-Object System.Collections.Generic.List[object]
$errors = New-Object System.Collections.Generic.List[string]

foreach ($src in $config.sources) {
    Write-Host "Fetching $($src.name)..."
    try {
        if ($src.type -eq 'youtube') {
            $id  = Resolve-ChannelId $src
            $url = "https://www.youtube.com/feeds/videos.xml?channel_id=$id"
        } else { $url = $src.url }

        $xml   = Get-FeedXml $url
        $nodes = $xml.SelectNodes("//*[local-name()='entry' or local-name()='item']")
        $cands = New-Object System.Collections.Generic.List[object]
        foreach ($n in $nodes) {
            $dn = $n.SelectSingleNode("*[local-name()='published' or local-name()='pubDate' or local-name()='updated' or local-name()='date']")
            $dateStr = if ($dn) { $dn.InnerText } else { '' }
            try { $date = [DateTimeOffset]::Parse($dateStr).UtcDateTime } catch { $date = (Get-Date).ToUniversalTime() }
            $title = Strip-Html $n.SelectSingleNode("*[local-name()='title']").InnerText

            if ($src.type -eq 'youtube') {
                $vid = $n.SelectSingleNode("*[local-name()='videoId']").InnerText
                $obj = [pscustomobject]@{
                    kind = 'video'; source = $src.name; group = $src.group; title = $title
                    link = "https://www.youtube.com/watch?v=$vid"; id = $vid
                    thumb = "https://i.ytimg.com/vi/$vid/mqdefault.jpg"
                    date = $date.ToString('o'); summary = ''
                }
            } else {
                $link = ''
                $l = $n.SelectSingleNode("*[local-name()='link']")
                if ($l) { $link = if ($l.GetAttribute('href')) { $l.GetAttribute('href') } else { $l.InnerText } }
                $desc = $n.SelectSingleNode("*[local-name()='description' or local-name()='summary']")
                $sum  = if ($desc) { Strip-Html $desc.InnerText } else { '' }
                if ($sum.Length -gt 280) { $sum = $sum.Substring(0, 280).TrimEnd() + '...' }
                $obj = [pscustomobject]@{
                    kind = 'article'; source = $src.name; group = $src.group; title = $title
                    link = $link; id = $link; thumb = ''
                    date = $date.ToString('o'); summary = $sum
                }
            }
            $cands.Add($obj)
        }
        # Newest first; keep recent items, but always at least the newest $minPer, never more than $maxPer.
        $rank = 0
        foreach ($c in ($cands | Sort-Object { [DateTime]$_.date } -Descending)) {
            if ($rank -ge $maxPer) { break }
            if ($rank -lt $minPer -or [DateTime]$c.date -ge $cutoff) { $items.Add($c) }
            $rank++
        }
    } catch {
        $errors.Add("$($src.name): $($_.Exception.Message)")
        Write-Warning "  failed: $($_.Exception.Message)"
    }
}

$cache | ConvertTo-Json | Set-Content $cachePath -Encoding UTF8

$sorted = $items | Sort-Object { [DateTime]$_.date } -Descending
$json   = (@($sorted) | ConvertTo-Json -Depth 4 -Compress)
if (-not $json -or $json -eq 'null') { $json = '[]' }
if ($json[0] -ne '[') { $json = "[$json]" }
$json   = $json.Replace('</', '<\/')
$errJson = (@($errors) | ConvertTo-Json -Compress)
if ($errors.Count -eq 0) { $errJson = '[]' } elseif ($errJson[0] -ne '[') { $errJson = "[$errJson]" }
$errJson = $errJson.Replace('</', '<\/')
$cfgJson = ($configRaw | ConvertFrom-Json | ConvertTo-Json -Depth 6 -Compress).Replace('</', '<\/')
$stamp  = (Get-Date).ToString('dddd, MMMM d, h:mm tt')

$template = Get-Content (Join-Path $root 'template.html') -Raw -Encoding UTF8
$out = $template.Replace('/*__CONFIG__*/{}', $cfgJson).Replace('/*__ITEMS__*/[]', $json).Replace('/*__ERRORS__*/[]', $errJson).Replace('__UPDATED__', $stamp)
$outPath = if ([IO.Path]::IsPathRooted($OutFile)) { $OutFile } else { Join-Path $root $OutFile }
New-Item -ItemType Directory -Force (Split-Path $outPath) | Out-Null
[IO.File]::WriteAllText($outPath, $out, (New-Object System.Text.UTF8Encoding($true)))
Write-Host "Done: $($items.Count) items -> $outPath"
if ($Open) { Start-Process $outPath }
