# Kubernetes Persistent Storage

## Overview

Persistent Kubernetes storage is provided by TrueNAS through
the TrueNAS CSI driver.

The CSI driver dynamically provisions NFS-backed volumes from
the TrueNAS ZFS pool.

## TrueNAS configuration

| Setting | Value |
|---|---|
| TrueNAS address | 192.168.68.55 |
| ZFS pool | Storage |
| Dataset path | k8s/nfs |
| NFS server | 192.168.68.55 |
| NFS version | 4.1 |
| Compression | LZ4 |
| Sync | STANDARD |
| Root squash | Enabled |
| StorageClass | truenas-nfs |

The TrueNAS API is accessed over:

`wss://192.168.68.55/api/current`

Terraform uses a dedicated TrueNAS API key stored in a
Kubernetes Secret in the `truenas-csi` namespace.

The CA certificate is supplied to Terraform and used for
API certificate verification.

`insecure_skip_tls` defaults to false.

## TrueNAS CSI

The CSI driver is deployed into:

`truenas-csi`

The namespace has privileged Pod Security labels.

Terraform configures the CSI Helm release through a post-renderer.

The post-renderer has Bash and PowerShell implementations:

- `postrender-truenas-csi.sh`
- `postrender-truenas-csi.ps1`

The runtime is selected using `postrender_runtime`, which also
selects the CrowdSec post-renderer.

The default is Bash. Native Windows users can select PowerShell 7.

It changes two things the chart has no value for:

- The node pods' `/etc/iscsi` hostPath type becomes `DirectoryOrCreate`.
- The log level of `csi-provisioner` goes from 5 to 2, and of
  `csi-attacher` from 5 to 4. Both log the StorageClass parameters or the
  volume attributes, which include the CHAP secret: csi-provisioner from
  level 3, csi-attacher at level 5. Do not raise them, also not for
  debugging. Errors are still logged, and the driver logs every call
  without its parameters (`logLevel` 4). Keep that at 4 too: at 5 the
  driver logs requests that contain the secret.

kube-controller-manager logs the volume attributes as well, when a pod
moves to another node while its iSCSI volume is still attached to the old
one (`Multi-Attach error`). Its log level does not change that. It stops
only when the secret is no longer in the PersistentVolume.

Alloy therefore masks the value before it sends logs to Loki
(`loki.process "mask_secrets"` in `observability/alloy/config.alloy`). It
matches the parameter names, not the secret. `kubectl logs` still shows
the original line. Use only letters and digits in the CHAP secret: in the
unquoted form the rule stops at a comma, space or bracket.

The Terraform default chart version in the uploaded configuration
is 1.4.0. Earlier deployment notes recorded 1.3.0 as the live
driver version. Verify the actual Helm release before upgrades.

## StorageClass

The driver creates a StorageClass named `truenas-nfs`.

| Setting | Value |
|---|---|
| Provisioner | TrueNAS CSI |
| Protocol | NFS |
| Default class | No |
| Reclaim policy | Retain |
| Volume expansion | Enabled |
| Binding mode | Immediate |
| Mount option | nfsvers=4.1 |
| Compression | LZ4 |
| Sync | STANDARD |
| Root squash | true |

The StorageClass is not the default class. PVCs must explicitly
request `truenas-nfs`.

### truenas-iscsi (thin zvols)

The `truenas-iscsi` class creates a ZVOL per volume under
`Storage/k8s/iscsi`. Each ZVOL is shared over iSCSI and formatted ext4.

| Setting | Value |
|---|---|
| Reclaim policy | Retain |
| Volume expansion | Enabled |
| Binding mode | Immediate |
| Mount option | discard |
| Compression | LZ4 |
| Sync | STANDARD |
| volblocksize | 16K |
| Sparse (thin) | true |

- **Thin zvols.** `sparse = "true"` creates zvols without a
  refreservation, so a volume only uses the pool space it has written. The
  driver keeps a thin zvol thin when it is expanded; it only raises the
  refreservation of zvols that already have one.
- **Discard.** ext4 is mounted with `discard`, so deleting files sends
  UNMAP to TrueNAS and the freed blocks return to the pool. The TrueNAS
  target advertises UNMAP (`provisioning_mode` is `unmap` on the nodes). On
  a thick zvol the freed space stays reserved, and blocks that a ZFS
  snapshot still references are not freed.
- **Existing volumes.** The five iSCSI zvols that existed before
  2026-12-13 (CouchDB, n8n, immich-postgres, Prometheus, Alertmanager) were
  created thick. Their `refreservation` was set to `none` by hand on
  2026-12-13, so they are thin now. A PV copies its mount options when it
  is created, so on 2026-12-15 `spec.mountOptions: [discard]` was patched
  onto these five PVs by hand and each volume was remounted. All five now
  mount `rw` with `discard`. Space freed before 2026-12-15 was not
  reclaimed; that needs a one-time `fstrim` (not done).
- **Remounting a volume.** Mount options apply when the node stages the
  volume, and the node only unstages it when no pod on that node uses it
  any more. A `kubectl rollout restart` with `Recreate` can start the new
  pod on the same node before the volume is unmounted, so it keeps the
  old options (this happened with n8n). Reliable: scale the Deployment to
  0, wait until the PV no longer appears in `/proc/mounts` on the node and
  its VolumeAttachment is gone, then scale back up. For the Prometheus and
  Alertmanager StatefulSet pods, deleting the pod was enough. Check with
  `talosctl -n <node-ip> read /proc/mounts | grep <pv-name>`.
- **Overcommit risk.** Thin zvols can promise more space than the pool
  has. If the `Storage` pool fills up, writes to a zvol fail, and ext4
  remounts the volume read-only: the same failure as on 2026-12-10. The
  pool also holds the NFS shares. An NFS PV's capacity is only declared:
  without a quota it reserves nothing in the pool, and its real usage can
  be far lower (the Immich PV declares 1 TiB but uses about 44 GiB). Watch
  pool usage: set up TrueNAS email alerts for pool usage.
- **Changing parameters.** Kubernetes does not allow changes to a
  StorageClass's `parameters`, so a Helm upgrade that changes them fails.
  Delete the class (`kubectl delete storageclass truenas-iscsi`) and apply
  right away. Existing PVs and PVCs are not affected, but no iSCSI volume
  can be created or expanded while the class is missing. `mountOptions`
  can be changed in place but only apply to new PVs.

### iSCSI timeout

When TrueNAS stops answering, the kernel holds all I/O to an iSCSI volume
for `recovery_tmo` seconds. After that it fails the I/O, ext4 aborts its
journal, and the volume stays read-only until it is mounted again. The
countdown starts after the iSCSI ping fails, up to about 10 s into the
outage.

**It is 600 s here; the default is 120 s.** The DaemonSet `iscsi-timeout`
(namespace `truenas-csi`, `storage/truenas-csi/iscsi-timeout.tf`) runs on
every node that is not a control-plane node. Every 15 s it writes 600 to
the sessions that have another value.

Why 600 s:

- A reboot of clanker-03 plus the TrueNAS boot takes about 2 to 3 minutes,
  which is longer than 120 s.
- 300 s would cover that too, but with little margin for a slow boot or a
  second reboot.
- The extra cost only exists while TrueNAS is away: unmounts, drains and
  pods that are `Terminating` can hang for up to 10 minutes instead of 2.
  NFS volumes wait without any limit anyway.
- It does not cover long stalls. On 2026-12-10 TrueNAS was away once for
  about 10 minutes and once for about 19 (see "Storage stalls" in
  `operations.md`).

**Never force-delete a pod that uses an iSCSI volume, and never use the
`node.kubernetes.io/out-of-service` taint, while its old node may still be
running.** Both let another node mount the volume. The old node can hold
writes for up to 10 minutes and still send them when it reaches TrueNAS
again, which corrupts the filesystem. The CSI driver does not block the old
node. Power the old node's VM off first, and check in Proxmox that it is
off.

Why a DaemonSet:

- truenas-csi 1.4.0 has no StorageClass parameter for it and only sets the
  CHAP credentials at login.
- The driver runs `iscsiadm` in the host's mount namespace. An
  `ExtensionServiceConfig` only adds files inside the iscsid container, so
  it has no effect there. Talos 1.13 has no way to create
  `/etc/iscsi/iscsid.conf` on the host.
- Talos 1.14.8 and later can, with an `EtcFileConfig` document. Replace the
  DaemonSet with that after the upgrade (see the follow-ups in
  `operations.md`).

Limits: a new session has 120 s until the next round (at most 15 s), and
the kernel refuses a new value once a session is down. Removing the
DaemonSet does not reset sessions that are already at 600 s.

Check the values:

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl -n truenas-csi logs ds/iscsi-timeout --prefix --all-pods
talosctl -n <node-ip> ls /sys/class/iscsi_session
talosctl -n <node-ip> read /sys/class/iscsi_session/<session>/recovery_tmo
```

## Current application volumes

| Application | PVC | Capacity | Access mode |
|---|---|---:|---|
| Grafana | grafana-data-iscsi (iSCSI) | 5 GiB | RWO |
| Minecraft | minecraft-data (iSCSI) | 30 GiB | RWO |
| Grafana (old, unused backup until 2026-12-31) | grafana-data | 5 GiB | RWX |
| ntfy | ntfy-data | 2 GiB | RWX |
| CrowdSec | chart-managed data PVC | 1 GiB | RWO |
| CrowdSec | chart-managed config PVC | 100 MiB | RWO |
| Prometheus | prometheus-prometheus-db-prometheus-prometheus-0 (iSCSI) | 20 GiB | RWO |
| Alertmanager | alertmanager-main-db-alertmanager-main-0 (iSCSI) | 1 GiB | RWO |

Prometheus and Alertmanager get their PVCs from the operator
(`storage.volumeClaimTemplate`). Their StatefulSets keep the PVCs when
the pods or the custom resources are deleted.

To move an app to another volume or StorageClass, use the
[PVC migration runbook](runbooks/pvc-migration/README.md).

## NFS permissions

The NFS StorageClass enables root squash.

A container running as root inside Kubernetes must not be assumed
to have root privileges on the TrueNAS export.

Applications that write to NFS must use an identity compatible
with the dataset permissions.

ntfy currently runs as UID/GID 1000.

Grafana has been on iSCSI since 2026-12-17. Its files on the old NFS
volume belong to UID 0 and GID 472; on the new volume they belong to
UID/GID 472, the user Grafana runs as. The Helm chart's init-chown-data
behavior stays disabled, because `fsGroup: 472` is enough.

Verify actual dataset ownership and ACLs before changing application
UIDs or GIDs.

## Reclaim policy

The StorageClass uses:

`Retain`

When a PVC is deleted, its PV and underlying TrueNAS data are
not automatically guaranteed to be deleted.

This protects data against some accidental deletion scenarios,
but it also means unused volumes can remain after an application
is removed.

Never delete retained PVs or TrueNAS datasets until their contents
and ownership have been reviewed.

## Verification commands

Run from the `Cluster` directory.

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl get storageclass
```

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl get pvc -A
```

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl get pv
```

Inspect a particular volume:

```bash
KUBECONFIG=../Infrastructure/kubeconfig kubectl describe pvc ntfy-data -n ntfy
```

## Persistence testing

A separate TrueNAS test PVC was dynamically provisioned and
verified to retain data after pod recreation.

The ntfy PVC has been confirmed Bound and the ntfy application
has been confirmed healthy. A separate ntfy-specific pod
recreation test should be performed before describing ntfy's
recreation recovery as independently verified.

## Storage improvements

- Configure backups for application data.
- Monitor PVC capacity and storage consumption.
- Define a cleanup procedure for retained PVs.
- Document TrueNAS snapshot and replication policy.
- Test application-level restores, not only volume provisioning.
