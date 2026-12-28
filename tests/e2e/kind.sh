#!/usr/bin/env bash
# shellcheck disable=SC2016 # commands run in the pod are single-quoted
# End-to-end test on a kind cluster, run by `make e2e`:
#
#   tests/e2e/kind.sh <agent-image> <tls-image>
#
# The images are references in the local Docker daemon, a tag or
# repo@sha256:...; each is re-tagged to a local name, loaded into the node
# and used with pullPolicy Never.
#
# Install 1 (CUJ 1): default values; the pod becomes Ready with only the
#   agent container; SSH through `kubectl port-forward` with a generated key;
#   mooring-status is clean, the CLIs are on PATH, no harness runs.
# Install 2 (CUJ 4): claude-code from a fake download server (fetch.mirror,
#   a throwaway signing key); the fetch verifies, Claude Code's stand-in is
#   linked and runs in tmux session main. Then the served binary of a second
#   version is replaced without a new manifest and the release moves to that
#   version: the fetch init container fails with the checksum message and
#   the pod stays in Init.
# Install 3: gateway mode with tls.source existingSecret and a certificate
#   from a throwaway CA; `openssl s_client` through port-forward reaches the
#   tls sidecar on 2222 and gets sshd's banner, ssh runs over it; the GitHub
#   token Secret is rotated and the token wrappers follow without a restart.
#
# Install 3 also has one worker: created awake (its StatefulSet has no
#   `replicas`, so Kubernetes starts it with one), put to sleep when idle,
#   woken by a TLS connection for its host through the activator, kept awake
#   by an open connection, held by POST /hold, and neither woken nor stopped
#   by `helm upgrade`; its home volume keeps a marker. The chart allows no
#   idle timeout under 300 s, so the test sets the activator's
#   ACTIVATOR_IDLE_TIMEOUT to 20 s with `kubectl set env` after each install.
#
# Needs an enforcing CNI or a real Gateway, so not tested here: network
# policies (kindnet does not enforce them; the chart renders the default
# `kubernetes` type and it is applied), a Gateway routing the TLSRoute (a
# schema-less TLSRoute CRD stands in and the activator is reached by
# port-forward), cert-manager, ExternalSecrets and OpenCode over HTTPS (the
# public image fetches OpenCode; tests/image/run.sh runs it behind the
# tls-proxy image, see CONTRIBUTING.md).
#
# Each install is one check; every check runs even after a failure, prints
# its steps, and on failure the pods' describe, logs (all containers,
# previous runs too), events and status files. Exit 1 when a check failed,
# 2 on bad usage. KEEP=1 keeps the cluster and the work directory (with the
# kubeconfig). KIND_NODE_IMAGE overrides the node image of kind-config.yaml.
set -euo pipefail

usage() {
  echo "usage: tests/e2e/kind.sh <agent-image> <tls-image>" >&2
  exit 2
}
[ "$#" -eq 2 ] && [ -n "$1" ] && [ -n "$2" ] || usage
AGENT_REF="$1"
TLS_REF="$2"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
chart="$root/chart/agent-mooring"
KEEP="${KEEP:-0}"
CLUSTER="${KIND_CLUSTER_NAME:-mooring-e2e}"
NS=mooring-e2e
AGENT_REPO=mooring-e2e/agent
TLS_REPO=mooring-e2e/tls-proxy
LOCAL_TAG=local
V1=1.0.0-e2e
V2=1.0.1-e2e
MIRROR="http://fake-downloads.$NS.svc.cluster.local:8080"
GW_HOST=gw.e2e.test
WORKER=w1
WORKER_HOST=$WORKER.e2e.test

work="$(mktemp -d)"
export KUBECONFIG="$work/kubeconfig"
cluster_created=false

kill_port_forwards() {
  local pid
  [ -f "$work/pids" ] || return 0
  while IFS= read -r pid; do
    kill "$pid" 2>/dev/null || true
  done <"$work/pids"
  : >"$work/pids"
}

cleanup() {
  local rc=$?
  kill_port_forwards
  if [ "$KEEP" = 1 ]; then
    echo "KEEP=1: cluster $CLUSTER and $work are kept; export KUBECONFIG=$KUBECONFIG"
    exit "$rc"
  fi
  if [ "$cluster_created" = true ]; then
    kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT

step() {
  printf -- '-- %s\n' "$*"
}

section() {
  printf '\n--- %s\n' "$*"
}

k() {
  kubectl -n "$NS" "$@"
}

# diagnose <label selector>: everything about the selected pods, for a
# failed check.
diagnose() {
  local sel="$1" pod c
  section "pods, services, PVCs ($sel)"
  k get pods,svc,pvc,statefulsets,deployments -o wide 2>&1 || true
  for pod in $(k get pods -l "$sel" -o name 2>/dev/null); do
    section "kubectl describe $pod"
    k describe "$pod" 2>&1 | tail -n 120 || true
    # One container at a time: --all-containers stops at the first container
    # that has no log yet, which hides a failing init container.
    for c in $(k get "$pod" -o jsonpath='{.spec.initContainers[*].name} {.spec.containers[*].name}' 2>/dev/null); do
      section "kubectl logs $pod -c $c"
      k logs "$pod" -c "$c" --tail=300 2>&1 || true
      section "kubectl logs $pod -c $c --previous"
      k logs "$pod" -c "$c" --previous --tail=100 2>&1 || true
    done
    if [ "$(k get "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="agent")].ready}' 2>/dev/null)" = true ]; then
      section "mooring-status and status files in $pod"
      k exec "${pod#pod/}" -c agent -- bash -c 'mooring-status; for f in /tmp/mooring/status/*.json; do [ -e "$f" ] && { echo "$f:"; cat "$f"; }; done' 2>&1 || true
    fi
  done
  section "events"
  k get events --sort-by=.lastTimestamp 2>&1 | tail -n 60 || true
  local f
  for f in "$work"/pf-*.log; do
    [ -e "$f" ] || continue
    section "port-forward log ${f##*/}"
    cat "$f"
  done
}

# wait_ready <pod> <seconds>: until the pod exists and is Ready.
wait_ready() {
  local pod="$1" deadline=$((SECONDS + $2)) left
  step "waiting for pod $pod to become Ready (at most ${2}s)"
  until k get pod "$pod" >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$deadline" ] || {
      echo "pod $pod was not created within ${2}s"
      return 1
    }
    sleep 2
  done
  left=$((deadline - SECONDS))
  [ "$left" -gt 0 ] || left=1
  k wait --for=condition=Ready "pod/$pod" --timeout="${left}s"
}

# port_forward <pod> <port> [target]: forwards a free local port to the pod's
# port, or to the target (svc/<name>); sets PF_PORT.
port_forward() {
  local pod="$1" port="$2" target="${3:-pod/$1}" log="$work/pf-${1//\//-}-$2.log" i
  PF_PORT=""
  k port-forward "$target" ":$port" >"$log" 2>&1 &
  echo "$!" >>"$work/pids"
  for ((i = 0; i < 30; i++)); do
    PF_PORT="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) .*/\1/p' "$log" | sed -n 1p)"
    [ -z "$PF_PORT" ] || break
    sleep 1
  done
  [ -n "$PF_PORT" ] || {
    echo "kubectl port-forward to $pod:$port did not start:"
    cat "$log"
    return 1
  }
  step "port-forward 127.0.0.1:$PF_PORT -> $pod:$port"
}

SSH_OPTS=()
ssh_opts_init() {
  SSH_OPTS=(-F /dev/null -i "$work/id_ed25519" -o BatchMode=yes
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
    -o ConnectTimeout=15 -o LogLevel=ERROR)
}

# ssh_pf <port> <command>: ssh to sshd through a port-forward.
ssh_pf() {
  local port="$1"
  shift
  timeout 60 ssh "${SSH_OPTS[@]}" -p "$port" agent@127.0.0.1 "$@"
}

# ssh_tls_to <host> <port> <command>: ssh through a port-forward to a TLS
# listener, with openssl s_client as the transport and <host> as the server
# name (the session's host, or a worker's: the activator routes by it).
ssh_tls_to() {
  local host="$1" port="$2"
  shift 2
  timeout 60 ssh "${SSH_OPTS[@]}" \
    -o "ProxyCommand=openssl s_client -quiet -connect 127.0.0.1:$port -servername $host -verify_hostname $host -CAfile $work/ca.crt -verify_return_error" \
    "agent@$host" "$@"
}

# ssh_tls <port> <command>: the same to the session's host.
ssh_tls() {
  local port="$1"
  shift
  ssh_tls_to "$GW_HOST" "$port" "$@"
}

# install <session> <values file> [helm flags...]: helm upgrade --install,
# no wait.
install() {
  step "helm upgrade --install $1"
  helm upgrade --install "$1" "$chart" -n "$NS" -f "$2" --timeout 5m "${@:3}"
}

# install_extra_key <session> <values file>: install with the e2e-extra-key
# post-renderer (tests/e2e/extra-key), which gives the fetch init container
# MOORING_CLAUDE_CODE_EXTRA_KEY from ConfigMap fake-downloads-key. The chart
# refuses MOORING_ names in extraEnv, so the test hook cannot come from values.
install_extra_key() {
  mkdir -p "$work/helm-plugins"
  rm -rf "$work/helm-plugins/e2e-extra-key"
  cp -R "$here/extra-key" "$work/helm-plugins/e2e-extra-key"
  HELM_PLUGINS="$work/helm-plugins" install "$1" "$2" \
    --post-renderer e2e-extra-key --post-renderer-args fake-downloads-key --post-renderer-args key.asc
}

# values_common <session>: the values every install shares.
values_common() {
  cat <<YAML
session: $1
ssh:
  authorizedKeys:
    - "$(tr -d '\n' <"$work/id_ed25519.pub")"
image:
  repository: $AGENT_REPO
  tag: $LOCAL_TAG
  digest: ""
  pullPolicy: Never
YAML
}

# Smaller requests than the defaults, so the installs fit on one runner.
values_small() {
  cat <<'YAML'
resources:
  agent:
    requests: {cpu: 100m, memory: 256Mi}
    limits: {memory: 2Gi}
YAML
}

# --- install 1: default values ------------------------------------------------

check_plain() {
  local s=plain pod=mooring-plain-0 out names
  trap 'rc=$?; [ "$rc" -eq 0 ] || diagnose app.kubernetes.io/instance=mooring-plain; kill_port_forwards' EXIT
  values_common "$s" >"$work/values-$s.yaml"
  install "$s" "$work/values-$s.yaml"
  wait_ready "$pod" 300

  step "the pod has the agent container only (no fetch, background or tls)"
  names="$(k get pod "$pod" -o json | jq -c '[(.spec.initContainers // [])[].name, .spec.containers[].name]')"
  echo "containers: $names"
  [ "$names" = '["agent"]' ]

  port_forward "$pod" 2222
  step "ssh: mooring-status"
  out="$(ssh_pf "$PF_PORT" mooring-status)" || {
    printf '%s\n' "$out"
    echo "mooring-status failed"
    return 1
  }
  printf '%s\n' "$out"
  if grep -qi failed <<<"$out"; then
    echo "mooring-status lists a failure"
    return 1
  fi
  step "ssh: the CLIs are on PATH, claude and rex are not"
  ssh_pf "$PF_PORT" 'set -e; for t in kubectl helm argocd cilium bao gh git jq; do command -v "$t"; done; ! command -v claude; ! command -v rex'
  step "ssh: no harness runs (no tmux session main, no claude process)"
  ssh_pf "$PF_PORT" '! tmux has-session -t main 2>/dev/null && ! pgrep -a claude'
}

# --- install 2: claude-code from the fake download server ------------------------

# fetch_logs <pod>: the fetch init container's log, of the last finished run
# when the current one has not logged yet.
fetch_logs() {
  local out
  out="$(k logs "$1" -c fetch 2>/dev/null || true)"
  if ! grep -q 'error' <<<"$out"; then
    out="$out"$'\n'"$(k logs "$1" -c fetch --previous 2>/dev/null || true)"
  fi
  printf '%s\n' "$out"
}

check_claude() {
  local s=claude pod=mooring-claude-0 fpr platform out i json ver code phase ready agent_state deadline
  trap 'rc=$?; [ "$rc" -eq 0 ] || diagnose app.kubernetes.io/instance=mooring-claude; [ "$rc" -eq 0 ] || diagnose app.kubernetes.io/name=fake-downloads; kill_port_forwards' EXIT
  case "$(docker info -f '{{.Architecture}}')" in
    x86_64 | amd64) platform=linux-x64 ;;
    aarch64 | arm64) platform=linux-arm64 ;;
    *)
      echo "unsupported architecture $(docker info -f '{{.Architecture}}')"
      return 1
      ;;
  esac

  step "fake download server: $V1 and $V2, signed with a throwaway key"
  "$here/make-fake-downloads.sh" "$work/fake" "$V1" "$V2"
  fpr="$(cat "$work/fake/fingerprint")"
  k apply -f "$work/fake/downloads.json" -f "$work/fake/key.json" -f "$here/fake-downloads.yaml"
  k rollout status deploy/fake-downloads --timeout=180s

  values_claude() {
    values_common "$s"
    values_small
    cat <<YAML
fetch:
  mirror: "$MIRROR"
extraEgress:
  - host: fake-downloads.$NS.svc.cluster.local
    ports: [8080]
modules:
  claude-code:
    enabled: true
    version: "$1"
    signingKeyFingerprint: "$fpr"
YAML
  }

  values_claude "$V1" >"$work/values-$s.yaml"
  install_extra_key "$s" "$work/values-$s.yaml"
  wait_ready "$pod" 420

  step "the fetch init container downloaded from the mirror and verified $V1"
  out="$(k logs "$pod" -c fetch)"
  printf '%s\n' "$out"
  grep -qF "download $MIRROR/claude-code-releases/$V1/manifest.json" <<<"$out"
  grep -qF "download $MIRROR/claude-code-releases/$V1/$platform/claude" <<<"$out"
  grep -qF "$V1 verified" <<<"$out"

  step "claude is the fetched stand-in"
  # A login shell: the container PATH holds the system directories only, and
  # profile.d adds ~/.local/bin after them.
  out="$(k exec "$pod" -c agent -- bash -lc 'claude --version')"
  echo "claude --version: $out"
  grep -qF "$V1 (Claude Code e2e stub)" <<<"$out"
  [ "$(k exec "$pod" -c agent -- readlink /home/agent/.local/share/mooring/fetch/claude-code/current)" = "$V1" ]

  step "mooring-status is clean"
  k exec "$pod" -c agent -- mooring-status

  step "session main runs in tmux (at most 90 s)"
  for ((i = 0; ; i++)); do
    k exec "$pod" -c agent -- tmux has-session -t main 2>/dev/null && break
    [ "$i" -lt 45 ] || {
      echo "no tmux session main"
      return 1
    }
    sleep 2
  done
  k exec "$pod" -c agent -- tmux list-sessions

  port_forward "$pod" 2222
  step "ssh: claude --version"
  ssh_pf "$PF_PORT" 'claude --version'
  kill_port_forwards

  step "replace the served $V2 binary, keep its manifest, move the release to $V2"
  "$here/make-fake-downloads.sh" --replace-binary "$work/fake" "$V2"
  k apply -f "$work/fake/downloads.json"
  # A new pod mounts the new ConfigMap at once; the running one would wait
  # for the kubelet's sync.
  k rollout restart deploy/fake-downloads
  k rollout status deploy/fake-downloads --timeout=180s
  values_claude "$V2" >"$work/values-$s.yaml"
  install_extra_key "$s" "$work/values-$s.yaml"

  step "waiting for the new pod's fetch init container to fail (at most 300 s)"
  deadline=$((SECONDS + 300))
  while :; do
    json="$(k get pod "$pod" -o json 2>/dev/null || echo '{}')"
    ver="$(jq -r '[(.spec.initContainers // [])[] | select(.name == "fetch") | .env[]? | select(.name == "MOORING_CLAUDE_CODE_VERSION") | .value][0] // ""' <<<"$json")"
    code="$(jq -r '[(.status.initContainerStatuses // [])[] | select(.name == "fetch") | (.state.terminated.exitCode // .lastState.terminated.exitCode // empty)][0] // ""' <<<"$json")"
    if [ "$ver" = "$V2" ] && [ -n "$code" ] && [ "$code" != 0 ]; then
      echo "fetch exited $code"
      break
    fi
    [ "$SECONDS" -lt "$deadline" ] || {
      echo "the fetch of $V2 did not fail within 300 s (version '$ver', exit '$code')"
      return 1
    }
    sleep 3
  done

  step "the fetch log names the module, the URL and the reason"
  out="$(fetch_logs "$pod")"
  printf '%s\n' "$out"
  grep -q 'claude-code' <<<"$out"
  grep -qF "claude-code-releases/$V2/$platform/claude" <<<"$out"
  grep -q 'sha256 mismatch' <<<"$out"
  if grep -qF "$V2 verified" <<<"$out"; then
    echo "the replaced binary was verified"
    return 1
  fi

  step "the pod stays in Init and never becomes Ready (watched for 45 s)"
  for ((i = 0; i < 9; i++)); do
    json="$(k get pod "$pod" -o json)"
    phase="$(jq -r '.status.phase' <<<"$json")"
    ready="$(jq -r '[(.status.conditions // [])[] | select(.type == "Ready") | .status][0] // "unknown"' <<<"$json")"
    agent_state="$(jq -r '[(.status.containerStatuses // [])[] | select(.name == "agent") | (.state | keys[0])][0] // "none"' <<<"$json")"
    echo "phase $phase, Ready $ready, agent container $agent_state"
    [ "$phase" = Pending ] && [ "$ready" != True ] && [ "$agent_state" != running ] || {
      echo "the pod left Init"
      return 1
    }
    sleep 5
  done
  k get pod "$pod"
  out="$(k get pod "$pod" --no-headers | awk '{ print $3 }')"
  [[ "$out" == Init:* ]] || {
    echo "the pod status is $out, not Init:..."
    return 1
  }
  section "kubectl describe pod $pod (the fetch init container is failing)"
  k describe pod "$pod" | sed -n '/^Init Containers:/,/^Containers:/p'
}

# gateway_values <session>: values of the gateway install, with one worker.
gateway_values() {
  values_common "$1"
  values_small
  cat <<YAML
ingress:
  mode: gateway
  domain: e2e.test
  gateway:
    name: e2e-gateway
tls:
  source: existingSecret
  existingSecret: mooring-e2e-tls
  image:
    repository: $TLS_REPO
    tag: $LOCAL_TAG
    digest: ""
    pullPolicy: Never
workers:
  names: [$WORKER]
  idleTimeout: 300
  wakeTimeout: 240
modules:
  github:
    enabled: true
YAML
}

# --- install 3: gateway mode with an existing TLS Secret ----------------------

check_gateway() {
  local s=gw pod=mooring-gw-0 out i tok_a tok_b deadline names
  trap 'rc=$?; [ "$rc" -eq 0 ] || diagnose app.kubernetes.io/instance=mooring-gw; kill_port_forwards' EXIT
  tok_a="e2e-token-a-$RANDOM$RANDOM"
  tok_b="e2e-token-b-$RANDOM$RANDOM"

  step "throwaway CA and a certificate for $GW_HOST and the worker $WORKER_HOST"
  cat >"$work/ca.cnf" <<'CNF'
[req]
distinguished_name = dn
prompt = no
[dn]
CN = agent-mooring e2e CA
[ca]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
CNF
  printf 'subjectAltName = DNS:%s,DNS:%s\nextendedKeyUsage = serverAuth\nbasicConstraints = CA:FALSE\n' "$GW_HOST" "$WORKER_HOST" >"$work/tls.ext"
  openssl req -x509 -config "$work/ca.cnf" -extensions ca -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -nodes -days 2 -keyout "$work/ca.key" -out "$work/ca.crt" 2>&1
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$GW_HOST" \
    -keyout "$work/tls.key" -out "$work/tls.csr" 2>&1
  openssl x509 -req -in "$work/tls.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" -CAcreateserial \
    -days 2 -extfile "$work/tls.ext" -out "$work/tls.crt" 2>&1
  k create secret tls mooring-e2e-tls --cert "$work/tls.crt" --key "$work/tls.key" --dry-run=client -o yaml | k apply -f -

  step "a TLSRoute CRD without schema (no Gateway API implementation runs here)"
  kubectl apply -f - <<'YAML'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: tlsroutes.gateway.networking.k8s.io
  annotations:
    # The API server refuses a CRD in a *.k8s.io group without it.
    api-approved.kubernetes.io: https://github.com/kubernetes-sigs/gateway-api/pull/3328
spec:
  group: gateway.networking.k8s.io
  scope: Namespaced
  names:
    kind: TLSRoute
    listKind: TLSRouteList
    plural: tlsroutes
    singular: tlsroute
  versions:
    - name: v1
      served: true
      storage: true
      schema:
        openAPIV3Schema:
          type: object
          x-kubernetes-preserve-unknown-fields: true
YAML
  kubectl wait --for=condition=Established crd/tlsroutes.gateway.networking.k8s.io --timeout=60s

  step "GitHub token Secret mooring-gw-github with token A"
  k create secret generic mooring-gw-github --from-literal=token="$tok_a" --dry-run=client -o yaml | k apply -f -

  gateway_values "$s" >"$work/values-$s.yaml"
  install "$s" "$work/values-$s.yaml"
  wait_ready "$pod" 300
  names="$(k get pod "$pod" -o json | jq -c '[(.spec.initContainers // [])[].name, .spec.containers[].name]')"
  echo "containers: $names"
  k get tlsroute "mooring-$s" -o yaml

  port_forward "$pod" 2222
  step "openssl s_client: the tls sidecar's certificate verifies for $GW_HOST and sshd answers behind it"
  out="$({ sleep 5; } | timeout 30 openssl s_client -connect "127.0.0.1:$PF_PORT" -servername "$GW_HOST" \
    -verify_hostname "$GW_HOST" -CAfile "$work/ca.crt" -verify_return_error 2>&1 || true)"
  printf '%s\n' "$out" | grep -E 'subject=|issuer=|Verify return code|Protocol|^SSH-' || true
  grep -q 'Verify return code: 0 (ok)' <<<"$out" || {
    printf '%s\n' "$out"
    echo "the certificate did not verify"
    return 1
  }
  grep -q '^SSH-2\.0-' <<<"$out" || {
    printf '%s\n' "$out"
    echo "no SSH banner behind TLS"
    return 1
  }

  step "plain TCP to 2222 gets no SSH banner (only TLS is served)"
  out="$(timeout 10 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1"; IFS= read -r -t 5 l <&3; printf "%s" "$l"' _ "$PF_PORT" 2>/dev/null || true)"
  if [[ "$out" == SSH-* ]]; then
    echo "sshd answered without TLS: $out"
    return 1
  fi

  step "ssh over TLS: mooring-token github and the gh wrapper see token A"
  out="$(ssh_tls "$PF_PORT" 'mooring-token github')"
  [ "$out" = "$tok_a" ] || {
    echo "mooring-token github printed '$out'"
    return 1
  }
  # MOORING_REAL_GH=printenv: the wrapper runs `printenv GH_TOKEN` instead of
  # gh, so the check needs no GitHub.
  out="$(ssh_tls "$PF_PORT" 'MOORING_REAL_GH=printenv gh GH_TOKEN')"
  [ "$out" = "$tok_a" ] || {
    echo "the gh wrapper passed GH_TOKEN='$out'"
    return 1
  }
  step "gh auth status (shown, not checked: the token is not a real one)"
  ssh_tls "$PF_PORT" 'timeout 30 gh auth status 2>&1' || true

  step "rotate the Secret to token B; wait for the kubelet to update the file (at most 240 s)"
  k create secret generic mooring-gw-github --from-literal=token="$tok_b" --dry-run=client -o yaml | k apply -f -
  deadline=$((SECONDS + 240))
  while :; do
    out="$(k exec "$pod" -c agent -- mooring-token github 2>/dev/null || true)"
    [ "$out" != "$tok_b" ] || break
    [ "$SECONDS" -lt "$deadline" ] || {
      echo "the token file still holds '$out' after 240 s"
      return 1
    }
    sleep 5
  done
  echo "token B arrived after $((SECONDS - deadline + 240)) s"
  step "ssh over TLS: the gh wrapper sees token B without a restart"
  out="$(ssh_tls "$PF_PORT" 'MOORING_REAL_GH=printenv gh GH_TOKEN')"
  [ "$out" = "$tok_b" ] || {
    echo "the gh wrapper passed GH_TOKEN='$out'"
    return 1
  }
  [ "$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[?(@.name=="agent")].restartCount}')" = 0 ]
  gateway_workers "$s"
}

# --- install 3, continued: a worker woken, held, idle and upgraded --------------

# worker_replicas: the replicas of the worker's StatefulSet.
worker_replicas() {
  k get sts "mooring-gw-$WORKER" -o jsonpath='{.spec.replicas}'
}

# wait_replicas <n> <seconds>
wait_replicas() {
  local deadline=$((SECONDS + $2))
  until [ "$(worker_replicas)" = "$1" ]; do
    [ "$SECONDS" -lt "$deadline" ] || {
      echo "the worker still has $(worker_replicas) replica(s), wanted $1, after ${2}s"
      return 1
    }
    sleep 3
  done
}

# open_worker_connection <port>: a TLS connection to the activator for the
# worker's host, kept open in the background until close_worker_connection;
# returns when sshd's banner has arrived, that is, after the wake. Output in
# $work/worker-conn.out.
open_worker_connection() {
  local port="$1" i
  : >"$work/worker-conn.out"
  timeout 600 openssl s_client -quiet -ign_eof -connect "127.0.0.1:$port" -servername "$WORKER_HOST" \
    -verify_hostname "$WORKER_HOST" -CAfile "$work/ca.crt" -verify_return_error </dev/null >"$work/worker-conn.out" 2>&1 &
  echo "$!" >>"$work/pids"
  for ((i = 0; i < 100; i++)); do
    grep -q '^SSH-2\.0-' "$work/worker-conn.out" && return 0
    sleep 3
  done
  cat "$work/worker-conn.out"
  echo "no SSH banner from the worker within 300 s"
  return 1
}

close_worker_connection() {
  kill_port_forwards
}

# short_idle <session>: the activator with a 20 s idle timeout instead of
# the chart's minimum of 300 s, rolled out. A later helm upgrade may set it
# back, so it follows every install.
short_idle() {
  k set env "deploy/mooring-$1-activator" ACTIVATOR_IDLE_TIMEOUT=20
  k rollout status "deploy/mooring-$1-activator" --timeout=180s
}

# gateway_workers <session>: the worker starts awake and is put to sleep
# when idle, is woken by a connection for its host (through the activator,
# as the Gateway would pass it on), is not stopped while a connection is
# open, can be held, and a helm upgrade neither wakes it nor puts it to
# sleep nor loses its home.
gateway_workers() {
  local s="$1" code
  step "worker $WORKER is created with one replica (no replicas in the chart; Kubernetes defaults to 1)"
  [ "$(worker_replicas)" = 1 ]

  step "the activator puts it to sleep when idle (20 s, checked every 30 s; at most 150 s)"
  short_idle "$s"
  wait_replicas 0 150
  # A pod that is gone already may make `kubectl wait` complain.
  k wait --for=delete "pod/mooring-$s-$WORKER-0" --timeout=120s || ! k get pod "mooring-$s-$WORKER-0"
  # The activator logs the hold name, the host's first label.
  k logs "deploy/mooring-$s-activator" | grep -F "$WORKER: idle for 20s, scaled to zero"

  step "a TLS connection for $WORKER_HOST wakes it (at most 300 s)"
  port_forward "mooring-$s-activator" 2222 "svc/mooring-$s-activator"
  open_worker_connection "$PF_PORT"
  [ "$(worker_replicas)" = 1 ]
  k wait --for=condition=Ready "pod/mooring-$s-$WORKER-0" --timeout=120s
  # With -verify_return_error, a bad certificate fails before the SSH banner.
  k logs "deploy/mooring-$s-activator" | grep -F "$WORKER: woken"

  step "ssh to the worker through the activator: its own session name, a marker in its home"
  [ "$(ssh_tls_to "$WORKER_HOST" "$PF_PORT" 'bash -lc "printf %s \"\$MOORING_WORKER\""')" = "$WORKER" ]
  ssh_tls_to "$WORKER_HOST" "$PF_PORT" 'touch ~/e2e-marker'

  step "the hold port: a known worker answers 204, an unknown one 404"
  port_forward "mooring-$s-activator" 8080 "svc/mooring-$s-activator"
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$PF_PORT/hold/$WORKER")"
  [ "$code" = 204 ] || {
    echo "POST /hold/$WORKER answered $code"
    return 1
  }
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$PF_PORT/hold/nobody")"
  [ "$code" = 404 ] || {
    echo "POST /hold/nobody answered $code"
    return 1
  }

  step "an open connection keeps the worker awake past the idle timeout (70 s, two checks)"
  sleep 70
  [ "$(worker_replicas)" = 1 ]
  grep -q '^SSH-2\.0-' "$work/worker-conn.out"

  step "helm upgrade while awake keeps the worker at one replica"
  install "$s" "$work/values-$s.yaml"
  k rollout status "deploy/mooring-$s-activator" --timeout=180s
  [ "$(worker_replicas)" = 1 ]

  step "no connection and no hold: the activator puts the worker to sleep (at most 150 s)"
  close_worker_connection
  short_idle "$s"
  wait_replicas 0 150

  step "helm upgrade while asleep does not wake it"
  install "$s" "$work/values-$s.yaml"
  k rollout status "deploy/mooring-$s-activator" --timeout=180s
  sleep 10
  [ "$(worker_replicas)" = 0 ]

  step "a new connection wakes it again with its home intact"
  port_forward "mooring-$s-activator" 2222 "svc/mooring-$s-activator"
  open_worker_connection "$PF_PORT"
  k wait --for=condition=Ready "pod/mooring-$s-$WORKER-0" --timeout=120s
  ssh_tls_to "$WORKER_HOST" "$PF_PORT" 'test -e ~/e2e-marker'
  close_worker_connection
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

preflight() {
  local t missing=()
  for t in docker kind kubectl helm jq yq openssl ssh ssh-keygen gpg gpgconf sha256sum timeout; do
    command -v "$t" >/dev/null || missing+=("$t")
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    echo "missing commands: ${missing[*]}" >&2
    exit 1
  fi
  for t in "$AGENT_REF" "$TLS_REF"; do
    docker image inspect "$t" >/dev/null 2>&1 || {
      echo "image $t is not in the local Docker daemon; build or pull it first" >&2
      exit 1
    }
  done
  echo "kind $(kind version)"
  kubectl version --client 2>&1 | sed -n 1p
  helm version --short
}

create_cluster() {
  local -a args=(--name "$CLUSTER" --config "$here/kind-config.yaml" --kubeconfig "$KUBECONFIG" --wait 180s)
  [ -z "${KIND_NODE_IMAGE:-}" ] || args+=(--image "$KIND_NODE_IMAGE")
  if grep -qx "$CLUSTER" < <(kind get clusters 2>/dev/null); then
    echo "deleting the existing cluster $CLUSTER"
    kind delete cluster --name "$CLUSTER"
  fi
  cluster_created=true
  if ! kind create cluster "${args[@]}"; then
    echo "kind create cluster failed" >&2
    docker ps -a >&2 || true
    docker logs "$CLUSTER-control-plane" 2>&1 | tail -n 100 >&2 || true
    exit 1
  fi
  kubectl version
  kubectl get nodes -o wide
}

# load_image <reference> <repository>: re-tags the image to
# <repository>:local and loads it into the node. `kind load` needs a
# name:tag; a repo@sha256 reference loads by the new name.
load_image() {
  echo "loading $1 as $2:$LOCAL_TAG"
  docker tag "$1" "$2:$LOCAL_TAG"
  kind load docker-image --name "$CLUSTER" "$2:$LOCAL_TAG"
}

main() {
  preflight
  : >"$work/pids"
  ssh-keygen -q -t ed25519 -N '' -C e2e -f "$work/id_ed25519"
  ssh_opts_init
  create_cluster
  load_image "$AGENT_REF" "$AGENT_REPO"
  load_image "$TLS_REF" "$TLS_REPO"
  kubectl create namespace "$NS"

  run_check "install 1: default values, Ready, SSH through port-forward, mooring-status clean" check_plain
  run_check "install 2: claude-code fetched from a fake mirror; a replaced binary keeps the pod in Init" check_claude
  run_check "install 3: gateway mode, TLS sidecar, token rotation" check_gateway

  printf '\n=== SUMMARY: %s passed, %s failed\n' "${#PASSED[@]}" "${#FAILED[@]}"
  local n
  for n in "${FAILED[@]}"; do
    echo "FAILED: $n"
  done
  [ "${#FAILED[@]}" -eq 0 ]
}

main
