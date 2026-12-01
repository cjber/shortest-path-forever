"""The player's own movement limits, as the bakes cost a walk.

Sources: benilla-re systems/collision/walking.md, the Forever client's float pool and TrinityCore Player::HandleFall.
Ground from 50 to 61.6 degrees is steep and walked only downhill, a step reaches 2.0 yards, and falling hurts past
14.57 yards. A drop's fall costs the time free fall takes, and a slope costs nothing.
"""

import math

GRAVITY = 19.2911  # yards per second squared
RUN = 7.0  # the player's run speed, yards per second
FALL_LIMIT = 14.57  # the longest fall that does not hurt, yards


def drop_cost(horizontal, fall):
    """A drop's cost in running yards: the horizontal step plus the time free fall takes at the client's gravity,
    run at the player's speed. Slope never changes how fast ground is crossed, so a fall is the only extra."""
    return horizontal + RUN * math.sqrt(2 * fall / GRAVITY)
