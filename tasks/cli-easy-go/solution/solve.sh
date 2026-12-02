#!/usr/bin/env bash
set -euo pipefail

cd /app

cat <<'EOF' > /app/go.mod
module rclone-encrypt

go 1.26
EOF

cat <<'EOF' > /app/crypt.go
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

cat <<'EOF' > /app/main.go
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
		fmt.Fprintln(stderr, "Usage: rclone-encrypt <encrypt|decrypt> -i <input-file> [-o <output-file>] [--password <pass>] [--salt <salt>] [--encoding base32|base64]")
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

cat <<'EOF' > /app/main_test.go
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

func TestRoundTripWithAndWithoutSaltAndBase64(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "sample.txt")
	if err := os.WriteFile(src, []byte("hello rclone crypt"), 0644); err != nil {
		t.Fatal(err)
	}

	for _, tc := range []struct {
		salt     string
		encoding string
	}{
		{"", "base32"},
		{"custom-salt", "base32"},
		{"", "base64"},
		{"custom-salt", "base64"},
	} {
		enc := filepath.Join(dir, "enc.bin")
		dec := filepath.Join(dir, "dec.txt")
		var out, errBuf bytes.Buffer
		args := []string{"encrypt", "-i", src, "-o", enc, "--password", "pw123", "--encoding", tc.encoding}
		if tc.salt != "" {
			args = append(args, "--salt", tc.salt)
		}
		if code := run(args, strings.NewReader(""), &out, &errBuf); code != 0 {
			t.Fatalf("encrypt failed: %s", errBuf.String())
		}
		if !strings.Contains(strings.ToLower(errBuf.String()), "warning") {
			t.Fatalf("expected warning for --password")
		}
		dargs := []string{"decrypt", "-i", enc, "-o", dec, "--password", "pw123", "--encoding", tc.encoding}
		if tc.salt != "" {
			dargs = append(dargs, "--salt", tc.salt)
		}
		if code := run(dargs, strings.NewReader(""), &out, &errBuf); code != 0 {
			t.Fatalf("decrypt failed: %s", errBuf.String())
		}
		got, err := os.ReadFile(dec)
		if err != nil || string(got) != "hello rclone crypt" {
			t.Fatalf("roundtrip mismatch: got %q err=%v", string(got), err)
		}
	}
}

func TestInteractivePrompt(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "prompt.txt")
	enc := filepath.Join(dir, "prompt.enc")
	if err := os.WriteFile(src, []byte("prompt test"), 0644); err != nil {
		t.Fatal(err)
	}
	var out, errBuf bytes.Buffer
	code := run([]string{"encrypt", "-i", src, "-o", enc}, strings.NewReader("mypass\n\n"), &out, &errBuf)
	if code != 0 {
		t.Fatalf("interactive encrypt failed: %s", errBuf.String())
	}
}
EOF

go mod tidy
go test ./...
go build -o /usr/local/bin/rclone-encrypt .

cat <<'EOF' >> /app/README.md

## Installation

```bash
go build -o /usr/local/bin/rclone-encrypt .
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
