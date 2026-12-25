#!/usr/bin/env python3
'''Drop the lower rule under the Claude Code prompt, and the blank rows
above the prompt and under the footer.

The lower rule is the top edge of a box rendered after the input. Editing the
source text does nothing on its own: the executable runs the compiled
bytecode stored beside it. This clears the module bytecode (and its
precomputed source hash) so the edited source is what runs, then takes the
box out of the children array and drops the blank row above the prompt.

The blank row under the footer (the mode line) is where the classic
renderer parks the cursor: it ends every row it writes with a newline, so
the last row of the terminal stays empty. This parks the cursor on the last
row instead, as the fullscreen renderer does there:
- the frame claims a viewport one row taller than the terminal, and its
  cursor sits on its last row, which keeps the counts of rows that scrolled
  out the same;
- the row writer moves down to a row before writing it, not after;
- the renderer counts a frame as scrolled out whatever its cursor row;
- on exit and suspend, the cursor goes on below the frame with a newline,
  so the shell prompt does not land on the footer;
- the two checks of a frame against the size of the terminal take the
  taller viewport into account;
- the new renderer, which a server flag turns on for some terminals, is not
  patched, so the old one is pinned.
These go together: when one is not found, none is made.

A session with a name, as /rename gives it, draws the prompt in another
layout: the name in the upper rule, and a rule under the prompt. The prompt
asks for that name banner as an embedded prompt does, which hides the name,
so a named session draws the prompt as an unnamed one. The banner of an
agent or a tmux hint does not depend on it, and stays.

The file stays the same size.

Minified names change on every release, so the patterns match the shape of
the code, not the names.

Usage: claude-code-drop-bottom-border.py path/to/claude
Exit status: 0 patched or already patched, 2 some code was not found (the
rest is patched), 1 error.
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
# The prompt input box. Its blank row is declared before it, as fF=qs?0:1 in
# 2.1.330, lfe=ri?0:1 in 2.1.332, and ey=Yhe>1?Yhe:Di?0:1 about 10 KB before it
# in 2.1.337, which keeps a measured height of more than one row.
GAP_ANCHOR = re.compile(re.escape(b'{tabIndex:0,autoFocus:!0,onKeyDown:'))
GAP_DECL = re.compile(
    rb'(?<![\w$.])(' + IDENT + rb')=(?:' + IDENT + rb'>1\?' + IDENT + rb':)?(?:(' + IDENT + rb'\?0:1)|0( +))(?=[,;])'
)
GAP_BEFORE = 20000
# The outer prompt box takes it as marginTop:fF in 2.1.330 and gapRows:lfe in 2.1.332.
GAP_USE = rb'(?:marginTop|gapRows):%s[,}]'
GAP_AFTER = 6000

# The frame of the renderer, in 2.1.332:
# viewport:{width:Q,height:B.altScreen?X+1:X},
# cursor:{x:0,y:B.altScreen?Math.max(0,Math.min(Z.height,X)-1):Z.height,
FRAME = re.compile(
    rb'viewport:\{width:(' + IDENT + rb'),height:(' + IDENT + rb')\.altScreen\?(' + IDENT + rb')\+1:\3\},'
    rb'cursor:\{x:0,y:\2\.altScreen\?Math\.max\(0,Math\.min\((' + IDENT + rb')\.height,\3\)-1\):\4\.height,'
)
FRAME_DONE = re.compile(
    rb'viewport:\{width:' + IDENT + rb',height:' + IDENT + rb'\+1\},cursor:\{x:0,y:Math\.max\(0,Math\.min\('
    + IDENT + rb'\.height,' + IDENT + rb'\.altScreen\?' + IDENT + rb':' + IDENT + rb'\.height\)-1\) *,'
)
# Whether the previous frame scrolled out, in the diff of the old renderer:
# U=h.cursor.y>=h.screen.height&&Wn(h),K=Math.max(0,h.screen.height-Math.min(
SCROLLED = re.compile(
    rb'(?<![\w$.])(' + IDENT + rb')=(' + IDENT + rb')\.cursor\.y>=\2\.screen\.height&&(' + IDENT + rb')\(\2\),'
    rb'(?=' + IDENT + rb'=Math\.max\(0,\2\.screen\.height-Math\.min\()'
)
SCROLLED_DONE = re.compile(
    rb'(?<![\w$.])' + IDENT + rb'=' + IDENT + rb'\((' + IDENT + rb')\) +,'
    rb'(?=' + IDENT + rb'=Math\.max\(0,\1\.screen\.height-Math\.min\()'
)
# The row writer of the old renderer, in 2.1.332: it moves down to row H with
# {dx:-U.x,dy:B}]})}, writes it with lv(h,b.screen,H,M), then moves below it with
# ,h.txn((B)=>[[wr,Zu],{dx:-B.x,dy:1}]) before the }} that end the loop and the function.
ROWS = re.compile(
    rb'\{dx:-' + IDENT + rb'\.x,dy:' + IDENT + rb'\}\]\}\)\}'
    + IDENT + rb'\((' + IDENT + rb'),' + IDENT + rb'\.screen,' + IDENT + rb',' + IDENT + rb'\)'
    rb'(,\1\.txn\(\((' + IDENT + rb')\)=>\[\[' + IDENT + rb',' + IDENT + rb'\],\{dx:-\3\.x,dy:1\}\]\))\}\}'
)
ROWS_DONE = re.compile(
    rb'\{dx:-' + IDENT + rb'\.x,dy:' + IDENT + rb'\}\]\}\)\}'
    + IDENT + rb'\(' + IDENT + rb',' + IDENT + rb'\.screen,' + IDENT + rb',' + IDENT + rb'\) +\}\}'
)
# The switch to the new renderer, in 2.1.332:
# if(s.CLAUDE_CODE_NEW_RENDERER!==void 0)return s.CLAUDE_CODE_NEW_RENDERER;let b=JS().safeParse(w("tengu_robust_pine"
NEW_RENDERER = re.compile(
    rb'if\((' + IDENT + rb')\.CLAUDE_CODE_NEW_RENDERER!==void 0\)return \1\.CLAUDE_CODE_NEW_RENDERER;'
    rb'(?=let ' + IDENT + rb'=' + IDENT + rb'\(\)\.safeParse\(' + IDENT + rb'\("tengu_robust_pine")'
)
NEW_RENDERER_DONE = re.compile(
    rb'return!1; +(?=let ' + IDENT + rb'=' + IDENT + rb'\(\)\.safeParse\(' + IDENT + rb'\("tengu_robust_pine")'
)
# Where the cursor goes on exit and suspend, in 2.1.332:
# moveCursorBelowFrame=()=>{let h=this.displayCursor,b=this.isHandedOff?"":this.uncover();
# if(h===null||this.altScreenActive||!this.options.stdout.isTTY)return b;this.displayCursor=null;
# let{x:v,y:R}=this.frontFrame.cursor;return b+R7(v-h.x,R-h.y)}
# 2.1.337 writes let{x,y:M}=this.frontFrame.cursor;return b+Ioe(x-h.x,M-h.y)}.
# R7(x,y) is a relative move that writes nothing for NaN, so h?.x moves nowhere when h is null.
BELOW = re.compile(
    rb'(moveCursorBelowFrame=\(\)=>\{let (' + IDENT + rb')=this\.displayCursor,(' + IDENT
    + rb')=this\.isHandedOff\?"":this\.uncover\(\);if\()\2===null\|\|'
    rb'(this\.altScreenActive\|\|!this\.options\.stdout\.isTTY\)return \3;this\.displayCursor=null;'
    rb'let\{x(?::' + IDENT + rb')?,y:(' + IDENT + rb')\}=this\.frontFrame\.cursor;return \3\+' + IDENT + rb'\()'
    rb'(' + IDENT + rb')-\2\.x,\5-\2\.y\)\}'
)
BELOW_DONE = re.compile(
    rb'moveCursorBelowFrame=\(\)=>\{let ' + IDENT + rb'=this\.displayCursor,' + IDENT
    + rb'=this\.isHandedOff\?"":this\.uncover\(\);if\(this\.altScreenActive\|\|'
)
# The main screen kept behind the alternate screen, when it has the size of the terminal, in 2.1.332:
# M=v?.viewport.width===R.columns&&v.viewport.height===R.rows?
BEHIND_ALT = re.compile(
    rb'(?<![\w$.])(' + IDENT + rb'=(' + IDENT + rb')\?\.viewport\.width)==='
    rb'((' + IDENT + rb')\.columns&&\2\.viewport\.height)===(\4\.rows\?)'
)
BEHIND_ALT_DONE = re.compile(
    rb'(?<![\w$.])' + IDENT + rb'=' + IDENT + rb'\?\.viewport\.width==' + IDENT + rb'\.columns&&' + IDENT
    + rb'\.viewport\.height-1==' + IDENT + rb'\.rows\?'
)
# get lastFrameFillsCurrentViewport(){let h=...;return this.frontFrame.screen.height>0&&Wn(this.frontFrame)
# &&this.frontFrame.viewport.height===h.rows&&this.frontFrame.viewport.width===h.cols}
FILLS = re.compile(
    rb'(get lastFrameFillsCurrentViewport\(\)\{let (' + IDENT + rb')=[^;]{0,120};'
    rb'return this\.frontFrame\.screen\.height>0&&' + IDENT + rb'\(this\.frontFrame\)'
    rb'&&this\.frontFrame\.viewport\.height)===(\2\.rows&&this\.frontFrame\.viewport\.width)===(\2\.cols\})'
)
FILLS_DONE = re.compile(
    rb'get lastFrameFillsCurrentViewport\(\)\{let ' + IDENT + rb'=[^;]{0,120};'
    rb'return this\.frontFrame\.screen\.height>0&&' + IDENT + rb'\(this\.frontFrame\)'
    rb'&&this\.frontFrame\.viewport\.height-1=='
)


# The name banner of the prompt, in 2.1.332:
# Ime={hideSessionTitle:gt},Fr[384]=gt,Fr[385]=Ime;else Ime=Fr[385];let Dme=Drr(Ime),tC=eC??nQe??Dme,
# where gt is the embedded prop of the prompt; tC is the agent, the tmux hint or the session name.
BANNER = re.compile(
    rb'(?<![\w$.])(' + IDENT + rb')=\{hideSessionTitle:(' + IDENT + rb')\},(' + IDENT + rb')\[\d+\]=\2,\3\[\d+\]=\1;'
    rb'else \1=\3\[\d+\];let (' + IDENT + rb')=' + IDENT + rb'\(\1\),' + IDENT + rb'=' + IDENT + rb'\?\?' + IDENT
    + rb'\?\?\4[,;]'
)
BANNER_DONE = re.compile(
    rb'(?<![\w$.])(' + IDENT + rb')=\{hideSessionTitle:!0 *\},(' + IDENT + rb')\[\d+\]=' + IDENT + rb',\2\[\d+\]=\1;'
    rb'else \1=\2\[\d+\];let (' + IDENT + rb')=' + IDENT + rb'\(\1\),' + IDENT + rb'=' + IDENT + rb'\?\?' + IDENT
    + rb'\?\?\3[,;]'
)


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
    candidates = {}
    for anchor in GAP_ANCHOR.finditer(data):
        at = anchor.start()
        # The nearest declaration before the input box whose name the prompt box takes.
        for decl in reversed(list(GAP_DECL.finditer(data, max(0, at - GAP_BEFORE), at))):
            use = re.compile(GAP_USE % re.escape(decl.group(1)))
            if use.search(data, at, min(len(data), at + GAP_AFTER)):
                candidates[decl.start()] = decl
                break
    if len(candidates) != 1:
        return None
    return next(iter(candidates.values()))


def patch_gap(data, decl):
    if decl.group(3) is not None:
        return 'already removed'
    start, end = decl.span(2)
    data[start:end] = b'0' + b' ' * (end - start - 1)
    return 'removed'


def patch_prompt(data):
    '''The lower rule and the blank row above the prompt: (result, offsets) or (error, None).'''
    rule = find_rule(data)
    if rule is None:
        return 'lower prompt rule not found', None
    needle_at, name = rule
    gap_decl = find_gap(data)
    if gap_decl is None:
        return 'prompt gap not found', None
    result = patch_children(data, needle_at, name)
    if result is None:
        return 'lower prompt rule children not found', None
    gap = patch_gap(data, gap_decl)
    return f'lower prompt rule {result}, prompt gap {gap}', [needle_at, gap_decl.start()]


def padded(new, old_len, tail=b''):
    '''new, spaces, then tail, old_len bytes in all; None when they do not fit.'''
    spaces = old_len - len(new) - len(tail)
    if spaces < 0:
        return None
    return new + b' ' * spaces + tail


def frame_edit(found):
    width, screen, rows, frame = found.group(1, 2, 3, 4)
    return padded(
        b'viewport:{width:' + width + b',height:' + rows + b'+1},cursor:{x:0,y:Math.max(0,Math.min('
        + frame + b'.height,' + screen + b'.altScreen?' + rows + b':' + frame + b'.height)-1)',
        len(found.group(0)),
        b',',
    )


def scrolled_edit(found):
    name, frame, fills = found.group(1, 2, 3)
    return padded(name + b'=' + fills + b'(' + frame + b')', len(found.group(0)), b',')


def rows_edit(found):
    start, end = found.span(2)
    return found.group(0)[:start - found.start()] + b' ' * (end - start) + b'}}'


def new_renderer_edit(found):
    return padded(b'return!1;', len(found.group(0)))


def below_edit(found):
    # group 4 runs from this.altScreenActive to the opening parenthesis of the move
    start, cursor, up_to_move, y, x = found.group(1, 2, 4, 5, 6)
    return padded(
        start + up_to_move + x + b'-' + cursor + b'?.x,' + y + b'-' + cursor + b'?.y)+"\\n"',
        len(found.group(0)),
        b'}',
    )


def behind_alt_edit(found):
    return found.group(1) + b'==' + found.group(3) + b'-1==' + found.group(5)


def fills_edit(found):
    return found.group(1) + b'-1==' + found.group(3) + b'==' + found.group(4)


CURSOR_ROW_EDITS = (
    ('frame', FRAME, FRAME_DONE, frame_edit),
    ('scrolled-out check', SCROLLED, SCROLLED_DONE, scrolled_edit),
    ('row writer', ROWS, ROWS_DONE, rows_edit),
    ('new renderer switch', NEW_RENDERER, NEW_RENDERER_DONE, new_renderer_edit),
    ('cursor below the frame', BELOW, BELOW_DONE, below_edit),
    ('main screen behind the alternate one', BEHIND_ALT, BEHIND_ALT_DONE, behind_alt_edit),
    ('frame that fills the terminal', FILLS, FILLS_DONE, fills_edit),
)


def patch_cursor_row(data):
    '''The blank row under the footer: (result, offsets) or (error, None).'''
    planned = []
    done = 0
    for label, pattern, done_pattern, edit in CURSOR_ROW_EDITS:
        found = list(pattern.finditer(data))
        if len(found) == 1:
            replacement = edit(found[0])
            if replacement is None or len(replacement) != len(found[0].group(0)):
                return f'{label} does not fit', None
            planned.append((found[0].start(), found[0].end(), replacement))
        elif not found and len(list(done_pattern.finditer(data))) == 1:
            done += 1
        else:
            return f'{label} not found', None
    if done == len(CURSOR_ROW_EDITS):
        return 'cursor row already removed', []
    if done:
        return 'cursor row partly removed', None
    for start, end, replacement in planned:
        data[start:end] = replacement
    return 'cursor row removed', [start for start, _end, _replacement in planned]


def patch_session_banner(data):
    '''The session name in the upper rule, and the rule under a named prompt: (result, offsets) or (error, None).'''
    found = list(BANNER.finditer(data))
    if not found and len(list(BANNER_DONE.finditer(data))) == 1:
        return 'session name banner already hidden', []
    if len(found) != 1:
        return 'session name banner not found', None
    start, end = found[0].span(2)
    data[start:end] = b'!0' + b' ' * (end - start - 2)
    return 'session name banner hidden', [start]


def main(path):
    with open(path, 'rb') as handle:
        data = bytearray(handle.read())
    original_len = len(data)
    found = graph(data)
    if found is None:
        print(f'{path}: module graph not found', file=sys.stderr)
        return 2
    base, modules_off, modules_len, flags = found
    status = 0
    edited = []
    for patch in (patch_prompt, patch_cursor_row, patch_session_banner):
        work = bytearray(data)
        result, offsets = patch(work)
        if offsets is None:
            print(f'{path}: {result}; left as is', file=sys.stderr)
            status = 2
            continue
        modules = {}
        for offset in offsets:
            covered = module_covering(work, base, modules_off, modules_len, offset)
            if covered is None:
                print(f'{path}: {result}, but not in a module; left as is', file=sys.stderr)
                status = 2
                break
            modules[covered[0]] = covered[1]
        else:
            for index, record in modules.items():
                clear_bytecode(work, base, modules_off, modules_len, flags, record, index)
            data = work
            edited.append(result)
            print(f'{path}: {result}', file=sys.stderr)
    if len(data) != original_len:
        print(f'{path}: patch changed the file size', file=sys.stderr)
        return 1
    if edited:
        temporary = f'{path}.drop-bottom-border.tmp'
        with open(temporary, 'wb') as handle:
            handle.write(data)
        os.chmod(temporary, os.stat(path).st_mode)
        os.replace(temporary, path)
    return status


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
