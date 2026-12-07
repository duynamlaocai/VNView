param(
    [string]$Version = "1.0.0",
    [string]$Arch = "x64"
)

$ErrorActionPreference = "Stop"
$VersionNumeric = "$Version.0"
$Xmake = "C:\Users\Windows 11\xmake\xmake.exe"
$Makensis = "C:\Program Files (x86)\NSIS\makensis.exe"

Push-Location $PSScriptRoot
try {
    & $Xmake f -m release --CROSSDESK_VERSION=$Version -y
    & $Xmake build -y crossdesk
    if ($LASTEXITCODE -ne 0) { throw "xmake build failed" }

    & $Makensis /DVERSION=$Version /DVERSION_NUMERIC=$VersionNumeric /DTARGET_ARCH=$Arch `
        "$PSScriptRoot\apps\desktop\scripts\windows\nsis_script.nsi"
    if ($LASTEXITCODE -ne 0) { throw "makensis failed" }

    Write-Host "Built: $PSScriptRoot\apps\desktop\scripts\windows\VNView-win-$Arch-v$Version.exe"
}
finally {
    Pop-Location
}
