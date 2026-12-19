<#
.SYNOPSIS
    Windows Setup Complete automation script for post-installation configuration.

.DESCRIPTION
    This script runs after Windows installation completes and performs the following tasks:
    - Shows a progress window with a step checklist, progress bar and elapsed time
    - Configures Delivery Optimization and renews the DHCP lease
    - Updates Windows Defender definitions and platform
    - Installs Windows Updates
    - Installs driver updates
    - Installs WinGet package manager
    - Logs all activities and reboots the system

.PARAMETER ViewOnly
    Display the current SetupComplete progress from an interactive Windows PowerShell
    console without running any deployment steps. Close the viewer with Alt+F4.

.NOTES
    Author: Matthew Miles
    The viewer reads only progress data, not the privileged deployment transcript.
    Windows Setup may not have an interactive desktop before OOBE.
#>
param([switch]$ViewOnly)

$LogPath = 'C:\Windows\Temp\osdcloud-logs'
$TranscriptPath = "$LogPath\SetupComplete.log"

# Progress window -------------------------------------------------------------
$StepNames = @(
    'Network and Delivery Optimization'
    'Updating Microsoft Defender'
    'Installing Windows Updates'
    'Installing driver updates'
    'Installing WinGet'
)
$script:StepState = [string[]]::new($StepNames.Count)
for ($i = 0; $i -lt $StepNames.Count; $i++) { $script:StepState[$i] = 'Pending' }

$showWindow = {
    $ErrorActionPreference = 'Stop'
    $path = 'HKLM:\SOFTWARE\SightSound\SetupProgress'
    $initial = Get-ItemPropertyValue -LiteralPath $path -Name Snapshot | ConvertFrom-Json
    if (!$initial.Active) { throw 'Setup is not currently running.' }
    Add-Type -AssemblyName PresentationFramework
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sight &amp; Sound Theatres | Windows Deployment" Width="940" Height="460"
        WindowStartupLocation="CenterScreen" Topmost="True" Background="#111D37" Foreground="White">
  <Grid Margin="24">
    <Grid.ColumnDefinitions><ColumnDefinition Width="280"/><ColumnDefinition/></Grid.ColumnDefinitions>
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <TextBlock Grid.ColumnSpan="2" Text="Setting up this PC" FontSize="28" Margin="0,0,0,20"/>
    <TextBlock Grid.Row="1" x:Name="Checklist" FontFamily="Segoe UI Symbol" FontSize="16" LineHeight="36"/>
    <Grid Grid.Row="1" Grid.Column="1">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/></Grid.RowDefinitions>
      <TextBlock x:Name="Status" FontSize="19" TextWrapping="Wrap"/>
      <ProgressBar Grid.Row="1" x:Name="Bar" Height="10" Foreground="#35CBF4" Background="#324666" BorderThickness="0" Margin="0,14"/>
      <Border Grid.Row="2" Background="#203456" Padding="12">
        <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto">
          <TextBlock x:Name="Activity" TextWrapping="Wrap" FontSize="15" LineHeight="24"/>
        </ScrollViewer>
      </Border>
    </Grid>
    <TextBlock Grid.Row="2" x:Name="Elapsed" Margin="0,18,0,0" FontSize="15"/>
    <TextBlock Grid.Row="2" Grid.Column="1" Text="Please do not turn off this PC. It will restart automatically." Foreground="#FFD580" Margin="0,18,0,0" FontSize="15"/>
  </Grid>
</Window>
'@
    $window = [Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($xaml))
    $status = $window.FindName('Status')
    $bar = $window.FindName('Bar')
    $list = $window.FindName('Checklist')
    $elapsed = $window.FindName('Elapsed')

    $activity = $window.FindName('Activity')
    $scroll = $window.FindName('Scroll')
    $start = [datetime]::new([long]$initial.StartTicks)
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $timer.Add_Tick({
        try {
            $state = Get-ItemPropertyValue -LiteralPath $path -Name Snapshot | ConvertFrom-Json
            if (!$state.Active -or $state.StartTicks -ne $initial.StartTicks -or
                !(Get-Process -Id $initial.Owner -ErrorAction SilentlyContinue)) {
                $window.Close()
                return
            }
            $status.Text = $state.Status
            $bar.Value = $state.Percent
            $list.Text = $state.Checklist
            if ($activity.Text -ne $state.Activity) {
                $activity.Text = $state.Activity
                $scroll.ScrollToEnd()
            }
            $span = [datetime]::UtcNow - $start
            $elapsed.Text = 'Elapsed: {0:00}:{1:00}:{2:00}' -f [math]::Floor($span.TotalHours), $span.Minutes, $span.Seconds
        }
        catch {
            Write-Warning "Progress unavailable: $($_.Exception.Message)"
            $window.Close()
        }
    })
    $timer.Start()
    try { $window.ShowDialog() | Out-Null }
    finally { $timer.Stop() }
}

if ($ViewOnly) {
    & $showWindow
    return
}

function Publish-Progress {
    param([string]$Message)
    if (!$script:ProgressKey) { return }
    try {
        if ($Message) {
            $script:HistoryLines.Enqueue("$(Get-Date -Format HH:mm:ss)  $Message")
            if ($script:HistoryLines.Count -gt 30) { $null = $script:HistoryLines.Dequeue() }
            $script:Snapshot.Activity = $script:HistoryLines -join "`n"
        }
        $script:ProgressKey.SetValue('Snapshot', ($script:Snapshot | ConvertTo-Json -Compress -ErrorAction Stop))
    }
    catch {
        Write-Warning "Could not publish setup progress: $($_.Exception.Message)"
    }
}

filter Write-UpdateProgress {
    if ($_ -is [string] -and $_ -match '^((Downloading|Installing) \d+ (Driver )?Updates|No (Driver )?Updates Found|Starting (MPAM-FE|Update Platform) (Download|Install)|Finished (MPAM-FE|Update Platform) Install)') {
        Publish-Progress $Matches[1]
    }
    Write-Output $_
}

function Start-ProgressWindow {
    if (!$script:ProgressKey -or $script:ViewerStarted) { return }
    try {
        $ErrorActionPreference = 'Stop'
        $interactive = [Environment]::UserInteractive -and [Diagnostics.Process]::GetCurrentProcess().SessionId -gt 0
        $user = (Get-CimInstance Win32_ComputerSystem -Property UserName -OperationTimeoutSec 5 -ErrorAction Continue).UserName
        if (!$user -and !$interactive) {
            Write-Warning 'No interactive console yet. Retrying at the next setup step.'
            return
        }

        # Stage only the display code, never the deployment or its command line.
        $showWindow.ToString() | Set-Content -LiteralPath $script:ViewerPath -Encoding UTF8
        $exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $arguments = "-NoProfile -NonInteractive -STA -WindowStyle Hidden -File `"$script:ViewerPath`""
        if ($user) {
            $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
            $action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            if (!$script:ViewerTask) {
                $script:ViewerTask = Register-ScheduledTask -TaskName $script:ViewerName -Principal $principal -Action $action -Settings $settings
            }
            Start-ScheduledTask -InputObject $script:ViewerTask
            Write-Output 'Requested progress viewer in the logged-on console user session.'
        }
        else {
            $script:ViewerProcess = Start-Process -FilePath $exe -ArgumentList $arguments -PassThru
            Write-Output "Started viewer in the interactive setup session (PID $($script:ViewerProcess.Id))."
        }
        $script:ViewerStarted = $true
    }
    catch {
        Write-Warning "Progress viewer launch failed: $($_.Exception.Message)"
    }
}

function Stop-ProgressWindow {
    $script:Snapshot.Active = $false
    Publish-Progress
    if ($script:ProgressKey) {
        $script:ProgressKey.Dispose()
        Start-Sleep -Milliseconds 750
    }
    if ($script:ViewerTask) {
        Unregister-ScheduledTask -InputObject $script:ViewerTask -Confirm:$false -ErrorAction Continue
    }
    if (Test-Path -LiteralPath $script:ViewerPath) {
        Remove-Item -LiteralPath $script:ViewerPath -ErrorAction Continue
    }
}

function Set-Step {
    param(
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][ValidateSet('Pending', 'Running', 'Done', 'Failed')][string]$State
    )
    $script:StepState[$Index] = $State
    $icons = @{
        Pending = [string][char]0x25CB   # circle
        Running = [string][char]0x25B6   # play
        Done    = [string][char]0x2714   # check
        Failed  = [string][char]0x26A0   # warning
    }
    $lines = for ($i = 0; $i -lt $StepNames.Count; $i++) { "$($icons[$script:StepState[$i]])  $($StepNames[$i])" }
    $finished = @($script:StepState | Where-Object { $_ -in 'Done', 'Failed' }).Count

    $script:Snapshot.Checklist = $lines -join "`n"
    $script:Snapshot.Percent = [int](($finished / $StepNames.Count) * 100)
    $script:Snapshot.Status = "Step $($Index + 1) of $($StepNames.Count): $($StepNames[$Index]) - $State"
    Publish-Progress "$($StepNames[$Index]): $State"
    if ($State -eq 'Running') { Start-ProgressWindow }
    Write-Output "[$($Index + 1)/$($StepNames.Count)] $($StepNames[$Index]): $State | Time: $((Get-Date).ToString('hh:mm:ss'))"
}

$StartTime = Get-Date
$script:ViewerName = "SetupProgress-$([guid]::NewGuid())"
$script:ViewerPath = Join-Path $env:ProgramFiles "$script:ViewerName.ps1"
$script:ViewerStarted = $false
$script:ViewerTask = $null
$script:ProgressKey = $null
$script:HistoryLines = [Collections.Generic.Queue[string]]::new()
$script:Snapshot = @{
    Status = 'Waiting for setup steps...'
    Checklist = ''
    Percent = 0
    StartTicks = $StartTime.ToUniversalTime().Ticks
    Owner = $PID
    Active = $true
    Activity = ''
}

Write-Output 'Starting SetupComplete Script Process'
Set-ExecutionPolicy RemoteSigned -Force -Scope CurrentUser
if (!(Test-Path $LogPath)) {
    New-Item -Path $LogPath -ItemType Directory -Force | Out-Null
}
Start-Transcript -Path $TranscriptPath -ErrorAction Continue
Write-Host "Start Time: $($StartTime.ToString('hh:mm:ss'))"
Write-Host "Setup progress: session=$([Diagnostics.Process]::GetCurrentProcess().SessionId); interactive=$([Environment]::UserInteractive); script=$PSCommandPath"
try {
    $script:ProgressKey = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey(
        'SOFTWARE\SightSound\SetupProgress', $true, [Microsoft.Win32.RegistryOptions]::Volatile)
}
catch {
    Write-Warning "Progress sharing unavailable: $($_.Exception.Message)"
}
try {
    Set-Step -Index 0 -State Running
    # -----------------------------------------------------------------------------

    # Load remote functions
    try {
        Invoke-Expression (Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/Sight-Sound-Theatres-SysOps/osd/refs/heads/main/functions/setupcomplete_functions.ps1' -ErrorAction Stop)
        Write-Output 'Successfully loaded remote functions from GitHub'
    }
    catch {
        Write-Output "Failed to load remote functions: $($_.Exception.Message)"
        Write-Output 'WARNING: Continuing with locally available functions...'
    }

    Start-Sleep -Seconds 5
    if ($script:ViewerStarted) {
        try {
            if ($script:ViewerTask) {
                $taskInfo = Get-ScheduledTaskInfo -TaskName $script:ViewerName -ErrorAction Stop
                Write-Output "Progress viewer task result: $($taskInfo.LastTaskResult)"
                if ($taskInfo.LastTaskResult -notin 0, 267009) {
                    Write-Warning 'Progress task did not report running or success. Will retry.'
                    $script:ViewerStarted = $false
                }
            }
            elseif ($script:ViewerProcess.HasExited -and $script:ViewerProcess.ExitCode -ne 0) {
                Write-Warning "Progress viewer exited with code $($script:ViewerProcess.ExitCode). Will retry."
                $script:ViewerStarted = $false
            }
        }
        catch {
            Write-Warning "Could not check progress viewer: $($_.Exception.Message)"
        }
    }

    # Configure Delivery Optimization for Microsoft Connected Cache
    Write-Output 'Configuring Delivery Optimization for Microsoft Connected Cache'
    $DORegPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'
    if (!(Test-Path $DORegPath)) {
        New-Item -Path $DORegPath -Force | Out-Null
    }

    # Set to use DHCP Option 235 for cache host
    Set-ItemProperty -Path $DORegPath -Name 'DOCacheHostSource' -Value 1 -Type DWord -Force
    Write-Output 'Delivery Optimization configured to retrieve cache server from DHCP Option 235'

    # Renew DHCP lease to ensure we have latest options
    Write-Output 'Renewing DHCP lease'
    Publish-Progress 'Renewing DHCP lease'
    ipconfig /release | Out-Null
    Start-Sleep -Seconds 2
    ipconfig /renew | Out-Null
    Start-Sleep -Seconds 2
    Write-Output 'DHCP lease renewed'
    Set-Step -Index 0 -State Done

    # Run Defender Update Stack
    Set-Step -Index 1 -State Running
    try {
        Update-DefenderStack | Write-UpdateProgress
        Set-Step -Index 1 -State Done
    }
    catch {
        Write-Output "ERROR in Update-DefenderStack: $($_.Exception.Message)"
        Set-Step -Index 1 -State Failed
    }
    Write-Output '-------------------------------------------------------------'

    # Run Windows Updates
    Set-Step -Index 2 -State Running
    try {
        Start-WindowsUpdate | Write-UpdateProgress
        Set-Step -Index 2 -State Done
    }
    catch {
        Write-Output "ERROR in Start-WindowsUpdate: $($_.Exception.Message)"
        Set-Step -Index 2 -State Failed
    }
    Write-Output '-------------------------------------------------------------'

    # Run Driver Updates
    Set-Step -Index 3 -State Running
    try {
        Start-WindowsUpdateDriver | Write-UpdateProgress
        Set-Step -Index 3 -State Done
    }
    catch {
        Write-Output "ERROR in Start-WindowsUpdateDriver: $($_.Exception.Message)"
        Set-Step -Index 3 -State Failed
    }
    Write-Output '-------------------------------------------------------------'

    # Install WinGet
    Set-Step -Index 4 -State Running
    try {
        $wingetScript = Invoke-RestMethod -Uri "https://asheroto.com/winget" -ErrorAction Continue

        if ($wingetScript) {
            # Save script to temporary file
            $tempScript = "$env:TEMP\winget_install_$(Get-Random).ps1"
            $wingetScript | Out-File -FilePath $tempScript -Force

            # Run in a separate PowerShell process to contain any Exit calls
            $result = powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tempScript

            # Clean up
            Remove-Item -Path $tempScript -Force -ErrorAction Ignore
            if ($LASTEXITCODE -ne 0) { throw "WinGet installer exited with code $LASTEXITCODE" }

            Set-Step -Index 4 -State Done
        }
        else {
            Write-Output "WARNING: Failed to retrieve WinGet installation script - script content was empty"
            Set-Step -Index 4 -State Failed
        }
    }
    catch {
        Write-Output "WARNING: Failed to install WinGet: $($_.Exception.Message)"
        Set-Step -Index 4 -State Failed
    }
    Write-Output '-------------------------------------------------------------'

    # Completion
    $script:Snapshot.Status = if ($script:StepState -contains 'Failed') { 'Setup finished with errors. Restarting...' } else { 'Setup complete. Restarting...' }
    Publish-Progress $script:Snapshot.Status
    $EndTime = Get-Date
    Write-Host "End Time: $($EndTime.ToString('hh:mm:ss'))"
    $TotalTime = New-TimeSpan -Start $StartTime -End $EndTime
    $RunTimeMinutes = [math]::Round($TotalTime.TotalMinutes, 0)
    Write-Host "Run Time: $RunTimeMinutes Minutes"
    Start-Sleep -Seconds 3
}
finally {
    Stop-ProgressWindow
    Stop-Transcript
}
Restart-Computer -Force