# Implement an rclone-compatible Encryption CLI (Go — Hard)

Implement the `rclone-encrypt` CLI tool in `/app` using **Go**, adhering to rclone's default file and filename encryption format.

## Requirements

1. **CLI binary**: Build and install the CLI as `rclone-encrypt` on `PATH` (for example, `/usr/local/bin/rclone-encrypt`).
2. **Subcommands**: Support `encrypt` and `decrypt` subcommands.
3. **rclone crypt compatibility**:
   - Encrypt and decrypt files using the rclone crypt defaults (including when no salt is provided).
   - Support an optional custom salt via `--salt`.
4. **Flags & interactive input**:
   - `-i` / `--input-file` (required): path to the input file.
   - `-o` / `--output-file` (optional): path to the output file. When omitted, write the output file using the encrypted or decrypted filename.
   - `--password`: password for encryption/decryption. When `--password` is passed on the command line, print a security warning (e.g. recommending an environment variable or clearing terminal history). When omitted, prompt interactively for a password and optional salt.
   - `--encoding` (optional, default `base32`): filename encoding supporting `base32` and `base64`.
5. **Tests**: Write Go unit tests (`go test ./...`) covering encryption/decryption with and without a salt, `--password`, custom filename encoding (`base64`), and interactive password/salt prompts.
6. **README**: Update `/app/README.md` with installation instructions and bash usage examples.
7. **Verify against the sample files**:
   - Two encrypted sample files are provided in `/app`:
     - `kr9tu4e1da4u3nifdd99g9tf5o` (base32 filename)
     - `Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY` (base64 filename)
   - Both were encrypted with password `Testpassword1`.
   - Verify your installed `rclone-encrypt` CLI decrypts both files to real filenames with authentic contents. Keep the original encrypted files intact in `/app`.
