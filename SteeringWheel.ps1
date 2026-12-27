# ============================================================
# SteeringWheel.ps1
# Arduino Potentiometer -> Serial -> vJoy Virtual Steering
# PowerShell ISE compatible
# ============================================================

# NOTE: you need to download vJoy from here:
# https://github.com/jshafer817/vJoy/releases/tag/v2.1.9.1

# Configuration
$Port = "COM8"
$BaudRate = 9600
$DeviceId = 1

# vJoy DLL
$dllPath = "C:\Program Files\vJoy\x64\vJoyInterface.dll"

# Arduino configuration
$AdcMinimum = 0
$AdcMaximum = 1023

# Display configuration
$GraphWidth = 41
$GraphCenter = 20
$RefreshInterval = 100

$ErrorActionPreference = "Stop"

# ------------------------------------------------------------
# Check environment
# ------------------------------------------------------------

if (-not [Environment]::Is64BitProcess) {
    throw "Run the 64-bit version of PowerShell ISE."
}

if (-not (Test-Path $dllPath)) {
    throw "vJoy DLL not found: $dllPath"
}

# ------------------------------------------------------------
# Native vJoy interface
# Using a new class name avoids conflicts with older versions
# already loaded in the PowerShell ISE session.
# ------------------------------------------------------------

if (-not ([System.Management.Automation.PSTypeName]'SteeringVJoyBridge2026').Type) {

    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class SteeringVJoyBridge2026
{
    [DllImport("kernel32.dll",
        CharSet = CharSet.Unicode,
        SetLastError = true)]
    public static extern IntPtr LoadLibrary(string path);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern bool vJoyEnabled();

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern int GetVJDStatus(uint id);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern bool AcquireVJD(uint id);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern void RelinquishVJD(uint id);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern uint GetVJDAxisExist(uint id, uint axis);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern bool GetVJDAxisMin(
        uint id, uint axis, ref long min);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern bool GetVJDAxisMax(
        uint id, uint axis, ref long max);

    [DllImport("vJoyInterface.dll",
        CallingConvention = CallingConvention.StdCall)]
    public static extern bool SetAxis(
        int value, uint id, uint axis);
}
"@
}

# ------------------------------------------------------------
# Initialize
# ------------------------------------------------------------

$serial = $null
$acquired = $false
$axis = [uint32]0x30 # HID_USAGE_X

try {

    Write-Host "Loading vJoy..." -ForegroundColor Cyan

    $module = [SteeringVJoyBridge2026]::LoadLibrary($dllPath)

    if ($module -eq [IntPtr]::Zero) {
        throw "Could not load vJoyInterface.dll."
    }

    if (-not [SteeringVJoyBridge2026]::vJoyEnabled()) {
        throw "vJoy driver is disabled."
    }

    # Device status:
    # 0 = OWN
    # 1 = FREE
    # 2 = BUSY
    # 3 = MISSING
    # 4 = UNKNOWN

    $status = [SteeringVJoyBridge2026]::GetVJDStatus(
        [uint32]$DeviceId
    )

    if ($status -eq 1) {
        if (-not [SteeringVJoyBridge2026]::AcquireVJD(
            [uint32]$DeviceId
        )) {
            throw "Could not acquire vJoy device $DeviceId."
        }

        $acquired = $true
    }
    elseif ($status -eq 0) {
        # Already owned by this application.
        $acquired = $true
    }
    else {
        throw "vJoy device $DeviceId is unavailable. Status: $status"
    }

    # Check whether the device has an X axis.
    if ([SteeringVJoyBridge2026]::GetVJDAxisExist(
        [uint32]$DeviceId, $axis
    ) -ne 1) {
        throw "The selected vJoy device does not have an X axis."
    }

    # Retrieve axis limits.
    [long]$min = 0
    [long]$max = 0

    if (-not [SteeringVJoyBridge2026]::GetVJDAxisMin(
        [uint32]$DeviceId, $axis, [ref]$min
    )) {
        throw "Could not retrieve X-axis minimum."
    }

    if (-not [SteeringVJoyBridge2026]::GetVJDAxisMax(
        [uint32]$DeviceId, $axis, [ref]$max
    )) {
        throw "Could not retrieve X-axis maximum."
    }

    if ($max -le $min) {
        throw "Invalid vJoy axis range: $min to $max."
    }

    # --------------------------------------------------------
    # Connect to Arduino
    # --------------------------------------------------------

    Write-Host "Connecting to Arduino on $Port..." -ForegroundColor Cyan

    $serial = [System.IO.Ports.SerialPort]::new(
        $Port,
        $BaudRate,
        [System.IO.Ports.Parity]::None,
        8,
        [System.IO.Ports.StopBits]::One
    )

    $serial.ReadTimeout = 1000
    $serial.NewLine = "`n"
    $serial.Open()

    # Arduino may restart when its serial port opens.
    Start-Sleep -Seconds 2

    # Discard stale startup readings.
    $serial.DiscardInBuffer()

    Write-Host ""
    Write-Host "========================================" -ForegroundColor Green
    Write-Host " DIY STEERING WHEEL ACTIVE" -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Green
    Write-Host "Arduino: $Port"
    Write-Host "Baud: $BaudRate"
    Write-Host "vJoy Device: $DeviceId"
    Write-Host "X Axis: $min -> $max"
    Write-Host ""
    Write-Host "Move the potentiometer to control the wheel."
    Write-Host "Press Ctrl+C or use Stop in PowerShell ISE."
    Write-Host ""

    # --------------------------------------------------------
    # Main loop
    # --------------------------------------------------------

    $uiClock = [System.Diagnostics.Stopwatch]::StartNew()

    while ($true) {

        try {
            $line = $serial.ReadLine().Trim()
        }
        catch [System.TimeoutException] {
            continue
        }

        # Parse Arduino ADC value.
        [int]$raw = 0

        if (-not [int]::TryParse($line, [ref]$raw)) {
            continue
        }

        if ($raw -lt $AdcMinimum -or $raw -gt $AdcMaximum) {
            continue
        }

        # Normalize ADC to 0.0 - 1.0.
        $normalized = (
            ($raw - $AdcMinimum) /
            [double]($AdcMaximum - $AdcMinimum)
        )

        # Map ADC to vJoy axis range.
        $position = [int][Math]::Round(
            $min + ($normalized * ($max - $min))
        )

        # Update vJoy X axis.
        if (-not [SteeringVJoyBridge2026]::SetAxis(
            $position,
            [uint32]$DeviceId,
            $axis
        )) {
            throw "Failed to update vJoy X axis."
        }

        # Refresh visual display every 100 ms.
        if ($uiClock.ElapsedMilliseconds -ge $RefreshInterval) {

            $marker = [int][Math]::Round(
                $normalized * ($GraphWidth - 1)
            )

            $track = [char[]]("-" * $GraphWidth)

            $track[$GraphCenter] = '|'
            $track[$marker] = 'O'

            $graph = "LEFT [" + (-join $track) + "] RIGHT"

            $percent = [Math]::Round(
                $normalized * 100, 1
            )

            $info = (
                "ADC: {0,4}/1023 | Steering: {1,5}% | vJoy X: {2}" -f
                $raw, $percent, $position
            )

            Write-Progress `
                -Activity "DIY Steering Wheel - vJoy" `
                -Status "$graph | $info" `
                -PercentComplete ([int]$percent)

            $uiClock.Restart()
        }
    }
}
finally {

    # --------------------------------------------------------
    # Cleanup
    # --------------------------------------------------------

    Write-Progress -Activity "DIY Steering Wheel - vJoy" -Completed

    if ($null -ne $serial) {

        if ($serial.IsOpen) {
            $serial.Close()
        }

        $serial.Dispose()
    }

    if ($acquired) {
        [SteeringVJoyBridge2026]::RelinquishVJD(
            [uint32]$DeviceId
        )
    }

    Write-Host ""
    Write-Host "Steering bridge stopped." -ForegroundColor Yellow
}
