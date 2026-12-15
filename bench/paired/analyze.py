"""Replay the fixed decision rule from protocol.md without running any Dart."""
import csv
import json
import math
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

from pairing import ORDER, reversed_roles, validate
from prepare import digest


def lower_tail(n, k):
    return sum(math.comb(n, i) for i in range(k + 1)) / (2 ** n)


def sign(values):
    a = sum(v < 0 for v in values)
    b = sum(v > 0 for v in values)
    return min(1.0, 2 * lower_tail(a + b, min(a, b)))


def interval(values):
    ordered = sorted(values)
    # Two tails each have mass <= 0.025. There is no such finite interval
    # for the short wiring check.
    k = 0
    while lower_tail(len(values), k) <= 0.025:
        k += 1
    if not k:
        return None, None
    return ordered[k - 1], ordered[-k]


def holm(rows):
    previous = 0
    for i, row in enumerate(sorted(rows, key=lambda row: row['p'])):
        previous = max(previous, min(1, (len(rows) - i) * row['p']))
        row['holm'] = previous


def pct(log_ratio):
    return None if log_ratio is None else math.expm1(log_ratio) * 100


def noise(values):
    return sorted(map(abs, values))[math.ceil(len(values) * 0.95) - 1]


def measure_block(slots, rows):
    def total(metric, ids):
        return sum(r[metric] for i, r in zip(slots, rows) if i in ids)

    def ratio(key, left=(0, 1), right=(2, 3)):
        return math.log(total(key, left) / total(key, right))

    result = dict(wall=ratio('wall'), repA=ratio('wall', (0,), (1,)),
                  repB=ratio('wall', (2,), (3,)), matched=False)
    for label, ids in [('A', (0, 1)), ('B', (2, 3))]:
        wall = total('wall', ids)
        result['ns' + label] = wall / total('n', ids)
        if 'thread' in rows[0]:
            result['cpu' + label] = total('thread', ids) / wall
            busy = total('busyTicks', ids)
            ticks = busy + total('idleTicks', ids)
            result['busy' + label] = busy / ticks if ticks else None
    if 'thread' in rows[0]:
        result.update(thread=ratio('thread'), inst=ratio('inst'),
                      freq=ratio('cycles') - ratio('process'))
        a, b = result['cpuA'], result['cpuB']
        x, y = result['busyA'], result['busyB']
        result['matched'] = (min(a, b) >= 0.90 and abs(a - b) <= 0.03 and
                             abs(result['freq']) <= math.log(1.05) and
                             x is not None and y is not None and abs(x - y) <= 0.10)
    return result


def collapse(blocks):
    matched = [b['wall'] for b in blocks if b['matched']]
    mid = len(blocks) // 2
    r = {key: median(b[key] for b in blocks)
         for key in ('nsA', 'nsB', 'wall', 'repA', 'repB', 'thread', 'inst')
         if key in blocks[0]}
    return dict(r, early=median(b['wall'] for b in blocks[:mid]),
                late=median(b['wall'] for b in blocks[mid:]),
                strict=median(matched) if len(matched) >= 2 else None,
                eligible=len(matched))


def read(folder):
    meta = json.loads((folder / 'plan.json').read_text())
    path = folder / 'schedule.json'
    if digest(path) != meta['schedule']:
        raise ValueError('schedule changed')
    schedule = json.loads(path.read_text())
    jobs = ((i, tag) for i, (_, _, _, tags) in enumerate(schedule) for tag in tags)
    groups = defaultdict(list)
    with (folder / 'raw.jsonl').open() as raw:
        for expected in jobs:
            line = raw.readline()
            if not line:
                raise ValueError(f'incomplete run at job {expected}')
            job, tag, started, _, samples = json.loads(line)
            if (job, tag) != expected:
                raise ValueError(f'unexpected job, expected {expected}')
            mode, launch, plan, _ = schedule[job]
            validate(plan, samples)
            pos = 0
            for name, n, _, slots in plan:
                blocks = []
                for i in range(0, len(slots), 8):
                    order = slots[i:i + 8]
                    if [v ^ order[0] for v in order] != ORDER:
                        raise ValueError(f'{name}: unexpected order')
                    if i >= meta['warm'] * 8:
                        blocks.append(measure_block(order, samples[pos:pos + 8]))
                    pos += 8
                if len(blocks) != meta['blocks']:
                    raise ValueError(f'{name}: wrong number of blocks')
                groups[mode, tag, name].append(
                    dict(mode=mode, peer=tag, case=name, start=launch, job=job,
                         time=started, n=n, **collapse(blocks)))
        if raw.readline():
            raise ValueError('unexpected extra job')
    return meta, groups


def describe(meta, samples):
    def values(key, subset=samples):
        return [r[key] for r in subset if r.get(key) is not None]

    def effect(key, subset=samples):
        vs = values(key, subset)
        return median(vs) if vs else None

    first = samples[0]
    key = {k: first[k] for k in ('mode', 'peer', 'case')}
    ratios = values('wall')
    low, high = interval(ratios)
    return dict(key, launches=len(samples), n=first['n'], nsA=effect('nsA'), nsB=effect('nsB'),
                delta=effect('wall'), lo=low, hi=high, p=sign(ratios),
                wins=sum(v < 0 for v in ratios), p95=noise(ratios),
                noiseA=noise(values('repA')), noiseB=noise(values('repB')),
                strictStarts=len(values('strict')), matched=sum(values('eligible')),
                total=len(samples) * meta['blocks'],
                even=effect('wall', [r for r in samples if r['start'] % 2 == 0]),
                odd=effect('wall', [r for r in samples if r['start'] % 2 == 1]),
                left=effect('wall', [r for r in samples if not reversed_roles(r['start'])]),
                right=effect('wall', [r for r in samples if reversed_roles(r['start'])]),
                **{k: effect(k) for k in ('thread', 'inst', 'strict', 'early', 'late')})


def classify(meta, row, control):
    if meta['quick']:
        return 'descriptive', ''
    if row['peer'] == 'same':
        return ('bias' if row['holm'] < .05 else 'control'), ''
    if not control or row['thread'] is None:
        return 'unclear', 'no control or CPU counters'
    reasons = []
    d = row['delta']
    if row['holm'] >= .05 or row['lo'] <= 0 <= row['hi']:
        reasons.append('uncertain')
    if control['holm'] < .05:
        reasons.append('A/A bias')
    threshold = max(math.log(1.02), control['p95'], row['noiseA'], row['noiseB'])
    row['threshold'] = threshold
    row['control95'] = control['p95']
    if abs(d) <= threshold:
        reasons.append('below threshold')
    if row['strictStarts'] * 2 < row['launches']:
        reasons.append('coverage')
    for key in ('thread', 'strict', 'even', 'odd', 'left', 'right', 'early', 'late'):
        if row[key] is not None and d * row[key] <= 0:
            reasons.append(key)
    if reasons:
        return 'unclear', ', '.join(reasons)
    return ('faster' if d < 0 else 'slower'), ''


def save(path, rows):
    keys = list(dict.fromkeys(k for r in rows for k in r))
    with path.open('w', newline='') as f:
        writer = csv.DictWriter(f, fieldnames=keys)
        writer.writeheader()
        writer.writerows(rows)


def analyze(folder):
    meta, groups = read(folder)
    suite = meta.get('suite', 'archived')
    print(suite, meta['mode'], '— ns per transaction, lower is faster')
    save(folder / 'starts.csv', [s for series in groups.values() for s in series])
    table = {key: describe(meta, series) for key, series in groups.items()}
    modes = ['mixed'] if meta.get('mixed_only') else ['fresh', 'mixed']
    if not meta['quick']:
        for mode in modes:
            for tag in meta['peers']:
                holm([table[mode, tag, name] for name in meta['names']])
    fields = 'delta lo hi noiseA noiseB thread inst strict even odd left right early late threshold control95'.split()
    rows = []
    for (mode, tag, name), row in table.items():
        control = table.get((mode, 'same', name))
        if meta['quick']:
            row.pop('p')
        row['verdict'], row['reason'] = classify(meta, row, control)
        converted = {k: pct(v) if k in fields else v for k, v in row.items() if k != 'p95'}
        rows.append(dict(suite=suite, runtime=meta['mode'], **converted))
    save(folder / 'summary.csv', sorted(rows, key=lambda r: (r['peer'], r['case'], r['mode'])))
    if meta['quick'] and meta['mixed_only']:
        print('Daily check only. No ranking. Load matching is shown for the peer comparison.')
        for tag in meta['peers']:
            if tag == 'same':
                continue
            print(f"{'case':12} {tag:>11} {'candidate':>11} {'A/A 1':>11} {'A/A 2':>11} {'matched':>10}")
            for name in meta['names']:
                row = table['mixed', tag, name]
                control = table['mixed', 'same', name]
                matched = f"{row['matched']}/{row['total']}" if row['thread'] is not None else 'n/a'
                print(f"{name:12} {row['nsB']:11.2f} {row['nsA']:11.2f} "
                      f"{control['nsA']:11.2f} {control['nsB']:11.2f} {matched:>10}")
        return
    for tag in meta['peers']:
        print('case'.ljust(12), *(f'{m} {tag} / candidate'.rjust(25) for m in modes), '  decision')
        for name in meta['names']:
            results = [table[m, tag, name] for m in modes]
            verdicts = {r['verdict'] for r in results}
            verdict = verdicts.pop() if len(verdicts) == 1 else 'split'
            if len(modes) == 1:
                verdict = 'sensitivity only'
            print(f"{name:12}", *(f"{r['nsB']:11.2f} / {r['nsA']:11.2f}" for r in results), ' ', verdict)


if __name__ == '__main__':
    for folder in sys.argv[1:]:
        analyze(Path(folder))
