"""Lab report as a PDF with a QR code that opens the verification page."""
import io
import os

import segno
from fpdf import FPDF

SEX = {"M": "Male", "F": "Female", "O": "Other"}


def build_report_pdf(rows, summary, verify_url):
    h = rows[0]
    pdf = FPDF(format="A4")
    pdf.set_auto_page_break(True, margin=18)
    pdf.add_page()

    # Arial (Windows) can print any name; the built-in font only covers Latin text
    arial, bold = r"C:\Windows\Fonts\arial.ttf", r"C:\Windows\Fonts\arialbd.ttf"
    if os.path.exists(arial) and os.path.exists(bold):
        pdf.add_font("body", "", arial)
        pdf.add_font("body", "B", bold)
        font, clean = "body", str
    else:
        font = "Helvetica"

        def clean(v):
            return str(v).encode("latin-1", "replace").decode("latin-1")

    def line(text, size=10, style="", height=6, align="L"):
        pdf.set_font(font, style, size)
        pdf.cell(0, height, clean(text), align=align, new_x="LMARGIN", new_y="NEXT")

    line("PathoLab Diagnostics", 18, "B", 9)
    line("Pathology & Diagnostic Services - Indore", 9)
    pdf.set_draw_color(15, 118, 110)
    pdf.line(10, pdf.get_y() + 2, 200, pdf.get_y() + 2)
    pdf.ln(6)

    line(f"LAB REPORT - Order #{h['order_id']}", 12, "B", 8)
    line(f"Patient: {h['patient_name']}    Age / Sex: {h['age']} yrs / {SEX[h['gender']]}")
    line(f"Phone: {h['phone']}    Referred by: {h['doctor_name']}")
    line(f"Order date: {h['order_date'].strftime('%d %b %Y, %I:%M %p')}    Status: {h['order_status']}")
    pdf.ln(4)

    widths = (68, 28, 26, 44, 24)
    pdf.set_draw_color(200, 200, 200)

    def row(cells, style="", fill=False):
        pdf.set_font(font, style, 9)
        for w, c in zip(widths, cells):
            pdf.cell(w, 7, clean(c), border="B", fill=fill)
        pdf.ln()

    pdf.set_fill_color(241, 245, 249)
    row(("Test", "Result", "Unit", "Normal range", "Flag"), "B", True)
    category = None
    for r in rows:
        if r["category"] != category:
            category = r["category"]
            pdf.ln(1)
            line(category.upper(), 8, "B")
        result = r["result_value"] if r["result_value"] is not None else "Pending"
        row((r["test_name"], result, r["unit"], r["normal_range"], r["flag"] or ""),
            "B" if r["flag"] in ("LOW", "HIGH") else "")

    pdf.ln(4)
    line(f"Bill: Rs {summary['net_amount']:,.2f}   Paid: Rs {summary['paid']:,.2f}   "
         f"Due: Rs {summary['due']:,.2f} ({summary['payment_state']})", 9)

    if pdf.get_y() > 235:
        pdf.add_page()
    pdf.ln(8)
    qr = io.BytesIO()
    segno.make(verify_url, error="m").save(qr, kind="png", scale=6, border=2)
    qr.seek(0)
    top = pdf.get_y()
    pdf.image(qr, x=10, y=top, w=32)
    pdf.set_xy(46, top + 8)
    pdf.set_font(font, "B", 9)
    pdf.cell(0, 5, "Scan to verify this report", new_x="LEFT", new_y="NEXT")
    pdf.set_font(font, "", 8)
    pdf.cell(0, 5, clean(verify_url), link=verify_url)

    return bytes(pdf.output())
