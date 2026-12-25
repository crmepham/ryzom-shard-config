#!/usr/bin/env python3
"""Checks that stop a Classic+ release whose sheets, code and live files do not belong together.

    python release_check.py sheets    before packing (make_patch.ps1 runs it): the brick families of the sheets
    python release_check.py live      just before the restart: what live will start with is what the client patch holds
    python release_check.py log       after the restart, and again some hours later: purchases the server refused

Exit code 0: all fine. 1: a problem, listed: do not go on. 2: the check itself could not run: do not go on either.
Nothing is changed, on the PC or on live (ssh, read only).

Why (patch 59, 2026-12-22): live kept the sheet_id.bin of the patch before, and the family of the Range bricks was missing
from BRICK_FAMILIES. The trainers showed Range 1 and Sentry, and the server refused every purchase.
"""
import argparse, hashlib, os, re, shlex, struct, subprocess, sys

ROOT = 'E:/ryzomcore_next'
HOST = 'ryzom-vps'
LIVE_SHARD = '/home/ryzom/ryzomcore/pipeline/shard'
LIVE_EGS = '/home/ryzom/ryzomcore/build_server/bin/ryzom_entities_game_service'
LIVE_EGS_LOGS = '/home/ryzom/ryzomcore/pipeline/shard_live/egs'
PACKERS = ('sheets_packer.exe', 'sheets_packer_shard.exe')
# the leveldesign commit a release ships: the pushed release branch (the checkout holds other work in progress)
LEVELDESIGN_REF = 'fork/shard/classic-next-2'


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


CHECKS = {'sheets': check_sheets, 'live': check_live, 'log': check_log}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('check', choices=CHECKS)
    ap.add_argument('--root', default=ROOT)
    ap.add_argument('--code', help='code tree the release is built from (default: ROOT/code)')
    ap.add_argument('--leveldesign', help='default: ROOT/leveldesign')
    ap.add_argument('--tools', help='folder of the sheet packers (default: ROOT/build_win32/tools/bin/Release)')
    a = ap.parse_args()
    root = a.root.replace('\\', '/').rstrip('/')
    try:
        problems = CHECKS[a.check](root, a.code or root + '/code', a.leveldesign or root + '/leveldesign',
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
