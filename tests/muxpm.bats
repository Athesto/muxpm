#!/usr/bin/env bats
# Bats test suite for muxpm.sh (runs against POSIX sh with isolated mock tmux).

bats_require_minimum_version 1.5.0

MUXPM="$BATS_TEST_DIRNAME/../src/muxpm.sh"
VERSION_FILE="$BATS_TEST_DIRNAME/../VERSION"

setup() {
  export MOCK_STATE="$BATS_TEST_TMPDIR/state"
  export MUXPM_DIR="$BATS_TEST_TMPDIR/plugins"
  export LOADED_LOG="$BATS_TEST_TMPDIR/loaded.log"
  export MUXPM_MUX="$BATS_TEST_TMPDIR/mock-tmux"
  mkdir -p "$MOCK_STATE"

  cat > "$MUXPM_MUX" <<'EOF'
#!/bin/sh
cmd="$1"; shift
case "$cmd" in
  -V)
    [ -f "$MOCK_STATE/version" ] && cat "$MOCK_STATE/version"
    ;;
  show-option)
    opt="$2"
    [ -f "$MOCK_STATE/$opt" ] && cat "$MOCK_STATE/$opt"
    ;;
  show-options)
    scope="$1"
    [ -f "$MOCK_STATE/options$scope" ] && cat "$MOCK_STATE/options$scope"
    ;;
  set-option)
    printf 'set-option %s\n' "$*" >> "$MOCK_STATE/calls.log"
    ;;
  source-file)
    printf 'source-file %s %s\n' "$1" "$2" >> "$MOCK_STATE/calls.log"
    ;;
  bind-key)
    printf 'bind-key %s\n' "$*" >> "$MOCK_STATE/calls.log"
    ;;
  display-message)
    printf 'display-message %s\n' "$*" >> "$MOCK_STATE/calls.log"
    ;;
esac
EOF
  chmod +x "$MUXPM_MUX"
}

set_mux_opt() {
  printf '%s' "$2" > "$MOCK_STATE/$1"
}

make_remote_repo() {
  owner="$1"
  repo="$2"
  rdir="$BATS_TEST_TMPDIR/remotes/$owner/$repo"
  mkdir -p "$rdir"
  git -C "$rdir" init -q -b main
  git -C "$rdir" config user.email "test@example.com"
  git -C "$rdir" config user.name "Test"
  cat > "$rdir/plugin.tmux" <<EOF
#!/bin/sh
printf '%s\n' "loaded:$owner/$repo" >> "$LOADED_LOG"
EOF
  chmod +x "$rdir/plugin.tmux"
  git -C "$rdir" add plugin.tmux
  git -C "$rdir" commit -q -m "v1"
  git -C "$rdir" tag v1.0
}

make_local_plugin() {
  ldir="$BATS_TEST_TMPDIR/local-plugin"
  mkdir -p "$ldir"
  cat > "$ldir/local.tmux" <<EOF
#!/bin/sh
printf '%s\n' "loaded:local" >> "$LOADED_LOG"
EOF
  chmod +x "$ldir/local.tmux"
  printf '%s\n' "$ldir"
}

@test "lint: muxpm.sh passes POSIX sh syntax check" {
  run sh -n "$MUXPM"
  [ "$status" -eq 0 ]
}

@test "lint: pre-commit hook passes POSIX sh syntax check" {
  run sh -n "$BATS_TEST_DIRNAME/../.githooks/pre-commit"
  [ "$status" -eq 0 ]
}

@test "lint: muxpm.sh passes shellcheck" {
  run shellcheck "$MUXPM"
  [ "$status" -eq 0 ]
}

@test "help: prints usage with --help and with no arguments" {
  run sh "$MUXPM" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Commands:"* ]]

  run sh "$MUXPM"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "cli: rejects unknown commands with non-zero exit" {
  run sh "$MUXPM" nonexistent-cmd
  [ "$status" -ne 0 ]
  [[ "$output" == *"Unknown command:"* ]]
}

@test "setup: installs locally into target dir and creates plugins dir" {
  dest="$BATS_TEST_TMPDIR/installed-muxpm"
  run sh "$MUXPM" setup "$dest"
  [ "$status" -eq 0 ]
  [ -x "$dest/muxpm.sh" ]
  [ -f "$dest/reset-theme.conf" ]
  [ -d "$MUXPM_DIR" ]
}

@test "setup: installs via stdin pipe using MUXPM_BASE_URL" {
  dest="$BATS_TEST_TMPDIR/piped-muxpm"
  src_dir=$(CDPATH='' cd -- "$BATS_TEST_DIRNAME/../src" && pwd)

  run sh -c '
    cd "$1"
    MUXPM_BASE_URL="file://$2" sh -s -- setup "$3" < "$2/muxpm.sh"
  ' _ "$BATS_TEST_TMPDIR" "$src_dir" "$dest"

  [ "$status" -eq 0 ]
  [ -x "$dest/muxpm.sh" ]
  [ -f "$dest/reset-theme.conf" ]
}

@test "setup: auto-detects XDG config without creating ghost ~/.tmux" {
  fake_home="$BATS_TEST_TMPDIR/xdg-home"
  mkdir -p "$fake_home/.config/tmux"
  touch "$fake_home/.config/tmux/tmux.conf"

  run env -u MUXPM_DIR HOME="$fake_home" XDG_CONFIG_HOME="$fake_home/.config" \
    sh "$MUXPM" setup
  [ "$status" -eq 0 ]
  [ -x "$fake_home/.config/tmux/muxpm/muxpm.sh" ]
  [ -d "$fake_home/.config/tmux/plugins" ]
  [ ! -e "$fake_home/.tmux" ]
}

@test "install: clones colliding repo names under <owner>/<repo> and pins #tag" {
  make_remote_repo alpha tmux
  make_remote_repo beta tmux
  alpha="file://$BATS_TEST_TMPDIR/remotes/alpha/tmux#v1.0"
  beta="file://$BATS_TEST_TMPDIR/remotes/beta/tmux"
  set_mux_opt "@plugins" "$alpha $beta "

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/tmux/.git" ]
  [ -d "$MUXPM_DIR/beta/tmux/.git" ]
  grep -q "loaded:alpha/tmux" "$LOADED_LOG"
  grep -q "loaded:beta/tmux" "$LOADED_LOG"
}

@test "install: loads local plugins without touching git" {
  local_dir=$(make_local_plugin)
  set_mux_opt "@plugins" "$local_dir "

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"[local]"* ]]
  grep -q "loaded:local" "$LOADED_LOG"
}

@test "install: fails cleanly on invalid plugin spec" {
  set_mux_opt "@plugins" "not-a-valid-spec "

  run sh "$MUXPM" install
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid plugin spec"* ]]
}

@test "list: reports missing, installed, and local plugin states" {
  make_remote_repo alpha tmux
  local_dir=$(make_local_plugin)
  set_mux_opt "@plugins" \
    "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux#v1.0 $local_dir "

  run sh "$MUXPM" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"[missing]"*"alpha/tmux (v1.0)"* ]]
  [[ "$output" == *"[local]"*"$local_dir"* ]]

  sh "$MUXPM" install >/dev/null
  run sh "$MUXPM" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"[installed]"*"alpha/tmux (v1.0)"* ]]
}

@test "init: binds default keys and executes installed *.tmux entrypoints" {
  make_remote_repo alpha tmux
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux "
  sh "$MUXPM" install >/dev/null
  rm -f "$LOADED_LOG" "$MOCK_STATE/calls.log"

  run sh "$MUXPM" init
  [ "$status" -eq 0 ]
  grep -q "bind-key -T prefix I run-shell" "$MOCK_STATE/calls.log"
  grep -q "bind-key -T prefix U run-shell" "$MOCK_STATE/calls.log"
  grep -q "bind-key -T prefix M-u run-shell" "$MOCK_STATE/calls.log"
  grep -q "loaded:alpha/tmux" "$LOADED_LOG"
}

@test "init: binds display-popup when @muxpm_popup is on" {
  set_mux_opt "@muxpm_popup" "on"
  set_mux_opt "@muxpm_sync_key" "M-s"

  run sh "$MUXPM" init
  [ "$status" -eq 0 ]
  grep -q "bind-key -T prefix I display-popup" "$MOCK_STATE/calls.log"
  grep -q "bind-key -T prefix M-s display-popup" "$MOCK_STATE/calls.log"
}

@test "init: auto-installs missing plugins when @muxpm_auto_install is on" {
  make_remote_repo alpha tmux
  set_mux_opt "@muxpm_auto_install" "on"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux "

  run sh "$MUXPM" init
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/tmux/.git" ]
  grep -q "loaded:alpha/tmux" "$LOADED_LOG"
}

@test "update: transitions from detached #tag back to remote default HEAD" {
  make_remote_repo alpha tmux
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux#v1.0 "
  sh "$MUXPM" install >/dev/null

  echo "# v2" >> "$BATS_TEST_TMPDIR/remotes/alpha/tmux/plugin.tmux"
  git -C "$BATS_TEST_TMPDIR/remotes/alpha/tmux" commit -q -am "v2"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux "

  run sh "$MUXPM" update
  [ "$status" -eq 0 ]
  grep -q "# v2" "$MUXPM_DIR/alpha/tmux/plugin.tmux"
}

@test "clean: removes unused <owner>/<repo> git repos, preserves local and level-1 dirs" {
  make_remote_repo alpha tmux
  make_remote_repo beta tmux
  local_dir=$(make_local_plugin)
  alpha="file://$BATS_TEST_TMPDIR/remotes/alpha/tmux"
  beta="file://$BATS_TEST_TMPDIR/remotes/beta/tmux"
  set_mux_opt "@plugins" "$alpha $beta $local_dir "
  sh "$MUXPM" install >/dev/null

  # Simulate legacy level-1 TPM folder (must remain untouched)
  mkdir -p "$MUXPM_DIR/legacy-tpm/.git"

  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux $local_dir "
  run sh "$MUXPM" clean
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/tmux/.git" ]
  [ ! -d "$MUXPM_DIR/beta/tmux" ]
  [ ! -d "$MUXPM_DIR/beta" ]
  [ -d "$local_dir" ]
  [ -d "$MUXPM_DIR/legacy-tpm/.git" ]
}

@test "sync: installs missing, updates active, and cleans removed plugins" {
  make_remote_repo alpha tmux
  make_remote_repo beta tmux
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/beta/tmux "
  sh "$MUXPM" install >/dev/null

  echo "# alpha v2" >> "$BATS_TEST_TMPDIR/remotes/alpha/tmux/plugin.tmux"
  git -C "$BATS_TEST_TMPDIR/remotes/alpha/tmux" commit -q -am "v2"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux "

  run sh "$MUXPM" sync
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/tmux/.git" ]
  grep -q "# alpha v2" "$MUXPM_DIR/alpha/tmux/plugin.tmux"
  [ ! -d "$MUXPM_DIR/beta/tmux" ]
}

@test "lock & restore: refused when @muxpm_lock feature flag is off" {
  run sh "$MUXPM" lock
  [ "$status" -ne 0 ]
  [[ "$output" == *"disabled"* ]]

  run sh "$MUXPM" restore
  [ "$status" -ne 0 ]
  [[ "$output" == *"disabled"* ]]
}

@test "lock & restore: saves exact SHAs and restores them when flag is on" {
  make_remote_repo alpha tmux
  set_mux_opt "@muxpm_lock" "on"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux#v1.0 "
  sh "$MUXPM" install >/dev/null

  v1_sha=$(git -C "$MUXPM_DIR/alpha/tmux" rev-parse HEAD)
  run sh "$MUXPM" lock
  [ "$status" -eq 0 ]
  grep -q "alpha/tmux $v1_sha" "$MUXPM_DIR/muxpm.lock"

  echo "# v2" >> "$BATS_TEST_TMPDIR/remotes/alpha/tmux/plugin.tmux"
  git -C "$BATS_TEST_TMPDIR/remotes/alpha/tmux" commit -q -am "v2"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/tmux "
  sh "$MUXPM" update >/dev/null
  [ "$(git -C "$MUXPM_DIR/alpha/tmux" rev-parse HEAD)" != "$v1_sha" ]

  run sh "$MUXPM" restore
  [ "$status" -eq 0 ]
  [ "$(git -C "$MUXPM_DIR/alpha/tmux" rev-parse HEAD)" = "$v1_sha" ]
}

@test "reset-theme: sources reset-theme.conf and clears @* except @muxpm_* and keep" {
  set_mux_opt "@muxpm_keep" "@continuum-* @custom_keep"
  cat > "$MOCK_STATE/options-g" <<'OPTS'
prefix C-s
@muxpm_dir ~/.tmux/plugins
@muxpm_keep "@continuum-* @custom_keep"
@continuum-save-interval 15
@custom_keep yes
@catppuccin_flavor mocha
@any_theme_var 123
OPTS
  cat > "$MOCK_STATE/options-wg" <<'OPTS'
mode-keys vi
@win_theme_var 1
OPTS

  run sh "$MUXPM" reset-theme
  [ "$status" -eq 0 ]
  grep -q "source-file -q .*reset-theme.conf" "$MOCK_STATE/calls.log"
  grep -q "set-option -guq @catppuccin_flavor" "$MOCK_STATE/calls.log"
  grep -q "set-option -guq @any_theme_var" "$MOCK_STATE/calls.log"
  grep -q "set-option -wguq @win_theme_var" "$MOCK_STATE/calls.log"
  run ! grep -q "@muxpm_dir" "$MOCK_STATE/calls.log"
  run ! grep -q "@muxpm_keep" "$MOCK_STATE/calls.log"
  run ! grep -q "@continuum-save-interval" "$MOCK_STATE/calls.log"
  run ! grep -q "@custom_keep" "$MOCK_STATE/calls.log"
  run ! grep -q "prefix" "$MOCK_STATE/calls.log"
}

@test "version: --version matches root VERSION file and SemVer format" {
  expected=$(cat "$VERSION_FILE")
  [[ "$expected" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]

  run sh "$MUXPM" --version
  [ "$status" -eq 0 ]
  [ "$output" = "muxpm $expected" ]

  run sh "$MUXPM" -v
  [ "$status" -eq 0 ]
  [ "$output" = "muxpm $expected" ]
}

@test "self-update: --check reports up-to-date and available update" {
  remote="$BATS_TEST_TMPDIR/remote"
  mkdir -p "$remote"
  cp "$VERSION_FILE" "$remote/VERSION"

  run env MUXPM_BASE_URL="file://$remote" sh "$MUXPM" self-update --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"up to date"* ]]

  printf '9.9.9\n' > "$remote/VERSION"
  run env MUXPM_BASE_URL="file://$remote" sh "$MUXPM" self-update --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"update available:"*"9.9.9"* ]]
}

@test "self-update: downloads new muxpm.sh and reset-theme.conf atomically" {
  inst="$BATS_TEST_TMPDIR/inst"
  remote="$BATS_TEST_TMPDIR/remote"
  mkdir -p "$inst" "$remote"
  sh "$MUXPM" setup "$inst" >/dev/null

  printf '9.9.9\n' > "$remote/VERSION"
  sed "s/^VERSION=.*/VERSION='9.9.9'/" "$MUXPM" > "$remote/muxpm.sh"
  printf '# updated reset\n' > "$remote/reset-theme.conf"

  run env MUXPM_BASE_URL="file://$remote" sh "$inst/muxpm.sh" self-update
  [ "$status" -eq 0 ]
  [[ "$output" == *"updated:"*"9.9.9"* ]]

  run sh "$inst/muxpm.sh" --version
  [ "$status" -eq 0 ]
  [ "$output" = "muxpm 9.9.9" ]
  grep -q "# updated reset" "$inst/reset-theme.conf"
}

@test "multiline @plugins: ignores # comment lines and inline comments, keeps #ref" {
  make_remote_repo alpha tmux
  make_remote_repo beta notify
  make_remote_repo gamma disabled

  set_mux_opt "@plugins" "
    file://$BATS_TEST_TMPDIR/remotes/alpha/tmux#v1.0  # pinned version
    # file://$BATS_TEST_TMPDIR/remotes/gamma/disabled
    file://$BATS_TEST_TMPDIR/remotes/beta/notify
  "

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/tmux/.git" ]
  [ -d "$MUXPM_DIR/beta/notify/.git" ]
  [ ! -d "$MUXPM_DIR/gamma/disabled" ]
}

@test "singular @plugin: still installs plugin and emits deprecation warning once" {
  make_remote_repo alpha notify
  set_mux_opt "@plugin" "file://$BATS_TEST_TMPDIR/remotes/alpha/notify"

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/alpha/notify/.git" ]
  [[ "$output" == *"warning: @plugin is deprecated; use @plugins"* ]]
  count=$(grep -c "@plugin is deprecated" "$MOCK_STATE/calls.log")
  [ "$count" -eq 1 ]
}

@test "list: duplicate declared specs are reported once in order" {
  set_mux_opt "@plugins" "owner/repo
other/tool
owner/repo"

  run sh "$MUXPM" list
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'owner/repo')" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c 'other/tool')" -eq 1 ]
}

@test "clean: preserves nested repos under a legacy level-1 git repo" {
  mkdir -p "$MUXPM_DIR/tpm/plugins"
  git -C "$MUXPM_DIR/tpm" init -q
  git -C "$MUXPM_DIR/tpm/plugins" init -q
  set_mux_opt "@plugins" ""

  run sh "$MUXPM" clean
  [ "$status" -eq 0 ]
  [ -d "$MUXPM_DIR/tpm/plugins/.git" ]
}

@test "hook: rejects a staged VERSION/script mismatch" {
  repo="$BATS_TEST_TMPDIR/hookrepo-ver"
  mkdir -p "$repo/src"
  git -C "$repo" init -q
  git -C "$repo" config user.email "t@example.com"
  git -C "$repo" config user.name "T"
  cp "$BATS_TEST_DIRNAME/../.githooks/pre-commit" "$repo/.git/hooks/pre-commit"
  chmod +x "$repo/.git/hooks/pre-commit"
  printf '0.1.0\n' > "$repo/VERSION"
  printf "#!/bin/sh\nVERSION='9.9.9'\n" > "$repo/src/muxpm.sh"
  git -C "$repo" add VERSION src/muxpm.sh

  run sh -c 'cd "$1" && sh .git/hooks/pre-commit' _ "$repo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"VERSION does not match"* ]]
}

@test "hook: fails when shellcheck is missing" {
  repo="$BATS_TEST_TMPDIR/hookrepo-sc"
  mkdir -p "$repo/src"
  git -C "$repo" init -q
  git -C "$repo" config user.email "t@example.com"
  git -C "$repo" config user.name "T"
  cp "$BATS_TEST_DIRNAME/../.githooks/pre-commit" "$repo/.git/hooks/pre-commit"
  chmod +x "$repo/.git/hooks/pre-commit"
  printf '#!/bin/sh\ntrue\n' > "$repo/src/extra.sh"
  git -C "$repo" add src/extra.sh

  run env PATH="/usr/bin:/bin" sh -c 'cd "$1" && sh .git/hooks/pre-commit' _ "$repo"
  [ "$status" -ne 0 ]
  [[ "$output" == *"shellcheck is required"* ]]
}

@test "parse: flattens nested remote groups and rejects 3-part shorthand" {
  set_mux_opt "@plugins" "
    https://gitlab.com/group/sub/repo.git
    https://gitlab.com/other/sub/repo.git
    catppuccin/tmuxtmux-plugins/tmux-resurrect
  "

  run sh "$MUXPM" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"group--sub/repo"* ]]
  [[ "$output" == *"other--sub/repo"* ]]
  [[ "$output" == *"[invalid]"*"catppuccin/tmuxtmux-plugins/tmux-resurrect"* ]]
  [[ "$output" == *"missing newline/space?"* ]]
}

@test "self-update --check: accepts pre-release SemVer and rejects double dots" {
  remote="$BATS_TEST_TMPDIR/remote-sem"
  mkdir -p "$remote"
  printf '0.2.0-rc.1\n' > "$remote/VERSION"

  run env MUXPM_BASE_URL="file://$remote" sh "$MUXPM" self-update --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"update available:"*"0.2.0-rc.1"* ]]

  printf '1..2\n' > "$remote/VERSION"
  run env MUXPM_BASE_URL="file://$remote" sh "$MUXPM" self-update --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"invalid remote version"* ]]
}

@test "local path: supports spaces in local plugin directories" {
  ldir="$BATS_TEST_TMPDIR/my plugins/foo"
  mkdir -p "$ldir"
  cat > "$ldir/spaced.tmux" <<EOF
#!/bin/sh
printf '%s\n' "loaded:spaced" >> "$LOADED_LOG"
EOF
  chmod +x "$ldir/spaced.tmux"
  set_mux_opt "@plugins" "$ldir"

  run sh "$MUXPM" list
  [ "$status" -eq 0 ]
  [[ "$output" == *"[local]"*"my plugins/foo"* ]]

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  grep -q "loaded:spaced" "$LOADED_LOG"
}

@test "self-update: rejects downloaded script with mismatched version" {
  work="$BATS_TEST_TMPDIR/work"
  serve="$BATS_TEST_TMPDIR/serve"
  mkdir -p "$work" "$serve"
  sh "$MUXPM" setup "$work" >/dev/null
  before=$(sh "$work/muxpm.sh" --version)

  printf '9.9.9\n' > "$serve/VERSION"
  printf '#!/bin/sh\necho bogus\n' > "$serve/muxpm.sh"
  printf '# bogus\n' > "$serve/reset-theme.conf"

  run env MUXPM_BASE_URL="file://$serve" sh "$work/muxpm.sh" self-update
  [ "$status" -ne 0 ]
  [[ "$output" == *"failed verification"* ]]
  [ "$(sh "$work/muxpm.sh" --version)" = "$before" ]
}

@test "install: accepts a 40-char commit SHA ref" {
  make_remote_repo alpha sha
  sha=$(git -C "$BATS_TEST_TMPDIR/remotes/alpha/sha" rev-parse HEAD)
  echo "# v2" >> "$BATS_TEST_TMPDIR/remotes/alpha/sha/plugin.tmux"
  git -C "$BATS_TEST_TMPDIR/remotes/alpha/sha" commit -q -am "v2"
  set_mux_opt "@plugins" "file://$BATS_TEST_TMPDIR/remotes/alpha/sha#$sha"

  run sh "$MUXPM" install
  [ "$status" -eq 0 ]
  [ "$(git -C "$MUXPM_DIR/alpha/sha" rev-parse HEAD)" = "$sha" ]
}

@test "notify: escapes tmux # format sequences in display-message" {
  set_mux_opt "@muxpm_lock" "on"
  set_mux_opt "@muxpm_lockfile" "$BATS_TEST_TMPDIR/lock#{pane_id}"
  set_mux_opt "@plugins" "owner/repo"

  run sh "$MUXPM" lock
  [ "$status" -eq 0 ]
  grep -Fq '##{pane_id}' "$MOCK_STATE/calls.log"
  ! grep -Fq 'lock#{pane_id}' "$MOCK_STATE/calls.log"
}

@test "init: registers muxpm arg alias on tmux >= 3.7 and muxpm-* compat aliases" {
  printf 'tmux 3.7b\n' > "$MOCK_STATE/version"

  run sh "$MUXPM" init
  [ "$status" -eq 0 ]
  grep -Fq 'set-option -saq command-alias muxpm=run-shell' "$MOCK_STATE/calls.log"
  grep -Fq '#{q:1} #{q:2}' "$MOCK_STATE/calls.log"
  grep -Fq 'set-option -saq command-alias muxpm-list=run-shell' "$MOCK_STATE/calls.log"
  grep -Fq 'set-option -saq command-alias muxpm-sync=run-shell' "$MOCK_STATE/calls.log"
}

@test "init: skips muxpm arg alias on tmux < 3.7 and updates existing alias in place" {
  printf 'tmux 3.5a\n' > "$MOCK_STATE/version"
  printf 'command-alias[7] "muxpm-list=run-shell old"\n' > "$MOCK_STATE/options-s"

  run sh "$MUXPM" init
  [ "$status" -eq 0 ]
  ! grep -Fq 'command-alias muxpm=' "$MOCK_STATE/calls.log"
  grep -Fq 'set-option -sq command-alias[7] muxpm-list=run-shell' "$MOCK_STATE/calls.log"
}
