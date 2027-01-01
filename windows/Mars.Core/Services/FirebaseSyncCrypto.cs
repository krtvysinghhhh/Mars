using System.Security.Cryptography;
using System.Text;

namespace Mars.Core.Services;

/// <summary>
/// Cross-platform AES-256-GCM encrypted payload helper compatible with Mars macOS CloudSyncCoordinator.
/// Syncs only encrypted user documents; never syncs API keys or machine-specific paths.
/// </summary>
public sealed class FirebaseSyncCrypto
{
    private const int NonceSize = 12;
    private const int TagSize = 16;

    public static byte[] DeriveKey(string passphrase, ReadOnlySpan<byte> salt, int iterations = 210_000)
    {
        return Rfc2898DeriveBytes.Pbkdf2(
            Encoding.UTF8.GetBytes(passphrase),
            salt,
            iterations,
            HashAlgorithmName.SHA256,
            32);
    }

    public static byte[] Encrypt(ReadOnlySpan<byte> key, ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> associatedData = default)
    {
        var nonce = RandomNumberGenerator.GetBytes(NonceSize);
        var ciphertext = new byte[plaintext.Length];
        var tag = new byte[TagSize];
        using var aes = new AesGcm(key, TagSize);
        aes.Encrypt(nonce, plaintext, ciphertext, tag, associatedData);

        var combined = new byte[NonceSize + ciphertext.Length + TagSize];
        Buffer.BlockCopy(nonce, 0, combined, 0, NonceSize);
        Buffer.BlockCopy(ciphertext, 0, combined, NonceSize, ciphertext.Length);
        Buffer.BlockCopy(tag, 0, combined, NonceSize + ciphertext.Length, TagSize);
        return combined;
    }

    public static byte[] Decrypt(ReadOnlySpan<byte> key, ReadOnlySpan<byte> combined, ReadOnlySpan<byte> associatedData = default)
    {
        if (combined.Length < NonceSize + TagSize)
        {
            throw new CryptographicException("Encrypted sync payload is truncated.");
        }
        var nonce = combined[..NonceSize];
        var cipherLen = combined.Length - NonceSize - TagSize;
        var ciphertext = combined.Slice(NonceSize, cipherLen);
        var tag = combined.Slice(NonceSize + cipherLen, TagSize);
        var plaintext = new byte[cipherLen];
        using var aes = new AesGcm(key, TagSize);
        aes.Decrypt(nonce, ciphertext, tag, plaintext, associatedData);
        return plaintext;
    }
}
