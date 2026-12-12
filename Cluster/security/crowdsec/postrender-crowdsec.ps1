# Works around crowdsecurity/helm-charts issue #366: the chart hardcodes a
# 50Mi memory limit on the agent's wait-for-lapi-and-register init container.
# cscli (about 110 MB) then thrashes the page cache and can hang for minutes,
# which happened after node reboots on 2026-12-10 and 2026-12-12.
# Raises only that limit to 256Mi. Remove when the issue is fixed upstream.

$ErrorActionPreference = "Stop"

$manifest = [Console]::In.ReadToEnd()

$pattern = '(?m)(-\s*name:\s*wait-for-lapi-and-register\s*\n(?:[ \t]+[^\n]*\n)*?[ \t]*limits:\s*\n[ \t]*memory:\s*)50Mi\b'
$found = [regex]::Matches($manifest, $pattern)

if ($found.Count -ne 1) {
    throw "Expected exactly one CrowdSec wait-for-lapi-and-register 50Mi memory limit, found $($found.Count)"
}

$patched = [regex]::Replace($manifest, $pattern, '${1}256Mi', 1)
[Console]::Out.Write($patched)
