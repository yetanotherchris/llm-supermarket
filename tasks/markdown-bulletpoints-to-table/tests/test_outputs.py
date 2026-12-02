import re
from pathlib import Path

README_PATH = Path("/app/README.md")


def _extract_cli_section(text: str) -> str:
    match = re.search(r"^## CLI task\s*$", text, flags=re.MULTILINE)
    assert match is not None, "Missing '## CLI task' section in README.md"
    return text[match.end() :]


def _extract_table_lines(section: str) -> list[str]:
    lines = [line.rstrip() for line in section.splitlines()]
    table_lines: list[str] = []
    in_table = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("|") and stripped.endswith("|"):
            in_table = True
            table_lines.append(stripped)
        elif in_table:
            break
    return table_lines


def _split_row(row: str) -> list[str]:
    return [cell.strip() for cell in row.strip("|").split("|")]


def _raw_cells(row: str) -> list[str]:
    return row.strip("|").split("|")


def test_readme_intact_and_bullets_removed():
    text = README_PATH.read_text(encoding="utf-8")
    assert "# llm-supermarket" in text
    assert "## Results" in text
    section = _extract_cli_section(text)
    assert "### Claude 4.5 Haiku" not in section, "Old model heading still present"
    assert "*go:*" not in section, "Old language bullet heading still present"
    assert "*csharp:*" not in section, "Old language bullet heading still present"


def test_table_structure_and_columns():
    text = README_PATH.read_text(encoding="utf-8")
    section = _extract_cli_section(text)
    table_lines = _extract_table_lines(section)
    assert len(table_lines) >= 19, f"Expected header + separator + 17 rows, got {len(table_lines)} lines"

    header = [re.sub(r"[*_`]", "", h).strip().lower() for h in _split_row(table_lines[0])]
    for required in ["model", "language", "tokens", "cost", "time taken", "notes"]:
        assert any(required in col for col in header), f"Missing required column '{required}' in {header}"

    sep_cells = _split_row(table_lines[1])
    assert len(sep_cells) == len(header)
    for cell in sep_cells:
        assert re.fullmatch(r":?-{3,}:?", cell), f"Invalid separator cell: {cell!r}"


def test_all_models_and_costs_present():
    text = README_PATH.read_text(encoding="utf-8")
    section = _extract_cli_section(text)
    table_lines = _extract_table_lines(section)
    data_rows = table_lines[2:]
    assert len(data_rows) == 17, f"Expected 17 model/language rows, found {len(data_rows)}"

    table_blob = "\n".join(data_rows).lower()
    expected_entries = [
        ("haiku", "go", "$1.33"),
        ("4.6", "go", "$3.63"),
        ("4.8", "go", "$6.84"),
        ("deepseek", "go", "$0.17"),
        ("deepseek", "csharp", "$0.86"),
        ("deepseek", "python", "$0.05"),
        ("gemini", "go", "$6.82"),
        ("glm-5.2", "go", "$4.71"),
        ("5.1 codex mini", "go", "$0.52"),
        ("5.1 codex mini", "csharp", "$0.30"),
        ("5.3 codex", "csharp", "$3.57"),
        ("grok", "go", "$1.16"),
        ("grok", "csharp", "$5.14"),
        ("grok", "python", "$1.94"),
        ("kimi", "go", "$2.18"),
        ("kimi", "csharp", "$3.90"),
        ("kimi", "python", "$0.91"),
    ]
    lang_aliases = {
        "go": ("go", "golang"),
        "csharp": ("csharp", "c#"),
        "python": ("python", "py"),
    }
    for model_substr, lang, cost in expected_entries:
        # Note: Claude 4.6 mentions $3.63 ($5.75 after given a hint), GPT-5.1 csharp has $0.30 or $4.10
        found = False
        for row in data_rows:
            low = row.lower()
            if model_substr in low and any(alias in low for alias in lang_aliases[lang]):
                if cost in low or (model_substr == "4.6" and "$5.75" in low) or (model_substr == "5.1 codex mini" and lang == "csharp" and "$4.10" in low):
                    found = True
                    break
        assert found, f"Missing row for ({model_substr}, {lang}, {cost}) in:\n{table_blob}"


def test_human_readable_column_alignment():
    text = README_PATH.read_text(encoding="utf-8")
    section = _extract_cli_section(text)
    table_lines = _extract_table_lines(section)
    num_cols = len(_raw_cells(table_lines[0]))

    # Every column except the last (Notes) should have consistent width across rows
    # (allowing 1-char variance for double-width emoji like ✅/❌)
    for col_idx in range(num_cols - 1):
        widths = [len(_raw_cells(row)[col_idx]) for row in table_lines]
        assert max(widths) - min(widths) <= 1, (
            f"Column {col_idx} is not aligned for human readability: widths={set(widths)}"
        )
