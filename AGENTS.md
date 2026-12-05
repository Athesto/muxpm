# AGENTS.md — Engineering Context & Contract for `Athesto/muxpm`

> Persistent technical context for AI agents and contributors working on **`muxpm`** — the simple, zero-dependency plugin and theme manager for **`tmux`** and **`psmux`**.

---

## 1. Mission & Non-Goals

`muxpm` manages plugins and idempotent theme resets for both `tmux` (Unix) and `psmux` (Windows) with **zero external runtime dependencies** beyond the OS native shell and `git`.

**Non-goals:**
- Never bundle an opinionated theme or touch user behavior options (`prefix`, `mouse`, `mode-keys`, `base-index`, `default-terminal`).
- Never scrape `.tmux.conf` / `.psmux.conf` with `awk`/`sed`/`grep`/regex. Always read runtime `@plugins` from the multiplexer.
- Never hardcode third-party theme names (`catppuccin`, `gruvbox`, `dracula`, etc.) in `muxpm.sh` or `muxpm.ps1`.
- Keep all optional features (`@muxpm_lock`, `@muxpm_auto_install`, `@muxpm_popup`) disabled (`off`) by default.

---

## 2. 2-Layer Architecture

1. **Layer 1 — `reset-theme.conf` (pure mux commands):** 100% shared between `tmux` and `psmux`. Resets ~35 native visual options via `set-option -guq` / `set-window-option -guq`.
2. **Layer 2 — `muxpm.sh` (POSIX `sh`) & `muxpm.ps1` (PowerShell 5.1+ / 7):** Implements only operations requiring loops or `git` (`setup`, `reset-theme` generic `@*` cleanup, `init`, `install`, `update`, `clean`, `sync`, `list`, `lock`, `restore`).

---

## 3. Strict Coding Conventions

Enforced by `.editorconfig`, `.gitattributes`, `.githooks/pre-commit`, and `.github/workflows/ci.yml`:
- **2 spaces** indentation, **no leading tabs**, **≤ 90 characters per line**, **LF** line endings across `*.sh`, `*.ps1`, `*.conf`, `*.bats`.
- **Top-down layout:** metadata & help → `main` / `Invoke-Main` → public commands → `_private` helpers → single-line entrypoint.
- **Guard clauses / early returns** (avoid nested `if` blocks).
- **`muxpm.sh`:** strict POSIX `sh` (`#!/bin/sh`, `set -eu`), zero `awk`/`sed`/`grep`, 0 `shellcheck` warnings, 0 `sh -n` errors, `export GIT_TERMINAL_PROMPT=0`.
- **`muxpm.ps1`:** `Set-StrictMode -Version Latest`, compatible with **Windows PowerShell 5.1+ AND PowerShell 7 (`pwsh`)** (no `??`, `&&`, `||`, or ternary `? :`), `$env:GIT_TERMINAL_PROMPT = '0'`, always emit stdout via `[Console]::WriteLine` (`_Out`) so return codes never mix with pipeline output, always bind with `-NoProfile -ExecutionPolicy Bypass -File "..."`, never pass unexpanded `~` to `-File`, support spaces in `$env:USERPROFILE`, and load both `plugin.conf` and `*.ps1` entrypoints.

---

## 4. Key Technical Findings (Do Not Regress)

1. **`%hidden SKIN` vs `@skin` double-reload bug in tmux:** `source-file` evaluates `%if` at parse time before executing queued `set-option`. Always document `%hidden SKIN="..."` + synchronous `run-shell`.
2. **macOS `/bin/sh` heredoc bug:** never put `)` inside `VAR=$(cat <<EOF ... EOF)`. Use a `_print_help()` function directly.
3. **PowerShell pipeline vs `exit`:** never mix `Write-Output` with `return <int>` inside `exit (Invoke-Main ...)`. Use `_Out` (`[Console]::WriteLine`) and guard `$MyInvocation.MyCommand` under StrictMode so `irm .../muxpm.ps1 | iex` runs `setup` cleanly.
4. **Detached HEAD updates:** `_update_plugin` / `_Update-Plugin` always fetch `origin ${ref:-HEAD}` and checkout `FETCH_HEAD` so removing a `#tag` transitions cleanly back to the remote default branch.
5. **Safe `clean`:** only deletes 2-level `<owner>/<repo>` directories containing `.git`; preserves local paths and legacy level-1 `tpm`/`ppm` folders.
6. **Offline-friendly `index.html`:** loads `./registry.js` (`window.MUXPM_REGISTRY`) generated from `registry.json` so it works over `file://` without CORS errors.

---

## 5. Repository Map & Verification Commands

- `muxpm.sh` + `tests/muxpm.bats` — Unix implementation + 20 Bats tests (incl. `sh -n` & `shellcheck`).
- `muxpm.ps1` + `tests/muxpm.Tests.ps1` — Windows/`psmux` implementation + 18 Pester v5 tests (incl. AST syntax check, spaces in paths, `iex` pipe, `plugin.conf` + `*.ps1`, `ExecutionPolicy Bypass`).
- `reset-theme.conf` — Shared Layer 1 visual reset.
- `index.html` — Trilingual (`ES | EN | PT`) landing page, live `reset-theme` simulator, Unix (`tmux`) + Windows (`psmux`) Quickstart builder, GitHub stars badge for `Athesto/muxpm`, and star-ranked Plugin Index (`#indice`).
- `registry.json` / `registry.js` / `registry.tsv` + `scripts/update-registry.py` — Curated 20-plugin catalog + self-repo stars, refreshed daily via `.github/workflows/ci.yml`.

```sh
# Unix lint + tests
bats tests

# Line-length guard (<= 90 chars)
awk 'length($0) > 90 { print FILENAME ":" NR " (" length($0) "): " $0; err=1 } END { exit err }' \
  muxpm.sh muxpm.ps1 reset-theme.conf tests/muxpm.bats tests/muxpm.Tests.ps1 .githooks/pre-commit

# PowerShell tests (Windows / macOS / Linux with Pester v5)
pwsh -NoProfile -Command 'Invoke-Pester -Path tests/muxpm.Tests.ps1 -CI'

# Regenerate registry.js and registry.tsv offline
python3 scripts/update-registry.py --offline
```
