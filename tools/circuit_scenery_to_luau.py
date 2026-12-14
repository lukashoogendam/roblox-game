"""Roadside scenery along the 'Clubronde' race circuit -> src/build/RaceSceneryData.luau.

Usage (from the repo root):  python3 -I tools/circuit_scenery_to_luau.py [--fetch]

Everything here sits OUTSIDE the race road (the track builder owns the road surface, kerbs and markings) and
skips what the club map already builds (SiteData trees, lamps, bollards, fences; BagData houses within the
club map radius). Sources, all cached under assets/notes/race/circuit/ (gitignored):
  - the circuit polyline: short/routes/S1b_parkronde_recht.json (ROUTE_JSON, driving order, street names) and
    its in-game road widths from src/build/RaceTrackData.luau (run tools/circuit_to_luau.py first)
  - BGT (Kadaster/PDOK, CC0), current records only (eind_registratie null): paal, bord, straatmeubilair, kast,
    bak, vegetatieobject_punt, scheiding_lijn, waterdeel, wegdeel, ondersteunendwegdeel, begroeidterreindeel,
    overbruggingsdeel, kunstwerkdeel_lijn  (geodata/bgt/, plus scenery/ for the parts fetched here)
  - Den Haag open data traffic signs (NDW source): RVV code per sign post
  - AHN4 0.5 m DSM/DTM (PDOK WCS): tree heights (DSM - DTM around each tree point)
  - 3D BAG (3dbag.nl, CC BY 4.0) tiles in assets/notes/race/raw/: buildings along the route BagData lacks
  - hand placements read from the street photos and the PDOK orthophoto (marked 'photo' below)
--fetch downloads the missing caches (PDOK BGT scheiding_lijn for the north side, AHN DSM/DTM): a few small
requests. Never touches overpass-api.de.
Output units: metres, +x east, +y north (tools/geo.py origin), rounded to 0.1 m.
"""
import glob
import json
import math
import os
import re
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from circuit_to_luau import PERIMETER_WALL  # noqa: E402
from geo import rd_to_local, wgs_to_local, wgs_to_rd  # noqa: E402

ROOT = os.path.dirname(HERE)
CIRC = os.path.join(ROOT, "assets/notes/race/circuit")
BGT = os.path.join(CIRC, "geodata/bgt")
CACHE = os.path.join(CIRC, "scenery")
RAW = os.path.join(ROOT, "assets/notes/race/raw")
OUT = os.path.join(ROOT, "src/build/RaceSceneryData.luau")
UA = {"User-Agent": "svc-map-research/1.0"}

BAND = 40.0  # metres from the centreline: roadside scenery zone
# Owner decision (S1b 'Parkronde recht'): the short loop round the park, straight up Van Brienenlaan from the bridge
# corner; the same route file as tools/circuit_to_luau.py (route A via the N44 junction was the previous circuit)
ROUTE_JSON = os.path.join(CIRC, "short/routes/S1b_parkronde_recht.json")
TRACK_DATA = os.path.join(ROOT, "src/build/RaceTrackData.luau")
CLEAR = 0.9  # extra metres kept free beside the in-game road edge
TREE_CLEAR = 1.5  # metres from the in-game road edge to a tree trunk (RaceScenery checks again in game)
CLUB_RADIUS = 250  # MapBuilder MAP_RADIUS: BagData houses inside it are already built
GROUND_HALF = 320  # MapBuilder snow square
CARPARK = (-145, 5, 20, 135)  # x0, x1, y0, y1: the club car park (Site builds it)

# photo: the neighbours' perimeter wall along the new path (digitised on the PDOK orthophoto, shared with the
# track generator), built as a plain dark fence: no detail, no name
PERIMETER = PERIMETER_WALL
# their grounds behind it: no buildings, paving, signs or hedges from there (rough outline, the wall on our side)
COMPOUND = PERIMETER_WALL[1:-1][::-1] + [(49.5, -190), (140, -308), (165, -343), (282, -258), (205, -125),
                                        (172, -100.5), (147, -105.5), (140, -112), (133, -121.5), (121.3, -118.2)]
# photo 01 (x59 y205, heading 328): E1 'alleen in de vakken' + fingerpost 'SVC 08' / 'PARK MARLOT' on the
# wildflower island at the Van Brienenlaan / Waalsdorperlaan corner (BGT sign post 57.0, 219.1)
FINGERPOST = {"x": 57.0, "y": 219.1, "arms": [("SVC '08", -1.0, -0.15), ("PARK MARLOT", 0.95, 0.3)]}
# photo 10 (x-155 y68): G11 (verplicht fietspad) where the canal path starts at the bridge corner
G11 = [(-154.5, 65.8, -0.5, 0.87)]


# ── helpers ─────────────────────────────────────────────────────────────────


def r1(v):
    return round(v + 0.0, 1)


def load_bgt(name, folder=BGT):
    path = os.path.join(folder, name + ".geojson")
    if not os.path.exists(path):
        return []
    feats = json.load(open(path))["features"]
    return [f for f in feats if not f["properties"].get("eind_registratie")]


def to_local_pts(coords):
    return [wgs_to_local(c[1], c[0]) for c in coords]


def point_local(f):
    c = f["geometry"]["coordinates"]
    return wgs_to_local(c[1], c[0])


def outer_rings(f):
    g = f["geometry"]
    if g["type"] == "Polygon":
        return [to_local_pts(g["coordinates"][0])]
    if g["type"] == "MultiPolygon":
        return [to_local_pts(p[0]) for p in g["coordinates"]]
    return []


def seg_dist(px, py, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    l2 = dx * dx + dy * dy
    t = 0.0 if l2 == 0 else max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / l2))
    qx, qy = ax + t * dx, ay + t * dy
    return math.hypot(px - qx, py - qy), t


def point_in_poly(x, y, pts):
    inside = False
    j = len(pts) - 1
    for i in range(len(pts)):
        xi, yi = pts[i]
        xj, yj = pts[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            inside = not inside
        j = i
    return inside


def poly_area(pts):
    a = 0.0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        a += x1 * y2 - x2 * y1
    return abs(a) / 2


def simplify(pts, tol):
    if len(pts) < 3:
        return pts
    ax, ay = pts[0]
    bx, by = pts[-1]
    best, idx = -1.0, 0
    for i in range(1, len(pts) - 1):
        d, _ = seg_dist(pts[i][0], pts[i][1], ax, ay, bx, by)
        if d > best:
            best, idx = d, i
    if best <= tol:
        return [pts[0], pts[-1]]
    return simplify(pts[: idx + 1], tol)[:-1] + simplify(pts[idx:], tol)


# ── the circuit ─────────────────────────────────────────────────────────────


def track_rows():
    """(x, y, width) of the built race road, from the generated RaceTrackData.luau"""
    text = open(TRACK_DATA).read()
    block = text.split("route = {", 1)[1].split("\n\t},", 1)[0]
    return [(float(a), float(b), float(c)) for a, b, c in re.findall(r"\{ (-?[\d.]+), (-?[\d.]+), ([\d.]+),", block)]


class Route:
    def __init__(self, path):
        d = json.load(open(path))
        scouted = d["points"]
        # the built race road (RaceTrackData: re-centred on the kerbs, real in-game widths), each point carrying the
        # street name and road class of the nearest scouted route point
        self.p = []
        self.half = []
        for x, y, w in track_rows():
            near = min(scouted, key=lambda q: (q["x"] - x) ** 2 + (q["y"] - y) ** 2)
            self.p.append({"x": x, "y": y, "street": near["street"], "highway": near["highway"]})
            self.half.append(w / 2)
        self.n = len(self.p)
        self.tables = d.get("features_on_route", [])
        # coarse grid of segment indices for fast lookups
        self.grid = {}
        for i in range(self.n):
            a, b = self.p[i], self.p[(i + 1) % self.n]
            for t in (0, 0.5, 1):
                x, y = a["x"] + (b["x"] - a["x"]) * t, a["y"] + (b["y"] - a["y"]) * t
                for gx in range(int(x // 50) - 1, int(x // 50) + 2):
                    for gy in range(int(y // 50) - 1, int(y // 50) + 2):
                        self.grid.setdefault((gx, gy), set()).add(i)

    def nearest(self, x, y):
        """(distance, segment index, signed side: + = right of the driving direction, half width there)"""
        cand = self.grid.get((int(x // 50), int(y // 50)))
        if not cand:
            return self.scan(x, y, range(self.n))
        best = self.scan(x, y, cand)
        # the grid holds every segment within ~50 m; beyond that only an exact scan is reliable
        return best if best[0] <= 50 else self.scan(x, y, range(self.n))

    def scan(self, x, y, idxs):
        best = (1e9, 0, 0.0, 0.0)
        for i in idxs:
            a, b = self.p[i], self.p[(i + 1) % self.n]
            d, t = seg_dist(x, y, a["x"], a["y"], b["x"], b["y"])
            if d < best[0]:
                cross = (b["x"] - a["x"]) * (y - a["y"]) - (b["y"] - a["y"]) * (x - a["x"])
                half = self.half[i] + (self.half[(i + 1) % self.n] - self.half[i]) * t
                best = (d, i, -1.0 if cross > 0 else 1.0, half)
        return best

    def clearance(self, x, y):
        """metres from the in-game road edge (negative = on the road)"""
        d, _, _, half = self.nearest(x, y)
        return d - half

    def direction(self, i):
        a, b = self.p[i], self.p[(i + 1) % self.n]
        dx, dy = b["x"] - a["x"], b["y"] - a["y"]
        n = math.hypot(dx, dy) or 1
        return dx / n, dy / n

    def street(self, i):
        return self.p[i]["street"]


# ── what the club map already builds ───────────────────────────────────────


def load_site():
    """SiteData points by kind and fence polylines."""
    pts, fences, surfaces = {}, [], []
    text = open(os.path.join(ROOT, "src/build/SiteData.luau")).read()
    for line in text.splitlines():
        m = re.match(r'\s*\{ k = "(\w+)", g = "(\w+)", c = \{ (.*?) \}(,|\s*\})', line)
        if not m:
            continue
        kind, g = m.group(1), m.group(2)
        coords = [(float(a), float(b)) for a, b in re.findall(r"\{(-?[\d.]+), (-?[\d.]+)\}", m.group(3))]
        if g == "pt" and coords:
            pts.setdefault(kind, []).append(coords[0])
        elif g == "pg" and kind == "bridge_deck" and coords:
            n = len(coords)
            pts.setdefault(kind, []).append((sum(c[0] for c in coords) / n, sum(c[1] for c in coords) / n))
        elif kind == "fence":
            fences.append(coords)
        elif g == "pg" and kind in (
            "road_area",
            "footpath_area",
            "parking_bay_area",
            "cyclepath_area",
            "half_paved_gravel",
            "paved_open",
            "paved_closed",
            "unpaved",
        ):
            surfaces.append(coords)
    return pts, fences, surfaces


def load_pitches():
    """ClubData pitch outlines (football, tennis, basketball): no scenery fence may cross a pitch."""
    polys = []
    text = open(os.path.join(ROOT, "src/build/ClubData.luau")).read()
    for line in text.splitlines():
        if 'kind = "pitch_' not in line:
            continue
        m = re.search(r"pts = \{ (.*) \}", line)
        if m:
            polys.append([(float(a), float(b)) for a, b in re.findall(r"\{(-?[\d.]+), (-?[\d.]+)\}", m.group(1))])
    return polys


def in_poly(x, y, poly):
    c = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi:
            c = not c
        j = i
    return c


def seg_point_dist(x, y, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    t = 0.0 if dx == 0 and dy == 0 else max(0.0, min(1.0, ((x - a[0]) * dx + (y - a[1]) * dy) / (dx * dx + dy * dy)))
    return math.hypot(x - (a[0] + t * dx), y - (a[1] + t * dy))


def near_pitch(x, y, pitches, margin=2.0):
    for poly in pitches:
        if in_poly(x, y, poly):
            return True
        if any(seg_point_dist(x, y, poly[i - 1], poly[i]) < margin for i in range(len(poly))):
            return True
    return False


def load_bagdata():
    built, ids = set(), set()
    text = open(os.path.join(ROOT, "src/build/BagData.luau")).read()
    for m in re.finditer(r'id = "(\d+)".*?pts = \{ (.*?) \} \}', text):
        coords = [(float(a), float(b)) for a, b in re.findall(r"\{(-?[\d.]+), (-?[\d.]+)\}", m.group(2))]
        ids.add(m.group(1))
        cx = sum(c[0] for c in coords) / len(coords)
        cy = sum(c[1] for c in coords) / len(coords)
        if math.hypot(cx, cy) <= CLUB_RADIUS + 5:
            built.add(m.group(1))
    return built, ids


class PointSet:
    def __init__(self, pts, cell=5.0):
        self.cell = cell
        self.g = {}
        for x, y in pts:
            self.g.setdefault((int(x // cell), int(y // cell)), []).append((x, y))

    def near(self, x, y, r):
        c = self.cell
        for i in range(int((x - r) // c), int((x + r) // c) + 1):
            for j in range(int((y - r) // c), int((y + r) // c) + 1):
                for px, py in self.g.get((i, j), ()):
                    if (px - x) ** 2 + (py - y) ** 2 <= r * r:
                        return True
        return False

    def add(self, x, y):
        self.g.setdefault((int(x // self.cell), int(y // self.cell)), []).append((x, y))


# ── fetching (only with --fetch, cached) ───────────────────────────────────


def local_bbox_wgs(x0, x1, y0, y1):
    from geo import ORIGIN

    k = 111320 * math.cos(math.radians(ORIGIN[0]))
    lons = [ORIGIN[1] + x / k for x in (x0, x1)]
    lats = [ORIGIN[0] + y / 110540 for y in (y0, y1)]
    return min(lons), min(lats), max(lons), max(lats)


def fetch_bgt(coll, name, box):
    out = os.path.join(CACHE, name + ".geojson")
    if os.path.exists(out):
        return
    lon0, lat0, lon1, lat1 = local_bbox_wgs(*box)
    url = (
        f"https://api.pdok.nl/lv/bgt/ogc/v1/collections/{coll}/items?f=json&limit=1000"
        f"&bbox={lon0:.6f},{lat0:.6f},{lon1:.6f},{lat1:.6f}"
    )
    feats, page = [], 0
    while url and page < 10:
        req = urllib.request.Request(url, headers={**UA, "Accept": "application/geo+json"})
        d = json.loads(urllib.request.urlopen(req, timeout=90).read())
        feats += d.get("features", [])
        url = next((lk["href"] for lk in d.get("links", []) if lk.get("rel") == "next"), None)
        page += 1
        time.sleep(0.5)
    json.dump({"type": "FeatureCollection", "features": feats}, open(out, "w"))
    print("fetched", coll, len(feats), "features in", page, "pages")


def ahn_box():
    corners = [(-200, -430), (430, -430), (-200, 260), (430, 260)]
    rd = []
    from geo import ORIGIN

    k = 111320 * math.cos(math.radians(ORIGIN[0]))
    for x, y in corners:
        rd.append(wgs_to_rd(ORIGIN[0] + y / 110540, ORIGIN[1] + x / k))
    x0 = math.floor(min(p[0] for p in rd))
    y0 = math.floor(min(p[1] for p in rd))
    x1 = math.ceil(max(p[0] for p in rd))
    y1 = math.ceil(max(p[1] for p in rd))
    return x0, y0, x1, y1


def fetch_ahn():
    x0, y0, x1, y1 = ahn_box()
    for cov in ("dsm_05m", "dtm_05m"):
        out = os.path.join(CACHE, f"ahn_{cov}.tif")
        if os.path.exists(out):
            continue
        url = (
            "https://service.pdok.nl/rws/ahn/wcs/v1_0?service=WCS&request=GetCoverage&version=2.0.1"
            f"&coverageId={cov}&subset=x({x0},{x1})&subset=y({y0},{y1})&format=image/tiff"
        )
        data = urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=180).read()
        if data[:2] not in (b"II", b"MM"):
            raise SystemExit("AHN: not a TIFF: " + data[:300].decode("latin1"))
        open(out, "wb").write(data)
        print("fetched", cov, len(data) // 1024, "kB")
        time.sleep(1)


class Ahn:
    def __init__(self):
        self.ok = False
        try:
            import numpy as np
            from PIL import Image
        except ImportError:
            return
        dsm = os.path.join(CACHE, "ahn_dsm_05m.tif")
        dtm = os.path.join(CACHE, "ahn_dtm_05m.tif")
        if not (os.path.exists(dsm) and os.path.exists(dtm)):
            return

        def load(p):
            a = np.array(Image.open(p), dtype=np.float32)
            a[(a > 1e30) | (a < -1e3)] = np.nan
            return a

        self.np = np
        self.dsm, self.dtm = load(dsm), load(dtm)
        self.x0, _, _, self.y1 = ahn_box()
        self.ok = True

    def tree_height(self, x, y):
        """canopy top (DSM max within 2.5 m) over the ground (DTM median within 6 m), or None"""
        if not self.ok:
            return None
        np = self.np
        from geo import ORIGIN

        k = 111320 * math.cos(math.radians(ORIGIN[0]))
        rx, ry = wgs_to_rd(ORIGIN[0] + y / 110540, ORIGIN[1] + x / k)
        c = int((rx - self.x0) / 0.5)
        r = int((self.y1 - ry) / 0.5)
        h, w = self.dsm.shape
        if not (12 <= r < h - 12 and 12 <= c < w - 12):
            return None
        top = self.dsm[r - 5 : r + 6, c - 5 : c + 6]
        ground = self.dtm[r - 12 : r + 13, c - 12 : c + 13]
        if np.all(np.isnan(top)) or np.all(np.isnan(ground)):
            return None
        return float(np.nanmax(top) - np.nanmedian(ground))


# ── 3D BAG ─────────────────────────────────────────────────────────────────


def bag_features():
    seen = {}
    files = sorted(glob.glob(os.path.join(RAW, "bag_*.json"))) + [os.path.join(RAW, "club_bag_dump.json")]
    for path in files:
        if not os.path.exists(path):
            continue
        d = json.load(open(path))
        tr = (d.get("metadata") or {}).get("transform")
        feats = d.get("features") or ([d] if "CityObjects" in d else [])
        for f in feats:
            ftr = (f.get("metadata") or {}).get("transform") or tr
            if not ftr:
                continue
            (sx, sy, sz), (tx, ty, tz) = ftr["scale"], ftr["translate"]
            verts = f["vertices"]
            for oid, o in f["CityObjects"].items():
                if o["type"] != "Building":
                    continue
                bid = oid.split(".")[-1].replace("NL.IMBAG.Pand.", "")
                if bid in seen:
                    continue
                geo = [g for g in o.get("geometry", []) if str(g.get("lod")) == "0"]
                if not geo:
                    continue
                ring = geo[0]["boundaries"][0][0]
                pts = [rd_to_local(verts[i][0] * sx + tx, verts[i][1] * sy + ty) for i in ring]
                a = o.get("attributes", {})
                seen[bid] = (pts, a)
    return seen


# ── main ───────────────────────────────────────────────────────────────────


def main():
    fetch = "--fetch" in sys.argv
    os.makedirs(CACHE, exist_ok=True)
    if fetch:
        # the 1 km scheiding_lijn cache stops at y = 148 (a page limit): the Van Brienenlaan side again
        fetch_bgt("scheiding_lijn", "scheiding_lijn_north", (-200, 200, 100, 270))
        fetch_ahn()

    route = Route(ROUTE_JSON)
    site_pts, site_fences, site_surfaces = load_site()
    site_trees = PointSet(site_pts.get("tree", []))
    site_lamps = PointSet(
        site_pts.get("street_light", []) + site_pts.get("carpark_lamp", []) + site_pts.get("floodlight_mast", [])
    )
    site_bollards = PointSet(site_pts.get("bollard", []))
    bag_built, bag_ids = load_bagdata()
    ahn = Ahn()
    stats = {}

    def keep(x, y, need=CLEAR, band=BAND):
        d, i, side, half = route.nearest(x, y)
        return d <= band and d - half >= need, i, side, d

    # ── BGT points ──
    signs_dh = []
    p = os.path.join(CIRC, "geodata/denhaag/verkeersborden_r1500.geojson")
    if os.path.exists(p):
        for f in json.load(open(p))["features"]:
            x, y = point_local(f)
            if route.nearest(x, y)[0] < BAND + 25:
                signs_dh.append((x, y, f["properties"]["rvv"], f["properties"].get("zijde")))

    # register signs (Den Haag side): one pole per group within 1 m, at most two plates, facing 'zijde'
    dh_poles = []
    for x, y, code, zd in signs_dh:
        ok, i, side, d = keep(x, y, 0.6)
        if not ok or point_in_poly(x, y, COMPOUND):
            continue
        g = next((g for g in dh_poles if math.hypot(g[0] - x, g[1] - y) < 1.0), None)
        if g is None:
            face = {"N": (0, 1), "Z": (0, -1), "O": (1, 0), "W": (-1, 0)}.get(zd or "", (0, 1))
            dh_poles.append([x, y, face[0], face[1], [code]])
        elif code not in g[4] and len(g[4]) < 2:
            g[4].append(code)

    lamps, bollards, signs, furniture, cabinets = [], [], [], [], []
    for f in load_bgt("paal"):
        x, y = point_local(f)
        t = f["properties"].get("plus_type")
        ok, i, side, d = keep(x, y, 0.3)
        if not ok and t in ("lichtmast", "verkeersbordpaal") and d <= BAND:
            # Waalsdorperlaan's lamps and sign posts stand right on the kerb line: step them off the
            # (OSM-centred) race road by at most 2.5 m, perpendicular to it, rather than lose them
            dd, i, side, half = route.nearest(x, y)
            push = half + 0.6 - dd
            if 0 < push <= 2.5:
                fx, fy = route.direction(i)
                x, y = x + fy * side * push, y - fx * side * push
                ok, i, side, d = keep(x, y, 0.3)
        if not ok:
            continue
        fx, fy = route.direction(i)
        # face the road: right of the direction is (fy, -fx); a post on the right side faces left
        nx, ny = -fy * side, fx * side
        if t == "lichtmast":
            if site_lamps.near(x, y, 3.0):
                continue
            lamps.append((x, y, nx, ny, 1 if d < 14 else 0))
        elif t in ("afsluitpaal", "poller"):
            if site_bollards.near(x, y, 1.5):
                continue
            bollards.append((x, y))
        elif t == "verkeersbordpaal":
            if any(math.hypot(g[0] - x, g[1] - y) < 2.5 for g in dh_poles):
                continue  # the register's own sign group stands here (placed below)
            if math.hypot(x - FINGERPOST["x"], y - FINGERPOST["y"]) < 0.8:
                continue  # the fingerpost pole (placed by hand below)
            # no register for these: a street-name plate (photo 01)
            signs.append((x, y, nx, ny, "name:" + route.street(i)))
        # (signal poles, haltepaal and other rare post types: none along this route, not modelled)
    for x, y, fx, fy, codes in dh_poles:
        signs.append((x, y, fx, fy, "+".join(codes)))
    for f in load_bgt("bord"):
        x, y = point_local(f)
        ok, i, side, d = keep(x, y, 0.3)
        if ok:
            furniture.append((x, y, "wegwijzer" if f["properties"].get("plus_type") == "wegwijzer" else "info"))
    for name in ("straatmeubilair", "bak"):
        for f in load_bgt(name):
            x, y = point_local(f)
            ok, i, side, d = keep(x, y, 0.5)
            if ok:
                furniture.append((x, y, f["properties"].get("plus_type") or name))
    for f in load_bgt("kast"):
        x, y = point_local(f)
        ok, i, side, d = keep(x, y, 0.5)
        if ok:
            cabinets.append((x, y, f["properties"].get("plus_type") or "kast"))

    # ── trees ──
    trees = []
    heights = []
    for f in load_bgt("vegetatieobject_punt"):
        x, y = point_local(f)
        ok, i, side, d = keep(x, y, TREE_CLEAR)
        if not ok or site_trees.near(x, y, 1.5):
            continue
        h = ahn.tree_height(x, y)
        src = "ahn"
        if h is None or h < 3 or h > 32:
            h = 11.0 if d < 15 else 14.0
            src = "default"
        heights.append(src)
        trees.append((x, y, min(26.0, max(5.0, h)), d))
    stats["tree heights from AHN"] = sum(1 for s in heights if s == "ahn")

    # ── fences and walls ──
    pitches = load_pitches()
    fence_src = load_bgt("scheiding_lijn") + load_bgt("scheiding_lijn_north", CACHE)
    site_fence_pts = PointSet([p for line in site_fences for p in line] + densify_all(site_fences, 1.0))
    seen_fence = set()
    fences = []
    for f in fence_src:
        lid = f["properties"].get("lokaal_id")
        if lid in seen_fence:
            continue
        seen_fence.add(lid)
        t = f["properties"].get("plus_type") or "hek"
        g = f["geometry"]
        lines = [g["coordinates"]] if g["type"] == "LineString" else g["coordinates"]
        for line in lines:
            pts = to_local_pts(line)
            dense = densify(pts, 1.0)
            # pieces inside the band, off the road, not on a club fence
            run = []
            for q in dense:
                ok = keep(q[0], q[1], 0.6)[0] and not site_fence_pts.near(q[0], q[1], 1.2)
                if ok:
                    run.append(q)
                else:
                    if len(run) >= 2:
                        fences.append((t, simplify(run, 0.3)))
                    run = []
            if len(run) >= 2:
                fences.append((t, simplify(run, 0.3)))
    fences = [(t, pts) for t, pts in fences if line_len(pts) >= 1.5]
    # photo: the perimeter wall, a plain dark fence; the new path keeps 0.3 m off it (circuit_to_luau), so only a
    # piece the road really reaches is left out
    run = []
    for q in densify(PERIMETER, 1.0):
        if route.clearance(q[0], q[1]) >= 0.1:
            run.append(q)
        else:
            if len(run) >= 2:
                fences.append(("perimeter", simplify(run, 0.3)))
            run = []
    if len(run) >= 2:
        fences.append(("perimeter", simplify(run, 0.3)))
    # never across a pitch: cut every fence run where it comes within 2 m of a pitch outline
    clipped = []
    for t, pts in fences:
        run = []
        for q in densify(pts, 0.5):
            if near_pitch(q[0], q[1], pitches):
                if len(run) >= 2:
                    clipped.append((t, simplify(run, 0.3)))
                run = []
            else:
                run.append(q)
        if len(run) >= 2:
            clipped.append((t, simplify(run, 0.3)))
    fences = [(t, pts) for t, pts in clipped if line_len(pts) >= 1.5]

    # ── water near the route ──
    water = []
    for f in load_bgt("waterdeel"):
        for ring in outer_rings(f):
            dense = densify(ring, 4.0)
            close = [q for q in dense if route.nearest(q[0], q[1])[0] < BAND + 5]
            if not close:
                continue
            # long canals: only the stretch along the route (the club map's own water covers the rest)
            win = (
                min(q[0] for q in close) - 8,
                max(q[0] for q in close) + 8,
                min(q[1] for q in close) - 8,
                max(q[1] for q in close) + 8,
            )
            poly = clip_rect(ring, win)
            if len(poly) >= 3 and poly_area(poly) > 4:
                water.append(simplify(poly + [poly[0]], 0.6)[:-1])
    # small bridges over the ditches beside the route (entrances, links to the paths):
    # brick deck with dark-green tube railings (photo 07); not the club's own bridges (Site), not the neighbouring grounds'
    site_bridges = PointSet(site_pts.get("bridge_deck", []))
    rails = []
    for f in load_bgt("overbruggingsdeel"):
        for ring in outer_rings(f):
            cx = sum(p[0] for p in ring) / len(ring)
            cy = sum(p[1] for p in ring) / len(ring)
            d, i, side, half = route.nearest(cx, cy)
            if d > 22 or poly_area(ring) < 2 or site_bridges.near(cx, cy, 8):
                continue
            if point_in_poly(cx, cy, COMPOUND):
                continue
            if min(route.clearance(x, y) for x, y in ring) < 0.3:
                continue  # under the race road: the track owns it
            rails.append(simplify(ring, 0.2))

    # ── green: shrub/hedge polygons near the road edge ──
    shrubs = []
    for f in load_bgt("begroeidterreindeel"):
        t = f["properties"].get("fysiek_voorkomen")
        if t not in ("struiken", "houtwal", "groenvoorziening"):
            continue
        for ring in outer_rings(f):
            if poly_area(ring) < 4:
                continue
            for q in densify(ring, 2.5):
                ok, i, side, d = keep(q[0], q[1], 0.8, 14.0)
                if ok and (t != "groenvoorziening" or d < 9):
                    shrubs.append((q[0], q[1], 1 if t == "struiken" else (2 if t == "houtwal" else 3)))
    shrubs = thin(shrubs, 2.4)

    # front-garden hedges: yard (erf) edges that face Van Brienenlaan / Waalsdorperlaan within 12 m
    hedges = []
    for f in load_bgt("onbegroeidterreindeel"):
        if f["properties"].get("fysiek_voorkomen") != "erf":
            continue
        for ring in outer_rings(f):
            if any(point_in_poly(x, y, COMPOUND) for x, y in ring[:1]):
                continue
            run = []
            for q in densify(ring, 1.0):
                ok, i, side, d = keep(q[0], q[1], 1.5, 12.0)
                ok = ok and route.street(i) in ("Van Brienenlaan", "Waalsdorperlaan")
                if ok:
                    run.append(q)
                else:
                    if len(run) >= 3:
                        hedges.append(simplify(run, 0.4))
                    run = []
            if len(run) >= 3:
                hedges.append(simplify(run, 0.4))
    hedges = [h for h in hedges if line_len(h) >= 3]

    # ── side surfaces: footpaths, bays, verges, driveways (non-drivable scenery) ──
    surfaces = []
    sources = [(f, "weg") for f in load_bgt("wegdeel")] + [(f, "ond") for f in load_bgt("ondersteunendwegdeel")]
    for f, src in sources:
        pr = f["properties"]
        fn = pr.get("functie") or ""
        mat = pr.get("plus_fysiek_voorkomen") or pr.get("fysiek_voorkomen") or ""
        for ring in outer_rings(f):
            area = poly_area(ring)
            if area < 3:
                continue
            cx = sum(p[0] for p in ring) / len(ring)
            cy = sum(p[1] for p in ring) / len(ring)
            if CARPARK[0] <= cx <= CARPARK[1] and CARPARK[2] <= cy <= CARPARK[3]:
                continue  # the club car park: Site paves it
            if any(point_in_poly(cx, cy, sp) for sp in site_surfaces):
                continue  # the club survey already paves it
            if point_in_poly(cx, cy, COMPOUND):
                continue  # neighbouring grounds: no detail
            if src == "ond":
                kind = "verge" if "groen" in mat else "island"
            elif fn.startswith("rijbaan") or fn == "OV-baan":
                kind = "brick" if "klinker" in mat else "asphalt"
            elif fn == "fietspad":
                kind = "cycle" if mat in ("asfalt", "gesloten verharding") else "path"
            elif fn in ("parkeervlak", "inrit"):
                kind = "brick" if "klinker" in mat else "pavers"
            elif fn.startswith("voetpad"):
                kind = "gravel" if mat in ("half verhard", "onverhard") else "pavers"
            else:
                continue
            dense = densify(ring, 2.0)
            near = [route.nearest(x, y) for x, y in dense]
            if min(n[0] for n in near) > 16:
                continue
            # clip long polygons: the part within ~20 m of the route
            close = [q for q, n in zip(dense, near) if n[0] < 20]
            if not close:
                continue
            win = (
                min(q[0] for q in close) - 3,
                max(q[0] for q in close) + 3,
                min(q[1] for q in close) - 3,
                max(q[1] for q in close) + 3,
            )
            poly = clip_rect(ring, win)
            if len(poly) < 3 or poly_area(poly) < 3:
                continue
            dense = densify(poly + [poly[0]], 2.0)
            near = [route.nearest(x, y) for x, y in dense]
            if sum(1 for n in near if n[0] < n[3] + 0.3) / len(near) > 0.5:
                continue  # part of the race road itself (the track builds it)
            poly = simplify(poly + [poly[0]], 0.35)[:-1]
            tris = triangulate(poly)
            if tris:
                surfaces.append((kind, tris))

    # ── buildings along the route that the club map does not build ──
    buildings = []
    for bid, (pts, a) in bag_features().items():
        if bid in bag_built:
            continue
        cx = sum(p[0] for p in pts) / len(pts)
        cy = sum(p[1] for p in pts) / len(pts)
        if point_in_poly(cx, cy, COMPOUND):
            continue
        d = min(route.nearest(x, y)[0] for x, y in pts)
        if d > 55 or min(route.clearance(x, y) for x, y in pts) < 1.0:
            continue
        ground = a.get("b3_h_maaiveld") or 0

        def hgt(key, a=a, ground=ground):
            v = a.get(key)
            return round(max(0.0, v - ground), 2) if v is not None else None

        buildings.append(
            {
                "id": bid,
                "year": a.get("oorspronkelijkbouwjaar"),
                "roof": a.get("b3_dak_type") or "unknown",
                "hMin": hgt("b3_h_dak_min"),
                "h50": hgt("b3_h_dak_50p"),
                "h70": hgt("b3_h_dak_70p"),
                "hMax": hgt("b3_h_dak_max"),
                "pts": simplify(pts + [pts[0]], 0.2),
            }
        )

    write(
        route,
        lamps,
        bollards,
        signs,
        furniture,
        cabinets,
        trees,
        fences,
        water,
        rails,
        shrubs,
        hedges,
        surfaces,
        buildings,
        stats,
    )


def clip_rect(poly, win):
    """Sutherland-Hodgman clip of a ring (open or closed) to the window (x0, x1, y0, y1)"""
    x0, x1, y0, y1 = win
    pts = list(poly[:-1]) if poly[0] == poly[-1] else list(poly)
    for axis, lim, keep_ge in ((0, x0, True), (0, x1, False), (1, y0, True), (1, y1, False)):
        if not pts:
            break
        out = []
        for i in range(len(pts)):
            a, b = pts[i - 1], pts[i]
            ina = a[axis] >= lim if keep_ge else a[axis] <= lim
            inb = b[axis] >= lim if keep_ge else b[axis] <= lim
            if inb:
                if not ina:
                    out.append(cut(a, b, axis, lim))
                out.append(b)
            elif ina:
                out.append(cut(a, b, axis, lim))
        pts = out
    return pts


def cut(a, b, axis, lim):
    t = (lim - a[axis]) / (b[axis] - a[axis])
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)


def triangulate(poly):
    """ear clipping of a simple polygon (open ring) -> flat list of triangles [(a, b, c), ...]"""
    pts = [tuple(p) for p in poly]
    # drop repeated points
    clean = []
    for p in pts:
        if not clean or math.hypot(p[0] - clean[-1][0], p[1] - clean[-1][1]) > 0.05:
            clean.append(p)
    if len(clean) > 1 and math.hypot(clean[0][0] - clean[-1][0], clean[0][1] - clean[-1][1]) <= 0.05:
        clean.pop()
    if len(clean) < 3:
        return []
    signed = sum(clean[i][0] * clean[(i + 1) % len(clean)][1] - clean[(i + 1) % len(clean)][0] * clean[i][1]
                 for i in range(len(clean)))
    if signed < 0:
        clean.reverse()
    idx = list(range(len(clean)))
    tris = []

    def convex(a, b, c):
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]) > 1e-9

    def inside(p, a, b, c):
        d1 = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
        d2 = (c[0] - b[0]) * (p[1] - b[1]) - (c[1] - b[1]) * (p[0] - b[0])
        d3 = (a[0] - c[0]) * (p[1] - c[1]) - (a[1] - c[1]) * (p[0] - c[0])
        return d1 >= -1e-9 and d2 >= -1e-9 and d3 >= -1e-9

    guard = 0
    while len(idx) > 3 and guard < 10000:
        guard += 1
        found = False
        for k in range(len(idx)):
            ia, ib, ic = idx[k - 1], idx[k], idx[(k + 1) % len(idx)]
            a, b, c = clean[ia], clean[ib], clean[ic]
            if not convex(a, b, c):
                continue
            if any(inside(clean[j], a, b, c) for j in idx if j not in (ia, ib, ic)):
                continue
            tris.append((a, b, c))
            idx.pop(k)
            found = True
            break
        if not found:
            # degenerate remainder (collinear/self-touching): drop the flattest vertex and go on
            idx.pop(0)
    if len(idx) == 3:
        a, b, c = (clean[j] for j in idx)
        if abs((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])) > 1e-6:
            tris.append((a, b, c))
    return [t for t in tris if abs((t[1][0] - t[0][0]) * (t[2][1] - t[0][1]) - (t[1][1] - t[0][1]) * (t[2][0] - t[0][0])) > 0.02]


def densify(pts, step):
    out = []
    for i in range(len(pts) - 1):
        (ax, ay), (bx, by) = pts[i], pts[i + 1]
        n = max(1, int(math.ceil(math.hypot(bx - ax, by - ay) / step)))
        for k in range(n):
            out.append((ax + (bx - ax) * k / n, ay + (by - ay) * k / n))
    if pts:
        out.append(tuple(pts[-1]))
    return out


def densify_all(lines, step):
    out = []
    for ln in lines:
        out += densify(ln, step)
    return out


def line_len(pts):
    return sum(math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][1] - pts[i][1]) for i in range(len(pts) - 1))


def thin(items, r):
    ps = PointSet([])
    out = []
    for it in items:
        if not ps.near(it[0], it[1], r):
            ps.add(it[0], it[1])
            out.append(it)
    return out


def lua_pts(pts):
    return "{ " + ", ".join(f"{{{r1(x)}, {r1(y)}}}" for x, y in pts) + " }"


def write(
    route,
    lamps,
    bollards,
    signs,
    furniture,
    cabinets,
    trees,
    fences,
    water,
    rails,
    shrubs,
    hedges,
    surfaces,
    buildings,
    stats,
):
    L = []
    L.append("-- AUTO-GENERATED by tools/circuit_scenery_to_luau.py. Do not edit by hand.")
    L.append("-- Roadside scenery along the 'Clubronde' race circuit (outside the race road), from public open data:")
    L.append("--   BGT (Kadaster/PDOK, CC0): lamp posts, bollards, sign posts, furniture, cabinets, trees,")
    L.append("--     fences/walls, water, bridges/culverts, verges, footpaths;")
    L.append("--   Den Haag open data (NDW traffic signs): RVV sign codes; AHN4 (PDOK): tree heights;")
    L.append("--   3D BAG (3dbag.nl, CC BY 4.0): buildings; street photos + PDOK orthophoto: hand placements.")
    L.append("-- Units: metres, +x = east, +y = north, origin 52.1016 N 4.3415 E. Rows are compact arrays:")
    L.append("--   lamps {x, y, faceX, faceY, nearRoad}; bollards {x, y}; signs {x, y, faceX, faceY, rvv codes ('+')};")
    L.append("--   furniture {x, y, type};")
    L.append("--   cabinets {x, y, type}; trees {x, y, height, distance to the centreline};")
    L.append("--   fences {type, {pts}}; water {pts}; bridges {pts} (deck outline);")
    L.append("--   shrubs {x, y, kind (1 shrub, 2 wooded bank, 3 planting)}; hedges {pts};")
    L.append("--   surfaces {kind, {x1, y1, x2, y2, x3, y3, ...}} (triangles);")
    L.append("--   buildings as BagData.")
    # compact rows: like the other generated data modules, StyLua leaves the table as written
    L.append("-- stylua: ignore")
    L.append("return {")
    fp = FINGERPOST
    arms = ", ".join(f'{{ "{t}", {dx}, {dy} }}' for t, dx, dy in fp["arms"])
    L.append(f"\tfingerpost = {{ x = {fp['x']}, y = {fp['y']}, sign = \"E1\", arms = {{ {arms} }} }},")
    L.append("\tg11 = { " + ", ".join(f"{{{x}, {y}, {fx}, {fy}}}" for x, y, fx, fy in G11) + " },")

    def rows(name, items, fmt):
        L.append(f"\t{name} = {{")
        line = "\t\t"
        for it in items:
            s = fmt(it) + ", "
            if len(line) + len(s) > 116:
                L.append(line.rstrip())
                line = "\t\t"
            line += s
        if line.strip():
            L.append(line.rstrip())
        L.append("\t},")

    rows("lamps", lamps, lambda t: f"{{{r1(t[0])}, {r1(t[1])}, {round(t[2], 2)}, {round(t[3], 2)}, {t[4]}}}")
    rows("bollards", bollards, lambda t: f"{{{r1(t[0])}, {r1(t[1])}}}")
    rows("signs", signs, lambda t: f'{{{r1(t[0])}, {r1(t[1])}, {round(t[2], 2)}, {round(t[3], 2)}, "{t[4]}"}}')
    rows("furniture", furniture, lambda t: f'{{{r1(t[0])}, {r1(t[1])}, "{t[2]}"}}')
    rows("cabinets", cabinets, lambda t: f'{{{r1(t[0])}, {r1(t[1])}, "{t[2]}"}}')
    rows("trees", trees, lambda t: f"{{{r1(t[0])}, {r1(t[1])}, {r1(t[2])}, {r1(t[3])}}}")
    L.append("\tfences = {")
    for t, pts in fences:
        L.append(f'\t\t{{ "{t}", {lua_pts(pts)} }},')
    L.append("\t},")
    L.append("\twater = {")
    for pts in water:
        L.append(f"\t\t{lua_pts(pts)},")
    L.append("\t},")
    L.append("\tbridges = {")
    for pts in rails:
        L.append(f"\t\t{lua_pts(pts)},")
    L.append("\t},")
    rows("shrubs", shrubs, lambda t: f"{{{r1(t[0])}, {r1(t[1])}, {t[2]}}}")
    L.append("\thedges = {")
    for pts in hedges:
        L.append(f"\t\t{lua_pts(pts)},")
    L.append("\t},")
    L.append("\tsurfaces = {")
    for kind, tris in surfaces:
        flat = ", ".join(f"{r1(p[0])}, {r1(p[1])}" for t in tris for p in t)
        L.append(f'\t\t{{ "{kind}", {{ {flat} }} }},')
    L.append("\t},")
    L.append("\tbuildings = {")
    for b in buildings:

        def v(x):
            return "nil" if x is None else str(x)

        L.append(
            f'\t\t{{ id = "{b["id"]}", year = {v(b["year"])}, roof = "{b["roof"]}", hMin = {v(b["hMin"])}, '
            f'h50 = {v(b["h50"])}, h70 = {v(b["h70"])}, hMax = {v(b["hMax"])}, pts = {lua_pts(b["pts"])} }},'
        )
    L.append("\t},")
    L.append("}")
    open(OUT, "w").write("\n".join(L) + "\n")
    # the same data as JSON next to the caches, for preview plots
    preview = {
        "lamps": lamps,
        "bollards": bollards,
        "signs": signs,
        "furniture": furniture,
        "cabinets": cabinets,
        "trees": trees,
        "fences": fences,
        "water": water,
        "rails": rails,
        "shrubs": shrubs,
        "hedges": hedges,
        "surfaces": surfaces,
        "buildings": buildings,
    }
    json.dump(preview, open(os.path.join(CACHE, "preview.json"), "w"))
    kinds = {}
    for k, tris in surfaces:
        kinds[k] = kinds.get(k, 0) + len(tris)
    ftypes = {}
    for t, _ in fences:
        ftypes[t] = ftypes.get(t, 0) + 1
    print(
        f"lamps {len(lamps)}, bollards {len(bollards)}, signs {len(signs)} "
        f"({sum(1 for s in signs if s[4])} typed), furniture {len(furniture)}, "
        f"cabinets {len(cabinets)}, trees {len(trees)}, fences {len(fences)} {ftypes}, water {len(water)}, "
        f"bridges {len(rails)}, shrubs {len(shrubs)}, hedges {len(hedges)}, surfaces {len(surfaces)} (triangles {kinds}), "
        f"buildings {len(buildings)}; {stats}"
    )
    print("wrote", OUT, os.path.getsize(OUT) // 1024, "kB")


if __name__ == "__main__":
    main()
