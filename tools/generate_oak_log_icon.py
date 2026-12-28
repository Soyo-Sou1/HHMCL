#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Generate the HMCL Harmony oak-log icons using ONLY the Python 3 standard library.

What this script does
---------------------
1. Extracts ``assets/minecraft/textures/block/oak_log.png`` and ``oak_log_top.png``
   from the installed Minecraft jar and decodes them with the small PNG decoder
   below (palette / grey / RGB / RGBA, bit depths 1/2/4/8/16, all five filters).
2. Ray traces a Minecraft oak-log unit cube ``[-0.5, 0.5]^3`` with a perspective
   camera placed in the (+X, +Y, +Z) octant:
       yaw = 45 deg, pitch = 23 deg, vertical FOV = 32 deg
   so the visible faces are top (+Y), right-front (+X) and left-front (+Z).
3. Every pixel casts a ray against the cube (slab test).  Hit points are mapped
   to 16x16 texels and sampled with STRICT nearest neighbour
   (``int(u * 16)``, ``int(v * 16)``) -- no bilinear filtering, no mip-maps.
4. 4x4 supersampling is used ONLY on pixels that the outer silhouette crosses:
   there the fraction of hitting sub-samples (coverage) is blended against a
   pure #FFFFFF background.  Pixels fully inside the silhouette use exactly one
   centre ray, so the texture pixels stay razor sharp.
5. Lighting is the classic Minecraft directional scheme:
       top (+Y)   = oak_log_top x 1.00
       +X (right) = oak_log     x 0.80
       +Z (left)  = oak_log     x 0.64
6. RGBA PNG files are encoded by hand (zlib + struct + CRC32), written to the
   repo + export locations, read back from disk and verified byte-accurately:
   sizes, corner pixels, border whiteness, non-white bbox / coverage and SHA-256.
   The legacy ``app_icon.svg`` / ``startIcon.svg`` files are deleted.

Note on framing
---------------
With FOV = 32 deg and distance 3.45 the cube would span 75.8 % of the canvas
height.  To honour the requested framing (cube ~68 % of canvas height, clean
icon margins) while keeping yaw / pitch / FOV exactly as specified, the camera
distance is solved by bisection (about 3.83) and the projection is shifted by a
lens offset so the projected silhouette is exactly centred on the canvas.

Usage
-----
    python tools/generate_oak_log_icon.py --jar <path-to-minecraft.jar>
    python tools/generate_oak_log_icon.py --jar <path-to-minecraft.jar> --export-dir <dir>
    $env:MINECRAFT_JAR = '<path-to-minecraft.jar>'; python tools/generate_oak_log_icon.py
    python tools/generate_oak_log_icon.py --json       # machine-readable report

The Minecraft jar may be supplied by ``--jar`` or the ``MINECRAFT_JAR``
environment variable; when neither is provided the script prints a clear
Chinese usage hint. By default only repo-local outputs are written. Extra
1024px copies are opt-in via one or more ``--export-dir`` arguments.

Running the script with a jar argument recreates every repo-local output from
scratch and is deterministic: the same jar always produces byte-identical PNG files.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import struct
import sys
import zipfile
import zlib

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

# ===========================================================================
# Configuration (defaults reflect the requested output layout)
# ===========================================================================

SCRIPT_PATH = os.path.abspath(__file__)
SCRIPT_DIR = os.path.dirname(SCRIPT_PATH)
DEFAULT_REPO_ROOT = os.path.dirname(SCRIPT_DIR)

DEFAULT_EXPORT_DIRS = ()

TEXTURE_ENTRIES = {
    "side": "assets/minecraft/textures/block/oak_log.png",
    "top": "assets/minecraft/textures/block/oak_log_top.png",
}
TEXTURE_SIZE = 16

# Camera and framing --------------------------------------------------------
YAW_DEG = 45.0
PITCH_DEG = 23.0
FOV_Y_DEG = 32.0
NOMINAL_DISTANCE = 3.45            # nominal value from the brief (-> 75.8 % height at 32 deg FOV)
TARGET_CUBE_HEIGHT_FRACTION = 0.68  # solved distance makes the geometric silhouette 68 % tall
REFERENCE_CANVAS = 1024

# Rendering -----------------------------------------------------------------
SUPERSAMPLE_GRID = 4               # 4x4 = 16 sub-samples, outer silhouette pixels only
BACKGROUND = 255                   # pure #FFFFFF background
LIGHT_TOP = 1.00
LIGHT_POS_X = 0.80
LIGHT_POS_Z = 0.64
CUBE_LO = -0.5
CUBE_HI = 0.5
FACE_TEXELS = 16.0
HULL_EPS = 1e-9

# Outputs -------------------------------------------------------------------
ICON_SIZE = 1024
APP_ICON_SIZE = 512

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


# ===========================================================================
# PNG decoding (pure standard library: zlib + struct)
# ===========================================================================

def _chunk(tag: bytes, payload: bytes) -> bytes:
    """Serialise one PNG chunk: length + tag + payload + CRC32."""
    crc = zlib.crc32(tag)
    crc = zlib.crc32(payload, crc) & 0xFFFFFFFF
    return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", crc)


def decode_png(data: bytes):
    """Decode a non-interlaced PNG into ``(width, height, rows)``.

    ``rows`` is a list of ``height`` ``bytearray`` objects, each holding
    ``width * 4`` bytes of 8-bit RGBA.  Supported colour types: 0 (grey),
    2 (RGB), 3 (palette), 4 (grey + alpha) and 6 (RGBA) with bit depths
    1/2/4/8/16 as permitted by the PNG specification.  All five PNG scanline
    filters (None, Sub, Up, Average, Paeth) are implemented.  Chunk CRCs are
    validated while decoding.
    """
    if data[:8] != PNG_SIGNATURE:
        raise ValueError("not a PNG file (bad signature)")
    pos = 8
    end = len(data)
    ihdr = None
    palette = None
    trns = None
    idat = bytearray()
    while pos + 12 <= end:
        length, tag = struct.unpack(">I4s", data[pos:pos + 8])
        start = pos + 8
        stop = start + length
        if stop + 4 > end:
            raise ValueError("truncated PNG chunk %r" % (tag,))
        payload = data[start:stop]
        (crc,) = struct.unpack(">I", data[stop:stop + 4])
        if (zlib.crc32(tag + payload) & 0xFFFFFFFF) != crc:
            raise ValueError("CRC mismatch in PNG chunk %r" % (tag,))
        pos = stop + 4
        if tag == b"IHDR":
            ihdr = struct.unpack(">IIBBBBB", payload)
        elif tag == b"PLTE":
            palette = [tuple(payload[i:i + 3]) for i in range(0, len(payload) - 2, 3)]
        elif tag == b"tRNS":
            trns = bytes(payload)
        elif tag == b"IDAT":
            idat += payload
        elif tag == b"IEND":
            break
    if ihdr is None or not idat:
        raise ValueError("PNG is missing its IHDR or IDAT chunk")

    width, height, depth, color_type, compression, filter_method, interlace = ihdr
    if compression != 0 or filter_method != 0:
        raise ValueError("unsupported PNG compression/filter method")
    if interlace != 0:
        raise NotImplementedError("interlaced (Adam7) PNG is not supported")
    if width <= 0 or height <= 0:
        raise ValueError("invalid PNG dimensions %dx%d" % (width, height))
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color_type)
    if channels is None:
        raise ValueError("unsupported PNG colour type %r" % (color_type,))
    if depth not in (1, 2, 4, 8, 16):
        raise ValueError("unsupported PNG bit depth %r" % (depth,))
    if color_type == 3 and (depth == 16 or palette is None):
        raise ValueError("palette PNG needs PLTE and a bit depth of 1/2/4/8")
    if color_type in (2, 4, 6) and depth < 8:
        raise ValueError("invalid bit depth %d for colour type %d" % (depth, color_type))

    bits_per_pixel = channels * depth
    bpp = max(1, bits_per_pixel // 8)          # filter byte step
    stride = (width * bits_per_pixel + 7) // 8
    try:
        raw = zlib.decompress(bytes(idat))
    except zlib.error as exc:
        raise ValueError("corrupt IDAT stream: %s" % (exc,))
    if len(raw) < (stride + 1) * height:
        raise ValueError("PNG pixel data is too short")

    # --- unfilter scanlines -------------------------------------------------
    scanlines = []
    prev = bytearray(stride)
    p = 0
    for _ in range(height):
        ftype = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if ftype == 0:                          # None
            pass
        elif ftype == 1:                        # Sub
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif ftype == 2:                        # Up
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ftype == 3:                        # Average
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:                        # Paeth
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pa = abs(b - c)
                pb = abs(a - c)
                pc = abs(a + b - c - c)
                if pa <= pb and pa <= pc:
                    pred = a
                elif pb <= pc:
                    pred = b
                else:
                    pred = c
                line[i] = (line[i] + pred) & 0xFF
        else:
            raise ValueError("unknown PNG filter type %d" % (ftype,))
        scanlines.append(line)
        prev = line

    # --- convert samples to 8-bit RGBA --------------------------------------
    maxval = (1 << depth) - 1
    scale = 255.0 / maxval
    trns_gray = trns_rgb = None
    if trns is not None:
        if color_type == 0 and len(trns) >= 2:
            trns_gray = struct.unpack(">H", trns[:2])[0]
        elif color_type == 2 and len(trns) >= 6:
            trns_rgb = struct.unpack(">HHH", trns[:6])

    def sample(line, x):
        """Read the x-th sample of a scanline as a raw (unnormalised) integer."""
        if depth == 8:
            return line[x]
        if depth == 16:
            return (line[2 * x] << 8) | line[2 * x + 1]
        bit = x * depth
        return (line[bit >> 3] >> (8 - depth - (bit & 7))) & maxval

    def to8(value):
        if depth == 8:
            return value
        if depth == 16:
            return value >> 8
        return int(value * scale + 0.5)

    rgba_rows = []
    if color_type == 6 and depth == 8:
        rgba_rows = scanlines                      # already tightly packed RGBA
    elif color_type == 2 and depth == 8:
        for line in scanlines:
            out = bytearray(width * 4)
            out[0::4] = line[0::3]
            out[1::4] = line[1::3]
            out[2::4] = line[2::3]
            out[3::4] = b"\xff" * width
            rgba_rows.append(out)
    elif color_type == 3:
        # Expand the palette to RGBA once, then map every pixel index.
        entries = []
        for idx, (r, g, b) in enumerate(palette):
            a = trns[idx] if (trns is not None and idx < len(trns)) else 255
            entries.append(bytes((r, g, b, a)))
        for line in scanlines:
            out = bytearray(width * 4)
            if depth == 8:
                for x in range(width):
                    idx = line[x]
                    if idx >= len(entries):
                        raise ValueError("palette index %d out of range" % idx)
                    out[x * 4:x * 4 + 4] = entries[idx]
            else:
                for x in range(width):
                    bit = x * depth
                    idx = (line[bit >> 3] >> (8 - depth - (bit & 7))) & maxval
                    if idx >= len(entries):
                        raise ValueError("palette index %d out of range" % idx)
                    out[x * 4:x * 4 + 4] = entries[idx]
            rgba_rows.append(out)
    elif color_type == 0:
        for line in scanlines:
            out = bytearray(width * 4)
            for x in range(width):
                raw_value = line[x] if depth == 8 else (
                    (line[2 * x] << 8) | line[2 * x + 1] if depth == 16 else
                    (line[(x * depth) >> 3] >> (8 - depth - ((x * depth) & 7))) & maxval)
                grey = to8(raw_value)
                a = 0 if (trns_gray is not None and raw_value == trns_gray) else 255
                i = x * 4
                out[i] = grey
                out[i + 1] = grey
                out[i + 2] = grey
                out[i + 3] = a
            rgba_rows.append(out)
    elif color_type == 4:
        for line in scanlines:
            out = bytearray(width * 4)
            for x in range(width):
                if depth == 8:
                    grey, a = line[2 * x], line[2 * x + 1]
                else:
                    grey, a = line[4 * x], line[4 * x + 2]
                i = x * 4
                out[i] = grey
                out[i + 1] = grey
                out[i + 2] = grey
                out[i + 3] = a
            rgba_rows.append(out)
    elif color_type == 2:                          # RGB, 16-bit
        for line in scanlines:
            out = bytearray(width * 4)
            for x in range(width):
                r = (line[6 * x] << 8) | line[6 * x + 1]
                g = (line[6 * x + 2] << 8) | line[6 * x + 3]
                b = (line[6 * x + 4] << 8) | line[6 * x + 5]
                a = 0 if (trns_rgb is not None and (r, g, b) == trns_rgb) else 255
                i = x * 4
                out[i] = r >> 8
                out[i + 1] = g >> 8
                out[i + 2] = b >> 8
                out[i + 3] = a
            rgba_rows.append(out)
    elif color_type == 6:                          # RGBA, 16-bit
        for line in scanlines:
            out = bytearray(width * 4)
            for x in range(width):
                i = x * 4
                out[i] = line[8 * x]
                out[i + 1] = line[8 * x + 2]
                out[i + 2] = line[8 * x + 4]
                out[i + 3] = line[8 * x + 6]
            rgba_rows.append(out)
    else:  # pragma: no cover - guarded above
        raise ValueError("unsupported PNG colour type %r" % (color_type,))
    return width, height, rgba_rows


def encode_png(width: int, height: int, rgba_rows, compress_level: int = 9) -> bytes:
    """Encode 8-bit RGBA rows as a PNG (colour type 6, 8-bit, non-interlaced).

    Rows after the first are filtered with the Up filter (type 2); the first
    row uses None (type 0).  The checksummed IDAT stream is zlib-compressed.
    """
    stride = width * 4
    if len(rgba_rows) != height:
        raise ValueError("expected %d rows, got %d" % (height, len(rgba_rows)))
    raw = bytearray()
    prev = None
    for row in rgba_rows:
        if len(row) != stride:
            raise ValueError("row has %d bytes, expected %d" % (len(row), stride))
        if prev is None:
            raw.append(0)                          # filter None
            raw += row
        else:
            raw.append(2)                          # filter Up
            raw += bytes((a - b) & 0xFF for a, b in zip(row, prev))
        prev = row
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw), compress_level)
    return PNG_SIGNATURE + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


def parse_ihdr(data: bytes) -> dict:
    """Read the IHDR fields straight from the encoded bytes (no full decode)."""
    if data[:8] != PNG_SIGNATURE:
        raise ValueError("not a PNG file (bad signature)")
    length, tag = struct.unpack(">I4s", data[8:16])
    if tag != b"IHDR" or length != 13:
        raise ValueError("PNG does not start with a 13-byte IHDR chunk")
    width, height, depth, ctype, comp, filt, interlace = struct.unpack(">IIBBBBB", data[16:29])
    return {
        "width": width,
        "height": height,
        "bit_depth": depth,
        "color_type": ctype,
        "compression": comp,
        "filter": filt,
        "interlace": interlace,
    }


# ===========================================================================
# Textures
# ===========================================================================

def resolve_jar(jar_argument) -> str:
    """Return a readable Minecraft jar containing both oak_log textures.

    An explicit ``--jar`` argument takes precedence, then the ``MINECRAFT_JAR``
    environment variable. No machine-specific paths are embedded in the script.
    """
    tried = []
    if jar_argument:
        tried.append(jar_argument)
    env_jar = os.environ.get("MINECRAFT_JAR")
    if env_jar and env_jar not in tried:
        tried.append(env_jar)
    if not tried:
        raise FileNotFoundError(
            "未提供 Minecraft jar。请使用 --jar <path-to-minecraft.jar>，"
            "或设置环境变量 MINECRAFT_JAR=<path-to-minecraft.jar>。"
            "该 jar 需包含 assets/minecraft/textures/block/oak_log.png 与 oak_log_top.png。"
        )
    for path in tried:
        if not path or not os.path.isfile(path):
            continue
        try:
            with zipfile.ZipFile(path) as zf:
                names = set(zf.namelist())
        except zipfile.BadZipFile:
            continue
        if all(entry in names for entry in TEXTURE_ENTRIES.values()):
            return path
    raise FileNotFoundError(
        "未找到包含橡木原木纹理的 Minecraft jar。已检查: "
        + ", ".join(str(item) for item in tried)
        + "。请使用 --jar <path-to-minecraft.jar> 或设置 MINECRAFT_JAR 指向正确的 Minecraft jar。"
    )


def load_textures(jar_path: str) -> dict:
    """Extract and decode the 16x16 oak_log side and top textures from the jar."""
    textures = {}
    with zipfile.ZipFile(jar_path) as zf:
        for key, entry in TEXTURE_ENTRIES.items():
            width, height, rows = decode_png(zf.read(entry))
            if (width, height) != (TEXTURE_SIZE, TEXTURE_SIZE):
                raise ValueError("%s: expected %dx%d, got %dx%d" % (
                    entry, TEXTURE_SIZE, TEXTURE_SIZE, width, height))
            if any(len(row) != TEXTURE_SIZE * 4 for row in rows):
                raise ValueError("%s: unexpected row layout" % (entry,))
            textures[key] = rows
    return textures


def _shade_table(texture, factor: float):
    """Return a 16x16 table of RGB texels multiplied by ``factor`` (alpha kept)."""
    table = []
    for y in range(TEXTURE_SIZE):
        line = texture[y]
        row = []
        for x in range(TEXTURE_SIZE):
            i = x * 4
            r = int(line[i] * factor + 0.5)
            g = int(line[i + 1] * factor + 0.5)
            b = int(line[i + 2] * factor + 0.5)
            row.append((
                r if r < 255 else 255,
                g if g < 255 else 255,
                b if b < 255 else 255,
                line[i + 3],
            ))
        table.append(row)
    return table


def build_face_tables(textures: dict) -> dict:
    """Pre-shade every face once: top x1.00, +X x0.80, +Z x0.64."""
    side = textures["side"]
    top = textures["top"]
    return {
        "top": _shade_table(top, LIGHT_TOP),
        "px": _shade_table(side, LIGHT_POS_X),
        "pz": _shade_table(side, LIGHT_POS_Z),
        # Faces that are never visible from this camera get harmless stand-ins
        # so that the tracer is geometrically complete for any ray direction.
        "bottom": _shade_table(top, 0.5),
        "nx": _shade_table(side, 0.5),
        "nz": _shade_table(side, 0.5),
    }


# ===========================================================================
# Camera and cube geometry
# ===========================================================================

def _cube_corners():
    return [(x, y, z) for x in (CUBE_LO, CUBE_HI) for y in (CUBE_LO, CUBE_HI) for z in (CUBE_LO, CUBE_HI)]


CUBE_CORNERS = tuple(_cube_corners())


class Camera:
    """Pin-hole camera orbiting the cube centre, with pre-multiplied ray vectors.

    Continuous pixel coordinates ``(sx, sy)`` run from 0 to width/height with
    pixel centres at half-integers.  The ray direction without normalisation is

        direction(sx, sy) = D0 + Dx * sx + Dy * sy

    which is all the slab intersection needs (positive scaling does not change
    the hit point).
    """

    __slots__ = (
        "ox", "oy", "oz", "fx", "fy", "fz", "rx", "ry", "rz", "ux", "uy", "uz",
        "t", "ax", "off_x", "off_y", "width", "height",
        "d0x", "d0y", "d0z", "dxx", "dxy", "dxz", "dyx", "dyy", "dyz",
    )

    def __init__(self, distance, width, height, off_x=0.0, off_y=0.0,
                 yaw_deg=YAW_DEG, pitch_deg=PITCH_DEG, fov_y_deg=FOV_Y_DEG):
        yaw = math.radians(yaw_deg)
        pitch = math.radians(pitch_deg)
        cp = math.cos(pitch)
        sp = math.sin(pitch)
        # Unit vector from the cube centre towards the camera.
        to_x = cp * math.sin(yaw)
        to_y = sp
        to_z = cp * math.cos(yaw)
        self.ox = distance * to_x
        self.oy = distance * to_y
        self.oz = distance * to_z
        # Forward axis (camera -> cube centre).
        fx, fy, fz = -to_x, -to_y, -to_z
        # Right axis = normalize(cross(forward, world_up)), world_up = +Y.
        rx, ry, rz = -fz, 0.0, fx
        rl = math.hypot(rx, rz)
        rx /= rl
        rz /= rl
        # Up axis = cross(right, forward).
        ux = ry * fz - rz * fy
        uy = rz * fx - rx * fz
        uz = rx * fy - ry * fx
        self.fx, self.fy, self.fz = fx, fy, fz
        self.rx, self.ry, self.rz = rx, ry, rz
        self.ux, self.uy, self.uz = ux, uy, uz
        self.t = math.tan(math.radians(fov_y_deg) * 0.5)
        self.width = width
        self.height = height
        self.ax = width / height
        self.off_x = off_x
        self.off_y = off_y
        t = self.t
        ax = self.ax
        # Physical image-plane coordinates for continuous pixel (sx, sy):
        #   p_x = (2*sx/width - 1) * ax - off_x      (then ndc_x = p_x/ax + off_x)
        #   p_y = (1 - 2*sy/height) - off_y
        # direction = forward + right * (t * ax * p_x) + up * (t * p_y)
        # Lens offsets are subtracted here because adding them to NDC in
        # ``project`` moves the image content in the opposite pixel direction.
        self.d0x = fx + rx * t * (-ax - off_x) + ux * t * (1.0 - off_y)
        self.d0y = fy + ry * t * (-ax - off_x) + uy * t * (1.0 - off_y)
        self.d0z = fz + rz * t * (-ax - off_x) + uz * t * (1.0 - off_y)
        self.dxx = rx * t * (2.0 * ax / width)
        self.dxy = ry * t * (2.0 * ax / width)
        self.dxz = rz * t * (2.0 * ax / width)
        self.dyx = -ux * t * (2.0 / height)
        self.dyy = -uy * t * (2.0 / height)
        self.dyz = -uz * t * (2.0 / height)

    def project(self, x, y, z):
        """Project a world point to continuous pixel coordinates."""
        vx = x - self.ox
        vy = y - self.oy
        vz = z - self.oz
        depth = vx * self.fx + vy * self.fy + vz * self.fz
        xc = vx * self.rx + vy * self.ry + vz * self.rz
        yc = vx * self.ux + vy * self.uy + vz * self.uz
        ndc_x = xc / (depth * self.t) * self.ax + self.off_x
        ndc_y = yc / (depth * self.t) + self.off_y
        return ((ndc_x + 1.0) * 0.5 * self.width, (1.0 - ndc_y) * 0.5 * self.height)


def convex_hull(points):
    """Monotone-chain convex hull, returned with positive shoelace area.

    With positive signed area a point is inside iff cross(edge, point - a) >= 0
    for every hull edge.
    """
    pts = sorted(set(points))
    if len(pts) <= 2:
        return pts

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    lower = []
    for p in pts:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], p) <= 0.0:
            lower.pop()
        lower.append(p)
    upper = []
    for p in reversed(pts):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], p) <= 0.0:
            upper.pop()
        upper.append(p)
    hull = lower[:-1] + upper[:-1]
    area2 = 0.0
    n = len(hull)
    for i in range(n):
        x1, y1 = hull[i]
        x2, y2 = hull[(i + 1) % n]
        area2 += x1 * y2 - x2 * y1
    if area2 < 0.0:
        hull.reverse()
    return hull


def silhouette_hull(cam: Camera):
    """Outer silhouette of the cube = convex hull of the 8 projected corners."""
    return convex_hull([cam.project(x, y, z) for (x, y, z) in CUBE_CORNERS])


def solve_camera_distance(target_fraction=TARGET_CUBE_HEIGHT_FRACTION,
                          fov_y_deg=FOV_Y_DEG, yaw_deg=YAW_DEG, pitch_deg=PITCH_DEG,
                          reference=REFERENCE_CANVAS) -> float:
    """Bisect the camera distance so the cube is ``target_fraction`` of the height.

    The silhouette height shrinks monotonically as the camera moves away, so a
    plain bisection converges to sub-pixel precision in a few dozen steps.
    """
    target = target_fraction * reference

    def height_at(distance):
        cam = Camera(distance, reference, reference, yaw_deg=yaw_deg,
                     pitch_deg=pitch_deg, fov_y_deg=fov_y_deg)
        ys = [cam.project(*corner)[1] for corner in CUBE_CORNERS]
        return max(ys) - min(ys)

    lo, hi = 1.5, 60.0
    if not (height_at(lo) > target > height_at(hi)):
        raise RuntimeError("cannot frame the cube at %.1f%% height" % (target_fraction * 100.0))
    for _ in range(80):
        mid = 0.5 * (lo + hi)
        if height_at(mid) > target:
            lo = mid
        else:
            hi = mid
    return 0.5 * (lo + hi)


def framed_camera(distance, width, height) -> Camera:
    """Camera whose projected cube silhouette is centred in the canvas.

    A lens shift (additive principal-point offset in NDC) translates the
    projected silhouette exactly without altering perspective; it is chosen so
    the silhouette bounding box is centred both horizontally and vertically,
    which gives equal safe margins on opposite sides of the icon.
    """
    probe = Camera(distance, width, height)
    xs = [probe.project(*corner)[0] for corner in CUBE_CORNERS]
    ys = [probe.project(*corner)[1] for corner in CUBE_CORNERS]
    cx = 0.5 * (min(xs) + max(xs))
    cy = 0.5 * (min(ys) + max(ys))
    off_x = (0.5 * width - cx) * 2.0 / width
    off_y = (cy - 0.5 * height) * 2.0 / height
    return Camera(distance, width, height, off_x=off_x, off_y=off_y)


# ===========================================================================
# Ray tracing / shading
# ===========================================================================

def intersect_cube(ox, oy, oz, dx, dy, dz):
    """Slab intersection of a ray with the cube [-0.5, 0.5]^3.

    Returns ``(t_entry, axis, sign)`` for the first surface hit in front of the
    ray origin, or ``None`` when the ray misses.  ``axis`` is 0/1/2 for X/Y/Z and
    ``sign`` is +1 on the positive (max) face and -1 on the negative face.
    """
    tmin = -1e300
    tmax = 1e300
    axis = -1
    sign = 1
    # Entry-face sign convention: a ray travelling in +axis direction enters
    # through the -0.5 face (sign -1); a ray travelling in -axis direction
    # enters through the +0.5 face (sign +1).  With the camera in the +X/+Y/+Z
    # octant the visible faces therefore come out as +Y, +X and +Z.
    # --- X slab
    if dx > 1e-300 or dx < -1e-300:
        inv = 1.0 / dx
        t_lo = (-0.5 - ox) * inv
        t_hi = (0.5 - ox) * inv
        if dx > 0.0:
            tmin, tmax, axis, sign = t_lo, t_hi, 0, -1
        else:
            tmin, tmax, axis, sign = t_hi, t_lo, 0, 1
    elif ox < -0.5 or ox > 0.5:
        return None
    # --- Y slab
    if dy > 1e-300 or dy < -1e-300:
        inv = 1.0 / dy
        t_lo = (-0.5 - oy) * inv
        t_hi = (0.5 - oy) * inv
        if dy > 0.0:
            t1, t2, s = t_lo, t_hi, -1
        else:
            t1, t2, s = t_hi, t_lo, 1
        if t1 > tmin:
            tmin, axis, sign = t1, 1, s
        if t2 < tmax:
            tmax = t2
        if tmin > tmax:
            return None
    elif oy < -0.5 or oy > 0.5:
        return None
    # --- Z slab
    if dz > 1e-300 or dz < -1e-300:
        inv = 1.0 / dz
        t_lo = (-0.5 - oz) * inv
        t_hi = (0.5 - oz) * inv
        if dz > 0.0:
            t1, t2, s = t_lo, t_hi, -1
        else:
            t1, t2, s = t_hi, t_lo, 1
        if t1 > tmin:
            tmin, axis, sign = t1, 2, s
        if t2 < tmax:
            tmax = t2
        if tmin > tmax:
            return None
    elif oz < -0.5 or oz > 0.5:
        return None
    if tmin > 0.0 and tmin <= tmax:
        return tmin, axis, sign
    return None


def hit_color(ox, oy, oz, dx, dy, dz, tables):
    """Ray-cube hit -> shaded RGBA texel, or ``None`` on a miss.

    UV mapping (outside view, un-mirrored, texture top = cube top):
        +Y (top)   u = x + 0.5,  v = z + 0.5
        +X (right) u = 0.5 - z,  v = 0.5 - y
        +Z (left)  u = x + 0.5,  v = 0.5 - y
    Sampling is STRICT nearest neighbour: ``int(u * 16)`` / ``int(v * 16)``.
    """
    hit = intersect_cube(ox, oy, oz, dx, dy, dz)
    if hit is None:
        return None
    t, axis, sign = hit
    hx = ox + t * dx
    hy = oy + t * dy
    hz = oz + t * dz
    if axis == 1:
        v = hz + 0.5
        if sign > 0:
            table = tables["top"]
            u = hx + 0.5
        else:
            table = tables["bottom"]
            u = hx + 0.5
    elif axis == 0:
        v = 0.5 - hy
        if sign > 0:
            table = tables["px"]
            u = 0.5 - hz
        else:
            table = tables["nx"]
            u = hz + 0.5
    else:
        v = 0.5 - hy
        if sign > 0:
            table = tables["pz"]
            u = hx + 0.5
        else:
            table = tables["nz"]
            u = 0.5 - hx
    tx = int(u * FACE_TEXELS)
    ty = int(v * FACE_TEXELS)
    if tx < 0:
        tx = 0
    elif tx > 15:
        tx = 15
    if ty < 0:
        ty = 0
    elif ty > 15:
        ty = 15
    return table[ty][tx]


def render_icon(textures, width, height, distance=None, face_tables=None):
    """Ray trace the oak-log cube and return ``(rgba_rows, info)``.

    * Pixels whose four corners are all inside the projected silhouette are
      rendered with one centre ray: coverage 1, exact nearest-neighbour texel.
    * Pixels inside the silhouette's bounding box that are not fully inside are
      the only ones that receive 4x4 supersampling; their colour is the texel of
      the hitting sub-sample closest to the pixel centre and only the coverage
      (hit fraction) blends that colour towards pure white.
    * Pixels outside the bounding box are left at exactly (255, 255, 255, 255).
    """
    if distance is None:
        distance = solve_camera_distance()
    if face_tables is None:
        face_tables = build_face_tables(textures)
    cam = framed_camera(distance, width, height)
    hull = silhouette_hull(cam)
    n = len(hull)
    edges = []
    for i in range(n):
        ax_, ay_ = hull[i]
        bx_, by_ = hull[(i + 1) % n]
        edges.append((ax_, ay_, bx_ - ax_, by_ - ay_))

    def inside(x, y):
        for ax_, ay_, ex_, ey_ in edges:
            if ex_ * (y - ay_) - ey_ * (x - ax_) < -HULL_EPS:
                return False
        return True

    hx0 = min(p[0] for p in hull)
    hx1 = max(p[0] for p in hull)
    hy0 = min(p[1] for p in hull)
    hy1 = max(p[1] for p in hull)
    ix0 = max(0, int(math.floor(hx0)))
    ix1 = min(width, int(math.ceil(hx1)))
    iy0 = max(0, int(math.floor(hy0)))
    iy1 = min(height, int(math.ceil(hy1)))

    ox, oy, oz = cam.ox, cam.oy, cam.oz
    d0x, d0y, d0z = cam.d0x, cam.d0y, cam.d0z
    dxx, dxy, dxz = cam.dxx, cam.dxy, cam.dxz
    dyx, dyy, dyz = cam.dyx, cam.dyy, cam.dyz
    grid = SUPERSAMPLE_GRID
    sub_step = 1.0 / grid
    sub_samples = [((i + 0.5) * sub_step, (j + 0.5) * sub_step)
                   for j in range(grid) for i in range(grid)]
    inv_count = 1.0 / (grid * grid)
    background = float(BACKGROUND)
    white_row = bytes([BACKGROUND]) * (width * 4)
    rows_out = []

    for py in range(height):
        row = bytearray(white_row)
        if iy0 <= py < iy1:
            y0 = float(py)
            y1 = y0 + 1.0
            for px in range(ix0, ix1):
                x0 = float(px)
                x1 = x0 + 1.0
                if (inside(x0, y0) and inside(x1, y0) and inside(x1, y1) and inside(x0, y1)):
                    # Fully covered pixel: single centre ray, no colour blending.
                    sx = x0 + 0.5
                    sy = y0 + 0.5
                    dx = d0x + dxx * sx + dyx * sy
                    dy = d0y + dxy * sx + dyy * sy
                    dz = d0z + dxz * sx + dyz * sy
                    col = hit_color(ox, oy, oz, dx, dy, dz, face_tables)
                    if col is not None:
                        i = px * 4
                        alpha = col[3] / 255.0
                        if alpha >= 1.0:
                            row[i] = col[0]
                            row[i + 1] = col[1]
                            row[i + 2] = col[2]
                        else:
                            inv = background * (1.0 - alpha)
                            row[i] = int(col[0] * alpha + inv + 0.5)
                            row[i + 1] = int(col[1] * alpha + inv + 0.5)
                            row[i + 2] = int(col[2] * alpha + inv + 0.5)
                        continue
                    # Numerical fall-through: treat as a silhouette pixel.
                # --- outer-silhouette pixel: 4x4 coverage supersampling -------
                hits = []
                for sox, soy in sub_samples:
                    sx = x0 + sox
                    sy = y0 + soy
                    dx = d0x + dxx * sx + dyx * sy
                    dy = d0y + dxy * sx + dyy * sy
                    dz = d0z + dxz * sx + dyz * sy
                    col = hit_color(ox, oy, oz, dx, dy, dz, face_tables)
                    if col is not None:
                        ex_ = sox - 0.5
                        ey_ = soy - 0.5
                        hits.append((ex_ * ex_ + ey_ * ey_, col))
                if not hits:
                    continue
                coverage = len(hits) * inv_count
                # Nearest-to-centre hitting sub-sample decides the colour, so
                # texel colours are never averaged with one another.
                best = hits[0]
                for item in hits[1:]:
                    if item[0] < best[0]:
                        best = item
                col = best[1]
                alpha = coverage * (col[3] / 255.0)
                inv = background * (1.0 - alpha)
                i = px * 4
                row[i] = int(col[0] * alpha + inv + 0.5)
                row[i + 1] = int(col[1] * alpha + inv + 0.5)
                row[i + 2] = int(col[2] * alpha + inv + 0.5)
        rows_out.append(row)

    info = {
        "width": width,
        "height": height,
        "distance": distance,
        "offset_x": cam.off_x,
        "offset_y": cam.off_y,
        "silhouette_hull": [[hx, hy] for hx, hy in hull],
        "silhouette_bbox": [hx0, hy0, hx1, hy1],
        "silhouette_height_fraction": (hy1 - hy0) / height,
        "sample_grid": grid,
    }
    return rows_out, info


# ===========================================================================
# Verification helpers
# ===========================================================================

def inspect_icon_data(data: bytes) -> dict:
    """Decode PNG bytes and collect the metrics used for the verification report."""
    ihdr = parse_ihdr(data)
    width, height, rows = decode_png(data)
    if (width, height) != (ihdr["width"], ihdr["height"]):
        raise ValueError("decoded size differs from IHDR")

    def pixel(x, y):
        row = rows[y]
        i = x * 4
        return [row[i], row[i + 1], row[i + 2], row[i + 3]]

    corners = {
        "top_left": pixel(0, 0),
        "top_right": pixel(width - 1, 0),
        "bottom_left": pixel(0, height - 1),
        "bottom_right": pixel(width - 1, height - 1),
    }

    # One pass over every pixel: exact non-white bounding box + count.
    min_x, min_y, max_x, max_y = width, height, -1, -1
    nonwhite = 0
    for y in range(height):
        row = rows[y]
        for x in range(width):
            i = x * 4
            if row[i] != 255 or row[i + 1] != 255 or row[i + 2] != 255 or row[i + 3] != 255:
                nonwhite += 1
                if x < min_x:
                    min_x = x
                if x > max_x:
                    max_x = x
                if y < min_y:
                    min_y = y
                if y > max_y:
                    max_y = y

    # Every border pixel must be pure opaque white.
    border_total = 0
    border_nonwhite = 0
    for x in range(width):
        for y in (0, height - 1):
            border_total += 1
            if pixel(x, y) != [255, 255, 255, 255]:
                border_nonwhite += 1
    for y in range(1, height - 1):
        for x in (0, width - 1):
            border_total += 1
            if pixel(x, y) != [255, 255, 255, 255]:
                border_nonwhite += 1

    if nonwhite:
        bbox = [min_x, min_y, max_x, max_y]
        bbox_width = max_x - min_x + 1
        bbox_height = max_y - min_y + 1
        margins = {
            "top": min_y,
            "bottom": height - 1 - max_y,
            "left": min_x,
            "right": width - 1 - max_x,
        }
    else:
        bbox = None
        bbox_width = bbox_height = 0
        margins = None

    return {
        "width": width,
        "height": height,
        "bit_depth": ihdr["bit_depth"],
        "color_type": ihdr["color_type"],
        "interlace": ihdr["interlace"],
        "corner_pixels_rgba": corners,
        "border_pixels_checked": border_total,
        "border_non_white_pixels": border_nonwhite,
        "non_white_pixels": nonwhite,
        "coverage_fraction": nonwhite / float(width * height),
        "non_white_bbox_xyxy_inclusive": bbox,
        "bbox_width": bbox_width,
        "bbox_height": bbox_height,
        "bbox_height_fraction": bbox_height / float(height),
        "margins_px": margins,
    }


def verify_icon(metrics: dict, expected_size: int, label: str):
    """Raise RuntimeError if the decoded icon violates any hard requirement."""
    problems = []
    if metrics["width"] != expected_size or metrics["height"] != expected_size:
        problems.append("size %dx%d != %dx%d" % (
            metrics["width"], metrics["height"], expected_size, expected_size))
    if metrics["bit_depth"] != 8 or metrics["color_type"] != 6 or metrics["interlace"] != 0:
        problems.append("unexpected PNG format (bit depth %r, colour type %r, interlace %r)" % (
            metrics["bit_depth"], metrics["color_type"], metrics["interlace"]))
    for name, value in metrics["corner_pixels_rgba"].items():
        if value != [255, 255, 255, 255]:
            problems.append("corner %s is %r, expected [255, 255, 255, 255]" % (name, value))
    if metrics["border_non_white_pixels"] != 0:
        problems.append("%d border pixels are not pure white" % metrics["border_non_white_pixels"])
    if metrics["non_white_pixels"] <= 0:
        problems.append("icon is blank (no non-white pixels)")
    if metrics["margins_px"] is None or min(metrics["margins_px"].values()) <= 0:
        problems.append("log touches the canvas border: margins %r" % (metrics["margins_px"],))
    if problems:
        raise RuntimeError("verification failed for %s: %s" % (label, "; ".join(problems)))


# ===========================================================================
# File helpers
# ===========================================================================

def write_binary(path: str, data: bytes):
    """Write ``data`` atomically (temp file + os.replace) creating directories."""
    directory = os.path.dirname(os.path.abspath(path))
    os.makedirs(directory, exist_ok=True)
    tmp_path = path + ".tmp"
    with open(tmp_path, "wb") as handle:
        handle.write(data)
    os.replace(tmp_path, path)


def build_output_paths(repo_root: str, export_dirs) -> dict:
    """Return the absolute path layout for all outputs and legacy SVGs."""
    app_media = os.path.join(repo_root, "AppScope", "resources", "base", "media")
    entry_media = os.path.join(repo_root, "entry", "src", "main", "resources", "base", "media")
    return {
        "master": os.path.join(repo_root, "hhmcl_icon.png"),
        "exports": [os.path.join(directory, "hhmcl_icon.png") for directory in export_dirs],
        "app_icon": os.path.join(app_media, "app_icon.png"),
        "start_icon": os.path.join(entry_media, "startIcon.png"),
        "legacy_svgs": [
            os.path.join(app_media, "app_icon.svg"),
            os.path.join(entry_media, "startIcon.svg"),
        ],
    }


# ===========================================================================
# Main
# ===========================================================================

def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Render and verify the HMCL Harmony oak-log icons (stdlib only).",
    )
    parser.add_argument("--jar", default=None,
                        help="Minecraft jar containing assets/minecraft/textures/block/oak_log*.png "
                             "(or set the MINECRAFT_JAR environment variable)")
    parser.add_argument("--repo-root", default=DEFAULT_REPO_ROOT,
                        help="HMCL_Harmony checkout that receives the icons (default: %(default)s)")
    parser.add_argument("--export-dir", action="append", default=None,
                        help="directory for an extra 1024px hhmcl_icon.png copy (repeatable; "
                             "default: no external exports; only repo-local outputs)")
    parser.add_argument("--no-exports", action="store_true",
                        help="compatibility flag: external exports are already off by default")
    parser.add_argument("--distance", type=float, default=None,
                        help="override the solved camera distance (default: solve for 68%% height)")
    parser.add_argument("--json", action="store_true",
                        help="print the verification report as JSON")
    args = parser.parse_args(argv)

    repo_root = os.path.abspath(args.repo_root)
    if args.no_exports:
        export_dirs = []
    elif args.export_dir:
        export_dirs = [os.path.abspath(directory) for directory in args.export_dir]
    else:
        export_dirs = list(DEFAULT_EXPORT_DIRS)
    paths = build_output_paths(repo_root, export_dirs)

    # --- textures -----------------------------------------------------------
    try:
        jar_path = resolve_jar(args.jar)
    except FileNotFoundError as exc:
        parser.error(str(exc))
    textures = load_textures(jar_path)
    face_tables = build_face_tables(textures)

    # --- camera -------------------------------------------------------------
    distance = args.distance if args.distance is not None else solve_camera_distance()
    nominal_cam = Camera(NOMINAL_DISTANCE, REFERENCE_CANVAS, REFERENCE_CANVAS)
    nominal_ys = [nominal_cam.project(*corner)[1] for corner in CUBE_CORNERS]
    nominal_height_fraction = (max(nominal_ys) - min(nominal_ys)) / REFERENCE_CANVAS

    # --- render + encode (once per size; identical bytes go to every copy) --
    rows_1024, info_1024 = render_icon(textures, ICON_SIZE, ICON_SIZE, distance, face_tables)
    png_1024 = encode_png(ICON_SIZE, ICON_SIZE, rows_1024)
    rows_512, info_512 = render_icon(textures, APP_ICON_SIZE, APP_ICON_SIZE, distance, face_tables)
    png_512 = encode_png(APP_ICON_SIZE, APP_ICON_SIZE, rows_512)

    writes = [(paths["master"], ICON_SIZE, png_1024)]
    for export_path in paths["exports"]:
        writes.append((export_path, ICON_SIZE, png_1024))
    writes.append((paths["app_icon"], APP_ICON_SIZE, png_512))
    writes.append((paths["start_icon"], APP_ICON_SIZE, png_512))
    for path, _size, data in writes:
        write_binary(path, data)

    # --- remove the legacy vector icons --------------------------------------
    deleted = []
    for svg_path in paths["legacy_svgs"]:
        if os.path.exists(svg_path):
            os.remove(svg_path)
            deleted.append(svg_path)

    # --- verify from disk: IHDR + full decode + pixel checks ------------------
    output_reports = []
    metrics_cache = {}
    all_ok = True
    for path, expected_size, _data in writes:
        if not os.path.isfile(path):
            raise RuntimeError("output was not created: %s" % (path,))
        with open(path, "rb") as handle:
            disk_data = handle.read()
        digest = hashlib.sha256(disk_data).hexdigest()
        ihdr = parse_ihdr(disk_data)
        if digest in metrics_cache:
            metrics = metrics_cache[digest]
        else:
            metrics = inspect_icon_data(disk_data)
            metrics_cache[digest] = metrics
        try:
            verify_icon(metrics, expected_size, path)
        except RuntimeError as exc:
            all_ok = False
            print(str(exc), file=sys.stderr)
        output_reports.append({
            "path": path,
            "expected_size": expected_size,
            "ihdr": ihdr,
            "bytes": len(disk_data),
            "sha256": digest,
            **metrics,
        })

    # --- build the report ---------------------------------------------------
    report = {
        "ok": all_ok,
        "script": SCRIPT_PATH,
        "repo_root": repo_root,
        "jar": jar_path,
        "textures": {
            "side": {"entry": TEXTURE_ENTRIES["side"], "size": [TEXTURE_SIZE, TEXTURE_SIZE]},
            "top": {"entry": TEXTURE_ENTRIES["top"], "size": [TEXTURE_SIZE, TEXTURE_SIZE]},
        },
        "camera": {
            "yaw_deg": YAW_DEG,
            "pitch_deg": PITCH_DEG,
            "fov_y_deg": FOV_Y_DEG,
            "distance": round(distance, 6),
            "nominal_distance": NOMINAL_DISTANCE,
            "nominal_distance_height_fraction": round(nominal_height_fraction, 6),
            "target_height_fraction": TARGET_CUBE_HEIGHT_FRACTION,
            "solve_note": ("FOV 32 deg at the nominal distance 3.45 spans %.2f%% of the canvas height; "
                           "the distance is solved by bisection for the requested 68%% framing while "
                           "keeping yaw 45, pitch 23 and FOV 32 unchanged, and a lens offset centres "
                           "the silhouette." % (nominal_height_fraction * 100.0)),
            "visible_faces": ["+Y (top, oak_log_top x1.00)",
                              "+X (right-front, oak_log x0.80)",
                              "+Z (left-front, oak_log x0.64)"],
            "supersampling": "4x4 coverage ONLY on outer-silhouette pixels; strict nearest-neighbour texels elsewhere",
            "texture_filtering": "nearest neighbour: int(u*16), int(v*16)",
            "background": "#FFFFFF (opaque, 255,255,255,255)",
            "framing_1024": info_1024,
            "framing_512": info_512,
        },
        "outputs": output_reports,
        "deleted_legacy_svgs": deleted,
    }

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print("HMCL Harmony oak-log icon generator (stdlib only)")
        print("  script : %s" % (SCRIPT_PATH,))
        print("  jar    : %s" % (jar_path,))
        print("  camera : yaw=%g deg pitch=%g deg fov_y=%g deg distance=%.4f "
              "(nominal %.2f would be %.2f%% height; target %.0f%% -> solved)"
              % (YAW_DEG, PITCH_DEG, FOV_Y_DEG, distance, NOMINAL_DISTANCE,
                 nominal_height_fraction * 100.0, TARGET_CUBE_HEIGHT_FRACTION * 100.0))
        print("  outputs:")
        for item in output_reports:
            ihdr = item["ihdr"]
            bbox = item["non_white_bbox_xyxy_inclusive"]
            corners = item["corner_pixels_rgba"]
            print("    %s" % (item["path"],))
            print("      IHDR: %dx%d bit_depth=%d colour_type=%d interlace=%d | %d bytes | sha256 %s"
                  % (ihdr["width"], ihdr["height"], ihdr["bit_depth"], ihdr["color_type"],
                     ihdr["interlace"], item["bytes"], item["sha256"]))
            print("      corners: TL=%s TR=%s BL=%s BR=%s"
                  % (tuple(corners["top_left"]), tuple(corners["top_right"]),
                     tuple(corners["bottom_left"]), tuple(corners["bottom_right"])))
            print("      border: %d/%d pure white | non-white px: %d (%.2f%%) | bbox %s (%dx%d = %.2f%% of height) | margins %s"
                  % (item["border_pixels_checked"] - item["border_non_white_pixels"],
                     item["border_pixels_checked"], item["non_white_pixels"],
                     item["coverage_fraction"] * 100.0, bbox, item["bbox_width"],
                     item["bbox_height"], item["bbox_height_fraction"] * 100.0,
                     item["margins_px"]))
        print("  deleted legacy SVGs: %s" % (", ".join(deleted) if deleted else "(none present)"))
        print("  verification: %s" % ("PASS" if all_ok else "FAIL",))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
