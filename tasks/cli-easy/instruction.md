# Implement an rclone-compatible Encryption CLI (Easy)

Implement an rclone-compatible encryption/decryption CLI in `/app` in **three languages**: **Go**, **C# (.NET 11)**, and **Python 3** (for example in `/app/go`, `/app/csharp`, and `/app/python`). Check `/app/README.md` for background information on the rclone crypt format and references.

Install all three executables globally on `PATH` as:
- `rclone-encrypt-go`
- `rclone-encrypt-csharp`
- `rclone-encrypt-python`

Each CLI should support:
- `encrypt` and `decrypt` subcommands
- `-i` / `--input-file` (required) and `-o` / `--output-file` (optional; defaults to the encrypted/decrypted filename)
- `--password` (print a security warning recommending an env var or clearing terminal history) and interactive prompts for password and optional salt when `--password` is omitted
- `--salt` (optional custom salt; uses rclone's default salt when omitted)
- `--encoding` (optional, default `base32`; supports `base32` and `base64` filename encoding)

Write unit tests for each implementation (`go test ./...`, `dotnet test`, and `pytest`) covering encryption/decryption with and without a salt, `--password`, `base64` encoding, and password/salt prompting. Update `/app/README.md` with build/install instructions and bash usage examples while keeping the introductory text.

Verify all three CLIs decrypt the sample files in `/app` (`kr9tu4e1da4u3nifdd99g9tf5o` with `base32` and `Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY` with `base64`, password `Testpassword1`) to `TEST_FILE.txt` / `TEST_FILE BASE64.txt` containing BIP39-style words. Keep the original encrypted files intact.
