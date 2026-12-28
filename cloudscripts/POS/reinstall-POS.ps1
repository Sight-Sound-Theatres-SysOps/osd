############################################
#                                          # 
#  Reinstall Store Commerce POS            #
#                                          #
############################################

<#
.SYNOPSIS
    Reinstalls the Dynamics 365 Commerce Store Commerce POS app on a register.

.DESCRIPTION
    Prepares the register and reinstalls Store Commerce in hybrid mode (remote app content from the CSU):
      1. Verifies the script is running as the 'posuser' account.
      2. Ensures .NET Desktop Runtime 10 is installed, installing the latest 10.x patch if missing.
      3. Downloads the latest StoreCommerce.Installer.exe to a staging file.
      4. Uninstalls the existing Store Commerce app.
      5. Installs Store Commerce pointed at the production Retail Server URL.
      6. Resets the CurrentUser execution policy to Restricted and copies the Commerce URL to the clipboard.

    All prerequisites are downloaded/installed before the existing app is removed, so a failure
    in steps 2-3 aborts the script and leaves the current POS installation untouched.

.NOTES
    File Name      : reinstall-POS.ps1
    Author         : Matthew Miles
    Prerequisite   : Windows 11, PowerShell 5.1 or higher, run as 'posuser'
    Exit Codes     : 0 = Success, 1 = Failure (wrong user, .NET install failure, or download failure)

    Requirements:
      - .NET Desktop Runtime 10 (Commerce 10.0.49 and later)
        https://learn.microsoft.com/en-us/dynamics365/commerce/dev-itpro/store-commerce#prerequisites
      - Network access to aka.ms / builds.dotnet.microsoft.com and ssintunedata.blob.core.windows.net
#>
if ($env:USERNAME -ne 'posuser') {
    Write-Warning "This script must be run from the 'posuser' account. Currently logged in as '$env:USERNAME'. Restart PowerShell as posuser and try again."
    exit 1
}

# Uninstall existing StoreCommerce app
function Uninstall-StoreCommerce {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$InstallerPath
    )

    Write-Host -ForegroundColor Yellow "[!] Attempting to uninstall existing StoreCommerce app..."

    # Method 1: Use the StoreCommerce installer's built-in uninstall command
    if (Test-Path $InstallerPath) {
        Write-Host -ForegroundColor Yellow "[-] Running $(Split-Path $InstallerPath -Leaf) uninstall..."
        $process = Start-Process -FilePath $InstallerPath -ArgumentList "uninstall" -Wait -PassThru
        if ($process.ExitCode -eq 0) {
            Write-Host -ForegroundColor Green "[+] StoreCommerce uninstalled successfully via installer"
            return
        }
        else {
            Write-Host -ForegroundColor Yellow "[!] Installer uninstall exited with code $($process.ExitCode), trying alternative method..."
        }
    }

    # Method 2: Remove via AppxPackage (Store Commerce is an MSIX app)
    $appxPackage = Get-AppxPackage -AllUsers -Name "*StoreCommerce*" -ErrorAction SilentlyContinue
    if ($appxPackage) {
        foreach ($pkg in $appxPackage) {
            Write-Host -ForegroundColor Yellow "[-] Removing AppxPackage: $($pkg.PackageFullName)"
            Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction SilentlyContinue
        }
        Write-Host -ForegroundColor Green "[+] StoreCommerce AppxPackage removed"
        return
    }

    Write-Host -ForegroundColor Cyan "[i] No existing StoreCommerce installation found"
}


# Download a file with curl.exe (built into Windows 11) and verify it actually downloaded
function Get-RemoteFile {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$OutFile
    )

    $outputDir = Split-Path -Path $OutFile -Parent
    if (!(Test-Path $outputDir)) {
        New-Item -ItemType Directory -Path $outputDir | Out-Null
    }

    Remove-Item -Path $OutFile -Force -ErrorAction SilentlyContinue

    # -f fails on HTTP errors instead of saving the error page as the file; -L follows redirects
    curl.exe -fsSL --retry 3 -o $OutFile $Url
    if ($LASTEXITCODE -ne 0 -or !(Test-Path $OutFile) -or (Get-Item $OutFile).Length -eq 0) {
        Write-Host -ForegroundColor Red "[x] Download failed (curl exit code $LASTEXITCODE): $Url"
        Remove-Item -Path $OutFile -Force -ErrorAction SilentlyContinue
        return $false
    }

    return $true
}

# Store Commerce for Commerce 10.0.49+ requires .NET Desktop Runtime 10 (any patch)
# https://learn.microsoft.com/en-us/dynamics365/commerce/dev-itpro/store-commerce#prerequisites
$requiredDotNetMajor = 10

function Test-DotNetDesktopRuntime {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][int]$MajorVersion
    )

    if (-not (Get-Command 'dotnet.exe' -ErrorAction SilentlyContinue)) {
        return $false
    }

    $runtimes = & dotnet.exe --list-runtimes 2>$null
    return [bool]($runtimes | Where-Object { $_ -match "^Microsoft\.WindowsDesktop\.App $MajorVersion\.\d+\.\d+\s" })
}

function Install-DotNetDesktopRuntime {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][int]$MajorVersion
    )

    # Microsoft-maintained link that always redirects to the latest patch for this major version
    $url = "https://aka.ms/dotnet/$MajorVersion.0/windowsdesktop-runtime-win-x64.exe"
    $outputFile = "C:\temp\windowsdesktop-runtime-$MajorVersion-win-x64.exe"

    Write-Host -ForegroundColor Yellow "[!] Downloading latest .NET Desktop Runtime $MajorVersion..."
    if (-not (Get-RemoteFile -Url $url -OutFile $outputFile)) {
        return $false
    }

    $fileVersion = (Get-Item $outputFile).VersionInfo.ProductVersion
    Write-Host -ForegroundColor Yellow "[-] Installing .NET Desktop Runtime $fileVersion..."
    $process = Start-Process -FilePath $outputFile -ArgumentList "/install", "/quiet", "/norestart" -Wait -PassThru
    Remove-Item -Path $outputFile -Force -ErrorAction SilentlyContinue

    if ($process.ExitCode -in 0, 3010) {
        Write-Host -ForegroundColor Green "[+] .NET Desktop Runtime $fileVersion installed successfully"
        return $true
    }
    if ($process.ExitCode -eq 1638) {
        Write-Host -ForegroundColor Green "[+] A newer .NET Desktop Runtime is already installed (exit code 1638)"
        return $true
    }

    Write-Host -ForegroundColor Red "[x] .NET Desktop Runtime install exited with code $($process.ExitCode)"
    return $false
}

# Make sure all requirements are in place before removing the existing app,
# so a failure here leaves the current POS install untouched
########################################################

if (Test-DotNetDesktopRuntime -MajorVersion $requiredDotNetMajor) {
    Write-Host -ForegroundColor Green "[+] .NET Desktop Runtime $requiredDotNetMajor is already installed"
}
else {
    Write-Host -ForegroundColor Yellow "[!] .NET Desktop Runtime $requiredDotNetMajor not found"
    if (-not (Install-DotNetDesktopRuntime -MajorVersion $requiredDotNetMajor)) {
        Write-Host -ForegroundColor Red "[x] Store Commerce requires .NET Desktop Runtime $requiredDotNetMajor. Aborting; existing POS was not modified."
        exit 1
    }
}

$url = "https://ssintunedata.blob.core.windows.net/d365/StoreCommerce.Installer.exe"
$outputDir = "C:\temp"
$outputFile = Join-Path $outputDir "StoreCommerce.Installer.exe"
# Download to a staging name so the previous installer is still available for the uninstall
$stagedFile = Join-Path $outputDir "StoreCommerce.Installer.new.exe"

Write-host -ForegroundColor yellow "[!] Downloading StoreCommerce.Installer.exe"
if (-not (Get-RemoteFile -Url $url -OutFile $stagedFile)) {
    Write-Host -ForegroundColor Red "[x] Unable to download StoreCommerce.Installer.exe. Aborting; existing POS was not modified."
    exit 1
}

# Uninstall the existing app, then install the new one
########################################################

# Prefer the installer that performed the existing install; fall back to the new one
$uninstallerPath = if (Test-Path $outputFile) { $outputFile } else { $stagedFile }
Uninstall-StoreCommerce -InstallerPath $uninstallerPath

Move-Item -Path $stagedFile -Destination $outputFile -Force

# Run the installer with the provided arguments
cd $outputDir
.\StoreCommerce.Installer.exe install --useremoteappcontent --retailserverurl "https://sst-prodret.operations.dynamics.com/Commerce"


# Reset execution policy to Restricted if it isn't already
if ((Get-ExecutionPolicy -Scope CurrentUser) -ne 'Restricted') {
    Write-Host -ForegroundColor Yellow "[!] Resetting ExecutionPolicy to Restricted for CurrentUser"
    Set-ExecutionPolicy Restricted -Scope CurrentUser -Force
}

# Copy Commerce URL to clipboard for convenience
Set-Clipboard -Value "https://sst-prodpos.operations.dynamics.com"
Write-Host -ForegroundColor Green "[+] Commerce URL copied to clipboard"