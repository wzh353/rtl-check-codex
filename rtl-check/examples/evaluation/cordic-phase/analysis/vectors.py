"""Independent test sets and mathematical reference for signed 12-bit phase."""
import math
from decimal import Decimal, getcontext
from functools import lru_cache
from itertools import product

SCALE = 4096 / math.tau
getcontext().prec = 70


def wrap(n):
    return (n + 2048) % 4096 - 2048


def reference(x, y):
    return math.atan2(y, x) * SCALE if x or y else 0.0


def series(z):
    """Alternating series for atan(z) with |z| <= 1/2."""
    z2 = -(z*z)
    n = 1
    result = z
    while abs(z) > Decimal("1e-68"):
        n += 2
        z *= z2
        result += z/n
    return result


PI = 16*series(Decimal(1)/5) - 4*series(Decimal(1)/239)


@lru_cache(None)
def octant(lo, hi):
    z = Decimal(lo) / hi
    return series(z) if z <= Decimal("0.5") else PI/4 + series((z-1)/(z+1))


def check_decimal(x, y, ideal):
    """Use a second numerical method to cross-check half-code decisions."""
    if not (x or y):
        return Decimal(0)
    theta = octant(*sorted([abs(x), abs(y)]))
    if abs(y) > abs(x):
        theta = PI/2 - theta
    if x < 0:
        theta = PI - theta
    if y < 0:
        theta = -theta
    raw = theta * 2048 / PI
    if abs(raw - Decimal(ideal)) > Decimal("1e-10") or round(raw) != round(ideal):
        raise ArithmeticError((x, y, ideal, raw))
    return raw


def w8_all():
    return list(product(range(-128,128), repeat=2))


def w12_boundaries():
    # Sweep the entire first octant in absolute coordinates. Retain the
    # closest direction on each side of each half-code cut in that octant.
    near = {}
    for hi in range(1, 2049):
        for lo in range(1, hi):
            v = math.atan2(lo, hi)*SCALE
            n = int(v)
            offset = v - n - .5
            key = (n, offset > 0)
            candidate = (abs(offset), hi, lo)
            if key not in near or candidate < near[key]:
                near[key] = candidate
    if len(near) != 1024:
        raise ArithmeticError("Incomplete half-code boundary coverage")
    vectors = {(79, -2), (79, 2)}
    for r in range(-2048, 2048):
        vectors.update([(r,r),(r,-r)])
        for c in (-2048,-1,0,1,2047):
            vectors.update([(r,c),(c,r)])
    for _, hi, lo in near.values():
        for s,t in product((-1,1),repeat=2):
            vectors.update([(s*hi,t*lo),(s*lo,t*hi)])
    return sorted((x,y) for x,y in vectors if -2048 <= x < 2048 and -2048 <= y < 2048), near
