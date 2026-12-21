<#
.SYNOPSIS
Stops a process and all child processes that it spawned.

.DESCRIPTION
Stops a process and all child processes that it spawned.

.PARAMETER ProcessId
ID of the process to stop.

.EXAMPLE
Get-Process cmd | Stop-ProcessTree

.LINK
https://stackoverflow.com/a/55942155/14628263

.NOTES
N/A
#>
function Stop-ProcessTree {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(ValueFromPipelineByPropertyName = $true)]
        [Alias('Id')]
        [Int[]]$ProcessId
    )

    process {
        foreach ($id in $ProcessId) {
            if ($PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows) {
                $processes = Get-CimInstance -ClassName Win32_Process
            }
            else {
                $processTableArguments = '-A', '-o', 'pid=', '-o', 'ppid='
                # Resolve the executable: Windows analyzer fixes rewrite the bare `ps` alias to Get-Process.
                $processTable = Get-Command -Name ps -CommandType Application -ErrorAction Stop |
                    Select-Object -First 1
                $processRows = & $processTable.Source @processTableArguments
                if (-not $processRows -or $LASTEXITCODE -ne 0) {
                    throw 'Unable to read the process table with ps.'
                }

                $processes = foreach ($row in $processRows) {
                    if ($row -match '^\s*(\d+)\s+(\d+)\s*$') {
                        [PSCustomObject]@{
                            ProcessId       = [int]$Matches[1]
                            ParentProcessId = [int]$Matches[2]
                        }
                    }
                }
            }

            $currentProcess = $processes | Where-Object -FilterScript { $_.ProcessId -eq $PID }
            $protectedIds = $PID, $currentProcess.ParentProcessId
            if ($protectedIds -contains $id) {
                continue
            }

            $processes |
                Where-Object -FilterScript {
                    $_.ParentProcessId -eq $id -and $protectedIds -notcontains $_.ProcessId
                } |
                ForEach-Object -Process { Stop-ProcessTree -ProcessId $_.ProcessId }
            $processToStop = Get-Process -Id $id -ErrorAction SilentlyContinue
            if ($processToStop -and $PSCmdlet.ShouldProcess("PID $id", 'Stop process')) {
                $processToStop | Stop-Process -Force -PassThru -Confirm:$false | Wait-Process
            }
        }
    }
}
