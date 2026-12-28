<#
.DESCRIPTION
    Starts ScriptHub (https://github.com/1eyeITguy/ScriptHub) on the cloudscripts folder of
    Sight-Sound-Theatres-SysOps/OSD. Works in Windows PowerShell 5.1 and PowerShell 7, including OOBE
    (Shift+F10). No admin needed to open it: each script asks for elevation when you run it.

.EXAMPLE
    iex (irm scripts.sight-sound.dev)

.NOTES
    ScriptHub launcher - launcher version 26.12.26.4
    Keep this file plain ASCII. $HubVer is 'main', so every launch uses the latest ScriptHub code; set it to a
    tag (e.g. 'v26.12.26.3') to stay on one version.
#>

& {

    $Owner  = 'Sight-Sound-Theatres-SysOps'   # owner of the scripts repo
    $Repo   = 'OSD'                           # the scripts repo
    $Path   = 'cloudscripts'                  # folder inside the repo to browse
    $HubVer = 'main'                          # 'main' = latest ScriptHub code; '' = newest release; or a tag such as 'v26.12.26.3'
    $Ref    = ''                              # optional: pin OSD to a tag or commit SHA ('' = default branch)
    $ClearCacheOnExit = $true                 # remove the downloaded scripts when ScriptHub closes

    $HubRepo = '1eyeITguy/ScriptHub'

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'   # 5.1's progress bar makes Invoke-WebRequest many times slower
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # Process scope only: nothing is changed on the machine.
    try { Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force } catch { Write-Verbose 'Execution policy is set by Group Policy.' }

    # Console output: a cyan heading, then one line per step with a green check mark. Same in 5.1 and 7.
    # Windows Terminal and VS Code fonts have the check mark (U+2713); the classic console (also OOBE, Shift+F10)
    # gets the square-root sign (U+221A), which Consolas, Lucida Console and the raster font all have.
    $mark = [string][char]0x221A
    if ($env:WT_SESSION -or $env:TERM_PROGRAM -eq 'vscode') { $mark = [string][char]0x2713 }
    function Write-Line {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive launcher: coloured console output.')]
        param([string]$Prefix, [string]$Text, [ConsoleColor]$Color, [switch]$All)
        if ($Prefix) { Write-Host $Prefix -ForegroundColor $Color -NoNewline }
        if ($All) { Write-Host $Text -ForegroundColor $Color } else { Write-Host $Text }
    }
    function Write-Heading ([string]$Text) { Write-Line -Text $Text -Color Cyan -All }
    function Write-Step ([string]$Text) { Write-Line -Prefix ('  {0} ' -f $mark) -Text $Text -Color Green }
    function Write-Busy ([string]$Text) { Write-Line -Text ('  ... ' + $Text) -Color DarkGray -All }
    function Write-Problem ([string]$Text) { Write-Line -Prefix '  ! ' -Text $Text -Color Yellow -All }

    Write-Heading ('scripts.sight-sound.dev - ScriptHub for {0}/{1}/{2}' -f $Owner, $Repo, $Path)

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
            Write-Step ('Newest ScriptHub release: {0}' -f $HubVer)
        }
        if ($HubVer -notmatch '^[A-Za-z0-9._-]+$') { throw ('Invalid $HubVer: {0}' -f $HubVer) }
        $kind = $(if ($HubVer -eq 'main') { 'heads' } else { 'tags' })   # 'main' follows the main branch (not a release)
        Write-Busy ('Downloading ScriptHub {0}' -f $HubVer)
        Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/{0}/archive/refs/{1}/{2}.zip' -f $HubRepo, $kind, $HubVer) -OutFile $zip -UserAgent 'ScriptHub-launcher'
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
        Write-Step ('ScriptHub {0} downloaded' -f $HubVer)
    }
    catch {
        Write-Problem ('ScriptHub could not be downloaded from GitHub: {0}' -f $_.Exception.Message)
        if (Test-Path -LiteralPath (Join-Path $moduleHome 'ScriptHub.psd1')) {
            Write-Problem ('Using the copy saved earlier in {0}' -f $moduleHome)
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
    $loaded = Import-Module $module -Force -PassThru | Select-Object -First 1

    $arguments = @{ Owner = $Owner; Repo = $Repo }
    if ($Path) { $arguments['Path'] = $Path }
    if ($Ref) { $arguments['Ref'] = $Ref }
    if ($ClearCacheOnExit) {
        if ((Get-Command Start-ScriptHub).Parameters.ContainsKey('ClearCacheOnExit')) { $arguments['ClearCacheOnExit'] = $true }
        else { Write-Problem 'This ScriptHub version cannot clear the downloaded scripts on exit.' }
    }
    $label = [string]$loaded.Version
    try { $label = & $loaded { Get-ScriptHubVersionLabel -Short } } catch { Write-Verbose 'Older ScriptHub: version number only.' }
    Write-Step ('ScriptHub {0} loaded' -f $label)
    Write-Busy 'Opening the ScriptHub window (close it to return here)'
    try { Start-ScriptHub @arguments }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
