# Install everything on Windows: tray app (starts at login), status line, claude-acc, skill.
# Safe to re-run. Run from PowerShell in the repo folder:
#   powershell -ExecutionPolicy Bypass -File windows\install.ps1
# Needs: Git for Windows (Git Bash), jq, Claude Code. Developer Mode is needed for claude-acc.
$ErrorActionPreference = 'Stop'
$Repo   = Split-Path -Parent $PSScriptRoot
$HomeDir = $env:USERPROFILE
$Claude = Join-Path $HomeDir '.claude'
$Data   = Join-Path $HomeDir 'claude-usage-menubar'
$Bin    = Join-Path $HomeDir '.local\bin'

function Say($m) { Write-Host "* $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "! $m" -ForegroundColor Yellow }

# --- prerequisites
$bash = @($env:CLAUDE_CODE_GIT_BASH_PATH, "$env:ProgramFiles\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe") |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $bash) { throw 'Git for Windows not found. Install it: winget install Git.Git' }
if (-not (Get-Command jq -ErrorAction SilentlyContinue)) {
    Say 'installing jq (status line needs it)'
    winget install --id jqlang.jq -e --accept-source-agreements --accept-package-agreements | Out-Null
    Warn 'jq installed; open a new terminal afterwards so it is on PATH'
}
if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { Warn 'Claude Code not on PATH yet. Install it, then log in with: claude' }
$dev = 0
try { $dev = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock').AllowDevelopmentWithoutDevLicense } catch { }
if ($dev -ne 1) { Warn 'Developer Mode is off. claude-acc needs it for shared history: Settings > System > For developers > Developer Mode' }

# --- files
New-Item -ItemType Directory -Force -Path $Claude, $Data, $Bin, (Join-Path $Claude 'skills') | Out-Null
Say 'status line, claude-acc, skill'
$sl = Join-Path $Claude 'statusline.sh'
if ((Test-Path $sl) -and ((Get-FileHash $sl).Hash -ne (Get-FileHash "$Repo\shared\statusline.sh").Hash)) {
    Copy-Item $sl "$sl.bak-$(Get-Date -Format yyyyMMdd-HHmmss)"
}
Copy-Item "$Repo\shared\statusline.sh" $sl -Force
Copy-Item "$Repo\shared\claude-acc" (Join-Path $Bin 'claude-acc') -Force
$skill = Join-Path $Claude 'skills\terminal-statusline'
if (Test-Path $skill) { Remove-Item $skill -Recurse -Force }
Copy-Item "$Repo\skills\terminal-statusline" $skill -Recurse
Copy-Item "$Repo\windows\ClaudeUsageTray.ps1" (Join-Path $Data 'ClaudeUsageTray.ps1') -Force

# --- point Claude Code at the status line. Absolute forward-slash paths work whether Claude Code
#     runs the command through Git Bash or cmd.
$settingsFile = Join-Path $Claude 'settings.json'
$settings = if (Test-Path $settingsFile) { Get-Content -Raw $settingsFile | ConvertFrom-Json } else { [pscustomobject]@{} }
$cmd = '"' + ($bash -replace '\\', '/') + '" ' + ($sl -replace '\\', '/')
$settings | Add-Member -NotePropertyName statusLine -NotePropertyValue ([pscustomobject]@{ type = 'command'; command = $cmd; padding = 0 }) -Force
$settings | ConvertTo-Json -Depth 20 | Set-Content $settingsFile -Encoding UTF8
Say "statusLine -> $cmd"

# --- ~/.local/bin on the user PATH (claude-acc launchers live there)
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $Bin) {
    [Environment]::SetEnvironmentVariable('Path', "$Bin;$userPath", 'User')
    Warn "added $Bin to your PATH; open a new terminal to use claude-<name>"
}

# --- re-create launchers for accounts that already exist
if (Test-Path (Join-Path $HomeDir '.claude-accounts')) {
    & $bash -lc "'$((Join-Path $Bin 'claude-acc') -replace '\\', '/')' sync" | Out-Null
}

# --- tray app: start now and at every login
Say 'tray app (starts at login)'
$tray = Join-Path $Data 'ClaudeUsageTray.ps1'
$trayArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tray`""
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'Claude Usage Tray.lnk'
$sh = New-Object -ComObject WScript.Shell
$s = $sh.CreateShortcut($lnk)
$s.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$s.Arguments = $trayArgs; $s.WindowStyle = 7; $s.WorkingDirectory = $Data
$s.Save()
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -like '*ClaudeUsageTray.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $trayArgs -WindowStyle Hidden

Write-Host 'Done. Look for the usage number in the system tray (drag it out of the ^ overflow to pin it).' -ForegroundColor Green
Write-Host 'Add accounts from its right-click menu, or in Git Bash: claude-acc add <name>'
