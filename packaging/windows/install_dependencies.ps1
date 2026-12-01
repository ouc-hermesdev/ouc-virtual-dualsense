# SPDX-License-Identifier: MIT

[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet("Check", "Download", "Install")]
  [string]$Mode,
  [Parameter(Mandatory = $true)]
  [string]$DownloadDir,
  [Parameter(Mandatory = $true)]
  [string]$LogPath,
  [string]$ProgressPath = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

[Net.ServicePointManager]::SecurityProtocol =
  [Net.ServicePointManager]::SecurityProtocol -bor
  [Net.SecurityProtocolType]::Tls12

function Write-VdsDependencyLog {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Message
  )

  $Sanitized = $Message -replace "[`r`n`t]", " "
  $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
  Add-Content `
    -LiteralPath $LogPath `
    -Value "$Timestamp $Sanitized" `
    -Encoding Unicode
}

function Write-VdsDependencyProgress {
  param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(-1, 100)]
    [int]$PercentComplete,
    [Parameter(Mandatory = $true)]
    [string]$Message
  )

  if ([string]::IsNullOrWhiteSpace($ProgressPath)) {
    return
  }

  $Sanitized = $Message -replace "[`r`n`t]", " "
  [System.IO.File]::WriteAllText(
    $ProgressPath,
    "$PercentComplete`t$Sanitized",
    [System.Text.Encoding]::ASCII)
}

function Test-UsbipInstalled {
  if (Test-Path `
      -LiteralPath (
        "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\" +
        "CurrentVersion\Uninstall\" +
        "{199505b0-b93d-4521-a8c7-897818e0205a}_is1")) {
    return $true
  }

  $ProgramFiles64 = [Environment]::GetEnvironmentVariable("ProgramW6432")
  if ([string]::IsNullOrWhiteSpace($ProgramFiles64)) {
    $ProgramFiles64 = [Environment]::GetFolderPath(
      [Environment+SpecialFolder]::ProgramFiles)
  }

  return Test-Path `
    -LiteralPath (Join-Path $ProgramFiles64 "USBip\usbip.exe") `
    -PathType Leaf
}

function Test-HidHideInstalled {
  if (Test-Path `
      -LiteralPath "Registry::HKEY_CLASSES_ROOT\Installer\Dependencies\NSS.Drivers.HidHide.x64") {
    return $true
  }

  $ProgramFiles64 = [Environment]::GetEnvironmentVariable("ProgramW6432")
  if ([string]::IsNullOrWhiteSpace($ProgramFiles64)) {
    $ProgramFiles64 = [Environment]::GetFolderPath(
      [Environment+SpecialFolder]::ProgramFiles)
  }

  return Test-Path `
    -LiteralPath (
      Join-Path $ProgramFiles64 `
        "Nefarius Software Solutions\HidHide\x64\HidHideCLI.exe") `
    -PathType Leaf
}

function Test-VdsDependencyInstaller {
  param(
    [Parameter(Mandatory = $true)]
    [object]$Dependency,
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  $ActualHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
  if ($ActualHash -ne $Dependency.Sha256) {
    throw "SHA-256 mismatch for $($Dependency.Name)"
  }

  $Signature = Get-AuthenticodeSignature -LiteralPath $Path
  if ($Signature.Status -ne 'Valid' -or !$Signature.SignerCertificate) {
    throw "Invalid Authenticode signature for $($Dependency.Name): $($Signature.Status)"
  }
  $Publisher = $Signature.SignerCertificate.GetNameInfo(
    [System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
  if ($Publisher -cne $Dependency.Publisher) {
    throw "Unexpected signer for $($Dependency.Name): $Publisher"
  }
  Write-VdsDependencyLog "Verified SHA-256 and signer for $($Dependency.Name): $Publisher"
}

function Save-VdsDependencyInstaller {
  param(
    [Parameter(Mandatory = $true)]
    [object]$Dependency,
    [Parameter(Mandatory = $true)]
    [int]$DependencyIndex,
    [Parameter(Mandatory = $true)]
    [int]$DependencyCount
  )

  $ProgressStart = [Math]::Floor(
    $DependencyIndex * 100 / $DependencyCount)
  $ProgressEnd = [Math]::Floor(
    ($DependencyIndex + 1) * 100 / $DependencyCount)
  $Destination = Join-Path $DownloadDir $Dependency.FileName
  Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue

  Write-VdsDependencyLog "download $($Dependency.Url) to $Destination"
  $Request = [System.Net.HttpWebRequest]::Create($Dependency.Url)
  $Request.AllowAutoRedirect = $true
  $Request.UserAgent = "vDS-Setup"
  $Response = $null
  $InputStream = $null
  $OutputStream = $null
  try {
    $Response = $Request.GetResponse()
    if ($Response.ResponseUri.Scheme -ne "https") {
      throw "refusing a non-HTTPS redirect for $($Dependency.Name)"
    }

    $ContentLength = $Response.ContentLength
    $InputStream = $Response.GetResponseStream()
    $OutputStream = [System.IO.File]::Create($Destination)
    $Buffer = New-Object byte[] (64 * 1024)
    [long]$Downloaded = 0
    $LastPercent = -1
    $LastReportedMiB = -1

    while (($BytesRead = $InputStream.Read(
        $Buffer, 0, $Buffer.Length)) -gt 0) {
      $OutputStream.Write($Buffer, 0, $BytesRead)
      $Downloaded += $BytesRead

      if ($ContentLength -gt 0) {
        $FilePercent = [Math]::Min(
          100,
          [Math]::Floor($Downloaded * 100 / $ContentLength))
        $OverallPercent = [Math]::Min(
          $ProgressEnd,
          $ProgressStart + [Math]::Floor(
            ($ProgressEnd - $ProgressStart) *
            $Downloaded /
            $ContentLength))
        if ($FilePercent -ne $LastPercent) {
          $DownloadedMiB = $Downloaded / 1MB
          $TotalMiB = $ContentLength / 1MB
          Write-VdsDependencyProgress `
            -PercentComplete $OverallPercent `
            -Message (
              "Downloading $($Dependency.Name): " +
              "$FilePercent% " +
              "($($DownloadedMiB.ToString("0.0")) of " +
              "$($TotalMiB.ToString("0.0")) MiB)")
          $LastPercent = $FilePercent
        }
      } else {
        $DownloadedMiB = [Math]::Floor($Downloaded / 1MB)
        if ($DownloadedMiB -ne $LastReportedMiB) {
          Write-VdsDependencyProgress `
            -PercentComplete $ProgressStart `
            -Message (
              "Downloading $($Dependency.Name): " +
              "$DownloadedMiB MiB")
          $LastReportedMiB = $DownloadedMiB
        }
      }
    }
  } finally {
    if ($OutputStream) {
      $OutputStream.Dispose()
    }
    if ($InputStream) {
      $InputStream.Dispose()
    }
    if ($Response) {
      $Response.Dispose()
    }
  }

  Write-VdsDependencyProgress `
    -PercentComplete $ProgressEnd `
    -Message "Verifying $($Dependency.Name)..."

  Test-VdsDependencyInstaller -Dependency $Dependency -Path $Destination
  Write-VdsDependencyProgress `
    -PercentComplete $ProgressEnd `
    -Message "$($Dependency.Name) is ready."
}

function Install-VdsDependency {
  param(
    [Parameter(Mandatory = $true)]
    [object]$Dependency,
    [Parameter(Mandatory = $true)]
    [int]$DependencyIndex,
    [Parameter(Mandatory = $true)]
    [int]$DependencyCount
  )

  $InstallerPath = Join-Path $DownloadDir $Dependency.FileName
  if (!(Test-Path -LiteralPath $InstallerPath -PathType Leaf)) {
    throw "downloaded $($Dependency.Name) installer is missing"
  }
  Write-VdsDependencyProgress `
    -PercentComplete -1 `
    -Message "Verifying the $($Dependency.Name) installer..."
  Test-VdsDependencyInstaller -Dependency $Dependency -Path $InstallerPath

  Write-VdsDependencyLog (
    "install $($Dependency.Name): $InstallerPath " +
    ($Dependency.Arguments -join " "))
  Write-VdsDependencyProgress `
    -PercentComplete -1 `
    -Message "Installing $($Dependency.Name)..."
  $Process = Start-Process `
    -FilePath $InstallerPath `
    -ArgumentList $Dependency.Arguments `
    -Wait `
    -PassThru
  Write-VdsDependencyLog (
    "$($Dependency.Name) installer exit code: $($Process.ExitCode)")

  if ($Process.ExitCode -notin @(0, 3010, 1641)) {
    throw (
      "$($Dependency.Name) installer failed with exit code " +
      $Process.ExitCode)
  }
  $PercentComplete = [Math]::Floor(
    ($DependencyIndex + 1) * 100 / $DependencyCount)
  Write-VdsDependencyProgress `
    -PercentComplete $PercentComplete `
    -Message "$($Dependency.Name) was installed successfully."
  return $Process.ExitCode -in @(3010, 1641)
}

$Dependencies = @(
  [pscustomobject]@{
    Name = "USB/IP"
    Url = "https://github.com/vadimgrn/usbip-win2/releases/download/v.0.9.8.1/USBip-0.9.8.1-x64.exe"
    Sha256 = "38cad6d4432b52d5bb9409d9ad03b72fdffc4ada4cd3a48fbeca1a2752a8518a"
    Publisher = "Cloudyne Systems (Scheibling Consulting AB)"
    FileName = "usbip-win2-installer.exe"
    IsInstalled = { Test-UsbipInstalled }
    Arguments = @(
      "/VERYSILENT",
      "/SUPPRESSMSGBOXES",
      "/NORESTART",
      "/RESTARTEXITCODE=3010",
      "/SP-"
    )
  },
  [pscustomobject]@{
    Name = "HidHide"
    Url = "https://github.com/nefarius/HidHide/releases/download/v1.5.230.0/HidHide_1.5.230_x64.exe"
    Sha256 = "f4bbbcb82e6258641b887c74bc81c4c5f66e4aa811808dfc304347687b7605f6"
    Publisher = "Nefarius Software Solutions e.U."
    FileName = "hidhide-installer.exe"
    IsInstalled = { Test-HidHideInstalled }
    Arguments = @("/exenoui", "/qn", "REBOOT=ReallySuppress")
  }
)

try {
  if (![Environment]::Is64BitOperatingSystem) {
    throw "the vDS USB/IP and HidHide stack requires 64-bit Windows"
  }
  if ([Environment]::OSVersion.Version -lt [Version]"10.0.18362") {
    throw "USB/IP requires Windows 10 version 1903 or later"
  }

  New-Item -ItemType Directory -Force -Path $DownloadDir | Out-Null
  $MissingDependencies = @()
  foreach ($Dependency in $Dependencies) {
    $IsInstalled = $Dependency.IsInstalled
    if (& $IsInstalled) {
      Write-VdsDependencyLog (
        "$($Dependency.Name) is already installed; leave it unchanged")
      continue
    }
    $MissingDependencies += $Dependency
  }

  $RestartRequired = $false
  if ($Mode -eq "Check") {
    if ($MissingDependencies.Count -eq 0) {
      exit 0
    }
    Write-VdsDependencyLog (
      "missing dependencies: " +
      (($MissingDependencies | ForEach-Object { $_.Name }) -join ", "))
    exit 10
  } elseif ($Mode -eq "Download") {
    if ($MissingDependencies.Count -eq 0) {
      Write-VdsDependencyProgress `
        -PercentComplete 100 `
        -Message "USB/IP and HidHide are already installed."
    } else {
      for ($Index = 0; $Index -lt $MissingDependencies.Count; ++$Index) {
        Save-VdsDependencyInstaller `
          -Dependency $MissingDependencies[$Index] `
          -DependencyIndex $Index `
          -DependencyCount $MissingDependencies.Count
      }
      Write-VdsDependencyProgress `
        -PercentComplete 100 `
        -Message "USB/IP and HidHide are ready."
    }
  } else {
    if ($MissingDependencies.Count -eq 0) {
      Write-VdsDependencyProgress `
        -PercentComplete 100 `
        -Message "USB/IP and HidHide are already installed."
    } else {
      for ($Index = 0; $Index -lt $MissingDependencies.Count; ++$Index) {
        if (Install-VdsDependency `
            -Dependency $MissingDependencies[$Index] `
            -DependencyIndex $Index `
            -DependencyCount $MissingDependencies.Count) {
          $RestartRequired = $true
        }
      }
      Write-VdsDependencyProgress `
        -PercentComplete 100 `
        -Message "USB/IP and HidHide installation is complete."
    }
  }

  if ($Mode -eq "Install" -and $RestartRequired) {
    Write-VdsDependencyLog "dependency installation requires a restart"
    exit 3010
  }
  exit 0
} catch {
  Write-VdsDependencyLog "dependency $Mode failed: $($_.Exception.Message)"
  Write-Error $_ -ErrorAction Continue
  exit 1
}
