#!/usr/bin/env bash
# CI check of modules/ (contracts C2 and C4 of docs/designs/agent-mooring-1.0.md).
#
#   scripts/check-modules.sh          check every modules/<name>/
#   scripts/check-modules.sh --docs   rewrite the generated tables in
#                                     tools/README.md and docs/modules.md
#
# Checks per module: module.yaml valid (name, one-line description, kind,
# requires, fetch, background.timeout, `# renovate:` line above
# `version:`); every *.sh is executable with a `#!/bin/bash` shebang;
# harness modules have session.sh; test.sh and README.md present; no network
# command in configure.sh. When chart/agent-mooring/modules/ exists: one
# fragment per module and none without a module, fragment kind, requires,
# fetch and background equal to the module, and modules.<name> in values.yaml
# and values.schema.json. Fragments are rendered with helm when it is on
# PATH, else read with a parser for their plain top-level keys.
#
# Environment: ROOT, the repository root (default: the parent of this
# script's directory). Needs bash, yq (mikefarah v4) and jq.
# Exit 0 when everything passes, 1 on any finding, 2 on a usage error.
set -euo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
MODULES="$ROOT/modules"
CHART="$ROOT/chart/agent-mooring"
KINDS="harness plugin integration runtime"

errors=0
err() {
  echo "check-modules: $*" >&2
  errors=$((errors + 1))
}

module_names() {
  local d
  for d in "$MODULES"/*/; do
    [ -d "$d" ] || continue
    d="${d%/}"
    printf '%s\n' "${d##*/}"
  done
}

# yget <file> <path>: the value, or empty.
yget() {
  yq -r "$2 // \"\"" "$1"
}

# phases <name>: the phases the module takes part in, comma-separated.
phases() {
  local d="$MODULES/$1" p=()
  [ ! -f "$d/install.sh" ] || p+=(build)
  [ -z "$(yget "$d/module.yaml" .fetch.method)" ] || p+=(fetch)
  [ ! -f "$d/configure.sh" ] || p+=(configure)
  [ ! -f "$d/background.sh" ] || p+=(background)
  [ ! -f "$d/session.sh" ] || p+=(session)
  [ ! -f "$d/session-start.sh" ] || p+=(session-start)
  local IFS=,
  printf '%s' "${p[*]}" | sed 's/,/, /g'
}

check_manifest() {
  local name="$1" f="$MODULES/$1/module.yaml" kind v m n harness=false
  if ! yq -e 'type == "!!map"' "$f" >/dev/null 2>&1; then
    err "$name: module.yaml is not a YAML map"
    return
  fi
  for k in $(yq -r 'keys | .[]' "$f"); do
    case "$k" in
      name | description | kind | version | digest | requires | fetch | background) ;;
      # Module-specific keys of the build-time pin (openappa, plugins, rex).
      url | arch | verify | extract | source | ref | checksums) ;;
      *) err "$name: unknown key '$k' in module.yaml" ;;
    esac
  done
  [ "$(yget "$f" .name)" = "$name" ] || err "$name: name is '$(yget "$f" .name)', not the directory name"
  v="$(yget "$f" .description)"
  if [ -z "$v" ] || [ "$(printf '%s' "$v" | wc -l)" -ne 0 ]; then
    err "$name: description must be one non-empty line"
  fi
  kind="$(yget "$f" .kind)"
  case " $KINDS " in
    *" $kind "*) ;;
    *) err "$name: kind '$kind' is not one of: $KINDS" ;;
  esac
  [ "$name" != harness ] || err "$name: harness is a reserved dependency name"
  if [ -n "$(yget "$f" .requires)" ]; then
    yq -e '.requires | type == "!!seq"' "$f" >/dev/null 2>&1 || err "$name: requires must be a list"
    for m in $(yq -r '.requires[]? // ""' "$f"); do
      [ "$m" != "$name" ] || err "$name: requires itself"
      if [ "$m" = harness ]; then
        [ "$kind" != harness ] || err "$name: a harness cannot require harness"
        harness=true
      elif [ ! -f "$MODULES/$m/module.yaml" ]; then
        err "$name: requires an unknown module '$m'"
      elif [ "$(yget "$MODULES/$m/module.yaml" .kind)" = harness ]; then
        harness=true
      fi
    done
  fi
  if [ "$kind" = plugin ] && ! "$harness"; then
    err "$name: a plugin must require harness or a specific harness module"
  fi
  # A pin is a `version:` line with the C5 `# renovate:` comment right above.
  if grep -q '^version:' "$f"; then
    grep -qE '^#[[:space:]]*renovate:[[:space:]]*datasource=[^[:space:]]+[[:space:]]+depName=[^[:space:]]+[[:space:]]*$' \
      <<<"$(grep -B1 '^version:' "$f" | head -n 1)" ||
      err "$name: the line above version: is not '# renovate: datasource=... depName=...'"
  fi
  if [ -n "$(yget "$f" .fetch)" ]; then
    case "$(yget "$f" .fetch.method)" in
      sha256 | gpg-manifest) ;;
      *) err "$name: fetch.method must be sha256 or gpg-manifest" ;;
    esac
    n="$(yq -r '.fetch.bin | select(type == "!!seq") | length' "$f")"
    [ "${n:-0}" -gt 0 ] || err "$name: fetch.bin must be a non-empty list"
    v="$(yget "$f" .fetch.timeout)"
    [ -z "$v" ] || [[ "$v" =~ ^[1-9][0-9]*$ ]] || err "$name: fetch.timeout must be a positive integer"
    if [ "$(yget "$f" .fetch.chartVersion)" = true ]; then
      ! grep -q '^version:' "$f" || err "$name: fetch.chartVersion is true, so the chart sets the version; remove version:"
    else
      grep -q '^version:' "$f" || err "$name: fetch without chartVersion needs a version: pin"
    fi
    if [ "$(yget "$f" .fetch.method)" = sha256 ] && [ ! -f "$MODULES/$name/install.sh" ]; then
      err "$name: fetch.method sha256 needs install.sh to write fetch.env"
    fi
  fi
  v="$(yget "$f" .background.timeout)"
  [ -z "$v" ] || [[ "$v" =~ ^[1-9][0-9]*$ ]] || err "$name: background.timeout must be a positive integer"
  if [ -n "$(yget "$f" .background)" ] && [ ! -f "$MODULES/$name/background.sh" ]; then
    err "$name: background is set but there is no background.sh"
  fi
  if [ "$kind" = harness ] && [ ! -f "$MODULES/$name/session.sh" ]; then
    err "$name: a harness module needs session.sh"
  fi
}

check_files() {
  local name="$1" d="$MODULES/$1" s f
  # The scripts of the layout and any extra script (for example
  # claude-code's statusline.sh) are executable bash scripts. The
  # interpreter is named by its path: /usr/bin/env would look bash up on a
  # PATH that may reach the agent-writable home volume.
  for f in "$d"/*.sh; do
    [ -e "$f" ] || continue
    s="${f##*/}"
    [ -x "$f" ] || err "$name: $s is not executable"
    [ "$(head -n 1 "$f")" = '#!/bin/bash' ] || err "$name: $s does not start with #!/bin/bash"
  done
  [ -f "$d/test.sh" ] || err "$name: test.sh is missing"
  [ -f "$d/README.md" ] || err "$name: README.md is missing"
  if [ -f "$d/configure.sh" ] &&
    grep -nE '(^|[^[:alnum:]_.-])(curl|wget|npm|apk)([^[:alnum:]_.-]|$)|git[[:space:]]+clone|gh[[:space:]]+repo[[:space:]]+clone' "$d/configure.sh" |
    grep -vE '^[0-9]+:[[:space:]]*#' >/dev/null; then
    err "$name: configure.sh runs a network command (curl, wget, git clone, gh repo clone, npm or apk); phase 2 is offline"
  fi
}

# fragments_json: {"<name>": {kind, requires, fetch, background}} of every
# chart fragment.
fragments_json() {
  if command -v helm >/dev/null 2>&1 && fragments_helm; then
    return
  fi
  fragments_plain
}

# Renders each fragment with tpl against the chart's values, in a scratch
# chart, as Helm does. Fails when the render fails.
fragments_helm() {
  local tmp out
  tmp="$(mktemp -d)"
  # A copy of the chart with only its helpers, so fragments see the same
  # context (.Name, .Module, the mooring.* helpers) as in mooring.modules.
  cp -R "$CHART" "$tmp/c"
  find "$tmp/c/templates" -type f ! -name '_helpers.tpl' -delete
  rm -f "$tmp/c/values.schema.json"
  cat >"$tmp/c/templates/fragments.yaml" <<'TPL'
apiVersion: v1
kind: ConfigMap
metadata:
  name: fragments
data:
{{- range $path, $_ := .Files.Glob "modules/*.yaml" }}
{{- $name := base $path | trimSuffix ".yaml" }}
{{- $mod := (index $.Values.modules $name) | default dict }}
{{- $ctx := dict "Values" $.Values "Release" $.Release "Chart" $.Chart "Capabilities" $.Capabilities "Files" $.Files "Template" $.Template "Name" $name "Module" $mod }}
  {{ $name }}: {{ tpl ($.Files.Get $path) $ctx | fromYaml | toJson | quote }}
{{- end }}
TPL
  if ! out="$(helm template check "$tmp/c" --set session=check 2>&1)"; then
    echo "check-modules: helm could not render the fragments, reading them as plain YAML: $(grep -m 1 '^Error' <<<"$out" || true)" >&2
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
  yq -o=json '.data // {}' <<<"$out" |
    jq -c 'map_values((try fromjson catch {Error: "not JSON"})
      | {kind: (.kind // ""), requires: (.requires // []),
      fetch: (.fetch // false), background: (.background // false), error: (.Error // "")})'
}

# Reads the plain top-level keys kind, fetch, background and requires
# (flow list or block list) of each fragment, skipping template lines.
fragments_plain() {
  local f name
  {
    for f in "$CHART"/modules/*.yaml; do
      [ -e "$f" ] || continue
      name="${f##*/}"
      awk -v name="${name%.yaml}" '
        function trim(s) { gsub(/^[ \t"'"'"']+|[ \t"'"'"']+$/, "", s); return s }
        /^[ \t]*\{\{/ { next }
        /^[A-Za-z]/ { inreq = 0 }
        /^kind:/ { v = $0; sub(/^kind:/, "", v); kind = trim(v) }
        /^fetch:/ { v = $0; sub(/^fetch:/, "", v); fetch = trim(v) }
        /^background:/ { v = $0; sub(/^background:/, "", v); bg = trim(v) }
        /^requires:/ {
          v = $0; sub(/^requires:/, "", v); v = trim(v)
          if (v ~ /^\[/) { gsub(/\[|\]/, "", v); n = split(v, a, ","); for (i = 1; i <= n; i++) if (trim(a[i]) != "") req = req (req == "" ? "" : ",") trim(a[i]) }
          else inreq = 1
          next
        }
        inreq && /^[ \t]+-/ { v = $0; sub(/^[ \t]+-/, "", v); req = req (req == "" ? "" : ",") trim(v) }
        END { printf "%s\t%s\t%s\t%s\t%s\n", name, kind, req, fetch, bg }
      ' "$f"
    done
  } | jq -R -s -c '
    split("\n") | map(select(length > 0) | split("\t")
      | {key: .[0], value: {kind: .[1], requires: (.[2] | if . == "" then [] else split(",") end),
         fetch: (.[3] == "true"), background: (.[4] == "true"), error: ""}})
    | from_entries'
}

check_chart() {
  local names="$1" frag f name want got
  if [ ! -d "$CHART/modules" ]; then
    echo "check-modules: skip chart checks: chart/agent-mooring/modules/ does not exist"
    return
  fi
  frag="$(fragments_json)"
  for f in "$CHART"/modules/*.yaml; do
    [ -e "$f" ] || continue
    name="${f##*/}"
    name="${name%.yaml}"
    grep -qxF "$name" <<<"$names" || err "chart fragment modules/$name.yaml has no modules/$name/"
  done
  while IFS= read -r name; do
    if [ ! -f "$CHART/modules/$name.yaml" ]; then
      err "$name: chart/agent-mooring/modules/$name.yaml is missing"
    else
      got="$(jq -c --arg n "$name" '.[$n] // {}' <<<"$frag")"
      [ "$(jq -r '.error' <<<"$got")" = "" ] || err "$name: the chart fragment does not render to YAML: $(jq -r '.error' <<<"$got")"
      want="$(yget "$MODULES/$name/module.yaml" .kind)"
      [ "$(jq -r '.kind' <<<"$got")" = "$want" ] || err "$name: fragment kind '$(jq -r '.kind' <<<"$got")' is not '$want'"
      want="$(yq -o=json -I=0 '.requires // [] | sort' "$MODULES/$name/module.yaml")"
      [ "$(jq -c '.requires | sort' <<<"$got")" = "$want" ] || err "$name: fragment requires $(jq -c '.requires' <<<"$got") is not $want"
      want=false
      [ -z "$(yget "$MODULES/$name/module.yaml" .fetch)" ] || want=true
      [ "$(jq -r '.fetch' <<<"$got")" = "$want" ] || err "$name: fragment fetch must be $want"
      want=false
      [ ! -f "$MODULES/$name/background.sh" ] || want=true
      [ "$(jq -r '.background' <<<"$got")" = "$want" ] || err "$name: fragment background must be $want"
    fi
    if [ ! -f "$CHART/values.yaml" ] || ! N="$name" yq -e '.modules | has(strenv(N))' "$CHART/values.yaml" >/dev/null 2>&1; then
      err "$name: modules.$name is missing in values.yaml"
    fi
    if [ ! -f "$CHART/values.schema.json" ] ||
      ! jq -e --arg n "$name" '.properties.modules.properties | has($n)' "$CHART/values.schema.json" >/dev/null 2>&1; then
      err "$name: modules.$name is missing in values.schema.json"
    fi
  done <<<"$names"
}

# replace_table <file> <begin marker> <end marker> <table>: rewrites the
# lines between the markers.
replace_table() {
  local file="$1" begin="$2" end="$3" table="$4" tmp
  if ! grep -qxF "$begin" "$file" || ! grep -qxF "$end" "$file"; then
    err "$file: markers $begin and $end not found"
    return
  fi
  tmp="$(mktemp)"
  awk -v b="$begin" -v e="$end" -v t="$table" '
    $0 == b { print; print t; skip = 1; next }
    $0 == e { skip = 0 }
    !skip { print }' "$file" >"$tmp"
  cat "$tmp" >"$file"
  rm -f "$tmp"
}

docs() {
  local table f name kind req
  # No version column: a version bump by Renovate must not leave the table stale.
  table="| Tool | Pin | Verify | Install path |
| --- | --- | --- | --- |"
  for f in "$ROOT"/tools/*.yaml; do
    [ -e "$f" ] || continue
    name="${f##*/}"
    name="${name%.yaml}"
    table+="
| \`$name\` | [\`$name.yaml\`]($name.yaml) | $(yget "$f" .verify.method) | \`$(yq -r ".install // \"/usr/local/bin/$name\"" "$f")\` |"
  done
  if [ -f "$ROOT/tools/README.md" ]; then
    replace_table "$ROOT/tools/README.md" '<!-- tools:begin -->' '<!-- tools:end -->' "$table"
  else
    echo "check-modules: skip: tools/README.md does not exist"
  fi

  if [ ! -f "$ROOT/docs/modules.md" ]; then
    echo "check-modules: skip: docs/modules.md does not exist"
    return
  fi
  table="| Module | Kind | Requires | Phases | Description |
| --- | --- | --- | --- | --- |"
  while IFS= read -r name; do
    f="$MODULES/$name/module.yaml"
    kind="$(yget "$f" .kind)"
    req="$(yq -r '.requires // [] | map("`" + . + "`") | join(", ")' "$f")"
    table+="
| \`$name\` | $kind | ${req:--} | $(phases "$name") | $(yget "$f" .description | sed 's/|/\\|/g') |"
  done < <(module_names)
  replace_table "$ROOT/docs/modules.md" '<!-- modules:begin -->' '<!-- modules:end -->' "$table"
}

case "${1:-}" in
  --docs)
    docs
    [ "$errors" -eq 0 ] || exit 1
    exit 0
    ;;
  "") ;;
  *)
    echo "usage: scripts/check-modules.sh [--docs]" >&2
    exit 2
    ;;
esac

names="$(module_names)"
if [ -z "$names" ]; then
  echo "check-modules: no modules in $MODULES"
  exit 0
fi
while IFS= read -r name; do
  if [ ! -f "$MODULES/$name/module.yaml" ]; then
    err "$name: module.yaml is missing"
    continue
  fi
  check_manifest "$name"
  check_files "$name"
done <<<"$names"
check_chart "$names"

if [ "$errors" -gt 0 ]; then
  echo "check-modules: $errors finding(s)" >&2
  exit 1
fi
echo "check-modules: $(wc -l <<<"$names") modules ok"
