#!/usr/bin/env bash
# render.sh <configmap> <key>: reads the rendered manifests on stdin and adds
# MOORING_CLAUDE_CODE_EXTRA_KEY from that ConfigMap key to the env of the
# StatefulSet's fetch init container. Run by Helm as the e2e-extra-key
# post-renderer; see plugin.yaml.
set -euo pipefail

[ "$#" -eq 2 ] || {
  echo "usage: render.sh <configmap> <key>" >&2
  exit 2
}
CM="$1" KEY="$2" yq '
  (select(.kind == "StatefulSet") | .spec.template.spec.initContainers[] | select(.name == "fetch") | .env) +=
    [{"name": "MOORING_CLAUDE_CODE_EXTRA_KEY", "valueFrom": {"configMapKeyRef": {"name": strenv(CM), "key": strenv(KEY)}}}]
'
