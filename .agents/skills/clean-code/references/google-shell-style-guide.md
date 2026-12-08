# Google Shell Style Guide (Complete Reference, Adapted for POSIX `sh` & `muxpm`)

Complete reference covering every section of the official
[Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html),
explicitly reconciled with `muxpm`'s strict **POSIX `sh`** (`#!/bin/sh`)
contract so agents never accidentally introduce bashisms or contradict
`AGENTS.md`.

---

## 1. Background

### Which Shell to Use
- **Google default:** Bash (`#!/bin/bash`) is the only shell permitted for
  executables.
- **`muxpm` override (MANDATORY for `src/muxpm.sh`):** Use `#!/bin/sh` with
  `set -eu` for zero-dependency portability across `dash` (Debian/Ubuntu),
  macOS `/bin/sh`, and BusyBox `ash`. Zero `awk`/`sed`/`grep` and zero
  bashisms.

### When to Use Shell
- Use shell for small utilities or wrapper scripts (~100 lines) that call other
  utilities and manipulate small amounts of data.
- Rewrite in a structured language (e.g., Python) if performance matters, if
  you need complex data structures/maps/nested arrays, or if the script grows
  hard to maintain.
- **`muxpm` context:** `src/muxpm.sh` stays in POSIX `sh` because Unix
  machines with `tmux` are only guaranteed to have `/bin/sh` and `git`;
  build/dev tooling lives in `scripts/*.py`.

---

## 2. Shell Files and Interpreter Invocation

### File Extensions
- **Executables:** No extension (preferred if installed on `PATH`) or `.sh`.
- **Libraries (sourced files):** Must have a `.sh` extension and must **not**
  be executable (`chmod -x`).
- **Source filenames:** Lowercase with underscores (`my_lib.sh`, never dashes).
  In POSIX `sh`, load with `. ./file.sh` (not `source`, which is a bashism).

### SUID / SGID
- **SUID and SGID are strictly forbidden** on shell scripts. Shell scripts
  cannot be reliably secured for SUID/SGID; use `sudo` when elevated access is
  required.

---

## 3. Environment

### STDOUT vs STDERR
- Send all error messages, warnings, and diagnostics to **STDERR** (`>&2`).
- Keep **STDOUT** strictly for normal program output/data so callers can pipe
  or capture stdout safely.
- Google's canonical error helper pattern (adapted to POSIX `printf`):
  ```sh
  err() {
    printf '[%s]: %s\n' "$(date +'%Y-%m-%dT%H:%M:%S%z')" "$*" >&2
  }
  ```

---

## 4. Comments

### File Header
- Start every script with a concise header describing what the script does,
  its shell/dependency constraints, and high-level purpose.

### Function Comments
- Document non-trivial functions directly **above** the function definition.
  Skip comments on self-explanatory one-liners.
- Include only the fields that add information beyond the name:
  - `Globals:` global variables read or modified (essential in POSIX `sh`).
  - `Arguments:` expected positional parameters (`$1`, `$2`, ...).
  - `Outputs:` anything written to stdout/stderr.
  - `Returns:` non-obvious exit status semantics (`0` vs non-zero).
  ```sh
  # Parses a plugin spec into global variables:
  #   PARSED_TYPE    "local" or "git"
  #   PARSED_URL     Git clone URL (empty for local)
  #   PARSED_REF     Optional branch or tag (empty if default/local)
  #   PARSED_REL_DIR Local path or collision-free <owner>/<repo>
  _parse_spec() {
  ```

### Implementation Comments
- Comment tricky, non-obvious, interesting, or important blocks to explain
  **why** (never restate *what* the code obviously does).

### TODO Comments
- Format as `# TODO(username): actionable note` for tracked temporary work or
  future improvements. Never leave vague `# TODO: fix`.

---

## 5. Formatting

### Indentation
- **2 spaces**, never tabs. Use blank lines between logical blocks to aid
  readability.

### Line Length and Long Strings
- **Google default:** <= 80 characters. **`muxpm` contract:** <= 90 characters
  (enforced by `just lint`).
- For long literal strings, use a **here-document** (`<<EOF` or `<<'EOF'` when
  no expansion is needed) or an embedded newline instead of awkward
  concatenations.
- Unbreakable tokens (e.g., long URLs or paths) may sit on their own line or
  be factored into a top-level variable.
- **macOS `/bin/sh` caveat:** Never put `)` inside `VAR=$(cat <<EOF ... EOF)`.
  Print directly from a helper function (e.g., `_print_help()`).

### Pipelines
- Keep short pipelines on one line.
- Split long pipelines across lines with 2-space continuation indentation,
  keeping `|` (or `&&`/`||`) consistent across lines:
  ```sh
  git -C "$target" fetch --depth 1 origin "$fetch_ref" &&
    git -C "$target" checkout -q FETCH_HEAD &&
    git -C "$target" submodule update --init --recursive --depth 1
  ```

### Loops and Conditionals
- Put `; do` and `; then` on the same line as `while`, `for`, and `if`.
- Put `else` on its own line; align `done` and `fi` with the opening keyword.
- Prefer `while` over reading lines via `for` (word splitting breaks lines
  with spaces).

### `case` Statements
- Indent alternatives by 2 spaces.
- One-line alternatives may keep `;;` on the same line as the pattern.
- Multi-line alternatives indent the body by 2 more spaces and put `;;` on its
  own line:
  ```sh
  case "$ver" in
    ""|*[!0-9]*) return 1 ;;
  esac
  ```

### Variable Expansion
- Prefer consistent quoting and explicit bracing when adjacent to literal
  characters (`"${prefix}_file"`, `"/${var}"`), while keeping special
  single-character parameters unbraced (`$1`, `$#`, `$?`, `$$`) unless using
  parameter expansion (`${1:-default}`).
- Always forward argument lists with `"$@"`, never `"$*"` (which flattens
  arguments into a single string).

### Quoting
- **Always quote** strings containing variables, command substitutions, spaces,
  or shell meta-characters (`"$var"`, `"$(cmd)"`) unless deliberate
  word-splitting is required.
- When deliberate word-splitting is unavoidable in POSIX `sh`, surround it
  with `set -f` / `set +f` so glob characters (`*`, `?`, `[`) never expand to
  filenames.
- Use single quotes `'...'` for literal strings with no expansion; double
  quotes `"..."` when interpolation is needed.
- Built-in integer specials (`$?`, `$#`, `$$`) may be unquoted per Google, but
  quoting `"$?"` / `"$#"` is always safe and consistent.

---

## 6. Features and Bugs

### ShellCheck
- Always run **`shellcheck`** on every shell script and resolve every warning
  (plus `sh -n` for POSIX syntax verification).

### Command Substitution
- Always use `$(command)`, never legacy backticks `` `command` ``.

### Test, `[ ... ]`, and `[[ ... ]]`
- **Google Bash default:** Prefer `[[ ... ]]` over `[ ... ]` and `test`.
- **`muxpm` POSIX `sh` override:** `[[ ... ]]` is a bashism; always use
  `[ ... ]` with quoted operands (`[ "$a" = "$b" ]`, **never `==`**), combine
  conditions with `&&` / `||` (never deprecated `[ -a ]` / `[ -o ]`), and use
  `case` for glob/pattern matching.

### Testing Strings
- Always quote variables in tests; never use obsolete filler prefixes like
  `[ "x$var" = "x" ]`.
- Explicitly use `-z` (empty) or `-n` (non-empty) rather than bare `[ "$var" ]`:
  ```sh
  if [ -z "$plugins" ]; then return 0; fi
  if [ -n "$ref" ]; then ...; fi
  ```
- Remember `<` and `>` compare strings lexicographically, not numerically; use
  `-lt`, `-le`, `-gt`, `-ge`, `-eq`, `-ne` for integers.

### Wildcard Expansion of Filenames
- Always use an explicit path prefix (`./*` instead of `*`, or `"$dir"/*`)
  when expanding globs so filenames beginning with `-` (e.g., `-f`, `-r`) are
  never misinterpreted as command flags.
- Also pass `--` before dynamic paths in commands that accept options
  (`basename -- "$p"`, `dirname -- "$p"`, `rm -rf -- "$p"`).
- Guard glob loops with `[ -e "$entry" ] || continue` (or `-f` / `-d`) in case
  no files match and the glob remains literal.

### `eval`
- **Avoid `eval`.** It munges input, creates injection vulnerabilities, and
  makes variable side effects impossible to audit.

### Arrays (Bash vs POSIX `sh`)
- **Google Bash default:** Use arrays (`arr=(a b)`) to store lists and pass
  command flags safely (`"${flags[@]}"`).
- **`muxpm` POSIX `sh` override:** POSIX `sh` has no named arrays. Use
  newline-delimited lists with `while IFS= read -r`, positional parameters
  (`set -- ...`), or carefully guarded `set -f` loops.

### Pipes to `while`
- Avoid piping into `while` (`cmd | while read ...`) when mutating variables
  inside the loop: POSIX `sh` runs the `while` body in a subshell, discarding
  any variable changes afterward.
- Prefer input redirection (`while ...; do ...; done < "$file"`), heredocs, or
  process substitution (Bash-only, not POSIX `sh`).

### Arithmetic
- Always use POSIX `$(( ... ))` (`count=$((count + 1))`). Never use `let`,
  `expr`, or `$[ ... ]`.
- **`set -e` pitfall:** In Bash, `(( i++ ))` evaluates to exit status `1` when
  `i` is `0`, aborting under `set -e`. POSIX `i=$((i + 1))` does not suffer
  from this trap.

### Aliases
- **Avoid `alias` in scripts.** Aliases expand at parse time, have fragile
  quoting rules, and fail in non-interactive shells. Always write functions
  instead.

---

## 7. Naming Conventions

### Function Names
- `lowercase_with_underscores` (`snake_case`). Prefix private helpers with `_`
  (`_parse_spec`, `_is_uint`).
- Google permits `package::function` namespacing in Bash libraries, **but `:`
  is not a valid POSIX `sh` identifier character** — use `_prefix_name` in
  POSIX `sh`.
- Always include `()`, omit the non-POSIX `function` keyword, and place `{`
  on the same line with no space before `()`:
  ```sh
  _is_uint() {
  ```

### Variable & Loop Variable Names
- `lowercase_with_underscores`.
- Name loop variables clearly after the entity being iterated (`for spec in ...`,
  `for owner_dir in ...`, `for repo_dir in ...`).

### Constants and Environment Variable Names
- `UPPERCASE_WITH_UNDERSCORES`, declared at the top of the file.
- Use `readonly` (which **is** POSIX!) for true constants when appropriate,
  and `export` explicitly for variables needed by child processes (e.g.,
  `export GIT_TERMINAL_PROMPT=0`).

### Local Variables
- **Google Bash default:** Declare function variables with `local`, and
  **always separate `local` from command substitution** so the exit status of
  the command is not masked by `local` returning `0`:
  ```bash
  local output
  output="$(my_cmd)" || return 1
  ```
- **`muxpm` POSIX `sh` override:** `local` is not formally standardized in
  POSIX.1-2017. Keep helpers small, avoid reusing loop variable names across
  nested helper calls, and document any intentional global outputs.

### `main` Function
- Every non-trivial script with helper functions should wrap entry logic in
  `main()` and end with a single `main "$@"` line.
- **Placement difference:**
  - **Google default:** Place `main()` at the **bottom** (just above
    `main "$@"`).
  - **`muxpm` contract (`AGENTS.md` / Clean Code Stepdown Rule):** Place
    `main()` near the **top** (right after metadata & help), followed by
    public commands, then `_private` helpers, and `main "$@"` on the final
    line.

---

## 8. Calling Commands

### Checking Return Values
- Always check return values explicitly; test commands directly in `if`
  rather than inspecting `$?` on the next line:
  ```sh
  if ! _download "$url" "$tmp"; then
    rm -f -- "$tmp"
    return 1
  fi
  ```
- Never rely blindly on `set -e` alone (`set -e` is disabled inside `if`
  conditions, `||`/`&&` lists, and some subshell contexts).
- **Pipelines (`PIPESTATUS`):**
  - In Bash, `PIPESTATUS` inspects every stage of a pipe and must be saved
    immediately before the next command overwrites it.
  - In POSIX `sh`, neither `PIPESTATUS` nor `set -o pipefail` exists: avoid
    hiding fallible commands on the left side of a pipe; capture to a variable
    or temp file and check each exit code explicitly.
- **Guarding `shift` under `set -eu`:** In `dash`, `shift 1` fails when
  `$# -eq 0`. Always guard: `[ "$#" -gt 0 ] && shift 1`.

### Builtin Commands vs. External Commands
- Prefer shell builtins and parameter expansion (`${var#prefix}`,
  `${var%%suffix}`, `case`, `printf`, `command -v`) over spawning external
  processes (`sed`, `awk`, `grep`, `expr`, `which`, `tr`).
- Always prefer `printf '%s\n' "$msg"` over `echo` (`echo` behaves
  inconsistently across shells for `-n`, `-e`, and backslashes).
- Always prefer `command -v tool >/dev/null 2>&1` over `which`.

---

## 9. Quick Reconciliation: Google Bash Guide vs `muxpm` POSIX `sh`

| Topic | Google Shell Style Guide (Bash) | `muxpm` POSIX `sh` Contract (`src/muxpm.sh`) |
| --- | --- | --- |
| Shebang | `#!/bin/bash` | `#!/bin/sh` (`set -eu`) |
| Line length | <= 80 chars | <= 90 chars (enforced by `just lint`) |
| Indentation | 2 spaces, no tabs | 2 spaces, no tabs (enforced by `just lint`) |
| `main()` position | Bottom of file (above `main "$@"`) | Top-down Stepdown Rule (top of file, `main "$@"` at bottom) |
| Conditionals | `[[ ... ]]` and `==` | `[ ... ]` with `=`, `&&`/`||`, and `case` |
| Namespacing | `pkg::func()` | `_private_func()` (no `:` in POSIX identifiers) |
| Sourcing files | `source file.sh` | `. ./file.sh` |
| Arrays | `arr=(a b)` | Avoid arrays; `while read`, `set --`, or `set -f` loops |
| Pipe errors | `PIPESTATUS` / `set -o pipefail` | Not POSIX; avoid hiding fallible steps in pipes |
| Local vars | `local var` (separate from `$(...)`) | Avoid non-POSIX `local`; keep helpers small & collision-free |
| String ops | Bash expansion / `=~` | POSIX parameter expansion + `case` (zero `awk`/`sed`/`grep`) |
| Output | `err()` helper to `>&2` | Always `printf` (stdout for data, `>&2` for errors/warnings) |
| Static check | `shellcheck` | `sh -n` + `shellcheck` (0 warnings) |
