# Implement an rclone-compatible Encryption CLI (C# / .NET 10 — Easy)

Implement the `rclone-encrypt` CLI tool in `/app` using **C# and .NET 10**. Check `/app/README.md` for background information on the rclone crypt format and references.

## Requirements

1. **CLI executable**: Build and install the CLI as `rclone-encrypt` on `PATH` (for example, `/usr/local/bin/rclone-encrypt`).
2. **Subcommands**: Support `encrypt` and `decrypt` subcommands.
3. **rclone crypt compatibility**:
   - Implement the rclone crypt format (scrypt key derivation, NaCl SecretBox XSalsa20+Poly1305 for file contents, AES-256-EME for filenames).
   - Use rclone's default hardcoded salt when no salt is provided, and allow an optional custom salt via `--salt`.
4. **Flags & interactive input**:
   - `-i` / `--input-file` (required): path to the input file.
   - `-o` / `--output-file` (optional): path to the output file. When omitted, write the output file using the encrypted or decrypted filename.
   - `--password`: password for encryption/decryption. When `--password` is passed on the command line, print a security warning (e.g. recommending an environment variable or clearing terminal history). When omitted, prompt interactively for a password and optional salt.
   - `--encoding` (optional, default `base32`): filename encoding supporting `base32` (rclone's default base32hex) and `base64` (rclone's raw URL-safe base64).
5. **Tests**: Write .NET unit tests (`dotnet test`) covering:
   - Encrypting and decrypting files with and without a custom salt
   - Using `--password`
   - Using custom filename encoding (`base64` as well as `base32`)
   - Prompting for password/salt
6. **README**: Update `/app/README.md` with build/installation instructions and bash usage examples while keeping the existing introductory text.
7. **Verify against the sample files**:
   - Two rclone-encrypted files are provided in `/app`:
     - `kr9tu4e1da4u3nifdd99g9tf5o` (base32 filename)
     - `Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY` (base64 filename)
   - Both were encrypted with password `Testpassword1` and rclone's default salt.
   - Verify your installed `rclone-encrypt` CLI decrypts both files (their decrypted filenames are `TEST_FILE.txt` and `TEST_FILE BASE64.txt`, and their contents are a series of BIP39-style words). Keep the original encrypted files intact in `/app`.
