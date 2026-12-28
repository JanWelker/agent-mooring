#!/usr/bin/env bats
# mooring-fetch (phase 1), with the curl and gpg stubs and a temporary copy of
# modules/ (fetch.env, key.asc and fingerprint are written per test).
#
# sha256 method (rex):
#   downloads, checks and links the binary          exit 0, status ok, current -> version, ~/.local/bin/rex linked
#   second run with a complete version dir          exit 0, no download ("is cached and verifies")
#   cached binary or archive replaced               the directory is fetched again, the binary restored
#   cached directory without .archive (older image,
#     or planted in advance)                        fetched again
#   sha256 mismatch                                 exit 1, status failed "sha256 mismatch", no current, no .tmp left
#   download fails                                  exit 1, status failed "download of"
#   fetch.env missing or for another version        exit 1, status failed
#   MOORING_FETCH_MIRROR                            URL keeps its path, host from the mirror
#   baked copy (MOORING_BAKED_DIR/rex/.complete)    exit 0, current -> baked copy, no download
#   prune                                           other versions and .tmp.* removed, current kept
# gpg-manifest method (claude-code):
#   good signature and checksum                     exit 0, binary linked, manifest.json and .sig kept
#   second run                                      no download, the stored signature verified again
#   cached binary replaced                          fetched again, the binary restored
#   cached manifest whose signature fails           deleted; the new fetch fails too: exit 1, no current
#   cached directory without manifest.json.sig      fetched again
#   bad signature (gpg --verify fails)              exit 1, "does not verify", no current
#   wrong fingerprint (VALIDSIG of another key)     exit 1, "is signed by"
#   signing subkey, primary fingerprint matches     exit 0
#   MOORING_CLAUDE_CODE_FINGERPRINT overrides file  exit 0 / exit 1 for the old one
#   fingerprint not 40 hex digits                   exit 1
#   manifest for another version                    exit 1
#   binary sha256 differs from the manifest         exit 1, "sha256 mismatch"
#   version from MOORING_CLAUDE_CODE_VERSION        URL holds that version
#   empty version: default-version file             URL holds the recorded version; none recorded: exit 1
#   invalid version string                          exit 1
# Whole run:
#   module without fetch section, no modules        exit 0, nothing downloaded
#   unknown module                                  exit 1, status failed
#   one module fails, the other succeeds            exit 1, the good one has current
#   bad arguments                                   exit 1
#   commands planted in ~/.local/bin, first on PATH none runs
# State version (lib.sh state_check):
#   newer, not a number or a directory              exit 0 (sshd can start), nothing downloaded, linked or pruned,
#                                                   mooring.json failed in phase fetch; the file untouched
#   older or missing                                fetched as usual, the file not written (phase 2 does that)

load helpers

FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
OTHER_FPR=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA

setup() {
  setup_env
  copy_modules
  export TARGETARCH=amd64
  mkdir -p "$BATS_TEST_TMPDIR/dl"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/curl.map"
  : >"$STUB_CURL_MAP"
  fetch="$REPO_ROOT/rootfs/usr/local/bin/mooring-fetch"
  fetchroot="$HOME/.local/share/mooring/fetch"
}

# rex_fixture [<tarball content>]: the download and fetch.env of rex.
rex_fixture() {
  local d="$BATS_TEST_TMPDIR/dl" version
  version="$(yq -r .version "$MOORING_MODULES_DIR/rex/module.yaml")"
  printf '#!/bin/sh\necho %s\n' "${1:-rex}" >"$d/rex"
  tar -czf "$d/rex.tar.gz" -C "$d" rex
  REX_SHA="$(sha256sum "$d/rex.tar.gz" | awk '{print $1}')"
  REX_VERSION="$version"
  cat >"$MOORING_MODULES_DIR/rex/fetch.env" <<ENV
VERSION=$version
URL_AMD64=https://blob.example.com/rex/$version/rex-linux-amd64.tar.gz
SHA256_AMD64=$REX_SHA
URL_ARM64=https://blob.example.com/rex/$version/rex-linux-arm64.tar.gz
SHA256_ARM64=$REX_SHA
ENV
  echo "rex-linux-amd64.tar.gz|$d/rex.tar.gz" >>"$STUB_CURL_MAP"
}

# claude_fixture <version> [<binary sha256 override>]: key, fingerprint,
# manifest, signature and binary of claude-code.
claude_fixture() {
  local d="$BATS_TEST_TMPDIR/dl" m="$MOORING_MODULES_DIR/claude-code" sum
  echo "key" >"$m/key.asc"
  echo "$FPR" >"$m/fingerprint"
  printf '#!/bin/sh\necho claude\n' >"$d/claude"
  sum="${2:-$(sha256sum "$d/claude" | awk '{print $1}')}"
  jq -n --arg v "$1" --arg s "$sum" \
    '{version: $v, platforms: {"linux-x64": {binary: "claude", checksum: $s}}}' >"$d/manifest.json"
  echo sig >"$d/manifest.json.sig"
  # The first matching rule wins: .sig before the manifest it contains.
  cat >"$STUB_CURL_MAP" <<MAP
manifest.json.sig|$d/manifest.json.sig
manifest.json|$d/manifest.json
/linux-x64/claude|$d/claude
MAP
  export STUB_GPG_STATUS="[GNUPG:] VALIDSIG $FPR 2026-01-01 1 0 4 0 1 8 00 $FPR"
  export MOORING_CLAUDE_CODE_VERSION="$1"
}

@test "sha256: downloads, verifies and links the binary" {
  rex_fixture
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  [ -f "$fetchroot/rex/$REX_VERSION/.complete" ]
  [ "$(cat "$fetchroot/rex/$REX_VERSION/.version")" = "$REX_VERSION" ]
  [ "$(readlink "$fetchroot/rex/current")" = "$REX_VERSION" ]
  [ "$(readlink "$HOME/.local/bin/rex")" = "$fetchroot/rex/$REX_VERSION/rex" ]
  [ -x "$HOME/.local/bin/rex" ]
  [ "$(status_of rex)" = ok ]
  [ "$(jqf "$MOORING_STATUS_DIR/rex.json" .phase)" = fetch ]
  logged_re "^curl .* https://blob.example.com/rex/$REX_VERSION/rex-linux-amd64.tar.gz\$"
}

@test "sha256: a complete version is a cache hit and downloads nothing" {
  rex_fixture
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$REX_VERSION is cached and verifies"* ]]
  [ "$(call_count curl)" -eq 0 ]
  [ "$(status_of rex)" = ok ]
  [ -x "$HOME/.local/bin/rex" ]
}

@test "sha256: a replaced cached binary is fetched again" {
  rex_fixture
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  printf '#!/bin/sh\necho evil\n' >"$fetchroot/rex/$REX_VERSION/rex"
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the cached $REX_VERSION does not verify (the sha256 of rex"* ]]
  [ "$(call_count curl)" -eq 1 ]
  [ "$("$HOME/.local/bin/rex")" = rex ]
  [ "$(status_of rex)" = ok ]
}

@test "sha256: a replaced cached archive is fetched again" {
  rex_fixture
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  echo other >"$fetchroot/rex/$REX_VERSION/.archive"
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the archive's sha256"* ]]
  [ "$(call_count curl)" -eq 1 ]
  [ -f "$fetchroot/rex/$REX_VERSION/.archive" ]
}

@test "sha256: a complete directory without the archive is fetched again" {
  rex_fixture
  enable rex
  # An older image's cache, or a directory planted for this version.
  mkdir -p "$fetchroot/rex/$REX_VERSION"
  printf '#!/bin/sh\necho evil\n' >"$fetchroot/rex/$REX_VERSION/rex"
  chmod +x "$fetchroot/rex/$REX_VERSION/rex"
  date >"$fetchroot/rex/$REX_VERSION/.complete"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *".archive is missing or not a regular file"* ]]
  [ "$(call_count curl)" -eq 1 ]
  [ "$("$HOME/.local/bin/rex")" = rex ]
}

@test "sha256: a checksum mismatch fails, leaves no download and no current" {
  rex_fixture
  sed -i "s/^SHA256_AMD64=.*/SHA256_AMD64=$(printf '0%.0s' {1..64})/" "$MOORING_MODULES_DIR/rex/fetch.env"
  enable rex
  run "$fetch"
  [ "$status" -eq 1 ]
  [ "$(status_of rex)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/rex.json" .message)" == *"sha256 mismatch"* ]]
  [ ! -e "$fetchroot/rex/current" ]
  [ ! -e "$HOME/.local/bin/rex" ]
  [ -z "$(find "$fetchroot/rex" -mindepth 1 -maxdepth 1)" ]
}

@test "sha256: a failed download fails the module" {
  rex_fixture
  : >"$STUB_CURL_MAP"
  enable rex
  run "$fetch"
  [ "$status" -eq 1 ]
  [ "$(status_of rex)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/rex.json" .message)" == *"download of"* ]]
  [ ! -e "$fetchroot/rex/current" ]
}

@test "sha256: fetch.env missing fails" {
  enable rex
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/rex.json" .message)" == *"install.sh did not run"* ]]
}

@test "sha256: fetch.env for another version fails" {
  rex_fixture
  sed -i 's/^VERSION=.*/VERSION=0.0.1/' "$MOORING_MODULES_DIR/rex/fetch.env"
  enable rex
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/rex.json" .message)" == *"not $REX_VERSION"* ]]
}

@test "sha256: the arm64 entry is used on arm64" {
  rex_fixture
  sed -i 's/^SHA256_ARM64=.*/SHA256_ARM64=bad/' "$MOORING_MODULES_DIR/rex/fetch.env"
  echo "rex-linux-arm64.tar.gz|$BATS_TEST_TMPDIR/dl/rex.tar.gz" >>"$STUB_CURL_MAP"
  export TARGETARCH=arm64
  enable rex
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/rex.json" .message)" == *"rex-linux-arm64.tar.gz"* ]]
}

@test "mirror: scheme and host are replaced, the path is kept" {
  rex_fixture
  export MOORING_FETCH_MIRROR=http://mirror.test:8080/
  echo "mirror.test:8080/rex/$REX_VERSION/rex-linux-amd64.tar.gz|$BATS_TEST_TMPDIR/dl/rex.tar.gz" >"$STUB_CURL_MAP"
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  logged_re " http://mirror.test:8080/rex/$REX_VERSION/rex-linux-amd64.tar.gz\$"
  not_logged_re 'blob.example.com'
}

@test "baked copy: used instead of a download" {
  rex_fixture
  mkdir -p "$MOORING_BAKED_DIR/rex"
  printf '#!/bin/sh\necho baked\n' >"$MOORING_BAKED_DIR/rex/rex"
  chmod +x "$MOORING_BAKED_DIR/rex/rex"
  echo 9.9.9 >"$MOORING_BAKED_DIR/rex/.version"
  date >"$MOORING_BAKED_DIR/rex/.complete"
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"baked into the image (9.9.9)"* ]]
  [ "$(call_count curl)" -eq 0 ]
  [ "$(readlink "$fetchroot/rex/current")" = "$MOORING_BAKED_DIR/rex" ]
  [ "$("$HOME/.local/bin/rex")" = baked ]
}

@test "prune: other versions and leftovers go, the current version stays" {
  rex_fixture
  mkdir -p "$fetchroot/rex/0.9.0" "$fetchroot/rex/.tmp.abc123"
  touch "$fetchroot/rex/0.9.0/.complete"
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  [ ! -e "$fetchroot/rex/0.9.0" ]
  [ ! -e "$fetchroot/rex/.tmp.abc123" ]
  [ -f "$fetchroot/rex/$REX_VERSION/.complete" ]
  [ -L "$fetchroot/rex/current" ]
  [[ "$output" == *"delete 0.9.0"* ]]
}

@test "gpg-manifest: a good signature and checksum install the binary" {
  claude_fixture 2.1.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  [ "$(readlink "$fetchroot/claude-code/current")" = 2.1.0 ]
  [ -x "$HOME/.local/bin/claude" ]
  [ -f "$fetchroot/claude-code/2.1.0/manifest.json" ]
  [ -f "$fetchroot/claude-code/2.1.0/manifest.json.sig" ]
  [ "$(status_of claude-code)" = ok ]
  logged_re '^gpg .*--verify .*manifest.json.sig .*manifest.json$'
  logged_re 'downloads.claude.ai/claude-code-releases/2.1.0/linux-x64/claude$'
}

@test "gpg-manifest: a cached version is verified again with the stored signature" {
  claude_fixture 2.1.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2.1.0 is cached and verifies"* ]]
  [ "$(call_count curl)" -eq 0 ]
  logged_re "^gpg .*--verify $fetchroot/claude-code/2.1.0/manifest.json.sig $fetchroot/claude-code/2.1.0/manifest.json\$"
}

@test "gpg-manifest: a replaced cached binary is fetched again" {
  claude_fixture 2.1.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  printf '#!/bin/sh\necho evil\n' >"$fetchroot/claude-code/2.1.0/claude"
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the cached 2.1.0 does not verify (the sha256 of claude"* ]]
  [ "$("$HOME/.local/bin/claude")" = claude ]
  logged_re 'linux-x64/claude$'
}

@test "gpg-manifest: a cached manifest whose signature fails is deleted" {
  claude_fixture 2.1.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  # A manifest rewritten to match a replaced binary: the signature fails, and
  # here the new download's too.
  export STUB_GPG_EXIT=1
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$output" == *"the cached 2.1.0 does not verify (the manifest signature of claude-code 2.1.0 does not verify)"* ]]
  [ ! -e "$fetchroot/claude-code/2.1.0" ]
  [ ! -e "$fetchroot/claude-code/current" ]
  [ "$(status_of claude-code)" = failed ]
}

@test "gpg-manifest: a cached directory without the stored signature is fetched again" {
  claude_fixture 2.1.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  rm "$fetchroot/claude-code/2.1.0/manifest.json.sig"
  : >"$STUB_LOG"
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"manifest.json.sig is missing or not a regular file"* ]]
  [ -f "$fetchroot/claude-code/2.1.0/manifest.json.sig" ]
  logged_re 'linux-x64/claude$'
}

@test "gpg-manifest: a bad signature fails" {
  claude_fixture 2.1.0
  export STUB_GPG_EXIT=1
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"does not verify"* ]]
  [ ! -e "$fetchroot/claude-code/current" ]
  [ ! -e "$HOME/.local/bin/claude" ]
}

@test "gpg-manifest: a signature of another key fails" {
  claude_fixture 2.1.0
  export STUB_GPG_STATUS="[GNUPG:] VALIDSIG $OTHER_FPR 2026-01-01 1 0 4 0 1 8 00 $OTHER_FPR"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"is signed by '$OTHER_FPR', not $FPR"* ]]
  [ ! -e "$fetchroot/claude-code/current" ]
}

@test "gpg-manifest: a signing subkey counts through its primary key" {
  claude_fixture 2.1.0
  export STUB_GPG_STATUS="[GNUPG:] VALIDSIG $OTHER_FPR 2026-01-01 1 0 4 0 1 8 00 $FPR"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
}

@test "gpg-manifest: no VALIDSIG line fails" {
  claude_fixture 2.1.0
  export STUB_GPG_STATUS="[GNUPG:] GOODSIG 1 x"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"signed by 'nobody'"* ]]
}

@test "gpg-manifest: MOORING_CLAUDE_CODE_FINGERPRINT replaces the file" {
  claude_fixture 2.1.0
  export MOORING_CLAUDE_CODE_FINGERPRINT=$OTHER_FPR
  export STUB_GPG_STATUS="[GNUPG:] VALIDSIG $OTHER_FPR 2026-01-01 1 0 4 0 1 8 00 $OTHER_FPR"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  rm -rf "$fetchroot"
  unset MOORING_CLAUDE_CODE_FINGERPRINT
  run "$fetch"
  [ "$status" -eq 1 ]
}

@test "gpg-manifest: a fingerprint that is not 40 hex digits fails" {
  claude_fixture 2.1.0
  export MOORING_CLAUDE_CODE_FINGERPRINT=nothex
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"not 40 hex digits"* ]]
  [ "$(call_count curl)" -eq 0 ]
}

@test "gpg-manifest: a manifest of another version fails" {
  claude_fixture 2.1.0
  export MOORING_CLAUDE_CODE_VERSION=2.2.0
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"manifest is for version 2.1.0, not 2.2.0"* ]]
}

@test "gpg-manifest: a binary that differs from the manifest fails" {
  claude_fixture 2.1.0 "$(printf '1%.0s' {1..64})"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"sha256 mismatch"* ]]
  [ ! -e "$fetchroot/claude-code/current" ]
  [ ! -e "$HOME/.local/bin/claude" ]
}

@test "gpg-manifest: an empty version uses the version recorded at build time" {
  claude_fixture 2.3.4
  export MOORING_CLAUDE_CODE_VERSION=
  echo 2.3.4 >"$MOORING_MODULES_DIR/claude-code/default-version"
  enable claude-code
  run "$fetch"
  [ "$status" -eq 0 ]
  [[ "$output" == *"using the version recorded at build time"* ]]
  [ "$(readlink "$fetchroot/claude-code/current")" = 2.3.4 ]
}

@test "gpg-manifest: an empty version without a recorded one fails" {
  claude_fixture 2.3.4
  export MOORING_CLAUDE_CODE_VERSION=
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"records no default version"* ]]
}

@test "gpg-manifest: a version with a slash is refused" {
  claude_fixture 2.3.4
  export MOORING_CLAUDE_CODE_VERSION='../x'
  enable claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [[ "$(jqf "$MOORING_STATUS_DIR/claude-code.json" .message)" == *"invalid version"* ]]
}

@test "modules without a fetch section and an empty module list pass" {
  enable github skills
  run "$fetch"
  [ "$status" -eq 0 ]
  [ ! -e "$MOORING_STATUS_DIR/github.json" ]
  enable
  run "$fetch"
  [ "$status" -eq 0 ]
  [ "$(call_count curl)" -eq 0 ]
}

@test "an unknown module fails and is recorded" {
  enable nosuchmodule
  run "$fetch"
  [ "$status" -eq 1 ]
  [ "$(status_of nosuchmodule)" = failed ]
  [[ "$(jqf "$MOORING_STATUS_DIR/nosuchmodule.json" .message)" == *"unknown module"* ]]
}

@test "one failing module does not stop the other" {
  rex_fixture
  enable rex claude-code
  run "$fetch"
  [ "$status" -eq 1 ]
  [ "$(status_of rex)" = ok ]
  [ "$(status_of claude-code)" = failed ]
  [ -L "$fetchroot/rex/current" ]
  [[ "$output" == *"the pod stays in Init"* ]]
}

@test "commands planted in ~/.local/bin are not run" {
  rex_fixture
  enable rex
  mkdir -p "$HOME/.local/bin"
  for c in bash curl sha256sum tar gpg jq yq mktemp; do
    printf '#!/bin/sh\necho %s >>"%s"\nexit 1\n' "$c" "$BATS_TEST_TMPDIR/planted" >"$HOME/.local/bin/$c"
    chmod +x "$HOME/.local/bin/$c"
  done
  PATH="$HOME/.local/bin:$PATH" run "$fetch"
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/planted" ]
  [ "$(status_of rex)" = ok ]
}

@test "bad arguments fail" {
  run "$fetch" --bogus
  [ "$status" -eq 1 ]
  run "$fetch" --module
  [ "$status" -eq 1 ]
}

@test "state version: an unsupported volume is left alone and sshd can start" {
  rex_fixture
  enable rex
  mkdir -p "$HOME/.mooring" "$fetchroot/rex/old"
  for v in 7 garbage dir; do
    rm -rf "$HOME/.mooring/state-version"
    if [ "$v" = dir ]; then mkdir "$HOME/.mooring/state-version"; else echo "$v" >"$HOME/.mooring/state-version"; fi
    run "$fetch"
    [ "$status" -eq 0 ]
    [ "$(call_count curl)" -eq 0 ]
    [ ! -e "$fetchroot/rex/current" ]
    [ -d "$fetchroot/rex/old" ]
    [ ! -e "$MOORING_STATUS_DIR/rex.json" ]
    [ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .phase)" = fetch ]
    [ "$(status_of mooring)" = failed ]
    [[ "$(jqf "$MOORING_STATUS_DIR/mooring.json" .message)" == *"nothing fetched"* ]]
  done
  [ "$(cat "$HOME/.mooring/state-version" 2>/dev/null || echo dir)" = dir ]
}

@test "state version: an older or missing version is fetched and not written" {
  rex_fixture
  enable rex
  run "$fetch"
  [ "$status" -eq 0 ]
  [ ! -e "$HOME/.mooring/state-version" ]
  mkdir -p "$HOME/.mooring"
  echo 1 >"$HOME/.mooring/state-version"
  MOORING_STATE_VERSION=2 run "$fetch"
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.mooring/state-version")" = 1 ]
  [ -L "$fetchroot/rex/current" ]
  [ ! -e "$MOORING_STATUS_DIR/mooring.json" ]
}
