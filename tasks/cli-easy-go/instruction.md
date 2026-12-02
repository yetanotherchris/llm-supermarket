# Implement an rclone-compatible Encryption CLI (Go — Easy)

Implement the `rclone-encrypt` CLI tool in `/app` using **Go**. Check `/app/README.md` for background information on the rclone crypt format and references.

## Requirements

1. **CLI binary**: Build and install the CLI as `rclone-encrypt` on `PATH` (for example, `/usr/local/bin/rclone-encrypt`).
2. **Subcommands**: Support `encrypt` and `decrypt` subcommands.
3. **rclone crypt compatibility**:
   - Implement the rclone crypt format (scrypt key derivation, NaCl SecretBox XSalsa20+Poly1305 for file contents, AES-256-EME for filenames).
   - Use rclone's default hardcoded salt when no salt is provided, and allow an optional custom salt via `--salt`.
4. **Flags & interactive input**:
   - `-i` / `--input-file` (required): path to the input file.
   - `-o` / `--output-file` (optional): path to the output file. When omitted, write the output file using the encrypted or decrypted filename in the current working directory (or input directory).
   - `--password`: password for encryption/decryption. When `--password` is passed on the command line, print a security warning (e.g. recommending an environment variable or clearing terminal history). When `--password` is omitted, prompt interactively for a password and an optional salt (or read from an environment variable if provided).
   - `--encoding` (optional, default `base32`): filename encoding supporting `base32` (rclone's default base32hex) and `base64` (rclone's raw URL-safe base64).
5. **Tests**: Write Go unit tests (`go test ./...`) covering:
   - Encrypting and decrypting files with and without a custom salt
   - Using `--password`
   - Using custom filename encoding (`base64` as well as `base32`)
   - Prompting for password/salt (if feasible in tests)
6. **README**: Update `/app/README.md` with installation/build instructions and bash usage examples while keeping the existing introductory text.
7. **Verify against the sample files**:
   - Two rclone-encrypted files are provided in `/app`:
     - `kr9tu4e1da4u3nifdd99g9tf5o` (base32 filename)
     - `Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY` (base64 filename)
   - Both were encrypted with password `Testpassword1` and rclone's default salt.
   - Verify your installed `rclone-encrypt` CLI decrypts both files (their decrypted filenames are `TEST_FILE.txt` and `TEST_FILE BASE64.txt`, and their contents are a series of BIP39-style words). Keep the original encrypted files intact in `/app`.
