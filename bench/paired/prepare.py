"""Emit ordinary Dart programs. No benchmark adapters in the write loop."""
from pathlib import Path
import hashlib
import os
import re
import shutil
import signal
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
ALIEN = 'package:alien_signals/'
AOT_PACKAGES = {
    'void': ('void_signals', '1.0.0'),
    'jolt': ('jolt', '3.2.2'),
    'beacon': ('state_beacon_core', '3.1.5'),
    'preact': ('preact_signals', '7.0.0'),
    'signals': ('signals_core', '7.0.0'),
}
PUB = """name: signals_pair
publish_to: none
environment:
  sdk: ^3.12.0
"""


def command(*argv, cwd=ROOT):
    # The test host launches its own VM. Stop both when the daily limit fires.
    with subprocess.Popen(argv, cwd=cwd, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, start_new_session=os.name == 'posix') as proc:
        try:
            output, _ = proc.communicate()
        except (SystemExit, KeyboardInterrupt):
            if os.name == 'posix':
                os.killpg(proc.pid, signal.SIGTERM)
            else:
                proc.terminate()
            raise
    if proc.returncode:
        raise RuntimeError(f"{argv}:\n{output[-4000:]}")
    return output


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def expand_constructors(source):
    # DartNative 1.13.x ships Dart 3.12. Expand only this package's Dart 3.13
    # concise constructors, keeping its actual graph and method bodies.
    def expand(match):
        prefix, name, generic, args, extends, end = match.groups()
        fields, params = [], []
        for arg in re.sub(r'///.*', '', args).split(','):
            arg = arg.strip()
            if not arg:
                continue
            required = 'required ' if arg.startswith('required ') else ''
            arg = arg.removeprefix(required)
            if arg.startswith('super.'):
                params.append(required + arg)
            else:
                kind, field = arg.rsplit(' ', 1)
                fields.append(kind.removeprefix('var ') + ' ' + field + ';')
                params.append(required + 'this.' + field)
        return (prefix + name + generic + extends + ' {\n  ' + name +
                '({' + ', '.join(params) + '});\n  ' + '\n  '.join(fields) +
                ('\n}' if end == ';' else '\n'))

    source = re.sub(r'class const (\w+)\(\)([^\n{]*)\{',
                    r'class \1\2 { const \1();', source)
    source = source.replace(
        'class _RetryDependency(final ComputedNode<Object?> owner)\n'
        '    extends ReactiveNode {\n  this :',
        'class _RetryDependency extends ReactiveNode {\n'
        '  final ComputedNode<Object?> owner;\n  _RetryDependency(this.owner) :')
    return re.sub(r'^((?:(?:final|abstract) )?class )(\w+)(<T>|)\(\{([^}]+)\}\)([^;{]*)([;{])',
                  expand, source, flags=re.M)


def snapshot(folder):
    """Freeze the current working tree once, including uncommitted Dart files."""
    source = ROOT / 'lib'
    files = {}
    for file in sorted(source.rglob('*.dart')):
        path = folder / file.relative_to(source)
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, path)
        files[str(file.relative_to(ROOT))] = digest(path)
    return files


def jit_library(source, folder, alias):
    for file in source.rglob('*.dart'):
        path = folder / file.relative_to(source)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(expand_constructors(file.read_text()).replace(ALIEN, alias))


def template(inputs, name):
    # Match code across lines even when the checkout uses CRLF.
    return inputs[name].decode().replace('\r\n', '\n')


def graphs(inputs, peer, package=ALIEN, only=None, *, system=False):
    code = template(inputs, 'listeners.dart' if system else 'graphs.dart')
    if only:
        code = re.sub(r"^  '(\w+)': .*\n",
                      lambda m: m[0] if m[1] in only else '', code, flags=re.M)
    # AUDIT is a compile-time flag. Compare getter counts at every setter
    # return without installing a callback or branching in the timed build.
    code = re.sub(r'computed\(\(_\) => (.*)\)', r'computed((_) { return \1; })', code)
    code = code.replace('computed((_) {', 'computed((_) { if (audit) out.evaluations++;')

    def write(match):
        indent, setter, unobserved = match.groups()
        lines = [setter]
        if peer == 'beacon' and not unobserved:
            lines.append('BeaconScheduler.flush();')
        lines.append("if (audit) out.events.add('|${out.evaluations}');")
        return '\n'.join(indent + line for line in lines)

    code = re.sub(r'^( +)(.*\.set\(.*\);|.*\.value = .*;)( // Unobserved\.)?$', write, code, flags=re.M)
    if system:
        if peer == 'candidate':
            return code.replace("'fixed_signal.dart'", f"'{package}fixed_signal.dart'")
        return (code.replace("'fixed_signal.dart'", "'package:dartnative/dartnative.dart'")
                .replace('FixedSignal(', 'signal('))
    if peer == 'candidate':
        return code.replace(ALIEN, package).replace('.call()', '()')

    library = 'dartnative' if peer == 'native' else AOT_PACKAGES[peer][0]
    code = code.replace(ALIEN + 'alien_signals.dart', f'package:{library}/{library}.dart')
    code = re.sub(r'\.set\((.*)\);', r'.value = \1;', code.replace('.call()', '.value'))
    if peer == 'void':
        return code.replace('stop()', 'stop.stop()')

    code = code.replace('computed((_)', 'computed(()')
    if peer in ('native', 'beacon'):
        code = code.replace('// Release page computeds.',
                            'for (final label in labels) { label.dispose(); }')
    if peer == 'jolt':
        code = re.sub(r'\b(signal|computed|effect)(?=[(<])', lambda m: m[0].title(), code)
        code = code.replace('stop()', 'stop.dispose()')
    if peer == 'beacon':
        code = re.sub(r'\bsignal(?=[(<])', 'Beacon.writable', code)
        code = code.replace('computed(', 'Beacon.derived(').replace('effect(', 'Beacon.effect(')
        # Defer flushing until the graph has been invalidated completely.
        # The unobserved write loop has no effect queue to drain.
        code = code.replace('  return (\n    run:', '  BeaconScheduler.flush();\n  return (\n    run:')
        code = code.replace('// Finish initial delivery before editing the theme.',
                            'BeaconScheduler.flush();')
    return code


def copy_shared(folder, inputs):
    folder.mkdir(parents=True, exist_ok=True)
    for name in ('clock.dart', 'work.dart'):
        (folder / name).write_bytes(inputs[name])


def prepare_jit(root, dn, source, inputs, roles, names, *, system=False):
    test = root / 'test'
    copy_shared(test, inputs)
    (root / 'pubspec.yaml').write_text(PUB + '''dependencies:
  dartnative: ^1.0.0
dev_dependencies:
  test: ^1.25.0
''')
    for key, role in zip('ab', roles):
        package = f'package:signals_pair/{key}/'
        if role == 'candidate':
            dest = root / 'lib' / key
            jit_library(source, dest, package)
            if system:
                fixed = template(inputs, 'fixed_signal.dart')
                (dest / 'fixed_signal.dart').write_text(fixed.replace(ALIEN, package))
        (test / f'{key}.dart').write_text(graphs(inputs, role, package, names, system=system))
    host = template(inputs, 'host.dart.in')
    (test / 'ab_test.dart').write_text(host)
    (test / 'ba_test.dart').write_text(host.replace(
        "import 'a.dart' as a;\nimport 'b.dart' as b;",
        "import 'b.dart' as b;\nimport 'a.dart' as a;"))
    command(dn, 'pub', 'get', '--offline', cwd=root)


def prepare_aot(root, dart, source, inputs, role):
    copy_shared(root / 'bin', inputs)
    worker = template(inputs, 'worker.dart')
    spec = PUB.replace('^3.12.0', '^3.13.0')
    if role == 'candidate':
        spec = spec.replace('signals_pair', 'alien_signals')
        shutil.copytree(source, root / 'lib')
    else:
        library, version = AOT_PACKAGES[role]
        spec += f'dependencies:\n  {library}: {version}\n'
        if role == 'beacon':
            worker = (f"import 'package:{library}/{library}.dart';\n" +
                      worker.replace('void main() {', 'void main() {\n  BeaconScheduler.setScheduler(() {});'))
    (root / 'bin/worker.dart').write_text(worker)
    (root / 'pubspec.yaml').write_text(spec)
    command(dart, 'pub', 'get', '--offline', cwd=root)


def compile_aot(root, dart, inputs, role, name, names):
    (root / 'bin/graphs.dart').write_text(graphs(
        inputs, role, only=names if name in ('all', 'audit') else [name]))
    args = ['-DAUDIT=true'] if name == 'audit' else []
    command(dart, 'compile', 'exe', *args, 'bin/worker.dart', '-o', name, cwd=root)
    return digest(root / name)
