{{/*
Names and labels. Every resource is named mooring-<session>.
*/}}
{{- define "mooring.fullname" -}}
{{- $name := printf "mooring-%s" (required "session is required" .Values.session) -}}
{{- include "mooring.checkStatefulSetName" $name -}}
{{- $name -}}
{{- end -}}

{{/*
mooring.checkStatefulSetName: the name of a StatefulSet may have at most 52
characters. The controller labels each pod with the revision
<name>-<10-character hash>, and a label value has at most 63. A longer name
is accepted by the API server and then no pod is ever created. Sessions and
workers share this budget.
*/}}
{{- define "mooring.checkStatefulSetName" -}}
{{- if gt (len .) 52 -}}
{{- fail (printf "%s has %d characters; a StatefulSet name may have at most 52, because the pod's revision label is <name>-<hash> and a label value has at most 63. Use a shorter session (at most 44 characters) or worker name; to keep an existing home volume set persistence.existingClaim to its name" . (len .)) -}}
{{- end -}}
{{- end -}}

{{/* The ServiceAccount the pod runs as: an existing one, or mooring-<session>. */}}
{{- define "mooring.serviceAccountName" -}}
{{- if .Values.rbac.serviceAccountName -}}
{{- if .Values.rbac.create -}}
{{- fail "rbac.serviceAccountName names an existing ServiceAccount; set rbac.create: false with it" -}}
{{- end -}}
{{- .Values.rbac.serviceAccountName -}}
{{- else -}}
{{- include "mooring.fullname" . -}}
{{- end -}}
{{- end -}}

{{- define "mooring.selectorLabels" -}}
app.kubernetes.io/name: agent-mooring
app.kubernetes.io/instance: {{ include "mooring.fullname" . }}
{{- end -}}

{{/*
Labels of what belongs to the session besides its own pod: a worker or the
activator. Take (dict "root" $ "instance" <name> "component" <kind>). The
session's own pod keeps the labels above, which its selector cannot change.
*/}}
{{- define "mooring.componentSelectorLabels" -}}
app.kubernetes.io/name: agent-mooring
app.kubernetes.io/instance: {{ .instance }}
{{- end -}}

{{- define "mooring.componentLabels" -}}
{{ include "mooring.componentSelectorLabels" . }}
app.kubernetes.io/component: {{ .component }}
app.kubernetes.io/part-of: {{ include "mooring.fullname" .root }}
app.kubernetes.io/version: {{ .root.Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version | replace "+" "_" }}
{{- end -}}

{{/* Selects every worker pod of the session. */}}
{{- define "mooring.workerPodLabels" -}}
app.kubernetes.io/name: agent-mooring
app.kubernetes.io/component: worker
app.kubernetes.io/part-of: {{ include "mooring.fullname" . }}
{{- end -}}

{{/*
mooring.workers: the workers as a JSON list of {name, fullname, host}; empty
without workers.names. A worker is mooring-<session>-<name>, reached at
<name>.<ingress.domain>. The render fails outside gateway mode, because a
sleeping worker is woken by the server name of a TLS connection, and on a
name that is taken.
*/}}
{{- define "mooring.workers" -}}
{{- $root := . -}}
{{- $names := .Values.workers.names | default list -}}
{{- $out := list -}}
{{- if $names -}}
{{- if ne .Values.ingress.mode "gateway" -}}
{{- fail "workers.names needs ingress.mode: gateway; a worker is woken by the server name of its TLS connection" -}}
{{- end -}}
{{- if ne (len (uniq $names)) (len $names) -}}
{{- fail "workers.names lists a name twice" -}}
{{- end -}}
{{- range $n := $names -}}
{{- if or (eq $n $root.Values.session) (eq $n "activator") -}}
{{- fail (printf "workers.names: %q is taken; a worker may not be named like the session or \"activator\"" $n) -}}
{{- end -}}
{{- include "mooring.checkStatefulSetName" (printf "%s-%s" (include "mooring.fullname" $root) $n) -}}
{{- $out = append $out (dict "name" $n "fullname" (printf "%s-%s" (include "mooring.fullname" $root) $n) "host" (printf "%s.%s" $n $root.Values.ingress.domain)) -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{- define "mooring.activatorName" -}}
{{- printf "%s-activator" (include "mooring.fullname" .) -}}
{{- end -}}

{{/*
mooring.workerKeySecret: the Secret with the private key the session logs in
to its workers with, as a JSON {name, key}. Like a module's Secret: with
externalSecrets the chart creates mooring-<session>-workers with the key
`id_ed25519`; with existingSecret it is workers.ssh.secret.name (default
mooring-<session>-workers) and workers.ssh.secret.key.
*/}}
{{- define "mooring.workerKeySecret" -}}
{{- $default := printf "%s-workers" (include "mooring.fullname" .) -}}
{{- $s := .Values.workers.ssh.secret -}}
{{- if eq .Values.secrets.source "externalSecrets" -}}
{{- dict "name" $default "key" "id_ed25519" | toJson -}}
{{- else -}}
{{- dict "name" ($s.name | default $default) "key" ($s.key | default "id_ed25519") | toJson -}}
{{- end -}}
{{- end -}}

{{- define "mooring.labels" -}}
{{ include "mooring.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
{{- end -}}

{{/*
mooring.image: repository@digest when a digest is set, else repository:tag,
the tag defaulting to the chart's appVersion. Takes (list $root $imageValues).
*/}}
{{- define "mooring.image" -}}
{{- $root := index . 0 -}}
{{- $img := index . 1 -}}
{{- if $img.digest -}}
{{ $img.repository }}@{{ $img.digest }}
{{- else -}}
{{ $img.repository }}:{{ $img.tag | default $root.Chart.AppVersion }}
{{- end -}}
{{- end -}}

{{- define "mooring.claimName" -}}
{{- .Values.persistence.existingClaim | default (include "mooring.fullname" .) -}}
{{- end -}}

{{- define "mooring.tlsSecretName" -}}
{{- if eq .Values.tls.source "existingSecret" -}}
{{- .Values.tls.existingSecret -}}
{{- else -}}
{{- printf "%s-tls" (include "mooring.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/* <session>.<ingress.domain> in gateway mode, else empty. */}}
{{- define "mooring.sshHost" -}}
{{- if eq .Values.ingress.mode "gateway" -}}
{{- printf "%s.%s" .Values.session .Values.ingress.domain -}}
{{- end -}}
{{- end -}}

{{/* sshd's host:port. Loopback behind the tls sidecar in gateway mode. */}}
{{- define "mooring.sshdListen" -}}
{{- if eq .Values.ingress.mode "gateway" -}}127.0.0.1:2223{{- else -}}0.0.0.0:2222{{- end -}}
{{- end -}}

{{/*
mooring.moduleSecret: the Secret a module fragment mounts, as a JSON
{name, key}. Called from a fragment with the fragment's context (.Name,
.Module, .Values). With externalSecrets the chart's ExternalSecret creates
mooring-<session>-<module> with key `token`; with existingSecret the user's
Secret is modules.<name>.secret.name (default mooring-<session>-<module>) and
its key modules.<name>.secret.key.
*/}}
{{- define "mooring.moduleSecret" -}}
{{- $default := printf "mooring-%s-%s" .Values.session .Name -}}
{{- $s := .Module.secret | default dict -}}
{{- if eq .Values.secrets.source "externalSecrets" -}}
{{- dict "name" $default "key" "token" | toJson -}}
{{- else -}}
{{- dict "name" ($s.name | default $default) "key" ($s.key | default "token") | toJson -}}
{{- end -}}
{{- end -}}

{{/*
mooring.modules: loads, renders and merges the fragment of every enabled
module (contract C2). Each fragment is chart file modules/<name>.yaml,
rendered with tpl in a context holding .Values, .Release, .Chart,
.Capabilities, .Files, .Template, .Name (the module name) and .Module (its
values), then parsed with fromYaml. Returns JSON, see mooring.mergeFragments.
*/}}
{{- define "mooring.modules" -}}
{{- $root := . -}}
{{- $frags := dict -}}
{{- range $name := keys .Values.modules | sortAlpha -}}
{{- $mod := index $root.Values.modules $name -}}
{{- if $mod.enabled -}}
{{- $path := printf "modules/%s.yaml" $name -}}
{{- $src := $root.Files.Get $path -}}
{{- if not $src -}}
{{- fail (printf "modules.%s: the chart has no fragment %s" $name $path) -}}
{{- end -}}
{{- $ctx := dict "Values" $root.Values "Release" $root.Release "Chart" $root.Chart "Capabilities" $root.Capabilities "Files" $root.Files "Template" $root.Template "Name" $name "Module" $mod -}}
{{- $frag := tpl $src $ctx | fromYaml -}}
{{- if hasKey $frag "Error" -}}
{{- fail (printf "modules.%s: fragment %s is not valid YAML: %s" $name $path $frag.Error) -}}
{{- end -}}
{{- $_ := set $frags $name $frag -}}
{{- end -}}
{{- end -}}
{{- include "mooring.mergeFragments" $frags -}}
{{- end -}}

{{/*
mooring.mergeFragments: takes a map of module name to rendered fragment and
returns JSON with
  order       enabled modules, each after its requires, otherwise by name
  fragments   the fragments, by name
  fetch       true when any fragment has fetch: true
  background  true when any fragment has background: true
  env         merged env map
  envOwner    env or exportEnv name to the module that sets or exports it
  egress      list of {host, ports}
  files       list of {module, path, mode, content}
  secrets     list of {module, name, key, path}
  backgroundSecrets  sorted names of the modules whose secrets the background
              sidecar mounts, from each fragment's backgroundSecrets
  settings    deep-merged Claude Code managed settings (name order, later wins)
  http        {module, port} of the one module with an http key, else absent
  containerPorts  list of {module, name, port}: ports of the agent container,
              from each fragment's containerPorts
  ciliumEgress  raw Cilium egress rules
It fails on an unknown kind, a missing required module, two harnesses, two
modules with an http key, an env name set by two modules or by a module
and the chart, a containerPorts entry whose name or port another module or
sshd (2222, 2223) already uses, and a backgroundSecrets entry in a fragment without
background: true or naming a module that is not enabled.
*/}}
{{/*
mooring.reservedEnv: JSON list of the env names the chart or the image sets,
which neither a module fragment nor extraEnv may set.
*/}}
{{- define "mooring.reservedEnv" -}}
{{- list "MOORING_SESSION" "MOORING_MODULES" "MOORING_SSHD_LISTEN" "MOORING_SSH_DOMAIN" "MOORING_FETCH_MIRROR" "MOORING_KUBERNETES_ACCESS" "MOORING_TOKEN_DIR" "MOORING_STATE_VERSION" "MOORING_ACTIVATOR" "MOORING_WORKERS" "MOORING_WORKER" "XDG_RUNTIME_DIR" "HOME" "PATH" | toJson -}}
{{- end -}}

{{/*
mooring.checkPodMeta: podLabels and podAnnotations may add to what the chart
puts on the pod, never replace it: a repeated key is a duplicate YAML key at
best and a changed selector or checksum at worst.
*/}}
{{- define "mooring.checkPodMeta" -}}
{{- $labels := list "app.kubernetes.io/name" "app.kubernetes.io/instance" "app.kubernetes.io/component" "app.kubernetes.io/part-of" "app.kubernetes.io/version" "app.kubernetes.io/managed-by" "helm.sh/chart" -}}
{{- range $k, $_ := .Values.podLabels | default dict -}}
{{- if has $k $labels -}}
{{- fail (printf "podLabels sets %s, which the chart sets" $k) -}}
{{- end -}}
{{- end -}}
{{- range $k, $_ := .Values.podAnnotations | default dict -}}
{{- if eq $k "checksum/config" -}}
{{- fail "podAnnotations sets checksum/config, which the chart sets" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "mooring.mergeFragments" -}}
{{- $frags := . -}}
{{- $names := keys $frags | sortAlpha -}}
{{- $kinds := list "harness" "plugin" "integration" "runtime" -}}
{{- $reserved := include "mooring.reservedEnv" . | fromJsonArray -}}
{{- $harnesses := list -}}
{{- $envOwner := dict -}}
{{- $out := dict "fetch" false "background" false "env" dict "egress" list "files" list "secrets" list "backgroundSecrets" list "settings" dict "ciliumEgress" list "containerPorts" list -}}
{{- range $name := $names -}}
{{- $f := index $frags $name -}}
{{- if not (has ($f.kind | default "") $kinds) -}}
{{- fail (printf "modules.%s: the fragment's kind must be one of %s, got %q" $name (join ", " $kinds) ($f.kind | default "")) -}}
{{- end -}}
{{- if eq $f.kind "harness" -}}
{{- $harnesses = append $harnesses $name -}}
{{- end -}}
{{- if $f.fetch -}}{{- $_ := set $out "fetch" true -}}{{- end -}}
{{- if $f.background -}}{{- $_ := set $out "background" true -}}{{- end -}}
{{- range $k, $v := $f.env | default dict -}}
{{- if has $k $reserved -}}
{{- fail (printf "modules.%s sets env %s, which the chart sets" $name $k) -}}
{{- end -}}
{{- if hasKey $envOwner $k -}}
{{- fail (printf "env %s is set by modules.%s and modules.%s" $k (index $envOwner $k) $name) -}}
{{- end -}}
{{- $_ := set $envOwner $k $name -}}
{{- $_ := set $out.env $k (toString $v) -}}
{{- end -}}
{{- /* exportEnv: names the module exports at run time, subject to the same rules as env. */ -}}
{{- range $k := $f.exportEnv | default list -}}
{{- if or (has $k $reserved) (hasPrefix "MOORING_" $k) -}}
{{- fail (printf "modules.%s exports env %s, which the chart sets" $name $k) -}}
{{- end -}}
{{- if hasKey $envOwner $k -}}
{{- fail (printf "env %s is set by modules.%s and modules.%s" $k (index $envOwner $k) $name) -}}
{{- end -}}
{{- $_ := set $envOwner $k $name -}}
{{- end -}}
{{- range $e := $f.egress | default list -}}
{{- $_ := set $out "egress" (append $out.egress (dict "host" $e.host "ports" ($e.ports | default (list 443)))) -}}
{{- end -}}
{{- range $file := $f.files | default list -}}
{{- if or (hasPrefix "/" $file.path) (contains ".." $file.path) -}}
{{- fail (printf "modules.%s: file path %q must be relative to /etc/mooring/%s/" $name $file.path $name) -}}
{{- end -}}
{{- $_ := set $out "files" (append $out.files (dict "module" $name "path" $file.path "mode" ($file.mode | default 420) "content" ($file.content | default ""))) -}}
{{- end -}}
{{- range $s := $f.secrets | default list -}}
{{- $_ := set $out "secrets" (append $out.secrets (dict "module" $name "name" $s.name "key" $s.key "path" ($s.path | default "token"))) -}}
{{- end -}}
{{- range $b := $f.backgroundSecrets | default list -}}
{{- if not $f.background -}}
{{- fail (printf "modules.%s: backgroundSecrets needs background: true in the fragment" $name) -}}
{{- end -}}
{{- $_ := set $out "backgroundSecrets" (append $out.backgroundSecrets $b | uniq | sortAlpha) -}}
{{- end -}}
{{- with $f.settings -}}
{{- $_ := mergeOverwrite $out.settings (deepCopy .) -}}
{{- end -}}
{{- range $r := $f.ciliumEgress | default list -}}
{{- $_ := set $out "ciliumEgress" (append $out.ciliumEgress $r) -}}
{{- end -}}
{{- range $p := $f.containerPorts | default list -}}
{{- if or (has (int $p.port) (list 2222 2223)) (eq $p.name "ssh") -}}
{{- fail (printf "modules.%s: containerPorts %s %d is used by sshd or the tls sidecar" $name $p.name (int $p.port)) -}}
{{- end -}}
{{- range $o := $out.containerPorts -}}
{{- if or (eq $o.name $p.name) (eq (int $o.port) (int $p.port)) -}}
{{- fail (printf "modules.%s and modules.%s both open container port %s %d" $o.module $name $p.name (int $p.port)) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $out "containerPorts" (append $out.containerPorts (dict "module" $name "name" $p.name "port" (int $p.port))) -}}
{{- end -}}
{{- with $f.http -}}
{{- if hasKey $out "http" -}}
{{- fail (printf "modules.%s and modules.%s both serve HTTP through the tls sidecar; only one may" $out.http.module $name) -}}
{{- end -}}
{{- $_ := set $out "http" (dict "module" $name "port" (int .port)) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $out "envOwner" $envOwner -}}
{{- if gt (len $harnesses) 1 -}}
{{- fail (printf "at most one harness module may be enabled; enabled: %s" (join ", " $harnesses)) -}}
{{- end -}}
{{- /* Resolve the virtual dependency before sorting, just like a named one. */ -}}
{{- range $name := $names -}}
{{- $f := index $frags $name -}}
{{- $deps := list -}}
{{- range $r := $f.requires | default list -}}
{{- if eq $r "harness" -}}
{{- if not $harnesses -}}{{- fail (printf "modules.%s requires a harness; enable one harness module" $name) -}}{{- end -}}
{{- $r = first $harnesses -}}
{{- else if not (hasKey $frags $r) -}}
{{- fail (printf "modules.%s requires modules.%s; set modules.%s.enabled: true" $name $r $r) -}}
{{- end -}}
{{- $deps = append $deps $r -}}
{{- end -}}
{{- $_ := set $f "requires" $deps -}}
{{- range $b := $f.backgroundSecrets | default list -}}
{{- if not (hasKey $frags $b) -}}
{{- fail (printf "modules.%s: backgroundSecrets names modules.%s, which is not enabled" $name $b) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $order := list -}}
{{- range $i := until (len $names) -}}
{{- $picked := "" -}}
{{- range $n := $names -}}
{{- if and (not $picked) (not (has $n $order)) -}}
{{- $ready := true -}}
{{- range $r := (index $frags $n).requires | default list -}}
{{- if not (has $r $order) -}}{{- $ready = false -}}{{- end -}}
{{- end -}}
{{- if $ready -}}{{- $picked = $n -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $picked -}}
{{- fail (printf "the requires of modules %s form a cycle" (join ", " (without $names $order))) -}}
{{- end -}}
{{- $order = append $order $picked -}}
{{- end -}}
{{- $_ := set $out "order" $order -}}
{{- $_ := set $out "fragments" $frags -}}
{{- toJson $out -}}
{{- end -}}

{{/*
mooring.env: the container env of fetch, background and agent (contract C3):
the chart's variables, the merged module env by name, then extraEnv.
Kubernetes uses the last entry of a name, so extraEnv may not set a reserved
name or any MOORING_ name: those are the chart's and the modules', and the
image reads some of them as test hooks. Takes (list $root $modules) and,
for a worker, its name as a third item: a worker is the session
<session>-<name> at <name>.<ingress.domain>.
*/}}
{{- define "mooring.env" -}}
{{- $root := index . 0 -}}
{{- $m := index . 1 -}}
{{- $worker := "" -}}
{{- if gt (len .) 2 -}}
{{- $worker = index . 2 -}}
{{- end -}}
{{- $workers := include "mooring.workers" $root | fromJsonArray -}}
{{- $hosts := list -}}
{{- range $w := $workers -}}
{{- $hosts = append $hosts $w.host -}}
{{- end -}}
{{- $reserved := include "mooring.reservedEnv" . | fromJsonArray -}}
{{- $seen := dict -}}
{{- range $e := $root.Values.extraEnv | default list -}}
{{- if hasKey $seen $e.name -}}
{{- fail (printf "extraEnv sets %s twice" $e.name) -}}
{{- end -}}
{{- $_ := set $seen $e.name true -}}
{{- if hasKey $m.envOwner $e.name -}}
{{- fail (printf "extraEnv sets %s, which modules.%s sets or exports; change the module's setting instead" $e.name (index $m.envOwner $e.name)) -}}
{{- end -}}
{{- if has $e.name $reserved -}}
{{- fail (printf "extraEnv sets %s, which the chart sets" $e.name) -}}
{{- end -}}
{{- if hasPrefix "MOORING_" $e.name -}}
{{- fail (printf "extraEnv sets %s; MOORING_ names are reserved for the chart and its modules" $e.name) -}}
{{- end -}}
{{- end -}}
- name: MOORING_SESSION
  value: {{ ternary (printf "%s-%s" $root.Values.session $worker) $root.Values.session (ne $worker "") | quote }}
- name: MOORING_MODULES
  value: {{ join " " $m.order | quote }}
- name: MOORING_SSHD_LISTEN
  value: {{ include "mooring.sshdListen" $root | quote }}
- name: MOORING_SSH_DOMAIN
  value: {{ ternary (printf "%s.%s" $worker $root.Values.ingress.domain) (include "mooring.sshHost" $root) (ne $worker "") | quote }}
- name: MOORING_FETCH_MIRROR
  value: {{ $root.Values.fetch.mirror | quote }}
- name: MOORING_KUBERNETES_ACCESS
  value: {{ $root.Values.rbac.access | quote }}
{{- if $workers }}
- name: MOORING_ACTIVATOR
  value: {{ include "mooring.activatorName" $root | quote }}
{{- if $worker }}
- name: MOORING_WORKER
  value: {{ $worker | quote }}
{{- else }}
- name: MOORING_WORKERS
  value: {{ join " " $hosts | quote }}
{{- end }}
{{- end }}
{{- range $k := keys $m.env | sortAlpha }}
- name: {{ $k }}
  value: {{ index $m.env $k | quote }}
{{- end }}
{{- with $root.Values.extraEnv }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/* mooring.sortPorts: a list of ports, unique and sorted numerically, as JSON. */}}
{{- define "mooring.sortPorts" -}}
{{- $padded := list -}}
{{- range $p := . -}}
{{- $padded = append $padded (printf "%05d" (int $p)) -}}
{{- end -}}
{{- $out := list -}}
{{- range $p := uniq $padded | sortAlpha -}}
{{- $out = append $out (atoi $p) -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
mooring.egress: the merged module egress plus extraEgress as JSON, a map of
host to its sorted, unique TCP ports. Takes (list $root $modules).
*/}}
{{- define "mooring.egress" -}}
{{- $root := index . 0 -}}
{{- $m := index . 1 -}}
{{- $hosts := dict -}}
{{- range $e := concat $m.egress ($root.Values.extraEgress | default list) -}}
{{- $ports := concat (index $hosts $e.host | default list) ($e.ports | default (list 443)) -}}
{{- $_ := set $hosts $e.host (include "mooring.sortPorts" $ports | fromJsonArray) -}}
{{- end -}}
{{- toJson $hosts -}}
{{- end -}}

{{/*
mooring.egressPorts: JSON list of every port in mooring.egress, sorted.
Takes (list $root $modules).
*/}}
{{- define "mooring.egressPorts" -}}
{{- $ports := list -}}
{{- range $h, $ps := include "mooring.egress" . | fromJson -}}
{{- $ports = concat $ports $ps -}}
{{- end -}}
{{- include "mooring.sortPorts" $ports -}}
{{- end -}}

{{/* ConfigMap key of a module file: <module>.<path with / replaced by .>. */}}
{{- define "mooring.fileKey" -}}
{{- printf "%s.%s" .module (replace "/" "." .path) -}}
{{- end -}}

{{/*
mooring.files: the ConfigMap items mounted at /etc/mooring: ssh/authorized_keys
and every module file under <module>/<path>. Takes (list $modules $key),
$key being the ConfigMap key of the pod's authorized keys.
*/}}
{{- define "mooring.files" -}}
- key: {{ index . 1 }}
  path: ssh/authorized_keys
{{- range $f := (index . 0).files }}
- key: {{ include "mooring.fileKey" $f }}
  path: {{ printf "%s/%s" $f.module $f.path }}
  mode: {{ int $f.mode }}
{{- end }}
{{- end -}}

{{/*
mooring.secretVolumes / mooring.secretMounts: one projected volume per module
with secrets, mounted at /var/run/secrets/mooring/<module>/. Each secret
becomes the file named by its path (default `token`), whatever its key in
the Secret is. No subPath, so the kubelet updates the files when a Secret
changes and the token wrappers read them per call. Take the merged modules.
*/}}
{{- define "mooring.secretVolumes" -}}
{{- $by := dict -}}
{{- range $s := .secrets -}}
{{- $_ := set $by $s.module (append (index $by $s.module | default list) $s) -}}
{{- end -}}
{{- range $mod := keys $by | sortAlpha }}
- name: secrets-{{ $mod }}
  projected:
    # 0440: group-readable through fsGroup 1000.
    defaultMode: 288
    sources:
      {{- range $s := index $by $mod }}
      - secret:
          name: {{ $s.name }}
          items:
            - key: {{ $s.key }}
              path: {{ $s.path }}
      {{- end }}
{{- end }}
{{- end -}}

{{- define "mooring.secretMounts" -}}
{{- $mods := list -}}
{{- range $s := .secrets -}}
{{- $mods = append $mods $s.module -}}
{{- end -}}
{{- range $mod := uniq $mods | sortAlpha }}
- name: secrets-{{ $mod }}
  mountPath: /var/run/secrets/mooring/{{ $mod }}
  readOnly: true
{{- end }}
{{- end -}}

{{/* mooring.settings: the merged managed settings as JSON; empty when no module contributes any. */}}
{{- define "mooring.settings" -}}
{{- with .settings -}}
{{- toPrettyJson . -}}
{{- end -}}
{{- end -}}

{{- define "mooring.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
capabilities:
  drop:
    - ALL
{{- end -}}

{{/* GitHub hosts for git over HTTPS and SSH, the API, raw content and GHCR; shared by the github, repos and skills fragments. */}}
{{- define "mooring.githubEgress" -}}
- host: github.com
  ports: [443, 22]
- host: api.github.com
  ports: [443]
- host: "*.githubusercontent.com"
  ports: [443]
- host: ghcr.io
  ports: [443]
- host: pkg-containers.githubusercontent.com
  ports: [443]
{{- end -}}

{{/*
Volume mounts of the fetch init container: the home volume it downloads into
and /tmp for its status files and keyring. No module token, no config.
*/}}
{{- define "mooring.fetchVolumeMounts" -}}
- name: home
  mountPath: /home/agent
- name: tmp
  mountPath: /tmp
{{- end -}}

{{/*
The ServiceAccount token as a projected volume, mounted only into the agent
container when rbac.access is not none, at the path and with the files
(token, ca.crt, namespace) of the kubelet's automount, so in-cluster clients
work unchanged. The pod itself sets automountServiceAccountToken: false.
*/}}
{{- define "mooring.serviceAccountVolume" -}}
- name: serviceaccount-token
  projected:
    defaultMode: 420
    sources:
      - serviceAccountToken:
          path: token
          expirationSeconds: 3607
      - configMap:
          name: kube-root-ca.crt
          items:
            - key: ca.crt
              path: ca.crt
      - downwardAPI:
          items:
            - path: namespace
              fieldRef:
                apiVersion: v1
                fieldPath: metadata.namespace
{{- end -}}

{{- define "mooring.serviceAccountMount" -}}
- name: serviceaccount-token
  mountPath: /var/run/secrets/kubernetes.io/serviceaccount
  readOnly: true
{{- end -}}

{{/*
Volume mounts of the agent container, and through
mooring.backgroundVolumeMounts of the background sidecar. Takes the merged
modules.
*/}}
{{- define "mooring.agentVolumeMounts" -}}
- name: home
  mountPath: /home/agent
- name: tmp
  mountPath: /tmp
- name: run
  mountPath: /run/mooring
- name: config
  mountPath: /etc/mooring
  readOnly: true
{{- if include "mooring.settings" . }}
- name: managed
  mountPath: /etc/claude-code
  readOnly: true
{{- end }}
{{- include "mooring.secretMounts" . }}
{{- end -}}

{{/*
Volume mounts of the background sidecar: the agent's, but only the module
secrets named by a fragment's backgroundSecrets. Phase 3 clones and calls
the GitHub API; it needs no Argo CD, MCP or other token. Takes the merged
modules.
*/}}
{{- define "mooring.backgroundVolumeMounts" -}}
{{- $keep := list -}}
{{- range $s := .secrets -}}
{{- if has $s.module $.backgroundSecrets -}}
{{- $keep = append $keep $s -}}
{{- end -}}
{{- end -}}
{{- $m := deepCopy . -}}
{{- $_ := set $m "secrets" $keep -}}
{{- include "mooring.agentVolumeMounts" $m -}}
{{- end -}}
