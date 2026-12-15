// On Apple Silicon, use Darwin clock IDs MONOTONIC_RAW (4), PROCESS (12),
// THREAD (16) and struct rusage_info_v4 (two uint64s of UUID, then fields).
// Samples contain aggregate load and this process's counters.
// No process enumeration. No CPU policy or system settings are changed.
import 'dart:ffi';
import 'dart:io';

final _native = DynamicLibrary.process();
final _usage = _native
    .lookupFunction<
      Int32 Function(Int32, Int32, Pointer<Uint64>),
      int Function(int, int, Pointer<Uint64>)
    >('proc_pid_rusage');
final _clock = _native
    .lookupFunction<Uint64 Function(Int32), int Function(int)>(
      'clock_gettime_nsec_np',
      isLeaf: true,
    );
final _self = _native
    .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
      'pthread_self',
      isLeaf: true,
    );
final _calloc = _native
    .lookupFunction<
      Pointer<Uint64> Function(IntPtr, IntPtr),
      Pointer<Uint64> Function(int, int)
    >('calloc');
final _hostSelf = _native.lookupFunction<Uint32 Function(), int Function()>(
  'mach_host_self',
);
final _load = _native
    .lookupFunction<
      Int32 Function(Pointer<Double>, Int32),
      int Function(Pointer<Double>, int)
    >('getloadavg');
final _hostInfo = _native
    .lookupFunction<
      Int32 Function(
        Uint32,
        Int32,
        Pointer<Uint32>,
        Pointer<Pointer<Uint32>>,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        int,
        Pointer<Uint32>,
        Pointer<Pointer<Uint32>>,
        Pointer<Uint32>,
      )
    >('host_processor_info');
final _task = _native.lookup<Uint32>('mach_task_self_').value;
final _release = _native
    .lookupFunction<
      Int32 Function(Uint32, Uint64, Uint64),
      int Function(int, int, int)
    >('mach_vm_deallocate');
final _pid = pid;
final _port = _hostSelf();
final _r = _calloc(64, 8);
final _buf = _calloc(1, 8).cast<Pointer<Uint32>>();
final _cores = _calloc(1, 4).cast<Uint32>();
final _count = _calloc(1, 4).cast<Uint32>();
final _loads = _calloc(3, 8).cast<Double>();

(int, int) _system() {
  if (_hostInfo(_port, 2, _cores, _buf, _count) != 0) {
    throw StateError('PROCESSOR_CPU_LOAD_INFO');
  }
  final ticks = _buf.value;
  final size = _count.value;
  int busy = 0, idle = 0;
  for (int i = 0; i < size; i += 4) {
    busy += ticks[i] + ticks[i + 1] + ticks[i + 3];
    idle += ticks[i + 2];
  }
  if (_release(_task, ticks.address, size * 4) != 0 ||
      size != _cores.value * 4) {
    throw StateError('unexpected host info');
  }
  return (busy, idle);
}

Map<String, num> measure(void Function(int, int) run, int start, int n) {
  if (!Platform.isMacOS || Abi.current() != Abi.macosArm64) {
    final timer = Stopwatch()..start();
    run(start, start + n);
    timer.stop();
    return {'n': n, 'wall': timer.elapsedTicks * 1000000000 ~/ timer.frequency};
  }
  if (_load(_loads, 3) != 3) throw StateError('getloadavg');
  final beforeTicks = _system();
  final thread = _self();
  if (_usage(_pid, 4, _r) != 0) throw StateError('usage before');
  final instructions = _r[31],
      cycles = _r[32],
      pageIns = _r[6],
      runnable = _r[36];
  final processStart = _clock(12), cpuStart = _clock(16), t0 = _clock(4);
  run(start, start + n);
  final wall = _clock(4) - t0,
      cpu = _clock(16) - cpuStart,
      proc = _clock(12) - processStart;
  if (_usage(_pid, 4, _r) != 0) throw StateError('usage after');
  final afterTicks = _system();
  if (_self() != thread) {
    throw StateError('thread changed in synchronous segment');
  }
  if (cpu <= 0 ||
      wall <= 0 ||
      proc <= 0 ||
      _r[31] <= instructions ||
      _r[32] <= cycles) {
    throw StateError('unavailable segment counters: $wall / $cpu / $proc');
  }
  return {
    'n': n,
    'start': t0,
    'wall': wall,
    'thread': cpu,
    'process': proc,
    'inst': _r[31] - instructions,
    'cycles': _r[32] - cycles,
    'pageins': _r[6] - pageIns,
    'runnableTicks': _r[36] - runnable,
    'load1': _loads[0],
    'load5': _loads[1],
    'busyTicks': afterTicks.$1 - beforeTicks.$1,
    'idleTicks': afterTicks.$2 - beforeTicks.$2,
    'busyEnd': afterTicks.$1,
    'idleEnd': afterTicks.$2,
  };
}
