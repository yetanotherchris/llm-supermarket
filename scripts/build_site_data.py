#!/usr/bin/env python3
"""Build docs/data.json from Harbor tasks, historical pre-Harbor results, and Harbor job results."""

from __future__ import annotations

import json
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TASKS_DIR = ROOT / "tasks"
RESULTS_DIR = ROOT / "results"
HARBOR_RESULTS_DIR = RESULTS_DIR / "harbor"
DOCS_DIR = ROOT / "docs"


def load_tasks() -> list[dict]:
    tasks = []
    if not TASKS_DIR.exists():
        return tasks
    for task_toml in sorted(TASKS_DIR.glob("*/task.toml")):
        data = tomllib.loads(task_toml.read_text(encoding="utf-8"))
        task_id = task_toml.parent.name
        meta = data.get("metadata", {})
        env = data.get("environment", {})
        tasks.append(
            {
                "id": task_id,
                "name": data.get("task", {}).get("name", task_id),
                "difficulty": meta.get("difficulty", "unknown"),
                "category": meta.get("category", ""),
                "tags": meta.get("tags", []),
                "network_mode": env.get("network_mode", "public"),
            }
        )
    return tasks


def load_historical_trials() -> list[dict]:
    hist_path = RESULTS_DIR / "june-2026-pre-harbor.json"
    if not hist_path.exists():
        return []
    raw = json.loads(hist_path.read_text(encoding="utf-8"))
    trials = []
    for t in raw.get("trials", []):
        trials.append(
            {
                "source": "June 2026 (Pre-Harbor)",
                "task": t.get("task", ""),
                "model": t.get("model", ""),
                "language": t.get("language", ""),
                "tokens": t.get("tokens", ""),
                "reward": float(t.get("reward", 0.0)),
                "cost": t.get("cost", ""),
                "time_taken": t.get("time_taken", ""),
                "repo_url": t.get("repo_url"),
                "notes": t.get("notes", ""),
            }
        )
    return trials


def load_harbor_trials() -> list[dict]:
    """Load committed Harbor result files from results/harbor/."""
    trials = []
    if not HARBOR_RESULTS_DIR.exists():
        return trials
    for result_file in sorted(HARBOR_RESULTS_DIR.glob("*.json")):
        raw = json.loads(result_file.read_text(encoding="utf-8"))
        # Support structured per-trial export format (metadata + trials list)
        if isinstance(raw.get("trials"), list):
            meta = raw.get("metadata", {})
            date_str = meta.get("date", result_file.stem)
            for t in raw["trials"]:
                trials.append(
                    {
                        "source": f"Harbor ({date_str})",
                        "task": t.get("task", ""),
                        "model": t.get("model", meta.get("model", "")),
                        "language": t.get("language", ""),
                        "tokens": t.get("tokens", ""),
                        "reward": float(t.get("reward", 0.0)),
                        "cost": t.get("cost", ""),
                        "time_taken": t.get("time_taken", ""),
                        "repo_url": t.get("repo_url"),
                        "notes": t.get("notes", ""),
                    }
                )
            continue

        # Also support raw Harbor jobs/<run>/result.json files
        stats = raw.get("stats", {})
        evals = stats.get("evals", {})
        cost_usd = stats.get("cost_usd")
        cost_str = f"${cost_usd:.2f}" if isinstance(cost_usd, (int, float)) else ""
        for eval_name, eval_data in evals.items():
            reward_stats = eval_data.get("reward_stats", {}).get("reward", {})
            for reward_key, trial_ids in reward_stats.items():
                reward_val = float(reward_key)
                for tid in trial_ids:
                    task_id = tid.split("__")[0]
                    trials.append(
                        {
                            "source": f"Harbor ({result_file.stem})",
                            "task": task_id,
                            "model": eval_name,
                            "language": task_id.split("-")[-1] if task_id.startswith("cli-") else "markdown",
                            "tokens": "",
                            "reward": reward_val,
                            "cost": cost_str,
                            "time_taken": "",
                            "repo_url": None,
                            "notes": f"Trial {tid}",
                        }
                    )
    return trials


def main() -> None:
    DOCS_DIR.mkdir(parents=True, exist_ok=True)
    payload = {
        "tasks": load_tasks(),
        "trials": load_harbor_trials() + load_historical_trials(),
    }
    out_path = DOCS_DIR / "data.json"
    out_path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Wrote {out_path} ({len(payload['tasks'])} tasks, {len(payload['trials'])} trials)")


if __name__ == "__main__":
    main()
