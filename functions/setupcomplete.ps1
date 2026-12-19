<#
.SYNOPSIS
    Windows Setup Complete automation script for post-installation configuration.

.DESCRIPTION
    This script runs after Windows installation completes and performs the following tasks:
    - Shows a full-screen progress window with a step checklist, progress bar and elapsed time
    - Configures Delivery Optimization and renews the DHCP lease
    - Updates Windows Defender definitions and platform
    - Installs Windows Updates
    - Installs driver updates
    - Installs WinGet package manager
    - Logs all activities and reboots the system

.NOTES
    Author: Matthew Miles
    Last Modified: January 17, 2026
    If the progress window cannot be displayed (e.g. no interactive desktop), the script
    continues normally and only logs progress to the console and transcript.
#>

Write-Output 'Starting SetupComplete Script Process'
Set-ExecutionPolicy RemoteSigned -Force -Scope CurrentUser

# Ensure log directory exists
$LogPath = 'C:\Windows\Temp\osdcloud-logs'
if (!(Test-Path $LogPath)) {
    New-Item -Path $LogPath -ItemType Directory -Force | Out-Null
}
Start-Transcript -Path "$LogPath\SetupComplete.log" -ErrorAction Ignore

$StartTime = Get-Date
Write-Host "Start Time: $($StartTime.ToString('hh:mm:ss'))"

# Progress window -------------------------------------------------------------
$StepNames = @(
    'Configuring network and Delivery Optimization'
    'Updating Microsoft Defender'
    'Installing Windows Updates'
    'Installing driver updates'
    'Installing WinGet'
)
$script:StepState = [string[]]::new($StepNames.Count)
for ($i = 0; $i -lt $StepNames.Count; $i++) { $script:StepState[$i] = 'Pending' }

# Synchronized state shared with the window's runspace
$script:Sync = [hashtable]::Synchronized(@{
        Status    = 'Starting...'
        Checklist = ''
        Percent   = 0
        Start     = $StartTime
        Close     = $false
    })

function Start-ProgressWindow {
    try {
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'STA'
        $rs.ThreadOptions = 'ReuseThread'
        $rs.Open()
        $rs.SessionStateProxy.SetVariable('sync', $script:Sync)

        $ps = [powershell]::Create().AddScript({
                Add-Type -AssemblyName PresentationFramework
                [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" WindowState="Maximized" Topmost="True" ResizeMode="NoResize"
        ShowInTaskbar="False" Background="#FF101820">
  <Grid>
    <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" Width="720">
      <TextBlock Text="Setting up this PC" Foreground="White" FontSize="38" FontFamily="Segoe UI Semibold" Margin="0,0,0,6"/>
      <TextBlock Text="Please do not turn off or unplug the computer. It will restart automatically." Foreground="#FFFFC107" FontSize="16" FontFamily="Segoe UI" Margin="0,0,0,30"/>
      <TextBlock x:Name="Status" Foreground="White" FontSize="22" FontFamily="Segoe UI" Margin="0,0,0,12"/>
      <ProgressBar x:Name="Bar" Height="14" Minimum="0" Maximum="100" Foreground="#FF0078D4" Background="#FF2B3640" BorderThickness="0" Margin="0,0,0,24"/>
      <TextBlock x:Name="Checklist" Foreground="#FFD0D7DE" FontSize="18" FontFamily="Segoe UI Symbol" LineHeight="32"/>
      <TextBlock x:Name="Elapsed" Foreground="#FF8B98A5" FontSize="14" FontFamily="Segoe UI" Margin="0,24,0,0"/>
    </StackPanel>
  </Grid>
</Window>
'@
                $window = [Windows.Markup.XamlReader]::Load([System.Xml.XmlNodeReader]::new($xaml))
                $status = $window.FindName('Status')
                $bar = $window.FindName('Bar')
                $list = $window.FindName('Checklist')
                $elapsed = $window.FindName('Elapsed')

                $timer = [Windows.Threading.DispatcherTimer]::new()
                $timer.Interval = [TimeSpan]::FromMilliseconds(500)
                $timer.Add_Tick({
                        if ($sync.Close) { $window.Close(); return }
                        $status.Text = $sync.Status
                        $bar.Value = $sync.Percent
                        $list.Text = $sync.Checklist
                        $span = (Get-Date) - $sync.Start
                        $elapsed.Text = 'Elapsed: {0:00}:{1:00}:{2:00}' -f [int]$span.TotalHours, $span.Minutes, $span.Seconds
                    })
                $timer.Start()
                $window.ShowDialog() | Out-Null
            })
        $ps.Runspace = $rs
        $null = $ps.BeginInvoke()
    }
    catch {
        Write-Output "WARNING: Could not start progress window: $($_.Exception.Message)"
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

    $script:Sync.Checklist = $lines -join "`n"
    $script:Sync.Percent = [int](($finished / $StepNames.Count) * 100)
    if ($State -eq 'Running') { $script:Sync.Status = "Step $($Index + 1) of $($StepNames.Count): $($StepNames[$Index])..." }

    Write-Output "[$($Index + 1)/$($StepNames.Count)] $($StepNames[$Index]): $State | Time: $((Get-Date).ToString('hh:mm:ss'))"
}

Start-ProgressWindow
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
ipconfig /release | Out-Null
Start-Sleep -Seconds 2
ipconfig /renew | Out-Null
Start-Sleep -Seconds 2
Write-Output 'DHCP lease renewed'
Set-Step -Index 0 -State Done

# Run Defender Update Stack
Set-Step -Index 1 -State Running
try {
    Update-DefenderStack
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
    Start-WindowsUpdate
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
    Start-WindowsUpdateDriver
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
$script:Sync.Status = 'Setup complete. Restarting...'
$script:Sync.Percent = 100
$EndTime = Get-Date
Write-Host "End Time: $($EndTime.ToString('hh:mm:ss'))"
$TotalTime = New-TimeSpan -Start $StartTime -End $EndTime
$RunTimeMinutes = [math]::Round($TotalTime.TotalMinutes, 0)
Write-Host "Run Time: $RunTimeMinutes Minutes"
Stop-Transcript
Start-Sleep -Seconds 3
$script:Sync.Close = $true
Start-Sleep -Seconds 1
Restart-Computer -Force