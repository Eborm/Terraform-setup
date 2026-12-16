#!/usr/bin/env bash
set -euo pipefail

# Works around crowdsecurity/helm-charts issue #366: the chart hardcodes a
# 50Mi memory limit on the wait-for-lapi-and-register init container of the
# agent DaemonSet and the AppSec Deployment. cscli (about 110 MB) then
# thrashes the page cache and can hang for minutes, which happened after
# node reboots on 2026-12-10 and 2026-12-12.
# Raises only those limits to 256Mi. Remove when the issue is fixed upstream.

awk '
/^---/ {
    kind = ""
    init = 0
    limits = 0
}

/^kind:[[:space:]]*/ {
    kind = $2
}

{
    if ((kind == "DaemonSet" || kind == "Deployment") &&
        $0 ~ /^[[:space:]]*-[[:space:]]*name:[[:space:]]*wait-for-lapi-and-register[[:space:]]*$/) {
        init = 1
        limits = 0
        seen[kind]++
    }
    else if (init && $0 ~ /^[[:space:]]*limits:[[:space:]]*$/) {
        limits = 1
    }
    else if (init && $0 ~ /^[[:space:]]*requests:[[:space:]]*$/) {
        limits = 0
    }
    else if (init && limits && $0 ~ /^[[:space:]]*memory:[[:space:]]*50Mi[[:space:]]*$/) {
        sub(/50Mi[[:space:]]*$/, "256Mi")
        found[kind]++
        init = 0
        limits = 0
    }
    else if (init && $0 ~ /^[[:space:]]*-[[:space:]]*name:/) {
        init = 0
        limits = 0
    }

    print
}

END {
    # The agent DaemonSet always has the init container; the AppSec
    # Deployment only when AppSec is enabled. Every one seen must be patched.
    if (found["DaemonSet"] != 1 || seen["DaemonSet"] != 1) {
        print "Expected exactly one CrowdSec agent wait-for-lapi-and-register 50Mi memory limit to patch, found " found["DaemonSet"]+0 > "/dev/stderr"
        exit 1
    }
    if (seen["Deployment"] > 1 || found["Deployment"] != seen["Deployment"]) {
        print "Expected the AppSec wait-for-lapi-and-register 50Mi memory limit to patch, saw " seen["Deployment"]+0 " and patched " found["Deployment"]+0 > "/dev/stderr"
        exit 1
    }
}
'
