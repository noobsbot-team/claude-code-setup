# Claude usage in the Windows system tray — the Windows twin of macos/menubar.
# Icon: your 5-hour % (coloured at 70/90) with a thin weekly bar under it. Right-click for the menu.
#
# Data, same as the Mac app:
#  - %USERPROFILE%\.claude-accounts\.usage\<account>.json ("main" = plain claude), written by the
#    status line (shared/statusline.sh) from the rate limits Claude Code reports. Free and fresh
#    while you work. Same files as the Mac menu bar app and linux/claude-tray.
#  - Fallback for the main account: GET api.anthropic.com/api/oauth/usage with the token in
#    %USERPROFILE%\.claude\.credentials.json, at most every 5 min and with 429 backoff. The answer
#    is saved into usage\main.json (unless Claude Code wrote something newer).
#  - Today's API-equivalent cost and activity from %USERPROFILE%\.claude\projects\**\*.jsonl.
# All slow work runs in a background runspace; the UI only reads $Shared.
#
# Run:   powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ClaudeUsageTray.ps1
# Test:  $env:CLAUDE_TRAY_TEST=1 to run the data worker once and print the result (no UI).

$Common = @'
$HomeDir     = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$Data        = Join-Path $HomeDir 'claude-usage-menubar'
$AccountsDir = Join-Path $HomeDir '.claude-accounts'
$Projects    = Join-Path (Join-Path $HomeDir '.claude') 'projects'
$Creds       = Join-Path (Join-Path $HomeDir '.claude') '.credentials.json'
$UsageDir    = Join-Path $AccountsDir '.usage'

function From-Unix([double]$t) { [DateTimeOffset]::FromUnixTimeSeconds([int64]$t).LocalDateTime }

function Conv-Window($w) {
    if ($null -eq $w) { return $null }
    $r = $null
    if ([double]$w.resets_at -gt 0) { $r = From-Unix $w.resets_at }
    [pscustomobject]@{ Pct = [int][math]::Round([double]$w.pct); Resets = $r }
}

# .usage\<account>.json: {"updated": epoch, "session": {"pct", "resets_at"}, "weekly": {...},
#   "source": "api" (only for API answers), "live": epoch of the last Claude Code report}
function Read-Feed([string]$path) {
    try { $j = Get-Content -Raw -LiteralPath $path -ErrorAction Stop | ConvertFrom-Json } catch { return $null }
    if (-not $j.updated -or -not $j.session) { return $null }
    $api = $j.source -eq 'api'
    $live = if ($api) { if ($j.live) { From-Unix $j.live } else { $null } } else { From-Unix $j.updated }
    [pscustomobject]@{ Session = Conv-Window $j.session; Weekly = Conv-Window $j.weekly
                       Time = From-Unix $j.updated; Live = $live; Source = $(if ($api) { 'API' } else { 'Claude Code' }) }
}

function Account-Names {
    $n = @('main')
    if (Test-Path $AccountsDir) {
        $n += Get-ChildItem -LiteralPath $AccountsDir -Directory | Where-Object { $_.Name -cmatch '^[a-z0-9][a-z0-9-]{0,19}$' } |
              Sort-Object Name | ForEach-Object { $_.Name }
    }
    $n
}

function Claude-Exe { (Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1).Source }

function Git-Bash {
    $c = @($env:CLAUDE_CODE_GIT_BASH_PATH, (Join-Path $env:ProgramFiles 'Git\bin\bash.exe'),
           (Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe'))
    $c | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}

# Start a tool for an account ('main' = plain ~/.claude). -Wait returns @{Code; Out}.
function Start-Tool([string]$file, [string]$arguments, [string]$account, [switch]$Wait) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $file; $psi.Arguments = $arguments
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables.Remove('CLAUDE_CONFIG_DIR')
    if ($account -and $account -ne 'main') { $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = Join-Path $AccountsDir $account }
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $Wait) { return $p }
    $out = $p.StandardOutput.ReadToEnd() + $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    @{ Code = $p.ExitCode; Out = $out }
}

function Get-Identity([string]$account) {
    $exe = Claude-Exe
    if (-not $exe) { return [pscustomobject]@{ LoggedIn = $false; Email = $null; Plan = $null } }
    $r = Start-Tool $exe 'auth status --json' $account -Wait
    try { $j = $r.Out | ConvertFrom-Json } catch { return [pscustomobject]@{ LoggedIn = $false; Email = $null; Plan = $null } }
    $plan = $null
    if ($j.subscriptionType) { $plan = (Get-Culture).TextInfo.ToTitleCase([string]$j.subscriptionType) }
    [pscustomobject]@{ LoggedIn = [bool]$j.loggedIn; Email = $j.email; Plan = $plan }
}
'@

# ---------------------------------------------------------------- background worker
$Worker = $Common + @'

# $ per million tokens: input, output, cache read. Cache writes: 1.25x input (5 min), 2x (1 h).
# Same table as macos/menubar/stats.swift. Longest matching prefix wins.
$Prices = @(
    @('claude-fable-5-1',10,50,0.25), @('claude-mythos-5-1',10,50,0.25), @('claude-fable-5',10,50,1), @('claude-mythos-5',10,50,1),
    @('claude-opus-5-5',4,20,0.20), @('claude-opus-5',5,25,0.50), @('claude-opus-4',5,25,0.50),
    @('claude-sonnet-5',2,10,0.20), @('claude-sonnet-4',3,15,0.30), @('claude-haiku-5-5',0.10,0.50,0.01), @('claude-haiku-4',1,5,0.10))

function Price([string]$model) {
    $best = $null
    foreach ($p in $Prices) { if ($model.StartsWith($p[0]) -and (-not $best -or $p[0].Length -gt $best[0].Length)) { $best = $p } }
    $best
}

function Family([string]$model) {
    foreach ($f in 'opus','sonnet','haiku','fable','mythos') {
        if ($model -like "*$f*") { if ($f -eq 'mythos') { return 'Fable' } else { return (Get-Culture).TextInfo.ToTitleCase($f) } }
    }
    $null
}

function New-Day { @{ Day = (Get-Date).Date; Cost = 0.0; Turns = 0; Lines = 0; Replies = @{}; Times = New-Object System.Collections.Generic.List[double]; Best = @{}; Offsets = @{} } }
$Day = New-Day

function Num([string]$s, [string]$key) {
    $m = [regex]::Match($s, '"' + $key + '":(\d+)')
    if ($m.Success) { [double]$m.Groups[1].Value } else { 0.0 }
}

function Line-Count($v) { if ([string]::IsNullOrEmpty($v)) { 0 } else { ([string]$v).Split("`n").Count } }

# Counting rules match the Mac app (and CCSwitcher/ccusage): dedup by message.id:requestId keeping
# the largest output, active time = 10-min-gap periods + 2 min each, lines = net added by Write/Edit.
function Parse-Line([string]$line) {
    $isA = $line.Contains('"type":"assistant"'); $isU = $line.Contains('"type":"user"')
    if (-not ($isA -or $isU)) { return }
    $tm = [regex]::Match($line, '"timestamp":"([^"]+)"')
    if (-not $tm.Success) { return }
    $ts = [DateTime]::Parse($tm.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal).ToLocalTime()
    if ($ts -lt $Day.Day) { return }
    $Day.Times.Add(($ts - [DateTime]'1970-01-01').TotalSeconds)
    $mi = $line.IndexOf('"message":{')
    if ($mi -lt 0) { return }

    if (-not $isA) {
        if ($line.Contains('"isMeta":true') -or $line.Contains('"isSidechain":true') -or $line.Contains('"type":"tool_result"')) { return }
        if ($line.IndexOf('"content":"<', $mi) -ge 0 -and $line.IndexOf('"content":"<', $mi) -lt $line.IndexOf('"content":', $mi) + 1) { return }
        $Day.Turns++
        return
    }

    # Lines written: only parse JSON for lines that call Write/Edit.
    if ($line.Contains('"name":"Edit"') -or $line.Contains('"name":"Write"')) {
        try {
            $j = $line | ConvertFrom-Json
            foreach ($b in $j.message.content) {
                if ($b.type -ne 'tool_use') { continue }
                if ($b.name -eq 'Write') { $Day.Lines += Line-Count $b.input.content }
                elseif ($b.name -eq 'Edit') { $Day.Lines += [math]::Max(0, (Line-Count $b.input.new_string) - (Line-Count $b.input.old_string)) }
            }
        } catch { }
    }

    $model = [regex]::Match($line.Substring($mi), '"model":"([^"]+)"').Groups[1].Value
    $p = Price $model
    $ui = $line.LastIndexOf('"usage":{"input_tokens"')
    if (-not $p -or $ui -lt 0) { return }
    $u = $line.Substring($ui)
    $id = [regex]::Match($line.Substring($mi), '"id":"(msg_[^"]+)"').Groups[1].Value
    $rq = [regex]::Match($line.Substring($line.LastIndexOf('"requestId":"') + 1), 'requestId":"([^"]+)"').Groups[1].Value
    $out = Num $u 'output_tokens'
    $w1h = Num $u 'ephemeral_1h_input_tokens'
    $w5m = (Num $u 'cache_creation_input_tokens') - $w1h
    $cost = ((Num $u 'input_tokens') * $p[1] + $out * $p[2] + (Num $u 'cache_read_input_tokens') * $p[3] + $w5m * $p[1] * 1.25 + $w1h * $p[1] * 2) / 1e6
    $key = "${id}:$rq"
    if ($Day.Best.ContainsKey($key)) {
        $old = $Day.Best[$key]
        if ($out -le $old[0]) { return }
        $Day.Cost += $cost - $old[1]
    } else {
        $Day.Cost += $cost
        $f = Family $model
        if ($f) { $Day.Replies[$f] = 1 + [int]$Day.Replies[$f] }
    }
    $Day.Best[$key] = @($out, $cost)
}

function Update-Stats {
    if ((Get-Date).Date -ne $Day.Day) { $script:Day = New-Day }
    if (-not (Test-Path $Projects)) { return }
    foreach ($f in Get-ChildItem -LiteralPath $Projects -Recurse -Filter *.jsonl -File -ErrorAction SilentlyContinue) {
        if ($f.LastWriteTime -lt $Day.Day) { continue }
        $from = [int64]$Day.Offsets[$f.FullName]
        if ($f.Length -le $from) { continue }
        try {
            $fs = [System.IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite')
            $fs.Seek($from, 'Begin') | Out-Null
            $buf = New-Object byte[] ($f.Length - $from)
            $n = $fs.Read($buf, 0, $buf.Length); $fs.Close()
            $last = [Array]::LastIndexOf($buf, [byte]10, $n - 1)
            if ($last -lt 0) { continue }
            $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $last + 1)
            foreach ($line in $text.Split("`n")) { if ($line.Length -gt 2) { Parse-Line $line } }
            $Day.Offsets[$f.FullName] = $from + $last + 1
        } catch { }
    }
}

function Active-Minutes {
    $t = $Day.Times.ToArray(); [Array]::Sort($t)
    if ($t.Count -eq 0) { return 0 }
    $start = $t[0]; $end = $t[0]; $total = 0.0
    for ($i = 1; $i -lt $t.Count; $i++) {
        if ($t[$i] - $end -le 600) { $end = $t[$i] } else { $total += $end - $start + 120; $start = $t[$i]; $end = $t[$i] }
    }
    $total += $end - $start + 120
    [math]::Max(1, [int]($total / 60))
}

function Fetch-Api {
    try { $c = Get-Content -Raw -LiteralPath $Creds -ErrorAction Stop | ConvertFrom-Json } catch { $Shared.Error = 'No token in .credentials.json'; return }
    $tok = if ($c.claudeAiOauth) { $c.claudeAiOauth.accessToken } else { $c.accessToken }
    $h = @{ Authorization = "Bearer $tok"; 'anthropic-beta' = 'oauth-2025-04-20'; Accept = 'application/json'; 'User-Agent' = 'claude-tray/0.1' }
    try {
        $r = Invoke-WebRequest -Uri 'https://api.anthropic.com/api/oauth/usage' -Headers $h -UseBasicParsing -TimeoutSec 15
        $j = $r.Content | ConvertFrom-Json
        $win = {
            param($b)
            if (-not $b) { return $null }
            $reset = $null
            if ($b.resets_at) { $reset = if ($b.resets_at -is [DateTime]) { $b.resets_at.ToLocalTime() } else { [DateTime]::Parse([string]$b.resets_at).ToLocalTime() } }
            [pscustomobject]@{ Pct = [int][math]::Round([double]$b.utilization); Resets = $reset }
        }
        $feed = [pscustomobject]@{ Session = & $win $j.five_hour; Weekly = & $win $j.seven_day; Time = Get-Date; Source = 'API' }
        $Shared.Api = $feed; $Shared.Error = $null; $Shared.Strikes = 0
        Save-ApiFeed 'main' $feed
    } catch {
        $code = 0
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        if ($code -eq 429) {
            $Shared.Strikes++
            $Shared.BlockedUntil = (Get-Date).AddSeconds([math]::Min(600 * [math]::Pow(2, $Shared.Strikes - 1), 3600))
            $Shared.Error = 'Rate-limited by API'
        } elseif ($code -eq 401 -and -not $Shared.Retried) {
            # Let the official CLI refresh the token, then try again once (CCSwitcher's approach).
            $Shared.Retried = $true; Get-Identity 'main' | Out-Null; Fetch-Api; $Shared.Retried = $false; return
        } elseif ($code -eq 401) { $Shared.Error = 'Token expired (open Claude Code to renew)' }
        elseif ($code) { $Shared.Error = "HTTP $code" } else { $Shared.Error = $_.Exception.Message }
    }
}

# Save an API answer into the status line's file, unless Claude Code wrote something newer.
function Save-ApiFeed([string]$name, $f) {
    $path = Join-Path $UsageDir "$name.json"
    $old = Read-Feed $path
    if ($old -and $old.Time -ge $f.Time) { return }
    $unix = { param($d) [int64]([DateTimeOffset]$d).ToUnixTimeSeconds() }
    $blob = { param($w) @{ pct = $(if ($w) { $w.Pct } else { 0 }); resets_at = $(if ($w -and $w.Resets) { & $unix $w.Resets } else { 0 }) } }
    $o = @{ session = & $blob $f.Session; weekly = & $blob $f.Weekly; updated = & $unix $f.Time; source = 'api' }
    if ($old -and $old.Live) { $o.live = & $unix $old.Live }
    New-Item -ItemType Directory -Force -Path $UsageDir | Out-Null
    $o | ConvertTo-Json -Compress | Set-Content -LiteralPath $path -Encoding ASCII
}

function Work-Once {
    $now = Get-Date
    $names = Account-Names
    $feeds = @{}
    foreach ($n in $names) {
        $f = Read-Feed (Join-Path $UsageDir "$n.json")
        if ($f) { $feeds[$n] = $f }
    }
    $Shared.Names = $names; $Shared.Feeds = $feeds

    # API only when the main account's numbers are older than 5 minutes.
    $liveAge = if ($feeds['main']) { ($now - $feeds['main'].Time).TotalSeconds } else { 1e9 }
    $apiAge = ($now - $Shared.LastApi).TotalSeconds
    if ($liveAge -ge 300 -and $apiAge -ge 300 -and $now -ge $Shared.BlockedUntil) { $Shared.LastApi = $now; Fetch-Api }

    if (($now - $Shared.LastStats).TotalSeconds -ge 60) {
        $Shared.LastStats = $now
        Update-Stats
        $Shared.Today = [pscustomobject]@{ Cost = $Day.Cost; Turns = $Day.Turns; Lines = $Day.Lines; Active = Active-Minutes; Replies = $Day.Replies.Clone() }
    }
    if ($Shared.WantIdentities -or ($now - $Shared.LastIdentities).TotalMinutes -ge 30) {
        $Shared.WantIdentities = $false; $Shared.LastIdentities = $now
        $ids = @{}
        foreach ($n in $names) { $ids[$n] = Get-Identity $n }
        $Shared.Identities = $ids
    }
}
'@

$Shared = [hashtable]::Synchronized(@{
    Names = @('main'); Feeds = @{}; Api = $null; Error = $null; Today = $null; Identities = @{}
    LastApi = [DateTime]::MinValue; LastStats = [DateTime]::MinValue; LastIdentities = [DateTime]::MinValue
    BlockedUntil = [DateTime]::MinValue; Strikes = 0; Retried = $false; WantIdentities = $true; Stop = $false
})

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ($env:CLAUDE_TRAY_TEST) {
    . ([scriptblock]::Create($Worker))
    $sw = [Diagnostics.Stopwatch]::StartNew(); Work-Once; $sw.Stop()
    "worker pass: $($sw.ElapsedMilliseconds) ms"
    $Shared.Today | Format-List | Out-String
    foreach ($n in $Shared.Names) { $f = $Shared.Feeds[$n]; "$n : " + $(if ($f) { "5h $($f.Session.Pct)% 7d $($f.Weekly.Pct)% at $($f.Time)" } else { 'no feed' }) }
    foreach ($k in $Shared.Identities.Keys) { "$k identity: loggedIn=$($Shared.Identities[$k].LoggedIn) plan=$($Shared.Identities[$k].Plan)" }
    "api: $($Shared.Api | ConvertTo-Json -Compress)  error: $($Shared.Error)"
    return
}

# One copy only.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\ClaudeUsageTray', [ref]$created)
if (-not $created) { return }

$rs = [runspacefactory]::CreateRunspace(); $rs.Open()
$rs.SessionStateProxy.SetVariable('Shared', $Shared)
$ps = [powershell]::Create(); $ps.Runspace = $rs
[void]$ps.AddScript($Worker + "`nwhile (-not `$Shared.Stop) { try { Work-Once } catch { `$Shared.Error = `$_.Exception.Message }; Start-Sleep -Seconds 15 }")
$handle = $ps.BeginInvoke()

# ---------------------------------------------------------------- UI
. ([scriptblock]::Create($Common))
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -Name Native -Namespace Tray -MemberDefinition '[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);'
[System.Windows.Forms.Application]::EnableVisualStyles()

$SettingsFile = Join-Path $Data 'tray-settings.json'
$Settings = @{ hideEmails = $false }
try { (Get-Content -Raw $SettingsFile | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $Settings[$_.Name] = $_.Value } } catch { }
function Save-Settings { New-Item -ItemType Directory -Force -Path $Data | Out-Null; $Settings | ConvertTo-Json | Set-Content $SettingsFile }

function Mask-Email([string]$e) {
    # Same rule as CCSwitcher's maskedAsEmailAddress: first 3 chars + *@*.tld
    if (-not $e -or -not $Settings.hideEmails) { return $e }
    $at = $e.LastIndexOf('@'); if ($at -le 0) { return $e }
    $local = $e.Substring(0, $at); $domain = $e.Substring($at + 1)
    $vis = $local.Substring(0, [math]::Max(1, [math]::Min(3, $local.Length)))
    $dot = $domain.LastIndexOf('.')
    if ($domain.StartsWith('[') -or $dot -le 0 -or $dot -eq $domain.Length - 1) { return "$vis*@*" }
    "$vis*@*.$($domain.Substring($dot + 1))"
}

function Fmt-Dur([TimeSpan]$t) {
    if ($t.TotalSeconds -le 0) { return 'now' }
    if ($t.Days -gt 0) { return "$($t.Days)d $($t.Hours)h" }
    if ($t.Hours -gt 0) { return "$($t.Hours)h $($t.Minutes.ToString('00'))m" }
    "$([math]::Max(1, $t.Minutes))m"
}
function Fmt-Clock($d) { if (-not $d) { return '' }; if ($d.Date -eq (Get-Date).Date) { $d.ToString('t') } else { $d.ToString('ddd t') } }
function Fmt-Ago($d) { $s = ((Get-Date) - $d).TotalSeconds; if ($s -lt 60) { 'just now' } else { (Fmt-Dur ([TimeSpan]::FromSeconds($s))) + ' ago' } }

# The feed to show for an account: main also has the API result; newest wins.
function Feed-For([string]$n) {
    $f = $Shared.Feeds[$n]
    if ($n -eq 'main' -and $Shared.Api -and (-not $f -or $Shared.Api.Time -gt $f.Time)) { $f = $Shared.Api }
    $f
}

function Heat([int]$p, $normal) {
    if ($p -ge 90) { [System.Drawing.Color]::FromArgb(255, 80, 80) } elseif ($p -ge 70) { [System.Drawing.Color]::FromArgb(255, 165, 40) } else { $normal }
}

$LightTaskbar = $false
try { $LightTaskbar = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize').SystemUsesLightTheme -eq 1 } catch { }
$Fg = if ($LightTaskbar) { [System.Drawing.Color]::Black } else { [System.Drawing.Color]::White }

$script:IconHandle = [IntPtr]::Zero
function Make-Icon($f, [bool]$stale) {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $dim = [System.Drawing.Color]::FromArgb(140, $Fg)
    $text = if ($f -and $f.Session) { [string]$f.Session.Pct } else { '–' }
    $color = if ($stale -or -not $f) { $dim } else { Heat $f.Session.Pct $Fg }
    $px = if ($text.Length -ge 3) { 15 } else { 21 }
    $font = New-Object System.Drawing.Font 'Segoe UI', $px, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $g.DrawString($text, $font, (New-Object System.Drawing.SolidBrush $color), (New-Object System.Drawing.RectangleF 0, -3, 32, 30), $sf)
    if ($f -and $f.Weekly) {   # weekly bar along the bottom
        $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(70, $Fg))), 2, 27, 28, 4)
        $wc = if ($stale) { $dim } else { Heat $f.Weekly.Pct $Fg }
        $g.FillRectangle((New-Object System.Drawing.SolidBrush $wc), 2, 27, [math]::Max(1, [int](28 * $f.Weekly.Pct / 100)), 4)
    }
    $g.Dispose()
    $h = $bmp.GetHicon(); $bmp.Dispose()
    $icon = [System.Drawing.Icon]::FromHandle($h)
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][Tray.Native]::DestroyIcon($script:IconHandle) }
    $script:IconHandle = $h
    $icon
}

$Tray = New-Object System.Windows.Forms.NotifyIcon
$Menu = New-Object System.Windows.Forms.ContextMenuStrip
$Tray.ContextMenuStrip = $Menu
$Tray.Visible = $true
$script:LoginProc = $null; $script:LoginName = $null; $script:Note = $null

# The icon shows the account Claude Code reported for last, i.e. the one you're using
# (API answers don't count, so an idle account checked in the background never takes over).
function Shown-Account {
    $best = 'main'; $bt = [DateTime]::MinValue
    foreach ($n in $Shared.Names) { $f = $Shared.Feeds[$n]; if ($f -and $f.Live -and $f.Live -gt $bt) { $best = $n; $bt = $f.Live } }
    $best
}

function Render-Icon {
    $n = Shown-Account; $f = Feed-For $n
    $stale = (-not $f) -or ((Get-Date) - $f.Time).TotalMinutes -gt 30
    $Tray.Icon = Make-Icon $f $stale
    $tip = if ($f) { "Claude $(if ($n -ne 'main') { "$n " })5h $($f.Session.Pct)% · 7d $($f.Weekly.Pct)%" } else { 'Claude usage: waiting for data' }
    if ($Shared.Today) { $tip += ' · today $' + $Shared.Today.Cost.ToString('0.00') }
    $Tray.Text = $tip.Substring(0, [math]::Min(63, $tip.Length))
}

function Add-Info([string]$text, $color) {
    $i = New-Object System.Windows.Forms.ToolStripMenuItem $text
    $i.Enabled = $false
    if ($color) { $i.ForeColor = $color }
    [void]$Menu.Items.Add($i)
}
# Handlers get the account name from $this.Tag: a GetNewClosure() handler can't see this
# script's functions, so no closures here.
function Add-Action($items, [string]$text, [scriptblock]$action, [bool]$enabled = $true, $tag = $null) {
    $i = New-Object System.Windows.Forms.ToolStripMenuItem $text
    $i.Enabled = $enabled; $i.Tag = $tag
    $i.add_Click($action)
    [void]$items.Add($i)
    $i
}
function Bar([int]$p) { $n = [int][math]::Round($p / 10); ('█' * $n) + ('░' * (10 - $n)) }

function Build-Menu {
    $Menu.Items.Clear()
    foreach ($n in $Shared.Names) {
        $f = Feed-For $n; $id = $Shared.Identities[$n]
        $detail = ''
        if ($id) { $detail = if ($id.LoggedIn) { (@((Mask-Email $id.Email), $id.Plan) | Where-Object { $_ }) -join ' · ' } else { 'not logged in' } }
        if ($script:LoginName -eq $n) { $detail = 'logging in…' }
        $title = $n + $(if ($detail) { "   $detail" } else { '' }) + $(if ($f) { "   used $(Fmt-Ago $f.Time)" } else { '' })
        $head = New-Object System.Windows.Forms.ToolStripMenuItem $title
        $head.Font = New-Object System.Drawing.Font $Menu.Font, ([System.Drawing.FontStyle]::Bold)
        Add-Action $head.DropDownItems 'Open in Terminal' { Open-Account $this.Tag } $true $n | Out-Null
        Add-Action $head.DropDownItems $(if ($id -and -not $id.LoggedIn) { 'Log In…' } else { 'Log In Again…' }) { Login-Account $this.Tag } (-not $script:LoginProc) $n | Out-Null
        $cmd = New-Object System.Windows.Forms.ToolStripMenuItem ("Command: " + $(if ($n -eq 'main') { 'claude' } else { "claude-$n" })); $cmd.Enabled = $false
        [void]$head.DropDownItems.Add($cmd)
        if ($n -ne 'main') {
            [void]$head.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
            Add-Action $head.DropDownItems 'Remove Account…' { Remove-Account $this.Tag } (-not $script:LoginProc) $n | Out-Null
        }
        [void]$Menu.Items.Add($head)
        if ($f -and $f.Session) {
            Add-Info ("  Session 5h  $(Bar $f.Session.Pct)  $($f.Session.Pct)%   resets in $(Fmt-Dur ($f.Session.Resets - (Get-Date))) · $(Fmt-Clock $f.Session.Resets)") (Heat $f.Session.Pct $null)
        }
        if ($f -and $f.Weekly) {
            Add-Info ("  Weekly 7d   $(Bar $f.Weekly.Pct)  $($f.Weekly.Pct)%   resets in $(Fmt-Dur ($f.Weekly.Resets - (Get-Date))) · $(Fmt-Clock $f.Weekly.Resets)") (Heat $f.Weekly.Pct $null)
        }
        if (-not $f) { Add-Info '  No usage yet. Open it and send a message.' }
        [void]$Menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    }

    $t = $Shared.Today
    if ($t) {
        $act = if ($t.Active -ge 60) { "$([int][math]::Floor($t.Active / 60))h $(($t.Active % 60).ToString('00'))m" } else { "$($t.Active)m" }
        Add-Info ('Today · all accounts   $' + $t.Cost.ToString('0.00') + ' API-equivalent') ([System.Drawing.Color]::SeaGreen)
        Add-Info "  $($t.Turns) prompts · $act active · $($t.Lines) lines"
        $rep = ($t.Replies.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ' · '
        if ($rep) { Add-Info "  Replies: $rep" }
        [void]$Menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    }

    $m = Feed-For 'main'
    if ($m) { Add-Info "main: updated $(Fmt-Ago $m.Time) · from $($m.Source)" }
    if ($Shared.BlockedUntil -gt (Get-Date)) { Add-Info "API paused until $(Fmt-Clock $Shared.BlockedUntil) (rate-limited)" }
    elseif ($Shared.Error) { Add-Info $Shared.Error ([System.Drawing.Color]::DarkOrange) }
    if ($script:LoginName) {
        Add-Info "Waiting for browser login: $($script:LoginName)…" ([System.Drawing.Color]::RoyalBlue)
        Add-Action $Menu.Items 'Cancel Login' { if ($script:LoginProc -and -not $script:LoginProc.HasExited) { $script:LoginProc.Kill() } } | Out-Null
    } elseif ($script:Note) { Add-Info $script:Note.Text $(if ($script:Note.Bad) { [System.Drawing.Color]::DarkOrange } else { [System.Drawing.Color]::SeaGreen }) }
    Add-Action $Menu.Items 'Add Account…' { Add-Account } (-not $script:LoginProc) | Out-Null
    [void]$Menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $he = Add-Action $Menu.Items 'Hide Emails' { $Settings.hideEmails = -not $Settings.hideEmails; Save-Settings }
    $he.Checked = [bool]$Settings.hideEmails
    Add-Action $Menu.Items 'Open Usage Page…' { Start-Process 'https://claude.ai/settings/usage' } | Out-Null
    Add-Action $Menu.Items 'Quit' { $Shared.Stop = $true; $Tray.Visible = $false; [System.Windows.Forms.Application]::Exit() } | Out-Null
}

function Open-Account([string]$n) {
    $cmd = if ($n -eq 'main') { 'claude' } else { "claude-$n" }
    if (Get-Command wt.exe -ErrorAction SilentlyContinue) { Start-Process wt.exe -ArgumentList "-d `"$HomeDir`" cmd /k $cmd" }
    else { Start-Process cmd.exe -ArgumentList "/k cd /d `"$HomeDir`" && $cmd" }
}

function Login-Account([string]$n, [string]$email) {
    $exe = Claude-Exe
    if (-not $exe) { $script:Note = @{ Text = 'claude not found on PATH'; Bad = $true }; return }
    $a = 'auth login' + $(if ($email) { " --email $email" } else { '' })
    try { $script:LoginProc = Start-Tool $exe $a $n } catch { $script:Note = @{ Text = 'Could not start claude auth login'; Bad = $true }; return }
    $script:LoginName = $n; $script:LoginStarted = Get-Date; $script:Note = $null
}

function Add-Account {
    $v = [Microsoft.VisualBasic.Interaction]::InputBox(
        "Pick a short name (lowercase letters, digits, -). You'll get claude-<name> that shares all your history. Your browser opens next to sign in.",
        'Add Claude Account', '')
    $name = $v.Trim().ToLower()
    if (-not $name) { return }
    if ($name -notmatch '^[a-z0-9][a-z0-9-]{0,19}$' -or $name -in 'main', 'acc') { $script:Note = @{ Text = 'Name must be lowercase letters, digits or -, up to 20 (not main).'; Bad = $true }; return }
    $email = [Microsoft.VisualBasic.Interaction]::InputBox('Email for this account (optional, pre-fills the login page):', 'Add Claude Account', '').Trim()
    $bash = Git-Bash
    if (-not $bash) { $script:Note = @{ Text = 'Git Bash not found (install Git for Windows)'; Bad = $true }; return }
    $acc = (Join-Path (Join-Path $HomeDir '.local\bin') 'claude-acc') -replace '\\', '/'
    $r = Start-Tool $bash "-lc `"'$acc' add $name`"" 'main' -Wait
    if ($r.Code -ne 0) { $script:Note = @{ Text = ($r.Out -split "`n")[0]; Bad = $true }; return }
    $Shared.WantIdentities = $true
    Login-Account $name $email
}

function Remove-Account([string]$n) {
    $ok = [System.Windows.Forms.MessageBox]::Show("This logs $n out and deletes claude-$n. Shared history and sessions are kept.", "Remove account $n?", 'OKCancel', 'Warning')
    if ($ok -ne 'OK') { return }
    $acc = (Join-Path (Join-Path $HomeDir '.local\bin') 'claude-acc') -replace '\\', '/'
    $r = Start-Tool (Git-Bash) "-lc `"'$acc' rm $n --yes`"" 'main' -Wait
    $script:Note = if ($r.Code -eq 0) { @{ Text = "Removed $n."; Bad = $false } } else { @{ Text = "Could not remove $n."; Bad = $true } }
    $Shared.WantIdentities = $true
}

function Check-Login {
    $p = $script:LoginProc
    if (-not $p) { return }
    if (-not $p.HasExited) {
        if (((Get-Date) - $script:LoginStarted).TotalMinutes -gt 10) { $p.Kill() }   # closed browser tab
        return
    }
    $n = $script:LoginName; $script:LoginProc = $null; $script:LoginName = $null
    if ($p.ExitCode -ne 0) { $script:Note = @{ Text = "Login failed or cancelled for $n."; Bad = $true }; return }
    $id = Get-Identity $n
    $ids = $Shared.Identities.Clone(); $ids[$n] = $id; $Shared.Identities = $ids
    $twin = $ids.Keys | Where-Object { $_ -ne $n -and $ids[$_].Email -and $ids[$_].Email -eq $id.Email } | Select-Object -First 1
    $script:Note = if (-not $id.LoggedIn) { @{ Text = "$n is still not logged in."; Bad = $true } }
                   elseif ($twin) { @{ Text = "$n is the same account as $twin. Log in again with a different one."; Bad = $true } }
                   else { @{ Text = "$n logged in as $(Mask-Email $id.Email)."; Bad = $false } }
}

$Menu.add_Opening({ Build-Menu })
$Tray.add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { $Menu.Show([System.Windows.Forms.Cursor]::Position) } })

$Timer = New-Object System.Windows.Forms.Timer
$Timer.Interval = 5000
$Timer.add_Tick({ Check-Login; Render-Icon })
$Timer.Start()
Render-Icon

[System.Windows.Forms.Application]::Run()
$Timer.Stop(); $Shared.Stop = $true; $Tray.Dispose()
$ps.Stop(); $rs.Close()
