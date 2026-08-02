# Pulse

An iOS money-management app that makes spending *feel* like spending again.

## Why

Paying by card removes the physical friction of handing over cash. The brain registers less loss, feels
less stress, and spends more. Pulse exists to put that friction back — with tactile animations and
haptics that make an outgoing amount land as something you felt, not a number in a list.

Logging has to be effortless or it doesn't happen, so you can just say what you spent, in **Uzbek,
Russian, or English** — including the way people actually talk:

```
obedga 50 ketdi                  →  50 000 UZS · dining
таксига 25 тыщ                   →  25 000 UZS · transport
kecha dorixonada 75 ming         →  75 000 UZS · health, yesterday
двадцать пять тысяч на такси     →  25 000 UZS · transport
add outcome 12 dollars for coffee →  12 USD · cafe & coffee
```

Financial data never leaves the phone: everything runs on-device.

## How it works

Language understanding is layered, so the app is useful before any model exists and degrades gracefully
when the model is unsure.

1. **Normalization** — unifies the six apostrophe characters Uzbek Latin depends on, transliterates Uzbek
   Cyrillic (`сўм` → `so'm`), and recovers from dictation artifacts.
2. **Deterministic parser** — a lexicon-driven grammar covering amounts, magnitude words
   (`ming`/`минг`/`тыс`/`k`), compound numerals (`двадцать пять тысяч` → 25 000), fractional coefficients
   (`yarim million` → 500 000), currencies, relative dates, merchants, and categories. Microseconds, no
   model, fully offline.
3. **Fine-tuned on-device LLM** — Qwen3-0.6B, LoRA-tuned locally with MLX on a mix of the gold corpus
   and ~8 000 generated examples, handling the semantic long tail the grammar can't. Consulted only
   when the parser is unsure.

Every layer emits the same `ParsedTransaction` with a confidence score. High confidence saves directly;
middling confidence pre-fills a confirmation; low confidence is refused outright — a question like
"сколько я потратил на еду" must never become a transaction.

### Current accuracy

Both layers measured on the **same 372 held-out gold utterances**, which the model never trains on:

| Field | Deterministic parser | Fine-tuned 0.6B |
|---|---|---|
| Income vs expense | **98%** | 94% |
| Amount | **95%** | 87% |
| Currency | **95%** | 89% |
| Date | **96%** | 94% |
| Category | **89%** | 77% |
| Rejects non-transactions | 75% | **88%** |

The parser wins nearly everywhere, which is why it runs first. The model earns its place through
*complementarity* rather than raw accuracy:

```
parser alone           290/346  (84%)
best possible pairing  317/346  (92%)   ← the model adds +8 points
model rescues           27 rows
model would break       76 rows if trusted blindly
```

What it rescues is the semantic long tail a keyword parser structurally cannot reach — `bought flowers
for wife 120k` is a **gift**, not **family**; `grandma gave me 300k` is income; `цветы жене 150 тыщ`
likewise. That gap is exactly what the layered design exists to close, and why reconciliation is
conservative: the model may fill gaps and raise confidence, but it may not overwrite an amount the
parser was sure about.

Exported for the phone: **331 MB** at 4-bit, **0.44 GB peak memory**, ~280 tok/s on an M5.

## Repository layout

```
Pulse/                       iOS app target (SwiftUI, iOS 26)
Packages/PulseKit/
  Sources/PulseCore          Money, Currency, Transaction, categories
  Sources/PulseParse         normalization, lexicon, amount + expense parsing
  Sources/PulseUI            design system and screens
  Sources/PulseAI            on-device inference
ml/data/lexicon/*.json       money vocabulary per language
ml/data/corpus/*.jsonl       gold utterances with expected parses
ml/scripts/validate_data.py  integrity checks, run in CI
project.yml                  XcodeGen spec — the Xcode project is generated, not committed
```

`PulseCore` and `PulseParse` deliberately have no UI or platform dependencies, so the money logic and the
parser test on macOS in milliseconds with no simulator in the loop.

## Money is never a `Double`

Amounts are integer counts of minor units with the currency attached. Mixing currencies in arithmetic is
a compile-time-adjacent error (it traps); conversion is always explicit and the FX rate is frozen onto the
transaction, so last year's lunch doesn't change price when the exchange rate moves.

The so'm gets a small special case: ISO 4217 gives UZS two minor units (tiyin), which have been worthless
for decades and which nobody writes. Pulse stores per the standard and displays whole so'm.

## Building

Requires Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open Pulse.xcodeproj
```

Logic tests, no simulator needed:

```sh
cd Packages/PulseKit && swift test
```

Gold-data integrity:

```sh
python3 ml/scripts/validate_data.py
```

## Training the model

```sh
python3 -m venv ml/.venv && ml/.venv/bin/pip install mlx-lm
python3 ml/scripts/generate_training_data.py          # gold split + synthetic, seeded
ml/.venv/bin/python -m mlx_lm lora --model mlx-community/Qwen3-0.6B-bf16 \
    --train --data ml/data/generated --fine-tune-type lora --num-layers 24 \
    --batch-size 8 --iters 3000 --max-seq-length 256 --learning-rate 2e-4 \
    --mask-prompt --adapter-path ml/out/qwen3-0.6b-lora
ml/.venv/bin/python ml/scripts/evaluate_model.py --adapter ml/out/qwen3-0.6b-lora
ml/scripts/export_model.sh                            # fuse + quantize to 4-bit
```

About 25 minutes on an M5 at 5.4 GB peak. The gold corpus is split 65/35: the training share teaches
real phrasing, the held-out share is the benchmark and is never trained on.

## Status

Working: money model, ledger, text normalization, deterministic uz/ru/en parser, fine-tuned on-device
model with its evaluation and export pipeline, the design system and haptics, quick-add with live
parsing, the spending feed. App builds and signs for device.

Next: MLX Swift inference on the phone, persistence, voice input.
