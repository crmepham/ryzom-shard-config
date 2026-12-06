<#
.SYNOPSIS
  Brings the installer downloads of https://ryzom.mepham.uk/download/ up to the live client patch, so a fresh install
  starts with the latest client and data instead of patching up from an older one.
.DESCRIPTION
  Run it after every client patch, once the patch is live (nel.domain patch_version set) and d2_client_install.py has
  filled pipeline\client_install\win64 with that version:
  1. checks that the newest patch version in pipeline\client_patch\patch is the live one (else stops, see -Force)
  2. pack_installer_packages.ps1: classicplus_client_win64.7z, classicplus_data.7z, client_classicplus.cfg
  3. build_installer.ps1 with the new data sizes (the installer embeds them): RyzomClassicPlusInstaller.zip and its
     self-update files (installer_update.ini, RyzomClassicPlusInstaller_update.7z), with a new installer version
  4. uploads all six over ONE ssh connection (ufw rate-limits ssh) into a staging folder, checks their sha256 there,
     then moves them into /srv/classicplus-dl/download: the archives first and installer_update.ini last, so an
     installer that updates itself never finds an ini pointing at files that are not there yet
.EXAMPLE
  .\publish_installer_downloads.ps1
  .\publish_installer_downloads.ps1 -NoUpload     # build everything, upload nothing
#>
[CmdletBinding()]
param(
    [string]$Root = 'E:\ryzomcore_next',
    # build and upload even if the newest local patch is not the live one
    [switch]$Force,
    # build only
    [switch]$NoUpload,
    [string]$VpsHost = 'ryzom-vps',
    [string]$RemoteDir = '/srv/classicplus-dl/download'
)
$ErrorActionPreference = 'Stop'
# the Visual Studio environment of the installer build calls vswhere.exe, which is not on every PATH
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer'
if ((Test-Path $vswhere) -and ($env:PATH -notlike "*$vswhere*")) { $env:PATH = "$vswhere;$env:PATH" }
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$out = Join-Path $Root 'pipeline\installer_packages'
$inst = Join-Path $Root 'pipeline\client_install\win64'

# --- 1. the local patch is the live one
$ver = Get-ChildItem (Join-Path $Root 'pipeline\client_patch\patch') -Directory | Where-Object { $_.Name -match '^\d{5}$' } |
    Sort-Object Name | Select-Object -Last 1
if (-not $ver) { throw 'no NNNNN version directory in pipeline\client_patch\patch' }
$local = [int]$ver.Name
$live = [int]((& ssh $VpsHost "sudo -n mysql -N -e 'select patch_version from nel.domain where domain_id=60'") | Select-Object -First 1)
Write-Host "newest local patch $local, live patch $live"
if ($local -ne $live -and -not $Force) {
    throw "the newest local patch ($local) is not the live one ($live): publish the patch first, or pass -Force"
}

# --- 2. archives
& (Join-Path $here '..\client\pack_installer_packages.ps1') -Root $Root
$dataArc = Join-Path $out 'classicplus_data.7z'
$compressed = (Get-Item $dataArc).Length
$uncompressed = [UInt64]0
foreach ($d in Get-ChildItem $inst -Directory) {
    $uncompressed += [UInt64]((Get-ChildItem $d.FullName -Recurse -File | Measure-Object Length -Sum).Sum)
}
Write-Host "data archive: $compressed bytes, $uncompressed once extracted"

# --- 3. installer, with the sizes of this archive
& (Join-Path $here 'build_installer.ps1') -DataCompressedSize $compressed -DataUncompressedSize $uncompressed

# sizes for the Clients page of the account tool: what a fresh install downloads, and the disk space it takes
$downloadBytes = [UInt64]0
foreach ($f in 'RyzomClassicPlusInstaller.zip', 'classicplus_data.7z', 'classicplus_client_win64.7z') {
    $downloadBytes += [UInt64](Get-Item (Join-Path $out $f)).Length
}
$installBytes = [UInt64]((Get-ChildItem $inst -Recurse -File | Measure-Object Length -Sum).Sum)
$sizesJson = "{`"download_bytes`": $downloadBytes, `"install_bytes`": $installBytes, `"patch`": $local}"
[IO.File]::WriteAllText((Join-Path $out 'client_sizes.json'), $sizesJson + "`n")
Write-Host "client_sizes.json: $sizesJson"

if ($NoUpload) { Write-Host 'built, not uploaded (-NoUpload)'; exit 0 }

# --- 4. upload: archives first, the installer, its update ini last
$files = @('classicplus_data.7z', 'classicplus_client_win64.7z', 'client_classicplus.cfg',
           'RyzomClassicPlusInstaller.zip', 'RyzomClassicPlusInstaller_update.7z', 'client_sizes.json', 'installer_update.ini')
foreach ($f in $files) { if (-not (Test-Path (Join-Path $out $f))) { throw "missing $f in $out" } }
$sums = @{}
foreach ($f in $files) { $sums[$f] = (Get-FileHash (Join-Path $out $f) -Algorithm SHA256).Hash.ToLower() }

$moves = ($files | ForEach-Object { "mv `$s/$_ $RemoteDir/$_" }) -join '; '
$remote = "set -e; s=`$(mktemp -d $RemoteDir/.incoming.XXXXXX); tar xf - -C `$s; cd `$s; sha256sum $($files -join ' ') > `$s/.sums; " +
          "cat `$s/.sums; $moves; rm -f `$s/.sums; rmdir `$s"
# PowerShell 5.1 pipes between programs as text, which breaks binary data: let cmd pipe tar into ssh
$cmdLine = "tar.exe -cf - -C `"$out`" $($files -join ' ') | ssh $VpsHost `"$remote`""
$result = & cmd /c $cmdLine
if ($LASTEXITCODE -ne 0) { throw "upload failed: $result" }
foreach ($f in $files) {
    $ok = $false
    foreach ($l in $result) {
        if ($l -match '^([0-9a-f]{64})\s+(\S+)$' -and $Matches[2] -eq $f -and $Matches[1] -eq $sums[$f]) { $ok = $true }
    }
    if (-not $ok) { throw "checksum differs on the VPS for $f" }
}
Write-Host "published to $RemoteDir with the client of patch $local"
