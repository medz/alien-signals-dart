import 'package:alien_signals/alien_signals.dart';
import 'package:alien_signals/preset.dart' show setActiveSub;
import 'package:benchmark_harness/benchmark_harness.dart';

/// Updates visible and background rows and periodically switches sectors.
class DashboardBenchmark extends BenchmarkBase {
  DashboardBenchmark() : super('dashboard');

  static const sectors = 4;
  static const rowsPerSector = 16;
  static const ticksPerSector = 8;

  final prices = List.generate(
    sectors * rowsPerSector,
    (index) => signal(100 + index),
  );
  final selectedSector = signal(0);
  late final EffectScope scope;
  (int, int)? observed;
  var ticks = 0;
  var effectRuns = 0;

  static int quantity(int index) => (index % 7) + 1;

  @override
  void setup() {
    final rowTotals = List.generate(
      prices.length,
      (index) => computed((_) => prices[index]() * quantity(index)),
    );
    final summary = computed((_) {
      final sector = selectedSector();
      final start = sector * rowsPerSector;
      var total = 0;
      for (var index = start; index < start + rowsPerSector; index++) {
        total += rowTotals[index]();
      }
      return (sector, total);
    });
    scope = effectScope(() {
      effect(() {
        observed = summary();
        effectRuns++;
      });
    });
  }

  @override
  void run() {
    final sector = (++ticks ~/ ticksPerSector) % sectors;
    final first = sector * rowsPerSector;
    final background = ((sector + 1) % sectors) * rowsPerSector;
    startBatch();
    try {
      if (ticks % ticksPerSector == 0) selectedSector.set(sector);
      for (final offset in const [0, 5, 11]) {
        final price = prices[first + (ticks + offset) % rowsPerSector];
        price.set(price() + 1);
      }
      final price = prices[background + ticks % rowsPerSector];
      price.set(price() + 2);
    } finally {
      endBatch();
    }
  }

  @override
  void teardown() {
    scope();
    final sector = (ticks ~/ ticksPerSector) % sectors;
    final start = sector * rowsPerSector;
    var total = 0;
    for (var index = start; index < start + rowsPerSector; index++) {
      total += prices[index]() * quantity(index);
    }
    if (observed != (sector, total) || effectRuns != ticks + 1) {
      throw StateError('The dashboard summary or effect count is incorrect.');
    }
  }
}

/// Scrolls a list, mounts row effects, and batches live row updates.
class ViewportBenchmark extends BenchmarkBase {
  ViewportBenchmark() : super('scrolling viewport');

  static const rowCount = 64;
  static const visibleCount = 12;
  static const ticksPerScroll = 4;

  final counts = List.generate(rowCount, signal);
  final details = List.generate(rowCount, (index) => signal(index % 5));
  final showDetails = signal(false);
  final observed = List<int?>.filled(rowCount, null);
  final scopes = List<EffectScope?>.filled(rowCount, null);
  late final List<Computed<int>> rows;
  var ticks = 0;
  var firstVisible = 0;

  @override
  void setup() {
    rows = List.generate(
      rowCount,
      (index) => computed(
        (_) => counts[index]() + (showDetails() ? details[index]() : 0),
      ),
    );
    for (var index = 0; index < visibleCount; index++) {
      _mount(index);
    }
  }

  void _mount(int index) {
    scopes[index] = effectScope(() {
      effect(() {
        observed[index] = rows[index]();
      });
    });
  }

  @override
  void run() {
    final leaving = firstVisible;
    final scrolling = ++ticks % ticksPerScroll == 0;
    if (scrolling) {
      scopes[leaving]!();
      scopes[leaving] = null;
      observed[leaving] = null;
      firstVisible = (firstVisible + 1) % rowCount;
      _mount((firstVisible + visibleCount - 1) % rowCount);
    }

    final active = (firstVisible + ticks % visibleCount) % rowCount;
    final hidden = (firstVisible + visibleCount + ticks % 9) % rowCount;
    startBatch();
    try {
      if (ticks % 32 == 0) showDetails.set(!showDetails());
      counts[active].set(counts[active]() + 1);
      details[active].set(details[active]() + 2);
      counts[hidden].set(counts[hidden]() + 1);
      if (scrolling) counts[leaving].set(counts[leaving]() + 1);
    } finally {
      endBatch();
    }
  }

  @override
  void teardown() {
    final start = (ticks ~/ ticksPerScroll) % rowCount;
    final expanded = (ticks ~/ 32).isOdd;
    for (var index = 0; index < rowCount; index++) {
      final visible = (index - start) % rowCount < visibleCount;
      final expected = visible
          ? counts[index]() + (expanded ? details[index]() : 0)
          : null;
      if (observed[index] != expected || (scopes[index] != null) != visible) {
        throw StateError('The viewport state is incorrect for row $index.');
      }
      scopes[index]?.call();
    }
  }
}

T untracked<T>(T Function() fn) {
  final prevSub = setActiveSub();
  try {
    return fn();
  } finally {
    setActiveSub(prevSub);
  }
}

class TodoItem {
  TodoItem(this.id, String title) : title = signal(title);

  final int id;
  final WritableSignal<String> title;
  final done = signal(false);
}

/// Edits a filtered todo list whose rows are mounted as components.
class TodoBenchmark extends BenchmarkBase {
  TodoBenchmark() : super('todo list');

  static const size = 64;

  final todos = signal(<TodoItem>[]);
  final filter = signal(0);
  final rows = <int, EffectScope>{};
  final rowText = <int, String>{};
  late final Computed<List<TodoItem>> visible;
  late final Computed<int> remaining;
  late final EffectScope scope;
  var nextId = 0;
  var ticks = 0;
  var shownRemaining = -1;

  TodoItem _create() => TodoItem(nextId, 'task ${nextId++}');

  @override
  void setup() {
    todos.set(List.generate(size, (_) => _create()));
    visible = computed((_) {
      final mode = filter();
      return [
        for (final todo in todos())
          if (mode == 0 || todo.done() == (mode == 2)) todo,
      ];
    });
    remaining = computed((_) {
      var count = 0;
      for (final todo in todos()) {
        if (!todo.done()) count++;
      }
      return count;
    });
    scope = effectScope(() {
      effect(() {
        shownRemaining = remaining();
      });
      // The list effect mounts and unmounts row components.
      effect(() {
        final ids = <int>{};
        for (final todo in visible()) {
          ids.add(todo.id);
          // Rows outlive list reruns, so they are mounted without an owner.
          rows[todo.id] ??= untracked(
            () => effectScope(() {
              effect(() {
                rowText[todo.id] = '${todo.done() ? 'x' : ' '} ${todo.title()}';
              });
            }),
          );
        }
        rows.removeWhere((id, row) {
          if (ids.contains(id)) return false;
          row();
          rowText.remove(id);
          return true;
        });
      });
    });
  }

  @override
  void run() {
    final list = todos();
    final todo = list[(ticks * 7) % list.length];
    switch (ticks++ % 4) {
      case 0:
        todo.done.set(!todo.done());
      case 1:
        todo.title.set('${todo.title()}!');
      case 2:
        todos.set([...list.skip(1), _create()]);
      default:
        if (ticks % 16 == 0) filter.set((filter() + 1) % 3);
    }
  }

  @override
  void teardown() {
    final mode = filter();
    final expected = todos()
        .where((todo) => mode == 0 || todo.done() == (mode == 2))
        .toList();
    final ok =
        shownRemaining == todos().where((todo) => !todo.done()).length &&
        rows.length == expected.length &&
        expected.every(
          (todo) =>
              rowText[todo.id] == '${todo.done() ? 'x' : ' '} ${todo.title()}',
        );
    scope();
    if (!ok) throw StateError('The todo list state is incorrect.');
  }
}

/// Types into a validated form with per-field errors and a submit button.
class FormBenchmark extends BenchmarkBase {
  FormBenchmark() : super('form validation');

  static const fieldCount = 20;

  final fields = List.generate(fieldCount, (index) => signal('value $index'));
  final errors = List<String?>.filled(fieldCount, null);
  late final List<Computed<String?>> validators;
  late final EffectScope scope;
  var canSubmit = false;
  var ticks = 0;

  static String? validate(String value) => value.length < 3
      ? 'too short'
      : value.length > 24
      ? 'too long'
      : null;

  @override
  void setup() {
    validators = [
      for (final field in fields) computed((_) => validate(field())),
    ];
    final valid = computed((_) => validators.every((error) => error() == null));
    scope = effectScope(() {
      for (var index = 0; index < fieldCount; index++) {
        effect(() {
          errors[index] = validators[index]();
        });
      }
      effect(() {
        canSubmit = valid();
      });
    });
  }

  @override
  void run() {
    final field = fields[(ticks ~/ 8) % fieldCount];
    final value = field();
    // Typing grows the value; every eighth keystroke clears it.
    field.set(++ticks % 8 == 0 ? '' : '${value}a');
  }

  @override
  void teardown() {
    final ok =
        canSubmit == fields.every((field) => validate(field()) == null) &&
        List.generate(
          fieldCount,
          (index) => errors[index] == validate(fields[index]()),
        ).every((match) => match);
    scope();
    if (!ok) throw StateError('The form state is incorrect.');
  }
}

/// Navigates between pages of components that share app-wide signals.
class PagesBenchmark extends BenchmarkBase {
  PagesBenchmark() : super('page navigation');

  static const componentCount = 24;
  static const ticksPerPage = 16;

  final theme = signal(false);
  final locale = signal('en');
  final rendered = List<String>.filled(componentCount, '');
  late List<WritableSignal<int>> counters;
  EffectScope? page;
  var pageIndex = 0;
  var ticks = 0;

  void _mount() {
    final index = pageIndex++;
    counters = List.generate(componentCount, (_) => signal(0));
    page = effectScope(() {
      for (var slot = 0; slot < componentCount; slot++) {
        final counter = counters[slot];
        final label = computed((_) => '${locale()} $index.$slot ${counter()}');
        effect(() {
          rendered[slot] = '${theme() ? 'dark' : 'light'} ${label()}';
        });
      }
    });
  }

  @override
  void setup() => _mount();

  @override
  void run() {
    final tick = ++ticks;
    if (tick % ticksPerPage == 0) {
      page!();
      _mount();
    } else if (tick % 8 == 4) {
      theme.set(!theme());
    } else if (tick % 64 == 2) {
      locale.set(locale() == 'en' ? 'fr' : 'en');
    } else {
      final counter = counters[(tick * 5) % componentCount];
      counter.set(counter() + 1);
    }
  }

  @override
  void teardown() {
    final index = pageIndex - 1;
    final ok = List.generate(
      componentCount,
      (slot) =>
          rendered[slot] ==
          '${theme() ? 'dark' : 'light'} ${locale()} $index.$slot '
              '${counters[slot]()}',
    ).every((match) => match);
    page!();
    if (!ok) throw StateError('The page state is incorrect.');
  }
}

/// Replaces an immutable app state read through many field selectors.
class StoreBenchmark extends BenchmarkBase {
  StoreBenchmark() : super('store selectors');

  static const fieldCount = 8;
  static const selectorsPerField = 4;

  final state = signal(List<int>.filled(fieldCount, 0));
  final seen = List<int>.filled(fieldCount * selectorsPerField, -1);
  late final EffectScope scope;
  var effectRuns = 0;
  var ticks = 0;

  @override
  void setup() {
    scope = effectScope(() {
      for (var field = 0; field < fieldCount; field++) {
        for (var copy = 0; copy < selectorsPerField; copy++) {
          final slot = field * selectorsPerField + copy;
          final selected = computed((_) => state()[field]);
          effect(() {
            seen[slot] = selected();
            effectRuns++;
          });
        }
      }
    });
  }

  @override
  void run() {
    final next = [...state()];
    next[ticks++ % fieldCount]++;
    state.set(next);
  }

  @override
  void teardown() {
    scope();
    final values = state();
    final ok =
        effectRuns == selectorsPerField * (fieldCount + ticks) &&
        List.generate(
          seen.length,
          (slot) => seen[slot] == values[slot ~/ selectorsPerField],
        ).every((match) => match);
    if (!ok) throw StateError('The store state is incorrect.');
  }
}

void main(List<String> args) {
  final duration = args.isEmpty ? 2000 : int.parse(args.single);
  if (duration <= 0) throw ArgumentError.value(duration, 'duration');

  for (final benchmark in [
    DashboardBenchmark(),
    ViewportBenchmark(),
    TodoBenchmark(),
    FormBenchmark(),
    PagesBenchmark(),
    StoreBenchmark(),
  ]) {
    benchmark.setup();
    BenchmarkBase.measureFor(benchmark.warmup, 200);
    // The default exercise executes ten transactions per sample.
    final score = BenchmarkBase.measureFor(benchmark.exercise, duration) / 10;
    benchmark.teardown();
    print('${benchmark.name}\t${score.toStringAsFixed(4)} us/transaction');
  }
}
