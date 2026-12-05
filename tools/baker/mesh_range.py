"""S1's adaptive binary range coder (docs/nav-format.md 4.2), decoded by Routing/MeshGeometry.lua.

Each coded bit has a probability of being 0 out of ONE, kept per context and moved toward each bit coded under it by
1/2^MOVE of the distance (BITS = 11 and MOVE = 5, the classic adaptive binary coder's). The coder keeps a 32-bit range
and emits a byte whenever the range falls under 2^24, so every product fits a double exactly: a decoder needs only
integers below 2^53. A signed value is its slot (the bit length of its magnitude, 0 for zero) as a SLOT_BITS-bit tree,
then for a nonzero value its sign, its ADAPT bits below the leading one under contexts of the slot, and its other bits
at even odds.
"""

BITS = 11
ONE = 1 << BITS
MOVE = 5
TOP = 1 << 24
SLOT_BITS = 5
SLOTS = 1 << SLOT_BITS
ADAPT = 2
# a value model's probabilities: the slot tree's nodes 1 to SLOTS - 1, a sign per slot, then the 2^ADAPT - 1 nodes
# of each slot's tree of adapted bits
SIGN = SLOTS
MANTISSA = 2 * SLOTS
MODEL = MANTISSA + SLOTS * (1 << ADAPT)
# Contexts carry slots up to CAP and neighbour counts up to NEAR: fewer contexts, each seen more often. Only the
# coded size depends on them.
CAP = 8
NEAR = 4


def probs(n):
    """n probabilities at even odds."""
    return [ONE // 2] * n


class Encoder:
    def __init__(self):
        self.low, self.range, self.cache, self.pending, self.out = 0, 0xFFFFFFFF, 0, 1, bytearray()

    def _shift(self):
        # a carry out of low reaches the cached byte and the 0xFF bytes pending after it
        if self.low < 0xFF000000 or self.low >= 1 << 32:
            carry, byte = self.low >> 32, self.cache
            for _ in range(self.pending):
                self.out.append((byte + carry) & 0xFF)
                byte = 0xFF
            self.pending, self.cache = 0, (self.low >> 24) & 0xFF
        self.pending += 1
        self.low = (self.low & 0xFFFFFF) << 8

    def _normalise(self):
        while self.range < TOP:
            self.range <<= 8
            self._shift()

    def bit(self, p, i, b):
        """Codes bit b under probability p[i] and adapts it."""
        bound = (self.range >> BITS) * p[i]
        if b:
            self.low += bound
            self.range -= bound
            p[i] -= p[i] >> MOVE
        else:
            self.range = bound
            p[i] += (ONE - p[i]) >> MOVE
        self._normalise()

    def even(self, v, n):
        """Codes the n low bits of v, high first, at even odds."""
        for k in range(n - 1, -1, -1):
            self.range >>= 1
            if v >> k & 1:
                self.low += self.range
            self._normalise()

    def value(self, m, v):
        """Codes the signed v under the value model m (MODEL probabilities); returns its slot, at most CAP, as a
        context for what follows."""
        a = abs(v)
        s = a.bit_length()
        if s >= SLOTS:
            raise ValueError(f"value {v} past the coder's {SLOTS - 1}-bit slots")
        node = 1
        for k in range(SLOT_BITS - 1, -1, -1):
            self.bit(m, node, s >> k & 1)
            node = node * 2 + (s >> k & 1)
        if s == 0:
            return 0
        self.bit(m, SIGN + s, 1 if v < 0 else 0)
        node, k = 1, s - 2
        while k >= 0 and k > s - 2 - ADAPT:
            self.bit(m, MANTISSA + s * (1 << ADAPT) + node, a >> k & 1)
            node = node * 2 + (a >> k & 1)
            k -= 1
        self.even(a, k + 1)
        return min(s, CAP)

    def finish(self):
        for _ in range(5):
            self._shift()
        return bytes(self.out)
