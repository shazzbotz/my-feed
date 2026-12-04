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
$staleDays  = if ($null -ne $config.staleDays)    { [double]$config.staleDays } else { 120 }
$globalShorts = [bool]$config.hideShorts
$globalBlock  = @($config.block | Where-Object { $_ })
$wantDur    = if ($null -ne $config.durations) { [bool]$config.durations } else { $true }

# --- caches --------------------------------------------------------------------------------
$cachePath = Join-Path $root 'channel-cache.json'
$cache     = @{}
if (Test-Path $cachePath) {
    (Get-Content $cachePath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value }
}
$durPath = Join-Path $root 'duration-cache.json'
$durs    = @{}
if (Test-Path $durPath) {
    try { (Get-Content $durPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $durs[$_.Name] = $_.Value } } catch {}
}
$ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) PersonalFeedDashboard/1.0'

# --- http helpers --------------------------------------------------------------------------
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

# Fetches a YouTube page for scraping. From some networks (notably cloud servers such as GitHub's) YouTube answers
# "Sign in to confirm you're not a bot". We never try to get around that: after two such answers in a row we stop
# asking for the rest of the run, and the page measures video lengths in the reader's own browser instead.
$script:botWall = 0
function Get-WatchHtml($url) {
    if ($script:botWall -ge 2) { return $null }
    try { $html = Get-Url $url } catch { $script:botWall++; return $null }
    if ($html -match '"status":"LOGIN_REQUIRED"') {
        $script:botWall++
        if ($script:botWall -eq 2) { Write-Host '  note: YouTube is asking this network to sign in, so video lengths will be measured in the browser instead.' }
        return $null
    }
    $script:botWall = 0
    return $html
}

# Video length in seconds (YouTube feeds do not include it). Cached; $null when it cannot be read.
function Get-Duration($vid) {
    if ($durs.ContainsKey($vid)) { return [int]$durs[$vid] }
    if (-not $wantDur) { return $null }
    $html = Get-WatchHtml "https://www.youtube.com/watch?v=$vid"
    if ($html) {
        $m = [regex]::Match($html, '"lengthSeconds":"(\d+)"')
        if ($m.Success) { $durs[$vid] = [int]$m.Groups[1].Value; return $durs[$vid] }
    }
    return $null
}

# Exact Short detection: the page served at /shorts/<id> names its canonical address, which is
# /shorts/<id> for a real Short and /watch?v=<id> for a normal video (tested; lengths alone are unreliable).
# Returns $true / $false, or $null when YouTube's answer is unclear (for example a consent page).
function Get-IsShort($vid) {
    $k = "s:$vid"
    if ($durs.ContainsKey($k)) { return [bool][int]$durs[$k] }
    $html = Get-WatchHtml "https://www.youtube.com/shorts/$vid"
    if ($html) {
        $m = [regex]::Match($html, '<link rel="canonical" href="([^"]+)"')
        if ($m.Success -and $m.Groups[1].Value -match '/shorts/') { $durs[$k] = 1; return $true }
        if ($m.Success -and $m.Groups[1].Value -match '/watch')   { $durs[$k] = 0; return $false }
    }
    return $null
}

function Strip-Html($s) {
    if (-not $s) { return '' }
    $t = [regex]::Replace($s, '<[^>]+>', ' ')
    $t = [System.Net.WebUtility]::HtmlDecode($t)
    ([regex]::Replace($t, '\s+', ' ')).Trim()
}

# Rule patterns: plain text matches case-insensitively anywhere; wrap in /slashes/ for a regular expression.
function Test-Pattern($text, $pattern) {
    if (-not $pattern) { return $false }
    if ($pattern.Length -gt 2 -and $pattern.StartsWith('/') -and $pattern.EndsWith('/')) {
        try { return [regex]::IsMatch($text, $pattern.Substring(1, $pattern.Length - 2), 'IgnoreCase') } catch { }
    }
    return $text.IndexOf($pattern, [StringComparison]::OrdinalIgnoreCase) -ge 0
}
function Test-AnyPattern($text, $patterns) {
    foreach ($p in $patterns) { if (Test-Pattern $text $p) { return $true } }
    return $false
}

$cutoff = (Get-Date).AddDays(-$maxAge).ToUniversalTime()
$items  = New-Object System.Collections.Generic.List[object]
$errors = New-Object System.Collections.Generic.List[string]
$health = New-Object System.Collections.Generic.List[object]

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
                    date = $date.ToString('o'); summary = ''; duration = $null; shortsRule = $false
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
                    date = $date.ToString('o'); summary = $sum; duration = $null
                }
            }
            $cands.Add($obj)
        }

        $block = @($globalBlock) + @($src.block | Where-Object { $_ })
        $keep  = @($src.keep | Where-Object { $_ })
        $shorts = if ($null -ne $src.hideShorts) { [bool]$src.hideShorts } else { $globalShorts }

        # Newest first. Rules run first; then keep recent items, but always at least the newest $minPer, never more than $maxPer.
        $sortedCands = @($cands | Sort-Object { [DateTime]$_.date } -Descending)
        $rank = 0; $ruled = 0
        foreach ($c in $sortedCands) {
            if ($rank -ge $maxPer) { break }
            $text = "$($c.title) $($c.summary)"
            if ($block.Count -gt 0 -and (Test-AnyPattern $text $block)) { $ruled++; continue }
            if ($keep.Count -gt 0 -and -not (Test-AnyPattern $text $keep)) { $ruled++; continue }
            if ($rank -ge $minPer -and [DateTime]$c.date -lt $cutoff) { break }
            if ($c.kind -eq 'video') {
                $c.duration = Get-Duration $c.id
                if ($shorts) {
                    $isShort = ($c.title -match '#shorts?\b'); $unknown = $false
                    if (-not $isShort) {
                        $v = Get-IsShort $c.id
                        if ($null -ne $v) { $isShort = $v }
                        elseif ($null -ne $c.duration) { $isShort = ($c.duration -le 60) }
                        else { $unknown = $true }
                    }
                    if ($isShort) { $ruled++; continue }
                    # Could not tell here: the page applies the rule once it has measured the length (a minute or less).
                    if ($unknown) { $c.shortsRule = $true }
                }
            }
            $items.Add($c)
            $rank++
        }

        # Source health: surfaces feeds that have gone quiet or are silently producing nothing.
        if ($sortedCands.Count -eq 0) {
            $health.Add([pscustomobject]@{ name = $src.name; status = 'empty'; detail = 'The feed returned no entries. The address may be wrong or the source gone.' })
        } else {
            $newest = [DateTime]$sortedCands[0].date
            $age = [int]((Get-Date).ToUniversalTime() - $newest).TotalDays
            if ($age -ge $staleDays) {
                $health.Add([pscustomobject]@{ name = $src.name; status = 'stale'; detail = "No new posts in $age days. It may have stopped publishing." })
            } elseif ($rank -eq 0 -and $ruled -gt 0) {
                $health.Add([pscustomobject]@{ name = $src.name; status = 'filtered'; detail = 'Every recent item was removed by your rules.' })
            }
        }
    } catch {
        $errors.Add("$($src.name): $($_.Exception.Message)")
        Write-Warning "  failed: $($_.Exception.Message)"
    }
}

$cache | ConvertTo-Json | Set-Content $cachePath -Encoding UTF8
if ($durs.Count -gt 0) { $durs | ConvertTo-Json | Set-Content $durPath -Encoding UTF8 }

function ConvertTo-JsonArray([object[]]$list) {
    if ($null -eq $list -or $list.Length -eq 0) { return '[]' }
    $j = ($list | ConvertTo-Json -Depth 4 -Compress)
    if ($j[0] -ne '[') { $j = "[$j]" }
    $j.Replace('</', '<\/')
}

$sorted   = @($items | Sort-Object { [DateTime]$_.date } -Descending)
$json     = ConvertTo-JsonArray $sorted
$errJson  = ConvertTo-JsonArray $errors.ToArray()
$hlthJson = ConvertTo-JsonArray $health.ToArray()
$chanJson = ($cache | ConvertTo-Json -Compress)
if (-not $chanJson -or $chanJson -eq 'null') { $chanJson = '{}' }
$chanJson = $chanJson.Replace('</', '<\/')
$cfgJson  = ($configRaw | ConvertFrom-Json | ConvertTo-Json -Depth 6 -Compress).Replace('</', '<\/')
$stamp    = (Get-Date).ToString('dddd, MMMM d, h:mm tt')

$template = Get-Content (Join-Path $root 'template.html') -Raw -Encoding UTF8
$out = $template.Replace('/*__CONFIG__*/{}', $cfgJson).Replace('/*__ITEMS__*/[]', $json).Replace('/*__ERRORS__*/[]', $errJson).Replace('/*__HEALTH__*/[]', $hlthJson).Replace('/*__CHANNELS__*/{}', $chanJson).Replace('__UPDATED__', $stamp)
$outPath = if ([IO.Path]::IsPathRooted($OutFile)) { $OutFile } else { Join-Path $root $OutFile }
New-Item -ItemType Directory -Force (Split-Path $outPath) | Out-Null
[IO.File]::WriteAllText($outPath, $out, (New-Object System.Text.UTF8Encoding($true)))
Write-Host "Done: $($items.Count) items -> $outPath"
if ($Open) { Start-Process $outPath }
