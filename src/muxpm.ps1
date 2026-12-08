#!/usr/bin/env pwsh
# muxpm.ps1 - Layer 2 for Windows/psmux (native PowerShell 5.1+ and 7, zero deps)
# Only implements operations where psmux has no native primitive (loops / git).
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Use automatic $args so PowerShell never eats CLI flags like -v, --version, --check.
$Command = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
$CommandArgs = if ($args.Count -gt 1) {
  @($args | Select-Object -Skip 1)
} else {
  @()
}

#----------------------------------------------------------------------------------------
# METADATA AND HELP
#----------------------------------------------------------------------------------------

$script:Version = '0.1.0'
$script:ScriptPath = ''
if ($null -ne $MyInvocation.MyCommand -and
    $MyInvocation.MyCommand.PSObject.Properties['Path']) {
  $script:ScriptPath = [string]$MyInvocation.MyCommand.Path
}
$script:Program = if (-not [string]::IsNullOrEmpty($script:ScriptPath)) {
  Split-Path -Leaf $script:ScriptPath
} else {
  'muxpm.ps1'
}
$script:ScriptDir = if (-not [string]::IsNullOrEmpty($script:ScriptPath)) {
  Split-Path -Parent $script:ScriptPath
} else {
  ''
}
$script:MuxBin = if ($env:MUXPM_MUX) { $env:MUXPM_MUX } else { 'psmux' }
$script:BaseUrl = if ($env:MUXPM_BASE_URL) {
  $env:MUXPM_BASE_URL.TrimEnd('/')
} else {
  'https://athesto.github.io/muxpm'
}
$env:GIT_TERMINAL_PROMPT = '0'
$script:WarnedSingularPlugin = $false

function _Print-Help {
  _Out @"
Usage: ./$($script:Program) [command [args...]]
       ./$($script:Program) --help
       ./$($script:Program) --version

Minimal, zero-dependency plugin and theme manager for psmux (v$($script:Version)).

Commands:
  setup [dir]      Install muxpm.ps1 and reset-theme.conf (default: ~/.psmux/muxpm)
  reset-theme      Reset visual mux options and clean user @-options
  init             Bind management keys and load installed plugins from @plugins
  install          Clone missing plugins declared in @plugins
  update           Update installed plugins (supports #ref changes and HEAD)
  clean            Remove unused <owner>/<repo> plugins not in @plugins
  sync             Run install, update, and clean in sequence
  list             Show declared plugins, target directories, and status
  lock             Write commit SHAs to lockfile (requires @muxpm_lock on)
  restore          Checkout locked SHAs from lockfile (requires @muxpm_lock on)
  self-update      Update muxpm itself (use --check to only check for updates)

Options:
  -h, --help       Show this help and exit
  -v, --version    Show muxpm version and exit

Psmux Options:
  @plugins                 Space/newline-separated plugin specs (use set-option -ag)
  @muxpm_dir               Plugins directory (default: ~/.psmux/plugins)
  @muxpm_keep              Space-separated @-option globs preserved by reset-theme
  @muxpm_install_key       Prefix key for install (default: I)
  @muxpm_update_key        Prefix key for update  (default: U)
  @muxpm_clean_key         Prefix key for clean   (default: M-u)
  @muxpm_sync_key          Prefix key for sync    (default: unset)

Feature Flags (all default: off):
  @muxpm_lock              Enable lock/restore commands (on|off)
  @muxpm_lockfile          Lockfile path (default: <plugins_dir>/muxpm.lock)
  @muxpm_auto_install      Auto-install missing plugins during init (on|off)
  @muxpm_popup             Run keybound commands inside display-popup (on|off)

Environment:
  MUXPM_MUX                Multiplexer binary to invoke (default: psmux)
  MUXPM_HOME               Target directory for setup (default: ~/.psmux/muxpm)
  MUXPM_DIR                Fallback plugins directory (default: ~/.psmux/plugins)
  MUXPM_BASE_URL           Source base URL for setup downloads
  MUXPM_PS_EXE             PowerShell executable override for bindings/plugins

Examples:
  irm $($script:BaseUrl)/muxpm.ps1 | iex
  ./$($script:Program) reset-theme
  ./$($script:Program) init
  ./$($script:Program) sync
  ./$($script:Program) list
"@
}

#----------------------------------------------------------------------------------------
# MAIN
#----------------------------------------------------------------------------------------

function Invoke-Main {
  param(
    [string]$Cmd,
    [string[]]$Rest
  )

  # When invoked via `irm .../muxpm.ps1 | iex` with no args, run setup directly.
  if ([string]::IsNullOrEmpty($Cmd)) {
    $Cmd = if ([string]::IsNullOrEmpty($script:ScriptPath)) { 'setup' } else { '--help' }
  }

  switch ($Cmd) {
    { $_ -in @('-h', '--help', 'help') } { _Print-Help; return 0 }
    { $_ -in @('-v', '--version', 'version') } {
      _Out "muxpm $($script:Version)"
      return 0
    }
    'setup' { return (Invoke-Setup -Rest $Rest) }
    { $_ -in @('reset-theme', 'reset') } { return (Invoke-ResetTheme) }
    'init' { return (Invoke-Init) }
    'install' { return (Invoke-Install) }
    'update' { return (Invoke-Update) }
    'clean' { return (Invoke-Clean) }
    'sync' { return (Invoke-Sync) }
    'list' { return (Invoke-List) }
    'lock' { return (Invoke-Lock) }
    'restore' { return (Invoke-Restore) }
    'self-update' { return (Invoke-SelfUpdate -Rest $Rest) }
    default {
      _Err "Unknown command: $Cmd"
      return 1
    }
  }
}

#----------------------------------------------------------------------------------------
# COMMANDS (top-down public interface)
#----------------------------------------------------------------------------------------

function Invoke-Setup {
  param([string[]]$Rest)

  $defaultHome = Join-Path (_Default-BaseDir) 'muxpm'
  $restList = @($Rest)
  $rawDest = if ($restList.Count -gt 0 -and
      -not [string]::IsNullOrWhiteSpace($restList[0])) {
    $restList[0]
  } elseif ($env:MUXPM_HOME) {
    $env:MUXPM_HOME
  } else {
    $defaultHome
  }

  $dest = _Trim-TrailingSep (_Expand-HomePath $rawDest)
  $pluginsDir = _Plugins-Dir

  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  New-Item -ItemType Directory -Force -Path $pluginsDir | Out-Null

  if (_Has-LocalFiles) {
    _Install-LocalFiles -Dest $dest
  } else {
    _Download-File "$($script:BaseUrl)/muxpm.ps1" (Join-Path $dest 'muxpm.ps1')
    $rcDest = Join-Path $dest 'reset-theme.conf'
    _Download-File "$($script:BaseUrl)/reset-theme.conf" $rcDest
  }

  _Out "muxpm installed in $dest"
  _Out "plugins directory ready at $pluginsDir"
  return 0
}

function Invoke-ResetTheme {
  # Layer 1: native mux visual options reset (shared with tmux)
  if (-not [string]::IsNullOrEmpty($script:ScriptDir)) {
    $conf = Join-Path $script:ScriptDir 'reset-theme.conf'
    _Invoke-Mux @('source-file', '-q', $conf) | Out-Null
  }
  # Layer 2: generic user options (@*) cleanup (requires loop)
  _Reset-UserOptions
  return 0
}

function Invoke-Init {
  _Bind-Keys
  _Register-CommandAlias
  _Register-CompatAliases
  if ((_Flag-Enabled '@muxpm_auto_install') -and (_Has-MissingPlugins)) {
    [void](Invoke-Install)
    return 0
  }
  _Source-AllPlugins
  return 0
}

function Invoke-Install {
  $pluginsDir = _Plugins-Dir
  $specs = @(_Declared-Plugins)

  if ($specs.Count -eq 0) {
    _Notify 'muxpm: no plugins declared in @plugins'
    return 0
  }

  New-Item -ItemType Directory -Force -Path $pluginsDir | Out-Null
  $installed = 0
  $skipped = 0
  $failed = 0

  foreach ($spec in $specs) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed) {
      $failed++
      continue
    }

    if ($parsed.Type -eq 'local') {
      _Out "  [local] $($parsed.RelDir)"
      $skipped++
      continue
    }

    $target = _Join-RelPath $pluginsDir $parsed.RelDir
    if (_Is-GitRepo $target) {
      _Out "  [ok] $($parsed.RelDir)"
      $skipped++
      continue
    }

    $parent = Split-Path -Parent $target
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $suffix = if ($parsed.Ref) { " ($($parsed.Ref))" } else { '' }
    _Out "  [install] $($parsed.RelDir)$suffix"

    if (_Clone-Plugin -Url $parsed.Url -Ref $parsed.Ref -Target $target) {
      $installed++
    } else {
      $failed++
    }
  }

  _Source-AllPlugins
  _Notify "muxpm install: $installed installed, $skipped ok, $failed failed"
  if ($failed -eq 0) { return 0 }
  return 1
}

function Invoke-Update {
  $pluginsDir = _Plugins-Dir
  $specs = @(_Declared-Plugins)

  if ($specs.Count -eq 0) {
    _Notify 'muxpm: no plugins declared in @plugins'
    return 0
  }

  $updated = 0
  $missing = 0
  $failed = 0

  foreach ($spec in $specs) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed) {
      $failed++
      continue
    }

    if ($parsed.Type -eq 'local') {
      _Out "  [local] $($parsed.RelDir)"
      continue
    }

    $target = _Join-RelPath $pluginsDir $parsed.RelDir
    if (-not (_Is-GitRepo $target)) {
      _Out "  [missing] $($parsed.RelDir) (run install first)"
      $missing++
      continue
    }

    $suffix = if ($parsed.Ref) { " ($($parsed.Ref))" } else { '' }
    _Out "  [update] $($parsed.RelDir)$suffix"

    if (_Update-Plugin -Target $target -Ref $parsed.Ref) {
      $updated++
    } else {
      $failed++
    }
  }

  _Source-AllPlugins
  _Notify "muxpm update: $updated updated, $missing missing, $failed failed"
  if ($failed -eq 0) { return 0 }
  return 1
}

function Invoke-Clean {
  $pluginsDir = _Plugins-Dir
  if (-not (Test-Path -LiteralPath $pluginsDir -PathType Container)) {
    _Notify 'muxpm clean: plugins directory does not exist'
    return 0
  }

  $active = _Active-GitRelDirs
  $removed = 0

  $ownerDirs = @(Get-ChildItem -LiteralPath $pluginsDir -Directory `
    -ErrorAction SilentlyContinue)
  foreach ($ownerDir in $ownerDirs) {
    if (_Is-GitRepo $ownerDir.FullName) { continue }
    $repoDirs = @(Get-ChildItem -LiteralPath $ownerDir.FullName -Directory `
      -ErrorAction SilentlyContinue)
    foreach ($repoDir in $repoDirs) {
      if (-not (_Is-GitRepo $repoDir.FullName)) { continue }

      $relDir = "$($ownerDir.Name)/$($repoDir.Name)"
      if ($active.Contains($relDir)) { continue }

      _Out "  [remove] $relDir"
      Remove-Item -LiteralPath $repoDir.FullName -Recurse -Force
      $removed++
    }

    $remaining = @(Get-ChildItem -LiteralPath $ownerDir.FullName -Force `
      -ErrorAction SilentlyContinue)
    if ($remaining.Count -eq 0) {
      Remove-Item -LiteralPath $ownerDir.FullName -Force -ErrorAction SilentlyContinue
    }
  }

  _Notify "muxpm clean: $removed removed"
  return 0
}

function Invoke-Sync {
  $err = 0
  if ((Invoke-Install) -ne 0) { $err = 1 }
  if ((Invoke-Update) -ne 0) { $err = 1 }
  if ((Invoke-Clean) -ne 0) { $err = 1 }
  return $err
}

function Invoke-List {
  $pluginsDir = _Plugins-Dir
  $specs = @(_Declared-Plugins)

  if ($specs.Count -eq 0) {
    _Out 'No plugins declared in @plugins'
    return 0
  }

  foreach ($spec in $specs) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed) {
      _Out ('{0,-11} {1}' -f '[invalid]', $spec)
      continue
    }

    if ($parsed.Type -eq 'local') {
      $status = if (Test-Path -LiteralPath $parsed.RelDir -PathType Container) {
        'local'
      } else {
        'missing'
      }
      _Out ('{0,-11} {1}' -f "[$status]", $parsed.RelDir)
      continue
    }

    $target = _Join-RelPath $pluginsDir $parsed.RelDir
    $status = if (_Is-GitRepo $target) { 'installed' } else { 'missing' }
    if ($parsed.Ref) {
      _Out ('{0,-11} {1} ({2})' -f "[$status]", $parsed.RelDir, $parsed.Ref)
    } else {
      _Out ('{0,-11} {1}' -f "[$status]", $parsed.RelDir)
    }
  }
  return 0
}

function Invoke-Lock {
  if (-not (_Flag-Enabled '@muxpm_lock')) {
    _Notify 'muxpm lock: disabled (set-option -g @muxpm_lock on)'
    return 1
  }

  $pluginsDir = _Plugins-Dir
  $lockfile = _Lockfile-Path -PluginsDir $pluginsDir
  $specs = @(_Declared-Plugins)

  if ($specs.Count -eq 0) {
    _Notify 'muxpm lock: no plugins declared in @plugins'
    return 0
  }

  $parent = Split-Path -Parent $lockfile
  if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }

  $lines = New-Object System.Collections.Generic.List[string]
  foreach ($spec in $specs) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed -or $parsed.Type -eq 'local') { continue }

    $target = _Join-RelPath $pluginsDir $parsed.RelDir
    if (-not (_Is-GitRepo $target)) { continue }

    $sha = _Run-GitOutput @('-C', $target, 'rev-parse', 'HEAD')
    if (-not [string]::IsNullOrWhiteSpace($sha)) {
      $lines.Add("$($parsed.RelDir) $($sha.Trim())")
    }
  }

  $tmpLock = "$lockfile.tmp.$PID"
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  $content = if ($lines.Count -gt 0) { ($lines -join "`n") + "`n" } else { '' }
  [System.IO.File]::WriteAllText($tmpLock, $content, $utf8NoBom)
  Move-Item -LiteralPath $tmpLock -Destination $lockfile -Force

  _Notify "muxpm lock: $($lines.Count) plugins saved to $lockfile"
  return 0
}

function Invoke-Restore {
  if (-not (_Flag-Enabled '@muxpm_lock')) {
    _Notify 'muxpm restore: disabled (set-option -g @muxpm_lock on)'
    return 1
  }

  $pluginsDir = _Plugins-Dir
  $lockfile = _Lockfile-Path -PluginsDir $pluginsDir

  if (-not (Test-Path -LiteralPath $lockfile -PathType Leaf)) {
    _Notify "muxpm restore: lockfile not found ($lockfile)"
    return 1
  }

  $restored = 0
  $missing = 0
  $failed = 0

  foreach ($rawLine in (Get-Content -LiteralPath $lockfile)) {
    $line = $rawLine.Trim()
    if ([string]::IsNullOrEmpty($line) -or $line.StartsWith('#')) { continue }

    $parts = $line -split '\s+'
    if ($parts.Count -lt 2) { continue }
    $relDir = $parts[0]
    $sha = $parts[1]

    $target = _Join-RelPath $pluginsDir $relDir
    if (-not (_Is-GitRepo $target)) {
      _Out "  [missing] $relDir (run install first)"
      $missing++
      continue
    }

    _Out "  [restore] $relDir ($sha)"
    if (_Checkout-Sha -Target $target -Sha $sha) {
      $restored++
    } else {
      $failed++
    }
  }

  _Source-AllPlugins
  _Notify "muxpm restore: $restored restored, $missing missing, $failed failed"
  if ($failed -eq 0) { return 0 }
  return 1
}

function Invoke-SelfUpdate {
  param([string[]]$Rest)

  $restList = @($Rest)
  $checkOnly = $false
  if ($restList.Count -gt 0 -and -not [string]::IsNullOrEmpty($restList[0])) {
    if ($restList[0] -in @('--check', '-c')) {
      $checkOnly = $true
    } else {
      _Err "muxpm self-update: unknown option: $($restList[0])"
      return 1
    }
  }

  $remoteVer = _Fetch-RemoteVersion
  if ([string]::IsNullOrEmpty($remoteVer)) { return 1 }
  if (-not (_Is-Semver $remoteVer)) {
    _Err "muxpm self-update: invalid remote version: $remoteVer"
    return 1
  }

  if ($remoteVer -eq $script:Version) {
    _Notify "muxpm is up to date ($($script:Version))"
    return 0
  }

  if ($checkOnly) {
    _Notify "muxpm update available: $($script:Version) -> $remoteVer"
    return 0
  }

  $dest = if (-not [string]::IsNullOrEmpty($script:ScriptDir)) {
    $script:ScriptDir
  } else {
    Join-Path (_Default-BaseDir) 'muxpm'
  }
  New-Item -ItemType Directory -Force -Path $dest | Out-Null

  $tmpPs1 = Join-Path $dest "muxpm.ps1.tmp.$PID"
  $tmpRc = Join-Path $dest "reset-theme.conf.tmp.$PID"
  try {
    _Download-File "$($script:BaseUrl)/muxpm.ps1" $tmpPs1
    _Download-File "$($script:BaseUrl)/reset-theme.conf" $tmpRc

    $psExe = _Resolve-PowerShellExe
    $prev = $ErrorActionPreference
    try {
      $ErrorActionPreference = 'Continue'
      $verOut = & $psExe -NoProfile -ExecutionPolicy Bypass -File $tmpPs1 '--version' `
        2>$null
      $verCode = $LASTEXITCODE
    } finally {
      $ErrorActionPreference = $prev
    }
    $gotVer = if ($null -ne $verOut) { ($verOut -join "`n").Trim() } else { '' }
    if ($verCode -ne 0 -or $gotVer -ne "muxpm $remoteVer") {
      throw 'downloaded script failed verification'
    }

    Move-Item -LiteralPath $tmpPs1 -Destination (Join-Path $dest 'muxpm.ps1') -Force
    $rcDest = Join-Path $dest 'reset-theme.conf'
    Move-Item -LiteralPath $tmpRc -Destination $rcDest -Force
  } catch {
    Remove-Item -LiteralPath $tmpPs1 -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmpRc -Force -ErrorAction SilentlyContinue
    _Err "muxpm self-update: $($_.Exception.Message)"
    return 1
  }

  _Notify "muxpm updated: $($script:Version) -> $remoteVer"
  return 0
}

#----------------------------------------------------------------------------------------
# HELPERS (internal functions prefixed with _)
#----------------------------------------------------------------------------------------

function _Invoke-Mux {
  param([string[]]$MuxArgs)
  $prev = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $out = & $script:MuxBin @MuxArgs 2>$null
    return $out
  } catch {
    return @()
  } finally {
    $ErrorActionPreference = $prev
  }
}

function _Mux-Option {
  param([string]$Name)
  $out = _Invoke-Mux @('show-option', '-gqv', $Name)
  if ($null -eq $out) { return '' }
  return (($out -join "`n").Trim())
}

function _Flag-Enabled {
  param([string]$Name)
  $val = (_Mux-Option $Name).ToLowerInvariant()
  return ($val -in @('on', '1', 'true', 'yes'))
}

# Writes directly to stdout so return codes never mix with pipeline output.
function _Out {
  param([string]$Text)
  [Console]::WriteLine($Text)
}

function _Err {
  param([string]$Text)
  [Console]::Error.WriteLine($Text)
}

function _Notify {
  param([string]$Message)
  _Out $Message
  $escaped = $Message.Replace('#', '##')
  _Invoke-Mux @('display-message', $escaped) | Out-Null
}

function _Get-HomeDir {
  if (-not [string]::IsNullOrEmpty($env:USERPROFILE)) { return $env:USERPROFILE }
  return $HOME
}

function _Trim-TrailingSep {
  param([string]$PathValue)
  if ($PathValue -match '^[A-Za-z]:[\\/]?$') { return $PathValue }
  if ($PathValue -eq '/' -or $PathValue -eq '\') { return $PathValue }
  return $PathValue.TrimEnd('/', '\')
}

function _Expand-HomePath {
  param([string]$PathValue)
  $homeDir = _Get-HomeDir
  if ($PathValue -eq '~') { return $homeDir }
  if ($PathValue.StartsWith('~/') -or $PathValue.StartsWith('~\')) {
    return (Join-Path $homeDir $PathValue.Substring(2))
  }
  return $PathValue
}

function _Default-BaseDir {
  $homeDir = _Get-HomeDir
  $xdgRoot = if ($env:XDG_CONFIG_HOME) {
    $env:XDG_CONFIG_HOME
  } else {
    Join-Path $homeDir '.config'
  }
  $xdgPsmux = Join-Path $xdgRoot 'psmux'
  $xdgConf = Join-Path $xdgPsmux 'psmux.conf'
  $homeConf = Join-Path $homeDir '.psmux.conf'

  if ((Test-Path -LiteralPath $xdgConf -PathType Leaf) -and
      (-not (Test-Path -LiteralPath $homeConf -PathType Leaf))) {
    return $xdgPsmux
  }
  return (Join-Path $homeDir '.psmux')
}

function _Plugins-Dir {
  $dir = _Mux-Option '@muxpm_dir'
  if ([string]::IsNullOrWhiteSpace($dir)) {
    $dir = if ($env:MUXPM_DIR) {
      $env:MUXPM_DIR
    } else {
      Join-Path (_Default-BaseDir) 'plugins'
    }
  }
  return (_Trim-TrailingSep (_Expand-HomePath $dir))
}

function _Lockfile-Path {
  param([string]$PluginsDir)
  $lf = _Mux-Option '@muxpm_lockfile'
  if ([string]::IsNullOrWhiteSpace($lf)) {
    $lf = Join-Path $PluginsDir 'muxpm.lock'
  }
  return (_Expand-HomePath $lf)
}

function _Parse-PluginText {
  param([string]$Raw)
  if ([string]::IsNullOrWhiteSpace($Raw)) { return @() }
  $items = New-Object System.Collections.Generic.List[string]
  foreach ($line in ($Raw -split '\r?\n')) {
    $trimmed = $line.Trim()
    if ([string]::IsNullOrEmpty($trimmed) -or $trimmed.StartsWith('#')) { continue }
    $cleaned = ($trimmed -replace '\s+#.*$', '').Trim()
    if ([string]::IsNullOrEmpty($cleaned)) { continue }
    if (_Is-LocalSpec $cleaned) {
      $items.Add($cleaned)
      continue
    }
    foreach ($tok in ($cleaned -split '\s+')) {
      if (-not [string]::IsNullOrEmpty($tok)) { $items.Add($tok) }
    }
  }
  return @($items)
}

function _Warn-SingularPlugin {
  if ($script:WarnedSingularPlugin) { return }
  $script:WarnedSingularPlugin = $true
  $msg = 'muxpm: warning: @plugin is deprecated; use @plugins (set -g overwrites)'
  _Err $msg
  _Invoke-Mux @('display-message', $msg) | Out-Null
}

function _Declared-Plugins {
  $all = New-Object System.Collections.Generic.List[string]
  $seen = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($p in @(_Parse-PluginText (_Mux-Option '@plugins'))) {
    if ($seen.Add($p)) { $all.Add($p) }
  }
  $singular = @(_Parse-PluginText (_Mux-Option '@plugin'))
  if ($singular.Count -gt 0) {
    _Warn-SingularPlugin
    foreach ($p in $singular) {
      if ($seen.Add($p)) { $all.Add($p) }
    }
  }
  return @($all)
}

function _Join-RelPath {
  param(
    [string]$BaseDir,
    [string]$RelPath
  )
  $parts = $RelPath -split '[\\/]'
  $cur = $BaseDir
  foreach ($part in $parts) {
    if (-not [string]::IsNullOrEmpty($part)) {
      $cur = Join-Path $cur $part
    }
  }
  return $cur
}

function _Is-GitRepo {
  param([string]$PathValue)
  if (-not (Test-Path -LiteralPath $PathValue -PathType Container)) { return $false }
  $gitMarker = Join-Path $PathValue '.git'
  return (Test-Path -LiteralPath $gitMarker)
}

function _Has-LocalFiles {
  if ([string]::IsNullOrEmpty($script:ScriptDir)) { return $false }
  $sh = Join-Path $script:ScriptDir 'muxpm.ps1'
  $rc = Join-Path $script:ScriptDir 'reset-theme.conf'
  return ((Test-Path -LiteralPath $sh -PathType Leaf) -and
          (Test-Path -LiteralPath $rc -PathType Leaf))
}

function _Install-LocalFiles {
  param([string]$Dest)
  $srcNorm = [System.IO.Path]::GetFullPath($script:ScriptDir).TrimEnd('/', '\')
  $dstNorm = [System.IO.Path]::GetFullPath($Dest).TrimEnd('/', '\')
  if ($srcNorm -eq $dstNorm) { return }
  Copy-Item -LiteralPath (Join-Path $script:ScriptDir 'muxpm.ps1') `
    -Destination (Join-Path $Dest 'muxpm.ps1') -Force
  Copy-Item -LiteralPath (Join-Path $script:ScriptDir 'reset-theme.conf') `
    -Destination (Join-Path $Dest 'reset-theme.conf') -Force
}

function _Download-File {
  param(
    [string]$Url,
    [string]$OutFile
  )
  if ($Url.StartsWith('file://')) {
    $localSrc = ([System.Uri]$Url).LocalPath
    Copy-Item -LiteralPath $localSrc -Destination $OutFile -Force
    return
  }

  $iwrParams = @{
    Uri = $Url
    OutFile = $OutFile
  }
  $cmdInfo = Get-Command Invoke-WebRequest
  if ($cmdInfo.Parameters.ContainsKey('UseBasicParsing')) {
    $iwrParams['UseBasicParsing'] = $true
  }
  Invoke-WebRequest @iwrParams
}

function _Fetch-RemoteVersion {
  $url = "$($script:BaseUrl)/VERSION"
  $tmpVer = Join-Path ([System.IO.Path]::GetTempPath()) "muxpm-ver-$PID.txt"
  try {
    _Download-File $url $tmpVer
    $raw = Get-Content -LiteralPath $tmpVer -Raw
    if ($null -eq $raw) { return '' }
    return $raw.Trim()
  } catch {
    _Err "muxpm self-update: failed to fetch $url"
    return ''
  } finally {
    Remove-Item -LiteralPath $tmpVer -Force -ErrorAction SilentlyContinue
  }
}

function _Resolve-PowerShellExe {
  if (-not [string]::IsNullOrEmpty($env:MUXPM_PS_EXE)) {
    return $env:MUXPM_PS_EXE
  }
  $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
  if ($pwshCmd) { return $pwshCmd.Source }
  $psCmd = Get-Command powershell.exe -ErrorAction SilentlyContinue
  if ($psCmd) { return $psCmd.Source }
  return 'powershell.exe'
}

# Validates SemVer X.Y.Z (with optional -prerelease/+build) to guard self-update.
function _Is-Semver {
  param([string]$Value)
  return ($Value -match '^\d+\.\d+\.\d+([-+][0-9A-Za-z.+-]+)?$')
}

function _Is-LocalSpec {
  param([string]$Spec)
  return (
    $Spec -eq '~' -or
    $Spec.StartsWith('~/') -or $Spec.StartsWith('~\') -or
    $Spec.StartsWith('/') -or $Spec.StartsWith('\') -or
    $Spec.StartsWith('./') -or $Spec.StartsWith('.\') -or
    $Spec.StartsWith('../') -or $Spec.StartsWith('..\') -or
    ($Spec -match '^[A-Za-z]:[\\/]')
  )
}

function _Parse-Spec {
  param([string]$Spec)

  if (_Is-LocalSpec $Spec) {
    $expanded = _Trim-TrailingSep (_Expand-HomePath $Spec)
    return [PSCustomObject]@{
      Type = 'local'
      Url = ''
      Ref = ''
      RelDir = $expanded
    }
  }

  $repo = $Spec
  $ref = ''
  $hashIdx = $Spec.IndexOf('#')
  if ($hashIdx -ge 0) {
    $repo = $Spec.Substring(0, $hashIdx)
    $ref = $Spec.Substring($hashIdx + 1)
  }

  $kind = 'remote'
  $url = ''
  $pathPart = ''
  if ($repo -match '^(http|https|ssh|git)://') {
    $url = $repo
    $noScheme = $repo -replace '^[a-z]+://', ''
    $slashIdx = $noScheme.IndexOf('/')
    $pathPart = if ($slashIdx -ge 0) { $noScheme.Substring($slashIdx + 1) } else { '' }
  } elseif ($repo.StartsWith('file://')) {
    $kind = 'file'
    $url = $repo
    $pathPart = $repo.Substring(7)
  } elseif ($repo -match '^git@[^:]+:.+/.+') {
    $url = $repo
    $pathPart = $repo.Substring($repo.IndexOf(':') + 1)
  } elseif ($repo.Contains('/')) {
    $kind = 'shorthand'
    $cleanRepo = if ($repo.EndsWith('.git')) {
      $repo.Substring(0, $repo.Length - 4)
    } else {
      $repo
    }
    $url = "https://github.com/$cleanRepo.git"
    $pathPart = $repo
  } else {
    _Err "muxpm: invalid plugin spec: $Spec"
    return $null
  }

  $pathPart = $pathPart.TrimEnd('/', '\')
  if ($pathPart.EndsWith('.git')) {
    $pathPart = $pathPart.Substring(0, $pathPart.Length - 4)
  }
  $segments = @($pathPart -split '[\\/]' | Where-Object { $_ -ne '' })
  if ($segments.Count -lt 2) {
    _Err "muxpm: invalid plugin spec: $Spec"
    return $null
  }

  $repoName = $segments[$segments.Count - 1]
  if ($kind -eq 'shorthand') {
    if ($segments.Count -gt 2) {
      _Err "muxpm: invalid plugin spec: $Spec (missing newline/space?)"
      return $null
    }
    $ownerName = $segments[0]
  } elseif ($kind -eq 'file') {
    $ownerName = $segments[$segments.Count - 2]
  } else {
    $ownerSegs = @($segments | Select-Object -First ($segments.Count - 1))
    $ownerName = $ownerSegs -join '--'
  }

  return [PSCustomObject]@{
    Type = 'git'
    Url = $url
    Ref = $ref
    RelDir = "$ownerName/$repoName"
  }
}

function _Active-GitRelDirs {
  $cmp = [System.StringComparer]::OrdinalIgnoreCase
  $set = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList $cmp
  foreach ($spec in (_Declared-Plugins)) {
    $parsed = _Parse-Spec $spec
    if ($null -ne $parsed -and $parsed.Type -eq 'git') {
      [void]$set.Add($parsed.RelDir)
    }
  }
  return ,$set
}

function _Has-MissingPlugins {
  $pluginsDir = _Plugins-Dir
  foreach ($spec in (_Declared-Plugins)) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed -or $parsed.Type -eq 'local') { continue }
    $target = _Join-RelPath $pluginsDir $parsed.RelDir
    if (-not (_Is-GitRepo $target)) { return $true }
  }
  return $false
}

function _Is-Kept {
  param(
    [string]$Opt,
    [string[]]$Patterns
  )
  foreach ($pat in $Patterns) {
    if ($Opt -like $pat) { return $true }
  }
  return $false
}

function _Reset-UserOptionsScope {
  param(
    [string]$Scope,
    [string[]]$KeepPatterns
  )
  $lines = @(_Invoke-Mux @('show-options', $Scope))
  foreach ($line in $lines) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $opt = ($line -split '\s+', 2)[0]
    if (-not $opt.StartsWith('@')) { continue }
    if ($opt.StartsWith('@muxpm_')) { continue }
    if (_Is-Kept -Opt $opt -Patterns $KeepPatterns) { continue }
    _Invoke-Mux @('set-option', "${Scope}uq", $opt) | Out-Null
  }
}

function _Reset-UserOptions {
  $keepRaw = _Mux-Option '@muxpm_keep'
  $keep = if ([string]::IsNullOrWhiteSpace($keepRaw)) {
    @()
  } else {
    @($keepRaw -split '\s+' | Where-Object { $_ -ne '' })
  }
  _Reset-UserOptionsScope -Scope '-g' -KeepPatterns $keep
  _Reset-UserOptionsScope -Scope '-wg' -KeepPatterns $keep
}

function _Self-ScriptPath {
  if ($script:ScriptPath) {
    return [System.IO.Path]::GetFullPath($script:ScriptPath)
  }
  return (Join-Path (Join-Path (_Default-BaseDir) 'muxpm') 'muxpm.ps1')
}

function _Bind-Action {
  param(
    [string]$Key,
    [string]$Action
  )
  $psExe = _Resolve-PowerShellExe
  $self = _Self-ScriptPath
  $runCmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$self`" $Action"

  if (_Flag-Enabled '@muxpm_popup') {
    $run = "& `"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$self`" $Action"
    $pop = "$run; [Console]::WriteLine(''); [void](Read-Host 'Press Enter to close')"
    $popCmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -Command `"$pop`""
    _Invoke-Mux @(
      'bind-key', '-T', 'prefix', $Key,
      'display-popup', '-E', '-w', '80%', '-h', '60%', $popCmd
    ) | Out-Null
    return
  }

  _Invoke-Mux @('bind-key', '-T', 'prefix', $Key, 'run-shell', $runCmd) | Out-Null
}

function _Bind-Keys {
  $installKey = _Mux-Option '@muxpm_install_key'
  $updateKey = _Mux-Option '@muxpm_update_key'
  $cleanKey = _Mux-Option '@muxpm_clean_key'
  $syncKey = _Mux-Option '@muxpm_sync_key'

  if ([string]::IsNullOrWhiteSpace($installKey)) { $installKey = 'I' }
  if ([string]::IsNullOrWhiteSpace($updateKey)) { $updateKey = 'U' }
  if ([string]::IsNullOrWhiteSpace($cleanKey)) { $cleanKey = 'M-u' }

  _Bind-Action -Key $installKey -Action 'install'
  _Bind-Action -Key $updateKey -Action 'update'
  _Bind-Action -Key $cleanKey -Action 'clean'
  if (-not [string]::IsNullOrWhiteSpace($syncKey)) {
    _Bind-Action -Key $syncKey -Action 'sync'
  }
}

function _Supports-RunShellArgs {
  $ver = ((_Invoke-Mux @('-V')) -join "`n").Trim()
  if ($ver -match '^tmux (master|next-)') { return $true }
  if ($ver -match '^tmux (\d+)\.(\d+)') {
    $maj = [int]$Matches[1]
    $min = [int]$Matches[2]
    return ($maj -gt 3 -or ($maj -eq 3 -and $min -ge 7))
  }
  return $false
}

function _Find-AliasIndex {
  param([string]$Name)
  $lines = @(_Invoke-Mux @('show-options', '-s', 'command-alias'))
  foreach ($line in $lines) {
    if ($line -match '^command-alias\[(\d+)\]\s+"?([^=]+)=') {
      if ($Matches[2] -eq $Name) { return $Matches[1] }
    }
  }
  return ''
}

function _Set-CommandAlias {
  param(
    [string]$Name,
    [string]$Target
  )
  $idx = _Find-AliasIndex -Name $Name
  if (-not [string]::IsNullOrEmpty($idx)) {
    _Invoke-Mux @('set-option', '-sq', "command-alias[$idx]", "$Name=$Target") |
      Out-Null
    return
  }
  _Invoke-Mux @('set-option', '-saq', 'command-alias', "$Name=$Target") | Out-Null
}

function _Alias-Target {
  param([string]$ArgsText)
  $psExe = _Resolve-PowerShellExe
  $self = _Self-ScriptPath
  if (_Flag-Enabled '@muxpm_popup') {
    $run = "& `"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$self`" $ArgsText"
    $pop = "$run; [Console]::WriteLine(''); [void](Read-Host 'Press Enter to close')"
    $popCmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -Command `"$pop`""
    return "display-popup -E -w 80% -h 60% `"$popCmd`""
  }
  $runCmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$self`" $ArgsText"
  return "run-shell '$runCmd'"
}

# Core command alias: <prefix>:muxpm <cmd> (when multiplexer supports #{q:1}).
function _Register-CommandAlias {
  if (-not (_Supports-RunShellArgs)) { return }
  $psExe = _Resolve-PowerShellExe
  $self = _Self-ScriptPath
  $cmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -File `"$self`" #{q:1} #{q:2}"
  _Set-CommandAlias -Name 'muxpm' -Target "run-shell '$cmd'"
}

# Compatibility adapter: <prefix>:muxpm-<cmd> for psmux / tmux < 3.7 and Tab-complete.
# Safe to remove this function and its call in Invoke-Init once #{1} is universal.
function _Register-CompatAliases {
  $subs = @('list', 'install', 'update', 'clean', 'sync', 'lock', 'restore',
    'self-update')
  foreach ($sub in $subs) {
    _Set-CommandAlias -Name "muxpm-$sub" -Target (_Alias-Target -ArgsText $sub)
  }
}

function _Source-PluginDir {
  param([string]$PluginDir)
  if (-not (Test-Path -LiteralPath $PluginDir -PathType Container)) { return }

  # Support psmux synchronous plugin.conf entrypoints
  $pluginConf = Join-Path $PluginDir 'plugin.conf'
  if (Test-Path -LiteralPath $pluginConf -PathType Leaf) {
    _Invoke-Mux @('source-file', '-q', $pluginConf) | Out-Null
  }

  # Support native PowerShell *.ps1 plugin entrypoints
  $psExe = _Resolve-PowerShellExe
  $entries = @(Get-ChildItem -LiteralPath $PluginDir -Filter '*.ps1' -File `
    -ErrorAction SilentlyContinue)
  foreach ($entry in $entries) {
    $prev = $ErrorActionPreference
    try {
      $ErrorActionPreference = 'Continue'
      & $psExe -NoProfile -ExecutionPolicy Bypass -File $entry.FullName *> $null
    } catch {
      # Keep loading remaining plugins if one plugin script fails
    } finally {
      $ErrorActionPreference = $prev
    }
  }
}

function _Source-AllPlugins {
  $pluginsDir = _Plugins-Dir
  foreach ($spec in (_Declared-Plugins)) {
    $parsed = _Parse-Spec $spec
    if ($null -eq $parsed) { continue }
    $dir = if ($parsed.Type -eq 'local') {
      $parsed.RelDir
    } else {
      _Join-RelPath $pluginsDir $parsed.RelDir
    }
    _Source-PluginDir -PluginDir $dir
  }
}

function _Run-Git {
  param([string[]]$GitArgs)
  $prev = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    & git @GitArgs *> $null
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prev
  }
  return ($code -eq 0)
}

function _Run-GitOutput {
  param([string[]]$GitArgs)
  $prev = $ErrorActionPreference
  try {
    $ErrorActionPreference = 'Continue'
    $out = & git @GitArgs 2>$null
    $code = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $prev
  }
  if ($code -ne 0 -or $null -eq $out) { return '' }
  return ($out -join "`n")
}

function _Is-CommitSha {
  param([string]$Value)
  return ($Value -match '^[0-9a-fA-F]{40}$')
}

function _Clone-Plugin {
  param(
    [string]$Url,
    [string]$Ref,
    [string]$Target
  )
  if (-not [string]::IsNullOrWhiteSpace($Ref)) {
    if (_Is-CommitSha $Ref) {
      if (-not (_Run-Git @('clone', '--single-branch', '--recursive', $Url, $Target))) {
        return $false
      }
      if (-not (_Checkout-Sha -Target $Target -Sha $Ref)) { return $false }
      return (_Run-Git @('-C', $Target, 'submodule', 'update', '--init', '--recursive',
        '--depth', '1'))
    }
    return (_Run-Git @(
      '-c', 'advice.detachedHead=false', 'clone', '--depth', '1',
      '--branch', $Ref, '--single-branch', '--recursive', $Url, $Target
    ))
  }
  return (_Run-Git @(
    'clone', '--depth', '1', '--single-branch', '--recursive', $Url, $Target
  ))
}

# Fetches origin <ref|HEAD> and checks out FETCH_HEAD so removing a #tag pin
# transitions cleanly from detached HEAD back to the remote default branch.
function _Update-Plugin {
  param(
    [string]$Target,
    [string]$Ref
  )
  $fetchRef = if ([string]::IsNullOrWhiteSpace($Ref)) { 'HEAD' } else { $Ref }
  if (-not (_Run-Git @('-C', $Target, 'fetch', '--depth', '1', 'origin', $fetchRef))) {
    return $false
  }
  if (-not (_Run-Git @('-C', $Target, 'checkout', '-q', 'FETCH_HEAD'))) {
    return $false
  }
  return (_Run-Git @('-C', $Target, 'submodule', 'update', '--init', '--recursive',
    '--depth', '1'))
}

function _Checkout-Sha {
  param(
    [string]$Target,
    [string]$Sha
  )
  if (_Run-Git @('-C', $Target, 'checkout', '-q', $Sha)) { return $true }
  if (-not (_Run-Git @('-C', $Target, 'fetch', '--depth', '1', 'origin', $Sha))) {
    [void](_Run-Git @('-C', $Target, 'fetch', 'origin'))
  }
  return (_Run-Git @('-C', $Target, 'checkout', '-q', $Sha))
}

#----------------------------------------------------------------------------------------
# ENTRYPOINT
#----------------------------------------------------------------------------------------

exit (Invoke-Main -Cmd $Command -Rest $CommandArgs)
