# claude-multi-accounts installer for Windows.
#   Install:    irm https://raw.githubusercontent.com/R-ACU/claude-multi-accounts/main/install.ps1 | iex
#   Uninstall:  & "$env:LOCALAPPDATA\claude-multi-accounts\install.ps1" -Uninstall
# Puts the script in %LOCALAPPDATA%\claude-multi-accounts and makes `claude` open the account picker
# in PowerShell (profile function), CMD (doskey macro) and every other shell (shims in bin\, put first
# on your user PATH: PowerShell 7, shells started without a profile, IDE terminals, Git Bash).
# Nothing needs admin rights.
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'

$Repo    = 'R-ACU/claude-multi-accounts'
$Raw     = "https://raw.githubusercontent.com/$Repo/main"
$Dest    = Join-Path $env:LOCALAPPDATA 'claude-multi-accounts'
$Main    = Join-Path $Dest 'claude-multi-accounts.ps1'
$Macros  = Join-Path $Dest 'claude.macros'
$Bin     = Join-Path $Dest 'bin'
$RegPath = 'HKCU:\Software\Microsoft\Command Processor'
$Begin   = '# >>> claude-multi-accounts >>>'
$End     = '# <<< claude-multi-accounts <<<'

$docs = [Environment]::GetFolderPath('MyDocuments')
# Windows PowerShell 5.1 and PowerShell 7 each read their own profile. Both get the function, also when
# PowerShell 7 is not installed yet, so installing it later just works.
$Profiles = @((Join-Path $docs 'WindowsPowerShell\profile.ps1'), (Join-Path $docs 'PowerShell\profile.ps1'))

function Set-ProfileBlock($path, $block) {
    $old = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } else { '' }
    $rest = [regex]::Replace($old, "(?s)\r?\n?$([regex]::Escape($Begin)).*?$([regex]::Escape($End))\r?\n?", "`r`n").Trim()
    if ($block) { $new = ($rest + "`r`n`r`n" + $block).Trim() + "`r`n" }
    elseif ($rest) { $new = $rest + "`r`n" }
    else { $new = '' }
    if ($new -eq $old) { return }
    if (-not $block -and -not (Test-Path -LiteralPath $path)) { return }
    New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
    [IO.File]::WriteAllText($path, $new, (New-Object Text.UTF8Encoding $true))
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

# Puts bin\ first on (or takes it off) the user PATH. Read and written raw, so entries like
# %USERPROFILE%\... stay unexpanded. Setting a variable through .NET afterwards tells Explorer
# and new terminals about the change.
function Set-UserPath([bool]$on) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $old = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $parts = @($old -split ';' | Where-Object { $_ -and $_.TrimEnd('') -ne $Bin })
        if ($on) { $parts = @($Bin) + $parts }
        $new = $parts -join ';'
        if ($new -ne $old) { $key.SetValue('Path', $new, [Microsoft.Win32.RegistryValueKind]::ExpandString) }
    } finally { $key.Close() }
    [Environment]::SetEnvironmentVariable('CLAUDE_MULTI_ACCOUNTS', $(if ($on) { $Dest } else { $null }), 'User')
    $env:Path = (@($env:Path -split ';' | Where-Object { $_ -and $_.TrimEnd('') -ne $Bin }) -join ';')
    if ($on) { $env:Path = "$Bin;$env:Path" }
}

if ($Uninstall) {
    foreach ($p in $Profiles) { Set-ProfileBlock $p '' }
    Set-AutoRun $false
    Set-UserPath $false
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

# Shims for every shell that has neither the profile function nor the macro. They sit in their own
# folder at the front of the user PATH, so `claude` finds them before claude.exe.
New-Item -ItemType Directory -Force -Path $Bin | Out-Null
[IO.File]::WriteAllText((Join-Path $Bin 'claude.cmd'),
    "@powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"%~dp0..\claude-multi-accounts.ps1`" %*`r`n", [Text.Encoding]::ASCII)
# Git Bash and other MSYS shells run extensionless scripts; LF line endings on purpose.
[IO.File]::WriteAllText((Join-Path $Bin 'claude'),
    "#!/bin/sh`n# claude-multi-accounts shim for Git Bash / MSYS`nhere=`$(cd `"`$(dirname `"`$0`")/..`" && (pwd -W 2>/dev/null || pwd))`nexec powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"`$here/claude-multi-accounts.ps1`" `"`$@`"`n",
    [Text.Encoding]::ASCII)
Set-UserPath $true

if (-not (Get-Command claude -CommandType Application -All -ErrorAction SilentlyContinue | Where-Object { (Split-Path $_.Source) -ne $Bin })) {
    Write-Warning 'Claude Code was not found on PATH. Install it first: https://claude.com/claude-code'
}
Write-Host ''
Write-Host 'claude-multi-accounts is installed. Open a new terminal and type: claude'
