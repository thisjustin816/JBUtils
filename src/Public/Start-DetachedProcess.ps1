<#
.SYNOPSIS
Starts a program independently of the current terminal.

.DESCRIPTION
Requires PowerShell 7 and, on Unix, Perl with POSIX support. Discards output and errors.
A Windows job that forbids breakaway can prevent startup.

.PARAMETER FilePath
Executable path or application name on PATH.

.PARAMETER ArgumentList
Individual arguments passed without shell expansion.

.PARAMETER WorkingDirectory
Child directory. Defaults to the current location.

.PARAMETER Environment
Additional or replacement environment variables for the child only.

.PARAMETER InputText
UTF-8 text sent without a trailing newline. Standard input closes even when omitted.
The program must consume the input before a large write can complete. On Windows the child
runs with a hidden console, so a PowerShell child should set [Console]::InputEncoding to UTF-8
before reading non-ASCII input.

.EXAMPLE
Start-DetachedProcess -FilePath pwsh -ArgumentList '-NoProfile', '-File', 'worker.ps1'
#>
function Start-DetachedProcess {
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([PSCustomObject])]
    param (
        [Parameter(Mandatory = $true)]
        [String]$FilePath,
        [String[]]$ArgumentList,
        [String]$WorkingDirectory = $PWD,
        [Hashtable]$Environment,
        [String]$InputText
    )

    if (-not $PSCmdlet.ShouldProcess($FilePath, 'Start detached process')) {
        return
    }
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        throw 'Start-DetachedProcess requires PowerShell 7 or later.'
    }
    $target = (Get-Command -Name $FilePath -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    if (-not $target) {
        throw "Executable not found: $FilePath"
    }
    $info = [System.Diagnostics.ProcessStartInfo]::new($target)
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($WorkingDirectory)
    foreach ($key in $Environment.Keys) {
        $info.Environment[$key] = $Environment[$key]
    }
    if (-not $IsWindows) {
        $perl = Get-Command -Name perl -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $info.FileName = $perl.Source
        $info.RedirectStandardInput = $true
        $info.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
        $info.RedirectStandardError = $true
        # A duplicate of stderr closes on exec, so EOF acknowledges startup without waiting for the child.
        $launcher = @'
use POSIX ();
use Fcntl qw(F_SETFD FD_CLOEXEC);
open my $status, ">&", \*STDERR or die "dup: $!";
fcntl($status, F_SETFD, FD_CLOEXEC) or die "fcntl: $!";
defined POSIX::setsid() or die "setsid: $!";
open STDOUT, ">", "/dev/null" or die "stdout: $!";
open STDERR, ">&", \*STDOUT or die "stderr: $!";
exec { $ARGV[0] } @ARGV;
print $status "exec $ARGV[0]: $!";
exit 1;
'@
        foreach ($value in @('-e', $launcher, '--', $target)) {
            $info.ArgumentList.Add($value)
        }
    }
    foreach ($argument in $ArgumentList) {
        $info.ArgumentList.Add($argument)
    }
    if ($IsWindows) {
        Start-WindowsDetachedProcess -StartInfo $info -InputText $InputText
        return
    }

    $started = Get-Date
    $child = [System.Diagnostics.Process]::Start($info)
    try {
        $failure = $child.StandardError.ReadToEnd()
        if ($failure) {
            throw "Cannot launch $target. $failure"
        }
        try {
            if ($InputText) {
                $child.StandardInput.Write($InputText)
            }
        }
        finally {
            $child.StandardInput.Close()
        }
        [PSCustomObject]@{
            Id        = $child.Id
            FilePath  = $target
            StartTime = $started
        }
    }
    finally {
        $child.Dispose()
    }
}
