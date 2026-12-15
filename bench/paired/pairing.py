"""Shared scheduling and integrity checks for paired recordings."""
import random

# A0 B0 B1 A1 B1 A1 A0 B0. A and B occupy positions with equal sums and
# equal sums of squares. XOR-rotate all four replicas through every slot.
ORDER = [0, 2, 3, 1, 3, 1, 0, 2]


def design(names, seed, quick, sizes):
    """Separate fresh VMs from a Williams design balancing previous scenarios."""
    rng = random.Random(seed)
    n = len(names)
    labels = rng.sample(names, n)
    if quick:
        # Four starts cover both source assignments in both import orders.
        shifted = labels[n // 2:] + labels[:n // 2]
        rows = [labels, labels[::-1], shifted, shifted[::-1]]
    else:
        rows = []
        for i in range(n):
            row = [labels[(i + (j + 1) // 2 * (1 if j % 2 else -1)) % n] for j in range(n)]
            rows.extend([row, row[::-1]])
        rng.shuffle(rows)
    fresh = 0 if quick else 24
    # Each round consists of one sequence of fresh starts or a single mixed VM.
    rounds = [('mixed', i, [row]) for i, row in enumerate(rows)]
    rounds.extend(('fresh', i, [[k] for k in rng.sample(names, n)])
                  for i in range(fresh))
    rng.shuffle(rounds)
    # Balance who builds and runs first in each scenario, independently of
    # import order and of the other scenarios already visited by this VM.
    first = {}
    for mode, count in [('mixed', len(rows)), ('fresh', fresh)]:
        for name in names:
            for phase in ('setup', 'warm', 'sample'):
                first[mode, name, phase] = rng.sample([0, 1] * (count // 2), count)
    for mode, launch, batches in rounds:
        for batch in batches:
            plan = []
            for k in batch:
                slots = []
                for phase in (['warm', 'sample'] if quick else ['warm', 'sample', 'sample']):
                    masks = rng.sample(range(4), 4)
                    flip = 2 * (first[mode, k, phase][launch] ^ (masks[0] // 2))
                    for mask in masks:
                        slots.extend(s ^ mask ^ flip for s in ORDER)
                setup = rng.sample(range(4), 4)
                if setup[0] // 2 != first[mode, k, 'setup'][launch]:
                    setup = [s ^ 2 for s in setup]
                count = sizes[k] if not quick else (sizes[k] + 511) // 512 * 64
                plan.append([k, count, setup, slots])
            yield mode, launch, plan


def validate(plan, samples):
    """Check plan, non-overlap, and cumulative outputs for all four replicas."""
    if len(samples) != sum(len(slots) for _, _, _, slots in plan):
        raise ValueError('unexpected sample count')
    rows = iter(samples)
    last = 0
    for name, n, _, slots in plan:
        cursors = [0] * 4
        results = {}
        for i, slot in enumerate(slots):
            r = next(rows)
            cursors[slot] += n
            if r['n'] != n or r['end'] != cursors[slot] or r['wall'] <= 0:
                raise ValueError(f'{name}: operation count or timer')
            if 'start' in r:
                if r['start'] < last:
                    raise ValueError(f'{name}: overlapping timed intervals')
                last = r['start'] + r['wall']
            totals = r['calls'], r['sum']
            if totals != results.setdefault(r['end'], totals):
                raise ValueError(f'{name}: unequal output')
            if i % 8 == 7 and len(set(cursors)) != 1:
                raise ValueError(f'{name}: unequal inputs')


def reversed_roles(launch):
    return launch % 4 in (1, 2)
