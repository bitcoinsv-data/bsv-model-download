#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Download an open-weight AI model stored on the BSV blockchain.

The script reads the model's manifest from the BSV blockchain. It downloads
the file pieces from the blockchain over HTTPS through public BSV gateways and
APIs. It requests pieces from several services in parallel and tries another
service if one fails. It checks each piece and each complete file against the
SHA-256 hashes in the manifest. Files keep their original names and folder
structure from the source repository. Run the same command again to resume an
interrupted download.
Python 3.8 or later, standard library only.
"""
import argparse, bisect, errno, hashlib, http.client, json, os, re, shutil, ssl, subprocess, sys, threading, time, urllib.error, urllib.request

__version__ = '1.1.1'

SERVERS = [
    'https://ordinals.gorillapool.io/content/{outpoint}',
    'https://ordfs.network/content/{outpoint}',
    'https://api.1sat.app/content/{outpoint}',
    'https://app.reactonchain.com/content/{outpoint}',
    'https://anvil.sendbsv.com/content/{outpoint}',
    'https://ord-rtr-bsv.com/content/{outpoint}',
    'https://api.whatsonchain.com/v1/bsv/main/tx/{txid}/bin',
    'https://satoshi.io/v1/tx/{txid}/download',
    'https://api.ordnet.io/v1/bsv/tx/{txid}/raw',
    'https://junglebus.gorillapool.io/v1/transaction/get/{txid}/bin',
]
MIN_GAP = {'api.whatsonchain.com': 1.0}
MODELS = {
    'Qwen/Qwen3-0.6B-GGUF': ('c1a089345d1376c9fb946a8fb84b2174dda8f069f9ae838de962f395f0efa50e_0', '35531a2bbea14843366100646a41323d6fe3f48921620cd01aa54b4dbe9039a2'),
    'LiquidAI/LFM3-1.7B-GGUF': ('113f2d275721c3c6ef8d3b7d55dccdf35aeb92ac4c6322abb52177db69116fdf_0', 'eca2f33c8251e3ab453e5928b09c1476e6ae050ccd94a6b7183c12fbfe73b443'),
    'tencent/Hy-MT3-1.8B-GGUF': ('ef91c0e970c383f7950ca1559a97a41a2aca6d1d7048adbdee590d263d6d5292_0', 'dc7b5b77282a44839f361b45f910dc55f437aa4e552e5e5a976ba400f84a7b24'),
    'openbmb/MiniCPM5-2B-GGUF': ('3b6ff3df2b059c3438a2db8c716e0186c2f4fad576e060138e484245fbbe98f4_0', '7fd45b1b7012a267606874a596b8438e625da4ad07238af48472421a631a7da4'),
    'google/gemma-4-E2B-it-qat-q4_0-gguf': ('69685adac4d7778982e4e05ec79c16e287cfb16e2ae5849af16b4ba49d06140e_0', 'ade0e82c7da6264be87b6d1cbaf1df427dbae2c8ecda9848340c760c6a5f94bf'),
    'mistralai/Ministral-3-3B-Instruct-2512-GGUF': ('e18862ca94a080377d22d9c680d44bd9d321c0788d976de348d3231aa62be363_0', '2d1381d40f879e67e53197e2da14c86a22902c7cd9e7efc791197193e69b0a93'),
    'ibm-granite/granite-4.2-3b-GGUF': ('d13f5d6844ac8d69360be19d83cced496f24b63f125a81657960ae1e62bcd863_0', 'c4d51d2e1876095ddd6a6d5f9649ad968dd09ab92d1e8d2159720d01d73686a8'),
    'Nanbeige/Nanbeige4.3-3B-GGUF': ('99880a0a31bf485ca7b322f850c47372a655415d19dfe3543b3e50fcd7559c5c_0', '46d86d1a86a522fb1a59f997e0523ec11f46f5db2f38a1879604f43dd659e793'),
    'AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF': ('52f6819430019c62e092486b025dab3c82407541431f0d3296b7b1e387eacd2d_0', '3b340996ef15fca286ee40d247ef191d5809e6d400e668d99209049970110b33'),
}
STALL, IN_A_ROW, SECOND_COPY_AFTER, NO_DATA, NO_PIECE, ONE_REQUEST = 60, 5, 60, 300, 1800, 300
MANIFEST_MAX = 16 << 20
FAT_MAX = (1 << 32) - 1
FAT_NAMES = ('fat', 'fat12', 'fat16', 'fat32', 'vfat', 'msdos', 'msdosfs', 'umsdos')
UA = {'User-Agent': f'bsv-model-download/{__version__}'}
OUTPOINT = re.compile(r'[0-9a-f]{64}_\d+')
HASH = re.compile(r'[0-9a-f]{64}')
REPO = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}')
WORD = re.compile(r'[A-Za-z0-9._-]{1,100}')
TEXT = re.compile(r'[ -~]{1,100}')
RESERVED = re.compile(r'(?i)(con|prn|aux|nul|com[0-9\u00b9\u00b2\u00b3]|lpt[0-9\u00b9\u00b2\u00b3])(\..*)?')
STOP = threading.Event()
LAST_DATA = [time.monotonic()]
RECEIVED = [0]
COUNT = threading.Lock()
LINE = ['']
OUT = threading.Lock()
TLS = ssl.create_default_context()
if sys.platform == 'darwin' and not TLS.get_ca_certs() and os.path.isfile('/etc/ssl/cert.pem'):
    TLS.load_verify_locations('/etc/ssl/cert.pem')


class Redirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        fp.close()
        if not newurl.lower().startswith(('http://', 'https://')):
            raise urllib.error.HTTPError(newurl, code, 'redirect not allowed', headers, fp)
        return super().redirect_request(req, fp, 307 if code == 308 else code, msg, headers, newurl)

    http_error_308 = urllib.request.HTTPRedirectHandler.http_error_302


OPENER = urllib.request.build_opener(urllib.request.HTTPSHandler(context=TLS), Redirect)


class NotFound(Exception):
    pass


class Busy(Exception):
    def __init__(self, wait, code):
        super().__init__(f'busy, retry in {wait} s')
        self.wait = wait
        self.code = code


class Unreachable(Exception):
    answered = False


def answered(e):
    e.answered = True
    return e


class Cancelled(Exception):
    def __init__(self):
        super().__init__('cancelled')


def http_get(url, limit, cancel=None, deadline=None):
    end = time.monotonic() + ONE_REQUEST if deadline is None else deadline
    box = []

    def start():
        try:
            box.append(OPENER.open(urllib.request.Request(url, headers=UA), timeout=STALL))
        except BaseException as e:
            box.append(e)
    opening = threading.Thread(target=start, daemon=True)
    opening.start()
    try:
        while opening.is_alive():
            if cancel is not None and (STOP.is_set() or cancel.is_set()):
                raise Cancelled()
            if time.monotonic() > end:
                raise Unreachable('timed out')
            opening.join(0.5)
        if isinstance(box[0], BaseException):
            raise box[0]
        try:
            with box[0] as r:
                read = getattr(r, 'read1', r.read)
                parts, n = [], 0
                while True:
                    if cancel is not None and (STOP.is_set() or cancel.is_set()):
                        raise Cancelled()
                    if deadline is not None and time.monotonic() > deadline:
                        raise Unreachable('timed out')
                    b = read(1 << 16)
                    if not b:
                        if getattr(r, 'length', None):
                            raise Unreachable('connection closed early')
                        return b''.join(parts)
                    LAST_DATA[0] = time.monotonic()
                    with COUNT:
                        RECEIVED[0] += len(b)
                    n += len(b)
                    if n > limit:
                        raise ValueError('answer too long')
                    parts.append(b)
        except Unreachable as e:
            raise answered(e)
        except (http.client.HTTPException, OSError) as e:
            raise answered(Unreachable(str(getattr(e, 'reason', '') or e) or type(e).__name__))
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise NotFound('HTTP 404')
        if e.code in (429, 503):
            try:
                wait = min(int(e.headers.get('Retry-After', '5')), 30)
            except ValueError:
                wait = 5
            raise Busy(max(wait, 1), e.code)
        if e.code >= 500:
            raise Unreachable(f'HTTP {e.code}')
        raise ValueError(f'HTTP {e.code}')
    except (urllib.error.URLError, http.client.HTTPException, OSError) as e:
        raise Unreachable(str(getattr(e, 'reason', '') or e) or type(e).__name__)


def varint(b, i):
    x = b[i]
    if x < 0xfd:
        return x, i + 1
    n = {0xfd: 2, 0xfe: 4, 0xff: 8}[x]
    if i + n >= len(b):
        raise ValueError('transaction is cut short')
    return int.from_bytes(b[i + 1:i + 1 + n], 'little'), i + 1 + n


def output_script(tx, vout):
    ef = tx[4:10] == b'\0\0\0\0\0\xef'
    i = 10 if ef else 4
    n, i = varint(tx, i)
    if n > len(tx):
        raise ValueError('transaction is not valid')
    for _ in range(n):
        i += 36
        k, i = varint(tx, i)
        i += k + 4
        if ef:
            i += 8
            k, i = varint(tx, i)
            i += k
    n, i = varint(tx, i)
    if n > len(tx):
        raise ValueError('transaction is not valid')
    for out in range(n):
        i += 8
        k, i = varint(tx, i)
        if out == vout:
            if i + k > len(tx):
                raise ValueError('transaction is cut short')
            return memoryview(tx)[i:i + k]
        i += k
    raise ValueError(f'transaction has no output {vout}')


def pushes(s):
    i = 0
    while i < len(s):
        op = s[i]
        i += 1
        if 1 <= op <= 75:
            n = op
        elif op in (76, 77, 78):
            w = {76: 1, 77: 2, 78: 4}[op]
            n = int.from_bytes(s[i:i + w], 'little')
            i += w
        else:
            yield op, b'' if op == 0 else None
            continue
        yield op, s[i:i + n]
        i += n


def inscription(script):
    p = list(pushes(script))
    for k in range(len(p) - 2):
        if p[k][0] == 0 and p[k + 1][0] == 0x63 and p[k + 2][1] == b'ord':
            j = k + 3
            while j < len(p) and p[j][0] != 0x68:
                if p[j][0] == 0:
                    data = []
                    j += 1
                    while j < len(p) and p[j][0] != 0x68:
                        data.append(p[j][1] or b'')
                        j += 1
                    return b''.join(data)
                j += 2
    raise ValueError('no inscription in this output')


def raw_tx(b, txid):
    def tries():
        yield b
        s = b.strip()
        if s[:1] == b'{':
            try:
                yield bytes.fromhex(json.loads(s).get('hex', ''))
            except (ValueError, AttributeError):
                pass
        else:
            try:
                yield bytes.fromhex(s.decode('ascii'))
            except ValueError:
                pass
    for tx in tries():
        if hashlib.sha256(hashlib.sha256(tx).digest()).digest()[::-1].hex() == txid:
            return tx
    raise ValueError('transaction does not match its ID')


def fetch(server, outpoint, size=None, cancel=None, deadline=None):
    txid, vout = outpoint.rsplit('_', 1)
    url = server.replace('{outpoint}', outpoint).replace('{txid}', txid)
    limit = MANIFEST_MAX if size is None else size
    if '{txid}' in server:
        b = inscription(output_script(raw_tx(http_get(url, 2 * limit + (1 << 20), cancel, deadline), txid), int(vout)))
    else:
        b = http_get(url, limit, cancel, deadline)
    if size is not None and len(b) != size:
        raise ValueError('wrong length')
    if len(b) > limit:
        raise ValueError('answer too long')
    return b


def safe_path(path):
    parts = path.split('/') if isinstance(path, str) else []
    if not parts or any(p in ('', '.', '..') or p != p.rstrip(' .') or re.search(r'[\\:*?"<>|\x00-\x1f\x7f-\x9f]', p) or RESERVED.fullmatch(p)
                        or p.casefold().endswith('.incomplete') for p in parts):
        raise ValueError(f'unsafe path in the manifest: {path!r}')
    return parts


def check_manifest(m):
    if not (isinstance(m.get('repo_id'), str) and REPO.fullmatch(m['repo_id']) and '..' not in m['repo_id']
            and isinstance(m.get('revision'), str) and WORD.fullmatch(m['revision'])
            and isinstance(m.get('license'), str) and TEXT.fullmatch(m['license'])):
        raise ValueError('repo_id, revision or license is missing or not valid')
    seen = {}
    for f in m['files']:
        key = '/'.join(safe_path(f['path'])).casefold()
        if key in seen:
            raise ValueError(f'two files with the same name: {seen[key]} and {f["path"]}')
        seen[key] = f['path']
        if type(f['size_bytes']) is not int or sum(c['size_bytes'] for c in f['chunks']) != f['size_bytes'] or not HASH.fullmatch(f['sha256']):
            raise ValueError(f'the entry for {f["path"]} is not valid')
        for c in f['chunks']:
            if not OUTPOINT.fullmatch(c['outpoint']) or not HASH.fullmatch(c['sha256']) or type(c['size_bytes']) is not int or not 0 < c['size_bytes'] <= MANIFEST_MAX:
                raise ValueError(f'the entry for {f["path"]} is not valid')
    keys = sorted(seen)
    for key in keys:
        i = bisect.bisect_left(keys, key + '/')
        if i < len(keys) and keys[i].startswith(key + '/'):
            raise ValueError(f'{seen[key]} is both a file and a folder')


def load_manifest(outpoint, sha, servers):
    order = [s for s in sorted(servers, key=lambda s: '{txid}' not in s) if sha is not None or '{txid}' in s]
    if not order:
        raise RuntimeError('these servers cannot prove the manifest is genuine: add --sha256 with the manifest\'s SHA-256')
    err, final, t0 = None, None, time.monotonic()
    for attempt in range(3):
        if attempt:
            time.sleep(5 * attempt)
        retry = []
        for s in order:
            try:
                b = fetch(s, outpoint, deadline=time.monotonic() + ONE_REQUEST)
                if sha is not None and hashlib.sha256(b).hexdigest() != sha:
                    raise ValueError('SHA-256 does not match')
                try:
                    m = json.loads(b)
                    check_manifest(m)
                except (ValueError, KeyError, TypeError, AttributeError) as e:
                    raise ValueError(f'this ID is not a valid model manifest ({str(e)[:150]})')
                return m
            except (Unreachable, Busy) as e:
                err = e
                retry.append(s)
            except Exception as e:
                final = final or e
        order = retry
        if not order or time.monotonic() - t0 > ONE_REQUEST:
            break
    raise RuntimeError(f'the manifest could not be downloaded ({final or err})')


def pick_files(m, names):
    if not names:
        return m['files']
    known = {f['path'] for f in m['files']}
    bad = [n for n in names if n not in known]
    if bad:
        raise RuntimeError(f'not in this model: {", ".join(bad)}. Files: {", ".join(sorted(known))}')
    return [f for f in m['files'] if f['path'] in names]


def size_text(n):
    for unit, d in (('GB', 1e9), ('MB', 1e6), ('kB', 1e3)):
        if n >= d:
            return f'{n / d:.2f} {unit}'
    return f'{int(n)} B'


def files_text(n):
    return f'{n} file' if n == 1 else f'{n} files'


def file_system(path):
    try:
        path = os.path.realpath(path)
        if os.name == 'nt':
            import ctypes
            k = ctypes.WinDLL('kernel32')
            vol, name = ctypes.create_unicode_buffer(1024), ctypes.create_unicode_buffer(64)
            if k.GetVolumePathNameW(path, vol, 1024) and k.GetVolumeInformationW(vol.value, None, 0, None, None, None, name, 64):
                return name.value
            return ''
        try:
            with open('/proc/self/mounts', encoding='utf-8', errors='replace') as fh:
                rows = [(re.sub(r'\\([0-7]{3})', lambda m: chr(int(m.group(1), 8)), p[1]), p[2]) for p in (line.split() for line in fh) if len(p) >= 3]
        except OSError:
            out = subprocess.run(['/sbin/mount'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, timeout=10).stdout
            rows = [m.groups() for m in re.finditer(r'(?m)^.+? on (.+) \(([^,()]+)', out)]
        best, kind = '', ''
        for mnt, fs in rows:
            a, b = (path.lower(), mnt.lower()) if sys.platform == 'darwin' else (path, mnt)
            if (a == b or a.startswith(b.rstrip('/') + '/')) and len(mnt) >= len(best):
                best, kind = mnt, fs
        return kind
    except Exception:
        return ''


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as fh:
        for b in iter(lambda: fh.read(8 << 20), b''):
            h.update(b)
    return h.hexdigest()


def clear_line():
    if LINE[0]:
        sys.stdout.write('\r' + ' ' * len(LINE[0]) + '\r')
        sys.stdout.flush()
        LINE[0] = ''


class TooLarge(RuntimeError):
    pass


class InUse(RuntimeError):
    pass


def sharing_violation(path):
    import ctypes, ctypes.wintypes
    k32 = ctypes.WinDLL('kernel32', use_last_error=True)
    k32.CreateFileW.restype = ctypes.wintypes.HANDLE
    k32.CreateFileW.argtypes = [ctypes.wintypes.LPCWSTR, ctypes.wintypes.DWORD, ctypes.wintypes.DWORD, ctypes.c_void_p, ctypes.wintypes.DWORD, ctypes.wintypes.DWORD, ctypes.wintypes.HANDLE]
    k32.CloseHandle.argtypes = [ctypes.wintypes.HANDLE]
    h = k32.CreateFileW(os.path.abspath(path), 0xC0000000, 7, None, 3, 0x80, None)
    if h == ctypes.wintypes.HANDLE(-1).value:
        return ctypes.get_last_error() in (32, 33)
    k32.CloseHandle(h)
    return False


def lock_part(fh):
    if os.name == 'nt':
        import ctypes, ctypes.wintypes, msvcrt

        class OVERLAPPED(ctypes.Structure):
            _fields_ = [('Internal', ctypes.c_void_p), ('InternalHigh', ctypes.c_void_p), ('Offset', ctypes.wintypes.DWORD), ('OffsetHigh', ctypes.wintypes.DWORD), ('hEvent', ctypes.wintypes.HANDLE)]
        k32 = ctypes.WinDLL('kernel32', use_last_error=True)
        k32.LockFileEx.argtypes = [ctypes.wintypes.HANDLE, ctypes.wintypes.DWORD, ctypes.wintypes.DWORD, ctypes.wintypes.DWORD, ctypes.wintypes.DWORD, ctypes.POINTER(OVERLAPPED)]
        ov = OVERLAPPED(OffsetHigh=0x40000000)
        return bool(k32.LockFileEx(msvcrt.get_osfhandle(fh.fileno()), 3, 0, 1, 0, ctypes.byref(ov))) or ctypes.get_last_error() not in (32, 33)
    import fcntl
    try:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as e:
        return e.errno not in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EACCES)
    return True


class Job:
    def __init__(self, f, root):
        self.f = f
        self.dest = os.path.join(root, *safe_path(f['path']))
        self.tmp = self.dest + '.incomplete'
        self.lock = threading.Lock()
        self.fh = None
        self.left = 0
        self.closed = False


class Piece:
    __slots__ = ('job', 'i', 'chunk', 'offset', 'done')

    def __init__(self, job, i, chunk, offset):
        self.job, self.i, self.chunk, self.offset, self.done = job, i, chunk, offset, False


class Downloader:
    def __init__(self, servers):
        self.servers = servers
        self.cv = threading.Condition()
        self.queue = []
        self.flight = {}
        self.started = {}
        self.failed = {}
        self.missing = {}
        self.bad = {}
        self.bad_why = {}
        self.down = set()
        self.heard = set()
        self.row = {}
        self.error = None
        self.why = ''
        self.got = 0
        self.last_ok = time.monotonic()
        self.bytes_ok = 0
        self.peak = 0

    def usable(self, p, s, second=False):
        return (second or s not in self.failed.get(p, ())) and s not in self.missing.get(p, ()) and s not in self.bad.get(p, ())

    def take(self, s):
        for k, p in enumerate(self.queue):
            if self.usable(p, s):
                return self.queue.pop(k)
        now = time.monotonic()
        for p, who in sorted(self.flight.items(), key=lambda x: (x[0].job.f['path'], x[0].i)):
            if s not in who and len(who) < 2 and now - self.started[p] > SECOND_COPY_AFTER and self.usable(p, s, second=True):
                return p
        return None

    def fail(self, msg, kind=RuntimeError):
        if self.error is None:
            self.error = kind(msg)

    def settle(self, p):
        missing, bad, failed = self.missing.get(p, set()), self.bad.get(p, set()), self.failed.get(p, set())
        silent = [s for s in self.down if s not in self.heard]
        live = [s for s in range(len(self.servers)) if s not in silent]
        gone = len(silent)
        note = '' if not gone else '; 1 server could not be reached' if gone == 1 else f'; {gone} servers could not be reached'
        if live and all(s in missing for s in live):
            self.fail(f'piece {p.i + 1} of {p.job.f["path"]} was not found on any server{note}')
        elif live and all(s in missing or s in bad for s in live):
            what = 'every server sent wrong data' if not missing else 'the servers sent wrong data or do not have it'
            self.fail(f'piece {p.i + 1} of {p.job.f["path"]}: {what} ({self.bad_why.get(p, "")}){note}')
        elif all(s in failed or s in missing or s in bad for s in live or range(len(self.servers))):
            failed.clear()

    def worker(self, s):
        server = self.servers[s]
        gap = MIN_GAP.get(server.split('/')[2], 0)
        last = 0.0
        while True:
            with self.cv:
                while True:
                    if self.error or STOP.is_set() or (not self.queue and not self.flight):
                        return
                    p = self.take(s)
                    if p is not None:
                        break
                    self.cv.wait(0.5)
                cancel = threading.Event()
                self.flight.setdefault(p, {})[s] = cancel
                self.started.setdefault(p, time.monotonic())
            pause = last + gap - time.monotonic()
            if pause > 0:
                time.sleep(pause)
            last = time.monotonic()
            try:
                c = p.chunk
                b = fetch(server, c['outpoint'], c['size_bytes'], cancel)
                if hashlib.sha256(b).hexdigest() != c['sha256']:
                    raise ValueError('SHA-256 does not match')
            except Cancelled:
                with self.cv:
                    self.flight.get(p, {}).pop(s, None)
                    if p in self.flight and not self.flight[p]:
                        del self.flight[p]
                        self.started.pop(p, None)
                    self.cv.notify_all()
                continue
            except Exception as e:
                rest = self.failure(s, p, e)
                if rest:
                    time.sleep(rest)
                continue
            with self.cv:
                self.row[s] = 0
                self.down.discard(s)
                self.heard.add(s)
                self.last_ok = time.monotonic()
                self.bytes_ok = RECEIVED[0]
                self.peak = 0
                mine = not p.done
                if mine:
                    p.done = True
                    for other, ev in self.flight.pop(p, {}).items():
                        if other != s:
                            ev.set()
                    self.started.pop(p, None)
            if not mine:
                continue
            try:
                with p.job.lock:
                    if p.job.closed:
                        return
                    p.job.fh.seek(p.offset)
                    p.job.fh.write(b)
            except Exception as e:
                with self.cv:
                    if isinstance(e, OSError) and e.errno == errno.EFBIG:
                        self.fail(f'could not write {p.job.f["path"]}: the file is too large for the file system of this drive. FAT32 drives cannot hold files larger than 4 GB. Choose a folder on another drive with --local-dir', TooLarge)
                    else:
                        self.fail(f'could not write {p.job.f["path"]} ({e})')
                    self.cv.notify_all()
                return
            with self.cv:
                p.job.left -= 1
                self.got += len(b)
                self.cv.notify_all()

    def failure(self, s, p, e):
        with self.cv:
            who = self.flight.get(p, {})
            who.pop(s, None)
            if p in self.flight and not who:
                del self.flight[p]
                self.started.pop(p, None)
            if p.done:
                return 0
            self.why = str(e) or type(e).__name__
            if not isinstance(e, Unreachable) or e.answered:
                self.heard.add(s)
            rest = 0
            if isinstance(e, NotFound):
                self.missing.setdefault(p, set()).add(s)
            else:
                self.failed.setdefault(p, set()).add(s)
                if isinstance(e, Busy):
                    rest = e.wait
                else:
                    if not isinstance(e, Unreachable):
                        self.bad.setdefault(p, set()).add(s)
                        self.bad_why[p] = self.why
                    self.row[s] = self.row.get(s, 0) + 1
                    if self.row[s] >= IN_A_ROW:
                        self.down.add(s)
                    rest = 30 if s in self.down else min(self.row[s], 10)
            if p not in self.flight and p not in self.queue:
                self.queue.append(p)
                self.queue.sort(key=lambda x: (x.job.f['path'], x.i))
            for q in set(self.failed) | set(self.missing):
                if not q.done and q not in self.flight:
                    self.settle(q)
            self.cv.notify_all()
            return rest


def prepare(job, say):
    f = job.f
    os.makedirs(os.path.dirname(job.dest) or '.', exist_ok=True)
    if os.path.isfile(job.dest) and os.path.getsize(job.dest) == f['size_bytes'] and file_sha256(job.dest) == f['sha256']:
        say(f'{f["path"]}: already downloaded, OK')
        return []
    have = set()
    old = os.path.isfile(job.tmp)
    in_use = InUse(f'{f["path"]}.incomplete is being used by another process, such as another download of the same file. Wait for that process to finish, then run the same command again')
    try:
        fh = os.fdopen(os.open(job.tmp, os.O_RDWR | os.O_CREAT | getattr(os, 'O_BINARY', 0)), 'r+b')
    except PermissionError:
        if os.name == 'nt' and sharing_violation(job.tmp):
            raise in_use
        raise
    if not lock_part(fh):
        fh.close()
        raise in_use
    job.fh = fh
    if old:
        say(f'{f["path"]}: checking the part already downloaded')
        off = 0
        for i, c in enumerate(f['chunks']):
            fh.seek(off)
            b = fh.read(c['size_bytes'])
            if len(b) == c['size_bytes'] and hashlib.sha256(b).hexdigest() == c['sha256']:
                have.add(i)
            off += c['size_bytes']
    pieces, off = [], 0
    for i, c in enumerate(f['chunks']):
        if i not in have:
            pieces.append(Piece(job, i, c, off))
        off += c['size_bytes']
    job.left = len(pieces)
    if have:
        say(f'{f["path"]}: resuming, {len(have)} of {len(f["chunks"])} pieces already there')
    return pieces


def finish(job):
    with job.lock:
        job.fh.truncate(job.f['size_bytes'])
        job.fh.flush()
    if file_sha256(job.tmp) != job.f['sha256']:
        with job.lock:
            job.fh.close()
            job.closed = True
        return False
    if os.name == 'nt':
        with job.lock:
            job.fh.close()
            job.closed = True
    for attempt in range(10):
        try:
            os.replace(job.tmp, job.dest)
            return True
        except OSError as e:
            err = e
            if not isinstance(e, PermissionError):
                break
            time.sleep(0.2)
    raise RuntimeError(f'{job.f["path"]} is downloaded and checked, but it could not be saved under its name ({err}). If a program has it open, close it')


def download(m, root, names, servers, verify):
    files = pick_files(m, names)
    tty = sys.stdout.isatty()

    def say(msg, progress=False):
        with OUT:
            if progress:
                if tty:
                    sys.stdout.write('\r' + msg.ljust(len(LINE[0])))
                    sys.stdout.flush()
                    LINE[0] = msg
                return
            clear_line()
            print(msg, flush=True)

    total = sum(f['size_bytes'] for f in files)
    print(f'{m["repo_id"]} (revision {m["revision"][:7]}, {m["license"]}): {files_text(len(files))}, {size_text(total)} -> {root}', flush=True)
    jobs = [Job(f, root) for f in files]
    todo_jobs = [j for j in jobs if not (os.path.isfile(j.dest) and os.path.getsize(j.dest) == j.f['size_bytes'])]
    big = [j.f for j in todo_jobs if j.f['size_bytes'] > FAT_MAX]
    kind = file_system(root) if big else ''
    if kind.lower() in FAT_NAMES:
        raise RuntimeError(f'{big[0]["path"]} ({size_text(big[0]["size_bytes"])}) is too large for {root}: its file system ({kind}) cannot hold files larger than 4 GB. Choose a folder on another drive with --local-dir')
    os.makedirs(root, exist_ok=True)
    need = sum(j.f['size_bytes'] - (os.path.getsize(j.tmp) if os.path.isfile(j.tmp) else 0) for j in todo_jobs)
    free = shutil.disk_usage(root).free
    if need > free:
        raise RuntimeError(f'not enough disk space: {size_text(need)} needed, {size_text(free)} free')
    d = Downloader(servers)
    try:
        for j in jobs:
            d.queue += prepare(j, say)
        active = [j for j in jobs if j.fh is not None]
        todo = sum(p.chunk['size_bytes'] for p in d.queue)
        threads = [threading.Thread(target=d.worker, args=(s,), daemon=True) for s in range(len(servers))]
        LAST_DATA[0] = d.last_ok = time.monotonic()
        d.bytes_ok, d.peak = RECEIVED[0], 0
        for t in threads:
            t.start()
        t0, failed = time.monotonic(), []
        prev = t0
        while active:
            time.sleep(0.5)
            with d.cv:
                now = time.monotonic()
                if now - prev > 30:
                    lost = now - prev
                    LAST_DATA[0] = min(LAST_DATA[0] + lost, now)
                    d.last_ok = min(d.last_ok + lost, now)
                prev = now
                d.peak = max(d.peak, sum(2 * p.chunk['size_bytes'] + (1 << 20) if '{txid}' in d.servers[s] else p.chunk['size_bytes'] for p, w in d.flight.items() for s in w))
                if not d.error and (d.queue or d.flight):
                    why = f' ({d.why})' if d.why else ''
                    if now - LAST_DATA[0] > NO_DATA:
                        d.fail(f'no data from any server for {NO_DATA // 60} minutes{why}')
                    elif now - d.last_ok > NO_PIECE:
                        since = RECEIVED[0] - d.bytes_ok
                        if since < (now - d.last_ok) * 1024 or since > 2 * d.peak:
                            d.fail(f'no piece could be downloaded for {int(now - d.last_ok) // 60} minutes{why}')
                if d.error:
                    raise d.error
                ready = [j for j in active if j.left == 0]
                got = d.got
            for j in ready:
                active.remove(j)
                if finish(j):
                    say(f'{j.f["path"]}: OK')
                else:
                    failed.append(j.f['path'])
                    say(f'{j.f["path"]}: FAILED (SHA-256 does not match)')
            if active and todo:
                rate = got / max(time.monotonic() - t0, 0.001)
                say(f'Downloading: {got * 100 // todo}% of {size_text(todo)}, {size_text(rate)}/s', progress=True)
    except RuntimeError as e:
        if not isinstance(e, (TooLarge, InUse)) and any(os.path.isfile(j.tmp) for j in jobs):
            raise RuntimeError(f'{e}. Run the same command again to resume')
        raise
    finally:
        STOP.set()
        with d.cv:
            d.cv.notify_all()
        for j in jobs:
            if j.fh is not None and not j.closed:
                with j.lock:
                    try:
                        j.fh.close()
                    except OSError:
                        pass
                    j.closed = True
    if failed:
        raise RuntimeError(f'{files_text(len(failed))} did not match the SHA-256. Run the same command again to repair')
    if verify:
        verify_source(m, root, files)
    print(f'Done: {files_text(len(files))} in {root}')


def verify_source(m, root, files):
    url = f'https://huggingface.co/api/models/{m["repo_id"]}/tree/{m["revision"]}?recursive=1'
    note = '. The downloaded files match the manifest'
    t0, wait = time.monotonic(), 0
    for attempt in range(3):
        if attempt:
            time.sleep(max(5 * attempt, wait))
        try:
            body = http_get(url, MANIFEST_MAX, deadline=time.monotonic() + ONE_REQUEST)
            break
        except Busy as e:
            why, wait = f'answered HTTP {e.code}', e.wait
        except Unreachable as e:
            why = f'answered {e}' if str(e).startswith('HTTP ') else f'could not be reached ({str(e)[:150]})'
        except Exception as e:
            if str(e).startswith('HTTP '):
                raise RuntimeError(f'the source repository answered {e}{note}')
            raise RuntimeError(f'the source repository could not be reached ({str(e)[:150]}){note}')
        if time.monotonic() - t0 > ONE_REQUEST:
            raise RuntimeError(f'the source repository {why}{note}')
    else:
        raise RuntimeError(f'the source repository {why}{note}')
    try:
        tree = {x['path']: x for x in json.loads(body) if x.get('type') == 'file'}
    except (ValueError, TypeError, KeyError, AttributeError):
        raise RuntimeError(f'the source repository sent an answer that is not a file list{note}')
    print('Comparing with the source repository:')
    for f in files:
        x = tree.get(f['path'])
        if x is None:
            raise RuntimeError(f'{f["path"]} is not in the source repository')
        if x.get('lfs'):
            same = x['lfs']['oid'] == f['sha256'] and x['lfs']['size'] == f['size_bytes']
        else:
            with open(os.path.join(root, *safe_path(f['path'])), 'rb') as fh:
                b = fh.read()
            same = hashlib.sha1(b'blob %d\0' % len(b) + b).hexdigest() == x['oid']
        print(f'{f["path"]}: {"same" if same else "DIFFERENT"}')
        if not same:
            raise RuntimeError(f'{f["path"]} differs from the source repository')


def main():
    if sys.version_info < (3, 8):
        sys.exit('error: Python 3.8 or later is needed, this is Python ' + sys.version.split()[0])
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(errors='backslashreplace')
        except (AttributeError, ValueError):
            pass
    ap = argparse.ArgumentParser(prog='bsv-model-download', description=__doc__.split('\n\n')[0], epilog=__doc__.split('\n\n', 1)[1],
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--version', action='version', version=f'%(prog)s {__version__}')
    sub = ap.add_subparsers(dest='cmd', required=True, metavar='COMMAND')
    sub.add_parser('list', help='list the models')
    d = sub.add_parser('download', help='download a model')
    d.add_argument('model', help='a model from the list, e.g. Qwen/Qwen3-0.6B-GGUF, or a manifest ID (TXID_VOUT)')
    d.add_argument('files', nargs='*', help='only these files (paths as in the model)')
    d.add_argument('--local-dir', help='folder for the files (default: the model name)')
    d.add_argument('--sha256', help='SHA-256 of the manifest, to check a manifest ID that is not in the list')
    d.add_argument('--server', action='append', metavar='URL',
                   help='use this server instead of the built-in list (repeatable): an ordinals server, '
                        'or a URL with {txid} that returns raw transactions, e.g. a BSV node: http://127.0.0.1:8332/rest/tx/{txid}.bin')
    d.add_argument('--dry-run', action='store_true', help='list the files, sizes and SHA-256, then stop')
    d.add_argument('--verify-source', action='store_true', help='also compare every file with the source repository')
    a, extra = ap.parse_known_args()
    if extra:
        if a.cmd != 'download' or any(x.startswith('-') for x in extra):
            ap.error('unrecognized arguments: ' + ' '.join(extra))
        a.files += extra
    if a.cmd == 'list':
        for repo, (op, _) in MODELS.items():
            print(f'{repo}  {op}')
        return
    servers = SERVERS
    if a.server:
        servers = [s if '{' in s else s.rstrip('/') + '/content/{outpoint}' for s in a.server]
        for s in servers:
            if not re.match(r'https?://[^/\s]+', s):
                raise RuntimeError(f'not a server URL: {s}')
    if a.model in MODELS:
        outpoint, sha = MODELS[a.model]
    elif OUTPOINT.fullmatch(a.model):
        outpoint = a.model
        sha = next((h for op, h in MODELS.values() if op == outpoint), None)
    else:
        raise RuntimeError(f'{a.model} is not in the list. Run: list')
    if a.sha256:
        if sha is not None and a.sha256.lower() != sha:
            raise RuntimeError('--sha256 does not match this manifest')
        sha = a.sha256.lower()
    m = load_manifest(outpoint, sha, servers)
    files = pick_files(m, a.files)
    if a.dry_run:
        for f in files:
            print(f'{f["sha256"]}  {f["size_bytes"]:>14}  {f["path"]}')
        return
    root = a.local_dir or m['repo_id'].split('/')[-1]
    download(m, root, a.files, servers, a.verify_source)


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        STOP.set()
        with OUT:
            clear_line()
        sys.exit('Stopped. Run the same command again to resume.')
    except Exception as e:
        STOP.set()
        with OUT:
            clear_line()
        sys.exit('error: ' + ''.join(c if c.isprintable() else '?' for c in str(e)))
