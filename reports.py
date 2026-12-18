"""Графики и PDF-отчёт о загруженности водителей, машин и востребованности направлений.

Графики строит matplotlib (PNG в памяти), PDF собирает reportlab. Шрифт DejaVu Sans
(с поддержкой кириллицы) поставляется вместе с matplotlib, отдельно его устанавливать не нужно.
"""
import io
import os
import textwrap
from datetime import datetime
from xml.sax.saxutils import escape

import matplotlib
from matplotlib.figure import Figure
from matplotlib.ticker import MaxNLocator
from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.lib.units import mm
from reportlab.lib.utils import ImageReader
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import Image, Paragraph, SimpleDocTemplate, Spacer, Table, TableStyle

ORANGE, SAND, BROWN, LINE = "#ec8a2f", "#f5c28f", "#6b4a2f", "#f3dcc6"

# ---------------------------------------------------------------- графики


def _short_name(full_name):
    """«Петров Алексей Иванович» -> «Петров А. И.»"""
    parts = full_name.split()
    return " ".join([parts[0]] + [p[0] + "." for p in parts[1:]]) if parts else full_name


def _wrap(label, width=12):
    return textwrap.fill(str(label), width)


def _finish(fig):
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=130, facecolor="white")
    return buf.getvalue()


def _prepare_axes(fig, title, ylabel, n):
    ax = fig.subplots()
    ax.set_title(title, fontsize=11, color=BROWN, pad=10)
    if ylabel:
        ax.set_ylabel(ylabel, fontsize=9, color=BROWN)
    ax.yaxis.set_major_locator(MaxNLocator(integer=True))
    ax.yaxis.grid(True, color=LINE)
    ax.set_axisbelow(True)
    for side in ("top", "right"):
        ax.spines[side].set_visible(False)
    for side in ("left", "bottom"):
        ax.spines[side].set_color(LINE)
    ax.tick_params(axis="y", labelsize=8, colors=BROWN)
    ax.tick_params(axis="x", labelsize=8 if n <= 6 else 7, colors=BROWN)
    return ax


def _empty(fig, title):
    ax = fig.subplots()
    ax.set_title(title, fontsize=11, color=BROWN)
    ax.axis("off")
    ax.text(0.5, 0.5, "Нет данных за выбранный период", ha="center", va="center",
            fontsize=10, color=BROWN)


def bar_chart(labels, values, title, ylabel):
    fig = Figure(figsize=(7.5, 3.5))
    if not labels:
        _empty(fig, title)
        return _finish(fig)
    ax = _prepare_axes(fig, title, ylabel, len(labels))
    bars = ax.bar([_wrap(l) for l in labels], values, color=ORANGE, width=0.6)
    ax.bar_label(bars, fontsize=8, color=BROWN, padding=2)
    ax.set_ylim(0, max(values + [1]) * 1.18)
    fig.tight_layout()
    return _finish(fig)


def grouped_chart(labels, series, title, ylabel):
    """series: список (название, значения, цвет)."""
    fig = Figure(figsize=(7.5, 3.8))
    if not labels:
        _empty(fig, title)
        return _finish(fig)
    ax = _prepare_axes(fig, title, ylabel, len(labels))
    n = len(series)
    width = 0.8 / n
    top = 1
    for i, (name, values, color) in enumerate(series):
        xs = [x + (i - (n - 1) / 2) * width for x in range(len(labels))]
        bars = ax.bar(xs, values, width=width * 0.92, color=color, label=name)
        ax.bar_label(bars, fmt="%g", fontsize=8, color=BROWN, padding=2)
        top = max(top, max(values + [0]))
    ax.set_xticks(range(len(labels)))
    ax.set_xticklabels([_wrap(l, 14) for l in labels])
    ax.set_ylim(0, top * 1.38)                      # запас сверху под легенду
    ax.legend(fontsize=8, frameon=False, loc="upper center", ncol=n)
    fig.tight_layout()
    return _finish(fig)


def make_charts(data):
    """Возвращает словарь {имя: PNG-байты} для трёх графиков отчёта."""
    drivers, cars, routes = data["drivers"], data["cars"], data["routes"]
    return {
        "drivers": bar_chart([_short_name(r["driver"]) for r in drivers],
                             [int(r["trips"]) for r in drivers],
                             "Загруженность водителей", "Рейсов за период"),
        "cars": bar_chart([r["plate"] for r in cars], [int(r["trips"]) for r in cars],
                          "Загруженность машин", "Рейсов за период"),
        "routes": grouped_chart(
            [r["route_name"] for r in routes],
            [("Рейсов за период", [int(r["trips"]) for r in routes], ORANGE),
             ("Пассажиров на рейс (в среднем)", [float(r["avg_passengers"]) for r in routes], SAND)],
            "Востребованность направлений", ""),
    }


# ---------------------------------------------------------------- PDF

_fonts_ready = False


def _register_fonts():
    global _fonts_ready
    if _fonts_ready:
        return
    folder = os.path.join(matplotlib.get_data_path(), "fonts", "ttf")
    pdfmetrics.registerFont(TTFont("DejaVu", os.path.join(folder, "DejaVuSans.ttf")))
    pdfmetrics.registerFont(TTFont("DejaVu-Bold", os.path.join(folder, "DejaVuSans-Bold.ttf")))
    pdfmetrics.registerFontFamily("DejaVu", normal="DejaVu", bold="DejaVu-Bold")
    _fonts_ready = True


def _styles():
    brown = colors.HexColor(BROWN)
    return {
        "title": ParagraphStyle("title", fontName="DejaVu-Bold", fontSize=16, leading=20,
                                textColor=brown, spaceAfter=4),
        "sub": ParagraphStyle("sub", fontName="DejaVu", fontSize=9, leading=12,
                              textColor=colors.HexColor("#937c68"), spaceAfter=10),
        "h2": ParagraphStyle("h2", fontName="DejaVu-Bold", fontSize=12, leading=15,
                             textColor=colors.HexColor("#d9731a"), spaceBefore=10, spaceAfter=6),
        "cell": ParagraphStyle("cell", fontName="DejaVu", fontSize=8.5, leading=11, textColor=brown),
        "head": ParagraphStyle("head", fontName="DejaVu-Bold", fontSize=8.5, leading=11,
                               textColor=colors.white),
        "muted": ParagraphStyle("muted", fontName="DejaVu", fontSize=9, leading=12,
                                textColor=colors.HexColor("#937c68")),
    }


def _table(styles, header, rows, widths):
    if not rows:
        return Paragraph("Нет данных за выбранный период", styles["muted"])
    data = [[Paragraph(escape(h), styles["head"]) for h in header]]
    data += [[Paragraph(escape(str(v)), styles["cell"]) for v in row] for row in rows]
    table = Table(data, colWidths=widths, repeatRows=1)
    table.setStyle(TableStyle([
        ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor(ORANGE)),
        ("ROWBACKGROUNDS", (0, 1), (-1, -1), [colors.white, colors.HexColor("#fff6ec")]),
        ("GRID", (0, 0), (-1, -1), 0.4, colors.HexColor(LINE)),
        ("VALIGN", (0, 0), (-1, -1), "MIDDLE"),
        ("TOPPADDING", (0, 0), (-1, -1), 4),
        ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
    ]))
    return table


def _image(png, width):
    iw, ih = ImageReader(io.BytesIO(png)).getSize()
    return Image(io.BytesIO(png), width=width, height=width * ih / iw)


def _footer(canvas, doc):
    canvas.saveState()
    canvas.setFont("DejaVu", 8)
    canvas.setFillColor(colors.HexColor("#937c68"))
    canvas.drawString(18 * mm, 10 * mm, "АИС «Междугородние перевозки маршрутным такси»")
    canvas.drawRightString(A4[0] - 18 * mm, 10 * mm, f"Стр. {doc.page}")
    canvas.restoreState()


def build_pdf(date_from, date_to, data, charts=None):
    """Собирает PDF-отчёт: таблицы и графики. Возвращает байты файла."""
    _register_fonts()
    charts = charts or make_charts(data)
    styles = _styles()
    width = A4[0] - 36 * mm
    period = f"{date_from:%d.%m.%Y} – {date_to:%d.%m.%Y}"

    buf = io.BytesIO()
    doc = SimpleDocTemplate(buf, pagesize=A4, leftMargin=18 * mm, rightMargin=18 * mm,
                            topMargin=16 * mm, bottomMargin=18 * mm,
                            title=f"Отчёт о перевозках за период {period}",
                            author="АИС «Междугородние перевозки маршрутным такси»")
    story = [
        Paragraph("Отчёт о работе перевозчика", styles["title"]),
        Paragraph(f"Период: {period}. Сформирован: {datetime.now():%d.%m.%Y %H:%M}. "
                  "Учитываются подтверждённые бронирования.", styles["sub"]),

        Paragraph("1. Загруженность водителей", styles["h2"]),
        _table(styles, ["Водитель", "Рейсов", "Пассажиров"],
               [(r["driver"], r["trips"], r["passengers"]) for r in data["drivers"]],
               [width * 0.6, width * 0.2, width * 0.2]),
        Spacer(1, 6), _image(charts["drivers"], width * 0.92),

        Paragraph("2. Загруженность машин", styles["h2"]),
        _table(styles, ["Госномер", "Машина", "Рейсов", "Пассажиров"],
               [(r["plate"], r["car"], r["trips"], r["passengers"]) for r in data["cars"]],
               [width * 0.22, width * 0.4, width * 0.18, width * 0.2]),
        Spacer(1, 6), _image(charts["cars"], width * 0.92),

        Paragraph("3. Востребованность направлений", styles["h2"]),
        _table(styles, ["Направление", "Рейсов", "Пассажиров всего", "Пассажиров на рейс (в среднем)"],
               [(r["route_name"], r["trips"], r["passengers"], r["avg_passengers"])
                for r in data["routes"]],
               [width * 0.4, width * 0.14, width * 0.2, width * 0.26]),
        Spacer(1, 6), _image(charts["routes"], width * 0.92),
    ]
    doc.build(story, onFirstPage=_footer, onLaterPages=_footer)
    return buf.getvalue()
