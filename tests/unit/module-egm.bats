#!/usr/bin/env bats
# modules/egm/install.sh (build time) in a copy of modules/ whose pinned
# digest is the commit of a temporary git repository; the source archive is
# `git archive` output served by the curl stub, git is the real one.
#
#   archive made from the pinned commit          exit 0, plugin tree (with .claude-plugin/plugin.json) in $DESTDIR/opt/mooring/plugins/egm, world-readable
#   download                                     of the `source` URL with {version} expanded
#   archive of another commit                    exit 1 "is commit", nothing installed
#   archive without commit id (plain tar)        exit 1 "unknown"
#   archive without .claude-plugin/plugin.json   exit 1
#   download fails                               exit 1
#   existing plugin directory                    replaced

load helpers

setup() {
  setup_env
  use_real git
  copy_modules
  export DESTDIR="$BATS_TEST_TMPDIR/root"
  inst="$MOORING_MODULES_DIR/egm/install.sh"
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
  commit="$(rgit -C "$src" rev-parse HEAD)"
  rgit -C "$src" archive --prefix=egm-src/ HEAD | gzip >"$BATS_TEST_TMPDIR/src.tar.gz"
  sed -i "s/^digest:.*/digest: $commit/" "$MOORING_MODULES_DIR/egm/module.yaml"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/curl.map"
  echo "/archive/refs/tags/|$BATS_TEST_TMPDIR/src.tar.gz" >"$STUB_CURL_MAP"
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
  local version
  version="$(yq -r .version "$MOORING_MODULES_DIR/egm/module.yaml")"
  logged_re "^curl .* https://github.com/google/elephant-goldfish-model/archive/refs/tags/$version.tar.gz\$"
}

@test "an archive of another commit is refused" {
  sed -i "s/^digest:.*/digest: $(printf 'a%.0s' {1..40})/" "$MOORING_MODULES_DIR/egm/module.yaml"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is commit '$commit'"* ]]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm" ]
}

@test "an archive without a commit id is refused" {
  tar -czf "$BATS_TEST_TMPDIR/src.tar.gz" -C "$src" .claude-plugin README
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is commit 'unknown'"* ]]
}

@test "an archive without plugin.json is refused" {
  rgit -C "$src" rm -q -r .claude-plugin
  rgit -C "$src" commit -q -m "chore: drop"
  rgit -C "$src" archive --prefix=egm-src/ HEAD | gzip >"$BATS_TEST_TMPDIR/src.tar.gz"
  sed -i "s/^digest:.*/digest: $(rgit -C "$src" rev-parse HEAD)/" "$MOORING_MODULES_DIR/egm/module.yaml"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no .claude-plugin/plugin.json"* ]]
}

@test "a failed download fails" {
  : >"$STUB_CURL_MAP"
  run "$inst"
  [ "$status" -ne 0 ]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm" ]
}

@test "an existing plugin directory is replaced" {
  mkdir -p "$DESTDIR/opt/mooring/plugins/egm"
  echo old >"$DESTDIR/opt/mooring/plugins/egm/old-file"
  run "$inst"
  [ "$status" -eq 0 ]
  [ ! -e "$DESTDIR/opt/mooring/plugins/egm/old-file" ]
}
