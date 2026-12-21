<#
.SYNOPSIS
Internal: Starts a Windows executable with independent standard handles.
#>
function Start-WindowsDetachedProcess {
    [System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'The public caller checks ShouldProcess before dispatch.')]
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param (
        [System.Diagnostics.ProcessStartInfo]$StartInfo,
        [String]$InputText
    )

    if (-not ('JBUtils.DetachedProcess' -as [Type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;

namespace JBUtils {
    public static class DetachedProcess {
        [StructLayout(LayoutKind.Sequential)]
        struct Startup {
            public int size;
            public IntPtr reserved, desktop, title;
            public int x, y, width, height, columns, rows, fill, flags;
            public short show, reservedSize;
            public IntPtr reservedBytes, stdin, stdout, stderr, attributes;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct Info {
            public IntPtr process, thread;
            public int pid, tid;
        }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CreateProcess(string app, StringBuilder command, IntPtr processSecurity,
            IntPtr threadSecurity, bool inherit, int flags, string environment, string directory,
            ref Startup startup, out Info info);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, IntPtr key, IntPtr handles,
            IntPtr size, IntPtr previous, IntPtr returned);
        [DllImport("kernel32.dll")]
        static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport("kernel32.dll")]
        static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateFile(string path, uint access, int share, IntPtr security, int mode,
            int flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetHandleInformation(IntPtr handle, int mask, int flags);

        // CreateProcessW takes one mutable command line. Escape quotes and trailing slashes per CRT rules.
        static string Quote(string value) {
            var result = new StringBuilder("\"");
            int slashes = 0;
            foreach (char c in value) {
                if (c == '\\') {
                    slashes++;
                    continue;
                }
                result.Append('\\', c == '"' ? 2 * slashes + 1 : slashes).Append(c);
                slashes = 0;
            }
            return result.Append('\\', 2 * slashes).Append('"').ToString();
        }

        public static int Launch(ProcessStartInfo start, string input) {
            var command = new StringBuilder(Quote(start.FileName));
            foreach (var arg in start.ArgumentList) command.Append(' ').Append(Quote(arg));
            var variables = start.Environment.OrderBy(pair => pair.Key, StringComparer.OrdinalIgnoreCase)
                .Select(pair => pair.Key + "=" + pair.Value);
            string environment = string.Join("\0", variables) + "\0\0";
            using (var pipe = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable)) {
                var zero = IntPtr.Zero;
                var startup = new Startup { size = Marshal.SizeOf<Startup>(), flags = 0x100 };
                startup.stdin = pipe.ClientSafePipeHandle.DangerousGetHandle();
                var sink = CreateFile("NUL", 0x40000000, 3, zero, 3, 0, zero);
                if (sink == new IntPtr(-1)) throw new Win32Exception();
                startup.stdout = startup.stderr = sink;
                var handles = Marshal.AllocHGlobal(2 * IntPtr.Size);
                Marshal.WriteIntPtr(handles, startup.stdin);
                Marshal.WriteIntPtr(handles, IntPtr.Size, sink);
                bool initialized = false;
                Info info;
                try {
                    if (!SetHandleInformation(sink, 1, 1)) throw new Win32Exception();
                    var size = zero;
                    InitializeProcThreadAttributeList(zero, 1, 0, ref size);
                    startup.attributes = Marshal.AllocHGlobal(size);
                    initialized = InitializeProcThreadAttributeList(startup.attributes, 1, 0, ref size);
                    if (!initialized) throw new Win32Exception();
                    // PROC_THREAD_ATTRIBUTE_HANDLE_LIST restricts inheritance to stdin and NUL.
                    if (!UpdateProcThreadAttribute(startup.attributes, 0, new IntPtr(0x20002),
                        handles, new IntPtr(2 * IntPtr.Size), zero, zero))
                        throw new Win32Exception();
                    const int noWindow = 0x8000000, newGroup = 0x200, unicode = 0x400;
                    const int extended = 0x80000, breakaway = 0x1000000;
                    if (!CreateProcess(start.FileName, command, zero, zero, true,
                        noWindow | newGroup | unicode | extended | breakaway, environment,
                        start.WorkingDirectory, ref startup, out info)) throw new Win32Exception();
                } finally {
                    if (initialized) DeleteProcThreadAttributeList(startup.attributes);
                    Marshal.FreeHGlobal(startup.attributes);
                    Marshal.FreeHGlobal(handles);
                    CloseHandle(sink);
                }
                CloseHandle(info.thread);
                CloseHandle(info.process);
                pipe.DisposeLocalCopyOfClientHandle();
                if (!string.IsNullOrEmpty(input)) {
                    var bytes = Encoding.UTF8.GetBytes(input);
                    pipe.Write(bytes, 0, bytes.Length);
                }
                return info.pid;
            }
        }
    }
}
'@
    }
    $started = Get-Date
    [PSCustomObject]@{
        Id        = [JBUtils.DetachedProcess]::Launch($StartInfo, $InputText)
        FilePath  = $StartInfo.FileName
        StartTime = $started
    }
}
