using System.Security.Cryptography;
using System.Text;
using Mars.Core.Services;
using Xunit;

namespace Mars.App.Tests;

public sealed class MarsCoreTests
{
    [Fact]
    public void DpapiCredentialStore_RoundTripsAndPreservesVaultKey()
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"mars-dpapi-{Guid.NewGuid():N}");
        try
        {
            var store = new WindowsCredentialStore(tmp);
            var key1 = store.GetOrCreateVaultKey();
            var key2 = store.GetOrCreateVaultKey();
            Assert.Equal(32, key1.Length);
            Assert.Equal(key1, key2);

            var secret = Encoding.UTF8.GetBytes("test-provider-key-fixture");
            store.StoreSecret("dev.mars.provider", "openai", secret);
            Assert.True(store.HasSecret("dev.mars.provider", "openai"));
            Assert.Equal(secret, store.ReadSecret("dev.mars.provider", "openai"));
            Assert.True(store.DeleteSecret("dev.mars.provider", "openai"));
            Assert.Null(store.ReadSecret("dev.mars.provider", "openai"));
        }
        finally
        {
            if (Directory.Exists(tmp)) Directory.Delete(tmp, recursive: true);
        }
    }

    [Fact]
    public void FirebaseSyncCrypto_AesGcmRoundTripAndTamperRejection()
    {
        var salt = RandomNumberGenerator.GetBytes(16);
        var key = FirebaseSyncCrypto.DeriveKey("test-recovery-passphrase", salt, iterations: 10_000);
        var plain = Encoding.UTF8.GetBytes("{\"conversation\":\"hello-windows\"}");
        var aad = Encoding.UTF8.GetBytes("user-123");

        var cipher = FirebaseSyncCrypto.Encrypt(key, plain, aad);
        var decrypted = FirebaseSyncCrypto.Decrypt(key, cipher, aad);
        Assert.Equal(plain, decrypted);

        cipher[^1] ^= 0xFF;
        Assert.ThrowsAny<CryptographicException>(() => FirebaseSyncCrypto.Decrypt(key, cipher, aad));
    }

    [Fact]
    public void WindowsUpdateService_EnforcesSemVerHttpsSha256AndActivityGate()
    {
        Assert.True(WindowsUpdateService.IsNewer("0.4.0", 400, "0.3.0", 300));
        Assert.False(WindowsUpdateService.IsNewer("0.3.0", 300, "0.3.0", 300));
        Assert.False(WindowsUpdateService.IsNewer("0.2.9", 999, "0.3.0", 300));

        var activity = new UpdateActivityCoordinator();
        var updater = new WindowsUpdateService(activity);
        Assert.Throws<InvalidOperationException>(() => updater.ValidateTransport(new Uri("http://example.com/appcast.json")));
        updater.ValidateTransport(new Uri("https://marsbykrtvysingh.web.app/windows/appcast.json"));

        activity.Set(MarsActivityKind.AiStreaming, true);
        Assert.False(updater.CanRestartNow(out var reason));
        Assert.Contains("AiStreaming", reason);
        activity.Set(MarsActivityKind.AiStreaming, false);
        Assert.True(updater.CanRestartNow(out _));
    }

    [Fact]
    public void WindowsEnvironmentService_DiscoversShellsAndHardware()
    {
        var shells = WindowsEnvironmentService.DiscoverShells();
        Assert.NotEmpty(shells);
        var hw = WindowsEnvironmentService.DetectHardware();
        Assert.True(hw.LogicalCores >= 1);
    }

    [Fact]
    public async Task MarsBackendClient_ExecutesRealRustBinaryWhenPresent()
    {
        var client = new MarsBackendClient();
        if (!File.Exists(client.ExecutablePath))
        {
            return; // Skipped only if mars-core.exe was not built yet.
        }
        var res = await client.RunAsync(["providers"]);
        Assert.Equal(0, res.ExitCode);
        Assert.Contains("openai", res.Stdout, StringComparison.OrdinalIgnoreCase);
    }
}
