// Both implementations use this exact add/remove and read/write contract.
import 'fixed_signal.dart';
import 'work.dart';

int triangle(int n) => n * (n + 1) ~/ 2;

Graph fan(Output out, int width, {bool repeat = false}) {
  final source = FixedSignal(0);
  final callbacks = [
    for (var id = 0; id < width; id++) () => out.add(id, source.value),
  ];
  for (final fn in callbacks) {
    source.addListener(fn);
  }
  return (
    run: repeat
        ? (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.value = (i + 1) ~/ 2;
            }
          }
        : (start, end) {
            for (var i = start + 1; i <= end; i++) {
              source.value = i;
            }
          },
    stop: () {
      for (final fn in callbacks) {
        source.removeListener(fn);
      }
    },
    expected: (n) {
      final changes = repeat ? (n + 1) ~/ 2 : n;
      return (width * changes, width * triangle(changes));
    },
  );
}

Graph register(Output out, int width) {
  final source = FixedSignal(0);
  return (
    run: (start, end) {
      for (var i = start + 1; i <= end; i++) {
        final callbacks = [
          for (var id = 0; id < width; id++) () => out.add(id, source.value),
        ];
        for (final fn in callbacks) {
          source.addListener(fn);
        }
        source.value = i;
        for (final fn in callbacks) {
          source.removeListener(fn);
        }
        source.value = -i;
      }
    },
    stop: () {},
    expected: (n) => (width * n, width * triangle(n)),
  );
}

final cases = <String, Graph Function(Output)>{
  'fixed1': (out) => fan(out, 1),
  'fixed8': (out) => fan(out, 8),
  'fixed256': (out) => fan(out, 256),
  'repeat8': (out) => fan(out, 8, repeat: true),
  'attach1': (out) => register(out, 1),
  'attach8': (out) => register(out, 8),
  'attach64': (out) => register(out, 64),
};
