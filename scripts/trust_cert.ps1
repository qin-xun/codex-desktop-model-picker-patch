<#
.Synopsis
    Trusts a self-signed package-signing certificate on this machine. Must run elevated.
.Description
    Adds the public certificate only (never the private key) to LocalMachine\TrustedPeople.
    That is the least-privileged store that lets Add-AppxPackage / Windows accept the
    signed package. Add -Root only if installation still reports an untrusted chain.
    Remember: the certificate must stay trusted for as long as the self-signed package
    is installed; remove it after going back to the vendor-signed build.
#>
param(
    [Parameter(Mandatory)] [string] $CerPath,
    [switch] $Root,
    [string] $LogPath = ''
)
$out = [System.Collections.Generic.List[string]]::new()
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $out.Add('FAILED: not elevated (run from an elevated prompt or via Start-Process -Verb RunAs)')
} else {
    try {
        $imported = Import-Certificate -FilePath $CerPath -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople'
        $out.Add("imported into LocalMachine\TrustedPeople, thumbprint $($imported.Thumbprint)")
        if ($Root) {
            $imported = Import-Certificate -FilePath $CerPath -CertStoreLocation 'Cert:\LocalMachine\Root'
            $out.Add("imported into LocalMachine\Root, thumbprint $($imported.Thumbprint)")
        }
    } catch {
        $out.Add('FAILED: ' + $_.Exception.Message)
    }
}
if ($LogPath) { $out | Set-Content -LiteralPath $LogPath -Encoding UTF8 }
$out
if ($out[0] -like 'FAILED*') { exit 1 }
