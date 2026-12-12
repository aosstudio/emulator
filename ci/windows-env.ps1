$ErrorActionPreference = 'Stop'

$arch = $env:EMU_HOST.Split('-')[0]
$sdkArch = if ($arch -eq 'aarch64') { 'arm64' } else { 'x64' }
$msys = 'C:\msys64\usr\bin\bash.exe'
& $msys -lc 'pacman -Syu --noconfirm'
if ($LASTEXITCODE) { exit $LASTEXITCODE }
& $msys -lc 'pacman -Syu --needed --noconfirm make patch tar unzip util-linux diffutils nasm jq zstd'
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$lock = Get-Content -LiteralPath 'locks/windows-toolchains.tsv' |
    Where-Object { $_ -match "^$arch`t" }
if (@($lock).Count -ne 1) { throw "Missing LLVM-MinGW lock for $arch" }
$lockedArch, $hash, $url = $lock -split "`t"
if ($lockedArch -ne $arch) { throw "Incorrect LLVM-MinGW lock for $arch" }
$archive = Join-Path $env:RUNNER_TEMP ($url.Split('/')[-1])
& python -c 'import sys; from pathlib import Path; from build_common.fetch import fetch_verified; fetch_verified(Path(sys.argv[1]), sys.argv[2], sys.argv[3])' $archive $url $hash
if ($LASTEXITCODE) { exit $LASTEXITCODE }
Expand-Archive -LiteralPath $archive -DestinationPath $env:RUNNER_TEMP
$llvm = Join-Path ($archive -replace '\.zip$', '') 'bin'
if ((& "$llvm\clang.exe" -dumpmachine) -ne "$arch-w64-windows-gnu") {
    throw "Invalid LLVM-MinGW toolchain for $arch"
}
if (!(Test-Path -LiteralPath "$llvm\clang-cl.exe")) {
    $driver = Get-ChildItem -LiteralPath $llvm -Filter 'clang-*.exe' |
        Where-Object { $_.Name -match '^clang-\d+\.exe$' }
    if (@($driver).Count -ne 1) { throw 'Expected one versioned LLVM-MinGW Clang driver' }
    # The native driver selects the MSVC command-line mode from its name.
    New-Item -ItemType HardLink -Path "$llvm\clang-cl.exe" -Target $driver.FullName | Out-Null
}
if (!(Test-Path -LiteralPath "$llvm\lld-link.exe")) {
    New-Item -ItemType HardLink -Path "$llvm\lld-link.exe" -Target "$llvm\ld.lld.exe" | Out-Null
}
"--target=$arch-pc-windows-msvc" |
    Set-Content -LiteralPath "$llvm\$arch-w64-windows-gnu-clang-cl.cfg" -Encoding ascii
$clangCl = & "$llvm\clang-cl.exe" --version
if ($LASTEXITCODE -or !($clangCl -match 'Target: .*windows-msvc')) {
    throw "The locked clang-cl does not select the MSVC target: $clangCl"
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -version '[18.0,19.0)' -property installationPath
if (!$vs) { throw 'Visual Studio 2026 is required' }
$developer = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$command = 'call "{0}" -no_logo -arch={1} -host_arch={1} -winsdk=10.0.26100.0 >nul && set' -f $developer, $sdkArch
$variables = & $env:ComSpec /d /c $command
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$names = 'INCLUDE', 'LIB', 'LIBPATH', 'VCINSTALLDIR', 'VCToolsInstallDir',
    'VCToolsRedistDir', 'VCToolsVersion', 'VisualStudioVersion', 'VSINSTALLDIR',
    'WindowsSdkDir', 'WindowsSDKVersion', 'UniversalCRTSdkDir', 'UCRTVersion'
foreach ($line in $variables) {
    $name, $value = $line -split '=', 2
    if ($names -contains $name) {
        "$name=$value" >> $env:GITHUB_ENV
    }
    if ($name -eq 'PATH') {
        $paths = $value.Split(';') | Where-Object { $_ -and $_ -notin $env:PATH.Split(';') }
        $paths >> $env:GITHUB_PATH
    }
}
"$llvm" >> $env:GITHUB_PATH
"LLVM_ROOT=$(Split-Path -Parent $llvm)" >> $env:GITHUB_ENV
