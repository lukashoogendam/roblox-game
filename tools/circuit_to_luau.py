"""Build the Clubronde circuit data module (src/build/RaceTrackData.luau) from cached open data.

Usage: python3 -I tools/circuit_to_luau.py [--out src/build/RaceTrackData.luau] [--plot out.png]

Inputs (all cached under assets/notes/race/circuit/, gitignored):
  - short/routes/S1b_parkronde_recht.json (ROUTE_JSON): the driving-order centreline, clockwise: OpenStreetMap ways
    (ODbL) where it uses existing roads, plus a new club service path traced on the PDOK orthophoto
  - geodata/bgt_3km/wegdeel.geojson: BGT road polygons (PDOK, CC0): kerb-to-kerb widths, surface material,
    speed tables (plus_functie 'verkeersdrempel'), side roads and driveways
  - geodata/bgt/{ondersteunendwegdeel,waterdeel,scheiding_lijn}.geojson: islands/verges, ditches, fences
  - src/build/SiteData.luau: the club's own surveyed fences (the new path keeps off them)
If the BGT road file is missing, one small PDOK OGC API request for the route bbox (+60 m) is made and cached.

What it writes (local metres, +x east, +y north, see tools/geo.py):
  - a closed, smoothed centreline (no repeated closing point) re-centred on the real BGT kerbs, with per-point
    width, surface kind and kerb type per side
  - the canal bike path (2.2-3.2 m in reality) widened to WIDEN_PATH, towards the ditch where a fence is on the
    other side, never into the water
  - the new service path (no paving today, highway 'track' in the route): NEW_WIDTH of asphalt with flush edge
    bands, narrowed and shifted so it keeps NEW_FENCE_GAP off the club fences and NEW_WALL_GAP in front of the
    neighbours' perimeter wall (PERIMETER_WALL); no BGT kerbs or side-road mouths are read along it
  - speed tables / junction plateaus at their real BGT positions, side-road and driveway mouths, give-way
    shark teeth, tyre stacks on the outside of the sharp corners with no paved run-off, the start line, and
    culverts where a BGT ditch reaches the road (the road is built over it: railings on the wet side)
Needs numpy. No personal data is sent anywhere.
"""
import json
import math
import re
import os
import sys
import urllib.parse
import urllib.request

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import wgs_to_local  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CIRCUIT = os.path.join(ROOT, "assets", "notes", "race", "circuit")
# Owner decision (S1b 'Parkronde recht', ~1.1 km): the short loop round the park, straight up Van Brienenlaan from
# the bridge corner (no car-park detour). Built by short/scripts/build_s1b.py; route A (out/routes/A_clubronde.json,
# 1.6 km via the N44 junction) was the previous circuit.
ROUTE_JSON = os.path.join(CIRCUIT, "short", "routes", "S1b_parkronde_recht.json")
BGT_ROADS = [
    os.path.join(CIRCUIT, "geodata", "bgt_3km", "wegdeel.geojson"),
    os.path.join(CIRCUIT, "geodata", "bgt", "wegdeel.geojson"),
]
BGT_ROADS_FETCHED = os.path.join(CIRCUIT, "bgt", "wegdeel_route_bbox.json")
BGT_ISLANDS = os.path.join(CIRCUIT, "geodata", "bgt", "ondersteunendwegdeel.geojson")
BGT_WATER = os.path.join(CIRCUIT, "geodata", "bgt", "waterdeel.geojson")
BGT_FENCES = os.path.join(CIRCUIT, "geodata", "bgt", "scheiding_lijn.geojson")
BGT_TREES = os.path.join(CIRCUIT, "geodata", "bgt", "vegetatieobject_punt.geojson")
SITE_DATA = os.path.join(ROOT, "src", "build", "SiteData.luau")  # the club map's own tree register
OUT = os.path.join(ROOT, "src", "build", "RaceTrackData.luau")

TRACK_NAME = "Clubronde"
LAPS = 1  # laps per race (owner: one lap is enough); the race mode, practice and the HUD follow this
STEP = 1.0  # metres between working samples
WIDEN_PATH = 6.5  # metres: in-game width of the canal bike path (owner decision; real 2.2-3.2 m)
WATER_BANK = 0.7  # metres kept between the widened path and a ditch
FENCE_GAP = 0.6  # metres kept between the widened path and a fence
MIN_PATH = 5.2  # metres: below this the trees beside the path give way
TREE_GAP = 0.6  # metres kept between the widened path and a tree trunk (the real trees along the path stay)
START_AT = (7.0, 187.2)  # metres: start/finish line on the Van Brienenlaan straight, ~7 m before the 3rd bump
NEW_WIDTH = 5.0  # metres: the new club service path (no paving today) along the tennis courts and pitch 3
NEW_FENCE_GAP = 0.4  # metres kept between the new path and a club fence (its footing)
NEW_WALL_GAP = 0.3  # metres kept between the new path and the perimeter wall
NEW_SURFACE = "a"  # plain asphalt, like the parking lane it continues
# photo (PDOK orthophoto 0.15 m, profiles every 5 m across the strip): the neighbours' brick perimeter wall along
# the strip south-east of the pitch-3 fence, from east of its NE corner to past its SW corner. Between the club
# fence and this wall lies a ditch that BGT/OSM do not register: the new path is built over it (piped).
PERIMETER_WALL = [
    (121.3, -118.2),
    (118.0, -114.2),
    (107.1, -122.8),
    (90.9, -134.6),
    (74.9, -146.6),
    (58.8, -158.5),
    (38.4, -173.4),
    (49.5, -190.0),
]

# give-way shark teeth seen on the street-level photos: (x, y, half, facing)
#   half: 0 = across the whole road, -1 = left half only, 1 = right half only (driving direction)
#   facing: 1 = the race direction gives way (teeth point at us), -1 = the opposite direction gives way
GIVE_WAY = [
    (57.0, 213.4, 0, 1),  # Van Brienenlaan -> Waalsdorperlaan, teeth + block line before the island (photo 01)
]

# side roads the BGT probe cannot see (inside the widened canal path's taper): (x, y on the side road's centreline,
# heading into it in degrees, width, surface). The canal path running on south-east (route A's old leg, BGT
# fietspad) at the T-junction where the new path joins it.
EXTRA_MOUTHS = [(25.3, -185.1, -53.1, 2.6, "f")]

ROAD_FUNCS = {"rijbaan lokale weg", "rijbaan regionale weg", "OV-baan"}
PATH_FUNCS = {"fietspad"}
MOUTH_FUNCS = {"rijbaan lokale weg", "rijbaan regionale weg", "OV-baan", "fietspad", "inrit"}
RAISED_KERB_FUNCS = {"voetpad", "voetpad op trap", "verkeerseiland"}


# ── data loading ──────────────────────────────────────────────────────────


def current(features):
    """BGT OGC API results include history: keep only the live records."""
    return [f for f in features if not f["properties"].get("eind_registratie") and f.get("geometry")]


def fetch_bgt(bbox_local):
    """One small PDOK request (CC0 BGT wegdeel) for the route bbox; cached."""
    if os.path.exists(BGT_ROADS_FETCHED):
        return json.load(open(BGT_ROADS_FETCHED))
    x0, x1, y0, y1 = bbox_local
    # local metres -> WGS84 (inverse of geo.wgs_to_local)
    lat0, lon0 = 52.1016 + y0 / 110540, 4.3415 + x0 / (111320 * math.cos(math.radians(52.1016)))
    lat1, lon1 = 52.1016 + y1 / 110540, 4.3415 + x1 / (111320 * math.cos(math.radians(52.1016)))
    url = "https://api.pdok.nl/lv/bgt/ogc/v1/collections/wegdeel/items?" + urllib.parse.urlencode(
        {"bbox": f"{lon0:.6f},{lat0:.6f},{lon1:.6f},{lat1:.6f}", "limit": 1000, "f": "json"}
    )
    feats = []
    for _ in range(10):
        req = urllib.request.Request(url, headers={"User-Agent": "roblox-map-builder"})
        with urllib.request.urlopen(req, timeout=120) as r:
            page = json.load(r)
        feats += page.get("features", [])
        nxt = [lk["href"] for lk in page.get("links", []) if lk.get("rel") == "next"]
        if not nxt:
            break
        url = nxt[0]
    data = {"type": "FeatureCollection", "features": feats}
    os.makedirs(os.path.dirname(BGT_ROADS_FETCHED), exist_ok=True)
    json.dump(data, open(BGT_ROADS_FETCHED, "w"))
    return data


class Poly:
    def __init__(self, props, ring, holes):
        self.p = props
        self.ring = np.array(ring)
        self.holes = [np.array(h) for h in holes]
        self.bb = (self.ring[:, 0].min(), self.ring[:, 0].max(), self.ring[:, 1].min(), self.ring[:, 1].max())

    @property
    def func(self):
        return self.p.get("functie") or self.p.get("type") or ""

    def contains(self, xy):
        """Vectorised point-in-polygon for an (n, 2) array."""
        xy = np.asarray(xy)
        out = np.zeros(len(xy), bool)
        m = (xy[:, 0] >= self.bb[0]) & (xy[:, 0] <= self.bb[1]) & (xy[:, 1] >= self.bb[2]) & (xy[:, 1] <= self.bb[3])
        if not m.any():
            return out
        q = xy[m]
        inside = pip(q, self.ring)
        for h in self.holes:
            inside &= ~pip(q, h)
        out[m] = inside
        return out


def pip(q, ring):
    x, y = q[:, 0:1], q[:, 1:2]
    a = ring[:-1] if np.allclose(ring[0], ring[-1]) else ring
    b = np.roll(a, -1, axis=0)
    ax, ay, bx, by = a[:, 0], a[:, 1], b[:, 0], b[:, 1]
    cond = (ay > y) != (by > y)
    with np.errstate(divide="ignore", invalid="ignore"):
        xc = (bx - ax) * (y - ay) / (by - ay) + ax
    return ((cond & (x < xc)).sum(axis=1) % 2) == 1


def load_polys(data, bbox):
    out = []
    for f in current(data["features"]):
        g = f["geometry"]
        rings = [g["coordinates"]] if g["type"] == "Polygon" else g["coordinates"] if g["type"] == "MultiPolygon" else []
        for poly in rings:
            ring = [wgs_to_local(c[1], c[0]) for c in poly[0]]
            xs = [p[0] for p in ring]
            ys = [p[1] for p in ring]
            if max(xs) < bbox[0] or min(xs) > bbox[1] or max(ys) < bbox[2] or min(ys) > bbox[3]:
                continue
            holes = [[wgs_to_local(c[1], c[0]) for c in h] for h in poly[1:]]
            out.append(Poly(f["properties"], ring, holes))
    return out


def load_lines(data, kinds):
    out = []
    for f in current(data["features"]):
        if f["properties"].get("type") not in kinds:
            continue
        g = f["geometry"]
        lines = [g["coordinates"]] if g["type"] == "LineString" else g["coordinates"] if g["type"] == "MultiLineString" else []
        for ln in lines:
            pts = np.array([wgs_to_local(c[1], c[0]) for c in ln])
            for i in range(len(pts) - 1):
                out.append((pts[i], pts[i + 1]))
    return out


def load_trees(bbox):
    pts = []
    if os.path.exists(BGT_TREES):
        for f in current(json.load(open(BGT_TREES))["features"]):
            g = f["geometry"]
            if g["type"] == "Point":
                pts.append(wgs_to_local(g["coordinates"][1], g["coordinates"][0]))
    if os.path.exists(SITE_DATA):
        for m in re.finditer(r'k = "tree", g = "pt", c = \{ \{(-?[\d.]+), (-?[\d.]+)\} \}', open(SITE_DATA).read()):
            pts.append((float(m.group(1)), float(m.group(2))))
    a = np.array(pts) if pts else np.zeros((0, 2))
    if len(a):
        a = a[(a[:, 0] > bbox[0]) & (a[:, 0] < bbox[1]) & (a[:, 1] > bbox[2]) & (a[:, 1] < bbox[3])]
    return a


def load_site_fences():
    """The club's own surveyed fences (SiteData 'fence' lines) as segments."""
    segs = []
    if not os.path.exists(SITE_DATA):
        return segs
    for line in open(SITE_DATA).read().splitlines():
        if 'k = "fence"' not in line:
            continue
        m = re.search(r"c = \{ (.*?) \}, role", line)
        if not m:
            continue
        pts = [np.array((float(a), float(b))) for a, b in re.findall(r"\{(-?[\d.]+), (-?[\d.]+)\}", m.group(1))]
        segs += list(zip(pts, pts[1:]))
    return segs


# ── geometry helpers ──────────────────────────────────────────────────────


def resample_closed(xy, step):
    pts = np.vstack([xy, xy[:1]])
    seg = np.hypot(*np.diff(pts, axis=0).T)
    s = np.concatenate([[0], np.cumsum(seg)])
    total = s[-1]
    n = int(round(total / step))
    t = np.linspace(0, total, n, endpoint=False)
    return np.column_stack([np.interp(t, s, pts[:, 0]), np.interp(t, s, pts[:, 1])]), total


def circ_smooth(a, sigma):
    """Gaussian smoothing on a closed (circular) sequence, sigma in samples."""
    if sigma <= 0:
        return a.copy()
    r = int(math.ceil(sigma * 3))
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / sigma) ** 2)
    k /= k.sum()
    pad = np.concatenate([a[-r:], a, a[:r]])
    if a.ndim == 1:
        return np.convolve(pad, k, mode="valid")
    return np.column_stack([np.convolve(pad[:, j], k, mode="valid") for j in range(a.shape[1])])


def circ_window(a, half, fn):
    n = len(a)
    idx = (np.arange(n)[:, None] + np.arange(-half, half + 1)[None, :]) % n
    return fn(a[idx], axis=1)


def frames(xy):
    """Unit tangents and left normals of a closed polyline (central differences)."""
    d = np.roll(xy, -1, axis=0) - np.roll(xy, 1, axis=0)
    t = d / np.hypot(d[:, 0], d[:, 1])[:, None]
    return t, np.column_stack([-t[:, 1], t[:, 0]])


def classify(polys, xy, funcs):
    m = np.zeros(len(xy), bool)
    for p in polys:
        if p.func in funcs:
            m |= p.contains(xy)
    return m


def first_exit(polys, xy, nrm, funcs, max_d=12.0, step=0.1, start_inside=None):
    """Distance along each ray (xy + d*nrm) to where it first leaves the union of `funcs` polygons."""
    ds = np.arange(0, max_d + step / 2, step)
    n = len(xy)
    samples = (xy[:, None, :] + ds[None, :, None] * nrm[:, None, :]).reshape(-1, 2)
    inside = classify(polys, samples, funcs).reshape(n, len(ds))
    if start_inside is not None:
        inside[:, 0] |= start_inside
    out = np.full(n, np.nan)
    for i in range(n):
        if not inside[i, 0]:
            continue
        miss = np.nonzero(~inside[i])[0]
        out[i] = ds[miss[0]] - step / 2 if len(miss) else max_d
    return out


def ray_lines(xy, nrm, segs, max_d=15.0):
    out = np.full(len(xy), np.inf)
    for a, b in segs:
        e = b - a
        den = nrm[:, 0] * e[1] - nrm[:, 1] * e[0]
        ok = np.abs(den) > 1e-9
        rx, ry = a[0] - xy[:, 0], a[1] - xy[:, 1]
        with np.errstate(divide="ignore", invalid="ignore"):
            t = (rx * e[1] - ry * e[0]) / den
            u = (rx * nrm[:, 1] - ry * nrm[:, 0]) / den
        hit = ok & (u >= 0) & (u <= 1) & (t > 0) & (t < max_d)
        out = np.where(hit, np.minimum(out, t), out)
    return out


def surface_kind(p, service):
    plus = p.get("plus_fysiek_voorkomen") or ""
    fys = p.get("fysiek_voorkomen") or ""
    func = p.get("functie") or ""
    if "klinker" in plus:
        return "k"
    if plus in ("betonstraatstenen", "beton element", "sierbestrating"):
        return "b"
    if plus == "tegels":
        return "t"
    if plus == "asfalt" or fys == "gesloten verharding":
        if func in PATH_FUNCS:
            return "r"  # red asphalt cycle path
        return "p" if service else "a"
    if func in PATH_FUNCS:
        return "f"  # grey concrete canal path
    return "k"  # open-paved residential street: red clinker brick on the photos


# ── main ──────────────────────────────────────────────────────────────────


def main():
    args = sys.argv[1:]
    out_path = args[args.index("--out") + 1] if "--out" in args else OUT
    plot_path = args[args.index("--plot") + 1] if "--plot" in args else None

    route = json.load(open(ROUTE_JSON))
    rp = route["points"]
    raw = np.array([[p["x"], p["y"]] for p in rp])
    if np.hypot(*(raw[0] - raw[-1])) < 0.5:
        raw = raw[:-1]
    x0, x1, y0, y1 = route["bbox_xy"]
    bbox = (x0 - 60, x1 + 60, y0 - 60, y1 + 60)

    roads_src = next((p for p in BGT_ROADS if os.path.exists(p)), None)
    roads_data = json.load(open(roads_src)) if roads_src else fetch_bgt(bbox)
    roads = load_polys(roads_data, bbox)
    islands = load_polys(json.load(open(BGT_ISLANDS)), bbox) if os.path.exists(BGT_ISLANDS) else []
    water = load_polys(json.load(open(BGT_WATER)), (bbox[0] - 100, bbox[1] + 100, bbox[2] - 100, bbox[3] + 100))
    fences = load_lines(json.load(open(BGT_FENCES)), {"hek", "muur"}) if os.path.exists(BGT_FENCES) else []
    tables_polys = [p for p in roads if p.p.get("plus_functie") == "verkeersdrempel"]

    # per raw point: section kind from the scouted route (street / bike path / car park)
    def section(p):
        if p["highway"] == "cycleway":
            return "path"
        if p["highway"] == "service":
            return "park"
        if p["highway"] == "track":
            return "new"  # the new service path: no BGT road under it
        return "street"

    raw_sec = [section(p) for p in rp[: len(raw)]]
    raw_w = np.array([p["width_m"] for p in rp[: len(raw)]])

    xy, total = resample_closed(raw, STEP)
    n = len(xy)
    # nearest raw point for each sample (section + fallback width)
    near = np.array([int(np.argmin(np.hypot(*(raw - q).T))) for q in xy])
    sec = np.array([raw_sec[k] for k in near])
    fallback_w = raw_w[near]

    # light pre-smoothing so the ray directions are stable through the corners
    xy = circ_smooth(xy, 1.5)
    tan, nrm = frames(xy)

    # ── kerb-to-kerb extents from BGT ──
    is_path = sec == "path"
    funcs_for = {"street": ROAD_FUNCS, "park": ROAD_FUNCS, "path": PATH_FUNCS}
    left = np.full(n, np.nan)
    right = np.full(n, np.nan)
    for kind in ("street", "park", "path"):
        m = sec == kind
        if not m.any():
            continue
        f = funcs_for[kind]
        # the OSM line can sit just outside a narrow BGT path: start the rays from the nearest inside point
        base = xy[m].copy()
        ins = classify(roads, base, f)
        for k in np.nonzero(~ins)[0]:
            for off in (0.4, -0.4, 0.8, -0.8, 1.2, -1.2, 1.6, -1.6, 2.0, -2.0):
                q = base[k] + nrm[m][k] * off
                if classify(roads, q[None, :], f)[0]:
                    base[k] = q
                    ins[k] = True
                    break
        shift = np.einsum("ij,ij->i", base - xy[m], nrm[m])
        lft = first_exit(roads, base, nrm[m], f)
        rgt = first_exit(roads, base, -nrm[m], f)
        left[m] = lft + shift
        right[m] = rgt - shift

    # fill gaps (no BGT polygon) with the scouted width, centred
    gap = np.isnan(left) | np.isnan(right)
    left[gap] = fallback_w[gap] / 2
    right[gap] = fallback_w[gap] / 2

    # Junction mouths make the rays run on into the side road, and on corners the side rays cut diagonally
    # across the junction: take the width from a low percentile of the neighbourhood, and the centre offset
    # only from clean straight samples (interpolated across junctions and corners).
    tot = left + right
    base_tot = circ_window(tot, 22, lambda a, axis: np.percentile(a, 30, axis=axis))
    head0 = np.unwrap(np.arctan2(tan[:, 1], tan[:, 0]))
    k4 = int(4 / STEP)
    bend = np.abs([head0[(i + k4) % n] - head0[i - k4] for i in range(n)])
    is_new = sec == "new"
    clean = ((tot <= base_tot + 0.4) & (bend < math.radians(20)) & ~gap) | is_new
    off = (left - right) / 2
    idx = np.nonzero(clean)[0]
    if len(idx) > 2:
        # circular interpolation of the offset over the unclean samples
        xi = np.concatenate([idx - n, idx, idx + n])
        off = np.interp(np.arange(n), xi, np.tile(off[idx], 3))
    off = circ_smooth(off, 3.0)
    wid = np.where(clean, np.minimum(tot, base_tot + 0.25), base_tot)
    wid = np.clip(circ_smooth(wid, 2.0), 2.0, 12.0)
    left = wid / 2 + off
    right = wid / 2 - off

    # ── widen the canal bike path towards the ditch (never into the water, never through a fence) ──
    def first_enter(polys, funcs, direction, max_d=16.0, step=0.25):
        ds = np.arange(0.25, max_d + step / 2, step)
        samples = (xy[:, None, :] + ds[None, :, None] * direction[:, None, :]).reshape(-1, 2)
        hit = classify(polys, samples, funcs).reshape(n, len(ds))
        out = np.full(n, np.inf)
        for i in range(n):
            k = np.nonzero(hit[i])[0]
            if len(k):
                out[i] = ds[k[0]]
        return out

    wfun = {"waterloop", "watervlakte", "greppel, droge sloot"}
    water_l = first_enter(water, wfun, nrm)
    water_r = first_enter(water, wfun, -nrm)
    fence_l = ray_lines(xy, nrm, fences)
    fence_r = ray_lines(xy, -nrm, fences)
    # a culvert: the path crosses a ditch (water right beside it on both sides) - the water does not limit it
    culvert = circ_window(((water_l < 2.5) & (water_r < 2.5)).astype(float), 6, np.max) > 0
    water_l = np.where(culvert, np.inf, water_l)
    water_r = np.where(culvert, np.inf, water_r)
    # trees beside the path (BGT + the club map's register): lateral distance of trunks within +-1.5 m along
    trees = load_trees(bbox)
    tree_l = np.full(n, np.inf)
    tree_r = np.full(n, np.inf)
    if len(trees):
        for i in np.nonzero(is_path | (circ_smooth(is_path.astype(float), 5) > 0.05))[0]:
            rel = trees - xy[i]
            along = rel @ tan[i]
            lat = rel @ nrm[i]
            m = np.abs(along) < 1.5
            if m.any():
                lt = lat[m]
                if (lt > 0).any():
                    tree_l[i] = lt[lt > 0].min()
                if (lt < 0).any():
                    tree_r[i] = (-lt[lt < 0]).min()
    cap_l = np.minimum(np.minimum(water_l - WATER_BANK, fence_l - FENCE_GAP), tree_l - TREE_GAP)
    cap_r = np.minimum(np.minimum(water_r - WATER_BANK, fence_r - FENCE_GAP), tree_r - TREE_GAP)

    # taper weight: 1 on the bike path, ramping over 12 m into the streets either side
    wgt = np.clip(circ_smooth(is_path.astype(float), 5) * 1.6, 0, 1)
    extra = np.maximum(WIDEN_PATH - (left + right), 0) * wgt
    ditch_left = (water_l < water_r) | (np.isfinite(fence_r) & ~np.isfinite(fence_l))
    add_l = np.zeros(n)
    add_r = np.zeros(n)
    for i in range(n):
        if extra[i] <= 0:
            continue
        room_l = max(cap_l[i] - left[i], 0)
        room_r = max(cap_r[i] - right[i], 0)
        fence_one_side = np.isfinite(fence_l[i]) != np.isfinite(fence_r[i]) or ditch_left[i] or water_r[i] < water_l[i]
        if fence_one_side:
            first_l = bool(ditch_left[i])
            if first_l:
                a = min(extra[i], room_l)
                add_l[i], add_r[i] = a, min(extra[i] - a, room_r)
            else:
                a = min(extra[i], room_r)
                add_r[i], add_l[i] = a, min(extra[i] - a, room_l)
        else:
            a = min(extra[i] / 2, room_l)
            b = min(extra[i] - a, room_r)
            add_l[i], add_r[i] = a, b
    add_l = circ_smooth(add_l, 4)
    add_r = circ_smooth(add_r, 4)
    widened = (add_l + add_r) > 0.3
    left = left + np.minimum(add_l, np.maximum(cap_l - left, 0))
    right = right + np.minimum(add_r, np.maximum(cap_r - right, 0))
    # where trees on both sides pinch it below MIN_PATH, give way to the race (the trees in the road go):
    # water and fences still limit it
    hard_l = np.minimum(water_l - WATER_BANK, fence_l - FENCE_GAP)
    hard_r = np.minimum(water_r - WATER_BANK, fence_r - FENCE_GAP)
    short = circ_window(np.maximum(MIN_PATH - (left + right), 0) * wgt, 3, np.max)
    more_l = np.minimum(np.where(ditch_left, short, short / 2), np.maximum(hard_l - left, 0))
    more_r = np.minimum(short - more_l, np.maximum(hard_r - right, 0))
    left = left + circ_smooth(more_l, 3)
    right = right + circ_smooth(more_r, 3)

    # ── the new service path: NEW_WIDTH, kept off the club fences and in front of the perimeter wall ──
    wall = [(np.array(a), np.array(b)) for a, b in zip(PERIMETER_WALL, PERIMETER_WALL[1:])]
    club = load_site_fences() + list(fences)

    def new_room(pts, tn, nm, k):
        """free metres left / right of samples k up to a club fence or the wall, minus the gaps"""
        room_l = np.minimum(ray_lines(pts[k], nm[k], club) - NEW_FENCE_GAP, ray_lines(pts[k], nm[k], wall) - NEW_WALL_GAP)
        room_r = np.minimum(ray_lines(pts[k], -nm[k], club) - NEW_FENCE_GAP, ray_lines(pts[k], -nm[k], wall) - NEW_WALL_GAP)
        # corners (fence and wall ends) poke in between the rays: any fence / wall point beside a sample counts too
        for segs, gap_m in ((club, NEW_FENCE_GAP), (wall, NEW_WALL_GAP)):
            dense = []
            for a, b in segs:
                m = max(1, int(np.hypot(*(b - a)) / 0.25))
                dense += [a + (b - a) * (t / m) for t in range(m + 1)]
            dense = np.array(dense)
            for j, i in enumerate(k):
                rel = dense - pts[i]
                near = (np.abs(rel @ tn[i]) < 1.0) & (np.hypot(rel[:, 0], rel[:, 1]) < 9)
                if near.any():
                    lat = rel[near] @ nm[i]
                    if (lat > 0).any():
                        room_l[j] = min(room_l[j], lat[lat > 0].min() - gap_m)
                    if (lat < 0).any():
                        room_r[j] = min(room_r[j], (-lat[lat < 0]).min() - gap_m)
        return np.minimum(room_l, 8.0), np.minimum(room_r, 8.0)

    if is_new.any():
        k = np.nonzero(is_new)[0]
        room_l, room_r = new_room(xy, tan, nrm, k)
        w = np.minimum(NEW_WIDTH, room_l + room_r)
        lft = np.maximum(np.minimum(w / 2, room_l), w - room_r)
        left[k] = lft
        right[k] = w - lft

    # ── re-centre on the kerbs, smooth, recompute ──
    offset = (left - right) / 2
    width = left + right
    centre = xy + nrm * offset[:, None]
    centre = circ_smooth(centre, 2.5)
    width = circ_smooth(width, 3.5)
    # resample evenly again (smoothing bunches the samples on the corners)
    centre, total = resample_closed(centre, STEP)
    n2 = len(centre)
    tree_idx = np.array([int(np.argmin(np.hypot(*(xy - q).T))) for q in centre])
    width = width[tree_idx]
    sec = sec[tree_idx]
    widened = widened[tree_idx]
    tan, nrm = frames(centre)
    # the smoothing above blurs the pinches: fit the new path between fence and wall again on the final line
    # (narrow where it must, the pinch kept over +-2 m, then shift sideways to keep both gaps)
    k = np.nonzero(sec == "new")[0]
    if len(k):
        room_l, room_r = new_room(centre, tan, nrm, k)
        cap = np.full(n2, np.inf)
        cap[k] = room_l + room_r
        cap = circ_window(cap, 2, np.min)
        width = np.minimum(width, cap)
        lo = np.full(n2, -np.inf)
        hi = np.full(n2, np.inf)
        lo[k] = width[k] / 2 - room_r
        hi[k] = room_l - width[k] / 2
        shift = circ_smooth(np.where(np.isfinite(lo), np.clip(0.0, lo, hi), 0.0), 1.0)
        shift = np.clip(shift, lo, hi)
        centre = centre + nrm * shift[:, None]
        tan, nrm = frames(centre)
        wk = width[k]
        print(f"  new path: {len(k)} m, width {wk.min():.1f}-{wk.max():.1f} m, {int((wk < NEW_WIDTH - 0.05).sum())} m narrowed by fence/wall")
    s = np.arange(n2) * (total / n2)
    half = width / 2

    # ── surface kind per point (the polygon under the centre; speed tables take their street's kind) ──
    surf = np.array([""] * n2, dtype=object)
    for i in range(n2):
        q = centre[i][None, :]
        best = None
        for p in roads:
            if p.p.get("plus_functie") == "verkeersdrempel":
                continue
            if p.func in ROAD_FUNCS | PATH_FUNCS | {"inrit"} and p.contains(q)[0]:
                best = p
                if p.func in (PATH_FUNCS if sec[i] == "path" else ROAD_FUNCS):
                    break
        if best is not None:
            surf[i] = surface_kind(best.p, sec[i] == "park")
    # bike path gaps / plateau-only spots: inherit the neighbours
    for _ in range(2):
        for i in range(n2):
            if not surf[i]:
                surf[i] = surf[i - 1] if surf[i - 1] else ""
    for i in range(n2 - 1, -1, -1):
        if not surf[i]:
            surf[i] = surf[(i + 1) % n2] or ("f" if sec[i] == "path" else "k")
    # the widened bike path keeps its grey concrete look over the whole width; a lone short blip is noise
    surf = np.where(sec == "path", np.where(np.isin(surf, ["t", "r"]), surf, "f"), surf)
    surf = np.where(sec == "new", NEW_SURFACE, surf)
    for i in range(n2):
        a, b = surf[i - 2], surf[(i + 2) % n2]
        if a == b and surf[i] != a:
            surf[i] = a

    # ── kerbs: what lies just beyond each edge ──
    def beyond(sign, d):
        return centre + nrm * (sign * (half + d))[:, None]

    kerb = {}
    mouth_side = {}
    for name, sign in (("l", 1), ("r", -1)):
        q = beyond(sign, 0.35)
        other_road = classify(roads, q, MOUTH_FUNCS)
        raised = classify(roads, q, RAISED_KERB_FUNCS) | classify(islands, q, {"verkeerseiland"})
        k = np.where(raised, 2, 1)
        k = np.where(other_road, 0, k)
        k = np.where(widened, 0, k)  # the widened canal path ends straight in the verge
        k = np.where(sec == "new", 1, k)  # the new path: flush edge bands, whatever paving lies beyond
        kerb[name] = k
        mouth_side[name] = other_road & ~widened & (sec != "new")

    # ── speed tables ──
    tables = []
    for p in tables_polys:
        inside = p.contains(centre)
        if not inside.any():
            continue
        idx = np.nonzero(inside)[0]
        # split into runs (circular)
        runs = []
        start = idx[0]
        prev = idx[0]
        for k in idx[1:]:
            if k != prev + 1:
                runs.append((start, prev))
                start = k
            prev = k
        runs.append((start, prev))
        if len(runs) > 1 and runs[0][0] == 0 and runs[-1][1] == n2 - 1:
            runs[0] = (runs[-1][0] - n2, runs[0][1])
            runs.pop()
        for a, b in runs:
            s0 = s[a % n2] - STEP / 2 if a >= 0 else s[a] - total - STEP / 2
            s1 = s[b] + STEP / 2
            if s1 - s0 < 2.5:
                continue
            tables.append((round(s0, 1), round(s1, 1), surface_kind(p.p, False)))
    tables.sort()

    # ── side-road and driveway mouths ──
    mouths = []
    for name, sign in (("l", 1), ("r", -1)):
        m = mouth_side[name]
        i = 0
        while i < n2:
            if not m[i] or (i > 0 and m[i - 1]):
                i += 1
                continue
            j = i
            while j + 1 < n2 and m[j + 1]:
                j += 1
            if j - i + 1 >= 2:
                mid = (i + j) // 2
                base = centre[mid] + nrm[mid] * sign * half[mid]
                out_n = nrm[mid] * sign
                best = None
                for ang in range(-70, 75, 5):
                    a = math.radians(ang)
                    d = np.array(
                        [out_n[0] * math.cos(a) - out_n[1] * math.sin(a), out_n[0] * math.sin(a) + out_n[1] * math.cos(a)]
                    )
                    ln = first_exit(roads, (base + d * 0.3)[None, :], d[None, :], MOUTH_FUNCS, 10.0, 0.25, np.array([True]))[0]
                    score = ln - 0.01 * abs(ang)
                    if best is None or score > best[0]:
                        best = (score, ln, d)
                _, ln, d = best
                if ln >= 1.5:
                    length = min(ln + 0.3, 8.0)
                    probe = base + d * min(2.5, length / 2)
                    pn = np.array([-d[1], d[0]])
                    wl_ = first_exit(roads, probe[None, :], pn[None, :], MOUTH_FUNCS, 8.0, 0.2, np.array([True]))[0]
                    wr_ = first_exit(roads, probe[None, :], -pn[None, :], MOUTH_FUNCS, 8.0, 0.2, np.array([True]))[0]
                    wdt = min(wl_ + wr_, 12.0, (j - i + 1) * STEP + 4.0)
                    cshift = (wl_ - wr_) / 2 if wl_ + wr_ <= 12 else 0
                    start = base - d * 1.0 + pn * cshift
                    # skip when the "side road" is the circuit itself further along (corners, parallel stretches)
                    far = np.abs(((np.arange(n2) - mid + n2 // 2) % n2) - n2 // 2) > 4
                    on_route = False
                    for f in (0.6, 1.0):
                        q = start + d * (length + 1.0) * f
                        if np.any(far & (np.hypot(*(centre - q).T) < half + 0.3)):
                            on_route = True
                    if on_route:
                        i = j + 1
                        continue
                    sp = next((p for p in roads if p.func in MOUTH_FUNCS and p.contains(probe[None, :])[0]), None)
                    kind = surface_kind(sp.p, sec[mid] == "park") if sp else surf[mid]
                    if wdt >= 1.5:
                        mouths.append(
                            (
                                round(start[0], 1),
                                round(start[1], 1),
                                round(math.atan2(d[1], d[0]), 3),
                                round(length + 1.0, 1),
                                round(wdt, 1),
                                kind,
                            )
                        )
            i = j + 1

    for mx, my, hdg, mw, kind in EXTRA_MOUTHS:
        d = np.array([math.cos(math.radians(hdg)), math.sin(math.radians(hdg))])
        p = np.array([mx, my])
        # back along the side road to the race road edge, then 1 m under it (like the detected mouths)
        for _ in range(60):
            q = p - d * 0.25
            k = int(np.argmin(np.hypot(*(centre - q).T)))
            if np.hypot(*(centre[k] - q)) < half[k]:
                break
            p = q
        start = p - d * 1.0
        mouths.append((round(start[0], 1), round(start[1], 1), round(math.atan2(d[1], d[0]), 3), 9.0, mw, kind))
    # one mouth per side road: the loop's seam and both road sides can find the same one
    merged = []
    for m in sorted(mouths, key=lambda m: -m[4]):
        if all(math.hypot(m[0] - o[0], m[1] - o[1]) > 3.0 for o in merged):
            merged.append(m)
    mouths = merged

    # ── corners: heading change over +-8 m; tyre stacks where the outside has no paved run-off ──
    head = np.unwrap(np.arctan2(tan[:, 1], tan[:, 0]))
    k8 = int(8 / STEP)
    turn = np.array([head[(i + k8) % n2] - head[i - k8] for i in range(n2)])
    turn = (turn + math.pi) % (2 * math.pi) - math.pi
    tyres = []
    used = np.zeros(n2, bool)
    for i in np.argsort(-np.abs(turn)):
        if abs(turn[i]) < math.radians(55) or used[i]:
            continue
        lo, hi = i - 12, i + 12
        used[np.arange(lo, hi + 1) % n2] = True
        sign = -1 if turn[i] > 0 else 1  # outside of a left turn is the right side
        row = []
        print(f"  corner at ({centre[i][0]:.0f}, {centre[i][1]:.0f}) turn {math.degrees(turn[i]):.0f} deg", end="")
        for k in range(-6, 7, 3):
            j = (i + k) % n2
            out = nrm[j] * sign
            near_probe = np.vstack([centre[j] + out * (half[j] + d) for d in (0.8, 1.6)])
            paved = classify(roads, near_probe, MOUTH_FUNCS | {"parkeervlak", "voetpad", "inrit"}).any()
            if paved:
                row = []
                break
            # a ditch just past the edge: the stacks stand on its bank, else 1.6 m out on the verge
            wet = classify(water, np.vstack([centre[j] + out * (half[j] + d) for d in (1.2, 2.0, 2.8)]), wfun).any()
            p = centre[j] + out * (half[j] + (0.6 if wet else 1.6))
            row.append((round(p[0], 1), round(p[1], 1)))
        print("" if row else " (paved outside: no tyres)")
        tyres += row

    # ── give-way teeth ──
    give = []
    for gx, gy, hside, facing in GIVE_WAY:
        k = int(np.argmin(np.hypot(*(centre - np.array([gx, gy])).T)))
        give.append((round(s[k], 1), hside, facing))

    # ── start line ──
    ks = int(np.argmin(np.hypot(*(centre - np.array(START_AT)).T)))
    start_s = round(s[ks], 1)

    # ── culverts: a BGT ditch reaching the road (the road is built over it, the water stays beside it) ──
    wet = {}
    for name, sign in (("l", 1), ("r", -1)):
        probes = [centre + nrm * (sign * (half * f + d))[:, None] for f, d in ((0.0, 0.0), (0.5, 0.0), (1.0, 0.3), (1.0, 0.9))]
        hit = np.zeros(n2, bool)
        for q in probes:
            hit |= classify(water, q, wfun)
        wet[name] = hit & ~widened
    wet_any = wet["l"] | wet["r"]
    culverts = []
    i = 0
    while i < n2:
        if not wet_any[i]:
            i += 1
            continue
        j = i
        while j + 1 < n2 and wet_any[j + 1]:
            j += 1
        mid = (i + j) // 2
        side = (1 if wet["l"][i : j + 1].any() else 0) + (2 if wet["r"][i : j + 1].any() else 0)
        side = {1: -1, 2: 1, 3: 0}[side]  # -1 left, 1 right, 0 both (driving direction)
        length = max(3.0, (j - i + 1) * STEP + 1.0)
        culverts.append((round(centre[mid][0], 1), round(centre[mid][1], 1), round(min(length, 12.0), 1), side))
        print(f"  culvert at ({centre[mid][0]:.0f}, {centre[mid][1]:.0f}) {length:.0f} m, side {side}")
        i = j + 1

    # ── simplify the centreline: keep corners and every attribute change ──
    w_r = np.round(width, 1)
    # hysteresis on the width so it does not flip by 0.1 m every metre
    w_keep = w_r.copy()
    for i in range(1, n2):
        w_keep[i] = w_keep[i - 1] if abs(w_r[i] - w_keep[i - 1]) < 0.2 else w_r[i]
    attrs = [(w_keep[i], surf[i], int(kerb["l"][i]), int(kerb["r"][i])) for i in range(n2)]
    keep = np.zeros(n2, bool)
    keep[0] = True
    for i in range(n2):
        if attrs[i] != attrs[i - 1]:
            keep[i] = True
    # Douglas-Peucker between kept points (0.04 m), max 30 m segments
    def dp(a, b):
        if b - a < 2:
            return
        idx = np.arange(a + 1, b)
        pa, pb = centre[a], centre[b % n2]
        ab = pb - pa
        L = np.hypot(*ab)
        rel = centre[idx] - pa
        d = np.abs(ab[0] * rel[:, 1] - ab[1] * rel[:, 0]) / max(L, 1e-9)
        k = int(np.argmax(d))
        if d[k] > 0.04 or L > 30:
            keep[idx[k]] = True
            dp(a, idx[k])
            dp(idx[k], b)

    kept = list(np.nonzero(keep)[0])
    for a, b in zip(kept, kept[1:] + [kept[0] + n2]):
        dp(a, b)
    rows = []
    for i in np.nonzero(keep)[0]:
        rows.append((round(centre[i][0], 1), round(centre[i][1], 1), w_keep[i], surf[i], int(kerb["l"][i]), int(kerb["r"][i])))
    # drop exact duplicates after rounding
    dedup = []
    for r in rows:
        if dedup and dedup[-1][0] == r[0] and dedup[-1][1] == r[1]:
            continue
        dedup.append(r)
    if dedup[-1][:2] == dedup[0][:2]:
        dedup.pop()
    rows = dedup
    # s along the written (rounded, simplified) polyline: re-project the s-based items onto it
    rxy = np.array([[r[0], r[1]] for r in rows])
    rs = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(np.vstack([rxy, rxy[:1]]), axis=0).T))])
    lap = rs[-1]

    def remap(sv):
        # s on the dense line -> s on the written line (both start at the same point)
        return round(float(sv) * lap / total, 1)

    tables = [(remap(a), remap(b), k) for a, b, k in tables]
    give = [(remap(a), h, f) for a, h, f in give]
    start_s = remap(start_s)

    write(out_path, rows, lap, start_s, tables, mouths, give, tyres, culverts)
    print(
        f"{TRACK_NAME}: {lap:.1f} m/lap, {len(rows)} points, {len(tables)} tables, {len(mouths)} mouths, "
        f"{len(tyres)} tyre stacks, {len(give)} give-way lines, start at s={start_s}, {len(culverts)} culverts -> {out_path}"
    )
    if plot_path:
        plot(plot_path, rows, roads, water, tables, mouths, tyres, rxy, rs)


def write(path, rows, lap, start_s, tables, mouths, give, tyres, culverts):
    L = []
    L.append("-- AUTO-GENERATED by tools/circuit_to_luau.py. Do not edit by hand.")
    L.append("-- Sources: centreline OpenStreetMap contributors (ODbL) and, for the new service path, the PDOK orthophoto;")
    L.append("-- widths, surfaces, kerbs, speed tables, side roads and ditches from the BGT (Basisregistratie")
    L.append("-- Grootschalige Topografie, PDOK, CC0).")
    L.append("-- Units: metres, +x = east, +y = north (origin 52.1016 N 4.3415 E). Closed loop, clockwise, no repeated")
    L.append("-- closing point. s = metres along the route from route[1].")
    L.append("-- route   = { x, y, width, surface, kerbLeft, kerbRight } in driving order")
    L.append("--   surface: k clinker brick, b concrete pavers, t tiles, a asphalt, p car-park asphalt, f grey bike path,")
    L.append("--            r red cycle path;  kerb: 0 none (open / mouth / verge), 1 flush edge band, 2 raised kerb")
    L.append("-- tables  = { s0, s1, surface } speed tables and junction plateaus (real BGT extent along the route)")
    L.append("-- mouths  = { x, y, heading (rad, atan2 dy dx), length, width, surface } side-road / driveway stubs")
    L.append("-- giveWay = { s, half (0 all, -1 left, 1 right), facing (1 = race direction gives way) }")
    L.append("-- tyres   = { x, y } tyre stacks on the outside of sharp corners without a paved run-off")
    L.append("-- culverts = { x, y, length, side (-1 left, 1 right, 0 both) } where a ditch reaches the road: railings")
    L.append("return {")
    L.append(f'\ttrackName = "{TRACK_NAME}",')
    L.append("\tisLoop = true,")
    L.append(f"\tlaps = {LAPS},")
    L.append(f"\tlengthM = {lap:.1f},")
    L.append(f"\tstartS = {start_s},")
    L.append("\troute = {")
    for r in rows:
        L.append(f'\t\t{{ {fmt(r[0])}, {fmt(r[1])}, {fmt(r[2])}, "{r[3]}", {r[4]}, {r[5]} }},')
    L.append("\t},")
    L.append("\ttables = {")
    for a, b, k in tables:
        L.append(f'\t\t{{ {fmt(a)}, {fmt(b)}, "{k}" }},')
    L.append("\t},")
    L.append("\tmouths = {")
    for m in mouths:
        L.append(f'\t\t{{ {fmt(m[0])}, {fmt(m[1])}, {fmt(m[2])}, {fmt(m[3])}, {fmt(m[4])}, "{m[5]}" }},')
    L.append("\t},")
    L.append("\tgiveWay = {")
    for a, h, f in give:
        L.append(f"\t\t{{ {fmt(a)}, {h}, {f} }},")
    L.append("\t},")
    L.append("\ttyres = {")
    for x, y in tyres:
        L.append(f"\t\t{{ {fmt(x)}, {fmt(y)} }},")
    L.append("\t},")
    L.append("\tculverts = {")
    for x, y, ln, sd in culverts:
        L.append(f"\t\t{{ {fmt(x)}, {fmt(y)}, {fmt(ln)}, {sd} }},")
    L.append("\t},")
    L.append("}")
    open(path, "w").write("\n".join(L) + "\n")


def fmt(v):
    v = float(v)
    if v == int(v):
        return str(int(v))
    return f"{v:.3f}".rstrip("0").rstrip(".") if abs(v) < 10 and v != round(v, 1) else f"{v:.1f}"


def plot(path, rows, roads, water, tables, mouths, tyres, rxy, rs):
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Polygon as MP

    fig, ax = plt.subplots(figsize=(18, 18))
    for p in roads:
        c = {"rijbaan lokale weg": "#ddb", "fietspad": "#cce", "parkeervlak": "#ccf", "voetpad": "#eee"}.get(p.func, "#f4f4f4")
        ax.add_patch(MP(p.ring, closed=True, fc=c, ec="#999", lw=0.3))
    for p in water:
        ax.add_patch(MP(p.ring, closed=True, fc="#9cf", ec="none"))
    xy = np.array([[r[0], r[1]] for r in rows])
    w = np.array([r[2] for r in rows])
    t = np.roll(xy, -1, 0) - np.roll(xy, 1, 0)
    t /= np.hypot(*t.T)[:, None]
    nn = np.column_stack([-t[:, 1], t[:, 0]])
    lft = xy + nn * (w / 2)[:, None]
    rgt = xy - nn * (w / 2)[:, None]
    ax.plot(*np.vstack([lft, lft[:1]]).T, "r-", lw=0.6)
    ax.plot(*np.vstack([rgt, rgt[:1]]).T, "b-", lw=0.6)
    ax.plot(*np.vstack([xy, xy[:1]]).T, "k-", lw=0.3)
    for m in mouths:
        x, y, h, ln, wd, _ = m
        d = np.array([math.cos(h), math.sin(h)])
        pn = np.array([-d[1], d[0]])
        a = np.array([x, y])
        quad = [a + pn * wd / 2, a + pn * wd / 2 + d * ln, a - pn * wd / 2 + d * ln, a - pn * wd / 2]
        ax.add_patch(MP(quad, closed=True, fc="none", ec="g", lw=0.8))
    for x, y in tyres:
        ax.plot(x, y, "ko", ms=3)
    for a, b, _ in tables:
        for sv in (a, b):
            k = int(np.searchsorted(rs, sv)) % len(xy)
            ax.plot(*xy[k], "m+", ms=8)
    ax.set_aspect("equal")
    zoom = os.environ.get("CIRCUIT_ZOOM")
    x0, x1, y0, y1 = [float(v) for v in zoom.split(",")] if zoom else (-180, 250, -200, 230)
    ax.set_xlim(x0, x1)
    ax.set_ylim(y0, y1)
    fig.savefig(path, dpi=110)


if __name__ == "__main__":
    main()
