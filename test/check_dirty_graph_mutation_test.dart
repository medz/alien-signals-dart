import 'package:alien_signals/alien_signals.dart';
import 'package:alien_signals/preset.dart' show getActiveSub;
import 'package:alien_signals/system.dart'
    show ReactiveFlags, ReactiveNode, ReactiveSystem;
import 'package:test/test.dart';

void main() {
  test('disposing an effect during computed dirty checking is safe', () {
    final shouldDispose = signal(false);
    late Effect stop;

    final inner = computed((_) {
      if (shouldDispose()) stop();
      return 0;
    });
    final outer = computed((_) => inner());

    stop = effect(() {
      outer();
    });

    shouldDispose.set(true);
  });

  test('effect disposed during another update stays detached', () {
    final source = signal(0);
    late Effect stopFirst;
    ReactiveNode? firstNode;
    int firstRuns = 0;
    int secondValue = -1;
    int thirdValue = -1;

    final derived = computed((_) {
      final value = source();
      if (value == 1) stopFirst();
      return value;
    });

    stopFirst = effect(() {
      firstNode ??= getActiveSub();
      derived();
      firstRuns++;
    });
    effect(() {
      secondValue = derived();
    });
    effect(() {
      thirdValue = derived();
    });

    expect(firstRuns, 1);
    expect(secondValue, 0);
    expect(thirdValue, 0);

    source.set(1);
    expect(firstRuns, 1);
    expect(secondValue, 1);
    expect(thirdValue, 1);
    expect(firstNode!.deps, isNull);
    expect(firstNode!.flags & ReactiveFlags.watching, ReactiveFlags.none);

    source.set(2);
    expect(firstRuns, 1);
    expect(secondValue, 2);
    expect(thirdValue, 2);
  });

  test('disposing an effect scope during computed update is safe', () {
    final shouldDispose = signal(false);
    late EffectScope stopScope;

    final inner = computed((_) {
      if (shouldDispose()) stopScope();
      return 0;
    });
    final outer = computed((_) => inner());

    stopScope = effectScope(() {
      effect(() {
        outer();
      });
    });

    shouldDispose.set(true);
  });

  test('dirty checking handles a dependency that loses subscribers', () {
    final source = signal(0);
    late Effect stop;

    final stable = computed((_) {
      source();
      return 0;
    });
    final disposing = computed((_) {
      final value = source();
      if (value != 0) stop();
      return value;
    });
    final combined = computed((_) {
      stable();
      disposing();
      return 0;
    });

    stop = effect(() {
      combined();
    });

    source.set(1);
  });

  test('dirty checking keeps a path cleared by a nested read', () {
    final source = signal(0), other = signal(0);
    final leaf = computed((_) {
      other.set(source());
      return 0;
    });
    final middle = computed((_) => leaf());
    final outer = computed((_) => middle());
    var runs = 0;
    final checker = effect(() {
      outer();
      runs++;
    });
    final reader = effect(() {
      other();
      outer();
    });

    source.set(1);
    expect(runs, 1);
    checker();
    reader();
  });

  test(
    'dirty checking stays on the checked path when an update rewires it',
    () {
      final system = _RewiringSystem();
      system.checkDirty(system.checker.deps!, system.checker);
      expect(system.checkDirty(system.other.deps!, system.other), isTrue);
    },
  );

  test('dirty checking ignores a subscriber that replaced the checker', () {
    final system = _ReplacingSystem();
    expect(system.checkDirty(system.checker.deps!, system.checker), isFalse);
  });
}

// Updating leaf moves middle's only subscriber from a live checker to other,
// which also reads the dirty signal.
final class _RewiringSystem extends ReactiveSystem {
  _RewiringSystem() {
    link(leaf, middle, 0);
    link(middle, checker, 0);
  }

  final checker = ReactiveNode(flags: ReactiveFlags.pending);
  final other = ReactiveNode(flags: ReactiveFlags.pending);
  final middle = ReactiveNode(
    flags: ReactiveFlags.mutable | ReactiveFlags.pending,
  );
  final leaf = ReactiveNode(flags: ReactiveFlags.mutable | ReactiveFlags.dirty);
  final signal = ReactiveNode(
    flags: ReactiveFlags.mutable | ReactiveFlags.dirty,
  );

  @override
  bool update(ReactiveNode node) {
    node.flags = ReactiveFlags.mutable;
    if (!identical(node, leaf)) return true;
    link(middle, other, 0);
    link(signal, other, 0);
    unlink(checker.deps!, checker);
    return false;
  }

  @override
  void notify(ReactiveNode node) {}

  @override
  void unwatched(ReactiveNode node) {}
}

// Updating leaf stops checker and gives middle a pending replacement.
final class _ReplacingSystem extends ReactiveSystem {
  _ReplacingSystem() {
    link(leaf, middle, 0);
    link(middle, checker, 0);
  }

  final checker = ReactiveNode(flags: ReactiveFlags.pending);
  final middle = ReactiveNode(
    flags: ReactiveFlags.mutable | ReactiveFlags.pending,
  );
  final leaf = ReactiveNode(flags: ReactiveFlags.mutable | ReactiveFlags.dirty);

  @override
  bool update(ReactiveNode node) {
    if (identical(node, leaf)) {
      link(middle, ReactiveNode(flags: ReactiveFlags.pending), 0);
      unlink(checker.deps!, checker);
      checker.flags = .none;
    }
    node.flags = ReactiveFlags.mutable;
    return true;
  }

  @override
  void notify(ReactiveNode node) {}

  @override
  void unwatched(ReactiveNode node) {}
}
