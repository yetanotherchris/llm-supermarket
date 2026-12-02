#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# 1. Go implementation -> /app/go -> /usr/local/bin/rclone-encrypt-go
# ==============================================================================
mkdir -p /app/go
cd /app/go

cat <<'EOF' > /app/go/go.mod
module rclone-encrypt-go

go 1.26
EOF

cat <<'EOF' > /app/go/crypt.go
package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base32"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"strings"

	"golang.org/x/crypto/nacl/secretbox"
	"golang.org/x/crypto/scrypt"
)

const (
	fileMagic       = "RCLONE\x00\x00"
	fileMagicSize   = 8
	nonceSize       = 24
	blockHeaderSize = secretbox.Overhead
	blockDataSize   = 64 * 1024
)

var defaultSalt = []byte{
	0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08,
	0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1,
}

type Cipher struct {
	dataKey   [32]byte
	nameKey   [32]byte
	nameTweak [16]byte
	block     cipher.Block
}

func NewCipher(password, salt string) (*Cipher, error) {
	saltBytes := defaultSalt
	if salt != "" {
		saltBytes = []byte(salt)
	}
	key, err := scrypt.Key([]byte(password), saltBytes, 16384, 8, 1, 32+32+16)
	if err != nil {
		return nil, err
	}
	c := &Cipher{}
	copy(c.dataKey[:], key[0:32])
	copy(c.nameKey[:], key[32:64])
	copy(c.nameTweak[:], key[64:80])
	block, err := aes.NewCipher(c.nameKey[:])
	if err != nil {
		return nil, err
	}
	c.block = block
	return c, nil
}

func multByTwo(out, in []byte) {
	out[0] = 2 * in[0]
	if in[15] >= 128 {
		out[0] ^= 0x87
	}
	for j := 1; j < 16; j++ {
		out[j] = 2 * in[j]
		if in[j-1] >= 128 {
			out[j]++
		}
	}
}

func xorBlocks(out, a, b []byte) {
	for i := 0; i < 16; i++ {
		out[i] = a[i] ^ b[i]
	}
}

func emeTransform(bc cipher.Block, tweak, input []byte, encrypt bool) ([]byte, error) {
	if len(input) == 0 || len(input)%16 != 0 {
		return nil, errors.New("input length must be a non-zero multiple of 16")
	}
	m := len(input) / 16
	lTable := make([][]byte, m)
	li := make([]byte, 16)
	bc.Encrypt(li, li)
	for i := 0; i < m; i++ {
		next := make([]byte, 16)
		multByTwo(next, li)
		lTable[i] = next
		li = next
	}

	c := make([]byte, len(input))
	ppj := make([]byte, 16)
	for j := 0; j < m; j++ {
		xorBlocks(ppj, input[j*16:(j+1)*16], lTable[j])
		if encrypt {
			bc.Encrypt(c[j*16:(j+1)*16], ppj)
		} else {
			bc.Decrypt(c[j*16:(j+1)*16], ppj)
		}
	}

	mp := make([]byte, 16)
	xorBlocks(mp, c[0:16], tweak)
	for j := 1; j < m; j++ {
		xorBlocks(mp, mp, c[j*16:(j+1)*16])
	}

	mc := make([]byte, 16)
	if encrypt {
		bc.Encrypt(mc, mp)
	} else {
		bc.Decrypt(mc, mp)
	}

	mm := make([]byte, 16)
	xorBlocks(mm, mp, mc)
	for j := 1; j < m; j++ {
		nextM := make([]byte, 16)
		multByTwo(nextM, mm)
		mm = nextM
		xorBlocks(c[j*16:(j+1)*16], c[j*16:(j+1)*16], mm)
	}

	ccc1 := make([]byte, 16)
	xorBlocks(ccc1, mc, tweak)
	for j := 1; j < m; j++ {
		xorBlocks(ccc1, ccc1, c[j*16:(j+1)*16])
	}
	copy(c[0:16], ccc1)

	for j := 0; j < m; j++ {
		if encrypt {
			bc.Encrypt(c[j*16:(j+1)*16], c[j*16:(j+1)*16])
		} else {
			bc.Decrypt(c[j*16:(j+1)*16], c[j*16:(j+1)*16])
		}
		xorBlocks(c[j*16:(j+1)*16], c[j*16:(j+1)*16], lTable[j])
	}
	return c, nil
}

func (c *Cipher) EncryptFilename(name, encoding string) (string, error) {
	raw := []byte(name)
	padLen := 16 - (len(raw) % 16)
	padded := make([]byte, len(raw)+padLen)
	copy(padded, raw)
	for i := len(raw); i < len(padded); i++ {
		padded[i] = byte(padLen)
	}
	enc, err := emeTransform(c.block, c.nameTweak[:], padded, true)
	if err != nil {
		return "", err
	}
	switch strings.ToLower(encoding) {
	case "", "base32":
		return strings.ToLower(base32.HexEncoding.WithPadding(base32.NoPadding).EncodeToString(enc)), nil
	case "base64":
		return base64.RawURLEncoding.EncodeToString(enc), nil
	default:
		return "", fmt.Errorf("unsupported filename encoding: %s", encoding)
	}
}

func (c *Cipher) DecryptFilename(encName, encoding string) (string, error) {
	var raw []byte
	var err error
	switch strings.ToLower(encoding) {
	case "", "base32":
		raw, err = base32.HexEncoding.WithPadding(base32.NoPadding).DecodeString(strings.ToUpper(encName))
	case "base64":
		raw, err = base64.RawURLEncoding.DecodeString(encName)
	default:
		return "", fmt.Errorf("unsupported filename encoding: %s", encoding)
	}
	if err != nil {
		return "", err
	}
	padded, err := emeTransform(c.block, c.nameTweak[:], raw, false)
	if err != nil {
		return "", err
	}
	padLen := int(padded[len(padded)-1])
	if padLen == 0 || padLen > 16 || padLen > len(padded) {
		return "", errors.New("invalid PKCS7 padding in filename")
	}
	for i := len(padded) - padLen; i < len(padded); i++ {
		if int(padded[i]) != padLen {
			return "", errors.New("invalid PKCS7 padding byte")
		}
	}
	return string(padded[:len(padded)-padLen]), nil
}

func incrementNonce(nonce *[nonceSize]byte) {
	for i := 0; i < nonceSize; i++ {
		nonce[i]++
		if nonce[i] != 0 {
			break
		}
	}
}

func (c *Cipher) EncryptData(r io.Reader, w io.Writer) error {
	var nonce [nonceSize]byte
	if _, err := io.ReadFull(rand.Reader, nonce[:]); err != nil {
		return err
	}
	if _, err := w.Write([]byte(fileMagic)); err != nil {
		return err
	}
	if _, err := w.Write(nonce[:]); err != nil {
		return err
	}
	buf := make([]byte, blockDataSize)
	for {
		n, err := io.ReadFull(r, buf)
		if n > 0 {
			out := secretbox.Seal(nil, buf[:n], &nonce, &c.dataKey)
			if _, werr := w.Write(out); werr != nil {
				return werr
			}
			incrementNonce(&nonce)
		}
		if err == io.EOF || err == io.ErrUnexpectedEOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

func (c *Cipher) DecryptData(r io.Reader, w io.Writer) error {
	header := make([]byte, fileMagicSize+nonceSize)
	if _, err := io.ReadFull(r, header); err != nil {
		return fmt.Errorf("reading header: %w", err)
	}
	if string(header[:fileMagicSize]) != fileMagic {
		return errors.New("invalid rclone file magic header")
	}
	var nonce [nonceSize]byte
	copy(nonce[:], header[fileMagicSize:])

	buf := make([]byte, blockDataSize+blockHeaderSize)
	for {
		n, err := io.ReadFull(r, buf)
		if n > 0 {
			plain, ok := secretbox.Open(nil, buf[:n], &nonce, &c.dataKey)
			if !ok {
				return errors.New("decryption failed: authentication tag verification failed")
			}
			if _, werr := w.Write(plain); werr != nil {
				return werr
			}
			incrementNonce(&nonce)
		}
		if err == io.EOF || err == io.ErrUnexpectedEOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}
EOF

cat <<'EOF' > /app/go/main.go
package main

import (
	"bufio"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

func readPrompt(r io.Reader, w io.Writer, label string) (string, error) {
	fmt.Fprint(w, label)
	br := bufio.NewReader(r)
	line, err := br.ReadString('\n')
	if err != nil && err != io.EOF {
		return "", err
	}
	return strings.TrimRight(line, "\r\n"), nil
}

func run(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	if len(args) < 1 {
		fmt.Fprintln(stderr, "Usage: rclone-encrypt-go <encrypt|decrypt> -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]")
		return 1
	}
	subcmd := args[0]
	if subcmd != "encrypt" && subcmd != "decrypt" {
		fmt.Fprintf(stderr, "Unknown subcommand: %s\n", subcmd)
		return 1
	}

	fs := flag.NewFlagSet(subcmd, flag.ContinueOnError)
	fs.SetOutput(stderr)
	var inputFile, outputFile, password, salt, encoding string
	fs.StringVar(&inputFile, "i", "", "Input file path")
	fs.StringVar(&inputFile, "input-file", "", "Input file path")
	fs.StringVar(&outputFile, "o", "", "Output file path (optional)")
	fs.StringVar(&outputFile, "output-file", "", "Output file path (optional)")
	fs.StringVar(&password, "password", "", "Password (insecure on CLI; prefer RCLONE_ENCRYPT_PASSWORD or interactive prompt)")
	fs.StringVar(&salt, "salt", "", "Optional custom salt (defaults to rclone's built-in salt)")
	fs.StringVar(&encoding, "encoding", "base32", "Filename encoding: base32 or base64")

	if err := fs.Parse(args[1:]); err != nil {
		return 1
	}
	if inputFile == "" {
		fmt.Fprintln(stderr, "Error: -i / --input-file is required")
		return 1
	}

	if password != "" {
		fmt.Fprintln(stderr, "WARNING: Passing --password on the command line is a security risk (visible in shell history and process list). Prefer RCLONE_ENCRYPT_PASSWORD or interactive prompt, and clear your terminal history.")
	} else if envPass := os.Getenv("RCLONE_ENCRYPT_PASSWORD"); envPass != "" {
		password = envPass
	} else {
		p, err := readPrompt(stdin, stderr, "Password: ")
		if err != nil {
			fmt.Fprintf(stderr, "Error reading password: %v\n", err)
			return 1
		}
		password = p
		if salt == "" {
			s, err := readPrompt(stdin, stderr, "Salt (optional, press Enter for default): ")
			if err != nil {
				fmt.Fprintf(stderr, "Error reading salt: %v\n", err)
				return 1
			}
			salt = s
		}
	}

	c, err := NewCipher(password, salt)
	if err != nil {
		fmt.Fprintf(stderr, "Error initializing cipher: %v\n", err)
		return 1
	}

	if outputFile == "" {
		base := filepath.Base(inputFile)
		var outName string
		if subcmd == "encrypt" {
			outName, err = c.EncryptFilename(base, encoding)
		} else {
			outName, err = c.DecryptFilename(base, encoding)
		}
		if err != nil {
			fmt.Fprintf(stderr, "Error transforming filename: %v\n", err)
			return 1
		}
		outputFile = filepath.Join(filepath.Dir(inputFile), outName)
	}

	in, err := os.Open(inputFile)
	if err != nil {
		fmt.Fprintf(stderr, "Error opening input file: %v\n", err)
		return 1
	}
	defer in.Close()

	out, err := os.Create(outputFile)
	if err != nil {
		fmt.Fprintf(stderr, "Error creating output file: %v\n", err)
		return 1
	}
	defer out.Close()

	if subcmd == "encrypt" {
		err = c.EncryptData(in, out)
	} else {
		err = c.DecryptData(in, out)
	}
	if err != nil {
		fmt.Fprintf(stderr, "Error: %v\n", err)
		return 1
	}

	fmt.Fprintf(stdout, "Wrote %s\n", outputFile)
	return 0
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdin, os.Stdout, os.Stderr))
}
EOF

cat <<'EOF' > /app/go/main_test.go
package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestDecryptFixtures(t *testing.T) {
	c, err := NewCipher("Testpassword1", "")
	if err != nil {
		t.Fatal(err)
	}
	name32, err := c.DecryptFilename("kr9tu4e1da4u3nifdd99g9tf5o", "base32")
	if err != nil || name32 != "TEST_FILE.txt" {
		t.Fatalf("expected TEST_FILE.txt, got %q (err=%v)", name32, err)
	}
	name64, err := c.DecryptFilename("Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY", "base64")
	if err != nil || name64 != "TEST_FILE BASE64.txt" {
		t.Fatalf("expected TEST_FILE BASE64.txt, got %q (err=%v)", name64, err)
	}
}

func TestRoundTripAndPrompt(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "sample.txt")
	if err := os.WriteFile(src, []byte("hello rclone crypt"), 0644); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ salt, enc string }{{"", "base32"}, {"custom-salt", "base64"}} {
		enc := filepath.Join(dir, "enc.bin")
		dec := filepath.Join(dir, "dec.txt")
		var out, errBuf bytes.Buffer
		args := []string{"encrypt", "-i", src, "-o", enc, "--password", "pw123", "--encoding", tc.enc}
		if tc.salt != "" {
			args = append(args, "--salt", tc.salt)
		}
		if code := run(args, strings.NewReader(""), &out, &errBuf); code != 0 {
			t.Fatalf("encrypt failed: %s", errBuf.String())
		}
		dargs := []string{"decrypt", "-i", enc, "-o", dec, "--password", "pw123", "--encoding", tc.enc}
		if tc.salt != "" {
			dargs = append(dargs, "--salt", tc.salt)
		}
		if code := run(dargs, strings.NewReader(""), &out, &errBuf); code != 0 {
			t.Fatalf("decrypt failed: %s", errBuf.String())
		}
	}
	var out, errBuf bytes.Buffer
	if code := run([]string{"encrypt", "-i", src, "-o", filepath.Join(dir, "p.enc")}, strings.NewReader("mypass\n\n"), &out, &errBuf); code != 0 {
		t.Fatalf("prompt failed: %s", errBuf.String())
	}
}
EOF

go mod tidy
go test ./...
go build -o /usr/local/bin/rclone-encrypt-go .

# ==============================================================================
# 2. C# (.NET 11) implementation -> /app/csharp -> /usr/local/bin/rclone-encrypt-csharp
# ==============================================================================
mkdir -p /app/csharp
cd /app/csharp

dotnet new sln -n RcloneEncrypt
dotnet new console -n RcloneEncrypt -o RcloneEncrypt
dotnet new xunit -n RcloneEncrypt.Tests -o RcloneEncrypt.Tests
dotnet sln add RcloneEncrypt/RcloneEncrypt.csproj RcloneEncrypt.Tests/RcloneEncrypt.Tests.csproj
dotnet add RcloneEncrypt/RcloneEncrypt.csproj package BouncyCastle.Cryptography --version 2.5.1
dotnet add RcloneEncrypt.Tests/RcloneEncrypt.Tests.csproj reference RcloneEncrypt/RcloneEncrypt.csproj

cat <<'EOF' > /app/csharp/RcloneEncrypt/RcloneCipher.cs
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
        if (input[15] >= 128) output[0] ^= 0x87;
        for (int j = 1; j < 16; j++)
        {
            output[j] = (byte)(2 * input[j]);
            if (input[j - 1] >= 128) output[j]++;
        }
        return output;
    }

    private static byte[] XorBlocks(byte[] a, byte[] b)
    {
        var res = new byte[16];
        for (int i = 0; i < 16; i++) res[i] = (byte)(a[i] ^ b[i]);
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
        for (int j = 1; j < m; j++) mp = XorBlocks(mp, c[j]);

        byte[] mc = AesEcbBlock(mp, encrypt);
        byte[] mm = XorBlocks(mp, mc);
        for (int j = 1; j < m; j++)
        {
            mm = MultByTwo(mm);
            c[j] = XorBlocks(c[j], mm);
        }

        byte[] ccc1 = XorBlocks(mc, _nameTweak);
        for (int j = 1; j < m; j++) ccc1 = XorBlocks(ccc1, c[j]);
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
        if (bitsLeft > 0) sb.Append(Base32HexAlphabet[(buffer << (5 - bitsLeft)) & 0x1F]);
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
            if (val < 0) throw new FormatException($"Invalid base32hex character: {ch}");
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
            if (padded[i] != padLen) throw new CryptographicException("Invalid PKCS7 padding byte.");
        return Encoding.UTF8.GetString(padded, 0, padded.Length - padLen);
    }

    private static void IncrementNonce(byte[] nonce)
    {
        for (int i = 0; i < nonce.Length; i++)
        {
            nonce[i]++;
            if (nonce[i] != 0) break;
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
        if (box.Length < 16) throw new CryptographicException("Ciphertext block too short.");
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
            ms.Write(SecretBoxSeal(data[offset..(offset + len)], nonce));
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

cat <<'EOF' > /app/csharp/RcloneEncrypt/Program.cs
namespace RcloneEncrypt;

public static class Program
{
    public static int Main(string[] args) => Run(args, Console.In, Console.Out, Console.Error);

    public static int Run(string[] args, TextReader stdin, TextWriter stdout, TextWriter stderr)
    {
        if (args.Length < 1 || args[0] is "-h" or "--help")
        {
            stderr.WriteLine("Usage: rclone-encrypt-csharp <encrypt|decrypt> -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]");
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
                    stdout.WriteLine($"Usage: rclone-encrypt-csharp {subcmd} -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]");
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

cat <<'EOF' > /app/csharp/RcloneEncrypt.Tests/UnitTest1.cs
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
            Assert.Equal(0, Program.Run(encArgs.ToArray(), new StringReader(""), new StringWriter(), new StringWriter()));

            var decArgs = new List<string> { "decrypt", "-i", enc, "-o", dec, "--password", "pw123", "--encoding", encoding };
            if (!string.IsNullOrEmpty(salt)) { decArgs.Add("--salt"); decArgs.Add(salt); }
            Assert.Equal(0, Program.Run(decArgs.ToArray(), new StringReader(""), new StringWriter(), new StringWriter()));
            Assert.Equal("dotnet rclone roundtrip", File.ReadAllText(dec));
        }
        finally { Directory.Delete(dir, true); }
    }
}
EOF

dotnet test
dotnet publish RcloneEncrypt/RcloneEncrypt.csproj -c Release -o /usr/local/lib/rclone-encrypt-csharp
cat <<'EOF' > /usr/local/bin/rclone-encrypt-csharp
#!/usr/bin/env bash
exec dotnet /usr/local/lib/rclone-encrypt-csharp/RcloneEncrypt.dll "$@"
EOF
chmod +x /usr/local/bin/rclone-encrypt-csharp

# ==============================================================================
# 3. Python 3 implementation -> /app/python -> /usr/local/bin/rclone-encrypt-python
# ==============================================================================
mkdir -p /app/python/rclone_encrypt /app/python/tests
cd /app/python

cat <<'EOF' > /app/python/pyproject.toml
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "rclone-encrypt-python"
version = "0.1.0"
description = "rclone-compatible file and filename encryption CLI"
requires-python = ">=3.10"
dependencies = [
    "pynacl>=1.5.0",
    "cryptography>=42.0.0",
]

[project.scripts]
rclone-encrypt-python = "rclone_encrypt.cli:main"

[tool.setuptools.packages.find]
where = ["."]
include = ["rclone_encrypt*"]
EOF

cat <<'EOF' > /app/python/rclone_encrypt/__init__.py
EOF

cat <<'EOF' > /app/python/rclone_encrypt/crypt.py
import base64
import hashlib
import os
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from nacl.bindings import crypto_secretbox, crypto_secretbox_open

FILE_MAGIC = b"RCLONE\x00\x00"
NONCE_SIZE = 24
BLOCK_DATA_SIZE = 64 * 1024
BLOCK_OVERHEAD = 16
DEFAULT_SALT = bytes([
    0xA8, 0x0D, 0xF4, 0x3A, 0x8F, 0xBD, 0x03, 0x08,
    0xA7, 0xCA, 0xB8, 0x3E, 0x58, 0x1F, 0x86, 0xB1,
])


def _mult_by_two(block: bytes) -> bytes:
    out = bytearray(16)
    out[0] = (2 * block[0]) & 0xFF
    if block[15] >= 128:
        out[0] ^= 0x87
    for j in range(1, 16):
        out[j] = (2 * block[j]) & 0xFF
        if block[j - 1] >= 128:
            out[j] = (out[j] + 1) & 0xFF
    return bytes(out)


def _xor_blocks(a: bytes, b: bytes) -> bytes:
    return bytes(x ^ y for x, y in zip(a, b))


def _aes_ecb_block(key: bytes, data: bytes, encrypt: bool) -> bytes:
    cipher = Cipher(algorithms.AES(key), modes.ECB())
    ctx = cipher.encryptor() if encrypt else cipher.decryptor()
    return ctx.update(data) + ctx.finalize()


def _eme_transform(key: bytes, tweak: bytes, data: bytes, encrypt: bool) -> bytes:
    if not data or len(data) % 16 != 0:
        raise ValueError("EME input must be a non-zero multiple of 16 bytes")
    m = len(data) // 16
    l_table = []
    li = _aes_ecb_block(key, bytes(16), True)
    for _ in range(m):
        li = _mult_by_two(li)
        l_table.append(li)

    c = [b""] * m
    for j in range(m):
        ppj = _xor_blocks(data[j * 16 : (j + 1) * 16], l_table[j])
        c[j] = _aes_ecb_block(key, ppj, encrypt)

    mp = _xor_blocks(c[0], tweak)
    for j in range(1, m):
        mp = _xor_blocks(mp, c[j])

    mc = _aes_ecb_block(key, mp, encrypt)
    mm = _xor_blocks(mp, mc)
    for j in range(1, m):
        mm = _mult_by_two(mm)
        c[j] = _xor_blocks(c[j], mm)

    ccc1 = _xor_blocks(mc, tweak)
    for j in range(1, m):
        ccc1 = _xor_blocks(ccc1, c[j])
    c[0] = ccc1

    out = bytearray()
    for j in range(m):
        ccj = _aes_ecb_block(key, c[j], encrypt)
        out.extend(_xor_blocks(ccj, l_table[j]))
    return bytes(out)


def _increment_nonce(nonce: bytearray) -> None:
    for i in range(len(nonce)):
        nonce[i] = (nonce[i] + 1) & 0xFF
        if nonce[i] != 0:
            break


class RcloneCipher:
    def __init__(self, password: str, salt: str = ""):
        salt_bytes = salt.encode("utf-8") if salt else DEFAULT_SALT
        key = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt_bytes,
            n=16384,
            r=8,
            p=1,
            dklen=80,
        )
        self.data_key = key[0:32]
        self.name_key = key[32:64]
        self.name_tweak = key[64:80]

    def encrypt_filename(self, name: str, encoding: str = "base32") -> str:
        raw = name.encode("utf-8")
        pad_len = 16 - (len(raw) % 16)
        padded = raw + bytes([pad_len] * pad_len)
        enc = _eme_transform(self.name_key, self.name_tweak, padded, True)
        enc_mode = encoding.lower()
        if enc_mode in ("", "base32"):
            return base64.b32hexencode(enc).decode("ascii").rstrip("=").lower()
        if enc_mode == "base64":
            return base64.urlsafe_b64encode(enc).decode("ascii").rstrip("=")
        raise ValueError(f"Unsupported encoding: {encoding}")

    def decrypt_filename(self, enc_name: str, encoding: str = "base32") -> str:
        enc_mode = encoding.lower()
        if enc_mode in ("", "base32"):
            pad = "=" * ((8 - len(enc_name) % 8) % 8)
            raw = base64.b32hexdecode((enc_name + pad).upper())
        elif enc_mode == "base64":
            pad = "=" * ((4 - len(enc_name) % 4) % 4)
            raw = base64.urlsafe_b64decode(enc_name + pad)
        else:
            raise ValueError(f"Unsupported encoding: {encoding}")
        padded = _eme_transform(self.name_key, self.name_tweak, raw, False)
        pad_len = padded[-1]
        if pad_len == 0 or pad_len > 16 or padded[-pad_len:] != bytes([pad_len] * pad_len):
            raise ValueError("Invalid PKCS7 padding in decrypted filename")
        return padded[:-pad_len].decode("utf-8")

    def encrypt_bytes(self, data: bytes) -> bytes:
        nonce = bytearray(os.urandom(NONCE_SIZE))
        out = bytearray(FILE_MAGIC)
        out.extend(nonce)
        for offset in range(0, len(data), BLOCK_DATA_SIZE):
            chunk = data[offset : offset + BLOCK_DATA_SIZE]
            out.extend(crypto_secretbox(chunk, bytes(nonce), self.data_key))
            _increment_nonce(nonce)
        return bytes(out)

    def decrypt_bytes(self, data: bytes) -> bytes:
        if len(data) < len(FILE_MAGIC) + NONCE_SIZE or data[: len(FILE_MAGIC)] != FILE_MAGIC:
            raise ValueError("Invalid rclone file magic header")
        nonce = bytearray(data[len(FILE_MAGIC) : len(FILE_MAGIC) + NONCE_SIZE])
        pos = len(FILE_MAGIC) + NONCE_SIZE
        out = bytearray()
        block_size = BLOCK_DATA_SIZE + BLOCK_OVERHEAD
        while pos < len(data):
            chunk = data[pos : pos + block_size]
            out.extend(crypto_secretbox_open(chunk, bytes(nonce), self.data_key))
            _increment_nonce(nonce)
            pos += block_size
        return bytes(out)
EOF

cat <<'EOF' > /app/python/rclone_encrypt/cli.py
import argparse
import getpass
import os
import sys
from pathlib import Path
from rclone_encrypt.crypt import RcloneCipher


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="rclone-encrypt-python", description="rclone-compatible encryption CLI")
    sub = parser.add_subparsers(dest="command", required=True)
    for cmd in ("encrypt", "decrypt"):
        p = sub.add_parser(cmd, help=f"{cmd.capitalize()} a file")
        p.add_argument("-i", "--input-file", required=True, help="Input file path")
        p.add_argument("-o", "--output-file", default=None, help="Output file path (optional)")
        p.add_argument("--password", default=None, help="Password (insecure on CLI; prefer env var or prompt)")
        p.add_argument("--salt", default="", help="Optional custom salt")
        p.add_argument("--encoding", "--filename-encoding", dest="encoding", default="base32", choices=["base32", "base64"], help="Filename encoding")
    return parser


def main(argv=None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    password = args.password
    salt = args.salt
    if password is not None:
        print(
            "WARNING: Passing --password on the command line is a security risk "
            "(visible in terminal history and process list). Prefer RCLONE_ENCRYPT_PASSWORD "
            "or interactive prompt, and clear your terminal history.",
            file=sys.stderr,
        )
    elif os.environ.get("RCLONE_ENCRYPT_PASSWORD"):
        password = os.environ["RCLONE_ENCRYPT_PASSWORD"]
    else:
        if sys.stdin.isatty():
            password = getpass.getpass("Password: ")
            if not salt:
                salt = getpass.getpass("Salt (optional, press Enter for default): ")
        else:
            password = sys.stdin.readline().rstrip("\r\n")
            if not salt:
                salt = sys.stdin.readline().rstrip("\r\n")

    cipher = RcloneCipher(password, salt)
    in_path = Path(args.input_file)
    if args.output_file:
        out_path = Path(args.output_file)
    else:
        out_name = cipher.encrypt_filename(in_path.name, args.encoding) if args.command == "encrypt" else cipher.decrypt_filename(in_path.name, args.encoding)
        out_path = in_path.parent / out_name

    data = in_path.read_bytes()
    result = cipher.encrypt_bytes(data) if args.command == "encrypt" else cipher.decrypt_bytes(data)
    out_path.write_bytes(result)
    print(f"Wrote {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
EOF

cat <<'EOF' > /app/python/tests/test_cli.py
import io
import sys
from pathlib import Path
from rclone_encrypt.cli import main
from rclone_encrypt.crypt import RcloneCipher


def test_decrypt_fixture_filenames():
    c = RcloneCipher("Testpassword1")
    assert c.decrypt_filename("kr9tu4e1da4u3nifdd99g9tf5o", "base32") == "TEST_FILE.txt"
    assert c.decrypt_filename("Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY", "base64") == "TEST_FILE BASE64.txt"


def test_roundtrip_and_prompt(tmp_path: Path, monkeypatch):
    src = tmp_path / "sample.txt"
    enc = tmp_path / "sample.enc"
    dec = tmp_path / "sample.dec"
    src.write_text("python rclone test", encoding="utf-8")
    assert main(["encrypt", "-i", str(src), "-o", str(enc), "--password", "pw", "--salt", "s", "--encoding", "base64"]) == 0
    assert main(["decrypt", "-i", str(enc), "-o", str(dec), "--password", "pw", "--salt", "s", "--encoding", "base64"]) == 0
    assert dec.read_text(encoding="utf-8") == "python rclone test"
    monkeypatch.setattr(sys, "stdin", io.StringIO("mypass\n\n"))
    assert main(["encrypt", "-i", str(src), "-o", str(tmp_path / "p.enc")]) == 0
EOF

pip3 install --break-system-packages --no-cache-dir .
pytest

cat <<'EOF' >> /app/README.md

## Usage

```bash
# Go
rclone-encrypt-go decrypt -i kr9tu4e1da4u3nifdd99g9tf5o --password 'Testpassword1'

# C# (.NET 11)
rclone-encrypt-csharp decrypt -i kr9tu4e1da4u3nifdd99g9tf5o --password 'Testpassword1'

# Python 3
rclone-encrypt-python decrypt -i Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY --encoding base64 --password 'Testpassword1'
```
EOF
