param([string]$d = (Join-Path $PSScriptRoot '..\build\pkg'))
$ErrorActionPreference='Stop'
$d = (Resolve-Path $d).Path
$cert = Get-ChildItem Cert:\LocalMachine\My | ? Subject -eq 'CN=applespi-haptic test signing' | select -first 1
if(!$cert){ $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=applespi-haptic test signing' -CertStoreLocation Cert:\LocalMachine\My -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(10) }
"cert $($cert.Thumbprint)"
$cer=(Join-Path $env:TEMP 'applespi-haptic-test.cer'); Export-Certificate -Cert $cert -FilePath $cer | Out-Null
foreach($store in 'Root','TrustedPublisher'){ Import-Certificate -FilePath $cer -CertStoreLocation "Cert:\LocalMachine\$store" | Out-Null }
$r=Set-AuthenticodeSignature "$d\mbhaptic.sys" -Certificate $cert -HashAlgorithm SHA256; "sys sign: $($r.Status)"
Remove-Item "$d\mbhaptic.cat" -ErrorAction SilentlyContinue
New-FileCatalog -Path $d -CatalogFilePath (Join-Path $env:TEMP 'mbhaptic.cat') -CatalogVersion 2 | Out-Null
Move-Item (Join-Path $env:TEMP 'mbhaptic.cat') "$d\mbhaptic.cat" -Force
$r=Set-AuthenticodeSignature "$d\mbhaptic.cat" -Certificate $cert -HashAlgorithm SHA256; "cat sign: $($r.Status)"
"cat test: $((Test-FileCatalog -Path $d -CatalogFilePath "$d\mbhaptic.cat" -Detailed).Status)"
pnputil /add-driver "$d\mbhaptic.inf" 2>&1
