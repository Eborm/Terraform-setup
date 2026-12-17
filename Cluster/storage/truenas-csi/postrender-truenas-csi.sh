#!/usr/bin/env bash
set -euo pipefail

# Usage: postrender-truenas-csi.sh <csi-provisioner log level> <csi-attacher log level>
# The chart hardcodes --v=5 for the sidecars. At that level these two log the
# StorageClass parameters, including the CHAP secret.
provisioner_level="${1:?csi-provisioner log level missing}"
attacher_level="${2:?csi-attacher log level missing}"

awk -v provisioner_level="$provisioner_level" -v attacher_level="$attacher_level" '
{
    if ($0 ~ /^[[:space:]]*-[[:space:]]*name:/) {
        container = $NF
    }
    else if ($0 ~ /^[[:space:]]*-[[:space:]]*"?--v=[0-9]+"?[[:space:]]*$/) {
        if (container == "csi-provisioner") {
            sub(/--v=[0-9]+/, "--v=" provisioner_level)
            provisioner++
        }
        else if (container == "csi-attacher") {
            sub(/--v=[0-9]+/, "--v=" attacher_level)
            attacher++
        }
    }

    if ($0 ~ /^[[:space:]]*-[[:space:]]*name:[[:space:]]*iscsi-dir[[:space:]]*$/) {
        iscsi = 1
        hostpath = 0
        iscsi_path = 0
    }
    else if (iscsi && $0 ~ /^[[:space:]]*hostPath:[[:space:]]*$/) {
        hostpath = 1
    }
    else if (iscsi && hostpath && $0 ~ /^[[:space:]]*path:[[:space:]]*\/etc\/iscsi[[:space:]]*$/) {
        iscsi_path = 1
    }
    else if (iscsi && hostpath && iscsi_path &&
             $0 ~ /^[[:space:]]*type:[[:space:]]*Directory[[:space:]]*$/) {
        sub(/Directory[[:space:]]*$/, "DirectoryOrCreate")
        found++
        iscsi = 0
        hostpath = 0
        iscsi_path = 0
    }
    else if (iscsi && $0 ~ /^[[:space:]]*-[[:space:]]*name:/) {
        iscsi = 0
        hostpath = 0
        iscsi_path = 0
    }

    print
}

END {
    if (found != 1) {
        print "Expected exactly one TrueNAS CSI iscsi-dir hostPath to patch, found " found > "/dev/stderr"
        exit 1
    }
    if (provisioner != 1 || attacher != 1) {
        print "Expected exactly one --v flag for csi-provisioner and csi-attacher, found " provisioner + 0 " and " attacher + 0 > "/dev/stderr"
        exit 1
    }
}
'