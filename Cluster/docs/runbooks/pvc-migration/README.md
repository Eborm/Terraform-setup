# Moving an app's data to another PVC

Copies everything from one PVC to a new, empty one with a one-off Job, and
checks the result. Nothing here is managed by Terraform: the Job exists
only during the window.

| File | Purpose |
|---|---|
| `copy.py` | Copies, compares checksums, runs `PRAGMA integrity_check` |
| `job.yaml` | Job template, filled in with `envsubst` |

## When to use it

- Moving a small app to another StorageClass, for example SQLite from
  `truenas-nfs` to `truenas-iscsi`.
- Moving to a smaller volume (a PVC can grow, but not shrink).

Do not use it for:

- PostgreSQL or another database server: use its own dump and restore.
- An app that cannot be stopped.
- Data that contains hard links, ACLs or files of several owners. Every
  file becomes owned by the UID/GID the Job runs as. Permissions, times
  and symlinks are kept.

Every file is read several times for the checksums, so a large volume
takes a while. The Job stops after one hour (`activeDeadlineSeconds`).

## Parameters

| Variable | Meaning | Grafana example |
|---|---|---|
| `NAMESPACE` | Namespace of both PVCs | `monitoring` |
| `SOURCE_PVC` | Old PVC, mounted read-only | `grafana-data` |
| `TARGET_PVC` | New, empty PVC | `grafana-data-iscsi` |
| `APP_UID`, `APP_GID` | The IDs the app runs as | `472`, `472` |
| `SQLITE_FILES` | SQLite files that must exist, comma-separated, relative to the volume root; may be empty | `grafana.db` |
| `FORCE` | `true` **erases the target** before copying | `false` |

Every SQLite file the script finds is checked, also when it is not listed.
Listing a file makes the Job fail if it is missing.

## Before the window

1. Add the new PVC to Terraform and apply only that. Keep the old PVC in
   the code; its StorageClass must use `Retain`.
2. Prepare the change that points the app at the new PVC, and save its
   plan. It must not change anything else. Do not apply it yet.
3. Write down what to compare afterwards (number of items, users, rules).

## The window

Run from the `Cluster` directory, all in one shell. The commands assume a
Deployment.

1. Set the parameters:

   ```bash
   export KUBECONFIG=../Infrastructure/kubeconfig
   export NAMESPACE=monitoring SOURCE_PVC=grafana-data TARGET_PVC=grafana-data-iscsi
   export APP_UID=472 APP_GID=472 SQLITE_FILES=grafana.db FORCE=false
   APP=grafana
   OLD_PV=$(kubectl -n "$NAMESPACE" get pvc "$SOURCE_PVC" -o jsonpath='{.spec.volumeName}')
   ```

2. If the app has an uptime probe, silence SiteDown for that target and
   note the ID:

   ```bash
   kubectl -n monitoring exec alertmanager-main-0 -c alertmanager -- \
     amtool silence add alertname=SiteDown target="$APP" --duration=30m \
     --author=maintenance --comment="Move $APP data" --alertmanager.url=http://localhost:9093
   ```

3. Scale the app to 0:

   ```bash
   kubectl -n "$NAMESPACE" scale deploy/"$APP" --replicas=0
   ```

4. Wait until the old volume is unmounted. Repeat this until it prints
   nothing:

   ```bash
   kubectl get volumeattachments | grep "$OLD_PV"
   ```

5. Run the copy:

   ```bash
   kubectl -n "$NAMESPACE" create configmap pvc-migration-script \
     --from-file=docs/runbooks/pvc-migration/copy.py
   envsubst < docs/runbooks/pvc-migration/job.yaml | kubectl apply -f -
   kubectl -n "$NAMESPACE" logs -f job/pvc-migration --pod-running-timeout=5m
   kubectl -n "$NAMESPACE" get job pvc-migration
   ```

   Continue only if the log ends with `done` and the Job is `Complete`.

6. Delete the Job and the ConfigMap. The app may start on another node,
   and an RWO volume must be released first:

   ```bash
   kubectl -n "$NAMESPACE" delete job/pvc-migration configmap/pvc-migration-script
   ```

7. Apply the saved plan. This also scales the app back to 1. Check with
   `kubectl get deploy`.
8. Verify:
   - the new volume is mounted `rw` (and with `discard` on iSCSI):
     `talosctl -n <node-ip> read /proc/mounts | grep <new-pv>`;
   - the app's content matches what you wrote down;
   - the log has no database or permission errors;
   - the public URL answers and the uptime probe is back to 1.
9. Expire the silence:

   ```bash
   kubectl -n monitoring exec alertmanager-main-0 -c alertmanager -- \
     amtool silence expire <silence-id> --alertmanager.url=http://localhost:9093
   ```

Keep the old PVC for about two weeks, with a dated follow-up in
`docs/operations.md`.

### If something fails

- **The Job fails:** the old volume is unchanged. Delete the Job and the
  ConfigMap, and scale the app back to 1 without applying the plan.
- **The app fails on the new volume:** point it back at the old PVC.
  Anything it wrote after the move is then missing. If SQLite's WAL mode
  was turned on, turn it off before going back to NFS.

## The rerun guard

The danger is a second run after the app has used the new volume: it
would replace newer data with the old copy.

- **The script refuses to run if the target contains anything at all**,
  and the Job fails. The only exception is the empty `lost+found`
  directory that ext4 creates.
- **`FORCE=true` switches the guard off.** It erases the target and
  copies again. Use it only to retry a failed copy, when the app has
  never started on the new volume. Any other value counts as false.

Two gaps remain:

- With `FORCE=true` the script cannot tell a failed copy from live data.
  Set it back to `false` right after the retry.
- The script cannot see whether the app is stopped. It fails when a file
  changes while it is being copied, but not when a file changes after
  its turn. Steps 3 and 4 are what make the copy consistent.

The version used for Grafana had a weaker guard: it only checked whether
`grafana.db` existed on the target. If that one file had been missing, for
example halfway through a restore, a rerun would have erased the rest and
copied the old data.

## Example: Grafana, 2026-12-17

NFS (`grafana-data`) to iSCSI (`grafana-data-iscsi`), Grafana 13.2.3.

| Time (UTC) | Step |
|---|---|
| 14:17:02 | SiteDown silenced for grafana |
| 14:17:03 | Scaled to 0 |
| 14:17:09 | Old volume unmounted |
| about 14:17:43 | New PVC bound (33 s, part of the same apply) |
| about 14:18:20 | Copy finished: 548 files, 57.9 MB; `integrity_check` ok |
| 14:18:37 | Grafana ready on the new volume |
| 14:23:46 | Checks done, silence expired |

Down for about a minute and a half. Differences from this runbook:

- The Job was a Terraform resource that the Helm release depended on. It
  was removed right afterwards, because a later apply could have recreated
  it. That is why this version is not in Terraform.
- The PVC was created inside the window. Creating it beforehand saves
  about 30 seconds.
- The files belonged to UID 0 on NFS and belong to UID 472 now.
- SQLite's WAL mode was turned on in the same change, because the
  database left NFS.

This generic version was tested on sample data, and the API server
accepted the template in a dry run. It has not done a real migration yet.
