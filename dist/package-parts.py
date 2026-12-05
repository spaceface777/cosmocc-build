#!/usr/bin/env python3
"""Split deterministic GNU tar records, share identical records, and join XZ blocks.

The raw handoff is zstd-compressed, self-contained tar files. The final fragments
are CRC64 XZ streams of tar records without a terminator. Only the assembler
writes a terminator; it copies the XZ blocks and constructs a single index.
"""
import argparse
import collections
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tarfile
import tempfile
import zlib

ARCHES = ('amd64', 'arm64', 'fat')
FLAVORS = ('full', 'gcc', 'clang')
VARIANTS = tuple(f'{f}-{a}' for a in ARCHES for f in FLAVORS)
KINDS = ('metadata', 'base', 'userspace', 'gcc', 'llvm')
CHUNK = 4 * 1024 * 1024
EOF = bytes(1024)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def groups(variant):
    arch = variant.rsplit('-', 1)[1]
    return [f'part-{k}' if k == 'base' else f'part-{k}-{arch}' for k in KINDS]


def classify(member):
    # Classification affects compression locality only, never file ownership.
    # Even within a class, share only byte-identical complete tar records.
    p = member.name.removeprefix('cosmocc/')
    if (member.isdir() or '/' not in p or p.startswith(('share/cosmocc/', 'share/licenses/'))
            or p in ('bin/cosmocc-env.exe', 'bin/fatcosmocc', 'bin/cosmoar')
            or re.match(r'bin/[^/]+-unknown-cosmo-', p)):
        return 'metadata'
    if (p.startswith(('lib/gcc/', 'libexec/gcc/', 'lib/bfd-plugins/'))
            or re.match(r'bin/(aarch64|x86_64)-linux-cosmo-', p)
            or p == 'bin/cosmo-binutils'):
        return 'gcc'
    if p.startswith(('lib/clang/', 'lib/clang-runtimes/', 'share/clang/')) or p in (
            'bin/llvm', 'bin/clang-format-23', 'bin/git-clang-format') or p.startswith('bin/clang-format-'):
        return 'llvm'
    # Target libraries and headers are shared across host architectures, unlike the libc's
    # host-side executables (apelink, zipobj, etc.), which belong with userspace.
    if p.startswith(('include/', 'aarch64-linux-cosmo/', 'x86_64-linux-cosmo/', 'bin/ape-')) or p == 'bin/ape.macho':
        return 'base'
    return 'userspace'


def chunks(f, offset, size):
    f.seek(offset)
    while size:
        b = f.read(min(CHUNK, size))
        require(bool(b), 'truncated input')
        yield b
        size -= len(b)


def records(path):
    """Return complete record spans, including GNU long-name headers and data padding."""
    end = 0
    seen = set()
    with tarfile.open(path, 'r:') as tar, open(path, 'rb') as raw:
        for m in tar:
            require(m.isfile() or m.isdir(), f'unsupported tar entry: {m.name}')
            require(m.type in (tarfile.REGTYPE, tarfile.AREGTYPE, tarfile.DIRTYPE),
                    f'unsupported tar type: {m.name}')
            require(m.name == 'cosmocc' or m.name.startswith('cosmocc/'), f'bad path: {m.name}')
            require(not m.isdir() or m.size == 0, f'nonempty directory record: {m.name}')
            require('..' not in m.name.split('/') and m.name not in seen, f'duplicate/bad path: {m.name}')
            seen.add(m.name)
            require(m.offset == end and not m.pax_headers, f'unsupported tar headers: {m.name}')
            end = m.offset_data + (m.size + 511) // 512 * 512
            yield m, m.offset, end - m.offset
        size = os.fstat(raw.fileno()).st_size - end
        require(size >= len(EOF) and size % 512 == 0, 'missing tar terminator')
        require(all(not any(b) for b in chunks(raw, end, size)), 'nonzero trailing tar data')


def fingerprint(entries):
    # The per-record digests include the path, type, mode and bytes; sorting makes the
    # fingerprint independent of the order in which the shared blocks are assembled.
    return hashlib.sha256(b''.join(digest for _, digest in sorted(entries))).hexdigest()


def split(archive, variant, dest):
    """Prepare one raw handoff per class (including empty ones)."""
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest) as tmp, contextlib.ExitStack() as stack:
        paths = {k: Path(tmp) / k for k in KINDS}
        outputs = {k: stack.enter_context(p.open('wb')) for k, p in paths.items()}
        fingerprints = {k: [] for k in KINDS}
        info = dest / 'build-info.tarpart'
        info.unlink(missing_ok=True)
        with open(archive, 'rb') as src:
            for m, offset, size in records(archive):
                # BUILD_INFO names a particular pipeline. Keep its exact record beside the
                # package's other metadata, not in the reusable compressed groups.
                if m.name == 'cosmocc/BUILD_INFO':
                    require(m.isfile(), 'BUILD_INFO is not a regular file')
                    with info.open('wb') as out:
                        for b in chunks(src, offset, size):
                            out.write(b)
                    continue
                k = classify(m)
                h = hashlib.sha256()
                for b in chunks(src, offset, size):
                    outputs[k].write(b)
                    h.update(b)
                fingerprints[k].append((m.name, h.digest()))
        require(info.is_file(), 'missing BUILD_INFO')
        (dest / 'parts.json').write_text(json.dumps({g: fingerprint(fingerprints[k])
                                                  for k, g in zip(KINDS, groups(variant))},
                                                 sort_keys=True) + '\n')
        for k, group in zip(KINDS, groups(variant)):
            outputs[k].write(EOF)
            outputs[k].close()
            out = dest / group / (variant + '.tar.zst')
            out.parent.mkdir(exist_ok=True)
            subprocess.run(['zstd', '-q', '-1', '-T1', '-f', str(paths[k]), '-o', str(out)], check=True)


def xz_compress(src, dest, arch, dictionary):
    filters = {'amd64': ['--x86'], 'arm64': ['--arm64'], 'fat': ['--x86', '--arm64']}[arch]
    env = {k: v for k, v in os.environ.items() if k not in ('XZ_OPT', 'XZ_DEFAULTS')}
    with open(dest, 'wb') as out:
        subprocess.run(['xz', '-T1', '--check=crc64', '--no-adjust', *filters,
                        f'--lzma2=preset=9,dict={dictionary}', '-c', str(src)], stdout=out,
                       env=env, check=True)
    subprocess.run(['xz', '-t', str(dest)], env=env, check=True)


def compress(group, source, dest, dictionary):
    """One job per class/architecture. Partition records by exact variant membership."""
    variants = [v for v in VARIANTS if group in groups(v)]
    require(bool(variants), f'unknown group: {group}')
    require({p.name for p in source.glob('*.tar.zst')} == {v + '.tar.zst' for v in variants},
            f'{group}: missing or unexpected input variants')
    dest.mkdir(parents=True, exist_ok=True)
    arch = 'fat' if group == 'part-base' else group.rsplit('-', 1)[1]
    manifest = {v: {'parts': []} for v in variants}
    with tempfile.TemporaryDirectory(dir=dest) as tmp, contextlib.ExitStack() as stack:
        # (path, record digest) -> (source variant, offset, length, membership)
        unique = {}
        raw = {}
        for v in variants:
            path = Path(tmp) / v
            with path.open('wb') as out:
                subprocess.run(['zstd', '-qdc', str(source / (v + '.tar.zst'))], stdout=out, check=True)
            f = raw[v] = stack.enter_context(path.open('rb'))
            fingerprints = []
            for m, offset, size in records(path):
                h = hashlib.sha256()
                for b in chunks(f, offset, size):
                    h.update(b)
                key = (m.name, h.digest())
                fingerprints.append(key)
                if key not in unique:
                    unique[key] = (v, offset, size, [])
                unique[key][3].append(v)
            manifest[v]['sha256'] = fingerprint(fingerprints)
        subsets = collections.defaultdict(list)
        for (name, _), (v, offset, size, members) in unique.items():
            subsets[tuple(members)].append((name, v, offset, size))
        # Common records first, then variant-specific records. Every original path occurs once
        # in its variant; directories are in the metadata class, before the other classes.
        for i, members in enumerate(sorted(subsets, key=lambda x: (-len(x), x))):
            part = Path(tmp) / 'part'
            with part.open('wb') as out:
                for _, v, offset, size in sorted(subsets[members]):
                    for b in chunks(raw[v], offset, size):
                        out.write(b)
            name = f'{i:02d}.xz'
            xz_compress(part, dest / name, arch, dictionary)
            print(f'{group}/{name}: {part.stat().st_size} -> {(dest / name).stat().st_size} bytes ({", ".join(members)})', flush=True)
            for v in members:
                manifest[v]['parts'].append(name)
    (dest / 'manifest.json').write_text(json.dumps(manifest, sort_keys=True) + '\n')


def crc(b):
    return struct.pack('<I', zlib.crc32(b))


def vli(n):
    require(0 <= n < 1 << 63, 'XZ VLI out of range')
    out = bytearray()
    while n >= 128:
        out.append((n & 127) | 128)
        n >>= 7
    out.append(n)
    return out


def read_vli(b, p):
    n = 0
    for i in range(9):
        require(p < len(b), 'truncated XZ VLI')
        x = b[p]
        p += 1
        n |= (x & 127) << (7 * i)
        if x < 128:
            require(i == 0 or x != 0, 'noncanonical XZ VLI')
            return n, p
    raise ValueError('invalid XZ VLI')


def join(paths, out):
    """Copy blocks from unpadded single-stream CRC64 XZ files, rebuilding the index."""
    records = []
    flags = b'\x00\x04'
    header = b'\xfd7zXZ\x00' + flags + crc(flags)
    out.write(header)
    for path in paths:
        with open(path, 'rb') as f:
            size = os.fstat(f.fileno()).st_size
            require(size >= 32 and size % 4 == 0 and f.read(12) == header, f'{path}: bad XZ header')
            f.seek(-12, os.SEEK_END)
            footer = f.read(12)
            require(footer[-2:] == b'YZ' and footer[:4] == crc(footer[4:10]) and
                    footer[8:10] == flags, f'{path}: bad XZ footer')
            length = (struct.unpack('<I', footer[4:8])[0] + 1) * 4
            end = size - 12 - length
            require(end >= 12 and length >= 8, f'{path}: bad XZ index size')
            f.seek(end)
            idx = f.read(length)
            require(idx[0] == 0 and idx[-4:] == crc(idx[:-4]), f'{path}: bad XZ index CRC')
            data = idx[:-4]
            count, p = read_vli(data, 1)
            require(count <= (len(data) - p) // 2, f'{path}: bad XZ record count')
            blocks = 0
            for _ in range(count):
                c, p = read_vli(data, p)
                u, p = read_vli(data, p)
                require(c >= 5, f'{path}: invalid XZ block size')
                records.append((c, u))
                blocks += (c + 3) & ~3
            require(len(data) - p <= 3 and not any(data[p:]) and blocks == end - 12,
                    f'{path}: XZ index does not describe exactly one stream')
            for b in chunks(f, 12, blocks):
                out.write(b)
    index = bytearray(b'\0') + vli(len(records))
    for c, u in records:
        index += vli(c) + vli(u)
    index += bytes(-len(index) % 4)
    index += crc(index)
    out.write(index)
    footer = struct.pack('<I', len(index) // 4 - 1) + flags
    out.write(crc(footer) + footer + b'YZ')


def assemble(root, variant, output):
    paths = []
    meta = root / 'pkg' / variant
    fingerprints = json.loads((meta / '.parts.json').read_text())
    require(set(fingerprints) == set(groups(variant)), f'{variant}: wrong groups in metadata')
    for group in groups(variant):
        d = root / group
        manifest = json.loads((d / 'manifest.json').read_text())
        entry = manifest[variant]
        require(entry['sha256'] == fingerprints[group], f'{variant}: mismatched records in {group}')
        require(len(set(entry['parts'])) == len(entry['parts']), f'{group}: duplicate parts')
        for name in entry['parts']:
            require(re.fullmatch(r'\d+\.xz', name), f'{group}: invalid part name')
            paths.append(d / name)
    tail = (meta / '.build-info.tarpart').read_bytes() + EOF
    with tarfile.open(fileobj=io.BytesIO(tail), mode='r:') as tar:
        members = tar.getmembers()
        require(len(members) == 1 and members[0].name == 'cosmocc/BUILD_INFO' and members[0].isfile(),
                f'{variant}: invalid BUILD_INFO record')
        require(tar.extractfile(members[0]).read() == (meta / '.build-info').read_bytes(),
                f'{variant}: BUILD_INFO differs from package metadata')
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        end = Path(tmp) / 'eof.xz'
        # A tiny independent stream for the release-specific BUILD_INFO and tar terminator.
        with end.open('wb') as f:
            subprocess.run(['xz', '-T1', '--check=crc64', '-0', '-c'],
                           input=tail, stdout=f,
                           check=True, env={k: v for k, v in os.environ.items()
                                            if k not in ('XZ_OPT', 'XZ_DEFAULTS')})
        target = Path(tmp) / 'archive'
        with target.open('wb') as f:
            join([*paths, end], f)
        target.replace(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('split')
    p.add_argument('archive', type=Path)
    p.add_argument('variant', choices=VARIANTS)
    p.add_argument('dest', type=Path)
    p = sub.add_parser('compress')
    p.add_argument('group')
    p.add_argument('source', type=Path)
    p.add_argument('dest', type=Path)
    p.add_argument('--dictionary', default='256MiB')
    p = sub.add_parser('assemble')
    p.add_argument('root', type=Path)
    p.add_argument('variant', choices=VARIANTS)
    p.add_argument('output', type=Path)
    a = vars(parser.parse_args())
    command = a.pop('command')
    {'split': split, 'compress': compress, 'assemble': assemble}[command](**a)


if __name__ == '__main__':
    main()
