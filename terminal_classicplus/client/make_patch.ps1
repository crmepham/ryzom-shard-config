# Classic+ client patch: rebuild client (and optionally data), generate the next patch version with the real
# pipeline, refresh the client install tree and the installer packages, and print what is left to do by hand
# (upload and domain patch_version are NOT done here). See README.md.
#
#   powershell -ExecutionPolicy Bypass -File make_patch.ps1 -Last classicplus/releaseNN [-Leveldesign <checkout>] [-SkipClient] [-RebuildData] [-SkipPack] [-SkipLinux] [-SkipMac]
param(
	[Parameter(Mandatory=$true)][string]$Last, # branch of the last release, in code and leveldesign, and tag in graphics
	[string]$Root = "E:\ryzomcore_next",
	[string]$Leveldesign = (Join-Path $Root "wt_release_ld"), # the checkout the data was built from
	[switch]$SkipClient,   # do not rebuild ryzom_client_r.exe and friends
	[switch]$RebuildData,  # run the whole gamedata export/build/install first (slow; needed when graphics/sound/leveldesign changed)
	[switch]$SkipPack,     # do not refresh the installer .7z packages
	[switch]$SkipLinux,    # do not build/stage the Linux client (WSL); the staged files in pipeline\install\exedll_linux64 are used as they are
	[switch]$SkipMac,      # do not fetch/stage the macOS client (CI build); the staged files in pipeline\install\exedll_osx are used as they are
	[switch]$PackClientOnly, # refresh only classicplus_client_win64.7z (binaries changed, data did not)
	[string]$CfgNote = ""  # marker comment appended to client_default.cfg, to force/verify a patch (e.g. "Classic+ patch 2 test")
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$gd = Join-Path $here "run_gamedata.bat"
$patch = Join-Path $Root "pipeline\client_patch"

function Step($name, [scriptblock]$body) {
	Write-Host ""; Write-Host "=== $name ===" -ForegroundColor Cyan
	& $body
}
function Gd([string[]]$gdArgs) {
	& cmd /c $gd @gdArgs
	if ($LASTEXITCODE -ne 0) { throw "run_gamedata $gdArgs failed ($LASTEXITCODE)" }
}

function LatestVersion {
	$v = Get-ChildItem "$patch\patch" -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d{5}$' } | Sort-Object Name | Select-Object -Last 1
	if ($v) { [int]$v.Name } else { 0 }
}
$before = LatestVersion

Step "release check: the brick families of the sheets" {
	# patch 59 shipped bricks of a family the code did not know: no player could learn them
	& python -B (Join-Path $here "..\tools\release_check.py") sheets --root $Root --leveldesign $Leveldesign --leveldesign-ref HEAD
	if ($LASTEXITCODE -ne 0) { throw "release_check.py sheets failed ($LASTEXITCODE), see above: no patch is built" }
}

Step "release check: only committed work, nothing held back" {
	# patches 44 and 51 shipped uncommitted work of the dev trees
	& python -B (Join-Path $here "..\tools\release_check.py") clean --root $Root --leveldesign $Leveldesign --last $Last
	if ($LASTEXITCODE -ne 0) { throw "release_check.py clean failed ($LASTEXITCODE), see above: no patch is built" }
}

if (-not $SkipClient) {
	Step "client build (FINAL_VERSION win64)" {
		if (-not (Test-Path (Join-Path $Root "build_win32\client\win64\CMakeCache.txt"))) {
			& cmd /c (Join-Path $Root "build_win32\client_classicplus_configure.bat")
			if ($LASTEXITCODE -ne 0) { throw "configure failed" }
		}
		& cmd /c (Join-Path $Root "build_win32\client_classicplus_build.bat")
		if ($LASTEXITCODE -ne 0) { throw "client build failed" }
	}
}

Step "Classic+ client_default.cfg" {
	& (Join-Path $here "make_client_cfg.ps1") -Root $Root -Note $CfgNote
	$dirs = Get-Content (Join-Path $Root ".nel\workspace\common\exedll_win64\directories.py") -Raw
	if ($dirs -notmatch 'pipeline/cfg_override') {
		throw "exedll_win64 directories.py does not list pipeline/cfg_override first in ExeDllCfgDirectories (see README.md, 'one-time setup')"
	}
}

if ($RebuildData) {
	Step "gamedata export/build/install (all projects)" {
		Gd @("1_export.py"); Gd @("2_build.py"); Gd @("3_install.py")
	}
}

Step "exedll_win64 (exe, dlls, cfg) into pipeline\install" {
	Gd @("1_export.py", "-ipj", "common/exedll_win64")
	Gd @("2_build.py", "-ipj", "common/exedll_win64")
	Gd @("3_install.py", "-ipj", "common/exedll_win64")
}

Step "OpenSSL msquic.dll (redist) over the Schannel build" {
	# The externals ship the Schannel msquic (needs Windows 11 / Server 2022 TLS 1.3); the OpenSSL build of the same version
	# works on Windows 10. The lib step copies the externals one into the exedll_win64_lib package; replace it everywhere.
	$msquic = Join-Path $here "redist\msquic.dll"
	foreach ($dir in @("pipeline\export\common\exedll_win64\lib_exe_dll", "pipeline\install\exedll_win64_lib")) {
		$dst = Join-Path (Join-Path $Root $dir) "msquic.dll"
		# only when it differs: touching it forces d1/d2 to repack and recopy (and d2 fails while a client runs from client_install)
		if ((Get-FileHash $msquic).Hash -ne (Get-FileHash $dst -ErrorAction SilentlyContinue).Hash) {
			Copy-Item $msquic $dst -Force
			# the redist file is older than the pipeline tags: without a fresh mtime d1 would not repack the category
			(Get-Item $dst).LastWriteTime = Get-Date
		}
	}
}

if (-not $SkipLinux) {
	Step "Linux client (WSL build, staged into pipeline\install\exedll_linux64)" {
		# The WSL tree builds the code HEAD from origin: it must be pushed (the stage script says so when it is not).
		$head = (& git -C (Join-Path $Root "code") rev-parse HEAD).Trim()
		if ($LASTEXITCODE -ne 0) { throw "git rev-parse HEAD failed" }
		$env:MSYS_NO_PATHCONV = "1"
		& wsl -d Ubuntu-24.04 -- bash /mnt/e/ryzomcore_next/patchman/terminal_classicplus/client/linux/stage_exedll_linux64.sh $head
		if ($LASTEXITCODE -ne 0) { throw "Linux client stage failed ($LASTEXITCODE); push the code, or use -SkipLinux" }
	}
} else {
	$verFile = Join-Path $Root "pipeline\install\exedll_linux64\ryzom_client.version"
	$head = (& git -C (Join-Path $Root "code") rev-parse --short HEAD).Trim()
	if (-not (Test-Path $verFile)) {
		Write-Warning "-SkipLinux: $verFile is missing, the patch has no Linux client"
	} else {
		$staged = ((Get-Content $verFile -Raw).Trim() -split '\s+')[-1]
		if (-not $head.StartsWith($staged) -and -not $staged.StartsWith($head)) {
			Write-Warning "-SkipLinux: the staged Linux client is $staged, the code HEAD is $head"
		}
	}
}

if (-not $SkipMac) {
	Step "macOS client (CI build of the code HEAD, staged into pipeline\install\exedll_osx)" {
		# The macOS app is built by the workflow classicplus-macos.yml on the fork; the code HEAD must be pushed to it.
		$head = (& git -C (Join-Path $Root "code") rev-parse HEAD).Trim()
		if ($LASTEXITCODE -ne 0) { throw "git rev-parse HEAD failed" }
		# Git Bash (gh is on Windows), not the WSL bash.exe that a plain PowerShell may find first on PATH
		$gitBash = Join-Path $env:ProgramFiles "Git\bin\bash.exe"
		if (-not (Test-Path $gitBash)) { throw "Git Bash not found at $gitBash" }
		& $gitBash (Join-Path $here "macos/stage_exedll_osx.sh") $head
		if ($LASTEXITCODE -ne 0) { throw "macOS client stage failed ($LASTEXITCODE); push the code and wait for the build, or use -SkipMac" }
	}
} else {
	$verFile = Join-Path $Root "pipeline\install\exedll_osx\ryzom_client.version"
	$head = (& git -C (Join-Path $Root "code") rev-parse --short HEAD).Trim()
	if (-not (Test-Path $verFile)) {
		Write-Warning "-SkipMac: $verFile is missing, the patch has no macOS client"
	} else {
		$staged = ((Get-Content $verFile -Raw).Trim() -split '\s+')[-1]
		if (-not $head.StartsWith($staged) -and -not $staged.StartsWith($head)) {
			Write-Warning "-SkipMac: the staged macOS client is $staged, the code HEAD is $head"
		}
	}
}

Step "d1_client_patch.py (bnp + patch_gen, new version only if something changed)" {
	Gd @("d1_client_patch.py")
}
Step "release check: every changed file is in the patch" {
	# patch 61 left out a new file
	& python -B (Join-Path $here "..\tools\release_check.py") patch --root $Root --leveldesign $Leveldesign --last $Last
	if ($LASTEXITCODE -ne 0) { Write-Warning "release_check.py patch failed ($LASTEXITCODE), see above: do NOT upload this patch" }
}

Step "d2_client_install.py (client_install\win64)" {
	Gd @("d2_client_install.py")
}

if (-not $SkipPack) {
	Step "installer packages" {
		& (Join-Path $here "pack_installer_packages.ps1") -Root $Root -ClientOnly:$PackClientOnly
	}
}

$after = LatestVersion
Write-Host ""
Write-Host "=== done ===" -ForegroundColor Green
if ($after -eq $before) {
	Write-Host "patch_gen created no new version (still $after): nothing changed since the last run."
} else {
	Write-Host ("new patch version: {0} (was {1})" -f $after, $before)
}
Write-Host "Next steps (by hand, on the VPS side):"
Write-Host "  1. upload $patch\patch (the served dir: NNNNN\ dirs with ryzom_NNNNN.idx, .lzma, .patch) to https://ryzom.mepham.uk/patch/  (keep bnp, ref, ryzom.xml, ryzom.hist here, the next version needs them)"
Write-Host "  2. set nel.domain.patch_version of domain 'prod' (id 60) to $after, so the login answer announces it"
Write-Host "  3. new installs: upload pipeline\installer_packages\* to https://ryzom.mepham.uk/download/ if the installer packages changed"
