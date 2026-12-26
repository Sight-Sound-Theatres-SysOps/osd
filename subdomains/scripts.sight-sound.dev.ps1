<#
.DESCRIPTION
    Starts ScriptHub (https://github.com/1eyeITguy/ScriptHub) on the cloudscripts folder of
    Sight-Sound-Theatres-SysOps/OSD. Works in Windows PowerShell 5.1 and PowerShell 7, including OOBE
    (Shift+F10). No admin needed to open it: each script asks for elevation when you run it.

.EXAMPLE
    iex (irm scripts.sight-sound.dev)

.NOTES
    ScriptHub launcher - launcher version 26.12.26.1
    Keep this file plain ASCII. $HubVer is blank, so every launch uses the newest ScriptHub release; set it to a
    tag (e.g. 'v26.12.26.1') to stay on one version.
#>

& {

    $Owner  = 'Sight-Sound-Theatres-SysOps'   # owner of the scripts repo
    $Repo   = 'OSD'                           # the scripts repo
    $Path   = 'cloudscripts'                  # folder inside the repo to browse
    $HubVer = ''                              # '' = newest ScriptHub release; or pin a tag such as 'v26.12.26.1'
    $Ref    = ''                              # optional: pin OSD to a tag or commit SHA ('' = default branch)

    $HubRepo = '1eyeITguy/ScriptHub'

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'   # 5.1's progress bar makes Invoke-WebRequest many times slower
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Process scope only: nothing is changed on the machine.
    try { Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force } catch { Write-Verbose 'Execution policy is set by Group Policy.' }

    Write-Host -ForegroundColor Cyan ('[i] scripts.sight-sound.dev - ScriptHub {0} - {1}/{2}/{3}' -f $(if ($HubVer) { $HubVer } else { 'latest' }), $Owner, $Repo, $Path)

    # Where the module is kept between runs (used when GitHub can't be reached).
    $dataRoot = $null
    foreach ($candidate in @($env:LOCALAPPDATA, $env:TEMP)) {
        if (-not $candidate) { continue }
        try {
            $dir = Join-Path $candidate 'ScriptHub'
            $null = New-Item -ItemType Directory -Path $dir -Force
            $dataRoot = $dir
            break
        }
        catch { Write-Verbose "Not writable: $candidate" }
    }
    if (-not $dataRoot) { throw 'ScriptHub: no writable folder in LOCALAPPDATA or TEMP.' }
    $moduleHome = Join-Path $dataRoot 'module'

    # 1. Download the ScriptHub release (no PSGallery, NuGet provider or admin needed).
    $work = Join-Path $env:TEMP ('shub-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $zip = $work + '.zip'
    $manifest = $null
    $saved = $false
    try {
        # Blank $HubVer = the newest release (pre-releases included while ScriptHub is Alpha/Beta).
        if (-not $HubVer) {
            $releases = Invoke-RestMethod -UseBasicParsing -Uri ('https://api.github.com/repos/{0}/releases?per_page=10' -f $HubRepo) -UserAgent 'ScriptHub-launcher'
            $latest = @($releases | Where-Object { -not $_.draft }) | Select-Object -First 1
            if (-not $latest -or [string]$latest.tag_name -notmatch '^[A-Za-z0-9._-]+$') { throw 'No ScriptHub release found.' }
            $HubVer = [string]$latest.tag_name
            Write-Verbose "Newest ScriptHub release: $HubVer"
        }
        Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/{0}/archive/refs/tags/{1}.zip' -f $HubRepo, $HubVer) -OutFile $zip -UserAgent 'ScriptHub-launcher'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $work)   # .NET 4.6.2+ rejects paths outside $work
        $manifest = Get-ChildItem -LiteralPath $work -Filter 'ScriptHub.psd1' -Recurse | Select-Object -First 1
        if (-not $manifest) { throw 'ScriptHub.psd1 not found in the download.' }
        Get-ChildItem -LiteralPath $manifest.Directory.FullName -Recurse -File | Unblock-File

        # Keep this copy for offline use.
        if (Test-Path -LiteralPath $moduleHome) { Remove-Item -LiteralPath $moduleHome -Recurse -Force -ErrorAction SilentlyContinue }
        if (-not (Test-Path -LiteralPath $moduleHome)) {
            Copy-Item -LiteralPath $manifest.Directory.FullName -Destination $moduleHome -Recurse
            $saved = $true
        }
        Write-Host -ForegroundColor Green '[+] ScriptHub downloaded'
    }
    catch {
        Write-Warning ('ScriptHub could not be downloaded from GitHub: {0}' -f $_.Exception.Message)
        if (Test-Path -LiteralPath (Join-Path $moduleHome 'ScriptHub.psd1')) {
            Write-Warning ('Using the copy saved earlier in {0}.' -f $moduleHome)
        }
        else {
            throw 'ScriptHub is not available offline yet. Connect to the internet (in OOBE: join a Wi-Fi network) and run this again.'
        }
    }
    finally {
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    }

    # 2. Import and launch: the fresh download, or the saved copy when offline.
    $module = Join-Path $moduleHome 'ScriptHub.psd1'
    if ($manifest -and -not $saved) { $module = $manifest.FullName }   # downloaded, but the saved copy could not be replaced
    Import-Module $module -Force

    $arguments = @{ Owner = $Owner; Repo = $Repo }
    if ($Path) { $arguments['Path'] = $Path }
    if ($Ref) { $arguments['Ref'] = $Ref }
    Write-Host -ForegroundColor Green '[+] Starting ScriptHub (close the window to return here)'
    try { Start-ScriptHub @arguments }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
