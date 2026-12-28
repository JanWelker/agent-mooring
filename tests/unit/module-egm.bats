#!/usr/bin/env bats
# modules/egm/install.sh (build time) and modules/plugin-source.sh in a copy
# of modules/ whose `source` is a temporary git repository with the pinned
# tag; `digest` is its commit, git is the real one.
#
#   tag names the pinned commit                  exit 0, plugin tree (with .claude-plugin/plugin.json) in $DESTDIR/opt/mooring/plugins/egm, world-readable
#   fetch                                        of the pinned commit by id, then of refs/tags/<version>
#   tag names another commit                     exit 1 "is commit", nothing installed
#   tag missing                                  exit 1 "cannot fetch refs/tags/"
#   pinned commit not in the repository          exit 1 "cannot fetch commit", nothing installed
#   digest not a full commit id                  exit 1 "not a full commit id"
#   ref neither a tag nor a branch               exit 1
#   tree without .claude-plugin/plugin.json      exit 1
#   existing plugin directory                    replaced

load helpers

setup() {
  setup_env
  use_real git
  copy_modules
  export DESTDIR="$BATS_TEST_TMPDIR/root"
  inst="$MOORING_MODULES_DIR/egm/install.sh"
  manifest="$MOORING_MODULES_DIR/egm/module.yaml"
  version="$(yq -r .version "$manifest")"
  src="$BATS_TEST_TMPDIR/src"
  mkdir -p "$src/.claude-plugin"
  echo '{"name": "egm"}' >"$src/.claude-plugin/plugin.json"
  mkdir -p "$src/skills/egm-review" "$src/agents"
  printf '%s\n' --- 'name: egm-review' 'description: Review a file' --- 'Review.' >"$src/skills/egm-review/SKILL.md"
  printf '%s\n' --- 'name: egm-style' 'description: Style' --- 'Check style.' >"$src/agents/style.md"
  echo readme >"$src/README"
  rgit -C "$src" init -q -b main
  rgit -C "$src" add .
  rgit -C "$src" commit -q -m "chore: plugin"
  commit="$(pin_source egm "$src")"
}

@test "installs the plugin of the pinned commit" {
  run "$inst"
  [ "$status" -eq 0 ]
  [ -f "$DESTDIR/opt/mooring/plugins/egm/.claude-plugin/plugin.json" ]
  jq -e '.commands["egm-review"].description == "Review a file"
    and (.agents["egm-style"].system | contains("Check style."))
    and .agents["egm-style"].permissions[0].effect == "deny"' \
    "$DESTDIR/opt/mooring/plugins/egm/opencode.json"
  [ "$(cat "$DESTDIR/opt/mooring/plugins/egm/README")" = readme ]
  [ "$(stat -c %a "$DESTDIR/opt/mooring/plugins/egm/README")" -ge 644 ]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm/.git" ]
  logged_re "^git .* fetch -q --no-tags --depth 1 origin $commit\$"
  logged_re "^git .* fetch -q --no-tags --filter=tree:0 origin \+refs/tags/$version:refs/pin\$"
}

@test "a tag on another commit is refused" {
  local pinned="$commit"
  echo changed >"$src/README"
  rgit -C "$src" commit -q -a -m "chore: move"
  rgit -C "$src" tag -f "$version" >/dev/null
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refs/tags/$version is commit '$(rgit -C "$src" rev-parse HEAD)', not $pinned"* ]]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm" ]
}

@test "a missing tag is refused" {
  rgit -C "$src" tag -d "$version" >/dev/null
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot fetch refs/tags/$version"* ]]
}

@test "a commit the repository does not have is refused" {
  sed -i "s/^digest:.*/digest: $(printf 'a%.0s' {1..40})/" "$manifest"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot fetch commit aaaa"* ]]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm" ]
}

@test "a short digest is refused before any fetch" {
  sed -i "s/^digest:.*/digest: ${commit:0:12}/" "$manifest"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not a full commit id"* ]]
  [ "$(call_count git)" -eq 0 ]
}

@test "a ref that is neither a tag nor a branch is refused" {
  sed -i 's|^ref:.*|ref: "{version}"|' "$manifest"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"neither refs/tags/"* ]]
}

@test "a tree without plugin.json is refused" {
  rgit -C "$src" rm -q -r .claude-plugin
  rgit -C "$src" commit -q -m "chore: drop"
  commit="$(pin_source egm "$src")"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no .claude-plugin/plugin.json"* ]]
}

@test "an existing plugin directory is replaced" {
  mkdir -p "$DESTDIR/opt/mooring/plugins/egm"
  echo old >"$DESTDIR/opt/mooring/plugins/egm/old-file"
  run "$inst"
  [ "$status" -eq 0 ]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm/old-file" ]
}
