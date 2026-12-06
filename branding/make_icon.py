"""Writes the RV24 app icon as SVG: hand-drawn monoline letters with a 3D extrusion."""
import sys

S = 1024
# Letter strokes (centre lines), drawn with round caps and joins.
RV = [
    "M232 640 V262 H372 A108 108 0 0 1 372 478 H232",  # R stem + bowl
    "M352 478 L468 640",                                # R leg
    "M600 262 L720 640 L840 262",                       # V
]
DIGIT_W = 84


def two(x, y):
    return (f"M{x+4} {y+36} C{x+4} {y-4} {x+80} {y-6} {x+80} {y+38} "
            f"C{x+80} {y+74} {x+6} {y+92} {x+4} {y+128} H{x+86}")


def four(x, y):
    return f"M{x+62} {y+128} V{y} L{x} {y+88} H{x+92}"


def strokes(paths, width, color, extra=""):
    return "".join(
        f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{width}" '
        f'stroke-linecap="round" stroke-linejoin="round" {extra}/>' for d in paths)


def extrude(paths, width, color, depth, dx, dy):
    """The side of the letters: copies stepped down and right, back to front."""
    out = []
    for i in range(depth, 0, -1):
        out.append(f'<g transform="translate({i*dx:.2f} {i*dy:.2f})">{strokes(paths, width, color)}</g>')
    return "".join(out)


def svg():
    pill = (352, 668, 320, 160)  # x, y, w, h
    digits_y = pill[1] + (pill[3] - 128 * 0.78) / 2
    D = [two(0, 0), four(DIGIT_W + 44, 0)]
    digits_x = 512 - (DIGIT_W * 2 + 44 + 8) * 0.78 / 2
    px, py, pw, ph = pill
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{S}" height="{S}" viewBox="0 0 {S} {S}">
<defs>
  <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
    <stop offset="0" stop-color="#FF8A4C"/><stop offset="0.5" stop-color="#FF3F86"/>
    <stop offset="1" stop-color="#6A35FF"/>
  </linearGradient>
  <radialGradient id="glow" cx="0.22" cy="0.12" r="0.75">
    <stop offset="0" stop-color="#FFE7C2" stop-opacity="0.32"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/>
  </radialGradient>
  <radialGradient id="vignette" cx="0.5" cy="0.5" r="0.8">
    <stop offset="0.6" stop-color="#1A0B3D" stop-opacity="0"/><stop offset="1" stop-color="#1A0B3D" stop-opacity="0.12"/>
  </radialGradient>
  <linearGradient id="face" x1="0" y1="{262-60}" x2="0" y2="{640+60}" gradientUnits="userSpaceOnUse">
    <stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#FFE9F3"/>
  </linearGradient>
  <linearGradient id="pillFace" x1="0" y1="{py}" x2="0" y2="{py+ph}" gradientUnits="userSpaceOnUse">
    <stop offset="0" stop-color="#FFF27A"/><stop offset="1" stop-color="#FFC93C"/>
  </linearGradient>
  <filter id="soft" x="-20%" y="-20%" width="140%" height="160%"><feGaussianBlur stdDeviation="22"/></filter>
  <filter id="blur6"><feGaussianBlur stdDeviation="6"/></filter>
</defs>
<rect width="{S}" height="{S}" fill="url(#bg)"/>
<rect width="{S}" height="{S}" fill="url(#glow)"/>
<rect width="{S}" height="{S}" fill="url(#vignette)"/>
<!-- RV: shadow, extruded side, face, gloss -->
<g transform="translate(512 380) scale(0.8) translate(-536 -451)">
<g opacity="0.5" filter="url(#soft)" transform="translate(26 58)">{strokes(RV, 108, "#2A0E5C")}</g>
{extrude(RV, 108, "#6E2490", 26, 0.75, 1.5)}
{strokes(RV, 108, "url(#face)")}
<g transform="translate(-8 -10)" opacity="0.95" filter="url(#blur6)">{strokes(RV, 30, "#FFFFFF")}</g>
</g>
<!-- 24 pill -->
<rect x="{px+18}" y="{py+40}" width="{pw}" height="{ph}" rx="{ph/2}" fill="#2A0E5C" opacity="0.45" filter="url(#soft)"/>
{''.join(f'<rect x="{px+i*0.6:.1f}" y="{py+i*1.3:.1f}" width="{pw}" height="{ph}" rx="{ph/2}" fill="#E07F22"/>' for i in range(15, 0, -1))}
<rect x="{px}" y="{py}" width="{pw}" height="{ph}" rx="{ph/2}" fill="url(#pillFace)"/>
<rect x="{px+30}" y="{py+14}" width="{pw-60}" height="{ph*0.36:.0f}" rx="{ph*0.18:.0f}" fill="#FFFFFF" opacity="0.45"/>
<g transform="translate({digits_x:.1f} {digits_y:.1f}) scale(0.78)">{strokes(D, 36, "#3A1580")}</g>
</svg>'''


open(sys.argv[1], "w").write(svg())
