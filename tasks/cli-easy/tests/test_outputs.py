import shutil
import subprocess
from pathlib import Path

import pytest

APP_DIR = Path("/app")
EXPECTED_CONTENT = (
    "## This is a test file\n\n"
    "umbrella top kit charge tobacco know distance clinic detail prosper "
    "then gain museum ozone absurd neither rate correct certain scrub increase"
)
BASE32_FILE = APP_DIR / "kr9tu4e1da4u3nifdd99g9tf5o"
BASE64_FILE = APP_DIR / "Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY"
BINARIES = [
    "rclone-encrypt-go",
    "rclone-encrypt-csharp",
    "rclone-encrypt-python",
]


def _normalize(text: str) -> str:
    return text.replace("\r\n", "\n").strip()


def _run_cli(binary: str, args: list[str], cwd: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [binary, *args],
        cwd=cwd,
        capture_output=True,
        text=True,
        timeout=60,
    )


def _find_encoding_flag(binary: str, tmp_path: Path) -> str:
    help_out = _run_cli(binary, ["decrypt", "--help"], cwd=tmp_path)
    combined = (help_out.stdout + help_out.stderr).lower()
    if "--filename-encoding" in combined and "--encoding" not in combined.replace("--filename-encoding", ""):
        return "--filename-encoding"
    return "--encoding"


@pytest.mark.parametrize("binary", BINARIES)
def test_binary_installed(binary: str):
    assert shutil.which(binary) is not None, f"{binary} is not installed on PATH"


@pytest.mark.parametrize("binary", BINARIES)
def test_decrypt_base32_fixture(binary: str, tmp_path: Path):
    out_file = tmp_path / "decrypted_b32.txt"
    res = _run_cli(
        binary,
        ["decrypt", "-i", str(BASE32_FILE), "-o", str(out_file), "--password", "Testpassword1"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"{binary} decrypt base32 failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    assert out_file.exists(), f"{binary} did not create output file"
    assert _normalize(out_file.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)

    combined = (res.stdout + res.stderr).lower()
    assert any(word in combined for word in ["warn", "security", "history", "env"]), (
        f"{binary} missing security warning when using --password:\nstdout={res.stdout}\nstderr={res.stderr}"
    )


@pytest.mark.parametrize("binary", BINARIES)
def test_decrypt_base32_default_output_filename(binary: str, tmp_path: Path):
    fixture_copy = tmp_path / BASE32_FILE.name
    shutil.copyfile(BASE32_FILE, fixture_copy)
    res = _run_cli(
        binary,
        ["decrypt", "-i", str(fixture_copy), "--password", "Testpassword1"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"{binary} decrypt without -o failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    expected_out = tmp_path / "TEST_FILE.txt"
    assert expected_out.exists(), (
        f"{binary} expected TEST_FILE.txt in {tmp_path}, found: {[p.name for p in tmp_path.iterdir()]}"
    )
    assert _normalize(expected_out.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)


@pytest.mark.parametrize("binary", BINARIES)
def test_decrypt_base64_fixture(binary: str, tmp_path: Path):
    enc_flag = _find_encoding_flag(binary, tmp_path)
    fixture_copy = tmp_path / BASE64_FILE.name
    shutil.copyfile(BASE64_FILE, fixture_copy)
    res = _run_cli(
        binary,
        ["decrypt", "-i", str(fixture_copy), "--password", "Testpassword1", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert res.returncode == 0, f"{binary} decrypt base64 failed:\nstdout={res.stdout}\nstderr={res.stderr}"
    expected_out = tmp_path / "TEST_FILE BASE64.txt"
    assert expected_out.exists(), (
        f"{binary} expected 'TEST_FILE BASE64.txt' in {tmp_path}, found: {[p.name for p in tmp_path.iterdir()]}"
    )
    assert _normalize(expected_out.read_text(encoding="utf-8")) == _normalize(EXPECTED_CONTENT)


@pytest.mark.parametrize("binary", BINARIES)
def test_roundtrip_default_salt_custom_salt_and_base64(binary: str, tmp_path: Path):
    enc_flag = _find_encoding_flag(binary, tmp_path)
    src = tmp_path / "hello.txt"
    src.write_text("harbor rclone roundtrip payload 12345\n", encoding="utf-8")

    enc1 = tmp_path / "enc1.bin"
    dec1 = tmp_path / "dec1.txt"
    r1 = _run_cli(binary, ["encrypt", "-i", str(src), "-o", str(enc1), "--password", "SecretPass!"], cwd=tmp_path)
    assert r1.returncode == 0, f"{binary} encrypt failed: {r1.stderr}"
    assert enc1.read_bytes().startswith(b"RCLONE\x00\x00"), f"{binary} missing RCLONE magic header"
    r2 = _run_cli(binary, ["decrypt", "-i", str(enc1), "-o", str(dec1), "--password", "SecretPass!"], cwd=tmp_path)
    assert r2.returncode == 0, f"{binary} decrypt failed: {r2.stderr}"
    assert dec1.read_text(encoding="utf-8") == src.read_text(encoding="utf-8")

    enc2 = tmp_path / "enc2.bin"
    dec2 = tmp_path / "dec2.txt"
    r3 = _run_cli(
        binary,
        ["encrypt", "-i", str(src), "-o", str(enc2), "--password", "SecretPass!", "--salt", "my-custom-salt", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert r3.returncode == 0, f"{binary} encrypt with custom salt failed: {r3.stderr}"
    r4 = _run_cli(
        binary,
        ["decrypt", "-i", str(enc2), "-o", str(dec2), "--password", "SecretPass!", "--salt", "my-custom-salt", enc_flag, "base64"],
        cwd=tmp_path,
    )
    assert r4.returncode == 0, f"{binary} decrypt with custom salt failed: {r4.stderr}"
    assert dec2.read_text(encoding="utf-8") == src.read_text(encoding="utf-8")


def test_language_unit_tests_and_readme():
    go_mods = list(APP_DIR.rglob("go.mod"))
    assert go_mods, "Missing Go module (go.mod)"
    go_res = subprocess.run(["go", "test", "./..."], cwd=go_mods[0].parent, capture_output=True, text=True, timeout=120)
    assert go_res.returncode == 0, f"go test ./... failed:\n{go_res.stdout}\n{go_res.stderr}"

    cs_slns = list(APP_DIR.rglob("*.sln")) + list(APP_DIR.rglob("*.slnx")) + list(APP_DIR.rglob("*Test*.csproj"))
    assert cs_slns, "Missing C# solution or test project"
    dn_res = subprocess.run(["dotnet", "test"], cwd=cs_slns[0].parent, capture_output=True, text=True, timeout=180)
    assert dn_res.returncode == 0, f"dotnet test failed:\n{dn_res.stdout}\n{dn_res.stderr}"

    py_projs = list(APP_DIR.rglob("pyproject.toml"))
    py_tests = [p for p in APP_DIR.rglob("test_*.py")] + [p for p in APP_DIR.rglob("*_test.py")]
    py_cwd = py_projs[0].parent if py_projs else (py_tests[0].parent if py_tests else None)
    assert py_cwd is not None, "Missing Python project (pyproject.toml) or pytest test files"
    py_res = subprocess.run(["pytest"], cwd=py_cwd, capture_output=True, text=True, timeout=120)
    assert py_res.returncode == 0, f"pytest failed:\n{py_res.stdout}\n{py_res.stderr}"

    readme = (APP_DIR / "README.md").read_text(encoding="utf-8")
    assert "rclone-encrypt" in readme.lower()
    assert "```" in readme and len(readme.splitlines()) >= 10, "README.md does not appear to be updated with usage examples"
