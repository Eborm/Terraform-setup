# Kubernetes Networking

## Overview

The cluster uses Cilium for pod networking, MetalLB for LAN
LoadBalancer IP advertisement and Traefik for ingress routing.

The main ingress IP is:

`192.168.68.190`

## Cilium

Cilium is installed through Helm in `kube-system`.

Configured chart version: `1.20.2`.

### Configuration

| Setting | Value |
|---|---|
| IPAM mode | kubernetes |
| kube-proxy replacement | true |
| Kubernetes API host | localhost |
| Kubernetes API port | 7445 |
| Operator replicas | 2 |
| Envoy | Disabled |
| Hubble | Disabled |
| BPF host legacy routing | Enabled |
| cgroup auto mount | Disabled |

Talos assigns PodCIDRs to Kubernetes nodes. Cilium uses Kubernetes
IPAM to obtain those addresses.

Cilium connects to the Talos KubePrism endpoint at `localhost:7445`.

The Cilium configuration disables kube-proxy replacement
compatibility concerns by explicitly enabling Cilium's
kube-proxy replacement.

The Cilium agent capability list is customized for Talos. It does
not request `SYS_MODULE`.

Hubble is currently disabled and can be considered as a separate
observability enhancement later.

Cilium Envoy is disabled because Traefik provides ingress.

## MetalLB

MetalLB runs in `metallb-system`.

Configured chart version: `0.16.1`.

The cluster uses native Layer 2 mode.

FRR and FRR-K8s are disabled.

### IPAddressPool

The local Helm configuration creates an IPAddressPool named
`ingress`.

Configured address:

`192.168.68.190/32`

Automatic assignment is disabled:

`autoAssign: false`

This avoids assigning the ingress IP to arbitrary LoadBalancer
services.

Services must explicitly request the address.

A second pool, `minecraft`, holds one address for the Minecraft server
(`minecraft_ip` in `main.tf`, `service_ips` in the `metallb` module). The router forwards TCP
25565, TCP and UDP 19132 and UDP 24454 to it. No other machine may use the address:
two owners on the LAN break both.

### L2Advertisement

Each pool has an L2Advertisement with the same name, which advertises it on
the local network.

### Traefik LoadBalancer

Traefik requests the configured address using:

`metallb.io/loadBalancerIPs`

The Traefik service type is `LoadBalancer` and uses
`externalTrafficPolicy: Local`.

## Traefik

Traefik is the ingress controller and runs in the `traefik`
namespace.

Configured Helm chart version: `41.6.0`.

The deployment has two replicas.

The ingress class is enabled and configured as the default class.

The Kubernetes CRD and Ingress providers are enabled.
The Kubernetes Gateway provider and GatewayClass are disabled.

### Entry points

| Entry point | Container port | External port |
|---|---:|---:|
| web | 8000 | 80 |
| websecure | 8443 | 443 |

HTTP traffic on `web` is permanently redirected to HTTPS.

The `websecure` entrypoint enables TLS.

### Forwarded headers

Traefik trusts forwarded headers only from the Cloudflare IP
ranges configured in `services/traefik/main.tf`.

The configured list contains Cloudflare IPv4 and IPv6 ranges.

The list is hard-coded in Terraform and should be reviewed
periodically against Cloudflare's published ranges.

### Middleware chain

The HTTPS entrypoint applies:

1. `cloudflare-only`
2. `crowdsec-bouncer`

This is the global middleware chain. Individual Ingress resources
do not need to repeat these middleware references.

`coraza-waf-global` is not global: it is a chain of an in-flight cap
and the Coraza plugin. Every Ingress must attach it itself with this
annotation:

```hcl
"traefik.ingress.kubernetes.io/router.middlewares" = "traefik_coraza-waf-global@kubernetescrd"
```

The `traefik_` prefix (with an underscore) comes from the CRD
provider's `safeNaming`. A hyphen (`traefik-coraza-...`) does not
resolve and breaks the router.

See [security.md](security.md#coraza-waf) for why, and for the routes
that skip Coraza.

### Access logs

Access logs are enabled in JSON format.

Headers are dropped by default, with `User-Agent` and
`Content-Type` retained.

CrowdSec agents read the Traefik access logs.

### TLS

Traefik uses the default TLS certificate Secret:

`bramwesel-me-tls`

The certificate is managed by cert-manager.

The requested names are:

- `bramwesel.me`
- `*.bramwesel.me`

## DNS

The `bramwesel.me` zone is on Cloudflare. Terraform does not create
its DNS records; they are managed by hand in the Cloudflare dashboard.

There is no wildcard record. Each public app has its own CNAME to the
apex `bramwesel.me`, with the proxy on (orange cloud):

| Hostname | App |
|---|---|
| `grafana.bramwesel.me` | Grafana |
| `immich.bramwesel.me` | Immich |
| `navidrome.bramwesel.me` | Navidrome |
| `ntfy.bramwesel.me` | ntfy |
| `downtify.bramwesel.me` | Downtify |

Adding a public app therefore needs a DNS step: add a proxied CNAME for
its hostname to `bramwesel.me`. Never make it DNS-only (grey cloud).
Traefik's `cloudflare-only` allow-list answers 403 to any request that
does not come through Cloudflare, so a DNS-only record breaks the app.

Minecraft uses another domain: an A record with the home address, in the
DNS of the domain's registrar (Namecheap). The name is only in
`secrets.auto.tfvars` (`minecraft_hostname`), because this repository is
public and scanners collect Minecraft addresses. Never write it here. It does
not go through Cloudflare, whose proxy only carries HTTP. When the home
address changes, this record must change too.

Tailnet-only apps (n8n, CouchDB, Infisical) are reached through
Tailscale on `tail1e7df1.ts.net` and need no record in this zone.

The test app uses `whoami.bramwesel.me`. If it is ever enabled
(`enable_test_app`), it needs a proxied CNAME like the others.

### Certificates

cert-manager uses the Cloudflare API token for DNS-01 validation. It
creates and removes the `_acme-challenge.bramwesel.me` TXT record
itself and needs no other records. The certificate covers
`bramwesel.me` and `*.bramwesel.me`, so a new hostname needs no
certificate change, and removing the wildcard DNS record did not affect
it. The zone has no CAA record; if one is added, it must allow
`letsencrypt.org`.


