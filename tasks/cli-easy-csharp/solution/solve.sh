#!/usr/bin/env bash
set -euo pipefail

cd /app

dotnet new sln -n RcloneEncrypt
dotnet new console -n RcloneEncrypt -o RcloneEncrypt
dotnet new xunit -n RcloneEncrypt.Tests -o RcloneEncrypt.Tests
dotnet sln add RcloneEncrypt/RcloneEncrypt.csproj RcloneEncrypt.Tests/RcloneEncrypt.Tests.csproj
dotnet add RcloneEncrypt/RcloneEncrypt.csproj package BouncyCastle.Cryptography --version 2.5.1
dotnet add RcloneEncrypt.Tests/RcloneEncrypt.Tests.csproj reference RcloneEncrypt/RcloneEncrypt.csproj

cat <<'EOF' > /app/RcloneEncrypt/RcloneCipher.cs
using System.Security.Cryptography;
using System.Text;
using Org.BouncyCastle.Crypto.Engines;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Macs;
using Org.BouncyCastle.Crypto.Parameters;

namespace RcloneEncrypt;

public sealed class RcloneCipher
{
    public static readonly byte[] FileMagic = Encoding.ASCII.GetBytes("RCLONE\0\0");
    public const int NonceSize = 24;
    public const int BlockDataSize = 64 * 1024;
    public const int BlockOverhead = 16;

    private static readonly byte[] DefaultSalt =
    [
        0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08,
        0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1,
    ];

    private const string Base32HexAlphabet = "0123456789abcdefghijklmnopqrstuv";

    private readonly byte[] _dataKey;
    private readonly byte[] _nameKey;
    private readonly byte[] _nameTweak;

    public RcloneCipher(string password, string? salt = null)
    {
        byte[] saltBytes = string.IsNullOrEmpty(salt) ? DefaultSalt : Encoding.UTF8.GetBytes(salt);
        byte[] key = SCrypt.Generate(Encoding.UTF8.GetBytes(password), saltBytes, 16384, 8, 1, 80);
        _dataKey = key[0..32];
        _nameKey = key[32..64];
        _nameTweak = key[64..80];
    }

    private static byte[] MultByTwo(byte[] input)
    {
        var output = new byte[16];
        output[0] = (byte)(2 * input[0]);
        if (input[15] >= 128)
            output[0] ^= 0x87;
        for (int j = 1; j < 16; j++)
        {
            output[j] = (byte)(2 * input[j]);
            if (input[j - 1] >= 128)
                output[j]++;
        }
        return output;
    }

    private static byte[] XorBlocks(byte[] a, byte[] b)
    {
        var res = new byte[16];
        for (int i = 0; i < 16; i++)
            res[i] = (byte)(a[i] ^ b[i]);
        return res;
    }

    private byte[] AesEcbBlock(byte[] block, bool encrypt)
    {
        using var aes = Aes.Create();
        aes.Key = _nameKey;
        aes.Mode = CipherMode.ECB;
        aes.Padding = PaddingMode.None;
        using var transform = encrypt ? aes.CreateEncryptor() : aes.CreateDecryptor();
        return transform.TransformFinalBlock(block, 0, 16);
    }

    private byte[] EmeTransform(byte[] data, bool encrypt)
    {
        if (data.Length == 0 || data.Length % 16 != 0)
            throw new ArgumentException("EME input must be a non-zero multiple of 16 bytes.");

        int m = data.Length / 16;
        var lTable = new byte[m][];
        byte[] li = AesEcbBlock(new byte[16], true);
        for (int i = 0; i < m; i++)
        {
            li = MultByTwo(li);
            lTable[i] = li;
        }

        var c = new byte[m][];
        for (int j = 0; j < m; j++)
        {
            byte[] ppj = XorBlocks(data[(j * 16)..((j + 1) * 16)], lTable[j]);
            c[j] = AesEcbBlock(ppj, encrypt);
        }

        byte[] mp = XorBlocks(c[0], _nameTweak);
        for (int j = 1; j < m; j++)
            mp = XorBlocks(mp, c[j]);

        byte[] mc = AesEcbBlock(mp, encrypt);
        byte[] mm = XorBlocks(mp, mc);
        for (int j = 1; j < m; j++)
        {
            mm = MultByTwo(mm);
            c[j] = XorBlocks(c[j], mm);
        }

        byte[] ccc1 = XorBlocks(mc, _nameTweak);
        for (int j = 1; j < m; j++)
            ccc1 = XorBlocks(ccc1, c[j]);
        c[0] = ccc1;

        var result = new byte[data.Length];
        for (int j = 0; j < m; j++)
        {
            byte[] ccj = AesEcbBlock(c[j], encrypt);
            byte[] outBlock = XorBlocks(ccj, lTable[j]);
            Buffer.BlockCopy(outBlock, 0, result, j * 16, 16);
        }
        return result;
    }

    private static string EncodeBase32Hex(byte[] data)
    {
        var sb = new StringBuilder();
        int buffer = 0, bitsLeft = 0;
        foreach (byte b in data)
        {
            buffer = (buffer << 8) | b;
            bitsLeft += 8;
            while (bitsLeft >= 5)
            {
                bitsLeft -= 5;
                sb.Append(Base32HexAlphabet[(buffer >> bitsLeft) & 0x1F]);
            }
        }
        if (bitsLeft > 0)
            sb.Append(Base32HexAlphabet[(buffer << (5 - bitsLeft)) & 0x1F]);
        return sb.ToString();
    }

    private static byte[] DecodeBase32Hex(string input)
    {
        string lower = input.TrimEnd('=').ToLowerInvariant();
        var output = new List<byte>();
        int buffer = 0, bitsLeft = 0;
        foreach (char ch in lower)
        {
            int val = Base32HexAlphabet.IndexOf(ch);
            if (val < 0)
                throw new FormatException($"Invalid base32hex character: {ch}");
            buffer = (buffer << 5) | val;
            bitsLeft += 5;
            if (bitsLeft >= 8)
            {
                bitsLeft -= 8;
                output.Add((byte)((buffer >> bitsLeft) & 0xFF));
            }
        }
        return output.ToArray();
    }

    private static string EncodeBase64Url(byte[] data) =>
        Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    private static byte[] DecodeBase64Url(string input)
    {
        string s = input.Replace('-', '+').Replace('_', '/');
        switch (s.Length % 4)
        {
            case 2: s += "=="; break;
            case 3: s += "="; break;
        }
        return Convert.FromBase64String(s);
    }

    public string EncryptFilename(string name, string encoding = "base32")
    {
        byte[] raw = Encoding.UTF8.GetBytes(name);
        int padLen = 16 - (raw.Length % 16);
        var padded = new byte[raw.Length + padLen];
        Buffer.BlockCopy(raw, 0, padded, 0, raw.Length);
        Array.Fill(padded, (byte)padLen, raw.Length, padLen);

        byte[] enc = EmeTransform(padded, true);
        return encoding.ToLowerInvariant() switch
        {
            "" or "base32" => EncodeBase32Hex(enc),
            "base64" => EncodeBase64Url(enc),
            _ => throw new ArgumentException($"Unsupported encoding: {encoding}"),
        };
    }

    public string DecryptFilename(string encName, string encoding = "base32")
    {
        byte[] raw = encoding.ToLowerInvariant() switch
        {
            "" or "base32" => DecodeBase32Hex(encName),
            "base64" => DecodeBase64Url(encName),
            _ => throw new ArgumentException($"Unsupported encoding: {encoding}"),
        };

        byte[] padded = EmeTransform(raw, false);
        int padLen = padded[^1];
        if (padLen == 0 || padLen > 16 || padLen > padded.Length)
            throw new CryptographicException("Invalid PKCS7 padding in filename.");
        for (int i = padded.Length - padLen; i < padded.Length; i++)
        {
            if (padded[i] != padLen)
                throw new CryptographicException("Invalid PKCS7 padding byte.");
        }
        return Encoding.UTF8.GetString(padded, 0, padded.Length - padLen);
    }

    private static void IncrementNonce(byte[] nonce)
    {
        for (int i = 0; i < nonce.Length; i++)
        {
            nonce[i]++;
            if (nonce[i] != 0)
                break;
        }
    }

    private byte[] SecretBoxSeal(byte[] plaintext, byte[] nonce)
    {
        var engine = new XSalsa20Engine();
        engine.Init(true, new ParametersWithIV(new KeyParameter(_dataKey), nonce));

        var otk = new byte[32];
        engine.ProcessBytes(new byte[32], 0, 32, otk, 0);

        var ciphertext = new byte[plaintext.Length];
        engine.ProcessBytes(plaintext, 0, plaintext.Length, ciphertext, 0);

        var poly = new Poly1305();
        poly.Init(new KeyParameter(otk));
        poly.BlockUpdate(ciphertext, 0, ciphertext.Length);
        var tag = new byte[16];
        poly.DoFinal(tag, 0);

        var result = new byte[16 + ciphertext.Length];
        Buffer.BlockCopy(tag, 0, result, 0, 16);
        Buffer.BlockCopy(ciphertext, 0, result, 16, ciphertext.Length);
        return result;
    }

    private byte[] SecretBoxOpen(byte[] box, byte[] nonce)
    {
        if (box.Length < 16)
            throw new CryptographicException("Ciphertext block too short.");

        var engine = new XSalsa20Engine();
        engine.Init(false, new ParametersWithIV(new KeyParameter(_dataKey), nonce));

        var otk = new byte[32];
        engine.ProcessBytes(new byte[32], 0, 32, otk, 0);

        var tag = box[0..16];
        var ciphertext = box[16..];

        var poly = new Poly1305();
        poly.Init(new KeyParameter(otk));
        poly.BlockUpdate(ciphertext, 0, ciphertext.Length);
        var expectedTag = new byte[16];
        poly.DoFinal(expectedTag, 0);

        if (!CryptographicOperations.FixedTimeEquals(tag, expectedTag))
            throw new CryptographicException("Authentication tag verification failed.");

        var plaintext = new byte[ciphertext.Length];
        engine.ProcessBytes(ciphertext, 0, ciphertext.Length, plaintext, 0);
        return plaintext;
    }

    public byte[] EncryptBytes(byte[] data)
    {
        var nonce = RandomNumberGenerator.GetBytes(NonceSize);
        using var ms = new MemoryStream();
        ms.Write(FileMagic);
        ms.Write(nonce);
        for (int offset = 0; offset < data.Length; offset += BlockDataSize)
        {
            int len = Math.Min(BlockDataSize, data.Length - offset);
            byte[] chunk = data[offset..(offset + len)];
            ms.Write(SecretBoxSeal(chunk, nonce));
            IncrementNonce(nonce);
        }
        return ms.ToArray();
    }

    public byte[] DecryptBytes(byte[] data)
    {
        if (data.Length < FileMagic.Length + NonceSize || !data.AsSpan(0, FileMagic.Length).SequenceEqual(FileMagic))
            throw new CryptographicException("Invalid rclone file magic header.");

        var nonce = data[FileMagic.Length..(FileMagic.Length + NonceSize)];
        int pos = FileMagic.Length + NonceSize;
        int blockSize = BlockDataSize + BlockOverhead;
        using var ms = new MemoryStream();
        while (pos < data.Length)
        {
            int len = Math.Min(blockSize, data.Length - pos);
            ms.Write(SecretBoxOpen(data[pos..(pos + len)], nonce));
            IncrementNonce(nonce);
            pos += len;
        }
        return ms.ToArray();
    }
}
EOF

cat <<'EOF' > /app/RcloneEncrypt/Program.cs
namespace RcloneEncrypt;

public static class Program
{
    public static int Main(string[] args) => Run(args, Console.In, Console.Out, Console.Error);

    public static int Run(string[] args, TextReader stdin, TextWriter stdout, TextWriter stderr)
    {
        if (args.Length < 1 || args[0] is "-h" or "--help")
        {
            stderr.WriteLine("Usage: rclone-encrypt <encrypt|decrypt> -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]");
            return args.Length >= 1 ? 0 : 1;
        }

        string subcmd = args[0].ToLowerInvariant();
        if (subcmd is not ("encrypt" or "decrypt"))
        {
            stderr.WriteLine($"Unknown subcommand: {subcmd}");
            return 1;
        }

        string? inputFile = null, outputFile = null, password = null, salt = null;
        string encoding = "base32";

        for (int i = 1; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "-h" or "--help":
                    stdout.WriteLine($"Usage: rclone-encrypt {subcmd} -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]");
                    return 0;
                case "-i" or "--input-file" when i + 1 < args.Length:
                    inputFile = args[++i];
                    break;
                case "-o" or "--output-file" when i + 1 < args.Length:
                    outputFile = args[++i];
                    break;
                case "--password" when i + 1 < args.Length:
                    password = args[++i];
                    break;
                case "--salt" when i + 1 < args.Length:
                    salt = args[++i];
                    break;
                case "--encoding" or "--filename-encoding" when i + 1 < args.Length:
                    encoding = args[++i];
                    break;
                default:
                    stderr.WriteLine($"Unknown or incomplete option: {args[i]}");
                    return 1;
            }
        }

        if (string.IsNullOrEmpty(inputFile))
        {
            stderr.WriteLine("Error: -i / --input-file is required.");
            return 1;
        }

        if (password is not null)
        {
            stderr.WriteLine("WARNING: Passing --password on the command line is a security risk (visible in terminal history and process list). Prefer RCLONE_ENCRYPT_PASSWORD or interactive prompt, and clear your terminal history.");
        }
        else if (Environment.GetEnvironmentVariable("RCLONE_ENCRYPT_PASSWORD") is { Length: > 0 } envPass)
        {
            password = envPass;
        }
        else
        {
            stderr.Write("Password: ");
            password = stdin.ReadLine() ?? "";
            if (salt is null)
            {
                stderr.Write("Salt (optional, press Enter for default): ");
                salt = stdin.ReadLine() ?? "";
            }
        }

        var cipher = new RcloneCipher(password, salt);

        if (string.IsNullOrEmpty(outputFile))
        {
            string baseName = Path.GetFileName(inputFile);
            string outName = subcmd == "encrypt"
                ? cipher.EncryptFilename(baseName, encoding)
                : cipher.DecryptFilename(baseName, encoding);
            string dir = Path.GetDirectoryName(inputFile) ?? ".";
            outputFile = Path.Combine(string.IsNullOrEmpty(dir) ? "." : dir, outName);
        }

        byte[] data = File.ReadAllBytes(inputFile);
        byte[] result = subcmd == "encrypt" ? cipher.EncryptBytes(data) : cipher.DecryptBytes(data);
        File.WriteAllBytes(outputFile, result);
        stdout.WriteLine($"Wrote {outputFile}");
        return 0;
    }
}
EOF

cat <<'EOF' > /app/RcloneEncrypt.Tests/UnitTest1.cs
using RcloneEncrypt;

namespace RcloneEncrypt.Tests;

public class RcloneCipherTests
{
    [Fact]
    public void DecryptsFixtureFilenames()
    {
        var cipher = new RcloneCipher("Testpassword1");
        Assert.Equal("TEST_FILE.txt", cipher.DecryptFilename("kr9tu4e1da4u3nifdd99g9tf5o", "base32"));
        Assert.Equal("TEST_FILE BASE64.txt", cipher.DecryptFilename("Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY", "base64"));
    }

    [Theory]
    [InlineData("", "base32")]
    [InlineData("custom-salt", "base32")]
    [InlineData("", "base64")]
    [InlineData("custom-salt", "base64")]
    public void RoundTripsWithSaltAndEncoding(string salt, string encoding)
    {
        string dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            string src = Path.Combine(dir, "sample.txt");
            string enc = Path.Combine(dir, "sample.enc");
            string dec = Path.Combine(dir, "sample.dec");
            File.WriteAllText(src, "dotnet rclone roundtrip");

            var encArgs = new List<string> { "encrypt", "-i", src, "-o", enc, "--password", "pw123", "--encoding", encoding };
            if (!string.IsNullOrEmpty(salt)) { encArgs.Add("--salt"); encArgs.Add(salt); }

            var stdout = new StringWriter();
            var stderr = new StringWriter();
            Assert.Equal(0, Program.Run(encArgs.ToArray(), new StringReader(""), stdout, stderr));
            Assert.Contains("warning", stderr.ToString().ToLowerInvariant());

            var decArgs = new List<string> { "decrypt", "-i", enc, "-o", dec, "--password", "pw123", "--encoding", encoding };
            if (!string.IsNullOrEmpty(salt)) { decArgs.Add("--salt"); decArgs.Add(salt); }
            Assert.Equal(0, Program.Run(decArgs.ToArray(), new StringReader(""), new StringWriter(), new StringWriter()));
            Assert.Equal("dotnet rclone roundtrip", File.ReadAllText(dec));
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void PromptsForPasswordAndSalt()
    {
        string dir = Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            string src = Path.Combine(dir, "p.txt");
            string enc = Path.Combine(dir, "p.enc");
            File.WriteAllText(src, "prompt test");
            int code = Program.Run(["encrypt", "-i", src, "-o", enc], new StringReader("mypass\n\n"), new StringWriter(), new StringWriter());
            Assert.Equal(0, code);
        }
        finally
        {
            Directory.Delete(dir, true);
        }
    }
}
EOF

dotnet test
dotnet publish RcloneEncrypt/RcloneEncrypt.csproj -c Release -o /usr/local/lib/rclone-encrypt
cat <<'EOF' > /usr/local/bin/rclone-encrypt
#!/usr/bin/env bash
exec dotnet /usr/local/lib/rclone-encrypt/RcloneEncrypt.dll "$@"
EOF
chmod +x /usr/local/bin/rclone-encrypt

cat <<'EOF' >> /app/README.md

## Installation

```bash
dotnet publish RcloneEncrypt/RcloneEncrypt.csproj -c Release -o /usr/local/lib/rclone-encrypt
```

## Usage

```bash
# Decrypt a base32-encoded rclone file
rclone-encrypt decrypt -i kr9tu4e1da4u3nifdd99g9tf5o --password 'Testpassword1'

# Decrypt a base64-encoded rclone file
rclone-encrypt decrypt -i Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY --encoding base64 --password 'Testpassword1'

# Encrypt a file with a custom salt
rclone-encrypt encrypt -i myfile.txt -o myfile.enc --password 'MySecret' --salt 'MySalt'
```
EOF
