"""Audit real DIV/REM transactions with exact Python integers.

Python 3.10+, iverilog and vvp on PATH. From the example directory:
    python -B analysis/audit.py --out new-directory
The two intentionally naive quotient estimates are diagnostics only.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
from itertools import product
import json
from pathlib import Path
import random
import subprocess

HERE = Path(__file__).resolve().parent
WIDTHS = (2, 5, 7, 32, 64)
SEED = 0xD17E2026
RAW = ("index accepted_ns first_valid_ns transfer_ns signed_mode dividend_bits "
       "divisor_bits quotient_bits remainder_bits").split()
FIELDS = ("width index accepted_ns first_valid_ns transfer_ns signed_mode dividend divisor "
          "kind expected_q expected_r actual_q actual_r floor_q float_q result").split()


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def decode(raw, width, signed):
    return raw - (1 << width) if signed and raw >= 1 << (width - 1) else raw


def reference(a, b, signed, width):
    if b == 0:
        return "divide_by_zero", -1 if signed else (1 << width) - 1, a
    if signed and a == -(1 << (width - 1)) and b == -1:
        return "overflow", a, 0
    q, r = divmod(abs(a), abs(b))
    return "normal", -q if (a < 0) != (b < 0) else q, -r if a < 0 else r


def vectors(width):
    """Use each wide operand pair in both modes, in the same order."""
    if width <= 7:
        yield from product((0, 1), range(1 << width), range(1 << width))
        return
    sign = 1 << (width - 1)
    mask = 2 * sign - 1
    points = {0, 1, 2, 3, 7, sign - 1, sign, sign + 1, mask - 1, mask}
    if width == 64:
        points.update((1 << 53) + i for i in (-1, 0, 1, 2, 3))
    points.update(-x & mask for x in tuple(points))
    pairs = dict.fromkeys(product(sorted(points), repeat=2))
    # Exercise exact multiples and their immediate neighbors at each magnitude.
    for d in sorted(points - {0}):
        for limit in (sign - 1, mask):
            m = (limit // d) * d
            for delta in (-1, 0, 1):
                if 0 <= m + delta <= limit:
                    pairs[m + delta, d] = None
    rng = random.Random(SEED + width)
    for _ in range(2048):
        a = rng.getrandbits(width)
        b = rng.getrandbits(width)
        pairs[a, b] = None
        pairs[a, b & 255] = None
    for a, b in pairs:
        yield 0, a, b
        yield 1, a, b


def simulate(out, width):
    folder = out / f"w{width}"
    folder.mkdir()
    inputs = list(vectors(width))
    (folder / "vectors.txt").write_text(
        "".join(f"{s} {a:0{width}b} {b:0{width}b}\n" for s, a, b in inputs),
        encoding="ascii", newline="\n")
    commands = [
        ["iverilog", "-g2012", "-s", "observe", f"-Pobserve.WIDTH={width}",
         "-o", "observed.vvp", "../inputs/divrem.sv", "../inputs/analysis/observe.sv"],
        ["vvp", "observed.vvp"],
    ]
    log = folder / "sim.log"
    with log.open("w", encoding="utf-8") as dest:
        for args in commands:
            run = subprocess.run(args, cwd=folder, text=True, encoding="utf-8", errors="replace",
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
            dest.write(run.stdout)
            if run.returncode:
                detail = run.stdout.strip().splitlines()[:2]
                raise RuntimeError(f"{args[0]} failed. {' '.join(detail)} See {log}")
    marker = f"DIV_OBSERVED width={width} rows={len(inputs)}"
    if run.stdout.splitlines().count(marker) != 1:
        raise ValueError(f"Missing unique completion marker. See {log}")
    return inputs


def table(dest):
    writer = csv.writer(dest, delimiter="\t", lineterminator="\n")
    writer.writerow(FIELDS)
    return writer


def check(out, width, inputs, highlights):
    folder = out / f"w{width}"
    counts = Counter()
    selected = set()
    accepted = 25
    with (folder / "observed.tsv").open(encoding="ascii", newline="") as src, \
            (folder / "comparison.tsv").open("w", encoding="ascii", newline="") as dest:
        rows = csv.reader(src, delimiter="\t")
        if next(rows, None) != RAW:
            raise ValueError(f"Unexpected observation format for width {width}")
        writer = table(dest)
        for i, ((signed, a_raw, b_raw), row) in enumerate(zip(inputs, rows, strict=True)):
            stall = i % 9 if i % 9 <= 3 else 0
            first = accepted + (width + 1) * 10
            transfer = first + stall * 10
            prefix = [i, accepted, first, transfer, signed]
            expected = [*map(str, prefix), f"{a_raw:0{width}b}", f"{b_raw:0{width}b}"]
            if len(row) != len(RAW) or row[:7] != expected:
                raise ValueError(f"Unexpected input or timestamp w{width} #{i}: {row} vs {expected}")
            accepted = transfer + 10
            a, b = (decode(int(bits, 2), width, signed) for bits in row[5:7])
            kind, q, r = reference(a, b, signed, width)
            actual = []
            for bits in row[7:]:
                if len(bits) != width or set(bits) - set("01xzXZ"):
                    raise ValueError(f"Malformed output w{width} #{i}: {bits!r}")
                actual.append(bits if set(bits) - set("01") else decode(int(bits, 2), width, signed))
            failed = actual != [q, r]
            normal = kind == "normal"
            floor_q, float_q = (a // b, int(a / b)) if normal else ("", "")
            floor_wrong = normal and floor_q != q
            float_wrong = normal and float_q != q
            counts.update(samples=1, signed=signed, normal=int(normal),
                          divide_by_zero=int(b == 0), overflow=int(kind == "overflow"),
                          stalled=int(stall != 0), floor_q_errors=int(floor_wrong),
                          float_q_errors=int(float_wrong),
                          agreed_wrong_q=int(floor_wrong and floor_q == float_q),
                          failed=int(failed),
                          unknown=int(any(isinstance(v, str) for v in actual)))
            result = [width, *prefix, a, b, kind, q, r, *actual, floor_q, float_q,
                      "FAIL" if failed else "PASS"]
            writer.writerow(result)
            tag = (signed, kind, floor_wrong, float_wrong, failed)
            if tag not in selected or (a, b) in {
                (-7, 3), (7, -3), (-7, -3), (-7, 0), (2**53 + 1, 1), (2**64 - 1, 2)
            }:
                highlights.writerow(result)
                selected.add(tag)
    return {"width": width, "exhaustive": width <= 7,
            "seed": None if width <= 7 else SEED + width, **counts,
            "sha256": {name: sha(folder / name)
                       for name in ("vectors.txt", "observed.tsv", "comparison.tsv")}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--dut", type=Path, default=HERE.parent / "divrem.sv")
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    sources = {"divrem.sv": args.dut, "analysis/observe.sv": HERE / "observe.sv",
               "analysis/audit.py": Path(__file__)}
    snapshot = out / "inputs"
    (snapshot / "analysis").mkdir(parents=True)
    for name, source in sources.items():
        (snapshot / name).write_bytes(source.read_bytes())
    hashes = {name: sha(snapshot / name) for name in sources}
    with ThreadPoolExecutor(max_workers=3) as pool:
        runs = [pool.submit(simulate, out, width) for width in WIDTHS]
    results = []
    with (out / "highlights.tsv").open("w", encoding="ascii", newline="") as dest:
        highlights = table(dest)
        for width, run in zip(WIDTHS, runs, strict=True):
            results.append(check(out, width, run.result(), highlights))
    for name, source in sources.items():
        if hashes[name] != sha(source) or hashes[name] != sha(snapshot / name):
            raise RuntimeError(f"{name} changed during simulation")
    totals = {k: sum(row[k] for row in results) for k in results[0]
              if k not in {"width", "seed", "exhaustive", "sha256"}}
    report = {"rtl_sha256": hashes["divrem.sv"], "observer_sha256": hashes["analysis/observe.sv"],
              "runner_sha256": hashes["analysis/audit.py"], "highlights_sha256": sha(out / "highlights.tsv"),
              "naive_scope": "Unmasked quotient for normal cases only, excluding zero divisor and signed overflow.",
              "cases": results, "totals": totals}
    summary = out / "summary.json"
    summary.write_text(json.dumps(report, indent=2) + "\n", encoding="ascii", newline="\n")
    print(json.dumps(totals))
    if totals["failed"]:
        raise SystemExit(f"DIV/REM mismatches recorded in {summary}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
        raise SystemExit(str(exc)) from exc
