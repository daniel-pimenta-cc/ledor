#!/usr/bin/env python3
"""Rebuilds assets/voice/ (the embedded English voice) from its upstream sources.

    python3 tool/build_voice_assets.py --nano DIR_OF_KittenML/kitten-tts-2-nano

Needs: onnxruntime, numpy, safetensors, misaki, spacy + en_core_web_sm 3.8.0.

Outputs:
  kitten_nano.onnx  the int8 English model, with ONNX Runtime's graph
                    optimisations already applied (saves ~1 s of load time on
                    a mid-range tablet)
  voices.bin        float32 style vectors [voice, token count, 256]
  gold/silver/cmu.txt  pronunciation lexicons, `word<TAB>phonemes` sorted by
                    UTF-8 bytes so the app can binary search the raw file
  tagger.bin        spaCy's tokenizer rules + part-of-speech tagger
  speller.bin       the BART that spells out words no lexicon has
"""
import argparse
import json
import pathlib
import unicodedata

import numpy as np

# Phoneme chunks are capped at 350 + 3 special tokens, so later rows are dead.
STYLE_ROWS = 354


def write_tensors(path, meta, tensors, *, quantize):
    """[u32 header size][JSON header, space padded to 4 bytes][raw tensors]"""
    blobs, entries, offset = [], {}, 0

    def add(array):
        nonlocal offset
        raw = array.tobytes()
        raw += b"\0" * (-len(raw) % 4)
        blobs.append(raw)
        start, offset = offset, offset + len(raw)
        return start

    for name, a in tensors.items():
        a = np.asarray(a, np.float32)
        entry = {"shape": list(a.shape)}
        if quantize and a.size > 4096:  # int8 with one scale per row
            rows = a.reshape(a.shape[0], -1)
            scale = np.maximum(np.abs(rows).max(1), 1e-12) / 127
            entry["int8"] = add(np.round(rows / scale[:, None]).astype(np.int8))
            entry["scale"] = add(scale.astype("<f4"))
        else:
            entry["f32"] = add(a.astype("<f4"))
        entries[name] = entry
    header = json.dumps({**meta, "tensors": entries}, ensure_ascii=False,
                        separators=(",", ":")).encode()
    header += b" " * (-len(header) % 4)
    path.write_bytes(len(header).to_bytes(4, "little") + header + b"".join(blobs))


def write_lexicon(path, entries):
    def value(v):
        if isinstance(v, str):
            return v
        return "|".join(f"{tag}={ps or ''}" for tag, ps in v.items())

    rows = sorted((k.encode(), value(v).encode()) for k, v in entries.items())
    assert not any(b"\t" in k or b"\n" in k for k, _ in rows)
    path.write_bytes(b"".join(k + b"\t" + v + b"\n" for k, v in rows))


def unicode_tables():
    """NFKC and accent-stripping maps for the characters books actually use;
    Dart has no normaliser in its standard library."""
    nfkc, base, compose = {}, {}, {}
    ranges = [(0xA0, 0x250), (0x1E00, 0x1F00), (0x2000, 0x2100), (0x2100, 0x2190),
              (0x2460, 0x2500), (0x3000, 0x3001), (0xFB00, 0xFB07), (0xFF01, 0xFF5F)]
    for lo, hi in ranges:
        for cp in range(lo, hi):
            c = chr(cp)
            if (k := unicodedata.normalize("NFKC", c)) != c:
                nfkc[c] = k
            d = unicodedata.normalize("NFKD", c)
            if (s := "".join(x for x in d if not unicodedata.combining(x))) != c:
                base[c] = s
            d = unicodedata.normalize("NFD", c)
            if len(d) > 1 and unicodedata.normalize("NFC", d) == c:
                compose[unicodedata.normalize("NFC", d[:-1]) + d[-1]] = c
    return {"nfkc": nfkc, "base": base, "compose": compose}


def export_tagger(path):
    import spacy
    from spacy.attrs import NORM, ORTH
    from spacy.lang.norm_exceptions import BASE_NORMS
    from spacy.strings import hash_string
    from spacy.symbols import IDS

    nlp = spacy.load("en_core_web_sm", enable=["tok2vec", "tagger"])
    rules = {k: [[t[ORTH], t.get(NORM)] for t in v] for k, v in nlp.tokenizer.rules.items()}
    # Ids are written as signed 64-bit, which is what a Dart int holds.
    signed = lambda i: i - (1 << 64) if i >= 1 << 63 else i
    norms = {str(signed(k)): v for k, v in nlp.vocab.lookups.get_table("lexeme_norm").items()}
    hash_norms = {str(signed(nlp.vocab.strings.add(k))): v for k, v in BASE_NORMS.items()}
    # Strings like "case" or "mark" double as spaCy symbols with fixed ids.
    symbols = {k: nlp.vocab.strings[k] for k in IDS
               if k and nlp.vocab.strings[k] != hash_string(k)}
    tensors, seeds = {}, []
    layers = {"hashembed": [], "maxout": [], "layernorm": []}
    for node in nlp.get_pipe("tok2vec").model.walk():
        if node.name in layers:
            layers[node.name].append(node)
    for i, n in enumerate(sorted(layers["hashembed"], key=lambda n: n.attrs["column"])):
        tensors[f"embed{i}"] = n.get_param("E")
        seeds.append(n.attrs["seed"])
    for i, (m, ln) in enumerate(zip(layers["maxout"], layers["layernorm"])):
        w = m.get_param("W")
        tensors[f"w{i}"] = w.reshape(-1, w.shape[-1])
        tensors[f"b{i}"] = m.get_param("b").reshape(-1)
        tensors[f"g{i}"], tensors[f"h{i}"] = ln.get_param("G"), ln.get_param("b")
    softmax = next(n for n in nlp.get_pipe("tagger").model.walk() if n.name == "softmax")
    tensors["wOut"], tensors["bOut"] = softmax.get_param("W"), softmax.get_param("b")
    write_tensors(path, {"labels": list(nlp.get_pipe("tagger").labels), "seeds": seeds,
                         "rules": rules, "norms": {**hash_norms, **norms},
                         "symbols": symbols, "unicode": unicode_tables()}, tensors, quantize=True)


def export_speller(path, model_dir):
    from safetensors.numpy import load_file

    config = json.loads((model_dir / "config.json").read_text())
    tensors = {k.removeprefix("model."): v
               for k, v in load_file(model_dir / "model.safetensors").items()}
    write_tensors(path, {"graphemes": config["grapheme_chars"],
                         "phonemes": config["phoneme_chars"]}, tensors,
                  # int8 changes one made-up name in fifty.
                  quantize=False)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--nano", type=pathlib.Path, required=True)
    ap.add_argument("--out", type=pathlib.Path,
                    default=pathlib.Path(__file__).parent.parent / "assets/voice")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    import misaki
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

    data = pathlib.Path(misaki.__file__).parent / "data"
    write_lexicon(args.out / "gold.txt", json.loads((data / "us_gold.json").read_text()))
    write_lexicon(args.out / "silver.txt", json.loads((data / "us_silver.json").read_text()))
    write_lexicon(args.out / "cmu.txt",
                  json.loads((args.nano / "g2p/cmu_misaki_us.json").read_text()))
    export_tagger(args.out / "tagger.bin")
    export_speller(args.out / "speller.bin", args.nano / "g2p/g2p_bart_en_us")
    for f in sorted(args.out.iterdir()):
        print(f"{f.stat().st_size / 1e6:7.2f} MB  {f.name}")


if __name__ == "__main__":
    main()
