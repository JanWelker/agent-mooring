# Connect to a session

The [quick start](../README.md#quick-start) uses `kubectl port-forward`.
If you want to connect without cluster credentials, give SSH a LoadBalancer
address or route it through an existing Gateway. All three modes use the
`agent` account and a key from `ssh.authorizedKeys`. Give each key as one
line; a value with a line break is rejected.

| `ingress.mode` | Use it when | What you need |
| --- | --- | --- |
| [`none`](#port-forward) (default) | You have `kubectl` access | Permission to port-forward to the pod |
| [`loadBalancer`](#loadbalancer) | You want a dedicated address for SSH | A cluster that provisions LoadBalancer Services |
| [`gateway`](#gateway) | You share port 443 across sessions or want [workers](workers.md) | A Gateway with TLS passthrough, DNS, a certificate and OpenSSL on the client |

```mermaid
flowchart TB
  accTitle: How SSH reaches the session pod
  accDescr: Port forwarding and a LoadBalancer reach sshd on port 2222. A Gateway passes TLS to the pod's sidecar, which forwards SSH to loopback port 2223.
  client["SSH client"]
  client -->|none| pf["kubectl<br/>port-forward"]
  client -->|loadBalancer| lb["LoadBalancer<br/>TCP 2222"]
  client -->|gateway| gw["OpenSSL to<br/>Gateway :443"]
  pf --> direct["sshd :2222"]
  lb --> direct
  gw -->|TLS passthrough| tls["Pod TLS sidecar<br/>TCP 2222"]
  tls --> local["sshd<br/>127.0.0.1:2223"]
  direct --> shell["mooring-shell"]
  local --> shell
```

## Apply a change

The examples use the `demo` release and session. Merge **one** mode into
your existing `values.yaml`. After a change, run the commands below.
To stay on a specific chart version, add `--version <version>` to `helm upgrade`.

```bash
helm upgrade demo oci://ghcr.io/janwelker/charts/agent-mooring -f values.yaml
kubectl rollout status statefulset/mooring-demo
```

To see the connection instructions for an installed release, run
`helm get notes demo`.

## Port forward

Leave `ingress.mode` at `none`. The Service stays inside the cluster.
Run this in one terminal and leave it open:

```bash
kubectl port-forward pod/mooring-demo-0 2222:2222
```

In a second terminal:

```bash
ssh -p 2222 agent@localhost
```

If local port 2222 is taken, use `2224:2222` and `ssh -p 2224 agent@localhost`.
Restart the forward whenever the pod is replaced.

SSH remembers the key for `[localhost]:2222`. If you reuse the port for
another session and get a host key warning, verify the new fingerprint
before changing `known_hosts`. For the default [host keys](security.md#ssh-host-keys),
you can check the Ed25519 fingerprint through Kubernetes:

```bash
kubectl exec mooring-demo-0 -c agent -- ssh-keygen -lf /home/agent/.ssh/host/ssh_host_ed25519_key.pub
```

## LoadBalancer

Replace the example CIDR with your client or VPN's public address range.
An empty `sourceRanges` admits all sources. The chart applies a nonempty
list to the Service and to the [network policy](security.md#network-policy).

```yaml
ingress:
  mode: loadBalancer
  loadBalancer:
    sourceRanges: ["203.0.113.42/32"]
```

[Apply the change](#apply-a-change), then wait for `EXTERNAL-IP` to show
an address or hostname. Use it in place of `lb.example.com`:

```bash
kubectl get service mooring-demo
ssh -p 2222 agent@lb.example.com
```

## Gateway

The Gateway reads the server name (SNI) in the TLS handshake. It forwards
the encrypted stream to the pod, where the `tls` sidecar ends TLS. A plain
SSH client sends no TLS handshake, so it needs the `ProxyCommand` below.

1. Check that your Gateway controller supports `gateway.networking.k8s.io/v1`
   `TLSRoute`. The listener must pass TLS through on port 443 and accept
   routes from the release namespace.
2. Point `demo.ssh.example.com` at the Gateway. Use your own domain, Gateway,
   listener and issuer names in these values:

   ```yaml
   ingress:
     mode: gateway
     domain: ssh.example.com
     gateway:
       name: apps-gateway
       namespace: kube-system
       sectionName: ssh
   tls:
     source: certManager
     certManager:
       issuerRef:
         name: letsencrypt-prod
         kind: ClusterIssuer
   ```

   If you already have a `kubernetes.io/tls` Secret in the release namespace
   that covers the host, replace the `tls` block with:

   ```yaml
   tls:
     source: existingSecret
     existingSecret: ssh-wildcard
   ```

3. [Apply the change](#apply-a-change). Check that the route's parent
   reports `Accepted=True` and `ResolvedRefs=True`. With cert-manager,
   also check that the Certificate `mooring-demo-tls` is Ready.

   ```bash
   kubectl describe tlsroute mooring-demo
   kubectl logs mooring-demo-0 -c tls
   ```

   If the pod is waiting for the TLS Secret, run
   `kubectl describe certificate mooring-demo-tls` for cert-manager or
   `kubectl describe secret ssh-wildcard` for the existing Secret.

4. Add this entry to `~/.ssh/config` on your workstation. OpenSSL checks the
   certificate chain and hostname. SSH still checks the pod's host key.

   ```sshconfig
   Host demo.ssh.example.com
     User agent
     ProxyCommand openssl s_client -quiet -verify_return_error -verify_hostname %h -servername %h -connect %h:443
   ```

   ```bash
   ssh demo.ssh.example.com mooring-status
   ssh demo.ssh.example.com
   ```

## After login

An SSH command such as `mooring-status` runs without attaching to a terminal.
An interactive login opens a shell or attaches to the harness in tmux. With
[Rex](../modules/rex/README.md), it prints the attach command and opens a shell.

For [OpenCode](../modules/opencode/README.md#connect), use the same SSH route
with `-L 4096:127.0.0.1:4096`. Gateway mode also supports a
[direct HTTPS URL](../modules/opencode/README.md#a-direct-url). That option
lets anyone who can reach the Gateway try the server's password. Review
[OpenCode security](security.md#the-opencode-server) before enabling it.
