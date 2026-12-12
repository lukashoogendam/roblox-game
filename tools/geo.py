"""Shared coordinate helpers: WGS84 <-> Dutch RD (EPSG:28992, approximate polynomial) and local metres."""
import math

ORIGIN = (52.1016, 4.3415)  # lat, lon of the local (0,0); must match osm_to_luau.py


def wgs_to_rd(lat, lon):
    dp = 0.36 * (lat - 52.15517440)
    dl = 0.36 * (lon - 5.38720621)
    x = (155000 + 190094.945 * dl - 11832.228 * dp * dl - 114.221 * dp**2 * dl - 32.391 * dl**3
         - 0.705 * dp - 2.340 * dp**3 * dl - 0.608 * dp * dl**3 + 0.008 * dl**2 + 0.148 * dp**2 * dl**3)
    y = (463000 + 309056.544 * dp + 3638.893 * dl**2 + 73.077 * dp**2 - 157.984 * dp * dl**2
         + 59.788 * dp**3 + 0.433 * dl - 6.439 * dp**2 * dl**2 - 0.032 * dp * dl + 0.092 * dl**4 - 0.054 * dp * dl**4)
    return x, y


def rd_to_wgs(x, y):
    dx = (x - 155000) * 1e-5
    dy = (y - 463000) * 1e-5
    lat = 52.15517440 + (3235.65389 * dy - 32.58297 * dx**2 - 0.24750 * dy**2 - 0.84978 * dx**2 * dy
                         - 0.06550 * dy**3 - 0.01709 * dx**2 * dy**2 - 0.00738 * dx + 0.00530 * dx**4
                         - 0.00039 * dx**2 * dy**3 + 0.00033 * dx**4 * dy - 0.00012 * dx * dy) / 3600
    lon = 5.38720621 + (5260.52916 * dx + 105.94684 * dx * dy + 2.45656 * dx * dy**2 - 0.81885 * dx**3
                        + 0.05594 * dx * dy**3 - 0.05607 * dx**3 * dy + 0.01199 * dy - 0.00256 * dx**3 * dy**2
                        + 0.00128 * dx * dy**4 + 0.00022 * dy**2 - 0.00022 * dx**2 + 0.00026 * dx**5) / 3600
    return lat, lon


def wgs_to_local(lat, lon):
    x = (lon - ORIGIN[1]) * 111320 * math.cos(math.radians(ORIGIN[0]))
    y = (lat - ORIGIN[0]) * 110540
    return x, y


def rd_to_local(x, y):
    return wgs_to_local(*rd_to_wgs(x, y))
