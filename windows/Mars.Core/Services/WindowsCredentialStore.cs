using System.Security.Cryptography;
using System.Text;

namespace Mars.Core.Services;

/// <summary>
/// Windows DPAPI-backed secure credential and vault-key store (DataProtectionScope.CurrentUser).
/// Never writes plaintext secrets, never logs credential material, and preserves existing keys on error.
/// </summary>
public sealed class WindowsCredentialStore
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("dev.mars.workspace.dpapi.v1");
    private readonly string _rootDir;

    public WindowsCredentialStore(string? rootDir = null)
    {
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        _rootDir = rootDir ?? Path.Combine(localAppData, "Mars", "credentials");
    }

    public void StoreSecret(string service, string account, ReadOnlySpan<byte> secret)
    {
        Directory.CreateDirectory(_rootDir);
        var path = SecretPath(service, account);
        var protectedBytes = ProtectedData.Protect(secret.ToArray(), Entropy, DataProtectionScope.CurrentUser);
        var tempPath = $"{path}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllBytes(tempPath, protectedBytes);
            File.Move(tempPath, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(tempPath)) File.Delete(tempPath);
        }
    }

    public byte[]? ReadSecret(string service, string account)
    {
        var path = SecretPath(service, account);
        if (!File.Exists(path)) return null;
        var protectedBytes = File.ReadAllBytes(path);
        return ProtectedData.Unprotect(protectedBytes, Entropy, DataProtectionScope.CurrentUser);
    }

    public bool DeleteSecret(string service, string account)
    {
        var path = SecretPath(service, account);
        if (!File.Exists(path)) return false;
        File.Delete(path);
        return true;
    }

    public bool HasSecret(string service, string account) => File.Exists(SecretPath(service, account));

    /// <summary>
    /// Retrieves or generates the 32-byte SQLCipher vault encryption key without ever resetting an existing key.
    /// </summary>
    public byte[] GetOrCreateVaultKey()
    {
        const string service = "dev.mars.private-storage";
        const string account = "development-v1";
        if (HasSecret(service, account))
        {
            return ReadSecret(service, account)
                ?? throw new CryptographicException("Existing vault key could not be decrypted. Refusing to reset key.");
        }
        var key = RandomNumberGenerator.GetBytes(32);
        StoreSecret(service, account, key);
        return key;
    }

    private string SecretPath(string service, string account)
    {
        var raw = Encoding.UTF8.GetBytes($"{service}\0{account}");
        var hash = Convert.ToHexString(SHA256.HashData(raw)).ToLowerInvariant();
        return Path.Combine(_rootDir, $"{hash}.dpapi");
    }
}
