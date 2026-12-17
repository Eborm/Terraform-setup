# The chart hardcodes --v=5 for the sidecars. At that level these two log the
# StorageClass parameters, including the CHAP secret.
param(
    [Parameter(Mandatory = $true)][int]$ProvisionerLogLevel,
    [Parameter(Mandatory = $true)][int]$AttacherLogLevel
)

$ErrorActionPreference = "Stop"

$manifest = [Console]::In.ReadToEnd()

$pattern = '(?m)(name:\s*iscsi-dir\s*\n\s*hostPath:\s*\n\s*path:\s*/etc/iscsi\s*\n\s*type:\s*)Directory\b'
$matches = [regex]::Matches($manifest, $pattern)

if ($matches.Count -ne 1) {
    throw "Expected exactly one TrueNAS CSI iscsi-dir hostPath, found $($matches.Count)"
}

$patched = [regex]::Replace($manifest, $pattern, '${1}DirectoryOrCreate', 1)

$levels = [ordered]@{
    "csi-provisioner" = $ProvisionerLogLevel
    "csi-attacher"    = $AttacherLogLevel
}

foreach ($container in $levels.Keys) {
    # From the container name to its first --v flag, without passing another name.
    $flag = "(?m)(^[ \t]*-[ \t]*name:[ \t]*$container[ \t]*\r?\n(?:(?![ \t]*-[ \t]*name:).*\n)*?[ \t]*-[ \t]*`"?--v=)\d+"
    $count = [regex]::Matches($patched, $flag).Count

    if ($count -ne 1) {
        throw "Expected exactly one --v flag for $container, found $count"
    }

    $patched = [regex]::Replace($patched, $flag, "`${1}$($levels[$container])")
}

[Console]::Out.Write($patched)
