# Cross-platform task runner for muxpm (macOS, Linux, and Windows)
set windows-shell := ["pwsh.exe", "-NoProfile", "-Command"]

python := if os_family() == "windows" { "python" } else { "python3" }

# Show available recipes
default:
  @just --list

# Check line length (<= 90), indentation, version sync, and POSIX sh lint
lint:
  {{python}} scripts/tasks.py lint
  @just _lint-unix

[unix]
_lint-unix:
  sh -n src/muxpm.sh
  sh -n .githooks/pre-commit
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
  {{python}} scripts/tasks.py copy-site

# Assemble _site/ fetching live GitHub star counts (used by GitHub Pages workflow)
build-online:
  {{python}} scripts/update-registry.py --out-dir _site
  {{python}} scripts/tasks.py copy-site

# Serve built _site/ locally
serve port="8000": build
  {{python}} -m http.server {{port}} --directory _site

# Atomically bump SemVer version across VERSION, src/muxpm.sh, and src/muxpm.ps1
bump version:
  {{python}} scripts/tasks.py bump {{version}}

# Remove build artifacts
clean:
  {{python}} scripts/tasks.py clean
