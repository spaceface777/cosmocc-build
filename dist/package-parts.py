#!/usr/bin/env python3
"""Split deterministic GNU tar records, share identical records, and join XZ blocks.

Producer jobs compress candidate records before the complete packages exist. The
raw handoff from the tested final trees is zstd-compressed, self-contained tar.
Each final group reuses exact candidate blocks and compresses remaining records.
All fragments are CRC64 XZ streams without a tar terminator. The assembler
writes one terminator, copies the XZ blocks and constructs a single index.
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
import time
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
            or p == 'bin/cosmo-binutils'
            or re.fullmatch(r'(aarch64|x86_64)-linux-cosmo/lib/libgcov\.a', p)
            or re.fullmatch(r'share/man/man1/(aarch64|x86_64)-linux-cosmo-[^/]+\.1', p)
            or p in ('share/man/man7/fsf-funding.7', 'share/man/man7/gfdl.7',
                     'share/man/man7/gpl.7')):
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


def metric(line):
    # The host-side CI wrapper copies these lines to the GitHub job summary. Keep
    # timings out of the manifests and payloads so cache contents stay deterministic.
    print(f'package-metrics: {line}', flush=True)


def adoption(reused, total):
    return f'{100 * reused / total:.1f}%' if total else 'n/a (empty)'


def xz_compress(src, dest, arch, dictionary):
    filters = {'amd64': ['--x86'], 'arm64': ['--arm64'], 'fat': ['--x86', '--arm64'],
               'data': []}[arch]
    env = {k: v for k, v in os.environ.items() if k not in ('XZ_OPT', 'XZ_DEFAULTS')}
    start = time.perf_counter()
    with open(dest, 'wb') as out:
        subprocess.run(['xz', '-T1', '--check=crc64', '--no-adjust', *filters,
                        f'--lzma2=preset=9,dict={dictionary}', '-c', str(src)], stdout=out,
                       env=env, check=True)
    compressed = time.perf_counter()
    subprocess.run(['xz', '-t', str(dest)], env=env, check=True)
    return compressed - start, time.perf_counter() - compressed


def early_groups(group):
    """The producer caches that can supply this final group, independent of package variants."""
    if group == 'part-base':
        return [f'early-{k}-{a}' for k in ('libc', 'deps') for a in ARCHES[:2]]
    _, kind, arch = group.split('-')
    return [f'early-{kind}-{arch}'] if kind in ('gcc', 'llvm', 'userspace') else []


def early_bucket(member, kind):
    """Group related stable records; keep likely integration differences out of large blocks."""
    if not member.isfile():
        return None
    cls = classify(member)
    if cls != ('base' if kind in ('libc', 'deps') else kind):
        return None
    p = member.name.removeprefix('cosmocc/')
    # Compress the stable payload of each host producer together. The early job
    # already has every record; splitting by size or directory only resets the
    # dictionary and does not provide either parallelism or independent cache keys.
    if cls in ('gcc', 'llvm', 'userspace'):
        return cls, 'payload'
    # The two libc producers overlap in include/. Keep that tree separate from
    # the disjoint target libraries. Intrinsics are replaced in LLVM flavors.
    if p.startswith(('include/third_party/intel/clang/', 'include/third_party/aarch64/clang/')):
        return cls, 'intrinsics'
    if p.startswith(('x86_64-linux-cosmo/', 'aarch64-linux-cosmo/')):
        bucket = '/'.join(p.split('/')[:2])
        # Both dependency include trees are nearly identical. Leave these small
        # records to the existing shared-base residual job, which sees both targets
        # and can compress them once in one dictionary without a new dependency.
        if kind == 'deps' and bucket.endswith('/include'):
            return None
        return cls, bucket
    return cls, p.split('/')[0]


def early_filter(cls, bucket, arch):
    if cls != 'base':
        return arch
    # Target object code is independent of the host that built it. Do not run
    # an unrelated ISA's BCJ filter over it. Headers are plain data.
    if bucket == 'x86_64-linux-cosmo/lib':
        return 'amd64'
    if bucket == 'aarch64-linux-cosmo/lib':
        return 'arm64'
    if bucket in ('include', 'intrinsics'):
        return 'data'
    return 'fat'


def early(archive, kind, arch, dest, dictionary):
    """Compress a producer's candidate records before any final package is available."""
    require(kind in ('libc', 'deps', 'gcc', 'llvm', 'userspace'), 'invalid producer')
    dest.mkdir(parents=True, exist_ok=True)
    start = time.perf_counter()
    buckets = collections.defaultdict(list)
    with archive.open('rb') as src, tempfile.TemporaryDirectory(dir=dest) as tmp:
        for m, offset, size in records(archive):
            bucket = early_bucket(m, kind)
            if bucket is not None:
                h = hashlib.sha256()
                for b in chunks(src, offset, size):
                    h.update(b)
                buckets[bucket].append((m.name, h.hexdigest(), offset, size))
        scanned = time.perf_counter() - start
        manifest = []
        xz_seconds = check_seconds = 0.0
        raw_bytes = compressed_bytes = 0
        metric(f'### Early compression: {kind}-{arch}')
        metric('')
        metric('| Block / bucket | Raw bytes | XZ bytes | XZ (s) | Check (s) |')
        metric('| --- | ---: | ---: | ---: | ---: |')
        for i, ((cls, bucket), entries) in enumerate(sorted(buckets.items())):
            part = Path(tmp) / 'part'
            with part.open('wb') as out:
                for _, _, offset, size in entries:
                    for b in chunks(src, offset, size):
                        out.write(b)
            name = f'{i:02d}.xz'
            filter_arch = early_filter(cls, bucket, arch)
            xz_s, check_s = xz_compress(part, dest / name, filter_arch, dictionary)
            xz_seconds += xz_s
            check_seconds += check_s
            raw_bytes += part.stat().st_size
            compressed_bytes += (dest / name).stat().st_size
            metric(f'| {name}: {cls}/{bucket} | {part.stat().st_size} | {(dest / name).stat().st_size} '
                   f'| {xz_s:.2f} | {check_s:.2f} |')
            with (dest / name).open('rb') as f:
                digest = hashlib.file_digest(f, 'sha256').hexdigest()
            manifest.append(dict(part=name, cls=cls, bucket=bucket, sha256=digest,
                                 size=part.stat().st_size,
                                 records=[[n, h] for n, h, _, _ in entries]))
            print(f'early {kind}-{arch}/{name}: {bucket}: {part.stat().st_size} -> '
                  f'{(dest / name).stat().st_size} bytes (filter={filter_arch})', flush=True)
        (dest / 'manifest.json').write_text(json.dumps(manifest, sort_keys=True) + '\n')
    elapsed = time.perf_counter() - start
    metric(f'| **Total ({len(manifest)} blocks)** | {raw_bytes} | {compressed_bytes} '
           f'| {xz_seconds:.2f} | {check_seconds:.2f} |')
    metric('')
    metric(f'Candidate scan/hash: {scanned:.2f}s; total early Python stage: {elapsed:.2f}s.')


def candidates(group, root):
    if root is None:
        return []
    cls = group.split('-')[1]
    entries = []
    for producer in early_groups(group):
        d = root / producer
        for item in json.loads((d / 'manifest.json').read_text()):
            if item['cls'] != cls:
                continue
            name = item['part']
            require(re.fullmatch(r'\d+\.xz', name), f'{producer}: invalid early part name')
            keys = {(n, bytes.fromhex(h)) for n, h in item['records']}
            require(len(keys) == len(item['records']) and len({n for n, _ in keys}) == len(keys),
                    f'{producer}: duplicate early records')
            require(keys, f'{producer}: empty early block')
            entries.append((item['size'], producer, name, item['sha256'], keys))
    # Prefer larger blocks and break ties deterministically. Each variant independently
    # adopts an entire block or none of it. Never select overlapping records.
    return sorted(entries, key=lambda x: (-x[0], x[1], x[2]))


def compress(group, source, dest, dictionary, early_root=None):
    """One job per class/architecture. Partition records by exact variant membership."""
    variants = [v for v in VARIANTS if group in groups(v)]
    require(bool(variants), f'unknown group: {group}')
    require({p.name for p in source.glob('*.tar.zst')} == {v + '.tar.zst' for v in variants},
            f'{group}: missing or unexpected input variants')
    dest.mkdir(parents=True, exist_ok=True)
    arch = 'fat' if group == 'part-base' else group.rsplit('-', 1)[1]
    manifest = {v: {'parts': [], 'early': []} for v in variants}
    start = time.perf_counter()
    with tempfile.TemporaryDirectory(dir=dest) as tmp, contextlib.ExitStack() as stack:
        # (path, record digest) -> (source variant, offset, length, membership)
        unique = {}
        raw = {}
        zstd_seconds = hash_seconds = 0.0
        for v in variants:
            phase = time.perf_counter()
            path = Path(tmp) / v
            with path.open('wb') as out:
                subprocess.run(['zstd', '-qdc', str(source / (v + '.tar.zst'))], stdout=out, check=True)
            zstd_seconds += time.perf_counter() - phase
            phase = time.perf_counter()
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
            hash_seconds += time.perf_counter() - phase
        phase = time.perf_counter()
        # Reuse precompressed blocks only if all their records are exact members of this
        # tested tar. If a final alias/overlay changed even one record, leave that block's
        # records to the normal exact-subset compressor. No duplicate paths or overwrites.
        remaining = {v: {key for key, entry in unique.items() if v in entry[3]} for v in variants}
        totals = {v: sum(unique[key][2] for key in remaining[v]) for v in variants}
        available = {v: remaining[v].copy() for v in variants}
        paths = {v: {name for name, _ in available[v]} for v in variants}
        rejected = collections.Counter()
        for size, producer, name, digest, keys in candidates(group, early_root):
            for v in variants:
                if keys <= remaining[v]:
                    require(sum(unique[key][2] for key in keys) == size,
                            f'{producer}/{name}: wrong early raw size')
                    remaining[v].difference_update(keys)
                    manifest[v]['early'].append(dict(group=producer, part=name, sha256=digest))
                elif any(path in paths[v] for path, _ in keys):
                    # No payload is downloaded for this diagnostic. Distinguish a changed
                    # or missing record from a block overlapping a previously selected one.
                    reason = 'overlap' if keys <= available[v] else 'record mismatch'
                    rejected[v, reason] += 1
                    print(f'{group}/{v}: skipped {producer}/{name} ({size} raw bytes, '
                          f'{reason}; {len(keys & available[v])}/{len(keys)} exact records)', flush=True)
                    if reason == 'record mismatch':
                        for path, _ in sorted(keys - available[v]):
                            detail = 'changed record' if path in paths[v] else 'missing record'
                            print(f'{group}/{v}:   {detail}: {path}', flush=True)
        matching = time.perf_counter() - phase
        metric(f'### Residual compression: {group}')
        metric('')
        metric('| Variant | Total raw bytes | Adopted raw bytes | Adoption | Late raw bytes | '
               'Late records | Adopted blocks | Mismatch / overlap blocks |')
        metric('| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
        for v in variants:
            late = sum(unique[key][2] for key in remaining[v])
            reused = totals[v] - late
            print(f'{group}/{v}: reused {reused}/{totals[v]} raw bytes; '
                  f'{late} bytes ({len(remaining[v])} records) left for late compression', flush=True)
            metric(f'| {v} | {totals[v]} | {reused} | {adoption(reused, totals[v])} | {late} '
                   f'| {len(remaining[v])} | {len(manifest[v]["early"])} '
                   f'| {rejected[v, "record mismatch"]} / {rejected[v, "overlap"]} |')
        metric('')
        metric('Mismatch/overlap counts include only candidates with a path in that variant; '
               'overlaps need not cause any late compression.')
        phase = time.perf_counter()
        subsets = collections.defaultdict(list)
        for key, (v, offset, size, members) in unique.items():
            members = tuple(m for m in members if key in remaining[m])
            if members:
                # Preserve exact variant membership while letting the two dependency
                # header trees share a dictionary and a data-only filter chain.
                bucket = 'headers' if group == 'part-base' and re.match(
                    r'cosmocc/(aarch64|x86_64)-linux-cosmo/include/', key[0]) else 'residual'
                subsets[members, bucket].append((key[0], v, offset, size))
        partitioning = time.perf_counter() - phase
        xz_seconds = check_seconds = 0.0
        raw_bytes = compressed_bytes = 0
        metric('')
        metric('| Late block | Variants | Unique raw bytes | XZ bytes | XZ (s) | Check (s) |')
        metric('| --- | --- | ---: | ---: | ---: | ---: |')
        # Common records first, then variant-specific records. Every original path occurs once
        # in its variant; directories are in the metadata class, before the other classes.
        for i, (members, bucket) in enumerate(sorted(subsets, key=lambda x: (-len(x[0]), x))):
            part = Path(tmp) / 'part'
            with part.open('wb') as out:
                for _, v, offset, size in sorted(subsets[members, bucket]):
                    for b in chunks(raw[v], offset, size):
                        out.write(b)
            name = f'{i:02d}.xz'
            xz_s, check_s = xz_compress(part, dest / name, 'data' if bucket == 'headers' else arch, dictionary)
            xz_seconds += xz_s
            check_seconds += check_s
            raw_bytes += part.stat().st_size
            compressed_bytes += (dest / name).stat().st_size
            metric(f'| {name} | {", ".join(members)} | {part.stat().st_size} '
                   f'| {(dest / name).stat().st_size} | {xz_s:.2f} | {check_s:.2f} |')
            print(f'{group}/{name}: {part.stat().st_size} -> {(dest / name).stat().st_size} bytes ({", ".join(members)})', flush=True)
            for v in members:
                manifest[v]['parts'].append(name)
    (dest / 'manifest.json').write_text(json.dumps(manifest, sort_keys=True) + '\n')
    elapsed = time.perf_counter() - start
    metric(f'| **Total ({len(subsets)} blocks)** | | {raw_bytes} | {compressed_bytes} '
           f'| {xz_seconds:.2f} | {check_seconds:.2f} |')
    metric('')
    metric(f'Zstd unpack: {zstd_seconds:.2f}s; record scan/hash: {hash_seconds:.2f}s; '
           f'candidate matching: {matching:.2f}s; residual partition: {partitioning:.2f}s; '
           f'total residual Python stage: {elapsed:.2f}s.')
    metric('')
    metric('Late totals count each shared record once per emitted block, not once per variant. '
           'Zero late blocks means no XZ compression was invoked.')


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
        early_seen = set()
        for part in entry.get('early', []):
            producer, name = part['group'], part['part']
            require(producer in early_groups(group) and re.fullmatch(r'\d+\.xz', name),
                    f'{group}: invalid early reference')
            require((producer, name) not in early_seen, f'{group}: duplicate early reference')
            early_seen.add((producer, name))
            path = root / producer / name
            with path.open('rb') as f:
                require(hashlib.file_digest(f, 'sha256').hexdigest() == part['sha256'],
                        f'{producer}/{name}: cached block changed')
            paths.append(path)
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
    p = sub.add_parser('early')
    p.add_argument('archive', type=Path)
    p.add_argument('kind', choices=('libc', 'deps', 'gcc', 'llvm', 'userspace'))
    p.add_argument('arch', choices=ARCHES)
    p.add_argument('dest', type=Path)
    p.add_argument('--dictionary', default='256MiB')
    p = sub.add_parser('compress')
    p.add_argument('group')
    p.add_argument('source', type=Path)
    p.add_argument('dest', type=Path)
    p.add_argument('--dictionary', default='256MiB')
    p.add_argument('--early-root', type=Path)
    p = sub.add_parser('assemble')
    p.add_argument('root', type=Path)
    p.add_argument('variant', choices=VARIANTS)
    p.add_argument('output', type=Path)
    a = vars(parser.parse_args())
    command = a.pop('command')
    {'split': split, 'early': early, 'compress': compress, 'assemble': assemble}[command](**a)


if __name__ == '__main__':
    main()
