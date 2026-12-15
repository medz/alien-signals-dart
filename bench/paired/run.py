"""Paired public-API benchmarks. Run from the package checkout with Python 3.9+."""
import argparse
import contextlib
import hashlib
import json
import os
import platform
import random
import signal
import subprocess
import time
from pathlib import Path

from analyze import analyze
from pairing import design, reversed_roles, validate
from prepare import AOT_PACKAGES, HERE, command, compile_aot, digest, prepare_aot, prepare_jit, snapshot

DAILY = 'one eight chain8 switch sum32 diamond trunkFirst leafFirst selection deferred'.split()
DAILY_SECONDS = 60


def dn_run(folder, tool, order, plan=None):
    flags = ['--no-pub', '--reporter', 'expanded']
    if plan is None:
        flags.append('--dart-define=AUDIT=true')
    else:
        (folder / 'plan.json').write_text(json.dumps(plan))
    result = folder / 'samples.json'
    result.write_text('')
    command(tool, 'test', *flags, f'test/{order}_test.dart', cwd=folder)
    return json.loads(result.read_text())


@contextlib.contextmanager
def worker(executable):
    with subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, bufsize=1) as p:
        if not p.stdout.readline().strip():
            raise RuntimeError(f'{executable} failed to start')
        try:
            yield p
        finally:
            p.stdin.close()
            if p.wait() != 0:
                raise RuntimeError(f'{executable} failed')


def aot_run(paths, plan):
    def send(i, arg):
        p = procs[i]
        print(arg, file=p.stdin, flush=True)
        return p.stdout.readline().strip()

    def broadcast(msg):
        for slot in setup:
            if send(slot, msg) != 'ok':
                raise RuntimeError(f'worker {slot} rejected {msg}')

    results = []
    with contextlib.ExitStack() as stack:
        procs = {i: stack.enter_context(worker(paths[i // 2])) for i in plan[0][2]}
        for name, n, setup, slots in plan:
            broadcast(name)
            for slot in slots:
                results.append(json.loads(send(slot, n)))
            broadcast('stop')
    return results


def save(path, data):
    path.write_text(json.dumps(data, indent=2) + '\n')


def jit_job(folder, tool, tag, launch, plan):
    # Reverse both the source files and the physical slots, leaving the
    # logical side for each returned sample unchanged. Do the same in A/A.
    if reversed_roles(launch):
        if tag == 'native':
            tag = 'reverse'
        plan = [[k, n, [i ^ 2 for i in setup], [i ^ 2 for i in slots]]
                for k, n, setup, slots in plan]
    return dn_run(folder / tag, tool, ('ab', 'ba')[launch % 2], plan)


def expire(*_):
    raise SystemExit('Daily time limit reached. Incomplete runs get no verdict.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['jit', 'aot'])
    parser.add_argument('output', type=Path, nargs='?', help='New directory for plan, results and builds')
    parser.add_argument('--peers', nargs='+', choices=AOT_PACKAGES, help='AOT competitors (default: void)')
    parser.add_argument('--cases', help='Comma-separated scenarios for a daily check')
    parser.add_argument('--system', action='store_true', help='Separate downstream fixed-subscription JIT comparison')
    parser.add_argument('--seed', type=int, default=419037)
    parser.add_argument('--full', action='store_true', help='All fresh and mixed runs, no time limit')
    parser.add_argument('--plan', action='store_true', help='Show scope without building or running anything')
    args = parser.parse_args()
    jit = args.mode == 'jit'
    quick = not args.full
    if args.system and not jit:
        parser.error('the fixed-subscription peer requires the DartNative JIT host')
    if jit and args.peers:
        parser.error('JIT uses the DartNative host and its built-in signals')
    if args.full and args.cases:
        parser.error('use the complete suite for a full result')
    targets = ['native'] if jit else args.peers or ['void']
    if quick and len(targets) != 1:
        parser.error('select one peer per daily check')
    suite = 'system' if args.system else 'preset'
    # Generate every audit and timed build from the same bytes we hash.
    inputs = {p.name: p.read_bytes() for p in HERE.iterdir()
              if p.is_file() and p.suffix in ('.dart', '.in', '.json', '.py', '.md')}
    sizes = json.loads(inputs['listener_sizes.json' if args.system else 'sizes.json'])
    names = list(sizes) if args.system or args.full else DAILY
    if args.cases is not None:
        names = args.cases.split(',')
    if len(set(names)) != len(names) or not set(names) <= sizes.keys():
        parser.error('expected distinct names from the selected suite')
    peers = {tag: tag for tag in targets}
    peers['same'] = 'candidate'
    rng = random.Random(args.seed + 1)
    schedule = [[mode, i, plan, rng.sample(list(peers), len(peers))]
                for mode, i, plan in design(names, args.seed, quick, sizes)]
    limit = f'daily, {DAILY_SECONDS}s on POSIX, descriptive' if quick else 'full, unlimited'
    print(f'{suite} {args.mode} vs {", ".join(targets)} ({limit})', flush=True)
    print(f'{len(names)} cases, {len(schedule) * len(peers)} timed launches including A/A',
          ', '.join(names), sep=' — ', flush=True)
    if args.plan:
        return
    if not args.output:
        parser.error('supply a new output directory')
    if jit and 'DN_SDK' not in os.environ:
        parser.error('set DN_SDK to a prepared DartNative SDK root')
    if quick and os.name == 'posix':
        signal.signal(signal.SIGALRM, expire)
        signal.alarm(DAILY_SECONDS)
    tool = str(Path(os.environ['DN_SDK']).resolve() / 'bin/dn') if jit else os.getenv('DART', 'dart')
    out = args.output.resolve()
    out.mkdir(parents=True)
    source = out / 'lib'
    build = out / 'build'
    meta = dict(mode=args.mode, quick=quick, mixed_only=quick, suite=suite,
                seed=args.seed, candidate=snapshot(source),
                peers=peers, names=names, platform=platform.platform(),
                runtime=command(tool, '--version').strip(),
                sources={name: hashlib.sha256(data).hexdigest() for name, data in inputs.items()},
                warm=4, blocks=4 if quick else 8)
    save(out / 'schedule.json', schedule)
    meta['schedule'] = digest(out / 'schedule.json')
    save(out / 'plan.json', meta)
    print(out, meta['runtime'].splitlines()[0], flush=True)

    audit = {}
    builds = {}
    if jit:
        for tag, roles in [('native', ('candidate', 'native')),
                           ('reverse', ('native', 'candidate')),
                           ('same', ('candidate', 'candidate'))]:
            folder = build / tag
            prepare_jit(folder, tool, source, inputs, roles, names, system=args.system)
            builds[tag] = {str(p.relative_to(folder)): digest(p)
                           for p in folder.rglob('*') if p.is_file() and '.dart_tool' not in p.parts}
            for order in ('ab', 'ba'):
                vm, a, b = dn_run(folder, tool, order)
                audit[tag + '-' + order + '-a'] = a
                audit[tag + '-' + order + '-b'] = b
        builds['vm'] = vm
    else:
        for role in ('candidate', *targets):
            folder = build / role
            prepare_aot(folder, tool, source, inputs, role)
            builds[role] = {'pubspec.lock': digest(folder / 'pubspec.lock')}
            binaries = ['audit', 'all'] if quick else ['audit', 'all', *names]
            for binary in binaries:
                builds[role][binary] = compile_aot(folder, tool, inputs, role, binary, names)
                if binary == 'audit':
                    audit[role] = json.loads(command(folder / binary))
            print('Built', role, flush=True)
    save(out / 'builds.json', builds)
    (out / 'audit.json').write_text(json.dumps(audit, separators=(',', ':')))
    first = next(iter(audit.values()))
    for tag, values in audit.items():
        differences = [k for k in names if values[k] != first[k]]
        if differences:
            raise ValueError(f'{tag}: different delivery traces {differences}')
    print('Event audit passed for', len(names), 'graphs', flush=True)

    pending = out / 'raw.jsonl.partial'
    with pending.open('x') as log:
        for seq, (mode, launch, plan, order) in enumerate(schedule):
            for tag in order:
                started = time.time()
                if jit:
                    vm_seen, *rows = jit_job(build, tool, tag, launch, plan)
                    if vm_seen != vm:
                        raise ValueError('VM changed during the run')
                else:
                    binary = 'all' if mode == 'mixed' else plan[0][0]
                    rows = aot_run([build / v / binary for v in ['candidate', peers[tag]]], plan)
                validate(plan, rows)
                log.write(json.dumps([seq, tag, started, time.time(), rows], separators=(',', ':')) + '\n')
                log.flush()
            if seq % 10 == 0 or mode == 'mixed':
                print(seq + 1, '/', len(schedule), mode, launch, flush=True)
    if quick and os.name == 'posix':
        signal.alarm(0)
    pending.rename(out / 'raw.jsonl')
    print('Completed', len(schedule) * len(peers), 'paired launches', flush=True)
    analyze(out)


if __name__ == '__main__':
    main()
