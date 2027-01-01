using System.Runtime.InteropServices;

namespace Mars.Core.Services;

public sealed record WindowsShellInfo(string Name, string ExecutablePath, string[] DefaultArgs);

public sealed record WindowsHardwareSummary(
    string Architecture,
    int LogicalCores,
    long TotalMemoryMb,
    bool HasNvidiaCudaHint,
    string RecommendedInferenceBackend);

/// <summary>
/// Dynamic Windows shell discovery for ConPTY terminal sessions and hardware detection for local GGUF inference.
/// </summary>
public static class WindowsEnvironmentService
{
    public static IReadOnlyList<WindowsShellInfo> DiscoverShells()
    {
        var shells = new List<WindowsShellInfo>();
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var system32 = Environment.GetFolderPath(Environment.SpecialFolder.System);

        var candidates = new (string Name, string Path, string[] Args)[]
        {
            ("PowerShell 7", Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"), ["-NoLogo"]),
            ("Windows PowerShell", Path.Combine(system32, "WindowsPowerShell", "v1.0", "powershell.exe"), ["-NoLogo"]),
            ("Command Prompt", Path.Combine(system32, "cmd.exe"), []),
            ("Git Bash", Path.Combine(programFiles, "Git", "bin", "bash.exe"), ["--login", "-i"]),
            ("WSL", Path.Combine(system32, "wsl.exe"), []),
        };

        foreach (var (name, path, args) in candidates)
        {
            if (File.Exists(path))
            {
                shells.Add(new WindowsShellInfo(name, path, args));
            }
        }
        return shells;
    }

    public static WindowsHardwareSummary DetectHardware()
    {
        var arch = RuntimeInformation.OSArchitecture.ToString().ToLowerInvariant();
        var cores = Environment.ProcessorCount;
        var memMb = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / (1024 * 1024);
        var system32 = Environment.GetFolderPath(Environment.SpecialFolder.System);
        var hasCuda = File.Exists(Path.Combine(system32, "nvcuda.dll"));
        var backend = hasCuda ? "CUDA (with CPU fallback)" : "CPU";
        return new WindowsHardwareSummary(arch, cores, memMb, hasCuda, backend);
    }
}
