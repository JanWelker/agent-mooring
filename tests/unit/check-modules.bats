#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# scripts/check-modules.sh against a fixture tree (ROOT=$BATS_TEST_TMPDIR/root)
# that starts valid and is broken one way per test.
#
#   valid tree                                   exit 0, "modules ok"
#   no modules; no chart/agent-mooring/modules/; helm not on PATH    exit 1
#   manifest: name differs from the directory; kind not allowed; multi-line description; plugin without a harness;
#     requires unknown, itself, not a list; unknown key; `version:` without the
#     `# renovate:` line; fetch.method bad; fetch.bin empty; chartVersion with version; fetch without version or chartVersion;
#     sha256 without install.sh; fetch.timeout / background.timeout not an integer; background without background.sh;
#     harness without session.sh                exit 1, finding named
#   files: script not executable; wrong shebang; test.sh or README.md missing; network command (curl, git clone, gh repo clone,
#     npm, apk, wget) in configure.sh           exit 1; a comment that mentions curl passes
#   chart (chart/agent-mooring/modules/*.yaml, values.yaml, values.schema.json): valid passes; fragment missing; fragment without
#     module; kind, requires, fetch, background differing; values.yaml key missing; schema entry missing; a fragment whose
#     template fails, with helm's error                                                                      exit 1
#   --docs                                       rewrites the tables between the markers of tools/README.md and docs/modules.md
#   --docs without markers, or without tools/README.md     exit 1
#   unknown argument                             exit 2

load helpers

setup() {
  setup_env
  export ROOT="$BATS_TEST_TMPDIR/root"
  chk="$REPO_ROOT/scripts/check-modules.sh"
  mkdir -p "$ROOT/modules"
  mkmod base integration
  mkmod plug plugin
  printf 'requires: [harness]\n' >>"$ROOT/modules/plug/module.yaml"
}

# mkmod <name> <kind>: a valid module with a configure.sh.
mkmod() {
  local d="$ROOT/modules/$1"
  mkdir -p "$d"
  printf 'name: %s\ndescription: A test module\nkind: %s\n' "$1" "$2" >"$d/module.yaml"
  printf '#!/bin/bash\n# no network here\ntrue\n' >"$d/configure.sh"
  printf '#!/bin/bash\ntrue\n' >"$d/test.sh"
  echo "# $1" >"$d/README.md"
  chmod +x "$d"/*.sh
}

# mkchart: a valid chart, rendered by helm, that matches the modules in the
# tree as they are now.
mkchart() {
  local c="$ROOT/chart/agent-mooring" n kind req
  rm -rf "$c"
  mkdir -p "$c/modules" "$c/templates"
  printf 'apiVersion: v2\nname: agent-mooring\nversion: 0.0.0\n' >"$c/Chart.yaml"
  printf '{{- define "mooring.test" -}}x{{- end -}}\n' >"$c/templates/_helpers.tpl"
  printf 'modules:\n' >"$c/values.yaml"
  printf '{"properties": {"modules": {"properties": {}}}}' >"$c/values.schema.json"
  for n in $(cd "$ROOT/modules" && echo *); do
    [ -f "$ROOT/modules/$n/module.yaml" ] || continue
    kind="$(yq -r '.kind // ""' "$ROOT/modules/$n/module.yaml")"
    req="$(yq -o=json -I=0 '.requires // []' "$ROOT/modules/$n/module.yaml" 2>/dev/null || echo '[]')"
    printf 'kind: %s\nrequires: %s\n' "$kind" "$req" >"$c/modules/$n.yaml"
    if [ -n "$(yq -r '.fetch // ""' "$ROOT/modules/$n/module.yaml")" ]; then
      echo 'fetch: true' >>"$c/modules/$n.yaml"
    fi
    if [ -f "$ROOT/modules/$n/background.sh" ]; then
      echo 'background: true' >>"$c/modules/$n.yaml"
    fi
    printf '  %s: {}\n' "$n" >>"$c/values.yaml"
    jq --arg n "$n" '.properties.modules.properties[$n] = {}' "$c/values.schema.json" >"$c/s.tmp"
    mv "$c/s.tmp" "$c/values.schema.json"
  done
}

# check: runs the check with a chart that matches the modules, so a test of
# a module sees only the module's own findings.
check() {
  mkchart
  run "$chk"
}

# finding <pattern>: exit 1 and the pattern in the output.
finding() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"$1"* ]]
}

@test "a valid tree passes" {
  check
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 modules ok"* ]]
}

@test "no modules at all fails" {
  rm -rf "$ROOT/modules"/*
  check
  finding "no modules in"
}

@test "no chart/agent-mooring/modules/ fails" {
  run "$chk"
  finding "chart/agent-mooring/modules/ does not exist"
}

@test "helm is required" {
  [ ! -e /usr/bin/helm ] && [ ! -e /bin/helm ] || skip "helm is in /usr/bin or /bin"
  mkchart
  mkdir -p "$BATS_TEST_TMPDIR/nohelm"
  ln -s "$(command -v yq)" "$(command -v jq)" "$BATS_TEST_TMPDIR/nohelm/"
  PATH="$BATS_TEST_TMPDIR/nohelm:/usr/bin:/bin" run "$chk"
  finding "helm is not on PATH"
}

@test "manifest: the name must be the directory name" {
  sed -i 's/^name: base/name: other/' "$ROOT/modules/base/module.yaml"
  check
  finding "base: name is 'other'"
}

@test "manifest: the kind must be one of the four" {
  sed -i 's/^kind: integration/kind: gadget/' "$ROOT/modules/base/module.yaml"
  check
  finding "kind 'gadget'"
}

@test "manifest: the description is one line" {
  printf 'name: base\ndescription: |\n  two\n  lines\nkind: integration\n' >"$ROOT/modules/base/module.yaml"
  check
  finding "description must be one non-empty line"
}

@test "manifest: a plugin needs a harness dependency, generic or named" {
  sed -i '/^requires:/d' "$ROOT/modules/plug/module.yaml"
  check
  finding "a plugin must require harness"
  printf 'requires: [base]\n' >>"$ROOT/modules/plug/module.yaml"
  check
  finding "a plugin must require harness"
  mkmod base harness
  cp "$ROOT/modules/base/test.sh" "$ROOT/modules/base/session.sh"
  check
  [ "$status" -eq 0 ]
}

@test "manifest: requires must name other existing modules in a list" {
  printf 'requires: [ghost]\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "requires an unknown module 'ghost'"
  sed -i '/^requires:/d' "$ROOT/modules/base/module.yaml"
  printf 'requires: [base]\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "base: requires itself"
  sed -i '/^requires:/d' "$ROOT/modules/base/module.yaml"
  printf 'requires: plug\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "requires must be a list"
}

@test "manifest: an unknown key is refused" {
  printf 'colour: red\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "unknown key 'colour'"
}

@test "manifest: version needs the renovate comment above it" {
  printf 'version: 1.0.0\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "is not '# renovate: datasource=... depName=...'"
  sed -i '/^version:/d' "$ROOT/modules/base/module.yaml"
  printf '# renovate: datasource=github-releases depName=a/b\nversion: 1.0.0\n' >>"$ROOT/modules/base/module.yaml"
  check
  [ "$status" -eq 0 ]
}

@test "manifest: fetch.method, fetch.bin and timeouts" {
  printf 'fetch:\n  method: ftp\n  bin: [x]\n  version: 1\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "fetch.method must be sha256 or gpg-manifest"
  sed -i '/^fetch:/,$d' "$ROOT/modules/base/module.yaml"
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: gpg-manifest\n  bin: []\n  timeout: soon\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "fetch.bin must be a non-empty list"
  [[ "$output" == *"fetch.timeout must be a positive integer"* ]]
}

@test "manifest: chartVersion and version exclude each other, fetch needs one" {
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: gpg-manifest\n  chartVersion: true\n  bin: [x]\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "the chart sets the version; remove version:"
  sed -i '/^version:/d;/renovate/d;/chartVersion/d' "$ROOT/modules/base/module.yaml"
  check
  finding "fetch without chartVersion needs a version: pin"
}

@test "manifest: fetch.method sha256 needs install.sh" {
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: sha256\n  bin: [x]\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "needs install.sh to write fetch.env"
  printf '#!/bin/bash\ntrue\n' >"$ROOT/modules/base/install.sh"
  chmod +x "$ROOT/modules/base/install.sh"
  check
  [ "$status" -eq 0 ]
}

@test "manifest: background needs background.sh and an integer timeout" {
  printf 'background:\n  timeout: 60\n' >>"$ROOT/modules/base/module.yaml"
  check
  finding "background is set but there is no background.sh"
  printf '#!/bin/bash\ntrue\n' >"$ROOT/modules/base/background.sh"
  chmod +x "$ROOT/modules/base/background.sh"
  check
  [ "$status" -eq 0 ]
  sed -i 's/timeout: 60/timeout: -1/' "$ROOT/modules/base/module.yaml"
  check
  finding "background.timeout must be a positive integer"
}

@test "manifest: a harness needs session.sh" {
  mkmod h harness
  check
  finding "h: a harness module needs session.sh"
  printf '#!/bin/bash\ntrue\n' >"$ROOT/modules/h/session.sh"
  chmod +x "$ROOT/modules/h/session.sh"
  check
  [ "$status" -eq 0 ]
}

@test "files: scripts are executable bash scripts" {
  chmod -x "$ROOT/modules/base/configure.sh"
  check
  finding "configure.sh is not executable"
  chmod +x "$ROOT/modules/base/configure.sh"
  printf '#!/usr/bin/env bash\ntrue\n' >"$ROOT/modules/base/configure.sh"
  check
  finding "does not start with #!/bin/bash"
}

@test "files: test.sh and README.md are required" {
  rm "$ROOT/modules/base/test.sh"
  check
  finding "test.sh is missing"
  mkmod base integration
  rm "$ROOT/modules/base/README.md"
  check
  finding "README.md is missing"
}

@test "files: configure.sh must not use the network" {
  local cmd
  for cmd in 'curl -s x' 'git clone x' 'gh repo clone a/b' 'npm install' 'apk add x' 'wget x'; do
    printf '#!/bin/bash\n%s\n' "$cmd" >"$ROOT/modules/base/configure.sh"
    check
    finding "configure.sh runs a network command"
  done
  printf '#!/bin/bash\n# curl is not used here\ncurlish=1\ntrue\n' >"$ROOT/modules/base/configure.sh"
  check
  [ "$status" -eq 0 ]
}

@test "chart: a matching chart passes" {
  mkchart
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "chart: a module without fragment and a fragment without module fail" {
  mkchart
  rm "$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "base: chart/agent-mooring/modules/base.yaml is missing"
  mkchart
  echo 'kind: integration' >"$ROOT/chart/agent-mooring/modules/ghost.yaml"
  run "$chk"
  finding "chart fragment modules/ghost.yaml has no modules/ghost/"
}

@test "chart: kind, requires, fetch and background must equal the module's" {
  mkchart
  sed -i 's/^kind: .*/kind: runtime/' "$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "fragment kind 'runtime' is not 'integration'"
  mkchart
  sed -i 's/^requires: .*/requires: [plug]/' "$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "fragment requires"
  mkchart
  echo 'fetch: true' >>"$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "fragment fetch must be false"
  mkchart
  echo 'background: true' >>"$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "fragment background must be false"
}

@test "chart: a fragment whose template fails is a finding with helm's error" {
  mkchart
  echo '{{ .Values.nope.deeper }}' >>"$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "the chart fragments do not render"
  [[ "$output" == *"nil pointer evaluating"* ]]
  [[ "$output" != *"modules ok"* ]]
}

@test "chart: a fragment that is not a YAML map is a finding" {
  mkchart
  printf 'kind: [unclosed\n' >"$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  finding "base: the chart fragment does not render to YAML"
}

@test "chart: the fragments see the chart's values and helpers" {
  mkchart
  printf 'modules:\n  base: {kind: integration}\n  plug: {}\n' >"$ROOT/chart/agent-mooring/values.yaml"
  printf 'kind: {{ .Module.kind }}{{ include "mooring.test" . | trimSuffix "x" }}\nrequires: []\n' >"$ROOT/chart/agent-mooring/modules/base.yaml"
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "chart: values.yaml and the schema must name the module" {
  mkchart
  sed -i '/^  base:/d' "$ROOT/chart/agent-mooring/values.yaml"
  run "$chk"
  finding "modules.base is missing in values.yaml"
  mkchart
  jq 'del(.properties.modules.properties.base)' "$ROOT/chart/agent-mooring/values.schema.json" >"$BATS_TEST_TMPDIR/s.json"
  mv "$BATS_TEST_TMPDIR/s.json" "$ROOT/chart/agent-mooring/values.schema.json"
  run "$chk"
  finding "modules.base is missing in values.schema.json"
}

@test "--docs rewrites the generated tables between their markers" {
  mkdir -p "$ROOT/tools" "$ROOT/docs"
  printf 'version: 1.2.3\nverify:\n  method: sha256-file\n' >"$ROOT/tools/foo.yaml"
  printf 'intro\n<!-- tools:begin -->\nstale\n<!-- tools:end -->\noutro\n' >"$ROOT/tools/README.md"
  printf 'intro\n<!-- modules:begin -->\nstale\n<!-- modules:end -->\noutro\n' >"$ROOT/docs/modules.md"
  run "$chk" --docs
  [ "$status" -eq 0 ]
  grep -qxF '| `foo` | [`foo.yaml`](foo.yaml) | sha256-file | `/usr/local/bin/foo` |' "$ROOT/tools/README.md"
  grep -qx 'intro' "$ROOT/tools/README.md"
  grep -qx 'outro' "$ROOT/docs/modules.md"
  ! grep -q stale "$ROOT/tools/README.md" "$ROOT/docs/modules.md" || false
  grep -qF '| `base` | integration | - | configure | A test module |' "$ROOT/docs/modules.md"
  grep -qF '| `plug` | plugin | `harness` | configure | A test module |' "$ROOT/docs/modules.md"
  cp "$ROOT/docs/modules.md" "$BATS_TEST_TMPDIR/first"
  run "$chk" --docs
  cmp "$ROOT/docs/modules.md" "$BATS_TEST_TMPDIR/first"
}

@test "--docs without markers fails" {
  mkdir -p "$ROOT/docs" "$ROOT/tools"
  echo 'no markers' >"$ROOT/docs/modules.md"
  printf '<!-- tools:begin -->\n<!-- tools:end -->\n' >"$ROOT/tools/README.md"
  run "$chk" --docs
  finding "markers"
}

@test "--docs without tools/README.md or docs/modules.md fails" {
  mkdir -p "$ROOT/docs"
  printf '<!-- modules:begin -->\n<!-- modules:end -->\n' >"$ROOT/docs/modules.md"
  run "$chk" --docs
  finding "tools/README.md does not exist"
  rm "$ROOT/docs/modules.md"
  mkdir -p "$ROOT/tools"
  printf '<!-- tools:begin -->\n<!-- tools:end -->\n' >"$ROOT/tools/README.md"
  run "$chk" --docs
  finding "docs/modules.md does not exist"
}

@test "an unknown argument exits 2" {
  run "$chk" --bogus
  [ "$status" -eq 2 ]
}
