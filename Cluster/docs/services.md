# Cluster Services

## Overview

This document covers the application-facing services exposed
through the ingress controller.

## Traefik

Namespace: `traefik`

Helm chart version: `41.6.0`

Traefik runs two replicas and is the default IngressClass.

It exposes the following entrypoints:

| Entry point | External port | Purpose |
|---|---:|---|
| web | 80 | HTTP and HTTPS redirect |
| websecure | 443 | HTTPS |

The LoadBalancer IP is:

`192.168.68.190`

The IP is advertised by MetalLB.

The global HTTPS middleware chain is:

1. Cloudflare-only IP allow-list.
2. CrowdSec bouncer.
3. Coraza WAF.

The default TLS certificate is stored in:

`bramwesel-me-tls`

Traefik access logs are enabled in JSON format.

The dashboard and insecure API are disabled.

The deployment uses two replicas and topology spread constraints
to prefer distributing replicas across Kubernetes nodes.

### TrueNAS UI

TrueNAS is not routed through Traefik and has no public hostname.
Its UI is reached on the LAN only, at `https://192.168.68.55`.

## ntfy

Namespace: `ntfy`

Image:

`binwiederhier/ntfy:v2.34.0`

External URL:

`https://ntfy.bramwesel.me`

The application listens internally on port 8080.

The Kubernetes Service is a ClusterIP service on port 80.

### Deployment

- One replica.
- Recreate deployment strategy.
- TrueNAS-backed PVC.
- Read-only root filesystem.
- Non-root UID/GID 1000.
- Restricted Pod Security namespace.

### Persistent data

PVC:

`ntfy-data`

Size:

`2Gi`

StorageClass:

`truenas-nfs`

The volume stores ntfy's cache, attachment data and authentication
database.

ntfy uses a SQLite-backed database. Keep the deployment at one
replica when using this shared NFS-backed database arrangement.
RWX does not make a SQLite database safe for concurrent writers.

### Authentication

Anonymous access is denied.

| Account | Permissions |
|---|---|
| client | Read-only access to all topics |
| alertmanager | Write-only access to `alerts` |

The client password and Alertmanager password are supplied as
bcrypt hashes.

Alertmanager uses a dedicated access token.

The server configuration is stored in the
`ntfy-server-config` Kubernetes Secret.

### Health check

```bash
curl -i https://ntfy.bramwesel.me/v1/health
```

The deployment verification returned HTTP 200 and:

```json
{"healthy":true,"role":"active"}
```

### Authentication verification

| Test | Result |
|---|---:|
| Anonymous publish | 403 |
| Client read | 200 |
| Client publish | 403 |
| Alertmanager publish to alerts | 200 |
| Alertmanager publish to another topic | 403 |
| Alertmanager read | 403 |

All six tests passed.

## Minecraft

Namespace: `minecraft`. Module: `services/minecraft`.

Image: `itzg/minecraft-server:2026.12.0-java25` (pinned by digest), Paper
26.3 build 277, Java 25.

Public address: `minecraft_hostname` in `secrets.auto.tfvars`. It is not in
this public repository on purpose. The traffic does not go through Traefik.

| Port | Purpose | Reachable from |
|---|---|---|
| 25565 TCP | Java | internet |
| 19132 TCP | Bedrock finds the server (Geyser signaling) | internet |
| 19132 UDP | Bedrock game traffic (Geyser) | internet |
| 24454 UDP | Simple Voice Chat | internet |
| 25575 TCP | RCON, Service `minecraft-internal` | n8n only |
| 9150 TCP | player count (container `status-exporter`), Service `minecraft-internal` | Prometheus only |

- Survival, hard, 50 players, no whitelist, online mode. View distance 8,
  simulation distance 4.
- Heap 4G, request 6Gi, limit 7Gi. The heap is claimed at the start: the
  pod used 5.1 GiB without players in the trial of 2026-12-17. It may run
  on talos-odh-c30 and talos-vwp-9t2, but on that date only talos-vwp-9t2
  had enough free CPU requests.
- World, players and plugin data are on the 30 GiB iSCSI volume
  `minecraft-data`. Another `level_name` starts a new world; the old one
  stays on the volume.
- A restart takes a few minutes and disconnects everyone.

### Plugins

`local.plugins` in the module is the complete list, each with a version and
a checksum. An init container (`prepare.sh`) downloads and checks them and
removes every other jar, so a jar copied onto the volume by hand does not
survive a restart. Plugin settings are changed in the plugin folders on the
volume, except GrimAC's `discord.yml` and FasterMinecarts' `config.yml`,
which come from Terraform.

Bedrock needs TCP and UDP 19132. Geyser tells clients to connect to
`minecraft_hostname` and looks that name up once, at the start. If the record
is missing then, Bedrock stays off; after a change of the home address,
restart the server.

Update Geyser after most Bedrock releases: Bedrock clients update
themselves and an old Geyser refuses them. Take the version, build and
sha256 from `https://download.geysermc.org/v2/projects/geyser`.

A Minecraft upgrade needs every plugin to support the new version, and a
snapshot first: a world cannot go back to an older version. Check which
versions still get fixes on `https://fill.papermc.io/v3/projects/paper`.

BackpackPlus 3.2.0 only lists support up to 26.2. Before the server opens,
and after every Minecraft upgrade:

1. Keep `ops_only = true` in `main.tf`, so only the operators can join.
2. Make a backpack, put items in it, restart the server and check that the
   items are still there.
3. Remove `ops_only` and apply. This restarts the server and opens it.

If the test fails before the opening, go back to 26.2: Paper build 135,
CoreProtect 24.1 and PASF 1.1.0 for 26.2. Start with an empty volume, because
26.2 cannot read a 26.3 world.

### World generation

The world is generated with the Terralith datapack (`local.datapacks`),
which changes the overworld's biomes and terrain with vanilla blocks, so
players need no mod. Terralith cannot be added to or removed from an
existing world: both need a new `level_name`. Its datapack must support a
new Minecraft version before the server is upgraded to it.

The volume also holds the empty test world from before Terralith
(2026-12-17): the world folder without `_terralith` in its name. It can be
deleted.

The End is closed (`allow_end = false` in `main.tf`): end portals do
nothing. Set it to true and apply to open it; that restarts the server.

Keep inventory is per player: BetterKeepInventory keeps items and XP only for
players with the LuckPerms permission `betterkeepinventory.keep`, for example
`/lp user <name> permission set betterkeepinventory.keep true`. The game rule
`keep_inventory` must stay false, or it applies to everyone.

### Operators and bans

`minecraft_ops` in `secrets.auto.tfvars` is added to `ops.json` at every start. Removing a name
there does not remove the operator: also run `deop <name>`. The ban lists of
the old server are added once (`minecraft_banned_players` and
`minecraft_banned_ips`); after that, ban and unban in the game.

### Console

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl -n minecraft exec -it deploy/minecraft -c minecraft -- rcon-cli
```

### Backups and restore

There is no file backup. A TrueNAS periodic snapshot task covers the
volume's zvol, `Storage/k8s/iscsi/<pv-name>`. It is set up by hand in the
TrueNAS UI (not recursive): hourly, kept for 48 hours, and daily, kept for
14 days. Find the name with:

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl -n minecraft get pvc minecraft-data -o jsonpath='{.spec.volumeName}'
```

Snapshots are on the same pool as the world: they help against mistakes and
corruption, not against losing the pool. They are taken while the server
runs, like after a power cut. For a clean one (before an upgrade), scale the
Deployment to 0 first.

For griefing use CoreProtect (`/co inspect`, `/co rollback`): it undoes one
player's changes and leaves the rest of the world alone.

Restore the whole volume:

1. Scale to 0 and wait until the VolumeAttachment of the PV is gone:

   ```bash
   KUBECONFIG=../Infrastructure/kubeconfig kubectl -n minecraft scale deploy/minecraft --replicas=0
   KUBECONFIG=../Infrastructure/kubeconfig kubectl get volumeattachments | grep <pv-name>
   ```

2. A rollback also deletes the current state and every snapshot newer than
   the chosen one. If you may want those back, do not roll back: clone the
   chosen snapshot to a new zvol and copy the files you need from it.
3. Roll the zvol back to the chosen snapshot in the TrueNAS UI.
4. Scale back to 1 and check the log.

Everything since the snapshot is lost: world, inventories, homes, vaults
and CoreProtect's history.

## whoami test application

Namespace: `demo`

The test application uses:

`traefik/whoami:v1.10.3`

It runs two replicas.

The Service is internal and uses port 80.

The hostname is:

`whoami.bramwesel.me`

The application is useful for testing:

- Traefik ingress routing.
- TLS.
- Request headers.
- Client IP forwarding.
- Middleware behavior.

It is a diagnostic/test application rather than a production
application.

## Adding a new application

A typical application exposed through Traefik requires:

1. A dedicated namespace where appropriate.
2. A Deployment or Helm release.
3. A ClusterIP Service.
4. An Ingress or IngressRoute.
5. A hostname covered by the wildcard certificate.
6. A proxied Cloudflare DNS record for that hostname: a CNAME to
   `bramwesel.me` with the orange cloud on (see [DNS](networking.md#dns)).
   Tailnet-only apps need no record.
7. Appropriate container security context.
8. A PVC when the application needs persistent data.

The global Traefik HTTPS middleware chain is applied through
the entrypoint.

Do not add another middleware reference without checking whether
the application needs additional protection or an exception.

## DNS records

Terraform does not create Cloudflare DNS records. Each public app
has its own proxied CNAME to `bramwesel.me`; there is no wildcard
record. See [DNS](networking.md#dns) for the list and the rules.
