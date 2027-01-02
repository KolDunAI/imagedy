"""The Multiedy icon set: every icon drawn as strokes and fills on a 24 x 24 grid.

Edit here, then run build.py. One language for the whole set:
  dashed line      = selection
  four-point spark = done by AI
  solid shape      = the pixels / the result of the action
  rhombus sheet    = layer, rectangle with a round hole = mask
"""

W = 1.8  # line width


def S(d, w=W):  # line
    return ("stroke", d, w)


def F(d):  # solid shape
    return ("fill", d, 0)


def X(d, w=0):  # cut out: a line of width w, or a shape when w is 0
    return ("cut", d, w)


def circ(x, y, r):
    return f"M{x - r} {y}A{r} {r} 0 1 1 {x + r} {y}A{r} {r} 0 1 1 {x - r} {y}Z"


def rect(x, y, w, h, r=2.5):
    return (
        f"M{x + r} {y}H{x + w - r}A{r} {r} 0 0 1 {x + w} {y + r}V{y + h - r}"
        f"A{r} {r} 0 0 1 {x + w - r} {y + h}H{x + r}A{r} {r} 0 0 1 {x} {y + h - r}"
        f"V{y + r}A{r} {r} 0 0 1 {x + r} {y}Z"
    )


def spark(x, y, r=4):
    k = r * 0.2
    return (
        f"M{x} {y - r}Q{x + k} {y - k} {x + r} {y}Q{x + k} {y + k} {x} {y + r}"
        f"Q{x - k} {y + k} {x - r} {y}Q{x - k} {y - k} {x} {y - r}Z"
    )


CLOUD = "M7 19.2H17.4A4.1 4.1 0 0 0 18.2 11.1A6.3 6.3 0 0 0 6 9.9A4.7 4.7 0 0 0 7 19.2Z"


def plus(x, y, r=2.75):
    return f"M{x - r} {y}H{x + r}M{x} {y - r}V{y + r}"


def cross(x, y, r=2.2):
    return f"M{x - r} {y - r}L{x + r} {y + r}M{x + r} {y - r}L{x - r} {y + r}"


def brackets(a, b, l=3.5, r=2):
    """Four corners of the square a..b."""
    return (
        f"M{a} {a + l}V{a + r}A{r} {r} 0 0 1 {a + r} {a}H{a + l}"
        f"M{b - l} {a}H{b - r}A{r} {r} 0 0 1 {b} {a + r}V{a + l}"
        f"M{b} {b - l}V{b - r}A{r} {r} 0 0 1 {b - r} {b}H{b - l}"
        f"M{a + l} {b}H{a + r}A{r} {r} 0 0 1 {a} {b - r}V{b - l}"
    )


def dashed(a=4, b=20):
    """Dashed square: a selection."""
    m = (a + b) / 2
    return brackets(a, b) + (
        f"M{m - 1} {a}H{m + 1}M{m - 1} {b}H{m + 1}"
        f"M{a} {m - 1}V{m + 1}M{b} {m - 1}V{m + 1}"
    )


def dashring(x, y, r, n=8, part=0.56, skip=()):
    from math import cos, pi, sin

    d = ""
    for i in range(n):
        if i in skip:
            continue
        a = 2 * pi * (i - part / 2) / n
        b = 2 * pi * (i + part / 2) / n
        d += (
            f"M{x + r * cos(a):.3f} {y + r * sin(a):.3f}"
            f"A{r} {r} 0 0 1 {x + r * cos(b):.3f} {y + r * sin(b):.3f}"
        )
    return d


def sheet(y, w=8.5, h=4.5, x=12):
    """A layer seen at an angle."""
    return f"M{x} {y - h}L{x + w} {y}L{x} {y + h}L{x - w} {y}Z"


def under(y, w=8.5, h=4.5, x=12):
    """Visible front edge of a layer lying below another one."""
    return f"M{x - w} {y}L{x} {y + h}L{x + w} {y}"


BUCKET = [
    S("M10.5 3.5L17.5 10.5L10.9 17.1A2 2 0 0 1 8.1 17.1L3.9 12.9A2 2 0 0 1 3.9 10.1Z"),
    F("M3.6 11.2H16.8L10.9 17.1A2 2 0 0 1 8.1 17.1L3.9 12.9Z"),
]
DROP = F("M19.6 13.2C21 15.2 21.8 16.5 21.8 17.7A2.2 2.2 0 0 1 17.4 17.7C17.4 16.5 18.2 15.2 19.6 13.2Z")
FOLDER = "M3 17.5V6.5A2 2 0 0 1 5 4.5H8.8L11 7H19A2 2 0 0 1 21 9V17.5A2 2 0 0 1 19 19.5H5A2 2 0 0 1 3 17.5Z"
TRASH = "M6 8L6.8 18.7A2 2 0 0 0 8.8 20.5H15.2A2 2 0 0 0 17.2 18.7L18 8"
PENCIL = "M4 20L5 15.8L15.9 4.9A1.9 1.9 0 0 1 18.6 4.9L19.1 5.4A1.9 1.9 0 0 1 19.1 8.1L8.2 19Z"
HILLS = "M4 17.5L9 11.5L12.8 16L15.2 13.5L20 18.5V19H5Z"
EYE = "M2.8 12C5 8 8.2 5.8 12 5.8S19 8 21.2 12C19 16 15.8 18.2 12 18.2S5 16 2.8 12Z"
CHAIN_A = "M10.2 13.8A4 4 0 0 0 15.9 13.8L19 10.7A4 4 0 0 0 13.3 5L12.2 6.1"
CHAIN_B = "M13.8 10.2A4 4 0 0 0 8.1 10.2L5 13.3A4 4 0 0 0 10.7 19L11.8 17.9"
PERSON = "M12 5.6A3.4 3.4 0 1 1 11.99 5.6ZM5.6 20.5C5.6 16.4 8.2 14 12 14S18.4 16.4 18.4 20.5Z"
NO = "M4 4L20 20"


def off(*ops):
    """Struck through."""
    return [*ops, X("M5.2 2.8L21.2 18.8", 2), S(NO)]


def mask(x=3.5, y=5, w=17, h=14, r=3.6):
    return [F(rect(x - 0.9, y - 0.9, w + 1.8, h + 1.8, 3.2)), X(circ(x + w / 2, y + h / 2, r))]


def num(d):
    return [S(d, 1.9)]


ICONS = {
    # ---------------------------------------------------------------- Tools
    "pan": ("Tools", "Hand", [
        S("M7.5 12.5V6.4A1.5 1.5 0 0 1 10.5 6.4V11M10.5 10.5V4.9A1.5 1.5 0 0 1 13.5 4.9V11"
          "M13.5 10.8V6.1A1.5 1.5 0 0 1 16.5 6.1V12M16.5 11V8.6A1.5 1.5 0 0 1 19.5 8.6V14.5"
          "A6.5 6.5 0 0 1 13 21C10 21 8.6 19.9 7.2 17.8L4 13.1A1.6 1.6 0 0 1 6.6 11.2L7.5 12.5")]),
    "move": ("Tools", "Move", [
        S("M12 6V18M6 12H18"),
        F("M12 1.8L15.4 6.4H8.6ZM12 22.2L8.6 17.6H15.4ZM1.8 12L6.4 8.6V15.4ZM22.2 12L17.6 15.4V8.6Z")]),
    "transform": ("Tools", "Transform", [
        S(rect(5, 5, 14, 14, 0.1)),
        F(rect(2.2, 2.2, 5.6, 5.6, 1.2) + rect(16.2, 2.2, 5.6, 5.6, 1.2)
          + rect(2.2, 16.2, 5.6, 5.6, 1.2) + rect(16.2, 16.2, 5.6, 5.6, 1.2))]),
    "crop": ("Tools", "Crop", [
        S("M6.5 2.5V15.5A2 2 0 0 0 8.5 17.5H21.5M2.5 6.5H15.5A2 2 0 0 1 17.5 8.5V21.5")]),
    "brush": ("Tools", "Brush", [
        S("M10.6 11.4L18.2 3.8A1.7 1.7 0 0 1 20.6 6.2L13 13.8"),
        F("M9.2 12.2A4 4 0 0 1 12.4 15.4C12.4 19.4 8.4 21.4 2.8 20.6C4.6 19.4 4.4 17.8 4.8 15.8C5.3 13.4 7 12 9.2 12.2Z")]),
    "eraser": ("Tools", "Eraser", [
        S("M4 13.2L12.7 4.5A2 2 0 0 1 15.5 4.5L19.5 8.5A2 2 0 0 1 19.5 11.3L11.3 19.5H8.2L4 16A2 2 0 0 1 4 13.2Z"),
        F("M8.4 8.8L15.2 15.6L11.3 19.5H8.2L4 16A2 2 0 0 1 4 13.2Z"), S("M14.5 20.5H21")]),
    "cloneStamp": ("Tools", "Clone stamp", [
        F("M12 2.5A3.9 3.9 0 0 1 14.6 9.3C13.9 10.4 13.9 11.6 14.4 13H9.6C10.1 11.6 10.1 10.4 9.4 9.3A3.9 3.9 0 0 1 12 2.5Z"),
        S("M5.5 17V15.5A2 2 0 0 1 7.5 13.5H16.5A2 2 0 0 1 18.5 15.5V17Z"), S("M5 20.8H19")]),
    "gradient": ("Tools", "Gradient", [
        S(rect(3.5, 3.5, 17, 17)), F("M5 3.5H10.5V20.5H5A1.5 1.5 0 0 1 3.5 19V5A1.5 1.5 0 0 1 5 3.5Z"),
        S("M13 4V20", 2), S("M16.4 4V20", 1.1)]),
    "fill": ("Tools", "Fill", [*BUCKET, DROP]),
    "aiFill": ("Tools", "AI fill", [*BUCKET, F(spark(18.8, 17.8, 3.9)), F(spark(18.6, 4.8, 2.4))]),
    "eyedropper": ("Tools", "Eyedropper", [
        S("M12.6 7.9L5.2 15.3C4.4 16.1 4.6 17.2 4.3 18.2L3.6 20.4L5.8 19.7C6.8 19.4 7.9 19.6 8.7 18.8L16.1 11.4"),
        S("M10.8 6.1L17.9 13.2", 2.4),
        F("M13.2 7.6L16.3 4.5A3 3 0 0 1 19.5 7.7L16.4 10.8Z"), S("M13.9 7.7L16.9 4.7A1.7 1.7 0 0 1 19.3 7.1L16.3 10.1")]),
    "rectSelect": ("Tools", "Rectangle", [S(dashed(3.5, 20.5))]),
    "ellipseSelect": ("Tools", "Ellipse", [S(dashring(12, 12, 8.7, 8, 0.5))]),
    "lasso": ("Tools", "Lasso", [
        S("M8.2 15.2C5 14.3 3 12.3 3 9.9C3 6.4 7 3.8 12 3.8S21 6.4 21 9.9S17 16 12 16C11.3 16 10.7 16 10.1 15.9"),
        S(circ(8.2, 16.4, 1.9)), S("M8 18.3C8 19.8 6.8 20.8 4.6 20.8")]),
    "polygonLasso": ("Tools", "Polygon lasso", [
        S("M4.8 9L13 4.5L19.5 10.5L15.5 19L7 18Z"),
        F(circ(4.8, 9, 2.3) + circ(13, 4.5, 2.3) + circ(19.3, 10.5, 2.3) + circ(15.5, 19, 2.3) + circ(7, 18, 2.3))]),
    "magneticLasso": ("Tools", "Magnetic lasso", [
        S("M6.2 4V10.2A5.8 5.8 0 0 0 17.8 10.2V4", 4.4), X("M6.2 4V8M17.8 4V8", 1.1), X("M3 6.9H21", 1.1),
        S("M3.6 20.2C6 21 7 19.4 9 19.9M12 20.4C13.3 20.7 14.2 20.6 15.2 20.2M18.2 19.6L20.4 20.2")]),
    "wand": ("Tools", "Magic wand", [
        S("M4 20L13 11", 2.8),
        S("M16 2.8V5.2M16 11.6V14M10.4 8.4H12.4M19.2 8.4H21.4M12 4.4L13.2 5.6M19.9 4.4L18.7 5.6M19.9 12.4L18.7 11.2")]),
    "aiSelect": ("Tools", "AI select", [
        F(circ(11, 13, 4.3)), S(dashring(11, 13, 8, 8, 0.5, (7,))), F(spark(18.6, 5.4, 4.2))]),
    "aiRefineSelect": ("Tools", "Smart select", [
        S("M12.6 6.2C6.8 6.2 3 8.3 3 11.4C3 13.7 5.1 15.4 8.2 16M10.2 16.6C16 16.8 20.2 15 20.2 12.2"),
        S(circ(8.3, 16.9, 1.7)), S("M8 18.8C7.8 20.3 6.6 21 4.6 21"), F(spark(18, 6, 4.4))]),
    "text": ("Tools", "Text", [S("M4.5 7.5V4.5H15.5V7.5M10 4.5V19.5M7.5 19.5H12.5", 2), S("M17.2 11H21.2M19.2 11V20M17.2 20H21.2", 1.5)]),
    # ------------------------------------------------------------ Transform
    "transformFree": ("Transform", "Free", [
        S(rect(3.5, 10.5, 10, 10, 1.2)), S("M12.5 5A6.8 6.8 0 0 1 19 11.5"), F("M7.9 5L12.9 1.4V8.6ZM19 16.1L15.4 11.1H22.6Z")]),
    "transformDistort": ("Transform", "Distort", [
        S("M4.5 7L19 4L16.5 19.5L7 16Z"),
        F(circ(4.5, 7, 2.4) + circ(19, 4.4, 2.4) + circ(16.5, 19.3, 2.4) + circ(7, 16, 2.4))]),
    "transformPerspective": ("Transform", "Perspective", [
        S("M7.5 5H16.5L21 19H3Z"), S("M12 5V19M5.6 11H18.4", 1.5)]),
    "keepRatio": ("Transform", "Keep proportions", [
        S("M3.5 9.5V5.5A2 2 0 0 1 5.5 3.5H18.5A2 2 0 0 1 20.5 5.5V9M3.5 13V18.5A2 2 0 0 0 5.5 20.5H9"),
        S("M7.5 15.5L15.5 7.5", 1.6),
        F(rect(12.6, 15, 9, 6.6, 1.5)), S("M14.9 15V13.6A2.2 2.2 0 0 1 19.3 13.6V15", 1.6)]),
    "rotateLeft": ("Transform", "Rotate left", [
        F(rect(9.5, 11, 11, 10, 1.8)), S("M4.5 14V11A5.5 5.5 0 0 1 10 5.5H14"), F("M4.5 18.2L1.5 13.4H7.5Z")]),
    "rotateRight": ("Transform", "Rotate right", [
        F(rect(3.5, 11, 11, 10, 1.8)), S("M19.5 14V11A5.5 5.5 0 0 0 14 5.5H10"), F("M19.5 18.2L22.5 13.4H16.5Z")]),
    "flipH": ("Transform", "Flip horizontally", [
        F("M9 5.4V18.6A0.9 0.9 0 0 1 7.5 19.3L2.4 18.9A0.9 0.9 0 0 1 1.9 17.5L7.4 5A0.9 0.9 0 0 1 9 5.4Z"),
        S("M15.8 6.2V18.2H21Z"), S("M12.3 3V4.6M12.3 8.2V9.8M12.3 14V15.6M12.3 19.4V21", 1.6)]),
    "flipV": ("Transform", "Flip vertically", [
        F("M5.4 9H18.6A0.9 0.9 0 0 0 19.3 7.5L18.9 2.4A0.9 0.9 0 0 0 17.5 1.9L5 7.4A0.9 0.9 0 0 0 5.4 9Z"),
        S("M6.2 15.8H18.2V21Z"), S("M3 12.3H4.6M8.2 12.3H9.8M14 12.3H15.6M19.4 12.3H21", 1.6)]),
    "reset": ("Transform", "Reset", [
        S("M5 9.2A8 8 0 1 1 4 13.5"), F("M2.6 4.2L9.4 9.4L3.4 11.6Z"), F(circ(12, 12.4, 2))]),
    "snap": ("Transform", "Snap to edges", [
        S("M4 3V21"), F(rect(7.2, 6, 7.6, 12, 1.5)), S("M21.5 12H18.5"), F("M16.4 12L19.6 9.3V14.7Z")]),
    "aiFillHole": ("Transform", "AI fill of the hole", [
        S("M10.2 6H10M6.4 6H5A2 2 0 0 0 3 8V9.2M3 12.8V14.2M3 17.6V18A2 2 0 0 0 5 20H6.4M10 20H11.4"),
        F(spark(8.4, 13, 3.7)), F(rect(13.6, 3.4, 8, 12, 1.8))]),
    # ------------------------------------------------------------ Selection
    "select": ("Selection", "Select", [
        S("M3.5 7V5.5A2 2 0 0 1 5.5 3.5H7M10.5 3.5H12.5M16 3.5H17.5A2 2 0 0 1 19.5 5.5V7M3.5 10.5V12.5M3.5 16V17.5A2 2 0 0 0 5.5 19.5H7"),
        F("M10 9.2L21.6 13.6L16.6 15.8L14.3 20.9Z"), S("M10.6 9.8L20.4 13.6L16.1 15.4L14.3 19.6Z", 1.2)]),
    "selectAll": ("Selection", "Select all", [S(dashed(3.5, 20.5)), F(rect(7.3, 7.3, 9.4, 9.4, 1.4))]),
    "selectInvert": ("Selection", "Invert selection", [
        F(rect(2.6, 2.6, 18.8, 18.8, 3.2)), X(brackets(6.8, 17.2, 3.4, 1.8), 1.7)]),
    "selectLayer": ("Selection", "Select the layer's shape", [
        F(sheet(12, 5.2, 3.2)), S("M9.4 5.4L12 4L14.6 5.4M17.4 7L20 8.4M21.6 11.4V12.6M20 15.6L17.4 17M14.6 18.6L12 20L9.4 18.6M6.6 17L4 15.6M2.4 12.6V11.4M4 8.4L6.6 7")]),
    "selectEdge": ("Selection", "Selection edge", [
        S(dashed(3.5, 20.5)), S("M8 16L16 8"), F("M17.4 6.6V11.4L12.6 6.6ZM6.6 17.4V12.6L11.4 17.4Z")]),
    "deselect": ("Selection", "Deselect", [S(dashed(3.5, 20.5)), S(cross(12, 12, 3.2), 2)]),
    "selectionToLayer": ("Selection", "Copy to new layer", [
        S("M3 6.5V5A2 2 0 0 1 5 3H6.5M9 3H11M13.5 3H14A2 2 0 0 1 16 5V5.5M3 9V11M3 13.5V14A2 2 0 0 0 5 16H5.5"),
        F(rect(8.3, 8.3, 13.2, 13.2, 2.6)), X(plus(14.9, 14.9, 3.2), 1.9)]),
    "cutToLayer": ("Selection", "Cut to new layer", [
        S(circ(6, 6.2, 2.7)), S(circ(6, 17.8, 2.7)), S("M8.2 7.9L20.5 17.6M8.2 16.1L12 13.1M15 10.7L20.5 6.4"),]),
    "deletePixels": ("Selection", "Delete selected pixels", [
        S("M4.5 10.5H19.5"), S("M6.6 10.5L7.2 19A1.7 1.7 0 0 0 8.9 20.6H15.1A1.7 1.7 0 0 0 16.8 19L17.4 10.5"),
        F(rect(6, 4.4, 3.4, 3.4, 0.6) + rect(11, 2.2, 3.4, 3.4, 0.6) + rect(15, 5.4, 2.8, 2.8, 0.6))]),
    "fillSelection": ("Selection", "Fill with primary colour", [
        S(dashed(3.5, 20.5)), F("M12 6.2C14.8 9.6 16.3 11.7 16.3 13.7A4.3 4.3 0 0 1 7.7 13.7C7.7 11.7 9.2 9.6 12 6.2Z")]),
    "aiFillSelection": ("Selection", "Fill selection with AI", [S(dashed(3.5, 20.5)), F(spark(12, 12, 6))]),
    "refineEdges": ("Selection", "Refine edges", [
        F("M10.5 4A8 8 0 0 0 10.5 20Z"),
        S("M13 4.6C15.5 3.4 17 5 20 3.6M13 8.3C15.6 7.1 17.6 9 21 7.4M13 12C15.6 10.8 18 13 21.5 11.4M13 15.7C15.6 14.5 17.6 16.7 21 15.1M13 19.4C15.5 18.2 17 20 20 18.8", 1.5)]),
    "selectionNew": ("Selection", "New selection", [F(rect(4.5, 4.5, 15, 15, 2.5))]),
    "selectionAdd": ("Selection", "Add to selection", [F(rect(2.8, 2.8, 12.4, 12.4, 2.2) + rect(8.8, 8.8, 12.4, 12.4, 2.2))]),
    "selectionSubtract": ("Selection", "Subtract", [
        F(rect(2.8, 2.8, 12.4, 12.4, 2.2)), X(rect(7.6, 7.6, 14, 14, 3)), S(rect(9.7, 9.7, 10.6, 10.6, 1.6), 1.5)]),
    "selectionIntersect": ("Selection", "Intersect", [
        S(rect(3.2, 3.2, 12, 12, 1.8), 1.3), S(rect(8.8, 8.8, 12, 12, 1.8), 1.3), F(rect(8.8, 8.8, 6.4, 6.4, 0.4))]),
    "selectionXor": ("Selection", "Exclude overlap", [
        F(rect(2.8, 2.8, 12.4, 12.4, 2.2) + rect(8.8, 8.8, 12.4, 12.4, 2.2)), X(rect(8.8, 8.8, 6.4, 6.4, 0.4))]),
    "selectionGrow": ("Selection", "Grow", [
        F(rect(8, 8, 8, 8, 1.6)),
        F("M12 1.8L14.8 5.4H9.2ZM12 22.2L9.2 18.6H14.8ZM1.8 12L5.4 9.2V14.8ZM22.2 12L18.6 14.8V9.2Z")]),
    "selectionShrink": ("Selection", "Shrink", [
        F(rect(9, 9, 6, 6, 1.4)),
        F("M12 7L9.2 3.2H14.8ZM12 17L14.8 20.8H9.2ZM7 12L3.2 14.8V9.2ZM17 12L20.8 9.2V14.8Z")]),
    "selectionSoften": ("Selection", "Soften", [
        F(circ(12, 12, 4)), S(circ(12, 12, 6.6), 1.3), S(dashring(12, 12, 9.4, 14, 0.12), 1.3)]),
    "selectionCloseGaps": ("Selection", "Close gaps", [
        S("M15.5 4.7A8.2 8.2 0 1 0 15.5 19.3"), F(circ(19.2, 8.2, 1.5) + circ(20.4, 12, 1.5) + circ(19.2, 15.8, 1.5))]),
    "removePoint": ("Selection", "Remove last point", [
        S("M5 18.5L9 6.5L16 12"), F(circ(5, 18.5, 2.4) + circ(9, 6, 2.4)), S(cross(18, 15.5, 2.6), 2)]),
    "dropPoints": ("Selection", "Drop all points", [
        S("M5 9.5L12.5 4.5L19 9.5"), F(circ(5, 9.5, 2.2) + circ(12.5, 4.6, 2.2) + circ(19, 9.5, 2.2)), S(cross(12, 16.5, 3.3), 2)]),
    # ----------------------------------------------------------------- Crop
    "cropFree": ("Crop", "Free ratio", [S(brackets(3.5, 20.5, 5)), S("M8.5 15.5L15.5 8.5M11.8 8.5H15.5V12.2M8.5 11.8V15.5H12.2", 1.6)]),
    "cropOriginal": ("Crop", "Original ratio", [S(brackets(3, 21, 4.2)), F("M6.6 16.6L10 11.4L12.4 14.6L14.2 12.6L17.4 16.6Z" + circ(14.8, 8.4, 1.6))]),
    "crop1x1": ("Crop", "1:1", num("M4.2 9.2L6.8 7.2V16.8M17.2 9.2L19.8 7.2V16.8") + [F(circ(12.2, 9.8, 1.3) + circ(12.2, 14.8, 1.3))]),
    "crop4x3": ("Crop", "4:3", num("M6.2 7.2L3 13.8H9.2M7.4 11V16.8M15.4 7.2H20.4L17.6 10.8A3 3 0 1 1 15.2 15.4") + [F(circ(12.2, 9.8, 1.3) + circ(12.2, 14.8, 1.3))]),
    "crop3x2": ("Crop", "3:2", num("M3.6 7.2H8.6L5.8 10.8A3 3 0 1 1 3.4 15.4M15.4 9.8A2.6 2.6 0 1 1 20 11.6L15.4 16.8H20.8") + [F(circ(12.2, 9.8, 1.3) + circ(12.2, 14.8, 1.3))]),
    "crop16x9": ("Crop", "16:9", num("M2 9L3.9 7.4V16.8M11.3 7.3C8.6 8.2 7.2 11 7.2 14" + circ(9.8, 14.2, 2.6) + "M17.8 16.7C20.5 15.8 21.9 13 21.9 10" + circ(19.3, 9.8, 2.6)) + [F(circ(14.6, 9.8, 1.1) + circ(14.6, 14.8, 1.1))]),
    "cropFlip": ("Crop", "Swap orientation", [
        S(rect(3, 3.5, 8, 12, 1.6)), F(rect(9.4, 13, 12.4, 8.4, 2)), X(rect(11.6, 15.2, 8, 4, 0.6)),
        S("M14.5 4.5A4.5 4.5 0 0 1 19 9"), F("M19 11.8L16.4 8.2H21.6Z")]),
    "cropDelete": ("Crop", "Delete cropped pixels", [
        S("M7 2.5V15A2 2 0 0 0 9 17H12.5M2.5 7H15A2 2 0 0 1 17 9V12.5"), S(cross(18.4, 18.4, 2.7), 2)]),
    "cropAiFill": ("Crop", "AI fill of empty areas", [
        S("M7 2.5V15A2 2 0 0 0 9 17H12.5M2.5 7H15A2 2 0 0 1 17 9V12.5"), F(spark(18, 18, 4.3))]),
    "cropContent": ("Crop", "Fit to content", [S(brackets(3, 21, 4.2)), F("M12 6.8C15 6.4 17.4 8.4 17 11.6C16.7 14.6 15.4 17.2 12.2 17C9 16.8 6.6 15.2 6.9 12.2C7.1 9.6 9.2 7.2 12 6.8Z")]),
    # ---------------------------------------------------------------- Stamp
    "stampSample": ("Retouch", "Take a sample", [S(circ(12, 12, 6)), S("M12 2.5V7.5M12 16.5V21.5M2.5 12H7.5M16.5 12H21.5"), F(circ(12, 12, 1.6))]),
    "stampAligned": ("Retouch", "Sample follows the brush", [S(circ(7, 17, 3.7)), S("M9.8 14.2L13 11"), F(circ(16.3, 7.7, 5.2))]),
    "frequencySeparation": ("Retouch", "Frequency separation", [
        S("M3 8C5 3.5 7.5 3.5 9.5 6.5S14.5 10.5 16.5 7.5S20 4.5 21 5.5", 2),
        S("M3 17L5 13.5L7 20L9.2 13.5L11.4 20L13.6 13.5L15.8 20L18 13.5L19.6 19L21 16", 1.5)]),
    # --------------------------------------------------------------- Colour
    "palette": ("Colour", "Colour", [
        S("M12 3.2A8.8 8.8 0 0 0 12 20.8C13.6 20.8 14.2 19.6 13.6 18.3C12.8 16.6 13.8 15 15.6 15H17.6C19.6 15 20.8 13.6 20.8 11.4C20.8 6.6 16.8 3.2 12 3.2Z"),
        F(circ(7.4, 12.6, 1.5) + circ(9, 8.2, 1.5) + circ(13.4, 6.9, 1.5) + circ(17, 10, 1.5))]),
    "swapColors": ("Colour", "Swap colours", [
        F(rect(2.6, 2.6, 9.6, 9.6, 2)), S(rect(12.7, 12.7, 7.8, 7.8, 1.5)),
        S("M15.5 5.5H16A2.5 2.5 0 0 1 18.5 8V8.5M8.5 18.5H8A2.5 2.5 0 0 1 5.5 16V15.5", 1.6)]),
    "defaultColors": ("Colour", "Default black / white", [
        S(rect(9.5, 9.5, 11, 11, 1.8)), X(rect(1.8, 1.8, 14, 14, 3.2)), F(rect(3, 3, 11.4, 11.4, 2.2))]),
    "pickColors": ("Colour", "Pick colours", [
        S(circ(12, 12, 8.3), 3), X("M12 12L12 0M12 12L22.4 18M12 12L1.6 18", 1.4), F(circ(12, 12, 2.9))]),
    "swap": ("Colour", "Reverse", [
        S("M4 8.5H15.5M8.5 15.5H20"), F("M20.8 8.5L15 4.8V12.2ZM3.2 15.5L9 11.8V19.2Z")]),
    "gradientLinear": ("Colour", "Linear gradient", [
        F("M4 3H8.5V21H4ZM10.3 3H13.3V21H10.3ZM15.3 3H17.2V21H15.3ZM19.2 3H20.2V21H19.2Z")]),
    "gradientRadial": ("Colour", "Radial gradient", [F(circ(12, 12, 4.2)), S(circ(12, 12, 6.5), 1.5), S(circ(12, 12, 9.2), 1)]),
    "solidSquare": ("Colour", "Primary colour", [
        F(rect(3, 3, 12.4, 12.4, 2.4)), S("M18.6 9.5A2 2 0 0 1 20.6 11.5V18.6A2 2 0 0 1 18.6 20.6H11.5A2 2 0 0 1 9.5 18.6", 1.6)]),
    "outlineSquare": ("Colour", "Secondary colour", [
        F(rect(8.6, 8.6, 12.4, 12.4, 2.4)), S("M5.4 14.5A2 2 0 0 1 3.4 12.5V5.4A2 2 0 0 1 5.4 3.4H12.5A2 2 0 0 1 14.5 5.4", 1.6)]),
    # ---------------------------------------------------------------- Image
    "image": ("Image", "Image", [S(rect(3, 4, 18, 16)), F(HILLS), F(circ(15.8, 8.8, 1.8))]),
    "blur": ("Image", "Blur", [
        F("M12 3A9 9 0 0 0 12 21Z"), F(circ(14.6, 5.4, 1.3) + circ(14.6, 9.8, 1.3) + circ(14.6, 14.2, 1.3) + circ(14.6, 18.6, 1.3)
          + circ(18.2, 7.6, 1) + circ(18.2, 12, 1) + circ(18.2, 16.4, 1) + circ(21.2, 10, 0.7) + circ(21.2, 14, 0.7))]),
    "denoise": ("Image", "Denoise", [
        S(rect(3, 4, 18, 16)), F(circ(6.8, 8, 1.1) + circ(9.8, 10.6, 1.1) + circ(6.6, 12.6, 1.1) + circ(9.6, 15.2, 1.1) + circ(6.6, 16.8, 0.9) + circ(10, 7, 0.9)),
        F("M12.5 4H18.5A2.5 2.5 0 0 1 21 6.5V17.5A2.5 2.5 0 0 1 18.5 20H12.5Z")]),
    "sharpen": ("Image", "Sharpen", [S("M12 3.5L21 20H3Z"), F("M12 3.5L21 20H12Z")]),
    "generateImage": ("Image", "Generate picture", [
        S("M12 4.5H5.5A2.5 2.5 0 0 0 3 7V17.5A2.5 2.5 0 0 0 5.5 20H18A2.5 2.5 0 0 0 20.5 17.5V12.5"),
        F("M4 18L8.6 12L12 16L14.4 13.8L19.4 19H5Z"), F(spark(18, 6, 4.5))]),
    "replaceBackground": ("Image", "Replace background", [
        F("M12 8A3.1 3.1 0 1 1 11.99 8ZM6 21.5C6 17.6 8.4 15.4 12 15.4S18 17.6 18 21.5Z"),
        S("M3 14.5L6 11.5M3 8L8.5 2.8M14.8 5L17 2.8M17.5 9L21 5.5M18.6 14.6L21 12.2", 1.7)]),
    "canvasSize": ("Image", "Canvas size", [
        F(rect(3, 9.5, 11.5, 11.5, 2)), S("M3.5 6V5A1.5 1.5 0 0 1 5 3.5H6.5M10 3.5H13M18 20.5H19A1.5 1.5 0 0 0 20.5 19V17.5M20.5 14V11", 1.7),
        S("M15.8 8.2L19.6 4.4M16 3.8H20.2V8", 1.7)]),
    "compare": ("Image", "Before / after", [
        S("M9 4.5H5A2 2 0 0 0 3 6.5V17.5A2 2 0 0 0 5 19.5H9"), F("M14.6 3.6H19A2.9 2.9 0 0 1 21.9 6.5V17.5A2.9 2.9 0 0 1 19 20.4H14.6Z"), S("M12 2.5V21.5")]),
    "transparent": ("Image", "No background", [
        S(rect(3.5, 3.5, 17, 17)), F("M4 4H9.2V9.2H4ZM14.6 4H20V9.2H14.6ZM9.2 9.2H14.6V14.6H9.2ZM4 14.6H9.2V20H4ZM14.6 14.6H20V20H14.6Z")]),
    "blurredPhoto": ("Image", "Blurred photo", [
        F(PERSON), S("M2.8 5H5.4M2.8 9H6M2.8 13H5M21.2 5H18.6M21.2 9H18M21.2 13H19", 1.7)]),
    "fast": ("Image", "Fast", [F("M13.8 2.2L4.8 13.2A0.8 0.8 0 0 0 5.4 14.5H10.6L9.2 21.2A0.6 0.6 0 0 0 10.3 21.7L19.3 10.6A0.8 0.8 0 0 0 18.7 9.3H13.6L14.9 2.8A0.6 0.6 0 0 0 13.8 2.2Z")]),
    "ai": ("Image", "AI quality", [F(spark(10, 13, 8)), F(spark(19, 5.2, 3.2))]),
    "aiOff": ("Image", "Without AI", off(F(spark(12, 12, 9)))),
    # --------------------------------------------------------------- Layers
    "layers": ("Layers", "Layers", [F(sheet(7.6)), S(sheet(7.6)), S(under(12.2)), S(under(16.2))]),
    "layersAll": ("Layers", "All layers", [
        F(sheet(7.2)), S(sheet(7.2), 1), F("M3.5 10.2L12 14.7L20.5 10.2V12.4L12 16.9L3.5 12.4ZM3.5 15.2L12 19.7L20.5 15.2V17.4L12 21.9L3.5 17.4Z")]),
    "layerAdd": ("Layers", "New layer", [
        S("M9.9 5.6L3.5 9L12 13.5L20.5 9"), S("M3.5 13.8L12 18.3L14 17.2"), S(plus(18.6, 17.4, 3)), S("M9.9 5.6L12 4.5L20.5 9")]),
    "groupAdd": ("Layers", "New group", [
        S("M12 19.5H5A2 2 0 0 1 3 17.5V6.5A2 2 0 0 1 5 4.5H8.8L11 7H19A2 2 0 0 1 21 9V11.5"), S(plus(18, 17.5, 3.2))]),
    "group": ("Layers", "Group", [S(FOLDER), F("M12 9.8L17.5 12.9L12 16L6.5 12.9Z")]),
    "groupOpen": ("Layers", "Open group", [
        S("M3.6 18.4V6.5A2 2 0 0 1 5.6 4.5H9L11.2 7H17.5A2 2 0 0 1 19.5 9V9.5"),
        F("M7.4 10.6H21.2A0.9 0.9 0 0 1 22 11.8L19.5 19A1.5 1.5 0 0 1 18 20.2H4.2A0.9 0.9 0 0 1 3.4 19L6 11.5A1.5 1.5 0 0 1 7.4 10.6Z")]),
    "ungroup": ("Layers", "Ungroup", [
        S("M21 13.5V17.5A2 2 0 0 1 19 19.5H5A2 2 0 0 1 3 17.5V6.5A2 2 0 0 1 5 4.5H8.8L11 7H12"),
        S("M11.5 14.5L18 8"), F("M21 4.8V11.2L14.6 4.8Z")]),
    "adjustment": ("Layers", "Adjustment", [S(circ(12, 12, 8.6)), F("M12 3.4A8.6 8.6 0 0 1 12 20.6Z")]),
    "adjustmentSelection": ("Layers", "Adjustment for the selection", [
        S(dashed(3, 21), 1.7), S(circ(12, 12, 4.9), 1.6), F("M12 7.1A4.9 4.9 0 0 1 12 16.9Z")]),
    "duplicate": ("Layers", "Duplicate", [
        S("M5.5 15.5H5A2 2 0 0 1 3 13.5V5A2 2 0 0 1 5 3H13.5A2 2 0 0 1 15.5 5V5.5"), F(rect(8, 8, 13.4, 13.4, 2.8))]),
    "trash": ("Layers", "Delete", [S("M3.8 6.5H20.2"), S("M9 6V4.9A1.6 1.6 0 0 1 10.6 3.3H13.4A1.6 1.6 0 0 1 15 4.9V6"), S(TRASH.replace("M6 8", "M5.8 6.5").replace("18 8", "18.2 6.5")), S("M10 11V16M14 11V16", 1.6)]),
    "clip": ("Layers", "Clipping mask", [
        S("M6 3.5V8A2.5 2.5 0 0 0 8.5 10.5H10"), F("M14 10.5L9.6 7.1V13.9Z"), S("M17 10.5H20.5", 1.6), F(rect(3, 16.2, 18, 4.8, 1.6))]),
    "mergeDown": ("Layers", "Merge down", [
        S(rect(4, 3, 16, 4, 1.2), 1.6), S("M12 9.3V11.5"), F("M12 15L8.4 10.8H15.6Z"), F(rect(3.1, 16.4, 17.8, 5, 1.6))]),
    "flatten": ("Layers", "Flatten image", [
        S("M4 4H20M4 8H20", 1.6), F("M12 15L8.2 11H15.8Z"), F(rect(3.1, 16.8, 17.8, 4.6, 1.6))]),
    "layerStyle": ("Layers", "Layer style", [
        S("M10.6 5.3C8.4 4.3 7 5.4 6.7 7.6L5.2 17.2C4.9 19.2 3.8 20 2.4 19.4M3.6 10.2H9.8", 1.9),
        S("M12.6 10.2L20.6 19M20.8 10.2L12.2 19", 1.9)]),
    "layerSelect": ("Layers", "Select layer", [S(sheet(8.3, 8.5, 4.6)), S("M3.5 12.9L9 15.8"), S("M12 17.4L15 20.4L21 14.2", 2)]),
    "layerSelectRange": ("Layers", "Select layers up to this", [
        F(rect(3, 3.5, 11, 4.4, 1.3) + rect(3, 9.8, 11, 4.4, 1.3) + rect(3, 16.1, 11, 4.4, 1.3)), S("M17.5 4.5H19.5V19.5H17.5")]),
    "layerSelectOnly": ("Layers", "Select only this layer", [
        S(rect(4, 3.4, 16, 3.2, 1), 1.5), F(rect(3.1, 9.2, 17.8, 5.6, 1.6)), S(rect(4, 17.4, 16, 3.2, 1), 1.5)]),
    "eye": ("Layers", "Show / hide", [S(EYE), F(circ(12, 12, 3.3))]),
    "eyeOff": ("Layers", "Hidden", off(S(EYE), F(circ(12, 12, 3.3)))),
    "rename": ("Layers", "Rename", [
        S("M12 7H4.5A1.5 1.5 0 0 0 3 8.5V15.5A1.5 1.5 0 0 0 4.5 17H12M19.5 7A1.5 1.5 0 0 1 21 8.5V15.5A1.5 1.5 0 0 1 19.5 17"),
        S("M14 3.5H17.5M15.75 3.5V20.5M14 20.5H17.5", 1.7), F(rect(5.6, 10.6, 6.4, 2.8, 0.8))]),
    "lock": ("Layers", "Lock", [F(rect(4.5, 10.2, 15, 11, 2.6)), S("M8 10V7.5A4 4 0 0 1 16 7.5V10"), X("M12 14.4V17", 2)]),
    "unlock": ("Layers", "Unlock", [S(rect(5.4, 11.1, 13.2, 9.2, 1.9)), S("M8 11V7.3A4 4 0 0 1 15.6 5.6"), S("M12 14.6V16.8")]),
    "layerUp": ("Layers", "Move up", [S("M12 9V14"), F("M12 2.8L17.2 9.2H6.8Z"), F(rect(3.1, 16.4, 17.8, 4.8, 1.6))]),
    "layerDown": ("Layers", "Move down", [S("M12 15V10"), F("M12 21.2L6.8 14.8H17.2Z"), F(rect(3.1, 2.8, 17.8, 4.8, 1.6))]),
    "rasterize": ("Layers", "Turn into pixels", [
        S("M4 4H11M7.5 4V11", 2), F(rect(13, 13, 3.7, 3.7, 0.5) + rect(17.3, 13, 3.7, 3.7, 0.5) + rect(13, 17.3, 3.7, 3.7, 0.5) + rect(8.7, 17.3, 3.7, 3.7, 0.5) + rect(17.3, 8.7, 3.7, 3.7, 0.5)),
        F(rect(17.3, 17.3, 3.7, 3.7, 0.5))]),
    "rasterizeGroup": ("Layers", "Group into one layer", [
        S("M9.5 15.5H5A2 2 0 0 1 3 13.5V5.5A2 2 0 0 1 5 3.5H7.6L9.6 5.8H15.5A2 2 0 0 1 17.5 7.8V8.5"),
        F(rect(12, 11, 4.4, 4.4, 0.6) + rect(17.2, 11, 4.4, 4.4, 0.6) + rect(12, 16.2, 4.4, 4.4, 0.6) + rect(17.2, 16.2, 4.4, 4.4, 0.6))]),
    "editText": ("Layers", "Edit text", [
        S("M3.5 6.5V4H13.5V6.5M8.5 4V16.5M6.2 16.5H9", 1.9), F("M11.6 20.9L12.3 17.6L18.3 11.6A1.9 1.9 0 0 1 21 14.3L15 20.3Z")]),
    "importImage": ("Layers", "Import image", [
        S("M3 8V6.5A2.5 2.5 0 0 1 5.5 4H18.5A2.5 2.5 0 0 1 21 6.5V17.5A2.5 2.5 0 0 1 18.5 20H10"), F(circ(16.4, 8.6, 1.7)),
        F("M11.5 18.5L15 13.5L20 18.8L19 20H11Z"), S("M2.5 14H7"), F("M11 14L6.4 10.6V17.4Z")]),
    "paste": ("Layers", "Paste image", [
        S("M8 5H6.5A2 2 0 0 0 4.5 7V18.5A2 2 0 0 0 6.5 20.5H17.5A2 2 0 0 0 19.5 18.5V7A2 2 0 0 0 17.5 5H16"),
        F(rect(8, 2.8, 8, 4.4, 1.4)), F("M7.2 17.6L10.6 12.4L13 15.4L14.4 14L16.8 17.6Z")]),
    "more": ("Layers", "More", [F(circ(5, 12, 2) + circ(12, 12, 2) + circ(19, 12, 2))]),
    # ---------------------------------------------------------------- Masks
    "mask": ("Masks", "Mask", mask()),
    "maskAdd": ("Masks", "Add mask", [F(rect(2.4, 3.6, 16, 13.6, 2.8)), X(circ(9.4, 10.2, 3.5)), X(circ(18.4, 17.4, 5.2)), S(plus(18.4, 17.4, 3))]),
    "maskPaint": ("Masks", "Paint on the mask", [F(rect(2.4, 3.6, 16, 13.6, 2.8)), X(circ(8.6, 10.2, 3.4)), X("M12.5 20.5L21 10", 7.4),
        S("M16.4 15.4L20.8 9.8", 2.4), F("M15.2 15.6A2.6 2.6 0 0 1 17.4 17.8C17.2 20.6 14.6 21.6 11 21.2C12.6 20.2 11.6 15.6 15.2 15.6Z")]),
    "maskInvert": ("Masks", "Invert mask", [
        S(rect(3.5, 5, 17, 14)), F("M12 5H18A2.5 2.5 0 0 1 20.5 7.5V16.5A2.5 2.5 0 0 1 18 19H12Z"), X("M12 8.4A3.6 3.6 0 0 1 12 15.6Z"), F("M12 8.4A3.6 3.6 0 0 0 12 15.6Z")]),
    "maskRemove": ("Masks", "Remove mask", [F(rect(2.4, 3.6, 16, 13.6, 2.8)), X(circ(9.4, 10.2, 3.5)), X(circ(18.4, 17.4, 5.2)), S(cross(18.4, 17.4, 2.3))]),
    "link": ("Masks", "Linked", [S(CHAIN_A, 2), S(CHAIN_B, 2)]),
    "linkOff": ("Masks", "Unlinked", [
        S("M13.5 5.5L14 5A3.5 3.5 0 0 1 19 10L18.2 10.8M10.5 18.5L10 19A3.5 3.5 0 0 1 5 14L5.8 13.2", 2),
        S("M8.2 3.2V5.6M3.2 8.2H5.6M15.8 20.8V18.4M20.8 15.8H18.4", 1.7)]),
    # ----------------------------------------------------- Styles and tones
    "styleStroke": ("Styles and tone", "Stroke", [S(rect(4, 4, 16, 16, 3), 3.2), F(rect(8.6, 8.6, 6.8, 6.8, 0.8))]),
    "styleShadow": ("Styles and tone", "Drop shadow", [S(rect(3.4, 3.4, 12.4, 12.4, 2)), F("M18 7.2A2.8 2.8 0 0 1 21 10V18.2A2.8 2.8 0 0 1 18.2 21H10A2.8 2.8 0 0 1 7.2 18H15A3 3 0 0 0 18 15Z")]),
    "styleOuterGlow": ("Styles and tone", "Outer glow", [F(rect(7.4, 7.4, 9.2, 9.2, 2)), S("M12 2.5V4.3M12 19.7V21.5M2.5 12H4.3M19.7 12H21.5M4.8 4.8L5.6 5.6M18.4 18.4L19.2 19.2M19.2 4.8L18.4 5.6M5.6 18.4L4.8 19.2")]),
    "styleInnerGlow": ("Styles and tone", "Inner glow", [S(rect(3.2, 3.2, 17.6, 17.6, 3)), S("M12 6.5V9.2M12 14.8V17.5M6.5 12H9.2M14.8 12H17.5M7.6 7.6L9 9M15 15L16.4 16.4M16.4 7.6L15 9M9 15L7.6 16.4", 1.5)]),
    "styleBevel": ("Styles and tone", "Bevel and emboss", [
        S(rect(3.4, 3.4, 17.2, 17.2, 1.5)), S(rect(8.2, 8.2, 7.6, 7.6, 0.4), 1.4), S("M4 4L8.2 8.2M20 4L15.8 8.2M4 20L8.2 15.8", 1.4),
        F("M20.6 3.4V20.6H3.4L8.2 15.8H15.8V8.2Z")]),
    "styleOverlay": ("Styles and tone", "Colour overlay", [
        S(rect(3.2, 3.2, 17.6, 17.6, 3)), F("M12 6C14.9 9.5 16.4 11.6 16.4 13.7A4.4 4.4 0 0 1 7.6 13.7C7.6 11.6 9.1 9.5 12 6Z")]),
    "strokeInside": ("Styles and tone", "Stroke inside", [S(rect(3, 3, 18, 18, 2.5), 1.1), S(rect(6, 6, 12, 12, 1), 3)]),
    "strokeCenter": ("Styles and tone", "Stroke centred", [S(rect(4.8, 4.8, 14.4, 14.4, 2), 4), X(rect(4.8, 4.8, 14.4, 14.4, 2), 1)]),
    "strokeOutside": ("Styles and tone", "Stroke outside", [S(rect(3.6, 3.6, 16.8, 16.8, 2.5), 3), S(rect(7.6, 7.6, 8.8, 8.8, 0.8), 1.1)]),
    "tone": ("Styles and tone", "Tone", [F(circ(12, 12, 4.4)), S("M12 2.5V4.5M12 19.5V21.5M2.5 12H4.5M19.5 12H21.5M5.3 5.3L6.7 6.7M17.3 17.3L18.7 18.7M18.7 5.3L17.3 6.7M6.7 17.3L5.3 18.7")]),
    "levels": ("Styles and tone", "Levels", [
        F("M3 16V13C5 12.6 5.4 9.6 7 9.6S9 12 10.4 12S12.4 3.4 14.4 3.4S16.8 10 18 11.4S20 13.6 21 14V16Z"),
        F("M5 17.6L7.4 21.4H2.6ZM12.4 17.6L14.8 21.4H10ZM19 17.6L21.4 21.4H16.6Z")]),
    "curves": ("Styles and tone", "Curves", [S("M3.5 3.5V18.5A2 2 0 0 0 5.5 20.5H20.5"), S("M7 17C13 17 12 6.5 20 5", 2), F(circ(13.2, 11.2, 2.3))]),
    "colorMix": ("Styles and tone", "Single colours", [
        F(circ(12, 7.6, 4.6)), X(circ(7.4, 15.6, 4.6), 2.8), F(circ(7.4, 15.6, 4.6)),
        X(circ(16.6, 15.6, 4.6), 2.8), S(circ(16.6, 15.6, 3.7))]),
    "colorGrading": ("Styles and tone", "Colour grading", [
        S(circ(12, 12, 8.6)), S("M12 12L16 8M12 12L6.8 10.6M12 12L13.4 17.2", 1.4),
        F(circ(16, 8, 2.1) + circ(6.8, 10.6, 2.1) + circ(13.4, 17.2, 2.1))]),
    # ------------------------------------------------------------ Interface
    "settings": ("Interface", "Settings", [
        S("M3.5 7H8M14 7H20.5M3.5 17H10M16 17H20.5"), F(circ(11, 7, 3) + circ(13, 17, 3))]),
    "projects": ("Interface", "Projects", [
        F(rect(3, 3, 8, 8, 2) + rect(13, 13, 8, 8, 2)), S(rect(13.9, 3.9, 6.2, 6.2, 1.3)), S(rect(3.9, 13.9, 6.2, 6.2, 1.3))]),
    "newDocument": ("Interface", "New document", [
        S("M10.5 20.5H6.5A2 2 0 0 1 4.5 18.5V5.5A2 2 0 0 1 6.5 3.5H12.5L18.5 9.5V11.5"), F("M12.2 3.2L18.8 9.8H13.7A1.5 1.5 0 0 1 12.2 8.3Z"), S(plus(17.3, 17.5, 3.4), 2)]),
    "openImage": ("Interface", "Open image", [S(FOLDER), F("M5.8 17L9.8 11.6L12.6 15L14.4 13.2L17.8 17Z"), F(circ(16.4, 10.8, 1.4))]),
    "share": ("Interface", "Save / share", [
        S("M8 9.5H6.5A2 2 0 0 0 4.5 11.5V18.5A2 2 0 0 0 6.5 20.5H17.5A2 2 0 0 0 19.5 18.5V11.5A2 2 0 0 0 17.5 9.5H16"), S("M12 15V6"), F("M12 1.9L16 6.8H8Z")]),
    "theme": ("Interface", "Theme", [
        S("M12 7.4A4.6 4.6 0 0 0 12 16.6"), S("M12 2.5V3.7M12 20.3V21.5M2.6 12H4M5.2 5.2L6.2 6.2M5.2 18.8L6.2 17.8"),
        F("M13.6 4.2A8 8 0 0 1 13.6 19.8C17 16 17 8 13.6 4.2Z")]),
    "robot": ("Interface", "Claude control", [
        F(rect(3.6, 7.4, 16.8, 12.6, 3.6)), X(circ(9, 13, 1.6) + circ(15, 13, 1.6)), X("M9.8 17H14.2", 1.2), S("M12 7V4.6", 1.6), F(circ(12, 3.6, 1.7)), S("M1.9 12.4V15M22.1 12.4V15", 1.6)]),
    "chat": ("Interface", "Chat", [
        S("M15.5 11A2 2 0 0 0 17.5 9V5.5A2 2 0 0 0 15.5 3.5H5A2 2 0 0 0 3 5.5V14.5L6.5 11Z"),
        F("M19.6 8A2.4 2.4 0 0 1 21.9 10.4V21.5L18 17.8H10A2.4 2.4 0 0 1 7.6 15.4V13H16.2A3.4 3.4 0 0 0 19.6 9.6Z")]),
    "undo": ("Interface", "Undo", [S("M7 8.5H14.5A5.5 5.5 0 0 1 14.5 19.5H8", 2), F("M2.6 8.5L9 3.6V13.4Z")]),
    "redo": ("Interface", "Redo", [S("M17 8.5H9.5A5.5 5.5 0 0 0 9.5 19.5H16", 2), F("M21.4 8.5L15 3.6V13.4Z")]),
    "check": ("Interface", "Apply", [S("M4.5 12.8L9.8 18L19.8 6.5", 2.4)]),
    "close": ("Interface", "Cancel", [S(cross(12, 12, 6.3), 2.4)]),
    "fitView": ("Interface", "Fit to screen", [S(brackets(3, 21, 4.5)), F(rect(7, 8.2, 10, 7.6, 1.3))]),
    "zoomIn": ("Interface", "Zoom in", [S(circ(10.5, 10.5, 7)), S("M15.8 15.8L20.5 20.5", 2.6), S(plus(10.5, 10.5, 3))]),
    "zoomOut": ("Interface", "Zoom out", [S(circ(10.5, 10.5, 7)), S("M15.8 15.8L20.5 20.5", 2.6), S("M7.5 10.5H13.5")]),
    "cloud": ("Interface", "Google Drive sync", [S(CLOUD)]),
    "cloudDone": ("Interface", "Synced", [F(CLOUD), X("M8.6 13.4L11.2 16L15.6 11.2", 1.9)]),
    "cloudSync": ("Interface", "Syncing", [S(CLOUD), S("M12 16V11.5", 1.7), F("M12 8.2L15 12H9Z")]),
    "cloudOff": ("Interface", "Sync is off", [S(CLOUD), X("M4.5 3.5L20.5 20.5", 5), S("M4.5 3.5L20.5 20.5")]),
    "search": ("Interface", "Search", [S(circ(10.5, 10.5, 7)), S("M15.8 15.8L20.5 20.5", 2.6)]),
    "plus": ("Interface", "Add", [S(plus(12, 12, 7.5), 2.2)]),
    "minus": ("Interface", "Remove", [S("M4.5 12H19.5", 2.2)]),
    "up": ("Interface", "Expand", [S("M6 15L12 9L18 15", 2.2)]),
    "down": ("Interface", "Collapse", [S("M6 9L12 15L18 9", 2.2)]),
    "arrowUp": ("Interface", "Up", [S("M12 20V8", 2.2), F("M12 3L18 10H6Z")]),
    "arrowDown": ("Interface", "Down", [S("M12 4V16", 2.2), F("M12 21L6 14H18Z")]),
    "edit": ("Interface", "Edit", [S(PENCIL), F("M4 20L5 15.8L8.2 19Z"), S("M13.5 7.3L16.7 10.5", 1.5)]),
    "copy": ("Interface", "Copy", [
        S("M5.5 15.5H5A2 2 0 0 1 3 13.5V5A2 2 0 0 1 5 3H13.5A2 2 0 0 1 15.5 5V5.5"), S(rect(8.9, 8.9, 11.6, 11.6, 2))]),
    "checkCircle": ("Interface", "On", [F(circ(12, 12, 9.5)), X("M7.6 12.4L10.8 15.6L16.4 9", 2)]),
    "info": ("Interface", "Info", [S(circ(12, 12, 8.8)), S("M12 11.5V16.5", 2), F(circ(12, 8, 1.3))]),
    "busy": ("Interface", "Working", [
        S("M6 3.5H18M6 20.5H18", 2), S("M7.5 4V7C7.5 9.5 10.5 10.5 10.5 12S7.5 14.5 7.5 17V20M16.5 4V7C16.5 9.5 13.5 10.5 13.5 12S16.5 14.5 16.5 17V20"), F("M8.5 19.5C8.5 17 10.5 16 12 15S15.5 17 15.5 19.5Z")]),
    "download": ("Interface", "Download", [S("M12 3.5V11", 2), F("M12 16L6.8 9.8H17.2Z"), S("M4 15.5V18.5A2 2 0 0 0 6 20.5H18A2 2 0 0 0 20 18.5V15.5")]),
    "onDevice": ("Interface", "On this device", [S(rect(6, 2.8, 12, 18.4, 2.5)), F(spark(12, 10, 3.9)), S("M11 18H13", 1.5)]),
    "glass": ("Interface", "Glass settings", [
        S(rect(3, 5.5, 18, 13, 6.5)), S("M6.6 11.4A4 4 0 0 1 10 8.9", 1.6), S("M17.4 12.6A4 4 0 0 1 14 15.1", 1.6), F(spark(18.6, 5.2, 3.4))]),
    "tools": ("Interface", "Tools", [
        F(rect(3, 3, 7.8, 7.8, 2.4)), S(circ(17.1, 6.9, 3.1)), S(rect(3.9, 14.1, 6, 6, 1.6)), F(spark(17.1, 17.1, 4.6))]),
    "pin": ("Interface", "Pin", [S("M8.5 3.5H15.5M9.6 3.5V9.3L6 14.2H18L14.4 9.3V3.5"), S("M12 14.2V21")]),
    "pinned": ("Interface", "Pinned", [
        S("M8.5 3.5H15.5"), F("M9 3.5H15V9L19 15H5L9 9Z"), S("M12 14.2V21")]),
}
