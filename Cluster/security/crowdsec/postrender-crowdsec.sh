#!/usr/bin/env bash
set -euo pipefail

# Works around crowdsecurity/helm-charts issue #366: the chart hardcodes a
# 50Mi memory limit on the agent's wait-for-lapi-and-register init container.
# cscli (about 110 MB) then thrashes the page cache and can hang for minutes,
# which happened after node reboots on 2026-12-10 and 2026-12-12.
# Raises only that limit to 256Mi. Remove when the issue is fixed upstream.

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
    if (kind == "DaemonSet" &&
        $0 ~ /^[[:space:]]*-[[:space:]]*name:[[:space:]]*wait-for-lapi-and-register[[:space:]]*$/) {
        init = 1
        limits = 0
    }
    else if (init && $0 ~ /^[[:space:]]*limits:[[:space:]]*$/) {
        limits = 1
    }
    else if (init && $0 ~ /^[[:space:]]*requests:[[:space:]]*$/) {
        limits = 0
    }
    else if (init && limits && $0 ~ /^[[:space:]]*memory:[[:space:]]*50Mi[[:space:]]*$/) {
        sub(/50Mi[[:space:]]*$/, "256Mi")
        found++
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
    if (found != 1) {
        print "Expected exactly one CrowdSec wait-for-lapi-and-register 50Mi memory limit to patch, found " found+0 > "/dev/stderr"
        exit 1
    }
}
'
