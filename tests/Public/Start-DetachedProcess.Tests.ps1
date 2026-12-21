Describe 'Start-DetachedProcess' -Tag 'Unit' {
    BeforeAll {
        . $PSScriptRoot/../../src/Private/Start-WindowsDetachedProcess.ps1
        . $PSScriptRoot/../../src/Public/Start-DetachedProcess.ps1
    }

    It 'does nothing under WhatIf' {
        Start-DetachedProcess -FilePath missing-application -WhatIf | Should -BeNullOrEmpty
    }

    It 'rejects missing programs' {
        { Start-DetachedProcess -FilePath missing-application -Confirm:$false } | Should -Throw
    }

    It 'passes separate arguments and child settings to the Windows launcher' {
        Mock Start-WindowsDetachedProcess { $StartInfo }
        Set-Variable -Name IsWindows -Value $true -Scope Local -Force
        $parameters = @{
            FilePath     = 'pwsh'
            ArgumentList = @('two words', '', 'a"b')
            Environment  = @{ JB_DETACHED_TEST = 'child' }
            InputText    = 'request'
            Confirm      = $false
        }
        $result = Start-DetachedProcess @parameters
        $result.ArgumentList | Should -Be $parameters.ArgumentList
        $result.WorkingDirectory | Should -Be $PWD.Path
        $result.Environment['JB_DETACHED_TEST'] | Should -Be 'child'
        $env:JB_DETACHED_TEST | Should -BeNullOrEmpty
        Should -Invoke Start-WindowsDetachedProcess -Times 1 -ParameterFilter { $InputText -eq 'request' }
    }
}

Describe 'Detached process lifetime' -Tag 'HostIntegration' {
    It 'survives parent exit with independent streams' {
        $parent = Join-Path -Path $TestDrive -ChildPath 'parent.ps1'
        $marker = Join-Path -Path $TestDrive -ChildPath 'marker'
        $worker = Join-Path -Path $TestDrive -ChildPath 'worker.ps1'
        [System.IO.File]::WriteAllText($worker, @'
param ($Value)
[Console]::InputEncoding = [System.Text.UTF8Encoding]::new($false)
$text = [Console]::In.ReadToEnd()
Start-Sleep -Seconds 2
[Console]::Out.Write('x' * 200000)
[Console]::Error.Write('y' * 200000)
[IO.File]::WriteAllText($env:JB_MARKER, "$PID|$text|$Value|$PWD")
'@)
        [System.IO.File]::WriteAllText($parent, @'
param ($Root, $Worker, $Marker)
$ErrorActionPreference = 'Stop'
. "$Root/src/Private/Start-WindowsDetachedProcess.ps1"
. "$Root/src/Public/Start-DetachedProcess.ps1"
$options = @{
    FilePath         = 'pwsh'
    ArgumentList     = @('-NoProfile', '-File', $Worker, 'a "quoted" $value')
    WorkingDirectory = $PSScriptRoot
    Environment      = @{ JB_MARKER = $Marker }
    InputText        = 'request π'
    Confirm          = $false
}
$child = Start-DetachedProcess @options
$child.Id
'@)
        $arguments = @('-NoProfile', '-File', $parent, "$PSScriptRoot/../..", $worker, $marker)
        if ($IsMacOS) {
            $output = & /usr/bin/script -q /dev/null pwsh @arguments
            $childId = ($output -join '').Trim() -replace '^\D+', ''
        }
        else {
            $childId = & pwsh @arguments
        }
        $LASTEXITCODE | Should -Be 0
        Test-Path -LiteralPath $marker | Should -BeFalse
        $childId | Should -Match '^\d+$'
        $deadline = [DateTime]::UtcNow.AddSeconds(12)
        while (!(Test-Path -LiteralPath $marker) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 100
        }
        $expected = ('{0}|request π|a "quoted" $value|{1}' -f $childId, $TestDrive)
        [System.IO.File]::ReadAllText($marker) | Should -BeExactly $expected
        # Let the child release the test drive before Pester removes it.
        Wait-Process -Id $childId -Timeout 10 -ErrorAction SilentlyContinue
    }
}
