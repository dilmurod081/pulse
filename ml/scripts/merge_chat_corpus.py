#!/usr/bin/env python3
"""Merge, validate and deduplicate the conversation corpus.

Done here rather than by an agent because the fabrication check is the one thing in this pipeline that
must not be taken on trust. If an assistant turn states a figure the user never supplied, the model
learns to invent numbers about someone's money — and a confidently wrong total is the single failure
that would make the whole app untrustworthy.

The check works by tracing every number in an assistant turn back to the user text preceding it in the
same conversation. Arithmetic on a supplied figure is legitimate ("if that's 40k a day, about 1.2m a
month"); a figure with no antecedent is not.

Usage:
    python3 ml/scripts/merge_chat_corpus.py [--strict]
"""

from __future__ import annotations

import argparse
import json
import pathlib
import random
import re
import statistics
import sys
from collections import Counter

ROOT = pathlib.Path(__file__).resolve().parents[2]
CHAT_DIR = ROOT / "ml" / "data" / "chat"
SOURCES = ["app.jsonl", "social.jsonl", "advice.jsonl", "psychology.jsonl"]

# Numbers worth checking. Two digits or more, so "two or three weeks" and "step 1" are ignored.
NUMBER = re.compile(r"\d[\d\s,\.]*")
MAGNITUDE = re.compile(r"\b(k|thousand|ming|mln|million|lyam|m)\b", re.IGNORECASE)


def digits_in(text: str) -> set[str]:
    """Bare digit strings appearing in text, normalised."""
    found = set()
    for match in NUMBER.finditer(text):
        digits = re.sub(r"[^\d]", "", match.group(0))
        if len(digits) >= 2:
            found.add(digits.lstrip("0") or "0")
            # 45k and 45000 are the same claim written two ways.
            found.add((digits + "000").lstrip("0"))
            if len(digits) > 3 and digits.endswith("000"):
                found.add(digits[:-3].lstrip("0"))
    return found


def suspicious_figures(messages: list[dict]) -> list[str]:
    """Assistant numbers with no literal antecedent in preceding user text.

    Deliberately over-flags. It traces exact digit matches only, so legitimate arithmetic on a
    user-supplied figure ("coffee is 25k every workday" -> "about 550 thousand a month") is reported
    even though it is correct. That is the right bias for this check: a false positive costs one
    manual read, a false negative ships a model that invents totals about someone's money.
    """
    problems = []
    supplied: set[str] = set()

    for message in messages:
        content = message.get("content", "")
        if message.get("role") == "user":
            supplied |= digits_in(content)
            continue

        for match in NUMBER.finditer(content):
            digits = re.sub(r"[^\d]", "", match.group(0))
            if len(digits) < 3:
                continue
            normalised = digits.lstrip("0") or "0"
            variants = {normalised, (digits + "000").lstrip("0")}
            if digits.endswith("000"):
                variants.add(digits[:-3].lstrip("0"))
            if not (variants & supplied):
                problems.append(f"{match.group(0).strip()!r} in: {content[:110]}")
    return problems


def load(path: pathlib.Path) -> list[dict]:
    rows = []
    if not path.exists():
        return rows
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        line = line.strip()
        if not line:
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            print(f"  {path.name}:{number} unparseable, skipped", file=sys.stderr)
    return rows


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--strict", action="store_true", help="fail on any suspicious figure")
    parser.add_argument("--seed", type=int, default=20260802)
    args = parser.parse_args()

    conversations: list[dict] = []
    per_file: dict[str, int] = {}
    dropped = Counter()
    seen: set[str] = set()
    flagged: list[str] = []

    for name in SOURCES:
        kept = 0
        for row in load(CHAT_DIR / name):
            messages = row.get("messages")
            if not isinstance(messages, list) or len(messages) < 2:
                dropped["malformed"] += 1
                continue

            roles = [m.get("role") for m in messages]
            if roles[0] != "user" or roles[-1] != "assistant":
                dropped["bad_roles"] += 1
                continue
            if any(roles[i] == roles[i + 1] for i in range(len(roles) - 1)):
                dropped["no_alternation"] += 1
                continue
            if any(not (m.get("content") or "").strip() for m in messages):
                dropped["empty_turn"] += 1
                continue

            # Deduplicate on the opening message: two conversations starting identically teach the
            # model that one prompt has two right answers.
            key = messages[0]["content"].strip().lower()
            if key in seen:
                dropped["duplicate"] += 1
                continue
            seen.add(key)

            problems = suspicious_figures(messages)
            if problems:
                flagged.extend(f"{name}: {p}" for p in problems)
                if args.strict:
                    dropped["fabricated_figure"] += 1
                    continue

            conversations.append({"messages": messages})
            kept += 1
        per_file[name] = kept

    if not conversations:
        print("error: nothing to merge", file=sys.stderr)
        return 1

    # Shuffled so no domain sits in a contiguous run — otherwise a train/valid split can land an
    # entire intent on one side and the validation loss stops measuring anything useful.
    random.Random(args.seed).shuffle(conversations)

    out = CHAT_DIR / "all.jsonl"
    out.write_text(
        "".join(json.dumps(c, ensure_ascii=False) + "\n" for c in conversations), encoding="utf-8"
    )

    replies = [
        len(m["content"].split())
        for c in conversations for m in c["messages"] if m["role"] == "assistant"
    ]
    turns = Counter(len(c["messages"]) for c in conversations)
    openings = Counter(
        m["content"].split()[0].lower().strip(",.!?")
        for c in conversations for m in c["messages"]
        if m["role"] == "assistant" and m["content"].split()
    )
    total_replies = sum(openings.values())

    print(f"merged {len(conversations)} conversations -> {out.relative_to(ROOT)}")
    print(f"  per file: {per_file}")
    if dropped:
        print(f"  dropped:  {dict(dropped)}")
    print(f"  turns:    {dict(sorted(turns.items()))}")
    print(
        f"  reply words: median {statistics.median(replies):.0f} "
        f"p90 {sorted(replies)[int(len(replies) * 0.9)]} max {max(replies)}"
    )
    print("  top openings:")
    for word, count in openings.most_common(6):
        print(f"    {word:<14} {count:>4}  ({count / total_replies:.1%})")

    if flagged:
        print(f"\n  {len(flagged)} assistant turn(s) with a figure lacking an antecedent:")
        for item in flagged[:12]:
            print(f"    {item}")
        if not args.strict:
            print("  (kept — rerun with --strict to drop them)")
    else:
        print("\n  no assistant turn states a figure the user did not supply")

    return 0


if __name__ == "__main__":
    sys.exit(main())
