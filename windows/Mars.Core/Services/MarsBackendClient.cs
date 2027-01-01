using System.Diagnostics;
using System.Text;

namespace Mars.Core.Services;

public sealed record BackendCommandResult(
    int ExitCode,
    string Stdout,
    string Stderr,
    bool Cancelled,
    TimeSpan Duration);

/// <summary>
/// Asynchronous, cancellable stdio protocol client for the shared Rust mars-core.exe backend.
/// Never exposes an unauthenticated localhost port; communicates strictly over private child stdio pipes.
/// </summary>
public sealed class MarsBackendClient
{
    private readonly string _executablePath;
    private const int MaxOutputChars = 4 * 1024 * 1024;

    public MarsBackendClient(string? executablePath = null)
    {
        _executablePath = executablePath ?? ResolveDefaultExecutable();
    }

    public string ExecutablePath => _executablePath;

    public static string ResolveDefaultExecutable()
    {
        var baseDir = AppContext.BaseDirectory;
        var candidates = new[]
        {
            Path.Combine(baseDir, "mars-core.exe"),
            Path.Combine(baseDir, "Assets", "Bin", "mars-core.exe"),
            Path.Combine(baseDir, "..", "..", "..", "..", "..", "windows", "Mars.App", "Assets", "Bin", "mars-core.exe"),
            Path.Combine(baseDir, "..", "..", "..", "..", "..", "target", "x86_64-pc-windows-msvc", "release", "mars-core.exe"),
        };
        foreach (var candidate in candidates)
        {
            var full = Path.GetFullPath(candidate);
            if (File.Exists(full)) return full;
        }
        return Path.Combine(baseDir, "mars-core.exe");
    }

    public async Task<BackendCommandResult> RunAsync(
        IReadOnlyList<string> args,
        Action<string>? onStdoutLine = null,
        string? stdinPayload = null,
        IReadOnlyDictionary<string, string>? extraEnv = null,
        CancellationToken cancellationToken = default)
    {
        if (!File.Exists(_executablePath))
        {
            throw new FileNotFoundException($"Mars backend executable not found at {_executablePath}", _executablePath);
        }

        var psi = new ProcessStartInfo
        {
            FileName = _executablePath,
            UseShellExecute = false,
            RedirectStandardInput = stdinPayload is not null,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
        };
        foreach (var arg in args)
        {
            psi.ArgumentList.Add(arg);
        }
        if (extraEnv is not null)
        {
            foreach (var kv in extraEnv)
            {
                psi.Environment[kv.Key] = kv.Value;
            }
        }

        var sw = Stopwatch.StartNew();
        using var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        var stdout = new StringBuilder();
        var stderr = new StringBuilder();

        proc.OutputDataReceived += (_, e) =>
        {
            if (e.Data is null) return;
            if (stdout.Length < MaxOutputChars)
            {
                stdout.AppendLine(e.Data);
            }
            onStdoutLine?.Invoke(e.Data);
        };
        proc.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is null) return;
            if (stderr.Length < MaxOutputChars)
            {
                stderr.AppendLine(e.Data);
            }
        };

        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();

        if (stdinPayload is not null)
        {
            await proc.StandardInput.WriteAsync(stdinPayload.AsMemory(), cancellationToken);
            proc.StandardInput.Close();
        }

        var cancelled = false;
        try
        {
            await proc.WaitForExitAsync(cancellationToken);
        }
        catch (OperationCanceledException)
        {
            cancelled = true;
            try
            {
                if (!proc.HasExited)
                {
                    proc.Kill(entireProcessTree: true);
                }
            }
            catch
            {
                // Process already exited.
            }
        }

        sw.Stop();
        var exitCode = cancelled ? -1 : proc.ExitCode;
        return new BackendCommandResult(
            ExitCode: exitCode,
            Stdout: stdout.ToString().TrimEnd(),
            Stderr: stderr.ToString().TrimEnd(),
            Cancelled: cancelled,
            Duration: sw.Elapsed);
    }
}
