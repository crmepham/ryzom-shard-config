# Generates the Classic+ client_default.cfg from the fork's code/ryzom/client/client_default.cfg.
# The result goes to pipeline\cfg_override\client_default.cfg, which the exedll_win64 pipeline project reads first
# (see make_patch.ps1 / README.md). No credentials in it: patch URLs come from the login answer.
param(
	[string]$Root = "E:\ryzomcore_next",
	[string]$HostName = "ryzom.mepham.uk",
	[string]$App = "prod",
	[string]$Note = ""   # optional marker comment appended to the cfg (e.g. "Classic+ patch 2 test")
)
$ErrorActionPreference = "Stop"
$src = Join-Path $Root "code\ryzom\client\client_default.cfg"
$dstDir = Join-Path $Root "pipeline\cfg_override"
$dst = Join-Path $dstDir "client_default.cfg"
New-Item -ItemType Directory -Force -Path $dstDir | Out-Null

$text = [System.IO.File]::ReadAllText($src)
$nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
$eol = '[^\r\n]*'
$text = $text.Replace("core.ryzom.dev", $HostName)
$text = $text.Replace('Application = { "core4",', 'Application = { "' + $App + '",')
# no stats endpoint and no CDN streamed packages on Classic+
$text = [regex]::Replace($text, '(?m)^InstallStatsUrl\s*=' + $eol, '// InstallStatsUrl: none on Classic+')
$text = [regex]::Replace($text, '(?m)^StreamedPackageHosts\s*=' + $eol, 'StreamedPackageHosts = { };')
# only the OpenAL sound driver is built; "Auto" would only try XAudio2 on Windows
$text = [regex]::Replace($text, '(?m)^DriverSound\s*=' + $eol, 'DriverSound = "OpenAL";')
# the live sound set (sample banks, music) is a loose folder next to the data folder, seeded by the installer
$text = $text.Replace('PreDataPath = { "user", "patch", "data", "examples" };', 'PreDataPath = { "user", "patch", "sound_live", "data", "examples" };')
if ($text -notmatch 'sound_live') { throw "PreDataPath not changed" }
# the camera zooms out three times as far as on core4 (5 m)
$text = [regex]::Replace($text, '(?m)^CameraDistMax\s*=' + $eol, 'CameraDistMax		= 15.0;')
if ($text -notmatch 'CameraDistMax		= 15\.0;') { throw "CameraDistMax not set" }
if ($text -notmatch '(?m)^PatchWanted\s*=') {
	$text = [regex]::Replace($text, '(?m)^(StartupVerify\s*=' + $eol + ')', '$1' + $nl + 'PatchWanted = 1; // the login answer carries the patch urls')
}
if ($Note) { $text = $text.TrimEnd() + $nl + "// " + $Note + $nl }
if ($text -match 'ryzom\.dev') { throw "ryzom.dev left in generated cfg" }
if ($text -match '://[^/\s"]*:[^/\s"]*@') { throw "credentials in generated cfg" }
if ($text -notmatch 'DriverSound = "OpenAL"') { throw "DriverSound not set" }
[System.IO.File]::WriteAllText($dst, $text, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "wrote $dst"
