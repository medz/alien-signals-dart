import 'clock.dart';

typedef Totals = (int, int);
typedef Graph = ({
  void Function(int start, int end) run,
  void Function() stop,
  Totals Function(int n) expected,
});

// Only the untimed audit build includes event records.
const audit = bool.fromEnvironment('AUDIT');

final class Output {
  int evaluations = 0;
  int calls = 0;
  int sum = 0;
  final events = <String>[];

  void add(int id, int value) {
    calls++;
    sum += value;
    if (audit) events.add('$id=$value');
  }
}

typedef Factory = Graph Function(Output);

final class Trial {
  Trial(this.name, Factory build) {
    graph = build(out);
    check();
  }

  final String name;
  final out = Output();
  late final Graph graph;
  int cursor = 0;

  void check() {
    final expected = graph.expected(cursor);
    final actual = (out.calls, out.sum);
    if (actual != expected) {
      throw StateError('$name at $cursor: got $actual, expected $expected');
    }
  }

  Map<String, num> sample(int n) {
    final result = measure(graph.run, cursor, n);
    cursor += n;
    check();
    return result..addAll({'end': cursor, 'calls': out.calls, 'sum': out.sum});
  }

  // Walk inputs one at a time. Include the initial run, each setter return
  // and writes after disposal. No tracing code runs in timed workers.
  List<String> trace() {
    while (cursor < 128) {
      graph.run(cursor, cursor + 1);
      cursor++;
      check();
    }
    graph.stop();
    out.events.add('stop');
    if (name != 'pages' && name != 'deferred' && !name.startsWith('attach')) {
      graph.run(cursor, cursor + 64);
      check();
    }
    return out.events;
  }
}
