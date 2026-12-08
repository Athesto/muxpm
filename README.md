<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="website/assets/logo-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="website/assets/logo-light.svg" />
    <img alt="muxpm" src="website/assets/logo-light.svg" height="64" />
  </picture>
</p>

<p align="center">
  Simple, zero-dependency plugin and theme manager for <strong><code>tmux</code></strong> (Unix) and <strong><code>psmux</code></strong> (native Windows).
</p>

> Landing page, interactive Quickstart, and GitHub-star Plugin Index (ES / EN / PT):
> **[athesto.github.io/muxpm](https://athesto.github.io/muxpm/)**

Built as an explicit, lightweight alternative to:
- **Classic TPM (`tmux-plugins/tpm`)**: flat folder collisions (`catppuccin/tmux` vs `nordtheme/tmux`), fragile `awk` parsing of `.tmux.conf` that breaks `%if` blocks, and stale theme state on reload.
- **PPM (`psmux/psmux-plugins`)**: flat folder collisions, `ExecutionPolicy` blocks, unexpanded `~`/space path bugs, async binding race conditions, and no live theme reset.
- **Heavy frameworks (`oh-my-tmux`)**: thousands of lines coupled to an opinionated theme, widgets, and proprietary `.local` files.
- **Compiled binary managers (`tpack`, `tmuxpanel`, etc.)**: require Go/Rust/Python/Node on every machine.

---

## Philosophy

1. **Mux-first** — Fixed lists and conditionals live in pure multiplexer `.conf` commands (`%if/%elif/%else`, `set-option -ag`, `source-file`, `reset-theme.conf`).
2. **Explicit over magic** — Full commands (`set-option`, `bind-key`, `run-shell`). Source of truth is runtime `@plugins` evaluated by the multiplexer, never regex/awk scraping of config files.
3. **Zero external runtime dependencies**:
   - **Unix (`tmux`)**: pure **POSIX `sh`** (no `bash`, `awk`, `sed`, `grep`) + **`git`**.
   - **Windows (`psmux`)**: native **PowerShell** (Windows PowerShell 5.1+ and PowerShell 7 `pwsh`) + **`git`**.
4. **Clean degradation (`vim-plug` style)** — Copy your `.tmux.conf` / `.psmux.conf` to a fresh machine without `muxpm` and it still loads cleanly with zero errors.
5. **Idempotent reload (`<prefix> R`)** — `reset-theme` restores native visual options (`reset-theme.conf`) and dynamically unsets third-party `@*` options without hardcoding any theme names.
6. **Collision-free storage** — Plugins live under `<plugins_dir>/<owner>/<repo>`. Local paths are loaded in-place and never modified or removed by `update` or `clean`.

---

## 2-Layer Architecture

| Layer | File | Responsibility | Portability |
| --- | --- | --- | --- |
| **Layer 1 (Pure Mux)** | [`src/reset-theme.conf`](src/reset-theme.conf) | Resets ~35 native visual options (`set-option -guq` / `set-window-option -guq`). Never touches `prefix`, `mouse`, `mode-keys`, or keybindings. | **100% shared** between `tmux` and `psmux`. |
| **Layer 2 (Minimal Shell)** | [`src/muxpm.sh`](src/muxpm.sh) / [`src/muxpm.ps1`](src/muxpm.ps1) | Only where a **loop** or **`git`** is unavoidable: clearing dynamic `@*` options (preserving `@muxpm_*` and `@muxpm_keep`), and iterating `@plugins` for `install`/`update`/`clean`/`sync`/`list`/`lock`/`restore`/`self-update`. | Native shell per OS, zero compiled binaries. |

---

## Quickstart

### Unix (`tmux` — macOS / Linux / BSD / WSL)

1. **Install with one command** (creates `~/.tmux/muxpm/` and `~/.tmux/plugins/`, or auto-detects XDG):
   ```sh
   curl -fsSL https://athesto.github.io/muxpm/muxpm.sh | sh -s -- setup
   ```
2. **Add to `~/.tmux.conf`**:
   ```tmux
   # 1. Idempotent theme reset at the top (synchronous, degrades cleanly)
   run-shell '[ -x ~/.tmux/muxpm/muxpm.sh ] && ~/.tmux/muxpm/muxpm.sh reset-theme || true'

   # 2. Parse-time skin selector (%hidden applies on the very first reload)
   %hidden SKIN="catppuccin"

   %if "#{==:#{SKIN},catppuccin}"
     set-option -g @catppuccin_flavor "mocha"
     set-option -ag @plugins '
       catppuccin/tmux#v2.1.3
     '
   %elif "#{==:#{SKIN},gruvbox}"
     set-option -ag @plugins '
       egel/tmux-gruvbox
     '
   %endif

   # Additional plugins (multiline block — Enter separates entries; # comments ignored)
   set-option -ag @plugins '
     tmux-plugins/tmux-resurrect
     # tmux-plugins/tmux-yank
     # ~/dev/my-tmux-plugin
   '

   # Optional feature flags (all default to off)
   # set-option -g @muxpm_lock on
   # set-option -g @muxpm_auto_install on
   # set-option -g @muxpm_popup on

   # 3. Bind keys and load plugins
   run-shell '[ -x ~/.tmux/muxpm/muxpm.sh ] && ~/.tmux/muxpm/muxpm.sh init || true'
   ```
3. **Reload & install**: press `<prefix> R`, then `<prefix> I` (or enable `@muxpm_auto_install on`).

### Windows (`psmux` — PowerShell 5.1+ / `pwsh` 7)

1. **Install with one command** (creates `~/.psmux/muxpm/` and `~/.psmux/plugins/`, or auto-detects XDG):
   ```powershell
   irm https://athesto.github.io/muxpm/muxpm.ps1 | iex
   ```
2. **Add to `~/.psmux.conf`**:
   ```tmux
   # 1. Idempotent theme reset at the top
   run-shell 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.psmux\muxpm\muxpm.ps1" reset-theme'

   # 2. Declare plugins (supports plugin.conf and *.ps1 entrypoints)
   set-option -ag @plugins '
     psmux/psmux-plugins
   '

   # Optional feature flags (all default to off)
   # set-option -g @muxpm_lock on
   # set-option -g @muxpm_auto_install on
   # set-option -g @muxpm_popup on

   # 3. Bind keys (with -ExecutionPolicy Bypass) and load plugins
   run-shell 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.psmux\muxpm\muxpm.ps1" init'
   ```
3. **Reload & install**: reload `~/.psmux.conf` and press `<prefix> I`.

---

## Commands & Feature Flags

| Command | Default Key | Behavior |
| --- | --- | --- |
| `setup [dir]` | *(CLI)* | Installs `muxpm.{sh,ps1}` + `reset-theme.conf` and prepares `plugins/`. |
| `reset-theme` | *(top of conf)* | Sources `reset-theme.conf` and unsets `@*` except `@muxpm_*` and `@muxpm_keep`. |
| `init` | *(bottom of conf)* | Registers keybindings, `:muxpm` / `:muxpm-*` aliases, and loads `*.tmux` (Unix) or `plugin.conf` + `*.ps1` (Windows). |
| `install` | `<prefix> I` / `:muxpm-install` | Shallow-clones (`--depth 1`) missing plugins into `<owner>/<repo>` (supports `#tag`, `#branch`, `#<sha>`), skips local paths. |
| `update` | `<prefix> U` / `:muxpm-update` | Updates git plugins (handles `#ref` switches and detached HEAD → default branch). |
| `clean` | `<prefix> M-u` / `:muxpm-clean` | Removes unused 2-level `<owner>/<repo>` git repos; never touches local or level-1 dirs. |
| `sync` | *(`@muxpm_sync_key`)* / `:muxpm-sync` | Runs `install` → `update` → `clean`. |
| `list` | `:muxpm-list` / `:muxpm list` | Lists declared plugins, `#ref`, and state (`installed`, `local`, `missing`, `invalid`). |
| `lock` | *(CLI, `@muxpm_lock`)* | Writes exact `<owner>/<repo> <sha>` pins to `muxpm.lock`. |
| `restore` | *(CLI, `@muxpm_lock`)* | Checks out locked commits from `muxpm.lock` and reloads. |
| `self-update [--check]` | *(CLI)* | Checks `VERSION` remotely and updates `muxpm` + `reset-theme.conf` atomically. |
| `-v`, `--version` | *(CLI)* | Prints the installed `muxpm` version (unified SemVer across `.sh` and `.ps1`). |

| Feature Flag | Default | Effect |
| --- | --- | --- |
| `@muxpm_lock` | `off` | Enables `lock` and `restore` (`@muxpm_lockfile`). |
| `@muxpm_auto_install` | `off` | Auto-installs missing plugins during `init`. |
| `@muxpm_popup` | `off` | Runs keybound commands inside `display-popup`. |
| `@muxpm_keep` | *(empty)* | Space-separated `@*` wildcard patterns preserved by `reset-theme`. |

---

## Development & Tests

Development tasks use [`just`](https://github.com/casey/just) for identical commands on macOS, Linux, and Windows (`just --list`):

```sh
just lint          # 90-col check, tabs, VERSION sync (sh == ps1), sh -n, shellcheck
just test          # lint + Bats (38 tests on Unix) or Pester v5 (34 tests on Windows)
just build         # assemble _site/ offline (website + compiled registry + src/*)
just serve         # preview _site/ on http://localhost:8000
just bump 0.2.0    # atomically bump VERSION, src/muxpm.sh, and src/muxpm.ps1
```

---

## License

[MIT](LICENSE)
