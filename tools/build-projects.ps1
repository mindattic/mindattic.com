<#
.SYNOPSIS
    Generates the projects showcase: projects/index.htm and projects/{slug}/index.htm.
.DESCRIPTION
    Reads projects/projects.json (title, tagline, description, kind, github per repo), the showcase
    root (per-repo folders holding tour mp4s, their .json sidecars and gallery\*.jpg) and the YouTube
    ledger (youtube.json at the showcase root, optional). A repo folder with tour videos but no gallery
    gets 8 shots pulled from each video with ffmpeg. Shots are copied into projects/{slug}/shots/
    (full size, at most -FullWidth wide) and projects/{slug}/shots/thumbs/ (-ThumbWidth wide), and are
    only rewritten when their source is newer. Pages are only rewritten when their HTML changes.
    Styling (fonts, button, theme tokens, Components CDN tag) is lifted from mindattic.com/index.htm
    so the showcase always matches the home page. Contract: MAT-T721 SHOWCASE-CONTRACT.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-projects.ps1
#>
param(
    [string]$ShowcaseRoot = 'R:\MindAttic\Capture',
    [string]$Ledger       = '',
    [int]$ShotsPerVideo   = 8,
    [int]$FullWidth       = 1920,
    [int]$ThumbWidth      = 480
)

$ErrorActionPreference = 'Stop'
$site        = Resolve-Path (Join-Path $PSScriptRoot '..')
$projectsDir = Join-Path $site 'projects'
if (-not $Ledger) { $Ledger = Join-Path $ShowcaseRoot 'youtube.json' }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$inv  = [System.Globalization.CultureInfo]::InvariantCulture

function Enc([string]$s) { [System.Net.WebUtility]::HtmlEncode($s) }
function Get-Slug([string]$repo) { ($repo.ToLowerInvariant() -replace '[._ ]', '-') }
function Read-Json([string]$path) { [IO.File]::ReadAllText($path, $utf8) | ConvertFrom-Json }

function Write-IfChanged([string]$path, [string]$text) {
    if ((Test-Path $path) -and ([IO.File]::ReadAllText($path, $utf8) -eq $text)) { return $false }
    [IO.File]::WriteAllText($path, $text, $utf8)
    return $true
}

function Test-Stale([string]$src, [string]$dst) {
    -not (Test-Path $dst) -or ((Get-Item $src).LastWriteTimeUtc -gt (Get-Item $dst).LastWriteTimeUtc)
}

function Invoke-Ffmpeg([string[]]$ffArgs) {
    $p = Start-Process -FilePath 'ffmpeg' -ArgumentList $ffArgs -NoNewWindow -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "ffmpeg failed ($($p.ExitCode)): $($ffArgs -join ' ')" }
}

function Get-Duration([string]$mp4) {
    $out = & ffprobe -v error -show_entries format=duration -of csv=p=0 "$mp4" 2>$null | Select-Object -First 1
    $d = 0.0
    if (-not $out -or -not [double]::TryParse($out.Trim(), [Globalization.NumberStyles]::Float, $inv, [ref]$d)) { return $null }
    $d
}

# -- Home page styling: Components tag, fonts, button and theme tokens ---------------------------

$homeHtml = [IO.File]::ReadAllText((Join-Path $site 'index.htm'), $utf8)
$cdnTag = [regex]::Match($homeHtml, 'MindAttic\.Components@([^/"'']+)/').Groups[1].Value
if (-not $cdnTag) { throw 'index.htm names no MindAttic.Components tag.' }
$cdn = "https://cdn.jsdelivr.net/gh/mindattic/MindAttic.Components@$cdnTag/web"
function Get-Block([string]$name) {
    $m = [regex]::Match($homeHtml, "(?s)<!-- BEGIN MINDATTIC\.COMPONENTS:$name -->.*?<!-- END MINDATTIC\.COMPONENTS:$name -->")
    if (-not $m.Success) { throw "index.htm has no MINDATTIC.COMPONENTS:$name block." }
    $m.Value
}
$fontsBlock  = Get-Block 'FONTS'
$buttonBlock = Get-Block 'BUTTON'
$rootTokens  = [regex]::Match($homeHtml, '(?s):root \{\s*--bg:.*?\n\}').Value
if (-not $rootTokens) { throw 'index.htm has no :root theme tokens.' }

# -- Data ----------------------------------------------------------------------------------------

$projects = Read-Json (Join-Path $projectsDir 'projects.json')
$ledgerVideos = @()
if (Test-Path $Ledger) { $ledgerVideos = @((Read-Json $Ledger).videos | Where-Object { $_ }) }
$hasFfmpeg = [bool](Get-Command ffmpeg -ErrorAction SilentlyContinue)

function Find-YouTube($repoDir, $mp4, $sidecar) {
    if ($sidecar -and $sidecar.youtube -and $sidecar.youtube.videoId) { return $sidecar.youtube.videoId }
    if (-not $ledgerVideos.Count) { return $null }
    $sha = if ($sidecar -and $sidecar.sha256) { $sidecar.sha256 } else { (Get-FileHash $mp4.FullName -Algorithm SHA256).Hash }
    $hit = $ledgerVideos | Where-Object { $_.sha256 -and $_.sha256 -ieq $sha } | Select-Object -First 1
    if (-not $hit) {
        $rel = ((Split-Path $repoDir -Leaf) + '/' + $mp4.Name).ToLowerInvariant()
        $hit = $ledgerVideos | Where-Object { $_.file -and (($_.file -replace '\\', '/').ToLowerInvariant() -eq $rel) } | Select-Object -First 1
    }
    if ($hit -and $hit.videoId) { return $hit.videoId }
    $null
}

function Get-Showcase([string]$repo, [string]$slug) {
    $result = @{ Videos = @(); Shots = @() }
    $dir = Join-Path $ShowcaseRoot $repo
    if (-not (Test-Path $dir)) { return $result }
    $galleryDir = Join-Path $dir 'gallery'
    $mp4s = @(Get-ChildItem $dir -Filter *.mp4 -File | Where-Object { $_.Name -notlike '*.partial.mp4' } | Sort-Object @{ Expression = { $_.Name -notmatch '-tour-\d+\.mp4$' } }, Name)
    $sidecarShots = @()
    foreach ($mp4 in $mp4s) {
        $sidecarPath = [IO.Path]::ChangeExtension($mp4.FullName, '.json')
        $sidecar = if (Test-Path $sidecarPath) { Read-Json $sidecarPath } else { $null }
        $title = if ($sidecar -and $sidecar.title) { $sidecar.title } else { $mp4.BaseName }
        $result.Videos += @{ Title = $title; VideoId = (Find-YouTube $dir $mp4 $sidecar) }
        if ($sidecar -and $sidecar.gallery) {
            $sidecarShots += @($sidecar.gallery | ForEach-Object { Join-Path $dir $_ } | Where-Object { Test-Path $_ })
        }
    }
    $shots = @(if (Test-Path $galleryDir) { Get-ChildItem $galleryDir -Filter *.jpg -File | Sort-Object Name | ForEach-Object FullName })
    if (-not $shots.Count -and $sidecarShots.Count) { $shots = $sidecarShots }
    if (-not $shots.Count -and $mp4s.Count -and $hasFfmpeg) {
        $n = 0
        foreach ($mp4 in $mp4s) {
            $d = Get-Duration $mp4.FullName
            if (-not $d) { Write-Warning "Skipping shots for unreadable video $($mp4.FullName)"; continue }
            New-Item -ItemType Directory -Force $galleryDir | Out-Null
            for ($i = 0; $i -lt $ShotsPerVideo; $i++) {
                $t = ($d * 0.05 + $d * 0.9 * ($i + 0.5) / $ShotsPerVideo).ToString('0.###', $inv)
                $out = Join-Path $galleryDir ('{0}-shot-{1:00}.jpg' -f $slug, $n++)
                Invoke-Ffmpeg @('-v', 'error', '-y', '-ss', $t, '-i', "`"$($mp4.FullName)`"", '-frames:v', '1', '-q:v', '3', "`"$out`"")
            }
        }
        $shots = @(if (Test-Path $galleryDir) { Get-ChildItem $galleryDir -Filter *.jpg -File | Sort-Object Name | ForEach-Object FullName })
    }
    $result.Shots = $shots
    $result
}

function Sync-Shots([string]$slug, [string[]]$sources) {
    $shotsDir = Join-Path $projectsDir "$slug\shots"
    $thumbDir = Join-Path $shotsDir 'thumbs'
    $names = @()
    if ($sources.Count) { New-Item -ItemType Directory -Force $thumbDir | Out-Null }
    foreach ($src in $sources) {
        $name = [IO.Path]::GetFileNameWithoutExtension($src).ToLowerInvariant() + '.jpg'
        $names += $name
        foreach ($target in @(@{ Path = (Join-Path $shotsDir $name); W = $FullWidth }, @{ Path = (Join-Path $thumbDir $name); W = $ThumbWidth })) {
            if (-not (Test-Stale $src $target.Path)) { continue }
            if (-not $hasFfmpeg) { Copy-Item $src $target.Path -Force; continue }
            Invoke-Ffmpeg @('-v', 'error', '-y', '-i', "`"$src`"", '-vf', "scale='min($($target.W),iw)':-2", '-q:v', '3', "`"$($target.Path)`"")
        }
    }
    foreach ($d in @($shotsDir, $thumbDir)) {
        if (Test-Path $d) { Get-ChildItem $d -Filter *.jpg -File | Where-Object { $names -notcontains $_.Name } | Remove-Item -Force }
    }
    if (-not $names.Count -and (Test-Path $shotsDir)) { Remove-Item $shotsDir -Recurse -Force }
    $names
}

# -- Shared page chrome --------------------------------------------------------------------------

$kindLabels = @{ app = 'Apps'; game = 'Games'; tool = 'Tools'; mod = 'Mods'; library = 'Libraries'; site = 'Sites'; research = 'Research'; hardware = 'Hardware' }
function Get-KindLabel([string]$kind) {
    if ($kindLabels.ContainsKey($kind)) { return $kindLabels[$kind] }
    (Get-Culture).TextInfo.ToTitleCase($kind)
}
function Get-Initials([string]$title) {
    $words = @(($title -creplace '([a-z])([A-Z])', '$1 $2') -split '[\s.\-_]+' | Where-Object { $_ -match '^[A-Za-z0-9]' })
    if ($words.Count -ge 2) { return ($words[0].Substring(0, 1) + $words[1].Substring(0, 1)).ToUpperInvariant() }
    $title.Substring(0, [Math]::Min(2, $title.Length)).ToUpperInvariant()
}

$sharedCss = @"
$rootTokens

*, *::before, *::after { box-sizing: border-box; }
html, body { margin: 0; padding: 0; background: var(--bg); color: var(--text); font-size: 16px; -webkit-font-smoothing: antialiased; }
body { min-height: 100vh; display: flex; flex-direction: column; background:
  radial-gradient(ellipse at 50% -20%, rgba(61, 111, 163, 0.18), transparent 60%),
  repeating-linear-gradient(0deg, transparent 0 39px, rgba(42, 47, 58, 0.25) 39px 40px),
  repeating-linear-gradient(90deg, transparent 0 39px, rgba(42, 47, 58, 0.25) 39px 40px), var(--bg); }
a { color: var(--accent); text-decoration: none; }
a:hover { color: var(--accent2); }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
.wrap { width: min(72rem, 100% - 2.5rem); margin: 0 auto; }
.site-head { padding: 1.5rem 0 0; }
.home-link { display: inline-flex; align-items: center; gap: 0.6rem; color: var(--text); }
.home-link:hover { color: #fff; }
.home-link::before { content: ''; width: 2rem; height: 2rem; background: var(--logo) center / contain no-repeat; }
.home-link .site-name { font-size: 1.6rem; color: #fff; letter-spacing: 0.02em; }
main { flex: 1; padding: 2rem 0 4rem; }
h1 { font-weight: 600; font-size: clamp(1.9rem, 4vw, 2.8rem); margin: 0 0 0.4rem; letter-spacing: -0.01em; }
.lede { color: var(--text2); font-size: 1.1rem; margin: 0 0 2rem; max-width: 46rem; line-height: 1.5; }
.kind-badge { display: inline-block; font-size: 0.72rem; font-weight: 600; letter-spacing: 0.08em; text-transform: uppercase;
  color: var(--accent2); border: 1px solid var(--rule); border-radius: 999px; padding: 0.15rem 0.6rem; background: rgba(13, 17, 23, 0.7); }
.ph { position: relative; display: grid; place-items: center; overflow: hidden; background:
  radial-gradient(circle at 30% 20%, rgba(107, 163, 232, 0.22), transparent 55%),
  radial-gradient(circle at 80% 90%, rgba(229, 72, 77, 0.14), transparent 50%),
  repeating-linear-gradient(45deg, transparent 0 14px, rgba(61, 111, 163, 0.08) 14px 15px), var(--bg3); }
.ph-mark { font-family: 'Attic', serif; color: rgba(232, 234, 240, 0.85); letter-spacing: 0.04em; text-shadow: 0 0 1.2rem rgba(107, 163, 232, 0.45); }
.site-foot { text-align: center; padding: 1.25rem 1rem; font-size: 0.8125rem; color: var(--text2); border-top: 1px solid var(--border); }
@media (prefers-reduced-motion: reduce) { * { transition: none !important; } }
"@

function Get-Page([string]$title, [string]$description, [string]$canonical, [string]$css, [string]$body, [string]$script) {
@"
<!DOCTYPE html>
<!-- Generated by mindattic.com/tools/build-projects.ps1 from projects/projects.json. Do not edit by hand. -->
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(Enc $title)</title>
<meta name="description" content="$(Enc $description)">
<link rel="canonical" href="$canonical">
<meta property="og:title" content="$(Enc $title)">
<meta property="og:description" content="$(Enc $description)">
<meta property="og:url" content="$canonical">
<meta property="og:image" content="$cdn/assets/mindattic.com/logos/m-monogram.png">
<link rel="preconnect" href="https://cdn.jsdelivr.net" crossorigin>
<link rel="icon" href="$cdn/assets/mindattic.com/logos/favicon.ico" sizes="48x48">
<link rel="preload" as="font" type="font/woff2" crossorigin href="$cdn/components/OutfitFont/fonts/outfit-latin.woff2">
$fontsBlock
$buttonBlock
<style>
$sharedCss
$css
</style>
</head>
<body>
<header class="site-head"><div class="wrap"><a class="home-link" href="/"><span class="site-name">MindAttic</span></a></div></header>
<main><div class="wrap">
$body
</div></main>
<footer class="site-foot">&copy; $((Get-Date).Year) MindAttic LLC</footer>
$script
</body>
</html>
"@
}

# -- Per-project pages ---------------------------------------------------------------------------

$projectCss = @"
.back { display: inline-block; margin-bottom: 1.5rem; color: var(--text2); }
.back:hover { color: var(--text); }
.title-row { display: flex; flex-wrap: wrap; align-items: center; gap: 0.75rem 1rem; margin-bottom: 0.4rem; }
.title-row h1 { margin: 0; }
.description { color: var(--text); font-size: 1.05rem; line-height: 1.65; max-width: 46rem; margin: 0 0 2rem; }
.actions { display: flex; gap: 0.75rem; margin: 0 0 2.5rem; }
.actions .ma-btn { --ma-btn-u: 1rem; --ma-btn-bg: var(--bg2); }
.actions .ma-btn:hover { box-shadow: 0 0 1rem rgba(229, 72, 77, 0.5); transform: translateY(-2px); }
h2 { font-size: 1.15rem; font-weight: 600; color: var(--text2); text-transform: uppercase; letter-spacing: 0.1em; margin: 0 0 1rem; }
.videos { display: grid; gap: 1.5rem; margin: 0 0 3rem; max-width: 60rem; }
figure { margin: 0; }
figcaption { color: var(--text2); font-size: 0.9rem; margin-top: 0.5rem; }
.frame { aspect-ratio: 16 / 9; width: 100%; border: 1px solid var(--border); border-radius: 0.75rem; overflow: hidden; background: #000; }
.frame iframe { width: 100%; height: 100%; border: 0; display: block; }
.frame.ph { aspect-ratio: 21 / 9; background:
  radial-gradient(circle at 30% 20%, rgba(107, 163, 232, 0.22), transparent 55%),
  radial-gradient(circle at 80% 90%, rgba(229, 72, 77, 0.14), transparent 50%),
  repeating-linear-gradient(45deg, transparent 0 14px, rgba(61, 111, 163, 0.08) 14px 15px), var(--bg3); }
.soon { display: grid; justify-items: center; gap: 0.75rem; text-align: center; padding: 1rem; }
.soon .play { width: 4.5rem; height: 4.5rem; border-radius: 50%; border: 2px solid rgba(232, 234, 240, 0.35); display: grid; place-items: center; }
.soon .play::after { content: ''; border-style: solid; border-width: 0.85rem 0 0.85rem 1.4rem; border-color: transparent transparent transparent rgba(232, 234, 240, 0.6); margin-left: 0.3rem; }
.soon strong { font-size: 1.25rem; font-weight: 600; }
.soon span { color: var(--text2); font-size: 0.95rem; }
.gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(14rem, 1fr)); gap: 0.9rem; margin: 0 0 3rem; padding: 0; list-style: none; }
.gallery a { display: block; aspect-ratio: 16 / 9; border: 1px solid var(--border); border-radius: 0.5rem; overflow: hidden; background: var(--bg3);
  transition: transform 0.25s, border-color 0.25s, box-shadow 0.25s; }
.gallery a:hover, .gallery a:focus-visible { transform: translateY(-3px); border-color: var(--accent); box-shadow: 0 0.5rem 1.5rem rgba(0, 0, 0, 0.45); }
.gallery img { width: 100%; height: 100%; object-fit: cover; display: block; }
.lightbox { position: fixed; inset: 0; z-index: 50; display: none; place-items: center; background: rgba(5, 7, 10, 0.92); }
.lightbox.open { display: grid; }
.lightbox img { max-width: calc(100vw - 7rem); max-height: calc(100vh - 6rem); border-radius: 0.5rem; box-shadow: 0 1rem 3rem rgba(0, 0, 0, 0.6); }
.lightbox button { position: absolute; background: rgba(19, 22, 27, 0.85); color: var(--text); border: 1px solid var(--border); border-radius: 50%;
  width: 2.75rem; height: 2.75rem; font-size: 1.4rem; line-height: 1; cursor: pointer; }
.lightbox button:hover { border-color: #e5484d; background: #e5484d; color: #fff; }
.lb-close { top: 1rem; right: 1rem; }
.lb-prev { left: 1rem; top: 50%; transform: translateY(-50%); }
.lb-next { right: 1rem; top: 50%; transform: translateY(-50%); }
.lb-count { position: absolute; bottom: 1rem; left: 0; right: 0; text-align: center; color: var(--text2); font-size: 0.9rem; }
"@

$lightboxJs = @'
<script>
(function () {
  var links = Array.prototype.slice.call(document.querySelectorAll('.gallery a'));
  var box = document.getElementById('lightbox');
  if (!links.length || !box) return;
  var img = box.querySelector('img'), count = box.querySelector('.lb-count'), at = 0, opener = null;
  function show(i) {
    at = (i + links.length) % links.length;
    img.src = links[at].href;
    img.alt = links[at].querySelector('img').alt;
    count.textContent = (at + 1) + ' / ' + links.length;
  }
  function close() { box.classList.remove('open'); img.removeAttribute('src'); if (opener) opener.focus(); }
  links.forEach(function (a, i) {
    a.addEventListener('click', function (e) { e.preventDefault(); opener = a; show(i); box.classList.add('open'); box.querySelector('.lb-close').focus(); });
  });
  box.querySelector('.lb-close').addEventListener('click', close);
  box.querySelector('.lb-prev').addEventListener('click', function () { show(at - 1); });
  box.querySelector('.lb-next').addEventListener('click', function () { show(at + 1); });
  box.addEventListener('click', function (e) { if (e.target === box) close(); });
  document.addEventListener('keydown', function (e) {
    if (!box.classList.contains('open')) return;
    if (e.key === 'Escape') close();
    else if (e.key === 'ArrowLeft') show(at - 1);
    else if (e.key === 'ArrowRight') show(at + 1);
  });
})();
</script>
'@

$cards = @()
$written = 0; $videoCount = 0; $embedCount = 0; $shotCount = 0
foreach ($prop in $projects.PSObject.Properties) {
    $repo = $prop.Name; $p = $prop.Value
    $slug = Get-Slug $repo
    $kind = if ($p.kind) { [string]$p.kind } else { 'project' }
    $title = if ($p.title) { [string]$p.title } else { $repo }
    $show = Get-Showcase $repo $slug
    $dir = Join-Path $projectsDir $slug
    New-Item -ItemType Directory -Force $dir | Out-Null
    $shots = @(Sync-Shots $slug $show.Shots)
    $videoCount += $show.Videos.Count; $shotCount += $shots.Count

    $videoHtml = @()
    foreach ($v in $show.Videos) {
        if ($v.VideoId) {
            $embedCount++
            $videoHtml += "<figure><div class=""frame""><iframe src=""https://www.youtube-nocookie.com/embed/$(Enc $v.VideoId)"" title=""$(Enc $v.Title)"" loading=""lazy"" referrerpolicy=""strict-origin-when-cross-origin"" allow=""accelerometer; encrypted-media; gyroscope; picture-in-picture; fullscreen"" allowfullscreen></iframe></div><figcaption>$(Enc $v.Title)</figcaption></figure>"
        } else {
            $videoHtml += "<figure><div class=""frame ph""><div class=""soon""><div class=""play"" aria-hidden=""true""></div><strong>Tour video coming soon</strong><span>$(Enc $v.Title)</span></div></div></figure>"
        }
    }
    if (-not $videoHtml.Count) {
        $videoHtml += "<figure><div class=""frame ph""><div class=""soon""><div class=""play"" aria-hidden=""true""></div><strong>Tour video coming soon</strong><span>A guided tour of $(Enc $title) is on its way.</span></div></div></figure>"
    }

    $galleryHtml = ''
    $lightbox = ''
    if ($shots.Count) {
        $items = for ($i = 0; $i -lt $shots.Count; $i++) {
            "<li><a href=""shots/$($shots[$i])""><img src=""shots/thumbs/$($shots[$i])"" alt=""$(Enc $title) screenshot $($i + 1)"" loading=""lazy"" width=""$ThumbWidth"" height=""270""></a></li>"
        }
        $galleryHtml = "<h2>Gallery</h2>`n<ul class=""gallery"">`n$($items -join "`n")`n</ul>"
        $lightbox = "<div class=""lightbox"" id=""lightbox"" role=""dialog"" aria-modal=""true"" aria-label=""Screenshot viewer""><img alt=""""><button class=""lb-close"" aria-label=""Close"">&times;</button><button class=""lb-prev"" aria-label=""Previous"">&#8249;</button><button class=""lb-next"" aria-label=""Next"">&#8250;</button><div class=""lb-count""></div></div>`n$lightboxJs"
    }

    $actions = @()
    if ($p.github) { $actions += "<a class=""ma-btn"" href=""$(Enc $p.github)"" target=""_blank"" rel=""noopener noreferrer"">View on GitHub</a>" }
    $actionsHtml = if ($actions.Count) { "<div class=""actions"">$($actions -join '')</div>" } else { '' }

    $body = @"
<a class="back" href="../">&larr; All projects</a>
<div class="title-row"><h1>$(Enc $title)</h1><span class="kind-badge">$(Enc $kind)</span></div>
<p class="lede">$(Enc $p.tagline)</p>
<p class="description">$(Enc $p.description)</p>
$actionsHtml
<h2>Tour</h2>
<div class="videos">
$($videoHtml -join "`n")
</div>
$galleryHtml
"@
    $page = Get-Page "$title - MindAttic" ([string]$p.tagline) "https://mindattic.com/projects/$slug/" $projectCss $body $lightbox
    if (Write-IfChanged (Join-Path $dir 'index.htm') $page) { $written++ }

    $thumb = if ($shots.Count) {
        "<img src=""$slug/shots/thumbs/$($shots[0])"" alt="""" loading=""lazy"" width=""$ThumbWidth"" height=""270"">"
    } else {
        "<span class=""ph-mark"">$(Enc (Get-Initials $title))</span>"
    }
    $media = if ($show.Videos.Count) { "<span class=""has-video"" title=""Has a tour video"">&#9654; Tour</span>" } else { '' }
    $cards += [pscustomobject]@{
        Kind = $kind; Title = $title
        Html = "<li class=""card"" data-kind=""$(Enc $kind)""><a href=""$slug/""><div class=""thumb$(if (-not $shots.Count) { ' ph' })"">$thumb$media</div><div class=""card-body""><span class=""kind-badge"">$(Enc $kind)</span><h3>$(Enc $title)</h3><p>$(Enc $p.tagline)</p></div></a></li>"
    }
}

# -- Index page ----------------------------------------------------------------------------------

$indexCss = @"
.count { display: block; margin-top: 0.35rem; color: var(--text3); font-size: 0.95rem; font-variant-numeric: tabular-nums; }
.filters { display: flex; flex-wrap: wrap; gap: 0.5rem; margin: 0 0 1.75rem; }
.filters .ma-btn { --ma-btn-u: 0.9rem; --ma-btn-bg: var(--bg2); --ma-btn-border: var(--border); --ma-btn-hover-bg: var(--bg3); --ma-btn-hover-border: #e5484d; }
.filters .ma-btn[aria-pressed="true"] { --ma-btn-bg: #e5484d; --ma-btn-border: #ff6b70; --ma-btn-hover-bg: #e5484d; }
.filters .ma-btn span { opacity: 0.7; font-weight: 400; margin-left: 0.35rem; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(16.5rem, 1fr)); gap: 1.1rem; margin: 0; padding: 0; list-style: none; }
.card a { display: flex; flex-direction: column; height: 100%; color: var(--text); background: var(--bg2); border: 1px solid var(--border); border-radius: 0.75rem; overflow: hidden;
  transition: transform 0.28s cubic-bezier(0.4, 0, 0.2, 1), border-color 0.28s, box-shadow 0.28s; }
.card a:hover, .card a:focus-visible { transform: translateY(-4px); border-color: #e5484d; box-shadow: 0 0 1.2rem rgba(229, 72, 77, 0.35); color: var(--text); }
.thumb { position: relative; aspect-ratio: 16 / 9; background: var(--bg3); border-bottom: 1px solid var(--border); }
.thumb img { width: 100%; height: 100%; object-fit: cover; display: block; }
.thumb .ph-mark { font-size: 2.6rem; }
.has-video { position: absolute; right: 0.5rem; bottom: 0.5rem; font-size: 0.72rem; font-weight: 600; padding: 0.15rem 0.5rem; border-radius: 999px; background: rgba(13, 17, 23, 0.8); color: var(--text); border: 1px solid var(--border); }
.card-body { padding: 0.9rem 1rem 1.1rem; display: grid; gap: 0.45rem; align-content: start; justify-items: start; }
.card h3 { margin: 0; font-size: 1.1rem; font-weight: 600; }
.card p { margin: 0; color: var(--text2); font-size: 0.92rem; line-height: 1.45; }
.card[hidden] { display: none; }
"@

$kinds = $cards | Group-Object Kind | Sort-Object @{ Expression = 'Count'; Descending = $true }, Name
$filterHtml = @("<button type=""button"" class=""ma-btn"" data-filter=""all"" aria-pressed=""true"">All<span>$($cards.Count)</span></button>")
$filterHtml += $kinds | ForEach-Object { "<button type=""button"" class=""ma-btn"" data-filter=""$(Enc $_.Name)"" aria-pressed=""false"">$(Enc (Get-KindLabel $_.Name))<span>$($_.Count)</span></button>" }
$cardHtml = ($cards | Sort-Object Title | ForEach-Object Html) -join "`n"

$indexBody = @"
<h1>Projects</h1>
<p class="lede">Everything MindAttic builds: apps, games, tools, mods and the libraries underneath them. <span class="count" id="count">$($cards.Count) projects</span></p>
<div class="filters" role="group" aria-label="Filter by kind">
$($filterHtml -join "`n")
</div>
<ul class="grid" id="grid">
$cardHtml
</ul>
"@

$filterJs = @'
<script>
(function () {
  var buttons = Array.prototype.slice.call(document.querySelectorAll('.filters button'));
  var cards = Array.prototype.slice.call(document.querySelectorAll('#grid .card'));
  var count = document.getElementById('count');
  function apply(kind) {
    var n = 0;
    cards.forEach(function (c) { var on = kind === 'all' || c.getAttribute('data-kind') === kind; c.hidden = !on; if (on) n++; });
    buttons.forEach(function (b) { b.setAttribute('aria-pressed', b.getAttribute('data-filter') === kind ? 'true' : 'false'); });
    count.textContent = n + (n === 1 ? ' project' : ' projects');
  }
  buttons.forEach(function (b) {
    b.addEventListener('click', function () {
      var kind = b.getAttribute('data-filter');
      apply(kind);
      history.replaceState(null, '', kind === 'all' ? location.pathname : '#' + kind);
    });
  });
  var start = location.hash.slice(1);
  if (start && buttons.some(function (b) { return b.getAttribute('data-filter') === start; })) apply(start);
})();
</script>
'@

$indexPage = Get-Page 'Projects - MindAttic' 'Every MindAttic project: apps, games, tools, mods and libraries, with tour videos and screenshots.' 'https://mindattic.com/projects/' $indexCss $indexBody $filterJs
if (Write-IfChanged (Join-Path $projectsDir 'index.htm') $indexPage) { $written++ }

Write-Host ("Projects: {0}  videos: {1} ({2} on YouTube)  shots: {3}  pages rewritten: {4}  ledger: {5}" -f `
    $cards.Count, $videoCount, $embedCount, $shotCount, $written, $(if (Test-Path $Ledger) { $ledgerVideos.Count } else { 'none' }))
