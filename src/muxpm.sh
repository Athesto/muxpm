#!/bin/sh
# muxpm.sh - Layer 2 for Unix (pure POSIX sh, zero awk/sed/grep)
# Only implements operations where tmux has no native primitive (loops / git).
set -eu

#----------------------------------------------------------------------------------------
# METADATA AND HELP
#----------------------------------------------------------------------------------------

VERSION='0.1.0'
PROGRAM=$(basename -- "$0")
DEFAULT_ARG='--help'
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
MUX_BIN="${MUXPM_MUX:-tmux}"
BASE_URL="${MUXPM_BASE_URL:-https://athesto.github.io/muxpm}"
readonly VERSION PROGRAM DEFAULT_ARG SCRIPT_DIR MUX_BIN BASE_URL
export GIT_TERMINAL_PROMPT=0
WARNED_SINGULAR_PLUGIN=0

_print_help() {
  cat <<EOF
Usage: ./${PROGRAM} [command [args...]]
       ./${PROGRAM} --help
       ./${PROGRAM} --version

Minimal, zero-dependency plugin and theme manager for tmux (v${VERSION}).

Commands:
  setup [dir]      Install muxpm.sh and reset-theme.conf (default: ~/.tmux/muxpm)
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

Tmux Options:
  @plugins               Space/newline-separated plugin specs (use set-option -ag)
  @muxpm_dir             Plugins directory (default: ~/.tmux/plugins)
  @muxpm_keep            Space-separated @-option globs preserved by reset-theme
  @muxpm_install_key     Prefix key for install (default: I)
  @muxpm_update_key      Prefix key for update  (default: U)
  @muxpm_clean_key       Prefix key for clean   (default: M-u)
  @muxpm_sync_key        Prefix key for sync    (default: unset)

Feature Flags (all default: off):
  @muxpm_lock            Enable lock/restore commands (on|off)
  @muxpm_lockfile        Lockfile path (default: <plugins_dir>/muxpm.lock)
  @muxpm_auto_install    Auto-install missing plugins during init (on|off)
  @muxpm_popup           Run keybound commands inside display-popup (on|off)

Environment:
  MUXPM_MUX              Multiplexer binary to invoke (default: tmux)
  MUXPM_HOME             Target directory for setup (default: ~/.tmux/muxpm)
  MUXPM_DIR              Fallback plugins directory (default: ~/.tmux/plugins)
  MUXPM_BASE_URL         Source base URL for setup downloads

Examples:
  curl -fsSL ${BASE_URL}/muxpm.sh | sh -s -- setup
  ./${PROGRAM} reset-theme
  ./${PROGRAM} init
  ./${PROGRAM} sync
  ./${PROGRAM} list
EOF
}

#----------------------------------------------------------------------------------------
# MAIN
#----------------------------------------------------------------------------------------

main() {
  cmd="${1:-$DEFAULT_ARG}"
  [ "$#" -gt 0 ] && shift 1

  case "$cmd" in
    -h|--help|help) _print_help ;;
    -v|--version|version) printf 'muxpm %s\n' "$VERSION" ;;
    setup) setup "$@" ;;
    reset-theme|reset) reset_theme "$@" ;;
    init) init "$@" ;;
    install) install "$@" ;;
    update) update "$@" ;;
    clean) clean "$@" ;;
    sync) sync "$@" ;;
    list) list "$@" ;;
    lock) lock "$@" ;;
    restore) restore "$@" ;;
    self-update) self_update "$@" ;;
    *)
      _err "Unknown command: $cmd"
      exit 1
      ;;
  esac
}

#----------------------------------------------------------------------------------------
# COMMANDS (top-down public interface)
#----------------------------------------------------------------------------------------

setup() {
  default_home="$(_default_base_dir)/muxpm"
  dest=$(_expand_tilde "${1:-${MUXPM_HOME:-$default_home}}")
  dest="${dest%/}"
  plugins_dir=$(_plugins_dir)

  mkdir -p "$dest" "$plugins_dir"

  if _has_local_files; then
    _install_local_files "$dest"
  else
    _download "$BASE_URL/muxpm.sh" "$dest/muxpm.sh"
    _download "$BASE_URL/reset-theme.conf" "$dest/reset-theme.conf"
  fi

  chmod +x "$dest/muxpm.sh"
  printf 'muxpm installed in %s\n' "$dest"
  printf 'plugins directory ready at %s\n' "$plugins_dir"
}

reset_theme() {
  # Layer 1: native mux visual options reset (shared with psmux)
  "$MUX_BIN" source-file -q "$SCRIPT_DIR/reset-theme.conf"
  # Layer 2: generic user options (@*) cleanup (requires loop)
  _reset_user_options
}

init() {
  _warn_if_singular_plugin
  _bind_keys
  _register_command_alias
  _register_compat_aliases
  if _flag_enabled "@muxpm_auto_install" && _has_missing_plugins; then
    install >/dev/null 2>&1 || true
    return 0
  fi
  _source_all_plugins
}

install() {
  _warn_if_singular_plugin
  plugins_dir=$(_plugins_dir)
  plugins=$(_declared_plugins)

  if [ -z "$plugins" ]; then
    _notify "muxpm: no plugins declared in @plugins"
    return 0
  fi

  mkdir -p "$plugins_dir"
  installed=0
  skipped=0
  failed=0

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _install_spec "$spec"
  done <<EOF
$plugins
EOF

  _source_all_plugins
  _notify "muxpm install: $installed installed, $skipped ok, $failed failed"
  [ "$failed" -eq 0 ]
}

update() {
  _warn_if_singular_plugin
  plugins_dir=$(_plugins_dir)
  plugins=$(_declared_plugins)

  if [ -z "$plugins" ]; then
    _notify "muxpm: no plugins declared in @plugins"
    return 0
  fi

  updated=0
  missing=0
  failed=0

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _update_spec "$spec"
  done <<EOF
$plugins
EOF

  _source_all_plugins
  _notify "muxpm update: $updated updated, $missing missing, $failed failed"
  [ "$failed" -eq 0 ]
}

clean() {
  _warn_if_singular_plugin
  plugins_dir=$(_plugins_dir)
  if [ ! -d "$plugins_dir" ]; then
    _notify "muxpm clean: plugins directory does not exist"
    return 0
  fi

  active_list=$(_active_git_rel_dirs)
  removed=0

  for owner_dir in "$plugins_dir"/*; do
    [ -d "$owner_dir" ] || continue
    _is_git_repo "$owner_dir" && continue
    owner_name=$(basename -- "$owner_dir")

    for repo_dir in "$owner_dir"/*; do
      [ -d "$repo_dir" ] || continue
      _is_git_repo "$repo_dir" || continue

      repo_name=$(basename -- "$repo_dir")
      rel_dir="${owner_name}/${repo_name}"

      case "$active_list" in
        *" ${rel_dir} "*) continue ;;
      esac

      printf '  [remove] %s\n' "$rel_dir"
      rm -rf -- "$repo_dir"
      removed=$((removed + 1))
    done

    rmdir -- "$owner_dir" 2>/dev/null || true
  done

  _notify "muxpm clean: $removed removed"
}

sync() {
  err=0
  install || err=1
  update || err=1
  clean || err=1
  return "$err"
}

list() {
  _warn_if_singular_plugin
  plugins_dir=$(_plugins_dir)
  plugins=$(_declared_plugins)

  if [ -z "$plugins" ]; then
    printf 'No plugins declared in @plugins\n'
    return 0
  fi

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _list_spec "$spec"
  done <<EOF
$plugins
EOF
}

lock() {
  if ! _flag_enabled "@muxpm_lock"; then
    _notify "muxpm lock: disabled (set-option -g @muxpm_lock on)"
    return 1
  fi

  _warn_if_singular_plugin
  plugins_dir=$(_plugins_dir)
  lockfile=$(_lockfile_path "$plugins_dir")
  plugins=$(_declared_plugins)

  if [ -z "$plugins" ]; then
    _notify "muxpm lock: no plugins declared in @plugins"
    return 0
  fi

  mkdir -p "$(dirname -- "$lockfile")"
  tmp_lock="${lockfile}.tmp.$$"
  trap 'rm -f -- "$tmp_lock"' EXIT INT TERM
  : > "$tmp_lock"
  locked=0

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _lock_spec "$spec"
  done <<EOF
$plugins
EOF

  mv -f -- "$tmp_lock" "$lockfile"
  trap - EXIT INT TERM
  _notify "muxpm lock: $locked plugins saved to $lockfile"
}

restore() {
  if ! _flag_enabled "@muxpm_lock"; then
    _notify "muxpm restore: disabled (set-option -g @muxpm_lock on)"
    return 1
  fi

  plugins_dir=$(_plugins_dir)
  lockfile=$(_lockfile_path "$plugins_dir")

  if [ ! -f "$lockfile" ]; then
    _notify "muxpm restore: lockfile not found ($lockfile)"
    return 1
  fi

  restored=0
  missing=0
  failed=0

  while IFS=' ' read -r rel_dir sha _rest; do
    case "$rel_dir" in
      ""|\#*) continue ;;
    esac
    [ -n "$sha" ] || continue

    target="$plugins_dir/$rel_dir"
    if ! _is_git_repo "$target"; then
      printf '  [missing] %s (run install first)\n' "$rel_dir"
      missing=$((missing + 1))
      continue
    fi

    printf '  [restore] %s (%s)\n' "$rel_dir" "$sha"
    if _checkout_sha "$target" "$sha"; then
      restored=$((restored + 1))
    else
      failed=$((failed + 1))
    fi
  done < "$lockfile"

  _source_all_plugins
  _notify "muxpm restore: $restored restored, $missing missing, $failed failed"
  [ "$failed" -eq 0 ]
}

self_update() {
  check_only=0
  case "${1:-}" in
    "") ;;
    --check|-c) check_only=1 ;;
    *)
      _err "muxpm self-update: unknown option: $1"
      return 1
      ;;
  esac

  remote_ver=$(_fetch_remote_version) || return 1
  if ! _is_semver "$remote_ver"; then
    _err "muxpm self-update: invalid remote version: $remote_ver"
    return 1
  fi

  if [ "$remote_ver" = "$VERSION" ]; then
    _notify "muxpm is up to date ($VERSION)"
    return 0
  fi

  if [ "$check_only" -eq 1 ]; then
    _notify "muxpm update available: $VERSION -> $remote_ver"
    return 0
  fi

  tmp_sh="$SCRIPT_DIR/muxpm.sh.tmp.$$"
  tmp_rc="$SCRIPT_DIR/reset-theme.conf.tmp.$$"
  trap 'rm -f -- "$tmp_sh" "$tmp_rc"' EXIT INT TERM
  if ! _download "$BASE_URL/muxpm.sh" "$tmp_sh" ||
    ! _download "$BASE_URL/reset-theme.conf" "$tmp_rc"; then
    rm -f -- "$tmp_sh" "$tmp_rc"
    trap - EXIT INT TERM
    _err "muxpm self-update: download failed"
    return 1
  fi

  got_ver=$(sh "$tmp_sh" --version 2>/dev/null || true)
  if [ "$got_ver" != "muxpm $remote_ver" ]; then
    rm -f -- "$tmp_sh" "$tmp_rc"
    trap - EXIT INT TERM
    _err "muxpm self-update: downloaded script failed verification"
    return 1
  fi

  chmod +x "$tmp_sh"
  mv -f -- "$tmp_sh" "$SCRIPT_DIR/muxpm.sh"
  mv -f -- "$tmp_rc" "$SCRIPT_DIR/reset-theme.conf"
  trap - EXIT INT TERM
  _notify "muxpm updated: $VERSION -> $remote_ver"
}

#----------------------------------------------------------------------------------------
# HELPERS (internal functions prefixed with _)
#----------------------------------------------------------------------------------------

_err() {
  printf '%s\n' "$1" >&2
}

_mux_option() {
  "$MUX_BIN" show-option -gqv "$1" 2>/dev/null || true
}

_flag_enabled() {
  val=$(_mux_option "$1")
  case "$val" in
    on|1|true|yes) return 0 ;;
    *) return 1 ;;
  esac
}

_escape_mux_msg() {
  em_in="$1"
  em_out=""
  while :; do
    case "$em_in" in
      *\#*)
        em_out="${em_out}${em_in%%\#*}##"
        em_in="${em_in#*\#}"
        ;;
      *)
        em_out="${em_out}${em_in}"
        break
        ;;
    esac
  done
  printf '%s\n' "$em_out"
}

_notify() {
  printf '%s\n' "$1"
  escaped_msg=$(_escape_mux_msg "$1")
  "$MUX_BIN" display-message "$escaped_msg" 2>/dev/null || true
}

_expand_tilde() {
  p="$1"
  case "$p" in
    "~") printf '%s\n' "$HOME" ;;
    "~"/*) printf '%s/%s\n' "$HOME" "${p#~/}" ;;
    *) printf '%s\n' "$p" ;;
  esac
}

_default_base_dir() {
  xdg_tmux="${XDG_CONFIG_HOME:-$HOME/.config}/tmux"
  if [ -f "$xdg_tmux/tmux.conf" ] && [ ! -f "$HOME/.tmux.conf" ]; then
    printf '%s\n' "$xdg_tmux"
    return
  fi
  printf '%s\n' "$HOME/.tmux"
}

_plugins_dir() {
  dir=$(_mux_option "@muxpm_dir")
  [ -n "$dir" ] || dir="${MUXPM_DIR:-$(_default_base_dir)/plugins}"
  dir=$(_expand_tilde "$dir")
  printf '%s\n' "${dir%/}"
}

_lockfile_path() {
  plugins_dir="$1"
  lf=$(_mux_option "@muxpm_lockfile")
  [ -n "$lf" ] || lf="$plugins_dir/muxpm.lock"
  _expand_tilde "$lf"
}

# Normalizes @plugins text to one spec per line: strips CR, full-line # comments,
# and space-preceded inline # comments (preserving #ref and spaces in local paths).
_clean_plugin_lines() {
  raw="$1"
  [ -n "$raw" ] || return 0
  cr=$(printf '\r')
  printf '%s\n' "$raw" | while IFS= read -r line || [ -n "$line" ]; do
    line="${line%"$cr"}"
    line="${line#"${line%%[![:space:]]*}"}"
    case "$line" in
      ""|\#*) continue ;;
    esac
    line="${line%%[[:space:]]#*}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || continue
    if _is_local_spec "$line"; then
      printf '%s\n' "$line"
      continue
    fi
    _emit_tokens "$line"
  done
}

_emit_tokens() {
  set -f
  for tok in $1; do
    printf '%s\n' "$tok"
  done
  set +f
}

_warn_if_singular_plugin() {
  [ "$WARNED_SINGULAR_PLUGIN" -eq 0 ] || return 0
  singular=$(_clean_plugin_lines "$(_mux_option "@plugin")")
  [ -n "$singular" ] || return 0
  WARNED_SINGULAR_PLUGIN=1
  msg="muxpm: warning: @plugin is deprecated; use @plugins (set -g overwrites)"
  _err "$msg"
  "$MUX_BIN" display-message "$msg" 2>/dev/null || true
}

_dedupe_lines() {
  nl='
'
  seen=""
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    case "$nl$seen" in
      *"$nl$line$nl"*) continue ;;
    esac
    seen="$seen$line$nl"
    printf '%s\n' "$line"
  done
}

_declared_plugins() {
  {
    _clean_plugin_lines "$(_mux_option "@plugins")"
    _clean_plugin_lines "$(_mux_option "@plugin")"
  } | _dedupe_lines
}

_is_git_repo() {
  [ -d "$1/.git" ] || [ -f "$1/.git" ]
}

_has_local_files() {
  [ -f "$SCRIPT_DIR/muxpm.sh" ] && [ -f "$SCRIPT_DIR/reset-theme.conf" ]
}

_install_local_files() {
  dest="$1"
  [ "$dest" = "$SCRIPT_DIR" ] && return 0
  cp -- "$SCRIPT_DIR/muxpm.sh" "$dest/muxpm.sh"
  cp -- "$SCRIPT_DIR/reset-theme.conf" "$dest/reset-theme.conf"
}

_download() {
  url="$1"
  out="$2"

  case "$url" in
    file://*)
      cp -- "${url#file://}" "$out"
      return
      ;;
  esac

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$out"
    return
  fi

  if command -v wget >/dev/null 2>&1; then
    wget -qO "$out" "$url"
    return
  fi

  _err "muxpm: curl or wget is required for downloads"
  return 1
}

_fetch_remote_version() {
  url="$BASE_URL/VERSION"
  tmp_ver="${TMPDIR:-/tmp}/muxpm-ver.$$"
  trap 'rm -f -- "$tmp_ver"' EXIT INT TERM
  if ! _download "$url" "$tmp_ver" 2>/dev/null; then
    rm -f -- "$tmp_ver"
    trap - EXIT INT TERM
    _err "muxpm self-update: failed to fetch $url"
    return 1
  fi
  IFS= read -r ver < "$tmp_ver" || ver=""
  rm -f -- "$tmp_ver"
  trap - EXIT INT TERM
  # Strip CR and surrounding spaces without external tools
  cr=$(printf '\r')
  ver="${ver%"$cr"}"
  ver="${ver#"${ver%%[![:space:]]*}"}"
  ver="${ver%"${ver##*[![:space:]]}"}"
  printf '%s\n' "$ver"
}

_is_uint() {
  case "${1:-}" in
    ""|*[!0-9]*) return 1 ;;
  esac
  return 0
}

# Validates SemVer X.Y.Z (with optional -prerelease/+build) to guard self-update.
_is_semver() {
  sv="${1:-}"
  sv_core="${sv%%[-+]*}"
  sv_major="${sv_core%%.*}"
  sv_rest="${sv_core#*.}"
  sv_minor="${sv_rest%%.*}"
  sv_patch="${sv_rest#*.}"

  if [ "$sv_rest" = "$sv_core" ] || [ "$sv_patch" = "$sv_rest" ]; then
    return 1
  fi
  if ! _is_uint "$sv_major"; then return 1; fi
  if ! _is_uint "$sv_minor"; then return 1; fi
  if ! _is_uint "$sv_patch"; then return 1; fi

  [ "$sv_core" = "$sv" ] && return 0
  sv_suffix="${sv#"$sv_core"}"
  case "${sv_suffix#?}" in
    ""|*[!0-9A-Za-z.+-]*) return 1 ;;
  esac
  return 0
}

_is_local_spec() {
  case "$1" in
    "~"|"~"/*|/*|./*|../*) return 0 ;;
  esac
  return 1
}

_flatten_owner() {
  fo_in="$1"
  fo_out=""
  while :; do
    case "$fo_in" in
      */*)
        fo_seg="${fo_in%%/*}"
        fo_in="${fo_in#*/}"
        [ -n "$fo_seg" ] || continue
        if [ -n "$fo_out" ]; then
          fo_out="${fo_out}--${fo_seg}"
        else
          fo_out="$fo_seg"
        fi
        ;;
      *)
        if [ -n "$fo_in" ]; then
          if [ -n "$fo_out" ]; then
            fo_out="${fo_out}--${fo_in}"
          else
            fo_out="$fo_in"
          fi
        fi
        break
        ;;
    esac
  done
  printf '%s\n' "$fo_out"
}

# Parses a plugin spec into global variables:
#   PARSED_TYPE    "local" or "git"
#   PARSED_URL     Git clone URL (empty for local)
#   PARSED_REF     Optional branch, tag, or commit SHA (empty if default/local)
#   PARSED_REL_DIR Local path or collision-free <owner>/<repo>
_parse_spec() {
  ps_spec="$1"
  PARSED_TYPE="git"
  PARSED_URL=""
  PARSED_REF=""
  PARSED_REL_DIR=""

  if _is_local_spec "$ps_spec"; then
    PARSED_TYPE="local"
    ps_local=$(_expand_tilde "$ps_spec")
    PARSED_REL_DIR="${ps_local%/}"
    return 0
  fi

  case "$ps_spec" in
    *#*)
      ps_repo="${ps_spec%%#*}"
      PARSED_REF="${ps_spec#*#}"
      ;;
    *)
      ps_repo="$ps_spec"
      ;;
  esac

  ps_kind="remote"
  case "$ps_repo" in
    http://*|https://*|ssh://*|git://*)
      PARSED_URL="$ps_repo"
      ps_path="${ps_repo#*://}"
      ps_path="${ps_path#*/}"
      ;;
    file://*)
      ps_kind="file"
      PARSED_URL="$ps_repo"
      ps_path="${ps_repo#file://}"
      ;;
    git@*:*/*)
      PARSED_URL="$ps_repo"
      ps_path="${ps_repo#*:}"
      ;;
    */*)
      ps_kind="shorthand"
      PARSED_URL="https://github.com/${ps_repo%.git}.git"
      ps_path="$ps_repo"
      ;;
    *)
      _err "muxpm: invalid plugin spec: $ps_spec"
      return 1
      ;;
  esac

  ps_path="${ps_path%.git}"
  ps_path="${ps_path%/}"
  ps_name="${ps_path##*/}"
  ps_parent="${ps_path%/*}"

  if [ -z "$ps_parent" ] || [ -z "$ps_name" ] ||
    [ "$ps_parent" = "$ps_path" ]; then
    _err "muxpm: invalid plugin spec: $ps_spec"
    return 1
  fi

  if [ "$ps_kind" = "shorthand" ]; then
    case "$ps_parent" in
      */*)
        _err "muxpm: invalid plugin spec: $ps_spec (missing newline/space?)"
        return 1
        ;;
    esac
    ps_owner="$ps_parent"
  elif [ "$ps_kind" = "file" ]; then
    ps_owner="${ps_parent##*/}"
  else
    ps_owner=$(_flatten_owner "$ps_parent")
  fi

  if [ -z "$ps_owner" ]; then
    _err "muxpm: invalid plugin spec: $ps_spec"
    return 1
  fi

  PARSED_REL_DIR="${ps_owner}/${ps_name}"
}

_install_spec() {
  if ! _parse_spec "$1"; then
    failed=$((failed + 1))
    return 0
  fi

  if [ "$PARSED_TYPE" = "local" ]; then
    printf '  [local] %s\n' "$PARSED_REL_DIR"
    skipped=$((skipped + 1))
    return 0
  fi

  target="$plugins_dir/$PARSED_REL_DIR"
  if _is_git_repo "$target"; then
    printf '  [ok] %s\n' "$PARSED_REL_DIR"
    skipped=$((skipped + 1))
    return 0
  fi

  mkdir -p "$(dirname -- "$target")"
  printf '  [install] %s' "$PARSED_REL_DIR"
  [ -n "$PARSED_REF" ] && printf ' (%s)' "$PARSED_REF"
  printf '\n'

  if _clone_plugin "$PARSED_URL" "$PARSED_REF" "$target"; then
    installed=$((installed + 1))
  else
    failed=$((failed + 1))
  fi
}

_update_spec() {
  if ! _parse_spec "$1"; then
    failed=$((failed + 1))
    return 0
  fi

  if [ "$PARSED_TYPE" = "local" ]; then
    printf '  [local] %s\n' "$PARSED_REL_DIR"
    return 0
  fi

  target="$plugins_dir/$PARSED_REL_DIR"
  if ! _is_git_repo "$target"; then
    printf '  [missing] %s (run install first)\n' "$PARSED_REL_DIR"
    missing=$((missing + 1))
    return 0
  fi

  printf '  [update] %s' "$PARSED_REL_DIR"
  [ -n "$PARSED_REF" ] && printf ' (%s)' "$PARSED_REF"
  printf '\n'

  if _update_plugin "$target" "$PARSED_REF"; then
    updated=$((updated + 1))
  else
    failed=$((failed + 1))
  fi
}

_list_spec() {
  if ! _parse_spec "$1"; then
    printf '%-11s %s\n' "[invalid]" "$1"
    return 0
  fi

  if [ "$PARSED_TYPE" = "local" ]; then
    status="missing"
    [ -d "$PARSED_REL_DIR" ] && status="local"
    printf '%-11s %s\n' "[$status]" "$PARSED_REL_DIR"
    return 0
  fi

  status="missing"
  _is_git_repo "$plugins_dir/$PARSED_REL_DIR" && status="installed"

  if [ -n "$PARSED_REF" ]; then
    printf '%-11s %s (%s)\n' "[$status]" "$PARSED_REL_DIR" "$PARSED_REF"
  else
    printf '%-11s %s\n' "[$status]" "$PARSED_REL_DIR"
  fi
}

_lock_spec() {
  _parse_spec "$1" || return 0
  [ "$PARSED_TYPE" = "local" ] && return 0

  target="$plugins_dir/$PARSED_REL_DIR"
  _is_git_repo "$target" || return 0

  sha=$(git -C "$target" rev-parse HEAD 2>/dev/null || true)
  if [ -n "$sha" ]; then
    printf '%s %s\n' "$PARSED_REL_DIR" "$sha" >> "$tmp_lock"
    locked=$((locked + 1))
  fi
}

_active_git_rel_dirs() {
  plugins=$(_declared_plugins)
  [ -n "$plugins" ] || return 0
  active=""
  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    if _parse_spec "$spec" && [ "$PARSED_TYPE" = "git" ]; then
      active="${active} ${PARSED_REL_DIR} "
    fi
  done <<EOF
$plugins
EOF
  printf '%s\n' "$active"
}

_has_missing_plugins() {
  plugins_dir=$(_plugins_dir)
  plugins=$(_declared_plugins)
  [ -n "$plugins" ] || return 1

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _parse_spec "$spec" || continue
    [ "$PARSED_TYPE" = "local" ] && continue
    if ! _is_git_repo "$plugins_dir/$PARSED_REL_DIR"; then
      return 0
    fi
  done <<EOF
$plugins
EOF
  return 1
}

_is_kept() {
  opt="$1"
  keep="$2"

  set -f
  for pat in $keep; do
    # shellcheck disable=SC2254
    case "$opt" in
      $pat)
        set +f
        return 0
        ;;
    esac
  done
  set +f
  return 1
}

_reset_user_options_scope() {
  scope="$1"
  keep="$2"

  "$MUX_BIN" show-options "$scope" 2>/dev/null | while IFS= read -r line; do
    opt="${line%% *}"
    case "$opt" in
      @muxpm_*) continue ;;
      @*) ;;
      *) continue ;;
    esac
    _is_kept "$opt" "$keep" && continue
    "$MUX_BIN" set-option "${scope}uq" "$opt"
  done
}

_reset_user_options() {
  keep=$(_mux_option "@muxpm_keep")
  _reset_user_options_scope "-g" "$keep"
  _reset_user_options_scope "-wg" "$keep"
}

_bind_action() {
  key="$1"
  action="$2"
  self="$SCRIPT_DIR/$PROGRAM"

  if _flag_enabled "@muxpm_popup"; then
    popup_cmd="'$self' $action; printf '\nPress Enter to close...'; read -r _"
    "$MUX_BIN" bind-key -T prefix "$key" \
      display-popup -E -w 80% -h 60% "sh -c \"$popup_cmd\""
    return
  fi

  "$MUX_BIN" bind-key -T prefix "$key" run-shell "'$self' $action"
}

_bind_keys() {
  install_key=$(_mux_option "@muxpm_install_key")
  update_key=$(_mux_option "@muxpm_update_key")
  clean_key=$(_mux_option "@muxpm_clean_key")
  sync_key=$(_mux_option "@muxpm_sync_key")

  [ -n "$install_key" ] || install_key="I"
  [ -n "$update_key" ] || update_key="U"
  [ -n "$clean_key" ] || clean_key="M-u"

  _bind_action "$install_key" "install"
  _bind_action "$update_key" "update"
  _bind_action "$clean_key" "clean"
  [ -n "$sync_key" ] && _bind_action "$sync_key" "sync"
  return 0
}

_supports_run_shell_args() {
  sr_ver=$("$MUX_BIN" -V 2>/dev/null || true)
  case "$sr_ver" in
    "tmux master"|"tmux next-"*) return 0 ;;
    "tmux "*)
      sr_v="${sr_ver#tmux }"
      sr_maj="${sr_v%%.*}"
      sr_min="${sr_v#*.}"
      sr_min="${sr_min%%[!0-9]*}"
      _is_uint "$sr_maj" && _is_uint "$sr_min" || return 1
      [ "$sr_maj" -gt 3 ] && return 0
      [ "$sr_maj" -eq 3 ] && [ "$sr_min" -ge 7 ]
      return
      ;;
  esac
  return 1
}

_find_alias_index() {
  fa_name="$1"
  fa_existing=$("$MUX_BIN" show-options -s command-alias 2>/dev/null || true)
  [ -n "$fa_existing" ] || return 1
  while IFS= read -r fa_line || [ -n "$fa_line" ]; do
    fa_key="${fa_line%% *}"
    fa_val="${fa_line#* }"
    fa_val="${fa_val#\"}"
    case "$fa_val" in
      "${fa_name}="*)
        fa_idx="${fa_key#command-alias\[}"
        fa_idx="${fa_idx%\]}"
        printf '%s\n' "$fa_idx"
        return 0
        ;;
    esac
  done <<EOF
$fa_existing
EOF
  return 1
}

_set_command_alias() {
  sa_name="$1"
  sa_target="$2"
  if sa_idx=$(_find_alias_index "$sa_name"); then
    "$MUX_BIN" set-option -sq "command-alias[$sa_idx]" "${sa_name}=${sa_target}" \
      2>/dev/null || true
    return 0
  fi
  "$MUX_BIN" set-option -saq command-alias "${sa_name}=${sa_target}" \
    2>/dev/null || true
}

_alias_target() {
  at_args="$1"
  at_self="$SCRIPT_DIR/$PROGRAM"
  if _flag_enabled "@muxpm_popup"; then
    at_pop="'$at_self' $at_args; printf '\nPress Enter to close...'; read -r _"
    printf 'display-popup -E -w 80%% -h 60%% "sh -c \\"%s\\""\n' "$at_pop"
    return 0
  fi
  printf "run-shell \"'%s' %s\"\n" "$at_self" "$at_args"
}

# Core command alias: <prefix>:muxpm <cmd> (requires tmux >= 3.7 for #{q:1}).
_register_command_alias() {
  _supports_run_shell_args || return 0
  rc_self="$SCRIPT_DIR/$PROGRAM"
  _set_command_alias "muxpm" "run-shell \"'$rc_self' #{q:1} #{q:2}\""
}

# Compatibility adapter: <prefix>:muxpm-<cmd> for tmux < 3.7 and Tab-completion.
# Safe to remove this function and its call in init() once #{1} is universal.
_register_compat_aliases() {
  for rc_sub in list install update clean sync lock restore self-update; do
    _set_command_alias "muxpm-$rc_sub" "$(_alias_target "$rc_sub")"
  done
}

_source_plugin_dir() {
  plugin_dir="$1"
  [ -d "$plugin_dir" ] || return 0

  for entry in "$plugin_dir"/*.tmux; do
    [ -f "$entry" ] || continue
    [ -x "$entry" ] || continue
    "$entry" >/dev/null 2>&1 || true
  done
}

_source_all_plugins() {
  plugins_dir=$(_plugins_dir)
  plugins=$(_declared_plugins)
  [ -n "$plugins" ] || return 0

  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    _parse_spec "$spec" || continue
    if [ "$PARSED_TYPE" = "local" ]; then
      _source_plugin_dir "$PARSED_REL_DIR"
    else
      _source_plugin_dir "$plugins_dir/$PARSED_REL_DIR"
    fi
  done <<EOF
$plugins
EOF
}

_is_commit_sha() {
  case "${1:-}" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

_clone_plugin() {
  url="$1"
  ref="$2"
  target="$3"

  if [ -n "$ref" ]; then
    if _is_commit_sha "$ref"; then
      git clone --single-branch --recursive "$url" "$target" &&
        _checkout_sha "$target" "$ref" &&
        git -C "$target" submodule update --init --recursive --depth 1
      return
    fi
    git -c advice.detachedHead=false clone --depth 1 \
      --branch "$ref" --single-branch --recursive "$url" "$target"
    return
  fi

  git clone --depth 1 --single-branch --recursive "$url" "$target"
}

# Fetches origin ${ref:-HEAD} and checks out FETCH_HEAD so removing a #tag pin
# transitions cleanly from detached HEAD back to the remote default branch.
_update_plugin() {
  target="$1"
  ref="$2"
  fetch_ref="${ref:-HEAD}"

  git -C "$target" fetch --depth 1 origin "$fetch_ref" &&
    git -C "$target" checkout -q FETCH_HEAD &&
    git -C "$target" submodule update --init --recursive --depth 1
}

_checkout_sha() {
  target="$1"
  sha="$2"

  git -C "$target" checkout -q "$sha" 2>/dev/null && return 0
  git -C "$target" fetch --depth 1 origin "$sha" 2>/dev/null ||
    git -C "$target" fetch origin
  git -C "$target" checkout -q "$sha"
}

#----------------------------------------------------------------------------------------
# ENTRYPOINT
#----------------------------------------------------------------------------------------

main "$@"
