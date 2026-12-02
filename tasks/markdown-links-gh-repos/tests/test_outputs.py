import re
from pathlib import Path

README_PATH = Path("/app/README.md")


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


def _extract_url(cell: str, ref_map: dict[str, str]) -> str | None:
    m = re.search(r"\]\((https://github\.com/llm-supermarket/[^)\s]+)\)", cell)
    if m:
        return m.group(1).rstrip("/")
    m = re.search(r"\]\[([^\]]+)\]", cell)
    if m and m.group(1) in ref_map:
        return ref_map[m.group(1)].rstrip("/")
    return None


def _extract_ref_links(text: str) -> dict[str, str]:
    refs: dict[str, str] = {}
    for m in re.finditer(r"^\[([^\]]+)\]:\s*(\S+)\s*$", text, flags=re.MULTILINE):
        refs[m.group(1)] = m.group(2).rstrip("/")
    return refs


def test_table_rows_and_github_links():
    text = README_PATH.read_text(encoding="utf-8")
    table_lines = _extract_table_lines(text)
    assert len(table_lines) == 22, f"Expected header + separator + 20 rows, found {len(table_lines)}"

    ref_map = _extract_ref_links(text)
    data_rows = table_lines[2:]

    linked_rows: list[tuple[str, str, str]] = []
    for row in data_rows:
        cells = [c.strip() for c in _raw_cells(row)]
        url = _extract_url(cells[0], ref_map)
        if url:
            linked_rows.append((cells[0].lower(), cells[1].lower(), url.lower()))

    # At least 16 of the 20 rows have corresponding repos in llm-supermarket
    assert len(linked_rows) >= 16, (
        f"Expected at least 16 rows linked to github.com/llm-supermarket repos, found {len(linked_rows)}"
    )

    # Verify key model+language pairs link to the right org and include the expected model/language slug
    expected_checks = [
        ("deepseek", "go", ["deepseek", "go"]),
        ("deepseek", "csharp", ["deepseek", "csharp"]),
        ("deepseek", "python", ["deepseek", "python"]),
        ("gemini", "go", ["gemini", "go"]),
        ("glm-5.2", "go", ["glm", "go"]),
        ("5.1 codex mini", "go", ["chatgpt", "go"]),
        ("grok", "go", ["grok", "go"]),
        ("grok", "csharp", ["grok", "csharp"]),
        ("grok", "python", ["grok", "python"]),
        ("kimi", "go", ["kimi", "go"]),
        ("kimi", "csharp", ["kimi", "csharp"]),
        ("kimi", "python", ["kimi", "python"]),
        ("minimax", "go", ["minimax", "go"]),
        ("qwen", "go", ["qwen", "go"]),
        ("qwen", "csharp", ["qwen", "csharp"]),
    ]
    for model_key, lang, url_tokens in expected_checks:
        matched = [
            url
            for model_cell, lang_cell, url in linked_rows
            if model_key in model_cell and lang_cell == lang
        ]
        assert matched, f"Missing link for ({model_key}, {lang})"
        assert any(all(tok in url for tok in url_tokens) for url in matched), (
            f"Link for ({model_key}, {lang}) did not match expected repo tokens {url_tokens}: {matched}"
        )


def test_human_readable_alignment():
    text = README_PATH.read_text(encoding="utf-8")
    table_lines = _extract_table_lines(text)
    num_cols = len(_raw_cells(table_lines[0]))

    for col_idx in range(num_cols - 1):
        widths = [len(_raw_cells(row)[col_idx]) for row in table_lines]
        assert max(widths) - min(widths) <= 1, (
            f"Column {col_idx} is not aligned: widths={set(widths)}"
        )
