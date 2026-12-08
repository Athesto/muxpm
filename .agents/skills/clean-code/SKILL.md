---
name: clean-code
description: >-
  Clean Code, refactoring, and Google Shell Style Guide standards for writing,
  reviewing, and refactoring code in this repository (POSIX sh, PowerShell,
  Python, and tests). Use this skill when writing new functions, reviewing code
  quality, refactoring existing logic, auditing code smells, or ensuring shell
  scripts follow Google Shell Style Guide best practices adapted to POSIX sh.
---

# Clean Code & Shell Style Skill

Apply proven Clean Code principles (Robert C. Martin, Martin Fowler) together
with the Google Shell Style Guide, adapted to this repository's strict
zero-dependency and cross-platform contracts.

## 0. Precedence Rule

Always check and obey repository-specific contracts **first**:
1. `AGENTS.md`, `.editorconfig`, `.gitattributes`, and CI/lint checks win over
   any generic style recommendation.
2. Never introduce bashisms into `src/muxpm.sh` or PowerShell 7-only syntax
   into `src/muxpm.ps1`.

---

## 1. Core Clean Code Checklist

### Naming & Intent
- Names must reveal **intent**, not mechanics (`_active_git_rel_dirs`, not
  `_get_list2`).
- Functions use verb-noun or clear predicate names (`_is_semver`, `_is_uint`,
  `_has_missing_plugins`, `_Test-GitRepo`).
- Eliminate magic strings and magic numbers; promote shared values to top-level
  constants (`VERSION`, `MUX_BIN`, `BASE_URL`).
- Use one consistent vocabulary across the codebase (e.g., always `spec`,
  `plugins_dir`, `rel_dir`, `lockfile`).

### Functions & Stepdown Rule
- **Single Responsibility:** each function does one well-defined thing at one
  level of abstraction.
- **Top-Down Layout (Stepdown Rule):** metadata & help -> `main` / dispatcher
  -> public commands -> `_private` helpers -> single entrypoint call.
- **Small & Readable:** split when a function mixes parsing, I/O, and
  reporting, or grows hard to scan in one screen.
- **Explicit Side Effects:** if a function mutates global state (e.g.,
  `_parse_spec` setting `PARSED_*` in POSIX `sh`), document that contract
  immediately above the function.
- **Minimize Arguments:** prefer 0–3 arguments; avoid boolean flag parameters
  that make a function do two unrelated things.

### Control Flow & Guard Clauses
- Prefer **guard clauses / early returns** over nested `if`/`else` trees:
  ```sh
  if ! _is_uint "$major"; then return 1; fi
  ```
- Keep nesting depth shallow (ideally <= 2 levels).
- Fail fast on invalid inputs at system boundaries (CLI args, env vars, remote
  files, lockfiles, plugin specs).

### Comments & Documentation
- **Do not state the obvious.** If a comment repeats the function name, delete
  it or improve the name.
- **Document the *why*, invariants, and non-obvious contracts:**
  - Subtle OS/interpreter bugs (macOS `/bin/sh` heredoc, `dash` `shift`, PS 5.1
    StrictMode).
  - Non-obvious output contracts (globals written by a helper, strict format
    constraints like `X.Y.Z` without `v` prefix).
- **Placement by language:**
  - **Shell (`*.sh`) & PowerShell (`*.ps1`):** brief `# ...` comment directly
    **above** non-trivial functions.
  - **Python (`*.py`):** `"""Docstring."""` on the **first line inside** the
    function (PEP 257).
- Never leave dead or commented-out code behind; Git preserves history.

### Error Handling & Streams
- **stdout** is strictly for command output/data; **stderr** (`>&2` /
  `[Console]::Error.WriteLine`) is strictly for errors and warnings.
- Always check exit statuses explicitly; never swallow errors silently unless
  the failure is intentionally ignorable (and make that intent explicit, e.g.,
  `2>/dev/null || true`).
- Write files atomically when updating critical state (write to `*.tmp.$$`,
  verify success, then `mv`).
- Clean up temporary files on error paths.

### Code Smells & Safe Refactoring
Watch for and resolve:
- **Duplicated logic** -> extract a helper once a pattern repeats 3+ times
  (Rule of Three; avoid premature abstraction for 2 trivial lines).
- **Long parameter/parsing blocks** -> extract dedicated parser/validator
  helpers (e.g., `_is_uint`, `_parse_spec`).
- **Primitive obsession / fragile parsing** -> isolate validation in one place
  instead of repeating ad-hoc checks.
- **YAGNI & KISS** -> solve today's requirement cleanly; do not add speculative
  abstractions or extra dependencies.
- **Safe Refactoring Protocol:**
  1. Confirm tests are green **before** refactoring.
  2. Refactor structure without changing observable behavior.
  3. Re-run lint and full test suite to verify zero regressions.
  4. Keep refactors separate from behavioral feature changes in commits.

---

## 2. Language-Specific Standards

### Shell Scripts (`src/muxpm.sh`, `tests/muxpm.bats`, `.githooks/*`)
Read the full [Google Shell Style Guide reference](./references/google-shell-style-guide.md)
before writing or reviewing non-trivial shell code. It covers quoting,
functions, comments, error handling, naming, portability pitfalls, and the
exact reconciliation between Google's Bash guide and `muxpm`'s strict POSIX
`sh` contract.

### PowerShell (`src/muxpm.ps1`, `tests/muxpm.Tests.ps1`)
- Start with `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`.
- Keep 100% compatibility with **Windows PowerShell 5.1 AND PowerShell 7**:
  no `??`, `&&`, `||`, or ternary `? :`.
- Emit stdout via `_Out` (`[Console]::WriteLine`) so return codes never mix
  with pipeline output.
- Name public commands `Invoke-*` and private helpers `_Verb-Noun`.
- Always quote paths and use `-LiteralPath` when paths may contain wildcards or
  spaces.

### Python (`scripts/*.py`)
- Follow PEP 8 formatting and PEP 257 docstrings.
- Use `from __future__ import annotations`, type hints, and `pathlib.Path`.
- Keep CLI entrypoints thin: parse args in `main()`, delegate work to small,
  testable functions returning explicit exit codes.

---

## 3. Verification Gate

Before finishing any code change or refactor, run:

```sh
just lint   # 90-col guard, no leading tabs, VERSION sync, sh -n, shellcheck
just test   # lint + Bats (Unix) or Pester v5 (Windows)
```

Verify:
- Zero `shellcheck` warnings and zero `sh -n` errors.
- All lines <= 90 characters, 2-space indentation, LF endings, no leading tabs.
- Every new edge case or bug fix has a corresponding unit test.
