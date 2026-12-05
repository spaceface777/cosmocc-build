#!/usr/bin/env python3
"""Exercise all nine package compositions and the XZ index assembler without tool builds."""
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('package_parts',
                                              Path(__file__).resolve().parents[1] / 'dist/package-parts.py')
parts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parts)


def fixture(path, variant):
    flavor, arch = variant.split('-')
    with tarfile.open(path, 'w', format=tarfile.GNU_FORMAT) as t:
        for name in ('cosmocc', 'cosmocc/bin', 'cosmocc/include', 'cosmocc/lib', 'cosmocc/lib/gcc',
                     'cosmocc/lib/clang', 'cosmocc/empty'):
            m = tarfile.TarInfo(name)
            m.type = tarfile.DIRTYPE
            m.mode = 0o755
            t.addfile(m)
        files = {
            'BUILD_INFO': (variant.encode(), 0o644),
            'include/shared.h': (b'shared across all packages', 0o644),
            'include/changed.h': (b'old' if flavor == 'gcc' else b'new', 0o644),
            'include/' + 'a' * 150: (b'GNU long name', 0o644),
            'bin/common': (arch.encode(), 0o755),
            'bin/mode': (b'same bytes', 0o644 if flavor == 'gcc' else 0o755),
            'README.md': (flavor.encode(), 0o644),
        }
        if flavor != 'clang':
            files['lib/gcc/cc1'] = (b'GCC ' + arch.encode(), 0o755)
        if flavor != 'gcc':
            files['bin/llvm'] = (b'LLVM ' + arch.encode(), 0o755)
        for name, (data, mode) in sorted(files.items()):
            m = tarfile.TarInfo('cosmocc/' + name)
            m.size = len(data)
            m.mode = mode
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
