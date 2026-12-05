# Cross-platform task runner for muxpm (macOS, Linux, and Windows)
set windows-shell := ["pwsh.exe", "-NoProfile", "-Command"]

python := if os_family() == "windows" { "python" } else { "python3" }

# Show available recipes
default:
  @just --list

# Check line length (<= 90), indentation, version sync, and POSIX sh lint
lint:
  {{python}} -c "import pathlib, re, sys; files = ['src/muxpm.sh', 'src/muxpm.ps1', 'src/reset-theme.conf', 'tests/muxpm.bats', 'tests/muxpm.Tests.ps1', '.githooks/pre-commit']; bad = [f'{f}:{i}: exceeds 90 chars ({len(l)})' for f in files for i, l in enumerate(pathlib.Path(f).read_text(encoding='utf-8').splitlines(), 1) if len(l) > 90] + [f'{f}:{i}: leading tab' for f in files for i, l in enumerate(pathlib.Path(f).read_text(encoding='utf-8').splitlines(), 1) if l.startswith('\t')]; v = pathlib.Path('VERSION').read_text(encoding='utf-8').strip(); bad += [] if re.fullmatch(r'\d+\.\d+\.\d+', v) else [f'Invalid VERSION: {v}']; bad += [] if f\"VERSION='{v}'\" in pathlib.Path('src/muxpm.sh').read_text(encoding='utf-8') else ['src/muxpm.sh version mismatch']; bad += [] if f\"Version = '{v}'\" in pathlib.Path('src/muxpm.ps1').read_text(encoding='utf-8') else ['src/muxpm.ps1 version mismatch']; [print(m, file=sys.stderr) for m in bad]; sys.exit(1 if bad else 0)"
  @just _lint-unix

[unix]
_lint-unix:
  sh -n src/muxpm.sh .githooks/pre-commit
  shellcheck src/muxpm.sh .githooks/pre-commit

[windows]
_lint-unix:
  @Write-Host "Skipping POSIX sh/shellcheck lint on Windows (verified on Unix CI)"

# Run tests for the current platform
test: lint _test-platform

[unix]
_test-platform:
  bats tests

[windows]
_test-platform:
  pwsh -NoProfile -Command "Invoke-Pester -Path tests/muxpm.Tests.ps1 -CI"

# Run PowerShell Pester suite explicitly (works on Windows/macOS/Linux with Pester v5)
test-ps:
  pwsh -NoProfile -Command "Invoke-Pester -Path tests/muxpm.Tests.ps1 -CI"

# Assemble _site/ offline (website + compiled registry + downloadable src/* + VERSION)
build:
  {{python}} scripts/update-registry.py --offline --out-dir _site
  @just _copy-site-assets

# Assemble _site/ fetching live GitHub star counts (used by GitHub Pages workflow)
build-online:
  {{python}} scripts/update-registry.py --out-dir _site
  @just _copy-site-assets

_copy-site-assets:
  {{python}} -c "import pathlib, shutil; out = pathlib.Path('_site'); out.mkdir(exist_ok=True); [shutil.copy2(s, out / d) for s, d in [('website/index.html', 'index.html'), ('src/muxpm.sh', 'muxpm.sh'), ('src/muxpm.ps1', 'muxpm.ps1'), ('src/reset-theme.conf', 'reset-theme.conf'), ('VERSION', 'VERSION'), ('README.md', 'README.md')]]"

# Serve built _site/ locally
serve port="8000": build
  {{python}} -m http.server {{port}} --directory _site

# Atomically bump SemVer version across VERSION, src/muxpm.sh, and src/muxpm.ps1
bump version:
  {{python}} -c "import pathlib, re, sys; v = sys.argv[1]; assert re.fullmatch(r'\d+\.\d+\.\d+', v), f'Expected SemVer X.Y.Z, got {v}'; pathlib.Path('VERSION').write_text(v + '\n', encoding='utf-8'); p_sh = pathlib.Path('src/muxpm.sh'); p_sh.write_text(re.sub(r\"^VERSION='[^']+'\", f\"VERSION='{v}'\", p_sh.read_text(encoding='utf-8'), count=1, flags=re.M), encoding='utf-8'); p_ps = pathlib.Path('src/muxpm.ps1'); p_ps.write_text(re.sub(r\"Version = '[^']+'\", f\"Version = '{v}'\", p_ps.read_text(encoding='utf-8'), count=1), encoding='utf-8'); print(f'Bumped muxpm to {v}')" {{version}}

# Remove build artifacts
clean:
  {{python}} -c "import shutil; shutil.rmtree('_site', ignore_errors=True)"
