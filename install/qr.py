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
