#!/usr/bin/env python3
"""Build the combined chat + extraction training set.

One model has to do two different jobs: hold a conversation about money, and turn a spoken phrase
into a transaction. Shipping two models is not an option on a 4 GB phone, so both behaviours live in
one set of weights and are selected by the **system prompt**.

The risk this script exists to manage is catastrophic forgetting. Fine-tuning purely on extraction
teaches the model that every input deserves a JSON object — which is exactly what happened on the
first 0.6B run, where it cheerfully answered "how are you" with a transaction. Mixing conversation
back in at a meaningful ratio is what keeps the chat ability the base model already has.

Usage:
    python3 ml/scripts/build_mixed_dataset.py [--chat-share 0.4]
"""

from __future__ import annotations

import argparse
import json
import pathlib
import random
import sys
from collections import Counter

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXTRACTION_DIR = ROOT / "ml" / "data" / "generated"
CHAT_DIR = ROOT / "ml" / "data" / "chat"
OUT_DIR = ROOT / "ml" / "data" / "mixed"

# Selects extraction mode. Must match LayeredInterpreter.systemPrompt in Swift exactly — a model asked
# a different question than it was trained on answers a different question.
EXTRACT_SYSTEM = (
    "Extract the transaction from the user's message as JSON with keys: "
    "kind, amount, currency, category, merchant, note, date, confidence. "
    "The user writes in Uzbek, Russian, or English. "
    "Use null for anything not stated. Do not guess."
)

# Selects conversation mode. Kept short because every token of it is paid for on every single reply,
# on a phone. The behaviour comes from the examples; this only has to flip the switch.
CHAT_SYSTEM = (
    "You are Pulse, a calm and concrete money companion inside a personal finance app. "
    "Keep replies short — usually two to four sentences. Never invent the user's spending figures; "
    "the app computes those exactly, so point them to it instead of guessing."
)


def read_jsonl(path: pathlib.Path) -> list[dict]:
    if not path.exists():
        return []
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line:
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return rows


def load_chat() -> list[dict]:
    """Conversations, with the chat system prompt prepended."""
    seen: set[str] = set()
    out = []
    files = sorted(p for p in CHAT_DIR.glob("*.jsonl") if p.name != "all.jsonl")
    for path in files:
        for row in read_jsonl(path):
            messages = row.get("messages")
            if not isinstance(messages, list) or len(messages) < 2:
                continue
            # Alternation is what the chat template assumes; a malformed turn order trains nonsense.
            roles = [m.get("role") for m in messages]
            if roles[0] != "user" or roles[-1] != "assistant":
                continue
            if any(m.get("content", "").strip() == "" for m in messages):
                continue

            key = messages[0]["content"].strip().lower()
            if key in seen:
                continue
            seen.add(key)

            out.append({"messages": [{"role": "system", "content": CHAT_SYSTEM}] + messages})
    return out


def load_extraction() -> list[dict]:
    """Extraction examples already carry their system prompt from the generator."""
    return read_jsonl(EXTRACTION_DIR / "train.jsonl")


def write_jsonl(path: pathlib.Path, rows: list[dict]) -> None:
    path.write_text(
        "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows), encoding="utf-8"
    )


def mode_of(row: dict) -> str:
    system = row["messages"][0].get("content", "")
    return "chat" if system.startswith("You are Pulse") else "extract"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--chat-share", type=float, default=0.4,
        help="target proportion of conversation examples in the training mix",
    )
    parser.add_argument("--seed", type=int, default=20260802)
    args = parser.parse_args()

    chat = load_chat()
    extraction = load_extraction()

    if not chat:
        print(f"error: no conversations found in {CHAT_DIR}", file=sys.stderr)
        return 1
    if not extraction:
        print(f"error: no extraction data found — run generate_training_data.py first", file=sys.stderr)
        return 1

    rng = random.Random(args.seed)
    rng.shuffle(chat)
    rng.shuffle(extraction)

    # Hold the requested ratio by trimming whichever side is over-represented, rather than by
    # duplicating the other — repeating a small chat set would just teach those exact replies verbatim.
    share = min(max(args.chat_share, 0.05), 0.8)
    target_extraction = min(len(extraction), int(len(chat) * (1 - share) / share))

    # The requested ratio is honoured even when it means discarding most of the extraction set, which
    # it usually does. That is the right trade: extraction is a narrow, highly patterned task that
    # saturates after a couple of thousand examples, whereas refusing to invent a figure has to
    # overcome a strong base-model tendency — measured at 4/8 fabrications before training. Weighting
    # the mix toward conversation is what buys that.
    dropped = len(extraction) - target_extraction
    if dropped > 0:
        print(f"  holding {share:.0%} chat by using {target_extraction} of {len(extraction)} "
              f"extraction rows ({dropped} unused)")
    extraction = extraction[:target_extraction]

    combined = chat + extraction
    rng.shuffle(combined)

    holdout = max(150, len(combined) // 20)
    valid_rows = combined[:holdout]
    train_rows = combined[holdout:]

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    write_jsonl(OUT_DIR / "train.jsonl", train_rows)
    write_jsonl(OUT_DIR / "valid.jsonl", valid_rows)
    # mlx_lm expects a test file to exist even when unused.
    write_jsonl(OUT_DIR / "test.jsonl", valid_rows[: min(200, len(valid_rows))])

    modes = Counter(mode_of(r) for r in train_rows)
    turns = Counter(len(r["messages"]) - 1 for r in train_rows if mode_of(r) == "chat")

    print(f"wrote {OUT_DIR.relative_to(ROOT)}/")
    print(f"  train {len(train_rows):>6}")
    print(f"  valid {len(valid_rows):>6}")
    print(f"  mix:  chat {modes['chat']} ({modes['chat'] / max(len(train_rows), 1):.0%}), "
          f"extract {modes['extract']}")
    print(f"  chat turn counts: {dict(sorted(turns.items()))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
