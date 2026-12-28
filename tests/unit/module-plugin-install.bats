#!/usr/bin/env bats
# Build both plugins from small local git archives with the same layout as
# the upstream releases. The curl stub serves the archives and engine.

load helpers

setup() {
  setup_env
  use_real git
  copy_modules
  export DESTDIR="$BATS_TEST_TMPDIR/root" STUB_CURL_MAP="$BATS_TEST_TMPDIR/map"
  src="$BATS_TEST_TMPDIR/src"
  mkdir -p "$src"
  rgit -C "$src" init -q -b main
  echo license >"$src/LICENSE"
}

archive() {
  local module="$1"
  inst="$MOORING_MODULES_DIR/$module/install.sh"
  out="$DESTDIR/opt/mooring/plugins/$module"
  rgit -C "$src" add .
  rgit -C "$src" commit -q -m "chore: fixture"
  commit="$(rgit -C "$src" rev-parse HEAD)"
  sed -i "s/^digest:.*/digest: $commit/" "$MOORING_MODULES_DIR/$module/module.yaml"
  rgit -C "$src" archive --prefix=source/ HEAD | gzip >"$BATS_TEST_TMPDIR/src.tar.gz"
  echo "/archive/|$BATS_TEST_TMPDIR/src.tar.gz" >"$STUB_CURL_MAP"
}

impeccable() {
  local scripts="$src/plugin/skills/impeccable/scripts" hash
  mkdir -p "$scripts" "$src/plugin/.claude-plugin" "$src/.opencode"
  echo notice >"$src/NOTICE.md"
  echo '{}' >"$src/plugin/.claude-plugin/plugin.json"
  echo skill >"$scripts/../SKILL.md"
  echo 0.1.2 >"$scripts/VERSION"
  echo engine >"$BATS_TEST_TMPDIR/engine"
  hash="$(sha256sum "$BATS_TEST_TMPDIR/engine" | cut -d' ' -f1)"
  echo "0.1.2 impeccable-linux-arm64 $hash" >"$scripts/engine-checksums.txt"
  cp -R "$src/plugin/skills" "$src/.opencode/"
  archive impeccable
  echo "/engine-v0.1.2/impeccable-linux-arm64|$BATS_TEST_TMPDIR/engine" >>"$STUB_CURL_MAP"
  export TARGETARCH=arm64
}

@test "Impeccable: both layouts use the engine pinned by the skill" {
  impeccable
  "$inst"
  jq -e --arg root "$out" '.skills == [$root + "/opencode-skills"]
    and (.commands.impeccable.template | contains("impeccable"))' "$out/opencode.json"
  local bin=impeccable/scripts/bin/linux-arm64/impeccable
  [ -x "$out/skills/$bin" ]
  [ "$out/opencode-skills/$bin" -ef "$out/skills/$bin" ]
  cmp "$BATS_TEST_TMPDIR/engine" "$out/skills/$bin"
}

@test "Impeccable: a bad engine checksum leaves the existing install untouched" {
  impeccable
  mkdir -p "$out"
  echo old >"$out/existing"
  echo corrupt >"$BATS_TEST_TMPDIR/engine"
  run "$inst"
  [ "$status" -ne 0 ]
  [[ "$output" == *FAILED* ]]
  [ "$(cat "$out/existing")" = old ]
}

@test "TokenEconomizer: the build installs Claude hooks and a V2 plugin directory" {
  mkdir -p "$src/scripts"
  cat >"$src/scripts/build_plugin.py" <<'PY'
from pathlib import Path
import sys
assert sys.argv[1] == "--out"
root = Path(sys.argv[2]) / "tokeneconomizer"
for name in [".claude-plugin/plugin.json", "scripts/te-hook", "opencode/tokeneconomizer.ts"]:
    path = root / name
    path.parent.mkdir(parents=True)
    path.write_text("fixture")
    path.chmod(0o755)
PY
  archive tokeneconomizer
  "$inst"
  logged_re "^curl .* https://github.com/microsoft/TokenEconomizer/archive/$commit.tar.gz$"
  [ -s "$out/.claude-plugin/plugin.json" ]
  [ -x "$out/scripts/te-hook" ]
  [ -s "$out/opencode/index.ts" ]
  jq -e --arg root "$out" '.plugins == [$root + "/opencode"]' "$out/opencode.json"
}

@test "TokenEconomizer: a mismatched archive is rejected before running its build" {
  mkdir "$src/scripts"
  echo "open('$BATS_TEST_TMPDIR/built', 'w').close()" >"$src/scripts/build_plugin.py"
  archive tokeneconomizer
  sed -i "s/^digest:.*/digest: $(printf '0%.0s' {1..40})/" "$MOORING_MODULES_DIR/tokeneconomizer/module.yaml"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"is commit '$commit'"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/built" ]
}
