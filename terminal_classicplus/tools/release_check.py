#!/usr/bin/env python3
"""Checks that stop a Classic+ release whose sheets, code and live files do not belong together.

    python release_check.py clean     before building: the release folders hold only committed work, nothing held back is in them
    python release_check.py sheets    before packing (make_patch.ps1 runs it): the brick families of the sheets
    python release_check.py patch     after make_patch: every changed file is really in the new patch
    python release_check.py live      just before the restart: what live will start with is what the client patch holds
    python release_check.py log       after the restart, and again some hours later: purchases the server refused
    python release_check.py watch --save   just before the restart: keeps what the running server warns about, to compare with
    python release_check.py watch     10 minutes, 1 hour and some hours after the restart: crashes, new errors, memory, purchases

Exit code 0: all fine. 1: a problem, listed: do not go on. 2: the check itself could not run: do not go on either.
Nothing is changed, on the PC or on live (ssh, read only).

Why (patch 59, 2026-12-22): live kept the sheet_id.bin of the patch before, and the family of the Range bricks was missing
from BRICK_FAMILIES. The trainers showed Range 1 and Sentry, and the server refused every purchase.
"""
import argparse, ast, glob, hashlib, json, os, re, shlex, struct, subprocess, sys

ROOT = 'E:/ryzomcore_next'
HOST = 'ryzom-vps'
LIVE_SHARD = '/home/ryzom/ryzomcore/pipeline/shard'
LIVE_EGS = '/home/ryzom/ryzomcore/build_server/bin/ryzom_entities_game_service'
LIVE_EGS_LOGS = '/home/ryzom/ryzomcore/pipeline/shard_live/egs'
PACKERS = ('sheets_packer.exe', 'sheets_packer_shard.exe')
# the leveldesign commit a release ships: the pushed release branch (the checkout holds other work in progress)
LEVELDESIGN_REF = 'fork/shard/classic-next-2'
# work that is not for players yet: names that may be in no file name, sheet or source of a release (take a name out of the
# list in the release that ships it). New files of the dev trees that are not committed are held back as well.
HELD_BACK = ('upgrade_altar', 'upgrade_forge', 'upgrade_rules', 'upgraders_', 'object_upgrade_kami', 'object_upgrade_karavan',
             'jena_amber', 'maduk_sap', 'kitin_horde', 'hill_army')
WATCH_BEFORE = '/pipeline/live_warnings_before.json'
LIVE_SERVICES = '/home/ryzom/ryzomcore/pipeline/shard_live'


class CannotCheck(Exception):
    pass


def read(path):
    try:
        with open(path, 'rb') as f:
            return f.read()
    except OSError as e:
        raise CannotCheck(str(e))


def ssh(command):
    r = subprocess.run(['ssh', '-o', 'ConnectTimeout=10', HOST, command], capture_output=True, timeout=120)
    if r.returncode:
        raise CannotCheck('ssh %s: %s' % (HOST, r.stderr.decode('utf-8', 'replace').strip() or 'exit code %d' % r.returncode))
    return r.stdout


def git(tree, *args, ok=(0,)):
    r = subprocess.run(['git', '-C', tree, *args], capture_output=True)
    if r.returncode not in ok:
        raise CannotCheck('git %s in %s: %s' % (args[0], tree, r.stderr.decode('utf-8', 'replace').strip()))
    return r.stdout


def git_lines(tree, *args, ok=(0,)):
    return git(tree, '-c', 'core.quotepath=off', *args, ok=ok).decode('utf-8', 'replace').splitlines()


# --- clean source -----------------------------------------------------------------------------------------------------

def check_clean(a):
    """Patch 51 shipped held-back plans and patch 44 unreleased sheets: both came from uncommitted files of a dev tree."""
    problems = []
    trees = (('code', a.code, a.last), ('leveldesign', a.leveldesign, a.last), ('graphics', a.graphics, a.last_graphics))
    held = {}
    for dev in a.dev:
        if os.path.isdir(dev):
            new = git_lines(dev, 'ls-files', '-o', '--exclude-standard') + git_lines(dev, 'diff', 'HEAD', '--diff-filter=A', '--name-only')
            for f in new:
                held.setdefault(f.rsplit('/', 1)[-1].lower(), dev)
    for name, tree, last in trees:
        status = [l for l in git_lines(tree, 'status', '--porcelain') if not (l.startswith('??') and ('__pycache__' in l or l[3] == '.'))]
        if status:
            problems.append('%s (%s) has %d files that are not committed: %s' % (name, tree, len(status), some([l[3:] for l in status])))
        if git_lines(tree, 'rev-list', '-1', 'HEAD..' + last):
            problems.append('%s: HEAD lacks commits of the last release, %s' % (name, last))
        files = git_lines(tree, 'ls-tree', '-r', '--name-only', 'HEAD')
        if len(files) < 1000:
            raise CannotCheck('only %d files in HEAD of %s' % (len(files), tree))
        bad = [f for f in files if any(h in f.lower() for h in HELD_BACK)]
        # by name and only where it is new: a dev tree may hold an uncommitted copy of a file the release has too
        old = set(git_lines(tree, 'ls-tree', '-r', '--name-only', last))
        bad += [f for f in files if f not in old and f.rsplit('/', 1)[-1].lower() in held]
        words = [x for h in HELD_BACK for x in ('-e', h)]
        bad += [l.split(':', 1)[1] for l in git_lines(tree, 'grep', '-ilF', *words, 'HEAD', ok=(0, 1))]
        if bad:
            problems.append('%s: held-back work in the release: %s' % (name, some(bad)))
        print('%s: %s, %d files, %d new since %s' % (name, git_lines(tree, 'log', '-1', '--format=%h %s')[0][:70], len(files),
                                                     len(set(files) - old), last))
    # what the build has put together
    words = re.compile('|'.join(map(re.escape, HELD_BACK)), re.I)
    for folder in ('pipeline/install', 'pipeline/shard'):
        bad = []
        for d, _, names in os.walk(a.root + '/' + folder):
            for f in names:
                if words.search(f) or (f.lower() in held and f.lower().endswith(('.primitive', '.shape', '.lua', '.sitem', '.creature'))):
                    bad.append(os.path.join(d, f).replace('\\', '/'))
                elif f == 'sheet_id.bin' or f.endswith(('.packed_sheets', '.uxt', '.xml', '.lua', '.cfg', '.txt')):
                    if re.search(words.pattern.encode(), read(os.path.join(d, f)), re.I):
                        bad.append(os.path.join(d, f).replace('\\', '/'))
        if bad:
            problems.append('%s holds held-back work: %s' % (folder, some(bad)))
    return problems


# --- the packs of the patch -------------------------------------------------------------------------------------------

def bnp_files(path):
    """{file name: (offset, size)} of a .bnp: the last four bytes say where the list of files starts."""
    out = {}
    with open(path, 'rb') as f:
        f.seek(-4, 2)
        start, = struct.unpack('<I', f.read(4))
        f.seek(start)
        table = f.read()
    try:
        count, = struct.unpack_from('<I', table, 0)
        o = 4
        for _ in range(count):
            n = table[o]
            size, pos = struct.unpack_from('<II', table, o + 1 + n)
            out[table[o + 1:o + 1 + n].decode('latin1').lower()] = (pos, size)
            o += 9 + n
    except (struct.error, IndexError):
        raise CannotCheck('%s: not read as a .bnp' % path)
    return out


def check_patch(a):
    """Patch 61 left out a new file: some packs are made again only when one trigger file of theirs changes."""
    problems = []
    patches = a.root + '/pipeline/client_patch/'
    versions = sorted(d for d in os.listdir(patches + 'patch') if re.match(r'\d{5}$', d))
    if len(versions) < 2:
        raise CannotCheck('no patches in ' + patches)
    new, before = versions[-1], versions[-2]
    since = max(os.path.getmtime(f) for f in glob.glob(patches + 'patch/' + before + '/*.idx'))
    install = a.root + '/pipeline/install/'
    spec = {}
    for line in ast.parse(read(a.leveldesign + '/workspace/projects.py')).body:
        try:  # only the lists are wanted: what needs the build scripts or this PC's settings is left out
            exec(compile(ast.Module([line], []), 'projects.py', 'exec'), spec)
        except (NameError, ImportError):
            pass
    if len(spec.get('InstallClientData', ())) < 4:
        raise CannotCheck('no pack list in projects.py')
    packs, streamed = {}, set()
    for category in spec['InstallClientData']:
        for p in category['Packages']:
            if category['StreamedPackages']:
                streamed.add(p[0])
            else:
                packs.setdefault(p[0], []).append(p[1][0] if p[1] else p[0] + '.bnp')
    shipped = os.listdir(patches + 'patch/' + new)
    checked = changed = 0
    for folder, bnps in sorted(packs.items()):
        if not os.path.isdir(install + folder):
            problems.append('pipeline/install/%s is missing' % folder)
            continue
        inside = {}
        for bnp in bnps:
            path = patches + 'bnp/' + bnp
            for n, (pos, size) in bnp_files(path).items():
                inside.setdefault(n, []).append((path, pos, size))
            if os.path.getmtime(path) > since:
                refs = sorted(glob.glob(patches + 'ref/' + glob.escape(bnp[:-4]) + '_[0-9][0-9][0-9][0-9][0-9].bnp'))
                if not refs or hashlib.md5(read(refs[-1])).digest() != hashlib.md5(read(path)).digest():
                    problems.append('%s was made again and is not in the patch (its newest version is %s)' % (bnp, os.path.basename(refs[-1]) if refs else 'none'))
                elif refs[-1].endswith('_%s.bnp' % new) and not any(s.startswith((bnp + '.lzma', bnp[:-4] + '_' + new)) for s in shipped):
                    problems.append('patch %s has no files for the new version of %s' % (new, bnp))
        absent, stale = [], []
        for e in os.scandir(install + folder):
            if not e.is_file() or e.name.endswith(('.log', '.obj')):  # left by tools, never packed
                continue
            checked += 1
            st, have = e.stat(), inside.get(e.name.lower())
            if not have:
                absent.append(e.name)
            elif all(size != st.st_size for _, _, size in have):
                stale.append(e.name)
            elif max(st.st_mtime, st.st_ctime) > since:
                changed += 1
                data = read(e.path)
                for path, pos, size in have:
                    with open(path, 'rb') as f:
                        f.seek(pos)
                        if f.read(size) != data:
                            stale.append(e.name)
                            break
        if absent:
            problems.append('%d files of pipeline/install/%s are in no pack: %s' % (len(absent), folder, some(absent)))
        if stale:
            problems.append('%d files of pipeline/install/%s are older in their pack: %s' % (len(stale), folder, some(stale)))
    print('patch %s: %d packs, %d files in place, %d changed since patch %s' % (new, sum(map(len, packs.values())), checked, changed, before))

    # every source file of the release that the client reads as it is arrived in the install folders
    n = 0
    for tree, folders in ((a.code, ('ryzom/client/data/gamedev', 'ryzom/common/data_common')), (a.leveldesign, ('translation/translated/*.uxt',))):
        for f in git_lines(tree, 'diff', '--no-renames', '--diff-filter=d', '--name-only', a.last, 'HEAD', '--', *folders):
            base = f.rsplit('/', 1)[-1]
            copies = [c for c in (install + d + '/' + base for d in ('gamedev', 'data_common', 'cfg')) if os.path.isfile(c)]
            n += 1
            if not copies:
                problems.append('%s did not reach pipeline/install' % f)
            elif all(read(c).replace(b'\r\n', b'\n') != git(tree, 'show', 'HEAD:' + f).replace(b'\r\n', b'\n') for c in copies):
                problems.append('%s is not the version of the release in pipeline/install' % f)
    print('%d changed client files of the code and the texts looked up' % n)
    # pictures of the graphics repository: by name, as they are converted or go into an atlas; models and the like with
    # their ending, or the texture of a model stands in for it (patch 70: the fishing rods)
    have, files = set(), set()
    for d, _, names in os.walk(install):
        have.update(os.path.splitext(f)[0].lower() for f in names)
        files.update(f.lower() for f in names)
        for f in names:
            if f.startswith('texture_') and f.endswith('.txt'):
                have.update(os.path.splitext(w)[0].lower() for w in read(os.path.join(d, f)).decode('latin1').split())
    art = [f for f in git_lines(a.graphics, 'diff', '--no-renames', '--diff-filter=A', '--name-only', a.last_graphics, 'HEAD')
           if f.lower().endswith(('.png', '.tga', '.shape', '.anim', '.ps', '.ig', '.skel'))]
    lost = [f for f in art if (os.path.splitext(os.path.basename(f))[0].lower() not in have if f.lower().endswith(('.png', '.tga'))
                               else os.path.basename(f).lower() not in files)]
    if lost:
        problems.append('%d new graphics files are nowhere in pipeline/install: %s' % (len(lost), some(lost)))
    print('%d new graphics files looked up' % len(art))
    return problems


# --- brick families ---------------------------------------------------------------------------------------------------

def known_families(code):
    text = read(code + '/ryzom/common/src/game_share/brick_families.cpp').decode('latin1')
    text = re.sub(r'//[^\n]*', '', text)
    out = set(re.findall(r'NL_STRING_CONVERSION_TABLE_ENTRY\((\w+)\)', text)) - {'Unknown'}
    if len(out) < 100:
        raise CannotCheck('only %d brick families read from %s' % (len(out), code))
    return out


def sheet_families(leveldesign):
    """{family: [sheets that name it]}, parents included (a .sbrick takes the FamilyId of its parent)."""
    texts = {}
    for d, _, files in os.walk(leveldesign + '/game_element/sbrick'):
        for f in files:
            if f.lower().endswith('.sbrick'):
                texts[f.lower()] = re.sub(r'<!--.*?-->', '', read(os.path.join(d, f)).decode('latin1'), flags=re.S)
    if len(texts) < 1000:
        raise CannotCheck('only %d brick sheets in %s' % (len(texts), leveldesign))

    def family(name, seen=()):
        text = texts.get(name)
        if text is None or name in seen:
            return ''
        m = re.search(r'<ATOM Name="FamilyId"\s+Value="([^"]*)"', text)
        if m:
            return m.group(1)
        for parent in reversed(re.findall(r'<PARENT Filename="([^"]+)"', text)):
            found = family(parent.lower(), seen + (name,))
            if found:
                return found
        return ''

    out = {}
    for name, text in texts.items():
        if not name.startswith('_'):
            out.setdefault(family(name), []).append(name)
        # the families a root brick takes in its stanza
        for block in re.findall(r'<STRUCT Name="(?:Mandatory|Optional|Parameter|Credit)">(.*?)</STRUCT>', text, re.S):
            for f in re.findall(r'<ATOM Name="f\d+"\s+Value="([^"]+)"', block, re.I):
                out.setdefault(f, []).append(name)
    return out


def some(names):
    names = sorted(set(names))
    return ', '.join(names[:6]) + (' and %d more' % (len(names) - 6) if len(names) > 6 else '')


def check_sheets(root, code, leveldesign, tools):
    problems = []
    used = sheet_families(leveldesign)
    known = known_families(code)
    for f in sorted(set(used) - known):
        problems.append('brick family %s is not in brick_families.cpp of %s: %s' % (f or '(none)', code, some(used[f])))
    # packers built before a family was added write it as Unknown
    for exe in PACKERS:
        data = read(tools + '/' + exe)
        old = [f for f in sorted(set(used) & known) if f.encode() + b'\0' not in data]
        if old:
            problems.append('%s was built before these brick families, rebuild it: %s' % (exe, ', '.join(old)))
    print('%d brick families used by the sheets, %d in the code' % (len(used), len(known)))
    return problems


# --- live files -------------------------------------------------------------------------------------------------------

def sheet_ids(data, where):
    """{sheet name: id} of a sheet_id.bin: the number of sheets, then id, length and name of each."""
    out, o = {}, 4
    try:
        count, = struct.unpack_from('<I', data, 0)
        for _ in range(count):
            num, length = struct.unpack_from('<II', data, o)
            out[data[o + 8:o + 8 + length].decode('latin1')] = num
            o += 8 + length
    except struct.error:
        count = -1
    if o != len(data) or len(out) != count or count < 1000:
        raise CannotCheck('%s: not read as a sheet_id.bin' % where)
    return out


def check_live(root, code, leveldesign, tools):
    problems = []
    ours = sheet_ids(read(root + '/pipeline/install/leveldesign/sheet_id.bin'), 'the sheet_id.bin of the client patch')
    live = sheet_ids(ssh('cat %s/data_leveldesign/sheet_id.bin' % LIVE_SHARD), "live's sheet_id.bin")
    missing = [n for n in ours if n not in live]
    changed = [n for n in ours if n in live and live[n] != ours[n]]
    extra = [n for n in live if n not in ours]
    if missing:
        problems.append("live's sheet_id.bin lacks %d sheets of the client patch: %s" % (len(missing), some(missing)))
    if changed:
        problems.append("live's sheet_id.bin gives another number to %d sheets: %s" % (len(changed), some(changed)))
    if extra:
        problems.append("the client patch lacks %d sheets of live's sheet_id.bin: %s" % (len(extra), some(extra)))
    print('sheet_id.bin: %d sheets in the client patch, %d on live' % (len(ours), len(live)))

    # the server's packed sheets: the PC copy (what the release was made with) against live's
    local = {}
    for d in sorted(os.listdir(root + '/pipeline/shard')):
        folder = '%s/pipeline/shard/%s' % (root, d)
        if d.startswith('service_') and os.path.isdir(folder):
            for f in os.listdir(folder):
                if f.endswith('.packed_sheets'):
                    local[d + '/' + f] = hashlib.md5(read(folder + '/' + f)).hexdigest()
    there = {}
    for line in ssh('cd %s && md5sum service_*/*.packed_sheets' % LIVE_SHARD).decode().splitlines():
        md5, name = line.split(None, 1)
        there[name.lstrip('*')] = md5
    if not local or not there:
        raise CannotCheck('no packed sheets found')
    differ = [n for n in set(local) | set(there) if local.get(n) != there.get(n)]
    if differ:
        problems.append("%d packed sheets on live are not those of pipeline/shard: %s" % (len(differ), some(differ)))
    print('packed sheets: %d on the PC, %d on live' % (len(local), len(there)))

    # the texts the server names things with (phrases, words of items, bricks, titles..., bot names) are the release's
    # (patch 61/62, 2026-12-25: only the phrases were copied; the words files were two releases behind, dyes showed as
    # <dye_violet.name> and the Dye Masters by their raw bot names)
    released = {}
    listing = subprocess.run(['git', '-C', leveldesign, 'ls-tree', LEVELDESIGN_REF, 'translation/translated/'],
                             capture_output=True, text=True)
    if listing.returncode:
        raise CannotCheck('git ls-tree %s in %s: %s' % (LEVELDESIGN_REF, leveldesign, listing.stderr.strip()))
    for line in listing.stdout.splitlines():
        meta, path = line.split('\t', 1)
        name = path.rsplit('/', 1)[-1]
        if meta.split()[1] == 'blob' and name.endswith('.txt'):
            blob = subprocess.run(['git', '-C', leveldesign, 'cat-file', 'blob', meta.split()[2]], capture_output=True)
            if blob.returncode:
                raise CannotCheck('git cat-file %s: %s' % (path, blob.stderr.decode('utf-8', 'replace').strip()))
            released[name] = hashlib.md5(blob.stdout).hexdigest()
    texts = {}
    for line in ssh('cd %s/data_language && md5sum *.txt' % LIVE_SHARD).decode('utf-8', 'replace').splitlines():
        md5, name = line.split(None, 1)
        texts[name.lstrip('*')] = md5
    if not released or not texts:
        raise CannotCheck('no server texts found')
    stale = sorted(n for n in released if n in texts and texts[n] != released[n])
    absent = sorted(n for n in released if n not in texts and re.match(r'(phrase_|bot_names|.*_words_)', n))
    if stale:
        problems.append("%d server texts on live (data_language) are not those of %s: %s (copy them from that commit)"
                        % (len(stale), LEVELDESIGN_REF, some(stale)))
    if absent:
        problems.append('%d server texts of %s are missing on live: %s' % (len(absent), LEVELDESIGN_REF, some(absent)))
    print('server texts: %d in %s, %d on live' % (len(released), LEVELDESIGN_REF, len(texts)))

    # every brick and phrase players are shown is in the sheets the server loads
    egs = LIVE_SHARD + '/service_entities_game_service/'
    for ext, packed in (('.sbrick', 'egs_sbricks.packed_sheets'), ('.sphrase', 'egs_sphrases.packed_sheets')):
        data = ssh('cat ' + egs + packed)
        names = {f.lower() for _, _, files in os.walk('%s/game_element/%s' % (leveldesign, ext[1:]))
                 for f in files if f.lower().endswith(ext) and not f.startswith('_')}
        absent = [n for n in names if n in ours and struct.pack('<I', ours[n]) not in data]
        if absent:
            problems.append("live's %s lacks %d sheets: %s" % (packed, len(absent), some(absent)))

    # the server program live will start knows every family
    used = sorted(f for f in sheet_families(leveldesign) if f)
    # (the end of a string of the program: the linker stores a short name as the tail of a longer one)
    script = 'import sys; d = open(sys.argv[1], "rb").read(); print(*[f for f in sys.argv[2:] if f.encode() + bytes(1) not in d])'
    unknown = ssh('python3 -c %s %s %s' % (shlex.quote(script), LIVE_EGS, ' '.join(map(shlex.quote, used)))).decode().split()
    if unknown:
        problems.append('the server program on live does not know these brick families: ' + ', '.join(unknown))
    return problems


# --- live log ---------------------------------------------------------------------------------------------------------

def check_log(*_):
    pattern = 'not found in sheet_id.bin|Server refused buy|has an unknown family'
    # only what the running server wrote: a rotated log can start before the last restart
    script = ('cd %s && s=$(date -d "$(ps -o lstart= -p $(pgrep -o -f ^ryzom_entities_game_service))" "+%%Y/%%m/%%d %%H:%%M:%%S")'
              ' && echo "$s" && find . -maxdepth 1 -name "log*.log" -newermt "$s" -exec cat {} + | grep -aE %s'
              ' | awk -v s="$s" "substr(\\$0, 1, 19) >= s" | sort | cut -c1-400' % (LIVE_EGS_LOGS, shlex.quote(pattern)))
    lines = ssh('bash -c ' + shlex.quote(script)).decode('utf-8', 'replace').splitlines()
    if not lines or not re.match(r'\d{4}/\d\d/\d\d ', lines[0]):
        raise CannotCheck('the start time of the live EGS was not found')
    print('live server log since its start, %s: %d lines to look at' % (lines[0], len(lines) - 1))
    # one line per kind of refusal
    kinds = {}
    for line in lines[1:]:
        kind = re.sub(r'^\S+ \S+ \S+ \S+ \S+ ', '', line)
        kind = re.sub(r'\(0x[0-9a-f:]+\)', '(...)', kind)
        kinds.setdefault(kind, []).append(line[:19])
    return ['%d times, last %s: %s' % (len(t), max(t), k) for k, t in kinds.items()]


# --- live after the restart -------------------------------------------------------------------------------------------

WATCH = r"""
import glob, json, os, re, subprocess, time
os.nice(15)
R = '%s/'
out = {'services': [], 'dead': [], 'new': {}, 'bad': [], 'reports': []}
ps = subprocess.run(['ps', '-eo', 'pid,etimes,rss,args'], capture_output=True, text=True).stdout.splitlines()
running = {}
for l in ps:
    w = l.split(None, 3)
    if len(w) == 4 and w[3].startswith('ryzom_'):
        try: d = os.path.realpath('/proc/%%s/cwd' %% w[0])
        except OSError: continue
        running[os.path.basename(d)] = (int(w[1]), int(w[2]) // 1024)
LINE = re.compile(rb'(\d{4}/\d\d/\d\d \d\d:\d\d:\d\d) (WRN|ERR|AST) +\S+ +\S+ +(\S+) +(\d+)')
def kinds(path, start, end):
    got = {}
    with open(path, 'rb') as f:
        for l in f:
            m = LINE.match(l)
            if m and start <= m[1].decode() < end:
                # by file and function text without numbers: a line number moves with every build
                k = m[2].decode() + ' ' + m[3].decode() + ' ' + re.sub(r'0x[0-9a-f:]+|\d+', '#', l[m.end():].decode('latin1'))[:70].strip()
                n = got.setdefault(k, [0, l.decode('latin1').strip()[:230]]); n[0] += 1
    return got
stamp = lambda t: time.strftime('%%Y/%%m/%%d %%H:%%M:%%S', time.localtime(t))
now = time.time()
for st in sorted(glob.glob(R + '*/*.state')):
    d = os.path.dirname(st); name = os.path.basename(d)
    if os.path.basename(st)[:-6] != name: continue
    state = open(st).read().strip()
    count = open(st[:-6] + '.start_count').read().strip() if os.path.exists(st[:-6] + '.start_count') else '?'
    if name not in running:
        if state == 'RUNNING': out['dead'].append(name)
        continue
    age, mb = running[name]; start = now - age
    out['services'].append([name, age, mb, count])
    for f in glob.glob(d + '/nel_report_*.log') + glob.glob(d + '/core*'):
        if os.path.getmtime(f) > start: out['reports'].append(f)
    logs = sorted(glob.glob(d + '/log*.log'), key=os.path.getmtime)
    s = stamp(start); cur = {}
    for f in logs:
        if os.path.getmtime(f) >= start:
            for k, v in kinds(f, s, '9').items():
                c = cur.setdefault(k, [0, v[1]]); c[0] += v[0]; c[1] = v[1]
    for k, v in cur.items():
        if k[:3] in ('ERR', 'AST'): out['bad'].append([name, v[0], v[1]])
        else: out['new'][name + ' ' + k] = v
mem = dict(l.split(':') for l in open('/proc/meminfo').read().splitlines())
out['mem'] = {k: int(mem[k].split()[0]) // 1024 for k in ('MemTotal', 'MemAvailable', 'SwapTotal', 'SwapFree')}
v = os.statvfs('/'); out['disk_free_gb'] = v.f_bavail * v.f_frsize // 2**30
print(json.dumps(out))
"""


def check_watch(a):
    r = subprocess.run(['ssh', '-o', 'ConnectTimeout=10', HOST, 'python3 -'], input=(WATCH % LIVE_SERVICES).encode(), capture_output=True, timeout=240)
    if r.returncode:
        raise CannotCheck('ssh %s: %s' % (HOST, r.stderr.decode('utf-8', 'replace').strip()[-400:] or 'exit code %d' % r.returncode))
    d = json.loads(r.stdout)
    if len(d['services']) < 15:
        raise CannotCheck('only %d services found on live: %s' % (len(d['services']), ', '.join(s[0] for s in d['services'])))
    problems = ['%s is not running' % n for n in d['dead']]
    youngest = {s[0]: s[1] for s in d['services']}
    oldest = max(youngest.values())
    for name, age, mb, count in d['services']:
        if count not in ('1', '?') or oldest - age > 600:
            problems.append('%s was started again %d minutes after the others (start count %s)' % (name, (oldest - age) // 60, count))
    problems += ['crash report: ' + f for f in d['reports']]
    problems += ['%s, %d times: %s' % (n, c, l) for n, c, l in d['bad']]
    m = d['mem']
    if m['MemAvailable'] < 500:
        problems.append('live has only %d MB of memory left' % m['MemAvailable'])
    if m['SwapTotal'] and m['SwapFree'] < m['SwapTotal'] * 0.3:
        problems.append('live has used %d of %d MB of swap' % (m['SwapTotal'] - m['SwapFree'], m['SwapTotal']))
    if d['disk_free_gb'] < 10:
        problems.append('live has only %d GB of disk left' % d['disk_free_gb'])
    print('%d services, up for %d min; memory: %d of %d MB left; disk: %d GB left' % (len(d['services']), oldest // 60, m['MemAvailable'],
                                                                                    m['MemTotal'], d['disk_free_gb']))
    # the live logs start anew with each restart, so what was normal before is kept on the PC
    if a.save:
        with open(a.root + WATCH_BEFORE, 'w') as f:
            json.dump({k: v[0] for k, v in d['new'].items()}, f)
        print('%d kinds of warnings kept in %s, to compare with after the restart' % (len(d['new']), a.root + WATCH_BEFORE))
        return problems
    print('largest: ' + ', '.join('%s %d MB' % (s[0], s[2]) for s in sorted(d['services'], key=lambda s: -s[2])[:5]))
    # kinds of warnings the run before did not have: to read, not a stop by themselves
    known = json.loads(read(a.root + WATCH_BEFORE))
    d['new'] = {k: v for k, v in d['new'].items() if k not in known}
    print('%d kinds of warnings that the run before did not have' % len(d['new']))
    for k, (n, line) in sorted(d['new'].items(), key=lambda x: -x[1][0])[:25]:
        print('NEW WARNING, %d times, %s: %s' % (n, k.split()[0], line))
    return problems + check_log()


CHECKS = {'sheets': check_sheets, 'live': check_live, 'log': check_log}
# these take the arguments of the command line
CHECKS_ARGS = {'clean': check_clean, 'patch': check_patch, 'watch': check_watch}


def main():
    global LEVELDESIGN_REF
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('check', choices=sorted({**CHECKS, **CHECKS_ARGS}))
    ap.add_argument('--root', default=ROOT)
    ap.add_argument('--code', help='code tree the release is built from (default: ROOT/code)')
    ap.add_argument('--leveldesign', help='default: ROOT/leveldesign')
    ap.add_argument('--leveldesign-ref', default=LEVELDESIGN_REF, help='live: the commit whose server texts live should have (HEAD of a release checkout)')
    ap.add_argument('--tools', help='folder of the sheet packers (default: ROOT/build_win32/tools/bin/Release)')
    ap.add_argument('--graphics', help='default: ROOT/graphics')
    ap.add_argument('--last', help='clean, patch: branch of the last release, in code and leveldesign (classicplus/releaseNN)')
    ap.add_argument('--last-graphics', help='clean, patch: the graphics of the last release (default: the tag with the name of --last)')
    ap.add_argument('--dev', action='append', help='clean: trees with open work (default: wt_pets, leveldesign and graphics of ROOT)')
    ap.add_argument('--save', action='store_true', help='watch: keep the warnings of the running server, before the restart')
    a = ap.parse_args()
    root = a.root.replace('\\', '/').rstrip('/')
    a.root = root
    LEVELDESIGN_REF = a.leveldesign_ref
    a.last_graphics = a.last_graphics or a.last
    a.code, a.leveldesign, a.graphics = a.code or root + '/code', a.leveldesign or root + '/leveldesign', a.graphics or root + '/graphics'
    a.dev = a.dev or [root + '/wt_pets', root + '/leveldesign', root + '/graphics']
    if a.check in ('clean', 'patch') and not a.last:
        ap.error('%s needs --last classicplus/releaseNN' % a.check)
    try:
        problems = CHECKS_ARGS[a.check](a) if a.check in CHECKS_ARGS else CHECKS[a.check](root, a.code or root + '/code', a.leveldesign or root + '/leveldesign',
                                   a.tools or root + '/build_win32/tools/bin/Release')
    except (CannotCheck, subprocess.TimeoutExpired, OSError) as e:
        print('CANNOT CHECK (%s): %s' % (a.check, e))
        return 2
    for p in problems:
        print('PROBLEM: ' + p)
    print('%s: %s' % (a.check, '%d problem(s), do not go on' % len(problems) if problems else 'OK'))
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
