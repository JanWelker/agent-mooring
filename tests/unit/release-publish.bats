#!/usr/bin/env bats
# scripts/release/publish.sh against a fake registry: docker, cosign, helm
# and gh are fakes in $BATS_TEST_TMPDIR/bin that keep tags, signatures,
# attestations, charts and releases as files under $REG (helm package runs
# the real helm), and git-tag pushes with the real git to a local bare
# repository. $REG/fail-<tool> makes every lookup of that tool fail with a
# network error.
#
#   artifact     missing                    matching            mismatched                unavailable
#   signature    signed, then verified      skipped             -                         exit 1, not signed
#   attestation  attested, then verified    skipped             -                         exit 1, not attested
#   image tag    tagged, then verified      skipped             exit 1, not retagged      exit 1, not tagged
#   chart        pushed, pulled, compared   reused (timestamps  exit 1 (pin, version or   exit 1, not pushed
#                                           differ), no push    file contents), no push
#   git tag      pushed, target checked     skipped             exit 1 (other commit)     exit 1, not pushed
#   GitHub rel.  created                    skipped             -                         exit 1, not created
#   usage        no or unknown subcommand, wrong argument count: exit 2

bats_require_minimum_version 1.5.0
load helpers

D1="sha256:$(printf '1%.0s' {1..64})"
D2="sha256:$(printf '2%.0s' {1..64})"

setup() {
  setup_env
  use_real git
  pub="$REPO_ROOT/scripts/release/publish.sh"
  export REG="$BATS_TEST_TMPDIR/reg"
  mkdir -p "$REG"/{tags,sig,charts,releases} "$BATS_TEST_TMPDIR/bin"
  fakes "$BATS_TEST_TMPDIR/bin"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export CHART_REGISTRY=oci://registry.example/charts
  export CERT_IDENTITY_REGEXP='^https://example/wf@main$' CERT_OIDC_ISSUER=https://issuer.example
  export TMPDIR="$BATS_TEST_TMPDIR"
}

# fakes <dir>: writes the fake docker, cosign, helm and gh.
fakes() {
  local f
  cat >"$1/fake" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
name="${0##*/}"
echo "$name $*" >>"$STUB_LOG"
key() { printf '%s' "${1//[^A-Za-z0-9.]/_}"; }
last="${!#}"
if [ -e "$REG/fail-$name" ]; then
  case "$name $*" in
    *inspect* | cosign\ verify* | *pull* | *view*)
      echo "Error: Get https://registry.example/v2/: dial tcp: i/o timeout" >&2
      exit 1
      ;;
  esac
fi
case "$name $1 ${2:-} ${3:-}" in
  "docker buildx imagetools inspect")
    f="$REG/tags/$(key "$4")"
    if [ -f "$f" ]; then
      printf '{"mediaType":"x","digest":"%s"}\n' "$(cat "$f")"
      exit 0
    fi
    echo "ERROR: $4: not found" >&2
    exit 1
    ;;
  "docker buildx imagetools create")
    # create -t <image:tag> <image@digest>
    echo "${6#*@}" >"$REG/tags/$(key "$5")"
    ;;
  cosign\ verify\ * | cosign\ verify-attestation*)
    type=""
    [ "$1" = verify ] || type=".$3"
    [ -e "$REG/sig/$(key "$last")$type" ] && exit 0
    if [ -n "$type" ]; then
      echo "Error: no matching attestations: " >&2
    else
      echo "Error: no signatures found" >&2
    fi
    exit 1
    ;;
  cosign\ sign*)
    : >"$REG/sig/$(key "$last")"
    ;;
  cosign\ attest*)
    : >"$REG/sig/$(key "$last").$4"
    ;;
  helm\ package*)
    PATH="$STUB_REAL_PATH" exec helm "$@"
    ;;
  helm\ pull*)
    # pull <ref> --version <v> -d <dir>
    v="$4" dir="$6"
    if [ ! -f "$REG/charts/$v.tgz" ]; then
      echo "Error: failed to perform \"FetchReference\" on source: ${2#oci://}:$v: not found" >&2
      exit 1
    fi
    cp "$REG/charts/$v.tgz" "$dir/agent-mooring-$v.tgz" || exit 1
    echo "Pulled: ${2#oci://}:$v"
    echo "Digest: sha256:$(sha256sum "$REG/charts/$v.tgz" | cut -d ' ' -f 1)"
    ;;
  helm\ push*)
    v="${2##*-}" && v="${v%.tgz}"
    [ -e "$REG/push-noop" ] || cp "$2" "$REG/charts/$v.tgz"
    echo "Pushed: ${3#oci://}/agent-mooring:$v"
    echo "Digest: sha256:$(sha256sum "$2" | cut -d ' ' -f 1)"
    ;;
  "gh release view "*)
    [ -e "$REG/releases/$3" ] && exit 0
    echo "release not found" >&2
    exit 1
    ;;
  "gh release create "*)
    : >"$REG/releases/$3"
    ;;
  *)
    echo "fake $name: unexpected: $*" >&2
    exit 99
    ;;
esac
EOF
  chmod +x "$1/fake"
  for f in docker cosign helm gh; do
    ln -s fake "$1/$f"
  done
}

# tag <image:tag> <digest>: an existing image tag.
tag() {
  echo "$2" >"$REG/tags/${1//[^A-Za-z0-9.]/_}"
}

# fixture_chart <dir>: a minimal chart named agent-mooring.
fixture_chart() {
  mkdir -p "$1/templates"
  printf 'apiVersion: v2\nname: agent-mooring\nversion: 0.0.0\nappVersion: "0.0.0"\n' >"$1/Chart.yaml"
  printf 'image:\n  digest: ""\ntls:\n  image:\n    digest: ""\n' >"$1/values.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: x\n' >"$1/templates/cm.yaml"
}

# repack <tgz>: the same files with other timestamps (and so other bytes).
repack() {
  local d="$BATS_TEST_TMPDIR/repack"
  rm -rf "$d" && mkdir -p "$d"
  tar -xzf "$1" -C "$d"
  find "$d" -exec touch -t 200001010000 {} +
  tar -czf "$1" -C "$d" agent-mooring
}

@test "sign: missing is signed and verified, present is skipped" {
  run "$pub" sign "img@$D1"
  [ "$status" -eq 0 ]
  logged "cosign sign --yes img@$D1"
  [ "$(grep -c "^cosign verify " "$STUB_LOG")" -eq 2 ]
  : >"$STUB_LOG"
  run "$pub" sign "img@$D1"
  [ "$status" -eq 0 ]
  [[ "$output" == "skip: img@$D1 is signed" ]]
  not_logged_re '^cosign sign'
}

@test "sign: a failed lookup stops without signing" {
  : >"$REG/fail-cosign"
  run --separate-stderr "$pub" sign "img@$D1"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"i/o timeout"* ]]
  [[ "$stderr" == *"cannot tell whether a signature of img@$D1 exists"* ]]
  not_logged_re '^cosign sign'
}

@test "attest: missing is attested, present is skipped, a failed lookup stops" {
  echo '{"spdxVersion":"SPDX-2.3"}' >"$BATS_TEST_TMPDIR/sbom.json"
  run "$pub" attest "img@$D1" spdxjson "$BATS_TEST_TMPDIR/sbom.json"
  [ "$status" -eq 0 ]
  logged "cosign attest --yes --type spdxjson --predicate $BATS_TEST_TMPDIR/sbom.json img@$D1"
  : >"$STUB_LOG"
  run "$pub" attest "img@$D1" spdxjson "$BATS_TEST_TMPDIR/sbom.json"
  [[ "$output" == "skip: img@$D1 has a spdxjson attestation" ]]
  not_logged_re '^cosign attest'
  : >"$REG/fail-cosign"
  run "$pub" attest "img@$D1" vuln "$BATS_TEST_TMPDIR/sbom.json" "$BATS_TEST_TMPDIR/sbom.json"
  [ "$status" -eq 1 ]
  not_logged_re '^cosign attest'
}

@test "tag-image: missing is tagged and the tag checked" {
  run "$pub" tag-image img 1.2.3 "$D1"
  [ "$status" -eq 0 ]
  logged "docker buildx imagetools create -t img:1.2.3 img@$D1"
  [[ "$output" == *"tagged: img:1.2.3 = $D1"* ]]
}

@test "tag-image: a matching tag is kept, another digest is not retagged" {
  tag img:1.2.3 "$D1"
  run "$pub" tag-image img 1.2.3 "$D1"
  [ "$status" -eq 0 ]
  [[ "$output" == "skip: img:1.2.3 is $D1" ]]
  run --separate-stderr "$pub" tag-image img 1.2.3 "$D2"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"img:1.2.3 exists as $D1, not $D2"* ]]
  not_logged_re 'imagetools create'
}

@test "tag-image: a failed lookup stops without tagging" {
  : >"$REG/fail-docker"
  run --separate-stderr "$pub" tag-image img 1.2.3 "$D1"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot tell whether img:1.2.3 exists"* ]]
  not_logged_re 'imagetools create'
}

@test "chart: missing is packaged with the pins, pushed, pulled back and compared" {
  fixture_chart "$BATS_TEST_TMPDIR/src"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 0 ]
  [ "$output" = "sha256:$(sha256sum "$REG/charts/1.2.3.tgz" | cut -d ' ' -f 1)" ]
  logged_re '^helm push .*/agent-mooring-1\.2\.3\.tgz oci://registry\.example/charts$'
  [ "$(grep -c '^helm pull' "$STUB_LOG")" -eq 2 ]
  tar -xzf "$REG/charts/1.2.3.tgz" -C "$BATS_TEST_TMPDIR" agent-mooring/values.yaml agent-mooring/Chart.yaml
  [ "$(yq .image.digest "$BATS_TEST_TMPDIR/agent-mooring/values.yaml")" = "$D1" ]
  [ "$(yq .tls.image.digest "$BATS_TEST_TMPDIR/agent-mooring/values.yaml")" = "$D2" ]
  [ "$(yq .version "$BATS_TEST_TMPDIR/agent-mooring/Chart.yaml")" = 1.2.3 ]
  [ "$(yq .appVersion "$BATS_TEST_TMPDIR/agent-mooring/Chart.yaml")" = 1.2.3 ]
  # The source chart is not modified.
  [ "$(yq .image.digest "$BATS_TEST_TMPDIR/src/values.yaml")" = "" ]
}

@test "chart: an existing chart with the same contents is reused despite other timestamps" {
  fixture_chart "$BATS_TEST_TMPDIR/src"
  run "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 0 ]
  local before="$output"
  repack "$REG/charts/1.2.3.tgz"
  want="sha256:$(sha256sum "$REG/charts/1.2.3.tgz" | cut -d ' ' -f 1)"
  [ "$want" != "$before" ]
  : >"$STUB_LOG"
  # The retry's work directory and helm's download directory are gone.
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work2"
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [[ "$stderr" == *"exists as $want and matches"* ]]
  not_logged_re '^helm push'
}

@test "chart: an existing chart with other pins, version or files is not reused" {
  fixture_chart "$BATS_TEST_TMPDIR/src"
  run "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D1" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 0 ]
  : >"$STUB_LOG"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"image pins are not $D1 and $D2"* ]]
  [[ "$stderr" == *"exists with other contents"* ]]
  not_logged_re '^helm push'

  # Same pins, one template more in this run's chart.
  printf 'kind: Secret\n' >"$BATS_TEST_TMPDIR/src/templates/extra.yaml"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D1" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"contents differ"* ]]
  [[ "$stderr" == *"extra.yaml"* ]]
  not_logged_re '^helm push'

  # A package under the version whose Chart.yaml names another one.
  rm "$BATS_TEST_TMPDIR/src/templates/extra.yaml"
  cp "$REG/charts/1.2.3.tgz" "$REG/charts/1.2.4.tgz"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.4 "$D1" "$D1" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"version or appVersion is not 1.2.4"* ]]
  not_logged_re '^helm push'
}

@test "chart: a failed lookup stops without pushing" {
  fixture_chart "$BATS_TEST_TMPDIR/src"
  : >"$REG/fail-helm"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"i/o timeout"* ]]
  [[ "$stderr" == *"cannot tell whether oci://registry.example/charts/agent-mooring 1.2.3 exists"* ]]
  not_logged_re '^helm push'
}

@test "chart: a push that does not land fails the check after it" {
  fixture_chart "$BATS_TEST_TMPDIR/src"
  : >"$REG/push-noop"
  run --separate-stderr "$pub" chart "$BATS_TEST_TMPDIR/src" 1.2.3 "$D1" "$D2" "$BATS_TEST_TMPDIR/work"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"missing after the push"* ]]
}

@test "git-tag: missing is pushed, the same commit is skipped, another commit or a failed lookup stops" {
  local origin="$BATS_TEST_TMPDIR/origin.git" repo="$BATS_TEST_TMPDIR/repo" first
  new_repo "$repo"
  rgit init -q --bare "$origin"
  cd "$repo"
  rgit remote add origin "$origin"
  first="$(rgit rev-parse HEAD)"
  run "$pub" git-tag 1.2.3 "$first"
  [ "$status" -eq 0 ]
  [ "$(rgit -C "$origin" rev-parse 'refs/tags/1.2.3^{commit}')" = "$first" ]

  run "$pub" git-tag 1.2.3 "$first"
  [ "$status" -eq 0 ]
  [[ "$output" == "skip: tag 1.2.3 is $first" ]]

  echo two >file
  rgit commit -qam "fix: two"
  run --separate-stderr "$pub" git-tag 1.2.3 HEAD
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"tag 1.2.3 points at $first, not $(rgit rev-parse HEAD)"* ]]

  # An annotated tag is compared by its commit.
  rgit tag -a -m x 1.2.4 "$first"
  rgit push -q origin refs/tags/1.2.4
  run "$pub" git-tag 1.2.4 "$first"
  [ "$status" -eq 0 ]
  [[ "$output" == "skip: tag 1.2.4 is $first" ]]

  GIT_REMOTE="$BATS_TEST_TMPDIR/missing.git" run --separate-stderr "$pub" git-tag 1.2.5 HEAD
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cannot tell whether tag 1.2.5"* ]]
  [ -z "$(rgit tag --list 1.2.5)" ]
}

@test "gh-release: missing is created, present is skipped, a failed lookup stops" {
  echo notes >"$BATS_TEST_TMPDIR/notes.md"
  run "$pub" gh-release 1.2.3 "$BATS_TEST_TMPDIR/notes.md"
  [ "$status" -eq 0 ]
  logged "gh release create 1.2.3 --title 1.2.3 --notes-file $BATS_TEST_TMPDIR/notes.md --verify-tag"
  : >"$STUB_LOG"
  run "$pub" gh-release 1.2.3 "$BATS_TEST_TMPDIR/notes.md"
  [[ "$output" == "skip: release 1.2.3 exists" ]]
  not_logged_re '^gh release create'
  : >"$REG/fail-gh"
  run "$pub" gh-release 1.2.4 "$BATS_TEST_TMPDIR/notes.md"
  [ "$status" -eq 1 ]
  not_logged_re '^gh release create'
}

@test "usage errors exit 2" {
  run "$pub"
  [ "$status" -eq 2 ]
  run "$pub" bogus
  [ "$status" -eq 2 ]
  run "$pub" sign
  [ "$status" -eq 2 ]
  run "$pub" tag-image img 1.2.3
  [ "$status" -eq 2 ]
  [[ "$output" == *"publish.sh tag-image <image> <version> <digest>"* ]]
}
