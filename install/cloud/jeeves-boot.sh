#!/bin/bash
# Jeeves takes up his post on a fresh cloud machine (#946). One script for
# every cloud: GCP runs it at each boot as its startup script; AWS Lightsail
# runs it once as the launch script, and it asks cloud-init to run it at every
# boot after (raise_every_boot). So it is safe to run again.
#
# What it is given, as variables set before it runs:
#   JEEVES_IMAGE        the image to run, e.g. ghcr.io/nishkarsh/jeeves-daemon:<tag>
#   TS_HOSTNAME         his name on the owner's tailnet (default: jeeves)
#   JEEVES_TZ           the household's timezone (default: UTC)
#   GHCR_USER           the account a private image is pulled as (optional)
#   JEEVES_IMAGE_SOURCE "ghcr" (default: JEEVES_IMAGE is pulled, with GHCR_TOKEN
#                       when one is given) or "licence" (#2302, slice 7: the
#                       image is fetched from the workshop's own registry with
#                       a pass the buyer's licence earns; JEEVES_IMAGE is not
#                       used). The choice is the installer's, never a fallback.
#   JEEVES_PASS_URL     a pass service of the household's own (licence only)
#   JEEVES_SECRETS      where the secrets are: "inline" (default) or "gcp"
#   JEEVES_LODGINGS_PROVIDER  "aws" on Lightsail, with JEEVES_MACHINE (its name)
#                       and JEEVES_PORTS_AS_MADE (ports the template opened, e.g. 22)
#   JEEVES_BACKUP_BUCKET on Google Cloud, gs://name[/folder], or AWS Lightsail,
#                       s3://name[/folder] (instance attached to the bucket under
#                       its Resource access): archives sent by this machine (optional)
#   inline: TS_AUTHKEY, GHCR_TOKEN, JEEVES_LICENCE (the licence, on its one line)
#   gcp:    JEEVES_TS_SECRET, JEEVES_GHCR_SECRET, JEEVES_LICENCE_SECRET, names in
#           Secret Manager, read with the VM's own service account
#
# Nothing here opens a port. He reaches out to the owner's tailnet, and the
# owner's phone reaches him through it; the owner invitation he prints is
# copied to this machine's serial console, which only the owner's cloud
# console shows.
set -euo pipefail

LOG=/var/log/jeeves-boot.log
exec > >(tee -a "$LOG") 2>&1
# One boot at a time; the look for the owner's ask (raise_updater) passes
# over a minute in which a boot holds this lock, and a boot waits for a look.
exec 9>/run/jeeves-boot.lock
flock 9
say() { echo "[jeeves-boot] $*"; { echo "[jeeves-boot] $*" > /dev/ttyS0; } 2>/dev/null || true; }

: "${JEEVES_IMAGE:?JEEVES_IMAGE must name the image to run}"
TS_HOSTNAME=${TS_HOSTNAME:-jeeves}
JEEVES_TZ=${JEEVES_TZ:-UTC}
HOUSE=/var/lib/jeeves
BACKUPS=/var/lib/jeeves-backups
HANDOFF=/var/lib/jeeves-handoff
UID_JEEVES=10001

# Nothing in a container may read the cloud's metadata service: on AWS it
# holds the launch script, secrets and all; on GCP the VM's own credentials.
# DNS is let through: on Google Cloud the machine's resolver answers from the
# same address, and without it he could look up no name at all. Raised at
# every boot, its own rules cleared first, so it is the same however often.
raise_wall() {
  cat > /etc/systemd/system/jeeves-metadata-wall.service <<'UNIT'
[Unit]
Description=Keep containers away from the cloud metadata service (DNS excepted)
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'while iptables -D DOCKER-USER -d 169.254.169.254 -p tcp --dport 53 -j ACCEPT 2>/dev/null; do :; done'
ExecStart=/bin/sh -c 'while iptables -D DOCKER-USER -d 169.254.169.254 -p udp --dport 53 -j ACCEPT 2>/dev/null; do :; done'
ExecStart=/bin/sh -c 'while iptables -D DOCKER-USER -d 169.254.169.254 -j DROP 2>/dev/null; do :; done'
ExecStart=/usr/sbin/iptables -I DOCKER-USER -d 169.254.169.254 -j DROP
ExecStart=/usr/sbin/iptables -I DOCKER-USER -d 169.254.169.254 -p udp --dport 53 -j ACCEPT
ExecStart=/usr/sbin/iptables -I DOCKER-USER -d 169.254.169.254 -p tcp --dport 53 -j ACCEPT

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable jeeves-metadata-wall.service >/dev/null 2>&1
  systemctl restart jeeves-metadata-wall.service
}

# His owner invitation, copied to the serial console as he prints it, and a
# command for a terminal on this machine. Renewed at every boot.
raise_console() {
  # His invitation lines from his current run only: never last run's, which are dead.
  cat > /usr/local/lib/jeeves-owner-lines <<'CMD'
#!/bin/sh
# Usage: jeeves-owner-lines [-f]   (-f: follow as he prints them)
exec docker logs $1 --since "$(docker inspect -f '{{.State.StartedAt}}' jeeves)" jeeves 2>&1
CMD
  chmod 755 /usr/local/lib/jeeves-owner-lines
  cat > /etc/systemd/system/jeeves-owner-console.service <<'UNIT'
[Unit]
Description=Copy Jeeves's owner invitation to the serial console
After=docker.service
Requires=docker.service
StartLimitIntervalSec=0

[Service]
ExecCondition=/bin/sh -c 'docker inspect jeeves >/dev/null 2>&1'
ExecStart=/bin/sh -c '/usr/local/lib/jeeves-owner-lines -f | grep -F --line-buffered "[owner]" > /dev/ttyS0'
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
  # The installer's own drawer (deploy/public/qr.py), kept here word for word
  # (test/cloud-templates.test.ts holds them together): AWS's installer cannot
  # reach the machine, so its terminal draws the invitation for itself (#1464).
  cat > /usr/local/lib/jeeves-qr <<'JEEVES_QR'
#!/usr/bin/env python3
# His owner invitation as a QR code the phone can scan (#1464), drawn in the
# cloud's own browser shell with nothing installed: the standard library
# alone, as the README promises. Byte mode, error correction level M, the
# smallest version from 1 to 10 that holds the text.
#
#   python3 -I qr.py TEXT            the code in half blocks, quiet zone round it
#   python3 -I qr.py --matrix TEXT   the bare modules, 1 dark and 0 light (tests)
#
# A text too long for version 10 is refused with exit 2 and nothing printed,
# and the installer gives the link as text alone.
import sys

# Per version at level M: (error-correction codewords per block, [(blocks, data codewords)]).
BLOCKS_M = {
    1: (10, [(1, 16)]),
    2: (16, [(1, 28)]),
    3: (26, [(1, 44)]),
    4: (18, [(2, 32)]),
    5: (24, [(2, 43)]),
    6: (16, [(4, 27)]),
    7: (18, [(4, 31)]),
    8: (22, [(2, 38), (2, 39)]),
    9: (22, [(3, 36), (2, 37)]),
    10: (26, [(4, 43), (1, 44)]),
}
ALIGN = {
    1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30], 6: [6, 34],
    7: [6, 22, 38], 8: [6, 24, 42], 9: [6, 26, 46], 10: [6, 28, 50],
}
EC_M_BITS = 0  # level M's two format bits

# Arithmetic in GF(256) over x^8 + x^4 + x^3 + x^2 + 1.
EXP = [0] * 512
LOG = [0] * 256
_v = 1
for _i in range(255):
    EXP[_i] = _v
    LOG[_v] = _i
    _v <<= 1
    if _v & 0x100:
        _v ^= 0x11D
for _i in range(255, 512):
    EXP[_i] = EXP[_i - 255]


def gmul(a, b):
    return 0 if a == 0 or b == 0 else EXP[LOG[a] + LOG[b]]


def rs_remainder(data, degree):
    # The generator: the product of (x - 2^i) for i below the degree.
    gen = [1]
    for i in range(degree):
        nxt = [0] * (len(gen) + 1)
        for j, c in enumerate(gen):
            nxt[j] ^= c
            nxt[j + 1] ^= gmul(c, EXP[i])
        gen = nxt
    rem = list(data) + [0] * degree
    for i in range(len(data)):
        factor = rem[i]
        if factor:
            for j in range(1, len(gen)):
                rem[i + j] ^= gmul(gen[j], factor)
    return rem[len(data):]


def data_capacity(version):
    _, groups = BLOCKS_M[version]
    return sum(n * k for n, k in groups)


def codewords(text, version):
    raw = text.encode("utf-8")
    count_bits = 8 if version < 10 else 16
    bits = []

    def put(value, length):
        for i in range(length - 1, -1, -1):
            bits.append((value >> i) & 1)

    put(0b0100, 4)
    put(len(raw), count_bits)
    for b in raw:
        put(b, 8)
    capacity = data_capacity(version) * 8
    put(0, min(4, capacity - len(bits)))
    put(0, (-len(bits)) % 8)
    data = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    pad = 0xEC
    while len(data) < data_capacity(version):
        data.append(pad)
        pad ^= 0xEC ^ 0x11

    degree, groups = BLOCKS_M[version]
    blocks, at = [], 0
    for n, k in groups:
        for _ in range(n):
            blocks.append(data[at:at + k])
            at += k
    eccs = [rs_remainder(b, degree) for b in blocks]
    out = []
    for i in range(max(len(b) for b in blocks)):
        out += [b[i] for b in blocks if i < len(b)]
    for i in range(degree):
        out += [e[i] for e in eccs]
    return out


def fits(text, version):
    count_bits = 8 if version < 10 else 16
    return 4 + count_bits + 8 * len(text.encode("utf-8")) <= data_capacity(version) * 8


class Code:
    def __init__(self, version):
        self.version = version
        self.size = 4 * version + 17
        self.dark = [[False] * self.size for _ in range(self.size)]
        self.fixed = [[False] * self.size for _ in range(self.size)]

    def set(self, x, y, dark):
        self.dark[y][x] = dark
        self.fixed[y][x] = True

    def draw_function_patterns(self):
        n = self.size
        for i in range(n):
            self.set(6, i, i % 2 == 0)
            self.set(i, 6, i % 2 == 0)
        for cx, cy in ((3, 3), (n - 4, 3), (3, n - 4)):
            for dy in range(-4, 5):
                for dx in range(-4, 5):
                    x, y = cx + dx, cy + dy
                    if 0 <= x < n and 0 <= y < n:
                        self.set(x, y, max(abs(dx), abs(dy)) not in (2, 4))
        pos = ALIGN[self.version]
        last = len(pos) - 1
        for i, ax in enumerate(pos):
            for j, ay in enumerate(pos):
                if (i, j) in ((0, 0), (0, last), (last, 0)):
                    continue
                for dy in range(-2, 3):
                    for dx in range(-2, 3):
                        self.set(ax + dx, ay + dy, max(abs(dx), abs(dy)) != 1)
        self.draw_format(0)
        self.draw_version()

    def draw_format(self, mask):
        data = (EC_M_BITS << 3) | mask
        rem = data
        for _ in range(10):
            rem = (rem << 1) ^ ((rem >> 9) * 0x537)
        bits = ((data << 10) | rem) ^ 0x5412
        bit = lambda i: (bits >> i) & 1 == 1
        n = self.size
        for i in range(6):
            self.set(8, i, bit(i))
        self.set(8, 7, bit(6))
        self.set(8, 8, bit(7))
        self.set(7, 8, bit(8))
        for i in range(9, 15):
            self.set(14 - i, 8, bit(i))
        for i in range(8):
            self.set(n - 1 - i, 8, bit(i))
        for i in range(8, 15):
            self.set(8, n - 15 + i, bit(i))
        self.set(8, n - 8, True)

    def draw_version(self):
        if self.version < 7:
            return
        rem = self.version
        for _ in range(12):
            rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
        bits = (self.version << 12) | rem
        for i in range(18):
            dark = (bits >> i) & 1 == 1
            a, b = self.size - 11 + i % 3, i // 3
            self.set(a, b, dark)
            self.set(b, a, dark)

    def draw_codewords(self, words):
        n, i, total = self.size, 0, len(words) * 8
        right = n - 1
        while right >= 1:
            if right == 6:
                right = 5
            upward = ((right + 1) & 2) == 0
            for vert in range(n):
                y = n - 1 - vert if upward else vert
                for j in range(2):
                    x = right - j
                    if not self.fixed[y][x] and i < total:
                        self.dark[y][x] = (words[i >> 3] >> (7 - (i & 7))) & 1 == 1
                        i += 1
            right -= 2

    def apply_mask(self, mask):
        rule = MASKS[mask]
        for y in range(self.size):
            for x in range(self.size):
                if not self.fixed[y][x] and rule(x, y):
                    self.dark[y][x] = not self.dark[y][x]

    def penalty(self):
        n, score = self.size, 0
        lines = [row[:] for row in self.dark] + [[self.dark[y][x] for y in range(n)] for x in range(n)]
        finder_a = [True, False, True, True, True, False, True, False, False, False, False]
        finder_b = finder_a[::-1]
        for line in lines:
            run, prev = 0, None
            for cell in line:
                if cell == prev:
                    run += 1
                else:
                    if run >= 5:
                        score += run - 2
                    run, prev = 1, cell
            if run >= 5:
                score += run - 2
            for i in range(n - 10):
                window = line[i:i + 11]
                if window == finder_a or window == finder_b:
                    score += 40
        for y in range(n - 1):
            for x in range(n - 1):
                c = self.dark[y][x]
                if c == self.dark[y][x + 1] == self.dark[y + 1][x] == self.dark[y + 1][x + 1]:
                    score += 3
        darks = sum(sum(row) for row in self.dark)
        total = n * n
        score += (abs(darks * 20 - total * 10) // total) * 10
        return score


MASKS = [
    lambda x, y: (x + y) % 2 == 0,
    lambda x, y: y % 2 == 0,
    lambda x, y: x % 3 == 0,
    lambda x, y: (x + y) % 3 == 0,
    lambda x, y: (x // 3 + y // 2) % 2 == 0,
    lambda x, y: x * y % 2 + x * y % 3 == 0,
    lambda x, y: (x * y % 2 + x * y % 3) % 2 == 0,
    lambda x, y: ((x + y) % 2 + x * y % 3) % 2 == 0,
]


def encode(text):
    version = next((v for v in range(1, 11) if fits(text, v)), None)
    if version is None:
        return None
    words = codewords(text, version)
    best, best_score = None, None
    for mask in range(8):
        code = Code(version)
        code.draw_function_patterns()
        code.draw_codewords(words)
        code.apply_mask(mask)
        code.draw_format(mask)
        score = code.penalty()
        if best_score is None or score < best_score:
            best, best_score = code, score
    return best.dark


def drawn(matrix, quiet=4):
    # Light modules are drawn as blocks and dark ones left as the shell's
    # dark ground, two rows to a line: Cloud Shell is dark, and a phone reads
    # the code as dark on light.
    n = len(matrix) + 2 * quiet
    light = lambda x, y: not (quiet <= x < n - quiet and quiet <= y < n - quiet
                              and matrix[y - quiet][x - quiet])
    out = []
    for y in range(0, n, 2):
        line = ""
        for x in range(n):
            top = light(x, y)
            bottom = light(x, y + 1) if y + 1 < n else True
            line += "█" if top and bottom else "▀" if top else "▄" if bottom else " "
        out.append(line)
    return out


def main(argv):
    as_matrix = len(argv) > 1 and argv[0] == "--matrix"
    text = argv[1] if as_matrix else (argv[0] if argv else "")
    matrix = encode(text) if text else None
    if matrix is None:
        return 2
    lines = ["".join("1" if c else "0" for c in row) for row in matrix] if as_matrix else drawn(matrix)
    sys.stdout.buffer.write(("\n".join(lines) + "\n").encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
JEEVES_QR
  cat > /usr/local/bin/jeeves-owner-link <<'CMD'
#!/bin/sh
# The newest owner invitation Jeeves has printed, if no owner has joined yet,
# drawn above it as a code the phone scans (#1464). The drawing is a nicety:
# without it, or in a window too narrow for it, the lines alone serve.
lines=$(/usr/local/lib/jeeves-owner-lines | grep '\[owner\]' | tail -3)
# Only a link that is still his newest word: once his owner has joined, or he
# has said he waits to be reachable, an older link above it is dead.
newest=$(printf '%s\n' "$lines" | grep -v 'It works once' | tail -1)
link=$(printf '%s\n' "$newest" | grep -o 'jeeves://pair?[^[:space:]]*')
if [ -n "$link" ] && drawing=$(python3 -I /usr/local/lib/jeeves-qr "$link" 2>/dev/null) && [ -n "$drawing" ]; then
  width=$(printf '%s\n' "$drawing" | python3 -I -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8").split("\n")[0]))')
  cols=${COLUMNS:-$(tput cols 2>/dev/null || echo 80)}
  case "$cols" in ''|*[!0-9]*) cols=80 ;; esac
  if [ "$width" -gt "$cols" ]; then
    echo "Widen this window to see his invitation as a code the phone can scan; or open the link below on the phone."
  else
    printf '\n%s\n\n' "$drawing"
    echo "On your phone: open Jeeves, Scan the invitation. Tailscale must be on. Or open the link below."
  fi
fi
printf '%s\n' "$lines"
CMD
  chmod 755 /usr/local/bin/jeeves-owner-link
  systemctl daemon-reload
  systemctl enable jeeves-owner-console.service >/dev/null 2>&1
  systemctl restart jeeves-owner-console.service || say "His invitation is not being copied to the console; sudo jeeves-owner-link shows it."
}

# The first copier kept bare archive names, before the ledger knew its bucket.
# Those went to the bucket named until this boot, so before that name is
# rewritten they are set down beside it: the same bucket is not sent them
# again (its role may not overwrite them), and a bucket newly named has had
# none of them, so it is sent them all.
adopt_old_ledger() {
  ledger=/var/lib/jeeves-bucket/sent
  [ -s "$ledger" ] && [ -s /etc/jeeves-bucket ] || return 0
  OLD_BUCKET=$(head -n 1 /etc/jeeves-bucket) awk '
    index($0, "\t") || $0 == "" { print; next }
    { print ENVIRON["OLD_BUCKET"] "\t" $0 }' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
}

# H49: on either cloud, a copy of each archive to the buyer's own bucket, so
# the archives outlive this machine. The copy is made here, on the host, as
# the machine itself (its identity from the metadata service); the wall above
# stands, and he never holds a cloud identity. Only
# whole archives go (a partial's name begins with a dot, and `latest` is a
# copy of one already sent), each once, kept by its own dated name, and only
# the newest, at most every six hours; nothing is pruned from here. A path
# unit wakes it as an archive lands, a timer every hour sends one now due.
# Renewed at every boot; with no bucket named, put away.
raise_bucket_copy() {
  adopt_old_ledger
  if [ -z "${JEEVES_BACKUP_BUCKET:-}" ]; then
    systemctl disable --now jeeves-bucket-copy.path jeeves-bucket-copy.timer >/dev/null 2>&1 || true
    rm -f /etc/jeeves-bucket
    return 0
  fi
  mkdir -p /var/lib/jeeves-bucket
  chmod 700 /var/lib/jeeves-bucket
  ( umask 077 && printf '%s\n' "$JEEVES_BACKUP_BUCKET" > /etc/jeeves-bucket )
  cat > /usr/local/lib/jeeves-bucket-copy <<'COPY'
#!/usr/bin/python3
import datetime, hashlib, hmac, json, os, re, sys, tempfile, urllib.error, urllib.parse, urllib.request
BACKUPS = "/var/lib/jeeves-backups"
SENT = "/var/lib/jeeves-bucket/sent"
# Each archive this machine has begun to send to Google, beside its bucket: a
# standing object of that name is ours only if we tried to put it there.
TRIED = SENT + ".tried"
HANDOFF = "/var/lib/jeeves-handoff"
WORD = os.path.join(HANDOFF, "bucket-copy.json")

address = open("/etc/jeeves-bucket").read().strip()

# A failed copy deserves a word he may read, even when the journal is out of reach.
# The word names its bucket: a copy made to another is no news of this one.
def leave_word(copied=None, failed=None):
    try:
        with open(WORD) as f:
            previous = json.load(f)
        last = previous.get("copied") if previous.get("v") == 1 and previous.get("bucket") == address else None
        if not isinstance(last, dict) or not isinstance(last.get("name"), str) or not isinstance(last.get("at"), str):
            last = None
    except Exception:
        last = None
    try:
        owner = os.stat(HANDOFF)
        word = {"v": 1, "at": datetime.datetime.now(datetime.timezone.utc).isoformat(), "bucket": address,
                "copied": copied or last, "failed": failed}
        fd, temporary = tempfile.mkstemp(prefix=".bucket-copy-", dir=HANDOFF)
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(word, f)
            os.chmod(temporary, 0o644)
            os.chown(temporary, owner.st_uid, owner.st_gid)
            os.replace(temporary, WORD)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    except Exception as e:
        # Only the kind of failure: the copy stands, and no path or token is told.
        print(f"could not leave word for the checklist: {type(e).__name__}", file=sys.stderr)

def failure(name, why):
    return {"name": name, "at": datetime.datetime.now(datetime.timezone.utc).isoformat(), "why": why}

def place(given):
    """The bucket an address names, as (kind, bucket, folder), or None."""
    m = re.fullmatch(r"gs://([a-z0-9][a-z0-9._-]{1,61}[a-z0-9])(/.*)?", given)
    kind = "gs"
    if not m:
        # Lightsail's rule: 3 to 54 characters, no dots, no hyphens side by side.
        m = re.fullmatch(r"s3://(?![^/]*--)([a-z0-9][a-z0-9-]{1,52}[a-z0-9])(/.*)?", given)
        kind = "s3"
    if not m:
        return None
    return kind, m.group(1), "/".join(p for p in (m.group(2) or "").split("/") if p)

placed = place(address)
if not placed:
    leave_word(failed=failure(None, "bad-address"))
    sys.exit(f"{address} is not a bucket I can use; the archives stay on this machine.")
kind, bucket, prefix = placed
# The ledger keeps each archive beside the bucket and folder it went to, however
# the address was written: a bucket newly named has had none of them, and is
# sent them all. (Bare names from the first copier are set beside their bucket
# at boot, by adopt_old_ledger; any left count for nothing.)
sent = set()
if os.path.exists(SENT):
    for line in open(SENT).read().splitlines():
        given, tab, name = line.partition("\t")
        if tab and place(given.strip()) == placed:
            sent.add(name)
tried = set()
if os.path.exists(TRIED):
    for line in open(TRIED).read().splitlines():
        given, tab, name = line.partition("\t")
        if tab and place(given.strip()) == placed:
            tried.add(name)
todo = sorted(f for f in os.listdir(BACKUPS)
              if f.startswith("jeeves-household-") and f.endswith(".tar.gz.enc") and f not in sent)
# Each copy into the bucket costs its seven days of soft delete, so the bill is
# kept from growing: of the archives the daemon takes each hour, only the newest
# goes, and only once six hours have passed since the newest already sent there
# was taken. Those passed over stay on this machine; one older than the last
# sent never follows it in. A name whose hour cannot be read is sent as before,
# never taken for one too soon.
SPACING = datetime.timedelta(hours=6)
def taken(name):
    m = re.fullmatch(r"jeeves-household-(\d{8}-\d{6})\.tar\.gz\.enc", name)
    try:
        return datetime.datetime.strptime(m.group(1), "%Y%m%d-%H%M%S").replace(tzinfo=datetime.timezone.utc) if m else None
    except ValueError:
        return None
anchor = max((t for t in map(taken, sent) if t), default=None)
dated = [f for f in todo if taken(f)]
if dated:
    newest = max(dated, key=taken)
    due = anchor is None or (taken(newest) > anchor and
                             datetime.datetime.now(datetime.timezone.utc) - anchor >= SPACING)
    todo = sorted([f for f in todo if not taken(f)] + ([newest] if due else []))
if not todo:
    sys.exit(0)
try:
    if kind == "gs":
        md = "http://metadata.google.internal/computeMetadata/v1/"
        req = urllib.request.Request(md + "instance/service-accounts/default/token", headers={"Metadata-Flavor": "Google"})
        token = json.loads(urllib.request.urlopen(req, timeout=10).read())["access_token"]
    else:
        md = "http://169.254.169.254/latest/"
        req = urllib.request.Request(md + "api/token", data=b"", method="PUT", headers={
            "X-aws-ec2-metadata-token-ttl-seconds": "300"})
        imds_token = urllib.request.urlopen(req, timeout=10).read().decode()
        def metadata(path):
            req = urllib.request.Request(md + "meta-data/" + path, headers={
                "X-aws-ec2-metadata-token": imds_token})
            return urllib.request.urlopen(req, timeout=10).read().decode()
        role = metadata("iam/security-credentials/").splitlines()[0]
        credentials = json.loads(metadata("iam/security-credentials/" + urllib.parse.quote(role, safe="")))
        access_key = credentials["AccessKeyId"]
        secret_key = credentials["SecretAccessKey"]
        session_token = credentials["Token"]
        region = metadata("placement/region").strip()
        if not all((imds_token, role, access_key, secret_key, session_token, region)):
            raise ValueError("incomplete machine identity")
except Exception as e:
    leave_word(failed=failure(todo[0], "no-token"))
    sys.exit(f"this machine has no token of its own to reach the bucket with ({type(e).__name__})")
# S3 by streaming, never the whole archive in memory: one PUT up to
# Lightsail's 5 GB, and beyond it a multipart upload in parts of a bounded
# size, given up (and the parts let go) if any part fails. The body is not
# hashed into the signature (UNSIGNED-PAYLOAD; TLS keeps it whole on the way).
SINGLE_PUT_LIMIT = 5 * 1024 ** 3
PART_SIZE = 512 * 1024 ** 2

class Slice:
    """A bounded window of an open file, read as urllib reads a body."""
    def __init__(self, f, start, length):
        self.f, self.left = f, length
        f.seek(start)
    def read(self, n=-1):
        if self.left <= 0:
            return b""
        n = self.left if n is None or n < 0 else min(n, self.left)
        chunk = self.f.read(n)
        self.left -= len(chunk)
        return chunk

def s3_request(method, host, key_path, query=None, data=None, length=0, extra=None):
    query = query or {}
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    day = now[:8]
    scope = f"{day}/{region}/s3/aws4_request"
    payload = "UNSIGNED-PAYLOAD"
    canonical_query = "&".join(f"{urllib.parse.quote(k, safe='-_.~')}={urllib.parse.quote(v, safe='-_.~')}"
                               for k, v in sorted(query.items()))
    signed_headers = "host;x-amz-content-sha256;x-amz-date;x-amz-security-token"
    canonical_headers = (f"host:{host}\n" f"x-amz-content-sha256:{payload}\n"
                         f"x-amz-date:{now}\n" f"x-amz-security-token:{session_token}\n")
    canonical = f"{method}\n{key_path}\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload}"
    to_sign = (f"AWS4-HMAC-SHA256\n{now}\n{scope}\n"
               f"{hashlib.sha256(canonical.encode()).hexdigest()}")
    def sign(key, value):
        return hmac.new(key, value.encode(), hashlib.sha256).digest()
    key = sign(("AWS4" + secret_key).encode(), day)
    key = sign(key, region)
    key = sign(key, "s3")
    key = sign(key, "aws4_request")
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    headers = {"Authorization": (f"AWS4-HMAC-SHA256 Credential={access_key}/{scope}, "
                                 f"SignedHeaders={signed_headers}, Signature={signature}"),
               "X-Amz-Content-Sha256": payload, "X-Amz-Date": now,
               "X-Amz-Security-Token": session_token, "Content-Length": str(length)}
    headers.update(extra or {})
    url = f"https://{host}{key_path}" + (f"?{canonical_query}" if canonical_query else "")
    req = urllib.request.Request(url, data=data if data is not None else b"", method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=600) as reply:
        return reply.read(), reply.headers

def s3_put(host, key_path, path):
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        if size <= SINGLE_PUT_LIMIT:
            s3_request("PUT", host, key_path, data=f, length=size,
                       extra={"Content-Type": "application/octet-stream"})
            return
        body, _ = s3_request("POST", host, key_path, {"uploads": ""},
                             extra={"Content-Type": "application/octet-stream"})
        found = re.search(rb"<UploadId>([^<]+)</UploadId>", body)
        if not found:
            raise ValueError("no upload id")
        upload = found.group(1).decode()
        try:
            parts = []
            for number, start in enumerate(range(0, size, PART_SIZE), 1):
                length = min(PART_SIZE, size - start)
                _, headers = s3_request("PUT", host, key_path, {"partNumber": str(number), "uploadId": upload},
                                        data=Slice(f, start, length), length=length)
                etag = headers.get("ETag")
                if not etag:
                    raise ValueError("a part came back without its tag")
                parts.append(f"<Part><PartNumber>{number}</PartNumber><ETag>{etag}</ETag></Part>")
            done = ("<CompleteMultipartUpload>" + "".join(parts) + "</CompleteMultipartUpload>").encode()
            body, _ = s3_request("POST", host, key_path, {"uploadId": upload}, data=done, length=len(done),
                                 extra={"Content-Type": "application/xml"})
            # S3 may answer 200 and still say, in the body, that it failed.
            if b"<Error>" in body:
                raise urllib.error.HTTPError(f"https://{host}{key_path}", 500, "completion failed", {}, None)
        except BaseException:
            try:
                s3_request("DELETE", host, key_path, {"uploadId": upload})
            except Exception:
                pass
            raise

failed = 0
first_failure = None
last_copied = None
for name in todo:
    obj = f"{prefix}/{name}" if prefix else name
    if kind == "gs":
        url = (f"https://storage.googleapis.com/upload/storage/v1/b/{urllib.parse.quote(bucket, safe='')}/o"
               f"?uploadType=media&ifGenerationMatch=0&name={urllib.parse.quote(obj, safe='')}")
    else:
        host = f"{bucket}.s3.{region}.amazonaws.com"
        key_path = "/" + urllib.parse.quote(obj, safe="/")
        url = f"https://{host}{key_path}"
    marked = False
    try:
        path = os.path.join(BACKUPS, name)
        if kind == "gs":
            if name not in tried:
                marked = True
                with open(TRIED, "a") as f:
                    f.write(f"{kind}://{bucket}/{prefix}\t{name}\n")
            with open(path, "rb") as f:
                req = urllib.request.Request(url, data=f, method="POST", headers={
                    "Authorization": f"Bearer {token}", "Content-Type": "application/octet-stream",
                    "Content-Length": str(os.fstat(f.fileno()).st_size)})
                urllib.request.urlopen(req, timeout=600).read()
        else:
            s3_put(host, key_path, path)
    except urllib.error.HTTPError as e:
        # Any answer but "already there" is Google's word that this attempt made no
        # object: its mark is struck, lest a later hour read an object someone else
        # puts under that name as an earlier upload of ours. A mark from an earlier
        # attempt whose reply never came stays: that one may yet have landed.
        if kind == "gs" and marked and not (e.code == 412 and name in tried):
            here = f"{kind}://{bucket}/{prefix}\t{name}"
            with open(TRIED) as f:
                kept = [line for line in f.read().splitlines() if line != here]
            with open(TRIED + ".new", "w") as f:
                f.write("".join(line + "\n" for line in kept))
            os.replace(TRIED + ".new", TRIED)
        # Google is asked to take an archive only where no object of that name stands
        # (ifGenerationMatch=0), for this machine may only add: it could not overwrite
        # one. A 412 says the object is there already, an earlier upload having landed
        # though its reply was lost; so it is copied, and goes on the ledger, rather than
        # sent again every hour into a 403 that blames a grant the machine holds. But only
        # when this machine had tried to send it before: one it never sent was put there
        # by another hand, and is no proof that his archive left the house.
        if kind == "gs" and e.code == 412 and name in tried:
            print(f"{name} is already there in {kind}://{bucket}/{obj}")
        elif kind == "gs" and e.code == 412:
            print(f"{name} not copied: {kind}://{bucket}/{obj} is taken by an object this machine never sent")
            if first_failure is None:
                first_failure = failure(name, "taken")
            failed += 1
            continue
        else:
            denied = ("; this machine is not attached to the bucket under its Resource access" if kind == "s3"
                      else "; the machine's service account may not write to it")
            why = {403: denied, 404: "; the bucket may not exist"}.get(e.code, "")
            print(f"{name} not copied: {kind}://{bucket} would not take it (HTTP {e.code}){why}")
            if first_failure is None:
                first_failure = failure(name, {403: "forbidden", 404: "missing"}.get(e.code, "refused"))
            failed += 1
            continue
    except Exception as e:
        print(f"{name} not copied: {kind}://{bucket} could not be reached ({type(e).__name__})")
        if first_failure is None:
            first_failure = failure(name, "unreachable")
        failed += 1
        continue
    with open(SENT, "a") as f:
        f.write(f"{kind}://{bucket}/{prefix}\t{name}\n")
    print(f"{name} copied to {kind}://{bucket}/{obj}")
    last_copied = {"name": name, "at": datetime.datetime.now(datetime.timezone.utc).isoformat()}
leave_word(copied=last_copied, failed=first_failure)
sys.exit(1 if failed else 0)
COPY
  chmod 700 /usr/local/lib/jeeves-bucket-copy
  cat > /etc/systemd/system/jeeves-bucket-copy.service <<'UNIT'
[Unit]
Description=Copy Jeeves's archives to the household's bucket, as this machine

[Service]
Type=oneshot
ExecStart=/usr/local/lib/jeeves-bucket-copy
UNIT
  cat > /etc/systemd/system/jeeves-bucket-copy.path <<UNIT
[Unit]
Description=Wake the bucket copy when an archive lands

[Path]
PathChanged=$BACKUPS

[Install]
WantedBy=multi-user.target
UNIT
  cat > /etc/systemd/system/jeeves-bucket-copy.timer <<'UNIT'
[Unit]
Description=Send the bucket his newest archive once it is due, every hour

[Timer]
OnBootSec=5min
OnUnitActiveSec=1h

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now jeeves-bucket-copy.path jeeves-bucket-copy.timer >/dev/null 2>&1 || say "The archives are not being copied to $JEEVES_BACKUP_BUCKET; they stay on this machine."
}

# H48: AWS Lightsail runs this script once, through cloud-init, where Google
# Cloud runs it at every boot. So that a restart there takes up a newer image
# too, and something watches for the owner's ask, the script is named among
# cloud-init's per-boot scripts: a link to the copy cloud-init already keeps,
# root's alone, never a second copy of what it was given. The first boot's run
# is cloud-init's own, and the link is laid after the per-boot scripts have
# run, so it never runs twice; a later boot runs it from the link and renews
# it. A script cloud-init did not run (a hand at a terminal) names nothing.
CLOUD_DIR=${JEEVES_CLOUD_DIR:-/var/lib/cloud}
raise_every_boot() { # this script
  command -v google_metadata_script_runner >/dev/null 2>&1 && return 0
  local self
  self=$(readlink -f "$1" 2>/dev/null) || return 0
  case "$self" in
    "$CLOUD_DIR"/instances/*/scripts/*) ;;
    *) return 0 ;;
  esac
  { mkdir -p "$CLOUD_DIR/scripts/per-boot" && ln -sfn "$self" "$CLOUD_DIR/scripts/per-boot/jeeves-boot"; } 2>/dev/null \
    || say "This machine will not run me again at its next boot, so a newer Jeeves waits for a fresh machine."
  return 0
}

# Whether a restart runs this script again: on Google Cloud always; elsewhere
# only once it is named among cloud-init's per-boot scripts.
boots_again() {
  command -v google_metadata_script_runner >/dev/null 2>&1 && return 0
  [ -x "$CLOUD_DIR/scripts/per-boot/jeeves-boot" ]
}

# H48: the owner's press on his phone, taken up within minutes rather than at
# the machine's next boot. He keeps the ask in his household
# (data/host-update.json) and takes it away himself once he runs the version
# it asked for. Each minute the host looks at whether it is there, which file
# it is and when it was written, and nothing more: root never reads what the
# container wrote. A standing ask has the host fetch the image this machine
# was given (never one the ask names), ten minutes apart at most; if it is
# newer than the one he runs, the machine restarts, and the boot takes it up
# by the guarded swap below, archive, trial and way back all. Nothing newer
# yet, or only an image a boot has tried and put back or held, and he stays
# as he is, said once on the console and looked at again each hour; the next
# boot tries a put-back image again on its own. A look never runs beside a
# boot, a restart for an update is made once an hour at most, and an ask is
# never dropped by the host. Where a restart does not run this script again
# (a cloud-init that would not take the per-boot link), the updater is put away.
#
# H54: the same updater, each minute, asks him at his own door what he has
# decided, and on "update to X" takes the release up itself, with a pass he
# hands it, by the same guarded swap (archive, way back, trial), run as this
# boot runs him (raise_run_seam). It is deploy/host/jeeves-update, laid in
# here whole by scripts/cloud-templates.mjs; edit it there.
raise_updater() {
  if ! boots_again; then
    systemctl disable --now jeeves-update.timer >/dev/null 2>&1 || true
    rm -f /var/lib/jeeves-handoff/updater
    rm -f /etc/systemd/system/jeeves-update.timer /etc/systemd/system/jeeves-update.service /etc/jeeves-image /usr/local/lib/jeeves-update /etc/jeeves-update.env /usr/local/lib/jeeves-run
    return 0
  fi
  mkdir -p /var/lib/jeeves-update
  chmod 700 /var/lib/jeeves-update
  ( umask 077 && printf '%s\n' "$JEEVES_IMAGE" > /etc/jeeves-image )
  ( umask 077 && printf 'UPDATE_KIND=cloud\nRUN_SEAM=/usr/local/lib/jeeves-run\nHANDOFF=%s\n' "$HANDOFF" > /etc/jeeves-update.env )
  cat > /usr/local/lib/jeeves-update <<'UPDATE'
#!/bin/bash
# The host's one updater (H48, H54; #2302 slice 5). The daemon cannot replace
# his own container, so this runs on the host, outside it, each minute from a
# systemd timer, as root. Every look ends well: a look that cannot finish
# leaves things as they were for the next.
#
# Two roads in, one swap word, one beat:
#
#  - The licensed road (H54). He is asked, at his own door and with the
#    machine's own key (read inside his container, never by the host), what
#    he has decided. Only "update to X" moves anything; "could not tell" is
#    never read as yes or no. A fresh pass is asked for, the registry logged
#    in to with it in a private folder in memory, the release pulled, pinned
#    by its digest, his household archived, the image he runs kept as the way
#    back, and he is swapped to the new one, his household untouched. The new
#    one must answer, three times running, as version X, within three
#    minutes; else the way back is put back and held to the same check. He is
#    told how it went (POST /update/outcome). The container chooses which
#    release, never which image: the image is the home this machine was given
#    (UPDATE_HOME), and a pass that names another is refused.
#  - The owner's ask from his phone (H48), on a cloud machine that has not
#    yet taken a release up by the licensed road: the machine's own tag is
#    fetched and, if newer, the machine restarts so its boot takes it up.
#
# The household is never deleted or rewritten from here: no volume is
# removed, no compose project is taken down, no container is removed with its
# volumes; tests hold it so (test/host-updater.test.ts).
set -u

ASK=${JEEVES_UPDATE_ASK:-/var/lib/jeeves/household/data/host-update.json}
STATE=${JEEVES_UPDATE_STATE:-/var/lib/jeeves-update}
IMAGE_FILE=${JEEVES_UPDATE_IMAGE:-/etc/jeeves-image}
LOCK=${JEEVES_UPDATE_LOCK:-/run/jeeves-boot.lock}
CONF=${JEEVES_UPDATE_CONF:-/etc/jeeves-update.env}
RUNDIR=${JEEVES_UPDATE_RUNDIR:-/run}
# How the machine is laid out, from its installer: "cloud" (the boot script's
# docker run, through RUN_SEAM) or "compose" (COMPOSE_FILES, colon-separated),
# and the folder his container reads the beat and the swap word from.
UPDATE_KIND=cloud
UPDATE_HOME=europe-west1-docker.pkg.dev/jeeves-502022/jeeves/jeeves-daemon
RUN_SEAM=/usr/local/lib/jeeves-run
COMPOSE_FILES=""
HANDOFF=""
if [ -r "$CONF" ]; then
  while IFS='=' read -r key value; do
    case "$key" in
      UPDATE_KIND|UPDATE_HOME|RUN_SEAM|COMPOSE_FILES|HANDOFF) printf -v "$key" '%s' "$value" ;;
    esac
  done < "$CONF"
fi
BEAT=${JEEVES_UPDATE_BEAT:-${HANDOFF:-/var/lib/jeeves-handoff}/updater}
[ -n "$HANDOFF" ] || HANDOFF=$(dirname "$BEAT")
# A compose house takes releases by the licensed road alone and never reads the
# owner's ask (H48), while his phones offer Update the host wherever the handoff
# carries a fresh beat: there the beat is kept in the updater's own folder, and
# the handoff carries only how the last swap went.
if [ "$UPDATE_KIND" = compose ] && [ -z "${JEEVES_UPDATE_BEAT:-}" ]; then BEAT=$STATE/updater; fi
WAY_BACK=jeeves-daemon:way-back
TRIAL_TRIES=${JEEVES_UPDATE_TRIAL_TRIES:-36}
NAP=${JEEVES_UPDATE_NAP:-5}
DEADLINE=${JEEVES_UPDATE_DEADLINE:-180}

say() { echo "[jeeves-update] $*"; { echo "[jeeves-update] $*" > /dev/ttyS0; } 2>/dev/null || true; }

# ---------------------------------------------------------------------------
# Decisions: facts in, one word out. Nothing here touches the machine.
# ---------------------------------------------------------------------------

# A plain release, X.Y.Z (a leading v allowed); anything else is none.
release_ok() { [[ "$1" =~ ^v?(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$ ]]; }

# -1, 0 or 1 as $1 is older, the same or newer than $2; "unknown" when either is no release.
release_cmp() { # a b
  local a b i
  release_ok "$1" || { echo unknown; return; }
  a=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  release_ok "$2" || { echo unknown; return; }
  b=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}")
  for i in 0 1 2; do
    if [ "${a[$i]}" -gt "${b[$i]}" ]; then echo 1; return; fi
    if [ "${a[$i]}" -lt "${b[$i]}" ]; then echo -1; return; fi
  done
  echo 0
}

# What the daemon's answer at GET /update asks of this machine: "update X",
# "stay" (he has decided nothing is to be taken), or "unknown" (no answer, or
# one not understood). Never a step back, whatever he says.
plan_of_answer() { # http-status decision version running
  [ "$1" = 200 ] || { echo unknown; return; }
  case "$2" in
    update) ;;
    nothing|ask|held|unknown) echo stay; return ;;
    *) echo unknown; return ;;
  esac
  case "$(release_cmp "$3" "$4")" in
    1) echo "update $3" ;;
    0|-1) echo stay ;;
    *) echo unknown ;;
  esac
}

# Whether the pass he handed over is one to use: for the version asked, for
# this machine's own image home, with a token. Its word otherwise.
pass_verdict() { # http-status version wanted image home token-present(1|0)
  [ "$1" = 200 ] || { echo refused; return; }
  [ "$(release_cmp "$2" "$3")" = 0 ] || { echo other-version; return; }
  [ "$4" = "$5" ] || { echo other-image; return; }
  [ "$6" = 1 ] || { echo no-token; return; }
  echo ok
}

# Which road a look takes. "licensed": ask for a pass (or, once a swap has
# begun on it, nothing more). "ask": the owner's press (H48), fetching the
# machine's own tag and restarting, exactly as before the licensed road; it
# is taken whenever the licensed attempt cannot begin (no service, a pass
# refused or unavailable, a back-off, could not tell), but never for an ask a
# licensed swap has already begun on, and never once a licensed release has
# been taken up here. "nothing" otherwise.
road_of() { # decision(update|…) pass(not-asked|began|…) ask(none|waiting|tried-licensed) licensed-before(1|0)
  if [ "$1" = update ] && { [ "$2" = not-asked ] || [ "$2" = began ]; }; then echo licensed; return; fi
  if [ "$3" = waiting ] && [ "$4" = 0 ]; then echo ask; else echo nothing; fi
}

# What to pull: by the digest the pass names, when it names one; else by the
# release's tag, to be pinned to its digest as soon as it is here.
pull_ref() { # home version [digest]
  if [ -n "${3:-}" ]; then echo "$1@$3"; else echo "$1:$2"; fi
}

# The digest reference of what was pulled, from the image's own RepoDigests:
# only one of this home, and the very one named when a digest was named.
# Nothing printed (and a failure) when what is here is not what was asked for.
pinned_of() { # home repo-digests(lines) [named-digest]
  local line found=""
  while IFS= read -r line; do
    case "$line" in
      "$1@sha256:"*)
        [[ "${line#"$1@"}" =~ ^sha256:[0-9a-f]{64}$ ]] || continue
        if [ -n "${3:-}" ] && [ "${line#"$1@"}" != "$3" ]; then continue; fi
        found=$line
        break
        ;;
    esac
  done <<<"$2"
  [ -n "$found" ] || return 1
  echo "$found"
}

# One knock at the new Jeeves: "good" (a proper answer as the version wanted),
# "other" (he answers, as another version), "none" (no proper answer).
knock_verdict() { # http-status version wanted
  [ "$1" = 200 ] || { echo none; return; }
  [ "$(release_cmp "$2" "$3")" = 0 ] && { echo good; return; }
  echo other
}

# How a trial ended, from its knocks in order: "well" once three good answers
# run together; otherwise why not: "wrong-version" if he answered only ever
# as another version, else "did-not-answer".
trial_verdict() { # knock words...
  local steady=0 other=0 good=0 word
  for word in "$@"; do
    case "$word" in
      good) good=1; steady=$((steady + 1)); [ "$steady" -lt 3 ] || { echo well; return; } ;;
      other) steady=0; other=1 ;;
      *) steady=0 ;;
    esac
  done
  if [ "$other" = 1 ] && [ "$good" = 0 ]; then echo wrong-version; else echo did-not-answer; fi
}

# A swap found half done at the start of a look (the machine restarted, or a
# look was cut off): try the new one if he runs it; if he runs anything else
# (the way back, by the boot or by hand), see that it is well and call the
# attempt failed and put back; with nothing running, put the way back.
# Cut short is failed: a release that brings the machine down is never tried
# again and again by itself.
resume_plan() { # running-image-id target-image-id
  if [ -z "$1" ]; then echo put-back
  elif [ "$1" = "$2" ]; then echo trial-new
  else echo trial-old
  fi
}

# What the daemon is told of an attempt: only an end he can act on.
report_of() { # taken|put-back|stranded|held
  case "$1" in
    taken) echo succeeded ;;
    put-back) echo failed-and-rolled-back ;;
    *) echo none ;;
  esac
}

# Which images go once a new one is well: the way back before this one, and
# only if it is neither the new way back nor what he now runs.
prune_of() { # older-way-back new-way-back running
  [ -n "$1" ] || return 0
  [ "$1" != "$2" ] || return 0
  [ "$1" != "$3" ] || return 0
  echo "$1"
}

# Whether a licensed attempt may be made now: ten minutes after one that could
# not begin, an hour after one whose image was not what was named.
may_try() { # now last-at last-why
  local wait=600
  [ "$3" = mismatch ] && wait=3600
  case "$2" in ''|*[!0-9]*) return 0 ;; esac
  [ $(( $1 - $2 )) -ge "$wait" ]
}

# A pull's own words, told plainly; a full disk is said as such.
pull_words() { # stderr
  if grep -qi 'no space left' <<<"$1"; then echo "the machine's disk is full"
  elif grep -qiE 'unauthorized|denied|authentication required|\b40[13]\b|token.*(expired|invalid)' <<<"$1"; then echo "the registry stopped accepting the pass (it lasts half an hour, and a slow pull can outlast it)"
  else echo "the registry did not hand it over"
  fi
}

# The archive before a swap: on only if one was taken or there is nothing to
# take (backups not armed); "could not tell" is never "nothing to take".
archive_verdict() { # taken|unarmed|failed
  case "$1" in
    taken|unarmed) echo swap ;;
    *) echo hold ;;
  esac
}

# How long one knock in a trial may wait: no longer than the trial has left,
# and never longer than a knock is ever given, nor less than a second.
knock_wait() { # remaining-seconds normal-seconds
  local w=${1:-0}
  case "$w" in ''|*[!0-9-]*|-) w=0 ;; esac
  [ "$w" -le "$2" ] || w=$2
  [ "$w" -ge 1 ] || w=1
  echo "$w"
}

# Whether his compose set builds him from this checkout (compose.build.yaml:
# `build`, or `pull_policy: build`, on his own service), read from the set as
# `docker compose config` resolves it. Such a house is not a licensed image's:
# a layer naming the image alone would leave the build standing.
# The name compose gives his container, from the set as it resolves: the updater
# and every installer knock at "jeeves" by that name and no other.
compose_container_name() { # config
  local line in_services=0 in_him=0
  while IFS= read -r line; do
    case "$line" in
      services:) in_services=1; in_him=0; continue ;;
      [!\ ]*) in_services=0; in_him=0; continue ;;
    esac
    [ "$in_services" = 1 ] || continue
    case "$line" in
      "  jeeves:") in_him=1; continue ;;
      "  "[!\ ]*) in_him=0; continue ;;
    esac
    [ "$in_him" = 1 ] || continue
    case "$line" in
      "    container_name: "*) printf '%s\n' "${line#    container_name: }"; return 0 ;;
    esac
  done <<<"$1"
  return 0
}
compose_project_name() { # config
  local line
  while IFS= read -r line; do
    case "$line" in "name: "*) printf '%s\n' "${line#name: }"; return 0 ;; esac
  done <<<"$1"
  return 0
}

# Whether the container named jeeves is the one these compose files make, from the
# labels compose put on it (project|service|config files, as docker inspect gives them),
# the project the set names and the files given (absolute, joined by commas): his; or why
# not. The updater remakes him from these files, so it must not be pointed at another's.
container_verdict() { # labels project given-files
  local project service files
  IFS='|' read -r project service files <<<"$1"
  [ -n "$project$service" ] || { echo unlabelled; return; }
  [ "$service" = jeeves ] || { echo other-service; return; }
  [ "$project" = "$2" ] || { echo other-project; return; }
  # After a swap the updater's layer lies over the same files; an older compose leaves no list at all.
  files=${files%,*/jeeves-update/image.yaml}
  [ -z "$files" ] || [ "$files" = "$3" ] || { echo other-files; return; }
  echo his
}

# What to do about the pass service's address for a house that is already here: his
# container was made with, or without, an address in its environment, and an installer
# does not remake him (that is the updater's work, with his archive and a way back).
# fine; refuse-missing (an address asked that his container does not hold, so he could
# never ask that service); refuse-differs (he holds another); refuse-bad; or warn-none
# (no address anywhere: the updater will be laid but can take nothing up).
address_verdict() { # given held builtin
  local wanted="" held="" builtin=""
  if [ -n "$1" ]; then wanted=$(pass_url_of "$1" "") || { echo refuse-bad; return; }; fi
  [ -z "$2" ] || held=$(pass_url_of "$2" "") || held="?"
  builtin=$(pass_url_of "" "$3") || builtin=""
  if [ -n "$wanted" ]; then
    if [ "$wanted" = "$held" ]; then echo fine
    elif [ -n "$held" ]; then echo refuse-differs
    elif [ "$wanted" = "$builtin" ]; then echo fine
    else echo refuse-missing
    fi
  elif [ -n "$held" ] || [ -n "$builtin" ]; then echo fine
  else echo warn-none
  fi
}

compose_builds() { # config
  local line in_services=0 in_him=0
  while IFS= read -r line; do
    case "$line" in
      services:) in_services=1; in_him=0; continue ;;
      [!\ ]*) in_services=0; in_him=0; continue ;;
    esac
    [ "$in_services" = 1 ] || continue
    case "$line" in
      "  jeeves:") in_him=1; continue ;;
      "  "[!\ ]*) in_him=0; continue ;;
    esac
    [ "$in_him" = 1 ] || continue
    case "$line" in
      "    build:"*|"    pull_policy: build") return 0 ;;
    esac
  done <<<"$1"
  return 1
}

# The compose file that lays the chosen image over his own, and nothing else.
# An image reference is made of letters, digits and . _ : @ / - and nothing else
# (the registry's host, its path, a tag or a digest); anything else is never laid
# into a file that a compose reads, nor handed to docker.
image_ref_ok() { # ref
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._:@/-]*$ ]] && [ "${#1}" -le 400 ]
}
image_layer() { # ref [handoff]
  image_ref_ok "$1" || return 1
  # The handoff lent to him read-only, as the cloud's boot lends it, so his
  # phones can say how the swap went (H48); a folder outside its own alphabet
  # is never written into a compose file.
  if [ -n "${2:-}" ]; then
    [[ "$2" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
    printf 'services:\n  jeeves:\n    image: "%s"\n    volumes:\n      - "%s:/handoff:ro"\n' "$1" "$2"
  else
    printf 'services:\n  jeeves:\n    image: "%s"\n' "$1"
  fi
}

# One line of an environment file that is not shell (compose's .env), by the
# value's own alphabet: a value with a quote, a space, a $, a #, a backslash or a
# line break would be read as something else, so it is refused, never escaped.
env_line() { # KEY value
  [[ "$1" =~ ^[A-Z][A-Z0-9_]*$ ]] || return 1
  [[ "$2" =~ ^[A-Za-z0-9._:/@+~-]+$ ]] || return 1
  printf '%s=%s\n' "$1" "$2"
}

# What is mounted as his household (/var/lib/jeeves), from the set as
# `docker compose config` resolves it: the named volume's real name, or, for a
# bind mount, the folder. Nothing printed (and a failure) when it cannot be
# told, so an installer never puts the licence anywhere it has guessed.
household_volume() { # config
  local line src="" tgt="" typ="" found_src="" found_typ="" section="" vol="" name="" service=""
  # Only the jeeves service's own mounts count, as compose_builds reads only his: another service of the
  # set that mounts another volume at that path is not his household.
  flush_mount() {
    if [ "$service" = jeeves ] && [ "$tgt" = /var/lib/jeeves ] && [ -n "$src" ]; then found_src=$src; found_typ=$typ; fi
    src=""; tgt=""; typ=""
  }
  while IFS= read -r line; do
    case "$line" in
      [!\ ]*) flush_mount; section=${line%%:*}; service=""; continue ;;
    esac
    [ "$section" = services ] || continue
    case "$line" in
      "  "[!\ ]*:) flush_mount; service=${line#  }; service=${service%:}; continue ;;
      "      - "*) flush_mount; line="        ${line#      - }" ;;
    esac
    case "$line" in
      "        type: "*) typ=${line#        type: } ;;
      "        source: "*) src=${line#        source: } ;;
      "        target: "*) tgt=${line#        target: } ;;
    esac
  done <<<"$1"
  flush_mount
  found_src=${found_src//\"/}
  [ -n "$found_src" ] || return 1
  if [ "$found_typ" = bind ]; then
    # A folder goes into docker's -v as one word: a colon or a comma would make it two things.
    [[ "$found_src" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
    printf '%s\n' "$found_src"
    return 0
  fi
  section=""
  while IFS= read -r line; do
    case "$line" in
      [!\ ]*) section=${line%%:*}; vol=""; continue ;;
    esac
    [ "$section" = volumes ] || continue
    case "$line" in
      "  "[!\ ]*:) vol=${line#  }; vol=${vol%:} ;;
      "    name: "*) if [ "$vol" = "$found_src" ]; then name=${line#    name: }; fi ;;
    esac
  done <<<"$1"
  name=${name//\"/}
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || return 1
  printf '%s\n' "$name"
}

# ---------------------------------------------------------------------------
# Gathering and acting
# ---------------------------------------------------------------------------

# One knock at his own door, from inside his container: the household's own
# key is read there and never leaves it, and only plain key=value lines come
# back (the pass's token last, and only from /update/pass).
KNOCK="const fs = require('fs'), path = require('path');
const home = process.env.JEEVES_HOME || '/var/lib/jeeves/household';
let port = 4820;
try { const m = /^[ \t]*([\"']?)api_port\1[ \t]*:[ \t]*([\"']?)([0-9]+)\2[ \t]*(#.*)?$/m.exec(fs.readFileSync(path.join(home, 'config', 'jeeves.yaml'), 'utf8')); if (m) port = Number(m[3]); } catch {}
let key = ''; try { key = fs.readFileSync(path.join(home, 'api-token'), 'utf8').trim(); } catch {}
const [what, version, outcome, why] = process.argv.slice(1);
const doors = { get: ['GET', '/update'], pass: ['POST', '/update/pass'], status: ['GET', '/status'], outcome: ['POST', '/update/outcome'] };
const door = doors[what];
if (!key || !door) { console.log('answer=none'); process.exit(0); }
const plain = (v) => (typeof v === 'string' && /^[A-Za-z0-9._:\/@+-]{1,512}$/.test(v) ? v : '');
const body = what === 'outcome' ? JSON.stringify({ version, outcome, why }) : what === 'pass' ? '{}' : undefined;
fetch('http://127.0.0.1:' + port + door[1], { method: door[0], headers: { authorization: 'Bearer ' + key, 'content-type': 'application/json' }, body, signal: AbortSignal.timeout(Number(process.env.JEEVES_KNOCK_MS) || 30000) })
  .then(async (r) => {
    let j = {}; try { j = await r.json(); } catch {}
    const out = ['answer=' + r.status];
    if (what === 'get') out.push('decision=' + plain((j.decision || {}).outcome), 'version=' + plain((j.decision || {}).version), 'running=' + plain(j.running));
    if (what === 'status') out.push('version=' + plain(j.version));
    if (what === 'pass') {
      out.push('version=' + plain(j.version), 'image=' + plain(j.image), 'digest=' + (/^sha256:[0-9a-f]{64}$/.test(j.digest || '') ? j.digest : ''));
      out.push('token=' + (typeof j.token === 'string' && /^[\x21-\x7e]{1,4096}$/.test(j.token) ? j.token : ''));
    }
    console.log(out.join('\n'));
  }, () => console.log('answer=none'));"

KNOCK_SECONDS=30
knock() { # what [version outcome [why]]
  knock_for "$KNOCK_SECONDS" "$@"
}
# A knock that gives up after so many seconds: his answer within them, and
# two more at most for docker itself to start and stop the knock.
knock_for() { # seconds what [version outcome [why]]
  local seconds=$1
  shift
  timeout $((seconds + 2)) docker exec -e "JEEVES_KNOCK_MS=$((seconds * 1000))" jeeves node -e "$KNOCK" "$@" 2>/dev/null || echo "answer=none"
}
# One field of a knock's answer, by expansion alone: a here-string or a pipe
# could leave the pass's token in a temporary file or another process.
field() { # key answer
  local rest=$'\n'"$2"
  case "$rest" in *$'\n'"$1="*) ;; *) return 0 ;; esac
  rest=${rest#*$'\n'"$1="}
  printf '%s\n' "${rest%%$'\n'*}"
}

# Whether he had joined the tailnet: 1 Running, 0 when not on one (no
# Tailscale in his container, or a node that never joined), unknown else.
joined_state() {
  local envs status backend
  envs=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' jeeves 2>/dev/null) || { echo unknown; return; }
  grep -qx 'JEEVES_TAILSCALE=1' <<<"$envs" || { echo 0; return; }
  if ! status=$(timeout "${1:-10}" docker exec jeeves tailscale status --json 2>/dev/null); then echo unknown; return; fi
  backend=$(sed -n 's/.*"BackendState": *"\([A-Za-z]*\)".*/\1/p' <<<"$status")
  backend=${backend%%$'\n'*}
  case "$backend" in
    Running) echo 1 ;;
    NeedsLogin|NoState) echo 0 ;;
    *) echo unknown ;;
  esac
}

# How the swap went, one word in the handoff his container reads, as the
# boot leaves it: written whole, then renamed; never names an image.
leave_swap_word() { # outcome [why]
  (
    why=null
    [ -z "${2:-}" ] || why="\"$2\""
    temporary=$(mktemp "$HANDOFF/.swap.XXXXXX") || exit 1
    printf '{"v":1,"at":"%s","outcome":"%s","why":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$why" > "$temporary" || { rm -f "$temporary"; exit 1; }
    chmod 644 "$temporary"
    chown 10001:10001 "$temporary" 2>/dev/null || true
    # His to open, as the cloud's handoff is; a compose house laid before this held it root's alone.
    chown 10001:10001 "$HANDOFF" 2>/dev/null || true
    mv -f "$temporary" "$HANDOFF/swap.json" || { rm -f "$temporary"; exit 1; }
  ) 2>/dev/null || true
}

# A small file of this updater's own, written whole.
keep() { # name value
  local temporary
  temporary=$(mktemp "$STATE/.$1.XXXXXX") || return 1
  printf '%s\n' "$2" > "$temporary" && mv -f "$temporary" "$STATE/$1" || { rm -f "$temporary"; return 1; }
}

# The registry's credentials live in a folder of their own in memory, for the
# pull alone, and go the moment it is done, or the look ends however it ends.
CREDS=""
forget_credentials() {
  [ -n "$CREDS" ] || return 0
  DOCKER_CONFIG="$CREDS" docker logout "${UPDATE_HOME%%/*}" >/dev/null 2>&1 || true
  rm -rf -- "$CREDS"
  CREDS=""
}
trap forget_credentials EXIT

# Taking the registry's pass, and fetching with it: the updater's own road and
# the installers' first fetch (first_fetch_text) are the same two steps. The
# token goes to docker's stdin from this shell's own printf; it is in no file,
# no process list and no log.
# Its word: 0 logged in (CREDS holds the folder; forget_credentials takes it
# away), 1 nowhere private to keep it, 2 the registry would not take it.
registry_login() { # token
  CREDS=$(umask 077 && mktemp -d "$RUNDIR/jeeves-update-registry.XXXXXX") || { CREDS=""; return 1; }
  if ! printf '%s' "$1" | DOCKER_CONFIG="$CREDS" timeout 60 docker login -u oauth2accesstoken --password-stdin "${UPDATE_HOME%%/*}" >/dev/null 2>&1; then
    forget_credentials
    return 2
  fi
}
# The pull, after a login; its own words, if it fails, are left in PULL_ERRORS.
PULL_ERRORS=""
registry_fetch() { # ref
  PULL_ERRORS=""
  PULL_ERRORS=$(DOCKER_CONFIG="$CREDS" timeout 900 docker pull -q "$1" 2>&1 >/dev/null)
}

# He is run on an image, the way this machine runs him; his household and
# his tailnet identity stay where they are.
compose_files() { # sets COMPOSE_ARGS from COMPOSE_FILES
  local file files
  COMPOSE_ARGS=()
  IFS=':' read -r -a files <<<"$COMPOSE_FILES"
  for file in "${files[@]}"; do COMPOSE_ARGS+=(-f "$file"); done
}

# A compose house is swapped only when its set runs a published image: one
# that builds him from this checkout, or one whose set cannot be read, is
# left as it is, said once, and kept in the record as why ("held").
compose_set_takes_releases() {
  local config said
  said=$(cat "$STATE/held" 2>/dev/null || true)
  compose_files
  if ! config=$(timeout 60 docker compose "${COMPOSE_ARGS[@]}" config 2>/dev/null); then
    [ "$said" = unreadable ] || { keep held unreadable || true; say "A newer Jeeves is to be taken up, but the machine could not read his compose files ($COMPOSE_FILES); nothing is taken up until it can."; }
    return 1
  fi
  if compose_builds "$config"; then
    [ "$said" = builds ] || { keep held builds || true; say "A newer Jeeves is to be taken up, but this house has him built from this checkout (compose.build.yaml), so the machine does not swap in a published image; update the checkout and build again, or bring him up without compose.build.yaml."; }
    return 1
  fi
  rm -f "$STATE/held"
  return 0
}

run_on() { # image
  case "$UPDATE_KIND" in
    compose)
      image_layer "$1" "$HANDOFF" > "$STATE/image.yaml" || return 1
      compose_files
      timeout 600 docker compose "${COMPOSE_ARGS[@]}" -f "$STATE/image.yaml" up -d --no-deps --force-recreate jeeves >/dev/null
      ;;
    *)
      docker rm -f jeeves >/dev/null 2>&1 || true
      timeout 600 "$RUN_SEAM" "$1" >/dev/null
      ;;
  esac
}

# Three minutes at most, however slow the knocks, for him to answer properly
# three times running as the version wanted (any version, for the way back),
# and to be back on the tailnet if he was on it before.
trial() { # wanted-version|any joined-before
  local words=() i reply verdict deadline left
  deadline=$(( $(date +%s) + DEADLINE ))
  for i in $(seq 1 "$TRIAL_TRIES"); do
    # Every wait inside the trial is cut to what the trial has left, so a
    # door that takes the knock and never replies cannot hold the way back.
    left=$(( deadline - $(date +%s) ))
    [ "$left" -gt 0 ] || [ "$i" = 1 ] || break
    reply=$(knock_for "$(knock_wait "$left" "$KNOCK_SECONDS")" status)
    if [ "$1" = any ]; then
      [ "$(field answer "$reply")" = 200 ] && verdict=good || verdict=none
    else
      verdict=$(knock_verdict "$(field answer "$reply")" "$(field version "$reply")" "$1")
    fi
    if [ "$verdict" = good ] && [ "$2" != 0 ] && [ "$(joined_state "$(knock_wait "$(( deadline - $(date +%s) ))" 10)")" != 1 ]; then verdict=none; fi
    words+=("$verdict")
    [ "$(trial_verdict "${words[@]}")" != well ] || { echo well; return; }
    left=$(( deadline - $(date +%s) ))
    [ "$left" -gt 0 ] || break
    sleep "$(knock_wait "$left" "$NAP")"
  done
  trial_verdict "${words[@]}"
}

# He is told how the attempt went; if he cannot be told now, the next look tells him.
report() { # version outcome
  [ "$2" != none ] || return 0
  keep unreported "$1 $2" || true
  if [ "$(field answer "$(knock outcome "$1" "$2")")" = 200 ]; then rm -f "$STATE/unreported"; fi
}

# A release the machine could not begin on (H48): he is told which, and why, so
# his phones can say it even where no handoff is lent to him. Told again at
# each look it is so, for he says only what he has heard of lately. Kept
# for the next look until he has it, unless he is an older Jeeves who does
# not know the word (400), who is left be.
report_hold() { # version why
  case "$(field answer "$(knock outcome "$1" held "$2")")" in
    200|400) rm -f "$STATE/untold-hold" ;;
    *) keep untold-hold "$1 $2" || true ;;
  esac
}

# The way back could not be put back either: the word is left, the machine
# stops trying, and only a hand at the machine starts it again.
stranded() { # message
  leave_swap_word stranded way-back
  keep stranded "$(date +%s)" || true
  rm -f "$STATE/swapping"
  say "$1 Nothing more is tried until someone has looked: sudo docker logs jeeves; then sudo rm $STATE/stranded."
}

put_back() { # version why joined-before
  say "Version $1 did not come up as it should ($2); the one he ran is put back, his household kept."
  if run_on "$WAY_BACK" && [ "$(trial any "$3")" = well ]; then
    # The word the phones know: he did not answer as he should. Why, exactly, is the console's.
    leave_swap_word put-back did-not-answer
    rm -f "$STATE/swapping"
    report "$1" failed-and-rolled-back
    say "The one he ran is back on duty; version $1 is not tried again unless his owner allows it."
    return 0
  fi
  stranded "Version $1 did not come up, and the one he ran would not come up again either."
}

# He is well on the new release: the word left, the release pinned (a cloud
# boot runs it from now on), he is told, and the way back before last let go.
taken() { # version pinned older new-way-back
  leave_swap_word taken
  keep pinned "$2" || true
  rm -f "$STATE/swapping"
  report "$1" succeeded
  say "Version $1 is on duty; the one before is kept to go back to."
  local gone
  gone=$(prune_of "$3" "$4" "$(docker inspect -f '{{.Image}}' jeeves 2>/dev/null)")
  [ -z "$gone" ] || docker rmi "$gone" >/dev/null 2>&1 || true
}

# A safety archive of the household, taken by the image he runs, before a
# newer one is let near him; he is stopped first, so it is exactly what the
# new one will first see. Its word: taken, unarmed or failed.
safety_archive() { # running-image-id
  local armed one_off envs destination
  # Where his own archives go, as his container was told (a compose .env may name another place).
  envs=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' jeeves 2>/dev/null) || envs=""
  destination=$(sed -n 's/^JEEVES_BACKUP_DESTINATION=//p' <<<"$envs")
  destination=${destination%%$'\n'*}
  docker stop jeeves >/dev/null 2>&1 || { echo failed; return; }
  one_off=(docker run --rm --network none --volumes-from jeeves -e "JEEVES_BACKUP_DESTINATION=${destination:-/backups}" "$1" node /opt/jeeves/dist/backup-cli.js)
  armed=$(timeout 120 "${one_off[@]}" status 2>/dev/null) || { echo failed; return; }
  if grep -q '^Armed: no' <<<"$armed"; then
    # "No" from a key that lies on the disk is "could not tell", never unarmed.
    if timeout 60 docker run --rm --network none --volumes-from jeeves --entrypoint test "$1" -e /var/lib/jeeves/household/.secrets/com.jeeves.backup.household >/dev/null 2>&1; then echo failed; else echo unarmed; fi
    return
  fi
  grep -q '^Armed: yes' <<<"$armed" || { echo failed; return; }
  if timeout 1000 "${one_off[@]}" snapshot >/dev/null 2>&1; then echo taken; else echo failed; fi
}

# The swap itself, once the release is here and pinned.
swap_to() { # version pinned
  local running older new_id joined archived
  running=$(docker inspect -f '{{.Image}}' jeeves 2>/dev/null) || running=""
  new_id=$(docker image inspect -f '{{.Id}}' "$2" 2>/dev/null) || new_id=""
  if [ -z "$running" ] || [ -z "$new_id" ]; then
    say "Version $1 is here, but the machine could not tell which Jeeves it runs; nothing is changed, and it looks again in ten minutes."
    keep tried "$(date +%s) begin" || true
    return 0
  fi
  [ "$running" != "$new_id" ] || { say "Version $1 is the image he already runs; nothing to change."; return 0; }
  joined=$(joined_state)
  older=$(docker image inspect -f '{{.Id}}' "$WAY_BACK" 2>/dev/null) || older=""
  # No swap without a way back, kept by name so nothing tidies it away.
  if ! docker tag "$running" "$WAY_BACK" >/dev/null 2>&1; then
    leave_swap_word held keep
    report_hold "$1" keep
    say "The Jeeves he runs could not be kept to go back to, so he stays on it; the next look tries again in ten minutes."
    keep tried "$(date +%s) begin" || true
    return 0
  fi
  keep swapping "$1 $2 $new_id $running ${older:--} $joined" || { say "The machine could not write down the swap it was beginning; nothing is changed."; return 0; }
  # From here the swap is begun: the owner's ask, if one stands, is the licensed road's, and its own road does not swap for it too.
  TAKE_UP=began
  [ -z "$ASK_ID" ] || keep licensed-ask "$ASK_ID" || true
  archived=$(safety_archive "$running")
  if [ "$(archive_verdict "$archived")" = hold ]; then
    rm -f "$STATE/swapping"
    leave_swap_word held archive
    keep tried "$(date +%s) begin" || true
    if ! docker start jeeves >/dev/null 2>&1; then
      stranded "The archive before version $1 could not be taken, and the Jeeves he runs would not start again."
      return 0
    fi
    # He is only now starting again, and could not hear it: the next look tells him.
    keep untold-hold "$1 archive" || true
    say "The archive before version $1 could not be taken, so he stays on the Jeeves he runs; the next look tries again in ten minutes."
    return 0
  fi
  [ "$archived" = taken ] && say "A safety archive of the household is taken before version $1." || say "His backups are not armed, so no archive could be taken before version $1; the swap goes on."
  if ! run_on "$2"; then put_back "$1" did-not-answer "$joined"; return 0; fi
  case "$(trial "$1" "$joined")" in
    well) taken "$1" "$2" "${older}" "$running" ;;
    wrong-version) put_back "$1" wrong-version "$joined" ;;
    *) put_back "$1" did-not-answer "$joined" ;;
  esac
}

# The licensed road: a pass, the pull, the pin, the swap.
TAKE_UP=not-asked
ASK_ID=""
take_up() { # version; leaves TAKE_UP "began" once a swap is begun, "not-begun" otherwise
  local want=$1 reply answer token image digest ref digests pinned
  TAKE_UP=not-begun
  reply=$(knock pass)
  answer=$(field answer "$reply")
  image=$(field image "$reply")
  digest=$(field digest "$reply")
  token=$(field token "$reply")
  local verdict
  verdict=$(pass_verdict "$answer" "$(field version "$reply")" "$want" "$image" "$UPDATE_HOME" "$([ -n "$token" ] && echo 1 || echo 0)")
  reply=""
  if [ "$verdict" != ok ]; then
    token=""
    keep tried "$(date +%s) begin" || true
    case "$verdict" in
      other-image) say "The pass was for another image than this machine's own; nothing is pulled." ;;
      refused) say "No pass for version $1 was given just now; the machine asks again in ten minutes." ;;
      *) say "The pass for version $1 could not be used ($verdict); the machine asks again in ten minutes." ;;
    esac
    return 0
  fi
  registry_login "$token"
  case $? in
    0) ;;
    1) token=""; keep tried "$(date +%s) begin" || true; say "The machine had nowhere private to keep the registry's pass; nothing is pulled."; return 0 ;;
    *)
      token=""
      keep tried "$(date +%s) begin" || true
      say "The registry would not take the pass for version $1 (it may have lapsed); the machine asks for a fresh one in ten minutes."
      return 0
      ;;
  esac
  token=""
  ref=$(pull_ref "$UPDATE_HOME" "$want" "$digest")
  if ! image_ref_ok "$ref"; then
    forget_credentials
    keep tried "$(date +%s) begin" || true
    say "The pass named a release that is no image name; nothing is pulled, and the machine asks again in ten minutes."
    return 0
  fi
  say "Fetching version $want."
  if ! registry_fetch "$ref"; then
    forget_credentials
    keep tried "$(date +%s) begin" || true
    say "Version $want could not be fetched: $(pull_words "$PULL_ERRORS"). Nothing is changed; the machine tries again in ten minutes."
    return 0
  fi
  forget_credentials
  digests=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$ref" 2>/dev/null) || digests=""
  if ! pinned=$(pinned_of "$UPDATE_HOME" "$digests" "$digest"); then
    keep tried "$(date +%s) mismatch" || true
    say "What was fetched for version $want is not what was named; nothing is changed, and it is tried again in an hour."
    return 0
  fi
  swap_to "$want" "$pinned"
}

# A swap left half done is finished before anything else.
resume() {
  local line version pinned new_id running older joined
  read -r version pinned new_id running older joined < "$STATE/swapping" || { rm -f "$STATE/swapping"; return 0; }
  [ "$older" != - ] || older=""
  say "A swap to version $version was cut short; it is finished first."
  case "$(resume_plan "$(docker inspect -f '{{.Image}}' jeeves 2>/dev/null)" "$new_id")" in
    trial-new)
      case "$(trial "$version" "$joined")" in
        well) taken "$version" "$pinned" "$older" "$running" ;;
        wrong-version) put_back "$version" wrong-version "$joined" ;;
        *) put_back "$version" did-not-answer "$joined" ;;
      esac ;;
    trial-old)
      if [ "$(trial any "$joined")" = well ]; then
        leave_swap_word put-back did-not-answer
        rm -f "$STATE/swapping"
        report "$version" failed-and-rolled-back
        say "He is on the Jeeves he ran before; version $version is not tried again unless his owner allows it."
      else
        put_back "$version" did-not-answer "$joined"
      fi ;;
    *) put_back "$version" did-not-answer "$joined" ;;
  esac
}

# The owner's ask from his phone (H48), on a cloud machine not yet on the
# licensed road: which file the ask is, and when it was written, never its
# words; the machine's own tag fetched, and a restart if it is newer.
look_for_ask() {
  local asked now quiet_ask image newest running
  asked=$(stat -c '%i:%.9Y' "$ASK" 2>/dev/null) || return 0
  now=$(date +%s)
  since() {
    local t
    t=$(cat "$STATE/$1" 2>/dev/null || echo 0)
    case "$t" in ''|*[!0-9]*) t=0 ;; esac
    echo $((now - t))
  }
  # A restart within the hour, or a fetch within ten minutes: the ask waits.
  [ "$(since restarted)" -ge 3600 ] || return 0
  [ "$(since fetched)" -ge 600 ] || return 0
  # This very ask found nothing to take within the hour: it waits for the hour.
  quiet_ask=$(cat "$STATE/quiet-ask" 2>/dev/null || true)
  if [ "$quiet_ask" = "$asked" ] && [ "$(since quiet)" -lt 3600 ]; then return 0; fi
  image=$(head -n 1 "$IMAGE_FILE" 2>/dev/null) || return 0
  [ -n "$image" ] || return 0
  printf '%s\n' "$now" > "$STATE/fetched"
  if ! timeout 600 docker pull -q "$image" >/dev/null 2>&1; then
    say "His owner asked for a newer Jeeves, but $image could not be fetched; the machine tries again in ten minutes."
    return 0
  fi
  newest=$(timeout 30 docker image inspect -f '{{.Id}}' "$image" 2>/dev/null) || newest=""
  running=$(timeout 30 docker inspect -f '{{.Image}}' jeeves 2>/dev/null) || running=""
  if [ -z "$newest" ] || [ -z "$running" ]; then
    say "His owner asked for a newer Jeeves, but the machine could not tell which it has; it looks again in ten minutes."
    return 0
  fi
  # Nothing to take for this ask yet: nothing newer under his tag (what he
  # heard of may not be published yet), or only the one a boot tried and put
  # back or held. Said once for the ask; looked at again each hour.
  quiet() {
    [ "$quiet_ask" = "$asked" ] || say "$1"
    printf '%s\n' "$asked" > "$STATE/quiet-ask"
    printf '%s\n' "$now" > "$STATE/quiet"
  }
  if [ "$newest" = "$running" ]; then quiet "His owner asked for a newer Jeeves; $image holds none newer than the one he runs yet, so he stays as he is, and the machine looks again each hour."; return 0; fi
  if [ "$newest" = "$(cat "$STATE/failed" 2>/dev/null)" ]; then quiet "His owner asked for the newer Jeeves, which could not be taken up when last tried; he stays as he is, the machine's next boot tries it again, and a mended one is taken up when it comes."; return 0; fi
  say "His owner asked for the newer Jeeves; the machine restarts to take it up, archived first and put back if it does not come up."
  if ! systemctl reboot; then
    say "The machine would not restart for the update; it tries again in ten minutes."
    return 0
  fi
  printf '%s\n' "$now" > "$STATE/restarted"
}

# ---------------------------------------------------------------------------
# The first fetch, from the licence alone (#2302, slice 7; H46, H47)
# ---------------------------------------------------------------------------
# A new server has nothing of Jeeves's: no image, so no daemon to ask, and no
# key of his own. The licence is all it was given, and it must stay on this
# machine: only the small certificate in it, and a signature over one request,
# ever travel (relay/service-request.ts). So the request the daemon would make
# (src/update-pass.ts) is made here, in shell, by the installer or the boot,
# before any Jeeves image exists, and the very same login, pull and pin as the
# updater's own follow. openssl 3 signs Ed25519; if this machine has no such
# openssl, nothing is sent: the licence is never offered in its place.
#
# The licence's private key is read from the licence into a shell variable and
# handed to openssl through a pipe (a process substitution), never a file and
# never a command line; it is never printed; and it is let go the moment the
# request is signed, on every road (first_fetch_text's own trap of it).

# The workshop's download-pass service, at the owner's own domain (mapped to
# the production service on Cloud Run; the same word as WORKSHOP_PASS_URL in
# src/update-pass.ts; a test holds the copies
# equal). A household may name a service of its own with JEEVES_PASS_URL or
# --pass-url, which wins; with neither, this is the one asked. Were it ever
# emptied, a licensed install would say it is not yet available.
WORKSHOP_PASS_URL="https://pass.api.ringforjeeves.com"

PASS_SIGNATURE_HEADER=x-jeeves-request-signature
PASS_CERTIFICATE_HEADER=x-jeeves-service-certificate
# What a request is signed over, ahead of its body: this door and no other
# (relay/service-request.ts, requestDomain).
PASS_DOMAIN=$'jeeves-service-request-v1\nPOST\n/pass\n'

# The first line of `openssl version`, or nothing when there is no openssl:
# ok (OpenSSL 3 or newer, which signs Ed25519), too-old, not-openssl (LibreSSL
# and the like, which cannot), or absent.
openssl_verdict() { # version-line
  [ -n "$1" ] || { echo absent; return; }
  if [[ "$1" =~ ^OpenSSL[[:space:]]+([0-9]+)\. ]]; then
    if [ "${BASH_REMATCH[1]}" -ge 3 ]; then echo ok; else echo too-old; fi
  else
    echo not-openssl
  fi
}

# The service's address: the one given (a flag, or JEEVES_PASS_URL), else the
# workshop's; as src/bell.ts's usableUrl reads it: https, or http on this
# machine's own loopback, no user or password, no trailing slash. Nothing
# printed (and a failure) when there is none to use.
# The address is held to a strict alphabet at the door, since it is written into
# files and scripts the machine runs as root: the host of letters, digits, dots and
# dashes; a port; a path of letters, digits and . _ ~ / - . No quote, backslash,
# $, backtick, space, control character, user, query or fragment can pass.
# Its alphabet is scripts/alphabets.mjs's PASS_URL_BODY, written out here in bash's own
# regular expressions; test/alphabets.test.ts gives this and that, and the template's
# pattern, the same strings and asks for one verdict. A name's last label begins with a
# letter, so no all-number name is read as an address; a port is 1 to 65535.
_pu_label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
_pu_last='[A-Za-z]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
_pu_port='(:(6553[0-5]|655[0-2][0-9]|65[0-4][0-9][0-9]|6[0-4][0-9][0-9][0-9]|[1-5][0-9][0-9][0-9][0-9]|[1-9][0-9]{0,3}))?'
_pu_path='(/[A-Za-z0-9._~/-]*)?'
_pu_https="^https://(${_pu_label}\\.)*${_pu_last}${_pu_port}${_pu_path}\$"
_pu_loopback="^http://(127\\.0\\.0\\.1|localhost)${_pu_port}${_pu_path}\$"
pass_url_of() { # given workshop
  local url=${1:-$2}
  [ -n "$url" ] || return 1
  [ "${#url}" -le 200 ] || return 1
  [[ "$url" =~ $_pu_https || "$url" =~ $_pu_loopback ]] || return 1
  while [[ "$url" == */ ]]; do url=${url%/}; done
  printf '%s\n' "$url"
}

# What an installation does with an address, in one word: "ok URL"; "none" (none
# given, and no built-in one); "bad" (one given that the alphabet above refuses,
# and never made good by the built-in one); "loopback" (this machine's own
# loopback, which the host's first fetch could reach but his container, where
# his own loopback is his, never could: he would be started with an address that
# leads nowhere, so an installation does not take one).
pass_url_word() { # given workshop
  local url
  if [ -n "$1" ]; then
    url=$(pass_url_of "$1" "") || { echo bad; return 1; }
  else
    url=$(pass_url_of "" "$2") || { echo none; return 1; }
  fi
  if [[ "$url" =~ ^http:// ]]; then echo loopback; return 1; fi
  echo "ok $url"
}

# Which address the daemon is to be started with, from the one the household
# gave (a flag, else JEEVES_PASS_URL) and the built-in one: one word and the
# address. "persist URL": the household's own, which the first fetch used and
# which the daemon must be started with, kept where his container is made
# (the compose .env, the boot's docker run and the updater's run seam) so it
# outlasts a restart, a reboot and an update swap. "builtin URL": the workshop's
# own, which nothing is written for, so a later change of it is followed. "none":
# no usable address (the first fetch says so). A given address that is no
# address is never made good by the built-in one.
pass_address_plan() { # given workshop
  local word
  word=$(pass_url_word "$1" "$2") || { echo "$word"; return 1; }
  if [ -n "$1" ]; then echo "persist ${word#ok }"; else echo "builtin ${word#ok }"; fi
}

# Seconds since the epoch of an ISO time the way JavaScript writes one
# (2027-11-28T00:00:00.000Z), by arithmetic alone, so this needs no particular
# `date`. Nothing printed (and a failure) for anything else.
epoch_of_iso() {
  [[ "$1" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?Z$ ]] || return 1
  local y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]}))
  local clock=$(( 10#${BASH_REMATCH[4]} * 3600 + 10#${BASH_REMATCH[5]} * 60 + 10#${BASH_REMATCH[6]} ))
  local era yoe doy doe
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] && [ "$d" -ge 1 ] && [ "$d" -le 31 ] || return 1
  [ "$m" -gt 2 ] || y=$((y - 1))
  era=$(( y / 400 ))
  yoe=$(( y - era * 400 ))
  doy=$(( (153 * ((m + 9) % 12) + 2) / 5 + d - 1 ))
  doe=$(( yoe * 365 + yoe / 4 - yoe / 100 + doy ))
  echo $(( (era * 146097 + doe - 719468) * 86400 + clock ))
}

# Whether a licence stands, as src/licence.ts counts it: in date, or in its
# fortnight of grace (the service still gives a pass then), or ended.
licence_standing() { # expiry-epoch now
  if [ "$2" -le "$1" ]; then echo valid
  elif [ "$2" -le $(( $1 + 14 * 86400 )) ]; then echo grace
  else echo expired
  fi
}

# The licence string a `.jeeveslicence` file holds, as licenceFromFileText
# (src/licence.ts) reads it: a byte-order mark dropped, lines beginning with #
# (the covering note) dropped, what remains joined and stripped of every space.
# By parameter expansion alone: a here-string or a pipe could leave the licence,
# private key and all, in a temporary file.
licence_of_text() { # file-text
  local rest=${1#$'\xEF\xBB\xBF'} line trimmed out=""
  rest=${rest//$'\r'/$'\n'}
  while [ -n "$rest" ]; do
    line=${rest%%$'\n'*}
    if [ "$line" = "$rest" ]; then rest=""; else rest=${rest#*$'\n'}; fi
    trimmed=${line#"${line%%[![:space:]]*}"}
    case "$trimmed" in '#'*) continue ;; esac
    out+=${line//[[:space:]]/}
  done
  printf '%s' "$out"
}

# A base64url string to its bytes, on stdout, padding put back.
b64url_decode() {
  local s
  s=$(cat)
  s=${s//-/+}
  s=${s//_//}
  case $(( ${#s} % 4 )) in 2) s+="==" ;; 3) s+="=" ;; esac
  printf '%s' "$s" | openssl base64 -d -A
}

# The first string value of a key in the flat JSON the workshop writes (no
# escapes, no spaces): nothing printed (and a failure) when it is not there
# or is not a plain string.
json_string() { # key document
  local re='"'"$1"'":"([^"\\]*)"'
  [[ "$2" =~ $re ]] || return 1
  printf '%s' "${BASH_REMATCH[1]}"
}

# What a licence is, read (never trusted: the service judges it, this only
# says so early and plainly). Sets LIC_WORD to one of: ok, not-a-licence,
# no-service (an older licence, with no certificate in it), damaged (the
# certificate and the licence do not agree); and, when ok, LIC_ID and LIC_EXP
# (from the certificate, which is what the service compares), LIC_CERT and
# LIC_KEY, the private key, which no caller may print or pass on a command line.
LIC_WORD=""; LIC_ID=""; LIC_EXP=""; LIC_CERT=""; LIC_KEY=""
licence_read() { # licence-string
  local lic=$1 payload body cert_json key id exp
  LIC_WORD=""; LIC_ID=""; LIC_EXP=""; LIC_CERT=""; LIC_KEY=""
  if [ "${#lic}" -gt 16384 ] || ! [[ "$lic" =~ ^JVL1\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$ ]]; then LIC_WORD=not-a-licence; return 1; fi
  body=${BASH_REMATCH[1]}
  payload=$(printf '%s' "$body" | b64url_decode 2>/dev/null) || payload=""
  if [[ "$payload" != '{"v":1,'* ]]; then LIC_WORD=not-a-licence; return 1; fi
  case "$payload" in *'"service":'*) ;; *) LIC_WORD=no-service; return 1 ;; esac
  LIC_CERT=$(json_string certificate "$payload") || LIC_CERT=""
  LIC_KEY=$(json_string privateKey "$payload") || LIC_KEY=""
  if [ -z "$LIC_CERT" ] || [ -z "$LIC_KEY" ] || [ "${#LIC_CERT}" -gt 2048 ] || ! [[ "$LIC_KEY" =~ ^[A-Za-z0-9_-]+$ ]]; then LIC_WORD=damaged; LIC_KEY=""; LIC_CERT=""; return 1; fi
  if ! [[ "$LIC_CERT" =~ ^JSC1\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$ ]]; then LIC_WORD=damaged; LIC_KEY=""; LIC_CERT=""; return 1; fi
  cert_json=$(printf '%s' "${BASH_REMATCH[1]}" | b64url_decode 2>/dev/null) || cert_json=""
  id=$(json_string id "$cert_json") || id=""
  exp=$(json_string exp "$cert_json") || exp=""
  key=$(json_string key "$cert_json") || key=""
  # The licence and its certificate must name the same licence and the same end.
  if ! [[ "$id" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || ! epoch_of_iso "$exp" >/dev/null || ! [[ "$key" =~ ^[A-Za-z0-9_-]+$ ]] \
    || [[ "$payload" != '{"v":1,"id":"'"$id"'",'* ]] || [ "$(json_string exp "$payload")" != "$exp" ]; then
    LIC_WORD=damaged; LIC_KEY=""; LIC_CERT=""; return 1
  fi
  LIC_ID=$id
  LIC_EXP=$exp
  LIC_CERT_KEY=$key
  LIC_WORD=ok
}
LIC_CERT_KEY=""

# Whether the licence's private key is the one its certificate vouches for: the
# public half of the one is the key the other names. The private key goes in by
# a pipe from this shell's own printf, and only a public half comes out.
key_matches_certificate() {
  local made
  made=$(printf '%s' "$LIC_KEY" | b64url_decode 2>/dev/null | openssl pkey -inform DER -pubout -outform DER 2>/dev/null | openssl base64 -A 2>/dev/null | tr '+/' '-_' | tr -d '=') || return 1
  [ -n "$made" ] && [ "$made" = "$LIC_CERT_KEY" ]
}

# The request exactly as the service reads it (relay/pass.ts, PassAsk) and as
# the daemon writes it (src/update-pass.ts, buildPassRequest): compact JSON,
# its keys in this order, a Linux ask naming no platform. Every value is held
# to what needs no escaping; a failure and nothing printed for any other.
pass_request_body() { # licence expires ref at
  [[ "$1" =~ ^[A-Za-z0-9._-]{1,128}$ && "$2" =~ ^[0-9T:.Z-]{1,64}$ && "$3" =~ ^[A-Za-z0-9_-]{8,64}$ && "$4" =~ ^[0-9]{1,16}$ ]] || return 1
  printf '{"v":1,"licence":"%s","expires":"%s","ref":"%s","at":%s}' "$1" "$2" "$3" "$4"
}

# The Ed25519 signature of the request's body for this door, base64url, by the
# licence's private key (LIC_KEY): over PASS_DOMAIN and the body, nothing more,
# as relay/service-request.ts signs (pure Ed25519, no digest first). The key
# reaches openssl through a pipe; the message, which holds no secret, through a
# file in a folder of its own that goes at once. Nothing printed (and a failure)
# unless a whole signature was made.
sign_pass_body() { # body
  local dir signature
  dir=$(umask 077 && mktemp -d "$RUNDIR/jeeves-first.XXXXXX") || return 1
  printf '%s%s' "$PASS_DOMAIN" "$1" > "$dir/message"
  signature=$(openssl pkeyutl -sign -rawin -keyform DER -inkey <(printf '%s' "$LIC_KEY" | b64url_decode) -in "$dir/message" 2>/dev/null | openssl base64 -A 2>/dev/null | tr '+/' '-_' | tr -d '=')
  rm -rf -- "$dir"
  [[ "$signature" =~ ^[A-Za-z0-9_-]{86}$ ]] || return 1
  printf '%s' "$signature"
}

# What the service's answer means, in one word: pass, clock (stale), signature
# (bad-signature), withdrawn (refused), lapsed, too-many, bad-ask, replayed,
# unavailable (a fault of its own, never a refusal), or unreachable (no
# answer, or one that is not its own).
pass_trouble() { # http-status outcome
  case "$1:$2" in
    200:pass) echo pass ;;
    401:stale) echo clock ;;
    401:bad-signature) echo signature ;;
    403:refused) echo withdrawn ;;
    403:lapsed) echo lapsed ;;
    429:too-many) echo too-many ;;
    400:bad-ask) echo bad-ask ;;
    409:replayed) echo replayed ;;
    503:unavailable) echo unavailable ;;
    000:*) echo unreachable ;;
    *) echo unreachable ;;
  esac
}

# Each trouble in its own sentence, with its remedy. Plain, since it is read
# at a terminal or on a cloud's console by someone who may never have seen
# this script; each ends with what changed (nothing) or what to do.
first_words() { # word detail
  case "$1" in
    no-openssl) echo "This machine has no openssl, and the request to the pass service has to be signed with one. Install OpenSSL 3 or newer (on Debian or Ubuntu: sudo apt-get install openssl) and run this again. Nothing was sent." ;;
    old-openssl) echo "This machine's openssl ($2) cannot sign the request: OpenSSL 3 or newer is needed. Update it (on Debian or Ubuntu: sudo apt-get install openssl) and run this again. Nothing was sent, and the licence is never sent in its place." ;;
    no-curl) echo "This machine has no curl, and asking the pass service needs one. Install it (on Debian or Ubuntu: sudo apt-get install curl) and run this again. Nothing was sent." ;;
    ct-unlabelled) echo "A container named jeeves is here, but it was not made by Docker Compose, so these compose files are not the ones that made him, and the updater, which remakes him from them, would be acting on the wrong thing. Nothing was changed. If it is not his, remove or rename it yourself; otherwise bring him up from compose files (INSTALL-SERVER.md, step 2) and run this again." ;;
    ct-other-service) echo "The container named jeeves is the compose service \"$2\", not \"jeeves\": it is not the one these compose files make for him. Nothing was changed. Name the compose files he was made from, and run this again." ;;
    ct-other-project) echo "The container named jeeves belongs to the compose project \"$2\", not \"$3\", which these compose files make: it is not theirs. Nothing was changed. Name the compose files he was made from, and run this again." ;;
    ct-other-files) echo "The container named jeeves was made from other compose files ($2) than those named here, and the updater would remake him from the wrong ones. Nothing was changed. Name the files he was made from, in the same order, and run this again." ;;
    ct-name) echo "These compose files name his container \"$2\", but the updater and this installer knock at \"jeeves\": he would be installed but never updated. Nothing was changed. Name him \"jeeves\" (container_name: jeeves, as compose.yaml has it) and run this again." ;;
    ct-noname) echo "These compose files give his container no name, and the updater and this installer knock at \"jeeves\": he would be installed but never updated. Nothing was changed. Name him \"jeeves\" (container_name: jeeves, as compose.yaml has it) and run this again." ;;
    address-missing) echo "He is already here, and his container was made without that address ($2) in its environment, so the updater could never ask that service for a release. This installer does not remake a house that is here: remaking him is the updater's work, with his archive taken first and the old one kept to go back to. Nothing was changed. Either put JEEVES_PASS_URL=$2 in deploy/docker/.env beside your compose files and bring him up again yourself (his household volume is kept), or put updates.url in his standing orders; then run this again." ;;
    address-differs) echo "He is already here, and his container was made with another ($3) than the address asked ($2): the updater would ask that one. Nothing was changed. Name the address he was made with, or change it yourself in deploy/docker/.env and bring him up again (his household volume is kept), then run this again." ;;
    address-none) echo "He is installed, but no pass service is named anywhere (none given, none built into him, none in his container), so the updater will take nothing up until one is. When the workshop's service has an address it is built in; until then name your own in deploy/docker/.env as JEEVES_PASS_URL and bring him up again, or put updates.url in his standing orders." ;;
    house-not-converted) echo "He is already here, and he was not made by this installer on the licence road (he runs the GitHub image, or was built from source, or made by hand). This installer does not change the road of a house that stands: that is not something it can do safely, and the updater, which takes up newer versions, will not swap a house between roads either. Give his licence from the owner's phone (INSTALL-SERVER.md, step 4), or make a new house with the licence (another volume or another machine) and restore his household into it from his backup (journeys H49 and H50 describe moving a household). Nothing was changed." ;;
    bad|bad-address) echo "That pass service address is not one I will use ($(printf '%s' "$2" | tr -c 'A-Za-z0-9._~:/-' '?' | cut -c1-80)): it must begin https:// and hold only letters, digits and . - _ ~ : / , with no spaces, quotes, \$, backticks or backslashes. It is written into files this machine runs as root, so nothing odd is let through. Give the service's plain https address, and run this again. Nothing was changed." ;;
    loopback) echo "That pass service address ($2) is this machine's own loopback. The first fetch could reach it from here, but his container could not: inside it, that address is his own, so he would be started asking nowhere for his newer versions. Give an https address the container can reach (the service's own, or its name on your network), and run this again. Nothing was changed." ;;
    no-address) echo "Installing with a licence is not yet available: the workshop's pass service has no address yet. Install with the GitHub image instead (INSTALL-SERVER.md, step 2, 'Or the published image'), or, if you run a service of your own, name it with --pass-url or JEEVES_PASS_URL. Nothing was changed." ;;
    unreadable) echo "The licence could not be read ($2). Check the path, and that this account may read the file, then run this again. Nothing was changed." ;;
    not-a-licence) echo "That is not a Jeeves licence. A licence file ends .jeeveslicence and holds one long line beginning JVL1. Give the file you were sent, whole, and run this again. Nothing was changed." ;;
    no-service) echo "This licence is an older one: it lacks the certificate a server needs to be handed the image. Ask for a new licence from whoever gave you this one, and give that. Nothing was changed." ;;
    damaged) echo "This licence's certificate and key do not belong together, or do not agree with the licence: the file may have been cut short or edited. Ask for a fresh copy of it and run this again. Nothing was changed." ;;
    expired) echo "This licence ended on $2, more than the fortnight's grace ago, and the service will not give the image for it. Ask for a renewed licence and run this again. Nothing was changed." ;;
    lapsed) echo "The service says this licence has lapsed (it ended more than a fortnight ago). Ask for a renewed licence and run this again. Nothing was changed." ;;
    withdrawn) echo "The service says this licence has been withdrawn, so it will not give the image. If you think that is a mistake, write to whoever sold it to you. Nothing was changed." ;;
    unreachable) echo "The pass service at $2 could not be reached or did not answer as itself ($3). Check this machine's connection to the internet and run this again. Nothing was changed." ;;
    unavailable) echo "The pass service could not give a pass just now (a fault of its own, not a refusal of this licence). Run this again in a few minutes. Nothing was changed." ;;
    too-many) echo "This licence has asked for the image too often just now (the service allows six an hour and thirty a day). Wait an hour and run this again. Nothing was changed." ;;
    clock) echo "This machine's clock is more than five minutes away from the service's, so the service turned the request away as stale. That is the commonest cause of a refused signature. Set the clock (on most servers: sudo timedatectl set-ntp true), check it with date -u, and run this again. Nothing was changed." ;;
    signature) echo "The service did not accept the signature as this licence's own. The usual cause is a clock more than five minutes out (check it with date -u, and on most servers: sudo timedatectl set-ntp true); otherwise the licence file may be damaged, and a fresh copy is the remedy. Nothing was changed." ;;
    bad-ask|replayed) echo "The service did not accept the request ($2). Run this again; if it happens twice, this installer may be older than the service, so fetch the newest. Nothing was changed." ;;
    bad-answer) echo "The service answered, but not with a pass this installer can use ($2). Run this again in a few minutes. Nothing was changed." ;;
    other-image) echo "The pass was for another image than Jeeves's own home; nothing is pulled. Run this again, and if it happens twice, fetch the newest installer. Nothing was changed." ;;
    no-place) echo "This machine had nowhere private to keep the registry's pass (a folder in memory under $2); nothing was pulled. Nothing was changed." ;;
    login) echo "The registry would not take the pass it was handed (it may have lapsed). Run this again for a fresh one. Nothing was changed." ;;
    pass-lapsed) echo "The registry stopped accepting the pass part-way through the pull: a pass lasts half an hour, and a slow pull can outlast it. Nothing was changed. Run this again: it asks for a fresh pass, and the layers already fetched are kept, so it goes faster." ;;
    no-space) echo "The machine's disk is full, so the image could not be fetched. Free some space (about 3 GB are needed; docker system df shows what Docker holds) and run this again. Nothing else was changed." ;;
    pull-failed) echo "The registry did not hand the image over ($2). Run this again; if it keeps failing, check the machine's connection. Nothing was changed." ;;
    not-pinned) echo "What was fetched is not what the service named, so it is not used. Run this again; if it happens twice, write to whoever sold you the licence. Nothing was changed." ;;
    *) echo "The image could not be fetched ($1). Nothing was changed." ;;
  esac
}

# One ask of the pass service. Its words are left in PASS_STATUS (the HTTP
# status, or 000 when there was none) and PASS_ANSWER, which holds the token
# and so is kept in this shell and nowhere else: not in a file, not in a log.
# The body holds no secret, and goes in on stdin all the same.
PASS_STATUS=000
PASS_ANSWER=""
ask_pass() { # url certificate signature body
  local out
  PASS_STATUS=000
  PASS_ANSWER=""
  out=$(printf '%s' "$4" | curl -sS --max-time 30 -X POST -H 'content-type: application/json' \
    -H "$PASS_SIGNATURE_HEADER: $3" -H "$PASS_CERTIFICATE_HEADER: $2" --data-binary @- -w '\n%{http_code}' "$1/pass" 2>/dev/null) || true
  PASS_STATUS=${out##*$'\n'}
  PASS_ANSWER=${out%$'\n'*}
  [[ "$PASS_STATUS" =~ ^[0-9]{3}$ ]] || { PASS_STATUS=000; PASS_ANSWER=""; }
}

# The first fetch, whole: from the text of a licence file to the image pulled
# and pinned by its digest, with nothing changed on this machine but the image
# fetched. Succeeds with FIRST_PINNED (the image, by digest) and FIRST_VERSION
# set; on failure says why in one sentence with its remedy, leaves FIRST_WORD,
# and fetches nothing. The licence's key and the registry's pass are let go on
# every road.
FIRST_WORD=""; FIRST_VERSION=""; FIRST_PINNED=""
first_fail() { # word [detail...]: said in its own sentence, and left as FIRST_WORD
  FIRST_WORD=$1
  LIC_KEY=""
  PASS_ANSWER=""
  say "$(first_words "$@")"
  return 1
}

# What a machine needs before anything can be asked: an openssl that signs
# Ed25519 (3 or newer) and curl. Its own sentence for each that is missing,
# before the licence is so much as read: its base64 reading needs openssl too,
# and a licence must not be called no licence for want of a tool.
OPENSSL_LINE=""
# The first line of what openssl says of itself, by expansion alone (a pipe into
# a reader that leaves early would end this under pipefail).
openssl_line() {
  local said
  said=$(openssl version 2>/dev/null) || said=""
  printf '%s' "${said%%$'\n'*}"
}
signing_tools_ok() {
  OPENSSL_LINE=$(openssl_line)
  case "$(openssl_verdict "$OPENSSL_LINE")" in
    ok) ;;
    absent) first_fail no-openssl; return 1 ;;
    *) first_fail old-openssl "${OPENSSL_LINE:-unknown}"; return 1 ;;
  esac
  command -v curl >/dev/null 2>&1 || { first_fail no-curl; return 1; }
}

first_fetch_text() { # licence-file-text [pass-url-given]
  local url version verdict token answer ref digests trouble outcome ref_id now body signature detail
  FIRST_WORD=""; FIRST_VERSION=""; FIRST_PINNED=""
  signing_tools_ok || return 1
  local asked=${2:-${JEEVES_PASS_URL:-}}
  url=$(pass_url_word "$asked" "$WORKSHOP_PASS_URL") || { case "$url" in none) first_fail no-address ;; bad) first_fail bad-address "$asked" ;; *) first_fail "$url" "$asked" ;; esac; return 1; }
  url=${url#ok }

  if ! licence_read "$(licence_of_text "$1")"; then first_fail "$LIC_WORD"; return 1; fi
  now=$(date +%s)
  if [ "$(licence_standing "$(epoch_of_iso "$LIC_EXP")" "$now")" = expired ]; then first_fail expired "${LIC_EXP%%T*}"; return 1; fi
  key_matches_certificate || { first_fail damaged; return 1; }

  ref_id=$(openssl rand -hex 16 2>/dev/null) || ref_id=""
  body=$(pass_request_body "$LIC_ID" "$LIC_EXP" "$ref_id" "${now}000") || { first_fail damaged; return 1; }
  signature=$(sign_pass_body "$body") || { first_fail old-openssl "${OPENSSL_LINE:-unknown}"; return 1; }
  LIC_KEY=""
  say "Asking the pass service for the image."
  ask_pass "$url" "$LIC_CERT" "$signature" "$body"
  outcome=$(json_string outcome "$PASS_ANSWER") || outcome=""
  trouble=$(pass_trouble "$PASS_STATUS" "$outcome")
  if [ "$trouble" != pass ]; then
    detail="the service answered $PASS_STATUS"
    [ "$PASS_STATUS" != 000 ] || detail="no answer"
    first_fail "$trouble" "$url" "$detail"
    return 1
  fi
  answer=$PASS_ANSWER
  PASS_ANSWER=""
  token=$(json_string token "$answer") || token=""
  version=$(json_string latest "$answer") || version=""
  # (A repeat count past 255 is no regular expression on every machine: the length is its own test.)
  { [ "${#token}" -le 4096 ] && [[ "$token" =~ ^[[:graph:]]+$ ]]; } || token=""
  verdict=$(pass_verdict 200 "$version" "$version" "$(json_string image "$answer" || true)" "$UPDATE_HOME" "$([ -n "$token" ] && echo 1 || echo 0)")
  answer=""
  case "$verdict" in
    ok) ;;
    other-image) first_fail other-image; return 1 ;;
    other-version) first_fail bad-answer "it named no release of Jeeves to fetch"; return 1 ;;
    *) first_fail bad-answer "it handed over no token"; return 1 ;;
  esac
  registry_login "$token"
  case $? in
    0) ;;
    1) first_fail no-place "$RUNDIR"; return 1 ;;
    *) first_fail login; return 1 ;;
  esac
  token=""
  ref=$(pull_ref "$UPDATE_HOME" "$version" "")
  # A name docker is handed is made of an image name's letters alone, whatever the service said.
  image_ref_ok "$ref" || { forget_credentials; first_fail bad-answer "it named a release that is no image name"; return 1; }
  say "Fetching version $version."
  if ! registry_fetch "$ref"; then
    forget_credentials
    case "$(pull_words "$PULL_ERRORS")" in
      "the machine's disk is full") first_fail no-space ;;
      "the registry stopped accepting the pass"*) first_fail pass-lapsed ;;
      *) first_fail pull-failed "$(pull_words "$PULL_ERRORS")" ;;
    esac
    return 1
  fi
  forget_credentials
  digests=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$ref" 2>/dev/null) || digests=""
  FIRST_PINNED=$(pinned_of "$UPDATE_HOME" "$digests" "") || { FIRST_PINNED=""; first_fail not-pinned; return 1; }
  FIRST_VERSION=$version
  return 0
}

# For an installer that makes a machine elsewhere (the cloud's, run in the
# cloud's own shell): the licence in a file, looked at as the machine itself
# will look, so that a licence that cannot work is found here, in plain words,
# and not on a new machine's console minutes later. Its licence string (on one
# line, as the household keeps it) on standard output, and nothing else; on
# any trouble the sentence on standard error and a failure, and nothing on
# standard output. Nothing is sent anywhere.
read_licence_cli() { # licence-file
  local text
  text=$(head -c 65536 "$1" 2>/dev/null) || text=""
  if [ -z "$text" ]; then first_words unreadable "$1" >&2; return 1; fi
  command -v openssl >/dev/null 2>&1 || { first_words no-openssl >&2; return 1; }
  if ! licence_read "$(licence_of_text "$text")"; then first_words "$LIC_WORD" >&2; return 1; fi
  if [ "$(licence_standing "$(epoch_of_iso "$LIC_EXP")" "$(date +%s)")" = expired ]; then first_words expired "${LIC_EXP%%T*}" >&2; return 1; fi
  # Whether the key is the certificate's own is the machine's to settle, with an openssl that can; here only where this one can.
  if [ "$(openssl_verdict "$(openssl_line)")" = ok ]; then
    key_matches_certificate || { first_words damaged >&2; return 1; }
  fi
  LIC_KEY=""
  licence_of_text "$text"
  printf '\n'
}

# The address of the pass service as it would be used (the one given, else the
# workshop's), or why there is none.
pass_url_cli() { # [given]: 0 with the address printed, 1 for none, 2 for one that is refused (bad, or loopback)
  local given=${1:-${JEEVES_PASS_URL:-}} word
  if word=$(pass_url_word "$given" "$WORKSHOP_PASS_URL"); then printf '%s\n' "${word#ok }"; return 0; fi
  case "$word" in
    none) first_words no-address >&2; return 1 ;;
    *) first_words "$word" "$given" >&2; return 2 ;;
  esac
}

# From the boot script, which has the licence in the household already: the
# licence's text from its file, the first fetch, and what it learnt left in a
# file of the caller's naming (the version, then the pinned image; or, on a
# failure, the word), 0600.
first_fetch_cli() { # licence-file result-file [pass-url]
  local text
  text=$(cat "$1" 2>/dev/null) || { say "$(first_words unreadable "$1")"; ( umask 077 && printf '%s\n' unreadable > "$2" ); return 1; }
  if first_fetch_text "$text" "${3:-}"; then
    ( umask 077 && printf '%s\n%s\n' "$FIRST_VERSION" "$FIRST_PINNED" > "$2" )
  else
    ( umask 077 && printf '%s\n' "$FIRST_WORD" > "$2" )
    return 1
  fi
}

# A compose house's updater laid before its beat moved out of the handoff left
# its last beat there; once the handoff is lent to him, that stale beat would
# have his phones offer, for up to a quarter of an hour, a press this road
# never answers (H48). It is taken away before any swap can lend the folder.
retire_handoff_beat() {
  [ "$UPDATE_KIND" = compose ] || return 0
  [ "$BEAT" != "$HANDOFF/updater" ] || return 0
  rm -f -- "$HANDOFF/updater" 2>/dev/null || true
}

main() {
  # Even an idle or held look proves the machine is listening.
  ( tmp=$(mktemp "$(dirname "$BEAT")/.updater.XXXXXX") && printf '%s\n' "$(date +%s)" > "$tmp" && chmod 0644 "$tmp" && mv -f "$tmp" "$BEAT"; [ -z "${tmp:-}" ] || rm -f -- "$tmp" ) 2>/dev/null || true
  retire_handoff_beat
  # One look at a time, and never beside a boot.
  exec 9>"$LOCK"
  flock -n 9 || exit 0
  # The way back failed once: nothing is tried until a hand has looked.
  [ ! -e "$STATE/stranded" ] || exit 0
  if [ -e "$STATE/swapping" ]; then resume; exit 0; fi
  # An outcome he could not be told when it happened is told now.
  if [ -s "$STATE/unreported" ]; then
    local said
    said=$(head -n 1 "$STATE/unreported")
    report "${said%% *}" "${said#* }"
  fi
  if [ -s "$STATE/untold-hold" ]; then
    local hold
    hold=$(head -n 1 "$STATE/untold-hold")
    report_hold "${hold%% *}" "${hold#* }"
  fi
  local reply plan tried decision=other ask=none before=0
  reply=$(knock get)
  plan=$(plan_of_answer "$(field answer "$reply")" "$(field decision "$reply")" "$(field version "$reply")" "$(field running "$reply")")
  # The owner's ask (H48) is a cloud machine's: which file it is and when it
  # was written, never its words; and whether a licensed swap began on it.
  if [ "$UPDATE_KIND" = cloud ] && ASK_ID=$(stat -c '%i:%.9Y' "$ASK" 2>/dev/null); then
    if [ "$ASK_ID" = "$(cat "$STATE/licensed-ask" 2>/dev/null)" ]; then ask=tried-licensed; else ask=waiting; fi
  else
    ASK_ID=""
  fi
  # Once a release has been taken up by the licensed road, his tag is no longer his.
  [ ! -s "$STATE/pinned" ] || before=1
  case "$plan" in
    update\ *)
      decision=update
      if [ "$UPDATE_KIND" = compose ] && ! compose_set_takes_releases; then
        report_hold "${plan#update }" "$(cat "$STATE/held" 2>/dev/null || echo unreadable)"
        exit 0
      fi
      tried=$(cat "$STATE/tried" 2>/dev/null || true)
      may_try "$(date +%s)" "${tried%% *}" "${tried#* }" || TAKE_UP=waiting
      ;;
  esac
  if [ "$(road_of "$decision" "$TAKE_UP" "$ask" "$before")" = licensed ] && [ "$TAKE_UP" = not-asked ]; then
    take_up "${plan#update }"
  fi
  # The licensed attempt began, or it could not: the same rule says whether the ask's road runs now.
  [ "$(road_of "$decision" "$TAKE_UP" "$ask" "$before")" != ask ] || look_for_ask
  exit 0
}

if [ "${JEEVES_UPDATE_LIB:-0}" != 1 ]; then
  case "${1:-}" in
    # The boot's first fetch, from the licence it has laid in the household (H46).
    first-fetch) first_fetch_cli "${2:-}" "${3:-}" "${4:-}" ;;
    # The cloud installer's look at a licence, and at the service's address, before it makes anything.
    read-licence) read_licence_cli "${2:-}" ;;
    pass-url) pass_url_cli "${2:-}" ;;
    # What the boot starts his container with (nothing for the built-in address).
    pass-address) plan=$(pass_address_plan "${2:-}" "$WORKSHOP_PASS_URL") || exit 0; case "$plan" in "persist "*) printf '%s\n' "${plan#persist }" ;; esac ;;
    *) main "$@" ;;
  esac
fi
UPDATE
  chmod 755 /usr/local/lib/jeeves-update
  cat > /etc/systemd/system/jeeves-update.service <<'UNIT'
[Unit]
Description=Look for a newer Jeeves to take up, by his decision or his owner's ask
After=docker.service google-startup-scripts.service cloud-final.service

[Service]
Type=oneshot
# A fetch (15 minutes), an archive (17) and two trials (3 each) at most.
TimeoutStartSec=50min
ExecStart=/usr/local/lib/jeeves-update
UNIT
  cat > /etc/systemd/system/jeeves-update.timer <<'UNIT'
[Unit]
Description=Look each minute for a newer Jeeves to take up

[Timer]
OnBootSec=3min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload || true
  systemctl enable --now jeeves-update.timer >/dev/null 2>&1 || say "An update asked for from his owner's phone waits for this machine's next boot."
}

# Whether he had joined the tailnet: 1 when Running, 0 only when the node
# asks for a login or has no state at all (never joined, or its key lost).
# Stopped, a machine awaiting approval, a backend still waking, or a status
# that cannot be read is "could not tell", never "had not joined": a swap
# then holds the new image to rejoining before the old one is let go.
joined_state() {
  local status backend
  if ! status=$(docker exec jeeves tailscale status --json 2>/dev/null); then echo unknown; return; fi
  # Read whole and the first answer kept by expansion: a pipe into head (or
  # grep -q) may leave its writer early, and SIGPIPE under pipefail would end
  # the boot without a word.
  backend=$(sed -n 's/.*"BackendState": *"\([A-Za-z]*\)".*/\1/p' <<<"$status")
  backend=${backend%%$'\n'*}
  case "$backend" in
    Running) echo 1 ;;
    NeedsLogin|NoState) echo 0 ;;
    *) echo unknown ;;
  esac
}
joined() { [ "$(joined_state)" = 1 ]; }

# Whether `tailscale serve` carries his door over the tailnet. Joined is not
# enough, since the daemon carries on on loopback alone when serve cannot be
# set up, and his owner reaches him only through it: the root handler of his
# own HTTPS site (his node's name, or his named service's, at :443) must proxy
# to his own port on loopback, as the daemon's own `serveCarries` asks. A
# handler on another site, path or port leaves his owner unserved. Unknown
# when either status cannot be read.
served_state() {
  local serve self answer
  if ! serve=$(docker exec jeeves tailscale serve status --json 2>/dev/null); then echo unknown; return; fi
  if ! self=$(docker exec jeeves tailscale status --json 2>/dev/null); then echo unknown; return; fi
  answer=$(docker exec jeeves node -e "$DOOR_PROBE" /var/lib/jeeves/household/config/jeeves.yaml serves "$serve" "$self" 2>/dev/null) || answer=unknown
  case "$answer" in 0|1) echo "$answer" ;; *) echo unknown ;; esac
}
serving() { [ "$(served_state)" = 1 ]; }

# What a boot does, from four facts (1 or 0): he is here (his container),
# he has joined the tailnet, a newer image of his tag is here than the one he
# runs, the image could be fetched. A later boot that cannot fetch carries on
# with what he has; only a first boot without an image must stop.
boot_plan() { # here joined fresh pulled
  if [ "$1" = 0 ]; then
    if [ "$4" = 1 ]; then echo run; else echo stop; fi
  elif [ "$3" = 1 ]; then echo recreate
  elif [ "$2" = 0 ]; then echo rejoin
  else echo keep
  fi
}

# H49: his container is told the bucket, and where the host's word on it lies,
# only when it is made. A bucket named, changed or put away since remakes him,
# or the Setup row would speak of the old one; a container that cannot be read
# is not taken for one already told.
bucket_moved() { # container-env bucket-now
  told=$(printf '%s\n' "$1" | sed -n 's/^JEEVES_BACKUP_BUCKET=//p')
  if [ "$told" != "$2" ]; then echo 1
  elif [ -n "$2" ] && ! grep -q '^JEEVES_BUCKET_WORD=' <<<"$1"; then echo 1
  else echo 0
  fi
}

# Whether the address of the pass service his container was made with (in its
# environment) is not the one now given: a machine installed on the GitHub road and
# converted to the licence's, or one whose address was changed, is then remade, even
# when the image is the very same one, so that he is started with the address the
# updater will use. Household and tailnet identity are kept, as for the bucket.
pass_moved() { # container-env address-now
  told=$(printf '%s\n' "$1" | sed -n 's/^JEEVES_PASS_URL=//p')
  if [ "$told" != "$2" ]; then echo 1; else echo 0; fi
}

HERE=0
if command -v docker >/dev/null 2>&1 && docker inspect jeeves >/dev/null 2>&1; then
  HERE=1
  docker start jeeves >/dev/null 2>&1 || true
  say "Jeeves is here already; looking for a newer Jeeves of his tag."
else
  say "Preparing the machine."

  # A cushion for heavy days on a small machine (he needs about 300 MB, peaks higher on a first deep read).
  mem_kb=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
  swaps=$(swapon --show 2>/dev/null || true)
  if [ "$mem_kb" -lt 2500000 ] && ! grep -q /swapfile <<<"$swaps"; then
    fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi

  export DEBIAN_FRONTEND=noninteractive
  apt-get update -q
  apt-get install -y -q python3 curl ca-certificates iptables openssl
  # A machine that already has Docker (some images ship it) keeps its own.
  command -v docker >/dev/null 2>&1 || apt-get install -y -q docker.io
  systemctl enable --now docker
fi

raise_wall
raise_console
raise_bucket_copy
raise_every_boot "$0"
raise_updater

# The secrets, wherever this cloud keeps them.
gcp_secret() {
  python3 - "$1" <<'PY'
import base64, json, sys, urllib.request
md = "http://metadata.google.internal/computeMetadata/v1/"
def get(path):
    req = urllib.request.Request(md + path, headers={"Metadata-Flavor": "Google"})
    return urllib.request.urlopen(req, timeout=10).read().decode()
token = json.loads(get("instance/service-accounts/default/token"))["access_token"]
project = get("project/project-id")
url = f"https://secretmanager.googleapis.com/v1/projects/{project}/secrets/{sys.argv[1]}/versions/latest:access"
req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
payload = json.loads(urllib.request.urlopen(req, timeout=10).read())["payload"]["data"]
sys.stdout.write(base64.b64decode(payload).decode())
PY
}
# The Lightsail lodgings: name and ports as the template made them, region
# and public address read live from the instance metadata service (IMDSv2),
# which only the host may reach. Any of it unreadable: no lodgings at all.
raise_aws_lodgings_script() {
  cat > /usr/local/lib/jeeves-lodgings <<'PY'
#!/usr/bin/env python3
import json, os, re, sys, tempfile, urllib.error, urllib.request
from datetime import datetime, timezone

MD = "http://169.254.169.254/latest/"

class Unreadable(Exception):
    pass

def read(req, what, absent_ok=False):
    try:
        return urllib.request.urlopen(req, timeout=10).read().decode()
    except urllib.error.HTTPError as e:
        if absent_ok and e.code == 404:
            return None
        raise Unreadable(f"could not read its {what} (HTTP {e.code})") from None
    except Exception:
        raise Unreadable(f"could not read its {what}") from None

def main():
    # A claim from an earlier boot is never left standing beside a failure.
    try:
        os.remove(sys.argv[1])
    except FileNotFoundError:
        pass
    machine = os.environ.get("JEEVES_MACHINE", "").strip()
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,62}", machine):
        raise Unreadable("could not tell its name (not given by the template)")
    given = os.environ.get("JEEVES_PORTS_AS_MADE", "").strip()
    # The template always opens one port at least (the console's SSH), so
    # an empty list is one never given, not a firewall with nothing open.
    if not re.fullmatch(r"[0-9]+(?:,[0-9]+)*", given):
        raise Unreadable("could not read the ports it was made with")
    ports = sorted({int(p) for p in given.split(",")})
    if any(p < 1 or p > 65535 for p in ports):
        raise Unreadable("could not read the ports it was made with")
    put = urllib.request.Request(MD + "api/token", method="PUT", headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"})
    token = read(put, "metadata token")
    if not token or not token.strip():
        raise Unreadable("could not read its metadata token (missing)")
    def metadata(path, what, absent_ok=False):
        req = urllib.request.Request(MD + "meta-data/" + path, headers={"X-aws-ec2-metadata-token": token.strip()})
        value = read(req, what, absent_ok)
        return value.strip() if value is not None else None
    region = metadata("placement/region", "region")
    if not region:
        raise Unreadable("could not read its region (missing)")
    # An IPv6 address of any kind is taken for a public one: overstating is a
    # caution, understating a false comfort.
    public = bool(metadata("public-ipv4", "public address", True)) or bool(metadata("ipv6", "IPv6 address", True))
    word = {"provider": "aws", "machine": machine, "region": region, "publicAddress": public,
            "openPorts": ports, "portsAsMade": True, "keys": "boot-data",
            "checkedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    directory = os.path.dirname(sys.argv[1])
    fd, temporary = tempfile.mkstemp(prefix=".lodgings-", dir=directory)
    try:
        with os.fdopen(fd, "w") as output:
            json.dump(word, output)
        owner = os.stat(directory)
        os.chmod(temporary, 0o644)
        os.chown(temporary, owner.st_uid, owner.st_gid)
        os.replace(temporary, sys.argv[1])
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)

try:
    main()
except Unreadable as e:
    print(e)
except Exception as e:
    print(f"could not leave its lodgings ({type(e).__name__})")
PY
}
# The machine writes down its own lodgings for the Where I live page, sir:
# only what it can read of itself, and nothing at all when any of it cannot
# be read, so a fact never checked is never shown as safe. On Google Cloud
# (keys in Secret Manager) it reads its firewall live. On AWS Lightsail
# (JEEVES_LODGINGS_PROVIDER=aws, keys in the boot data) it has no leave to
# read its firewall and is given no AWS key for it (#1833): it writes the
# ports the template opened when it made the machine (JEEVES_PORTS_AS_MADE),
# marked portsAsMade, which the page keeps amber. Never stops a boot. It
# looks again each quarter hour (jeeves-lodgings.timer) and writes when it
# looked, so an address given after boot is seen within the hour; a reading
# he finds older than that he will not draw as safe.
raise_lodgings() {
  rm -f "$HANDOFF/lodgings.json"
  local provider=none
  if [ "${JEEVES_SECRETS:-inline}" = gcp ]; then provider=gcp
  elif [ "${JEEVES_LODGINGS_PROVIDER:-}" = aws ]; then provider=aws
  fi
  if [ "$provider" = none ]; then
    if [ -f /etc/systemd/system/jeeves-lodgings.timer ]; then
      systemctl disable --now jeeves-lodgings.timer >/dev/null 2>&1 || true
      rm -f /etc/systemd/system/jeeves-lodgings.timer /etc/systemd/system/jeeves-lodgings.service /usr/local/lib/jeeves-lodgings
    fi
    return 0
  fi
  if [ "$provider" = aws ]; then raise_aws_lodgings_script; else
  cat > /usr/local/lib/jeeves-lodgings <<'PY'
#!/usr/bin/env python3
import json, os, re, sys, tempfile, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timezone

MD = "http://metadata.google.internal/computeMetadata/v1/"

class Unreadable(Exception):
    pass

def read(req, what):
    try:
        return urllib.request.urlopen(req, timeout=10).read().decode()
    except urllib.error.HTTPError as e:
        raise Unreadable(f"could not read its {what} (HTTP {e.code})") from None
    except Exception:
        raise Unreadable(f"could not read its {what}") from None

def metadata(path, what, structured=False):
    req = urllib.request.Request(MD + path, headers={"Metadata-Flavor": "Google"})
    value = read(req, what)
    if structured:
        try:
            return json.loads(value)
        except (ValueError, TypeError):
            raise Unreadable(f"could not read its {what} (malformed JSON)") from None
    if not value.strip():
        raise Unreadable(f"could not read its {what} (missing)")
    return value.strip()

def network_name(value):
    if not isinstance(value, str):
        return None
    match = re.search(r"(?:^|/)networks/([^/]+)$", value)
    return match.group(1) if match else None

def ports_for(entry):
    if not isinstance(entry, dict):
        raise Unreadable("could not read its firewall (malformed rule)")
    protocol = entry.get("IPProtocol")
    if not isinstance(protocol, str) or not (protocol in ("tcp", "udp", "sctp", "all") or protocol.isdecimal()):
        return set()
    ranges = entry.get("ports")
    if not isinstance(ranges, list) or not ranges:
        raise Unreadable("could not name its ports: a firewall rule allows every port")
    found = set()
    for value in ranges:
        if not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:-[0-9]+)?", value):
            raise Unreadable("could not read its firewall (malformed port)")
        bounds = [int(part) for part in value.split("-")]
        first, last = (bounds[0], bounds[-1])
        if first < 1 or last > 65535 or last < first:
            raise Unreadable("could not read its firewall (malformed port)")
        if last - first + 1 > 1024:
            raise Unreadable("could not name its ports: a firewall range is too wide")
        found.update(range(first, last + 1))
    return found

def main():
    # A claim from an earlier boot is never left standing beside a failure.
    try:
        os.remove(sys.argv[1])
    except FileNotFoundError:
        pass
    machine = metadata("instance/name", "machine name")
    zone = metadata("instance/zone", "zone").rsplit("/", 1)[-1]
    if not zone:
        raise Unreadable("could not read its zone (missing)")
    project = metadata("project/project-id", "project")
    interfaces = metadata("instance/network-interfaces/?recursive=true", "network interfaces", True)
    tags = metadata("instance/tags", "tags", True)
    email = metadata("instance/service-accounts/default/email", "service account")
    token_data = metadata("instance/service-accounts/default/token", "token", True)
    if not isinstance(interfaces, list) or not interfaces or not isinstance(interfaces[0], dict):
        raise Unreadable("could not read its network interfaces (malformed JSON)")
    if not isinstance(tags, list) or not all(isinstance(tag, str) for tag in tags):
        raise Unreadable("could not read its tags (malformed JSON)")
    if not isinstance(token_data, dict) or not isinstance(token_data.get("access_token"), str) or not token_data["access_token"]:
        raise Unreadable("could not read its token (malformed JSON)")
    # Every network the machine stands on, so a rule on a second one is never missed.
    networks = {network_name(i.get("network")) for i in interfaces if isinstance(i, dict)}
    if not networks or None in networks:
        raise Unreadable("could not read its network interfaces (missing network)")
    public = False
    for interface in interfaces:
        if not isinstance(interface, dict):
            raise Unreadable("could not read its network interfaces (malformed JSON)")
        access = interface.get("accessConfigs", [])
        if not isinstance(access, list):
            raise Unreadable("could not read its network interfaces (malformed JSON)")
        # The metadata service names IPv6 as ipv6s (and ipv6), not as the
        # API's ipv6AccessConfigs; any IPv6 address at all is taken for a
        # public one, since overstating is a caution and understating a
        # false comfort.
        for key in ("ipv6s", "ipv6", "ipv6AccessConfigs"):
            value = interface.get(key)
            if value in (None, "", []):
                continue
            if not isinstance(value, (list, str)):
                raise Unreadable("could not read its network interfaces (malformed JSON)")
            public = True
        public |= any(isinstance(config, dict) and config.get("externalIp") for config in access)
    headers = {"Authorization": f"Bearer {token_data['access_token']}"}
    # The firewall as Google applies it to each of his interfaces: the
    # network's own rules and every firewall policy above them (the
    # organisation's, the folder's, the network's), so a port opened by a
    # policy is never missed and "no open port" is said only when it is so.
    found = set()
    for index, interface in enumerate(interfaces):
        nic = interface.get("name") or f"nic{index}"
        url = (f"https://compute.googleapis.com/compute/v1/projects/{urllib.parse.quote(project, safe='')}"
               f"/zones/{urllib.parse.quote(zone, safe='')}/instances/{urllib.parse.quote(machine, safe='')}"
               f"/getEffectiveFirewalls?networkInterface={urllib.parse.quote(str(nic), safe='')}")
        req = urllib.request.Request(url, headers=headers)
        try:
            response = json.loads(read(req, "firewall"))
        except ValueError:
            raise Unreadable("could not read its firewall (malformed JSON)") from None
        if not isinstance(response, dict):
            raise Unreadable("could not read its firewall (malformed JSON)")
        rules = response.get("firewalls", [])
        policies = response.get("firewallPolicys", [])
        if not isinstance(rules, list) or not isinstance(policies, list):
            raise Unreadable("could not read its firewall (malformed JSON)")
        for rule in rules:
            if not isinstance(rule, dict):
                raise Unreadable("could not read its firewall (malformed rule)")
            if rule.get("direction", "INGRESS") != "INGRESS" or rule.get("disabled") is True or network_name(rule.get("network")) not in networks:
                continue
            target_tags = rule.get("targetTags", [])
            target_accounts = rule.get("targetServiceAccounts", [])
            if not isinstance(target_tags, list) or not isinstance(target_accounts, list):
                raise Unreadable("could not read its firewall (malformed targets)")
            if (target_tags or target_accounts) and not (set(target_tags) & set(tags) or email in target_accounts):
                continue
            allowed = rule.get("allowed", [])
            if not isinstance(allowed, list):
                raise Unreadable("could not read its firewall (malformed rule)")
            for entry in allowed:
                found.update(ports_for(entry))
        # A policy's allow is counted whatever it targets: overstating an
        # open port is a caution, understating one would be a false comfort.
        for policy in policies:
            if not isinstance(policy, dict) or not isinstance(policy.get("rules", []), list):
                raise Unreadable("could not read its firewall (malformed policy)")
            for rule in policy.get("rules", []):
                if not isinstance(rule, dict):
                    raise Unreadable("could not read its firewall (malformed policy)")
                if rule.get("direction", "INGRESS") != "INGRESS" or rule.get("disabled") is True or rule.get("action") != "allow":
                    continue
                configs = (rule.get("match") or {}).get("layer4Configs", [])
                if not isinstance(configs, list) or not configs:
                    raise Unreadable("could not name its ports: a firewall policy allows every port")
                for config in configs:
                    if not isinstance(config, dict):
                        raise Unreadable("could not read its firewall (malformed policy)")
                    found.update(ports_for({"IPProtocol": config.get("ipProtocol"), "ports": config.get("ports")}))
    word = {"provider": "gcp", "machine": machine, "zone": zone, "project": project,
            "publicAddress": bool(public), "openPorts": sorted(found), "keys": "secret-manager",
            "checkedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
    directory = os.path.dirname(sys.argv[1])
    fd, temporary = tempfile.mkstemp(prefix=".lodgings-", dir=directory)
    try:
        with os.fdopen(fd, "w") as output:
            json.dump(word, output)
        owner = os.stat(directory)
        os.chmod(temporary, 0o644)
        os.chown(temporary, owner.st_uid, owner.st_gid)
        os.replace(temporary, sys.argv[1])
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)

try:
    main()
except Unreadable as e:
    print(e)
except Exception as e:
    print(f"could not leave its lodgings ({type(e).__name__})")
PY
  fi
  chmod 755 /usr/local/lib/jeeves-lodgings
  JEEVES_MACHINE="${JEEVES_MACHINE:-}" JEEVES_PORTS_AS_MADE="${JEEVES_PORTS_AS_MADE:-}" \
    python3 /usr/local/lib/jeeves-lodgings "$HANDOFF/lodgings.json"
  cat > /etc/systemd/system/jeeves-lodgings.service <<UNIT
[Unit]
Description=Write down his lodgings afresh for the Where I live page

[Service]
Type=oneshot
TimeoutStartSec=2min
Environment="JEEVES_MACHINE=${JEEVES_MACHINE:-}" "JEEVES_PORTS_AS_MADE=${JEEVES_PORTS_AS_MADE:-}"
ExecStart=/usr/bin/python3 /usr/local/lib/jeeves-lodgings $HANDOFF/lodgings.json
UNIT
  cat > /etc/systemd/system/jeeves-lodgings.timer <<'UNIT'
[Unit]
Description=Look at his lodgings again each quarter hour

[Timer]
OnBootSec=15min
OnUnitActiveSec=15min

[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload || true
  systemctl enable --now jeeves-lodgings.timer >/dev/null 2>&1 || say "His lodgings were looked at once, at boot; the Where I live page will say it could not tell within the hour."
}
case "${JEEVES_SECRETS:-inline}" in
  gcp)
    TS_AUTHKEY=$(gcp_secret "${JEEVES_TS_SECRET:?}")
    GHCR_TOKEN=""
    if [ -n "${JEEVES_GHCR_SECRET:-}" ]; then GHCR_TOKEN=$(gcp_secret "$JEEVES_GHCR_SECRET"); fi
    LICENCE=""
    if [ -n "${JEEVES_LICENCE_SECRET:-}" ]; then LICENCE=$(gcp_secret "$JEEVES_LICENCE_SECRET"); fi
    ;;
  inline) LICENCE=${JEEVES_LICENCE:-} ;;
  *) say "JEEVES_SECRETS must be inline or gcp."; exit 1 ;;
esac
unset JEEVES_LICENCE
: "${TS_AUTHKEY:?a Tailscale auth key is needed for him to join your tailnet}"

mkdir -p "$HOUSE" "$BACKUPS" "$HANDOFF"
chown "$UID_JEEVES:$UID_JEEVES" "$HOUSE" "$BACKUPS" "$HANDOFF"
chmod 700 "$HOUSE" "$BACKUPS" "$HANDOFF"
raise_lodgings || true

# #2302 · the service's address the household's own installer named (the first
# fetch below uses it), which his container is started with at every boot and
# by the updater's run seam, so he asks the same service for his newer versions
# after a restart, a reboot and an update swap. Nothing for the built-in address:
# the daemon has that of his own, and a change of it is followed.
PASS_ADDR=$(/usr/local/lib/jeeves-update pass-address "${JEEVES_PASS_URL:-}" 2>/dev/null || true)

# H46 · the buyer's licence goes into config/licence (0600) before he first
# runs. One already there is never overwritten (the owner may have given a
# newer). Never echoed; let go at once. Written as him, not root, refusing
# links: the folder is his container's to shape (#2447).
place_licence() {
  [ -n "$LICENCE" ] || return 0
  local said
  said=$(printf '%s' "$LICENCE" | setpriv --reuid="$UID_JEEVES" --regid="$UID_JEEVES" --clear-groups sh -c '
    umask 077; h=$1/household; c=$h/config; f=$c/licence; g=$(tr -d "[:space:]")
    for p in "$h" "$c" "$f" "$f.new"; do [ -L "$p" ] && { echo link; exit; }; done
    if [ -s "$f" ]; then [ "$(head -c 65536 "$f" | tr -d "[:space:]")" = "$g" ] && echo same || echo other; exit; fi
    mkdir -p "$c" && printf "%s\n" "$g" > "$f.new" && mv -f "$f.new" "$f" && echo placed' sh "$HOUSE" 2>/dev/null)
  LICENCE=""
  case "$said" in
    same) say "His licence is in his household already." ;;
    other) say "A different licence is already in his household; it is left as it is, and it is the one he asks with." ;;
    placed) say "His licence is in his household." ;;
    link) say "A link stands where his licence goes, so it was not written; give it from the phone." ;;
    *) say "His licence could not be written into his household; give it from the phone." ;;
  esac
}
place_licence
# The key is handed over as a file only he can read, and taken away once spent.
# One who has joined already ignores it: his identity is on the disk.
( umask 077 && printf '%s' "$TS_AUTHKEY" > "$HANDOFF/tskey" )
chown "$UID_JEEVES:$UID_JEEVES" "$HANDOFF/tskey"
chmod 400 "$HANDOFF/tskey"
unset TS_AUTHKEY

# A private image is pulled with a read-only token; root alone keeps it.
if [ -n "${GHCR_TOKEN:-}" ]; then
  printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u "${GHCR_USER:-jeeves}" --password-stdin >/dev/null || true
fi
unset GHCR_TOKEN

# H54: once the updater has taken a release up by his own decision, that
# release, pinned by its digest, is his: the tag this machine was first given
# never undoes it. It is on this machine already (its pass long spent), so it
# is not fetched; one that is not here, or a pin not understood, is passed
# over for the tag.
pinned_release() { # the updater's pin
  [[ "$1" =~ ^[a-z0-9][a-z0-9.-]*(/[a-z0-9._-]+)+@sha256:[0-9a-f]{64}$ ]] && docker image inspect "$1" >/dev/null 2>&1
}
PINNED=$(head -n 1 /var/lib/jeeves-update/pinned 2>/dev/null || true)
if [ -n "$PINNED" ] && pinned_release "$PINNED"; then
  JEEVES_IMAGE=$PINNED
  say "Jeeves runs the release his updater took up ($JEEVES_IMAGE)."
  PULLED=1
else
  if [ "${JEEVES_IMAGE_SOURCE:-ghcr}" = licence ]; then
    # H46 · the buyer's licence is all this machine was given: it asks the pass
    # service for the image with it (jeeves-update first-fetch: the request is
    # made and signed here, with the licence's own key, which goes nowhere),
    # pulls the newest release and pins it by its digest; and from then on the
    # updater keeps him current, from the pin, as for any machine on the licensed road.
    say "Fetching Jeeves with his licence."
    PULLED=0
    FIRST=$(mktemp /run/jeeves-first.XXXXXX)
    for attempt in 1 2 3; do
      if /usr/local/lib/jeeves-update first-fetch "$HOUSE/household/config/licence" "$FIRST" "${JEEVES_PASS_URL:-}"; then
        PINNED=$(sed -n 2p "$FIRST")
        if pinned_release "$PINNED"; then
          JEEVES_IMAGE=$PINNED
          PULLED=1
          install -d -m 700 /var/lib/jeeves-update
          ( umask 077 && printf '%s\n' "$PINNED" > /var/lib/jeeves-update/pinned.new ) && mv -f /var/lib/jeeves-update/pinned.new /var/lib/jeeves-update/pinned
          break
        fi
      fi
      # What no second try mends is not tried again; what may is, for a few minutes.
      case "$(head -n 1 "$FIRST" 2>/dev/null)" in
        unreachable|unavailable|pull-failed|pass-lapsed|login|too-many|clock|signature|replayed) ;;
        *) break ;;
      esac
      [ "$HERE" = 1 ] && [ "$attempt" -ge 2 ] && break
      [ "$attempt" = 3 ] || sleep $((attempt * 20))
    done
    rm -f "$FIRST"
  else
    # The newest Jeeves of his tag, at every boot.
    say "Fetching Jeeves ($JEEVES_IMAGE)."
    PULLED=0
    for attempt in 1 2 3 4 5; do
      if docker pull -q "$JEEVES_IMAGE" >/dev/null; then PULLED=1; break; fi
      # A machine that has him already need not wait long on a registry that will not answer.
      [ "$HERE" = 1 ] && [ "$attempt" -ge 2 ] && break
      [ "$attempt" = 5 ] || sleep $((attempt * 10))
    done
  fi
fi

# Whether the Jeeves just started answers at his door, asked from inside the
# container on his own loopback with the household's own key, as his owner's
# phone would ask: only a proper answer (200) is a daemon on duty. A refusal,
# a fault, silence, or a key that cannot be read is "could not tell", and that
# is never "working" (#1593). The key is read inside the container by the
# probe itself; it never reaches a command line, the console or the log, and
# serves for this knock alone. Four seconds at most, so a door that takes the
# knock and never replies cannot hold the boot. His door is the port his
# household names (`api_port`), 4820 when it names none; the key lies beside
# his config, in the household (`api-token`).
DOOR_PROBE="const fs = require('fs'); let port = 4820;
try { const m = /^[ \t]*([\"']?)api_port\1[ \t]*:[ \t]*([\"']?)([0-9]+)\2[ \t]*(#.*)?$/m.exec(fs.readFileSync(process.argv[1], 'utf8')); if (m) port = Number(m[3]); } catch {}
if (process.argv[2] === 'serves') {
  let service = '';
  try { const m = /^[ \t]*([\"']?)tailscale_service\1[ \t]*:[ \t]*([\"']?)(?:svc:)?([A-Za-z0-9-]+)\2[ \t]*(#.*)?$/m.exec(fs.readFileSync(process.argv[1], 'utf8')); if (m) service = m[3]; } catch {}
  let serve, self;
  try { serve = JSON.parse(process.argv[3]); self = JSON.parse(process.argv[4]); } catch { console.log('unknown'); process.exit(0); }
  const suffix = String(self.MagicDNSSuffix || '').replace(/[.]$/, '');
  const address = service ? (suffix ? service + '.' + suffix : '') : String((self.Self || {}).DNSName || '').replace(/[.]$/, '');
  if (!address) { console.log('unknown'); process.exit(0); }
  const web = service ? ((serve.Services || {})['svc:' + service] || {}).Web : serve.Web;
  let carried = 0;
  try { const u = new URL((((web || {})[address + ':443'] || {}).Handlers || {})['/'].Proxy); if (address && u.protocol === 'http:' && (u.hostname === '127.0.0.1' || u.hostname === 'localhost') && u.port === String(port)) carried = 1; } catch {}
  console.log(carried); process.exit(0);
}
let token = '';
try { token = fs.readFileSync(require('path').join(require('path').dirname(process.argv[1]), '..', 'api-token'), 'utf8').trim(); } catch {}
if (!token) process.exit(1);
fetch('http://127.0.0.1:' + port + '/status', { headers: { authorization: 'Bearer ' + token }, signal: AbortSignal.timeout(4000) }).then((r) => process.exit(r.status === 200 ? 0 : 1), () => process.exit(1));"
FRESH=0
MOVED=0
JOINED=0
SERVED=0
if [ "$HERE" = 1 ]; then
  newest=$(docker image inspect -f '{{.Id}}' "$JEEVES_IMAGE" 2>/dev/null || true)
  RUNNING=$(docker inspect -f '{{.Image}}' jeeves 2>/dev/null || true)
  if [ -n "$newest" ] && [ "$newest" != "$RUNNING" ]; then FRESH=1; fi
  envs=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' jeeves 2>/dev/null || true)
  MOVED=$(bucket_moved "$envs" "${JEEVES_BACKUP_BUCKET:-}")
  if [ "$(pass_moved "$envs" "$PASS_ADDR")" = 1 ]; then MOVED=1; FRESH=1; fi
  if [ "$MOVED" = 1 ]; then FRESH=1; fi
  for _ in $(seq 1 12); do
    JOINED=$(joined_state)
    [ "$JOINED" = 1 ] && break
    sleep 5
  done
  # Whether his door was carried over the tailnet before anything changes:
  # a new image is then held to carrying it too. One never joined had none.
  [ "$JOINED" = 0 ] || SERVED=$(served_state)
fi

run_him() { # image
  docker run -d --name jeeves --restart unless-stopped --hostname "$TS_HOSTNAME" \
    -e JEEVES_TAILSCALE=1 \
    -e JEEVES_API_BIND=tailscale \
    -e JEEVES_BACKUP_DESTINATION=/backups \
    -e JEEVES_BACKUP_BUCKET="${JEEVES_BACKUP_BUCKET:-}" \
    -e JEEVES_BUCKET_WORD=/handoff/bucket-copy.json \
    -e JEEVES_LODGINGS=/handoff/lodgings.json \
    -e JEEVES_KEPT_ALIVE=1 \
    -e TS_HOSTNAME="$TS_HOSTNAME" \
    -e TS_AUTHKEY_FILE=/handoff/tskey \
    -e TZ="$JEEVES_TZ" \
    ${PASS_ADDR:+-e "JEEVES_PASS_URL=$PASS_ADDR"} \
    -v "$HOUSE:/var/lib/jeeves" \
    -v "$BACKUPS:/backups" \
    -v "$HANDOFF:/handoff:ro" \
    --log-opt max-size=10m --log-opt max-file=3 \
    "$1" >/dev/null
}

# H54: how he is run here, laid down for the updater, so that a release it
# takes up runs exactly as this boot runs him: one way to run him, not two.
# The settings are this boot's own (no secret among them: the key is a file
# in the handoff), renewed at every boot.
raise_run_seam() {
  local temporary
  temporary=$(mktemp /usr/local/lib/.jeeves-run.XXXXXX) || return 0
  {
    echo '#!/bin/bash'
    echo '# Laid by the boot at every boot (raise_run_seam): he is run on the image named, as the boot runs him.'
    echo 'set -eu'
    printf 'TS_HOSTNAME=%q JEEVES_TZ=%q JEEVES_BACKUP_BUCKET=%q HOUSE=%q BACKUPS=%q HANDOFF=%q PASS_ADDR=%q\n' \
      "$TS_HOSTNAME" "$JEEVES_TZ" "${JEEVES_BACKUP_BUCKET:-}" "$HOUSE" "$BACKUPS" "$HANDOFF" "${PASS_ADDR:-}"
    declare -f run_him
    echo 'run_him "$1"'
  } > "$temporary" && chmod 700 "$temporary" && mv -f "$temporary" /usr/local/lib/jeeves-run || rm -f "$temporary"
}
[ ! -x /usr/local/lib/jeeves-update ] || raise_run_seam

answering() {
  docker exec jeeves node -e "$DOOR_PROBE" /var/lib/jeeves/household/config/jeeves.yaml >/dev/null 2>&1
}

# Whether his backup key lies on this machine's disk, whatever the image he
# runs says of it: an older image reads a key it cannot open as "not armed",
# and that must never let the swap go on without an archive.
key_on_disk() {
  [ -e "$HOUSE/household/.secrets/com.jeeves.backup.household" ]
}

# Whether Jeeves is well: at his door, on the tailnet unless we know he had
# not joined before, and his door carried over it by serve unless we know it
# was not before (a host whose serve never worked is not rolled back for it
# at every boot). An unanswered old status must not prove the new one
# reachable to his owner.
well() {
  answering || return 1
  [ "$JOINED" = 0 ] && return 0
  joined || return 1
  [ "$SERVED" = 0 ] && return 0
  serving
}

clock_now() { date +%s; }

# Give each Jeeves three minutes from his start, including the time a slow
# knock takes. Three good answers running show he has settled at his post.
wait_until_well() {
  local deadline steady=0
  deadline=$(( $(clock_now) + 180 ))
  while [ "$(clock_now)" -lt "$deadline" ]; do
    if well; then steady=$((steady + 1)); else steady=0; fi
    [ "$steady" -lt 3 ] || return 0
    [ "$(clock_now)" -lt "$deadline" ] || break
    sleep 5
  done
  return 1
}

# What the swap does about the archive taken before it, from the one word
# safety_archive answered: on, if one was taken or his backups are not armed
# (there is nothing to take); held, on anything else, and "could not tell"
# is never read as "nothing to take" (H48).
archive_verdict() { # taken|unarmed|failed
  case "$1" in
    taken|unarmed) echo swap ;;
    *) echo hold ;;
  esac
}

# A safety archive of the household, taken with the image he runs now, before
# a newer one is let near him. He is stopped first, so the archive is exactly
# what the new one will first see, and so this works even if he is crash-looping.
# Its answer, in ARCHIVE_OUTCOME: taken, unarmed (his backups are not armed) or failed. It
# never ends the boot; ARCHIVE_AT is where it lies on this machine, when one
# was taken. A Jeeves that will not stop is not archived under him: held.
ARCHIVE_AT=""
ARCHIVE_OUTCOME=""
safety_archive() {
  local armed="" out="" at="" one_off=()
  if ! docker stop jeeves >/dev/null; then ARCHIVE_OUTCOME=failed; return 0; fi
  one_off=(docker run --rm --network none -e JEEVES_BACKUP_DESTINATION=/backups
    -v "$HOUSE:/var/lib/jeeves" -v "$BACKUPS:/backups" "$RUNNING" node /opt/jeeves/dist/backup-cli.js)
  # Their own words on a refusal go to the boot's log (stderr), where the
  # console's remedy sends the reader; a one-off container leaves no docker logs.
  if ! armed=$(timeout 120 "${one_off[@]}" status); then ARCHIVE_OUTCOME=failed; return 0; fi
  if grep -q '^Armed: no' <<<"$armed"; then
    # "No" from a key that is there is "could not tell": held, never unarmed.
    if key_on_disk; then ARCHIVE_OUTCOME=failed; else ARCHIVE_OUTCOME=unarmed; fi
    return 0
  fi
  if ! grep -q '^Armed: yes' <<<"$armed"; then ARCHIVE_OUTCOME=failed; return 0; fi
  # Past the archive helper's own fifteen minutes, so a large household is
  # judged by the helper's deadline, not cut short by this one.
  if out=$(timeout 1000 "${one_off[@]}" snapshot); then
    # His path inside the container, told as it lies on this machine.
    at=$(sed -n 's/^Snapshot taken: .* at \(.*\)$/\1/p' <<<"$out")
    at=${at%%$'\n'*}
    case "$at" in
      /backups/*) ARCHIVE_AT="$BACKUPS/${at#/backups/}" ;;
      /var/lib/jeeves/*) ARCHIVE_AT="$HOUSE/${at#/var/lib/jeeves/}" ;;
      *) ARCHIVE_AT="$at" ;;
    esac
    ARCHIVE_OUTCOME=taken
  else
    ARCHIVE_OUTCOME=failed
  fi
}

# A newer image of his tag is taken up, and undone if it does not come up.
# The one he ran is kept by name until the new one is well, so a prune cannot
# take it, and let go once it is. A rolled-back host tries the newer one again
# at its next boot (on GCP, every boot), which is how a mended image reaches him.
#
# A swap is begun only once there is a way back: the archive taken (or none
# to take), and the image he runs kept by name. Short of either, he is put
# back on duty as he was (hold_on_old) and the next boot tries again.

# How the swap went is left as one small word in the handoff, which his
# container reads read-only, so the owner's phone can be told whether the new
# Jeeves was taken up, put back, or held off. It says what happened and why in
# a few fixed words and names no image. It is written whole and then renamed,
# and a failure to write it never stops the boot.
leave_swap_word() { # outcome [why]
  (
    why=null
    [ -z "${2:-}" ] || why="\"$2\""
    temporary=$(mktemp "$HANDOFF/.swap.XXXXXX") || return 1
    printf '{"v":1,"at":"%s","outcome":"%s","why":%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$why" > "$temporary" || { rm -f "$temporary"; return 1; }
    chmod 644 "$temporary"
    if [ -n "${UID_JEEVES:-}" ]; then chown "$UID_JEEVES:$UID_JEEVES" "$temporary" 2>/dev/null || true; fi
    mv -f "$temporary" "$HANDOFF/swap.json" || { rm -f "$temporary"; return 1; }
  ) 2>/dev/null || true
}

# He is started again on the Jeeves he runs, stopped for the archive, and the
# reason the update waits is said. One who will not start again is said so,
# and the boot stops rather than call him on duty.
hold_on_old() { # message why
  leave_swap_word held "$2"
  # The owner's ask does not restart the machine for this image again; a boot tries it (raise_updater).
  if [ -d /var/lib/jeeves-update ]; then printf '%s\n' "$newest" > /var/lib/jeeves-update/failed || true; fi
  if ! docker start jeeves >/dev/null 2>&1; then
    say "$1 But the Jeeves he runs would not start again. From a terminal here: sudo docker logs jeeves"
    exit 1
  fi
  say "$1"
}

take_up_newer() {
  local outcome kept=""
  # Before anything is touched, his household is archived with the image that
  # kept it. Held back if backups are armed and the archive cannot be taken.
  # (Not run in a $(...), which would keep ARCHIVE_AT from reaching here.)
  safety_archive
  outcome=$ARCHIVE_OUTCOME
  case $(archive_verdict "$outcome") in
    swap)
      if [ "$outcome" = taken ]; then
        kept=" The archive taken before the update is ${ARCHIVE_AT:-in his archive folder}."
        say "A safety archive of the household is taken before the update: ${ARCHIVE_AT:-in his archive folder}."
      else
        say "His backups are not armed, so no archive could be taken before the update; the swap goes on."
      fi
      ;;
    *)
      hold_on_old "The archive before the update could not be taken, so he stays on the Jeeves he runs, and the next boot tries again. Why is in /var/log/jeeves-boot.log on this machine; once an archive is taken (Setup's backups row, Take it anyway… if it was held back), the next boot goes on." archive
      return 0
      ;;
  esac
  # Without the image he runs kept by name, a new one that fails would have
  # nothing to go back to: the update waits rather than risk it.
  if ! docker tag "$RUNNING" jeeves-daemon:previous >/dev/null 2>&1; then
    hold_on_old "The Jeeves he runs could not be kept to go back to, so he stays on it, and the next boot tries the update again. From a terminal here, if it goes on: sudo docker images" keep
    return 0
  fi
  # His container, stopped for the archive, must go before the new one can
  # take his name; if it will not, he is started again rather than left
  # stopped, and the next boot tries the update again.
  if ! docker rm -f jeeves >/dev/null; then
    hold_on_old "The Jeeves he runs could not be taken down for the update, so he stays on it, and the next boot tries again. From a terminal here, if it goes on: sudo docker ps -a" take-down
    return 0
  fi
  # A run that refuses is judged as one that never answered. One not yet
  # joined may spend half this allowance on the key before he himself starts.
  if run_him "$JEEVES_IMAGE" && wait_until_well; then
    # Said the moment he is well, before the tidying, so the word is not behind him.
    leave_swap_word taken
    docker rmi jeeves-daemon:previous >/dev/null 2>&1 || true
    rm -f /var/lib/jeeves-update/failed
    docker image prune -f >/dev/null 2>&1 || true
    return 0
  fi
  say "The new Jeeves did not come up within three minutes; the one he was is put back, his household and his place on your tailnet kept. The next boot tries the new one again.$kept"
  # The owner's ask does not restart the machine for this one again; a boot tries it (raise_updater).
  if [ -d /var/lib/jeeves-update ]; then printf '%s\n' "$newest" > /var/lib/jeeves-update/failed || true; fi
  docker rm -f jeeves >/dev/null 2>&1 || true
  if ! run_him jeeves-daemon:previous; then
    say "The one he was would not start again either. From a terminal here: sudo docker logs jeeves"
    exit 1
  fi
  if ! wait_until_well; then
    say "The one he was did not come up again either. From a terminal here: sudo docker logs jeeves"
    exit 1
  fi
  # Only once the one he was is back and well is he said to be put back.
  leave_swap_word put-back did-not-answer
}

# An unanswered tailnet status leaves him as he is until a new image can
# prove itself; restarting him on that uncertainty could cut off his owner.
PLAN=$(boot_plan "$HERE" "$JOINED" "$FRESH" "$PULLED")
case "$PLAN" in
  run) run_him "$JEEVES_IMAGE" ;;
  recreate)
    if [ "$MOVED" = 1 ] && [ "$newest" = "$RUNNING" ]; then
      # The same image, remade only to be told a new bucket or a new address for the pass service: nothing to roll back to.
      say "His settings have changed (the bucket for his archives, or the pass service's address); he is told of them, his household and his place on your tailnet kept."
      docker rm -f jeeves >/dev/null
      run_him "$JEEVES_IMAGE"
    else
      say "The Jeeves of his tag has changed; he takes it up, his household and his place on your tailnet kept."
      take_up_newer
    fi
    ;;
  rejoin)
    say "Jeeves is here but not yet on your tailnet; he tries again with the key now given."
    docker restart jeeves >/dev/null
    ;;
  keep) : ;;
  stop)
    if [ "${JEEVES_IMAGE_SOURCE:-ghcr}" = licence ]; then
      say "The image could not be fetched with his licence; the reason is given above. Once that is seen to, restart this machine, and he is fetched again."
    else
      say "The image could not be fetched. Check the image name and the pull token."
    fi
    exit 1
    ;;
esac
# A recreated container's console copier must follow the new one.
[ "$PLAN" = keep ] || systemctl restart jeeves-owner-console.service || true

# Whether Tailscale has refused his key since his container last started, in
# the join's own words in its log: a key spent, expired or unknown is an
# "invalid key", and a tag the key may not carry is "requested tags ...
# invalid or not permitted". Anything else (a slow tailnet, a network that
# will not answer) is not a refusal; a log that cannot be read is "could not
# tell", never "refused". Read by a here-string, not a pipe: GNU grep
# leaves at its first match even unasked when its output is /dev/null, and
# the writer's SIGPIPE under pipefail would read a refusal as none.
key_refused() { # since
  local said
  said=$(docker logs --since "$1" jeeves 2>&1) || return 1
  grep -qiE '^\[tailscale\] .*(invalid key|requested tags .*(invalid|not permitted))' <<<"$said"
}

# Once he has joined the tailnet, the key is spent: it is taken away. A key
# Tailscale has refused is said at once, rather than after five minutes of
# waiting for a join that cannot come (H46); the installer stops on the word.
# With no start time to read the log from, the five minutes are waited as before.
await_join() {
  local since
  since=$(docker inspect -f '{{.State.StartedAt}}' jeeves 2>/dev/null) || since=""
  for _ in $(seq 1 60); do
    if joined; then
      shred -u "$HANDOFF/tskey" 2>/dev/null || rm -f "$HANDOFF/tskey"
      say "Jeeves has joined your tailnet as $TS_HOSTNAME."
      return 0
    fi
    if [ -n "$since" ] && key_refused "$since"; then
      say "Jeeves has not joined your tailnet: Tailscale refused the key (spent, expired, or its tag not permitted). Make a fresh one-off key, tagged and pre-approved."
      return 0
    fi
    sleep 5
  done
  [ ! -e "$HANDOFF/tskey" ] || say "Jeeves has not joined your tailnet yet. Check the Tailscale auth key (one-off, tagged, not expired)."
  return 0
}
await_join

say "Jeeves is on duty. His owner invitation appears on this machine's serial console, and from a terminal here: sudo jeeves-owner-link"
