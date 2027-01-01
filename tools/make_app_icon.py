#!/usr/bin/env python3
"""Draws Roamed's app icon: a route carved out of the fog.

The icon is the app's own idea rather than a picture of a map. Everywhere starts covered; where you
have been is cut out of the fog and stays cut out. So: a dark field, one wandering corridor cleared
through it with the teal rim the app draws around everything it has uncovered, the trail itself in
amber down the middle of it, and an amber dot at the leading end for where you are now.

Everything is a signed distance field from one polyline. That is what gives clean antialiased round
caps and joins with no drawing library, and the glow falls out of the same numbers for free - it is
a function of how far a pixel is from the corridor's edge.

    python3 tools/make_app_icon.py --out Roamed/Assets.xcassets/AppIcon.appiconset/AppIcon.png

iOS masks the rounded corners itself, so this draws a full opaque square. App Store icons may not
carry an alpha channel at all, hence the RGB write.
"""

import argparse
import numpy as np
from PIL import Image

SIZE = 1024

# Roamed's palette, near enough the values RoamedTheme uses. The cleared squares are lifted a
# little off the map's own teal, because an icon is looked at for a fifth of a second.
FOG_TOP = (0x05, 0x09, 0x11)
FOG_BOTTOM = (0x0E, 0x19, 0x2B)
CLEARED_TOP = (0x1C, 0x7A, 0x6E)
CLEARED_BOTTOM = (0x11, 0x54, 0x4F)
RIM = (0x8F, 0xE0, 0xCF)
TRAIL = (0xE0, 0x91, 0x2A)
GLOW = (0x0F, 0x8A, 0x7E)

# The journey, as control points for a Catmull-Rom spline in icon pixels.
#
# Both ends are kept well inside the tile. iOS masks the icon to a rounded superellipse whose
# corners eat roughly a fifth of each side, and the dot marking where you are now is the one thing
# here that would be missed if it were clipped.
ROUTE = [
    (150, 858),
    (330, 648),
    (566, 712),
    (726, 352),
    (862, 214),
]

GRID = 9          # squares across the tile, which makes each one about a ninth of it
CORRIDOR = 108.0  # how near the route a square has to be for you to have uncovered it
CELL_GAP = 10.0
CELL_ROUND = 20.0
RIM_WIDTH = 6.4   # the line the app draws round the edge of everything uncovered
TRAIL_WIDTH = 20.0
DOT = 58.0
GLOW_REACH = 160.0


def catmull_rom(points, per_span=16):
    """Samples a smooth curve through `points`, duplicating the ends so they are passed through."""
    padded = [points[0]] + list(points) + [points[-1]]
    out = []
    for i in range(len(padded) - 3):
        p0, p1, p2, p3 = (np.array(padded[i + k], dtype=np.float64) for k in range(4))
        for step in range(per_span):
            t = step / per_span
            t2, t3 = t * t, t * t * t
            out.append(
                0.5 * ((2 * p1) + (-p0 + p2) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                       + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
            )
    out.append(np.array(padded[-2], dtype=np.float64))
    return out


def distance_field(polyline, size, reach):
    """Distance from every pixel to the polyline, computed only where it can matter.

    Evaluating every segment against every pixel is a hundred times more arithmetic than the picture
    needs. Each segment can only affect pixels within `reach` of its own bounding box, so that is the
    only window it is measured in, and the running minimum is kept in one full-size array.
    """
    field = np.full((size, size), np.inf, dtype=np.float64)
    for start, end in zip(polyline, polyline[1:]):
        x0, y0 = start
        x1, y1 = end
        left = max(0, int(min(x0, x1) - reach))
        right = min(size, int(max(x0, x1) + reach) + 1)
        top = max(0, int(min(y0, y1) - reach))
        bottom = min(size, int(max(y0, y1) + reach) + 1)
        if left >= right or top >= bottom:
            continue

        ys, xs = np.mgrid[top:bottom, left:right]
        xs = xs + 0.5
        ys = ys + 0.5
        dx, dy = x1 - x0, y1 - y0
        length2 = dx * dx + dy * dy
        if length2 == 0:
            t = np.zeros_like(xs, dtype=np.float64)
        else:
            t = np.clip(((xs - x0) * dx + (ys - y0) * dy) / length2, 0.0, 1.0)
        nearest_x = x0 + t * dx
        nearest_y = y0 + t * dy
        window = np.hypot(xs - nearest_x, ys - nearest_y)
        np.minimum(field[top:bottom, left:right], window, out=field[top:bottom, left:right])
    return field


def rounded_box(size, cx, cy, half, radius, margin=6):
    """Distance from each pixel near one grid square to that square's rounded edge."""
    left = max(0, int(cx - half - margin))
    right = min(size, int(cx + half + margin) + 1)
    top = max(0, int(cy - half - margin))
    bottom = min(size, int(cy + half + margin) + 1)
    ys, xs = np.mgrid[top:bottom, left:right]
    qx = np.abs(xs + 0.5 - cx) - (half - radius)
    qy = np.abs(ys + 0.5 - cy) - (half - radius)
    distance = (
        np.hypot(np.maximum(qx, 0), np.maximum(qy, 0))
        + np.minimum(np.maximum(qx, qy), 0)
        - radius
    )
    return (top, bottom, left, right), distance


def vertical_gradient(top, bottom, size):
    ramp = np.linspace(0.0, 1.0, size)[:, None]
    return np.stack(
        [np.broadcast_to(top[i] + (bottom[i] - top[i]) * ramp, (size, size)) for i in range(3)],
        axis=-1,
    )


def inside(field, radius, softness=1.2):
    """A 0..1 coverage mask for `distance <= radius`, with one pixel of antialiasing at the edge."""
    return np.clip((radius - field) / softness + 0.5, 0.0, 1.0)


def over(base, colour, mask):
    """Paints `colour` onto `base` wherever `mask` says to, which is a plain source-over blend."""
    tint = np.empty_like(base)
    for i in range(3):
        tint[..., i] = colour[i]
    return base * (1.0 - mask[..., None]) + tint * mask[..., None]


def draw(size=SIZE):
    scale = size / SIZE
    curve = catmull_rom([(x * scale, y * scale) for x, y in ROUTE])
    field = distance_field(curve, size, (CORRIDOR + GLOW_REACH) * scale)

    image = vertical_gradient(np.array(FOG_TOP, float), np.array(FOG_BOTTOM, float), size)

    # Light leaking out of the uncovered ground into the fog around it.
    halo = np.exp(-np.clip(field - CORRIDOR * scale, 0.0, None) / (GLOW_REACH * scale / 2.2))
    image = over(image, GLOW, halo * 0.26)

    # The squares themselves. Roamed uncovers the world in grid squares about 300 m across and
    # never in smooth shapes, so the icon does not either: a square is uncovered if the route went
    # near enough to its middle, and the staircase that leaves behind is the whole point.
    points = np.array(curve)
    step = size / GRID
    half = (step - CELL_GAP * scale) / 2
    cleared = np.zeros((size, size))
    edges = np.full((size, size), np.inf)
    for row in range(GRID):
        for column in range(GRID):
            cx = (column + 0.5) * step
            cy = (row + 0.5) * step
            if np.min(np.hypot(points[:, 0] - cx, points[:, 1] - cy)) > CORRIDOR * scale:
                continue
            (top, bottom, left, right), box = rounded_box(
                size, cx, cy, half, CELL_ROUND * scale
            )
            here = cleared[top:bottom, left:right]
            np.maximum(here, inside(box, 0.0), out=here)
            rim = edges[top:bottom, left:right]
            np.minimum(rim, np.abs(box), out=rim)

    ground = vertical_gradient(
        np.array(CLEARED_TOP, float), np.array(CLEARED_BOTTOM, float), size
    )
    mask = cleared[..., None]
    image = image * (1.0 - mask) + ground * mask
    image = over(image, RIM, inside(edges, RIM_WIDTH * scale / 2) * 0.75)

    # The trail through them, and where you are now at the end of it. The dark ring around the dot
    # is what keeps it legible against the amber line it sits on.
    image = over(image, TRAIL, inside(field, TRAIL_WIDTH * scale / 2))
    head = distance_field([curve[-1], curve[-1]], size, DOT * scale * 1.5)
    image = over(image, FOG_TOP, inside(head, (DOT / 2 + 10) * scale))
    image = over(image, TRAIL, inside(head, DOT * scale / 2))

    return Image.fromarray(np.clip(image + 0.5, 0, 255).astype(np.uint8), mode="RGB")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True)
    parser.add_argument("--size", type=int, default=SIZE)
    args = parser.parse_args()
    icon = draw(args.size)
    icon.save(args.out, format="PNG", optimize=True)
    print(f"wrote {args.out} ({icon.size[0]}x{icon.size[1]}, {icon.mode})")


if __name__ == "__main__":
    main()
