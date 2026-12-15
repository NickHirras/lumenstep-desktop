# SPDX-License-Identifier: GPL-2.0-or-later
"""Draw a small, editable pixel landscape from scratch using only the standard library."""
import math
import random
import struct
import sys
import zlib

rng = random.Random(79)
rand = rng.randint
W, H = 192, 192
canvas = [[0] * W for _ in range(H)]


def rect(x, y, w, h, c):
    a, b = max(0, x), min(W, x + w)
    if a < b:
        for row in range(max(0, y), min(H, y + h)):
            canvas[row][a:b] = [c] * (b - a)


def dot(x, y, c):
    rect(x, y, 1, 1, c)


def circle(x, y, r, c):
    for dy in range(-r, r + 1):
        dx = math.isqrt(r * r - dy * dy)
        rect(x - dx, y + dy, dx * 2 + 1, 1, c)


def pine(x, y, h, c, rim=None):
    rect(x, y - h, max(1, h // 32), h, c)
    for i in range(3, h * 9 // 10):
        w = max(1, int((i * .20 + 1) * (.58 + (i % max(3, h // 10)) / max(5, h // 6))))
        a, b = rand(0, max(1, w // 3)), rand(0, max(1, w // 3))
        rect(x - w + a, y - h + i, 2 * w - a - b + 1, 1, c)
        if rim and rand(0, 3) == 0:
            dot(x + (w - b if x < 100 else a - w), y - h + i, rim)


def band(y, colors, height):
    for i in range(height):
        c = colors[min(len(colors) - 1, i * len(colors) // height)]
        rect(0, y + i, W, 1, c)


band(0, [0x19194a,0x24215e,0x31276c,0x40307d,0x58388a,0x70419a,0x904c9d,
         0xb45a9c,0xd96890,0xf87e83,0xff9c76,0xffbc7b,0xffdc98], 105)
for _ in range(102):
    x, y = rand(0,191), rand(0,59)
    dot(x, y, rng.choice([0x8776c1,0xe5bbdc,0x9570b6]))
for x,y in [(51,18),(156,31),(82,40),(18,52),(124,9)]:
    rect(x-1,y,3,1,0xffdbcd)
    rect(x,y-2,1,5,0xffdbcd)
    dot(x,y,0xffffff)
for x,y,w in [(4,44,40),(18,60,68),(141,52,46),(151,73,60),(47,79,35),(97,57,26)]:
    for _ in range(15):
        a=rand(0,w)
        rect(x+a-w//4,y-rand(0,5),rand(4,20),rand(1,3),0x914793 if y<55 else 0xd56192)
    rect(x-w//4,y+2,w,1,0xff998b)
    rect(x+w//3,y+5,w//2,1,0xffac93)

circle(115,81,22,0xffb17d)
circle(115,81,20,0xffedb0)
for y in (78,84,90,94):
    rect(86,y,56,1,0xffaf71)
for x,y in [(72,60),(81,55),(88,61)]:
    for i,h in enumerate([0,0,1,2,1,0,0]):
        dot(x+i,y+h,0x412257)

for j,c in enumerate([0xa64979,0x713f80,0x413079,0x29235c]):
    for x in range(W):
        d=abs(x-110)
        y=int(98+j*5-d*(.29-j*.025)+math.sin(x/11+j*4)*5+math.sin(x/4+j*2)*2+rand(-1,1))
        if y<112:
            rect(x,y,1,112-y,c)
            if j>1 and x%3==0:
                pine(x,y+1,rand(3,10),c)

# Lake and broken reflections
band(112,[0xf58881,0xd5628c,0xa54a8b,0x734083,0x52397d,0x39316f,0x232455],80)
for y in range(112,192):
    for _ in range(10):
        x=rand(0,191)
        rect(x,y,rand(1,9),1,canvas[max(112,y-rand(1,13))][x])
    for _ in range(3):
        x=115+rand(-1,1)*rand(0,6+(y-110)//5)
        rect(x-4,y,rand(2,11),1,rng.choice([0xffdf89,0xffaf70,0xff8973] if y<144 else [0xf48282,0xe55d85]))

for x in range(192):
    y=int(109+max(0,abs(x-110)-29)*.25+math.sin(x/9)*2)
    rect(x,105,1,y-105,0x211c4a)
    if x<81 or x>146:
        pine(x,y-2,rand(6,23),0x211c4a,0x8e447d)
    if x<87 or x>145:
        rect(x,y,rand(1,6),1,0x563176)

# Island and lantern-lit hut
for x in range(103):
    y=int(132+x*x/900+2*math.sin(x/4))
    rect(x,y,1,147-y,0x151638)
    rect(x,147,1,rand(1,4),0x282054)
for i in range(55):
    rect(rand(4,91),rand(148,155),rand(1,11),1,0x302458)
for x in range(64,77):
    for y in range(149,164,2):
        if rand(0,3)==0: rect(x,y,rand(1,4),1,0xff9762)
for x,h in [(10,61),(27,46),(42,53),(51,35),(87,31)]:
    pine(x,139,h,0x161538,0x9d5079)
rect(49,121,31,18,0x542847)
rect(63,121,17,18,0x301c3f)
rect(74,111,4,10,0x311d40)
for i in range(14):
    rect(56-i,109+i,21+2*i,1,0x24183a)
    rect(56+i,109+i,20,1,0x78314d)
    rect(56-i,110+i,1,1,0xfd9665)
    rect(56+i,110+i,1,1,0xffb669)
rect(44,123,42,2,0x1c1634)
rect(56,116,3,4,0xffb564)
for x in [51,56,66,71,76]:
    rect(x,127,3,7,0xff754e)
    rect(x,128,3,4,0xffe78c)
    rect(x,130,3,1,0xd45344)
rect(48,138,35,2,0x1b1432)
rect(76,139,20,1,0xfc865d)
for x in (82,92): rect(x,140,1,6,0x161431)
for x,y in [(76,108),(78,105),(80,102),(79,99),(76,96)]:
    rect(x,y,3,2,0xd58da3)

for x in range(192):
    y=int(191-(abs(x-90)/92)**2*40+math.sin(x/7)*3)
    rect(x,y,1,192-y,0x10172f)
    if rand(0,2)==0: rect(x,y-1,rand(1,3),2,0x402052)
for x,h in [(0,80),(13,49),(28,39),(155,35),(176,82),(188,100),(165,50),(145,24)]:
    pine(x,183,h,0x0e142e,0x52316b)
for _ in range(75):
    x,y=rand(0,191),rand(165,191)
    if canvas[y][x]==0x10172f: rect(x,y,2,1,rng.choice([0x793468,0xd14d72,0x42306a]))

def chunk(name,data):
    return struct.pack('>I',len(data))+name+data+struct.pack('>I',zlib.crc32(name+data))

raw=b''.join(b'\0'+b''.join(c.to_bytes(3,'big') for c in row) for row in canvas)
with open(sys.argv[1],'wb') as f:
    f.write(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',W,H,8,2,0,0,0))
            +chunk(b'IDAT',zlib.compress(raw,9))+chunk(b'IEND',b''))
