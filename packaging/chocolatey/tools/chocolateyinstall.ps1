$ErrorActionPreference = 'Stop'

# Chocolatey creates a `speedy` command for the speedy.exe unpacked here.
$packageArgs = @{
  packageName    = 'speedy'
  unzipLocation  = Split-Path -Parent $MyInvocation.MyCommand.Definition
  url64bit       = '@BASE_URL@/speedy-windows-x86_64.zip'
  checksum64     = '@SHA256_WINDOWS_X86_64@'
  checksumType64 = 'sha256'
}

Install-ChocolateyZipPackage @packageArgs
