param(
  [string]$BaseUrl = "https://crm.anvatrix.org"
)

$ErrorActionPreference = "Stop"

function Get-Text([string]$Url) {
  $res = Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 30
  if ($res.StatusCode -lt 200 -or $res.StatusCode -ge 300) {
    throw "HTTP $($res.StatusCode) for $Url"
  }
  return [string]$res.Content
}

$base = $BaseUrl.TrimEnd("/")
$indexUrl = "$base/"
$bridgeUrl = "$base/whatsapp_embedded_signup.js?v=20260710-reliable-handshake"
$callbackUrl = "$base/whatsapp_embedded_signup_callback.html"

Write-Host "Checking $base WhatsApp popup assets..."

$index = Get-Text $indexUrl
$bridge = Get-Text $bridgeUrl
$callback = Get-Text $callbackUrl

$checks = @(
  @{
    Name = "Index loads cache-busted WhatsApp bridge"
    Ok = $index.Contains("whatsapp_embedded_signup.js?v=20260710-reliable-handshake")
  },
  @{
    Name = "Bridge uses direct Meta OAuth dialog"
    Ok = $bridge.Contains("dialog/oauth")
  },
  @{
    Name = "Bridge points at callback page"
    Ok = $bridge.Contains("whatsapp_embedded_signup_callback.html")
  },
  @{
    Name = "Bridge detects manual popup close"
    Ok = $bridge.Contains("popup.closed") -and $bridge.Contains("embedded_signup_popup_closed")
  },
  @{
    Name = "Bridge bounds half-complete handshakes"
    Ok = $bridge.Contains("HALF_HANDSHAKE_TIMEOUT_MS") -and $bridge.Contains("embedded_signup_missing_session_data")
  },
  @{
    Name = "Bridge rejects WABA-only completion"
    Ok = $bridge.Contains("embedded_signup_waba_only")
  },
  @{
    Name = "Bridge exposes real attempt cancellation"
    Ok = $bridge.Contains("anvatrixWhatsAppEmbeddedSignupCancel")
  },
  @{
    Name = "Callback has opener-independent fallback"
    Ok = $callback.Contains("BroadcastChannel") -and $callback.Contains("localStorage")
  },
  @{
    Name = "Bridge is not the old SDK-only build"
    Ok = -not ($bridge.Contains("Promise<{ code, waba_id") -and -not $bridge.Contains("dialog/oauth"))
  },
  @{
    Name = "Callback posts code back to opener"
    Ok = $callback.Contains("ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK")
  },
  @{
    Name = "Callback is not SPA index fallback"
    Ok = $callback -ne $index
  }
)

$failed = @()
foreach ($check in $checks) {
  if ($check.Ok) {
    Write-Host "[OK]   $($check.Name)" -ForegroundColor Green
  } else {
    Write-Host "[FAIL] $($check.Name)" -ForegroundColor Red
    $failed += $check.Name
  }
}

if ($failed.Count -gt 0) {
  throw "WhatsApp popup deploy check failed: $($failed -join '; ')"
}

Write-Host "WhatsApp popup deploy check passed." -ForegroundColor Green
