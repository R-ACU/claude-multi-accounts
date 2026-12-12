# claude-multi-accounts: pick which Claude account `claude` starts with, and see each account's live usage.
# Called by the `claude` function in your PowerShell profiles and ~/.bashrc, and the `claude` doskey macro in CMD.
# All arguments pass through to Claude Code unchanged, e.g. `claude --resume`.
#
# This file is ASCII on purpose: Windows PowerShell 5.1 reads BOM-less scripts as ANSI,
# so every special character is built with [char].

$ErrorActionPreference = 'Stop'
$Version = '0.1.0'

# ---------------------------------------------------------------- paths
$HomeDir   = if ($env:CLAUDE_ACCOUNTS_HOME) { $env:CLAUDE_ACCOUNTS_HOME } else { $env:USERPROFILE }
$MainDir   = Join-Path $HomeDir '.claude'
$StatePath = if ($env:CLAUDE_ACCOUNTS_STATE) { $env:CLAUDE_ACCOUNTS_STATE } else { Join-Path $HomeDir '.claude-multi-accounts.json' }
$SharedDirs  = 'agents', 'skills', 'commands', 'plugins', 'projects'
$SharedFiles = 'CLAUDE.md', 'settings.json', 'keybindings.json'

$ClientId = '9d1c250a-e61b-44d9-88ed-5944d1962f5e'          # Claude Code's public OAuth client
$TokenUrl = 'https://platform.claude.com/v1/oauth/token'
$UsageUrl = 'https://api.anthropic.com/api/oauth/usage'
$ProfileUrl = 'https://api.anthropic.com/api/oauth/profile'

# ---------------------------------------------------------------- look
$E = [char]27
$C = @{
    orange = "$E[38;2;217;119;87m"; white = "$E[38;2;236;236;236m"; grey = "$E[38;2;125;125;125m"
    dark = "$E[38;2;72;72;72m"; track = "$E[38;2;58;58;58m"; red = "$E[38;2;224;108;117m"
    amber = "$E[38;2;229;192;123m"; green = "$E[38;2;134;190;120m"; bold = "$E[1m"; off = "$E[0m"
}
$G = @{
    star = [string][char]0x273B; arrow = $(if ($env:WT_SESSION) { [string][char]0x276F } else { '>' }); up = [string][char]0x2191; down = [string][char]0x2193
    dot = [string][char]0x00B7; ell = [string][char]0x2026; caret = '_'
    heavy = [string][char]0x2501; light = [string][char]0x2500; bullet = [string][char]0x25CF
    tl = [string][char]0x256D; tr = [string][char]0x256E; bl = [string][char]0x2570; br = [string][char]0x256F; v = [string][char]0x2502
}

function Test-SameDir($a, $b) { ([string]$a).TrimEnd('\', '/') -eq ([string]$b).TrimEnd('\', '/') }

function Find-Claude {
    if ($env:CLAUDE_ACCOUNTS_CLAUDE) { return $env:CLAUDE_ACCOUNTS_CLAUDE }
    $c = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    foreach ($p in (Join-Path $env:USERPROFILE '.local\bin\claude.exe'), (Join-Path $env:APPDATA 'npm\claude.cmd')) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

# ---------------------------------------------------------------- account files
function Get-ConfigJsonPath($dir) {
    if (Test-SameDir $dir $MainDir) { Join-Path $HomeDir '.claude.json' } else { Join-Path $dir '.claude.json' }
}

function Read-Creds($dir) {
    $p = Join-Path $dir '.credentials.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json).claudeAiOauth } catch { return $null }
}

# The email lives in .claude.json, which can be large; a regex is much faster than parsing it.
function Read-Email($dir) {
    $p = Get-ConfigJsonPath $dir
    if (-not (Test-Path -LiteralPath $p)) { return '' }
    try {
        $t = [IO.File]::ReadAllText($p)
        $m = [regex]::Match($t, '"oauthAccount"\s*:\s*\{[^{}]*?"emailAddress"\s*:\s*"([^"]+)"')
        if ($m.Success) { return $m.Groups[1].Value }
    } catch {}
    return ''
}

function Get-ExpiresAt($creds) {
    if (-not $creds -or -not $creds.expiresAt) { return [DateTimeOffset]::MinValue }
    return [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$creds.expiresAt)
}

function Test-TokenFresh($creds) {
    $creds -and $creds.accessToken -and ((Get-ExpiresAt $creds) -gt [DateTimeOffset]::UtcNow.AddMinutes(2))
}

# Every sign-in ends on a fixed date, about four weeks after it. Claude Code keeps it in
# refreshTokenExpiresAt, never moves it later on a renewal, and counts the account as signed out then.
function Get-SignInEnd($creds) {
    if (-not $creds -or -not $creds.refreshTokenExpiresAt) { return $null }
    try { return [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$creds.refreshTokenExpiresAt) } catch { return $null }
}

function Test-SignedIn($creds) {
    $end = Get-SignInEnd $creds
    return [bool]($creds -and $creds.refreshToken -and -not ($end -and $end -le [DateTimeOffset]::UtcNow))
}

# ---------------------------------------------------------------- state
function ConvertTo-Hash($o) {
    $h = [ordered]@{}
    if ($o) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}

function Save-State {
    $out = [ordered]@{ version = 1; last = $script:State.last; accounts = @() }
    foreach ($a in $script:Accounts) {
        $o = [ordered]@{}
        foreach ($k in 'dir', 'name', 'email', 'shared', 'plan', 'paid', 'five', 'fiveReset', 'week', 'weekReset', 'subStart', 'checkedAt') { $o[$k] = $a[$k] }
        $out.accounts += $o
    }
    $json = $out | ConvertTo-Json -Depth 5
    $tmp = "$StatePath.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
    if (Test-Path -LiteralPath $StatePath) { [IO.File]::Replace($tmp, $StatePath, [NullString]::Value) } else { [IO.File]::Move($tmp, $StatePath) }
}

function New-Account($dir, $shared) {
    [ordered]@{ dir = $dir; name = ''; email = (Read-Email $dir); shared = [bool]$shared; plan = ''; paid = $false
                five = $null; fiveReset = $null; week = $null; weekReset = $null; subStart = $null; checkedAt = $null }
}

# First run: pick up every Claude config folder that is already signed in.
function Find-ExistingAccounts {
    $found = @()
    $c = Read-Creds $MainDir
    if (($c -and $c.refreshToken) -or (Read-Email $MainDir)) { $found += New-Account $MainDir $false }
    Get-ChildItem -LiteralPath $HomeDir -Directory -Force -Filter '.claude-*' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        $cr = Read-Creds $_.FullName
        if ($cr -and $cr.refreshToken) {
            $skills = Get-Item -LiteralPath (Join-Path $_.FullName 'skills') -Force -ErrorAction SilentlyContinue
            $shared = [bool]($skills -and ($skills.Attributes -band [IO.FileAttributes]::ReparsePoint))
            $found += New-Account $_.FullName $shared
        }
    }
    return $found
}

function Import-State {
    $script:State = [ordered]@{ last = '' }
    $script:Accounts = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $StatePath) {
        try {
            $raw = [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json
            $script:State.last = [string]$raw.last
            foreach ($a in @($raw.accounts)) {
                if (-not $a -or -not $a.dir) { continue }
                $h = ConvertTo-Hash $a
                foreach ($k in 'fiveReset', 'weekReset', 'subStart', 'checkedAt') { $h[$k] = ConvertTo-Iso $h[$k] }
                [void]$script:Accounts.Add($h)
            }
            return
        } catch {
            # Unreadable list: keep a copy instead of silently overwriting it.
            Copy-Item -LiteralPath $StatePath -Destination "$StatePath.bak" -Force
        }
    }
    foreach ($a in (Find-ExistingAccounts)) { [void]$script:Accounts.Add($a) }
    Save-State
}

# ---------------------------------------------------------------- shared settings
# Every account gets its own sign-in, but skills, agents, plugins, projects (history, memory),
# CLAUDE.md and settings are shared with ~/.claude: folders by junction, files by hard link.
function Set-HardLink($target, $link) {
    try { New-Item -ItemType HardLink -Path $link -Target $target -ErrorAction Stop | Out-Null }
    catch { Copy-Item -LiteralPath $target -Destination $link -Force }
}

function Initialize-Shared($dir) {
    foreach ($d in $SharedDirs) {
        $src = Join-Path $MainDir $d; $dst = Join-Path $dir $d
        if (-not (Test-Path -LiteralPath $src)) { New-Item -ItemType Directory -Path $src -Force | Out-Null }
        if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Junction -Path $dst -Target $src | Out-Null }
    }
    $settings = Join-Path $MainDir 'settings.json'
    if (-not (Test-Path -LiteralPath $settings)) { [IO.File]::WriteAllText($settings, "{}`n") }
    Sync-Shared $dir
}

# Claude sometimes rewrites a file by renaming a new one over it, which silently breaks the hard link.
# Same size and time means still linked (or identical); otherwise the newer copy wins and is relinked.
function Sync-Shared($dir) {
    foreach ($f in $SharedFiles) {
        $main = Join-Path $MainDir $f; $mine = Join-Path $dir $f
        $a = Get-Item -LiteralPath $main -Force -ErrorAction SilentlyContinue
        $b = Get-Item -LiteralPath $mine -Force -ErrorAction SilentlyContinue
        try {
            if ($a -and -not $b) { Set-HardLink $main $mine }
            elseif ($b -and -not $a) { Move-Item -LiteralPath $mine -Destination $main; Set-HardLink $main $mine }
            elseif ($a -and $b -and ($a.Length -ne $b.Length -or $a.LastWriteTimeUtc -ne $b.LastWriteTimeUtc)) {
                if ($b.LastWriteTimeUtc -gt $a.LastWriteTimeUtc) { Copy-Item -LiteralPath $mine -Destination $main -Force }
                Remove-Item -LiteralPath $mine -Force
                Set-HardLink $main $mine
            }
        } catch {}
    }
}

# Deletes a folder this script created. Never follows junctions: a junction is removed as a link,
# so the shared folders it points to stay untouched.
function Remove-Tree($path) {
    foreach ($c in @(Get-ChildItem -LiteralPath $path -Force)) {
        if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($c.PSIsContainer) { [IO.Directory]::Delete($c.FullName) } else { [IO.File]::Delete($c.FullName) }
        } elseif ($c.PSIsContainer) { Remove-Tree $c.FullName }
        else { $c.Attributes = 'Normal'; [IO.File]::Delete($c.FullName) }
    }
    [IO.Directory]::Delete($path)
}

# ---------------------------------------------------------------- live data
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromSeconds(8)
# Token renewals get more time. Once Anthropic has answered, the old refresh token is spent, so giving
# up early on our side would throw away the only one that still works.
$TokenHttp = New-Object System.Net.Http.HttpClient
$TokenHttp.Timeout = [TimeSpan]::FromSeconds(30)
$UserAgent = "claude-multi-accounts/$Version"

function Send-Get($url, $token) {
    $m = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Get), $url
    [void]$m.Headers.TryAddWithoutValidation('Authorization', "Bearer $token")
    [void]$m.Headers.TryAddWithoutValidation('anthropic-beta', 'oauth-2025-04-20')
    [void]$m.Headers.TryAddWithoutValidation('User-Agent', $UserAgent)
    [void]$m.Headers.TryAddWithoutValidation('Accept', 'application/json')
    return $Http.SendAsync($m)
}

function Read-Task($task) {
    if ($task.IsFaulted -or $task.IsCanceled) { return $null }
    $r = $task.Result
    if (-not $r.IsSuccessStatusCode) { return $null }
    try { return $r.Content.ReadAsStringAsync().Result | ConvertFrom-Json } catch { return $null }
}

# Claude Code guards token refreshes with two lock folders (proper-lockfile). We take the same ones,
# so a refresh here can never race a running Claude session on the same account.
function Enter-Lock($path, [int]$tries) {
    for ($i = 0; $i -lt $tries; $i++) {
        try { [void](New-Item -ItemType Directory -Path $path -ErrorAction Stop); return $true }
        catch { if ($i -lt $tries - 1) { Start-Sleep -Milliseconds 100 } }
    }
    return $false
}
function Exit-Lock($path) { try { [IO.Directory]::Delete($path) } catch {} }

function Start-Refresh($a) {
    $lock = Join-Path $a.dir '.oauth_refresh.lock'
    if (-not (Enter-Lock $lock 1)) { return $false }          # Claude is refreshing right now
    $a._lock = $lock
    $creds = Read-Creds $a.dir
    if (Test-TokenFresh $creds) { Exit-Lock $lock; $a._lock = $null; Start-Fetch $a $creds.accessToken; return $true }
    if (-not $creds -or -not $creds.refreshToken) { Exit-Lock $lock; $a._lock = $null; return $false }
    $body = @{ grant_type = 'refresh_token'; refresh_token = $creds.refreshToken; client_id = $ClientId
               scope = (@($creds.scopes) -join ' ') } | ConvertTo-Json -Compress
    $m = New-Object System.Net.Http.HttpRequestMessage ([System.Net.Http.HttpMethod]::Post), $TokenUrl
    $m.Content = New-Object System.Net.Http.StringContent $body, ([Text.Encoding]::UTF8), 'application/json'
    [void]$m.Headers.TryAddWithoutValidation('User-Agent', $UserAgent)
    $a._refresh = $TokenHttp.SendAsync($m)
    $a._phase = 'refresh'
    return $true
}

# Writes new tokens into .credentials.json, changing only the three token fields in claudeAiOauth.
function Write-Tokens($dir, $access, $refresh, [int64]$expiresAt, [int64]$endAt = 0) {
    $path = Join-Path $dir '.credentials.json'
    $lock = Join-Path $dir '.storage-write.lock'
    # Claude Code holds this lock for a moment only. Still taken after 3 s means a leftover lock, and
    # writing anyway beats losing the new tokens: the old refresh token no longer works.
    $locked = Enter-Lock $lock 30
    try {
        $t = [IO.File]::ReadAllText($path)
        $start = $t.IndexOf('"claudeAiOauth"')
        if ($start -lt 0) { return $false }
        $open = $t.IndexOf('{', $start); $depth = 0; $inStr = $false; $end = -1
        for ($i = $open; $i -lt $t.Length; $i++) {
            $ch = $t[$i]
            if ($inStr) { if ($ch -eq '\') { $i++ } elseif ($ch -eq '"') { $inStr = $false } }
            elseif ($ch -eq '"') { $inStr = $true }
            elseif ($ch -eq '{') { $depth++ }
            elseif ($ch -eq '}') { $depth--; if ($depth -eq 0) { $end = $i; break } }
        }
        if ($end -lt 0) { return $false }
        $obj = $t.Substring($open, $end - $open + 1)
        $new = [regex]::Replace($obj, '"accessToken"\s*:\s*"[^"]*"', ('"accessToken":"' + $access + '"'))
        $new = [regex]::Replace($new, '"refreshToken"\s*:\s*"[^"]*"', ('"refreshToken":"' + $refresh + '"'))
        $new = [regex]::Replace($new, '"expiresAt"\s*:\s*\d+', ('"expiresAt":' + $expiresAt))
        # Like Claude Code: the sign-in end can only move earlier, never later.
        $m = [regex]::Match($new, '"refreshTokenExpiresAt"\s*:\s*(\d+)')
        if ($endAt -gt 0 -and $m.Success -and [int64]$m.Groups[1].Value -gt $endAt) {
            $new = $new.Remove($m.Index, $m.Length).Insert($m.Index, '"refreshTokenExpiresAt":' + $endAt)
        }
        $out = $t.Substring(0, $open) + $new + $t.Substring($end + 1)
        $tmp = "$path.claude-multi-accounts.tmp"
        [IO.File]::WriteAllText($tmp, $out, (New-Object Text.UTF8Encoding $false))
        [IO.File]::Replace($tmp, $path, [NullString]::Value)
        return $true
    } catch { return $false }
    finally { if ($locked) { Exit-Lock $lock } }
}

function Start-Fetch($a, $token) {
    $a._usage = Send-Get $UsageUrl $token
    $a._profile = Send-Get $ProfileUrl $token
    $a._phase = 'fetch'
}

function Start-Live($a) {
    $a._phase = 'idle'; $a.live = 'loading'; $a.usageStale = $false
    $creds = Read-Creds $a.dir
    $a.signedIn = Test-SignedIn $creds
    $a._end = Get-SignInEnd $creds
    if (-not $a.signedIn) { $a.live = 'out'; return }
    $mail = Read-Email $a.dir
    if ($mail -and -not $a.email) { $a.email = $mail }
    $a.wrong = [bool]($mail -and $a.email -and $mail -ne $a.email)
    # The usage endpoint rate-limits (HTTP 429). Opening several terminals in a row reuses the last answer.
    $at = Get-Time $a.checkedAt
    if ($at -and ([DateTimeOffset]::UtcNow - $at).TotalSeconds -lt 120 -and $a.plan) { $a.live = 'live'; return }
    if (Test-TokenFresh $creds) { Start-Fetch $a $creds.accessToken }
    elseif (-not (Start-Refresh $a)) { $a.live = 'failed' }
}

function Get-PlanName($p) {
    $o = $p.organization; $acc = $p.account
    if ($o.plan_display_name) { return [string]$o.plan_display_name }
    if ([string]$o.rate_limit_tier -match 'max_(\d+)x') { return "Max $($Matches[1])x" }
    $type = [string]$o.organization_type
    if ($type -match 'enterprise') { return 'Enterprise' }
    if ($type -match 'team') { return 'Team' }
    if ($acc.has_claude_max -or $type -match 'max') { return 'Max' }
    if ($acc.has_claude_pro -or $type -match 'pro') { return 'Pro' }
    return 'Free'
}

# PowerShell 7 turns ISO strings from JSON into [datetime], 5.1 leaves them as text: accept both.
function Get-Time($v) {
    if ($null -eq $v -or $v -eq '') { return $null }
    if ($v -is [DateTimeOffset]) { return $v }
    if ($v -is [datetime]) { return [DateTimeOffset]$v }
    try { return [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
}
function ConvertTo-Iso($v) { $t = Get-Time $v; if ($t) { $t.ToString('o') } else { $null } }

# Advances every account's network work by one step. Returns $true when something changed.
function Update-Live {
    $changed = $false
    foreach ($a in $script:Accounts) {
        if ($a._phase -eq 'refresh' -and $a._refresh.IsCompleted) {
            $r = Read-Task $a._refresh; $a._refresh = $null
            $ok = $false
            if ($r -and $r.access_token) {
                $refresh = if ($r.refresh_token) { [string]$r.refresh_token } else { [string](Read-Creds $a.dir).refreshToken }
                $exp = [DateTimeOffset]::UtcNow.AddSeconds([double]$r.expires_in).ToUnixTimeMilliseconds()
                $end = if ($r.refresh_token_expires_in) { [DateTimeOffset]::UtcNow.AddSeconds([double]$r.refresh_token_expires_in).ToUnixTimeMilliseconds() } else { 0 }
                $ok = Write-Tokens $a.dir ([string]$r.access_token) $refresh $exp $end
            }
            Exit-Lock $a._lock; $a._lock = $null
            if ($ok) { Start-Fetch $a ([string]$r.access_token) } else { $a._phase = 'idle'; $a.live = 'failed'; $changed = $true }
        }
        if ($a._phase -eq 'fetch' -and $a._usage.IsCompleted -and $a._profile.IsCompleted) {
            $u = Read-Task $a._usage; $p = Read-Task $a._profile
            $a._usage = $null; $a._profile = $null; $a._phase = 'idle'
            if ($p) {
                $a.plan = Get-PlanName $p
                if ($a.plan -ne 'Free') { $a.paid = $true }
                if ($p.account.email) { $a.email = [string]$p.account.email }
                # Anthropic gives no renewal date, only when the subscription started; the card counts on from it monthly.
                $o = $p.organization
                $a.subStart = if ($a.plan -ne 'Free' -and $o.subscription_created_at -and ([string]$o.subscription_status -match '^(active|trialing)$')) { ConvertTo-Iso $o.subscription_created_at } else { $null }
            }
            $a.usageStale = -not $u
            if ($u) {
                # No five_hour block means this plan has no 5-hour window (Ultra), so no 5h bar either.
                $a.five = if ($u.five_hour) { [double]$u.five_hour.utilization } else { $null }
                $a.fiveReset = if ($u.five_hour) { ConvertTo-Iso $u.five_hour.resets_at } else { $null }
                $a.week = if ($u.seven_day) { [double]$u.seven_day.utilization } else { 0 }
                $a.weekReset = if ($u.seven_day) { ConvertTo-Iso $u.seven_day.resets_at } else { $null }
            }
            if ($u) { $a.checkedAt = [DateTimeOffset]::UtcNow.ToString('o') }
            $a.live = if ($p -or $u) { 'live' } else { 'failed' }
            $changed = $true
        }
    }
    return $changed
}

# A renewal that has gone out must be saved before the script moves on. Anthropic retires the old
# refresh token as soon as it answers, so a dropped answer leaves a dead token in .credentials.json
# and Claude Code signs the account out the next time it renews it.
function Complete-Refreshes {
    $pending = @($script:Accounts | Where-Object { $_._phase -eq 'refresh' -and $_._refresh })
    if (-not $pending.Count) { return }
    $tasks = [System.Threading.Tasks.Task[]]@($pending | ForEach-Object { $_._refresh })
    try { [void][System.Threading.Tasks.Task]::WaitAll($tasks, 35000) } catch {}
    [void](Update-Live)
}

function Stop-Live {
    Complete-Refreshes
    foreach ($a in $script:Accounts) { if ($a._lock) { Exit-Lock $a._lock; $a._lock = $null } }
}

# ---------------------------------------------------------------- drawing
# A line is a list of (color, text) pieces so it can be cut to the window width without
# breaking escape codes. Wrapped lines would break the in-place redraw.
function New-Line { New-Object System.Collections.ArrayList }
function Add-Piece($line, $color, $text) { [void]$line.Add(@($color, [string]$text)) }

function Format-Line($line) {
    $w = 120
    try { $w = [Console]::WindowWidth } catch {}
    $max = [Math]::Max(10, $w - 1)
    $sb = New-Object Text.StringBuilder; $used = 0
    foreach ($piece in $line) {
        $t = $piece[1]
        if ($used + $t.Length -gt $max) { $t = $t.Substring(0, [Math]::Max(0, $max - $used - 1)) + $G.ell }
        [void]$sb.Append($piece[0]).Append($t).Append($C.off)
        $used += $t.Length
        if ($used -ge $max) { break }
    }
    return $sb.ToString() + "$E[K"
}

function Get-Effective($value, $reset) {
    if ($null -eq $value) { return $null }
    if ($reset) {
        $t = Get-Time $reset
        if ($t -and $t -lt [DateTimeOffset]::Now) { return 0 }
    }
    return [double]$value
}

function Format-When($iso) {
    $t = Get-Time $iso
    if (-not $t) { return '' }
    $t = $t.ToLocalTime().AddSeconds(30)          # resets come as 03:59:59.9, show them as 04:00
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($t.Date -eq [DateTime]::Today) { return $t.ToString('HH:mm', $inv) }
    if ($t.Date -eq [DateTime]::Today.AddDays(1) -and ($t - [DateTimeOffset]::Now).TotalHours -lt 12) { return $t.ToString('HH:mm', $inv) }
    return $t.ToString('ddd HH:mm', $inv)
}

function Format-Age($iso) {
    $t = Get-Time $iso
    if (-not $t) { return '' }
    $s = ([DateTimeOffset]::UtcNow - $t).TotalMinutes
    if ($s -lt 60) { return "$([int][Math]::Max(1, $s))m ago" }
    if ($s -lt 2880) { return "$([int]($s / 60))h ago" }
    return "$([int]($s / 1440))d ago"
}

function Add-Line($line, $pct, $sel, $stale, [int]$width) {
    $fill = [int][Math]::Round([Math]::Min(100, [Math]::Max(0, $pct)) * $width / 100)
    if ($pct -gt 0 -and $fill -eq 0) { $fill = 1 }
    $col = if ($stale) { $C.dark } elseif ($pct -ge 100) { $C.red } elseif ($pct -ge 80) { $C.amber } elseif ($sel) { $C.orange } else { $C.grey }
    Add-Piece $line $col ($G.heavy * $fill)
    Add-Piece $line $C.track ($G.light * ($width - $fill))
    Add-Piece $line $col (('{0,5}%' -f [int][Math]::Round($pct)))
}

function Get-ResetNote($a, $five, $week) {
    if ($a.live -eq 'failed' -or $a.usageStale) { if ($a.checkedAt) { return "as of $(Format-Age $a.checkedAt)" } }
    return ''
}

# The next monthly renewal, counted on from the day the subscription started. A start on the 31st
# renews on the last day of shorter months, the way Stripe bills. Returns $null without a start.
function Get-Renewal($iso) {
    $t = Get-Time $iso
    if (-not $t) { return $null }
    $t = $t.ToLocalTime(); $now = [DateTimeOffset]::Now
    for ($k = 1; $k -le 1200; $k++) {
        $m = $t.AddMonths($k)
        $day = [Math]::Min($t.Day, [DateTime]::DaysInMonth($m.Year, $m.Month))
        $c = [DateTimeOffset](New-Object DateTime ($m.Year, $m.Month, $day, $t.Hour, $t.Minute, $t.Second, [DateTimeKind]::Local))
        if ($c -gt $now) { return $c }
    }
    return $null
}

# Small in the bottom right of the card frame, opposite the sign-in end at the top: "renews Dec 19".
function Get-RenewNote($a) {
    if ($a.live -eq 'out' -or $a.plan -eq 'Free') { return $null }
    $r = Get-Renewal $a.subStart
    if (-not $r) { return $null }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $d = ($r.LocalDateTime.Date - [DateTime]::Today).Days
    $txt = if ($d -le 0) { 'today' } elseif ($d -eq 1) { 'tomorrow' } else { $r.ToString('MMM d', $inv) }
    return " renews $txt "
}

# In its last 7 days a sign-in shows when it ends, small in the top right of the card frame
# ("sign-in 5d"), amber from the day before. Returns $null outside that window.
function Get-EndNote($a) {
    if (-not $a._end -or $a.live -eq 'out') { return $null }
    $left = $a._end - [DateTimeOffset]::Now
    if ($left.TotalSeconds -le 0) { return $null }
    $days = ($a._end.ToLocalTime().Date - [DateTime]::Today).Days
    if ($days -gt 7) { return $null }
    $txt = if ($days -ge 1) { "$($days)d" } else { "$([int][Math]::Max(1, [Math]::Ceiling($left.TotalHours)))h" }
    return @{ text = " sign-in $txt "; urgent = ($days -le 1) }
}

# Every account is a card: a rounded frame, plan and note in the head, one thin line per limit.
# The selected card gets an orange frame. Returns a list of lines.
function Get-Rows($i, $sel) {
    $a = $script:Accounts[$i]
    $w = 64
    $bc = if ($sel) { $C.orange } else { $C.track }
    $plan = if ($a.plan) { $a.plan } elseif ($a.live -eq 'loading') { '' } else { '?' }
    $stale = ($a.live -eq 'failed' -or $a.usageStale)
    $five = Get-Effective $a.five $a.fiveReset
    $week = Get-Effective $a.week $a.weekReset
    $note = Get-ResetNote $a $five $week
    $lines = New-Object System.Collections.ArrayList

    $t = New-Line
    $end = Get-EndNote $a
    if ($end) {
        Add-Piece $t $bc ('  ' + $G.tl + ($G.light * ($w - 4 - $end.text.Length)))
        Add-Piece $t $(if ($end.urgent) { $C.amber } else { $C.grey }) $end.text
        Add-Piece $t $bc (($G.light * 2) + $G.tr)
    } else { Add-Piece $t $bc ('  ' + $G.tl + ($G.light * ($w - 2)) + $G.tr) }
    [void]$lines.Add($t)
    $editing = ($script:Edit -eq $i)
    $title = if ($editing) { "$($i + 1)  $($script:EditText)$($G.caret)" } elseif ($a.name) { "$($i + 1)  $($a.name)" } else { "$($i + 1)  $plan" }
    $planAfter = if (($a.name -or $editing) -and $plan) { "  $plan" } else { '' }
    $head = $title + $planAfter
    if ($script:ShowEmails -and $a.email) { $head += "  $($a.email)" }
    $room = $w - 4 - $head.Length
    if ($note.Length -gt $room - 1) { $note = '' }
    $h = New-Line; Add-Piece $h $bc "  $($G.v) "
    Add-Piece $h $(if ($sel) { $C.white + $C.bold } else { $C.grey }) $title
    if ($planAfter) { Add-Piece $h $(if ($sel) { $C.orange } else { $C.dark }) $planAfter }
    if ($script:ShowEmails -and $a.email) { Add-Piece $h $C.dark "  $($a.email)" }
    Add-Piece $h $(if ($stale) { $C.dark } else { $C.grey }) ($note.PadLeft([Math]::Max(0, $room)))
    Add-Piece $h $bc " $($G.v)"; [void]$lines.Add($h)

    $msg = $null; $msgCol = $C.grey
    if ($a.live -eq 'out') { $msg = "signed out $($G.dot) enter signs in again" }
    elseif ($a.wrong) { $msg = "a different account is signed in $($G.dot) enter fixes it"; $msgCol = $C.red }
    elseif ($a.plan -eq 'Free') { $msg = if ($a.paid) { 'subscription ended' } else { 'no paid plan' }; $msgCol = $C.dark }
    elseif ($null -eq $a.five -and $null -eq $a.week) { $msg = if ($a.live -eq 'loading') { "checking$($G.ell)" } else { 'usage unavailable' }; $msgCol = $C.dark }
    if ($msg) {
        $r = New-Line; Add-Piece $r $bc "  $($G.v) "; Add-Piece $r $msgCol $msg.PadRight($w - 4); Add-Piece $r $bc " $($G.v)"; [void]$lines.Add($r)
    } else {
        foreach ($lim in @(@('5h  ', $five, $a.fiveReset), @('week', $week, $a.weekReset))) {
            if ($null -eq $lim[1]) { continue }
            $r = New-Line; Add-Piece $r $bc "  $($G.v) "
            Add-Piece $r $C.grey "$($lim[0])  "
            Add-Line $r $lim[1] $sel $stale ($w - 28)
            # When this limit frees up again; red while it is full. Nothing while its window has not started.
            $when = if ($lim[2] -and $lim[1] -gt 0) { Format-When $lim[2] } else { '' }
            $wc = if ($stale) { $C.dark } elseif ($lim[1] -ge 100) { $C.red } elseif ($sel) { $C.grey } else { $C.dark }
            Add-Piece $r $wc ($when.PadLeft(11))
            Add-Piece $r $bc "  $($G.v)"; [void]$lines.Add($r)
        }
    }
    $b = New-Line
    $renew = Get-RenewNote $a
    if ($renew) {
        Add-Piece $b $bc ('  ' + $G.bl + ($G.light * ($w - 4 - $renew.Length)))
        Add-Piece $b $C.dark $renew
        Add-Piece $b $bc (($G.light * 2) + $G.br)
    } else { Add-Piece $b $bc ('  ' + $G.bl + ($G.light * ($w - 2)) + $G.br) }
    [void]$lines.Add($b)
    return , $lines
}

function Get-AddRow($sel) {
    $line = New-Line
    if ($sel) { Add-Piece $line ($C.orange + $C.bold) "  $($G.arrow) +  "; Add-Piece $line $C.white 'Add account' }
    else { Add-Piece $line $C.grey '    +  Add account' }
    return , $line   # the comma keeps PowerShell from unrolling the list
}

function Get-Footer {
    $line = New-Line
    if ($script:Edit -ge 0) {
        Add-Piece $line $C.dark "  type a name   enter save   esc cancel   (empty removes the name)"
        return , $line
    }
    $mail = if ($script:ShowEmails) { 'e hide emails' } else { 'e emails' }
    $forget = if ($script:Sel -lt $script:Accounts.Count) { '   r rename   x forget' } else { '' }
    Add-Piece $line $C.dark "  $($G.up)$($G.down) select   enter start   $mail$forget   esc quit"
    return , $line   # the comma keeps PowerShell from unrolling the list
}

function Show-Menu([switch]$Redraw) {
    $lines = @()
    $head = New-Line
    Add-Piece $head $C.orange "  $($G.star) "; Add-Piece $head ($C.white + $C.bold) 'Claude'; Add-Piece $head $C.grey " $($G.dot) pick an account"
    $lines += , $head
    $lines += , (New-Line)
    for ($i = 0; $i -lt $script:Accounts.Count; $i++) { foreach ($r in (Get-Rows $i ($i -eq $script:Sel))) { $lines += , $r } }
    $lines += , (Get-AddRow ($script:Sel -eq $script:Accounts.Count))
    $lines += , (New-Line)
    $lines += , (Get-Footer)
    if ($Redraw -and $lines.Count -ne $script:LineCount) {
        # An account switched between one and two lines: clear and draw again from the top.
        [Console]::SetCursorPosition(0, [Math]::Max(0, $script:Top - 1)); [Console]::Write("$E[J"); $Redraw = $false
    }
    $script:LineCount = $lines.Count
    if ($Redraw) { [Console]::SetCursorPosition(0, $script:Top) }
    else { [Console]::Write("`n") }
    $sb = New-Object Text.StringBuilder
    for ($i = 0; $i -lt $lines.Count; $i++) {
        [void]$sb.Append((Format-Line $lines[$i]))
        if ($i -lt $lines.Count - 1) { [void]$sb.Append("`n") }
    }
    [Console]::Write($sb.ToString())
    if (-not $Redraw) { $script:Top = [Console]::CursorTop - ($lines.Count - 1) }
}

function Clear-Menu {
    [Console]::SetCursorPosition(0, [Math]::Max(0, $script:Top - 1))
    [Console]::Write("$E[J")
}

# ---------------------------------------------------------------- menu loop
# Returns @{ action = 'start' | 'add' | 'quit'; index = n }
function Invoke-Menu {
    $count = $script:Accounts.Count + 1
    $script:Sel = [Math]::Min($script:Sel, $count - 1)
    Show-Menu
    try {
        while ($true) {
            if ($env:CLAUDE_ACCOUNTS_PREVIEW) {
                $until = [DateTime]::Now.AddSeconds([double]$env:CLAUDE_ACCOUNTS_PREVIEW)
                while ([DateTime]::Now -lt $until) { if (Update-Live) { Show-Menu -Redraw }; Start-Sleep -Milliseconds 50 }
                return @{ action = 'quit' }
            }
            if (-not [Console]::KeyAvailable) {
                if (Update-Live) { Show-Menu -Redraw }
                Start-Sleep -Milliseconds 30
                continue
            }
            $k = [Console]::ReadKey($true)
            if ($script:Edit -ge 0) {
                # Renaming happens right in the card: Enter keeps, Esc drops, empty removes the name.
                if ($k.Key -eq 'Enter') { $script:Accounts[$script:Edit].name = $script:EditText.Trim(); $script:Edit = -1; Save-State }
                elseif ($k.Key -eq 'Escape') { $script:Edit = -1 }
                elseif ($k.Key -eq 'Backspace') { if ($script:EditText.Length) { $script:EditText = $script:EditText.Substring(0, $script:EditText.Length - 1) } }
                elseif ($k.KeyChar -and [int]$k.KeyChar -ge 32 -and $script:EditText.Length -lt 24) { $script:EditText += $k.KeyChar }
                Show-Menu -Redraw
                continue
            }
            $n = 0
            $ctrl = [bool]($k.Modifiers -band [ConsoleModifiers]::Control)
            if ($k.Key -eq 'UpArrow' -or $k.Key -eq 'K') { $script:Sel = ($script:Sel - 1 + $count) % $count }
            elseif ($k.Key -eq 'DownArrow' -or $k.Key -eq 'J' -or $k.Key -eq 'Tab') { $script:Sel = ($script:Sel + 1) % $count }
            elseif ($k.Key -eq 'Enter') {
                if ($script:Sel -eq $script:Accounts.Count) { return @{ action = 'add' } }
                return @{ action = 'start'; index = $script:Sel }
            }
            elseif ($k.Key -eq 'Escape' -or ($ctrl -and $k.Key -eq 'C')) { return @{ action = 'quit' } }
            elseif ($k.KeyChar -eq '+' -or $k.Key -eq 'A') { return @{ action = 'add' } }
            elseif ($k.Key -eq 'E') { $script:ShowEmails = -not $script:ShowEmails }
            elseif ($k.Key -eq 'R' -and $script:Sel -lt $script:Accounts.Count) { $script:Edit = $script:Sel; $script:EditText = [string]$script:Accounts[$script:Sel].name }
            elseif ($k.Key -eq 'X' -and $script:Sel -lt $script:Accounts.Count) { return @{ action = 'forget'; index = $script:Sel } }
            elseif ([int]::TryParse([string]$k.KeyChar, [ref]$n) -and $n -ge 1 -and $n -le $script:Accounts.Count) {
                return @{ action = 'start'; index = $n - 1 }
            }
            Show-Menu -Redraw
        }
    } finally { Clear-Menu }
}

function Write-Say($pieces) {
    $line = New-Line
    for ($i = 0; $i -lt $pieces.Count; $i += 2) { Add-Piece $line $pieces[$i] $pieces[$i + 1] }
    [Console]::Write((Format-Line $line) + "`n")
}

function Read-YesNo {
    while ($true) {
        $k = [Console]::ReadKey($true)
        if ($k.Key -eq 'Y') { return $true }
        if ($k.Key -eq 'N' -or $k.Key -eq 'Escape' -or $k.Key -eq 'Enter') { return $false }
    }
}

# ---------------------------------------------------------------- claude calls
function Set-ConfigEnv($dir) {
    if (Test-SameDir $dir $MainDir) { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }
    else { $env:CLAUDE_CONFIG_DIR = $dir }
}

function Get-AuthStatus {
    try { return ((& $script:Claude auth status 2>$null) | Out-String) | ConvertFrom-Json } catch { return $null }
}

function Add-Account {
    # A never-used ~/.claude is the natural first account; every further one gets ~/.claude-N.
    $useMain = -not ($script:Accounts | Where-Object { Test-SameDir $_.dir $MainDir }) -and -not ((Read-Creds $MainDir).refreshToken)
    if ($useMain) { $dir = $MainDir }
    else {
        $n = 2
        while (Test-Path -LiteralPath (Join-Path $HomeDir ".claude-$n")) { $n++ }
        $dir = Join-Path $HomeDir ".claude-$n"
        New-Item -ItemType Directory -Path $dir | Out-Null
        Initialize-Shared $dir
        $mainJson = Join-Path $HomeDir '.claude.json'
        if (Test-Path -LiteralPath $mainJson) { Copy-Item -LiteralPath $mainJson -Destination (Join-Path $dir '.claude.json') }
    }
    [Console]::Write("`n")
    Write-Say @($C.orange, "  $($G.star) ", $C.white, 'Add account')
    Write-Say @($C.grey, '  Your browser opens claude.ai. Sign in with the account you want to add.')
    Write-Say @($C.dark, '  If the browser is still signed in to another account, log out there first.')
    [Console]::Write("`n")

    $old = $env:CLAUDE_CONFIG_DIR
    Set-ConfigEnv $dir
    try {
        # Out-Host: the login's text belongs on screen, not in this function's return value.
        & $script:Claude auth login --claudeai | Out-Host
        $st = Get-AuthStatus
    } finally { if ($null -ne $old) { $env:CLAUDE_CONFIG_DIR = $old } else { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue } }

    $mail = if ($st -and $st.loggedIn) { [string]$st.email } else { '' }
    $dupe = $null
    if ($mail) { $dupe = $script:Accounts | Where-Object { $_.email -and $_.email -eq $mail } | Select-Object -First 1 }
    if (-not $mail -or $dupe) {
        if (-not $useMain) { try { Remove-Tree $dir } catch {} }
        [Console]::Write("`n")
        if ($dupe) {
            $num = $script:Accounts.IndexOf($dupe) + 1
            Write-Say @($C.orange, "  $($G.star) ", $C.red, 'Already added', $C.grey, " $($G.dot) the browser signed in as account $num again.")
            Write-Say @($C.grey, '    Switch accounts on claude.ai, then pick Add account once more.')
        } else {
            Write-Say @($C.orange, "  $($G.star) ", $C.red, 'Not added', $C.grey, " $($G.dot) the sign-in did not finish.")
        }
        return $null
    }
    $a = New-Account $dir (-not $useMain)
    $a.email = $mail
    [void]$script:Accounts.Add($a)
    Save-State
    Start-Live $a
    [Console]::Write("`n")
    Write-Say @($C.orange, "  $($G.star) ", $C.white, 'Added', $C.grey, " $($G.dot) account $($script:Accounts.Count)")
    return ($script:Accounts.Count - 1)
}

# ---------------------------------------------------------------- main
$script:Claude = Find-Claude
if (-not $script:Claude) {
    Write-Host "claude-multi-accounts: Claude Code was not found. Install it first: https://claude.com/claude-code" -ForegroundColor Red
    exit 1
}

Import-State
$script:ShowEmails = $false
$script:Edit = -1; $script:EditText = ''

# Scripts, pipes and `claude --version` get no menu: they run with the last used account.
$quiet = [Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or
         ($args | Where-Object { $_ -in '-v', '--version', '-h', '--help', '-p', '--print' })
$script:Sel = 0
for ($i = 0; $i -lt $script:Accounts.Count; $i++) { if (Test-SameDir $script:Accounts[$i].dir $script:State.last) { $script:Sel = $i } }

if ($env:CLAUDE_ACCOUNTS_DUMP) {
    # Test hook: fetch everything once and print the menu without waiting for keys.
    foreach ($a in $script:Accounts) { Start-Live $a }
    $deadline = [DateTime]::Now.AddSeconds(12)
    while ([DateTime]::Now -lt $deadline -and ($script:Accounts | Where-Object { $_._phase -ne 'idle' -and $_._phase })) { [void](Update-Live); Start-Sleep -Milliseconds 50 }
    [void](Update-Live); Stop-Live; Save-State
    $script:ShowEmails = [bool]($env:CLAUDE_ACCOUNTS_DUMP -eq 'emails')
    for ($i = 0; $i -lt $script:Accounts.Count; $i++) { foreach ($r in (Get-Rows $i ($i -eq $script:Sel))) { [Console]::Out.WriteLine((Format-Line $r)) } }
    exit 0
}

$account = $null
if ($quiet) {
    if ($script:Accounts.Count) { $account = $script:Accounts[$script:Sel] }
} else {
    if (-not $env:WT_SESSION) {
        # Classic console window: switch on escape-code colors first.
        try {
            Add-Type -Namespace ClaudeAccounts -Name Vt -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int h);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(System.IntPtr h, out uint m);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(System.IntPtr h, uint m);
'@
            $h = [ClaudeAccounts.Vt]::GetStdHandle(-11); $m = 0
            if ([ClaudeAccounts.Vt]::GetConsoleMode($h, [ref]$m)) { [void][ClaudeAccounts.Vt]::SetConsoleMode($h, $m -bor 4) }
        } catch {}
    }
    $oldEnc = [Console]::OutputEncoding
    [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
    [Console]::TreatControlCAsInput = $true
    [Console]::Write("$E[?25l")
    foreach ($a in $script:Accounts) { Start-Live $a }
    try {
        while (-not $account) {
            $r = Invoke-Menu
            if ($r.action -eq 'quit') { break }
            if ($r.action -eq 'start') { $account = $script:Accounts[$r.index]; break }
            if ($r.action -eq 'forget') {
                $a = $script:Accounts[$r.index]
                Write-Say @($C.orange, "  $($G.star) ", $C.white, "Forget account $($r.index + 1)?", $C.grey, " Its folder stays on disk: $($a.dir)   y/n")
                if (Read-YesNo) { $script:Accounts.RemoveAt($r.index); Save-State }
                [Console]::SetCursorPosition(0, [Console]::CursorTop - 1); [Console]::Write("$E[J")
                continue
            }
            if ($r.action -eq 'add') {
                # The sign-in can take minutes; don't keep a renewal (and Claude's lock) waiting that long.
                Complete-Refreshes
                [Console]::Write("$E[?25h"); [Console]::TreatControlCAsInput = $false
                $new = Add-Account
                [Console]::TreatControlCAsInput = $true; [Console]::Write("$E[?25l")
                if ($null -ne $new) { $script:Sel = $new }
            }
        }
    } finally {
        Stop-Live
        [Console]::Write("$E[?25h")
        [Console]::TreatControlCAsInput = $false
        try { Save-State } catch {}
    }
    if (-not $account) { [Console]::OutputEncoding = $oldEnc; exit 0 }
    $plan = if ($account.plan) { " $($G.dot) $($account.plan)" } else { '' }
    $label = if ($account.name) { $account.name } else { "Account $($script:Accounts.IndexOf($account) + 1)" }
    Write-Say @($C.orange, "  $($G.star) ", $C.white, $label, $C.grey, $plan)
    [Console]::Write("`n")
    [Console]::OutputEncoding = $oldEnc
}

$oldDir = $env:CLAUDE_CONFIG_DIR
try {
    if ($account) {
        $script:State.last = $account.dir
        try { Save-State } catch {}
        if ($account.shared) { Sync-Shared $account.dir }
        Set-ConfigEnv $account.dir
        $creds = Read-Creds $account.dir
        $mail = Read-Email $account.dir
        $needLogin = -not (Test-SignedIn $creds) -or ($account.email -and $mail -and $mail -ne $account.email)
        if ($needLogin -and -not $quiet) {
            # Signed out, or another account ended up in this folder: sign in again and check who it is.
            if ($account.email) { & $script:Claude auth login --claudeai --email $account.email } else { & $script:Claude auth login --claudeai }
            if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
            $st = Get-AuthStatus
            if ($account.email -and (-not $st -or -not $st.loggedIn -or $st.email -ne $account.email)) {
                $who = if ($st -and $st.loggedIn) { 'a different account' } else { 'nobody' }
                Write-Host "`n  Signed in is now $who, not account $($script:Accounts.IndexOf($account) + 1)." -ForegroundColor Red
                Write-Host "  Switch accounts on claude.ai in your browser, then run 'claude' again.`n" -ForegroundColor Red
                exit 1
            }
        }
    }
    & $script:Claude @args
    $code = $LASTEXITCODE
} finally {
    if ($null -ne $oldDir) { $env:CLAUDE_CONFIG_DIR = $oldDir } else { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }
}
exit $code
