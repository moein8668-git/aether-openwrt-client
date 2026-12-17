# deploy.ps1 - push files/ overlay to the lab router (keeps its UCI config unless -Config)
param(
    [Parameter(Mandatory)]
    [ValidatePattern('\A[a-zA-Z0-9][a-zA-Z0-9.-]*\z')]
    [string]$RouterHost,
    [switch]$Config
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tarfile = [IO.Path]::GetTempFileName()
$router = "root@$RouterHost"
$remote = '/tmp/aether-' + [guid]::NewGuid().ToString('N') + '.tar'
try {
    $paths = git -C $root ls-files -- files
    if ($LASTEXITCODE -or !$paths) { throw 'Cannot list client files' }
    $entries = $paths | ForEach-Object { $_.Substring(6) } |
        Where-Object { $Config -or $_ -ne 'etc/config/aether' }
    tar -cf $tarfile -C (Join-Path $root 'files') @entries
    if ($LASTEXITCODE) { throw 'Archive failed' }
    scp -O -o BatchMode=yes $tarfile "${router}:$remote"
    if ($LASTEXITCODE) { throw 'Upload failed' }
    $protect = if ($Config) { 'chmod 600 /etc/config/aether && ' } else { '' }
    ssh -o BatchMode=yes $router "set -e; trap 'rm -f $remote' EXIT; tar -xf $remote -C /; ${protect}chmod 755 /usr/bin/aether-ctl /usr/bin/aether-run /usr/bin/aether-watchdog /etc/init.d/aether; chmod 644 /usr/share/aether/validate.sh /usr/share/rpcd/acl.d/luci-app-aether.json /usr/share/luci/menu.d/luci-app-aether.json /www/luci-static/resources/view/aether.js; rm -f /tmp/luci-indexcache; /etc/init.d/rpcd restart"
    if ($LASTEXITCODE) { throw 'Remote deployment failed' }
} finally {
    Remove-Item -LiteralPath $tarfile
}
