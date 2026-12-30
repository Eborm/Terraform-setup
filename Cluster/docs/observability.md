# Observability Stack

## Overview

The monitoring stack consists of:

- Prometheus Operator.
- Prometheus.
- Alertmanager.
- Node Exporter.
- kube-state-metrics.
- Grafana.
- Terraform-managed Prometheus rules.
- Terraform-managed Grafana dashboards.
- Blackbox exporter uptime probes for the public sites.
- ntfy notification delivery, plus email for critical alerts.
- A Watchdog alert sent to healthchecks.io (dead man's switch).

Prometheus and Alertmanager are separate resources managed through
Prometheus Operator custom resources.

## Prometheus Operator

Namespace: `monitoring`

Helm release: `prometheus-operator`

Chart: `kube-prometheus-stack`

Configured chart version: `92.11.0`.

The release installs the Prometheus Operator and CRDs.

The bundled Prometheus, Alertmanager, Grafana, Node Exporter and
kube-state-metrics components are disabled because they are
managed separately.

Default bundled rules and monitors are also disabled.

The chart is therefore used as an Operator/CRD installation rather
than as a complete monitoring stack.

## Prometheus

Namespace: `monitoring`

Prometheus is created through a local Helm chart that creates
a `monitoring.coreos.com/v1` Prometheus custom resource.

| Setting | Value |
|---|---|
| Name | prometheus |
| Replicas | 1 |
| Retention | 7d |
| Retention size | 15GB |
| Storage | 20Gi PVC, `truenas-iscsi` |
| Scrape interval | 30s |
| Evaluation interval | 30s |
| Admin API | Disabled |

Resource requests:

- CPU: 250m
- Memory: 1Gi

Resource memory limit:

- 2Gi

### Kubernetes RBAC

Prometheus uses a dedicated ServiceAccount.

The ClusterRole permits discovery through:

- Nodes.
- Node metrics.
- Services.
- Endpoints.
- Pods.
- Namespaces.
- ConfigMaps (get).
- Ingresses.
- Non-resource `/metrics`.

The ServiceAccount is bound through a ClusterRoleBinding.

### Target discovery

Prometheus discovers ServiceMonitors with:

`release=prometheus-operator`

It also discovers PodMonitors and Probes with:

`release=prometheus-operator`

The selectors allow discovery across namespaces.

PrometheusRule resources use the same release label.

### Alertmanager

Prometheus sends alerts to the Alertmanager service:

`alertmanager-main.monitoring`

The configured service port is `web` (9093).

Prometheus exposes an internal ClusterIP service on port 9090.

No public Prometheus Ingress is defined in the supplied configuration.

### Persistence

The TSDB lives on an iSCSI volume (20Gi, `truenas-iscsi`, Retain),
created by the operator from `storage.volumeClaimTemplate` as
`prometheus-prometheus-db-prometheus-prometheus-0`. Until 2026-12-12 it
was an emptyDir, so every reschedule wiped the history.

- `retentionSize` is 15GB (blocks and WAL). Prometheus deletes the oldest
  blocks before that, so the volume never fills; the remaining space is
  for compaction.
- The pod runs as `nobody` (65534) with `fsGroup: 65534`, so the volume is
  writable.
- The StatefulSet keeps the PVC when the pod, the StatefulSet or the
  Prometheus resource is deleted (`whenDeleted: Retain`). A recreated
  Prometheus with the same name mounts the same PVC again. If the PVC
  itself is deleted, the PV and the zvol stay on TrueNAS (Retain) and must
  be cleaned up by hand.
- Like every iSCSI volume, it goes read-only if TrueNAS is unreachable for
  more than 600 s. See "Storage stalls" in operations.md.

## Node Exporter

Namespace: `node-exporter`

Helm release: `node-exporter`

Chart: `prometheus-node-exporter`

Configured chart version: `4.59.0`.

Node Exporter exposes host-level metrics.

A ServiceMonitor is enabled.

The ServiceMonitor has:

`release=prometheus-operator`

Scrape interval: 30s.

Scrape timeout: 10s.

The namespace has a privileged Pod Security enforce label because
the exporter requires host-level access.

PrometheusScrape annotations are disabled; ServiceMonitor
discovery is used instead.

## kube-state-metrics

Namespace: `kube-state-metrics`

Helm release: `kube-state-metrics`

Configured chart version: `8.6.0`.

kube-state-metrics exposes Kubernetes object and workload state.

A ServiceMonitor is enabled with:

`release=prometheus-operator`

Scrape interval: 30s.

Scrape timeout: 10s.

Service type: ClusterIP.

Service port: 8080.

The `secrets` collector is off (the `collectors` list in
`observability/kube-state-metrics/main.tf`). The chart builds its
ClusterRole from that list, so the ServiceAccount cannot list or watch
Secrets in any namespace, and there are no `kube_secret_*` metrics. No alert
rule or dashboard used them. When the chart is upgraded, compare the list with
the chart's new default `collectors` value.

## Prometheus alert rules

The local `prometheus-rules` chart creates one PrometheusRule:

`cluster-alerts`

The rule resource has:

`release=prometheus-operator`

### Cluster availability

| Alert | Expression purpose | Duration | Severity |
|---|---|---:|---|
| PrometheusTargetDown | Scrape target is down | 5m | warning |
| KubernetesNodeNotReady | Node Ready condition false | 5m | critical |
| KubernetesPodCrashLooping | Container in CrashLoopBackOff | 5m | warning |
| KubernetesDeploymentReplicasMismatch | Available replicas differ from desired | 15m | warning |

### Node health

| Alert | Condition | Duration | Severity |
|---|---|---:|---|
| NodeHighCPU | CPU utilization above 90% | 15m | warning |
| NodeHighMemory | Memory utilization above 90% | 15m | warning |

### Traefik

| Alert | Condition | Duration | Severity |
|---|---|---:|---|
| TraefikMemoryHigh | Resident memory of a pod above 4.5 GiB (limit 5Gi) | 10m | warning |
| TraefikRestarted | The container restarted or was OOM-killed in the last 15 minutes | none | critical |

### Alloy

Prometheus scrapes Alloy through the chart's ServiceMonitor (job `alloy`,
port 12345). The network policy `alloy-ingress` allows only Prometheus.

| Alert | Condition | Duration | Severity |
|---|---|---:|---|
| AlloyDroppingLogs | `loki_write_dropped_entries_total` rose in the last 10 minutes: log lines are lost | none | warning |
| AlloyLokiWriteFailing | Requests to Loki fail and none has succeeded in the last 2 minutes | 5m | warning |
| AlloyDown | Target down or gone | 5m | warning |

If Alloy's target is down, PrometheusTargetDown fires as well.

These alerts need Prometheus itself. On 2026-12-13, 12:05 to 12:55 UTC,
Alloy dropped 16,711 log lines while Loki was down. Prometheus was down
at the same time (11:57 to 12:57), so no rule could have fired. Only the
Watchdog covers that case.

These are the rules currently present in the supplied
`prometheus-rules/config-chart/values.yaml`.

Further production rules can be added after reviewing these
existing expressions and their behavior.

## Uptime monitoring

Module: `observability/uptime`. Namespace: `blackbox-exporter`.

The blackbox exporter (chart `prometheus-blackbox-exporter` 12.1.1)
requests each public site every 60 seconds through its public URL, so
the check takes the real user path: DNS, Cloudflare, the router, MetalLB,
Traefik and its middlewares.

| Probe (`target` label) | URL |
|---|---|
| grafana | `https://grafana.bramwesel.me/` |
| immich | `https://immich.bramwesel.me/` |
| navidrome | `https://navidrome.bramwesel.me/` |
| ntfy | `https://ntfy.bramwesel.me/` |
| downtify | `https://downtify.bramwesel.me/` |
| minecraft | `minecraft_hostname`, port 25565 (TCP connection only) |

- Module `http_2xx`: HTTPS required, redirects followed (Grafana and
  Navidrome redirect to their login page), the final answer must be 2xx,
  10 second timeout.
- User-Agent `homelab-uptime-probe`, so the probes are easy to find in
  Traefik's access log.
- The chart creates one Probe per site (`blackbox-exporter-<site>`); their
  job label is `probe/blackbox-exporter/blackbox-exporter-<site>`.
- Module `tcp_connect` (Minecraft): the port accepts a connection. The
  probe goes to the home address and comes back through the router, so it
  also covers the DNS record and the port forward. It does not cover
  Bedrock or voice chat.
- Network policy: default deny, DNS, ingress on 9115 from Prometheus only,
  egress to the internet on 443 and 25565 (private ranges excluded).

Rules (PrometheusRule `blackbox-exporter`):

| Alert | Condition | Duration | Severity |
|---|---|---:|---|
| SiteDown | `probe_success == 0`: no 2xx after redirects, or no answer | 2m | critical |
| MinecraftDown | no TCP connection to the Minecraft port | 5m | critical |
| AllSitesForbidden | every probed site answers 403 (the CrowdSec bouncer blocking all traffic, or the home address banned) | 2m | critical |
| Watchdog | always firing (`vector(1)`) | none | none |

Two minutes rides out a Traefik restart (10 to 20 seconds of 521).
While AllSitesForbidden fires, Alertmanager inhibits SiteDown.

Check the probes in Prometheus with `probe_success` and
`probe_http_status_code`.

## Alertmanager

Namespace: `monitoring`

Alertmanager is created through a local Helm chart and an
Alertmanager custom resource.

| Setting | Value |
|---|---|
| Resource name | main |
| Replicas | 1 |
| Retention | 120h |
| Service | alertmanager-main |
| Port | 9093 |
| Service type | ClusterIP |

The observed live Alertmanager pod was:

`alertmanager-main-0`

It had two containers and was Ready 2/2 during verification.

The observed Alertmanager application version was 0.34.0.

### Network access

The NetworkPolicy `alertmanager-ingress` admits Prometheus and Grafana on
port 9093, and the Alertmanager pods among themselves. Grafana needs it because
the alerts of its own rules (contact point `Loki Alertmanager`) are sent to
`alertmanager-main:9093`. Nothing else in the cluster can connect.

### Configuration

The Kubernetes Secret is named:

`alertmanager-main`

The Secret contains:

`alertmanager.yaml`

Receivers:

| Receiver | Destination | Gets |
|---|---|---|
| `ntfy` | `http://ntfy.ntfy.svc.cluster.local/alerts?template=alertmanager` (in-cluster) | every alert except Watchdog (default) |
| `email` | Gmail SMTP (`smtp.gmail.com:587`, STARTTLS, app password) | `severity="critical"`, in addition to ntfy |
| `healthchecks` | healthchecks.io ping URL | Watchdog only |
| `null` | nothing | Watchdog when no ping URL is set |

The ntfy webhook authenticates with a Bearer token belonging to the
dedicated ntfy Alertmanager user.

Routes, in order:

1. `alertname="Watchdog"` to `healthchecks` (group wait 0s, group and
   repeat interval 1m). It never reaches ntfy or email.
2. `severity="critical"` to `email`, with `continue: true`.
3. `KubernetesContainerRestartingFrequently` to `ntfy`, grouped per pod.
4. A catch-all route to `ntfy`. It is needed: once a route has matched
   (the email route), Alertmanager no longer falls back to the default
   receiver.

Inhibit rule: `AllSitesForbidden` mutes `SiteDown`.

Why email: Alertmanager reaches ntfy inside the cluster, but the phone
subscribes through `ntfy.bramwesel.me`, so through Traefik. During the
outage of 2026-12-12 Traefik dropped every route and no alert could reach
the phone. Email goes out through Gmail and does not depend on our
ingress.

The ntfy token, the email addresses, the SMTP app password and the
healthchecks.io ping URL are sensitive Terraform variables
(`ntfy_alertmanager_token`, `alert_email_to`, `alert_email_from`,
`alertmanager_smtp_password`, `healthchecks_ping_url`) and reach the
cluster only through the write-only Secret. The email receiver and the
dead man's switch are created only when their values are set.

### Dead man's switch

The Watchdog alert always fires. Alertmanager sends it about every one
to two minutes to a healthchecks.io check (period 5 minutes, grace 5
minutes). When the pings stop (cluster, power, internet, Prometheus or
Alertmanager down), healthchecks.io notifies on its own, independent of
the cluster. Pause the check during planned maintenance windows.

### Notification grouping

| Setting | Value |
|---|---|
| Group by | alertname, namespace |
| Group wait | 30s |
| Group interval | 5m |
| Repeat interval | 12h |
| Send resolved | true |

### Persistence

Silences and the notification log live on an iSCSI volume (1Gi,
`truenas-iscsi`, Retain): `alertmanager-main-db-alertmanager-main-0`. They
survive restarts and are kept for 120h. The pod runs as `nobody` with
`fsGroup: 65534`, and the PVC outlives the pod and the Alertmanager
resource, like Prometheus's.

## Grafana

Namespace: `monitoring`

Helm release: `grafana`

Chart repository: Grafana Community

Configured chart version: `13.2.8`.

Grafana runs one replica and uses the Recreate deployment strategy.

Image tag: `13.2.9-distroless`, set with the `image_tag` variable. Chart
13.2.8 ships Grafana 13.2.3 and no chart carries 13.2.9, so the tag is set
explicitly. Keep the `-distroless` suffix.

### Kubernetes API access

The dashboards sidecar reads ConfigMaps with the label `grafana_dashboard` in
the `monitoring` namespace. Its ServiceAccount has only that: the Role
`grafana-sidecar` (ConfigMaps: get, list, watch) bound in `monitoring`. There is
no ClusterRole and no access to Secrets. The chart is told to use this Role
(`rbac.namespaced` and `rbac.useExistingRole`), because the chart's own Role
also grants Secrets. A dashboard ConfigMap in another namespace is not picked up.

### Metrics endpoint

Grafana exposes Prometheus metrics at `/metrics` on the UI port. They stay
reachable inside the cluster, but not on the public host: the IngressRoute
`monitoring/grafana-metrics-block` sends `/metrics` to the middleware
`grafana-block-metrics`, which answers 404 and never reaches Grafana. Check it
with `curl -s -o /dev/null -w '%{http_code}\n' https://<grafana host>/metrics`
(expected 404).

### Authentication

The administrator username is configured as `admin`.

The password is supplied through the sensitive Terraform variable:

`grafana_admin_password`

The Kubernetes Secret is:

`grafana-admin`

The Secret is provisioned using Terraform's write-only
`data_wo` attribute.

### Data source

Prometheus is configured as the default data source:

`http://prometheus.monitoring.svc.cluster.local:9090`

Access mode is proxy.

The data source is not editable through the Grafana UI.

### Persistence

PVC: `grafana-data-iscsi`

Capacity: 5Gi (about 60 MB used on 2026-12-17, mostly plugins)

StorageClass: `truenas-iscsi` (Retain)

Access mode: `ReadWriteOnce`

Grafana uses the pre-created claim. It runs as UID/GID 472 with
`fsGroup: 472`, and the chart's init-chown-data behavior is disabled.

All state is in one SQLite database, `grafana.db`, including unified
storage (dashboards and folders). The search index is on an emptyDir and
is rebuilt at startup.

The database uses WAL mode (`[database] wal = true`), so readers and the
writer do not block each other. WAL is only safe on a local filesystem,
never on NFS. While Grafana runs, recent changes can be in
`grafana.db-wal`: a file copy must include it, or be made with Grafana
scaled to 0.

The data was on the NFS volume `grafana-data` until 2026-12-17. A
one-time Job copied it with Grafana scaled to 0, and checked the
checksums and `PRAGMA integrity_check`. The Job was removed from the code
afterwards, so it cannot run again; a generic version is in the
[PVC migration runbook](runbooks/pvc-migration/README.md). The old volume
is kept
unchanged as a backup until 2026-12-31 (see the follow-ups in
`operations.md`).

To go back to it, set `existingClaim` to the `grafana-data` claim and
`wal = false` in the same change. Everything Grafana stored after the
move is then missing.

### Dashboard provisioning

A Grafana sidecar watches ConfigMaps in the `monitoring`
namespace.

The ConfigMap label is:

`grafana_dashboard=1`

The dashboard provider folder is:

`Kubernetes`

Dashboard ConfigMaps are created through the
`grafana-dashboards` Terraform module.

Current dashboard files:

- `kubernetes-cluster-overview.json`
- `kubernetes-workload-health.json`
- `kubernetes-persistent-storage.json`
- `prometheus-target-health.json`
- `talos-node-details.json`
- `minecraft.json` (public port, players online, memory, CPU and the server
  log split into general chat, private messages, joins, deaths, GrimAC
  alerts and errors)

The sidecar provider does not allow UI updates and watches
ConfigMaps for changes.

## ntfy notification delivery

ntfy runs in the `ntfy` namespace.

It receives Alertmanager notifications on the `alerts` topic, from
Alertmanager inside the cluster. The phone app subscribes through the
public URL `https://ntfy.bramwesel.me`, so it depends on Traefik and
Cloudflare; critical alerts therefore also go by email.

The built-in ntfy Alertmanager template formats the webhook payload.

The Alertmanager token belongs to the restricted `alertmanager`
ntfy account.

The account is allowed to publish only to `alerts`.

## Verification already completed

The following tests were performed during deployment:

1. Prometheus Operator and Alertmanager resources were healthy.
2. Alertmanager reloaded the updated configuration.
3. The Alertmanager API reported a receiver named `ntfy`.
4. A synthetic firing alert was accepted by Alertmanager.
5. The firing notification arrived in ntfy.
6. A synthetic resolved alert was submitted repeatedly.
7. The resolved notification arrived in ntfy.
8. ntfy authentication and topic permissions passed their tests.

On 2026-12-13, after adding the uptime probes and the new receivers:

1. Alertmanager loaded the receivers `email`, `healthchecks`, `ntfy` and
   `null`; `amtool check-config` passed.
2. All five probes reported `probe_success` 1 (HTTP 200).
3. Watchdog fired and Alertmanager delivered it to healthchecks.io.
4. A manual `TestCriticalAlert` (severity critical, fired with amtool)
   reached both email and ntfy, and was then resolved.

## Monitoring improvements

- Review Prometheus rule coverage and thresholds.
- Add alert rules for critical storage and CSI failures.
- Add a backup strategy for Grafana dashboards and data.
- Review notification routing for severity and alert categories.
