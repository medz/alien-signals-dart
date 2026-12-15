/// Combinable bit flags describing the state of a [ReactiveNode].
extension type const ReactiveFlags._(int _) implements int {
  /// No flags set. The default state.
  static const none = 0 as ReactiveFlags;

  /// This node holds a value that can change and has subscribers to reach.
  ///
  /// Set for signals, evaluated computed values, and scopes; not for effects.
  static const mutable = 1 as ReactiveFlags;

  /// This node is notified when a dependency changes.
  static const watching = 2 as ReactiveFlags;

  /// This node is currently running and collecting dependencies.
  static const recursedCheck = 4 as ReactiveFlags;

  /// This node was reached by a write made while it, or an effect, was running.
  static const recursed = 8 as ReactiveFlags;

  /// This node must update before its value is used.
  static const dirty = 16 as ReactiveFlags;

  /// A transitive dependency may have changed; see [ReactiveSystem.checkDirty].
  static const pending = 32 as ReactiveFlags;

  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  ReactiveFlags operator |(int other) => _ | other as ReactiveFlags;

  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  ReactiveFlags operator &(int other) => _ & other as ReactiveFlags;

  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  ReactiveFlags operator ~() => ~_ as ReactiveFlags;
}

/// A participant in the dependency graph, such as a signal or an effect.
///
/// Dependencies and subscribers are doubly linked lists of [Link]s with O(1)
/// insertion and removal.
class ReactiveNode({
  /// The current state of this node.
  required var ReactiveFlags flags,

  /// First dependency link, or null without dependencies.
  var Link? deps,

  /// Last dependency link.
  ///
  /// While this node runs, the last link confirmed so far; links after it are
  /// left over from the previous run.
  var Link? depsTail,

  /// First subscriber link, or null without subscribers.
  var Link? subs,

  /// Last subscriber link.
  var Link? subsTail,
});

/// A graph edge from the dependency [dep] to the subscriber [sub].
///
/// Each link belongs to both the subscriber's dependency list and the
/// dependency's subscriber list.
final class Link({
  /// The run that last confirmed this link, used to skip duplicates.
  required var int version,

  /// The node being read.
  required var ReactiveNode dep,

  /// The node that reads [dep] and is told when it changes.
  required var ReactiveNode sub,

  /// Previous link in the subscriber list of [dep].
  var Link? prevSub,

  /// Next link in the subscriber list of [dep].
  var Link? nextSub,

  /// Previous link in the dependency list of [sub].
  var Link? prevDep,

  /// Next link in the dependency list of [sub].
  var Link? nextDep,
});

final class Stack({required var Link? value, var Stack? prev}) {
  Stack? next;
}

// Reuse whole paths. A nested check takes a separate path while its caller
// is still traversing one. Only idle roots use prev to link the free list.
Stack? _spareFrames;

@pragma('vm:prefer-inline')
Stack _pushFrame(Link value, Stack? prev) {
  if (prev != null) {
    final frame = prev.next ??= Stack(value: null, prev: prev);
    frame.value = value;
    return frame;
  }
  final frame = _spareFrames;
  if (frame == null) return Stack(value: value);
  _spareFrames = frame.prev;
  return frame
    ..prev = null
    ..value = value;
}

@pragma('vm:prefer-inline')
void _releaseFrame(Stack frame) {
  frame.value = null;
  if (frame.prev == null) {
    frame.prev = _spareFrames;
    _spareFrames = frame;
  }
}

/// A push-pull propagation engine over a graph of [ReactiveNode]s.
///
/// - **Push phase**: Changes propagate through the graph to mark affected nodes
/// - **Pull phase**: Values are lazily computed only when accessed
///
/// ## Implementation Requirements
///
/// Subclasses must implement three key methods:
/// - [update]: Updates a node's value and returns whether it changed
/// - [notify]: Schedules a node for processing (e.g., queuing an effect)
/// - [unwatched]: Handles cleanup when a node loses all subscribers
///
/// ## Provided Operations
///
/// The class provides complete implementations of:
/// - [link]: Establishes dependency relationships between nodes
/// - [unlink]: Removes dependency relationships
/// - [propagate]: Recursively propagates changes through the graph
/// - [shallowPropagate]: Propagates changes to immediate subscribers only
/// - [checkDirty]: Determines if a node needs updating
/// - [isValidLink]: Validates link integrity
///
/// A minimal manual graph can queue notifications for its caller to process:
///
/// {@example /example/system.dart#system}
///
/// {@example /example/system.dart#graph}
abstract class const ReactiveSystem() {
  /// Updates a reactive node's value.
  ///
  /// This method should recompute the node's value if necessary and
  /// return `true` if the value changed, `false` otherwise.
  ///
  /// Typically called during dependency checking and propagation to
  /// ensure nodes have current values.
  bool update(ReactiveNode node);

  /// Notifies that a reactive node needs processing.
  ///
  /// This method is called when a node (typically an effect) needs to
  /// be scheduled for execution. The implementation should queue the
  /// node for later processing or execute it immediately depending on
  /// the system's batching strategy.
  void notify(ReactiveNode node);

  /// Handles cleanup when a node loses all subscribers.
  ///
  /// Called when a dependency node no longer has any nodes depending on it.
  /// This is an opportunity to perform cleanup, stop computations, or
  /// release resources associated with the unwatched node.
  void unwatched(ReactiveNode node);

  /// Creates or updates a dependency link between two nodes.
  ///
  /// Establishes that [sub] depends on [dep], creating a bidirectional
  /// link in the dependency graph. The [version] parameter tracks the
  /// freshness of this dependency relationship.
  ///
  /// This method efficiently handles:
  /// - Deduplication: Avoids creating duplicate links
  /// - Version updates: Updates existing links with new versions
  /// - Reordering: Moves accessed dependencies to the tail for optimization
  ///
  /// The implementation maintains two doubly-linked lists:
  /// - deps/depsTail on the subscriber for its dependencies
  /// - subs/subsTail on the dependency for its subscribers
  @pragma('vm:prefer-inline')
  void link(ReactiveNode dep, ReactiveNode sub, int version) {
    final prevDep = sub.depsTail;
    final Link? nextDep;
    if (prevDep == null) {
      nextDep = sub.deps;
    } else {
      if (identical(prevDep.dep, dep)) return;
      nextDep = prevDep.nextDep;
    }
    if (nextDep != null && identical(nextDep.dep, dep)) {
      nextDep.version = version;
      sub.depsTail = nextDep;
      return;
    }
    _insertLink(dep, sub, version, prevDep, nextDep);
  }

  // Reads usually confirm an existing link. Keep allocation off that path.
  @pragma('vm:never-inline')
  @pragma('wasm:never-inline')
  void _insertLink(
    ReactiveNode dep,
    ReactiveNode sub,
    int version,
    Link? prevDep,
    Link? nextDep,
  ) {
    final prevSub = dep.subsTail;
    if (prevSub != null &&
        prevSub.version == version &&
        identical(prevSub.sub, sub)) {
      return;
    }
    final newLink = sub.depsTail = dep.subsTail = Link(
      version: version,
      dep: dep,
      sub: sub,
      prevDep: prevDep,
      nextDep: nextDep,
      prevSub: prevSub,
    );
    if (nextDep != null) {
      nextDep.prevDep = newLink;
    }
    if (prevDep != null) {
      prevDep.nextDep = newLink;
    } else {
      sub.deps = newLink;
    }
    if (prevSub != null) {
      prevSub.nextSub = newLink;
    } else {
      dep.subs = newLink;
    }
  }

  /// Removes a dependency link from the graph.
  ///
  /// Disconnects the relationship represented by [link], removing it from
  /// both the dependency's subscriber list and the subscriber's dependency list.
  ///
  /// If the dependency node has no remaining subscribers after unlinking,
  /// [unwatched] is called to handle cleanup.
  ///
  /// Returns the next link in the subscriber's dependency list, or `null`
  /// if this was the last dependency.
  @pragma('vm:prefer-inline')
  Link? unlink(Link link, ReactiveNode sub) {
    final dep = link.dep,
        prevDep = link.prevDep,
        nextDep = link.nextDep,
        nextSub = link.nextSub,
        prevSub = link.prevSub;
    if (nextDep != null) {
      nextDep.prevDep = prevDep;
    } else {
      sub.depsTail = prevDep;
    }
    if (prevDep != null) {
      prevDep.nextDep = nextDep;
    } else {
      sub.deps = nextDep;
    }
    if (nextSub != null) {
      nextSub.prevSub = prevSub;
    } else {
      dep.subsTail = prevSub;
    }
    if (prevSub != null) {
      prevSub.nextSub = nextSub;
    } else if ((dep.subs = nextSub) == null) {
      unwatched(dep);
    }
    return nextDep;
  }

  /// Propagates changes recursively through the dependency graph.
  ///
  /// Starting from [link], traverses the graph depth-first to mark all
  /// affected nodes as dirty or pending. Handles circular dependencies
  /// and recursion detection.
  ///
  /// This method:
  /// - Marks dependent nodes as pending or dirty
  /// - Notifies watching effects for scheduling
  /// - Recursively propagates through mutable nodes
  /// - Uses an explicit stack to avoid call stack overflow
  ///
  /// The propagation stops at non-mutable nodes (like effects) or when
  /// circular dependencies are detected.
  @pragma('vm:prefer-inline')
  void propagate(Link link, [bool innerWrite = false]) {
    final last = propagateDeferringLast(link, innerWrite);
    if (last != null) notify(last);
  }

  /// Propagates changes to immediate subscribers only.
  ///
  /// Unlike [propagate], this method only marks direct subscribers as dirty
  /// without recursive traversal. Used when a node's value has been confirmed
  /// to change and all immediate dependents need notification.
  ///
  /// Typically called after successful updates to notify immediate subscribers
  /// that their dependency has changed.
  @pragma('vm:align-loops')
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void shallowPropagate(Link link) {
    Link? curr = link;
    do {
      final sub = curr!.sub, flags = sub.flags;
      if ((flags & ReactiveFlags.pending) != .none &&
          (flags & ReactiveFlags.dirty) == .none) {
        sub.flags = flags | ReactiveFlags.dirty;
        if ((flags & ReactiveFlags.watching) != .none &&
            (flags & ReactiveFlags.recursedCheck) == .none) {
          notify(sub);
        }
      }
    } while ((curr = curr.nextSub) != null);
  }

  /// Checks if a node is dirty by examining its dependencies.
  ///
  /// Traverses [sub]'s dependencies starting from [link] to determine if
  /// any have changed. If a dependency is dirty or pending, recursively
  /// checks its dependencies.
  ///
  /// This pull-based checking ensures values are only recomputed when
  /// actually needed, avoiding unnecessary calculations.
  ///
  /// Returns `true` if any dependency has changed, requiring [sub] to update,
  /// or `false` if all dependencies are clean.
  @pragma('vm:align-loops')
  @pragma('vm:prefer-inline')
  bool checkDirty(Link link, ReactiveNode sub) {
    Stack? stack;
    scan:
    while (true) {
      var dirty = false;
      while (true) {
        if ((sub.flags & ReactiveFlags.dirty) != .none) {
          dirty = true;
          break;
        }
        final dep = link.dep, flags = dep.flags;
        if ((flags & ReactiveFlags.dirty) != .none &&
            (flags & ReactiveFlags.mutable) != .none) {
          dirty = _updateAndPropagate(dep);
          if (dirty) break;
        } else if ((flags & ReactiveFlags.pending) != .none &&
            (flags & ReactiveFlags.mutable) != .none) {
          stack = _pushFrame(link, stack);
          link = dep.deps!;
          sub = dep;
          continue;
        }
        final next = link.nextDep;
        if (next == null) break;
        link = next;
      }

      // Updates may rewire the graph. Return along the original path.
      while (stack != null) {
        final frame = stack;
        link = frame.value!;
        stack = frame.prev;
        _releaseFrame(frame);
        final child = sub;
        sub = link.sub;
        if (dirty) {
          dirty = _updateAndPropagate(child);
          if (dirty) continue;
        } else {
          child.flags &= ~ReactiveFlags.pending;
        }
        final next = link.nextDep;
        if (next != null) {
          link = next;
          continue scan;
        }
      }

      return dirty && sub.flags != .none;
    }
  }

  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  @pragma('wasm:prefer-inline')
  bool _updateAndPropagate(ReactiveNode node) {
    // User code can detach the current subscriber during update.
    final subs = node.subs;
    final changed = update(node);
    if (changed && subs!.nextSub != null) shallowPropagate(subs);
    return changed;
  }

  /// Validates that a link belongs to a node's dependency list.
  ///
  /// Checks if [checkLink] is present in [sub]'s dependency chain.
  /// Used during propagation to ensure link integrity and detect
  /// stale references.
  ///
  /// Returns `true` if the link is valid, `false` otherwise.
  @pragma('vm:align-loops')
  bool isValidLink(Link checkLink, ReactiveNode sub) {
    Link? link = sub.depsTail;
    while (link != null) {
      if (identical(link, checkLink)) return true;
      link = link.prevDep;
    }
    return false;
  }
}

// Both callers use the same traversal. A terminal watcher can be handed
// back after the graph is marked. The caller must deliver its notification.
extension DeferredNotification on ReactiveSystem {
  @pragma('vm:align-loops')
  @pragma('vm:prefer-inline')
  ReactiveNode? propagateDeferringLast(Link link, bool innerWrite) {
    Link? next = link.nextSub;
    Stack? stack;
    final mark = innerWrite
        ? ReactiveFlags.pending | ReactiveFlags.recursed
        : ReactiveFlags.pending;

    do {
      final sub = link.sub;
      ReactiveFlags flags = sub.flags;

      if ((flags &
              (ReactiveFlags.recursedCheck |
                  ReactiveFlags.recursed |
                  ReactiveFlags.dirty |
                  ReactiveFlags.pending)) ==
          .none) {
        sub.flags = flags | mark;
      } else if ((flags &
              (ReactiveFlags.recursedCheck | ReactiveFlags.recursed)) ==
          .none) {
        flags = .none;
      } else if ((flags & ReactiveFlags.recursedCheck) == .none) {
        sub.flags = (flags & ~ReactiveFlags.recursed) | ReactiveFlags.pending;
      } else if ((flags & (ReactiveFlags.dirty | ReactiveFlags.pending)) ==
              .none &&
          isValidLink(link, sub)) {
        sub.flags = flags | (ReactiveFlags.recursed | ReactiveFlags.pending);
        flags &= ReactiveFlags.mutable;
      } else {
        flags = .none;
      }

      if ((flags & ReactiveFlags.watching) != .none) {
        // Only hand a watcher to the caller after every branch is marked.
        if (next == null &&
            stack == null &&
            (flags & ReactiveFlags.mutable) == .none) {
          return sub;
        }
        notify(sub);
      }

      if ((flags & ReactiveFlags.mutable) != .none) {
        final subSubs = sub.subs;
        if (subSubs != null) {
          final nextSub = (link = subSubs).nextSub;
          if (nextSub != null) {
            if (next != null) stack = Stack(value: next, prev: stack);
            next = nextSub;
          }
          continue;
        }
      }

      if (next != null) {
        link = next;
        next = link.nextSub;
        continue;
      }

      if (stack == null) return null;
      link = stack.value!;
      stack = stack.prev;
      next = link.nextSub;
    } while (true);
  }
}
