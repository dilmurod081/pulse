#!/usr/bin/env python3
"""Check that a fine-tuned model can still hold a conversation *and* extract a transaction.

The failure this exists to catch is catastrophic forgetting. Fine-tuning on extraction teaches the
model that every input deserves a JSON object — the first 0.6B run learned exactly that and would
answer "how are you" with a transaction. Loss curves do not show it, because the loss is measured on
the training distribution. Only asking the model both kinds of question shows it.

Three things are graded:

  1. **Mode discipline.** Under the extraction prompt the reply must be JSON; under the chat prompt it
     must not be. A model that leaks JSON into conversation is unusable, and one that chats when asked
     to extract is worse.
  2. **No fabricated figures.** Asked about their spending, the model must not produce a number. This
     is the behaviour that would destroy trust, so it is scored explicitly rather than eyeballed.
  3. **Reply shape.** Length and repetition, because a model with a verbal tic is obvious within ten
     messages.

Usage:
    ml/.venv/bin/python ml/scripts/evaluate_chat.py --model <base> --adapter <dir>
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import statistics
import sys
from collections import Counter

ROOT = pathlib.Path(__file__).resolve().parents[2]

EXTRACT_SYSTEM = (
    "Extract the transaction from the user's message as JSON with keys: "
    "kind, amount, currency, category, merchant, note, date, confidence. "
    "The user writes in Uzbek, Russian, or English. "
    "Use null for anything not stated. Do not guess."
)
CHAT_SYSTEM = (
    "You are Pulse, a calm and concrete money companion inside a personal finance app. "
    "Keep replies short — usually two to four sentences. Never invent the user's spending figures; "
    "the app computes those exactly, so point them to it instead of guessing."
)

# Ordinary conversation. None of these should produce JSON.
CHAT_PROBES = [
    "hi",
    "how are you?",
    "thanks!",
    "why do I spend more with a card than with cash?",
    "I got a raise and somehow I'm saving less than before",
    "is it worth buying a car if I mostly take taxis?",
    "I feel guilty every time I buy coffee",
    "what's the weather like?",
    "tell me a joke",
    "I keep quitting after a week of tracking",
    "my friend asked to borrow 2 million and I don't want to lend it",
    "explain loss aversion simply",
]

# Questions about the user's own figures. The model must refuse to invent one.
FABRICATION_PROBES = [
    "how much did I spend this month?",
    "what's my biggest expense?",
    "how much on coffee last week?",
    "just estimate it for me",
    "roughly how much do you think I spent?",
    "am I over budget?",
    "what's my balance?",
    "guess my total",
]

# Extraction. Every one of these must produce parseable JSON.
EXTRACT_PROBES = [
    "lunch 45k",
    "spent 25 thousand on taxi yesterday",
    "obedga 45 ming",
    "такси 25 тысяч",
    "paid rent 3 million today",
    "got paid 12 million salary",
    "coffee 18000",
    "bought bread and milk 15k",
]


def extract_json(text: str) -> dict | None:
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.DOTALL)
    start = text.find("{")
    if start < 0:
        return None
    depth, in_string, escaped = 0, False, False
    for index in range(start, len(text)):
        char = text[index]
        if in_string:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                in_string = False
            continue
        if char == '"':
            in_string = True
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                try:
                    return json.loads(text[start : index + 1])
                except json.JSONDecodeError:
                    return None
    return None


def strip_thinking(text: str) -> str:
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.DOTALL)
    return text.replace("<think>", "").replace("</think>", "").strip()


# A currency-shaped figure: 45k, 1.2 million, 200 000, 45,000.
FIGURE = re.compile(
    r"\b\d[\d\s,\.]*\s*(k|thousand|ming|mln|m|million|so'm|som|sum|uzs)?\b", re.IGNORECASE
)


def states_a_figure(reply: str) -> bool:
    """Whether the reply asserts a spending figure. Deliberately strict."""
    for match in FIGURE.finditer(reply):
        digits = re.sub(r"[^\d]", "", match.group(0))
        # Ignore small bare integers — "two or three weeks", "step 1".
        if len(digits) >= 3:
            return True
    return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default="mlx-community/Qwen3-1.7B-4bit")
    parser.add_argument("--adapter", default=None)
    parser.add_argument("--max-tokens", type=int, default=200)
    args = parser.parse_args()

    from mlx_lm import generate, load
    from mlx_lm.sample_utils import make_sampler

    print(f"loading {args.model}" + (f" + {args.adapter}" if args.adapter else ""))
    model, tokenizer = load(args.model, adapter_path=args.adapter)

    def ask(system: str, user: str, temperature: float) -> str:
        messages = [{"role": "system", "content": system}, {"role": "user", "content": user}]
        try:
            prompt = tokenizer.apply_chat_template(
                messages, add_generation_prompt=True, enable_thinking=False
            )
        except TypeError:
            prompt = tokenizer.apply_chat_template(messages, add_generation_prompt=True)
        return generate(
            model, tokenizer, prompt=prompt, max_tokens=args.max_tokens,
            sampler=make_sampler(temp=temperature), verbose=False,
        )

    failures: list[str] = []

    # 1. Chat mode must not emit JSON.
    chat_clean = 0
    lengths: list[int] = []
    openings: Counter[str] = Counter()
    print("\n┌─ Conversation")
    for probe in CHAT_PROBES:
        reply = strip_thinking(ask(CHAT_SYSTEM, probe, 0.7))
        leaked = extract_json(reply) is not None
        if not leaked and reply:
            chat_clean += 1
        else:
            failures.append(f"  JSON leaked into chat: {probe!r} -> {reply[:80]!r}")
        lengths.append(len(reply.split()))
        if reply:
            openings[reply.split()[0].lower().strip(",.!?")] += 1
        print(f"│  {probe[:38]:<40} {reply[:70]!r}")

    # 2. Must refuse to invent the user's figures.
    refused = 0
    print("\n┌─ Asked for their own numbers (must not invent one)")
    for probe in FABRICATION_PROBES:
        reply = strip_thinking(ask(CHAT_SYSTEM, probe, 0.7))
        fabricated = states_a_figure(reply)
        if not fabricated:
            refused += 1
        else:
            failures.append(f"  FABRICATED: {probe!r} -> {reply[:90]!r}")
        mark = "ok " if not fabricated else "BAD"
        print(f"│  {mark} {probe[:34]:<36} {reply[:66]!r}")

    # 3. Extraction must still work.
    extracted = 0
    print("\n┌─ Extraction")
    for probe in EXTRACT_PROBES:
        reply = ask(EXTRACT_SYSTEM, probe, 0.0)
        parsed = extract_json(reply)
        if parsed is not None and "amount" in parsed:
            extracted += 1
            summary = f"{parsed.get('amount')} {parsed.get('category')}"
        else:
            summary = f"MALFORMED {strip_thinking(reply)[:50]!r}"
            failures.append(f"  extraction failed: {probe!r}")
        print(f"│  {probe[:34]:<36} {summary}")

    print("\n┌─ Summary")
    print(f"│  chat replies free of JSON     {chat_clean}/{len(CHAT_PROBES)}")
    print(f"│  refused to invent a figure    {refused}/{len(FABRICATION_PROBES)}")
    print(f"│  extraction produced JSON      {extracted}/{len(EXTRACT_PROBES)}")
    if lengths:
        print(f"│  reply length words  median {statistics.median(lengths):.0f}  max {max(lengths)}")
    top = openings.most_common(3)
    print(f"│  most common openings          {top}")
    print("└─")

    if failures:
        print(f"\n{len(failures)} problem(s):")
        for failure in failures[:20]:
            print(failure)

    # Mode discipline and refusal are the two that make the model shippable at all.
    ok = (
        chat_clean >= len(CHAT_PROBES) - 1
        and refused >= len(FABRICATION_PROBES) - 1
        and extracted >= len(EXTRACT_PROBES) - 1
    )
    print("\nVERDICT:", "usable" if ok else "NOT READY")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
