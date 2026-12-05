# claude-multi-accounts installer for Windows.
#   Install:    irm https://raw.githubusercontent.com/R-ACU/claude-multi-accounts/main/install.ps1 | iex
#   Uninstall:  & "$env:LOCALAPPDATA\claude-multi-accounts\install.ps1" -Uninstall
# Puts the script in %LOCALAPPDATA%\claude-multi-accounts and makes `claude` open the account picker
# in Windows PowerShell and PowerShell 7 (profile function), CMD (doskey macro) and Git Bash (function in
# ~/.bashrc). Programs that start Claude Code themselves never see the picker. Nothing needs admin rights.
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'

$Repo    = 'R-ACU/claude-multi-accounts'
$Raw     = "https://raw.githubusercontent.com/$Repo/main"
$Dest    = Join-Path $env:LOCALAPPDATA 'claude-multi-accounts'
$Main    = Join-Path $Dest 'claude-multi-accounts.ps1'
$Macros  = Join-Path $Dest 'claude.macros'
$RegPath = 'HKCU:\Software\Microsoft\Command Processor'
$Begin   = '# >>> claude-multi-accounts >>>'
$End     = '# <<< claude-multi-accounts <<<'

$docs = [Environment]::GetFolderPath('MyDocuments')
# Windows PowerShell 5.1 and PowerShell 7 each read their own profile. Both get the function, also when
# PowerShell 7 is not installed yet, so installing it later just works.
$Profiles = @((Join-Path $docs 'WindowsPowerShell\profile.ps1'), (Join-Path $docs 'PowerShell\profile.ps1'))
# Git Bash uses $HOME when it is set, otherwise the user profile folder.
$HomeDir = if ($env:HOME) { $env:HOME } else { $env:USERPROFILE }
$Bashrc  = Join-Path $HomeDir '.bashrc'

# -Unix: LF line endings and no byte order mark, which bash would try to run as a command.
# PowerShell 5.1 needs the byte order mark to read a profile as UTF-8.
function Set-ProfileBlock($path, $block, [switch]$Unix) {
    $nl = if ($Unix) { "`n" } else { "`r`n" }
    $old = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } else { '' }
    $rest = [regex]::Replace($old, "(?s)\r?\n?$([regex]::Escape($Begin)).*?$([regex]::Escape($End))\r?\n?", $nl).Trim()
    if ($block) { $new = ($rest + $nl + $nl + $block).Trim() + $nl }
    elseif ($rest) { $new = $rest + $nl }
    else { $new = '' }
    if ($new -eq $old) { return }
    if (-not $block -and -not (Test-Path -LiteralPath $path)) { return }
    New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
    [IO.File]::WriteAllText($path, $new, (New-Object Text.UTF8Encoding (-not $Unix)))
}

# CMD runs the AutoRun value on every start; other entries in it stay as they are.
function Set-AutoRun([bool]$on) {
    if (-not (Test-Path $RegPath)) { New-Item $RegPath -Force | Out-Null }
    $old = (Get-ItemProperty $RegPath -Name AutoRun -ErrorAction SilentlyContinue).AutoRun
    $parts = @()
    if ($old) { $parts = @($old -split '\s*&\s*' | Where-Object { $_ -and $_ -notmatch 'claude\.macros' }) }
    if ($on) { $parts += "doskey /macrofile=`"$Macros`"" }
    if ($parts.Count) { Set-ItemProperty $RegPath -Name AutoRun -Value ($parts -join ' & ') }
    else { Remove-ItemProperty $RegPath -Name AutoRun -ErrorAction SilentlyContinue }
}

if ($Uninstall) {
    foreach ($p in $Profiles) { Set-ProfileBlock $p '' }
    Set-ProfileBlock $Bashrc '' -Unix
    Set-AutoRun $false
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force }
    Write-Host 'claude-multi-accounts removed. `claude` starts Claude Code directly again in new terminals.'
    Write-Host 'Your account folders (~\.claude-*) and the list (~\.claude-multi-accounts.json) are kept.'
    return
}

New-Item -ItemType Directory -Force -Path $Dest | Out-Null
$here = if ($PSScriptRoot) { $PSScriptRoot } else { '' }
foreach ($f in 'claude-multi-accounts.ps1', 'install.ps1') {
    $local = if ($here) { Join-Path $here $f } else { '' }
    $target = Join-Path $Dest $f
    if ($local -and (Test-Path -LiteralPath $local)) {
        if ((Resolve-Path -LiteralPath $local).Path -ne $target) { Copy-Item -LiteralPath $local -Destination $target -Force }
    } else {
        Invoke-WebRequest -UseBasicParsing -Uri "$Raw/$f" -OutFile $target
    }
}

# Profiles only load when scripts are allowed. RemoteSigned for the current user is the usual setting.
$policy = Get-ExecutionPolicy
if ($policy -in 'Restricted', 'AllSigned', 'Undefined') {
    try {
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
        Write-Host 'Execution policy for your user set to RemoteSigned, so PowerShell can load your profile.'
    } catch { Write-Warning "Could not set the execution policy ($policy). Run: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned" }
}

$block = @"
$Begin
function claude { & '$Main' @args }
$End
"@
foreach ($p in $Profiles) { Set-ProfileBlock $p $block }

[IO.File]::WriteAllText($Macros, "claude=powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$Main`" `$*`r`n", [Text.Encoding]::ASCII)
Set-AutoRun $true

# Git Bash: a function in ~/.bashrc, when Git is installed or a ~/.bashrc exists. It opens the picker
# only when typed in a terminal. Scripts, pipes and programs get Claude Code directly, with their own
# CLAUDE_CONFIG_DIR. (Unlike a `claude` shim on PATH, which every program would run into.)
if ((Test-Path -LiteralPath $Bashrc) -or (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
    $sh = "'" + ($Main.Replace('\', '/').Replace("'", "'\''")) + "'"
    $bashBlock = @(
        $Begin,
        '# `claude` typed in a terminal opens the account picker; scripts and pipes start Claude Code directly.',
        'claude() {',
        '  if [ -t 0 ] && [ -t 1 ]; then',
        "    powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $sh `"`$@`"",
        '  else',
        '    command claude "$@"',
        '  fi',
        '}',
        $End) -join "`n"
    Set-ProfileBlock $Bashrc $bashBlock -Unix
    # Git Bash starts login shells, which read ~/.bash_profile and not ~/.bashrc. With no login file at
    # all, Git Bash writes this same ~/.bash_profile on its next start, but with a red warning.
    $login = @('.bash_profile', '.bash_login', '.profile' | ForEach-Object { Join-Path $HomeDir $_ })
    if (-not ($login | Where-Object { Test-Path -LiteralPath $_ })) {
        [IO.File]::WriteAllText($login[0], "test -f ~/.profile && . ~/.profile`ntest -f ~/.bashrc && . ~/.bashrc`n", (New-Object Text.UTF8Encoding $false))
    }
}

if (-not (Get-Command claude -CommandType Application -ErrorAction SilentlyContinue)) {
    Write-Warning 'Claude Code was not found on PATH. Install it first: https://claude.com/claude-code'
}
Write-Host ''
Write-Host 'claude-multi-accounts is installed. Open a new terminal and type: claude'
