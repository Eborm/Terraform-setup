# Works around crowdsecurity/helm-charts issue #366: the chart hardcodes a
# 50Mi memory limit on the wait-for-lapi-and-register init container of the
# agent DaemonSet and the AppSec Deployment. cscli (about 110 MB) then
# thrashes the page cache and can hang for minutes, which happened after
# node reboots on 2026-12-10 and 2026-12-12.
# Raises only those limits to 256Mi. Remove when the issue is fixed upstream.

$ErrorActionPreference = "Stop"

$manifest = [Console]::In.ReadToEnd()

$pattern = '(?m)(-\s*name:\s*wait-for-lapi-and-register\s*\n(?:[ \t]+[^\n]*\n)*?[ \t]*limits:\s*\n[ \t]*memory:\s*)50Mi\b'
$found = [regex]::Matches($manifest, $pattern)
$seen = [regex]::Matches($manifest, '(?m)-\s*name:\s*wait-for-lapi-and-register\s*$')

# The agent DaemonSet always has the init container; the AppSec Deployment
# only when AppSec is enabled. Every one seen must be patched.
if ($found.Count -lt 1 -or $found.Count -gt 2 -or $found.Count -ne $seen.Count) {
    throw "Expected one or two CrowdSec wait-for-lapi-and-register 50Mi memory limits (agent, AppSec), found $($found.Count) of $($seen.Count)"
}

$patched = [regex]::Replace($manifest, $pattern, '${1}256Mi')
[Console]::Out.Write($patched)
