#!/usr/bin/env python3
"""Rebuilds assets/voice/ (the embedded English voice) from its upstream sources.

    python3 tool/build_voice_assets.py --nano DIR_OF_KittenML/kitten-tts-2-nano

Needs: onnxruntime, numpy. The text front end comes from english_phonemizer.

Outputs:
  kitten_nano.onnx  the int8 English model, with ONNX Runtime's graph
                    optimisations already applied (saves ~1 s of load time on
                    a mid-range tablet)
  voices.bin        float32 style vectors [voice, token count, 256]
"""
import argparse
import json
import pathlib

import numpy as np

# Phoneme chunks are capped at 350 + 3 special tokens, so later rows are dead.
STYLE_ROWS = 354


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--nano", type=pathlib.Path, required=True)
    ap.add_argument("--out", type=pathlib.Path,
                    default=pathlib.Path(__file__).parent.parent / "assets/voice")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    import onnxruntime as ort

    options = ort.SessionOptions()
    # EXTENDED, not ALL: the last level bakes in this machine's CPU layout.
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_EXTENDED
    options.optimized_model_filepath = str(args.out / "kitten_nano.onnx")
    ort.InferenceSession(str(args.nano / "kitten_tts_2_nano_en.onnx"), options,
                         providers=["CPUExecutionProvider"])

    config = json.loads((args.nano / "config.json").read_text())
    with np.load(args.nano / "voices_en.npz") as packs:
        keys = [v["key"] for v in config["voices"]["en"]]
        voices = np.stack([packs[k][:STYLE_ROWS] for k in keys]).astype("<f4")
    (args.out / "voices.bin").write_bytes(voices.tobytes())
    print("voices, in file order:", [(v["key"], v["description"]) for v in config["voices"]["en"]])

    for f in sorted(args.out.iterdir()):
        print(f"{f.stat().st_size / 1e6:7.2f} MB  {f.name}")


if __name__ == "__main__":
    main()
