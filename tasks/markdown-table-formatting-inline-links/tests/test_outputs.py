import re
from pathlib import Path

README_PATH = Path("/app/README.md")

EXPECTED_URLS = [
    "https://github.com/llm-supermarket/rclone-encrypt-test-deepseek-go",
    "https://github.com/llm-supermarket/rclone-encrypt-deepseek-csharp",
    "https://github.com/llm-supermarket/rclone-encrypt-test-deepseek-python",
    "https://github.com/llm-supermarket/rclone-encrypt-test-gemini-go",
    "https://github.com/llm-supermarket/rclone-encrypt-test-glm-go",
    "https://github.com/llm-supermarket/rclone-encrypt-test-chatgpt-go",
    "https://github.com/llm-supermarket/rclone-encrypt-test-chatgpt-csharp",
    "https://github.com/llm-supermarket/rclone-encrypt-test-grok-go",
    "https://github.com/llm-supermarket/rclone-encrypt-test-grok-csharp",
    "https://github.com/llm-supermarket/rclone-encrypt-test-grok-python",
    "https://github.com/llm-supermarket/rclone-encrypt-test-kimi-go",
    "https://github.com/llm-supermarket/rclone-encrypt-test-kimi-csharp",
    "https://github.com/llm-supermarket/rclone-encrypt-test-kimi-python",
    "https://github.com/llm-supermarket/cli-minimaxm27-go",
    "https://github.com/llm-supermarket/cli-qwen36plus-go",
    "https://github.com/llm-supermarket/cli-qwen36plus-csharp",
]


def _extract_table_lines(text: str) -> list[str]:
    match = re.search(r"^## CLI task\s*$", text, flags=re.MULTILINE)
    assert match is not None, "Missing '## CLI task' section"
    section = text[match.end() :]
    table_lines: list[str] = []
    in_table = False
    for line in section.splitlines():
        stripped = line.strip()
        if stripped.startswith("|") and stripped.endswith("|"):
            in_table = True
            table_lines.append(stripped)
        elif in_table:
            break
    return table_lines


def _raw_cells(row: str) -> list[str]:
    return row.strip("|").split("|")


def test_no_inline_links_in_table_and_reference_links_valid():
    text = README_PATH.read_text(encoding="utf-8")
    table_lines = _extract_table_lines(text)
    assert len(table_lines) >= 22, f"Expected header + separator + at least 20 rows, found {len(table_lines)}"

    data_rows = table_lines[2:]
    ref_defs = {
        m.group(1): m.group(2).rstrip("/")
        for m in re.finditer(r"^\[([^\]]+)\]:\s*(\S+)\s*$", text, flags=re.MULTILINE)
    }
    assert len(ref_defs) >= 16, f"Expected reference link definitions at bottom of README, found {len(ref_defs)}"

    used_urls: set[str] = set()
    for row in data_rows:
        first_col = _raw_cells(row)[0]
        assert "](http" not in first_col, f"Inline link still present in first column: {first_col!r}"
        # Match either [Text][1] or [1]
        for ref_id in re.findall(r"\[(\d+)\]", first_col):
            assert ref_id in ref_defs, f"Reference [{ref_id}] used in table but missing definition"
            used_urls.add(ref_defs[ref_id])

    for url in EXPECTED_URLS:
        assert url in used_urls, f"Expected URL missing from reference links: {url}"


def test_equal_column_widths_except_notes():
    text = README_PATH.read_text(encoding="utf-8")
    table_lines = _extract_table_lines(text)
    num_cols = len(_raw_cells(table_lines[0]))
    assert num_cols == 7, f"Expected 7 columns, found {num_cols}"

    col_widths: list[int] = []
    for col_idx in range(num_cols - 1):
        widths = [len(_raw_cells(row)[col_idx]) for row in table_lines]
        assert max(widths) - min(widths) <= 1, (
            f"Column {col_idx} is not vertically aligned: widths={set(widths)}"
        )
        col_widths.append(len(_raw_cells(table_lines[0])[col_idx]))

    # Equal widths across the first 6 columns
    assert max(col_widths) - min(col_widths) <= 1, (
        f"Expected equal column widths across the first 6 columns, got {col_widths}"
    )
