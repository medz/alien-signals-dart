// One body per transaction. Explicit .call() and .set() mark the reads and
// writes the build script translates to native property access for peers.
import 'package:alien_signals/alien_signals.dart';

import 'work.dart';

int triangle(int n) => n * (n + 1) ~/ 2;
// Until the window fills the sum is triangular. After that each step adds 32.
int rolling(int n) => n < 32
    ? n * (n + 1) * (n + 2) ~/ 6
    : rolling(31) + (n - 31) * triangle(31) + 32 * triangle(n - 31);

Graph fan(Output out, int width) {
  final source = signal(0);
  final stops = [
    for (var id = 0; id < width; id++) effect(() => out.add(id, source.call())),
  ];
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        source.set(i);
      }
    },
    stop: () {
      for (final stop in stops) {
        stop();
      }
    },
    expected: (n) => (width * (n + 1), width * triangle(n)),
  );
}

Graph chains(Output out, int depth, {int width = 1, bool? sideFirst}) {
  final source = signal(0);
  final stops = [
    if (sideFirst == true) effect(() => out.add(width, source.call())),
    for (var id = 0; id < width; id++)
      () {
        var last = computed((_) => source.call() + 1);
        for (var j = 1; j < depth; j++) {
          final prev = last;
          last = computed((_) => prev.call() + 1);
        }
        return effect(() => out.add(id, last.call()));
      }(),
    if (sideFirst == false) effect(() => out.add(width, source.call())),
  ];
  final count = width + (sideFirst == null ? 0 : 1);
  return (
    run: width == 1
        ? (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.set(i);
            }
          }
        : (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.set(source.call() + 1);
            }
          },
    stop: () {
      for (final stop in stops) {
        stop();
      }
    },
    expected: (n) =>
        (count * (n + 1), count * triangle(n) + width * depth * (n + 1)),
  );
}

Graph diamond(Output out, int depth) {
  final source = signal(0);
  final left = computed((_) => source.call() + 1);
  final right = computed((_) => source.call() * 2);
  var last = computed((_) => left.call() + right.call());
  for (var i = 1; i < depth; i++) {
    final prev = last;
    final a = computed((_) => prev.call() + 1);
    final b = computed((_) => prev.call() - 1);
    last = computed((_) => (a.call() + b.call()) ~/ 2 + 1);
  }
  final stop = depth == 0
      ? effect(() => out.add(0, left.call() + right.call()))
      : effect(() => out.add(0, last.call()));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        source.set(i);
      }
    },
    stop: () => stop(),
    expected: (n) =>
        (n + 1, 3 * triangle(n) + (depth == 0 ? 1 : depth) * (n + 1)),
  );
}

// Reading the second branch can start another dirty check while the first
// check still owns the return path between the total and the effect.
Graph converge(Output out) {
  final source = signal(0);
  var left = computed((_) => source.call() + 1);
  var right = computed((_) => source.call() + 2);
  for (var i = 1; i < 8; i++) {
    final a = left, b = right;
    left = computed((_) => a.call() + 1);
    right = computed((_) => b.call() + 2);
  }
  final total = computed((_) => left.call() + right.call());
  final label = computed((_) => total.call() + 1);
  final stop = effect(() => out.add(0, label.call()));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        source.set(i);
      }
    },
    stop: () => stop(),
    expected: (n) => (n + 1, 2 * triangle(n) + 25 * (n + 1)),
  );
}

Graph select(Output out, bool update) {
  final key = signal(0), a = signal(0), b = signal(1);
  final active = computed((_) => key.call().isEven ? a.call() : b.call());
  final stop = effect(() => out.add(0, active.call()));
  return (
    run: update
        ? (start, end) {
            for (var i = start + 1; i <= end; i++) {
              key.set(i);
              if (i.isEven) {
                a.set(i);
              } else {
                b.set(i + 2);
              }
            }
          }
        : (start, end) {
            for (var i = start + 1; i <= end; i++) {
              key.set(i);
            }
          },
    stop: () => stop(),
    expected: (n) => update
        ? (2 * n + 1, 2 * triangle(n) + 2 * (n & 1))
        : (n + 1, (n + 1) ~/ 2),
  );
}

Graph rows(Output out, int? index) {
  final data = List.generate(32, (_) => signal(0));
  final sum = computed((_) {
    var value = 0;
    for (final row in data) {
      value += row.call();
    }
    return value;
  });
  final stop = effect(() => out.add(0, sum.call()));
  final row = data[index ?? 0];
  return (
    run: index == null
        ? (start, end) {
            for (var i = start + 1; i <= end; i++) {
              data[i & 31].set(i);
            }
          }
        : (start, end) {
            for (var i = start + 1; i <= end; i++) {
              row.set(i);
            }
          },
    stop: () => stop(),
    expected: (n) => (n + 1, index == null ? rolling(n) : triangle(n)),
  );
}

Graph filter(Output out, bool repeat) {
  final source = signal(0);
  final odd = computed((_) => source.call().isOdd);
  final stop = repeat
      ? effect(() => out.add(0, source.call()))
      : effect(() => out.add(0, odd.call() ? 1 : 0));
  return (
    run: repeat
        ? (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.set((i + 1) ~/ 2);
            }
          }
        : (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.set(2 * i);
            }
          },
    stop: () => stop(),
    expected: (n) =>
        repeat ? (1 + (n + 1) ~/ 2, triangle((n + 1) ~/ 2)) : (1, 0),
  );
}

Graph toggle(Output out) {
  final enabled = signal(false);
  final stop = effect(() => out.add(0, enabled.call() ? 1 : 0));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        enabled.set(i.isOdd);
      }
    },
    stop: () => stop(),
    expected: (n) => (n + 1, (n + 1) ~/ 2),
  );
}

Graph price(Output out) {
  final amount = signal(0.0);
  final cents = computed((_) => (amount.call() * 100).round());
  final stop = effect(() => out.add(0, cents.call()));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        amount.set(i * 0.25);
      }
    },
    stop: () => stop(),
    expected: (n) => (n + 1, 25 * triangle(n)),
  );
}

final class Item {
  const Item(this.id);
  final int id;
}

// Reuse the same objects on both writes in a pair, including at wraparound.
Graph selection(Output out) {
  final items = List.generate(64, Item.new);
  final selected = signal(items.first);
  final stop = effect(() => out.add(0, selected.call().id));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        selected.set(items[((i + 1) ~/ 2) & 63]);
      }
    },
    stop: () => stop(),
    expected: (n) {
      final changes = (n + 1) ~/ 2;
      return (
        1 + changes,
        (changes ~/ 64) * triangle(63) + triangle(changes & 63),
      );
    },
  );
}

Graph variant(Output out) {
  const values = <Object?>[null, 1, 2.0, 'abc', Item(4)];
  final state = signal<Object?>(null);
  final stop = effect(() {
    final value = switch (state.call()) {
      null => 0,
      num x => x.toInt(),
      String x => x.length,
      Item x => x.id,
      _ => throw StateError('unexpected input'),
    };
    out.add(0, value);
  });
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        state.set(values[i % values.length]);
      }
    },
    stop: () => stop(),
    expected: (n) => (n + 1, (n ~/ 5) * 10 + triangle(n % 5)),
  );
}

// The intermediate writes have no observer. An explicit read at the end
// consumes the value. Each transaction includes all eight setters.
Graph deferred(Output out) {
  final source = signal(0);
  return (
    run: (start, end) {
      for (var i = start; i < end; i++) {
        for (var j = 1; j <= 8; j++) {
          source.set(8 * i + j); // Unobserved.
        }
        out.add(0, source.call());
      }
    },
    stop: () {},
    expected: (n) => (n, 8 * triangle(n)),
  );
}

// A write to the deselected row must stop notifying the effect immediately.
Graph inactive(Output out) {
  final tab = signal(false), a = signal(0), b = signal(1);
  final stop = effect(() => out.add(0, tab.call() ? b.call() : a.call()));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        tab.set(i.isOdd);
        if (i.isOdd) {
          a.set(i + 1); // Unobserved.
        } else {
          b.set(i + 1); // Unobserved.
        }
      }
    },
    stop: () => stop(),
    expected: (n) => (n + 1, triangle(n)),
  );
}

// Every 32 edits visit all items. Subtotals, tax and the visible amount must
// agree after each individual update, even at a tax bracket boundary.
Graph basket(Output out) {
  final items = List.generate(32, (_) => signal(0));
  final groups = List.generate(4, (group) {
    final slice = items.sublist(8 * group, 8 * (group + 1));
    return computed((_) {
      var total = 0;
      for (final item in slice) {
        total += item.call();
      }
      return total;
    });
  });
  final total = computed((_) {
    var value = 0;
    for (final group in groups) {
      value += group.call();
    }
    return value;
  });
  final tax = computed((_) => total.call() ~/ 10);
  final stop = effect(() => out.add(0, total.call() + tax.call()));
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        items[(13 * i) & 31].set((i + 31) ~/ 32);
      }
    },
    stop: () => stop(),
    expected: (n) {
      final tens = n ~/ 10;
      return (
        n + 1,
        triangle(n) + 10 * triangle(tens - 1) + (n % 10 + 1) * tens,
      );
    },
  );
}

// The shared signal outlives each page. The peer with explicit computed
// ownership also disposes each mounted computed before the second write.
Graph pages(Output out) {
  final theme = signal(0);
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        final labels = List.generate(
          16,
          (id) => computed((_) => theme.call() + id),
        );
        final stops = [
          for (var id = 0; id < 16; id++)
            effect(() => out.add(id, labels[id].call())),
        ];
        // Finish initial delivery before editing the theme.
        theme.set(2 * i - 1);
        for (final stop in stops) {
          stop();
        }
        // Release page computeds.
        theme.set(2 * i); // Unobserved.
      }
    },
    stop: () {},
    expected: (n) => (32 * n, 64 * triangle(n) + 192 * n),
  );
}

final cases = <String, Graph Function(Output)>{
  'one': (out) => fan(out, 1),
  'eight': (out) => fan(out, 8),
  'wide': (out) => fan(out, 256),
  'chain1': (out) => chains(out, 1),
  'chain8': (out) => chains(out, 8),
  'chain100': (out) => chains(out, 100),
  'switch': (out) => select(out, false),
  'switch2': (out) => select(out, true),
  'sum32': (out) => rows(out, null),
  'first': (out) => rows(out, 0),
  'last': (out) => rows(out, 31),
  'diamond': (out) => diamond(out, 0),
  'join': (out) => diamond(out, 1),
  'stable': (out) => filter(out, false),
  'repeat': (out) => filter(out, true),
  'grid': (out) => chains(out, 10, width: 10),
  'trunkFirst': (out) => chains(out, 32, sideFirst: false),
  'leafFirst': (out) => chains(out, 32, sideFirst: true),
  'diamond12': (out) => diamond(out, 12),
  'basket': basket,
  'pages': pages,
  'toggle': toggle,
  'price': price,
  'selection': selection,
  'variant': variant,
  'deferred': deferred,
  'inactive': inactive,
  'converge': converge,
};
