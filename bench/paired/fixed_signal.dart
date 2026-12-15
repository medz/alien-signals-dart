// A downstream implementation for the fixed-subscription benchmark only.
// The callbacks read values. They never write or edit the graph during a push.
import 'package:alien_signals/system.dart';

const _system = _FixedSystem();

final class FixedSignal<T> extends ReactiveNode {
  FixedSignal(this._value) : super(flags: .mutable);

  T _value;

  T get value => _value;

  set value(T next) {
    if (_value == next) return;
    _value = next;
    final first = subs;
    if (first != null) _system.propagate(first);
  }

  void addListener(void Function() callback) {
    _system.link(this, _Observer(callback), 0);
  }

  void removeListener(void Function() callback) {
    for (var edge = subs; edge != null; edge = edge.nextSub) {
      final observer = edge.sub as _Observer;
      if (observer.callback == callback) {
        _system.unlink(edge, observer);
        return;
      }
    }
  }
}

final class _Observer extends ReactiveNode {
  _Observer(this.callback) : super(flags: .watching);

  final void Function() callback;
}

final class _FixedSystem extends ReactiveSystem {
  const _FixedSystem();

  @override
  void notify(ReactiveNode node) {
    node.flags = .watching;
    (node as _Observer).callback();
  }

  // Direct edges only. Values are committed before propagation.
  @override
  bool update(ReactiveNode node) => false;

  @override
  void unwatched(ReactiveNode node) {}
}
