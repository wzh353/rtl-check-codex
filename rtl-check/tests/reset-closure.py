"""Exhaust the settled binary states of the archived reset exercise, then replay actual RTL.

Usage: python reset-closure.py <icarus-testbench.json> <modelsim-testbench.json> <fresh-output-dir>
The simulator binaries must be on PATH. No RTL, testbench or archived report is edited.
"""
import argparse
import collections
import hashlib
import itertools
import json
from pathlib import Path
import shutil
import subprocess

RAW = 'reset_domains.sv'
INPUTS = 'arst_n aclk bclk a_data b_data'
VISIBLE = (1,5,2,6,7)
STATE = 'a_first a_reset_n a_q b_first b_second b_reset_n b_q a_ok'
HIDDEN = {'status-votes-first-stage', 'raw-reset-masked-data'}
GOOD = 'healthy'
ALL = HIDDEN | {GOOD,'a-misses-high-pulse','a-consumer-early','a-data-depends-on-b',
                'release-b-early','release-b-follows-a','a-gated-release'}
VECTORS = list(itertools.product((0,1),repeat=5))
START = (VECTORS[0],0,0,0,0)
def check(ok, reason):
    if not ok:
        raise ValueError(reason)

def bits(v):
    return ''.join(str(int(x)) for x in v)

def sha(data):
    return hashlib.sha256(data).hexdigest().upper()

def load_designs(run_path, engine):
    run = json.loads(Path(run_path).read_text(encoding='utf-8-sig'))
    check(run['status']=='completed' and len(run['cases'])==16, 'expected 16 completed profile cells')
    found = {}
    pairs = {(case['mutationId'], case['profileId']) for case in run['cases']}
    check(pairs == set(itertools.product(ALL - {GOOD}, ('sampling', 'structural'))), 'incomplete matrix')
    for case in run['cases']:
        control = json.loads(Path(case['control']['reportPath']).read_text(encoding='utf-8-sig'))
        # Reused controls point to the first matching run, which may have a
        # different directory from this cell's own copy of the same inputs.
        check(control['initial']['engine'] == engine and control['status'] == 'passed' and
              Path(control['configPath']) == Path(case['control']['configPath']) and
              control['inputSha256'] == case['controlInputSha256'] and
              Path(control['configPath']).read_bytes() == Path(case['controlConfig']).read_bytes(),
              f'wrong control for {engine}')
        for kind in ('control','fault'):
            name = case['mutationId'] if kind=='fault' else GOOD
            path = Path(case[kind+'Config']).parent/RAW
            digest = sha(path.read_bytes())
            rtl_digest = sha(f'{RAW} {digest}'.encode())
            check(case[kind+'RtlMatched'] and case[kind+'SnapshotMatched'] and
                  case[kind+'RtlSha256']==rtl_digest, f'unbound source {path}')
            check(name not in found or found[name]['sha256']==digest, f'config-dependent RTL for {name}')
            found[name] = {'path':str(path),'sha256':digest,'rtlSha256':rtl_digest}
    check(set(found)==ALL and len(set(v['sha256'] for v in found.values()))==9,'unexpected exercise set')
    return found

def advance(state, drive):
    old, age_a, age_b, qa, qb = state
    ar, ac, bc, da, db = drive
    ra = ac and not old[1]
    rb = bc and not old[2]
    if ((ra or rb) and ar!=old[0]) or (ra and da!=old[3]) or (rb and db!=old[4]):
        return None
    if not ar:
        return drive,0,0,0,0
    if ra:
        qa = da if age_a == 2 else 0
        age_a = min(2,age_a+1)
    if rb:
        qb = db if age_b == 3 else 0
        age_b = min(3,age_b+1)
    return drive,age_a,age_b,qa,qb

def observe(state):
    _, a,b,qa,qb = state
    return bits((a>=1,a>=2,qa,b>=1,b>=2,b>=3,qb,a>=2))

def enumerate_graph(root):
    seen = {START:()}
    todo = collections.deque([START])
    edges = []
    while todo:
        s = todo.popleft()
        for v in VECTORS:
            t = advance(s,v)
            if t is None:
                continue
            edges.append((s,v,t))
            if t not in seen:
                seen[t] = seen[s]+(v,)
                todo.append(t)
    # A separate, closed-form set of legal settled stage states. For each release age
    # below saturation the exposed Q must remain zero. Once saturated either Q is legal.
    universe = set()
    for v in VECTORS:
        if not v[0]:
            universe.add((v,0,0,0,0))
        else:
            for x,y in itertools.product(range(4),range(5)):
                universe.add((v,min(2,x),min(3,y),int(x==3),int(y==4)))
    check(set(seen)==universe,'reachable-state count differs from the independently constructed universe')
    check(len({(s[0],observe(s)) for s in seen})==len(seen),'projection loses state')
    check(set(d for s,d,t in edges)==set(VECTORS),'missing input words')
    ids = {s:i for i,s in enumerate(seen)}
    records=[]
    branches=[]
    edge_classes = collections.Counter()
    for s,v,t in edges:
        old = s[0]
        ra = int(not old[1] and v[1]); rb = int(not old[2] and v[2])
        edge_classes[bits((ra,rb))]+=1
        start = len(records)
        records.append((True,START))
        here = START
        for d in seen[s]:
            here = advance(here,d)
            records.append((False,here))
        check(here==s and t in ids,'incomplete witness')
        records.append((False,t))
        end=len(records)-1
        if not old[0] and v[0] and any(v[1:3]):
            # A locally gated clock can advance its first stage on release. In the
            # healthy machine all such states also have a different shortest prefix.
            # Reuse the same slow clocks for one real falling/rising cycle to expose it.
            here=t
            for clocks in ((0,0),(1,1)):
                here=advance(here,(1,*clocks,*v[3:]))
                check(here in ids,'invalid restart suffix')
                records.append((False,here))
        branches.append((start,end,len(records)-1,ids[s],ids[t],v))
    with (root/'vectors.mem').open('w') as f:
        for restart,s in records:
            print(int(restart),bits(s[0]),sep='',file=f)
    (root/'states.json').write_text(json.dumps([dict(id=ids[s],inputs=bits(s[0]),expected=observe(s),
        prefix=list(map(bits,seen[s]))) for s in seen],indent=1))
    (root/'edges.tsv').write_text('predecessor\tdrive\tsuccessor\tfirstRow0\ttransitionRow0\tlastRow0\n'+
        ''.join(f'{a}\t{bits(d)}\t{b}\t{start}\t{end}\t{last}\n' for start,end,last,a,b,d in branches))
    summary = dict(states=len(seen),statesInReset=sum(not s[0][0] for s in seen),transitions=len(edges),
                   excluded=len(seen)*32-len(edges),byRisingEdgesAB=dict(edge_classes),
                   maxPrefix=max(map(len,seen.values())),observationsPerRun=len(records),
                   restartProbes=sum(end<last for _,end,last,*_ in branches),
                   coreObservations=sum(end-start+1 for start,end,*_ in branches),
                   inputOrder=INPUTS,stateOrder=STATE,visibleOrder='a_reset_n b_reset_n a_q b_q a_ok',
                   restrictions='Settled binary inputs from asserted reset. Raw reset must be stable across either rising edge. Each D must be stable at its own rising edge. Simultaneous A/B rises are allowed.')
    return summary, records, branches

TB = """\x60timescale 1ns/1ps
module rdc_closure_tb;
  localparam N=@SIZE@;
  reg arst_n,aclk,bclk,a_data,b_data;
  wire a_reset_n,b_reset_n,a_q,b_q,a_ok;
  reset_domains dut(.*);
  reg [5:0] words [0:N-1];
  integer index,fd;
  initial begin
    fd=$fopen("observed.txt","w");
    if (fd==0) $fatal(1,"could not write states");
    $readmemb("../vectors.mem",words);
    for(index=0;index<N;index=index+1) begin
      if(words[index][5]) begin
        {arst_n,aclk,bclk,a_data,b_data}=5'b10000;
        #1;
      end
      {arst_n,aclk,bclk,a_data,b_data}=words[index][4:0];
      #1;
      $fdisplay(fd,"%b",{dut.a_first,a_reset_n,a_q,dut.b_first,dut.b_second,b_reset_n,b_q,a_ok});
    end
    $fclose(fd);
    $display("CLOSURE_REPLAY_DONE %0d",N);
    $finish;
  end
endmodule
"""

def simulate(directory, src, engine, n):
    directory.mkdir()
    shutil.copyfile(src['path'],directory/RAW)
    check(sha((directory/RAW).read_bytes())==src['sha256'],'copied source changed')
    def run(exe,*options):
        cmd = [shutil.which(exe), *options]
        check(cmd[0],f'{exe} unavailable')
        out = subprocess.run(cmd,cwd=directory,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                             text=True,encoding='utf-8',errors='replace',timeout=80)
        (directory/(exe+'.log')).write_text(out.stdout,encoding='utf8')
        check(not out.returncode,f'{directory} {exe} exited {out.returncode}')
        return out.stdout
    if engine=='icarus':
        run('iverilog','-g2012','-s','rdc_closure_tb','-o','exercise.vvp',RAW,'../rdc_closure_tb.sv')
        out = run('vvp','-N','exercise.vvp')
    else:
        run('vlib','work')
        run('vlog','-sv','-work','work',RAW,'../rdc_closure_tb.sv')
        out = run('vsim','-c','-t','fs','-onfinish','stop','-lic_noqueue','work.rdc_closure_tb',
                  '-do','onerror {quit -code 1}; run -all; quit -code 0')
    check(f'CLOSURE_REPLAY_DONE {n}' in out,'did not finish simulation')
    values = (directory/'observed.txt').read_text().splitlines()
    check(len(values)==n and all(len(v)==8 and set(v.lower())<=set('01xz') for v in values),'truncated state trace')
    return values

def compare(values, records, branches):
    first = None
    scoreboard = dict(stateMismatch=0,visibleMismatch=0,coreStateMismatch=0,coreVisibleMismatch=0,
                      coreEdgesWithStateMismatch=0,cleanPredecessors=0,visiblyFailingEdgesFromCleanPredecessor=0)
    for start,end,last,origin,target,v in branches:
        if values[end-1]==observe(records[end-1][1]):
            scoreboard['cleanPredecessors']+=1
        for i in range(start,last+1):
            expected = observe(records[i][1])
            if expected==values[i]:
                continue
            scoreboard['stateMismatch']+=1
            scoreboard['coreStateMismatch']+=int(i<=end)
            scoreboard['coreEdgesWithStateMismatch']+=int(i==end)
            actual_out = ''.join(values[i][k] for k in VISIBLE)
            expected_out = ''.join(expected[k] for k in VISIBLE)
            if actual_out!=expected_out:
                scoreboard['visibleMismatch']+=1
                scoreboard['coreVisibleMismatch']+=int(i<=end)
                if i==end and values[end-1]==observe(records[end-1][1]):
                    scoreboard['visiblyFailingEdgesFromCleanPredecessor']+=1
                vecs = [bits(s[0]) for _,s in records[start:i+1]]
                if first is None or len(vecs)<len(first['inputs']):
                    first = dict(inputs=vecs,expected=expected_out,actual=actual_out)
    return dict(**scoreboard,firstVisibleWitnessInReplays=first)

def main():
    parser = argparse.ArgumentParser()
    for option in ('icarus','modelsim','destination'):
        parser.add_argument(option,type=Path)
    args = parser.parse_args()
    root = args.destination.resolve()
    sets = {name:load_designs(getattr(args,name),name) for name in ('icarus','modelsim')}
    for name in ALL:
        check(sets['icarus'][name]['sha256']==sets['modelsim'][name]['sha256'],'engine inputs differ')
    root.mkdir(parents=True)
    run, records, branches = enumerate_graph(root)
    run['inputs'] = {s:str(getattr(args,s).resolve()) for s in sets}
    run['experiments'] = []
    print(run,flush=True)
    (root/'rdc_closure_tb.sv').write_text(TB.replace('@SIZE@',str(len(records))),encoding='ascii')
    for name in sorted(ALL):
        result = dict(id=name,engines={})
        for engine,allowed in sets.items():
            case_dir = root/(engine+'-'+name)
            trace = simulate(case_dir,allowed[name],engine,len(records))
            info = compare(trace,records,branches)
            print(name,engine,info,flush=True)
            if name in HIDDEN or name==GOOD:
                check(info['stateMismatch']==0 and info['cleanPredecessors']==len(branches),f'{name} does not preserve all states')
            else:
                check(info['visibleMismatch']>0,f'negative control not discriminated {name}')
            if name=='a-gated-release':
                check(info['coreVisibleMismatch']==0 and info['coreStateMismatch']>0,
                      'gated clock visibility changed')
            result['engines'][engine]=dict(**info,source=allowed[name],traceSha256=sha('\n'.join(trace).encode()))
        result['sameTrace']=result['engines']['icarus']['traceSha256']==result['engines']['modelsim']['traceSha256']
        if name in HIDDEN or name==GOOD:
            check(result['sameTrace'],'positive control engine mismatch')
        run['experiments'].append(result)
    run['allTracesAgree']=all(c['sameTrace'] for c in run['experiments'])
    check(run['allTracesAgree'], 'cross-simulator state traces differ')
    run['status']='passed'
    run['scriptSha256']=sha(Path(__file__).read_bytes())
    run['artifacts']={f:sha((root/f).read_bytes()) for f in ('vectors.mem','states.json','edges.tsv','rdc_closure_tb.sv')}
    (root/'summary.json').write_text(json.dumps(run,indent=2),encoding='utf8')
    print('closure complete',run['allTracesAgree'])

if __name__=='__main__':
    main()
