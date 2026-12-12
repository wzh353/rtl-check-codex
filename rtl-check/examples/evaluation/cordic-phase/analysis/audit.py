"""Compile and exercise phase_vector.sv with Icarus, then check observed outputs.

Usage with Python 3.10+, iverilog and vvp on PATH:
  python -B audit.py --out evidence --mutations

The output directory must be new. Mutations are optional and source-specific.
The observer sees only ports. Neither numerical reference uses a CORDIC model.
"""
import argparse
import csv
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess

from vectors import check_decimal, reference, w8_all, w12_boundaries, wrap

BASE = Path(__file__).resolve().parent
RAW = "index accepted_ns sampled_ns transfer_ns x y defined phase_bits".split()
FIELDS = ("case width index accepted_ns sampled_ns transfer_ns x y expected_defined "
          "actual_defined ideal_codes half_distance expected_phase actual_phase "
          "linear_delta signed_circular_delta exact_required result").split()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_rows(path, header, rows):
    with path.open("w", encoding="ascii", newline="") as dest:
        writer = csv.writer(dest, delimiter="\t", lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)


def mutate(src, tag):
    edits = {
        "guard": [("WIDTH + FRAC + 2", "WIDTH + FRAC + 1"),
                  ("{{2{x_in", "{{1{x_in"), ("{{2{y_in", "{{1{y_in")],
        "trunc": [("next_angle + 25'sd2048", "next_angle")],
    }
    for old, new in edits[tag]:
        if src.count(old) != 1:
            raise RuntimeError(f"Cannot locate the {tag} mutation uniquely in the given source")
        src = src.replace(old, new)
    return src


def observe(folder, width, vectors, source, mutant):
    folder.mkdir()
    if mutant:
        src = mutate(source.read_text(encoding="utf-8"), folder.name)
        source = folder / "mutant.sv"
        source.write_text(src, encoding="utf-8", newline="\n")
    (folder/"vectors.txt").write_text(
        "".join(f"{x} {y}\n" for x,y in vectors), encoding="ascii", newline="\n")
    def local(path):
        try:
            return os.path.relpath(path, folder)
        except ValueError:  # Windows, source on another drive
            return str(path)
    commands = [
        ["iverilog", "-g2012", "-s", "observe", f"-Pobserve.WIDTH={width}",
         "-o", "observed.vvp", local(source), local(BASE/"observe.sv")],
        ["vvp", "observed.vvp"],
    ]
    with (folder/"sim.log").open("w", encoding="utf-8") as log:
        for args in commands:
            process = subprocess.run(args, cwd=folder, text=True, encoding="utf-8",
                                     errors="replace", stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, timeout=180)
            log.write(process.stdout)
            if process.returncode:
                raise RuntimeError(f"{args[0]} failed in {folder}. See sim.log")
    marker = f"OBSERVED width={width} rows={len(vectors)}"
    if process.stdout.splitlines().count(marker) != 1:
        raise ValueError(f"Missing unique terminal marker {marker!r}")
    return digest(source)


def analyze(folder, width, vectors, src_hash):
    name = folder.name
    counts = Counter()
    hist = Counter()
    closest, worst = None, None
    highlights = {}
    limit = 1 << (width-1)
    picks = [(0,0),(-limit,0),(0,-limit),(-limit,-limit),(-limit,1),
             (-limit,-1),(79,-2),(79,2),(-1303,1),(-1304,1),(-1304,-1),
             (-1341,1),(-1342,1),(1977,1102),(1102,1977)]
    accepted = 25
    path = folder / "observed.tsv"
    with path.open(encoding="ascii", newline="") as src, \
            (folder/"comparison.tsv").open("w", encoding="ascii", newline="") as dest:
        rows = csv.reader(src, delimiter="\t")
        if next(rows, None) != RAW:
            raise ValueError(f"Invalid waveform log header in {path}")
        writer = csv.writer(dest, delimiter="\t", lineterminator="\n")
        writer.writerow(FIELDS)
        for i, ((x, y), row) in enumerate(zip(vectors, rows, strict=True)):
            stall = i % 16 if i % 16 < 4 else 0
            transferred = accepted + 170 + 10*stall
            exp = [i, accepted, accepted+161, transferred, x, y]
            if len(row) != len(RAW) or list(map(int,row[:6])) != exp:
                raise ValueError(f"{name} transaction {i}: wrong input or timestamps {row}, expected {exp}")
            accepted = transferred + 10
            defined, bits = row[6:]
            if defined not in ("0","1") or len(bits)!=12 or set(bits)-set("01"):
                raise ValueError(f"{name} transaction {i}: unknown output {row}")
            actual = wrap(int(bits,2))
            valid = int(bool(x or y))
            ideal = reference(x,y)
            expected = wrap(round(ideal))
            distance = abs(ideal % 1 - .5)
            if distance < .01 or (x,y) in picks:
                check_decimal(x,y,ideal)
                counts["decimal_checked"] += 1
            exact = x==0 or y==0 or abs(x)==abs(y)
            diff = actual - expected
            delta = wrap(diff)
            failed = int(defined)!=valid or abs(delta) > (0 if exact else 1)
            counts.update({"samples":1, "exact_required":int(exact),
                           "exact_mismatch":int(exact and delta!=0),
                           "defined_mismatch":int(int(defined)!=valid),
                           "zero_error":int(delta==0), "abs_error_one":int(abs(delta)==1),
                           "abs_error_gt_one":int(abs(delta)>1), "seam_4095":int(abs(diff)==4095),
                           "stalled_outputs":int(stall>0), "failed":int(failed)})
            hist[delta] += 1
            checked = [name,width,*exp,valid,defined,f"{ideal:.12f}",f"{distance:.12f}",
                       expected,actual,diff,delta,int(exact),"FAIL" if failed else "PASS"]
            writer.writerow(checked)
            if (x,y) in picks:
                highlights[(x,y)] = checked
            if closest is None or distance < closest[0]:
                closest = distance, checked
            if worst is None or abs(delta) > worst[0]:
                worst = abs(delta), checked
    for _, item in (closest,worst):
        highlights[(item[6],item[7])] = item
    stats = {"case":name,"width":width,"source_sha256":src_hash,**counts,
             "min_half_distance":closest[0],"max_abs_error":worst[0],
             "signed_error_histogram":dict(sorted(hist.items())),
             "observed_sha256":digest(path),"comparison_sha256":digest(folder/"comparison.tsv"),
             "vectors_sha256":digest(folder/"vectors.txt")}
    return stats, highlights.values()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dut", type=Path, default=BASE.parent/"phase_vector.sv")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--mutations", action="store_true")
    args = parser.parse_args()
    out = args.out.resolve()
    dut = args.dut.resolve(strict=True)
    fingerprint = digest(dut)
    out.mkdir(parents=True, exist_ok=False)
    w8 = w8_all()
    w12, near = w12_boundaries()
    write_rows(out/"octant.tsv", ["cut_code","side","abs_x","abs_y","ideal_codes","half_distance"],
               ((n+.5,"above" if side else "below",hi,lo,
                 f"{check_decimal(hi,lo,reference(hi,lo)):.18f}",f"{distance:.12f}")
                for (n,side), (distance,hi,lo) in sorted(near.items())))
    cases = [("w8",8,w8,False),("w12",12,w12,False)]
    if args.mutations:
        cases.extend([("guard",8,w8,True),("trunc",8,w8,True)])
    with ThreadPoolExecutor(max_workers=4) as pool:
        jobs = [pool.submit(observe, out/name, width, vecs, dut, mutant)
                for name,width,vecs,mutant in cases]
        hashes = [job.result() for job in jobs]
    if digest(dut)!=fingerprint or hashes[:2] != [fingerprint]*2:
        raise RuntimeError("Original RTL changed during execution")
    results, selected, unexpected = [], [], []
    for (name,width,vecs,mutant),source_hash in zip(cases,hashes,strict=True):
        stats, rows = analyze(out/name,width,vecs,source_hash)
        results.append(stats)
        selected.extend(rows)
        if bool(stats["failed"]) != mutant:
            unexpected.append(name)
        print(f"{name}: samples={stats['samples']} exact={stats['zero_error']} "
              f"max_error={stats['max_abs_error']} failed={stats['failed']} mutant={mutant}")
    write_rows(out/"highlights.tsv", FIELDS, selected)
    report = {"rtl_sha256":fingerprint,"observer_sha256":digest(BASE/"observe.sv"),
              "reference_sha256":digest(BASE/"vectors.py"),"runner_sha256":digest(Path(__file__)),
              "first_octant_scanned":2047*2048//2,"cut_representatives":len(near),
              "cases":results,"unexpected_outcomes":unexpected}
    (out/"summary.json").write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8",newline="\n")
    if unexpected:
        raise SystemExit(f"Unexpected outcomes in {unexpected}. See {out/'summary.json'}")


if __name__ == "__main__":
    main()
