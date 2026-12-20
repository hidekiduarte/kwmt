"""KWMT — gerador das cenas de fundo (ilustrações em camadas, estilo japonês costeiro).

Cada cena sai em duas versões: vertical (celular) e horizontal (computador).
Uso: python3 gen.py [nome ...]  → grava em OUT/<nome>-p.webp e <nome>-l.webp
"""
import math, random, sys, os
import cairocffi as cairo
import numpy as np
from PIL import Image, ImageFilter

OUT = sys.argv[1] if len(sys.argv) > 1 and os.path.isdir(sys.argv[1]) else "/home/claude/kwmt/scenes/v2"
SIZES = {"p": (1080, 1920), "l": (1920, 1080)}


def hexc(h, a=1.0):
    h = h.lstrip("#")
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, a)


class S:
    def __init__(self, W, H, seed=1):
        self.W, self.H = W, H
        self.land = W > H
        self.surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, W, H)
        self.c = cairo.Context(self.surf)
        self.c.set_antialias(cairo.ANTIALIAS_BEST)
        self.rnd = random.Random(seed)
        self.u = min(W, H) / 1080  # unidade de escala

    # ------------------------------------------------------------ básicos
    def x(self, f): return f * self.W
    def y(self, f): return f * self.H

    def lin(self, x0, y0, x1, y1, stops):
        g = cairo.LinearGradient(x0, y0, x1, y1)
        for o, col in stops:
            g.add_color_stop_rgba(o, *col)
        return g

    def rad(self, x, y, r, stops, r0=0):
        g = cairo.RadialGradient(x, y, r0, x, y, r)
        for o, col in stops:
            g.add_color_stop_rgba(o, *col)
        return g

    def fill_rect(self, pat, x=0, y=0, w=None, h=None):
        c = self.c
        c.rectangle(x, y, self.W if w is None else w, self.H if h is None else h)
        c.set_source(pat)
        c.fill()

    def sky(self, stops, y0=0, y1=None):
        self.fill_rect(self.lin(0, y0, 0, self.H if y1 is None else y1, stops))

    def glow(self, x, y, r, col, a=0.6, sx=1.0, sy=1.0):
        c = self.c
        c.save(); c.translate(x, y); c.scale(sx, sy)
        c.arc(0, 0, r, 0, 2 * math.pi)
        c.set_source(self.rad(0, 0, r, [(0, col[:3] + (a,)), (0.35, col[:3] + (a * 0.45,)), (1, col[:3] + (0,))]))
        c.fill(); c.restore()

    def disc(self, x, y, r, col):
        c = self.c
        c.arc(x, y, r, 0, 2 * math.pi)
        c.set_source_rgba(*col)
        c.fill()

    def stars(self, n, ymax, a=0.8):
        c = self.c
        for _ in range(n):
            x = self.rnd.random() * self.W
            y = self.rnd.random() ** 1.6 * ymax
            r = (0.6 + self.rnd.random() * 1.6) * self.u
            c.arc(x, y, r, 0, 2 * math.pi)
            c.set_source_rgba(1, 1, 1, a * (0.3 + 0.7 * self.rnd.random()) * (1 - y / ymax * 0.7))
            c.fill()

    def cloud_band(self, y, h, col, a=0.5, n=6, spread=1.0):
        """Faixas de nuvem suaves (elipses com gradiente)."""
        for i in range(n):
            cx = self.rnd.uniform(-0.1, 1.1) * self.W
            w = self.rnd.uniform(0.25, 0.6) * self.W * spread
            hh = h * self.rnd.uniform(0.5, 1.1)
            self.glow(cx, y + self.rnd.uniform(-h, h) * 0.6, w, col, a * self.rnd.uniform(0.5, 1.0), 1.0, hh / w)

    def birds(self, x, y, n=3, s=1.0, a=0.7):
        c = self.c
        c.set_line_width(2.2 * self.u * s)
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        for i in range(n):
            bx = x + self.rnd.uniform(-60, 60) * self.u * s * (i + 1) * 0.6
            by = y + self.rnd.uniform(-25, 25) * self.u * s
            w = self.rnd.uniform(9, 14) * self.u * s
            c.move_to(bx - w, by - w * 0.35)
            c.curve_to(bx - w * 0.5, by - w * 0.6, bx - w * 0.2, by - w * 0.2, bx, by)
            c.curve_to(bx + w * 0.2, by - w * 0.2, bx + w * 0.5, by - w * 0.6, bx + w, by - w * 0.35)
            c.set_source_rgba(0.08, 0.07, 0.12, a)
            c.stroke()

    # ------------------------------------------------------------ paisagem
    def fuji(self, cx, base_y, w, h, body, cap, haze=None):
        c = self.c
        # corpo
        c.move_to(cx - w / 2, base_y)
        c.curve_to(cx - w * 0.28, base_y - h * 0.35, cx - w * 0.12, base_y - h * 0.82, cx - w * 0.06, base_y - h)
        c.line_to(cx + w * 0.06, base_y - h)
        c.curve_to(cx + w * 0.12, base_y - h * 0.82, cx + w * 0.28, base_y - h * 0.35, cx + w / 2, base_y)
        c.close_path()
        c.set_source(self.lin(0, base_y - h, 0, base_y, [(0, body[0]), (1, body[1])]))
        c.fill()
        # neve
        sh = h * 0.3
        c.move_to(cx - w * 0.06, base_y - h)
        c.line_to(cx + w * 0.06, base_y - h)
        c.curve_to(cx + w * 0.1, base_y - h * 0.88, cx + w * 0.13, base_y - h + sh * 0.9, cx + w * 0.15, base_y - h + sh)
        for i, fx in enumerate([0.1, 0.06, 0.02, -0.02, -0.06, -0.1]):
            yy = base_y - h + sh * (0.62 if i % 2 == 0 else 0.95)
            c.line_to(cx + w * fx, yy)
        c.line_to(cx - w * 0.15, base_y - h + sh)
        c.curve_to(cx - w * 0.13, base_y - h + sh * 0.9, cx - w * 0.1, base_y - h * 0.88, cx - w * 0.06, base_y - h)
        c.close_path()
        c.set_source(self.lin(cx - w * 0.15, 0, cx + w * 0.15, 0, [(0, cap[0]), (1, cap[1])]))
        c.fill()
        if haze:
            c.rectangle(cx - w / 2, base_y - h * 0.45, w, h * 0.45)
            c.set_source(self.lin(0, base_y - h * 0.45, 0, base_y, [(0, haze[:3] + (0,)), (1, haze)]))
            c.fill()

    def ridge(self, y, amp, col, seed=0, rough=6, top=None):
        """Cadeia de morros distantes."""
        c = self.c
        r = random.Random(seed)
        pts = []
        n = 9
        for i in range(n + 1):
            pts.append((self.W * i / n, y - amp * (0.3 + 0.7 * r.random())))
        c.move_to(0, self.H)
        c.line_to(0, pts[0][1])
        for i in range(1, len(pts)):
            x0, y0 = pts[i - 1]; x1, y1 = pts[i]
            mx = (x0 + x1) / 2
            c.curve_to(mx, y0, mx, y1, x1, y1)
        c.line_to(self.W, self.H)
        c.close_path()
        if top:
            c.set_source(self.lin(0, y - amp, 0, y + amp * 0.6, [(0, top), (1, col)]))
        else:
            c.set_source_rgba(*col)
        c.fill()

    def sea(self, hy, stops):
        self.fill_rect(self.lin(0, hy, 0, self.H, stops), 0, hy, self.W, self.H - hy)

    def sea_lines(self, hy, y1, col, n=60, a=0.35, maxw=0.25):
        c = self.c
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        for i in range(n):
            t = self.rnd.random() ** 1.3
            yy = hy + (y1 - hy) * t
            w = self.W * self.rnd.uniform(0.02, maxw) * (0.3 + t)
            xx = self.rnd.uniform(-0.05, 1.05) * self.W
            c.set_line_width((0.8 + t * 2.6) * self.u)
            c.move_to(xx - w / 2, yy); c.line_to(xx + w / 2, yy)
            c.set_source_rgba(col[0], col[1], col[2], a * (0.35 + 0.65 * self.rnd.random()) * (0.4 + 0.6 * t))
            c.stroke()

    def sun_path(self, sx, hy, y1, col, width, a=0.6, n=70):
        """Reflexo do sol na água: traços horizontais que alargam para baixo."""
        c = self.c
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        for i in range(n):
            t = self.rnd.random() ** 0.9
            yy = hy + (y1 - hy) * t
            w = width * (0.25 + t * 1.5) * self.rnd.uniform(0.3, 1.0)
            xx = sx + self.rnd.gauss(0, width * (0.15 + t * 0.6))
            c.set_line_width((1 + t * 3.2) * self.u)
            c.move_to(xx - w / 2, yy); c.line_to(xx + w / 2, yy)
            c.set_source_rgba(col[0], col[1], col[2], a * (1 - t * 0.55) * self.rnd.uniform(0.4, 1))
            c.stroke()

    def shore(self, pts, sand, foam=None, wet=None):
        """Areia: polígono suave pelos pontos (x,y fracionários) até o fundo."""
        c = self.c
        P = [(self.x(a), self.y(b)) for a, b in pts]
        c.move_to(P[0][0], self.H)
        c.line_to(*P[0])
        for i in range(1, len(P)):
            x0, y0 = P[i - 1]; x1, y1 = P[i]
            mx = (x0 + x1) / 2
            c.curve_to(mx, y0, mx, y1, x1, y1)
        c.line_to(P[-1][0], self.H)
        c.close_path()
        top = min(p[1] for p in P)
        c.set_source(self.lin(0, top, 0, self.H, sand))
        c.fill_preserve()
        c.new_path()
        if wet:
            c.set_line_width(26 * self.u)
            c.move_to(*P[0])
            for i in range(1, len(P)):
                x0, y0 = P[i - 1]; x1, y1 = P[i]
                mx = (x0 + x1) / 2
                c.curve_to(mx, y0, mx, y1, x1, y1)
            c.set_source_rgba(*wet)
            c.stroke()
        if foam:
            for k in range(3):
                c.set_line_width((3.2 - k) * self.u)
                off = -k * 7 * self.u
                c.move_to(P[0][0], P[0][1] + off)
                for i in range(1, len(P)):
                    x0, y0 = P[i - 1]; x1, y1 = P[i]
                    mx = (x0 + x1) / 2
                    c.curve_to(mx, y0 + off, mx, y1 + off, x1, y1 + off)
                c.set_source_rgba(foam[0], foam[1], foam[2], foam[3] * (1 - k * 0.3))
                c.stroke()

    def pine(self, x, y, s, col, lean=1, seed=0):
        """Pinheiro japonês (kuromatsu) em silhueta."""
        c = self.c
        r = random.Random(seed)
        c.set_source_rgba(*col)
        # tronco curvo
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        c.set_line_width(14 * s * self.u)
        tx, ty = x + lean * 140 * s * self.u, y - 330 * s * self.u
        c.move_to(x, y)
        c.curve_to(x + lean * 10 * s * self.u, y - 140 * s * self.u, x + lean * 150 * s * self.u, y - 200 * s * self.u, tx, ty)
        c.stroke()
        # galhos + almofadas
        pads = [(tx, ty, 120), (x + lean * 60 * s * self.u, y - 230 * s * self.u, 95), (x + lean * 210 * s * self.u, y - 260 * s * self.u, 85),
                (x - lean * 30 * s * self.u, y - 150 * s * self.u, 70), (tx + lean * 60 * s * self.u, ty - 40 * s * self.u, 80)]
        c.set_line_width(7 * s * self.u)
        for px, py, w in pads[1:]:
            c.move_to(x + lean * 40 * s * self.u, y - 180 * s * self.u); c.line_to(px, py); c.stroke()
        for px, py, w in pads:
            w = w * s * self.u
            for k in range(5):
                ex = px + r.uniform(-0.5, 0.5) * w
                ey = py + r.uniform(-0.15, 0.1) * w
                c.save(); c.translate(ex, ey); c.scale(1, 0.32)
                c.arc(0, 0, w * r.uniform(0.45, 0.7), 0, 2 * math.pi)
                c.restore()
                c.fill()

    def torii(self, x, y, h, col):
        c = self.c
        u = h / 100
        c.set_source_rgba(*col)
        # pilares
        for sx in (-1, 1):
            c.move_to(x + sx * 30 * u, y); c.line_to(x + sx * 26 * u, y - 82 * u)
            c.line_to(x + sx * 20 * u, y - 82 * u); c.line_to(x + sx * 23 * u, y)
            c.close_path(); c.fill()
        # nuki
        c.rectangle(x - 40 * u, y - 70 * u, 80 * u, 6 * u); c.fill()
        # kasagi curvo
        c.move_to(x - 52 * u, y - 86 * u)
        c.curve_to(x - 20 * u, y - 90 * u, x + 20 * u, y - 90 * u, x + 52 * u, y - 86 * u)
        c.line_to(x + 56 * u, y - 96 * u)
        c.curve_to(x + 20 * u, y - 101 * u, x - 20 * u, y - 101 * u, x - 56 * u, y - 96 * u)
        c.close_path(); c.fill()
        c.rectangle(x - 3 * u, y - 86 * u, 6 * u, 16 * u); c.fill()

    def lantern(self, x, y, s, warm=(1.0, 0.62, 0.36), a=1.0):
        c = self.c
        w, h = 34 * s * self.u, 46 * s * self.u
        self.glow(x, y, 120 * s * self.u, warm, 0.35 * a)
        c.save(); c.translate(x, y)
        c.move_to(-w / 2, -h / 2 + 6 * s)
        c.curve_to(-w * 0.75, -h / 4, -w * 0.75, h / 4, -w / 2, h / 2 - 6 * s)
        c.line_to(w / 2, h / 2 - 6 * s)
        c.curve_to(w * 0.75, h / 4, w * 0.75, -h / 4, w / 2, -h / 2 + 6 * s)
        c.close_path()
        c.set_source(self.rad(0, 0, w, [(0, (1, 0.92, 0.75, a)), (0.6, warm + (a,)), (1, (warm[0] * 0.7, warm[1] * 0.5, warm[2] * 0.4, a))]))
        c.fill()
        c.set_source_rgba(0.15, 0.08, 0.06, a)
        c.rectangle(-w * 0.45, -h / 2, w * 0.9, 5 * s * self.u); c.fill()
        c.rectangle(-w * 0.45, h / 2 - 5 * s * self.u, w * 0.9, 5 * s * self.u); c.fill()
        c.set_line_width(1.2 * s * self.u)
        c.set_source_rgba(0.5, 0.25, 0.15, 0.5 * a)
        for k in (-1, 0, 1):
            c.move_to(-w * 0.62, k * h * 0.18); c.line_to(w * 0.62, k * h * 0.18); c.stroke()
        c.restore()

    def sakura_branch(self, x, y, s, dirx=1, diry=1, a=1.0, seed=3, flowers=26):
        """Galho de cerejeira entrando pelo canto (sutil)."""
        c = self.c
        r = random.Random(seed)
        U = s * self.u
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        main = [(x, y), (x + dirx * 160 * U, y + diry * 60 * U), (x + dirx * 300 * U, y + diry * 70 * U), (x + dirx * 430 * U, y + diry * 140 * U)]
        c.set_source_rgba(0.14, 0.08, 0.1, a)
        c.set_line_width(16 * U)
        c.move_to(*main[0]); c.curve_to(*main[1], *main[2], *main[3]); c.stroke()
        tips = []
        for k in range(5):
            t = 0.25 + k * 0.16
            bx = x + dirx * 430 * U * t; by = y + diry * 120 * U * t
            ex = bx + dirx * r.uniform(60, 150) * U; ey = by + diry * r.uniform(-60, 110) * U
            c.set_line_width((7 - k) * U)
            c.move_to(bx, by); c.curve_to(bx + dirx * 30 * U, by, ex - dirx * 20 * U, ey, ex, ey); c.stroke()
            tips.append((ex, ey))
        tips.append(main[3])
        for i in range(flowers):
            tx, ty = r.choice(tips)
            fx = tx + r.gauss(0, 50 * U); fy = ty + r.gauss(0, 32 * U)
            self.blossom(fx, fy, r.uniform(9, 16) * U, a * r.uniform(0.75, 1), r)

    def blossom(self, x, y, R, a, r=None):
        c = self.c
        r = r or self.rnd
        rot = r.random() * math.pi
        pink = (1.0, r.uniform(0.74, 0.84), r.uniform(0.84, 0.9))
        for k in range(5):
            ang = rot + k * 2 * math.pi / 5
            px, py = x + math.cos(ang) * R * 0.55, y + math.sin(ang) * R * 0.55
            c.save(); c.translate(px, py); c.rotate(ang)
            c.scale(1, 0.72)
            c.arc(0, 0, R * 0.55, 0, 2 * math.pi)
            c.restore()
            c.set_source_rgba(pink[0], pink[1], pink[2], a)
            c.fill()
        c.arc(x, y, R * 0.22, 0, 2 * math.pi)
        c.set_source_rgba(0.95, 0.45, 0.55, a)
        c.fill()

    def petals(self, n, a=0.7, area=(0, 0, 1, 1)):
        c = self.c
        for _ in range(n):
            x = self.x(self.rnd.uniform(area[0], area[2])); y = self.y(self.rnd.uniform(area[1], area[3]))
            R = self.rnd.uniform(4, 9) * self.u
            c.save(); c.translate(x, y); c.rotate(self.rnd.random() * math.pi); c.scale(1, 0.55)
            c.arc(0, 0, R, 0, 2 * math.pi)
            c.restore()
            c.set_source_rgba(1, self.rnd.uniform(0.76, 0.86), 0.88, a * self.rnd.uniform(0.4, 1))
            c.fill()

    def surfer(self, x, y, s, pose="trim", col=(0.05, 0.05, 0.09, 1), board=(0.98, 0.9, 0.78, 1), angle=-0.08, flip=False):
        """Surfista de longboard em silhueta (y = base da prancha)."""
        c = self.c
        U = s * self.u
        c.save(); c.translate(x, y); c.rotate(angle)
        if flip: c.scale(-1, 1)
        # prancha longa
        L = 300 * U
        c.move_to(-L / 2, 0)
        c.curve_to(-L / 2 + 20 * U, -12 * U, L / 2 - 50 * U, -14 * U, L / 2, -4 * U)
        c.curve_to(L / 2 - 30 * U, 8 * U, -L / 2 + 20 * U, 8 * U, -L / 2, 0)
        c.set_source_rgba(*board); c.fill()
        c.set_source_rgba(0, 0, 0, 0.25)
        c.set_line_width(1.5 * U); c.move_to(-L / 2 + 10 * U, 1 * U); c.line_to(L / 2 - 10 * U, -3 * U); c.stroke()
        c.set_source_rgba(*col)
        c.set_line_cap(cairo.LINE_CAP_ROUND); c.set_line_join(cairo.LINE_JOIN_ROUND)
        if pose == "nose":  # hang ten na ponta, braços abertos
            fx = 95 * U
            hip = (fx - 6 * U, -78 * U); sh = (fx - 2 * U, -138 * U); head = (fx + 2 * U, -162 * U)
            legs = [((fx - 14 * U, -8 * U), (fx - 18 * U, -44 * U)), ((fx + 10 * U, -8 * U), (fx + 6 * U, -44 * U))]
            arms = [((sh[0] - 58 * U, sh[1] + 8 * U), (sh[0] - 30 * U, sh[1] + 2 * U)), ((sh[0] + 52 * U, sh[1] - 12 * U), (sh[0] + 28 * U, sh[1] - 4 * U))]
        else:  # trim: base aberta, joelhos flexionados
            hip = (0, -80 * U); sh = (10 * U, -138 * U); head = (16 * U, -163 * U)
            legs = [((-42 * U, -8 * U), (-30 * U, -46 * U)), ((36 * U, -8 * U), (26 * U, -44 * U))]
            arms = [((sh[0] - 62 * U, sh[1] + 30 * U), (sh[0] - 32 * U, sh[1] + 14 * U)), ((sh[0] + 64 * U, sh[1] + 4 * U), (sh[0] + 34 * U, sh[1] + 4 * U))]
        c.set_line_width(20 * U)
        for foot, knee in legs:
            c.move_to(*foot); c.line_to(*knee); c.line_to(*hip); c.stroke()
        c.set_line_width(28 * U)
        c.move_to(*hip); c.line_to(*sh); c.stroke()
        c.set_line_width(11 * U)
        for hand, elbow in arms:
            c.move_to(sh[0], sh[1] + 6 * U); c.line_to(*elbow); c.line_to(*hand); c.stroke()
        c.arc(head[0], head[1], 16 * U, 0, 2 * math.pi); c.fill()
        c.restore()

    def wave(self, x0, y_base, length, height, cols, lip=(1, 1, 1, 0.9), direction=1):
        """Onda abrindo (parede + crista com espuma)."""
        c = self.c
        d = direction
        top = y_base - height
        # parede
        c.move_to(x0, y_base)
        c.curve_to(x0 + d * length * 0.35, y_base - height * 0.1, x0 + d * length * 0.7, top + height * 0.15, x0 + d * length, top)
        c.curve_to(x0 + d * (length + height * 0.35), top - height * 0.05, x0 + d * (length + height * 0.55), top + height * 0.35, x0 + d * (length + height * 0.45), y_base)
        c.close_path()
        c.set_source(self.lin(0, top, 0, y_base, [(0, cols[0]), (0.55, cols[1]), (1, cols[2])]))
        c.fill()
        # luz na parede
        c.move_to(x0 + d * length * 0.45, y_base - height * 0.2)
        c.curve_to(x0 + d * length * 0.7, top + height * 0.35, x0 + d * length * 0.9, top + height * 0.12, x0 + d * length, top + height * 0.05)
        c.set_line_width(height * 0.18)
        c.set_source_rgba(0.75, 1, 0.95, 0.16)
        c.stroke()
        # crista
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        for k in range(14):
            t = k / 13
            px = x0 + d * (length * (0.55 + 0.45 * t) + height * 0.25 * t)
            py = top + height * (0.22 * (1 - t) ** 2) + self.rnd.uniform(-6, 6) * self.u
            self.glow(px, py, height * self.rnd.uniform(0.12, 0.22), lip, lip[3] * 0.9, 1, 0.7)
        for k in range(40):
            px = x0 + d * (length + self.rnd.uniform(-0.1, 0.5) * height)
            py = top + self.rnd.uniform(-0.25, 0.9) * height
            self.disc(px, py, self.rnd.uniform(1, 4) * self.u, lip[:3] + (self.rnd.uniform(0.3, 0.9),))

    def rays(self, x, y, n, length, col, a=0.12, spread=0.9):
        c = self.c
        for i in range(n):
            ang = math.pi / 2 + self.rnd.uniform(-spread, spread) * 0.6
            w = self.rnd.uniform(0.02, 0.06)
            c.move_to(x, y)
            c.line_to(x + math.cos(ang - w) * length, y + math.sin(ang - w) * length)
            c.line_to(x + math.cos(ang + w) * length, y + math.sin(ang + w) * length)
            c.close_path()
            c.set_source(self.rad(x, y, length, [(0, col[:3] + (a * self.rnd.uniform(0.5, 1.2),)), (1, col[:3] + (0,))]))
            c.fill()

    def wave2(self, xc, base, h, wface, d=1, cols=None, foam=(1, 1, 1)):
        """Onda quebrando: face longa, crista que avança e tubo. Curl em xc; face vai para -d."""
        c = self.c
        cols = cols or [hexc("#8BEAD9"), hexc("#23939C"), hexc("#0B3A56")]
        c.save(); c.translate(xc, base); c.scale(d, 1)
        W = wface
        # face
        c.move_to(-W, 6 * self.u)
        c.curve_to(-W * 0.62, -h * 0.04, -W * 0.32, -h * 0.5, -h * 0.28, -h * 0.94)
        c.curve_to(-h * 0.1, -h * 1.06, h * 0.26, -h * 1.1, h * 0.44, -h * 0.86)
        c.curve_to(h * 0.56, -h * 0.68, h * 0.52, -h * 0.46, h * 0.4, -h * 0.38)
        c.line_to(h * 0.34, 6 * self.u)
        c.close_path()
        c.set_source(self.lin(0, -h, 0, 0, [(0, cols[0]), (0.45, cols[1]), (1, cols[2])]))
        c.fill()
        # luz atravessando a crista (verde-água translúcido)
        c.move_to(-W * 0.55, -h * 0.12)
        c.curve_to(-W * 0.3, -h * 0.45, -h * 0.6, -h * 0.82, -h * 0.2, -h * 0.97)
        c.set_line_width(h * 0.16); c.set_source_rgba(0.75, 1, 0.92, 0.13); c.stroke()
        # estrias na face
        c.set_line_cap(cairo.LINE_CAP_ROUND)
        for k in range(14):
            t = k / 14
            y0 = -h * (0.08 + 0.8 * t)
            c.move_to(-W * (0.95 - 0.55 * t) + self.rnd.uniform(-30, 30) * self.u, -h * (0.03 + 0.2 * t))
            c.curve_to(-W * 0.5, y0 * 0.6, -h * 0.6, y0, -h * (0.35 - 0.2 * t), y0 - h * 0.05)
            c.set_line_width(self.rnd.uniform(1.2, 3.2) * self.u)
            c.set_source_rgba(0.85, 1, 0.97, self.rnd.uniform(0.06, 0.18)); c.stroke()
        # tubo
        c.move_to(-h * 0.06, -h * 0.82)
        c.curve_to(h * 0.2, -h * 0.88, h * 0.36, -h * 0.62, h * 0.36, -h * 0.4)
        c.curve_to(h * 0.27, -h * 0.18, h * 0.04, -h * 0.12, -h * 0.03, -h * 0.3)
        c.curve_to(-h * 0.09, -h * 0.46, -h * 0.11, -h * 0.7, -h * 0.06, -h * 0.82)
        c.close_path()
        c.set_source(self.rad(h * 0.12, -h * 0.45, h * 0.42, [(0, hexc("#03141F")), (0.7, hexc("#0B3B4C")), (1, hexc("#1E7F86"))]))
        c.fill()
        # lábio branco
        c.move_to(-h * 0.36, -h * 0.9)
        c.curve_to(-h * 0.1, -h * 1.06, h * 0.26, -h * 1.1, h * 0.44, -h * 0.86)
        c.curve_to(h * 0.56, -h * 0.68, h * 0.52, -h * 0.46, h * 0.4, -h * 0.38)
        c.set_line_width(h * 0.03); c.set_source_rgba(foam[0], foam[1], foam[2], 0.5); c.stroke()
        for k in range(26):
            t = k / 25
            ang = math.pi * (1.05 - 1.25 * t)
            px = h * 0.12 + math.cos(ang) * h * 0.4; py = -h * 0.62 - math.sin(ang) * h * 0.42
            self.glow(px, py, h * self.rnd.uniform(0.05, 0.1), foam, 0.55, 1, 0.8)
        # spray
        for k in range(70):
            px = self.rnd.uniform(-h * 0.3, h * 0.7); py = -h * self.rnd.uniform(0.9, 1.35)
            self.disc(px, py, self.rnd.uniform(1, 4.5) * self.u, foam + (self.rnd.uniform(0.2, 0.8),))
        self.glow(h * 0.3, -h * 1.12, h * 0.4, foam, 0.35, 1.6, 0.45)
        # espuma embaixo do tubo
        for k in range(40):
            px = self.rnd.uniform(-h * 0.05, h * 1.4); py = -self.rnd.uniform(0, h * 0.42) * (1 - max(0, px / (h * 1.4)) * 0.6)
            self.glow(px, py, h * self.rnd.uniform(0.12, 0.26), foam, 0.5, 1, 0.75)
        c.restore()

    def board(self, x, y, L, rot, col, stripe=None, a=1.0):
        c = self.c
        c.save(); c.translate(x, y); c.rotate(rot)
        w = L * 0.13
        c.move_to(-L / 2, 0)
        c.curve_to(-L / 2, -w * 0.9, L * 0.15, -w, L / 2, 0)
        c.curve_to(L * 0.15, w, -L / 2, w * 0.9, -L / 2, 0)
        c.close_path()
        c.set_source_rgba(col[0], col[1], col[2], a); c.fill()
        if stripe:
            c.move_to(-L / 2 + 6, 0); c.line_to(L / 2 - 8, 0)
            c.set_line_width(w * 0.12); c.set_source_rgba(stripe[0], stripe[1], stripe[2], a); c.stroke()
        c.restore()

    # ------------------------------------------------------------ acabamento
    def finish(self, path, vignette=0.45, grain=5.0, quality=74):
        buf = self.surf.get_data()
        arr = np.ndarray((self.H, self.W, 4), dtype=np.uint8, buffer=buf).copy()
        rgb = arr[:, :, [2, 1, 0]].astype(np.float32)
        # vinheta
        yy, xx = np.mgrid[0:self.H, 0:self.W]
        dx = (xx - self.W / 2) / (self.W / 2); dy = (yy - self.H / 2) / (self.H / 2)
        v = 1 - vignette * np.clip((dx ** 2 + dy ** 2) / 2, 0, 1) ** 1.2
        rgb *= v[:, :, None]
        # grão de filme
        rgb += np.random.default_rng(7).normal(0, grain, (self.H, self.W, 1)).astype(np.float32)
        img = Image.fromarray(np.clip(rgb, 0, 255).astype(np.uint8), "RGB")
        img.save(path, "WEBP", quality=quality, method=6)
        return os.path.getsize(path)


# =====================================================================
# Cenas
# =====================================================================
def sc_home(s):
    """Início — praia japonesa ao entardecer: Fuji, sol baixo, torii, sakura sutil."""
    hy = s.y(0.53 if not s.land else 0.6)
    s.sky([(0, hexc("#0B1330")), (0.32, hexc("#2A2A5E")), (0.55, hexc("#6E4F86")), (0.78, hexc("#E08A7A")), (1, hexc("#F6B983"))], 0, hy)
    s.stars(90, hy * 0.45, 0.7)
    sx = s.x(0.66 if not s.land else 0.7)
    s.glow(sx, hy - 30 * s.u, 520 * s.u, hexc("#FFB07A"), 0.55)
    s.cloud_band(hy - 0.3 * hy, 40 * s.u, hexc("#F3A6A0"), 0.35, 7)
    s.cloud_band(hy - 0.16 * hy, 28 * s.u, hexc("#FFC9A0"), 0.3, 6)
    s.fuji(s.x(0.34 if not s.land else 0.36), hy + 2, s.x(0.95 if not s.land else 0.55), (0.24 if not s.land else 0.3) * s.H * (0.62 if not s.land else 1),
           [hexc("#4A3B6E"), hexc("#7A5D86")], [hexc("#F4E9F2"), hexc("#C9B6D8")], hexc("#E6A08F", 0.85))
    s.ridge(hy + 2, 26 * s.u, hexc("#3B3360"), seed=2)
    s.disc(sx, hy - 18 * s.u, 46 * s.u, hexc("#FFE2B8"))
    s.glow(sx, hy - 18 * s.u, 140 * s.u, hexc("#FFD09A"), 0.7)
    s.sea(hy, [(0, hexc("#C97A86")), (0.2, hexc("#5B4A7E")), (0.6, hexc("#1E2A55")), (1, hexc("#0A1530"))])
    s.sun_path(sx, hy, s.H * 0.86, hexc("#FFD6A8"), 160 * s.u, 0.75, 110)
    s.sea_lines(hy, s.H, hexc("#B9A7E6"), 90, 0.3)
    s.birds(s.x(0.32), s.y(0.18 if not s.land else 0.22), 3, 1.3)
    if s.land:
        s.shore([(0.0, 0.83), (0.25, 0.85), (0.5, 0.9), (0.75, 0.93), (1.0, 0.95)], [(0, hexc("#3C2E48")), (1, hexc("#120D1E"))], hexc("#F6D9D0", 0.55), hexc("#6A4D6E", 0.6))
        s.torii(s.x(0.12), s.y(0.86), 260 * s.u, hexc("#1A0F1A"))
    else:
        s.shore([(0.0, 0.8), (0.3, 0.82), (0.6, 0.86), (1.0, 0.9)], [(0, hexc("#3C2E48")), (1, hexc("#120D1E"))], hexc("#F6D9D0", 0.55), hexc("#6A4D6E", 0.6))
        s.torii(s.x(0.18), s.y(0.83), 300 * s.u, hexc("#1A0F1A"))
    s.sakura_branch(s.W + 20 * s.u, -10 * s.u, 1.15 if not s.land else 1.0, dirx=-1, diry=1, a=0.92, seed=5)
    s.petals(26, 0.6, (0.4, 0.05, 1, 0.75))


def sc_agenda(s):
    """Agenda — costa azulada e tranquila, névoa da manhã, pinheiros no penhasco."""
    hy = s.y(0.5 if not s.land else 0.56)
    s.sky([(0, hexc("#0D1B3A")), (0.45, hexc("#2C4C7E")), (0.8, hexc("#8FB3D9")), (1, hexc("#D6E4F0"))], 0, hy)
    s.glow(s.x(0.3), hy - 60 * s.u, 600 * s.u, hexc("#E7EEF8"), 0.35)
    s.disc(s.x(0.3), hy - 120 * s.u, 30 * s.u, hexc("#F4F7FC", 0.85))
    s.cloud_band(hy * 0.45, 50 * s.u, hexc("#B7C9E6"), 0.25, 8, 1.2)
    s.ridge(hy + 1, 70 * s.u, hexc("#5E7AA3"), seed=11, top=hexc("#7F98BD"))
    s.ridge(hy + 1, 36 * s.u, hexc("#3F5C88"), seed=12)
    s.sea(hy, [(0, hexc("#A9C2DE")), (0.25, hexc("#4D73A3")), (1, hexc("#0D2246"))])
    s.sea_lines(hy, s.H, hexc("#E3EEF9"), 110, 0.35)
    # penhasco com pinheiros
    c = s.c
    side = 1 if s.land else 1
    bx = s.x(0.7 if s.land else 0.58)
    c.move_to(s.W, s.y(0.42 if s.land else 0.5))
    c.curve_to(bx + 120 * s.u, s.y(0.44 if s.land else 0.52), bx, s.y(0.62), bx - 40 * s.u, s.y(0.78))
    c.line_to(bx - 80 * s.u, s.H); c.line_to(s.W, s.H); c.close_path()
    c.set_source(s.lin(0, s.y(0.42), 0, s.H, [(0, hexc("#18294A")), (1, hexc("#08111F"))])); c.fill()
    s.pine(s.x(0.86 if s.land else 0.8), s.y(0.45 if s.land else 0.53), 1.0 if s.land else 1.15, hexc("#0B1528"), lean=-1, seed=4)
    s.pine(s.x(0.95), s.y(0.44 if s.land else 0.52), 0.75, hexc("#0B1528"), lean=-1, seed=8)
    # névoa
    s.glow(s.x(0.4), hy + 10 * s.u, 700 * s.u, hexc("#DCE7F3"), 0.28, 1, 0.12)
    s.birds(s.x(0.25), s.y(0.2), 4, 1.0, 0.5)


def sc_school(s):
    """Escolinha — surfista de longboard em uma onda bonita ao pôr do sol."""
    hy = s.y(0.42 if not s.land else 0.46)
    s.sky([(0, hexc("#141A3F")), (0.5, hexc("#5A3F7A")), (0.85, hexc("#E58B76")), (1, hexc("#F7C08A"))], 0, hy)
    sx = s.x(0.22)
    s.glow(sx, hy, 460 * s.u, hexc("#FFB27D"), 0.6)
    s.disc(sx, hy - 10 * s.u, 40 * s.u, hexc("#FFE6BE"))
    s.cloud_band(hy * 0.55, 30 * s.u, hexc("#F6A9A0"), 0.35, 6)
    s.sea(hy, [(0, hexc("#B87A8C")), (0.3, hexc("#2C4D73")), (1, hexc("#0B1A34"))])
    s.sun_path(sx, hy, s.y(0.7), hexc("#FFD3A6"), 120 * s.u, 0.6, 70)
    # onda quebrando da direita para a esquerda; surfista na face
    base = s.y(0.8 if not s.land else 0.86)
    hh = s.H * (0.24 if not s.land else 0.36)
    xc = s.x(0.74 if not s.land else 0.7)
    s.sea_lines(hy, base, hexc("#F2B9A8"), 50, 0.25)
    s.wave2(xc, base, hh, s.W * (0.95 if not s.land else 0.75), d=1)
    s.fill_rect(s.lin(0, base - 10 * s.u, 0, s.H, [(0, hexc("#0B3A56", 0.6)), (0.25, hexc("#0B3A56")), (1, hexc("#06182A"))]), 0, base - 10 * s.u, s.W, s.H)
    for k in range(50):
        s.glow(s.rnd.uniform(0, s.W), base + s.rnd.uniform(0, 40) * s.u, s.rnd.uniform(30, 90) * s.u, (1, 1, 1), 0.28, 1, 0.3)
    tx = xc - hh * (0.78 if not s.land else 0.95); ty = base - hh * (0.6 if not s.land else 0.52)
    s.surfer(tx, ty, 1.15 if not s.land else 1.35, "nose", angle=0.22, flip=True)
    c = s.c
    c.set_line_width(3.5 * s.u); c.set_source_rgba(1, 1, 1, 0.35)
    c.move_to(tx + 40 * s.u, ty + 14 * s.u); c.curve_to(tx + 110 * s.u, ty + 40 * s.u, tx + 170 * s.u, ty + 90 * s.u, tx + 210 * s.u, ty + 150 * s.u); c.stroke()
    s.birds(s.x(0.7), s.y(0.12), 3, 1.1)


def sc_private(s):
    """Aulas particulares — praia dourada no fim da tarde, prancha fincada na areia."""
    hy = s.y(0.48 if not s.land else 0.52)
    s.sky([(0, hexc("#2B2350")), (0.45, hexc("#B0607A")), (0.8, hexc("#F2A65E")), (1, hexc("#FFD38A"))], 0, hy)
    sx = s.x(0.5)
    s.glow(sx, hy, 600 * s.u, hexc("#FFC277"), 0.65)
    s.disc(sx, hy - 4 * s.u, 54 * s.u, hexc("#FFF0C8"))
    s.cloud_band(hy * 0.5, 36 * s.u, hexc("#FFB48C"), 0.35, 6)
    s.sea(hy, [(0, hexc("#F2B37A")), (0.35, hexc("#9A5A6E")), (1, hexc("#3A2B4E"))])
    s.sun_path(sx, hy, s.y(0.7), hexc("#FFE2A8"), 200 * s.u, 0.85, 120)
    s.sea_lines(hy, s.y(0.7), hexc("#FFD9A8"), 60, 0.3)
    s.shore([(0.0, 0.66), (0.3, 0.68), (0.6, 0.7), (1.0, 0.67)], [(0, hexc("#D9A066")), (0.4, hexc("#A86A46")), (1, hexc("#4A2C2A"))], hexc("#FFF2DC", 0.7), hexc("#7A4F52", 0.5))
    # prancha fincada + sombra longa
    c = s.c
    bx, by = s.x(0.72 if not s.land else 0.76), s.y(0.86 if not s.land else 0.9)
    L = 360 * s.u
    c.save(); c.translate(bx, by); c.rotate(-0.12)
    c.move_to(-26 * s.u, 0); c.curve_to(-30 * s.u, -L * 0.5, -18 * s.u, -L * 0.92, 0, -L)
    c.curve_to(18 * s.u, -L * 0.92, 30 * s.u, -L * 0.5, 26 * s.u, 0); c.close_path()
    c.set_source(s.lin(-30 * s.u, 0, 30 * s.u, 0, [(0, hexc("#F6E9D2")), (1, hexc("#C9A98A"))])); c.fill()
    c.set_source_rgba(0.85, 0.35, 0.3, 0.9); c.rectangle(-2 * s.u, -L * 0.95, 4 * s.u, L * 0.93); c.fill()
    c.restore()
    c.save(); c.translate(bx, by); c.scale(1, 0.18); c.rotate(2.6)
    c.rectangle(0, -20 * s.u, L * 1.6, 40 * s.u); c.set_source_rgba(0.2, 0.08, 0.06, 0.35); c.fill(); c.restore()
    # pegadas
    for k in range(9):
        s.glow(s.x(0.2) + k * 46 * s.u, s.y(0.94) - k * 22 * s.u, 9 * s.u, (0.25, 0.12, 0.1), 0.5, 1, 0.55)
    s.birds(s.x(0.3), s.y(0.16), 3, 1.2)


def sc_finance(s):
    """Financeiro — oceano profundo com luz suave."""
    s.sky([(0, hexc("#0F3A5A")), (0.25, hexc("#0B2C4C")), (0.6, hexc("#081B33")), (1, hexc("#040B17"))])
    # superfície vista de baixo
    c = s.c
    for k in range(70):
        x = s.rnd.uniform(0, s.W); y = s.rnd.uniform(0, s.y(0.1))
        s.glow(x, y, s.rnd.uniform(40, 120) * s.u, hexc("#8FE3E6"), 0.18, 1, 0.3)
    s.rays(s.x(0.55), -s.y(0.05), 22, s.H * 1.1, hexc("#9EE8F0"), 0.1, 1.0)
    s.glow(s.x(0.55), s.y(0.02), 700 * s.u, hexc("#7FD5E0"), 0.3)
    # partículas
    for k in range(160):
        s.disc(s.rnd.uniform(0, s.W), s.rnd.uniform(0, s.H), s.rnd.uniform(0.8, 2.4) * s.u, (0.75, 0.95, 1, s.rnd.uniform(0.15, 0.55)))
    # cardume
    for k in range(38):
        fx = s.x(0.25) + s.rnd.gauss(0, 120) * s.u; fy = s.y(0.6) + s.rnd.gauss(0, 60) * s.u
        c.save(); c.translate(fx, fy); c.rotate(-0.15); c.scale(1, 0.35)
        c.arc(0, 0, 9 * s.u, 0, 2 * math.pi); c.restore()
        c.set_source_rgba(0.5, 0.75, 0.85, 0.35); c.fill()
    # arraia elegante
    mx, my = s.x(0.68), s.y(0.42)
    c.save(); c.translate(mx, my); c.rotate(-0.2)
    W2 = 230 * s.u
    c.move_to(0, -40 * s.u); c.curve_to(W2 * 0.6, -60 * s.u, W2, 0, W2 * 1.1, 20 * s.u)
    c.curve_to(W2 * 0.5, 30 * s.u, W2 * 0.2, 60 * s.u, 0, 70 * s.u)
    c.curve_to(-W2 * 0.2, 60 * s.u, -W2 * 0.5, 30 * s.u, -W2 * 1.1, 20 * s.u)
    c.curve_to(-W2, 0, -W2 * 0.6, -60 * s.u, 0, -40 * s.u); c.close_path()
    c.set_source_rgba(0.06, 0.16, 0.25, 0.5); c.fill()
    c.set_line_width(3 * s.u); c.move_to(0, 70 * s.u); c.curve_to(10 * s.u, 160 * s.u, -20 * s.u, 230 * s.u, 10 * s.u, 300 * s.u); c.stroke()
    c.restore()
    s.fill_rect(s.lin(0, s.y(0.7), 0, s.H, [(0, hexc("#040B17", 0)), (1, hexc("#020610", 0.9))]))


def sc_say(s):
    """SAY — paisagem noturna japonesa, iluminação roxa e azul (tecnologia)."""
    hy = s.y(0.6 if not s.land else 0.64)
    s.sky([(0, hexc("#070A1E")), (0.5, hexc("#1B1645")), (0.85, hexc("#3B2470")), (1, hexc("#6A3FA0"))], 0, hy)
    s.stars(160, hy * 0.8, 0.9)
    mx, my = s.x(0.74), s.y(0.17 if not s.land else 0.2)
    s.glow(mx, my, 300 * s.u, hexc("#B9A8FF"), 0.35)
    s.disc(mx, my, 52 * s.u, hexc("#ECE6FF"))
    s.disc(mx + 18 * s.u, my - 10 * s.u, 48 * s.u, hexc("#1B1645", 0.18))
    # cidade + pagode
    c = s.c
    r = random.Random(21)
    x = 0
    wins = []
    while x < s.W:
        w = r.uniform(50, 130) * s.u; h = r.uniform(80, 260) * s.u * (1.3 if not s.land else 1)
        c.rectangle(x, hy - h, w, h); c.set_source_rgba(*hexc("#0B0A22")); c.fill()
        for k in range(int(h / (22 * s.u))):
            for j in range(int(w / (18 * s.u))):
                if r.random() < 0.28:
                    wins.append((x + 8 * s.u + j * 18 * s.u, hy - h + 10 * s.u + k * 22 * s.u, r.choice([hexc("#7F6BFF"), hexc("#55B8FF"), hexc("#FF7AC8"), hexc("#FFD08A")])))
        x += w + r.uniform(2, 10) * s.u
    for wx, wy, col in wins:
        c.rectangle(wx, wy, 7 * s.u, 9 * s.u); c.set_source_rgba(col[0], col[1], col[2], 0.85); c.fill()
    # pagode
    px = s.x(0.3); base = hy
    for k in range(5):
        ww = (220 - k * 34) * s.u; yy = base - 70 * s.u - k * 70 * s.u
        c.rectangle(px - ww * 0.28, yy, ww * 0.56, 70 * s.u); c.set_source_rgba(*hexc("#06061A")); c.fill()
        c.move_to(px - ww * 0.62, yy + 14 * s.u); c.curve_to(px - ww * 0.3, yy - 6 * s.u, px + ww * 0.3, yy - 6 * s.u, px + ww * 0.62, yy + 14 * s.u)
        c.line_to(px + ww * 0.5, yy - 4 * s.u); c.line_to(px - ww * 0.5, yy - 4 * s.u); c.close_path(); c.fill()
        s.glow(px, yy + 40 * s.u, 60 * s.u, hexc("#B07CFF"), 0.35)
    c.rectangle(px - 3 * s.u, base - 70 * s.u - 5 * 70 * s.u - 60 * s.u, 6 * s.u, 70 * s.u); c.fill()
    c.rectangle(0, base - 70 * s.u, s.W, 70 * s.u); c.set_source_rgba(*hexc("#06061A")); c.fill()
    # água com reflexos neon
    s.sea(hy, [(0, hexc("#2A1D5C")), (0.4, hexc("#120F33")), (1, hexc("#05050F"))])
    for wx, wy, col in wins[::2]:
        t = (hy - wy) / (s.H * 0.3)
        ry = hy + (hy - wy) * 0.9
        if ry < s.H:
            c.rectangle(wx - 4 * s.u, ry, 15 * s.u, 2.5 * s.u); c.set_source_rgba(col[0], col[1], col[2], 0.35 * max(0, 1 - t * 0.5)); c.fill()
    s.sun_path(mx, hy, s.H, hexc("#CFC2FF"), 110 * s.u, 0.45, 70)
    # lanternas no cais
    for k, lx in enumerate([0.08, 0.2, 0.84, 0.94]):
        s.lantern(s.x(lx), s.y(0.9 if not s.land else 0.88), 1.25, (0.98, 0.52, 0.72) if k % 2 else (0.62, 0.5, 1.0))
    s.glow(s.x(0.5), hy, s.W * 0.7, hexc("#7A4BD8"), 0.22, 1, 0.25)


def sc_settings(s):
    """Ajustes — arquitetura japonesa minimalista: madeira, shoji e luz quente, mar ao fundo."""
    c = s.c
    s.sky([(0, hexc("#2A1A14")), (1, hexc("#120A08"))])
    # abertura para o mar
    ox0, ox1 = s.x(0.16 if not s.land else 0.3), s.x(0.84 if not s.land else 0.7)
    oy0, oy1 = s.y(0.2 if not s.land else 0.16), s.y(0.66 if not s.land else 0.7)
    hy = oy0 + (oy1 - oy0) * 0.56
    c.save(); c.rectangle(ox0, oy0, ox1 - ox0, oy1 - oy0); c.clip()
    c.rectangle(ox0, oy0, ox1 - ox0, hy - oy0)
    c.set_source(s.lin(0, oy0, 0, hy, [(0, hexc("#3E3A6E")), (0.6, hexc("#C07A86")), (1, hexc("#F3B784"))])); c.fill()
    s.glow((ox0 + ox1) / 2, hy, 260 * s.u, hexc("#FFC48A"), 0.6)
    s.disc((ox0 + ox1) / 2, hy - 8 * s.u, 26 * s.u, hexc("#FFE7C2"))
    c.rectangle(ox0, hy, ox1 - ox0, oy1 - hy)
    c.set_source(s.lin(0, hy, 0, oy1, [(0, hexc("#C98A86")), (1, hexc("#2E2B55"))])); c.fill()
    s.sun_path((ox0 + ox1) / 2, hy, oy1, hexc("#FFD6A8"), 80 * s.u, 0.7, 50)
    c.restore()
    # shoji laterais (luz quente atrás do papel)
    def shoji(x0, x1, y0, y1):
        c.rectangle(x0, y0, x1 - x0, y1 - y0)
        c.set_source(s.lin(x0, 0, x1, 0, [(0, hexc("#F3D9B0")), (0.5, hexc("#FFE9C8")), (1, hexc("#E6C391"))])); c.fill()
        c.set_source_rgba(*hexc("#4A2A18")); c.set_line_width(5 * s.u)
        nx, ny = 3, 7
        for i in range(1, nx): xx = x0 + (x1 - x0) * i / nx; c.move_to(xx, y0); c.line_to(xx, y1); c.stroke()
        for j in range(1, ny): yy = y0 + (y1 - y0) * j / ny; c.move_to(x0, yy); c.line_to(x1, yy); c.stroke()
        c.set_line_width(12 * s.u); c.rectangle(x0, y0, x1 - x0, y1 - y0); c.stroke()
    shoji(0, ox0 - 30 * s.u, oy0, oy1)
    shoji(ox1 + 30 * s.u, s.W, oy0, oy1)
    s.glow(ox0 * 0.5, (oy0 + oy1) / 2, 420 * s.u, hexc("#FFB86A"), 0.25)
    s.glow((s.W + ox1) / 2, (oy0 + oy1) / 2, 420 * s.u, hexc("#FFB86A"), 0.25)
    # vigas de madeira
    def beam(x, y, w, h, light=0.0):
        c.rectangle(x, y, w, h)
        c.set_source(s.lin(x, y, x, y + h, [(0, hexc("#6B3F24")), (0.5, hexc("#8A5530")), (1, hexc("#4A2A18"))])); c.fill()
        c.set_source_rgba(0.1, 0.05, 0.02, 0.25); c.set_line_width(1.2 * s.u)
        for k in range(int(h / (9 * s.u)) if h > w else int(w / (60 * s.u))):
            if h > w:
                yy = y + k * 9 * s.u; c.move_to(x, yy); c.curve_to(x + w * 0.3, yy + 3 * s.u, x + w * 0.7, yy - 3 * s.u, x + w, yy); c.stroke()
    beam(0, oy0 - 40 * s.u, s.W, 40 * s.u)
    beam(0, oy1, s.W, 30 * s.u)
    beam(ox0 - 30 * s.u, oy0 - 40 * s.u, 30 * s.u, oy1 - oy0 + 70 * s.u)
    beam(ox1, oy0 - 40 * s.u, 30 * s.u, oy1 - oy0 + 70 * s.u)
    # teto escuro
    c.rectangle(0, 0, s.W, oy0 - 40 * s.u); c.set_source(s.lin(0, 0, 0, oy0, [(0, hexc("#140B07")), (1, hexc("#2A170E"))])); c.fill()
    for k in range(9):
        xx = s.W * k / 8
        c.rectangle(xx - 8 * s.u, 0, 16 * s.u, oy0 - 40 * s.u); c.set_source_rgba(0.35, 0.2, 0.12, 0.5); c.fill()
    # deck de madeira (engawa) em perspectiva
    fy = oy1 + 30 * s.u
    c.rectangle(0, fy, s.W, s.H - fy)
    c.set_source(s.lin(0, fy, 0, s.H, [(0, hexc("#7A4A2A")), (1, hexc("#2A160C"))])); c.fill()
    vx = s.W / 2
    c.set_line_width(2.5 * s.u)
    for k in range(-14, 15):
        c.move_to(vx + k * 26 * s.u, fy); c.line_to(vx + k * 180 * s.u, s.H)
        c.set_source_rgba(0.12, 0.06, 0.03, 0.55); c.stroke()
    s.glow(vx, fy + 40 * s.u, 500 * s.u, hexc("#FFB46A"), 0.25, 1, 0.3)
    # lanterna de chão (andon)
    s.lantern(s.x(0.18 if not s.land else 0.12), s.y(0.82), 1.6)
    # bonsai/vaso
    c.set_source_rgba(*hexc("#1A0F0A"))
    vx2, vy2 = s.x(0.82 if not s.land else 0.86), s.y(0.86)
    c.rectangle(vx2 - 50 * s.u, vy2 - 30 * s.u, 100 * s.u, 30 * s.u); c.fill()
    s.pine(vx2 - 20 * s.u, vy2 - 30 * s.u, 0.45, hexc("#1A0F0A"), lean=1, seed=9)
    s.petals(8, 0.5, (0.3, 0.3, 0.7, 0.6))


def sc_login(s):
    """Login — cinematográfico: surfista deslizando na onda ao pôr do sol, Fuji ao fundo."""
    hy = s.y(0.4 if not s.land else 0.48)
    s.sky([(0, hexc("#0C1230")), (0.4, hexc("#3A2B66")), (0.75, hexc("#C9687A")), (1, hexc("#F7A36F"))], 0, hy)
    s.stars(70, hy * 0.5)
    sx = s.x(0.72)
    s.glow(sx, hy, 600 * s.u, hexc("#FFA670"), 0.6)
    s.cloud_band(hy * 0.6, 34 * s.u, hexc("#F4A0A0"), 0.35, 7)
    s.fuji(s.x(0.3), hy + 2, s.x(0.9 if not s.land else 0.5), s.H * (0.13 if not s.land else 0.2), [hexc("#3E3366"), hexc("#7A5A86")], [hexc("#F4E6F0"), hexc("#C2AED4")], hexc("#E69A8A", 0.8))
    s.disc(sx, hy - 14 * s.u, 44 * s.u, hexc("#FFE0B4"))
    s.sea(hy, [(0, hexc("#C47486")), (0.25, hexc("#3A3E72")), (1, hexc("#0A1633"))])
    s.sun_path(sx, hy, s.y(0.6), hexc("#FFD3A2"), 140 * s.u, 0.7, 80)
    base = s.y(0.84 if not s.land else 0.9)
    hh = s.H * (0.25 if not s.land else 0.38)
    xc = s.x(0.24 if not s.land else 0.28)
    s.wave2(xc, base, hh, s.W * (0.95 if not s.land else 0.75), d=-1)
    s.fill_rect(s.lin(0, base - 10 * s.u, 0, s.H, [(0, hexc("#0B3A56", 0.6)), (0.3, hexc("#0B3A56")), (1, hexc("#051426"))]), 0, base - 10 * s.u, s.W, s.H)
    for k in range(50):
        s.glow(s.rnd.uniform(0, s.W), base + s.rnd.uniform(0, 30) * s.u, s.rnd.uniform(30, 80) * s.u, (1, 1, 1), 0.28, 1, 0.3)
    tx = xc + hh * (0.8 if not s.land else 1.05); ty = base - hh * (0.6 if not s.land else 0.5)
    s.surfer(tx, ty, 1.2 if not s.land else 1.35, "trim", angle=-0.2)
    c = s.c
    c.set_line_width(3.5 * s.u); c.set_source_rgba(1, 1, 1, 0.35)
    c.move_to(tx - 40 * s.u, ty + 14 * s.u); c.curve_to(tx - 110 * s.u, ty + 40 * s.u, tx - 170 * s.u, ty + 90 * s.u, tx - 210 * s.u, ty + 150 * s.u); c.stroke()
    s.birds(s.x(0.25), s.y(0.12), 3, 1.2)


def sc_booking(s):
    """Agendamento público — praia calma e confiável ao amanhecer, ondas pequenas, torii discreto."""
    hy = s.y(0.5 if not s.land else 0.55)
    s.sky([(0, hexc("#2A4170")), (0.5, hexc("#8E9CC9")), (0.82, hexc("#F2C3B8")), (1, hexc("#FFE1C2"))], 0, hy)
    sx = s.x(0.6)
    s.glow(sx, hy, 520 * s.u, hexc("#FFE0B8"), 0.55)
    s.disc(sx, hy - 6 * s.u, 38 * s.u, hexc("#FFF4DE"))
    s.cloud_band(hy * 0.5, 40 * s.u, hexc("#FFFFFF"), 0.25, 7, 1.2)
    s.ridge(hy + 1, 30 * s.u, hexc("#7C86B4"), seed=31)
    s.sea(hy, [(0, hexc("#F4D0C0")), (0.3, hexc("#7FA4CC")), (1, hexc("#2C5884"))])
    s.sun_path(sx, hy, s.y(0.68), hexc("#FFF0D6"), 140 * s.u, 0.6, 70)
    s.sea_lines(hy, s.y(0.72), hexc("#FFFFFF"), 70, 0.3)
    s.shore([(0.0, 0.7), (0.4, 0.73), (0.7, 0.76), (1.0, 0.74)], [(0, hexc("#EAD2B4")), (0.5, hexc("#C9A988")), (1, hexc("#7A6152"))], hexc("#FFFFFF", 0.8), hexc("#9C8C8C", 0.45))
    s.torii(s.x(0.85 if not s.land else 0.88), s.y(0.74), 200 * s.u, hexc("#C2493C", 0.9))
    # pranchas de longboard deitadas na areia
    s.board(s.x(0.22), s.y(0.86), 380 * s.u, -0.22, hexc("#F6EEDF"), hexc("#D9584A"))
    s.board(s.x(0.36), s.y(0.9), 360 * s.u, -0.12, hexc("#F2C6B4"), hexc("#FFFFFF"))
    s.birds(s.x(0.3), s.y(0.18), 3, 1.0, 0.6)
    s.petals(10, 0.45, (0, 0.05, 1, 0.5))


def sc_showcase(s):
    """Vitrine pública (padrão, quando a escola ainda não subiu foto) — line-up ao pôr do sol."""
    hy = s.y(0.5 if not s.land else 0.55)
    s.sky([(0, hexc("#12183A")), (0.45, hexc("#6A3F78")), (0.8, hexc("#EB8E6E")), (1, hexc("#FFC786"))], 0, hy)
    sx = s.x(0.5)
    s.glow(sx, hy, 640 * s.u, hexc("#FFB879"), 0.6)
    s.disc(sx, hy - 6 * s.u, 50 * s.u, hexc("#FFEBC0"))
    s.cloud_band(hy * 0.55, 36 * s.u, hexc("#F8A5A0"), 0.35, 7)
    s.fuji(s.x(0.2), hy + 2, s.x(0.7 if not s.land else 0.4), s.H * (0.12 if not s.land else 0.18), [hexc("#47386E"), hexc("#80607E")], [hexc("#F7EAF2"), hexc("#CDB8D6")], hexc("#EAA28C", 0.85))
    s.sea(hy, [(0, hexc("#E59A86")), (0.25, hexc("#5A3E72")), (1, hexc("#0D1633"))])
    s.sun_path(sx, hy, s.H, hexc("#FFD9A8"), 170 * s.u, 0.8, 120)
    s.sea_lines(hy, s.H, hexc("#E9B7C8"), 80, 0.28)
    # surfistas sentados esperando a onda (silhuetas)
    c = s.c
    for k, (fx, fy, sc) in enumerate([(0.28, 0.66, 0.9), (0.47, 0.7, 1.05), (0.7, 0.64, 0.8)]):
        x, y = s.x(fx), s.y(fy)
        U = sc * s.u
        c.save(); c.translate(x, y)
        c.move_to(-130 * U, 0); c.curve_to(-100 * U, -10 * U, 100 * U, -10 * U, 140 * U, 0); c.curve_to(100 * U, 8 * U, -100 * U, 8 * U, -130 * U, 0)
        c.set_source_rgba(0.06, 0.04, 0.08, 0.95); c.fill()
        c.set_line_cap(cairo.LINE_CAP_ROUND); c.set_line_width(18 * U)
        c.move_to(0, -6 * U); c.line_to(4 * U, -62 * U); c.stroke()
        c.arc(6 * U, -80 * U, 12 * U, 0, 2 * math.pi); c.fill()
        c.set_line_width(9 * U); c.move_to(4 * U, -54 * U); c.line_to(28 * U, -24 * U); c.stroke()
        c.restore()
        s.glow(x, y + 6 * U, 160 * U, (1, 0.85, 0.7), 0.25, 1, 0.12)
    s.birds(s.x(0.7), s.y(0.2), 3, 1.2)
    s.sakura_branch(-20 * s.u, -10 * s.u, 1.0, dirx=1, diry=1, a=0.85, seed=12, flowers=20)


SCENES = {"home": sc_home, "agenda": sc_agenda, "school": sc_school, "private": sc_private, "finance": sc_finance,
          "say": sc_say, "settings": sc_settings, "login": sc_login, "booking": sc_booking, "showcase": sc_showcase}

if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if a in SCENES] or list(SCENES)
    os.makedirs(OUT, exist_ok=True)
    for name in names:
        for k, (W, H) in SIZES.items():
            s = S(W, H, seed=sum(map(ord, name)))
            SCENES[name](s)
            size = s.finish(os.path.join(OUT, f"{name}-{k}.webp"))
            print(f"{name}-{k}: {size // 1024} KB")
