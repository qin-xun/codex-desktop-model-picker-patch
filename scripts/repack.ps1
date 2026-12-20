<#
.Synopsis
    Builds a signed MSIX from a writable copy of an installed MSIX package.
.Description
    Use after patching files inside the copy (for example app\resources\app.asar).
    - removes install-time artifacts that must not be packed again
    - bumps the last segment of the manifest version, so Windows treats the result
      as a normal upgrade of the installed app (same identity, app data preserved)
    - packs with makeappx, signs with a self-signed code-signing certificate whose
      subject equals the manifest Publisher (reuses an existing one if present)
    - writes build-info.json for trust_cert.ps1 / install.ps1
    Runs unelevated. Trusting the certificate and installing are separate steps.
#>
param(
    [Parameter(Mandatory)] [string] $PackageRoot,
    [Parameter(Mandatory)] [string] $WorkDir,
    [string] $KitsBin = '',
    [switch] $ValidateOnly
)
$ErrorActionPreference = 'Stop'

function Find-Tool([string] $name) {
    if ($KitsBin) { return Join-Path $KitsBin $name }
    $candidates = @(Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin\*\x64' -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Parent.Name -match '^\d+(\.\d+)+$' } |
        Sort-Object { [version]$_.Parent.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName $name } | Where-Object { Test-Path -LiteralPath $_ })
    if (-not $candidates) { $candidates = @("C:\Program Files (x86)\Windows Kits\10\App Certification Kit\$name") }
    if (-not (Test-Path -LiteralPath $candidates[0])) { throw "$name not found: install the Windows SDK (MakeAppx / SignTool) or pass -KitsBin" }
    return $candidates[0]
}

function Bump-Version([string] $version) {
    $parts = $version.Split('.')
    $parts[-1] = [string](1 + [int]$parts[-1])
    return $parts -join '.'
}

$makeappx = Find-Tool 'makeappx.exe'
$signtool = Find-Tool 'signtool.exe'
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

$manifestPath = Join-Path $PackageRoot 'AppxManifest.xml'
[xml] $manifest = Get-Content -LiteralPath $manifestPath -Raw
$name = $manifest.Package.Identity.Name
$publisher = $manifest.Package.Identity.Publisher
$oldVersion = $manifest.Package.Identity.Version
$newVersion = Bump-Version $oldVersion
$msix = Join-Path $WorkDir "$name-$newVersion.msix"
$plan = "package: $name | publisher: $publisher | version: $oldVersion -> $newVersion`nmsix: $msix`nmakeappx: $makeappx`nsigntool: $signtool"
if ($ValidateOnly) { $plan; return }

$utf8bom = New-Object Text.UTF8Encoding($true)
$text = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($manifestPath)).TrimStart([char]0xFEFF)
$needle = "Version=`"$oldVersion`""
if (([regex]::Matches($text, [regex]::Escape($needle))).Count -ne 1) { throw "expected exactly one $needle in the manifest" }
[IO.File]::WriteAllText($manifestPath, $text.Replace($needle, "Version=`"$newVersion`""), $utf8bom)

$removed = Join-Path $WorkDir 'removed-install-time-files'
# leftovers of an earlier build would block the move below: Move-Item overwrites files but not directories
if (Test-Path -LiteralPath $removed) { Remove-Item -LiteralPath $removed -Recurse -Force }
New-Item -ItemType Directory -Force -Path $removed | Out-Null
foreach ($item in 'AppxBlockMap.xml', 'AppxSignature.p7x', 'AppxMetadata') {
    $p = Join-Path $PackageRoot $item
    if (Test-Path -LiteralPath $p) { Move-Item -LiteralPath $p -Destination $removed -Force }
}
$meta = Join-Path $PackageRoot 'microsoft.system.package.metadata'
if (Test-Path -LiteralPath $meta) { Remove-Item -LiteralPath $meta -Recurse -Force }

if (Test-Path -LiteralPath $msix) { Remove-Item -LiteralPath $msix -Force }
$clock = [Diagnostics.Stopwatch]::StartNew()
$out = & $makeappx pack /d $PackageRoot /p $msix /o 2>&1
$code = $LASTEXITCODE
$out | Select-Object -Last 3 | ForEach-Object { "makeappx: $_" }
if ($code -ne 0) { throw "makeappx pack failed with exit code $code" }
"packed {0:N0} MB in {1:N0} s" -f ((Get-Item -LiteralPath $msix).Length / 1MB), $clock.Elapsed.TotalSeconds

$cert = Get-ChildItem Cert:\CurrentUser\My |
    Where-Object { $_.Subject -eq $publisher -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
    Sort-Object NotAfter -Descending | Select-Object -First 1
if (-not $cert) {
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $publisher `
        -FriendlyName "$name local patch" -CertStoreLocation 'Cert:\CurrentUser\My' `
        -KeyExportPolicy Exportable -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(3)
    "created signing certificate $($cert.Thumbprint)"
} else {
    "reusing signing certificate $($cert.Thumbprint)"
}
$cer = Join-Path $WorkDir "$name-patch.cer"
Export-Certificate -Cert $cert -FilePath $cer | Out-Null

$out = & $signtool sign /fd SHA256 /sha1 $cert.Thumbprint $msix 2>&1
$code = $LASTEXITCODE
$out | Select-Object -Last 2 | ForEach-Object { "signtool: $_" }
if ($code -ne 0) { throw "signtool sign failed with exit code $code" }

@{ package = $name; msix = $msix; cer = $cer; thumbprint = $cert.Thumbprint
   oldVersion = $oldVersion; newVersion = $newVersion; builtAt = (Get-Date).ToString('s') } |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $WorkDir 'build-info.json') -Encoding UTF8
"DONE: $msix"
