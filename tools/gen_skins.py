"""Generate villager and AI-player skins by recoloring the default character.png.

Run:  python3 tools/gen_skins.py
"""
import os
from png import read_png, write_png

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# the default character skin that ships with minetest_game
SRC = os.path.expanduser("~/.minetest/games/minetest_game/mods/player_api/models/character.png")
OUT = os.path.join(ROOT, "mods/aicraft/textures")

# name: (shirt, pants, hair)   None = keep original
SKINS = {
    "aicraft_villager_farmer":     ((125, 145, 60), (115, 78, 42), (165, 165, 165)),
    "aicraft_villager_blacksmith": ((70, 70, 78), (64, 44, 30), (160, 55, 20)),
    "aicraft_villager_librarian":  ((112, 60, 155), (42, 32, 62), (225, 225, 225)),
    "aicraft_villager_guard":      ((70, 100, 175), (52, 52, 62), (28, 28, 28)),
    "aicraft_villager_baker":      ((235, 232, 220), (150, 100, 60), (205, 172, 92)),
    "aicraft_bot_aria":            ((205, 40, 45), (32, 32, 38), (215, 180, 100)),
    "aicraft_bot_bex":             ((40, 115, 225), (62, 62, 66), (30, 30, 30)),
    "aicraft_bot_cody":            ((245, 170, 30), None, None),
}
REGIONS = {"shirt": [(16, 16, 40, 32), (40, 16, 56, 32)], "pants": [(0, 16, 16, 32)],
           "hair": [(0, 0, 32, 16), (32, 0, 64, 16)]}

def lum(p): return 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2]

def classify(kind, p):
    r, g, b, a = p
    if a == 0: return False
    if kind == "shirt": return g > r + 15 and g > b + 15
    if kind == "pants": return b > r + 20
    if kind == "hair":  return lum(p) < 110 and r >= g >= b and r - b > 15
    return False

def main():
    w, h, base = read_png(SRC)
    masks = {}
    for kind, rects in REGIONS.items():
        pts = [(x, y) for x0, y0, x1, y1 in rects for y in range(y0, y1) for x in range(x0, x1)
               if classify(kind, base[y][x])]
        ref = sum(lum(base[y][x]) for x, y in pts) / max(1, len(pts))
        masks[kind] = (pts, ref)
    os.makedirs(OUT, exist_ok=True)
    for name, colors in SKINS.items():
        px = [list(row) for row in base]
        for kind, color in zip(("shirt", "pants", "hair"), colors):
            if color is None: continue
            pts, ref = masks[kind]
            for x, y in pts:
                f = lum(base[y][x]) / ref
                px[y][x] = tuple(min(255, int(c * f)) for c in color) + (255,)
        write_png(os.path.join(OUT, name + ".png"), w, h, px)
        print("wrote", name)



# ---------------------------------------------------------------------------
# Robed villagers (original design): long robe, sleeves, belt, boots, job extras.
# Skin layout (64x32): legs (0,16)-(16,32), body (16,16)-(40,32), arms (40,16)-(56,32).
# Front faces: leg (4,20)-(8,32), body (20,20)-(28,32), arm (44,20)-(48,32).
# ---------------------------------------------------------------------------
ROBES = {
    #  name: robe, belt, extra (front panel) or None, extra covers legs too, hair
    "aicraft_villager_farmer":     ((130, 92, 52), (70, 120, 40), None, False, (165, 165, 165)),
    "aicraft_villager_blacksmith": ((58, 58, 66), (35, 25, 18), (95, 62, 35), True, (160, 55, 20)),
    "aicraft_villager_librarian":  ((105, 52, 150), (215, 175, 60), None, False, (228, 228, 228)),
    "aicraft_villager_guard":      ((50, 82, 160), (40, 40, 45), (150, 155, 165), False, (28, 28, 28)),
    "aicraft_villager_baker":      ((236, 233, 222), (190, 140, 80), (250, 250, 250), True, (205, 172, 92)),
}


def make_robes():
    w, h, base = read_png(SRC)
    hair_pts, hair_ref = None, None
    for kind, rects in REGIONS.items():
        if kind == "hair":
            hair_pts = [(x, y) for x0, y0, x1, y1 in rects for y in range(y0, y1) for x in range(x0, x1)
                        if classify("hair", base[y][x])]
            hair_ref = sum(lum(base[y][x]) for x, y in hair_pts) / max(1, len(hair_pts))

    def shade(color, x, y, k=0.85):
        # subtle cloth texture from the original pixel's brightness
        p = base[y][x]
        f = 0.88 + 0.24 * ((lum(p) % 37) / 37.0)
        return tuple(max(0, min(255, int(c * f * k + c * (1 - k)))) for c in color) + (255,)

    for name, (robe, belt, extra, extra_legs, hair) in ROBES.items():
        px = [list(row) for row in base]
        boots = tuple(int(c * 0.45) for c in robe)
        # body: robe + belt row + optional front panel
        for y in range(16, 32):
            for x in range(16, 40):
                if base[y][x][3] == 0:
                    continue
                c = robe
                if y >= 20 and extra and 20 <= x < 28:
                    c = extra
                if y in (26, 27) and y >= 20:
                    c = belt
                px[y][x] = shade(c, x, y)
        # arms: long sleeves, keep the hands (bottom 3 rows of the sides)
        for y in range(16, 32):
            for x in range(40, 56):
                if base[y][x][3] == 0:
                    continue
                if y >= 29 and y >= 20:
                    continue
                px[y][x] = shade(robe, x, y)
        # legs: robe continues to the ankles, boots below
        for y in range(16, 32):
            for x in range(0, 16):
                if base[y][x][3] == 0:
                    continue
                c = boots if y >= 30 else robe
                if extra and extra_legs and y >= 20 and y < 29 and 4 <= x < 8:
                    c = extra
                px[y][x] = shade(c, x, y)
        for x, y in hair_pts:
            f = lum(base[y][x]) / hair_ref
            px[y][x] = tuple(min(255, int(c * f)) for c in hair) + (255,)
        write_png(os.path.join(OUT, name + ".png"), w, h, px)
        print("robed", name)


if __name__ == "__main__":
    main()        # AI players: recoloured outfits
    make_robes()  # villagers: robes
