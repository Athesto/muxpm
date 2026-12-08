# Pester v5 test suite for muxpm.ps1 (works on Windows PowerShell 5.1+, pwsh on
# Windows, macOS, and Linux with isolated mock psmux and local file:// git repos).

BeforeAll {
  $script:RootDir = Split-Path -Parent $PSScriptRoot
  $script:SrcDir = Join-Path $script:RootDir 'src'
  $script:MuxpmScript = Join-Path $script:SrcDir 'muxpm.ps1'
  $script:VersionFile = Join-Path $script:RootDir 'VERSION'
  $script:IsWin = ($env:OS -eq 'Windows_NT')
  $script:PsExe = if ($script:IsWin) {
    $p = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($p) { $p.Source } else { 'powershell.exe' }
  } else {
    (Get-Command pwsh).Source
  }

  function script:New-TestContext {
    $id = [System.Guid]::NewGuid().ToString('N').Substring(0, 10)
    $base = Join-Path ([System.IO.Path]::GetTempPath()) "muxpm-test-$id"
    $state = Join-Path $base 'state'
    $plugins = Join-Path $base 'plugins'
    $loaded = Join-Path $base 'loaded.log'
    New-Item -ItemType Directory -Force -Path $state | Out-Null

    $mockBin = Join-Path $base 'mock-psmux.ps1'
    @'
$st = $env:MOCK_STATE
if ($args.Count -eq 0) { exit 0 }
$cmd = $args[0]
switch ($cmd) {
  '-V' {
    $f = Join-Path $st 'version'
    if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Raw }
  }
  'show-option' {
    $f = Join-Path $st $args[2]
    if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f -Raw }
  }
  'show-options' {
    $f = Join-Path $st ("options" + $args[1])
    if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f }
  }
  'set-option' {
    $tail = @($args | Select-Object -Skip 1)
    Add-Content -LiteralPath (Join-Path $st 'calls.log') `
      -Value ("set-option " + ($tail -join ' '))
  }
  'source-file' {
    Add-Content -LiteralPath (Join-Path $st 'calls.log') `
      -Value "source-file $($args[1]) $($args[2])"
  }
  'bind-key' {
    $tail = @($args | Select-Object -Skip 1)
    Add-Content -LiteralPath (Join-Path $st 'calls.log') `
      -Value ("bind-key " + ($tail -join ' '))
  }
  'display-message' {
    $tail = @($args | Select-Object -Skip 1)
    Add-Content -LiteralPath (Join-Path $st 'calls.log') `
      -Value ("display-message " + ($tail -join ' '))
  }
}
'@ | Set-Content -LiteralPath $mockBin -Encoding UTF8

    return [PSCustomObject]@{
      Base = $base
      State = $state
      Plugins = $plugins
      Loaded = $loaded
      MockBin = $mockBin
    }
  }

  function script:Set-MuxOpt {
    param($Ctx, [string]$Name, [string]$Value)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $Ctx.State $Name), $Value, $utf8)
  }

  function script:To-FileUri {
    param([string]$PathValue)
    $norm = [System.IO.Path]::GetFullPath($PathValue).Replace('\', '/')
    if (-not $norm.StartsWith('/')) { $norm = "/$norm" }
    return "file://$norm"
  }

  function script:New-RemoteRepo {
    param($Ctx, [string]$Owner, [string]$Repo)
    $rdir = Join-Path (Join-Path (Join-Path $Ctx.Base 'remotes') $Owner) $Repo
    New-Item -ItemType Directory -Force -Path $rdir | Out-Null
    & git -C $rdir init -q -b main
    & git -C $rdir config user.email 'test@example.com'
    & git -C $rdir config user.name 'Test'
    $psBody = "Add-Content -LiteralPath `$env:LOADED_LOG -Value 'loaded:$Owner/$Repo'`n"
    Set-Content -LiteralPath (Join-Path $rdir 'plugin.ps1') -Value $psBody -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $rdir 'plugin.conf') `
      -Value "# conf:$Owner/$Repo`n" -Encoding UTF8
    & git -C $rdir add plugin.ps1 plugin.conf
    & git -C $rdir commit -q -m 'v1'
    & git -C $rdir tag v1.0
    return $rdir
  }

  function script:New-LocalPlugin {
    param($Ctx)
    $ldir = Join-Path $Ctx.Base 'local-plugin'
    New-Item -ItemType Directory -Force -Path $ldir | Out-Null
    $psBody = "Add-Content -LiteralPath `$env:LOADED_LOG -Value 'loaded:local'`n"
    Set-Content -LiteralPath (Join-Path $ldir 'local.ps1') -Value $psBody -Encoding UTF8
    return $ldir
  }

  function script:Invoke-Muxpm {
    param($Ctx, [string[]]$ArgsList, [hashtable]$ExtraEnv = @{})
    $saved = @{}
    $envMap = @{
      MOCK_STATE = $Ctx.State
      MUXPM_DIR = $Ctx.Plugins
      LOADED_LOG = $Ctx.Loaded
      MUXPM_MUX = $Ctx.MockBin
      MUXPM_PS_EXE = $script:PsExe
    }
    foreach ($k in $ExtraEnv.Keys) { $envMap[$k] = $ExtraEnv[$k] }

    foreach ($k in $envMap.Keys) {
      $saved[$k] = [System.Environment]::GetEnvironmentVariable($k)
      [System.Environment]::SetEnvironmentVariable($k, $envMap[$k])
    }
    try {
      $prev = $ErrorActionPreference
      $ErrorActionPreference = 'Continue'
      $out = & $script:PsExe -NoProfile -ExecutionPolicy Bypass `
        -File $script:MuxpmScript @ArgsList 2>&1
      $code = $LASTEXITCODE
      $ErrorActionPreference = $prev
      return [PSCustomObject]@{
        ExitCode = $code
        Output = ($out | Out-String)
      }
    } finally {
      foreach ($k in $saved.Keys) {
        [System.Environment]::SetEnvironmentVariable($k, $saved[$k])
      }
    }
  }
}

Describe 'muxpm.ps1' {
  BeforeEach {
    $script:Ctx = New-TestContext
  }

  AfterEach {
    if ($script:Ctx -and (Test-Path -LiteralPath $script:Ctx.Base)) {
      Remove-Item -LiteralPath $script:Ctx.Base -Recurse -Force `
        -ErrorAction SilentlyContinue
    }
  }

  It 'passes PowerShell AST syntax check with zero parse errors' {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
      $script:MuxpmScript, [ref]$tokens, [ref]$errors
    )
    $errors.Count | Should -Be 0
  }

  It 'prints help with --help and with no arguments' {
    $r1 = Invoke-Muxpm $script:Ctx @('--help')
    $r1.ExitCode | Should -Be 0
    $r1.Output | Should -Match 'Commands:'

    $r2 = Invoke-Muxpm $script:Ctx @()
    $r2.ExitCode | Should -Be 0
    $r2.Output | Should -Match 'Usage:'
  }

  It 'rejects unknown commands with non-zero exit' {
    $r = Invoke-Muxpm $script:Ctx @('nonexistent-cmd')
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'Unknown command:'
  }

  It 'setup installs locally into path with spaces and creates plugins dir' {
    $dest = Join-Path $script:Ctx.Base 'My Folder With Spaces'
    $r = Invoke-Muxpm $script:Ctx @('setup', $dest)
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path $dest 'muxpm.ps1') | Should -BeTrue
    Test-Path -LiteralPath (Join-Path $dest 'reset-theme.conf') | Should -BeTrue
    Test-Path -LiteralPath $script:Ctx.Plugins | Should -BeTrue
  }

  It 'setup installs via iex pipe using MUXPM_BASE_URL' {
    $dest = Join-Path $script:Ctx.Base 'piped-muxpm'
    $baseUri = To-FileUri $script:SrcDir
    $scriptText = Get-Content -LiteralPath $script:MuxpmScript -Raw
    $savedHome = $env:MUXPM_HOME
    $savedDir = $env:MUXPM_DIR
    $savedUrl = $env:MUXPM_BASE_URL
    $env:MUXPM_HOME = $dest
    $env:MUXPM_DIR = $script:Ctx.Plugins
    $env:MUXPM_BASE_URL = $baseUri
    try {
      $src = $script:MuxpmScript
      $code = "Invoke-Expression ([System.IO.File]::ReadAllText('$src'))"
      & $script:PsExe -NoProfile -ExecutionPolicy Bypass -Command $code | Out-Null
      $LASTEXITCODE | Should -Be 0
    } finally {
      $env:MUXPM_HOME = $savedHome
      $env:MUXPM_DIR = $savedDir
      $env:MUXPM_BASE_URL = $savedUrl
    }
    Test-Path -LiteralPath (Join-Path $dest 'muxpm.ps1') | Should -BeTrue
    Test-Path -LiteralPath (Join-Path $dest 'reset-theme.conf') | Should -BeTrue
  }

  It 'setup auto-detects XDG psmux config without creating ghost ~/.psmux' {
    $fakeHome = Join-Path $script:Ctx.Base 'xdg-home'
    $xdgPsmux = Join-Path (Join-Path $fakeHome '.config') 'psmux'
    New-Item -ItemType Directory -Force -Path $xdgPsmux | Out-Null
    Set-Content -LiteralPath (Join-Path $xdgPsmux 'psmux.conf') -Value ''

    $r = Invoke-Muxpm $script:Ctx @('setup') @{
      MUXPM_DIR = $null
      MUXPM_HOME = $null
      USERPROFILE = $fakeHome
      XDG_CONFIG_HOME = (Join-Path $fakeHome '.config')
    }
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path (Join-Path $xdgPsmux 'muxpm') 'muxpm.ps1') |
      Should -BeTrue
    Test-Path -LiteralPath (Join-Path $xdgPsmux 'plugins') | Should -BeTrue
    Test-Path -LiteralPath (Join-Path $fakeHome '.psmux') | Should -BeFalse
  }

  It 'install clones colliding repo names, pins #tag, and loads plugin.conf + *.ps1' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    $rB = New-RemoteRepo $script:Ctx 'beta' 'psmux'
    $specA = (To-FileUri $rA) + '#v1.0'
    $specB = To-FileUri $rB
    Set-MuxOpt $script:Ctx '@plugins' "$specA $specB "

    $r = Invoke-Muxpm $script:Ctx @('install')
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux') |
      Should -BeTrue
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'beta') 'psmux') |
      Should -BeTrue

    $loaded = Get-Content -LiteralPath $script:Ctx.Loaded -Raw
    $loaded | Should -Match 'loaded:alpha/psmux'
    $loaded | Should -Match 'loaded:beta/psmux'

    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'source-file -q .*alpha[\\/]psmux[\\/]plugin\.conf'
    $calls | Should -Match 'source-file -q .*beta[\\/]psmux[\\/]plugin\.conf'
  }

  It 'install loads local plugins without touching git' {
    $localDir = New-LocalPlugin $script:Ctx
    Set-MuxOpt $script:Ctx '@plugins' "$localDir "

    $r = Invoke-Muxpm $script:Ctx @('install')
    $r.ExitCode | Should -Be 0
    $r.Output | Should -Match '\[local\]'
    (Get-Content -LiteralPath $script:Ctx.Loaded -Raw) | Should -Match 'loaded:local'
  }

  It 'install fails cleanly on invalid plugin spec' {
    Set-MuxOpt $script:Ctx '@plugins' 'not-a-valid-spec '
    $r = Invoke-Muxpm $script:Ctx @('install')
    $r.ExitCode | Should -Not -Be 0
    $r.Output | Should -Match 'invalid plugin spec'
  }

  It 'list reports missing, installed, and local plugin states' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    $localDir = New-LocalPlugin $script:Ctx
    Set-MuxOpt $script:Ctx '@plugins' "$((To-FileUri $rA))#v1.0 $localDir "

    $r1 = Invoke-Muxpm $script:Ctx @('list')
    $r1.ExitCode | Should -Be 0
    $r1.Output | Should -Match '\[missing\].*alpha/psmux \(v1\.0\)'
    $r1.Output | Should -Match '\[local\]'

    [void](Invoke-Muxpm $script:Ctx @('install'))
    $r2 = Invoke-Muxpm $script:Ctx @('list')
    $r2.ExitCode | Should -Be 0
    $r2.Output | Should -Match '\[installed\].*alpha/psmux \(v1\.0\)'
  }

  It 'init binds default keys with ExecutionPolicy Bypass and loads plugins' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) "
    [void](Invoke-Muxpm $script:Ctx @('install'))
    Remove-Item -LiteralPath $script:Ctx.Loaded -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $script:Ctx.State 'calls.log') `
      -Force -ErrorAction SilentlyContinue

    $r = Invoke-Muxpm $script:Ctx @('init')
    $r.ExitCode | Should -Be 0
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'bind-key -T prefix I run-shell .*-ExecutionPolicy Bypass'
    $calls | Should -Match 'bind-key -T prefix U run-shell .*-ExecutionPolicy Bypass'
    $calls | Should -Match 'bind-key -T prefix M-u run-shell .*-ExecutionPolicy Bypass'
    $loaded = Get-Content -LiteralPath $script:Ctx.Loaded -Raw
    $loaded | Should -Match 'loaded:alpha/psmux'
  }

  It 'init binds display-popup when @muxpm_popup is on and honors @muxpm_sync_key' {
    Set-MuxOpt $script:Ctx '@muxpm_popup' 'on'
    Set-MuxOpt $script:Ctx '@muxpm_sync_key' 'M-s'

    $r = Invoke-Muxpm $script:Ctx @('init')
    $r.ExitCode | Should -Be 0
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'bind-key -T prefix I display-popup'
    $calls | Should -Match 'bind-key -T prefix M-s display-popup'
  }

  It 'init auto-installs missing plugins when @muxpm_auto_install is on' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    Set-MuxOpt $script:Ctx '@muxpm_auto_install' 'on'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) "

    $r = Invoke-Muxpm $script:Ctx @('init')
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux') |
      Should -BeTrue
    $loaded = Get-Content -LiteralPath $script:Ctx.Loaded -Raw
    $loaded | Should -Match 'loaded:alpha/psmux'
  }

  It 'update transitions from detached #tag back to remote default HEAD' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    Set-MuxOpt $script:Ctx '@plugins' "$((To-FileUri $rA))#v1.0 "
    [void](Invoke-Muxpm $script:Ctx @('install'))

    Add-Content -LiteralPath (Join-Path $rA 'plugin.ps1') -Value '# v2'
    & git -C $rA commit -q -am 'v2'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) "

    $r = Invoke-Muxpm $script:Ctx @('update')
    $r.ExitCode | Should -Be 0
    $alphaDir = Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux'
    $installedFile = Join-Path $alphaDir 'plugin.ps1'
    (Get-Content -LiteralPath $installedFile -Raw) | Should -Match '# v2'
  }

  It 'clean removes unused <owner>/<repo> git repos, preserves local and level-1 dirs' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    $rB = New-RemoteRepo $script:Ctx 'beta' 'psmux'
    $localDir = New-LocalPlugin $script:Ctx
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) $(To-FileUri $rB) $localDir "
    [void](Invoke-Muxpm $script:Ctx @('install'))

    $legacy = Join-Path (Join-Path $script:Ctx.Plugins 'legacy-ppm') '.git'
    New-Item -ItemType Directory -Force -Path $legacy | Out-Null

    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) $localDir "
    $r = Invoke-Muxpm $script:Ctx @('clean')
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux') |
      Should -BeTrue
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'beta') 'psmux') |
      Should -BeFalse
    Test-Path -LiteralPath (Join-Path $script:Ctx.Plugins 'beta') | Should -BeFalse
    Test-Path -LiteralPath $localDir | Should -BeTrue
    Test-Path -LiteralPath $legacy | Should -BeTrue
  }

  It 'sync installs missing, updates active, and cleans removed plugins' {
    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    $rB = New-RemoteRepo $script:Ctx 'beta' 'psmux'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rB) "
    [void](Invoke-Muxpm $script:Ctx @('install'))

    Add-Content -LiteralPath (Join-Path $rA 'plugin.ps1') -Value '# alpha v2'
    & git -C $rA commit -q -am 'v2'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) "

    $r = Invoke-Muxpm $script:Ctx @('sync')
    $r.ExitCode | Should -Be 0
    $alphaDir = Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux'
    $installedFile = Join-Path $alphaDir 'plugin.ps1'
    (Get-Content -LiteralPath $installedFile -Raw) | Should -Match '# alpha v2'
    Test-Path -LiteralPath (Join-Path (Join-Path $script:Ctx.Plugins 'beta') 'psmux') |
      Should -BeFalse
  }

  It 'lock & restore refused when flag off, and save/restore SHAs when flag on' {
    $rOff1 = Invoke-Muxpm $script:Ctx @('lock')
    $rOff1.ExitCode | Should -Not -Be 0
    $rOff1.Output | Should -Match 'disabled'

    $rOff2 = Invoke-Muxpm $script:Ctx @('restore')
    $rOff2.ExitCode | Should -Not -Be 0
    $rOff2.Output | Should -Match 'disabled'

    $rA = New-RemoteRepo $script:Ctx 'alpha' 'psmux'
    Set-MuxOpt $script:Ctx '@muxpm_lock' 'on'
    Set-MuxOpt $script:Ctx '@plugins' "$((To-FileUri $rA))#v1.0 "
    [void](Invoke-Muxpm $script:Ctx @('install'))

    $installedDir = Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'psmux'
    $v1Sha = (& git -C $installedDir rev-parse HEAD).Trim()

    $rLock = Invoke-Muxpm $script:Ctx @('lock')
    $rLock.ExitCode | Should -Be 0
    (Get-Content -LiteralPath (Join-Path $script:Ctx.Plugins 'muxpm.lock') -Raw) |
      Should -Match "alpha/psmux $v1Sha"

    Add-Content -LiteralPath (Join-Path $rA 'plugin.ps1') -Value '# v2'
    & git -C $rA commit -q -am 'v2'
    Set-MuxOpt $script:Ctx '@plugins' "$(To-FileUri $rA) "
    [void](Invoke-Muxpm $script:Ctx @('update'))
    (& git -C $installedDir rev-parse HEAD).Trim() | Should -Not -Be $v1Sha

    $rRest = Invoke-Muxpm $script:Ctx @('restore')
    $rRest.ExitCode | Should -Be 0
    (& git -C $installedDir rev-parse HEAD).Trim() | Should -Be $v1Sha
  }

  It 'reset-theme sources reset-theme.conf and clears @* except @muxpm_* and keep' {
    Set-MuxOpt $script:Ctx '@muxpm_keep' '@continuum-* @custom_keep'
    @(
      'prefix C-s'
      '@muxpm_dir ~/.psmux/plugins'
      '@muxpm_keep "@continuum-* @custom_keep"'
      '@continuum-save-interval 15'
      '@custom_keep yes'
      '@catppuccin_flavor mocha'
      '@any_theme_var 123'
    ) | Set-Content -LiteralPath (Join-Path $script:Ctx.State 'options-g') -Encoding UTF8
    @(
      'mode-keys vi'
      '@win_theme_var 1'
    ) | Set-Content -LiteralPath (Join-Path $script:Ctx.State 'options-wg') -Encoding UTF8

    $r = Invoke-Muxpm $script:Ctx @('reset-theme')
    $r.ExitCode | Should -Be 0
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'source-file -q .*reset-theme\.conf'
    $calls | Should -Match 'set-option -guq @catppuccin_flavor'
    $calls | Should -Match 'set-option -guq @any_theme_var'
    $calls | Should -Match 'set-option -wguq @win_theme_var'
    $calls | Should -Not -Match '@muxpm_dir'
    $calls | Should -Not -Match '@muxpm_keep'
    $calls | Should -Not -Match '@continuum-save-interval'
    $calls | Should -Not -Match '@custom_keep'
    $calls | Should -Not -Match 'prefix'
  }

  It 'version matches root VERSION file and SemVer format' {
    $expected = (Get-Content -LiteralPath $script:VersionFile -Raw).Trim()
    $expected | Should -Match '^\d+\.\d+\.\d+$'

    $r1 = Invoke-Muxpm $script:Ctx @('--version')
    $r1.ExitCode | Should -Be 0
    $r1.Output.Trim() | Should -Be "muxpm $expected"

    $r2 = Invoke-Muxpm $script:Ctx @('-v')
    $r2.ExitCode | Should -Be 0
    $r2.Output.Trim() | Should -Be "muxpm $expected"
  }

  It 'self-update --check reports up-to-date and available update' {
    $remote = Join-Path $script:Ctx.Base 'remote'
    New-Item -ItemType Directory -Force -Path $remote | Out-Null
    Copy-Item -LiteralPath $script:VersionFile -Destination (Join-Path $remote 'VERSION')
    $uri = To-FileUri $remote

    $r1 = Invoke-Muxpm $script:Ctx @('self-update', '--check') @{ MUXPM_BASE_URL = $uri }
    $r1.ExitCode | Should -Be 0
    $r1.Output | Should -Match 'up to date'

    Set-Content -LiteralPath (Join-Path $remote 'VERSION') -Value '9.9.9' -Encoding UTF8
    $r2 = Invoke-Muxpm $script:Ctx @('self-update', '--check') @{ MUXPM_BASE_URL = $uri }
    $r2.ExitCode | Should -Be 0
    $r2.Output | Should -Match 'update available:.*9\.9\.9'
  }

  It 'self-update downloads new muxpm.ps1 and reset-theme.conf atomically' {
    $inst = Join-Path $script:Ctx.Base 'inst'
    $remote = Join-Path $script:Ctx.Base 'remote'
    New-Item -ItemType Directory -Force -Path $remote | Out-Null
    [void](Invoke-Muxpm $script:Ctx @('setup', $inst))

    Set-Content -LiteralPath (Join-Path $remote 'VERSION') -Value '9.9.9' -Encoding UTF8
    $orig = Get-Content -LiteralPath $script:MuxpmScript -Raw
    $patched = $orig -replace "Version = '[^']+'", "Version = '9.9.9'"
    Set-Content -LiteralPath (Join-Path $remote 'muxpm.ps1') `
      -Value $patched -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $remote 'reset-theme.conf') `
      -Value '# updated reset' -Encoding UTF8

    $instScript = Join-Path $inst 'muxpm.ps1'
    $savedUrl = $env:MUXPM_BASE_URL
    $savedMux = $env:MUXPM_MUX
    $env:MUXPM_BASE_URL = To-FileUri $remote
    $env:MUXPM_MUX = $script:Ctx.MockBin
    try {
      $out = & $script:PsExe -NoProfile -ExecutionPolicy Bypass `
        -File $instScript 'self-update' 2>&1
      $LASTEXITCODE | Should -Be 0
      ($out | Out-String) | Should -Match 'updated:.*9\.9\.9'

      $verOut = & $script:PsExe -NoProfile -ExecutionPolicy Bypass `
        -File $instScript '--version' 2>&1
      $LASTEXITCODE | Should -Be 0
      ($verOut | Out-String).Trim() | Should -Be 'muxpm 9.9.9'
    } finally {
      $env:MUXPM_BASE_URL = $savedUrl
      $env:MUXPM_MUX = $savedMux
    }
    (Get-Content -LiteralPath (Join-Path $inst 'reset-theme.conf') -Raw) |
      Should -Match '# updated reset'
  }

  It 'multiline @plugins ignores # comment lines and inline comments, keeps #ref' {
    $u1 = To-FileUri (New-RemoteRepo $script:Ctx 'alpha' 'tmux')
    $u2 = To-FileUri (New-RemoteRepo $script:Ctx 'beta' 'notify')
    $u3 = To-FileUri (New-RemoteRepo $script:Ctx 'gamma' 'disabled')

    $val = "`n  $u1#v1.0  # pinned version`n  # $u3`n  $u2`n"
    Set-MuxOpt $script:Ctx '@plugins' $val

    $res = Invoke-Muxpm $script:Ctx @('install')
    $res.ExitCode | Should -Be 0
    $p1 = Join-Path (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'tmux') '.git'
    $p2 = Join-Path (Join-Path (Join-Path $script:Ctx.Plugins 'beta') 'notify') '.git'
    $p3 = Join-Path (Join-Path $script:Ctx.Plugins 'gamma') 'disabled'
    (Test-Path -LiteralPath $p1) | Should -BeTrue
    (Test-Path -LiteralPath $p2) | Should -BeTrue
    (Test-Path -LiteralPath $p3) | Should -BeFalse
  }

  It 'singular @plugin still installs plugin and emits deprecation warning once' {
    $u1 = To-FileUri (New-RemoteRepo $script:Ctx 'alpha' 'notify')
    Set-MuxOpt $script:Ctx '@plugin' $u1

    $res = Invoke-Muxpm $script:Ctx @('install')
    $res.ExitCode | Should -Be 0
    $p1 = Join-Path (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'notify') '.git'
    (Test-Path -LiteralPath $p1) | Should -BeTrue
    $res.Output | Should -Match 'warning: @plugin is deprecated; use @plugins'
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log')
    @($calls | Where-Object { $_ -match '@plugin is deprecated' }).Count | Should -Be 1
  }

  It 'clean keeps an active plugin whose on-disk case differs from @plugins' {
    $repoDir = Join-Path (Join-Path $script:Ctx.Plugins 'owner') 'repo'
    New-Item -ItemType Directory -Force -Path $repoDir | Out-Null
    & git -C $repoDir init -q
    Set-MuxOpt $script:Ctx '@plugins' 'Owner/Repo'

    $r = Invoke-Muxpm $script:Ctx @('clean')
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath $repoDir | Should -BeTrue
  }

  It 'clean preserves nested repos under a legacy level-1 git repo' {
    $tpmDir = Join-Path $script:Ctx.Plugins 'tpm'
    $nestedDir = Join-Path $tpmDir 'plugins'
    New-Item -ItemType Directory -Force -Path $nestedDir | Out-Null
    & git -C $tpmDir init -q
    & git -C $nestedDir init -q
    Set-MuxOpt $script:Ctx '@plugins' ''

    $r = Invoke-Muxpm $script:Ctx @('clean')
    $r.ExitCode | Should -Be 0
    Test-Path -LiteralPath (Join-Path $nestedDir '.git') | Should -BeTrue
  }

  It 'list reports duplicate declared specs only once' {
    Set-MuxOpt $script:Ctx '@plugins' "owner/repo`nother/tool`nowner/repo"

    $r = Invoke-Muxpm $script:Ctx @('list')
    $r.ExitCode | Should -Be 0
    $lines = @($r.Output -split '\r?\n' | Where-Object { $_ -match 'owner/repo' })
    $lines.Count | Should -Be 1
  }

  It 'parse flattens nested remote groups and rejects 3-part shorthand' {
    $val = @(
      'https://gitlab.com/group/sub/repo.git',
      'https://gitlab.com/other/sub/repo.git',
      'catppuccin/tmuxtmux-plugins/tmux-resurrect'
    ) -join "`n"
    Set-MuxOpt $script:Ctx '@plugins' $val

    $r = Invoke-Muxpm $script:Ctx @('list')
    $r.ExitCode | Should -Be 0
    $r.Output | Should -Match 'group--sub/repo'
    $r.Output | Should -Match 'other--sub/repo'
    $r.Output | Should -Match '\[invalid\]'
    $r.Output | Should -Match 'missing newline/space\?'
  }

  It 'self-update --check accepts pre-release SemVer and rejects double dots' {
    $remote = Join-Path $script:Ctx.Base 'remote-sem'
    New-Item -ItemType Directory -Force -Path $remote | Out-Null
    $uri = To-FileUri $remote

    Set-Content -LiteralPath (Join-Path $remote 'VERSION') -Value '0.2.0-rc.1' `
      -Encoding UTF8
    $r1 = Invoke-Muxpm $script:Ctx @('self-update', '--check') @{ MUXPM_BASE_URL = $uri }
    $r1.ExitCode | Should -Be 0
    $r1.Output | Should -Match 'update available:.*0\.2\.0-rc\.1'

    Set-Content -LiteralPath (Join-Path $remote 'VERSION') -Value '1..2' -Encoding UTF8
    $r2 = Invoke-Muxpm $script:Ctx @('self-update', '--check') @{ MUXPM_BASE_URL = $uri }
    $r2.ExitCode | Should -Be 1
    $r2.Output | Should -Match 'invalid remote version'
  }

  It 'local path supports spaces in local plugin directories' {
    $ldir = Join-Path (Join-Path $script:Ctx.Base 'my plugins') 'foo'
    New-Item -ItemType Directory -Force -Path $ldir | Out-Null
    $psBody = "Add-Content -LiteralPath `$env:LOADED_LOG -Value 'loaded:spaced'`n"
    Set-Content -LiteralPath (Join-Path $ldir 'spaced.ps1') -Value $psBody -Encoding UTF8
    Set-MuxOpt $script:Ctx '@plugins' $ldir

    $r1 = Invoke-Muxpm $script:Ctx @('list')
    $r1.ExitCode | Should -Be 0
    $r1.Output | Should -Match '\[local\].*my plugins[\\/]foo'

    $r2 = Invoke-Muxpm $script:Ctx @('install')
    $r2.ExitCode | Should -Be 0
    (Get-Content -LiteralPath $script:Ctx.Loaded -Raw) | Should -Match 'loaded:spaced'
  }

  It 'self-update rejects downloaded script with mismatched version' {
    $inst = Join-Path $script:Ctx.Base 'inst-bad'
    $remote = Join-Path $script:Ctx.Base 'remote-bad'
    New-Item -ItemType Directory -Force -Path $remote | Out-Null
    [void](Invoke-Muxpm $script:Ctx @('setup', $inst))

    Set-Content -LiteralPath (Join-Path $remote 'VERSION') -Value '9.9.9' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $remote 'muxpm.ps1') `
      -Value "Write-Output 'bogus'" -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $remote 'reset-theme.conf') `
      -Value '# bogus' -Encoding UTF8

    $instScript = Join-Path $inst 'muxpm.ps1'
    $before = (& $script:PsExe -NoProfile -ExecutionPolicy Bypass `
      -File $instScript '--version' 2>&1 | Out-String).Trim()
    $savedUrl = $env:MUXPM_BASE_URL
    $savedMux = $env:MUXPM_MUX
    $env:MUXPM_BASE_URL = To-FileUri $remote
    $env:MUXPM_MUX = $script:Ctx.MockBin
    try {
      $out = & $script:PsExe -NoProfile -ExecutionPolicy Bypass `
        -File $instScript 'self-update' 2>&1
      $LASTEXITCODE | Should -Not -Be 0
      ($out | Out-String) | Should -Match 'failed verification'
      $after = (& $script:PsExe -NoProfile -ExecutionPolicy Bypass `
        -File $instScript '--version' 2>&1 | Out-String).Trim()
      $after | Should -Be $before
    } finally {
      $env:MUXPM_BASE_URL = $savedUrl
      $env:MUXPM_MUX = $savedMux
    }
  }

  It 'install accepts a 40-char commit SHA ref' {
    $rdir = New-RemoteRepo $script:Ctx 'alpha' 'sha'
    $sha = (& git -C $rdir rev-parse HEAD).Trim()
    Add-Content -LiteralPath (Join-Path $rdir 'plugin.conf') -Value '# v2'
    & git -C $rdir commit -q -am 'v2'
    Set-MuxOpt $script:Ctx '@plugins' ((To-FileUri $rdir) + "#$sha")

    $r = Invoke-Muxpm $script:Ctx @('install')
    $r.ExitCode | Should -Be 0
    $got = (& git -C (Join-Path (Join-Path $script:Ctx.Plugins 'alpha') 'sha') `
      rev-parse HEAD).Trim()
    $got | Should -Be $sha
  }

  It 'notify escapes # format sequences and popup binding uses -File without Write-Host' {
    Set-MuxOpt $script:Ctx '@muxpm_lock' 'on'
    Set-MuxOpt $script:Ctx '@muxpm_lockfile' (Join-Path $script:Ctx.Base 'lock#{pane_id}')
    Set-MuxOpt $script:Ctx '@plugins' 'owner/repo'
    $r1 = Invoke-Muxpm $script:Ctx @('lock')
    $r1.ExitCode | Should -Be 0

    Set-MuxOpt $script:Ctx '@muxpm_popup' 'on'
    $r2 = Invoke-Muxpm $script:Ctx @('init')
    $r2.ExitCode | Should -Be 0

    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match '##\{pane_id\}'
    $calls | Should -Not -Match 'lock#\{pane_id\}'
    $calls | Should -Match 'display-popup.*-File'
    $calls | Should -Not -Match 'Write-Host'
  }

  It 'init registers muxpm-* compat aliases and updates existing index idempotently' {
    Set-Content -LiteralPath (Join-Path $script:Ctx.State 'options-s') `
      -Value 'command-alias[7] "muxpm-list=run-shell old"' -Encoding UTF8

    $r = Invoke-Muxpm $script:Ctx @('init')
    $r.ExitCode | Should -Be 0
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'set-option -sq command-alias\[7\] muxpm-list=run-shell'
    $calls | Should -Match 'set-option -saq command-alias muxpm-sync=run-shell'
    $calls | Should -Not -Match 'command-alias muxpm='
  }

  It 'init registers muxpm arg alias when multiplexer supports tmux >= 3.7' {
    Set-Content -LiteralPath (Join-Path $script:Ctx.State 'version') `
      -Value 'tmux 3.7b' -Encoding UTF8

    $r = Invoke-Muxpm $script:Ctx @('init')
    $r.ExitCode | Should -Be 0
    $calls = Get-Content -LiteralPath (Join-Path $script:Ctx.State 'calls.log') -Raw
    $calls | Should -Match 'set-option -saq command-alias muxpm=run-shell'
    $calls | Should -Match '#\{q:1\} #\{q:2\}'
  }
}
