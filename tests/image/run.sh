#!/usr/bin/env bash
# shellcheck disable=SC2016 # scripts run inside the containers are single-quoted
# Image tests, run by `make image` after the build:
#
#   TLS_PROXY_IMAGE=<tls-proxy-image> tests/image/run.sh <public-image> <test-image>
#
# Every phase 2 run also asserts that the runtime env file holds no credential
# and that the chart's MCP server reaches the selected client without its
# secret. Public image: the empty pod (no module: sshd answers, no harness runs,
# mooring-status is clean), phase 2 with every module enabled and no
# network, every tool's version, /opt/mooring read-only, and no Claude Code,
# OpenCode, Rex or Agent SDK files. Test image (Claude Code, OpenCode and Rex baked in): phase 2
# with every module enabled after phase 1 from the baked copies, and each
# module's test.sh with only that module and its `requires` enabled; and
# OpenCode at https://<host> beside ssh through the tls-proxy image as the
# sidecar, with the MCP Secret rotated (check_opencode_https).
#
# Containers run as the chart runs them: uid 1000, read-only root, no
# capabilities, tmpfs at /tmp and /run/mooring, a volume at /home/agent and
# /etc/mooring/ssh/authorized_keys from a read-only mount.
#
# Every check runs, even after a failure; each prints its name, its
# commands' output, and on failure the container logs and status files. Exit
# 1 when any check failed, 2 on bad usage. KEEP=1 leaves the containers,
# volumes and the work directory for inspection.
set -euo pipefail

usage() {
  echo "usage: TLS_PROXY_IMAGE=<tls-proxy-image> tests/image/run.sh <public-image> <test-image>" >&2
  exit 2
}
[ "$#" -eq 2 ] && [ -n "$1" ] && [ -n "$2" ] && [ -n "${TLS_PROXY_IMAGE:-}" ] || usage
PUBLIC="$1"
TEST="$2"
TLS="$TLS_PROXY_IMAGE"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/image/checks.sh
. "$here/checks.sh"
root="$(cd "$here/../.." && pwd)"
KEEP="${KEEP:-0}"
# Unique per run, so parallel runs and leftovers do not collide.
RUN_ID="mooring-image-test-$$"
work="$(mktemp -d)"
chmod 0755 "$work"

# Settings the chart gives every container (contract C3); MOORING_MODULES
# is set per run.
CHART_ENV=(
  -e MOORING_SESSION=image-test
  -e MOORING_SSHD_LISTEN=0.0.0.0:2222
  -e MOORING_SSH_DOMAIN=
  -e MOORING_FETCH_MIRROR=
  -e MOORING_KUBERNETES_ACCESS=none
)
# The pod's security context and volumes, without the home volume.
# shellcheck disable=SC2054 # the commas are tmpfs mount options
POD_ARGS=(
  --user 1000:1000
  --read-only
  --cap-drop ALL
  --security-opt no-new-privileges
  --tmpfs /tmp:rw,exec,nosuid,nodev,mode=1777,size=2g
  --tmpfs /run/mooring:rw,nosuid,nodev,mode=1777,size=64m
)

cleanup() {
  local rc=$?
  if [ "$KEEP" = 1 ]; then
    echo "KEEP=1: containers and volumes named $RUN_ID-* and $work are kept"
    exit "$rc"
  fi
  docker ps -aq --filter "name=^$RUN_ID-" | xargs -r docker rm -f >/dev/null 2>&1 || true
  docker volume ls -q --filter "name=^$RUN_ID-" | xargs -r docker volume rm -f >/dev/null 2>&1 || true
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT

section() {
  printf '\n--- %s\n' "$*"
}

# dump_container <name>: state, logs and status files of a container, for a
# failed check.
dump_container() {
  local c="$1"
  docker inspect "$c" >/dev/null 2>&1 || return 0
  section "docker inspect $c (state)"
  docker inspect -f '{{json .State}}' "$c" || true
  section "docker logs $c"
  docker logs "$c" 2>&1 | tail -n 200 || true
  if [ "$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null)" = true ]; then
    section "mooring-status and status files in $c"
    docker exec "$c" bash -c 'mooring-status; for f in /tmp/mooring/status/*.json; do [ -e "$f" ] && { echo "$f:"; cat "$f"; }; done; ls -la /tmp/mooring' 2>&1 || true
  fi
}

# new_volume <suffix>: a fresh named volume for /home/agent; Docker copies
# the image's /home/agent (owned by uid 1000) into it on first use.
new_volume() {
  local v="$RUN_ID-$1"
  docker volume rm -f "$v" >/dev/null 2>&1 || true
  docker volume create "$v" >/dev/null
  printf '%s' "$v"
}

# make_etc <dir>: what the chart's ConfigMap mounts at /etc/mooring, for
# every module: authorized_keys, CLAUDE.md, MCP servers.
make_etc() {
  local d="$1"
  mkdir -p "$d/ssh" "$d/claude-code" "$d/opencode" "$d/mcp"
  cp "$work/id_ed25519.pub" "$d/ssh/authorized_keys"
  echo "# image test" >"$d/claude-code/CLAUDE.md"
  echo '{"update":"disable"}' >"$d/opencode/opencode.json"
  echo '{"mcpServers": {"example": {"type": "http", "url": "https://mcp.example.com/mcp", "headers": {"Authorization": "${DOCS_AUTH}"}}}}' >"$d/mcp/servers.json"
  chmod -R a+rX "$d"
}

# make_secrets <dir>: the module Secrets the chart mounts under
# /var/run/secrets/mooring/<module>/token.
make_secrets() {
  local d="$1" m
  for m in github argocd; do
    mkdir -p "$d/$m"
    echo "image-test-$m-token" >"$d/$m/token"
  done
  mkdir -p "$d/mcp"
  echo "image-test-mcp-secret" >"$d/mcp/DOCS_AUTH"
  chmod -R a+rX "$d"
}

# Module names, requires, and whether configure.sh and test.sh exist, as the
# image has them: "<name>|<requires, space-separated>|<c or empty>|<t or empty>".
module_table() {
  docker run -i --rm --network none --entrypoint bash "$1" -s <<'SH'
set -euo pipefail
for d in /opt/mooring/modules/*/; do
  d="${d%/}"
  [ -f "$d/module.yaml" ] || continue
  printf '%s|%s|%s|%s\n' "${d##*/}" \
    "$(yq -r '(.requires // []) | join(" ")' "$d/module.yaml")" \
    "$([ -f "$d/configure.sh" ] && echo c || true)" \
    "$([ -f "$d/test.sh" ] && echo t || true)"
done
SH
}

declare -A REQUIRES=() HAS_CONFIGURE=() HAS_TEST=()
MODULES=()

load_modules() {
  local name req c t
  while IFS='|' read -r name req c t; do
    [ -n "$name" ] || continue
    MODULES+=("$name")
    REQUIRES[$name]="$req"
    HAS_CONFIGURE[$name]="$c"
    HAS_TEST[$name]="$t"
  done < <(module_table "$1")
  [ "${#MODULES[@]}" -gt 0 ] || {
    echo "no modules found in /opt/mooring/modules of $1" >&2
    return 1
  }
}

# order <module>...: the modules in the chart's order: by name, each after
# its requires (chart/agent-mooring/templates/_helpers.tpl,
# mooring.mergeFragments).
order() {
  local -a names out=()
  local n r picked ready i
  mapfile -t names < <(printf '%s\n' "$@" | sort -u)
  for ((i = 0; i < ${#names[@]}; i++)); do
    picked=""
    for n in "${names[@]}"; do
      [[ " ${out[*]} " == *" $n "* ]] && continue
      ready=true
      for r in ${REQUIRES[$n]:-}; do
        if [ "$r" = harness ]; then
          [[ " ${out[*]} " == *" claude-code "* || " ${out[*]} " == *" opencode "* ]] || ready=false
          continue
        fi
        [[ " ${out[*]} " == *" $r "* ]] || ready=false
      done
      if [ "$ready" = true ]; then
        picked="$n"
        break
      fi
    done
    [ -n "$picked" ] || {
      echo "the requires of $* form a cycle or name a missing module" >&2
      return 1
    }
    out+=("$picked")
  done
  printf '%s\n' "${out[*]}"
}

# with_requires <module>: the module and everything it requires, transitively.
with_requires() {
  local -a todo=("$1") seen=()
  local m r
  while [ "${#todo[@]}" -gt 0 ]; do
    m="${todo[0]}"
    todo=("${todo[@]:1}")
    [[ " ${seen[*]} " == *" $m "* ]] && continue
    seen+=("$m")
    for r in ${REQUIRES[$m]:-}; do
      [ "$r" != harness ] || r=claude-code
      todo+=("$r")
    done
  done
  order "${seen[@]}"
}

ssh_opts() {
  printf '%s\n' -F /dev/null -i "$work/id_ed25519" \
    -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o ConnectTimeout=10 -o LogLevel=ERROR
}

# ssh_run <port> <command>: the command as user agent through the published port.
ssh_run() {
  local port="$1"
  shift
  local -a opts
  mapfile -t opts < <(ssh_opts)
  timeout 60 ssh "${opts[@]}" -p "$port" agent@127.0.0.1 "$@"
}

# --- checks; each runs in its own process (see run_check) -------------------

# The empty pod: no module enabled, started as the chart starts the agent
# container.
check_empty_pod() {
  local c="$RUN_ID-empty" vol etc port banner out i
  trap 'rc=$?; [ "$rc" -eq 0 ] || dump_container "'"$c"'"' EXIT
  vol="$(new_volume empty-home)"
  etc="$work/etc-empty"
  mkdir -p "$etc/ssh"
  cp "$work/id_ed25519.pub" "$etc/ssh/authorized_keys"
  chmod -R a+rX "$etc"

  docker run -d --name "$c" "${POD_ARGS[@]}" "${CHART_ENV[@]}" -e MOORING_MODULES= \
    -v "$vol:/home/agent" -v "$etc:/etc/mooring:ro" \
    -p 127.0.0.1::2222 "$PUBLIC" >/dev/null

  echo "waiting for sshd (the chart's probe: /bin/bash -c '</dev/tcp/127.0.0.1/2222'), at most 60 s"
  for ((i = 0; ; i++)); do
    if [ "$(docker inspect -f '{{.State.Running}}' "$c")" != true ]; then
      echo "the container exited"
      return 1
    fi
    docker exec "$c" /bin/bash -c '</dev/tcp/127.0.0.1/2222' 2>/dev/null && break
    [ "$i" -lt 60 ] || {
      echo "sshd did not answer within 60 s"
      return 1
    }
    sleep 1
  done
  port="$(docker port "$c" 2222/tcp | head -n 1)"
  port="${port##*:}"
  echo "sshd answers; published on 127.0.0.1:$port"

  banner="$(timeout 15 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"; IFS= read -r -t 10 l <&3; printf "%s" "$l"' _ "$port" || true)"
  echo "banner: ${banner%$'\r'}"
  [[ "$banner" == SSH-2.0-* ]] || {
    echo "no SSH banner from the published port"
    return 1
  }

  echo "phase 2 ran: ready marker and env file"
  docker exec "$c" test -s /tmp/mooring/ready
  docker exec "$c" test -s /tmp/mooring/env

  echo "the root file system is read-only"
  if docker exec "$c" touch /usr/local/bin/.image-test 2>/dev/null; then
    echo "a file could be created in /usr/local/bin"
    return 1
  fi

  echo "no harness runs: no tmux session main, no claude process"
  if docker exec "$c" tmux has-session -t main 2>/dev/null; then
    echo "a tmux session main exists"
    return 1
  fi
  if docker exec "$c" pgrep -a 'claude|opencode'; then
    echo "a claude or opencode process runs"
    return 1
  fi

  if command -v ssh >/dev/null; then
    echo "ssh login with the generated key: mooring-status"
    out="$(ssh_run "$port" mooring-status)" || {
      printf '%s\n' "$out"
      echo "mooring-status failed over ssh"
      return 1
    }
    printf '%s\n' "$out"
    if grep -qi failed <<<"$out"; then
      echo "mooring-status lists a failure"
      return 1
    fi
    echo "ssh login: the CLIs are on PATH and claude, opencode and rex are not"
    ssh_run "$port" 'set -e; for t in kubectl helm argocd cilium bao appa gh git jq yq tmux; do command -v "$t"; done; ! command -v claude; ! command -v opencode; ! command -v rex'
  else
    echo "no ssh client on this machine; the banner check stands in for the login"
  fi
}

# phase2 <image> <label> <fetch first: yes|no> <modules>: phase 2 with every
# module, no network, then the status files. Prints the run and leaves
# "STATUS_JSON <module> <json>" lines in $work/phase2-<label>.out.
phase2() {
  local image="$1" label="$2" fetch="$3" modules="$4" c="$RUN_ID-phase2-$2" vol etc sec out
  out="$work/phase2-$label.out"
  # PHASE2_VOLUME reuses a home, as a pod does that switches clients.
  vol="${PHASE2_VOLUME:-$(new_volume "phase2-$label-home")}"
  etc="$work/etc-$label"
  sec="$work/secrets-$label"
  make_etc "$etc"
  make_secrets "$sec"
  echo "MOORING_MODULES=$modules"
  # The settings the chart's module fragments put in the env (contract C3).
  timeout 600 docker run --name "$c" --network none "${POD_ARGS[@]}" "${CHART_ENV[@]}" \
    -e MOORING_MODULES="$modules" \
    -e MOORING_ARGOCD_SERVER=argocd.example.com \
    -e MOORING_SKILLS_REPO=example/skills -e MOORING_SKILLS_REF=main \
    -e 'MOORING_SKILLS_PATH=~/.claude/skills' \
    -e MOORING_REPOS=example/one \
    -e FETCH_FIRST="$fetch" \
    -v "$vol:/home/agent" -v "$etc:/etc/mooring:ro" -v "$sec:/var/run/secrets/mooring:ro" \
    --entrypoint bash "$image" -c '
      if [ "$FETCH_FIRST" = yes ]; then
        rc=0
        mooring-fetch || rc=$?
        echo "FETCH_EXIT=$rc"
      fi
      rc=0
      mooring-entrypoint check || rc=$?
      echo "ENTRYPOINT_EXIT=$rc"
      rc=0
      mooring-status || rc=$?
      echo "STATUS_EXIT=$rc"
      # The runtime env file and the MCP configs of both clients, to assert
      # on: the secrets mounted above must be in none of them.
      [ ! -e /tmp/mooring/env ] || sed "s/^/ENV_FILE /" /tmp/mooring/env
      for f in "$HOME/.claude.json" /tmp/mooring/opencode.json; do
        if [ -s "$f" ]; then printf "CONFIG_JSON %s %s\n" "${f##*/}" "$(jq -c . "$f")"; fi
      done
      for f in /tmp/mooring/status/*.json; do
        [ -e "$f" ] || continue
        n="${f##*/}"
        printf "STATUS_JSON %s %s\n" "${n%.json}" "$(jq -c . "$f")"
      done
    ' 2>&1 | tee "$out"
  docker rm -f "$c" >/dev/null 2>&1 || true
}

# assert_phase2 <label> <modules> <expected failures>: entrypoint check
# passed, every module with configure.sh has an ok status (or failed, when
# expected, with the expected message), and nothing timed out.
assert_phase2() {
  local label="$1" modules="$2" expected="$3" m line state msg phase bad=0
  local out="$work/phase2-$label.out"
  grep -qx 'ENTRYPOINT_EXIT=0' "$out" || {
    echo "mooring-entrypoint check failed (sshd -t or phase 2)"
    bad=1
  }
  if grep -q '^FETCH_EXIT=' "$out" && ! grep -qx 'FETCH_EXIT=0' "$out"; then
    echo "mooring-fetch from the baked copies failed"
    bad=1
  fi
  for m in $modules; do
    line="$(grep "^STATUS_JSON $m " "$out" | tail -n 1 || true)"
    if [ -z "$line" ]; then
      if [ -n "${HAS_CONFIGURE[$m]}" ]; then
        echo "$m: no status file, although it has a configure.sh"
        bad=1
      fi
      continue
    fi
    line="${line#STATUS_JSON "$m" }"
    state="$(jq -r .state <<<"$line")"
    phase="$(jq -r .phase <<<"$line")"
    msg="$(jq -r .message <<<"$line")"
    if [[ "$msg" == *"timed out"* ]]; then
      echo "$m: $phase timed out without network: $msg"
      bad=1
    elif [[ " $expected " == *" $m "* ]]; then
      if [ "$state" != failed ]; then
        echo "$m: expected to fail in this image (see the comment at the call), but is $state"
        bad=1
      else
        echo "$m: $phase failed as expected: $msg"
      fi
    elif [ "$state" != ok ]; then
      echo "$m: $phase is $state: $msg"
      bad=1
    else
      echo "$m: $phase ok"
    fi
  done
  [ "$bad" -eq 0 ]
}

# all_with <harness>: exercise both choices without running two harnesses
# against the same home (a combination Helm rejects).
all_with() {
  local m names=("$1")
  for m in "${MODULES[@]}"; do
    case "$m" in
      claude-code | opencode) ;;
      *) names+=("$m") ;;
    esac
  done
  order "${names[@]}"
}

check_phase2_public() {
  local all
  all="$(all_with claude-code)"
  phase2 "$PUBLIC" public no "$all"
  # openappa registers with Claude Code, which the public image does not
  # have and which phase 1 cannot fetch without network.
  assert_phase2 public "$all" "openappa"
  assert_env_isolated public
  if ! grep -q 'claude is not installed' "$work/phase2-public.out"; then
    echo "openappa failed for another reason than the missing claude"
    return 1
  fi
}

# config_json <label> <file name>: the JSON phase2 printed for the file.
config_json() {
  sed -n "s/^CONFIG_JSON $2 //p" "$work/phase2-$1.out" | tail -n 1
}

# assert_mcp <label> <harness>: the chart's example server is in the harness's
# config with the header as a variable reference, and no secret value is in any
# printed config or env file.
assert_mcp() {
  local label="$1" harness="$2" json out="$work/phase2-$1.out"
  if [ "$harness" = claude-code ]; then
    json="$(config_json "$label" .claude.json)"
    jq -e '.mcpServers.example | .url == "https://mcp.example.com/mcp" and .headers.Authorization == "${DOCS_AUTH}"' <<<"${json:-null}" >/dev/null || {
      echo "$label: ~/.claude.json lacks the example MCP server: ${json:-missing}"
      return 1
    }
  else
    json="$(config_json "$label" opencode.json)"
    jq -e '.mcp.servers.example | .type == "remote" and .headers.Authorization == "{env:DOCS_AUTH}" and .oauth == false' <<<"${json:-null}" >/dev/null || {
      echo "$label: the OpenCode config lacks the example MCP server: ${json:-missing}"
      return 1
    }
  fi
  if grep -q 'image-test-mcp-secret' "$out"; then
    echo "$label: the MCP secret value appears in the run output"
    return 1
  fi
  echo "$label: the example MCP server is configured for $harness without its secret"
}

check_phase2_test() {
  local all
  all="$(all_with claude-code)"
  phase2 "$TEST" test yes "$all"
  assert_phase2 test "$all" ""
  assert_mcp test claude-code
  assert_env_isolated test
  all="$(all_with opencode)"
  phase2 "$TEST" opencode yes "$all"
  assert_phase2 opencode "$all" ""
  assert_mcp opencode opencode
  assert_env_isolated opencode
}

# One home volume switches from Claude Code to OpenCode and back, as a
# release does after `harness` changes: each run configures its own client
# from the same ConfigMap, the other client's state stays, and no run reuses
# the other's MCP entries or leaks a secret.
check_client_switch() {
  local vol all servers
  vol="$(new_volume switch-home)"
  export PHASE2_VOLUME="$vol"
  all="$(all_with claude-code)"
  phase2 "$TEST" switch-a yes "$all"
  assert_phase2 switch-a "$all" ""
  assert_mcp switch-a claude-code
  assert_env_isolated switch-a
  # OpenAPPA registers its own server in addition to the chart's example.
  # Compare the actual definitions on each restart, including the run when
  # OpenCode owns the session and should leave Claude Code's file alone.
  servers="$(config_json switch-a .claude.json | jq -ceS '.mcpServers | select(.appa and .example)')"
  all="$(all_with opencode)"
  phase2 "$TEST" switch-b yes "$all"
  assert_phase2 switch-b "$all" ""
  assert_mcp switch-b opencode
  assert_env_isolated switch-b
  [ "$(config_json switch-b .claude.json | jq -cS .mcpServers)" = "$servers" ] || {
    echo "switch-b: OpenCode changed Claude Code's MCP servers"
    return 1
  }
  all="$(all_with claude-code)"
  phase2 "$TEST" switch-c yes "$all"
  assert_phase2 switch-c "$all" ""
  assert_mcp switch-c claude-code
  [ "$(config_json switch-c .claude.json | jq -cS .mcpServers)" = "$servers" ] || {
    echo "switch-c: Claude Code's MCP servers changed across the switch"
    return 1
  }
  assert_env_isolated switch-c
}

# Every tools/*.yaml tool reports its pinned version; appa (openappa module)
# too; the Wolfi CLIs run.
check_tools() {
  local f name version path list=""
  for f in "$root"/tools/*.yaml; do
    name="$(basename "$f" .yaml)"
    version="$(sed -n 's/^version:[[:space:]]*"\{0,1\}\([^"[:space:]]*\).*/\1/p' "$f" | head -n 1)"
    path="$(sed -n 's/^install:[[:space:]]*\(.*\)$/\1/p' "$f" | head -n 1)"
    list+="$name|${path:-/usr/local/bin/$name}|$version"$'\n'
  done
  f="$root/modules/openappa/module.yaml"
  if [ -f "$f" ]; then
    version="$(sed -n 's/^version:[[:space:]]*"\{0,1\}\([^"[:space:]]*\).*/\1/p' "$f" | head -n 1)"
    list+="appa|/usr/local/bin/appa|$version"$'\n'
  fi
  printf '%s' "$list" | docker run -i --rm --network none --read-only --tmpfs /tmp:rw,exec,mode=1777 \
    --entrypoint bash "$PUBLIC" -c '
      set -uo pipefail
      bad=0
      while IFS="|" read -r name path version; do
        [ -n "$name" ] || continue
        ok=false
        for args in "--version" "version --client" "version" "-v"; do
          # shellcheck disable=SC2086 # args are words
          out="$(timeout 30 "$path" $args 2>&1)" || continue
          if grep -qF "$version" <<<"$out"; then
            echo "ok    $name $version ($path $args): $(head -n 1 <<<"$out")"
            ok=true
            break
          fi
        done
        if [ "$ok" = false ]; then
          echo "FAIL  $name: no version command of $path printed $version; last output:"
          printf "%s\n" "${out:-}"
          bad=1
        fi
      done
      for cmd in "gh --version" "git --version" "jq --version" "yq --version" "rg --version" \
        "rsync --version" "node --version" "python3 --version" "gpg --version" "tmux -V" \
        "ssh -V" "curl --version" "shfmt --version" "bats --version" "make --version" \
        "actionlint -version" "helm-docs --help" "column --version"; do
        # shellcheck disable=SC2086
        if out="$(timeout 30 $cmd 2>&1)"; then
          echo "ok    $cmd: $(head -n 1 <<<"$out")"
        else
          echo "FAIL  $cmd: $out"
          bad=1
        fi
      done
      exit "$bad"
    '
}

# /opt/mooring is not writable by the agent user, and no file in it has a
# write bit. Runs with a writable root, so only the permissions decide.
check_opt_readonly() {
  docker run --rm --network none --user 1000:1000 --entrypoint bash "$PUBLIC" -c '
    set -u
    bad=0
    w="$(find /opt/mooring ! -type l -perm /222 -print 2>&1 | head -n 20)"
    if [ -n "$w" ]; then
      echo "writable entries in /opt/mooring:"
      printf "%s\n" "$w"
      bad=1
    fi
    if touch /opt/mooring/.image-test 2>/dev/null || mkdir /opt/mooring/modules/.image-test 2>/dev/null; then
      echo "uid 1000 can write to /opt/mooring"
      bad=1
    fi
    [ "$bad" -eq 0 ] && echo "ok    /opt/mooring is read-only"
    exit "$bad"
  '
}

# No Claude Code, OpenCode, Rex, Agent SDK or baked files in the public
# image. Each product is its own assertion (tests/image/checks.sh), and every
# one runs even after another failed. Paths come from the exported file
# system, so permissions hide nothing. A failed export or an empty listing is
# a failure, never an absence.
check_no_proprietary() {
  local c="$RUN_ID-export" class hits failed=0 n rc
  docker create --name "$c" "$PUBLIC" >/dev/null
  if ! docker export "$c" >"$work/public-image.tar"; then
    docker rm -f "$c" >/dev/null 2>&1 || true
    echo "docker export of the public image failed; absence is not verified"
    return 1
  fi
  docker rm -f "$c" >/dev/null
  tar -tf "$work/public-image.tar" >"$work/public-files.txt" || {
    echo "the exported file system could not be listed; absence is not verified"
    return 1
  }
  rm -f "$work/public-image.tar"
  n="$(wc -l <"$work/public-files.txt")"
  echo "$n paths in the public image"
  # The image has a shell, /usr/bin and /etc at least.
  [ "$n" -gt 100 ] || {
    echo "the listing is too short to verify an absence"
    return 1
  }
  for class in "${PROPRIETARY_CLASSES[@]}"; do
    if ! hits="$(proprietary_hits "$class" "$work/public-files.txt")"; then
      echo "FAIL  $class: the listing could not be checked"
      failed=1
    elif [ -n "$hits" ]; then
      echo "FAIL  $class files found:"
      printf '%s\n' "$hits"
      failed=1
    else
      echo "ok    no $class files"
    fi
  done
  # The login shell's PATH, one product per command.
  # `command -v` exits 1 for an absent command; any other status means the
  # container did not run and proves nothing.
  for class in claude opencode rex; do
    rc=0
    docker run --rm --network none --entrypoint bash "$PUBLIC" -lc "command -v $class" >/dev/null 2>&1 || rc=$?
    case "$rc" in
      0)
        echo "FAIL  $class is on the PATH of a login shell"
        failed=1
        ;;
      1) echo "ok    $class is not on the PATH of a login shell" ;;
      *)
        echo "FAIL  $class: the login shell check could not run (exit $rc)"
        failed=1
        ;;
    esac
  done
  [ "$failed" -eq 0 ]
}

# The runtime environment file of a phase 2 run holds no credential: no
# token variable, none of the secrets the run mounted. phase2 prints the file
# as "ENV_FILE <line>" lines.
assert_env_isolated() {
  local label="$1" out="$work/phase2-$1.out" env="$work/env-$1" hits
  sed -n 's/^ENV_FILE //p' "$out" >"$env"
  hits="$(env_credential_hits "$env" image-test-github-token image-test-argocd-token image-test-mcp-secret)" || {
    echo "$label: the runtime env file is missing or empty; isolation is not verified"
    return 1
  }
  if [ -n "$hits" ]; then
    echo "$label: credentials in the runtime env file:"
    printf '%s\n' "$hits"
    return 1
  fi
  echo "$label: the runtime env file holds no credential ($(wc -l <"$env") lines)"
}

# Each module's test.sh in the test image, with MOORING_MODULES set to the
# module and its requires. The tests keep HOME and their state in a mktemp
# directory under /tmp, so only the tmpfs mounts are needed.
check_module_tests() {
  local m mods failed=() c
  for m in "${MODULES[@]}"; do
    [ -n "${HAS_TEST[$m]}" ] || {
      echo "$m: no test.sh"
      failed+=("$m")
      continue
    }
    mods="$(with_requires "$m")"
    c="$RUN_ID-module-$m"
    section "module $m (MOORING_MODULES=$mods)"
    if timeout 900 docker run --name "$c" --network none "${POD_ARGS[@]}" "${CHART_ENV[@]}" \
      -e MOORING_MODULES="$mods" --entrypoint bash "$TEST" "/opt/mooring/modules/$m/test.sh"; then
      echo "ok    module $m"
    else
      echo "FAIL  module $m (exit $?)"
      failed+=("$m")
    fi
    docker rm -f "$c" >/dev/null 2>&1 || true
  done
  if [ "${#failed[@]}" -gt 0 ]; then
    echo "failed module tests: ${failed[*]}"
    return 1
  fi
}

# OpenCode over HTTPS beside SSH, wired as a gateway-mode pod with
# modules.opencode.https.enabled: one loopback-only network namespace
# (--network none) shared by a holder container, the agent container of the
# test image (sshd on 127.0.0.1:2223, the real OpenCode server on 4096) and
# the tls-proxy image as the sidecar on 2222 with HTTP_ADDRESS. The holder
# answers as the chart's MCP server on 127.0.0.1:8790, recording the
# Authorization header it gets, and runs the clients: curl with and without
# ALPN, ssh through openssl s_client. Then the MCP Secret is rotated and the
# server restarted over SSH; the new value must reach the MCP server.
check_opencode_https() {
  local ns="$RUN_ID-oc-ns" c="$RUN_ID-oc-agent" tls="$RUN_ID-oc-tls" host=oc.image.test
  local vol etc sec certs mods code i hits
  local old="Bearer image-test-mcp-old" new="Bearer image-test-mcp-new"
  trap 'rc=$?; [ "$rc" -eq 0 ] || { dump_container "'"$c"'"; section "docker logs '"$tls"'"; docker logs "'"$tls"'" 2>&1 | tail -n 50; }' EXIT
  mods="$(order opencode mcp)"
  vol="$(new_volume oc-home)"
  etc="$work/etc-oc"
  sec="$work/secrets-oc"
  certs="$work/oc-tls"
  make_etc "$etc"
  echo '{"mcpServers": {"recorder": {"type": "http", "url": "http://127.0.0.1:8790/mcp", "headers": {"Authorization": "${DOCS_AUTH}"}}}}' >"$etc/mcp/servers.json"
  make_secrets "$sec"
  printf '%s\n' "$old" >"$sec/mcp/DOCS_AUTH"
  mkdir -p "$certs"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 -subj "/CN=$host" \
    -addext "subjectAltName=DNS:$host" -keyout "$certs/tls.key" -out "$certs/tls.crt" 2>/dev/null
  # Throwaway key; the distroless sidecar runs as another uid.
  chmod 0755 "$certs"
  chmod 0644 "$certs/tls.key" "$certs/tls.crt"

  echo "phase 1 from the baked copies (MOORING_MODULES=$mods)"
  docker run --rm --network none "${POD_ARGS[@]}" "${CHART_ENV[@]}" -e MOORING_MODULES="$mods" \
    -v "$vol:/home/agent" --entrypoint mooring-fetch "$TEST"

  echo "the pod: holder with the MCP recorder, agent container, tls sidecar"
  docker run -d --name "$ns" --network none "${POD_ARGS[@]}" --entrypoint python3 "$TEST" -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def answer(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        with open("/tmp/mcp-auth.log", "a") as f:
            f.write((self.headers.get("Authorization") or "-") + "\n")
        self.send_response(401)
        self.send_header("Content-Length", "0")
        self.end_headers()
    do_GET = do_POST = do_DELETE = answer
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", 8790), H).serve_forever()
' >/dev/null
  # CHART_ENV as gateway mode sets it, and the opencode module's env; the model
  # catalog is the one built into the binary, as in modules/opencode/test.sh.
  docker run -d --name "$c" --network "container:$ns" "${POD_ARGS[@]}" \
    -e MOORING_SESSION=image-test -e MOORING_SSHD_LISTEN=127.0.0.1:2223 -e MOORING_SSH_DOMAIN="$host" \
    -e MOORING_FETCH_MIRROR= -e MOORING_KUBERNETES_ACCESS=none -e MOORING_MODULES="$mods" \
    -e MOORING_OPENCODE_PORT=4096 -e MOORING_OPENCODE_HTTPS=true -e OPENCODE_CONFIG=/tmp/mooring/opencode.json \
    -e OPENCODE_DISABLE_MODELS_FETCH=1 \
    -v "$vol:/home/agent" -v "$etc:/etc/mooring:ro" -v "$sec:/var/run/secrets/mooring:ro" "$TEST" >/dev/null
  docker run -d --name "$tls" --network "container:$ns" --read-only --cap-drop ALL --security-opt no-new-privileges \
    -e HTTP_ADDRESS=127.0.0.1:4096 -v "$certs:/tls:ro" "$TLS" >/dev/null

  # The clients in the holder: its own copy of the key, mode 0600.
  docker exec -i "$ns" sh -c 'umask 077; cat >/tmp/id_ed25519' <"$work/id_ed25519"
  docker exec -i "$ns" sh -c 'cat >/tmp/ca.crt' <"$certs/tls.crt"
  # oc <script>: bash in the holder with https <curl options> <path> (the
  # status code) and ssh_tls <command> defined. The password stays inside.
  oc() {
    docker exec -i -e HOST="$host" "$ns" bash -s <<SH
set -euo pipefail
https() {
  local path="\${@: -1}"
  curl -s -m 10 -o /dev/null -w '%{http_code} %{http_version}' --cacert /tmp/ca.crt \
    --resolve "\$HOST:2222:127.0.0.1" "\${@:1:\$#-1}" "https://\$HOST:2222\$path" || true
}
ssh_tls() {
  timeout 60 ssh -n -F /dev/null -i /tmp/id_ed25519 -o BatchMode=yes -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
    -o "ProxyCommand=openssl s_client -quiet -connect 127.0.0.1:2222 -servername \$HOST -verify_hostname \$HOST -CAfile /tmp/ca.crt -verify_return_error" \
    "agent@\$HOST" "\$@"
}
$1
SH
  }

  echo "the server answers at https://$host through the sidecar (at most 120 s)"
  for ((i = 0; ; i++)); do
    code="$(oc 'https /api/info' || true)"
    [ "$code" = "401 1.1" ] && break
    [ "$(docker inspect -f '{{.State.Running}}' "$c")" = true ] || {
      echo "the agent container exited"
      return 1
    }
    [ "$i" -lt 60 ] || {
      echo "no 401 over HTTP/1.1 from the OpenCode server within 120 s (last: $code)"
      return 1
    }
    sleep 2
  done
  echo "ok    HTTPS with ALPN http/1.1 reaches the server, which wants a password"
  code="$(oc 'https --no-alpn /api/info' || true)"
  [ "$code" = "401 1.1" ] || {
    echo "a client without ALPN got $code"
    return 1
  }
  echo "ok    HTTPS without ALPN reaches the server too"

  echo "ssh over the same port: no ALPN, sshd answers, and the server is the managed service"
  code="$(oc 'ssh_tls "opencode service status"' || true)"
  grep -qxF "http://127.0.0.1:4096" <<<"$code" || {
    echo "opencode service status over ssh: $code"
    return 1
  }
  code="$(oc 'pw="$(ssh_tls "opencode service get password")"; [ "${#pw}" -ge 32 ]; https -u "opencode:$pw" /api/info' || true)"
  [ "$code" = "200 1.1" ] || {
    echo "the password read over ssh did not open the API over HTTPS: $code"
    return 1
  }
  code="$(oc 'https -u opencode:wrong /api/info' || true)"
  [ "$code" = "401 1.1" ] || {
    echo "a wrong password got $code"
    return 1
  }
  echo "ok    the password read over ssh opens the API over HTTPS; a wrong one does not"

  # The server connects to its MCP servers at start; asking for their state
  # also does. mcp_seen <value>: the recorder got it after the last MARK
  # line (the whole log before the first).
  mcp_seen() {
    docker exec -i "$ns" sh -c 'v="$(cat)"; tac /tmp/mcp-auth.log 2>/dev/null | sed "/^MARK\$/q" | grep -qxF -- "$v"' <<<"$1"
  }
  wait_mcp() {
    for ((i = 0; i < 45; i++)); do
      oc 'pw="$(ssh_tls "opencode service get password")"; https -u "opencode:$pw" /api/mcp >/dev/null' || true
      mcp_seen "$1" && return 0
      sleep 2
    done
    return 1
  }
  wait_mcp "$old" || {
    echo "the MCP server never got the mounted secret as its Authorization header"
    return 1
  }
  echo "ok    the MCP server got the mounted secret from OpenCode"

  echo "rotate the MCP Secret, stop the service over ssh; session main starts it again"
  printf '%s\n' "$new" >"$sec/mcp/DOCS_AUTH"
  oc 'ssh_tls "opencode service stop"' || true
  # The old server has stopped; session.sh waits 10 s before the new one.
  docker exec "$ns" sh -c 'echo MARK >>/tmp/mcp-auth.log'
  wait_mcp "$new" || {
    echo "the restarted server did not send the rotated secret"
    return 1
  }
  if mcp_seen "$old"; then
    echo "the old secret was still sent after the restart"
    return 1
  fi
  echo "ok    the restarted server sends the rotated secret and not the old one"

  docker exec "$c" cat /tmp/mooring/env >"$work/env-oc"
  hits="$(env_credential_hits "$work/env-oc" "$old" "$new" image-test-github-token image-test-argocd-token)" || {
    echo "the runtime env file is missing or empty; isolation is not verified"
    return 1
  }
  [ -z "$hits" ] || {
    echo "credentials in the runtime env file:"
    printf '%s\n' "$hits"
    return 1
  }
  echo "ok    the runtime env file holds neither MCP secret"
}

# --- driver -----------------------------------------------------------------

PASSED=()
FAILED=()

# run_check <name> <function>: runs the check in a background subshell, so
# `set -e` applies inside it (it would not in an `if`), and records the result.
run_check() {
  local name="$1" rc=0 t0=$SECONDS
  shift
  printf '\n=== CHECK %s\n' "$name"
  "$@" &
  wait "$!" || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '=== PASS %s (%ss)\n' "$name" "$((SECONDS - t0))"
    PASSED+=("$name")
  else
    printf '=== FAIL %s (exit %s, %ss)\n' "$name" "$rc" "$((SECONDS - t0))"
    FAILED+=("$name")
  fi
}

main() {
  local img
  for img in "$PUBLIC" "$TEST" "$TLS"; do
    docker image inspect "$img" >/dev/null 2>&1 || {
      echo "image $img is not in the local Docker daemon; pull or build it first" >&2
      exit 1
    }
  done
  ssh-keygen -q -t ed25519 -N '' -C image-test -f "$work/id_ed25519"
  chmod 0644 "$work/id_ed25519.pub"

  load_modules "$PUBLIC"
  echo "modules: ${MODULES[*]}"
  echo "chart order: $(order "${MODULES[@]}")"

  run_check "public: empty pod (sshd answers, no harness, mooring-status clean)" check_empty_pod
  run_check "public: phase 2 with every module, --network none" check_phase2_public
  run_check "public: tool versions" check_tools
  run_check "public: /opt/mooring read-only" check_opt_readonly
  run_check "public: no claude, OpenCode, Rex or Agent SDK files" check_no_proprietary
  run_check "test: phase 1 from the baked copies and phase 2 with every module, --network none" check_phase2_test
  run_check "test: Claude Code, OpenCode and Claude Code again on one home, shared MCP" check_client_switch
  run_check "test: OpenCode over HTTPS beside SSH through the tls sidecar, MCP secret rotation" check_opencode_https
  run_check "test: each module's test.sh" check_module_tests

  printf '\n=== SUMMARY: %s passed, %s failed\n' "${#PASSED[@]}" "${#FAILED[@]}"
  local n
  for n in "${FAILED[@]}"; do
    echo "FAILED: $n"
  done
  [ "${#FAILED[@]}" -eq 0 ]
}

main
