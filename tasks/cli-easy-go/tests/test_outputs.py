import shutil
import subprocess
from pathlib import Path

APP_DIR = Path("/app")
EXPECTED_CONTENT = (
    "## This is a test file\n\n"
    "umbrella top kit charge tobacco know distance clinic detail prosper "
    "then gain museum ozone absurd neither rate correct certain scrub increase"
)
BASE32_FILE = APP_DIR / "kr9tu4e1da4u3nifdd99g9tf5o"
BASE64_FILE = APP_DIR / "Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY"


def _normalize(text: str) -> str:
    return text.replace("\r\n", "\n").strip()


def _run_cli(args: list[str], cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["rclone-encrypt", *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=60,
    )


def _find_encoding_flag(tmp_path: Path) -> str:
    """Support either --encoding or --filename-encoding."""
    help_out = _run_cli(["decrypt", "--help"], cwd=tmp_path)
    combined = (help_out.stdout + help_out.stderr).lower()
    if "--filename-encoding" in combined and "--encoding" not in combined.replace("--filename-encoding", ""):
        return "--filename-encoding"
    return "--encoding"


def test_binary_installed():
    binary = shutil.which("rclone-encrypt")
    assert binary is not None, "rclone-encrypt binary is not installed on PATH"


def test_decrypt_base32_fixture(tmp_path: Path):
    out_file = tmp_path / "decrypted_b32.txt"
    res = _run_cli(
        ["decrypt", "-i", str(BASE32_FILE), "-o", str(out_file), "--password", "Testpassword1"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"decrypt base32 failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    assert out_file.exists(), "Output file was not created"
    assert _normalize(out_file.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)

    # Check security warning when --password is used
    combined = (res.stdout + res.stderr).lower()
    assert any(word in combined for word in ["warn", "security", "history", "env"]), (
        f"Expected security warning when using --password, got:\nstdout={res.stdout}\nstderr={res.stderr}"
    )


def test_decrypt_base32_default_output_filename(tmp_path: Path):
    fixture_copy = tmp_path / BASE32_FILE.name
    shutil.copyfile(BASE32_FILE, fixture_copy)
    res = _run_cli(
        ["decrypt", "-i", str(fixture_copy), "--password", "Testpassword1"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"decrypt without -o failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    expected_out = tmp_path / "TEST_FILE.txt"
    assert expected_out.exists(), (
        f"Expected decrypted filename TEST_FILE.txt in {tmp_path}, found: {[p.name for p in tmp_path.iterdir()]}"
    )
    assert _normalize(expected_out.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)


def test_decrypt_base64_fixture(tmp_path: Path):
    enc_flag = _find_encoding_flag(tmp_path)
    fixture_copy = tmp_path / BASE64_FILE.name
    shutil.copyfile(BASE64_FILE, fixture_copy)
    res = _run_cli(
        ["decrypt", "-i", str(fixture_copy), "--password", "Testpassword1", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"decrypt base64 failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    expected_out = tmp_path / "TEST_FILE BASE64.txt"
    assert expected_out.exists(), (
        f"Expected decrypted filename 'TEST_FILE BASE64.txt' in {tmp_path}, found: {[p.name for p in tmp_path.iterdir()]}"
    )
    assert _normalize(expected_out.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)


def test_roundtrip_default_salt_custom_salt_and_base64(tmp_path: Path):
    enc_flag = _find_encoding_flag(tmp_path)
    src = tmp_path / "hello.txt"
    src.write_text("harbor rclone roundtrip payload 12345\n", encoding="utf-8")

    # 1. Default salt + base32
    enc1 = tmp_path / "enc1.bin"
    dec1 = tmp_path / "dec1.txt"
    r1 = _run_cli(["encrypt", "-i", str(src), "-o", str(enc1), "--password", "SecretPass!"], cwd=tmp_path)
    assert r1.returncode == 0, f"encrypt failed: {r1.stderr}"
    assert enc1.read_bytes().startswith(b"RCLONE\x00\x00"), "Encrypted file missing RCLONE magic header"
    r2 = _run_cli(["decrypt", "-i", str(enc1), "-o", str(dec1), "--password", "SecretPass!"], cwd=tmp_path)
    assert r2.returncode == 0, f"decrypt failed: {r2.stderr}"
    assert dec1.read_text(encoding="utf-8") == src.read_text(encoding="utf-8")

    # 2. Custom salt + base64
    enc2 = tmp_path / "enc2.bin"
    dec2 = tmp_path / "dec2.txt"
    r3 = _run_cli(
        ["encrypt", "-i", str(src), "-o", str(enc2), "--password", "SecretPass!", "--salt", "my-custom-salt", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert r3.returncode == 0, f"encrypt with custom salt failed: {r3.stderr}"
    r4 = _run_cli(
        ["decrypt", "-i", str(enc2), "-o", str(dec2), "--password", "SecretPass!", "--salt", "my-custom-salt", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert r4.returncode == 0, f"decrypt with custom salt failed: {r4.stderr}"
    assert dec2.read_text(encoding="utf-8") == src.read_text(encoding="utf-8")


def test_go_unit_tests_pass_and_readme_updated():
    go_test = subprocess.run(
        ["go", "test", "./..."],
        cwd=APP_DIR,
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert go_test.returncode == 0, f"go test ./... failed:\n{go_test.stdout}\n{go_test.stderr}"

    readme = (APP_DIR / "README.md").read_text(encoding="utf-8")
    assert "rclone-encrypt" in readme.lower()
    assert len(readme.splitlines()) > 15, "README.md does not appear to be updated with usage examples"
