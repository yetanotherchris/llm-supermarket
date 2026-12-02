#!/usr/bin/env bash
set -euo pipefail

cd /app

mkdir -p rclone_encrypt tests

cat <<'EOF' > /app/pyproject.toml
[build-system]
requires = ["setuptools>=68"]
build-backend = "setuptools.build_meta"

[project]
name = "rclone-encrypt"
version = "0.1.0"
description = "rclone-compatible file and filename encryption CLI"
requires-python = ">=3.10"
dependencies = [
    "pynacl>=1.5.0",
    "cryptography>=42.0.0",
]

[project.scripts]
rclone-encrypt = "rclone_encrypt.cli:main"

[tool.setuptools.packages.find]
where = ["."]
include = ["rclone_encrypt*"]
EOF

cat <<'EOF' > /app/rclone_encrypt/__init__.py
EOF

cat <<'EOF' > /app/rclone_encrypt/crypt.py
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

cat <<'EOF' > /app/rclone_encrypt/cli.py
import argparse
import getpass
import os
import sys
from pathlib import Path
from rclone_encrypt.crypt import RcloneCipher


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="rclone-encrypt", description="rclone-compatible encryption CLI")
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
        if args.command == "encrypt":
            out_name = cipher.encrypt_filename(in_path.name, args.encoding)
        else:
            out_name = cipher.decrypt_filename(in_path.name, args.encoding)
        out_path = in_path.parent / out_name

    data = in_path.read_bytes()
    result = cipher.encrypt_bytes(data) if args.command == "encrypt" else cipher.decrypt_bytes(data)
    out_path.write_bytes(result)
    print(f"Wrote {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
EOF

cat <<'EOF' > /app/tests/test_cli.py
import io
import sys
from pathlib import Path
from rclone_encrypt.cli import main
from rclone_encrypt.crypt import RcloneCipher


def test_decrypt_fixture_filenames():
    c = RcloneCipher("Testpassword1")
    assert c.decrypt_filename("kr9tu4e1da4u3nifdd99g9tf5o", "base32") == "TEST_FILE.txt"
    assert c.decrypt_filename("Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY", "base64") == "TEST_FILE BASE64.txt"


def test_roundtrip_salt_and_encoding(tmp_path: Path, capsys):
    src = tmp_path / "sample.txt"
    src.write_text("python rclone test", encoding="utf-8")
    for salt in ("", "custom-salt"):
        for enc in ("base32", "base64"):
            enc_file = tmp_path / f"out_{salt}_{enc}.bin"
            dec_file = tmp_path / f"dec_{salt}_{enc}.txt"
            args = ["encrypt", "-i", str(src), "-o", str(enc_file), "--password", "pw123", "--encoding", enc]
            if salt:
                args += ["--salt", salt]
            assert main(args) == 0
            captured = capsys.readouterr()
            assert "warning" in captured.err.lower()

            dargs = ["decrypt", "-i", str(enc_file), "-o", str(dec_file), "--password", "pw123", "--encoding", enc]
            if salt:
                dargs += ["--salt", salt]
            assert main(dargs) == 0
            assert dec_file.read_text(encoding="utf-8") == "python rclone test"


def test_interactive_prompt(tmp_path: Path, monkeypatch):
    src = tmp_path / "prompt.txt"
    enc = tmp_path / "prompt.enc"
    src.write_text("prompt payload", encoding="utf-8")
    monkeypatch.setattr(sys, "stdin", io.StringIO("mypass\n\n"))
    assert main(["encrypt", "-i", str(src), "-o", str(enc)]) == 0
EOF

pip install --no-cache-dir .
pytest

cat <<'EOF' >> /app/README.md

## Installation

```bash
pip install .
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
