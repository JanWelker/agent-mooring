#!/usr/bin/env bats
# shellcheck disable=SC2016 # single quotes hold code and expected text for the script under test
# scripts/check-modules.sh against a fixture tree (ROOT=$BATS_TEST_TMPDIR/root)
# that starts valid and is broken one way per test.
#
#   valid tree                                   exit 0, "modules ok"
#   no modules                                   exit 0
#   manifest: name differs from the directory; kind not allowed; multi-line description; plugin without plugin.for, with an
#     unknown plugin.for, plugin key on a non-plugin; requires unknown, itself, not a list; unknown key; `version:` without the
#     `# renovate:` line; fetch.method bad; fetch.bin empty; chartVersion with version; fetch without version or chartVersion;
#     sha256 without install.sh; fetch.timeout / background.timeout not an integer; background without background.sh;
#     harness without session.sh                exit 1, finding named
#   files: script not executable; wrong shebang; test.sh or README.md missing; network command (curl, git clone, gh repo clone,
#     npm, apk, wget) in configure.sh           exit 1; a comment that mentions curl passes
#   chart (chart/agent-mooring/modules/*.yaml, values.yaml, values.schema.json): valid passes; fragment missing; fragment without
#     module; kind, requires, fetch, background differing; values.yaml key missing; schema entry missing    exit 1
#   no chart/agent-mooring/modules/              chart checks skipped
#   --docs                                       rewrites the tables between the markers of tools/README.md and docs/modules.md
#   --docs without markers                       exit 1
#   unknown argument                             exit 2

load helpers

setup() {
  setup_env
  export ROOT="$BATS_TEST_TMPDIR/root"
  chk="$REPO_ROOT/scripts/check-modules.sh"
  mkdir -p "$ROOT/modules"
  mkmod base integration
  mkmod plug plugin
  printf 'plugin:\n  for: base\n' >>"$ROOT/modules/plug/module.yaml"
}

# mkmod <name> <kind>: a valid module with a configure.sh.
mkmod() {
  local d="$ROOT/modules/$1"
  mkdir -p "$d"
  printf 'name: %s\ndescription: A test module\nkind: %s\n' "$1" "$2" >"$d/module.yaml"
  printf '#!/usr/bin/env bash\n# no network here\ntrue\n' >"$d/configure.sh"
  printf '#!/usr/bin/env bash\ntrue\n' >"$d/test.sh"
  echo "# $1" >"$d/README.md"
  chmod +x "$d"/*.sh
}

# mkchart: a valid chart that matches the modules in the tree.
mkchart() {
  local c="$ROOT/chart/agent-mooring" n kind req
  mkdir -p "$c/modules"
  printf 'modules:\n' >"$c/values.yaml"
  printf '{"properties": {"modules": {"properties": {}}}}' >"$c/values.schema.json"
  for n in $(cd "$ROOT/modules" && echo *); do
    kind="$(yq -r .kind "$ROOT/modules/$n/module.yaml")"
    req="$(yq -o=json -I=0 '.requires // []' "$ROOT/modules/$n/module.yaml")"
    printf 'kind: %s\nrequires: %s\n' "$kind" "$req" >"$c/modules/$n.yaml"
    printf '  %s: {}\n' "$n" >>"$c/values.yaml"
    jq --arg n "$n" '.properties.modules.properties[$n] = {}' "$c/values.schema.json" >"$c/s.tmp"
    mv "$c/s.tmp" "$c/values.schema.json"
  done
}

# finding <pattern>: exit 1 and the pattern in the output.
finding() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"$1"* ]]
}

@test "a valid tree passes" {
  run "$chk"
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 modules ok"* ]]
}

@test "no modules at all passes" {
  rm -rf "$ROOT/modules"/*
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "manifest: the name must be the directory name" {
  sed -i 's/^name: base/name: other/' "$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "base: name is 'other'"
}

@test "manifest: the kind must be one of the four" {
  sed -i 's/^kind: integration/kind: gadget/' "$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "kind 'gadget'"
}

@test "manifest: the description is one line" {
  printf 'name: base\ndescription: |\n  two\n  lines\nkind: integration\n' >"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "description must be one non-empty line"
}

@test "manifest: a plugin needs a known plugin.for, other kinds none" {
  sed -i '/^plugin:/,$d' "$ROOT/modules/plug/module.yaml"
  run "$chk"
  finding "a plugin needs plugin.for"
  printf 'plugin:\n  for: ghost\n' >>"$ROOT/modules/plug/module.yaml"
  run "$chk"
  finding "unknown module 'ghost'"
  printf 'plugin:\n  for: base\n' >>"$ROOT/modules/base/module.yaml"
  sed -i '/^plugin:/,$d' "$ROOT/modules/plug/module.yaml"
  printf 'plugin:\n  for: base\n' >>"$ROOT/modules/plug/module.yaml"
  run "$chk"
  finding "base: plugin is set but kind is integration"
}

@test "manifest: requires must name other existing modules in a list" {
  printf 'requires: [ghost]\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "requires an unknown module 'ghost'"
  sed -i '/^requires:/d' "$ROOT/modules/base/module.yaml"
  printf 'requires: [base]\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "base: requires itself"
  sed -i '/^requires:/d' "$ROOT/modules/base/module.yaml"
  printf 'requires: plug\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "requires must be a list"
}

@test "manifest: an unknown key is refused" {
  printf 'colour: red\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "unknown key 'colour'"
}

@test "manifest: version needs the renovate comment above it" {
  printf 'version: 1.0.0\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "is not '# renovate: datasource=... depName=...'"
  sed -i '/^version:/d' "$ROOT/modules/base/module.yaml"
  printf '# renovate: datasource=github-releases depName=a/b\nversion: 1.0.0\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "manifest: fetch.method, fetch.bin and timeouts" {
  printf 'fetch:\n  method: ftp\n  bin: [x]\n  version: 1\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "fetch.method must be sha256 or gpg-manifest"
  sed -i '/^fetch:/,$d' "$ROOT/modules/base/module.yaml"
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: gpg-manifest\n  bin: []\n  timeout: soon\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "fetch.bin must be a non-empty list"
  [[ "$output" == *"fetch.timeout must be a positive integer"* ]]
}

@test "manifest: chartVersion and version exclude each other, fetch needs one" {
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: gpg-manifest\n  chartVersion: true\n  bin: [x]\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "the chart sets the version; remove version:"
  sed -i '/^version:/d;/renovate/d;/chartVersion/d' "$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "fetch without chartVersion needs a version: pin"
}

@test "manifest: fetch.method sha256 needs install.sh" {
  printf '# renovate: datasource=a depName=b\nversion: 1\nfetch:\n  method: sha256\n  bin: [x]\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "needs install.sh to write fetch.env"
  printf '#!/usr/bin/env bash\ntrue\n' >"$ROOT/modules/base/install.sh"
  chmod +x "$ROOT/modules/base/install.sh"
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "manifest: background needs background.sh and an integer timeout" {
  printf 'background:\n  timeout: 60\n' >>"$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "background is set but there is no background.sh"
  printf '#!/usr/bin/env bash\ntrue\n' >"$ROOT/modules/base/background.sh"
  chmod +x "$ROOT/modules/base/background.sh"
  run "$chk"
  [ "$status" -eq 0 ]
  sed -i 's/timeout: 60/timeout: -1/' "$ROOT/modules/base/module.yaml"
  run "$chk"
  finding "background.timeout must be a positive integer"
}

@test "manifest: a harness needs session.sh" {
  mkmod h harness
  run "$chk"
  finding "h: a harness module needs session.sh"
  printf '#!/usr/bin/env bash\ntrue\n' >"$ROOT/modules/h/session.sh"
  chmod +x "$ROOT/modules/h/session.sh"
  run "$chk"
  [ "$status" -eq 0 ]
}

@test "files: scripts are executable bash scripts" {
  chmod -x "$ROOT/modules/base/configure.sh"
  run "$chk"
  finding "configure.sh is not executable"
  chmod +x "$ROOT/modules/base/configure.sh"
  printf '#!/bin/sh\ntrue\n' >"$ROOT/modules/base/configure.sh"
  run "$chk"
  finding "does not start with #!/usr/bin/env bash"
}

@test "files: test.sh and README.md are required" {
  rm "$ROOT/modules/base/test.sh"
  run "$chk"
  finding "test.sh is missing"
  mkmod base integration
  rm "$ROOT/modules/base/README.md"
  run "$chk"
  finding "README.md is missing"
}

@test "files: configure.sh must not use the network" {
  local cmd
  for cmd in 'curl -s x' 'git clone x' 'gh repo clone a/b' 'npm install' 'apk add x' 'wget x'; do
    printf '#!/usr/bin/env bash\n%s\n' "$cmd" >"$ROOT/modules/base/configure.sh"
    run "$chk"
    finding "configure.sh runs a network command"
  done
  printf '#!/usr/bin/env bash\n# curl is not used here\ncurlish=1\ntrue\n' >"$ROOT/modules/base/configure.sh"
  run "$chk"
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
  printf 'requires: [base]\n' >>"$ROOT/modules/plug/module.yaml"
  run "$chk" --docs
  [ "$status" -eq 0 ]
  grep -qxF '| `foo` | 1.2.3 | sha256-file | `/usr/local/bin/foo` |' "$ROOT/tools/README.md"
  grep -qx 'intro' "$ROOT/tools/README.md"
  grep -qx 'outro' "$ROOT/docs/modules.md"
  ! grep -q stale "$ROOT/tools/README.md" "$ROOT/docs/modules.md" || false
  grep -qF '| `base` | integration | - | configure | A test module |' "$ROOT/docs/modules.md"
  grep -qF '| `plug` | plugin (base) | `base` | configure | A test module |' "$ROOT/docs/modules.md"
  cp "$ROOT/docs/modules.md" "$BATS_TEST_TMPDIR/first"
  run "$chk" --docs
  cmp "$ROOT/docs/modules.md" "$BATS_TEST_TMPDIR/first"
}

@test "--docs without markers fails" {
  mkdir -p "$ROOT/docs"
  echo 'no markers' >"$ROOT/docs/modules.md"
  run "$chk" --docs
  finding "markers"
}

@test "an unknown argument exits 2" {
  run "$chk" --bogus
  [ "$status" -eq 2 ]
}
