# Download pinned engines (tool/engines.json), verify SHA-256
# fail-closed, and stage them into the given engines folder:
#   engines/ffmpeg.exe, engines/ffprobe.exe
#   engines/mkvtoolnix/mkvmerge.exe (+ its DLLs), mkvpropedit.exe
# Usage: pwsh tool/fetch_engines.ps1 -OutDir <path>
param(
  [Parameter(Mandatory = $true)][string]$OutDir
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$manifest = Get-Content (Join-Path $root "tool/engines.json") -Raw | ConvertFrom-Json
$tmp = Join-Path ([IO.Path]::GetTempPath()) "wvt-engines"
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
New-Item -ItemType Directory -Force $tmp | Out-Null
New-Item -ItemType Directory -Force $OutDir | Out-Null

function Get-VerifiedArchive($entry, $name) {
  $zip = Join-Path $tmp "$name.zip"
  Write-Host "Downloading $name $($entry.version) from $($entry.url)"
  Invoke-WebRequest -Uri $entry.url -OutFile $zip
  $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
  if ($hash -ne $entry.sha256.ToLower()) {
    throw "SHA-256 mismatch for $name`: got $hash, pinned $($entry.sha256)"
  }
  Write-Host "SHA-256 verified for $name"
  $extract = Join-Path $tmp $name
  Expand-Archive -Path $zip -DestinationPath $extract -Force
  return $extract
}

# FFmpeg: static exes, copy only what we ship.
$ffmpegDir = Get-VerifiedArchive $manifest.ffmpeg "ffmpeg"
foreach ($exe in $manifest.ffmpeg.keep) {
  $found = Get-ChildItem $ffmpegDir -Recurse -Filter $exe | Select-Object -First 1
  if (-not $found) { throw "$exe not found in ffmpeg archive" }
  Copy-Item $found.FullName (Join-Path $OutDir $exe) -Force
}

# Ship the FFmpeg license text beside the exes (GPL).
$ffmpegLicense = Get-ChildItem $ffmpegDir -Recurse -File |
  Where-Object { $_.Name -match '^(LICENSE|COPYING)' } |
  Select-Object -First 1
if (-not $ffmpegLicense) { throw "ffmpeg license file not found in archive" }
Copy-Item $ffmpegLicense.FullName (Join-Path $OutDir "ffmpeg-LICENSE.txt") -Force

# MKVToolNix: keep exes together with their DLLs/data files.
$mkvDir = Get-VerifiedArchive $manifest.mkvtoolnix "mkvtoolnix"
$mkvmerge = Get-ChildItem $mkvDir -Recurse -Filter "mkvmerge.exe" | Select-Object -First 1
if (-not $mkvmerge) { throw "mkvmerge.exe not found in MKVToolNix archive" }
$mkvDest = Join-Path $OutDir "mkvtoolnix"
New-Item -ItemType Directory -Force $mkvDest | Out-Null
Copy-Item (Join-Path $mkvmerge.Directory.FullName "*") $mkvDest -Recurse -Force
# Drop the GUI to save space; CLI tools are what we ship.
Remove-Item (Join-Path $mkvDest "mkvtoolnix-gui.exe") -Force -ErrorAction SilentlyContinue
# Ship the MKVToolNix license text beside the other engines too
# (upstream keeps it at doc/COPYING.txt inside the folder).
$mkvCopying = Join-Path $mkvDest "doc\COPYING.txt"
if (-not (Test-Path $mkvCopying)) { throw "MKVToolNix doc/COPYING.txt missing in archive" }
Copy-Item $mkvCopying (Join-Path $OutDir "mkvtoolnix-LICENSE.txt") -Force

# Smoke test: engines must actually run.
& (Join-Path $OutDir "ffmpeg.exe") -hide_banner -version | Select-Object -First 1
$encoders = & (Join-Path $OutDir "ffmpeg.exe") -hide_banner -encoders
if (($encoders -join "`n") -notmatch "libx264") { throw "ffmpeg build lacks libx264" }
& (Join-Path $OutDir "ffprobe.exe") -hide_banner -version | Select-Object -First 1
& (Join-Path $mkvDest "mkvmerge.exe") --version
& (Join-Path $mkvDest "mkvpropedit.exe") --version
if (-not (Test-Path (Join-Path $OutDir "ffmpeg-LICENSE.txt"))) { throw "ffmpeg license missing" }
if (-not (Test-Path (Join-Path $OutDir "mkvtoolnix-LICENSE.txt"))) { throw "MKVToolNix license missing" }
Write-Host "Engines staged in $OutDir"
