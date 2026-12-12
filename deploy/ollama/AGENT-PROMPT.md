# Task: make this PC's Ollama permanently reachable by Anvatrix CRM, starting by itself on every boot

You are an AI agent running on a Windows PC that hosts Ollama. Anvatrix CRM is a web app on a remote
VPS; its AI agents must reach this Ollama over HTTPS through a token-protected gate. After your work,
everything must start by itself whenever the PC powers on - with nobody logged in and no PowerShell
window left open. The CRM source code is NOT needed and may not exist on this machine.

Target chain:

    CRM (remote VPS) -> Cloudflare Tunnel (Windows service, https) -> Caddy token gate 127.0.0.1:11435 -> Ollama 127.0.0.1:11434

## Hard rules

1. Do not change the existing Ollama setup: its environment variables (OLLAMA_HOST, OLLAMA_MODELS,
   OLLAMA_CONTEXT_LENGTH, ...), existing scheduled tasks that start or warm Ollama (for example
   "Ollama Boot Start", "Ollama Model Warmup"), or the files those tasks run. Other systems - for example
   n8n on a remote server reaching Ollama over Tailscale - depend on them.
2. Do not touch Tailscale: no logout, no account switch, no `tailscale set`, no `tailscale up`.
3. Never create a public route straight to port 11434. If you find one (a Tailscale Funnel or a Cloudflare
   route pointing at 11434), report it to the user and ask before changing it.
4. Do not stop the Ollama process. The only process you may stop is `caddy` (the gate), which the script restarts.
5. Never echo the Cloudflare tunnel token back in full; show at most its first 6 characters.
6. Ask the user before anything this prompt does not cover (installing other software, BIOS, rebooting).

## Ask the user for

- The Cloudflare tunnel token: the long `eyJ...` string from Cloudflare Zero Trust -> Networks -> Tunnels
  (some accounts: Networks -> Connectors) -> this PC's tunnel -> Windows install command.
- The public hostname they added to that tunnel, e.g. `ollama-sunaar.example.com`, which must have
  Service type `HTTP` and URL `127.0.0.1:11435` (not `localhost`).
- Optional: a model to load at boot, e.g. `llama3.1:8b` (only used if the script has to create a new Ollama boot task).

If they have no tunnel token yet, continue without it: everything except the permanent tunnel still gets set
up. Explain that a permanent URL needs a domain on Cloudflare, and that a `trycloudflare.com` test URL changes
on every restart.

## Steps

1. Confirm this is an elevated (Administrator) PowerShell. If not, tell the user how to open one
   (Start -> PowerShell -> right click -> Run as administrator) and stop.

2. Inspect first and change nothing. Collect:
   - Ollama processes with command lines: `Get-CimInstance Win32_Process -Filter "Name like 'ollama%'" | Format-List ProcessId, Name, CommandLine`
   - Listening ports: `netstat -ano | findstr LISTENING | findstr ":11434 :11435"`
   - Scheduled tasks whose actions mention ollama or caddy: name, triggers, run-as user, action command
   - `Get-Service cloudflared -ErrorAction SilentlyContinue`
   - `ollama list`, and whether `C:\anvatrix-ai` already exists
   Summarise this for the user in 5-8 short lines before changing anything.

3. Create `C:\anvatrix-setup\anvatrix-ollama-setup.ps1` with EXACTLY the script at the end of this prompt -
   no edits, plain ASCII. Parse-check it in PowerShell before running (it must print `parse OK`):

       $t = $null; $e = $null
       [void][System.Management.Automation.Language.Parser]::ParseFile('C:\anvatrix-setup\anvatrix-ollama-setup.ps1', [ref]$t, [ref]$e)
       if ($e.Count) { $e } else { 'parse OK' }

4. Run it with Windows PowerShell 5.1, elevated. Omit `-TunnelToken` if the user has none; add
   `-WarmupModel` only if they gave a model:

       powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\anvatrix-setup\anvatrix-ollama-setup.ps1 -TunnelToken '<token>' -WarmupModel '<model>'

   The script is idempotent: it keeps an existing gate token, reuses an existing boot-time Ollama task
   without changing it, replaces the old "Anvatrix Ollama Gate" task (which had a 3-day time limit), and
   prints the CRM values at the end.

5. If any output line starts with `!!` or `XX`, diagnose it from `C:\anvatrix-ai\logs\*.log` and the
   commands in step 6, fix the cause while keeping the hard rules, and run the script again. Keep fixes
   minimal, do not redesign the script, and tell the user exactly what you changed and why.

6. Verify. Every item must pass:
   - `netstat -ano | findstr LISTENING | findstr ":11434 :11435"` shows both ports, with 11435 on 127.0.0.1.
   - `curl.exe -s http://127.0.0.1:11435/api/version` returns `Unauthorized`.
   - `curl.exe -s -H "Authorization: Bearer <gate token>" http://127.0.0.1:11435/api/version` returns Ollama's version JSON.
     Read the gate token with `Select-String -Path C:\anvatrix-ai\Caddyfile -Pattern 'Bearer'`.
   - `Get-ScheduledTask -TaskName 'Anvatrix AI Supervisor'` is Running, runs as SYSTEM, has an At startup
     trigger, and `(Get-ScheduledTask -TaskName 'Anvatrix AI Supervisor').Settings.ExecutionTimeLimit` is `PT0S`.
   - No task named `Anvatrix Ollama Gate` remains.
   - `C:\anvatrix-ai` grants access only to SYSTEM and Administrators (`icacls C:\anvatrix-ai`).
   - With a tunnel token: `Get-Service cloudflared` is Running with StartType Automatic, and
     `curl.exe -s https://<public-hostname>/api/version` returns `Unauthorized`. That proves the tunnel reaches the gate.
   - Unless `-SkipPowerSettings` was used: `powercfg /a` reports hibernation as not available, which means Fast Startup is off.

7. If a temporary `cloudflared tunnel --url ...` window from earlier testing is still open and the permanent
   service now passes step 6, tell the user they can close that window.

8. Report to the user in simple Hinglish, short and action-first:
   - What you found, and what you created or changed.
   - The values for CRM -> AI agent: Provider `Ollama`, Server URL `https://<public-hostname>`,
     Access token = the gate token. Then: Refresh models -> choose model -> Test connection -> Save agent.
   - Restart test: restart the PC, do NOT log in, wait 3-5 minutes, then press Test connection in CRM. If it
     fails, log in and run the step 6 commands.
   - BIOS: set "Restore on AC Power Loss" to "Power On" so the PC boots when power returns. The user does this, not you.
   - Warnings: a model that takes longer than 100 seconds to load can hit Cloudflare's 524 timeout. CRM sends
     `num_ctx 8192` and `keep_alive 10m` with every request, so after 10 idle minutes the model unloads and the
     next first reply waits for it to load again.

## The script - save exactly as C:\anvatrix-setup\anvatrix-ollama-setup.ps1

```powershell
<#
.SYNOPSIS
  Anvatrix AI CRM - is Windows PC ke Ollama ko CRM se jodta hai, aur PC on hote hi sab apne aap chalu rakhta hai.

.DESCRIPTION
  Raasta:  CRM (VPS) -> Cloudflare Tunnel (https) -> Caddy token gate 127.0.0.1:11435 -> Ollama 127.0.0.1:11434

  Kya karta hai (dobara chalana safe hai):
    1. C:\anvatrix-ai folder - sirf SYSTEM + Administrators ki pahunch (token yahin rehta hai).
    2. Ollama boot task - PC on hote hi, bina login, Ollama chalu. PC par pehle se koi boot-time Ollama task
       ho (jaise n8n wala) to USI ko use karta hai aur uski settings nahi chhedta.
    3. Caddy token gate - sirf "Authorization: Bearer <token>" wali request Ollama tak jaati hai.
       Token pehle se ho to wahi rehta hai (CRM me dobara nahi daalna); -NewToken se naya banta hai.
    4. "Anvatrix AI Supervisor" task - har 30 second: Caddy band mila to chalu karta hai, Ollama band mila
       to Ollama ka boot task chalata hai.
    5. Cloudflare tunnel Windows service (-TunnelToken dene par) - PC on hote hi chalu, crash par restart.
    6. Power - sleep, hibernate aur Fast Startup band (Fast Startup ke saath "Shut down" ke baad
       startup tasks nahi chalte).
    7. Aakhir me sab check karke CRM me daalne wali values dikhata hai.

.PARAMETER TunnelToken
  Cloudflare Zero Trust -> Networks -> Tunnels -> apna tunnel -> Windows install command ka lamba "eyJ..." token.

.PARAMETER WarmupModel
  (Optional) Naya boot task banne par yeh model PC on hote hi load hota hai, jaise 'llama3.1:8b'.

.PARAMETER ModelsDir
  (Optional) Ollama models ka folder, agar default C:\Users\<user>\.ollama\models nahi hai.

.PARAMETER NewToken
  Naya token banao. Purana token CRM me kaam karna band kar dega.

.PARAMETER SkipPowerSettings
  Sleep / hibernate / Fast Startup ki settings mat badlo.

.EXAMPLE
  & .\anvatrix-ollama-setup.ps1 -TunnelToken 'eyJhIjoi...' -WarmupModel 'llama3.1:8b'
#>
[CmdletBinding()]
param(
  [string]$TunnelToken,
  [string]$WarmupModel,
  [string]$ModelsDir,
  [switch]$NewToken,
  [switch]$SkipPowerSettings
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 ka progress bar downloads ko 10-50 guna dheema kar deta hai.
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Root           = 'C:\anvatrix-ai'
$Logs           = Join-Path $Root 'logs'
$CaddyExe       = Join-Path $Root 'caddy.exe'
$Caddyfile      = Join-Path $Root 'Caddyfile'
$ConfigPath     = Join-Path $Root 'config.json'
$SupervisorPath = Join-Path $Root 'supervisor.ps1'
$BootPath       = Join-Path $Root 'ollama-boot.ps1'
$SupervisorTask = 'Anvatrix AI Supervisor'
$OurBootTask    = 'Anvatrix Ollama Boot'
$OldGateTask    = 'Anvatrix Ollama Gate'   # pehle schtasks se bana tha - uski 3 din ki time limit thi
$GatePort       = 11435
$OllamaUrl      = 'http://127.0.0.1:11434'

function Step($m) { Write-Host ''; Write-Host "== $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  OK  $m" -ForegroundColor Green }
function Info($m) { Write-Host "      $m" }
function Warn($m) { Write-Host "  !!  $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  XX  $m" -ForegroundColor Red; exit 1 }

# Native exe ka stderr PS 5.1 me (ErrorActionPreference=Stop ke saath) script rok deta hai - isliye alag se.
function Invoke-Native([string]$Exe, [string[]]$ArgList) {
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & $Exe @ArgList 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
  } finally {
    $ErrorActionPreference = $old
  }
}

function Test-OllamaUp {
  try { Invoke-RestMethod "$OllamaUrl/api/version" -TimeoutSec 5 | Out-Null; return $true } catch { return $false }
}

function Get-GateStatus {
  try {
    Invoke-WebRequest "http://127.0.0.1:$GatePort/api/version" -UseBasicParsing -TimeoutSec 5 | Out-Null
    return 'open'      # bina token khul gaya - yeh galat hai
  } catch {
    $resp = $_.Exception.Response
    if ($resp -and ([int]$resp.StatusCode -eq 401)) { return 'locked' }
    return 'down'
  }
}

function Register-SystemTask([string]$Name, [string]$ScriptFile) {
  $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptFile`""
  $trigger   = New-ScheduledTaskTrigger -AtStartup
  $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  # ExecutionTimeLimit 0 = kabhi band nahi (schtasks ka default 72 ghante me task maar deta hai).
  $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries `
                 -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew `
                 -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
  Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
}

# ------------------------------------------------------------------------------------------------------
Step 'Administrator check'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Fail 'Yeh PowerShell Administrator nahi hai. Start -> PowerShell -> right click -> Run as administrator, phir dobara chalao.' }
Ok 'Administrator PowerShell'

# ------------------------------------------------------------------------------------------------------
Step "Folder $Root"
New-Item -ItemType Directory -Force -Path $Root, $Logs | Out-Null
# Yahan ke scripts SYSTEM chalata hai aur token bhi yahin hai - normal user na padh sake, na badal sake.
$acl = Invoke-Native 'icacls.exe' @($Root, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F')
if ($acl.Code -ne 0) { Fail "Folder permission set nahi hui: $($acl.Out)" }
Ok 'Sirf SYSTEM + Administrators ki pahunch'

# ------------------------------------------------------------------------------------------------------
Step 'Ollama'
$existingBoot = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
  $task = $_
  $isBoot = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger' }).Count -gt 0
  $text = (@($task.Actions) | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' '
  $isBoot -and ($text -match 'ollama') -and ($task.TaskName -ne $SupervisorTask)
} | Select-Object -First 1

if ($existingBoot -and $existingBoot.TaskName -ne $OurBootTask) {
  $bootTaskName = $existingBoot.TaskName
  Ok "Pehle se boot task mila: '$bootTaskName' - wahi use hoga, uski settings nahi chhedi"
} else {
  $candidates = @()
  $candidates += @(Get-ChildItem 'C:\Users\*\AppData\Local\Programs\Ollama\ollama.exe' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
  $candidates += "$env:ProgramFiles\Ollama\ollama.exe"
  $ollamaExe = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
  if (-not $ollamaExe) { Fail 'ollama.exe nahi mila. Pehle https://ollama.com se Ollama install karo aur model pull karo.' }
  Ok "ollama.exe: $ollamaExe"

  if (-not $ModelsDir) { $ModelsDir = [Environment]::GetEnvironmentVariable('OLLAMA_MODELS', 'Machine') }
  if (-not $ModelsDir -and $ollamaExe -match '^(?<home>[A-Za-z]:\\Users\\[^\\]+)\\') { $ModelsDir = Join-Path $Matches.home '.ollama\models' }
  if (-not $ModelsDir -or -not (Test-Path $ModelsDir)) { Fail "Models folder nahi mila ($ModelsDir). -ModelsDir 'D:\path\to\models' ke saath dobara chalao." }
  Ok "Models folder: $ModelsDir"

  $bootScript = @'
# Anvatrix - PC on hote hi (bina login) Ollama chalu karta hai. SYSTEM account, "At startup" trigger.
# anvatrix-ollama-setup.ps1 ne banaya hai - haath se badla to agli baar script chalane par wapas ban jaayega.
$ErrorActionPreference = 'SilentlyContinue'
$log = 'C:\anvatrix-ai\logs\ollama-boot.log'
function Log($m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Add-Content $log }
if ((Test-Path $log) -and ((Get-Item $log).Length -gt 512KB)) { Clear-Content $log }
function Up { try { Invoke-RestMethod 'http://127.0.0.1:11434/api/version' -TimeoutSec 3 | Out-Null; return $true } catch { return $false } }

if (Up) {
  Log 'Ollama pehle se chal raha hai - start skip'
} else {
  # SYSTEM ke paas user ke environment variables nahi hote - sab yahin set.
  $env:OLLAMA_MODELS = '__MODELS__'
  $env:OLLAMA_HOST = '127.0.0.1:11434'
  # CRM har request me num_ctx 8192 bhejta hai; server bhi 8192 par ho to model baar-baar reload nahi hota.
  $env:OLLAMA_CONTEXT_LENGTH = '8192'
  $env:OLLAMA_KEEP_ALIVE = '-1'
  Log 'ollama serve start...'
  Start-Process -FilePath '__EXE__' -ArgumentList 'serve' -WindowStyle Hidden
  $ok = $false
  for ($i = 0; $i -lt 60; $i++) { Start-Sleep -Seconds 5; if (Up) { $ok = $true; break } }
  if (-not $ok) { Log 'ERROR: 5 minute me Ollama up nahi hua'; exit 1 }
  Log 'Ollama up'
}

$model = '__MODEL__'
if ($model) {
  try {
    $body = @{ model = $model; prompt = 'ok'; stream = $false; keep_alive = -1; options = @{ num_predict = 1; num_ctx = 8192 } } | ConvertTo-Json -Depth 5
    Invoke-RestMethod 'http://127.0.0.1:11434/api/generate' -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 900 | Out-Null
    Log "model $model load ho gaya"
  } catch { Log "warmup FAILED: $($_.Exception.Message)" }
}
'@
  $bootScript = $bootScript.Replace('__MODELS__', $ModelsDir).Replace('__EXE__', $ollamaExe).Replace('__MODEL__', [string]$WarmupModel)
  Set-Content -Path $BootPath -Value $bootScript -Encoding UTF8
  Register-SystemTask -Name $OurBootTask -ScriptFile $BootPath
  $bootTaskName = $OurBootTask
  Ok "Boot task '$OurBootTask' bana (PC on hote hi Ollama, bina login)"
}

if (-not (Test-OllamaUp)) {
  Info "Ollama abhi band hai - '$bootTaskName' chala raha hoon (bada model 1-4 minute le sakta hai)..."
  Start-ScheduledTask -TaskName $bootTaskName
  for ($i = 0; $i -lt 60 -and -not (Test-OllamaUp); $i++) { Start-Sleep -Seconds 5 }
}
if (Test-OllamaUp) {
  $models = @((Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 10).models | ForEach-Object { $_.name })
  Ok "Ollama chal raha hai. Models: $($models -join ', ')"
  if ($models.Count -eq 0) { Warn 'Koi model nahi hai - ollama pull <model> chalao.' }
} else {
  Warn "Ollama 5 minute me bhi up nahi hua. Log dekho: $Logs\ollama-boot.log"
}

# ------------------------------------------------------------------------------------------------------
Step 'Caddy token gate'
if (-not (Test-Path $CaddyExe)) {
  Info 'caddy.exe download ho raha hai...'
  Invoke-WebRequest 'https://caddyserver.com/api/download?os=windows&arch=amd64' -OutFile $CaddyExe -UseBasicParsing
}
Ok "caddy.exe: $CaddyExe"

$token = $null
if ((Test-Path $Caddyfile) -and -not $NewToken) {
  $hit = Select-String -Path $Caddyfile -Pattern 'Bearer ([0-9a-fA-F]{32,})' | Select-Object -First 1
  if ($hit) { $token = $hit.Matches[0].Groups[1].Value; Ok 'Purana token hi rakha (CRM me badalna nahi padega)' }
}
if (-not $token) {
  $token = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
  Ok 'Naya token bana'
}

$caddyLines = @(
  '{',
  '    admin off',
  '}',
  "http://:$GatePort {",
  '    bind 127.0.0.1',
  "    @ok header Authorization `"Bearer $token`"",
  '    handle @ok {',
  '        reverse_proxy 127.0.0.1:11434 {',
  '            header_up Host localhost:11434',
  '        }',
  '    }',
  '    handle {',
  '        respond "Unauthorized" 401',
  '    }',
  '}'
)
Set-Content -Path $Caddyfile -Value $caddyLines -Encoding ascii
$valid = Invoke-Native $CaddyExe @('validate', '--config', $Caddyfile)
if ($valid.Code -ne 0) { Fail "Caddyfile galat hai: $($valid.Out)" }
Ok 'Caddyfile valid'

# ------------------------------------------------------------------------------------------------------
Step 'Supervisor (PC on hote hi + har 30 second check)'
if (Get-ScheduledTask -TaskName $OldGateTask -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $OldGateTask -ErrorAction SilentlyContinue
  Unregister-ScheduledTask -TaskName $OldGateTask -Confirm:$false
  Ok "Purana '$OldGateTask' task hataya (usme 3 din ki time limit thi)"
}
if (Get-ScheduledTask -TaskName $SupervisorTask -ErrorAction SilentlyContinue) {
  Stop-ScheduledTask -TaskName $SupervisorTask -ErrorAction SilentlyContinue
}
Get-Process -Name caddy -ErrorAction SilentlyContinue | Stop-Process -Force

@{ ollamaBootTask = $bootTaskName; caddy = $CaddyExe; caddyfile = $Caddyfile } | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8

$supervisor = @'
# Anvatrix AI Supervisor - SYSTEM par PC on hote hi chalta hai aur har 30 second dekhta hai:
#   1. Caddy token gate (127.0.0.1:11435) chal raha hai? Nahi to chalu karo.
#   2. Ollama (127.0.0.1:11434) jawab de raha hai? Nahi to Ollama ka boot task chalao (10 minute me ek baar).
# anvatrix-ollama-setup.ps1 ne banaya hai.
$ErrorActionPreference = 'Continue'
$root = 'C:\anvatrix-ai'
$log = Join-Path $root 'logs\supervisor.log'
$cfg = Get-Content (Join-Path $root 'config.json') -Raw | ConvertFrom-Json
function Log($m) {
  try {
    if ((Test-Path $log) -and ((Get-Item $log).Length -gt 1MB)) { Clear-Content $log }
    "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" | Add-Content $log
  } catch { }
}
function OllamaUp { try { Invoke-RestMethod 'http://127.0.0.1:11434/api/version' -TimeoutSec 5 | Out-Null; return $true } catch { return $false } }

Log '=== supervisor start ==='
# Boot par Ollama ka apna task bhi chal raha hota hai - use 10 minute ka waqt do.
$lastKick = Get-Date
while ($true) {
  try {
    if (-not (Get-Process -Name caddy -ErrorAction SilentlyContinue)) {
      Start-Process -FilePath $cfg.caddy -ArgumentList @('run', '--config', $cfg.caddyfile) -WindowStyle Hidden
      Log 'caddy chalu kiya'
    }
    if (-not (OllamaUp) -and $cfg.ollamaBootTask -and ((Get-Date) - $lastKick).TotalMinutes -ge 10) {
      Start-ScheduledTask -TaskName $cfg.ollamaBootTask
      $lastKick = Get-Date
      Log "Ollama band mila - '$($cfg.ollamaBootTask)' chalaya"
    }
  } catch {
    Log "error: $($_.Exception.Message)"
  }
  Start-Sleep -Seconds 30
}
'@
Set-Content -Path $SupervisorPath -Value $supervisor -Encoding UTF8
Register-SystemTask -Name $SupervisorTask -ScriptFile $SupervisorPath
Start-ScheduledTask -TaskName $SupervisorTask
Ok "Task '$SupervisorTask' bana aur chalu kiya"

$gate = 'down'
for ($i = 0; $i -lt 30; $i++) { $gate = Get-GateStatus; if ($gate -ne 'down') { break }; Start-Sleep -Seconds 2 }

# ------------------------------------------------------------------------------------------------------
Step 'Cloudflare tunnel'
$cfExe = @("${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe", "$env:ProgramFiles\cloudflared\cloudflared.exe", (Join-Path $Root 'cloudflared.exe')) |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $cfExe) {
  Info 'cloudflared.exe download ho raha hai...'
  $cfExe = Join-Path $Root 'cloudflared.exe'
  Invoke-WebRequest 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -OutFile $cfExe -UseBasicParsing
}
Ok "cloudflared.exe: $cfExe"

if ($TunnelToken) {
  # Dashboard poori command dikhata hai ("cloudflared.exe service install eyJ...") - log aksar wahi paste kar dete hain.
  $tokenMatch = [regex]::Match($TunnelToken, 'eyJ[A-Za-z0-9+/=_-]{20,}')
  if (-not $tokenMatch.Success) { Fail 'TunnelToken me "eyJ..." wala token nahi mila. Cloudflare tunnel ki Windows command se sirf eyJ... wala hissa copy karo.' }
  if ($tokenMatch.Value -ne $TunnelToken.Trim()) { Info 'Paste kiye text me se sirf eyJ... wala token use kiya.' }
  $TunnelToken = $tokenMatch.Value
  if (Get-Service -Name cloudflared -ErrorAction SilentlyContinue) {
    Info 'Purani cloudflared service hata ke naye token se laga raha hoon...'
    Invoke-Native $cfExe @('service', 'uninstall') | Out-Null
    Start-Sleep -Seconds 3
  }
  $inst = Invoke-Native $cfExe @('service', 'install', $TunnelToken)
  if ($inst.Code -ne 0 -or -not (Get-Service -Name cloudflared -ErrorAction SilentlyContinue)) {
    $why = (($inst.Out -split "`n") | Select-Object -Last 3) -join ' | '
    $why = [regex]::Replace($why, 'eyJ[A-Za-z0-9+/=_-]+', 'eyJ***')
    Fail "cloudflared service install nahi hui ($why). Token dobara copy karo (sirf eyJ... wala hissa)."
  }
  # Crash ho to 5 second me restart; PC on hote hi automatic.
  Invoke-Native 'sc.exe' @('failure', 'cloudflared', 'reset=', '86400', 'actions=', 'restart/5000/restart/5000/restart/5000') | Out-Null
  Set-Service -Name cloudflared -StartupType Automatic
  Start-Service -Name cloudflared -ErrorAction SilentlyContinue
  Ok 'cloudflared Windows service laga (PC on hote hi chalu)'
} else {
  Warn 'TunnelToken nahi diya - permanent tunnel nahi laga.'
  Info "Sirf test ke liye (URL har baar badlega, window khuli rakhni hogi):"
  Info "  & '$cfExe' tunnel --url http://127.0.0.1:$GatePort"
}

# ------------------------------------------------------------------------------------------------------
if (-not $SkipPowerSettings) {
  Step 'Power settings'
  Invoke-Native 'powercfg.exe' @('/change', 'standby-timeout-ac', '0') | Out-Null
  Invoke-Native 'powercfg.exe' @('/change', 'hibernate-timeout-ac', '0') | Out-Null
  Invoke-Native 'powercfg.exe' @('/hibernate', 'off') | Out-Null
  Ok 'Sleep band, hibernate band, Fast Startup band'
}

# ------------------------------------------------------------------------------------------------------
Step 'Final check'
$problems = 0
if (Test-OllamaUp) { Ok 'Ollama 127.0.0.1:11434 jawab de raha hai' } else { Warn 'Ollama jawab nahi de raha'; $problems++ }

switch ($gate) {
  'locked' { Ok "Gate 127.0.0.1:$GatePort bina token band (401)" }
  'open'   { Warn 'Gate bina token ke khul gaya - Caddyfile check karo'; $problems++ }
  default  { Warn "Gate 127.0.0.1:$GatePort chal nahi raha - log: $Logs\supervisor.log"; $problems++ }
}
try {
  $v = Invoke-RestMethod "http://127.0.0.1:$GatePort/api/version" -Headers @{ Authorization = "Bearer $token" } -TimeoutSec 10
  Ok "Token ke saath gate se Ollama $($v.version)"
} catch { Warn 'Token ke saath gate se Ollama nahi mila'; $problems++ }

if ($TunnelToken) {
  $svc = Get-Service -Name cloudflared -ErrorAction SilentlyContinue
  if ($svc -and $svc.Status -eq 'Running') { Ok 'cloudflared service Running' } else { Warn 'cloudflared service Running nahi hai'; $problems++ }
}

Write-Host ''
Write-Host '==================================================================' -ForegroundColor Cyan
Write-Host ' CRM -> AI agent me yeh daalo'
Write-Host '   Provider     : Ollama'
Write-Host '   Server URL   : https://<Cloudflare me banaya public hostname>'
Write-Host "   Access token : $token"
Write-Host '==================================================================' -ForegroundColor Cyan
if ($problems -eq 0) { Ok 'Sab theek. Ab PC ek baar restart karke CRM me Test connection karo.' }
else { Warn "$problems cheez(ein) theek nahi - upar ke !! wali lines dekho." }
```
