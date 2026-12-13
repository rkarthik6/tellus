"""Specimen invoice and credit/debit note PDFs (Finance Increment 4).

A small PDF 1.4 writer with no third-party dependency: one A4 page, the standard Helvetica fonts
(WinAnsi encoding) and a diagonal "SPECIMEN" watermark. Input is the JSON document returned by
finance.fin_document_json. Amounts arrive as integer paise and are formatted with integer
arithmetic only (Indian digit grouping). Output is deterministic: the same document gives the
same bytes, so a PDF can be checksummed in tests.

Every page states that it is not a tax invoice. Statutory issuance is locked off in the database
(finance.policy_switches) until the production release blockers are closed.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone

WATERMARK = 'SPECIMEN - NOT A TAX INVOICE'
IST = timezone(timedelta(hours=5, minutes=30))
TITLES = {
    ('INVOICE', 'CUSTOMER_BOOKING'): 'Booking invoice',
    ('INVOICE', 'PLATFORM_COMMISSION'): 'Commission invoice',
    ('CREDIT_NOTE', None): 'Credit note',
    ('DEBIT_NOTE', None): 'Debit note',
}
REGIMES = {'INTRA': 'Intra-state (CGST + SGST)', 'INTER': 'Inter-state (IGST)', 'NONE': 'No GST charged'}


def money(paise: int) -> str:
    """12345678 -> '1,23,456.78' (Indian grouping). Integer arithmetic only."""
    if not isinstance(paise, int):
        raise TypeError('amounts must be integer paise')
    sign = '-' if paise < 0 else ''
    rupees, rest = divmod(abs(paise), 100)
    digits = str(rupees)
    if len(digits) > 3:
        head, tail = digits[:-3], digits[-3:]
        groups = []
        while len(head) > 2:
            groups.insert(0, head[-2:])
            head = head[:-2]
        if head:
            groups.insert(0, head)
        digits = ','.join(groups) + ',' + tail
    return f'{sign}{digits}.{rest:02d}'


def rate(bps: int | None) -> str:
    if bps is None:
        return '-'
    whole, frac = divmod(bps, 100)
    return f'{whole}%' if frac == 0 else f'{whole}.{frac:02d}'.rstrip('0') + '%'


def _date(iso: str | None) -> str:
    if not iso:
        return '-'
    return datetime.fromisoformat(iso).astimezone(IST).strftime('%d %b %Y')


def _text(value) -> str:
    s = '' if value is None else str(value)
    s = s.encode('cp1252', 'replace').decode('cp1252')
    return s.replace('\\', '\\\\').replace('(', '\\(').replace(')', '\\)').replace('\r', ' ').replace('\n', ' ')


class _Page:
    def __init__(self):
        self.ops: list[str] = []

    def text(self, x: float, y: float, s, size: float = 9, bold: bool = False, right: bool = False):
        font = 'F2' if bold else 'F1'
        if right:
            # Helvetica digits and most characters are about 0.5-0.56 em; right-align numbers by width.
            x -= _width(str(s), size, bold)
        self.ops.append(f'BT /{font} {size} Tf {x:.2f} {y:.2f} Td ({_text(s)}) Tj ET')

    def line(self, x1, y1, x2, y2, width=0.5):
        self.ops.append(f'{width} w {x1:.2f} {y1:.2f} m {x2:.2f} {y2:.2f} l S')

    def watermark(self):
        self.ops.append('q 0.85 g BT /F2 40 Tf 0.7071 0.7071 -0.7071 0.7071 90 210 Tm (' + _text(WATERMARK) + ') Tj ET Q')


# Helvetica advance widths (per 1000 em) for the characters used in amounts and labels.
_W = {c: 556 for c in '0123456789'}
_W.update({',': 278, '.': 278, '-': 333, '%': 889, ' ': 278, '/': 278, '(': 333, ')': 333})


def _width(s: str, size: float, bold: bool) -> float:
    return sum(_W.get(c, 611 if bold else 556) for c in s) * size / 1000


def render(doc: dict) -> bytes:
    """One-page PDF for a finance.fin_document_json document."""
    kind = doc.get('kind')
    dtype = doc['documentType']
    title = TITLES.get((dtype, kind if dtype == 'INVOICE' else None), 'Document')
    p = _Page()
    p.watermark()
    top = 800
    p.text(40, top, f'{title} (specimen)', 16, bold=True)
    p.text(40, top - 16, 'Not a tax invoice. Generated for development review; not valid for GST input tax credit.', 8)
    p.text(555, top, doc.get('number') or '-', 11, bold=True, right=True)
    p.text(555, top - 14, 'Date ' + _date(doc.get('issuedAt')), 9, right=True)
    p.text(555, top - 26, 'Financial year ' + (doc.get('financialYear') or '-'), 9, right=True)

    y = top - 56
    sup, rec = doc.get('supplier') or {}, doc.get('recipient') or {}
    p.text(40, y, 'Supplier', 9, bold=True)
    p.text(300, y, 'Recipient', 9, bold=True)
    for i, (left, right) in enumerate([
        (sup.get('name'), rec.get('name')),
        ('GSTIN ' + (sup.get('gstin') or 'unregistered'), 'GSTIN ' + (rec.get('gstin') or 'unregistered')),
        (sup.get('address') or '', ''),
        ('State code ' + (sup.get('stateCode') or '-'), 'State code ' + (rec.get('stateCode') or '-')),
    ]):
        p.text(40, y - 13 * (i + 1), left)
        p.text(300, y - 13 * (i + 1), right)
    y -= 13 * 5 + 6
    p.text(40, y, f"Place of supply: state code {doc.get('placeOfSupply') or '-'}   |   {REGIMES.get(doc.get('taxRegime'), '-')}"
                  f"   |   Prices {'include' if doc.get('pricingMode') == 'INCLUSIVE' else 'exclude'} GST")
    original = doc.get('original')
    if original:
        y -= 13
        p.text(40, y, f"Against invoice {original.get('number')} dated {_date(original.get('issuedAt'))}. Reason: {doc.get('reason') or '-'}")
    if doc.get('bookingId'):
        y -= 13
        p.text(40, y, f"Booking reference {doc['bookingId']}")

    y -= 22
    # Numeric columns are right-aligned 50 pt apart: room for amounts up to 99,99,999.99 at 8 pt.
    cols = [(40, 'Description', False), (225, 'SAC', False), (315, 'Taxable', True), (345, 'Rate', True),
            (400, 'CGST', True), (450, 'SGST', True), (500, 'IGST', True), (555, 'Amount', True)]
    for x, label, right in cols:
        p.text(x, y, label, 8, bold=True, right=right)
    p.line(40, y - 4, 555, y - 4)
    for line in doc.get('lines') or []:
        y -= 14
        values = [(line.get('description') or '')[:40], line.get('sacCode') or '-', money(line['taxableMinor']), rate(line.get('rateBps')),
                  money(line['cgstMinor']), money(line['sgstMinor']), money(line['igstMinor']), money(line['amountMinor'])]
        for (x, _, right), v in zip(cols, values):
            p.text(x, y, v, 8, right=right)
    p.line(40, y - 6, 555, y - 6)

    t = doc['totals']
    y -= 22
    for label, value in [('Taxable value', t['taxableMinor']), ('CGST', t['cgstMinor']), ('SGST', t['sgstMinor']),
                         ('IGST', t['igstMinor'])]:
        p.text(420, y, label, 9)
        p.text(555, y, money(value), 9, right=True)
        y -= 13
    p.line(420, y + 8, 555, y + 8)
    p.text(420, y - 4, 'Total (INR)', 10, bold=True)
    p.text(555, y - 4, money(t['totalMinor']), 10, bold=True, right=True)

    notes = doc.get('notes') or []
    if notes:
        y -= 30
        p.text(40, y, 'Credit and debit notes against this invoice', 9, bold=True)
        for n in notes:
            y -= 13
            p.text(40, y, f"{n.get('type')} {n.get('number')}  {_date(n.get('issuedAt'))}")
            p.text(555, y, money(n['amountMinor']), 9, right=True)

    p.text(40, 40, 'Amounts in Indian rupees. ' + WATERMARK + '.', 7)
    return _assemble('\n'.join(p.ops).encode('cp1252'))


def _assemble(content: bytes) -> bytes:
    objects = [
        b'<< /Type /Catalog /Pages 2 0 R >>',
        b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> >>',
        b'<< /Length ' + str(len(content)).encode() + b' >>\nstream\n' + content + b'\nendstream',
        b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>',
        b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>',
        b'<< /Title (' + _text(WATERMARK).encode('cp1252') + b') /Producer (pitchGo) >>',
    ]
    out = bytearray(b'%PDF-1.4\n%\xe2\xe3\xcf\xd3\n')
    offsets = []
    for i, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f'{i} 0 obj\n'.encode() + body + b'\nendobj\n'
    xref = len(out)
    out += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode()
    for off in offsets:
        out += f'{off:010d} 00000 n \n'.encode()
    out += f'trailer\n<< /Size {len(objects) + 1} /Root 1 0 R /Info {len(objects)} 0 R >>\nstartxref\n{xref}\n%%EOF\n'.encode()
    return bytes(out)
