#!/usr/bin/env python3
"""Deletes Hyphantria declarations CopperBench cannot reach, using an index-store dump.

usage: prune-decls.py <occ.tsv> <pristine-vendor-dir> <target-vendor-dir> [keep-names-file]

A declaration is kept when CopperBench's own sources or tests reach it through the index:
references, calls, inheritance and extensions, plus what the compiler uses implicitly
(stored properties, enum cases, CodingKeys and protocol witnesses of a kept type).
The target's Swift files are rewritten from the pristine copy each run.
"""
import os, re, sys, json, shutil
from collections import defaultdict

OCC, PRISTINE, TARGET = sys.argv[1:4]
KEEP_NAMES = set()
if len(sys.argv) > 4 and os.path.exists(sys.argv[4]):
    KEEP_NAMES = {l.strip() for l in open(sys.argv[4]) if l.strip() and not l.startswith('#')}
SKIP_FILES = {'YAMLCodable.swift'}  # has #if branches the index does not see

DEF, REF, IMPLICIT = 2, 4, 256
CHILD, BASE, OVERRIDE, CALLED, EXTENDED, ACCESSOR, CONTAINED = 1 << 9, 1 << 10, 1 << 11, 1 << 13, 1 << 14, 1 << 15, 1 << 16
TYPE_KINDS = {5, 6, 7, 8, 9, 11}  # enum struct class protocol extension typealias
MEMBER_KINDS = {12, 13, 15, 16, 17, 18, 19, 20, 21, 22, 23}
CONTAINER_KINDS = TYPE_KINDS

defs = {}           # usr -> dict
accessor_of = {}    # accessor usr -> property usr
edges = defaultdict(set)
roots = set()
ext_of = {}         # extension usr -> extended type usr
ext_conforms = set()  # extensions that add a conformance
overrides = defaultdict(list)  # member usr -> overridden usrs

rows = []
orphans = []
for line in open(OCC):
    f = line.rstrip('\n').split('\t')
    file, ln, col, roles, kind, sub, usr, name = f[0], int(f[1]), int(f[2]), int(f[3]), int(f[4]), int(f[5]), f[6], f[7]
    rels = [(int(r.split(':', 1)[0]), r.split(':', 1)[1]) for r in f[8:]]
    rows.append((file, ln, col, roles, kind, sub, usr, name, rels))
    vendor = '/Vendor/Hyphantria/' in file and file.endswith('.swift')
    for rr, ru in rels:
        if rr & ACCESSOR and roles & DEF:
            accessor_of[usr] = ru
    if vendor and roles & DEF and not roles & IMPLICIT and kind in TYPE_KINDS | MEMBER_KINDS and usr not in accessor_of:
        parent = next((ru for rr, ru in rels if rr & CHILD), None)
        defs.setdefault(usr, dict(file=file, line=ln, col=col, kind=kind, name=name, parent=parent))
        for rr, ru in rels:
            if rr & OVERRIDE:
                overrides[usr].append(ru)

def norm(u):
    return accessor_of.get(u, u)

for file, ln, col, roles, kind, sub, usr, name, rels in rows:
    if not roles & REF:
        continue
    vendor = '/Vendor/Hyphantria/' in file
    s = norm(usr)
    if not vendor:
        roots.add(s)
        continue
    hit = False
    for rr, ru in rels:
        if rr & (CONTAINED | CALLED | BASE | EXTENDED):
            edges[norm(ru)].add(s); hit = True
        if rr & EXTENDED:
            ext_of[ru] = s
        if rr & BASE and ru.startswith('s:e:'):
            ext_conforms.add(ru)
    if not hit:
        orphans.append((file, ln, col, s))

# A reference with no container (a typealias's right side, say) belongs to the declaration
# named earlier on its line; with none, it is kept as a root.
line_defs = defaultdict(list)
for u, d in defs.items():
    line_defs[(d['file'], d['line'])].append((d['col'], u))
for file, ln, col, s in orphans:
    owner = max(((c, u) for c, u in line_defs.get((file, ln), []) if c < col), default=(0, None))
    if owner[1] and owner[1] != s:
        edges[owner[1]].add(s)
    else:
        roots.add(s)
orphan_roots = len(roots)

def base(name):
    return name.split('(')[0]

for u, d in defs.items():
    if base(d['name']) in KEEP_NAMES or d['name'] in KEEP_NAMES:
        roots.add(u)

children = defaultdict(list)
for u, d in defs.items():
    if d['parent']:
        children[d['parent']].append(u)

lines_cache = {}
def lines_of(path):
    if path not in lines_cache:
        src = os.path.join(PRISTINE, os.path.relpath(path, TARGET))
        lines_cache[path] = open(src).read().split('\n')
    return lines_cache[path]

def indent(s):
    return len(s) - len(s.lstrip(' '))

def is_stored(d):
    l = lines_of(d['file'])[d['line'] - 1]
    if not re.search(r'\b(let|var)\b', l):
        return False
    code = re.sub(r'"[^"]*"', '""', l.split('//')[0])
    if '{' not in code:
        return True
    return '=' in code and code.index('=') < code.index('{')

def owner_type(u):
    p = defs.get(u, {}).get('parent')
    return ext_of.get(p, p) if p else None

live = set(roots)
stack = [u for u in roots]
def mark(u):
    if u not in live:
        live.add(u); stack.append(u)

changed = True
while changed:
    while stack:
        u = stack.pop()
        for v in edges.get(u, ()):
            mark(norm(v))
        d = defs.get(u)
        if d and d['parent']:
            mark(d['parent'])
        if u in ext_of:
            mark(ext_of[u])
        if d and d['kind'] in TYPE_KINDS and d['kind'] != 9:
            for c in children.get(u, ()):
                cd = defs[c]
                if cd['kind'] in (15, 23) or (cd['kind'] == 19 and is_stored(cd)) or cd['name'] == 'CodingKeys':
                    mark(c)
    changed = False
    for e, t in ext_of.items():
        if t in live and e in ext_conforms and e not in live:
            mark(e); changed = True
    for m, rs in overrides.items():
        if m in live:
            continue
        t = owner_type(m)
        if t in live and any(r in live or r not in defs for r in rs):
            mark(m); changed = True

# Outermost dead declarations whose parent is a type or extension (or none at top level).
dead = []
for u, d in defs.items():
    if u in live or os.path.basename(d['file']) in SKIP_FILES:
        continue
    p = d['parent']
    if p is None:
        if indent(lines_of(d['file'])[d['line'] - 1]) != 0:
            continue  # a local declaration
    else:
        pd = defs.get(p)
        if pd is None or pd['kind'] not in CONTAINER_KINDS:
            continue  # inside a function or property
        if p not in live:
            continue  # goes with its parent
    dead.append(u)

def scan(line, depth, in_block, in_multi):
    """Bracket depth after a line, skipping strings and comments."""
    i = 0; n = len(line)
    while i < n:
        c = line[i]
        if in_block:
            if line.startswith('*/', i): in_block = False; i += 2; continue
            i += 1; continue
        if in_multi:
            if line.startswith('"""', i): in_multi = False; i += 3; continue
            i += 1; continue
        if line.startswith('//', i): break
        if line.startswith('/*', i): in_block = True; i += 2; continue
        if line.startswith('"""', i): in_multi = True; i += 3; continue
        if c == '"':
            i += 1; level = 0
            while i < n:
                if line[i] == '\\' and i + 1 < n and line[i + 1] == '(':
                    level += 1; i += 2; continue
                if line[i] == '\\': i += 2; continue
                if level and line[i] == '(': level += 1
                elif level and line[i] == ')': level -= 1
                elif not level and line[i] == '"': break
                i += 1
            i += 1; continue
        if c in '([{': depth += 1
        elif c in ')]}': depth -= 1
        i += 1
    return depth, in_block, in_multi

def decl_range(d):
    L = lines_of(d['file'])
    i = d['line'] - 1
    k = indent(L[i])
    start = i
    while start > 0:
        prev = L[start - 1].strip()
        if prev.startswith('@') or prev.startswith('//'):
            if indent(L[start - 1]) == k:
                start -= 1; continue
        break
    depth = 0; in_block = False; in_multi = False
    j = i
    while j < len(L):
        depth, in_block, in_multi = scan(L[j], depth, in_block, in_multi)
        j += 1
        if depth == 0 and not in_block and not in_multi:
            n = j
            while n < len(L) and L[n].strip() == '':
                n += 1
            if n >= len(L) or indent(L[n]) < k or (indent(L[n]) == k and not L[n].strip().startswith(('.', 'where', '->', '&&', '||', '?', ':'))):
                break
    end = j
    while end > i + 1 and L[end - 1].strip() == '':
        end -= 1
    # Swallow one blank line after, so spacing stays even.
    if end < len(L) and L[end].strip() == '' and start > 0 and L[start - 1].strip() == '':
        end += 1
    return start, end

by_file = defaultdict(list)
for u in dead:
    d = defs[u]
    by_file[d['file']].append((decl_range(d), u))

# Rewrite every Swift file in the target from the pristine copy.
report = {'removed': [], 'files_removed': []}
for root, _, files in os.walk(PRISTINE):
    for fn in files:
        if not fn.endswith('.swift'):
            continue
        rel = os.path.relpath(os.path.join(root, fn), PRISTINE)
        dst = os.path.join(TARGET, rel)
        shutil.copy(os.path.join(root, fn), dst)
for path, items in by_file.items():
    L = lines_of(path)
    keep = [True] * len(L)
    for (s, e), u in sorted(items):
        for x in range(s, e):
            keep[x] = False
        report['removed'].append(f"{os.path.relpath(path, TARGET)}:{s + 1}-{e} {defs[u]['name']}")
    out = [l for l, k in zip(L, keep) if k]
    body = [l for l in out if l.strip() and not l.startswith('import ') and not l.strip().startswith('//')]
    if not body:
        os.remove(path); report['files_removed'].append(os.path.relpath(path, TARGET))
    else:
        open(path, 'w').write('\n'.join(out))
json.dump(report, open(os.path.join(os.path.dirname(OCC), 'prune_report.json'), 'w'), indent=1)
total = sum(len(v) for v in by_file.values())
print(f"defs {len(defs)} live {len(live & set(defs))} removed {total} files-emptied {len(report['files_removed'])}")
