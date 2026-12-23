"""Minimal ZEsarUX remote-protocol (ZRCP) client plus an emulator launcher.

    with Emulator(machine='Pentagon', extra=['--enable-divmmc-paging']) as zx:
        print(zx.cmd('get-registers'))
"""
import os
import re
import shutil
import socket
import subprocess
import tempfile
import time

PROMPT_RE = re.compile(rb'\ncommand[^\n]*> $|^command[^\n]*> $')


class ZRCPError(RuntimeError):
    pass


# keyboard matrix: key -> (row index in set-ui-io-ports order, bit)
_ROWS = ['CAPS Z X C V', 'A S D F G', 'Q W E R T', '1 2 3 4 5',
         '0 9 8 7 6', 'P O I U Y', 'ENTER L K J H', 'SPACE SYM M N B']
KEYMAP = {k: (r, b) for r, row in enumerate(_ROWS) for b, k in enumerate(row.split())}
# characters typed with SYMBOL SHIFT
SYMCHARS = {'+': 'K', '-': 'J', '*': 'B', '/': 'V', '=': 'L', '"': 'P', ':': 'Z',
            ';': 'O', ',': 'N', '.': 'M', '(': '8', ')': '9', '<': 'R', '>': 'T', '$': '4'}


class ZRCP:
    def __init__(self, host='127.0.0.1', port=10000, timeout=10.0):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        self.timeout = timeout
        self.key_time = 1.0             # key hold/gap scale: smaller when the emulator runs fast
        self._read_until_prompt()

    def _read_until_prompt(self, timeout=None):
        self.sock.settimeout(timeout or self.timeout)
        buf = b''
        while True:
            m = PROMPT_RE.search(buf)
            if m:
                return buf[:m.start()].decode('latin1')
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ZRCPError('connection closed; got %r' % buf[-200:])
            buf += chunk

    def cmd(self, line, timeout=None, retries=30):
        """Send one command, return its output without the prompt.

        ZEsarUX sometimes answers "Can not enter cpu step mode" although no
        menu is open; that error is retried."""
        for _ in range(retries):
            self.sock.sendall(line.encode('latin1') + b'\n')
            out = self._read_until_prompt(timeout).strip('\n')
            if out.startswith('Error') or '\nError' in out:
                if 'step mode' in out:
                    time.sleep(0.2)
                    continue
                raise ZRCPError('%s -> %s' % (line, out))
            return out
        raise ZRCPError('%s -> %s' % (line, out))

    # -- helpers ---------------------------------------------------------
    def regs(self):
        """Parse get-registers into a dict of ints (PC, SP, AF, BC, ...)."""
        out = self.cmd('get-registers')
        regs = {}
        for tok in out.replace('\n', ' ').split():
            if '=' in tok:
                k, v = tok.split('=', 1)
                try:
                    regs[k] = int(v, 16)
                except ValueError:
                    regs[k] = v
        return regs

    def read(self, addr, length):
        out = self.cmd('read-memory %d %d' % (addr, length))
        return bytes.fromhex(out.strip())

    def write(self, addr, data):
        # write-memory takes decimal byte values
        for i in range(0, len(data), 64):
            part = data[i:i + 64]
            self.cmd('write-memory %d %s' % (addr + i, ' '.join(str(b) for b in part)))

    def ocr(self):
        return self.cmd('get-ocr')

    def keys(self, text):
        self.cmd('send-keys-string 20 "%s"' % text)

    def press(self, *keys, hold=0.12, gap=0.12):
        """Hold the named keys together, then release. Names: letters, digits,
        CAPS, SYM, ENTER, SPACE. Example: press('CAPS', '6') = cursor down."""
        rows = [0x1F] * 8
        for k in keys:
            r, bit = KEYMAP[k.upper()]
            rows[r] &= ~(1 << bit)
        self.cmd('set-ui-io-ports ' + ''.join('%02X' % v for v in rows) + '00')
        time.sleep(hold * self.key_time)
        self.cmd('set-ui-io-ports ' + '1F' * 8 + '00')
        time.sleep(gap * self.key_time)

    def type(self, text):
        """Type text (letters in either case, digits, space, SYMCHARS); '\\n' = ENTER."""
        for ch in text:
            if ch == '\n':
                self.press('ENTER')
            elif ch == ' ':
                self.press('SPACE')
            elif ch in SYMCHARS:
                self.press('SYM', SYMCHARS[ch])
            elif ch.isupper():
                self.press('CAPS', ch)
            else:
                self.press(ch)

    def zone(self, n):
        self.cmd('set-memory-zone %d' % n)

    def zones(self):
        return self.cmd('get-memory-zones')

    def close(self):
        try:
            self.sock.sendall(b'quit\n')
        except OSError:
            pass
        self.sock.close()


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
    s.close()
    return port


class Emulator:
    """Starts a headless ZEsarUX with ZRCP and returns a connected client."""

    def __init__(self, machine='Pentagon', extra=(), exit_after=300, binary=None):
        self.binary = binary or shutil.which('zesarux')
        if not self.binary:
            raise ZRCPError('zesarux not found in PATH')
        self.machine = machine
        self.extra = list(extra)
        self.exit_after = exit_after
        self.proc = None
        self.client = None

    def __enter__(self):
        port = free_port()
        self.logfile = tempfile.NamedTemporaryFile(
            prefix='zesarux-', suffix='.log', delete=False)
        args = [self.binary, '--noconfigfile', '--vo', 'null', '--ao', 'null',
                '--nosplash', '--quickexit', '--exit-after', str(self.exit_after),
                '--machine', self.machine,
                '--enable-remoteprotocol', '--remoteprotocol-port', str(port)] + self.extra
        if shutil.which('stdbuf'):          # line-buffered, so the log can be read live
            args = ['stdbuf', '-oL', '-eL'] + args
        self.proc = subprocess.Popen(args, stdout=self.logfile, stderr=subprocess.STDOUT,
                                     stdin=subprocess.DEVNULL)
        deadline = time.time() + 15
        while True:
            try:
                self.client = ZRCP(port=port)
                break
            except OSError:
                if self.proc.poll() is not None or time.time() > deadline:
                    raise ZRCPError('emulator did not start; log: %s\n%s'
                                    % (self.logfile.name, self.log()))
                time.sleep(0.2)
        return self.client

    def log(self):
        with open(self.logfile.name, 'r', errors='replace') as f:
            return f.read()

    def __exit__(self, *exc):
        if self.client:
            try:
                self.client.sock.sendall(b'exit-emulator\n')
            except OSError:
                pass
            self.client.sock.close()
        if self.proc:
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        if os.path.exists(self.logfile.name) and not exc[0]:
            os.unlink(self.logfile.name)
        return False
