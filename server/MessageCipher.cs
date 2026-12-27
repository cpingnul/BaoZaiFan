using System.Security.Cryptography;
using System.Text;

namespace Baozaifan.Server;

/// <summary>
/// 消息内容静态加密：AES-256-GCM。
/// 数据库里存 "enc:v1:" + Base64(nonce(12) || tag(16) || ciphertext)；
/// 旧版本留下的明文行没有前缀，读取时原样返回（向后兼容）。
/// 密钥优先取环境变量 BAOZAIFAN_MSG_KEY（Base64 编码的 32 字节），
/// 否则读取数据库同目录下的 msg.key，不存在则自动生成。
/// </summary>
public static class MessageCipher
{
    private const string Prefix = "enc:v1:";
    private const int NonceBytes = 12;
    private const int TagBytes = 16;
    private static readonly byte[] Aad = Encoding.UTF8.GetBytes("baozaifan-msg-v1");
    private static byte[] _key = [];

    public static void Init(string dbPath)
    {
        string? envKey = Environment.GetEnvironmentVariable("BAOZAIFAN_MSG_KEY");
        if (!string.IsNullOrWhiteSpace(envKey))
        {
            byte[] key;
            try
            {
                key = Convert.FromBase64String(envKey.Trim());
            }
            catch (FormatException)
            {
                throw new InvalidOperationException("BAOZAIFAN_MSG_KEY 必须是 Base64 编码的 32 字节密钥");
            }
            if (key.Length != 32)
                throw new InvalidOperationException("BAOZAIFAN_MSG_KEY 必须是 Base64 编码的 32 字节密钥");
            _key = key;
            return;
        }

        string keyPath = Path.Combine(Path.GetDirectoryName(dbPath) ?? ".", "msg.key");
        if (File.Exists(keyPath))
        {
            byte[] key;
            try
            {
                key = Convert.FromBase64String(File.ReadAllText(keyPath).Trim());
            }
            catch (FormatException)
            {
                throw new InvalidOperationException($"消息密钥文件 {keyPath} 内容不是合法的 Base64");
            }
            if (key.Length != 32)
                throw new InvalidOperationException($"消息密钥文件 {keyPath} 内容不是 32 字节密钥");
            _key = key;
            return;
        }

        _key = RandomNumberGenerator.GetBytes(32);
        File.WriteAllText(keyPath, Convert.ToBase64String(_key));
        Console.WriteLine($"[crypto] generated message key: {keyPath}");
    }

    public static bool IsEncrypted(string value) =>
        value.StartsWith(Prefix, StringComparison.Ordinal);

    public static string Encrypt(string plaintext)
    {
        if (_key.Length != 32)
            throw new InvalidOperationException("MessageCipher 尚未初始化");
        if (plaintext.Length == 0)
            return plaintext;

        byte[] plainBytes = Encoding.UTF8.GetBytes(plaintext);
        byte[] nonce = RandomNumberGenerator.GetBytes(NonceBytes);
        byte[] cipher = new byte[plainBytes.Length];
        byte[] tag = new byte[TagBytes];
        using (var aes = new AesGcm(_key, TagBytes))
        {
            aes.Encrypt(nonce, plainBytes, cipher, tag, Aad);
        }

        byte[] blob = new byte[NonceBytes + TagBytes + cipher.Length];
        Buffer.BlockCopy(nonce, 0, blob, 0, NonceBytes);
        Buffer.BlockCopy(tag, 0, blob, NonceBytes, TagBytes);
        Buffer.BlockCopy(cipher, 0, blob, NonceBytes + TagBytes, cipher.Length);
        return Prefix + Convert.ToBase64String(blob);
    }

    public static string Decrypt(string stored)
    {
        if (!IsEncrypted(stored))
            return stored;
        if (_key.Length != 32)
            throw new InvalidOperationException("MessageCipher 尚未初始化");

        byte[] blob;
        try
        {
            blob = Convert.FromBase64String(stored[Prefix.Length..]);
        }
        catch (FormatException)
        {
            return "[消息解密失败]";
        }
        if (blob.Length < NonceBytes + TagBytes)
            return "[消息解密失败]";

        byte[] nonce = blob.AsSpan(0, NonceBytes).ToArray();
        byte[] tag = blob.AsSpan(NonceBytes, TagBytes).ToArray();
        byte[] cipher = blob.AsSpan(NonceBytes + TagBytes).ToArray();
        byte[] plain = new byte[cipher.Length];
        try
        {
            using var aes = new AesGcm(_key, TagBytes);
            aes.Decrypt(nonce, cipher, tag, plain, Aad);
            return Encoding.UTF8.GetString(plain);
        }
        catch (CryptographicException)
        {
            return "[消息解密失败]";
        }
    }
}
