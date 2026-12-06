#!/usr/bin/env bats
# tools/install.sh against fixture tools/*.yaml in $BATS_TEST_TMPDIR/tools,
# with the curl stub (rules in $STUB_CURL_MAP) and the gpg stub, installing
# into DESTDIR=$BATS_TEST_TMPDIR/root.
#
# sha256-file:
#   matching checksum (bare or `sum  name`)       exit 0, mode 0755 file at $DESTDIR/usr/local/bin/<name>
#   mismatch                                      exit 1 "sha256 mismatch", nothing installed
# checksums-txt:
#   listed and matching (verify.file or basename) exit 0
#   not listed                                    exit 1 "is not listed"
#   mismatch                                      exit 1
# gpg:
#   VALIDSIG with the pinned fingerprint at the end of the line   exit 0
#   gpg --verify fails                            exit 1 "invalid or not from"
#   VALIDSIG of another fingerprint               exit 1
# Other:
#   extract from a .tar.gz                        the named file is installed; one that is not in the archive: exit 1
#   `install:` path                               used instead of /usr/local/bin/<name>
#   {version} and {arch} in URLs                  expanded; TARGETARCH=arm64 picks the arm entry
#   arch without an entry, no version, unknown verify.method   exit 1
#   download fails                                exit 1
#   names as arguments                            only those; a name without yaml: exit 1
#   default                                       every yaml in TOOLS_DIR; an empty directory: exit 1

load helpers

setup() {
  setup_env
  inst="$REPO_ROOT/tools/install.sh"
  export TOOLS_DIR="$BATS_TEST_TMPDIR/tools" DESTDIR="$BATS_TEST_TMPDIR/root"
  export TARGETARCH=amd64
  dl="$BATS_TEST_TMPDIR/dl"
  mkdir -p "$TOOLS_DIR" "$dl"
  export STUB_CURL_MAP="$BATS_TEST_TMPDIR/curl.map"
  : >"$STUB_CURL_MAP"
  printf '#!/bin/sh\necho tool\n' >"$dl/tool"
  sum="$(sha256sum "$dl/tool" | awk '{print $1}')"
  zero="$(printf '0%.0s' {1..64})"
}

# yaml <name> <method-block>: tools/<name>.yaml with the usual pin.
yaml() {
  cat >"$TOOLS_DIR/$1.yaml" <<YAML
version: 1.2.3
url: https://dl.example.com/{version}/{arch}/$1
arch: {amd64: x86_64, arm64: aarch64}
$2
YAML
}

# serve <url substring> <file>
serve() {
  echo "$1|$2" >>"$STUB_CURL_MAP"
}

@test "sha256-file: a matching checksum installs the file with mode 0755" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://dl.example.com/{version}/{arch}/foo.sha256'
  echo "$sum" >"$dl/foo.sha256"
  serve foo.sha256 "$dl/foo.sha256"
  serve /1.2.3/x86_64/foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/foo" ]
  [ "$(stat -c %a "$DESTDIR/usr/local/bin/foo")" = 755 ]
  cmp "$DESTDIR/usr/local/bin/foo" "$dl/tool"
  logged_re '^curl -fsSL -o .*/foo https://dl.example.com/1.2.3/x86_64/foo$'
}

@test "sha512-file: a matching checksum installs the file" {
  yaml foo $'verify:\n  method: sha512-file\n  url: https://dl.example.com/foo.sha512'
  echo "$(sha512sum "$dl/tool" | awk '{ print $1 }')  foo" >"$dl/foo.sha512"
  serve foo.sha512 "$dl/foo.sha512"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 0 ]
  cmp "$DESTDIR/usr/local/bin/foo" "$dl/tool"
}

@test "sha512-file: a sha256 hash in the checksum file fails" {
  yaml foo $'verify:\n  method: sha512-file\n  url: https://dl.example.com/foo.sha512'
  echo "$sum" >"$dl/foo.sha512"
  serve foo.sha512 "$dl/foo.sha512"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -ne 0 ]
  [[ "$output" == *"sha512 mismatch for foo"* ]]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "sha256-file: a checksum file in sha256sum format works" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://dl.example.com/foo.sha256'
  echo "$sum  foo" >"$dl/foo.sha256"
  serve foo.sha256 "$dl/foo.sha256"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 0 ]
}

@test "sha256-file: a mismatch installs nothing" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://dl.example.com/foo.sha256'
  echo "$zero" >"$dl/foo.sha256"
  serve foo.sha256 "$dl/foo.sha256"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 mismatch for foo"* ]]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "checksums-txt: the listed checksum of the file name is used" {
  yaml foo $'verify:\n  method: checksums-txt\n  url: https://dl.example.com/sums\n  file: foo-{version}'
  printf '%s  other\n%s *foo-1.2.3\n' "$zero" "$sum" >"$dl/sums"
  serve /sums "$dl/sums"
  serve /1.2.3/x86_64/foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/foo" ]
}

@test "checksums-txt: a name that is not listed fails" {
  yaml foo $'verify:\n  method: checksums-txt\n  url: https://dl.example.com/sums'
  printf '%s  other\n' "$sum" >"$dl/sums"
  serve /sums "$dl/sums"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"foo is not listed"* ]]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "checksums-txt: a mismatch fails" {
  yaml foo $'verify:\n  method: checksums-txt\n  url: https://dl.example.com/sums'
  printf '%s  foo\n' "$zero" >"$dl/sums"
  serve /sums "$dl/sums"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sha256 mismatch"* ]]
}

gpg_tool() {
  yaml foo $'verify:\n  method: gpg\n  url: https://dl.example.com/foo.sig\n  key: https://keys.example.com/key.asc\n  fingerprint: AAAA1111BBBB2222CCCC3333DDDD4444EEEE5555'
  echo key >"$dl/key.asc"
  echo sig >"$dl/foo.sig"
  serve key.asc "$dl/key.asc"
  serve foo.sig "$dl/foo.sig"
  serve /foo "$dl/tool"
}

@test "gpg: a signature of the pinned primary key installs the file" {
  gpg_tool
  export STUB_GPG_STATUS="[GNUPG:] GOODSIG X y
[GNUPG:] VALIDSIG SUBKEY 2026-01-01 1 0 4 0 1 8 00 AAAA1111BBBB2222CCCC3333DDDD4444EEEE5555"
  run "$inst"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/foo" ]
  logged_re '^gpg --batch -q --import$'
  logged_re '^gpg --batch --status-fd 1 --verify '
}

@test "gpg: a signature that does not verify fails" {
  gpg_tool
  export STUB_GPG_EXIT=1
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid or not from AAAA1111BBBB2222CCCC3333DDDD4444EEEE5555"* ]]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "gpg: a valid signature of another key fails" {
  gpg_tool
  export STUB_GPG_STATUS="[GNUPG:] VALIDSIG BBBB 2026-01-01 1 0 4 0 1 8 00 FFFF1111BBBB2222CCCC3333DDDD4444EEEE5555"
  run "$inst"
  [ "$status" -eq 1 ]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "extract: the named file of a tar.gz is installed" {
  mkdir -p "$dl/pkg/linux-x86_64"
  cp "$dl/tool" "$dl/pkg/linux-x86_64/bar"
  tar -czf "$dl/foo.tar.gz" -C "$dl/pkg" linux-x86_64/bar
  tsum="$(sha256sum "$dl/foo.tar.gz" | awk '{print $1}')"
  cat >"$TOOLS_DIR/foo.yaml" <<YAML
version: 1.2.3
url: https://dl.example.com/foo.tar.gz
arch: {amd64: x86_64}
extract: linux-{arch}/bar
verify:
  method: sha256-file
  url: https://dl.example.com/foo.tar.gz.sha256
YAML
  echo "$tsum" >"$dl/foo.sha"
  serve foo.tar.gz.sha256 "$dl/foo.sha"
  serve /foo.tar.gz "$dl/foo.tar.gz"
  run "$inst"
  [ "$status" -eq 0 ]
  cmp "$DESTDIR/usr/local/bin/foo" "$dl/tool"
  sed -i 's|linux-{arch}/bar|linux-{arch}/missing|' "$TOOLS_DIR/foo.yaml"
  rm -rf "$DESTDIR"
  run "$inst"
  [ "$status" -ne 0 ]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "install: sets the target path" {
  yaml foo $'install: /opt/tools/foo-bin\nverify:\n  method: sha256-file\n  url: https://dl.example.com/foo.sha256'
  echo "$sum" >"$dl/foo.sha256"
  serve foo.sha256 "$dl/foo.sha256"
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/opt/tools/foo-bin" ]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "TARGETARCH picks the architecture of the URL" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://dl.example.com/foo.sha256'
  echo "$sum" >"$dl/foo.sha256"
  serve foo.sha256 "$dl/foo.sha256"
  serve /1.2.3/aarch64/foo "$dl/tool"
  TARGETARCH=arm64 run "$inst"
  [ "$status" -eq 0 ]
  logged_re 'https://dl.example.com/1.2.3/aarch64/foo$'
}

@test "bad pins fail: unknown architecture, no version, unknown method" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://x/y'
  TARGETARCH=s390x run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no arch entry for s390x"* ]]
  sed -i '/^version:/d' "$TOOLS_DIR/foo.yaml"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no version"* ]]
  yaml foo $'verify:\n  method: magic\n  url: https://x/y'
  serve /foo "$dl/tool"
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown verify method 'magic'"* ]]
}

@test "a failed download fails" {
  yaml foo $'verify:\n  method: sha256-file\n  url: https://x/y'
  run "$inst"
  [ "$status" -ne 0 ]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
}

@test "names select tools, a name without yaml fails, the default is every tool" {
  for n in foo bar; do
    yaml "$n" $'verify:\n  method: sha256-file\n  url: https://dl.example.com/sum'
  done
  echo "$sum" >"$dl/sum"
  serve /sum "$dl/sum"
  serve /foo "$dl/tool"
  serve /bar "$dl/tool"
  run "$inst" bar
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/bar" ]
  [ ! -e "$DESTDIR/usr/local/bin/foo" ]
  run "$inst" nosuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"no $TOOLS_DIR/nosuch.yaml"* ]]
  run "$inst"
  [ "$status" -eq 0 ]
  [ -x "$DESTDIR/usr/local/bin/foo" ]
}

@test "an empty tools directory fails" {
  run "$inst"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no tools in"* ]]
}
