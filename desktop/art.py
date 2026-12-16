# SPDX-License-Identifier: GPL-2.0-or-later
"""Cairo artwork for the LumenStep session, in logical display coordinates."""
import math
import random
import cairo
from datetime import date


def color(value, opacity=1):
    return (*[int(value[k:k+2], 16)/255 for k in (0, 2, 4)], opacity)


def gradient(ctx, height, stops):
    fill = cairo.LinearGradient(0, 0, 0, height)
    for pos, value in stops:
        fill.add_color_stop_rgb(pos, *color(value)[:3])
    ctx.set_source(fill)
    ctx.paint()


def disk(ctx, x, y, r, value, opacity=1):
    ctx.set_source_rgba(*color(value, opacity))
    ctx.arc(x, y, r, 0, math.tau)
    ctx.fill()


def wallpaper(width, height, dawn):
    surface = cairo.ImageSurface(cairo.FORMAT_RGB24, width, height)
    c = cairo.Context(surface)
    rng = random.Random(146)
    c.scale(width/1600, height/1000)
    gradient(c, 1000, [(0,'394494'),(.31,'b389c3'),(.5,'ffa28a'),(.65,'ffdbac'),(1,'925f99')]
             if dawn else [(0,'122768'),(.32,'385faf'),(.55,'f09da7'),(.66,'ffcc92'),(1,'6562a0')])
    for _ in range(210):
        x, y = rng.randrange(1600), rng.randrange(390)
        disk(c, x, y, rng.uniform(.4,1.7), 'ffffff', rng.random()*(1-y/420))
    # Keep the sun circular when the compositor output changes aspect ratio.
    c.save()
    c.translate(1300,395)
    c.scale(height*1.6/width,1)
    glow = cairo.RadialGradient(0,0,40,0,0,345)
    glow.add_color_stop_rgba(0,1,.76,.52,.85)
    glow.add_color_stop_rgba(1,1,.6,.44,0)
    c.set_source(glow)
    c.paint()
    disk(c,0,0,73,'fff4cc')
    c.restore()
    for _ in range(44):
        x, y = rng.uniform(0,1600), rng.randrange(290,540)
        c.set_source_rgba(*color('fffad7',rng.uniform(.04,.27)))
        c.move_to(x,y)
        c.rel_line_to(rng.randrange(70,340),0)
        c.rel_line_to(-rng.randrange(85,285),rng.randrange(1,6))
        c.fill()
    def ridge(points, shade):
        c.move_to(0,1000)
        for (x,y),(xx,yy) in zip(points,points[1:]):
            for k in range(x,xx,3):
                t=(k-x)/(xx-x)
                c.line_to(k,y+t*(yy-y)+3*math.sin(k*.11)+rng.uniform(-3,3))
        c.line_to(1600,1000)
        c.close_path()
        c.set_source_rgba(*color(shade))
        c.fill()
    ridge([(0,342),(164,405),(360,300),(502,465),(663,410),(880,495),(1000,393),
           (1080,475),(1150,439),(1260,525),(1390,468),(1520,360),(1604,445)],'786daf' if dawn else '6065ab')
    ridge([(0,286),(167,484),(300,404),(475,510),(693,576),(790,523),(900,573),
           (1140,476),(1210,526),(1340,568),(1450,513),(1604,423)],'554e92' if dawn else '344d94')
    ridge([(0,436),(272,542),(425,515),(596,590),(782,652),(1030,588),(1150,625),
           (1350,575),(1450,545),(1604,474)],'403979' if dawn else '223d80')
    c.save()
    c.rectangle(0,660,1600,340)
    c.clip()
    c.translate(0,660)
    gradient(c,340,[(0,'dca0ad' if dawn else '9c9bd1'),(.25,'756cad' if dawn else '516bb0'),(1,'172e66')])
    for _ in range(850):
        y=rng.randrange(340)
        x=rng.randrange(1600)
        c.set_source_rgba(*color('ffe0be' if abs(x-1300)<120 else 'a6d9ff',rng.uniform(.04,.35)))
        c.rectangle(x,y,rng.uniform(2,70),rng.uniform(.3,2))
        c.fill()
    c.restore()
    for start, end, base, shade in [(0,750,713,'1d326a'),(1080,1600,772,'192d60'),
                                    (0,860,965,'112450'),(1300,1600,995,'101d43')]:
        c.set_source_rgba(*color(shade))
        c.move_to(start,base)
        for x in range(start,end,3):
            t=(x-start)/(end-start)
            slope = 1-t if start==0 else t
            y=base-155*slope**1.6 + 4*math.sin(x/25)
            h=(3+slope**2*rng.uniform(8,100))*(1.5 if base>900 else 1)
            c.line_to(x,y)
            for n in (1,.72,.46):
                c.line_to(x-h*n*.18,y-h*(1-n))
                c.line_to(x,y-h*(1-n+.54*n))
                c.line_to(x+h*n*.18,y-h*(1-n))
            c.line_to(x,y-h)
            c.line_to(x+2,y)
        c.line_to(end,base+1)
        c.line_to(start,base+1)
        c.fill()
    return surface


def icon(c, name):
    palettes = {'Store':('52cefd','3044dd'), 'Files':('69dcff','006bd9'), 'Calendar':('ffffff','e7efff'),
                'Contacts':('ffbf72','e26239'), 'Mail':('56c6ff','145de2'),
                'Editor':('31c8c1','2452b7'),'Controls':('ae86ff','5344d7')}
    c.save()
    for x,y,a,b in [(13,13,math.pi,1.5*math.pi),(39,13,1.5*math.pi,math.tau),
                    (39,39,0,.5*math.pi),(13,39,.5*math.pi,math.pi)]:
        c.arc(x,y,12,a,b)
    c.close_path()
    c.clip()
    top,bottom=palettes[name]
    gradient(c,52,[(0,top),(1,bottom)])
    c.set_line_width(3)
    c.set_line_cap(cairo.LINE_CAP_ROUND)
    c.set_line_join(cairo.LINE_JOIN_ROUND)
    def stroke(points, shade='ffffff'):
        c.set_source_rgba(*color(shade))
        for point in points:
            c.line_to(*point)
        c.stroke()
    if name=='Files':
        stroke([(10,37),(10,14),(22,14),(26,19),(42,19),(42,37),(10,37)])
        stroke([(12,23),(40,23)])
    elif name=='Store':
        stroke([(13,18),(39,18),(41,41),(11,41),(13,18)])
        c.arc(26,18,7,math.pi,math.tau)
        c.stroke()
        stroke([(26,23),(26,35),(21,30),(26,35),(31,30)])
    elif name=='Mail':
        stroke([(9,15),(43,15),(43,38),(9,38),(9,15),(26,29),(43,15)])
    elif name=='Contacts':
        disk(c,24,19,8,'ffffff')
        c.arc(24,40,12,math.pi,math.tau)
        c.fill()
        for y in [13,22,31]:
            stroke([(46,y),(51,y)])
    elif name=='Calendar':
        c.set_source_rgba(*color('f04a51'))
        c.rectangle(0,0,52,14)
        c.fill()
        c.set_source_rgba(*color('26283c'))
        c.select_font_face('Inter',0,1)
        c.set_font_size(27)
        text=str(date.today().day)
        c.move_to(26-c.text_extents(text).width/2,42)
        c.show_text(text)
    elif name=='Editor':
        for y,end in [(13,41),(21,29),(29,23),(37,20)]:
            stroke([(11,y),(end,y)])
        stroke([(31,24),(41,24)])
        stroke([(36,24),(36,40)])
        stroke([(31,40),(41,40)])
    else:
        for y,x in [(14,20),(26,34),(38,23)]:
            stroke([(10,y),(42,y)])
            disk(c,x,y,5,'ffffff')
            disk(c,x,y,2,'6657dc')
    c.restore()
