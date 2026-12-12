# Ollama PC ko Anvatrix CRM se jodna (Windows)

Kisi bhi Windows PC par chalne wale Ollama ko CRM ke AI agent se jodne ka tareeka. Ek baar setup ke
baad **PC on hote hi sab apne aap chalta hai**: login ki zaroorat nahi, koi PowerShell window khuli
rakhne ki zaroorat nahi.

```
CRM (Hostinger VPS) ──https──► Cloudflare Tunnel ──► Caddy token gate ──► Ollama
                                (Windows service)     127.0.0.1:11435      127.0.0.1:11434
```

| Hissa | Kaam | PC on hone par kaise chalta hai |
|---|---|---|
| Ollama | Model chalata hai | Boot task (SYSTEM, "At startup") |
| Caddy token gate | Sirf sahi token wali request Ollama tak bhejta hai | `Anvatrix AI Supervisor` task chalu karta hai |
| Anvatrix AI Supervisor | Har 30 second: Caddy band ho to chalu karo, Ollama band ho to boot task chalao | Task (SYSTEM, "At startup") |
| cloudflared | PC ko internet par ek pakke `https` URL se jodta hai | Windows service (Automatic, crash par restart) |

Script: [`anvatrix-ollama-setup.ps1`](anvatrix-ollama-setup.ps1). Dobara chalana safe hai.

---

## Ek hi baar (saare PCs ke liye)

1. **Cloudflare account** banao (free).
2. **Ek domain Cloudflare par add karo.** Registrar par nameservers Cloudflare wale lagao. Har PC ko is
   domain ka ek subdomain milega, jaise `ollama-sunaar.<domain>`.
   - `anvatrix.org` ko mat hilana; uspar CRM aur email chalte hain. Alag domain lo.
   - Domain ke bina URL har restart par badal jaata hai, aur CRM ko baar-baar update karna padta hai.

---

## Har naye PC par

### 1. Ollama aur model
[ollama.com](https://ollama.com) se Ollama install karo, phir model download karo:
```powershell
ollama pull llama3.1:8b
ollama list
```
Model PC ki RAM/GPU ke hisaab se lo. CRM ke suggestions: `qwen2.5:14b` (best), `llama3.1:8b` (balanced),
`llama3.2:3b` (sabse halka). Chhota model jaldi load hota hai (neeche "Seemayein" dekho).

### 2. Cloudflare me is PC ka tunnel
1. Cloudflare **Zero Trust → Networks → Tunnels** (kuch accounts me *Networks → Connectors*) → **Create a tunnel**
   → **Cloudflared** → naam, jaise `sunaar-ollama-pc`.
2. Environment **Windows** chuno. Jo command dikhe (`cloudflared.exe service install eyJ...`), usme se
   sirf **`eyJ...` wala lamba token** copy karo. Command khud mat chalana; script chalayega.
3. **Public hostname** (naye dashboard me *Published application routes*) add karo:

   | Field | Value |
   |---|---|
   | Subdomain | `ollama-sunaar` (har PC ka alag) |
   | Domain | Aapka Cloudflare domain |
   | Service type | `HTTP` |
   | URL | `127.0.0.1:11435` (`localhost` mat likhna) |

### 3. Script PC par rakho
`anvatrix-ollama-setup.ps1` ko PC par `C:\anvatrix-setup\` folder me save karo. Repo me yeh file
`deploy/ollama/` me hai. Notepad me paste karke save karo to "Save as type" me **All files** chuno.

### 4. Script chalao (Administrator PowerShell)
Start → PowerShell → right click → **Run as administrator**:
```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
& 'C:\anvatrix-setup\anvatrix-ollama-setup.ps1' -TunnelToken 'eyJ...yahan-token...' -WarmupModel 'llama3.1:8b'
```
- Har step `OK` (hara) ya `!!` (peela) dikhata hai. Aakhir me **Access token** print hota hai; use CRM me daalna hai.
- PC par pehle se koi boot-time Ollama task ho (jaise n8n wala), to script usi ko use karta hai aur uski
  settings nahi chhedta. Us haalat me `-WarmupModel` ka koi asar nahi hota.
- Models `C:\Users\<user>\.ollama\models` ke alawa kahin aur hon, to `-ModelsDir 'D:\ollama\models'` jodo.

### 5. CRM me AI agent
| Field | Value |
|---|---|
| Provider | Ollama |
| Server URL | `https://ollama-sunaar.<domain>` |
| Access token | Script ka print kiya token |

**Refresh models** → model chuno → **Test connection** → **Save agent**.

### 6. Restart test (zaroori)
PC restart karo aur **login mat karo**. 3–5 minute ruko, phir CRM me **Test connection** dabao. Pass ho gaya
to setup pakka hai.

### 7. Bijli jaane ke baad PC khud on ho
BIOS/UEFI me **Restore on AC Power Loss** = **Power On** set karo. Naam alag ho sakta hai: *AC Back*,
*After Power Failure*, *State After G3*. Isse bijli aate hi PC on hoga aur sab apne aap chalega.

---

## Jaanch aur dikkat

Commands **Administrator PowerShell** me chalao; `C:\anvatrix-ai` sirf Administrators padh sakte hain.

```powershell
Get-ScheduledTask -TaskName 'Anvatrix AI Supervisor' | Select-Object TaskName, State
Get-Service cloudflared
netstat -ano | findstr LISTENING | findstr ":11434 :11435"
curl.exe -s http://127.0.0.1:11435/api/version
Get-Content C:\anvatrix-ai\logs\supervisor.log -Tail 20
```

| Dikhe | Matlab | Kya karo |
|---|---|---|
| `curl` ka jawab `Unauthorized` | Gate sahi chal raha hai | Kuch nahi |
| `11435` netstat me nahi | Caddy band hai | Supervisor task `Running` hai? Nahi to `Start-ScheduledTask 'Anvatrix AI Supervisor'` |
| `11434` netstat me nahi | Ollama band hai | `C:\anvatrix-ai\logs\ollama-boot.log` dekho |
| CRM: `auth` / 401 | Token galat | Token dekho: `Select-String -Path C:\anvatrix-ai\Caddyfile -Pattern 'Bearer'` |
| CRM: 502 / 530 / 1033 | Tunnel PC tak nahi pahunch raha | `Get-Service cloudflared` Running? Public hostname ka URL `127.0.0.1:11435` hai? |
| CRM: 524 / timeout | Model load hone me 100 second se zyada | 1–2 minute baad dobara; chhota model lo |
| CRM: `llm_resolves_to_private_address` | URL private IP par ja raha hai | Cloudflare hostname use karo, Tailscale/LAN IP nahi |
| CRM Save par "Something went wrong on the server" (purane agent me token daalte waqt) | Backend me 14-Sep-2026 wala fix live nahi hai | Backend deploy karo, tab tak naya agent banao |

**Token badalna:** script `-NewToken` ke saath chalao, phir CRM me naya token daalo.
**Tunnel token badalna:** script naye `-TunnelToken` ke saath dobara chalao.

### Hatana (uninstall)
```powershell
Unregister-ScheduledTask -TaskName 'Anvatrix AI Supervisor' -Confirm:$false
Unregister-ScheduledTask -TaskName 'Anvatrix Ollama Boot' -Confirm:$false -ErrorAction SilentlyContinue
Get-Process caddy -ErrorAction SilentlyContinue | Stop-Process -Force
& "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe" service uninstall
Remove-Item C:\anvatrix-ai -Recurse -Force
```
`Anvatrix Ollama Boot` sirf tab hatao jab script ne hi banaya tha. PC ka apna (jaise n8n wala) boot task mat hatana.

---

## Seemayein (jaankar rakho)

- **PC band = AI reply band.** Customer ko pehle se batao.
- **Cloudflare 100 second me jawab na mile to request kaat deta hai (524).**
- **CRM har request me `keep_alive: 10m` bhejta hai.** 10 minute tak koi message na aaye to Ollama model ko
  memory se utaar deta hai, aur agla pehla reply model load hone tak ruka rehta hai. 7–8B model kuch second me
  load hota hai; 30B model 1–4 minute le sakta hai, aur tab pehla reply 100 second ki limit me atak sakta hai.
- **CRM `num_ctx 8192` bhejta hai.** Script ka boot task Ollama ko bhi 8192 par chalata hai. Jis PC par
  Ollama kisi aur kaam (jaise n8n, 32k context) ke liye set hai, wahan context badalne par model reload
  ho sakta hai aur dono kaam slow ho sakte hain.
- **Quick tunnel (`trycloudflare.com`) sirf test ke liye hai.** URL har baar badalta hai aur window band hote hi tunnel band.

---

## AI agent se poora kaam karwana ho

[`AGENT-PROMPT.md`](AGENT-PROMPT.md) poora copy karke Ollama wale PC par AI agent (jaise Claude Code,
Administrator PowerShell access ke saath) ko do. Prompt me script poora andar hai, isliye us PC par CRM ka
code hona zaroori nahi. Agent pehle PC ki haalat dekhta hai, script banata aur chalata hai, har cheez verify
karta hai, aur Hinglish me report deta hai. Existing Ollama/n8n settings aur Tailscale ko haath nahi lagata.

Script badlo to `AGENT-PROMPT.md` ke andar wala script bhi same rakho.
