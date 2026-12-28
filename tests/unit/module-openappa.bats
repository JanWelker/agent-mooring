#!/usr/bin/env bats
# modules/openappa: configure.sh with the appa and claude stubs, and
# install.sh with the curl stub and a fake `appa` inside the downloaded tarball.
#
# configure.sh:
#   no bundle in the image                       exit 1
#   nothing installed, or another release        appa plugin install claude-code --from <bundle> --sha256 <sha> --json; "installed"
#   release matches and clappa is executable     no install
#   claude missing                               not tested (the stubs directory always provides claude)
#   appa install fails                           exit 1, error message of appa's JSON in the output
#   chart policy loadable                        copied to ~/.config/appa/appa.toml, old one kept as .bak
#   chart policy not loadable                    exit 1, policy unchanged, candidate removed, $MOORING_RUN_DIR/openappa.rejected with the reason
#   rejected, then fixed (recovery)              the marker of the earlier start is removed, the fixed policy installed
#   check killed by the timeout                  the marker says the check did not finish
#   OpenCode: same marker on a rejected policy, removed on the next good start
#   chart policy equal to the installed one      appa describe not called
#   no policy in the chart, no ~/.config/appa    skipped
#   skills enabled with a clone                  /appa-guide/ appended once to .git/info/exclude
# install.sh:
#   good tarball and SHA256SUMS                  appa in $DESTDIR/usr/local/bin, bundle.tar.gz, bundle.sha256 and release in the plugin directory
#   SHA256SUMS lists another sum                 exit 1, nothing installed
#   TARGETARCH without an arch entry             exit 1
#   TARGETARCH=arm64                             downloads the aarch64 archive

load helpers

setup() {
  setup_env
  mod="$REPO_ROOT/modules/openappa"
  export MOORING_MODULES_DIR="$REPO_ROOT/modules"
  plug="$MOORING_PLUGINS_DIR/openappa"
  mkdir -p "$plug" "$HOME/.local/bin"
  echo bundle >"$plug/bundle.tar.gz"
  echo abc123 >"$plug/bundle.sha256"
  echo v0.48.0 >"$plug/release"
}

installed() {
  mkdir -p "$HOME/.config/appa/.appa/appa.toml"
  echo "{\"generation\": {\"release\": \"$1\"}}" >"$HOME/.config/appa/.appa/appa.toml/active.json"
  printf '#!/bin/sh\n' >"$HOME/.local/bin/clappa"
  chmod +x "$HOME/.local/bin/clappa"
}

opencode_setup() {
  enable opencode openappa
  adapter="$plug/marketplace/plugins/opencode"
  policy="$HOME/.config/appa/opencode/appa.toml"
  config="$MOORING_RUN_DIR/opencode.json"
  mkdir -p "$adapter" "$MOORING_RUN_DIR" "$MOORING_ETC_DIR/openappa"
  echo plugin >"$adapter/index.js"
  echo default >"$adapter/default.appa.toml"
  echo '{"plugins":["/other"],"mcp":{"servers":{"docs":{"url":"https://docs.example"}}}}' >"$config"
}

@test "OpenCode: verify its own policy and enable the adapter and direct MCP tools" {
  opencode_setup
  "$mod/configure.sh"
  logged "appa describe --adapter opencode --config $policy.chart --batteries-dir $plug/marketplace/batteries --check"
  not_logged_re 'plugin install'
  [ "$(cat "$policy")" = default ]
  [ ! -e "$HOME/.config/appa/appa.toml" ]
  jq -e --arg adapter "$adapter" '.plugins == ["/other", $adapter]
    and .mcp.servers.appa == {type:"remote",url:"http://127.0.0.1:8789/mcp",oauth:false,codemode:false}
    and .mcp.servers.docs.codemode == false' "$config"
}

@test "OpenCode: invalid chart policy preserves the PVC and prevents adapter registration" {
  opencode_setup
  mkdir -p "${policy%/*}"
  echo original >"$policy"
  echo invalid >"$MOORING_ETC_DIR/openappa/policy.toml"
  export STUB_APPA_EXIT_describe=1
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [ "$(cat "$policy")" = original ]
  [ ! -e "$policy.chart" ]
  jq -e '.plugins == ["/other"]' "$config"
  grep -q "does not load; the last valid policy stays" "$MOORING_RUN_DIR/openappa.rejected"
  # Recovery: a fixed value on the next start.
  unset STUB_APPA_EXIT_describe
  echo fixed >"$MOORING_ETC_DIR/openappa/policy.toml"
  echo '{"plugins":["/other"],"mcp":{"servers":{}}}' >"$config"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$policy")" = fixed ]
  [ "$(cat "$policy.bak")" = original ]
  [ ! -e "$MOORING_RUN_DIR/openappa.rejected" ]
}

@test "OpenCode: the appa server name cannot be taken by another MCP server" {
  opencode_setup
  echo '{"mcp":{"servers":{"appa":{"url":"https://example.com"}}}}' >"$config"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"name is reserved"* ]]
  jq -e '.mcp.servers.appa.url == "https://example.com"' "$config"
}

@test "configure: a missing bundle fails" {
  rm "$plug/bundle.tar.gz"
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no $plug/bundle.tar.gz in the image"* ]]
}

@test "configure: a fresh HOME gets the bundle installed" {
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  logged "appa plugin install claude-code --from $plug/bundle.tar.gz --sha256 abc123 --json"
  [[ "$output" == *"OpenAPPA v0.48.0 installed"* ]]
}

@test "configure: another installed release is replaced" {
  installed v0.40.0
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"(was: v0.40.0)"* ]]
  logged_re '^appa plugin install claude-code '
}

@test "configure: the image's release already installed is left alone" {
  installed v0.48.0
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(call_count appa)" -eq 0 ]
}

@test "configure: a missing clappa triggers the install again" {
  installed v0.48.0
  rm "$HOME/.local/bin/clappa"
  run "$mod/configure.sh"
  logged_re '^appa plugin install '
}

@test "configure: a failing install reports appa's message" {
  export STUB_APPA_EXIT=1 STUB_APPA_OUT='{"error": {"message": "bundle is damaged"}}'
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"bundle is damaged"* ]]
}

policy_setup() {
  installed v0.48.0
  mkdir -p "$MOORING_ETC_DIR/openappa"
  echo 'chart = true' >"$MOORING_ETC_DIR/openappa/policy.toml"
  echo 'old = true' >"$HOME/.config/appa/appa.toml"
}

@test "configure: a loadable chart policy replaces the policy, the old one is kept" {
  policy_setup
  export STUB_APPA_OUT_describe='Config: /x/.appa.toml.chart (loadable)'
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.config/appa/appa.toml")" = 'chart = true' ]
  [ "$(cat "$HOME/.config/appa/appa.toml.bak")" = 'old = true' ]
  [ ! -e "$HOME/.config/appa/.appa.toml.chart" ]
  logged "appa describe --config $HOME/.config/appa/.appa.toml.chart"
}

@test "configure: a chart policy that does not load fails and changes nothing" {
  policy_setup
  export STUB_APPA_OUT_describe='Config: /x (invalid)'
  run "$mod/configure.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not load; the last valid policy stays"* ]]
  [ "$(cat "$HOME/.config/appa/appa.toml")" = 'old = true' ]
  [ ! -e "$HOME/.config/appa/.appa.toml.chart" ]
  grep -q "modules.openappa.policy does not load" "$MOORING_RUN_DIR/openappa.rejected"
}

@test "configure: a fixed chart policy clears the rejection of an earlier start" {
  policy_setup
  mkdir -p "$MOORING_RUN_DIR"
  echo "stale" >"$MOORING_RUN_DIR/openappa.rejected"
  export STUB_APPA_OUT_describe='Config: /x/.appa.toml.chart (loadable)'
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.config/appa/appa.toml")" = 'chart = true' ]
  [ ! -e "$MOORING_RUN_DIR/openappa.rejected" ]
}

@test "configure: an unchanged policy clears the rejection of an earlier start" {
  policy_setup
  cp "$MOORING_ETC_DIR/openappa/policy.toml" "$HOME/.config/appa/appa.toml"
  mkdir -p "$MOORING_RUN_DIR"
  echo "stale" >"$MOORING_RUN_DIR/openappa.rejected"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_RUN_DIR/openappa.rejected" ]
}

@test "configure: a check killed by the timeout counts as rejected" {
  policy_setup
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  # The configure step's timeout, as seen by configure.sh: TERM during describe.
  cat >"$BATS_TEST_TMPDIR/bin/appa" <<'SH'
#!/bin/bash
[ "$1" != describe ] || kill -TERM "$PPID"
SH
  chmod +x "$BATS_TEST_TMPDIR/bin/appa"
  MOORING_SYSTEM_PATH="$BATS_TEST_TMPDIR/bin:$MOORING_SYSTEM_PATH" run "$mod/configure.sh"
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.config/appa/appa.toml")" = 'old = true' ]
  grep -q "did not finish" "$MOORING_RUN_DIR/openappa.rejected"
}

@test "configure: an unchanged policy is not checked again" {
  policy_setup
  cp "$MOORING_ETC_DIR/openappa/policy.toml" "$HOME/.config/appa/appa.toml"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(call_count appa)" -eq 0 ]
}

@test "configure: without a chart policy or an appa directory the policy step is skipped" {
  installed v0.48.0
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  rm -rf "$HOME/.config/appa"
  mkdir -p "$MOORING_ETC_DIR/openappa"
  echo 'chart = true' >"$MOORING_ETC_DIR/openappa/policy.toml"
  printf '#!/bin/sh\n' >"$HOME/.local/bin/clappa"
  run "$mod/configure.sh"
  [ ! -e "$HOME/.config/appa/appa.toml" ]
}

@test "configure: the appa-guide skill is kept out of the skills clone's git status" {
  installed v0.48.0
  enable openappa skills
  mkdir -p "$HOME/.claude/skills/.git/info"
  run "$mod/configure.sh"
  run "$mod/configure.sh"
  [ "$status" -eq 0 ]
  [ "$(grep -cxF /appa-guide/ "$HOME/.claude/skills/.git/info/exclude")" -eq 1 ]
}

# fake_release <sums sha override>: the archive of appa-<arch>-unknown-linux-gnu.
fake_release() {
  local d="$BATS_TEST_TMPDIR/dl"
  mkdir -p "$d/pkg"
  cat >"$d/pkg/appa" <<'SH'
#!/usr/bin/env bash
case "$1" in
  plugin) echo '{"status": "ok"}' ;;
  bundle)
    out="$3"
    mkdir -p "$HOME/marketplace/plugins/opencode" "$HOME/marketplace/batteries"
    echo 'plugin' >"$HOME/marketplace/plugins/opencode/index.js"
    echo 'policy' >"$HOME/marketplace/plugins/opencode/default.appa.toml"
    tar -czf "$out" -C "$HOME" marketplace
    jq -n --arg s "$(sha256sum "$out" | awk '{print $1}')" '{status: "ok", result: {sha256: $s}, version: {release: "v9.9.9"}}'
    ;;
esac
SH
  chmod +x "$d/pkg/appa"
  tar -czf "$d/appa.tar.gz" -C "$d/pkg" ./appa
  sum="${1:-$(sha256sum "$d/appa.tar.gz" | awk '{print $1}')}"
  echo "$sum  appa-x86_64-unknown-linux-gnu.tar.gz" >"$d/SHA256SUMS"
  echo "$sum  appa-aarch64-unknown-linux-gnu.tar.gz" >>"$d/SHA256SUMS"
  export STUB_CURL_MAP="$d/map"
  {
    echo "SHA256SUMS|$d/SHA256SUMS"
    echo "unknown-linux-gnu.tar.gz|$d/appa.tar.gz"
  } >"$STUB_CURL_MAP"
  export DESTDIR="$BATS_TEST_TMPDIR/root" TARGETARCH=amd64
}

@test "install: appa and the bundle land in the image tree" {
  fake_release
  run "$mod/install.sh"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/appa" ]
  out="$DESTDIR/opt/mooring/plugins/openappa"
  [ -f "$out/marketplace/plugins/opencode/index.js" ]
  [ "$(cat "$out/release")" = v9.9.9 ]
  [ "$(cat "$out/bundle.sha256")" = "$(sha256sum "$out/bundle.tar.gz" | awk '{print $1}')" ]
  logged_re 'releases/download/v[0-9.]+/appa-x86_64-unknown-linux-gnu.tar.gz$'
}

@test "install: a checksum that SHA256SUMS does not list fails" {
  fake_release "$(printf '3%.0s' {1..64})"
  run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"SHA256SUMS lists"* ]]
  [ ! -e "$DESTDIR/usr/local/bin/appa" ]
}

@test "install: an architecture without an entry fails" {
  fake_release
  TARGETARCH=s390x run "$mod/install.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no arch entry for 's390x'"* ]]
}

@test "install: arm64 downloads the aarch64 archive" {
  fake_release
  TARGETARCH=arm64 run "$mod/install.sh"
  logged_re 'appa-aarch64-unknown-linux-gnu.tar.gz$'
}
