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

- `VERSION` — Single SemVer source of truth validated by `just lint` and both test suites (`src/muxpm.sh --version` and `src/muxpm.ps1 --version` must match).
- `justfile` — Cross-platform dev/CI task runner (`just lint`, `just test`, `just build`, `just build-online`, `just serve`, `just bump X.Y.Z`).
- `src/muxpm.sh` + `tests/muxpm.bats` — Unix implementation + 23 Bats tests (incl. `sh -n`, `shellcheck`, `--version`, `self-update`).
- `src/muxpm.ps1` + `tests/muxpm.Tests.ps1` — Windows/`psmux` implementation + 21 Pester v5 tests (incl. AST check, `--version`, `self-update`, spaces, `iex` pipe, `plugin.conf` + `*.ps1`).
- `src/reset-theme.conf` — Shared Layer 1 visual reset.
- `website/index.html` + `website/registry.json` — Trilingual (`ES | EN | PT`) landing page and curated 20-plugin catalog.
- `scripts/tasks.py` + `scripts/update-registry.py` + `.github/workflows/pages.yml` — Compiles `_site/` (fetching live GitHub stars + self-repo stars on push and weekly Mondays `06:00 UTC`, generating `registry.js`/`registry.tsv` without bot git commits, and publishing `muxpm.sh`, `muxpm.ps1`, `reset-theme.conf`, `VERSION` at the Pages root).

```sh
just lint          # 90-col guard, no tabs, VERSION sync, sh -n, shellcheck
just test          # lint + Bats (Unix) or Pester v5 (Windows)
just build         # assemble _site/ offline
just build-online  # assemble _site/ refreshing live GitHub stars
just bump 0.2.0    # update VERSION, src/muxpm.sh, and src/muxpm.ps1 atomically
```

---

## 6. TODO / Próximos pasos

### Código, aprendizaje y pruebas reales
- [ ] **Explicar el código función por función al autor**, con foco especial en la arquitectura de las pruebas (`tests/muxpm.bats` con mock POSIX `tmux` + repos `file://`, y `tests/muxpm.Tests.ps1` en Pester v5 con mock `.ps1` in-process, rutas con espacios y `iex` pipe).
- [ ] **Probar en Windows real con `psmux`**: validar `irm https://athesto.github.io/muxpm/muxpm.ps1 | iex`, `~/.psmux.conf`, `<prefix> I`/`U`/`M-u`, `reset-theme` y `self-update` tanto en Windows PowerShell 5.1 como en `pwsh` 7.

### Documentación visual (README y marca)
- [ ] **Diseñar un logo oficial de `muxpm`** (SVG minimalista para encabezado del `README.md`, favicon de `website/index.html` y tarjeta Open Graph / social preview del repo en GitHub).
- [ ] **Crear animaciones / GIFs para `README.md`** (con `vhs` o `asciinema`):
  - Instalación en 1 comando (`setup`) + carga/instalación en `display-popup`.
  - Cambio de tema en vivo (`catppuccin` → `gruvbox` → `vanilla`) con `reset-theme` sin residuos en la 1.ª recarga (`<prefix> R`).

### Listas oficiales y PRs
- [ ] **Pull Request en `rothgar/awesome-tmux`** (sección de plugin managers).
- [ ] Revisar si aplica contribuir/mencionar en **`tmux-plugins/list`** y en discusiones del ecosistema **`psmux`** (`psmux/psmux`, `psmux/psmux-plugins`).

### Promoción, foros y creadores de contenido
- [ ] **Foros y redes técnicas:**
  - **Reddit:** `r/tmux`, `r/commandline`, `r/unixporn`, `r/dotfiles`, `r/PowerShell` (ángulo Windows + `psmux`).
  - **Discord:** servidores de `tmux`, `psmux`, Neovim, dotfiles y comunidades dev en español.
  - **Comunidades LATAM:** publicar y abrir hilo en **Platzi** y **Código Facilito** (y opcionalmente Dev.to / Show HN).
- [ ] **Mensaje a creadores de contenido:** redactar mensaje corto y concreto (con GIF + problema real que resuelve frente a TPM/PPM) para creadores de terminal/Vim/tmux en inglés y español (p. ej. Typecraft, Dreams of Autonomy, Josean Martinez, Omerxx, Gentleman Programming, etc.).
