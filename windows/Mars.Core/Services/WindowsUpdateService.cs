using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Mars.Core.Services;

public enum WindowsInstallSource
{
    DirectDownload,
    WinGet,
    Msix,
    Development,
}

public enum MarsActivityKind
{
    AiStreaming,
    MarsianTask,
    TerminalSession,
    GitOperation,
    FileWrite,
    DatabaseTransaction,
    UnsavedDraft,
    BackupRestore,
    CloudSync,
    PluginOrMcp,
    LocalInference,
}

public sealed class UpdateActivityCoordinator
{
    private readonly HashSet<MarsActivityKind> _active = [];
    private readonly object _lock = new();

    public bool IsBusy
    {
        get { lock (_lock) return _active.Count > 0; }
    }

    public string? PrimaryReason
    {
        get
        {
            lock (_lock)
            {
                if (_active.Count == 0) return null;
                var first = _active.First();
                return _active.Count == 1
                    ? $"{first} in progress"
                    : $"{first} and {_active.Count - 1} other active task(s)";
            }
        }
    }

    public void Set(MarsActivityKind kind, bool active)
    {
        lock (_lock)
        {
            if (active) _active.Add(kind);
            else _active.Remove(kind);
        }
    }
}

public sealed record WindowsReleaseMetadata(
    string Version,
    int BuildNumber,
    string Architecture,
    string MinimumWindowsVersion,
    string DownloadUrl,
    long LengthBytes,
    string Sha256,
    string ReleaseNotes,
    string Channel);

/// <summary>
/// Native Windows software update engine with HTTPS transport enforcement,
/// semver/build downgrade protection, SHA-256 verification, WinGet detection,
/// and active-work safe-to-quit gating.
/// </summary>
public sealed class WindowsUpdateService
{
    public const string DefaultFeedUrl = "https://marsbykrtvysingh.web.app/windows/appcast.json";

    private readonly HttpClient _http;
    private readonly UpdateActivityCoordinator _activity;
    private readonly bool _allowLoopbackHttp;

    public WindowsUpdateService(
        UpdateActivityCoordinator? activity = null,
        HttpClient? httpClient = null,
        bool allowLoopbackHttp = false)
    {
        _activity = activity ?? new UpdateActivityCoordinator();
        _http = httpClient ?? new HttpClient { Timeout = TimeSpan.FromSeconds(20) };
        _allowLoopbackHttp = allowLoopbackHttp;
    }

    public UpdateActivityCoordinator Activity => _activity;

    public static bool IsNewer(string candidateVersion, int candidateBuild, string currentVersion, int currentBuild)
    {
        if (Version.TryParse(NormalizeSemVer(candidateVersion), out var cand)
            && Version.TryParse(NormalizeSemVer(currentVersion), out var curr))
        {
            var cmp = cand.CompareTo(curr);
            if (cmp != 0) return cmp > 0;
        }
        return candidateBuild > currentBuild;
    }

    public void ValidateTransport(Uri uri)
    {
        if (uri.Scheme.Equals("https", StringComparison.OrdinalIgnoreCase)) return;
        if (_allowLoopbackHttp
            && uri.Scheme.Equals("http", StringComparison.OrdinalIgnoreCase)
            && uri.IsLoopback)
        {
            return;
        }
        throw new InvalidOperationException("Updates must be served over HTTPS.");
    }

    public static bool VerifyArchiveSha256(string filePath, string expectedSha256)
    {
        if (string.IsNullOrWhiteSpace(expectedSha256)) return false;
        using var stream = File.OpenRead(filePath);
        var actual = Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
        return string.Equals(actual, expectedSha256.Trim().ToLowerInvariant(), StringComparison.Ordinal);
    }

    public async Task<WindowsReleaseMetadata?> CheckForUpdateAsync(
        string currentVersion,
        int currentBuild,
        string architecture,
        string feedUrl = DefaultFeedUrl,
        CancellationToken ct = default)
    {
        var uri = new Uri(feedUrl);
        ValidateTransport(uri);

        using var req = new HttpRequestMessage(HttpMethod.Get, uri);
        req.Headers.UserAgent.ParseAdd($"Mars/{currentVersion} (Windows; {architecture})");
        using var resp = await _http.SendAsync(req, ct);
        resp.EnsureSuccessStatusCode();

        var json = await resp.Content.ReadAsStringAsync(ct);
        var doc = JsonSerializer.Deserialize<WindowsReleaseMetadata>(
            json,
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
        if (doc is null) return null;

        ValidateTransport(new Uri(doc.DownloadUrl));
        if (!string.Equals(doc.Architecture, architecture, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }
        return IsNewer(doc.Version, doc.BuildNumber, currentVersion, currentBuild) ? doc : null;
    }

    public bool CanRestartNow(out string? deferredReason)
    {
        deferredReason = _activity.PrimaryReason;
        return !_activity.IsBusy;
    }

    private static string NormalizeSemVer(string raw)
    {
        var trimmed = raw.Trim().TrimStart('v', 'V');
        var dash = trimmed.IndexOf('-');
        return dash >= 0 ? trimmed[..dash] : trimmed;
    }
}
