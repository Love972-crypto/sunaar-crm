# ============================================================================
# Fetch the static Inter font weights into app/assets/fonts/.
# RUN FROM the app folder, then `flutter pub get`:
#   powershell -ExecutionPolicy Bypass -File scripts\fetch_inter_fonts.ps1
# ============================================================================
# WHY: the app uses GoogleFonts.inter / interTextTheme, and main.dart sets
# GoogleFonts.config.allowRuntimeFetching = false, so the matching .ttf files
# MUST be bundled, else text falls back to a wider system font and tight labels
# clip (the "Lost" chip -> "Los"). google_fonts 6.3.2 matches a bundled asset by
# filename: the name (minus .ttf) must END WITH one of Inter-Regular /
# Inter-Medium / Inter-SemiBold / Inter-Bold / Inter-ExtraBold.
#
# Source: the official Inter v4.0 release zip (rsms/inter, OFL-licensed). The
# five static weights live at extras/ttf/Inter-*.ttf inside it (verified). The
# individual per-file GitHub URLs 404, so we download the zip and extract.
# ============================================================================

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dest = Join-Path $PSScriptRoot '..\assets\fonts'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

$zipUrl = 'https://github.com/rsms/inter/releases/download/v4.0/Inter-4.0.zip'
$tmp    = Join-Path $env:TEMP 'inter-4.0.zip'
$tmpDir = Join-Path $env:TEMP 'inter-4.0-extract'

Write-Host "Downloading Inter 4.0 release zip (~27 MB) ..."
Invoke-WebRequest -Uri $zipUrl -OutFile $tmp -UseBasicParsing

if ((Get-Item $tmp).Length -lt 1000000) {
  Write-Host "Download looks too small - aborting (check your connection)."
  exit 1
}

Write-Host "Extracting ..."
if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force }
Expand-Archive -Path $tmp -DestinationPath $tmpDir -Force

$weights = @('Regular','Medium','SemiBold','Bold','ExtraBold')
$bad = 0
foreach ($w in $weights) {
  $name = "Inter-$w.ttf"
  $src  = Join-Path $tmpDir ("extras\ttf\" + $name)
  $out  = Join-Path $dest $name
  if (Test-Path $src) {
    Copy-Item $src $out -Force
    $len = (Get-Item $out).Length
    Write-Host ("  copied " + $name + " (" + $len + " bytes)")
    if ($len -lt 50000) { Write-Host ("  WARNING: " + $name + " looks too small"); $bad = $bad + 1 }
  } else {
    Write-Host ("  MISSING in zip: " + $name)
    $bad = $bad + 1
  }
}

# Clean up the temp download/extract.
Remove-Item $tmp -Force -ErrorAction SilentlyContinue
Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
if ($bad -eq 0) {
  Write-Host "Done. All 5 Inter weights bundled in app\assets\fonts\."
  Write-Host "NEXT: run  flutter pub get  then re-run the app (hard refresh on web)."
} else {
  Write-Host ("Problem: " + $bad + " file(s) failed - tell Claude before pub get.")
}
