"""Renders TUCSON's mark (two branches leaving one point) into web/ icons.
Pure Python: run `python3 tool/make_icons.py` from the app folder."""
import struct, zlib, math

BG = (8, 15, 25)      # VA ink #080F19
ACC = (199, 0, 63)    # VA crimson #C7003F

def bez(p0, p1, p2, p3, n=80):
    return [tuple((1-t)**3*a + 3*(1-t)**2*t*b + 3*(1-t)*t*t*c + t**3*d for a, b, c, d in zip(p0, p1, p2, p3))
            for t in (i/n for i in range(n+1))]

def seg_dist(px, py, a, b):
    (ax, ay), (bx, by) = a, b
    dx, dy = bx-ax, by-ay
    l2 = dx*dx + dy*dy or 1e-9
    t = max(0, min(1, ((px-ax)*dx + (py-ay)*dy) / l2))
    return math.hypot(px-(ax+t*dx), py-(ay+t*dy))

def render(size, pad):
    s = 1 - 2*pad
    P = lambda x, y: (pad + x*s, pad + y*s)
    org = P(.2, .5)
    shapes = []  # (kind, geometry, radius, alpha)
    w = .045*s
    shapes.append(('line', bez(org, P(.5, .5), P(.5, .22), P(.8, .22)), w, 1.0))
    shapes.append(('line', bez(org, P(.5, .5), P(.5, .78), P(.8, .78)), w, .45))
    shapes.append(('dot', org, .1*s, 1.0))
    shapes.append(('dot', P(.8, .22), .075*s, 1.0))
    shapes.append(('dot', P(.8, .78), .075*s, .45))
    ss = 3
    rows = []
    for y in range(size):
        row = bytearray([0])
        for x in range(size):
            cov = 0.0
            for sy in range(ss):
                for sx in range(ss):
                    u, v = (x + (sx+.5)/ss)/size, (y + (sy+.5)/ss)/size
                    a = 0.0
                    for kind, g, r, alpha in shapes:
                        if kind == 'dot':
                            inside = math.hypot(u-g[0], v-g[1]) <= r
                        else:
                            inside = any(seg_dist(u, v, g[i], g[i+1]) <= r for i in range(len(g)-1))
                        if inside:
                            a = max(a, alpha)
                    cov += a
            cov /= ss*ss
            row += bytes(round(BG[i] + (ACC[i]-BG[i])*cov) for i in range(3))
        rows.append(bytes(row))
    def chunk(t, d):
        return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(b''.join(rows), 9)) + chunk(b'IEND', b''))

for name, size, pad in [('icons/Icon-192.png', 192, .12), ('icons/Icon-512.png', 512, .12),
                        ('icons/Icon-maskable-192.png', 192, .22), ('icons/Icon-maskable-512.png', 512, .22),
                        ('favicon.png', 32, .04)]:
    open(f'web/{name}', 'wb').write(render(size, pad))
    print('wrote', name)
