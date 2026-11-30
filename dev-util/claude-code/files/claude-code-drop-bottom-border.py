#!/usr/bin/env python3
'''Drop the lower rule under the Claude Code prompt.

That rule is the top edge of a box rendered after the input. Editing the
source text does nothing on its own: the executable runs the compiled
bytecode stored beside it. This clears the module bytecode (and its
precomputed source hash) so the edited source is what runs, then takes the
box out of the children array and drops the blank row above the prompt.
The file stays the same size.

Minified names change on every release, so the patterns match the shape of
the code, not the names.

Usage: claude-code-drop-bottom-border.py path/to/claude
Exit status: 0 patched or already patched, 2 the prompt was not found, 1 error.
'''

import os
import re
import struct
import sys

TRAILER = b'\n---- Bun! ----\n'
# Offsets is 32 bytes and the trailer is 16, and byte_count excludes both.
GRAPH_TAIL = 48
RECORD = 52
HAS_SOURCE_HASHES = 1 << 5

IDENT = rb'[A-Za-z_$][\w$]*'
# x_=e(g,{...$b,borderBottom:!1,width:"100%",borderText:nJ}) in 2.1.330.
# CT=e(g,{...wk,borderBottom:!1,width:"100%",underFloat:"rule",borderText:d3}) in 2.1.332.
RULE = re.compile(
    rb'(?<![\w$])(' + IDENT + rb')=' + IDENT + rb'\(' + IDENT + rb',\{\.\.\.' + IDENT
    + rb',borderBottom:!1,width:"100%",(?:' + IDENT + rb':"[\w-]*",)*borderText:'
)
# The prompt input box. Its blank row is declared just before it, as
# fF=qs?0:1 in 2.1.330 and lfe=ri?0:1 in 2.1.332.
GAP_ANCHOR = re.compile(re.escape(b'{tabIndex:0,autoFocus:!0,onKeyDown:'))
GAP_DECL = re.compile(rb'(?<![\w$.])(' + IDENT + rb')=(?:(' + IDENT + rb'\?0:1)|0( +))(?=[,;])')
GAP_BEFORE = 400
# The outer prompt box takes it as marginTop:fF in 2.1.330 and gapRows:lfe in 2.1.332.
GAP_USE = rb'(?:marginTop|gapRows):%s[,}]'
GAP_AFTER = 6000


def graph(data):
    trailer_at = data.rfind(TRAILER)
    if trailer_at < 32:
        return None
    byte_count, modules_off, modules_len, _entry, _argv_off, _argv_len, flags = struct.unpack_from(
        '<QIIIIII', data, trailer_at - 32
    )
    payload_len = byte_count + GRAPH_TAIL
    base = trailer_at + len(TRAILER) - payload_len
    if base < 8 or modules_len % RECORD != 0:
        return None
    if struct.unpack_from('<Q', data, base - 8)[0] != payload_len:
        return None
    return base, modules_off, modules_len, flags


def module_covering(data, base, modules_off, modules_len, file_offset):
    relative = file_offset - base
    table = base + modules_off
    count = modules_len // RECORD
    for index in range(count):
        record = table + index * RECORD
        contents_off, contents_len = struct.unpack_from('<II', data, record + 8)
        if contents_off <= relative < contents_off + contents_len:
            return index, record
    return None


def clear_bytecode(data, base, modules_off, modules_len, flags, record, index):
    # length == 0 makes Bun compile this module from source.
    struct.pack_into('<I', data, record + 28, 0)
    if flags & HAS_SOURCE_HASHES:
        hashes = base + modules_off + modules_len
        struct.pack_into('<I', data, hashes + index * 4, 0)


def find_rule(data):
    found = list(RULE.finditer(data))
    if len(found) != 1:
        return None
    return found[0].start(), found[0].group(1)


def patch_children(data, needle_at, name):
    window_end = min(len(data), needle_at + 800)
    cursor = needle_at
    already = False
    while cursor < window_end:
        array_at = data.find(b'children:[', cursor, window_end)
        if array_at < 0:
            break
        body = array_at + len(b'children:[')
        end = data.find(b']', body, window_end)
        if end < 0:
            break
        parts = data[body:end].split(b',')
        last = parts[-1]
        if last == name:
            spaces = len(name) - 2
            if spaces < 0:
                return None
            data[end - len(name):end] = b'!1' + b' ' * spaces
            return 'removed'
        if last.strip() == b'!1':
            already = True
        cursor = end + 1
    if already:
        return 'already removed'
    return None


def find_gap(data):
    candidates = []
    for anchor in GAP_ANCHOR.finditer(data):
        at = anchor.start()
        declared = list(GAP_DECL.finditer(data, max(0, at - GAP_BEFORE), at))
        if not declared:
            continue
        decl = declared[-1]
        use = re.compile(GAP_USE % re.escape(decl.group(1)))
        if use.search(data, at, min(len(data), at + GAP_AFTER)):
            candidates.append(decl)
    if len(candidates) != 1:
        return None
    return candidates[0]


def patch_gap(data, decl):
    if decl.group(3) is not None:
        return 'already removed'
    start, end = decl.span(2)
    data[start:end] = b'0' + b' ' * (end - start - 1)
    return 'removed'


def main(path):
    with open(path, 'rb') as handle:
        data = bytearray(handle.read())
    original_len = len(data)
    found = graph(data)
    if found is None:
        print(f'{path}: module graph not found', file=sys.stderr)
        return 2
    base, modules_off, modules_len, flags = found
    rule = find_rule(data)
    if rule is None:
        print(f'{path}: lower prompt rule not found', file=sys.stderr)
        return 2
    needle_at, name = rule
    gap_decl = find_gap(data)
    if gap_decl is None:
        print(f'{path}: prompt gap not found', file=sys.stderr)
        return 2
    modules = {}
    for offset in (needle_at, gap_decl.start()):
        covered = module_covering(data, base, modules_off, modules_len, offset)
        if covered is None:
            print(f'{path}: prompt is not in a module', file=sys.stderr)
            return 2
        modules[covered[0]] = covered[1]
    result = patch_children(data, needle_at, name)
    if result is None:
        print(f'{path}: lower prompt rule children not found', file=sys.stderr)
        return 2
    gap = patch_gap(data, gap_decl)
    for index, record in modules.items():
        clear_bytecode(data, base, modules_off, modules_len, flags, record, index)
    if len(data) != original_len:
        print(f'{path}: patch changed the file size', file=sys.stderr)
        return 1
    temporary = f'{path}.drop-bottom-border.tmp'
    with open(temporary, 'wb') as handle:
        handle.write(data)
    os.chmod(temporary, os.stat(path).st_mode)
    os.replace(temporary, path)
    print(f'{path}: lower prompt rule {result}', file=sys.stderr)
    print(f'{path}: prompt gap {gap}', file=sys.stderr)
    return 0


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
