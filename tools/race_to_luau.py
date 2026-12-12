"""Build the race track data module from open data.

Usage: python3 tools/race_to_luau.py [--refresh] [--out src/build/RaceTrackData.luau]

Downloads (and caches in assets/notes/race/raw/, gitignored):
  - OpenStreetMap via Overpass (ODbL): road centrelines + tags, water, noise barriers, guard rails, landuse,
    street lamps, trees along the corridor.
  - 3D BAG (3dbag.nl, CC BY 4.0, via the PDOK-hosted API): building footprints + heights near the route.
Routes over the real road graph between fixed via-points (Dijkstra, oneway-aware), smooths sharp junction
corners, derives per-point width/lanes/height/road type and writes a compact Luau module.

Coordinates: local metres (+x east, +y north, origin 52.1016 N 4.3415 E, see geo.py). No personal data is sent:
the requests carry a generic User-Agent only.
"""
import heapq
import json
import math
import os
import sys
import time
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geo import ORIGIN, wgs_to_local, wgs_to_rd, rd_to_local  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, "assets", "notes", "race", "raw")
UA = "roblox-map-builder"
OVERPASS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
]
BBOX = (52.093, 4.330, 52.160, 4.448)  # s, w, n, e: club -> Wassenaar -> A44 (Maaldrift)
REFRESH = "--refresh" in sys.argv

TRACK_NAME = "Van de club naar de A44"

# Via-points (lat, lon) the route must pass in order; the graph search fills in the real roads between them.
# Start: Van Brienenlaan at the SVC '08 car-park entrance. End: A44 northbound past the N44/A44 transition.
VIA = [
    ("start", None),  # replaced by the Van Brienenlaan node nearest START_XY
    ("N44", (52.1105, 4.3615)),  # N44 Rijksstraatweg, start of the dual carriageway past the Leidsestraatweg
    ("Wassenaar", (52.1330, 4.3990)),  # N44 through Wassenaar
    ("A44", (52.1500, 4.4330)),  # A44 motorway, ~1.5 km past the N44 -> A44 transition
]
START_XY = (-134.0, 84.0)  # metres: car-park entrance on Van Brienenlaan
START_TRIM = 38.0  # metres of Van Brienenlaan left to the club's own paving (market stall on the verge there)
FINISH_AFTER_A44 = 1800  # metres of motorway after the N44 -> A44 transition


# ── fetching ────────────────────────────────────────────────────────────────


def http(url, data=None, timeout=200):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def overpass(name, query):
    path = os.path.join(CACHE, name + ".json")
    if os.path.exists(path) and not REFRESH:
        return json.load(open(path))
    os.makedirs(CACHE, exist_ok=True)
    body = urllib.parse.urlencode({"data": query}).encode()
    wait = 10
    for attempt in range(8):
        for url in OVERPASS:
            try:
                raw = http(url, body)
                d = json.loads(raw)
                open(path, "wb").write(raw)
                print(f"overpass {name}: {len(d['elements'])} elements ({url})")
                return d
            except Exception as e:  # busy servers answer HTML; back off and retry
                print(f"overpass {name}: {url} failed ({str(e)[:60]})")
        time.sleep(wait)
        wait *= 2
    raise SystemExit(f"overpass {name}: giving up")


def bbox_str():
    return ",".join(str(v) for v in BBOX)


def fetch_roads():
    q = (
        f"[out:json][timeout:120];way[highway~\"^(motorway|motorway_link|trunk|trunk_link|primary|primary_link|"
        f"secondary|secondary_link|tertiary|tertiary_link|residential|unclassified|living_street|service|cycleway)$\"]"
        f"({bbox_str()});out body geom;"
    )
    return overpass("roads", q)


def fetch_features():
    b = bbox_str()
    q = (
        "[out:json][timeout:150];("
        f"way[natural=water]({b});way[waterway~\"^(canal|river|ditch|drain|stream)$\"]({b});"
        f"relation[natural=water]({b});"
        f"way[wall=noise_barrier]({b});way[barrier~\"^(noise_barrier|guard_rail|wall)$\"]({b});"
        f"way[landuse~\"^(forest|grass|meadow|residential|farmland|industrial|commercial|retail)$\"]({b});"
        f"way[natural~\"^(wood|scrub|heath)$\"]({b});way[leisure~\"^(park|golf_course)$\"]({b});"
        f"node[highway=street_lamp]({b});node[natural=tree]({b});way[natural=tree_row]({b});"
        f"node[highway~\"^(motorway_junction|traffic_signals)$\"]({b});"
        f"way[\"building\"][\"name\"]({b});"
        ");out body geom;"
    )
    return overpass("features", q)


def fetch_bag_tile(minx, miny, maxx, maxy):
    """3D BAG API (CityJSON features), RD New bbox, paged."""
    name = f"bag_{int(minx)}_{int(miny)}"
    path = os.path.join(CACHE, name + ".json")
    if os.path.exists(path) and not REFRESH:
        return json.load(open(path))
    feats = []
    meta = None
    url = (
        "https://api.3dbag.nl/collections/pand/items?"
        + urllib.parse.urlencode({"bbox": f"{minx},{miny},{maxx},{maxy}", "limit": 100})
    )
    while url:
        for attempt in range(5):
            try:
                d = json.loads(http(url, timeout=120))
                break
            except Exception as e:
                print(f"bag {name}: retry ({str(e)[:60]})")
                time.sleep(5 * (attempt + 1))
        else:
            raise SystemExit("3D BAG: giving up")
        meta = meta or d.get("metadata")
        # every page has its own vertex transform: keep it with each feature
        page_tr = (d.get("metadata") or {}).get("transform")
        for f in d.get("features", []):
            f["metadata"] = {"transform": page_tr}
            feats.append(f)
        url = None
        for link in d.get("links", []):
            if link.get("rel") == "next":
                url = link["href"]
    out = {"metadata": meta, "features": feats}
    os.makedirs(CACHE, exist_ok=True)
    json.dump(out, open(path, "w"))
    print(f"bag {name}: {len(feats)} features")
    return out


# ── geometry helpers ───────────────────────────────────────────────────────


def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def seg_dist(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    l2 = dx * dx + dy * dy
    t = 0 if l2 == 0 else max(0, min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2))
    return math.hypot(a[0] + t * dx - p[0], a[1] + t * dy - p[1]), t


def poly_len(pts):
    return sum(dist(pts[i], pts[i + 1]) for i in range(len(pts) - 1))


def ll(p):
    return wgs_to_local(p["lat"], p["lon"])


# ── routing ─────────────────────────────────────────────────────────────────

# relative speed per road class: the search prefers the big roads (cost = length / speed)
SPEED = {
    "motorway": 10, "motorway_link": 5, "trunk": 9, "trunk_link": 4, "primary": 8, "primary_link": 4,
    "secondary": 5, "secondary_link": 3, "tertiary": 4, "tertiary_link": 3, "unclassified": 2.5,
    "residential": 2, "living_street": 1, "service": 0.8,
}


def oneway(t):
    ow = t.get("oneway")
    if ow in ("yes", "1", "true"):
        return 1
    if ow == "-1":
        return -1
    if ow == "no":
        return 0
    if t.get("highway") in ("motorway", "motorway_link") or t.get("junction") == "roundabout":
        return 1
    return 0


def build_graph(roads):
    nodes = {}  # id -> (x, y)
    adj = {}  # id -> [(nid, cost, way, i, j)]
    ways = {}
    for e in roads["elements"]:
        t = e.get("tags", {})
        hw = t.get("highway")
        if hw not in SPEED:
            continue
        ways[e["id"]] = e
        ids = e["nodes"]
        geom = e["geometry"]
        for nid, g in zip(ids, geom):
            nodes[nid] = ll(g)
        ow = oneway(t)
        sp = SPEED[hw]
        for i in range(len(ids) - 1):
            a, b = ids[i], ids[i + 1]
            c = dist(nodes[a], nodes[b]) / sp
            if ow >= 0:
                adj.setdefault(a, []).append((b, c, e["id"], i, i + 1))
            if ow <= 0:
                adj.setdefault(b, []).append((a, c, e["id"], i + 1, i))
    return nodes, adj, ways


def nearest_node(nodes, adj, ways, xy, want=None, heading=None):
    """Nearest routable node to xy; optionally only on ways matching `want` and leaving towards `heading`."""
    best, bd = None, 1e18
    for nid, p in nodes.items():
        if nid not in adj:
            continue
        ok = False
        for v, _, w, _, _ in adj[nid]:
            if want and not want(ways[w]["tags"]):
                continue
            if heading:
                q = nodes[v]
                if (q[0] - p[0]) * heading[0] + (q[1] - p[1]) * heading[1] <= 0:
                    continue
            ok = True
        if not ok:
            continue
        d = dist(p, xy)
        if d < bd:
            best, bd = nid, d
    return best


def dijkstra(adj, src, dst):
    dist_ = {src: 0}
    prev = {}
    pq = [(0, src)]
    while pq:
        d, u = heapq.heappop(pq)
        if u == dst:
            break
        if d > dist_.get(u, 1e18):
            continue
        for v, c, w, i, j in adj.get(u, []):
            nd = d + c
            if nd < dist_.get(v, 1e18):
                dist_[v] = nd
                prev[v] = (u, w)
                heapq.heappush(pq, (nd, v))
    if dst not in prev and dst != src:
        raise SystemExit(f"no route {src} -> {dst}")
    path = [(dst, None)]
    u = dst
    while u != src:
        u, w = prev[u]
        path.append((u, w))
    path.reverse()
    # [(node, way used to reach the NEXT node)]
    out = []
    for k in range(len(path) - 1):
        out.append((path[k][0], prev[path[k + 1][0]][1]))
    out.append((dst, None))
    return out


def route(roads):
    nodes, adj, ways = build_graph(roads)
    vb = lambda t: t.get("name") == "Van Brienenlaan" and t.get("highway") != "cycleway"  # noqa: E731
    start = nearest_node(nodes, adj, ways, START_XY, vb)
    big = lambda t: t.get("highway") in ("primary", "motorway", "trunk")  # noqa: E731
    stops = [start]
    pts = [START_XY] + [wgs_to_local(*latlon) for _, latlon in VIA[1:]]
    for k in range(1, len(pts)):
        nxt = pts[k + 1] if k + 1 < len(pts) else pts[k]
        prv = pts[k - 1] if k + 1 < len(pts) else pts[k - 1]
        heading = (nxt[0] - prv[0], nxt[1] - prv[1])
        stops.append(nearest_node(nodes, adj, ways, pts[k], big, heading))
    path = []
    for a, b in zip(stops, stops[1:]):
        seg = dijkstra(adj, a, b)
        if path:
            path.pop()
        path.extend(seg)
    return nodes, ways, path


def describe(nodes, ways, path):
    """Print the route as a list of road names with lengths."""
    runs = []
    for k in range(len(path) - 1):
        n, w = path[k]
        t = ways[w]["tags"]
        key = (t.get("highway"), t.get("ref", ""), t.get("name", ""))
        L = dist(nodes[n], nodes[path[k + 1][0]])
        if runs and runs[-1][0] == key:
            runs[-1][1] += L
        else:
            runs.append([key, L])
    tot = 0
    for key, L in runs:
        tot += L
        print(f"  {key[0]:14s} {key[1]:5s} {key[2]:28s} {L:7.0f} m  (cum {tot:6.0f})")
    return tot


# ── route polyline ──────────────────────────────────────────────────────────

LANE = {"r": 3.0, "p": 3.5, "m": 3.6}


def kind_of(t):
    hw = t.get("highway", "")
    if hw.startswith("motorway") or hw.startswith("trunk"):
        return "m"
    if hw in ("primary", "primary_link", "secondary", "secondary_link"):
        return "p"
    return "r"


def lanes_of(t, k):
    try:
        n = int(str(t.get("lanes", "")).split(";")[0])
    except ValueError:
        n = 2
    return max(1, min(n, 4))


def width_of(t, k, lanes, oneway_):
    """Paved width of the carriageway the route drives on, metres."""
    if k == "m":
        return lanes * LANE["m"] + 3.5 + 1.0  # + vluchtstrook (hard shoulder) + left strip
    if k == "p" and oneway_:
        return lanes * LANE["p"] + 1.0
    try:
        w = float(str(t.get("width", "")).replace("m", "").strip())
    except ValueError:
        w = 6.0 if k == "r" else lanes * 3.25
    return max(w, 7.5)  # two-way local streets: light widening so a race grid fits


def simplify_idx(pts, tol, keep):
    """Douglas-Peucker returning kept indices; indices in `keep` always stay."""
    out = {0, len(pts) - 1} | set(keep)
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        if b <= a + 1:
            continue
        best, idx = -1, -1
        for i in range(a + 1, b):
            if i in keep:
                best, idx = 1e9, i
                break
            d, _ = seg_dist(pts[i], pts[a], pts[b])
            if d > best:
                best, idx = d, i
        if best > tol:
            out.add(idx)
            stack.append((a, idx))
            stack.append((idx, b))
    return sorted(out)


def turn(a, b, c):
    a1 = math.atan2(b[1] - a[1], b[0] - a[0])
    a2 = math.atan2(c[1] - b[1], c[0] - b[0])
    return (a2 - a1 + math.pi) % (2 * math.pi) - math.pi


def point_back(pts, i, d):
    """Point d metres back along pts from vertex i: (x, y, index of the vertex after it)."""
    j = i
    while j > 0:
        L = dist(pts[j - 1], pts[j])
        if L >= d:
            t = d / L
            return (pts[j][0] + (pts[j - 1][0] - pts[j][0]) * t, pts[j][1] + (pts[j - 1][1] - pts[j][1]) * t), j
        d -= L
        j -= 1
    return pts[0], 0


def point_fwd(pts, i, d):
    j = i
    while j < len(pts) - 1:
        L = dist(pts[j], pts[j + 1])
        if L >= d:
            t = d / L
            return (pts[j][0] + (pts[j + 1][0] - pts[j][0]) * t, pts[j][1] + (pts[j + 1][1] - pts[j][1]) * t), j
        d -= L
        j += 1
    return pts[-1], len(pts) - 1


FILLET_R = {"r": 16.0, "p": 70.0, "m": 400.0}


def smooth_corners(pts, attrs):
    """Replace sharp corners (> 14 deg over a short distance) by quadratic Bezier curves through the corner."""
    i = 1
    while i < len(pts) - 1:
        th = abs(turn(pts[i - 1], pts[i], pts[i + 1]))
        if th < math.radians(14):
            i += 1
            continue
        k = attrs[i][0]
        T = min(FILLET_R[k] * math.tan(th / 2), 45.0)
        p0, j0 = point_back(pts, i, T)
        p2, j2 = point_fwd(pts, i, T)
        c = pts[i]
        n = max(4, int(math.degrees(th) / 4))
        curve = []
        for q in range(n + 1):
            t = q / n
            curve.append(
                (
                    (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * c[0] + t * t * p2[0],
                    (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * c[1] + t * t * p2[1],
                )
            )
        a0 = attrs[max(j0 - 1, 0)]
        a1 = attrs[i]
        new_attrs = [a0 if q < n / 2 else a1 for q in range(n + 1)]
        pts = pts[:j0] + curve + pts[j2 + 1:]
        attrs = attrs[:j0] + new_attrs + attrs[j2 + 1:]
        i = j0 + n + 1
    return pts, attrs


def build_route(nodes, ways, path):
    raw, attrs, bridge_flags = [], [], []
    for k in range(len(path)):
        n, w = path[k]
        if w is None:
            w = path[k - 1][1]
        t = ways[w]["tags"]
        p = nodes[n]
        if raw and dist(raw[-1], p) < 0.05:
            continue
        k_ = kind_of(t)
        ow = oneway(t) != 0
        ln = lanes_of(t, k_)
        if not ow and k_ == "r":
            ln = 2
        w_ = width_of(t, k_, ln, ow)
        if k_ == "r" and math.hypot(*p) < CLUB_R + 40:
            # by the club: the real street width (BGT 4.5-6 m), clear of the avenue trees and the market stall
            w_ = 4.6  # Waalsdorperlaan: brick street with lamps right on its edges
            if t.get("name") == "Van Brienenlaan":
                # the OSM line runs 1.35 m north of the paved street (BGT wegdeel) here
                p = (p[0], p[1] - 1.35)
                w_ = 5.0
        raw.append(p)
        bridge = t.get("bridge") not in (None, "no") and int(t.get("layer", "1") or 1) > 0
        attrs.append((k_, ln, round(w_, 1), 1 if t.get("lit") == "yes" or k_ != "r" else 0,
                      1 if ow else 0, t.get("ref", ""), t.get("name", "")))
        bridge_flags.append(bridge)
    # keep the vertices where the road type or a bridge starts/ends
    keep = [i for i in range(1, len(raw)) if attrs[i][:3] != attrs[i - 1][:3] or bridge_flags[i] != bridge_flags[i - 1]]
    idx = simplify_idx(raw, 0.25, set(keep))
    pts = [raw[i] for i in idx]
    at = [attrs[i] for i in idx]
    br = [bridge_flags[i] for i in idx]
    # bridge spans along s (before corner smoothing; s shifts only slightly at corners far from bridges)
    pts2, at2 = smooth_corners(pts, at)
    # start the track just past the club's market stall (it stands on the street edge); cars from the car park
    # reach it over the club's own paving of Van Brienenlaan
    head, _ = point_fwd(pts2, 0, START_TRIM)
    _, j = point_fwd(pts2, 0, START_TRIM)
    pts2 = [head] + pts2[j + 1:]
    at2 = [at2[j]] + at2[j + 1:]
    # cumulative distance
    s = [0.0]
    for i in range(1, len(pts2)):
        s.append(s[-1] + dist(pts2[i - 1], pts2[i]))
    # bridge spans: map each bridge run of the simplified line to the smoothed line by nearest projection
    spans = []
    i = 0
    while i < len(pts) - 1:
        if br[i]:
            j = i
            while j < len(pts) - 1 and br[j]:
                j += 1
            spans.append((project_s(pts2, s, pts[i]), project_s(pts2, s, pts[j])))
            i = j
        else:
            i += 1
    return pts2, at2, s, spans


def project_s(pts, s, p):
    best, bs = 1e18, 0
    for i in range(len(pts) - 1):
        d, t = seg_dist(p, pts[i], pts[i + 1])
        if d < best:
            best, bs = d, s[i] + t * (s[i + 1] - s[i])
    return bs


def route_dist(grid, p):
    """Distance from p to the route centreline and the route s there (spatial-hash lookup)."""
    best, bs, bi = 1e18, 0, 0
    gx, gy = int(p[0] // GRID), int(p[1] // GRID)
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for i in grid.get((gx + dx, gy + dy), ()):
                d, t = seg_dist(p, ROUTE[i], ROUTE[i + 1])
                if d < best:
                    best, bs, bi = d, ROUTE_S[i] + t * (ROUTE_S[i + 1] - ROUTE_S[i]), i
    return best, bs, bi


GRID = 120.0
ROUTE, ROUTE_S = [], []


def seg_grid(pts, cell=GRID):
    g = {}
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        n = max(1, int(dist(a, b) / (cell / 2)))
        for q in range(n + 1):
            x = a[0] + (b[0] - a[0]) * q / n
            y = a[1] + (b[1] - a[1]) * q / n
            key = (int(x // cell), int(y // cell))
            lst = g.setdefault(key, [])
            if not lst or lst[-1] != i:
                lst.append(i)
    return g


def densify(pts, attrs, s, step, spans_zone):
    """Insert points every `step` metres inside the s-ranges of spans_zone (ramps need a smooth profile)."""
    out_p, out_a, out_s = [pts[0]], [attrs[0]], [s[0]]
    for i in range(1, len(pts)):
        a, b = pts[i - 1], pts[i]
        L = s[i] - s[i - 1]
        inside = any(lo - 1 <= s[i] and s[i - 1] <= hi + 1 for lo, hi in spans_zone)
        n = max(1, int(L / step)) if inside else 1
        for q in range(1, n + 1):
            t = q / n
            out_p.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            out_a.append(attrs[i - 1] if q < n else attrs[i])
            out_s.append(s[i - 1] + L * t)
    return out_p, out_a, out_s


def ramp_height(sv, spans, top, ramp):
    h = 0.0
    for lo, hi in spans:
        if lo <= sv <= hi:
            v = top
        elif lo - ramp < sv < lo:
            v = top * (1 - (lo - sv) / ramp)
        elif hi < sv < hi + ramp:
            v = top * (1 - (sv - hi) / ramp)
        else:
            v = 0
        # smoothstep the ramp so the deck joins gently
        if 0 < v < top:
            u = v / top
            v = top * u * u * (3 - 2 * u)
        h = max(h, v)
    return h


# ── roadside ────────────────────────────────────────────────────────────────

SIDE_W = {
    "motorway": 8.2, "trunk": 8.0, "primary": 7.5, "secondary": 6.5, "tertiary": 6.0, "unclassified": 5.0,
    "residential": 5.5, "living_street": 4.5, "service": 3.5, "motorway_link": 4.5, "trunk_link": 4.5,
    "primary_link": 4.5, "secondary_link": 4.5, "tertiary_link": 4.5, "cycleway": 2.5,
}
CLUB_R = 255  # metres: the club map already has its own roads, houses and woodland inside this radius


def clip_runs(pts, grid, maxd, extra=None):
    """Runs of consecutive points within maxd of the route (outside the club radius)."""
    runs, cur = [], []
    for p in pts:
        d, _, _ = route_dist(grid, p)
        ok = d <= maxd and math.hypot(*p) > CLUB_R
        if ok:
            cur.append(p)
        else:
            if cur:
                cur.append(p)  # carry the run one point out so it does not stop short
                if len(cur) >= 2:
                    runs.append(cur)
            cur = [p] if False else []
    if len(cur) >= 2:
        runs.append(cur)
    return runs


def side_roads(roads, path_ways, grid, route_pts):
    out = []
    bridges = []
    for e in roads["elements"]:
        t = e.get("tags", {})
        hw = t.get("highway")
        if e["id"] in path_ways or hw not in SIDE_W:
            continue
        pts = [ll(g) for g in e["geometry"]]
        is_bridge = t.get("bridge") not in (None, "no") and int(t.get("layer", "1") or 1) > 0
        crosses = is_bridge and crosses_route(pts, route_pts, grid)
        maxd = 45 if hw == "cycleway" else (160 if crosses else 75)
        if hw == "service":
            maxd = 30
        for run in clip_runs(pts, grid, maxd):
            k = "c" if hw == "cycleway" else kind_of(t)
            w = SIDE_W[hw]
            if hw in ("primary", "secondary", "motorway", "trunk") and oneway(t):
                w = lanes_of(t, k) * LANE["m" if k == "m" else "p"] + (4.5 if k == "m" else 1.0)
            if hw == "cycleway":
                # only paths running alongside the route (not crossings)
                a, b = run[0], run[-1]
                _, s0, _ = route_dist(grid, a)
                _, s1, _ = route_dist(grid, b)
                if abs(s1 - s0) < 0.6 * poly_len(run):
                    continue
            out.append({"k": k, "w": round(w, 1), "pts": run, "bridge": crosses, "name": t.get("name", ""),
                        "ref": t.get("ref", ""), "id": e["id"]})
    return out


def crosses_route(pts, route_pts, grid):
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        d, _, ri = route_dist(grid, ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2))
        if d > 200:
            continue
        for j in range(max(0, ri - 40), min(len(route_pts) - 1, ri + 40)):
            if seg_intersect(a, b, route_pts[j], route_pts[j + 1]):
                return True
    return False


def seg_intersect(p1, p2, p3, p4):
    def ccw(a, b, c):
        return (c[1] - a[1]) * (b[0] - a[0]) - (b[1] - a[1]) * (c[0] - a[0])

    d1, d2 = ccw(p3, p4, p1), ccw(p3, p4, p2)
    d3, d4 = ccw(p1, p2, p3), ccw(p1, p2, p4)
    return (d1 > 0) != (d2 > 0) and (d3 > 0) != (d4 > 0)


def side_heights(road):
    """Per-point heights for a crossing bridge road: deck at 6.5 m over the bridge part, ramps either side."""
    return None


def obb(pts):
    best, area = None, 1e18
    for i in range(len(pts) - 1):
        a = math.atan2(pts[i + 1][1] - pts[i][1], pts[i + 1][0] - pts[i][0])
        c, s_ = math.cos(a), math.sin(a)
        us = [p[0] * c + p[1] * s_ for p in pts]
        vs = [-p[0] * s_ + p[1] * c for p in pts]
        A = (max(us) - min(us)) * (max(vs) - min(vs))
        if 0 < A < area:
            area = A
            uc, vc = (max(us) + min(us)) / 2, (max(vs) + min(vs)) / 2
            L, W, ang = max(us) - min(us), max(vs) - min(vs), a
            if W > L:
                L, W, ang = W, L, a + math.pi / 2
            best = (uc * c - vc * s_, uc * s_ + vc * c, L, W, ang)
    return best


def buildings(grid, route_pts):
    xs = [p[0] for p in route_pts]
    ys = [p[1] for p in route_pts]
    # RD bbox of the route, in 500 m tiles; only tiles near the route are fetched
    from geo import rd_to_wgs  # noqa: F401
    corners = [local_to_rd(x, y) for x, y in ((min(xs), min(ys)), (max(xs), max(ys)))]
    x0, y0 = (int(corners[0][0] // 500) - 1) * 500, (int(corners[0][1] // 500) - 1) * 500
    x1, y1 = (int(corners[1][0] // 500) + 1) * 500, (int(corners[1][1] // 500) + 1) * 500
    out, seen = [], set()
    for tx in range(x0, x1, 500):
        for ty in range(y0, y1, 500):
            cx, cy = rd_to_local(tx + 250, ty + 250)
            d, _, _ = route_dist_any(cx, cy)
            if d > 450:
                continue
            tile = fetch_bag_tile(tx, ty, tx + 500, ty + 500)
            md = tile.get("metadata") or {}
            tr = md.get("transform") or {}
            for f in tile["features"]:
                sc = (f.get("metadata") or {}).get("transform", {}).get("scale") or tr.get("scale")
                tl = (f.get("metadata") or {}).get("transform", {}).get("translate") or tr.get("translate")
                if not sc:
                    continue
                verts = f["vertices"]
                for oid, o in f["CityObjects"].items():
                    if o.get("type") != "Building" or oid in seen:
                        continue
                    seen.add(oid)
                    a = o.get("attributes", {})
                    geo = [g for g in o.get("geometry", []) if str(g.get("lod")) == "0"]
                    if not geo:
                        continue
                    ring = geo[0]["boundaries"][0][0]
                    pts = [rd_to_local(verts[i][0] * sc[0] + tl[0], verts[i][1] * sc[1] + tl[1]) for i in ring]
                    pts.append(pts[0])
                    b = obb(pts)
                    if not b or b[2] < 3:
                        continue
                    if math.hypot(b[0], b[1]) < CLUB_R:
                        continue
                    dmin = min(route_dist(grid, p)[0] for p in pts)
                    if dmin > 75 or dmin < 6:
                        continue
                    g0 = a.get("b3_h_maaiveld") or 0
                    hv = lambda k: max(0.0, (a.get(k) or g0) - g0)  # noqa: E731
                    h70, hmin, hmax = hv("b3_h_dak_70p"), hv("b3_h_dak_min"), hv("b3_h_dak_max")
                    if h70 < 2:
                        continue
                    out.append({"b": b, "h": min(h70, 60), "hmin": min(hmin, h70), "hmax": min(hmax, 60),
                                "roof": a.get("b3_dak_type") or "", "id": oid.split(".")[-1], "d": dmin})
    return out


def local_to_rd(x, y):
    lat = ORIGIN[0] + y / 110540
    lon = ORIGIN[1] + x / (111320 * math.cos(math.radians(ORIGIN[0])))
    return wgs_to_rd(lat, lon)


def route_dist_any(x, y):
    best = 1e18
    for i in range(0, len(ROUTE) - 1):
        d, _ = seg_dist((x, y), ROUTE[i], ROUTE[i + 1])
        best = min(best, d)
    return best, 0, 0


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


def dp(pts, tol):
    if len(pts) < 3:
        return pts
    idx = simplify_idx(pts, tol, set())
    return [pts[i] for i in idx]


def water_and_more(feats, grid):
    water, lines, barriers, forests, trees, lamps, junctions, landmarks = [], [], [], [], [], [], [], []
    for e in feats["elements"]:
        t = e.get("tags", {})
        if e["type"] == "node":
            p = wgs_to_local(e["lat"], e["lon"])
            d, s, _ = route_dist(grid, p)
            if t.get("natural") == "tree" and d < 75:
                trees.append((p, t.get("leaf_type") == "needleleaved"))
            elif t.get("highway") == "street_lamp" and d < 30:
                lamps.append(p)
            elif t.get("highway") == "motorway_junction" and d < 120:
                junctions.append({"s": s, "name": t.get("name", ""), "ref": t.get("ref", ""), "p": p})
            continue
        if e["type"] == "relation":
            for m in e.get("members", []):
                if m.get("role") == "outer" and m.get("geometry"):
                    pts = [ll(g) for g in m["geometry"] if g]
                    if near(pts, grid, 160):
                        water.append(dp(pts, 1.0))
            continue
        geom = e.get("geometry")
        if not geom:
            continue
        pts = [ll(g) for g in geom]
        closed = len(pts) > 3 and dist(pts[0], pts[-1]) < 0.5
        if t.get("natural") == "water" and closed:
            if near(pts, grid, 160):
                water.append(dp(pts, 1.0))
        elif t.get("waterway") in ("canal", "river", "ditch", "drain", "stream"):
            w = {"canal": 8, "river": 10, "stream": 3, "ditch": 2.5, "drain": 2}[t["waterway"]]
            try:
                w = float(t.get("width", w))
            except ValueError:
                pass
            for run in clip_runs(pts, grid, 110):
                lines.append({"w": w, "pts": dp(run, 0.8)})
        elif t.get("wall") == "noise_barrier" or t.get("barrier") in ("noise_barrier", "guard_rail"):
            kind = "g" if t.get("barrier") == "guard_rail" else "n"
            for run in clip_runs(pts, grid, 45):
                barriers.append({"k": kind, "h": 1 if kind == "g" else 3.5, "pts": dp(run, 0.5)})
        elif t.get("natural") == "tree_row":
            for run in clip_runs(pts, grid, 75):
                for q in resample(run, 9.0):
                    trees.append((q, False))
        elif closed and (t.get("landuse") == "forest" or t.get("natural") in ("wood", "scrub")
                         or t.get("leisure") == "park"):
            if near(pts, grid, 80):
                forests.append((dp(pts, 1.5), t.get("leaf_type") == "needleleaved", t.get("natural") == "scrub"))
        elif "building" in t and t.get("name"):
            c = (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))
            d, s, _ = route_dist(grid, c)
            if d < 200:
                landmarks.append({"name": t["name"], "p": c, "s": s, "d": d})
    return water, lines, barriers, forests, trees, lamps, junctions, landmarks


def near(pts, grid, maxd):
    return any(route_dist(grid, p)[0] < maxd for p in pts[:: max(1, len(pts) // 60)] + [pts[-1]])


def resample(pts, step):
    out = [pts[0]]
    carry = 0.0
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        L = dist(a, b)
        d = step - carry
        while d <= L:
            out.append((a[0] + (b[0] - a[0]) * d / L, a[1] + (b[1] - a[1]) * d / L))
            d += step
        carry = L - (d - step)
    return out


def hsh(x, y, salt):
    v = math.sin(x * 12.9898 + y * 78.233 + salt * 37.719) * 43758.5453
    return v - math.floor(v)


class Blockers:
    """Spatial hash of road strips, building boxes and water for tree placement."""

    def __init__(self):
        self.cell = 20.0
        self.segs = {}
        self.boxes = {}
        self.polys = []

    def _keys(self, x0, y0, x1, y1):
        c = self.cell
        for i in range(int(x0 // c), int(x1 // c) + 1):
            for j in range(int(y0 // c), int(y1 // c) + 1):
                yield (i, j)

    def add_line(self, pts, half):
        for i in range(len(pts) - 1):
            a, b = pts[i], pts[i + 1]
            for k in self._keys(min(a[0], b[0]) - half, min(a[1], b[1]) - half, max(a[0], b[0]) + half,
                                max(a[1], b[1]) + half):
                self.segs.setdefault(k, []).append((a, b, half))

    def add_box(self, b, margin):
        cx, cy, L, W, a = b
        r = math.hypot(L, W) / 2 + margin
        for k in self._keys(cx - r, cy - r, cx + r, cy + r):
            self.boxes.setdefault(k, []).append((b, margin))

    def blocked(self, p):
        k = (int(p[0] // self.cell), int(p[1] // self.cell))
        for a, b, half in self.segs.get(k, ()):
            if seg_dist(p, a, b)[0] < half:
                return True
        for (cx, cy, L, W, a), m in self.boxes.get(k, ()):
            dx, dy = p[0] - cx, p[1] - cy
            u = dx * math.cos(a) + dy * math.sin(a)
            v = -dx * math.sin(a) + dy * math.cos(a)
            if abs(u) < L / 2 + m and abs(v) < W / 2 + m:
                return True
        return False


# ── output ──────────────────────────────────────────────────────────────────


def num(v, nd=1):
    s = f"{round(v, nd):.{nd}f}"
    if "." in s:
        s = s.rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def pts_lua(pts):
    return "{ " + ", ".join(f"{{{num(p[0])}, {num(p[1])}}}" for p in pts) + " }"


def main():
    global ROUTE, ROUTE_S
    out_path = os.path.join(ROOT, "src", "build", "RaceTrackData.luau")
    if "--out" in sys.argv:
        out_path = sys.argv[sys.argv.index("--out") + 1]
    roads = fetch_roads()
    feats = fetch_features()
    nodes, ways, path = route(roads)
    total = describe(nodes, ways, path)
    pts, attrs, s, spans = build_route(nodes, ways, path)
    ROUTE, ROUTE_S = pts, s
    grid = seg_grid(pts)
    path_ways = {w for _, w in path if w}

    # side roads (other carriageway, slip roads, side streets, parallel cycle paths) + crossing bridges
    side = side_roads(roads, path_ways, grid, pts)
    # route bridges: hump over water (1.2 m) or a viaduct over a road (6.5 m)
    route_spans_low, route_spans_high = [], []
    for lo, hi in spans:
        mid = (lo + hi) / 2
        over_road = False
        for r in side:
            if r["k"] == "c":
                continue
            for q in r["pts"]:
                d, sv, _ = route_dist(grid, q)
                if d < 3 and lo - 5 <= sv <= hi + 5:
                    over_road = True
        (route_spans_high if over_road else route_spans_low).append((lo - 2, hi + 2))
        print(f"route bridge {lo:.0f}-{hi:.0f} m ({'viaduct' if over_road else 'water'}) mid {mid:.0f}")
    pts, attrs, s = densify(pts, attrs, s, 8.0, [(lo - 90, hi + 90) for lo, hi in route_spans_high]
                            + [(lo - 20, hi + 20) for lo, hi in route_spans_low])
    ROUTE, ROUTE_S = pts, s
    grid = seg_grid(pts)
    heights = [max(ramp_height(v, route_spans_high, 6.5, 90), ramp_height(v, route_spans_low, 1.0, 16)) for v in s]

    overpasses = []
    # crossing bridges: heights per point (deck over the route, ramps down either side)
    for r in side:
        if not r["bridge"]:
            r["h"] = None
            continue
        rp = r["pts"]
        # densify and find the part within 14 m of the route (the deck)
        dense = resample(rp, 6.0) + [rp[-1]]
        ds = [0.0]
        for i in range(1, len(dense)):
            ds.append(ds[-1] + dist(dense[i - 1], dense[i]))
        # the deck spans the route and the other carriageway next to it
        twins = [t for t in side if t["k"] in ("p", "m") and not t["bridge"]]

        def under(q):
            if route_dist(grid, q)[0] < 16:
                return True
            for t in twins:
                for i in range(len(t["pts"]) - 1):
                    if seg_dist(q, t["pts"][i], t["pts"][i + 1])[0] < t["w"] / 2 + 4:
                        return True
            return False

        on = [i for i, q in enumerate(dense) if under(q)]
        if not on:
            r["h"] = None
            continue
        lo, hi = ds[on[0]] - 8, ds[on[-1]] + 8
        r["pts"] = dense
        r["h"] = [ramp_height(v, [(lo, hi)], 6.5, 80) for v in ds]
        _, sv, _ = route_dist(grid, dense[(on[0] + on[-1]) // 2])
        overpasses.append({"s": sv, "name": r["name"] or r["ref"]})
        print(f"overpass {r['name'] or r['ref'] or r['id']}: deck {hi - lo:.0f} m at s {sv:.0f}")

    # approach ramps: OSM splits the bridge itself into its own way, so the roads joining its ends climb to the
    # deck over RAMP metres (gentle smoothstep), then run on at ground level
    RAMP = 80.0

    def ramp_h(d):
        if d >= RAMP:
            return 0.0
        u = 1 - d / RAMP
        return 6.5 * u * u * (3 - 2 * u)

    # walk outwards from the deck ends along connected ways (OSM splits roads at every junction node)
    frontier = [(q, 0.0) for r in side if r.get("h") for q in (r["pts"][0], r["pts"][-1])]
    done = set()
    while frontier:
        nxt = []
        for r in side:
            if r.get("h") and not r.get("ramp") or r["k"] == "c" or id(r) in done:
                continue
            rp = r["pts"]
            d_a = min((d0 for q, d0 in frontier if dist(rp[0], q) < 1.5), default=None)
            d_b = min((d0 for q, d0 in frontier if dist(rp[-1], q) < 1.5), default=None)
            if d_a is None and d_b is None:
                continue
            done.add(id(r))
            dense = resample(rp, 6.0) + [rp[-1]]
            ds = [0.0]
            for i in range(1, len(dense)):
                ds.append(ds[-1] + dist(dense[i - 1], dense[i]))
            total = ds[-1]
            hs = []
            for v in ds:
                h = 0.0
                if d_a is not None:
                    h = max(h, ramp_h(d_a + v))
                if d_b is not None:
                    h = max(h, ramp_h(d_b + total - v))
                hs.append(h)
            r["pts"], r["h"], r["ramp"] = dense, hs, True
            if d_a is not None and d_a + total < RAMP:
                nxt.append((dense[-1], d_a + total))
            if d_b is not None and d_b + total < RAMP:
                nxt.append((dense[0], d_b + total))
        frontier = nxt
    print(f"ramps: {len(done)} approach ways")

    blockers = Blockers()
    for i in range(len(pts) - 1):
        blockers.add_line([pts[i], pts[i + 1]], attrs[i][2] / 2 + 3)
    for r in side:
        blockers.add_line(r["pts"], r["w"] / 2 + 2)

    blds = buildings(grid, pts)
    for b in blds:
        blockers.add_box(b["b"], 1.5)
    water, wlines, barriers, forests, osm_trees, lamps, junctions, landmarks = water_and_more(feats, grid)
    for wl in wlines:
        blockers.add_line(wl["pts"], wl["w"] / 2 + 1)

    # trees: OSM single trees + tree rows, then forest/park fill, nearest to the road first, capped
    cand = []
    for p, con in osm_trees:
        d, _, _ = route_dist(grid, p)
        cand.append((d, p, con))
    for poly, con, scrub in forests:
        xs = [q[0] for q in poly]
        ys = [q[1] for q in poly]
        step = 9.0
        x = math.floor(min(xs) / step) * step
        while x <= max(xs):
            y = math.floor(min(ys) / step) * step
            while y <= max(ys):
                q = (x + (hsh(x, y, 1) - 0.5) * 8, y + (hsh(x, y, 2) - 0.5) * 8)
                d, _, _ = route_dist(grid, q)
                if d < 70 and point_in_poly(q[0], q[1], poly):
                    cand.append((d + 4, q, con or hsh(x, y, 3) < 0.3))
                y += step
            x += step
    cand.sort(key=lambda c: c[0])
    trees = []
    tgrid = {}
    for d, p, con in cand:
        if math.hypot(*p) < CLUB_R or blockers.blocked(p):
            continue
        if any(point_in_poly(p[0], p[1], w) for w in water if len(w) > 3 and near_box(w, p)):
            continue
        key = (int(p[0] // 7), int(p[1] // 7))
        if any((key[0] + a, key[1] + b) in tgrid for a in (-1, 0, 1) for b in (-1, 0, 1)
               if tgrid.get((key[0] + a, key[1] + b)) and dist(tgrid[(key[0] + a, key[1] + b)], p) < 6.5):
            continue
        tgrid[key] = p
        trees.append((p, con, d < 25))
        if len(trees) >= 2400:
            break

    # signs: exits with destinations (OSM link ways leaving the route) + motorway junctions
    signs = []
    pathnodes = {n: i for i, (n, _) in enumerate(path)}
    for w in ways.values():
        t = w["tags"]
        ids = w["nodes"]
        if w["id"] in path_ways or ids[0] not in pathnodes:
            continue
        dest = t.get("destination")
        if not dest and t.get("highway", "").endswith("_link"):
            dest = link_target(ways, w, path_ways)
        if not dest:
            continue
        p = nodes[ids[0]]
        _, sv, _ = route_dist(grid, p)
        signs.append({"s": sv, "text": dest.replace(";", " / "), "ref": t.get("destination:ref", "")})
    for j in junctions:
        signs.append({"s": j["s"], "text": j["name"], "ref": j["ref"], "junction": True})
    signs.sort(key=lambda g: g["s"])

    # ── write ────────────────────────────────────────────────────────────────
    L = []
    L.append("-- AUTO-GENERATED by tools/race_to_luau.py. Do not edit by hand.")
    L.append("-- Data: OpenStreetMap contributors (ODbL); 3D BAG (3dbag.nl, CC BY 4.0).")
    L.append("-- Units: metres, +x = east, +y = north (origin 52.1016 N 4.3415 E).")
    L.append("-- route = { x, y, width, lanes, height, kind (r/p/m), lit, oneway }, in driving order.")
    L.append("return {")
    L.append(f"\tname = {lua_str(TRACK_NAME)},")
    L.append("\tisLoop = false,")
    L.append("\tlaps = 1,")
    L.append("\troute = {")
    for p, a, h in zip(pts, attrs, heights):
        L.append(f"\t\t{{ {num(p[0])}, {num(p[1])}, {num(a[2])}, {a[1]}, {num(h, 2)}, \"{a[0]}\", {a[3]}, {a[4]} }},")
    L.append("\t},")
    # named stretches for signs/HUD
    L.append("\tstretches = {")
    last = None
    for i, a in enumerate(attrs):
        key = (a[5], a[6])
        if key != last:
            L.append(f"\t\t{{ s = {num(s[i], 0)}, ref = {lua_str(a[5])}, name = {lua_str(a[6])} }},")
            last = key
    L.append("\t},")
    L.append("\tside = {")
    for r in side:
        hs = ""
        if r.get("h"):
            hs = ", h = { " + ", ".join(num(v, 2) for v in r["h"]) + " }"
        L.append(f"\t\t{{ k = \"{r['k']}\", w = {num(r['w'])}, pts = {pts_lua(dp(r['pts'], 0.3) if not r.get('h') else r['pts'])}{hs} }},")
    L.append("\t},")
    L.append("\tbuildings = {")
    for b in blds:
        cx, cy, Lb, Wb, a = b["b"]
        roof = "s" if b["roof"] in ("slanted", "multiple horizontal") and b["hmax"] - b["hmin"] > 1.2 else "f"
        L.append(f"\t\t{{ {num(cx)}, {num(cy)}, {num(Lb)}, {num(Wb)}, {num(a, 3)}, {num(b['hmin'] if roof == 's' else b['h'])}, "
                 f"{num(b['hmax'] if roof == 's' else b['h'])}, \"{roof}\" }},")
    L.append("\t},")
    L.append("\twater = {")
    for w in water:
        L.append(f"\t\t{pts_lua(w)},")
    L.append("\t},")
    L.append("\twaterLines = {")
    for wl in wlines:
        L.append(f"\t\t{{ w = {num(wl['w'])}, pts = {pts_lua(wl['pts'])} }},")
    L.append("\t},")
    L.append("\tbarriers = {")
    for b in barriers:
        L.append(f"\t\t{{ k = \"{b['k']}\", h = {num(b['h'])}, pts = {pts_lua(b['pts'])} }},")
    L.append("\t},")
    L.append("\ttrees = {")
    row = []
    for p, con, close in trees:
        row.append(f"{{{num(p[0])}, {num(p[1])}, {1 if con else 0}, {1 if close else 0}}}")
        if len(row) == 8:
            L.append("\t\t" + ", ".join(row) + ",")
            row = []
    if row:
        L.append("\t\t" + ", ".join(row) + ",")
    L.append("\t},")
    L.append("\tsigns = {")
    for g in signs:
        L.append(f"\t\t{{ s = {num(g['s'], 0)}, text = {lua_str(g['text'])}, ref = {lua_str(g['ref'])}, junction = {str(bool(g.get('junction'))).lower()} }},")
    L.append("\t},")
    L.append("\toverpasses = {")
    for o in overpasses:
        L.append(f"\t\t{{ s = {num(o['s'], 0)}, name = {lua_str(o['name'])} }},")
    L.append("\t},")
    L.append("\tlandmarks = {")
    for m in sorted(landmarks, key=lambda m: m["s"]):
        L.append(f"\t\t{{ s = {num(m['s'], 0)}, name = {lua_str(m['name'])}, x = {num(m['p'][0])}, y = {num(m['p'][1])}, d = {num(m['d'], 0)} }},")
    L.append("\t},")
    L.append("}")
    open(out_path, "w").write("\n".join(L) + "\n")
    print(f"route {s[-1]:.0f} m, {len(pts)} points; {len(side)} side roads; {len(blds)} buildings; "
          f"{len(water)} water polys, {len(wlines)} water lines; {len(barriers)} barriers; {len(trees)} trees; "
          f"{len(signs)} signs; {len(landmarks)} landmarks -> {out_path} ({os.path.getsize(out_path) // 1024} KB)")


def link_target(ways, link, path_ways):
    """Name of the first non-link road at the far end of a slip road (for exit signs without destination tags)."""
    end = link["nodes"][-1]
    for w in ways.values():
        t = w["tags"]
        if w["id"] in path_ways or w["id"] == link["id"] or t.get("highway", "").endswith("_link"):
            continue
        if end in w["nodes"] and t.get("name"):
            return t["name"]
    return None


def near_box(poly, p):
    xs = [q[0] for q in poly]
    ys = [q[1] for q in poly]
    return min(xs) <= p[0] <= max(xs) and min(ys) <= p[1] <= max(ys)


if __name__ == "__main__":
    main()
