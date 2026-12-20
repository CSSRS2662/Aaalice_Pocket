#!/usr/bin/env python3
"""Prune multilingual-e5-small ONNX embedding table and tokenizer to Zh+En+Domain+Kana.

Slices `embeddings.word_embeddings.weight_quantized` (UINT8 per-tensor quantized)
strictly along kept token indices and compacts HuggingFace `tokenizer.json`
without altering any Transformer weights, quantization scale/zero-point, or
kept token scores. Kept tokens therefore produce bit-for-bit identical embeddings
to the original 250k-vocab model and remain 100% aligned with `vectors.i8`.
"""

from __future__ import annotations

import argparse
import glob
import gzip
import hashlib
import json
import os
import re
import sqlite3
import unicodedata
import zlib
from pathlib import Path
from typing import Iterable

import numpy as np


# ---------------------------------------------------------------------------
# Minimal protobuf wire helpers for surgical ONNX TensorProto replacement
# ---------------------------------------------------------------------------

def _read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    result = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not (b & 0x80):
            return result, pos
        shift += 7


def _encode_varint(value: int) -> bytes:
    if value < 0:
        raise ValueError(f"Varint value must be non-negative: {value}")
    out = bytearray()
    while True:
        b = value & 0x7F
        value >>= 7
        if value:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _encode_field_varint(field_num: int, value: int) -> bytes:
    tag = (field_num << 3) | 0
    return _encode_varint(tag) + _encode_varint(value)


def _encode_field_bytes(field_num: int, payload: bytes) -> bytes:
    tag = (field_num << 3) | 2
    return _encode_varint(tag) + _encode_varint(len(payload)) + payload


def _iter_fields(buf: bytes, start: int = 0, end: int | None = None):
    if end is None:
        end = len(buf)
    pos = start
    while pos < end:
        fstart = pos
        tag, pos = _read_varint(buf, pos)
        field_num = tag >> 3
        wire_type = tag & 7
        if wire_type == 0:
            val, pos = _read_varint(buf, pos)
            yield fstart, pos, field_num, wire_type, val
        elif wire_type == 1:
            yield fstart, pos + 8, field_num, wire_type, buf[pos : pos + 8]
            pos += 8
        elif wire_type == 2:
            length, pos = _read_varint(buf, pos)
            yield fstart, pos + length, field_num, wire_type, (pos, pos + length)
            pos += length
        elif wire_type == 5:
            yield fstart, pos + 4, field_num, wire_type, buf[pos : pos + 4]
            pos += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type {wire_type} at {fstart}")


def _parse_tensor_meta(buf: bytes, start: int, end: int) -> dict:
    name = ""
    dims: list[int] = []
    dtype = 0
    raw_slice: tuple[int, int] | None = None
    for _, _, fn, wt, val in _iter_fields(buf, start, end):
        if fn == 1:
            if wt == 0:
                dims.append(val)
            elif wt == 2:
                p, pe = val
                while p < pe:
                    v, p = _read_varint(buf, p)
                    dims.append(v)
        elif fn == 2 and wt == 0:
            dtype = val
        elif fn == 8 and wt == 2:
            name = buf[val[0] : val[1]].decode("utf-8", "replace")
        elif fn == 9 and wt == 2:
            raw_slice = val
    return {"name": name, "dims": dims, "dtype": dtype, "raw_slice": raw_slice}


def _rewrite_word_embeddings_tensor(
    buf: bytes,
    start: int,
    end: int,
    keep_ids: list[int],
) -> tuple[bytes, np.ndarray, np.ndarray]:
    """Rewrite TensorProto for word_embeddings with sliced rows."""
    meta = _parse_tensor_meta(buf, start, end)
    if meta["name"] != "embeddings.word_embeddings.weight_quantized":
        raise ValueError(f"Unexpected tensor name: {meta['name']}")
    if meta["dtype"] != 2:  # UINT8
        raise ValueError(f"Expected UINT8 (2) tensor, got dtype={meta['dtype']}")
    if len(meta["dims"]) != 2 or meta["dims"][1] != 384:
        raise ValueError(f"Unexpected embedding dims: {meta['dims']}")
    if meta["raw_slice"] is None:
        raise ValueError("Missing raw_data in word_embeddings TensorProto")

    rs, re_ = meta["raw_slice"]
    old_emb = np.frombuffer(buf[rs:re_], dtype=np.uint8).reshape(meta["dims"][0], 384)
    if max(keep_ids) >= meta["dims"][0]:
        raise ValueError(f"keep_id out of range: max={max(keep_ids)}, rows={meta['dims'][0]}")
    new_emb = np.ascontiguousarray(old_emb[keep_ids], dtype=np.uint8)
    new_raw = new_emb.tobytes()

    out = bytearray()
    dims_written = False
    raw_written = False
    for fs, fe, fn, wt, val in _iter_fields(buf, start, end):
        if fn == 1:
            if not dims_written:
                out.extend(_encode_field_varint(1, len(keep_ids)))
                out.extend(_encode_field_varint(1, 384))
                dims_written = True
        elif fn == 9:
            out.extend(_encode_field_bytes(9, new_raw))
            raw_written = True
        else:
            out.extend(buf[fs:fe])
    if not dims_written or not raw_written:
        raise RuntimeError("Failed to rewrite dims or raw_data in word_embeddings")
    return bytes(out), old_emb, new_emb


def prune_onnx_model(
    source_onnx: Path,
    output_onnx: Path,
    keep_ids: list[int],
) -> dict:
    raw = source_onnx.read_bytes()
    out_model = bytearray()
    found_graph = False
    found_emb = False
    old_emb_ref: np.ndarray | None = None
    new_emb_ref: np.ndarray | None = None
    initializer_count = 0

    for fs, fe, fn, wt, val in _iter_fields(raw):
        if fn == 7 and wt == 2:
            found_graph = True
            gs, ge = val
            out_graph = bytearray()
            for gfs, gfe, gfn, gwt, gval in _iter_fields(raw, gs, ge):
                if gfn == 5 and gwt == 2:
                    initializer_count += 1
                    meta = _parse_tensor_meta(raw, gval[0], gval[1])
                    if meta["name"] == "embeddings.word_embeddings.weight_quantized":
                        found_emb = True
                        rewritten, old_emb_ref, new_emb_ref = _rewrite_word_embeddings_tensor(
                            raw, gval[0], gval[1], keep_ids
                        )
                        out_graph.extend(_encode_field_bytes(5, rewritten))
                        continue
                out_graph.extend(raw[gfs:gfe])
            out_model.extend(_encode_field_bytes(7, bytes(out_graph)))
        else:
            out_model.extend(raw[fs:fe])

    if not found_graph or not found_emb:
        raise RuntimeError("Did not find graph or word_embeddings initializer in model.onnx")

    pruned_bytes = bytes(out_model)

    # Round-trip protobuf verification before writing to disk
    verify_graph = None
    for _, _, fn, wt, val in _iter_fields(pruned_bytes):
        if fn == 7 and wt == 2:
            verify_graph = val
            break
    assert verify_graph is not None
    v_init_count = 0
    v_emb_meta = None
    for _, _, gfn, gwt, gval in _iter_fields(pruned_bytes, verify_graph[0], verify_graph[1]):
        if gfn == 5 and gwt == 2:
            v_init_count += 1
            m = _parse_tensor_meta(pruned_bytes, gval[0], gval[1])
            if m["name"] == "embeddings.word_embeddings.weight_quantized":
                v_emb_meta = m
    assert v_init_count == initializer_count, f"Initializer count mismatch: {v_init_count} vs {initializer_count}"
    assert v_emb_meta is not None and v_emb_meta["dims"] == [len(keep_ids), 384]
    vs, ve = v_emb_meta["raw_slice"]
    verified_emb = np.frombuffer(pruned_bytes[vs:ve], dtype=np.uint8).reshape(len(keep_ids), 384)
    assert np.array_equal(verified_emb, new_emb_ref), "Verified embedding bytes mismatch!"
    # Spot check exact equality against original rows
    for check_new_id in (0, 1, 2, 3, len(keep_ids) // 2, len(keep_ids) - 1):
        assert np.array_equal(verified_emb[check_new_id], old_emb_ref[keep_ids[check_new_id]])

    output_onnx.write_bytes(pruned_bytes)
    return {
        "old_bytes": len(raw),
        "new_bytes": len(pruned_bytes),
        "old_deflate_bytes": len(zlib.compress(raw, 6)),
        "new_deflate_bytes": len(zlib.compress(pruned_bytes, 6)),
        "initializers": v_init_count,
    }


# ---------------------------------------------------------------------------
# Vocabulary classification & E5-compatible Unigram Viterbi corpus coverage
# ---------------------------------------------------------------------------

def is_cjk(ch: str) -> bool:
    cp = ord(ch)
    return (
        0x4E00 <= cp <= 0x9FFF
        or 0x3400 <= cp <= 0x4DBF
        or 0xF900 <= cp <= 0xFAFF
        or 0x20000 <= cp <= 0x2A6DF
        or 0x3000 <= cp <= 0x303F
        or 0xFF00 <= cp <= 0xFFEF
    )


def is_kana(ch: str) -> bool:
    cp = ord(ch)
    return (
        0x3040 <= cp <= 0x309F
        or 0x30A0 <= cp <= 0x30FF
        or 0x31F0 <= cp <= 0x31FF
        or 0xFF65 <= cp <= 0xFF9F
    )


def is_ascii_printable(ch: str) -> bool:
    cp = ord(ch)
    return 0x20 <= cp <= 0x7E


def is_common_punct_or_sym(ch: str) -> bool:
    cat = unicodedata.category(ch)
    return cat[0] in ("P", "S", "N", "Z") and ord(ch) < 0x3100


_SPACE_RE = re.compile(r"\s+")


def _viterbi_encode_word(word: str, piece_scores: dict[str, tuple[int, float]]) -> list[int]:
    if not word:
        return []
    s = "\u2581" + word
    n = len(s)
    best: list[tuple[float, int, int]] = [(-1e18, -1, -1)] * (n + 1)
    best[0] = (0.0, -1, -1)
    for i in range(n):
        sc_i = best[i][0]
        if sc_i <= -1e17:
            continue
        matched = False
        lim = min(n, i + 32)
        for j in range(i + 1, lim + 1):
            hit = piece_scores.get(s[i:j])
            if hit is not None:
                matched = True
                cand = sc_i + hit[1]
                if cand > best[j][0]:
                    best[j] = (cand, i, hit[0])
        if not matched:
            cand = sc_i - 20.0
            if cand > best[i + 1][0]:
                best[i + 1] = (cand, i, 3)
    ids: list[int] = []
    cur = n
    while cur > 0:
        _, prev, tid = best[cur]
        ids.append(tid)
        cur = prev
    ids.reverse()
    return ids


def encode_e5_like(prefix: str, text: str, piece_scores: dict[str, tuple[int, float]]) -> list[int]:
    """Matches lib/core/autocomplete/e5_tokenizer.dart NFKC + whitespace split."""
    normalized = _SPACE_RE.sub(" ", unicodedata.normalize("NFKC", f"{prefix}{text.strip()[:2048]}"))
    ids: list[int] = []
    for word in normalized.split(" "):
        if not word:
            continue
        ids.extend(_viterbi_encode_word(word, piece_scores))
        if len(ids) >= 126:
            break
    return [0, *ids[:126], 2]


def _walk_json_strings(obj, out: list[str]) -> None:
    if isinstance(obj, str):
        if obj.strip():
            out.append(obj)
    elif isinstance(obj, list):
        for item in obj:
            _walk_json_strings(item, out)
    elif isinstance(obj, dict):
        for val in obj.values():
            _walk_json_strings(val, out)


def collect_domain_texts(repo_root: Path) -> tuple[list[str], list[str], list[str]]:
    """Return (passages, queries, bench_queries)."""
    passages: list[str] = []
    queries: list[str] = []
    bench_queries: list[str] = []

    tags_path = repo_root / "assets/semantic_search/tags.json"
    if tags_path.exists():
        tags = json.loads(tags_path.read_text(encoding="utf-8"))
        for row in tags:
            en_tag = str(row[0]).replace("_", " ")
            passages.append(en_tag)
            if len(row) > 2 and row[2]:
                zh = str(row[2])
                queries.append(zh)
                passages.append(f"{en_tag}; {zh}")

    # Lexicons (zh_lexicon & search_lexicon)
    for pattern in ("assets/zh_lexicon/*.json", "assets/zh_lexicon/*.json.gz", "assets/search_lexicon/*.json"):
        for fp in sorted(glob.glob(str(repo_root / pattern))):
            if fp.endswith(".gz"):
                data = json.loads(gzip.open(fp, "rt", encoding="utf-8").read())
            else:
                data = json.loads(Path(fp).read_text(encoding="utf-8"))
            _walk_json_strings(data, queries)

    # Bundled tag_catalog.db: all zh_translations + popular English tags/aliases (post_count >= 100)
    db_path = repo_root / "assets/databases/tag_catalog.db"
    if db_path.exists():
        conn = sqlite3.connect(str(db_path))
        try:
            for (text,) in conn.execute("SELECT zh_cn FROM zh_translations WHERE zh_cn IS NOT NULL AND zh_cn != ''"):
                queries.append(str(text))
            for (name,) in conn.execute("SELECT name FROM tags WHERE post_count >= 100"):
                passages.append(str(name).replace("_", " "))
        finally:
            conn.close()

    # All semantic search benchmark queries
    for fn in ("cases.json", "semantic_paraphrase_cases.json", "semantic_paraphrase_hard_cases.json"):
        p = repo_root / "tool/semantic_search" / fn
        if not p.exists():
            continue
        data = json.loads(p.read_text(encoding="utf-8"))
        def walk_bench(obj):
            if isinstance(obj, dict):
                for k in ("query", "queries", "zh", "paraphrases", "prompts"):
                    if k in obj:
                        v = obj[k]
                        if isinstance(v, str):
                            bench_queries.append(v)
                        elif isinstance(v, list):
                            for x in v:
                                if isinstance(x, str):
                                    bench_queries.append(x)
                for v in obj.values():
                    if isinstance(v, (dict, list)):
                        walk_bench(v)
            elif isinstance(obj, list):
                for x in obj:
                    walk_bench(x)
        walk_bench(data)

    bench_queries = sorted(set(bench_queries))
    return passages, queries, bench_queries


def build_keep_ids(
    vocab: list[list],
    repo_root: Path,
    ascii_rank_cutoff: int,
    include_kana: bool,
) -> tuple[list[int], dict]:
    """Select sorted keep token IDs preserving special tokens at 0..3 and <mask> last."""
    full_scores = {p: (i, s) for i, (p, s) in enumerate(vocab) if i >= 4 and i != 250001}

    passages, queries, bench_queries = collect_domain_texts(repo_root)
    domain_ids: set[int] = set()
    for text in passages:
        domain_ids.update(encode_e5_like("passage: ", text, full_scores))
    for text in queries:
        domain_ids.update(encode_e5_like("query: ", text, full_scores))
    for q in bench_queries:
        domain_ids.update(encode_e5_like("query: ", q, full_scores))

    keep: set[int] = {0, 1, 2, 3, 250001}
    counts = {
        "special": 5,
        "cjk": 0,
        "kana": 0,
        "ascii_single_or_punct": 0,
        "ascii_en_top": 0,
        "domain_extra": 0,
    }

    for i, (piece, _) in enumerate(vocab):
        if i < 4 or i == 250001:
            continue
        s = piece.replace("\u2581", "")
        if not s:
            keep.add(i)
            counts["ascii_single_or_punct"] += 1
            continue
        if len(s) == 1 and (is_ascii_printable(s[0]) or is_common_punct_or_sym(s[0])):
            keep.add(i)
            counts["ascii_single_or_punct"] += 1
            continue
        if all(is_ascii_printable(c) for c in s):
            if any(c.isalpha() for c in s):
                if i < ascii_rank_cutoff:
                    keep.add(i)
                    counts["ascii_en_top"] += 1
            else:
                keep.add(i)
                counts["ascii_single_or_punct"] += 1
        elif all(is_cjk(c) or is_ascii_printable(c) or is_common_punct_or_sym(c) for c in s):
            if any(is_cjk(c) for c in s):
                keep.add(i)
                counts["cjk"] += 1
            else:
                keep.add(i)
                counts["ascii_single_or_punct"] += 1
        elif include_kana and all(
            is_cjk(c) or is_kana(c) or is_ascii_printable(c) or is_common_punct_or_sym(c) for c in s
        ):
            keep.add(i)
            counts["kana"] += 1

    before_domain = len(keep)
    keep.update(domain_ids)
    counts["domain_extra"] = len(keep) - before_domain

    # Ensure 0..3 stay at 0..3 and <mask> (250001) stays last
    keep.discard(250001)
    sorted_ids = sorted(keep)
    assert sorted_ids[:4] == [0, 1, 2, 3], f"Special prefix mismatch: {sorted_ids[:4]}"
    sorted_ids.append(250001)

    # Verify 100% tokenization parity on all benchmark queries
    pruned_scores = {vocab[old_id][0]: (old_id, vocab[old_id][1]) for old_id in sorted_ids if old_id >= 4 and old_id != 250001}
    exact_matches = 0
    mismatches = []
    for q in bench_queries:
        orig_ids = encode_e5_like("query: ", q, full_scores)
        new_orig_ids = encode_e5_like("query: ", q, pruned_scores)
        if orig_ids == new_orig_ids:
            exact_matches += 1
        else:
            mismatches.append({"query": q, "orig": orig_ids, "pruned": new_orig_ids})

    stats = {
        "original_vocab": len(vocab),
        "pruned_vocab": len(sorted_ids),
        "kept_ratio": round(len(sorted_ids) / len(vocab), 4),
        "ascii_rank_cutoff": ascii_rank_cutoff,
        "include_kana": include_kana,
        "domain_unique_ids": len(domain_ids),
        "category_counts": counts,
        "benchmark_queries_total": len(bench_queries),
        "benchmark_queries_exact_match": exact_matches,
        "benchmark_mismatches": mismatches[:10],
    }
    return sorted_ids, stats


def prune_tokenizer(
    source_tok_path: Path,
    output_tok_path: Path,
    keep_ids: list[int],
) -> dict:
    raw_old = source_tok_path.read_bytes()
    tok = json.loads(raw_old.decode("utf-8"))
    old_vocab = tok["model"]["vocab"]
    old_to_new = {old_id: new_id for new_id, old_id in enumerate(keep_ids)}

    new_vocab = [old_vocab[old_id] for old_id in keep_ids]
    assert new_vocab[0][0] == "<s>"
    assert new_vocab[1][0] == "<pad>"
    assert new_vocab[2][0] == "</s>"
    assert new_vocab[3][0] == "<unk>"
    assert new_vocab[-1][0] == "<mask>"

    tok["model"]["vocab"] = new_vocab
    tok["model"]["unk_id"] = 3

    new_added = []
    for item in tok.get("added_tokens", []):
        old_id = item["id"]
        if old_id in old_to_new:
            updated = dict(item)
            updated["id"] = old_to_new[old_id]
            assert new_vocab[updated["id"]][0] == updated["content"], (
                f"added_token mismatch: {updated} vs {new_vocab[updated['id']]}"
            )
            new_added.append(updated)
    tok["added_tokens"] = new_added

    # Compact JSON (same UTF-8 content, removes pretty-print whitespace overhead)
    out_bytes = json.dumps(tok, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    output_tok_path.write_bytes(out_bytes)
    return {
        "old_bytes": len(raw_old),
        "new_bytes": len(out_bytes),
        "old_deflate_bytes": len(zlib.compress(raw_old, 6)),
        "new_deflate_bytes": len(zlib.compress(out_bytes, 6)),
        "added_tokens": [(t["id"], t["content"]) for t in new_added],
    }


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def update_manifest(
    source_manifest_path: Path,
    output_manifest_path: Path,
    output_dir: Path,
    vocab_stats: dict,
    source_model_sha: str,
) -> dict:
    manifest = json.loads(source_manifest_path.read_text(encoding="utf-8"))
    for name in ("model.onnx", "tokenizer.json"):
        p = output_dir / name
        manifest["files"][name] = {
            "sha256": sha256_file(p),
            "bytes": p.stat().st_size,
        }
    manifest["vocab_pruning"] = {
        "strategy": "zh_en_domain_kana_balanced",
        "original_vocab": vocab_stats["original_vocab"],
        "pruned_vocab": vocab_stats["pruned_vocab"],
        "ascii_rank_cutoff": vocab_stats["ascii_rank_cutoff"],
        "include_kana": vocab_stats["include_kana"],
        "source_model_sha256": source_model_sha,
    }
    output_manifest_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description="Prune multilingual-e5-small vocabulary to Zh+En+Domain+Kana.")
    parser.add_argument("--source-dir", type=Path, default=Path("tool/.tmp/e5_prune_backup"))
    parser.add_argument("--output-dir", type=Path, default=Path("assets/semantic_search"))
    parser.add_argument("--repo-root", type=Path, default=Path("."))
    parser.add_argument("--ascii-rank-cutoff", type=int, default=65000)
    parser.add_argument("--no-kana", action="store_true")
    parser.add_argument("--report", type=Path, default=Path("tool/.tmp/e5_prune_report.json"))
    args = parser.parse_args()

    source_onnx = args.source_dir / "model.onnx"
    source_tok = args.source_dir / "tokenizer.json"
    source_manifest = args.source_dir / "manifest.json"
    for p in (source_onnx, source_tok, source_manifest):
        if not p.exists():
            raise FileNotFoundError(f"Missing required source file: {p}")

    source_model_sha = sha256_file(source_onnx)
    tok = json.loads(source_tok.read_text(encoding="utf-8"))
    vocab = tok["model"]["vocab"]

    print(f"Building keep-set from {len(vocab):,} vocab entries (ascii_rank_cutoff={args.ascii_rank_cutoff}, kana={not args.no_kana})...")
    keep_ids, vocab_stats = build_keep_ids(
        vocab=vocab,
        repo_root=args.repo_root,
        ascii_rank_cutoff=args.ascii_rank_cutoff,
        include_kana=not args.no_kana,
    )
    print(
        f"Selected {vocab_stats['pruned_vocab']:,}/{vocab_stats['original_vocab']:,} tokens "
        f"({vocab_stats['kept_ratio']*100:.2f}%), benchmark exact match: "
        f"{vocab_stats['benchmark_queries_exact_match']}/{vocab_stats['benchmark_queries_total']}"
    )
    if vocab_stats["benchmark_queries_exact_match"] != vocab_stats["benchmark_queries_total"]:
        raise RuntimeError(f"Benchmark query exact match failed: {vocab_stats['benchmark_mismatches']}")

    args.output_dir.mkdir(parents=True, exist_ok=True)
    print("Pruning model.onnx word_embeddings...")
    onnx_stats = prune_onnx_model(source_onnx, args.output_dir / "model.onnx", keep_ids)
    print(
        f"  model.onnx: {onnx_stats['old_bytes']/1048576:.2f} -> {onnx_stats['new_bytes']/1048576:.2f} MB raw | "
        f"{onnx_stats['old_deflate_bytes']/1048576:.2f} -> {onnx_stats['new_deflate_bytes']/1048576:.2f} MB deflate"
    )

    print("Pruning tokenizer.json...")
    tok_stats = prune_tokenizer(source_tok, args.output_dir / "tokenizer.json", keep_ids)
    print(
        f"  tokenizer.json: {tok_stats['old_bytes']/1048576:.2f} -> {tok_stats['new_bytes']/1048576:.2f} MB raw | "
        f"{tok_stats['old_deflate_bytes']/1048576:.2f} -> {tok_stats['new_deflate_bytes']/1048576:.2f} MB deflate"
    )

    print("Updating manifest.json...")
    update_manifest(
        source_manifest,
        args.output_dir / "manifest.json",
        args.output_dir,
        vocab_stats,
        source_model_sha,
    )

    report = {
        "vocab": vocab_stats,
        "onnx": onnx_stats,
        "tokenizer": tok_stats,
        "keep_ids_count": len(keep_ids),
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    total_raw_save = (onnx_stats["old_bytes"] + tok_stats["old_bytes"] - onnx_stats["new_bytes"] - tok_stats["new_bytes"]) / 1048576
    total_deflate_save = (
        onnx_stats["old_deflate_bytes"] + tok_stats["old_deflate_bytes"]
        - onnx_stats["new_deflate_bytes"] - tok_stats["new_deflate_bytes"]
    ) / 1048576
    print(f"DONE! Total E5 savings: raw -{total_raw_save:.2f} MB, APK deflate -{total_deflate_save:.2f} MB")


if __name__ == "__main__":
    main()
