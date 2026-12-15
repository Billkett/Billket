"""Shared look for Billket PDFs (reportlab). Fonts: DejaVu Sans from FONT_DIR."""
import math
from reportlab.lib.pagesizes import A4
from reportlab.lib import colors
from reportlab.lib.units import mm
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfbase.pdfmetrics import registerFontFamily
from reportlab.platypus import (BaseDocTemplate, Frame, PageTemplate, Paragraph, Spacer, Table, TableStyle,
                                KeepTogether, PageBreak, NextPageTemplate)
from reportlab.graphics.shapes import Drawing, Rect, String, Line, Polygon

INK = colors.HexColor('#1B1F3B'); BRAND = colors.HexColor('#3730A3'); BRAND2 = colors.HexColor('#6366F1')
MUTED = colors.HexColor('#5B6178'); LINE = colors.HexColor('#E3E5F0'); SOFT = colors.HexColor('#F3F4FB')
TINT = colors.HexColor('#EEF0FF'); GREEN = colors.HexColor('#0F7B4F'); AMBER = colors.HexColor('#B45309')
GOLD = colors.HexColor('#C99A2E'); RED = colors.HexColor('#B42318'); WHITE = colors.white
W, H = A4
CW = W - 36*mm


def fonts(fontdir):
    pdfmetrics.registerFont(TTFont('UI', f'{fontdir}/DejaVuSans.ttf'))
    pdfmetrics.registerFont(TTFont('UIB', f'{fontdir}/DejaVuSans-Bold.ttf'))
    registerFontFamily('UI', normal='UI', bold='UIB', italic='UI', boldItalic='UIB')


st = lambda name, **kw: ParagraphStyle(name, **{'fontName': 'UI', 'textColor': INK, **kw})
H1 = st('h1', fontName='UIB', fontSize=16, leading=21, textColor=BRAND, spaceBefore=4, spaceAfter=6)
H2 = st('h2', fontName='UIB', fontSize=11.5, leading=15, spaceBefore=9, spaceAfter=3)
H3 = st('h3', fontName='UIB', fontSize=9.8, leading=13, spaceBefore=6, spaceAfter=2, textColor=BRAND)
BODY = st('b', fontSize=9.2, leading=13.5)
SMALL = st('s', fontSize=8.2, leading=11.5, textColor=MUTED)
BUL = st('bul', fontSize=9, leading=13, leftIndent=12, bulletIndent=2, spaceAfter=1.2)
CELL = st('c', fontSize=8.2, leading=11.2)
CELLB = st('cb', fontName='UIB', fontSize=8.2, leading=11.2)
MONO = st('m', fontName='UI', fontSize=7.6, leading=10.4, textColor=INK, leftIndent=6)


def make_doc(out, title, cover_title, cover_sub, cover_meta, footer_text, logo):
    def footer(c, d):
        c.saveState(); c.setStrokeColor(LINE); c.line(18*mm, 14*mm, W - 18*mm, 14*mm)
        c.setFont('UI', 7.3); c.setFillColor(MUTED)
        c.drawString(18*mm, 9.5*mm, footer_text)
        c.drawRightString(W - 18*mm, 9.5*mm, f'Page {d.page}'); c.restoreState()

    def cover(c, d):
        c.saveState()
        c.setFillColor(BRAND); c.rect(0, H - 118*mm, W, 118*mm, stroke=0, fill=1)
        c.setFillColor(BRAND2); c.circle(W - 25*mm, H - 20*mm, 48*mm, stroke=0, fill=1)
        c.setFillColor(BRAND); c.circle(W - 25*mm, H - 20*mm, 34*mm, stroke=0, fill=1)
        c.setFillColor(GOLD); c.rect(20*mm, H - 118*mm, 34*mm, 2.2*mm, stroke=0, fill=1)
        c.drawImage(logo, 20*mm, H - 40*mm, 16*mm, 16*mm, mask='auto')
        c.setFillColor(WHITE); c.setFont('UIB', 13); c.drawString(39*mm, H - 31*mm, 'Billket')
        c.setFont('UI', 9); c.drawString(39*mm, H - 36*mm, 'Smart Billing. Better Business.')
        c.setFont('UIB', 24); c.drawString(20*mm, H - 68*mm, cover_title)
        c.setFont('UI', 12); c.drawString(20*mm, H - 78*mm, cover_sub)
        c.setFont('UI', 9); c.setFillColor(colors.HexColor('#C7CAF5'))
        c.drawString(20*mm, H - 90*mm, cover_meta)
        c.restoreState()
        footer(c, d)

    doc = BaseDocTemplate(out, pagesize=A4, leftMargin=18*mm, rightMargin=18*mm, topMargin=16*mm, bottomMargin=20*mm,
                          title=title, author='Billket')
    doc.addPageTemplates([
        PageTemplate('cover', [Frame(18*mm, 20*mm, CW, H - 140*mm, id='c')], onPage=cover),
        PageTemplate('body', [Frame(18*mm, 20*mm, CW, H - 36*mm, id='b')], onPage=footer),
    ])
    return doc


def to_body(): return [NextPageTemplate('body'), PageBreak()]
def bullets(items): return [Paragraph(t, BUL, bulletText='•') for t in items]
def section(title, intro=None):
    o = [Paragraph(title, H1)]
    if intro: o.append(Paragraph(intro, SMALL))
    return o
def sub(title, items, style=H2): return KeepTogether([Paragraph(title, style)] + bullets(items))
def para(t): return Paragraph(t, BODY)
def code(lines): return KeepTogether([Paragraph(l.replace(' ', '&nbsp;').replace('<', '&lt;') if l else '&nbsp;', MONO) for l in lines])


def table(rows, widths, head=True, first_bold=True):
    data = [[Paragraph(str(c), CELLB if (head and i == 0) or (first_bold and j == 0) else CELL) for j, c in enumerate(r)]
            for i, r in enumerate(rows)]
    t = Table(data, colWidths=widths, repeatRows=1 if head else 0)
    style = [('VALIGN', (0, 0), (-1, -1), 'TOP'), ('GRID', (0, 0), (-1, -1), 0.5, LINE),
             ('TOPPADDING', (0, 0), (-1, -1), 4), ('BOTTOMPADDING', (0, 0), (-1, -1), 4), ('LEFTPADDING', (0, 0), (-1, -1), 5)]
    if head: style += [('BACKGROUND', (0, 0), (-1, 0), SOFT)]
    for i in range(1 if head else 0, len(rows)):
        if i % 2 == 0: style.append(('BACKGROUND', (0, i), (-1, i), colors.HexColor('#FAFAFD')))
    t.setStyle(TableStyle(style)); return t


def callout(text, color=BRAND):
    t = Table([[Paragraph(text, BODY)]], colWidths=[CW])
    t.setStyle(TableStyle([('BACKGROUND', (0, 0), (-1, -1), SOFT), ('LINEBEFORE', (0, 0), (0, -1), 3, color),
                           ('TOPPADDING', (0, 0), (-1, -1), 7), ('BOTTOMPADDING', (0, 0), (-1, -1), 7), ('LEFTPADDING', (0, 0), (-1, -1), 10)]))
    return t


# ---- diagrams ----
def box(d, x, y, w, h, title, lines=(), fill=SOFT, stroke=BRAND):
    d.add(Rect(x, y, w, h, rx=6, ry=6, fillColor=fill, strokeColor=stroke, strokeWidth=1))
    d.add(String(x + w / 2, y + h - 13, title, fontName='UIB', fontSize=8.2, fillColor=INK, textAnchor='middle'))
    for i, ln in enumerate(lines):
        d.add(String(x + w / 2, y + h - 24 - i * 9.5, ln, fontName='UI', fontSize=6.8, fillColor=MUTED, textAnchor='middle'))


def zone(d, x, y, w, h, label, color=BRAND2):
    d.add(Rect(x, y, w, h, rx=8, ry=8, fillColor=None, strokeColor=color, strokeWidth=0.8, strokeDashArray=[3, 2]))
    d.add(String(x + 6, y + h - 10, label, fontName='UIB', fontSize=7, fillColor=color))


def arrow(d, x1, y1, x2, y2, label=None, both=False, color=BRAND2):
    d.add(Line(x1, y1, x2, y2, strokeColor=color, strokeWidth=1.1))
    def head(xa, ya, xb, yb):
        a = math.atan2(yb - ya, xb - xa); s = 5
        d.add(Polygon([xb, yb, xb - s * math.cos(a - 0.45), yb - s * math.sin(a - 0.45),
                       xb - s * math.cos(a + 0.45), yb - s * math.sin(a + 0.45)], fillColor=color, strokeColor=color))
    head(x1, y1, x2, y2)
    if both: head(x2, y2, x1, y1)
    if label:
        d.add(String((x1 + x2) / 2 + 3, (y1 + y2) / 2 + 3, label, fontName='UI', fontSize=6.4, fillColor=MUTED))


__all__ = [n for n in dir() if not n.startswith('_')]
