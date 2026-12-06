#!/usr/bin/env python3
"""Exercise all nine package compositions and the XZ index assembler without tool builds."""
import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('package_parts', ROOT / 'dist/package-parts.py')
parts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parts)


def fixture(path, variant, producer=None):
    flavor, arch = variant.split('-')
    with tarfile.open(path, 'w', format=tarfile.GNU_FORMAT) as t:
        for name in ('cosmocc', 'cosmocc/bin', 'cosmocc/include', 'cosmocc/lib', 'cosmocc/lib/gcc',
                     'cosmocc/lib/clang', 'cosmocc/empty', 'cosmocc/x86_64-linux-cosmo',
                     'cosmocc/x86_64-linux-cosmo/lib', 'cosmocc/include/third_party',
                     'cosmocc/include/third_party/intel', 'cosmocc/include/third_party/intel/clang'):
            m = tarfile.TarInfo(name)
            m.type = tarfile.DIRTYPE
            m.mode = 0o755
            t.addfile(m)
        files = {
            'BUILD_INFO': (variant.encode(), 0o644),
            'include/shared.h': (b'shared across all packages', 0o644),
            'include/third_party/intel/clang/changed.h': (b'old' if flavor == 'gcc' else b'new', 0o644),
            'x86_64-linux-cosmo/lib/libcosmo.a': (b'target library', 0o644),
            'x86_64-linux-cosmo/lib/crt.o': (b'target startup object', 0o644),
            'x86_64-linux-cosmo/lib/libm.a': (b'!<arch>\n', 0o644),
            'aarch64-linux-cosmo/lib/libcosmo.a': (b'arm target library', 0o644),
            'aarch64-linux-cosmo/lib/crt.o': (b'arm startup object', 0o644),
            'aarch64-linux-cosmo/lib/libm.a': (b'!<arch>\n', 0o644),
            'x86_64-linux-cosmo/lib/libdeps.a': (b'AMD64 dependency', 0o644),
            'aarch64-linux-cosmo/lib/libdeps.a': (b'ARM64 dependency', 0o644),
            'include/' + 'a' * 150: (b'GNU long name', 0o644),
            'bin/common': (arch.encode(), 0o755),
            'bin/python': (b'python', 0o755),
            'bin/cmake': (b'cmake', 0o755),
            'posix/bin/sh': (b'shell', 0o755),
            'libexec/git-core/git': (b'git', 0o755),
            'share/git/test': (b'data', 0o644),
            'x86_64-linux-cosmo/include/deps.h': (b'dependency header', 0o644),
            'aarch64-linux-cosmo/include/deps.h': (b'dependency header', 0o644),
            'bin/mode': (b'same bytes', 0o644 if flavor == 'gcc' else 0o755),
            'README.md': (flavor.encode(), 0o644),
        }
        if flavor != 'clang':
            files['lib/gcc/cc1'] = (b'GCC ' + arch.encode(), 0o755)
            files['lib/gcc/libgomp.spec'] = (b'', 0o644)
            files['libexec/gcc/cc1'] = (b'frontend ' + arch.encode(), 0o755)
            files['bin/cosmo-binutils'] = (b'binutils ' + arch.encode(), 0o755)
            files['x86_64-linux-cosmo/lib/libgcov.a'] = (b'gcov ' + arch.encode(), 0o644)
            files['aarch64-linux-cosmo/lib/libgcov.a'] = (b'gcov arm ' + arch.encode(), 0o644)
            files['share/man/man1/x86_64-linux-cosmo-gcc.1'] = (b'GCC manual', 0o644)
            files['share/man/man7/gpl.7'] = (b'GPL manual', 0o644)
        if flavor != 'gcc':
            files['bin/llvm'] = (b'LLVM ' + arch.encode(), 0o755)
            files['lib/clang/header.h'] = (b'clang header', 0o644)
            files['share/clang/test'] = (b'clang data', 0o644)
        for name, (data, mode) in sorted(files.items()):
            m = tarfile.TarInfo('cosmocc/' + name)
            m.size = len(data)
            m.mode = mode
            if producer:
                cls = parts.classify(m)
                if producer in ('gcc', 'llvm', 'userspace') and cls != producer:
                    continue
                target = {'amd64': 'x86_64', 'arm64': 'aarch64'}.get(arch)
                target_dir = f'{target}-linux-cosmo/'
                if producer == 'libc' and (cls != 'base' or not (name.startswith('include/')
                        or name.startswith(target_dir + 'lib/') and not name.endswith('/libdeps.a'))):
                    continue
                if producer == 'deps' and (cls != 'base' or not (name.startswith(target_dir + 'include/')
                        or name == target_dir + 'lib/libdeps.a')):
                    continue
            t.addfile(m, io.BytesIO(data))


def contents(path):
    out = {}
    with tarfile.open(path, 'r|*') as t:
        for m in t:
            if m.name in out:
                raise AssertionError(f'duplicate tar entry: {m.name}')
            out[m.name] = (m.type, m.mode, m.uid, m.gid, m.mtime,
                           t.extractfile(m).read() if m.isfile() else None)
    return out


class Packaging(unittest.TestCase):
    def test_all_variants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            raw = root / 'raw'
            for v in parts.VARIANTS:
                tar = root / (v + '.tar')
                fixture(tar, v)
                parts.split(tar, v, raw)
                meta = root / 'pkg' / v
                meta.mkdir(parents=True)
                (raw / 'parts.json').replace(meta / '.parts.json')
                (raw / 'build-info.tarpart').replace(meta / '.build-info.tarpart')
                (meta / '.build-info').write_bytes(v.encode())
            groups = sorted({g for v in parts.VARIANTS for g in parts.groups(v)})
            for g in groups:
                parts.compress(g, raw / g, root / g, '1MiB')
            for v in parts.VARIANTS:
                archive = root / (v + '.tar.xz')
                parts.assemble(root, v, archive)
                subprocess.run(['xz', '-t', str(archive)], check=True)
                listing = subprocess.check_output(['xz', '--robot', '-l', str(archive)], text=True)
                self.assertEqual(listing.splitlines()[1].split('\t')[1], '1')
                self.assertEqual(contents(archive), contents(root / (v + '.tar')))
            base = json.loads((root / 'part-base/manifest.json').read_text())
            shared = set.intersection(*(set(base[v]['parts']) for v in parts.VARIANTS))
            self.assertTrue(shared, 'expected a base block shared by all nine variants')
            # Missing or mismatched handoffs must fail before an archive is published.
            v = parts.VARIANTS[0]
            meta = root / 'pkg' / v / '.parts.json'
            hashes = json.loads(meta.read_text())
            hashes['part-base'] = '0' * 64
            meta.write_text(json.dumps(hashes))
            with self.assertRaisesRegex(ValueError, 'mismatched records'):
                parts.assemble(root, v, root / 'bad.tar.xz')
            self.assertFalse((root / 'bad.tar.xz').exists())

    def test_early_reuse_and_residual(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Early compressors only see producer data, not the final handoffs. Simulate
            # those inputs with subsets of fixtures, including an old intrinsics header,
            # two overlapping base candidates, and an executable that changes mode.
            for arch in parts.ARCHES:
                for kind in ('gcc', 'llvm', 'userspace'):
                    source = root / 'candidate.tar'
                    fixture(source, 'full-' + arch, kind)
                    log = io.StringIO()
                    with contextlib.redirect_stdout(log):
                        parts.early(source, kind, arch, root / f'early-{kind}-{arch}', '1MiB')
                    self.assertIn(f'### Early compression: {kind}-{arch}', log.getvalue())
                    self.assertIn('Candidate scan/hash:', log.getvalue())
                    candidates = json.loads((root / f'early-{kind}-{arch}/manifest.json').read_text())
                    self.assertEqual(len(candidates), 1)
                    self.assertEqual(candidates[0]['bucket'], 'payload')
            for arch in parts.ARCHES[:2]:
                for kind in ('libc', 'deps'):
                    source = root / 'candidate.tar'
                    fixture(source, 'gcc-' + arch, kind)
                    dest = root / f'early-{kind}-{arch}'
                    parts.early(source, kind, arch, dest, '1MiB')
                    manifest = json.loads((dest / 'manifest.json').read_text())
                    target = {'amd64': 'x86_64', 'arm64': 'aarch64'}[arch]
                    bucket = target + '-linux-cosmo/lib'
                    self.assertEqual({m['bucket'] for m in manifest},
                                     {bucket, 'include', 'intrinsics'} if kind == 'libc' else {bucket})
                    if kind == 'libc':
                        libraries = next(m for m in manifest if m['bucket'] == bucket)
                        self.assertEqual({path for path, _ in libraries['records']},
                                         {f'cosmocc/{bucket}/{name}'
                                          for name in ('libcosmo.a', 'crt.o', 'libm.a')})
            self.assertFalse((root / 'raw').exists())
            for v in parts.VARIANTS:
                tar = root / (v + '.tar')
                fixture(tar, v)
                raw = root / 'raw'
                parts.split(tar, v, raw)
                meta = root / 'pkg' / v
                meta.mkdir(parents=True)
                (raw / 'parts.json').replace(meta / '.parts.json')
                (raw / 'build-info.tarpart').replace(meta / '.build-info.tarpart')
                (meta / '.build-info').write_bytes(v.encode())
            for g in sorted({g for v in parts.VARIANTS for g in parts.groups(v)}):
                log = io.StringIO()
                with contextlib.redirect_stdout(log), mock.patch.object(
                        parts, 'xz_compress', wraps=parts.xz_compress) as xz:
                    parts.compress(g, raw / g, root / g, '1MiB', early_root=root)
                report = log.getvalue()
                self.assertIn(f'### Residual compression: {g}', report)
                self.assertIn('Zstd unpack:', report)
                if g.startswith(('part-gcc-', 'part-llvm-')):
                    self.assertEqual(xz.call_count, 0)
                    self.assertIn('100.0%', report)
                    self.assertIn('n/a (empty)', report)
                    self.assertIn('**Total (0 blocks)** | | 0 | 0 | 0.00 | 0.00 |', report)
                elif g.startswith('part-userspace-'):
                    self.assertGreater(xz.call_count, 0)
                    self.assertIn('record mismatch;', report)
                    self.assertIn('changed record: cosmocc/bin/mode', report)
                elif g == 'part-base':
                    self.assertIn('overlap;', report)
                    self.assertGreater(xz.call_count, 0)
            for v in parts.VARIANTS:
                archive = root / (v + '.tar.xz')
                parts.assemble(root, v, archive)
                subprocess.run(['xz', '-t', str(archive)], check=True)
                self.assertEqual(contents(archive), contents(root / (v + '.tar')))
            for arch in parts.ARCHES:
                for compiler, absent in (('gcc', 'clang'), ('llvm', 'gcc')):
                    manifest = json.loads((root / f'part-{compiler}-{arch}/manifest.json').read_text())
                    self.assertTrue(manifest['full-' + arch]['early'])
                    self.assertFalse(manifest['full-' + arch]['parts'])
                    self.assertFalse(manifest[absent + '-' + arch]['early'])
                users = json.loads((root / f'part-userspace-{arch}/manifest.json').read_text())
                self.assertTrue(users['full-' + arch]['early'])
                self.assertFalse(users['gcc-' + arch]['early'])  # changed mode, so recompress
                self.assertTrue(users['gcc-' + arch]['parts'])
            base = json.loads((root / 'part-base/manifest.json').read_text())
            self.assertTrue(base['full-fat']['early'])
            self.assertTrue(base['full-fat']['parts'])  # new clang intrinsic header
            # The two dependency trees are now compressed together as one shared late block.
            self.assertEqual(len(base['gcc-fat']['parts']), 1)
            headers = root / 'part-base' / base['gcc-fat']['parts'][0]
            decoded = subprocess.check_output(['xz', '-dc', str(headers)]) + parts.EOF
            with tarfile.open(fileobj=io.BytesIO(decoded)) as t:
                self.assertEqual(set(t.getnames()), {
                    'cosmocc/aarch64-linux-cosmo/include/deps.h',
                    'cosmocc/x86_64-linux-cosmo/include/deps.h'})
            self.assertTrue(all(base['gcc-fat']['parts'][0] in base[v]['parts'] for v in parts.VARIANTS))
            # A replaced early cache must not silently change a published package.
            ref = base['full-fat']['early'][0]
            path = root / ref['group'] / ref['part']
            path.write_bytes(path.read_bytes() + b'changed')
            with self.assertRaisesRegex(ValueError, 'cached block changed'):
                parts.assemble(root, 'full-fat', root / 'bad.tar.xz')
            self.assertFalse((root / 'bad.tar.xz').exists())

    def test_early_staging(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            libc = root / 'x86_64/libc'
            (libc / 'include').mkdir(parents=True)
            (libc / 'include/test.h').write_text('header')
            (libc / 'x86_64-linux-cosmo/lib').mkdir(parents=True)
            (libc / 'x86_64-linux-cosmo/lib/libcosmo.a').write_bytes(b'libc')
            env = dict(os.environ, O=str(root), ARCH='x86_64')
            def prepare(kind):
                subprocess.run(['sh', str(ROOT / 'package.sh'), '--early', kind, 'amd64'],
                               env=env, check=True)
                return contents(root / 'early.tar')
            # No opposite libc, compilers, or common tools exist yet.
            c = prepare('libc')
            self.assertIn('cosmocc/include/test.h', c)
            self.assertIn('cosmocc/x86_64-linux-cosmo/lib/libcosmo.a', c)
            deps = root / 'x86_64/tools/deps'
            (deps / 'include').mkdir(parents=True)
            (deps / 'include/test.h').write_text('deps header')
            (deps / 'lib/pkgconfig').mkdir(parents=True)
            (deps / 'lib/libdeps.a').write_bytes(b'deps')
            (deps / 'lib/pkgconfig/test.pc').write_text('prefix=/build/deps\n')
            (deps / 'share/licenses').mkdir(parents=True)
            c = prepare('deps')
            self.assertIn('cosmocc/x86_64-linux-cosmo/lib/libdeps.a', c)
            self.assertEqual(c['cosmocc/x86_64-linux-cosmo/lib/pkgconfig/test.pc'][-1],
                             b'prefix=${pcfiledir}/../..\n')
            # Only the native GCC producer trees and libc loaders exist. The partial layout
            # must not resolve links to another component or require a complete bundle.
            (libc / 'bin').mkdir()
            shutil.copyfile(ROOT / 'dist/ape-arm64.macho', libc / 'bin/ape-arm64.macho')
            for target in ('x86_64', 'aarch64'):
                gcc = root / f'x86_64/tools/gcc-{target}/libexec/gcc/{target}'
                gcc.mkdir(parents=True)
                (gcc / 'cc1').write_text('#!/bin/sh\n# ' + target + '\n')
                (gcc / 'cc1').chmod(0o755)
                shutil.copy2(gcc / 'cc1', gcc / 'zz-copy')
                (gcc / 'missing').symlink_to('not-yet-present')
            c = prepare('gcc')
            self.assertIn('cosmocc/libexec/gcc/x86_64/cc1', c)
            self.assertIn('cosmocc/libexec/gcc/aarch64/cc1', c)
            self.assertNotIn('cosmocc/libexec/gcc/x86_64/zz-copy', c)
            self.assertNotIn('cosmocc/libexec/gcc/x86_64/missing', c)
            self.assertNotIn('cosmocc/include/test.h', c)
            self.assertEqual(c['cosmocc/lib/gcc/libgomp.spec'][-1], b'')
            # Upstream wrappers must be dropped before deduplication (even if regular
            # executable scripts), while unrelated programs and compiler inputs survive.
            wrappers = ('cosmocc', 'cosmoc++', 'unknown-unknown-cosmo-cc',
                        'unknown-unknown-cosmo-c++', 'cosmoar', 'cosmoranlib',
                        'cc', 'gcc', 'ar', 'as', 'ld', 'tar')
            for name in (*wrappers, 'cosmoaddr2line'):
                p = libc / 'bin' / name
                p.write_text('#!/bin/sh\n# ' + name + '\n')
                p.chmod(0o755)
            (deps / 'bin').mkdir()
            (deps / 'bin/curl').write_bytes(b'curl')
            c = prepare('userspace')
            for name in wrappers:
                self.assertNotIn('cosmocc/bin/' + name, c)
                self.assertTrue((libc / 'bin' / name).is_file())  # producer output untouched
            self.assertIn('cosmocc/bin/cosmoaddr2line', c)
            self.assertIn('cosmocc/bin/curl', c)
            self.assertNotIn('cosmocc/lib/gcc/libgomp.spec', c)
            # Canonicalization must keep a stable program even if an obsolete name
            # had the same bytes and would have sorted before it.
            shutil.copy2(libc / 'bin/cosmocc', libc / 'bin/zz-stable')
            c = prepare('userspace')
            self.assertIn('cosmocc/bin/zz-stable', c)
            candidate = root / 'early-userspace-amd64'
            parts.early(root / 'early.tar', 'userspace', 'amd64', candidate, '1MiB')
            self.assertEqual(len(json.loads((candidate / 'manifest.json').read_text())), 1)
            # The real staged tar is the candidate. Simulate final integration by
            # adding replacement metadata; no userspace XZ invocation is needed.
            tree = root / 'cosmocc'
            (tree / 'bin/cosmoar').write_bytes(b'replacement archiver')
            for flavor in parts.FLAVORS:
                variant = flavor + '-amd64'
                (tree / 'BUILD_INFO').write_text(variant)
                final = root / 'final.tar'
                subprocess.run(['tar', '-C', str(root), '--format=gnu', '--sort=name',
                                '--owner=0', '--group=0', '--numeric-owner', '--mtime=@0',
                                '--hard-dereference', '-cf', str(final), 'cosmocc'], check=True)
                parts.split(final, variant, root / 'raw')
            dest = root / 'part-userspace-amd64'
            with mock.patch.object(parts, 'xz_compress', wraps=parts.xz_compress) as xz:
                parts.compress('part-userspace-amd64', root / 'raw/part-userspace-amd64',
                               dest, '1MiB', early_root=root)
            self.assertEqual(xz.call_count, 0)
            for entry in json.loads((dest / 'manifest.json').read_text()).values():
                self.assertEqual(len(entry['early']), 1)
                self.assertFalse(entry['parts'])

    def test_solid_policy(self):
        def member(path):
            return tarfile.TarInfo('cosmocc/' + path)
        for path in ('bin/python', 'bin/cmake', 'bin/curl', 'posix/bin/sh',
                     'libexec/git-core/git', 'share/git/config'):
            self.assertEqual(parts.early_bucket(member(path), 'userspace'), ('userspace', 'payload'))
        for path in ('libexec/gcc/cc1', 'bin/cosmo-binutils', 'lib/gcc/libgomp.spec',
                     'x86_64-linux-cosmo/lib/libgcov.a', 'aarch64-linux-cosmo/lib/libgcov.a',
                     'share/man/man1/aarch64-linux-cosmo-gcc.1', 'share/man/man7/gpl.7'):
            self.assertEqual(parts.early_bucket(member(path), 'gcc'), ('gcc', 'payload'))
            self.assertIsNone(parts.early_bucket(member(path), 'userspace'))
        for path in ('bin/llvm', 'lib/clang/header.h', 'share/clang/test'):
            self.assertEqual(parts.early_bucket(member(path), 'llvm'), ('llvm', 'payload'))
        for target, arch in (('aarch64', 'arm64'), ('x86_64', 'amd64')):
            self.assertIsNone(parts.early_bucket(member(target + '-linux-cosmo/include/deps.h'), 'deps'))
            bucket = target + '-linux-cosmo/lib'
            for name in ('libcosmo.a', 'libcxx.a', 'dbg/libcosmo.a', 'crt.o',
                         'ape.lds', 'libm.a'):
                self.assertEqual(parts.early_bucket(member(f'{bucket}/{name}'), 'libc'),
                                 ('base', bucket))
            self.assertEqual(parts.early_filter('base', bucket, 'fat'), arch)
        self.assertEqual(parts.early_bucket(member('include/shared.h'), 'libc'),
                         ('base', 'include'))
        for path in ('include/third_party/intel/clang/x.h', 'include/third_party/aarch64/clang/x.h'):
            cls, bucket = parts.early_bucket(member(path), 'libc')
            self.assertEqual((cls, bucket), ('base', 'intrinsics'))
            self.assertEqual(parts.early_filter(cls, bucket, 'fat'), 'data')

    def test_workflow_dependencies(self):
        # Check the generated, checked-in graph, not just a claim about the generator.
        workflow = (ROOT / '.github/workflows/ci.yml').read_text()
        needs = {job: set(deps.split(', ')) for job, deps in
                 re.findall(r'^  (\w+):\n    needs: \[([^\]]*)\]', workflow, re.M)}
        def ancestors(job):
            out = set(needs.get(job, ()))
            for dep in tuple(out):
                out.update(ancestors(dep))
            return out
        for arch in ('amd64', 'arm64'):
            self.assertEqual(needs['early_libc_' + arch], {'plan', 'libc_' + arch})
            self.assertEqual(needs['early_deps_' + arch], {'plan', 'deps_' + arch})
        for host in parts.ARCHES:
            self.assertFalse(any(j.startswith(('llvm_', 'tools_', 'package_', 'compress_'))
                                 for j in ancestors('early_gcc_' + host)))
            self.assertFalse(any(j.startswith(('gcc_', 'tools_', 'package_', 'compress_'))
                                 for j in ancestors('early_llvm_' + host)))
            self.assertFalse(any(j.startswith('gcc_') for j in ancestors('package_clang_' + host)))
            self.assertFalse(any(j.startswith('early_') for j in ancestors('package_full_' + host)))
        self.assertEqual({j for j in needs['compress_base'] if j.startswith('early_')},
                         {f'early_{k}_{a}' for k in ('libc', 'deps') for a in ('amd64', 'arm64')})
        self.assertIn('libc_amd64', needs['early_llvm_arm64'])  # actual macOS loader dependency
        self.assertNotIn('libc_arm64', ancestors('early_llvm_amd64'))
        self.assertIn('gcc_amd64', needs['early_gcc_fat'])
        self.assertIn('gcc_arm64', needs['early_gcc_fat'])
        self.assertNotIn('pkgconf_amd64', ancestors('early_deps_amd64'))
        for kind in ('gcc', 'llvm', 'userspace'):
            for host in parts.ARCHES:
                self.assertIn(f'early_{kind}_{host}', needs[f'compress_{kind}_{host}'])
                self.assertIn(f'compress_{kind}_{host}', needs['release'])

    def test_join(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            streams = []
            for i, data in enumerate((b'a' * 10000, b'b' * 20000, b'')):
                p = root / str(i)
                p.write_bytes(subprocess.check_output(['xz', '-T1', '--check=crc64', '--block-size=4096',
                                                       '-0', '-c'], input=data))
                streams.append(p)
            out = io.BytesIO()
            parts.join(streams, out)
            self.assertEqual(subprocess.check_output(['xz', '-dc'], input=out.getvalue()),
                             b'a' * 10000 + b'b' * 20000)
            p = root / 'bad'
            p.write_bytes(streams[0].read_bytes() + streams[1].read_bytes())
            with self.assertRaises(ValueError):
                parts.join([p], io.BytesIO())
            p.write_bytes(streams[0].read_bytes()[:-1])
            with self.assertRaises(ValueError):
                parts.join([p], io.BytesIO())
            p.write_bytes(subprocess.check_output(['xz', '--check=crc32', '-c'], input=b'wrong check'))
            with self.assertRaises(ValueError):
                parts.join([p], io.BytesIO())

    def test_reject_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            p = root / 'bad.tar'
            with tarfile.open(p, 'w', format=tarfile.GNU_FORMAT) as t:
                m = tarfile.TarInfo('cosmocc/link')
                m.type = tarfile.SYMTYPE
                m.linkname = 'target'
                t.addfile(m)
            with self.assertRaisesRegex(ValueError, 'unsupported tar entry'):
                parts.split(p, 'full-fat', root / 'raw')


if __name__ == '__main__':
    unittest.main()
