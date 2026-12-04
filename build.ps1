# Builds dashboard.html from feeds.json. No installs needed (Windows PowerShell 5.1+).
# Usage:  powershell -ExecutionPolicy Bypass -File build.ps1 [-Open]
param([switch]$Open, [string]$OutFile = 'dashboard.html')

$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root      = $PSScriptRoot
$config    = Get-Content (Join-Path $root 'feeds.json') -Raw | ConvertFrom-Json
$cachePath = Join-Path $root 'channel-cache.json'
$cache     = @{}
if (Test-Path $cachePath) {
    (Get-Content $cachePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value }
}
$ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) PersonalFeedDashboard/1.0'

function Get-Url($url) {
    (Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $ua -TimeoutSec 20 -Headers @{ 'Accept-Language' = 'en-US' }).Content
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

$cutoff = (Get-Date).AddDays(-[double]$config.maxAgeDays)
$items  = New-Object System.Collections.Generic.List[object]
$errors = New-Object System.Collections.Generic.List[string]

foreach ($src in $config.sources) {
    Write-Host "Fetching $($src.name)..."
    try {
        if ($src.type -eq 'youtube') {
            $id  = Resolve-ChannelId $src
            $url = "https://www.youtube.com/feeds/videos.xml?channel_id=$id"
        } else { $url = $src.url }

        $xml = New-Object System.Xml.XmlDocument
        $xml.LoadXml((Get-Url $url))
        $nodes = $xml.SelectNodes("//*[local-name()='entry' or local-name()='item']")
        $count = 0
        foreach ($n in $nodes) {
            if ($count -ge [int]$config.maxPerSource) { break }
            $dateStr = $n.SelectSingleNode("*[local-name()='published' or local-name()='pubDate' or local-name()='updated' or local-name()='date']").InnerText
            try { $date = [DateTimeOffset]::Parse($dateStr).UtcDateTime } catch { $date = (Get-Date).ToUniversalTime() }
            if ($date -lt $cutoff.ToUniversalTime()) { continue }
            $title = Strip-Html $n.SelectSingleNode("*[local-name()='title']").InnerText

            if ($src.type -eq 'youtube') {
                $vid = $n.SelectSingleNode("*[local-name()='videoId']").InnerText
                $items.Add([pscustomobject]@{
                    kind = 'video'; source = $src.name; group = $src.group; title = $title
                    link = "https://www.youtube.com/watch?v=$vid"; id = $vid
                    thumb = "https://i.ytimg.com/vi/$vid/mqdefault.jpg"
                    date = $date.ToString('o'); summary = ''
                })
            } else {
                $link = ''
                $l = $n.SelectSingleNode("*[local-name()='link']")
                if ($l) { $link = if ($l.GetAttribute('href')) { $l.GetAttribute('href') } else { $l.InnerText } }
                $desc = $n.SelectSingleNode("*[local-name()='description' or local-name()='summary']")
                $sum  = if ($desc) { Strip-Html $desc.InnerText } else { '' }
                if ($sum.Length -gt 280) { $sum = $sum.Substring(0, 280).TrimEnd() + '...' }
                $items.Add([pscustomobject]@{
                    kind = 'article'; source = $src.name; group = $src.group; title = $title
                    link = $link; id = $link; thumb = ''
                    date = $date.ToString('o'); summary = $sum
                })
            }
            $count++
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
$stamp  = (Get-Date).ToString('dddd, MMMM d, h:mm tt')

$template = Get-Content (Join-Path $root 'template.html') -Raw
$cfgJson = ((Get-Content (Join-Path $root 'feeds.json') -Raw) | ConvertFrom-Json | ConvertTo-Json -Depth 6 -Compress).Replace('</', '<\/')
$out = $template.Replace('/*__CONFIG__*/{}', $cfgJson).Replace('/*__ITEMS__*/[]', $json).Replace('/*__ERRORS__*/[]', $errJson).Replace('__UPDATED__', $stamp)
$outPath = if ([IO.Path]::IsPathRooted($OutFile)) { $OutFile } else { Join-Path $root $OutFile }
New-Item -ItemType Directory -Force (Split-Path $outPath) | Out-Null
Set-Content $outPath $out -Encoding UTF8
Write-Host "Done: $($items.Count) items -> $outPath"
if ($Open) { Start-Process $outPath }
