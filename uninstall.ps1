#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Removes everything install.ps1 added: printers using the driver, the driver (and its
  driver-store package), the "LBP1120 CAPT Monitor" language monitor, and the test
  certificate from LocalMachine\Root and LocalMachine\TrustedPublisher.
#>
$ErrorActionPreference = 'Stop'
# Load the Cert: provider from this PowerShell's own modules (see install.ps1).
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1')

$DriverName = 'Canon LBP-1120 CAPT (x64)'
$Monitor    = 'LBP1120 CAPT Monitor'
$Subject    = 'CN=LBP1120 Test Driver Signing'

# Stop-Service returns once the service reports STOPPED; spoolsv.exe can still be exiting and keep
# lbp1120lm.dll mapped for a moment ("access denied" / "in use" on the next file operation).
function Stop-Spooler {
    Stop-Service Spooler -Force
    Get-Process spoolsv -ErrorAction SilentlyContinue | Wait-Process -Timeout 30 -ErrorAction SilentlyContinue
}

Get-Printer | Where-Object DriverName -eq $DriverName | ForEach-Object {
    "Removing printer $($_.Name)"; Remove-Printer -InputObject $_
}
if (Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue) {
    # Right after Remove-Printer the spooler may still report the driver "in use" (0x80070bb9) for a
    # few seconds. Leaving the driver would leave its package in the driver store, and the next
    # install would silently reuse that package's older files: retry, then stop.
    "Removing driver $DriverName"
    for ($i = 1; ; $i++) {
        try { Remove-PrinterDriver -Name $DriverName -RemoveFromDriverStore -ErrorAction Stop; break }
        catch {
            if ($i -ge 30) { throw "Could not remove the driver $DriverName (still in use after 30 s): $_ - restart Windows, then run uninstall.ps1 again." }
            Start-Sleep -Seconds 1
        }
    }
}

# A type cannot be added twice to one session (and an older run may have added another
# definition): use a name of its own, added once.
if (-not ('Lbp1120.Uninstall' -as [type])) { Add-Type -Namespace Lbp1120 -Name Uninstall -MemberDefinition @'
[DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool DeleteMonitorW(string pName, string pEnvironment, string pMonitorName);
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool MoveFileExW(string lpExistingFileName, string lpNewFileName, int dwFlags);
'@ }
$monKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Monitors\$Monitor"
$dll = Join-Path $env:SystemRoot 'System32\lbp1120lm.dll'
if ((Test-Path $monKey) -and [Lbp1120.Uninstall]::DeleteMonitorW($null, $null, $Monitor)) { "Removed language monitor $Monitor" }
# The spooler keeps a monitor loaded, and DeleteMonitor reports it "in use", until it restarts:
# remove what is left (registry key, DLL) with the spooler stopped.
if ((Test-Path $monKey) -or (Test-Path $dll)) {
    Stop-Spooler
    try {
        if (Test-Path $monKey) { Remove-Item $monKey -Recurse; "Removed language monitor $Monitor (spooler stopped)" }
        if (Test-Path $dll) {
            try { Remove-Item $dll; "Removed $dll" }
            catch {
                # Still mapped by a process ("access denied" even for administrators). A loaded DLL can
                # be renamed: free the name for the next install, delete the old file at restart.
                $old = "$dll.$([guid]::NewGuid().ToString('N')).old"
                Rename-Item $dll (Split-Path $old -Leaf)
                if (-not [Lbp1120.Uninstall]::MoveFileExW($old, $null, 4)) { "Could not schedule the deletion of $old" }   # MOVEFILE_DELAY_UNTIL_REBOOT
                "$dll is in use: renamed to $old (deleted at the next restart)"
            }
        }
    } finally { Start-Service Spooler }
}

Get-ChildItem Cert:\LocalMachine\Root, Cert:\LocalMachine\TrustedPublisher |
    Where-Object Subject -eq $Subject | ForEach-Object { "Removing certificate $($_.Thumbprint) from $($_.PSParentPath -replace '.*::', '')"; Remove-Item $_.PSPath }
"Done."
