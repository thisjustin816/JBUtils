Describe 'Windows process tree' -Tag 'Unit' -Skip:($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    BeforeAll {
        . $PSScriptRoot/../../src/Public/Stop-ProcessTree.ps1
    }

    BeforeEach {
        # One process, parented to something no test asks about, so no id resolves a child and the
        # recursion terminates immediately. That isolates which ids reach Get-Process.
        Mock Get-CimInstance { [PSCustomObject]@{ ProcessId = $PID; ParentProcessId = 1 } }
        Mock Get-Process { [PSCustomObject]@{ Id = $Id } }
        Mock Stop-Process { }
        Mock Wait-Process { }
    }

    It 'should look up each requested process on its own' {
        # Regression: this resolved the whole -ProcessId array on every pass, so the first id killed
        # every requested process. Later ids were then already dead, Win32_Process reported no
        # children for them, and their descendants were orphaned instead of stopped.
        Stop-ProcessTree -ProcessId 424242, 434343

        Should -Invoke Get-Process -Exactly 2
        Should -Invoke Get-Process -Exactly 1 -ParameterFilter {
            $Id.Count -eq 1 -and $Id[0] -eq 424242
        }
        Should -Invoke Get-Process -Exactly 1 -ParameterFilter {
            $Id.Count -eq 1 -and $Id[0] -eq 434343
        }
    }

    It 'should stop a process it resolved' {
        Stop-ProcessTree -ProcessId 424242

        Should -Invoke Stop-Process -Exactly 1
    }

    It 'should stop nothing when the process is already gone' {
        Mock Get-Process { }

        Stop-ProcessTree -ProcessId 424242

        Should -Invoke Stop-Process -Exactly 0
    }

    It 'should stop a child before its parent' {
        # 424242 has one child, 999999. The child is stopped through the recursive call, so both ids
        # reach Get-Process even though only the parent was requested.
        Mock Get-CimInstance {
            @(
                [PSCustomObject]@{ ProcessId = 999999; ParentProcessId = 424242 }
                [PSCustomObject]@{ ProcessId = $PID; ParentProcessId = 1 }
            )
        }

        Stop-ProcessTree -ProcessId 424242

        Should -Invoke Get-Process -Exactly 1 -ParameterFilter { $Id[0] -eq 999999 }
        Should -Invoke Get-Process -Exactly 1 -ParameterFilter { $Id[0] -eq 424242 }
    }

    It 'should not stop the current process or its parent' {
        Mock Get-CimInstance {
            @(
                [PSCustomObject]@{ ProcessId = $PID; ParentProcessId = 999999 }
                [PSCustomObject]@{ ProcessId = 999999; ParentProcessId = 424242 }
            )
        }

        Stop-ProcessTree -ProcessId 424242, 999999, $PID

        Should -Invoke Get-Process -Exactly 0 -ParameterFilter { $Id[0] -eq $PID }
        Should -Invoke Get-Process -Exactly 0 -ParameterFilter { $Id[0] -eq 999999 }
    }
}

Describe 'POSIX process tree' -Tag 'Unit' -Skip:(-not ($IsMacOS -or $IsLinux)) {
    BeforeAll {
        . $PSScriptRoot/../../src/Public/Stop-ProcessTree.ps1

        $script:processTable = Join-Path -Path $TestDrive -ChildPath 'ps-fixture.ps1'
        [System.IO.File]::WriteAllText($script:processTable, @'
if (($args -join ' ') -cne '-A -o pid= -o ppid=') {
    throw 'Unexpected ps arguments.'
}
' 424242  1', '  434343   424242', ' 414141  424242', " $PID  414141", '  444444  434343'
exit 0
'@)
        Mock Get-Command { [PSCustomObject]@{ Source = $script:processTable } } -ParameterFilter { $Name -eq 'ps' }

        $script:fixtureProcess = Get-Process -Id $PID
    }

    BeforeEach {
        $script:resolvedIds = [System.Collections.Generic.List[int]]::new()
        Mock Get-Process {
            $script:resolvedIds.Add($Id[0])
            $script:fixtureProcess
        }
        Mock Stop-Process { $script:fixtureProcess }
        Mock Wait-Process { }
    }

    It 'stops descendants before their parents for piped process IDs' {
        [PSCustomObject]@{ Id = 424242 } | Stop-ProcessTree

        ($script:resolvedIds -join ',') | Should -Be '444444,434343,424242'
        Should -Invoke Stop-Process -Exactly 3 -ParameterFilter { $Force -and $PassThru }
        Should -Invoke Wait-Process -Exactly 3
    }

    It 'protects the current process and its parent when requested directly' {
        Stop-ProcessTree -ProcessId $PID, 414141

        Should -Invoke Stop-Process -Exactly 0
    }

    It 'leaves the entire tree running with WhatIf' {
        Stop-ProcessTree -ProcessId 424242 -WhatIf

        Should -Invoke Stop-Process -Exactly 0
        Should -Invoke Wait-Process -Exactly 0
    }
}
