import 'surface.dart'
    show Signal, WritableSignal, Computed, Effect, EffectScope;
import 'system.dart';

/// Version stamped on links, advanced by every rerun of an effect or computed.
int cycle = 0;

// The VM can keep these nesting counters unboxed. Keep cycle separate so
// tracking a read doesn't require a lookup of the scheduling state.
final class _Depths {
  int effects = 0;
  int batches = 0;
}

final _depths = _Depths();

/// Current depth of nested effect callback execution.
///
/// Incremented by effect runs, not by standalone computed evaluation. When
/// greater than 0, writes should be treated as inner writes during propagation.
int get runDepth => _depths.effects;
set runDepth(int value) => _depths.effects = value;

/// Depth of nested batches; effects wait while it is greater than 0.
int get batchDepth => _depths.batches;
set batchDepth(int value) => _depths.batches = value;

/// The running node that reads are linked to, if any.
ReactiveNode? activeSub;

/// First effect waiting for [flush].
LinkedEffect? queuedEffects;

/// Last effect waiting for [flush].
LinkedEffect? queuedEffectsTail;

const system = PresetReactiveSystem();

@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
void propagate(Link link, [bool innerWrite = false]) =>
    system.propagate(link, innerWrite);

// Public helpers for custom presets. Built-in nodes call the system directly.
final link = system.link,
    unlink = system.unlink,
    checkDirty = system.checkDirty,
    shallowPropagate = system.shallowPropagate;

/// Cleanup function returned by an effect callback.
typedef EffectCleanup = void Function();

/// Callback passed to an effect.
typedef EffectCallback<T> = T Function();

/// Marks a parent effect, scope, or computed whose deps include a child effect.
const hasChildEffect = 64 as ReactiveFlags;

/// A node that can wait in the effect queue.
class LinkedEffect({
  required super.flags,
  super.deps,
  super.depsTail,
  super.subs,
  super.subsTail,
}) extends ReactiveNode {
  /// Next effect in the queue.
  LinkedEffect? nextEffect;
}

// Share one call implementation for reads that mix signals and computed values.
abstract class _ValueNode<T>({required super.flags})
    extends ReactiveNode
    implements Signal<T> {
  @override
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  T call() => get();

  /// Reads the value and tracks it for the active subscriber.
  T get();

  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  void _trackRead() {
    final sub = activeSub;
    if (sub != null) system.link(this, sub, cycle);
  }
}

@pragma('vm:prefer-inline')
SignalNode<T> createSignalNode<T>(T value) => SignalNode._(value);

/// A writable value of type [T].
///
/// Writes are held as pending and committed on the next read, so a value that
/// is restored before anyone reads it counts as unchanged.
class SignalNode<T> extends _ValueNode<T> implements WritableSignal<T> {
  SignalNode({
    required super.flags,
    required this.currentValue,
    required this.pendingValue,
  }) : _plainStorage = false;

  // Only this constructor guarantees a plain pending field. Subclasses can
  // override its setter, and identical writes must never invoke that setter.
  SignalNode._(this.currentValue)
    : pendingValue = currentValue,
      _plainStorage = true,
      super(flags: .mutable);

  /// The committed value.
  T currentValue;

  /// The latest written value, committed by the next update.
  T pendingValue;

  final bool _plainStorage;

  /// Writes [newValue] and, outside a batch, runs the affected effects.
  ///
  /// Does nothing if [newValue] is identical to the pending value.
  @override
  @pragma('vm:prefer-inline')
  void set(T newValue) {
    // A read compares the last write with the committed value. Preserve the
    // earlier zero on runtimes where identical ignores its sign.
    if (_plainStorage &&
        !identical(0.0, -0.0) &&
        flags == (ReactiveFlags.mutable | ReactiveFlags.dirty) &&
        subs == null) {
      pendingValue = newValue;
      return;
    }
    if (identical(newValue, pendingValue)) return;
    pendingValue = newValue;
    flags = ReactiveFlags.mutable | ReactiveFlags.dirty;
    final first = subs;
    if (first != null) system._propagateWrite(first);
  }

  /// Commits any pending write, then reads and tracks the value.
  @override
  @pragma('vm:prefer-inline')
  @pragma('wasm:prefer-inline')
  T get() {
    if ((flags & ReactiveFlags.dirty) != .none) {
      if (didUpdate()) {
        final subs = this.subs;
        if (subs != null) {
          system.shallowPropagate(subs);
        }
      }
    }
    _trackRead();
    return currentValue;
  }

  /// Commits the pending value and returns whether the value changed.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  bool didUpdate() {
    flags = .mutable;
    return !identical(currentValue, currentValue = pendingValue);
  }
}

/// A lazily computed, cached value derived from other nodes.
class ComputedNode<T>({
  required super.flags,

  /// Computes the value, given the previous successful value if any.
  required final T Function(T?) getter,
}) extends _ValueNode<T> implements Computed<T> {
  /// The cached computed value.
  ///
  /// Null until the first successful computation. A failed recomputation keeps
  /// the last successful value for the next call to [getter].
  T? currentValue;

  /// The cached error from the latest computation, if any.
  ///
  /// Errors are cached like values and retried after a dependency write. A
  /// write that restores a dependency's previous value is no change for a
  /// cached value, but it does retry a cached error.
  ({Object error, StackTrace stackTrace, _RetryDependency? retry})? _failure;

  void _cacheFailure(Object error, StackTrace stackTrace) {
    // No graph dependency means no dependency write can invalidate this node.
    final retry = depsTail != null
        ? _failure?.retry ?? _RetryDependency(this)
        : null;
    _failure = (error: error, stackTrace: stackTrace, retry: retry);
    if (retry != null) {
      retry.flags = ReactiveFlags.mutable | ReactiveFlags.dirty;
      system.link(retry, this, cycle);
    }
  }

  /// Recomputes the value if it is stale, then reads and tracks it.
  @override
  @pragma('vm:prefer-inline')
  @pragma('wasm:prefer-inline')
  T get() {
    final flags = this.flags;
    if (flags != .mutable) _refresh(flags);

    _trackRead();

    final failure = _failure;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }

    // Only null needs the runtime check against T.
    return currentValue ?? (null as T);
  }

  // Keep the dependency scan out of each inlined read.
  @pragma('vm:never-inline')
  @pragma('wasm:never-inline')
  void _refresh(ReactiveFlags flags) {
    if ((flags & (ReactiveFlags.dirty | ReactiveFlags.pending)) != .none) {
      if ((flags & ReactiveFlags.dirty) != .none ||
          system.checkDirty(deps!, this)) {
        if (didUpdate()) {
          final subs = this.subs;
          if (subs != null) system.shallowPropagate(subs);
        }
      } else {
        this.flags = flags & ~ReactiveFlags.pending;
      }
    } else if (flags == .none) {
      _firstRun();
    }
  }

  // Kept out of get so the inlined read path has no exception handler.
  @pragma('vm:never-inline')
  void _firstRun() {
    flags = ReactiveFlags.mutable | ReactiveFlags.recursedCheck;
    final prevSub = setActiveSub(this);
    try {
      currentValue = getter(null);
    } on Object catch (error, stackTrace) {
      _cacheFailure(error, stackTrace);
    } finally {
      activeSub = prevSub;
      flags &= ~ReactiveFlags.recursedCheck;
    }
  }

  /// Reruns the getter and returns whether the value or error changed.
  bool didUpdate() {
    if ((flags & hasChildEffect) != .none) {
      disposeChildDepsInReverse(this);
    }
    depsTail = null;
    flags = ReactiveFlags.mutable | ReactiveFlags.recursedCheck;
    final prevSub = setActiveSub(this);
    try {
      ++cycle;
      final previousValue = currentValue;
      final previousFailure = _failure;
      final nextValue = getter(previousValue);
      currentValue = nextValue;
      if (previousFailure == null) return !identical(previousValue, nextValue);
      _failure = null;
      return true;
    } on Object catch (error, stackTrace) {
      _cacheFailure(error, stackTrace);
      return true;
    } finally {
      activeSub = prevSub;
      flags &= ~ReactiveFlags.recursedCheck;
      purgeDeps(this);
    }
  }
}

// A terminal dependency added only after a failed computation. Its update
// checks the owner invalidation, after real dependencies settle iteratively.
final class _RetryDependency(final ComputedNode<Object?> owner)
    extends ReactiveNode {
  this : super(flags: ReactiveFlags.mutable | ReactiveFlags.dirty);
}

/// A reactive effect scope node that can participate in propagation.
class EffectScopeNode({required super.flags})
    extends ReactiveNode
    implements EffectScope {
  @override
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  void call() => stopScope(this);

  /// Marks the scope as mutable while dirty checking propagates through it.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  bool didUpdate() {
    flags = .mutable;
    return true;
  }
}

/// A side effect that reruns when its dependencies change.
class EffectNode<T>({
  required super.flags,

  /// The side effect to run.
  required final EffectCallback<T> fn,

  /// Cleanup function returned by the latest effect execution.
  var EffectCleanup? cleanup,
}) extends LinkedEffect implements Effect {
  @override
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  void call() => stop(this);

  /// Runs the effect callback and returns a cleanup if one was provided.
  @pragma('vm:prefer-inline')
  EffectCleanup? runEffect() {
    final result = fn();
    if (result == null) return null;
    // `is Function` cheaply rejects the common non-closure results.
    return result is Function && result is EffectCleanup ? result : null;
  }
}

/// The default reactive graph, scheduler, and cleanup implementation.
///
/// Dispatches updates to [SignalNode] and [ComputedNode], queues effects in
/// [notify], and releases unused dependencies in [unwatched]. The preset
/// helpers share this system and the active subscriber and batch state.
///
/// Use the node types to customize value accessors while retaining the
/// public surface API's effect lifecycle.
///
/// {@example /example/preset_playground.dart#wrappers}
class const PresetReactiveSystem() extends ReactiveSystem {
  @pragma('vm:prefer-inline')
  void _propagateWrite(Link first) {
    final last = propagateDeferringLast(first, runDepth > 0);
    // Only an unowned effect can start an empty flush directly. Any earlier
    // work, including a watching parent, must run in queue order.
    if (last != null) {
      if (batchDepth == 0 && queuedEffects == null && last.subs == null) {
        _runEffects(_prepareNotification(last));
        return;
      }
      notify(last);
    }
    if (batchDepth == 0) flush();
  }

  /// Updates [node] and returns whether its value changed.
  @override
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  bool update(ReactiveNode node) {
    return switch (node) {
      ComputedNode() => node.didUpdate(),
      SignalNode() => node.didUpdate(),
      EffectScopeNode() => node.didUpdate(),
      _RetryDependency() => (node.owner.flags & ReactiveFlags.pending) != .none,
      _ => false,
    };
  }

  @pragma('vm:prefer-inline')
  LinkedEffect _prepareNotification(ReactiveNode node) {
    final effect = node as LinkedEffect;
    effect.nextEffect = null;
    effect.flags &= ~ReactiveFlags.watching;
    return effect;
  }

  /// Queues [effect] for [flush], after any watching parent effects.
  @override
  @pragma('vm:prefer-inline')
  void notify(ReactiveNode effect) {
    final tail = _prepareNotification(effect);
    final owner = tail.subs;
    final head = owner == null ? tail : _queueParents(tail, owner);
    final last = queuedEffectsTail;
    if (last == null) {
      queuedEffects = head;
    } else {
      last.nextEffect = head;
    }
    queuedEffectsTail = tail;
  }

  @pragma('vm:align-loops')
  @pragma('vm:never-inline')
  LinkedEffect _queueParents(LinkedEffect head, Link? owner) {
    while (owner != null) {
      final parent = owner.sub, flags = parent.flags;
      if ((flags & ReactiveFlags.watching) == .none) break;
      (parent as LinkedEffect).nextEffect = head;
      parent.flags = flags & ~ReactiveFlags.watching;
      head = parent;
      owner = head.subs;
    }
    return head;
  }

  /// Called when a node no longer has any subscribers.
  ///
  /// Computed nodes become dirty and release their dependencies lazily,
  /// signals stay alive, and effect-like nodes are stopped immediately.
  @override
  void unwatched(ReactiveNode node) {
    switch (node) {
      case ComputedNode():
        if (node.depsTail != null) {
          node.flags = ReactiveFlags.mutable | ReactiveFlags.dirty;
          disposeAllDepsInReverse(node);
        }
      case SignalNode():
        break;
      case _:
        stop(node);
    }
  }
}

/// Returns the running node that reads are linked to, if any.
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
ReactiveNode? getActiveSub() => activeSub;

/// Links subsequent reads to [sub], or stops tracking when it is null.
///
/// Returns the previous subscriber, which the caller must restore.
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
ReactiveNode? setActiveSub([ReactiveNode? sub]) {
  final prevSub = activeSub;
  activeSub = sub;
  return prevSub;
}

/// Returns the depth of nested batches; effects wait while it exceeds 0.
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
int getBatchDepth() => batchDepth;

/// Starts a batch that defers effect execution until [endBatch].
///
/// Signal values remain readable during the batch. Nested batches are
/// supported; queued effects run when the outermost batch ends.
/// Always pair this call with [endBatch] in a `finally` block.
///
/// {@example /example/batch.dart#batch}
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
void startBatch() => ++batchDepth;

/// Ends a batch started by [startBatch].
///
/// When the outermost batch ends, immediately flushes all queued effects.
///
/// {@example /example/batch.dart#batch}
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
void endBatch() {
  if ((--batchDepth) == 0) flush();
}

/// Notifies subscribers of the signals read synchronously by [fn].
///
/// Use this after mutating a list or map in place. Setting the same object
/// does not notify readers because values are compared with [identical].
///
/// {@example /example/trigger.dart#trigger}
@pragma('vm:align-loops')
void trigger(void Function() fn) {
  final sub = ReactiveNode(flags: .watching), prevSub = setActiveSub(sub);
  try {
    fn();
  } finally {
    activeSub = prevSub;
    sub.flags = .none;
    Link? link = sub.deps;
    while (link != null) {
      final dep = link.dep;
      link = system.unlink(link, sub);

      final subs = dep.subs;
      if (subs != null) {
        propagate(subs, runDepth > 0);
        system.shallowPropagate(subs);
      }
    }
    if (batchDepth == 0) flush();
  }
}

/// Reruns a queued effect if a dependency changed, else resumes watching.
void run(EffectNode e) => _runEffects(e, drain: false);

/// Runs all queued effects in order.
///
/// If one throws, the rest leave the queue and wait for their next change.
void flush() => _runEffects(_take());

// A direct run leaves the queue alone. A flush takes the next effect only
// after the callback, which can enqueue more work or flush it recursively.
@pragma('vm:prefer-inline')
void _runEffects(LinkedEffect? first, {bool drain = true}) {
  try {
    for (var node = first; node != null; node = drain ? _take() : null) {
      final e = node as EffectNode;
      if (!_prepareRun(e)) continue;
      e.depsTail = null;
      e.flags = ReactiveFlags.watching | ReactiveFlags.recursedCheck;
      final prevSub = setActiveSub(e);
      final prevDepth = runDepth++;
      try {
        ++cycle;
        e.cleanup = e.runEffect();
      } finally {
        runDepth = prevDepth;
        activeSub = prevSub;
        e.flags &= ~ReactiveFlags.recursedCheck;
        purgeDeps(e);
      }
    }
  } catch (_) {
    if (drain) _resetQueue();
    rethrow;
  }
}

void _resetQueue() {
  for (var effect = queuedEffects; effect != null;) {
    final next = effect.nextEffect;
    effect.flags |= ReactiveFlags.watching | ReactiveFlags.recursed;
    effect.nextEffect = null;
    effect = next;
  }
  queuedEffects = queuedEffectsTail = null;
}

@pragma('vm:prefer-inline')
bool _prepareRun(EffectNode e) {
  final flags = e.flags;
  if ((flags & ReactiveFlags.dirty) == .none &&
      ((flags & ReactiveFlags.pending) == .none ||
          !system.checkDirty(e.deps!, e))) {
    if (e.deps != null) {
      e.flags = ReactiveFlags.watching | (flags & hasChildEffect);
    }
    return false;
  }
  if ((flags & hasChildEffect) != .none) disposeChildDepsInReverse(e);
  if (e.cleanup != null) {
    runCleanup(e);
    if (e.flags == .none) return false;
  }
  return true;
}

@pragma('vm:prefer-inline')
LinkedEffect? _take() {
  final effect = queuedEffects;
  if (effect == null) return null;
  final next = effect.nextEffect;
  queuedEffects = next;
  if (next != null) {
    effect.nextEffect = null;
  } else {
    queuedEffectsTail = null;
  }
  return effect;
}

/// Stops [node], disposing its dependencies and running any effect cleanup.
///
/// Only the first subscriber is unlinked, which covers the single owner of an
/// effect or scope.
void stop(ReactiveNode node) {
  stopScope(node);
  if (node is EffectNode && node.cleanup != null) runCleanup(node);
}

/// Stops an effect after disposing its nested effects and scopes.
void stopEffect(EffectNode e) => stop(e);

/// Runs an effect cleanup outside dependency tracking.
void runCleanup(EffectNode e) {
  final cleanup = e.cleanup!;
  e.cleanup = null;
  final prevSub = activeSub;
  activeSub = null;
  try {
    cleanup();
  } finally {
    activeSub = prevSub;
  }
}

/// Stops a scope-like node and disposes all dependencies in reverse order.
@pragma('vm:prefer-inline')
void stopScope(ReactiveNode node) {
  node.flags = .none;
  disposeAllDepsInReverse(node);
  final subs = node.subs;
  if (subs != null) {
    system.unlink(subs, subs.sub);
  }
}

/// Disposes child effects/scopes while leaving signal/computed deps for purge.
@pragma('vm:never-inline')
void disposeChildDepsInReverse(ReactiveNode sub) {
  Link? link = sub.depsTail;
  while (link != null) {
    final prev = link.prevDep;
    final dep = link.dep;
    if (dep is! _ValueNode) {
      system.unlink(link, sub);
    }
    link = prev;
  }
}

/// Removes every dependency from [sub], starting from the newest link.
@pragma('vm:prefer-inline')
void disposeAllDepsInReverse(ReactiveNode sub) {
  // A node stopped mid-run still has stale links after depsTail; unlinking in
  // reverse needs depsTail to be the real end of the list.
  purgeDeps(sub);
  Link? link = sub.depsTail;
  while (link != null) {
    final prev = link.prevDep;
    system.unlink(link, sub);
    link = prev;
  }
}

/// Removes the dependencies that [sub] did not read in its latest run.
@pragma('vm:prefer-inline')
@pragma('dart2js:tryInline')
@pragma('wasm:prefer-inline')
void purgeDeps(ReactiveNode sub) {
  final dep = _firstStale(sub);
  if (dep != null) _purgeFrom(sub, dep);
}

@pragma('vm:prefer-inline')
Link? _firstStale(ReactiveNode sub) {
  final tail = sub.depsTail;
  return tail == null ? sub.deps : tail.nextDep;
}

@pragma('vm:align-loops')
@pragma('vm:never-inline')
void _purgeFrom(ReactiveNode sub, Link? dep) {
  while (dep != null) {
    system.unlink(dep, sub);
    // New links are inserted before stale ones. A retired link must not
    // retain every future replacement through a chain of predecessors.
    dep.prevDep = null;
    // Unwatching a dependency can run a cleanup that purges the rest.
    dep = _firstStale(sub);
  }
}
