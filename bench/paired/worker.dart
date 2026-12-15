// Standalone executable. Read one command per turn, so other workers block
// outside the measured interval and every variant sees exactly the same input.
import 'dart:convert';
import 'dart:io';

import 'graphs.dart';
import 'work.dart';

void main() {
  if (audit) {
    print(
      jsonEncode({
        for (final entry in cases.entries)
          entry.key: Trial(entry.key, entry.value).trace(),
      }),
    );
    return;
  }
  late Trial trial;
  print(Platform.version);
  while (true) {
    final command = stdin.readLineSync();
    if (command == null) return;
    final n = int.tryParse(command);
    if (n != null) {
      print(jsonEncode(trial.sample(n)));
    } else {
      if (command == 'stop') {
        trial.graph.stop();
      } else {
        trial = Trial(command, cases[command]!);
      }
      print('ok');
    }
  }
}
