# Builds the installer packages from pipeline\client_install\win64 (the d2_client_install.py output) into
# pipeline\installer_packages:
#   classicplus_client_win64.7z  exe, dlls, VC++ runtime, client_default.cfg (files at the root of the install tree)
#   classicplus_data.7z          data\, cfg\, examples\, user\, unpack\, sound_live\ (the folders)
#   client_classicplus.cfg       copy of client_default.cfg (cfg_download_url of the installer ini)
# unpack\ is seeded with ryzom_NNNNN.idx and the .bnp of the categories that are unpacked (cfg, exedll, fonts, user ...),
# so a fresh install is "up to date" for the patcher and does not redownload them.
# Archives are LZMA2, non-solid (the installer's 7z reader holds one block in memory at a time), no BCJ filter.
param(
	[string]$Root = "E:\ryzomcore_next",
	[switch]$SkipSeedUnpack,
	[switch]$ClientOnly   # only rebuild classicplus_client_win64.7z and client_classicplus.cfg (binaries changed, data did not)
)
$ErrorActionPreference = "Stop"
$7za = "E:\2026q4_external_v143_x64\bin\7za.exe"
$inst = Join-Path $Root "pipeline\client_install\win64"
$patch = Join-Path $Root "pipeline\client_patch"
$out = Join-Path $Root "pipeline\installer_packages"
New-Item -ItemType Directory -Force -Path $out | Out-Null

if (-not $ClientOnly) {
# the live sound set is a loose folder, not part of the patch
$soundSrc = Join-Path $Root "pipeline\client_dev\sound_live"
$soundDst = Join-Path $inst "sound_live"
robocopy $soundSrc $soundDst /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy sound_live failed" }

if (-not $SkipSeedUnpack) {
	$unpack = Join-Path $inst "unpack"
	New-Item -ItemType Directory -Force -Path $unpack | Out-Null
	# newest version directory of the patch output
	$ver = Get-ChildItem (Join-Path $patch "patch") -Directory | Where-Object { $_.Name -match '^\d{5}$' } | Sort-Object Name | Select-Object -Last 1
	if (-not $ver) { throw "no NNNNN version directory in $patch" }
	Get-ChildItem $unpack -Filter "ryzom_*.idx" | Remove-Item -Force
	Copy-Item (Join-Path $ver.FullName ("ryzom_" + $ver.Name + ".idx")) $unpack -Force
	# categories with an UnpackTo: the patcher keeps their .bnp in unpack\ (the files inside are unpacked into the tree)
	$xml = Get-Content (Join-Path $patch "ryzom.xml") -Raw
	foreach ($m in [regex]::Matches($xml, '(?s)<_Category>(.*?)</_Category>')) {
		$c = $m.Groups[1].Value
		# the generic main_exedll is dropped by the client when a main_exedll_<platform> category exists
		if ($c -match '_UnpackTo' -and $c -notmatch '_Name type="STRING" value="main_exedll"') {
			foreach ($f in [regex]::Matches($c, '<_Files type="STRING" value="([^"]+\.bnp)"')) {
				$name = $f.Groups[1].Value
				Copy-Item (Join-Path $patch "bnp\$name") (Join-Path $unpack $name) -Force
			}
		}
	}
}

# d2 copies the data .bnp without their timestamps; the patcher recognises a file as version N by size and time (it falls
# back to hashing all 7 GB otherwise), so give them the time of the patch generator's bnp (the time the idx records)
foreach ($f in Get-ChildItem (Join-Path $inst "data") -Filter "*.bnp") {
	$srcBnp = Join-Path $patch ("bnp\" + $f.Name)
	if (Test-Path $srcBnp) { $f.LastWriteTimeUtc = (Get-Item $srcBnp).LastWriteTimeUtc }
}

}

$clientArc = Join-Path $out "classicplus_client_win64.7z"
$dataArc = Join-Path $out "classicplus_data.7z"
Remove-Item $clientArc -ErrorAction SilentlyContinue
if (-not $ClientOnly) { Remove-Item $dataArc -ErrorAction SilentlyContinue }
$opts = @("-t7z", "-m0=lzma2", "-mx=5", "-ms=off", "-mf=off", "-mmt=on")

Push-Location $inst
try {
	$rootFiles = Get-ChildItem $inst -File | ForEach-Object { $_.Name }
	& $7za a @opts $clientArc @rootFiles | Out-Host
	if ($LASTEXITCODE -ne 0) { throw "7za client failed" }
	if (-not $ClientOnly) {
		$dirs = Get-ChildItem $inst -Directory | ForEach-Object { $_.Name }
		& $7za a @opts $dataArc @dirs | Out-Host
		if ($LASTEXITCODE -ne 0) { throw "7za data failed" }
	}
} finally { Pop-Location }

Copy-Item (Join-Path $inst "client_default.cfg") (Join-Path $out "client_classicplus.cfg") -Force

function Sum($path) { (Get-ChildItem $path -Recurse -File | Measure-Object Length -Sum).Sum }
$cu = ($rootFiles | ForEach-Object { (Get-Item (Join-Path $inst $_)).Length } | Measure-Object -Sum).Sum
if ($ClientOnly) { exit 0 }
$du = 0; foreach ($d in $dirs) { $du += Sum (Join-Path $inst $d) }
Write-Host ""
Write-Host ("client: compressed {0} uncompressed {1}" -f (Get-Item $clientArc).Length, $cu)
Write-Host ("data:   data_compressed_size={0} data_uncompressed_size={1}" -f (Get-Item $dataArc).Length, $du)
