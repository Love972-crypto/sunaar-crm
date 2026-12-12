# ===========================================================================
# Anvatrix CRM — one-command LOCAL dev loop.
#   Run from the repo root:   .\dev.ps1
# Starts the backend (npm run dev) in a new window, then the Flutter app in
# Chrome against your LOCAL backend (hot reload: press r / R in this window).
# Build/publish is ONLY for shipping — never to test. See docs/LOCAL-DEV.md.
# ===========================================================================

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

Write-Host "→ Starting backend (npm run dev) in a new window..." -ForegroundColor Cyan
Start-Process powershell -ArgumentList @(
  '-NoExit', '-Command',
  "Set-Location '$root\backend'; Write-Host 'Backend: http://localhost:3000' -ForegroundColor Green; npm run dev"
)

Write-Host "→ Waiting a moment for the backend to boot..." -ForegroundColor Cyan
Start-Sleep -Seconds 3

Write-Host "→ Starting the Flutter app in Chrome (hot reload: r = reload, R = restart, q = quit)..." -ForegroundColor Cyan
Set-Location "$root\app"
flutter run -d chrome
