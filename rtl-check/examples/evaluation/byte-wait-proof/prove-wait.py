"""Check the byte-divrem wrapper's arbitrary-state wait step (Python 3.10+)."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
PROPERTIES = ('rx_hold', 'tx_hold', 'reset_ok', 'protocol_ok', 'was_correct')
COVERS = ('was_gap', 'was_stall', 'was_reset')
SCRIPT = """read_verilog -sv divrem.sv stream_divrem.sv
hierarchy -check -top stream_divrem
proc
expose stream_divrem/w:state stream_divrem/w:pos stream_divrem/w:mode stream_divrem/w:frame
read_verilog -sv wait-proof.sv
prep -flatten -top wait_proof
check -assert
write_json model.json
"""
# Require representative wait and reset transitions. These existential queries
# do not constrain the proof itself. No initial values, reset schedule or
# bounds on the peer are imposed on that final universal transition check.
for signal in COVERS:
    SCRIPT += f"sat -seq 2 -set-at 1 legal 1 -set-at 2 {signal} 1 -set-at 2 rst 0 -show-ports\n"
PROVE = " ".join(f"-prove {s} 1" for s in PROPERTIES)
QUERIES = {
    "edge": PROVE,
    "reset_base": "-set-at 1 rst 1 -prove legal 1",
    "inductive_step": "-set-at 1 legal 1 -prove legal 1",
    "reset_properties": "-set-at 1 rst 1 " + PROVE,
    "legal_properties": "-set-at 1 legal 1 " + PROVE,
}
for label, query in QUERIES.items():
    SCRIPT += f"log BEGIN_{label}\nsat -seq 2 -prove-skip 1 {query} -show-ports -dump_json {label}.json\n"


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def check_model(path):
    top = json.loads(path.read_text(encoding="utf-8"))["modules"]["wait_proof"]
    clock = top["ports"]["clk"]["bits"]
    for name, width in (("state", 2), ("pos", 5), ("mode", 1), ("frame", 128)):
        bits = top["netnames"]["dut." + name]["bits"]
        if len(bits) != width or bits != top["ports"][name]["bits"]:
            raise ValueError(f"Unverified probe connection: {name}")
    for net in top["netnames"].values():
        if "init" in net.get("attributes", {}):
            raise ValueError("Initialized state can restrict the first SAT step")
    for cell in top["cells"].values():
        kind = cell["type"]
        for port, bits in cell["connections"].items():
            if clock[0] in bits and not (kind == "$dff" and port == "CLK"):
                raise ValueError("Clock used as data or unsupported clocking")
        if "ff" in kind or "latch" in kind or "mem" in kind:
            if (kind != "$dff" or cell["connections"]["CLK"] != clock
                    or int(cell["parameters"]["CLK_POLARITY"], 2) != 1):
                raise ValueError("Requires a single positive-edge clock and synchronous registers")


def check_query(lab, label, transcript):
    marker = f"\nBEGIN_{label}\n"
    if transcript.count(marker) != 1:
        raise ValueError(f"Missing or duplicate {label} query")
    lines = transcript.split(marker)[1].split("\nBEGIN_", 1)[0].splitlines()
    passed = 'SAT proof finished - no model found: SUCCESS!'
    failed = 'SAT proof finished - model found: FAIL!'
    edge = lab / f'{label}.json'
    if lines.count(passed) + lines.count(failed) != 1 or edge.exists() != (failed in lines):
        raise ValueError(f"Missing or conflicting proof result for {label}")
    violated = []
    if failed in lines:
        table = "\n".join(lines[lines.index(failed)+1:])
        targets = ('legal',) if label in ('reset_base', 'inductive_step') else PROPERTIES
        for p in targets:
            values = re.findall(r'(?m)^\s*2\s+\\' + p + r'\s+([01])\s', table)
            if len(values) != 1:
                raise ValueError("Incomplete transition witness")
            if values == ['0']:
                violated.append(p)
        if not violated:
            raise ValueError("Expected at least one violated property")
    return dict(proved=not violated, violated=violated,
                counterexampleSha256=digest(edge) if violated else None)


def prove(args):
    exe = shutil.which(args.yosys)
    if not exe:
        raise ValueError("Yosys executable not found")
    lab = args.out.resolve()
    rtl = args.rtl.resolve(strict=True)
    if lab == rtl or rtl in lab.parents or lab == HERE or HERE in lab.parents:
        raise ValueError("Use a new output directory outside the input and proof directories")
    sources = [rtl / 'divrem.sv', rtl / 'stream_divrem.sv', HERE / 'wait-proof.sv']
    hashes = {p.name: digest(p) for p in sources}
    lab.mkdir(parents=True, exist_ok=False)
    for src in sources:
        shutil.copyfile(src, lab / src.name)
    script = lab / 'prove.ys'
    script.write_text(SCRIPT, encoding='utf-8')
    log = lab / 'yosys.log'
    with log.open('wb') as stream:
        proc = subprocess.run([str(Path(exe).resolve()), '-Q', '-T', '-s', script.name],
                              cwd=lab, timeout=150, stdout=stream, stderr=subprocess.STDOUT)
    if proc.returncode:
        raise ValueError(f"Yosys failed. Inspect {log}")
    for src in sources:
        if digest(src) != hashes[src.name] or digest(lab / src.name) != hashes[src.name]:
            raise ValueError("Proof input changed")
    check_model(lab / 'model.json')
    transcript = log.read_text(encoding='utf-8', errors='replace')
    if re.search(r"(?m)^Warning: Resizing cell port", transcript):
        raise ValueError("Port size mismatch")
    lines = transcript.splitlines()
    if lines.count('SAT solving finished - model found:') != len(COVERS):
        raise ValueError("A required transition witness is missing")
    checks = {label: check_query(lab, label, transcript) for label in QUERIES}
    universal = checks.pop('edge')
    violated = universal['violated']
    # The range is only an overapproximation. Its counterexamples may be
    # unreachable. Keep the unrestricted witness and exit code intact.
    inductive = all(item['proved'] for item in checks.values())
    after_reset = dict(status='proved' if inductive or not violated else 'unresolved',
                       invariant="RX: pos<=16, TX: pos<=15, otherwise pos==0",
                       inductionSucceeded=inductive, checks=checks)
    result = dict(status='counterexample' if violated else 'proved', violated=violated,
                  scope='arbitrary two-state register values, one rising edge',
                  properties=PROPERTIES, witnesses=COVERS, inputs=hashes,
                  scriptSha256=digest(script), logSha256=digest(log),
                  counterexampleSha256=universal['counterexampleSha256'], afterReset=after_reset)
    (lab / 'proof.json').write_text(json.dumps(result, indent=2), encoding='utf-8')
    print(json.dumps(result))
    return int(bool(violated))


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--rtl', type=Path, default=HERE.parent / 'byte-divrem')
    ap.add_argument('--out', type=Path, required=True)
    ap.add_argument('--yosys', default='yosys')
    try:
        sys.exit(prove(ap.parse_args()))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        ap.exit(2, f"Proof unavailable: {exc}\n")
