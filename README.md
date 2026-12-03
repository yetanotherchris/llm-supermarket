# llm-supermarket

<img src="./mw28k.jpg" width="25%" height="25%">

[See the results](https://yetanotherchris.github.io/llm-supermarket/)  

This is a set of basic coding tests used to compare LLM coding models and find out if:

1. A model can complete the task.
2. How the model costs to complete the task.

If models and the tooling gradually improve the price should drop, number of tokens used should drop, and completeness should improve.

## Coding tests (Harbor dataset)

This repository is structured as a [Harbor](https://docs.harborframework.com/) dataset under [`tasks/`](./tasks). Each task is self-contained with its own `task.toml`, `instruction.md`, `environment/Dockerfile`, `solution/solve.sh` (oracle), and `tests/test.sh` verifier.

| Task | Difficulty | Description |
|------|------------|-------------|
| [`cli-easy`](./tasks/cli-easy) | easy | Implement an `rclone`-compatible encryption/decryption CLI in Go, C# (.NET 11), and Python 3 (with format hints in starter README). |
| [`cli-hard`](./tasks/cli-hard) | hard | Implement an `rclone`-compatible encryption/decryption CLI in Go, C# (.NET 11), and Python 3 (minimal starter README; model must discover details like rclone's default salt). |
| [`markdown-bulletpoints-to-table`](./tasks/markdown-bulletpoints-to-table) | easy | Convert bullet-point benchmark results in `README.md` into a formatted Markdown table. |
| [`markdown-links-gh-repos`](./tasks/markdown-links-gh-repos) | easy | Add hyperlinks to the corresponding `llm-supermarket` GitHub repositories in a Markdown table. |
| [`markdown-table-formatting-inline-links`](./tasks/markdown-table-formatting-inline-links) | easy | Format a Markdown table with equal column widths (except `Notes`) and convert inline links to reference-style links. |

The idea is not to have SWE-style tests or "create a Rust compiler", but a few boring everyday coding tests to compare costs, tokens, and completion. The CLI tasks were designed so that there is a relatively hard-to-find detail for decrypting the example files (such as rclone's default salt value) that the model must discover itself.

### Quick Start (Running with Harbor)

Requires [Docker](https://docs.docker.com/) and the [Harbor Framework](https://docs.harborframework.com/). See <https://docs.harborframework.com/> for full documentation on task formats, agents, and job inspection.

#### 1. Install Harbor

```bash
uv tool install harbor
# or
pip install harbor
```

#### 2. Sanity-check the tasks (no API key required)

```bash
# Run all tasks with the no-op agent (all tasks should score 0.0)
harbor run --path ./tasks --agent nop

# Run all tasks with the oracle reference solutions (all tasks should score 1.0)
harbor run --path ./tasks --agent oracle

# Run a single task
harbor run --path ./tasks/cli-easy --agent oracle
```

#### 3. Run against an LLM & choose the model / endpoint

Harbor uses **LiteLLM** under the hood to parse `--model` in `<provider>/<model-id>` format (for example, `anthropic/claude-sonnet-4-6`, `openai/gpt-5.3-codex`, `openrouter/deepseek/deepseek-chat`, or `gemini/gemini-3.5-flash`). Based on the provider prefix, Harbor automatically reads the matching API key from your environment (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GEMINI_API_KEY`, etc.) and forwards it into the container.

```bash
# Example: Claude Code via Anthropic
export ANTHROPIC_API_KEY="sk-ant-..."   # PowerShell: $env:ANTHROPIC_API_KEY = "sk-ant-..."
harbor run --path ./tasks --agent claude-code --model anthropic/claude-sonnet-4-6

# Example: OpenCode via OpenAI on a single task
export OPENAI_API_KEY="sk-..."          # PowerShell: $env:OPENAI_API_KEY = "sk-..."
harbor run --path ./tasks/cli-easy --agent opencode --model openai/gpt-5.3-codex

# Example: Custom OpenAI/Anthropic-compatible endpoint or local proxy
harbor run --path ./tasks/cli-easy --agent opencode --model openai/my-model --base-url http://localhost:4000/v1
```

#### 4. Inspect results locally

```bash
harbor view ./jobs
```

### Results Site (GitHub Pages)

A static results dashboard lives in [`docs/`](./docs) and is deployed automatically via [`.github/workflows/pages.yml`](./.github/workflows/pages.yml) on pushes to `main` (enable **Settings → Pages → Source: GitHub Actions** once merged).

To include new Harbor runs on the site, copy `jobs/<run>/result.json` into `results/harbor/<run-name>.json` and regenerate [`docs/data.json`](./docs/data.json):

```bash
python scripts/build_site_data.py
```
