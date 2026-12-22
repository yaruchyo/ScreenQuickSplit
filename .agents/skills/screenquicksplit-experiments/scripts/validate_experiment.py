#!/usr/bin/env python3
"""Check a local experiment's report and evidence without executing the harness."""

import argparse
import json
import re
import sys
from collections import Counter
from datetime import date
from pathlib import Path


def check_report(text: str, decision: str) -> list[str]:
    errors = []
    text = re.sub(r"<!--.*?-->", "", text, flags=re.DOTALL)
    parts = re.split(r"^## (.+)$", text, flags=re.MULTILINE)
    sections = dict(zip(parts[1::2], parts[2::2], strict=True))
    for name in ("Question", "Method", "Results", "Decision", "Limitations"):
        if not sections.get(name, "").strip():
            errors.append(f"RESULTS.md: missing or empty section: {name}")
    if decision and not re.match(rf"{decision}:\s*\S", sections.get("Decision", "").strip(), re.I):
        errors.append(f"RESULTS.md: start Decision with '{decision}: ' and a reason")
    return errors


def check_runs(folder: Path, runs: list, minimum: int, selected: str = "candidate") -> list[str]:
    errors = []
    ids = set()
    evidence = set()
    valid = Counter()
    for index, run in enumerate(runs, start=1):
        label = f"run {index}"
        if not isinstance(run, dict):
            errors.append(f"{label}: expected an object")
            continue
        for key in ("id", "build", "evidence"):
            if not isinstance(run.get(key), str) or not run[key].strip():
                errors.append(f"{label}: missing {key}")
        run_id = run.get("id")
        if isinstance(run_id, str):
            if run_id.strip() in ids:
                errors.append(f"{label}: duplicate id {run_id}")
            ids.add(run_id.strip())
        variant = run.get("variant")
        if variant not in ("baseline", "candidate"):
            errors.append(f"{label}: expected baseline or candidate")
        elif run.get("status") == "valid":
            arm = run.get("arm", variant)
            if (
                not isinstance(arm, str)
                or not arm.strip()
                or (arm == "baseline") != (variant == "baseline")
            ):
                errors.append(f"{label}: invalid arm for {variant}")
            else:
                valid[arm] += 1
        elif run.get("status") == "invalid":
            if not isinstance(run.get("reason"), str) or not run["reason"].strip():
                errors.append(f"{label}: invalid attempt needs a reason")
        else:
            errors.append(f"{label}: expected valid or invalid status")

        entry = run.get("evidence")
        if not isinstance(entry, str) or not entry.strip():
            continue
        path = (folder / entry).resolve()
        if Path(entry).is_absolute() or not path.is_relative_to(folder):
            errors.append(f"{label}: evidence must be relative and inside the experiment")
        elif path in (folder / "manifest.json", folder / "RESULTS.md") or path in evidence:
            errors.append(f"{label}: supply distinct run evidence")
        elif not path.is_file() or not path.stat().st_size:
            errors.append(f"{label}: missing or empty evidence: {entry}")
        elif path.name == "run.json" and (folder / "workload.json").is_file():
            receipt = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(receipt, dict) or any(
                receipt.get(k) != run.get(k, variant if k == "arm" else None)
                for k in ("id", "variant", "arm", "build", "status")
            ):
                errors.append(f"{label}: manifest does not match runner receipt")
        evidence.add(path)
    for variant in ("baseline", selected):
        if valid[variant] < minimum:
            errors.append(f"keep requires at least {minimum} valid {variant} runs")
    return errors


def validate(folder: Path) -> list[str]:
    folder = folder.resolve()
    errors = []
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*", folder.name):
        errors.append("expected folder name YYYY-MM-DD-topic")
    else:
        try:
            date.fromisoformat(folder.name[:10])
        except ValueError:
            errors.append("invalid calendar date in folder name")
    manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    if (
        not isinstance(manifest, dict)
        or type(manifest.get("version")) is not int
        or manifest["version"] != 1
    ):
        return ["manifest.json: expected a version 1 object"]
    for key in ("revision", "environment"):
        if not isinstance(manifest.get(key), str) or not manifest[key].strip():
            errors.append(f"manifest.json: missing {key}")
    kind = manifest.get("kind")
    if kind not in ("performance", "functional"):
        errors.append("manifest.json: expected performance or functional kind")
    decision = manifest.get("decision")
    if decision not in ("keep", "reject", "inconclusive"):
        errors.append("manifest.json: expected keep, reject or inconclusive")
        decision = ""
    errors.extend(check_report((folder / "RESULTS.md").read_text(encoding="utf-8"), decision))
    runs = manifest.get("runs")
    if not isinstance(runs, list) or not runs:
        return [*errors, "manifest.json: expected a nonempty runs array"]
    minimum = 5 if kind == "performance" else 2
    selected = manifest.get("selected_candidate", "candidate")
    if not isinstance(selected, str) or not selected.strip() or selected == "baseline":
        return [*errors, "manifest.json: expected a candidate name"]
    errors.extend(check_runs(folder, runs, minimum if decision == "keep" else 0, selected))
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    try:
        errors = validate(args.folder)
    except (OSError, RuntimeError, ValueError) as exc:
        errors = [str(exc)]
    for error in errors:
        print(error, file=sys.stderr)
    if errors:
        return 1
    print(f"Experiment structure and evidence paths valid: {args.folder}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
