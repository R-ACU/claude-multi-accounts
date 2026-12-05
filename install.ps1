# claude-multi-accounts installer for Windows.
#   Install:    irm https://raw.githubusercontent.com/R-ACU/claude-multi-accounts/main/install.ps1 | iex
#   Uninstall:  & "$env:LOCALAPPDATA\claude-multi-accounts\install.ps1" -Uninstall
# Puts the script in %LOCALAPPDATA%\claude-multi-accounts and makes `claude` open the account picker
# in PowerShell (profile function) and CMD (doskey macro). Nothing needs admin rights.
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
$Profiles = @(Join-Path $docs 'WindowsPowerShell\profile.ps1')
if (Get-Command pwsh -ErrorAction SilentlyContinue) { $Profiles += Join-Path $docs 'PowerShell\profile.ps1' }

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

if ($Uninstall) {
    foreach ($p in $Profiles) { Set-ProfileBlock $p '' }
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

if (-not (Get-Command claude -CommandType Application -ErrorAction SilentlyContinue)) {
    Write-Warning 'Claude Code was not found on PATH. Install it first: https://claude.com/claude-code'
}
Write-Host ''
Write-Host 'claude-multi-accounts is installed. Open a new terminal and type: claude'
