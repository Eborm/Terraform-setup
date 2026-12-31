# Cluster Security

## Overview

Security is implemented through several layers:

- Talos Linux as the Kubernetes operating system.
- Kubernetes Pod Security Admission labels.
- Cilium networking.
- Cloudflare source IP filtering.
- TLS certificates through cert-manager.
- CrowdSec threat decisions.
- Coraza WAF.
- Kubernetes Secrets.
- Restricted application container security contexts.

## cert-manager

cert-manager runs in the `cert-manager` namespace.

Configured chart version: `1.21.2`.

The Helm release installs cert-manager CRDs.

### Cloudflare DNS-01

A Kubernetes Secret named `cloudflare-api-token` contains the
Cloudflare API token.

Terraform provisions this Secret through the write-only
`data_wo` attribute.

The Secret is used by two ClusterIssuers:

| ClusterIssuer | ACME server |
|---|---|
| letsencrypt-staging | Let's Encrypt staging |
| letsencrypt-production | Let's Encrypt production |

Both use DNS-01 validation through Cloudflare.

The DNS zone and ACME email are Terraform inputs.

### Wildcard certificate

Traefik requests a certificate for:

- `bramwesel.me`
- `*.bramwesel.me`

The generated Secret is:

`traefik/bramwesel-me-tls`

The certificate uses the production ClusterIssuer by default.

The cert-manager webhook readiness is checked through a Terraform
local-exec provisioner using the configured kubeconfig path.

## Cloudflare filtering

Traefik contains a Cloudflare IP allow-list middleware.

It rejects requests whose source IP is not within the configured
Cloudflare IPv4 or IPv6 ranges.

The configured reject status is HTTP 403.

The same Cloudflare ranges are used as trusted forwarded-header
sources.

Direct requests to the origin that bypass Cloudflare are therefore
not expected to pass this middleware.

Cloudflare IP ranges are hard-coded in Terraform and should be
reviewed when Cloudflare changes its published ranges.

## CrowdSec

CrowdSec runs in the `crowdsec` namespace.

Configured Helm chart version: `0.24.3` (CrowdSec v1.8.2).

The deployment contains:

- Local API (LAPI).
- CrowdSec agent.
- AppSec (WAF) in detect-only mode.
- Traefik bouncer integration.

The agent reads Kubernetes container logs through host
`/var/log`.

The agent is configured to acquire Traefik pod logs from the
`traefik` namespace using the `traefik` program.

The `crowdsecurity/traefik` collection is configured.

The LAPI has one replica and an internal ClusterIP service.

### Persistent volumes

| Volume | Size | Access mode |
|---|---:|---|
| CrowdSec data | 1 GiB | ReadWriteOnce |
| CrowdSec config | 100 MiB | ReadWriteOnce |

Both use the `truenas-nfs` StorageClass.

### Cleanup of old machines and bouncers

Every new agent pod registers a new machine, and every new Traefik pod IP
a new `traefik@<ip>` bouncer. LAPI deletes machines without a heartbeat
and bouncers without a pull for 7 days (`db_config.flush` in
`config.yaml.local`), so a node that is down for a weekend keeps its
registration. It never deletes:

- machines that still have alerts;
- bouncers that never pulled, such as the main `traefik` entry.

Setting `config.yaml.local` replaces the chart default, so the
`auto_registration` block the agents need is repeated there.

### AppSec

AppSec (`crowdsec-appsec`, port 7422) checks requests with the OWASP CRS
(`crowdsecurity/crs-4.31`) next to Coraza. It only detects:

- All rules are out-of-band: AppSec answers first and runs the CRS
  afterwards, so a match never blocks the request.
- Each match is a CrowdSec alert without a decision. These alerts show
  `simulated: false`; that is expected.
- The scenario `crowdsec-appsec-outofband` would ban an IP after several
  matches. It is in simulation (`crowdsec-appsec-simulation` ConfigMap).

The bouncer runs on the entrypoint, before Coraza, so AppSec also sees
requests that Coraza blocks. It sends at most the first 1 MiB of a body
and passes the full body on. If AppSec is unreachable or answers 500,
requests pass; a 401 from AppSec becomes a 403 for every request (see the
maintenance-window checklist in `operations.md`).

`crowdsecurity/crs-4.31` needs CrowdSec v1.8.2: the hub index of v1.8.1
does not contain it.

Only the `traefik` namespace can reach port 7422. Check the detections:

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl -n crowdsec exec deploy/crowdsec-lapi -- cscli alerts list --since 24h
KUBECONFIG=../Infrastructure/kubeconfig kubectl -n crowdsec exec deploy/crowdsec-appsec -- cscli metrics show appsec
```

Measured on 2026-12-16, about 20 hours after enabling it: 13,500 requests,
no 5xx, no false positives from the home address, and AppSec memory up to
182 MiB. Uploads of 61 and 78 MB to Immich passed. One 2 MiB test body took
AppSec about 9 seconds in the background.

### Agent registration post-renderer

Each agent registers with LAPI in its `wait-for-lapi-and-register`
init container; the AppSec pod does the same. The chart (0.24.3) hardcodes a 50Mi memory limit there
(crowdsecurity/helm-charts issue #366). `cscli` is about 110 MB, so
after a node reboot it thrashed the page cache and hung for minutes
(talos-odh-c30 on 2026-12-10, talos-zg2-x5e and talos-kv9-n0r on
2026-12-12).

Terraform raises only those limits to 256Mi with a Helm post-renderer:

- `security/crowdsec/postrender-crowdsec.sh`
- `security/crowdsec/postrender-crowdsec.ps1`

`postrender_runtime` selects Bash (default) or PowerShell 7, as for
TrueNAS CSI. The scripts fail unless they patch exactly one limit in the
agent DaemonSet, and one in the AppSec Deployment if it is there, so a chart change stops the apply instead of silently skipping the fix.
Remove the post-renderer when issue #366 is fixed upstream.

### Bouncer

The Traefik bouncer key is stored in a Kubernetes Secret.

The key is mounted into Traefik at:

`/etc/traefik/crowdsec/BOUNCER_KEY_traefik`

The bouncer connects to:

`crowdsec-service.crowdsec.svc.cluster.local:8080`

The configured mode is `stream`. The bouncer fetches the decision list
every 15 seconds. After 20 failed fetches (about 5 minutes) it blocks all
traffic; until then the last fetched list stays in force.

Changes to the stream settings, such as `updateMaxFailure`, only take
effect after a Traefik restart. The AppSec settings applied without one.
`httpTimeoutSeconds` (10) covers both the stream and the AppSec calls.

The namespace has privileged Pod Security labels because the
agent needs host log access.

Prometheus scrapes LAPI and AppSec on port 6060 through their
ServiceMonitors. The agents are not scraped.
`cs_appsec_reqs_total` counts the requests AppSec checked.

## Traefik plugin loading

Traefik loads the CrowdSec bouncer and Coraza as local plugins, so it
never contacts plugins.traefik.io when it starts. Before 2026-12-13 it
downloaded them at every start; after the power outage of 2026-12-12 the
internet was not up yet, the download failed, Traefik disabled all
plugins and every public route returned 404 for over three hours.

| Plugin name | Module | Version |
|---|---|---|
| `bouncer` | `github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin` | v1.8.5 |
| `coraza` | `github.com/jcchavezs/coraza-http-wasm-traefik` | v0.3.0 |

How it works:

- `local.traefik_plugins` in `services/traefik/main.tf` pins each plugin's
  module, version and the sha256 of its archive.
- The `fetch-plugins` init container (`services/traefik/fetch-plugins.sh`,
  on the Traefik image) downloads each archive from
  `https://plugins.traefik.io/public/download/<module>/<version>`, checks the
  sha256 and unpacks it into the `plugins-local` emptyDir. Traefik mounts
  each plugin at `/plugins-local/src/<module>`.
- An emptyDir survives a node reboot. A restarted pod finds the archive,
  verifies its hash and starts without network access.
- A new pod needs the internet once. Until the download works it retries
  every 15 seconds and stays not Ready; during a rollout the old pods keep
  serving (`maxUnavailable` 0, and Helm rolls back after 600 s).
- `experimental.abortOnPluginFailure` is on: if a plugin fails to load,
  Traefik exits instead of running with the plugin routes dropped.
- The Middlewares keep using the plugin names `bouncer` and `coraza`.

To update a plugin, read its release notes, then get the new hash:

```bash
curl -sL https://plugins.traefik.io/public/download/<module>/<version> | sha256sum
```

Change `version` and `sha256` together in `local.traefik_plugins`, plan
and apply. This restarts Traefik once.

The Traefik version is `local.traefik_version` (v3.7.23). It sets the image tag
of both the main container and the `fetch-plugins` init container, so the init
container always uses an image that is already on the node. The chart (41.6.0)
ships v3.7.13 and no chart carries v3.7.23, which is why the tag is set here.
When the chart is upgraded, compare its appVersion with `local.traefik_version`.

## Coraza WAF

Traefik loads the Coraza plugin:

`github.com/jcchavezs/coraza-http-wasm-traefik`

Configured plugin version: `v0.3.0`.

The plugin middleware is named:

`coraza-waf-plugin`

It includes:

- Coraza engine mode `On`.
- CRS setup configuration.
- OWASP Core Rule Set configuration.
- Debug logging to standard output at level 3.

The engine mode is supplied through the Traefik module variable
`coraza_engine_mode`.

The current root configuration sets it to `On`.

Coraza logs the Cloudflare edge address as the client (`client "172.71…"`),
not the real visitor. To find the real attacker, look up the request in
Traefik's access log (`ClientHost`) or in CrowdSec (`cscli alerts list`),
which both use the address Cloudflare forwards. The access log also keeps
the forwarding headers as `request_Cf-Connecting-Ip` and
`request_X-Forwarded-For`.

### Per-router attachment

Coraza is attached per router, not on the `websecure` entrypoint.
The plugin makes Traefik buffer every response in full in memory
before sending it, and the buffering response writer cannot hand
over the connection for a WebSocket upgrade. As a global middleware
this caused:

- Traefik memory peaks of over 9 GiB while Immich previewed videos,
  until Talos's OOM controller killed Traefik (and Grafana).
- HTTP 500 on every WebSocket upgrade (Immich, Grafana, ntfy).

Each Ingress carries the annotation
`traefik.ingress.kubernetes.io/router.middlewares: traefik_coraza-waf-global@kubernetescrd`.
New apps must include it. Grafana, Navidrome, Immich and Downtify use
their own chains instead (see the table below).

### In-flight cap

Every request in flight through Coraza gets its own copy of the rule set
in Traefik's memory. A scanner sending 40 requests at once to Grafana
pushed Traefik to 9.9 GiB and Talos killed it.

The annotations therefore point to chain middlewares that cap the number of
requests in flight before Coraza:

| Chain | In-flight cap | Used by |
|---|---:|---|
| `coraza-waf-global` | 5 | ntfy (and test-app when enabled) |
| `coraza-waf-busy` | 8 | navidrome |
| `coraza-waf-grafana` | 24 | grafana (a dashboard sends one query per panel at once; 8 gave 429s from abroad) |
| `coraza-waf-immich` | 10 | immich (a page load has up to 8 API calls in flight) |
| `coraza-waf-downtify` | 12 | downtify (a library page load has up to 10 API calls in flight) |

- Requests over the cap get HTTP 429 without reaching Coraza.
- The source criterion is `requestHost`, because the client IP is always a
  Cloudflare edge address.
- Traefik builds a separate counter (and a separate Coraza instance pool)
  for every router, so each cap applies per app and per Traefik pod.
- Worst case per Traefik pod: 5 + 2 × 8 + 10 + 12 = 43 Coraza requests at
  once (48 with test-app enabled), about 3.6 to 4.4 GiB. TraefikMemoryHigh
  warns above 4.5 GiB.

Measured on 2026-12-09: keeping 5 requests in flight to ntfy for 30 seconds
added about 420 MiB, roughly 85–105 MiB per request. A freshly started
Traefik pod holds about 1.6 GiB of these copies. Idle copies are freed
within about 10 minutes (down to about 100 MiB on a pod without traffic).

Traefik also has a 5 GiB memory limit, so a burst over that restarts only
Traefik. The chart sets `GOMEMLIMIT` to 75% of that limit
(`deployment.goMemLimitPercentage`), so the Go GC frees idle Coraza
instances more eagerly as memory approaches 3.75 GiB. It cannot free instances
that are still handling a request.

These Traefik IngressRoutes skip Coraza and have priority 1000, above
the Ingress routers. `cloudflare-only` and `crowdsec-bouncer` still
apply because they are global on the entrypoint.

| IngressRoute | Host | Paths |
|---|---|---|
| `immich/immich-media` | immich | `/api/assets/{id}/original`, `/thumbnail`, `/video/playback`, `/video/stream/...`, `/api/download/archive`, `/api/socket.io/`; GET only: `/api/users/{id}/profile-image`, `/api/people/{id}/thumbnail` (login required) |
| `immich/immich-static` | immich | GET only, public files: `/_app/immutable/...`, `/_app/version.json`, `/custom.css`, `/service-worker.js`, `/manifest.json`, icons and loading skeletons |
| `navidrome/navidrome-stream` | navidrome | `/rest/stream`, `/rest/download`, `/rest/getCoverArt` (with or without `.view`) |
| `monitoring/grafana-live` | grafana | `/api/live/` |
| `ntfy/ntfy-subscribe` | ntfy | `/<topics>/json`, `/sse`, `/raw`, `/ws` (subscribe streams; publishing keeps Coraza) |
| `downtify/downtify-stream` | downtify | GET only: `/api/ws`, `/downloads/...`, `/media/...`, `/api/stream/file`, `/api/v1/tracks/{id}/stream`, `/api/music-video/file`, `/api/library/archive/{token}`, `/api/backups/{name}`, `/api/aurral/jobs/{id}/files/{index}`, covers (`/cover`, `/playlist-cover`, `/api/v1/tracks/{id}/cover`, `/api/monitor/playlists/{id}/cover`), `/assets/...` |

The Immich paths are from Immich v3.4.3 and the Downtify paths from
Downtify 3.15.0. Check them when upgrading either app.

`monitoring/grafana-metrics-block` is the opposite kind of route. It matches
`/metrics` on the Grafana host (priority 1000) and sends it to the middleware
`grafana-block-metrics`, which answers 404 and never reaches Grafana. Grafana's
Prometheus metrics stay available inside the cluster only. Traefik matches paths
after decoding unreserved characters, so `/%6Detrics` is blocked as well.

### Standalone Coraza module

A separate module exists at `security/coraza`.

It defines a local Helm chart for a Coraza Middleware, with a
default engine mode of `DetectionOnly`.

The supplied `Cluster/main.tf` does not instantiate that module.
The active global Coraza middleware is currently created inside
the Traefik Helm release.

Avoid assuming that changing the standalone module changes the
currently active global middleware.

## Kubernetes Pod Security

The supplied Terraform explicitly applies these Pod Security labels:

| Namespace | Enforce | Audit | Warn |
|---|---|---|---|
| metallb-system | privileged | privileged | privileged |
| truenas-csi | privileged | privileged | privileged |
| crowdsec | privileged | privileged | privileged |
| node-exporter | privileged | not explicitly set | not explicitly set |
| ntfy | restricted | restricted | restricted |
| n8n | restricted | restricted | restricted |
| couchdb | restricted | restricted | restricted |
| minecraft | restricted | restricted | restricted |

The privileged namespaces require review because they allow
workloads to request security capabilities that restricted
namespaces would reject.

The exact requirements should be reviewed when upgrading their
charts.

### ntfy container security

ntfy is configured to run as a non-root user.

Its security context includes:

- `runAsNonRoot: true`
- UID 1000
- GID 1000
- `allowPrivilegeEscalation: false`
- `readOnlyRootFilesystem: true`
- Drop all Linux capabilities.
- Seccomp RuntimeDefault.
- No service account token automount.

## n8n

n8n is reachable only on the tailnet, at `https://n8n.tail1e7df1.ts.net`,
through the Tailscale operator's ingress (the same setup as Infisical).
There is no Traefik IngressRoute and no public DNS name: the editor, the
REST API (`/rest/`) and webhooks (`/webhook/`) are all tailnet-only.

Configured version: `3.5.6` (n8n and task runner images).

Why: n8n runs workflows with stored credentials and has a long advisory
history. From 2025 to December 2026 its GitHub repository published over
250 security advisories, 22 of them critical, including expression
sandbox escapes, code execution on the host, stored XSS and unauthenticated
webhook issues. Keeping every route off the internet means an unpatched
advisory needs a tailnet login before it can be used.

In the cluster:

- Only the Tailscale proxy pods and the Minecraft namespace may connect,
  on port 5678. Minecraft calls webhooks on the ClusterIP Service
  `n8n.n8n.svc.cluster.local:5678`, not through the tailnet.
- n8n may only reach DNS, the internet on port 443 and the Minecraft
  RCON port. The LAN, TrueNAS and the rest of the cluster are blocked.
- Code nodes run in a task runner sidecar (external mode), not in the n8n
  process.
- The Execute Command, Local File Trigger, Read/Write Files from Disk, SSH
  and Git nodes are not loaded (`NODES_EXCLUDE`). Execute Command has an
  advisory without a fix (GHSA-365g-vjw2-grx8), because running commands is
  what it does.
- Code nodes cannot read environment variables, and telemetry, version
  checks and the personalization survey are off.
- The pod runs under the restricted Pod Security level: UID 1000, no
  capabilities, no privilege escalation and a read-only root filesystem.

The encryption key (`n8n_encryption_key`) encrypts every stored credential.
Keep a copy in Infisical. Without it the credentials cannot be decrypted.

### Update policy

- Watch the GitHub security advisories for `n8n-io/n8n` (Watch → Custom →
  Security alerts).
- Update within days of an advisory that affects the pinned version.
  Change `n8n_version` in `main.tf`: it sets both the n8n and the task
  runner image, which must match.
- n8n 3.x cannot go back to 2.x. Before a major upgrade, run the Migration
  Report on the old version (Settings → Migration Report) and keep a copy
  of the data volume.

## CouchDB (Obsidian LiveSync)

CouchDB is the sync server for Obsidian's Self-hosted LiveSync plugin. It
is reachable only on the tailnet, at `https://couchdb.tail1e7df1.ts.net`,
through the Tailscale operator's ingress (the same setup as n8n). Obsidian
on iOS and Android only syncs over HTTPS with a valid certificate, which the
Tailscale ingress provides. There is no Traefik route, no Cloudflare record
and no Coraza: nothing about CouchDB is public. Fauxton, the admin UI at
`/_utils`, is on the same port and just as tailnet-only.

Configured version: `3.5.3` (official `couchdb` image). 3.5.4 (2026-12-08)
has more security fixes, among them `POST /_replicate` requiring an admin,
but no image yet; update when the `3.5.4` tag appears on Docker Hub.

Access:

- Obsidian logs in as a separate non-admin user (`obsidian`). It is the
  only member of one database (`obsidian`) through that database's
  `_security` document. It cannot list or open other databases, create
  databases, write design documents, change `_security` or read the server
  configuration (checked on 3.5.3).
- The server admin is only for Fauxton and the `couchdb-init` Job, which
  creates the database and the sync user. Every request except `/_up` needs
  a login (`require_valid_user`).
- Notes are end-to-end encrypted by the plugin before they leave a device,
  and path obfuscation hides file names. CouchDB, TrueNAS and the snapshots
  only hold ciphertext; the passphrase never reaches the server.

In the cluster:

- Only the Tailscale proxy pod of the couchdb ingress and the init Job may
  connect, on port 5984.
- CouchDB may only reach DNS: no internet, no LAN and no other pods. That
  also stops a replication job from reaching anything outside.
- The Service exposes 5984 only. The Erlang distribution ports (4369 and
  9100-9200) are never exposed, and nothing listens on them: the image
  starts Erlang without a node name, so distribution is off.
- The pod runs under the restricted Pod Security level: UID 5984, no
  capabilities, no privilege escalation and a read-only root filesystem.
  The LiveSync settings come from a ConfigMap; the admin entry is written
  to a memory-backed `local.d`, so it never lands on the node's disk and
  config edits made in Fauxton are dropped on restart.

### Backup

The database lives on an iSCSI zvol on TrueNAS (`couchdb-data`, Retain).
Back it up with TrueNAS snapshots of that zvol. Every device also keeps a
full copy of the vault, so a lost server can be rebuilt by creating an
empty database and letting a device upload again. Without the end-to-end
encryption passphrase a snapshot cannot be read, so keep the passphrase in
Infisical.

## Minecraft

The Minecraft server is the only service that is open to the internet
without Cloudflare, CrowdSec and Coraza in front of it: the game is not
HTTP. The router forwards four ports to its MetalLB address:

| Port | Purpose |
|---|---|
| 25565 TCP | Java |
| 19132 TCP | Bedrock finds the server (Geyser signaling, plain HTTP) |
| 19132 UDP | Bedrock game traffic (Geyser) |
| 24454 UDP | Simple Voice Chat |

The server's DNS record holds the home address, so everyone who knows the
name can see it. The name stays out of this public repository; that keeps
scrapers of the repository away, not scanners of the whole internet. A flood of traffic to it hits the home connection, and nothing
in the cluster can stop that.

The whitelist is off, so anyone can join. What protects the server:

- Online mode: every Java player is checked by Mojang, and every Bedrock
  player by Xbox (Floodgate). Nobody can join under another player's name.
- GrimAC against cheats, bans by name and address, spawn protection, and
  CoreProtect to undo griefing.
- Only the names in `ops` are operators. LuckPerms gives nobody else extra
  rights.

What limits the damage if the server or a plugin is compromised:

- Namespace `minecraft` is `restricted`: no root, no capabilities, no
  service account token.
- The pod can reach DNS and the internet on port 443. The LAN, TrueNAS and
  the rest of the cluster are closed, n8n included.
- Plugins are pinned by checksum, and a jar that is not in Terraform is
  removed at the next start.

RCON gives full control of the server. It has no port on the LoadBalancer,
and the network policy lets only n8n reach it. The password is in a
Kubernetes Secret, but the server also writes it to `server.properties` on
the data volume, so it is in the volume's snapshots too. The GrimAC webhook
URL is only in the Secret.

Player names, addresses and chat are in the server log, and so in Loki for
7 days. That includes private messages (`/msg`, `/tell`, `/w`): the server
logs every command, and the Grafana dashboard shows them in their own panel.
Tell the players that admins can read them.

Paper stops fixing a Minecraft version soon after newer ones are out (26.2:
2026-11-03). Upgrade before that happens to 26.3.

## Kubernetes API access of the monitoring pods

Pods that face the internet or hold much data get the least API access that
works. Check each one with:

```bash
kubectl auth can-i list secrets -A --as=system:serviceaccount:<namespace>:<name>
```

| ServiceAccount | Secrets | What it can read instead |
|---|---|---|
| `monitoring:grafana` | none | ConfigMaps in `monitoring` (Role `grafana-sidecar`, for the dashboards sidecar) |
| `monitoring:loki` | none | nothing (the rules sidecar is off, no object in the cluster has the label `loki_rule`) |
| `kube-state-metrics:kube-state-metrics` | none | metadata of the other resource kinds (the `secrets` collector is off) |

Loki's rules sidecar would need to read ConfigMaps and Secrets again if Loki
alert rules are ever stored in ConfigMaps. Alert rules live in Grafana today.

## Kubernetes Secrets

Sensitive configuration is managed through Kubernetes Secrets.

Examples include:

- Cloudflare API token.
- CrowdSec bouncer key.
- TrueNAS API key.
- TrueNAS CA certificate.
- Grafana administrator password.
- ntfy server authentication configuration.
- Alertmanager webhook token.
- n8n encryption key and task runner token.
- CouchDB admin credentials, session cookie secret and sync user password.

Where supported, Terraform uses `data_wo` and
`data_wo_revision` for write-only Secret values.

Terraform state is still sensitive and must be protected.

Never print secret values into terminal logs, commit them to Git,
or include them in documentation.

## Known security improvements

1. Replace Proxmox provider `insecure = true` with certificate
   verification.
2. Review privileged namespace requirements.
3. Review Cloudflare IP ranges periodically.
4. Review Coraza logs and false-positive behavior.
5. Establish a backup and rotation process for all API tokens.
6. Verify that all Terraform state storage is protected.
