<?php
declare(strict_types=1);
// The wholesale invoice and statement as A4 pages: shown at the invoice link, and turned into a PDF by the owner app.

function wsh(?string $s): string { return htmlspecialchars((string)$s, ENT_QUOTES, 'UTF-8'); }
function ws_omr($v): string { return number_format((float)$v, 3, '.', ','); }
function ws_qty($v): string { $v = (float)$v; return rtrim(rtrim(number_format($v, 3, '.', ''), '0'), '.'); }
function ws_day(?string $d): string { return $d ? date('j M Y', strtotime($d)) : '—'; }

function ws_doc_css(): string {
    return <<<CSS
@page { size: A4; margin: 0; }
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; background: #FFFFFF; }
body { font-family: 'Jost', 'Alexandria', -apple-system, 'Helvetica Neue', Arial, sans-serif; color: #2E0828; font-size: 12.5px; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
.page { width: 210mm; min-height: 297mm; margin: 0 auto; background: #FFFFFF; position: relative; display: flex; flex-direction: column; overflow: hidden; }
.ar { font-family: 'Alexandria', sans-serif; }
.head { position: relative; background: #470D43; color: #FAF3E0; padding: 34px 40px 30px; overflow: hidden; }
.head .c1, .head .c2, .head .c3 { position: absolute; border-radius: 50%; }
.head .c1 { width: 230px; height: 230px; right: -60px; top: -90px; background: #5E1A55; }
.head .c2 { width: 120px; height: 120px; right: 150px; bottom: -70px; background: #5E1A55; }
.head .c3 { width: 16px; height: 16px; right: 300px; bottom: 30px; background: #E39A2E; }
.head .row { position: relative; display: flex; justify-content: space-between; align-items: flex-start; gap: 24px; }
.mark { display: flex; align-items: center; gap: 12px; }
.berry { width: 40px; height: 40px; border-radius: 50%; background: #FAF3E0; position: relative; flex: none; }
.berry::before { content: ''; position: absolute; width: 14px; height: 14px; border-radius: 50%; background: #470D43; left: 8px; top: 13px; }
.berry::after { content: ''; position: absolute; width: 10px; height: 10px; border-radius: 50%; background: #E39A2E; right: 8px; top: 9px; }
.brand { font-weight: 700; font-size: 20px; letter-spacing: 2.5px; }
.brand-sub { font-size: 10.5px; letter-spacing: 1.5px; color: #D9BCDB; margin-top: 2px; }
.company { margin-top: 18px; font-size: 12px; line-height: 1.7; color: #F0E4EE; }
.company b { display: block; color: #FAF3E0; font-size: 15px; font-weight: 600; }
.doc { text-align: right; }
.doc .t { font-weight: 700; font-size: 34px; letter-spacing: 3px; line-height: 1; }
.doc .ta { font-family: 'Alexandria', sans-serif; font-size: 15px; color: #D9BCDB; margin-top: 6px; }
.doc .no { display: inline-block; margin-top: 16px; background: #FAF3E0; color: #470D43; font-weight: 700; font-size: 14px; padding: 6px 14px; border-radius: 999px; letter-spacing: 1px; }
.body { padding: 26px 40px 0; flex: 1; }
.meta { display: grid; grid-template-columns: repeat(4, 1fr); gap: 0; border: 1px solid #F1E6CF; border-radius: 14px; overflow: hidden; }
.meta > div { padding: 12px 14px; border-left: 1px solid #F1E6CF; }
.meta > div:first-child { border-left: none; }
.lbl { font-size: 9.5px; letter-spacing: 1.6px; text-transform: uppercase; color: #8A6A86; font-weight: 600; }
.val { font-size: 13.5px; font-weight: 600; margin-top: 4px; color: #2E0828; }
.parties { display: grid; grid-template-columns: 1.4fr 1fr; gap: 14px; margin-top: 16px; }
.box { background: #FAF3E0; border-radius: 14px; padding: 16px 18px; }
.box .name { font-size: 17px; font-weight: 600; margin-top: 6px; color: #470D43; }
.box .sub { font-size: 12px; color: #5E1A55; line-height: 1.6; margin-top: 2px; }
.state { border-radius: 14px; padding: 16px 18px; border: 1px solid #F1E6CF; display: flex; flex-direction: column; justify-content: space-between; }
.pill { display: inline-block; padding: 5px 12px; border-radius: 999px; font-weight: 700; font-size: 12px; letter-spacing: .5px; margin-top: 8px; }
.pill.paid { background: #E3F2E8; color: #1F6B3A; }
.pill.partial { background: #FCEBD3; color: #8A5310; }
.pill.unpaid { background: #FCEBD3; color: #8A5310; }
.pill.void { background: #F4DADA; color: #8E2A2A; }
.state .due { font-size: 11.5px; color: #5E1A55; margin-top: 8px; }
table.items { width: 100%; border-collapse: separate; border-spacing: 0; margin-top: 20px; }
.items th { background: #470D43; color: #FAF3E0; font-size: 9.5px; letter-spacing: 1.6px; text-transform: uppercase; font-weight: 600; text-align: left; padding: 10px 12px; }
.items th:first-child { border-radius: 10px 0 0 10px; }
.items th:last-child { border-radius: 0 10px 10px 0; text-align: right; }
.items th.n, .items td.n { text-align: right; white-space: nowrap; }
.items td { padding: 13px 12px; border-bottom: 1px solid #F1E6CF; vertical-align: top; font-size: 13px; }
.items tr:nth-child(even) td { background: #FDFAF2; }
.items .iname { font-weight: 600; color: #2E0828; }
.items .icode { font-size: 10.5px; color: #8A6A86; margin-top: 3px; letter-spacing: .5px; }
.items .num { font-variant-numeric: tabular-nums; }
.bottom { display: grid; grid-template-columns: 1fr 300px; gap: 24px; margin-top: 18px; align-items: start; }
.notes { font-size: 12px; color: #5E1A55; line-height: 1.7; white-space: pre-line; margin-top: 6px; }
.totals { border-radius: 14px; overflow: hidden; border: 1px solid #F1E6CF; }
.totals .r { display: flex; justify-content: space-between; padding: 9px 16px; font-size: 12.5px; border-bottom: 1px solid #F1E6CF; font-variant-numeric: tabular-nums; }
.totals .r span:first-child { color: #5E1A55; }
.totals .grand { background: #470D43; color: #FAF3E0; padding: 14px 16px; display: flex; justify-content: space-between; align-items: baseline; border-bottom: none; }
.totals .grand .v { font-size: 22px; font-weight: 700; letter-spacing: .5px; white-space: nowrap; }
.totals .grand .l { font-size: 10.5px; letter-spacing: 1.4px; text-transform: uppercase; color: #F0E4EE; white-space: nowrap; }
.totals .grand span:first-child { color: #F0E4EE; }
.totals .bal { background: #FCEBD3; color: #8A5310; font-weight: 700; }
.totals .bal span:first-child { color: #8A5310; }
.pay { margin-top: 24px; display: grid; grid-template-columns: 1fr 1fr; gap: 14px; }
.pay .card { border: 1px dashed #D9BCDB; border-radius: 14px; padding: 14px 18px; }
.pay .big { font-size: 17px; font-weight: 700; color: #470D43; letter-spacing: 1px; margin-top: 6px; font-variant-numeric: tabular-nums; }
.pay .small { font-size: 11.5px; color: #5E1A55; margin-top: 2px; }
.foot { margin-top: 26px; background: #FAF3E0; padding: 14px 40px; display: flex; justify-content: space-between; align-items: center; font-size: 11px; color: #5E1A55; }
.foot .thanks { font-weight: 600; color: #470D43; }
.void-mark { position: absolute; top: 42%; left: 50%; transform: translate(-50%, -50%) rotate(-24deg); font-size: 120px; font-weight: 700; letter-spacing: 12px; color: rgba(178, 58, 58, .12); pointer-events: none; }
.st th.n, .st td.n { text-align: right; }
.sum { display: grid; grid-template-columns: repeat(4, 1fr); gap: 10px; margin-top: 16px; }
.sum > div { border: 1px solid #F1E6CF; border-radius: 12px; padding: 12px 14px; }
.sum > div.hl { background: #470D43; border-color: #470D43; }
.sum > div.hl .lbl { color: #D9BCDB; }
.sum > div.hl .val { color: #FAF3E0; font-size: 17px; }
@media screen { body { background: #F0E4EE; padding: 24px 0 90px; } .page { box-shadow: 0 6px 30px rgba(71, 13, 67, .12); border-radius: 6px; } }
.printbar { position: fixed; bottom: 18px; left: 50%; transform: translateX(-50%); display: flex; gap: 8px; z-index: 5; }
.printbar button { font: 600 15px 'Alexandria', sans-serif; background: #470D43; color: #FAF3E0; border: 0; border-radius: 999px; padding: 12px 22px; cursor: pointer; box-shadow: 0 6px 20px rgba(71, 13, 67, .25); }
@media print { .printbar { display: none !important; } }
CSS;
}

function ws_doc_head(array $s, string $title, string $titleAr, string $chip): string {
    $site = trim(($s['website'] ?? '') . ' · Oman', ' ·');
    $company = '<b>' . wsh($s['company'] ?? '') . '</b>' . wsh($s['address'] ?? '')
        . (($s['cr_no'] ?? '') !== '' ? '<br>CR ' . wsh($s['cr_no']) : '') . (($s['phone'] ?? '') !== '' ? ' &nbsp;·&nbsp; ' . wsh($s['phone']) : '');
    return '<div class="head"><div class="c1"></div><div class="c2"></div><div class="c3"></div><div class="row"><div>'
        . '<div class="mark"><div class="berry"></div><div><div class="brand">' . wsh($s['brand'] ?? '') . '</div><div class="brand-sub">' . wsh($site) . '</div></div></div>'
        . '<div class="company">' . $company . '</div></div>'
        . '<div class="doc"><div class="t">' . wsh($title) . '</div><div class="ta">' . wsh($titleAr) . '</div>' . ($chip !== '' ? '<div class="no">' . wsh($chip) . '</div>' : '') . '</div>'
        . '</div></div>';
}

function ws_doc_wrap(string $title, string $inner): string {
    return '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">'
        . '<title>' . wsh($title) . '</title>'
        . '<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>'
        . '<link href="https://fonts.googleapis.com/css2?family=Alexandria:wght@400;500;600;700&family=Jost:wght@400;500;600;700&display=swap" rel="stylesheet">'
        . '<style>' . ws_doc_css() . '</style></head><body>' . $inner
        . '<div class="printbar"><button type="button" onclick="window.print()">Print / Save PDF · طباعة</button></div></body></html>';
}

function ws_pay_options(array $s): string {
    $cards = '';
    if (($s['transfer_mobile'] ?? '') !== '') $cards .= '<div class="card"><div class="lbl">Bank transfer by mobile number</div><div class="big">' . wsh($s['transfer_mobile']) . '</div><div class="small ar">تحويل بنكي برقم الجوال</div></div>';
    if (($s['bank_account'] ?? '') !== '') $cards .= '<div class="card"><div class="lbl">' . wsh($s['bank_name'] ?? 'Bank') . ' · Account number</div><div class="big">' . wsh($s['bank_account']) . '</div><div class="small ar">رقم الحساب البنكي</div></div>';
    return $cards === '' ? '' : '<div class="lbl" style="margin-top:26px">Payment options</div><div class="pay" style="margin-top:10px">' . $cards . '</div>';
}

function ws_invoice_html(array $inv, array $s): string {
    $stateText = ['paid' => 'Paid', 'partial' => 'Partially paid', 'unpaid' => 'Pending / On credit', 'void' => 'Void'][$inv['state']] ?? '';
    $stateAr = ['paid' => 'مدفوعة', 'partial' => 'مدفوعة جزئياً', 'unpaid' => 'آجل', 'void' => 'ملغية'][$inv['state']] ?? '';
    $c = $inv['customer_info'] ?? [];
    $sub = trim(implode(' · ', array_filter([$c['address'] ?? '', ($c['cr_no'] ?? '') !== '' ? 'CR ' . $c['cr_no'] : '', $c['phone'] ?? ''])));
    $rows = '';
    foreach ($inv['items'] as $x) {
        $rows .= '<tr><td><div class="iname">' . wsh($x['name']) . '</div>' . ($x['code'] !== '' ? '<div class="icode">' . wsh($x['code']) . '</div>' : '') . '</td>'
            . '<td class="n num">' . ws_qty($x['qty']) . ($x['unit'] !== '' ? ' <span style="color:#8A6A86">' . wsh($x['unit']) . '</span>' : '') . '</td>'
            . '<td class="n num">' . ws_omr($x['price']) . '</td><td class="n num" style="font-weight:600">' . ws_omr($x['line_total']) . '</td></tr>';
    }
    $tot = '';
    $fee = !empty($inv['charge_delivery']) ? (float)($inv['delivery_fee'] ?? 0) : 0.0;
    if ((float)$inv['discount'] > 0 || $fee > 0) $tot .= '<div class="r"><span>Subtotal</span><span>' . ws_omr($inv['subtotal']) . '</span></div>';
    if ((float)$inv['discount'] > 0) $tot .= '<div class="r"><span>Discount</span><span>− ' . ws_omr($inv['discount']) . '</span></div>';
    if ($fee > 0) $tot .= '<div class="r"><span>Delivery</span><span>' . ws_omr($fee) . '</span></div>';
    $tot .= '<div class="r grand"><span class="l">Invoice total</span><span class="v">OMR ' . ws_omr($inv['total']) . '</span></div>';
    if ($inv['state'] === 'partial' || ($inv['state'] === 'paid' && (float)$inv['paid'] > 0)) $tot .= '<div class="r"><span>Paid</span><span>' . ws_omr($inv['paid']) . '</span></div>';
    if (in_array($inv['state'], ['partial', 'unpaid'], true)) $tot .= '<div class="r bal"><span>Balance due</span><span>OMR ' . ws_omr($inv['due']) . '</span></div>';
    $dueLine = $inv['due_date'] ? 'Due by ' . ws_day($inv['due_date']) : '';
    $inner = '<div class="page">' . ($inv['state'] === 'void' ? '<div class="void-mark">VOID</div>' : '')
        . ws_doc_head($s, 'INVOICE', 'فاتورة', $inv['number'])
        . '<div class="body">'
        . '<div class="meta"><div><div class="lbl">Invoice number</div><div class="val">' . wsh($inv['number']) . '</div></div>'
        . '<div><div class="lbl">Date issued</div><div class="val">' . ws_day($inv['issue_date']) . '</div></div>'
        . '<div><div class="lbl">Due date</div><div class="val">' . ($inv['due_date'] ? ws_day($inv['due_date']) : 'On receipt') . '</div></div>'
        . '<div><div class="lbl">Currency</div><div class="val">OMR</div></div></div>'
        . '<div class="parties"><div class="box"><div class="lbl">Billed to · <span class="ar" style="letter-spacing:0">إلى</span></div><div class="name">' . wsh($inv['customer']) . '</div>'
        . ($sub !== '' ? '<div class="sub">' . wsh($sub) . '</div>' : '') . '</div>'
        . '<div class="state"><div><div class="lbl">Payment</div><div class="pill ' . wsh($inv['state']) . '">' . wsh($stateText) . ' · <span class="ar">' . wsh($stateAr) . '</span></div></div>'
        . ($dueLine !== '' && $inv['state'] !== 'paid' && $inv['state'] !== 'void' ? '<div class="due">' . wsh($dueLine) . '</div>' : '') . '</div></div>'
        . '<table class="items"><thead><tr><th>Item</th><th class="n">Qty</th><th class="n">Unit price</th><th class="n">Amount</th></tr></thead><tbody>' . $rows . '</tbody></table>'
        . '<div class="bottom"><div>' . ($inv['notes'] !== '' ? '<div class="lbl">Notes</div><div class="notes">' . wsh($inv['notes']) . '</div>' : '') . '</div>'
        . '<div class="totals">' . $tot . '</div></div>'
        . ws_pay_options($s)
        . '</div>'
        . '<div class="foot"><span class="thanks">' . wsh($s['footer'] ?? '') . '</span><span>' . wsh($inv['number']) . '</span></div>'
        . '</div>';
    return ws_doc_wrap($inv['number'], $inner);
}

function ws_statement_html(array $st, array $s): string {
    $c = $st['customer'];
    $period = ($st['from'] || $st['to']) ? (ws_day($st['from']) . ' – ' . ws_day($st['to'] ?: date('Y-m-d'))) : 'All time · until ' . ws_day(date('Y-m-d'));
    $method = ['cash' => 'Cash', 'bank' => 'Bank transfer', 'cheque' => 'Cheque'];
    $rows = '<tr><td class="num">' . ($st['from'] ? ws_day($st['from']) : '') . '</td><td><div class="iname">Opening balance</div></td><td class="n"></td><td class="n"></td><td class="n num" style="font-weight:600">' . ws_omr($st['opening']) . '</td></tr>';
    foreach ($st['rows'] as $r) {
        $desc = $r['kind'] === 'invoice' ? 'Invoice ' . $r['ref']
            : 'Payment · ' . ($method[$r['method'] ?? ''] ?? 'Cash') . ($r['ref'] !== '' ? ' (' . $r['ref'] . ')' : '');
        $note = $r['kind'] === 'payment' && ($r['note'] ?? '') !== '' ? '<div class="icode">' . wsh($r['note']) . '</div>' : '';
        $rows .= '<tr><td class="num">' . ws_day($r['date']) . '</td><td><div class="iname">' . wsh($desc) . '</div>' . $note . '</td>'
            . '<td class="n num">' . ($r['debit'] > 0 ? ws_omr($r['debit']) : '') . '</td><td class="n num">' . ($r['credit'] > 0 ? ws_omr($r['credit']) : '') . '</td>'
            . '<td class="n num" style="font-weight:600">' . ws_omr($r['balance']) . '</td></tr>';
    }
    $sub = trim(implode(' · ', array_filter([$c['address'] ?? '', ($c['cr_no'] ?? '') !== '' ? 'CR ' . $c['cr_no'] : '', $c['phone'] ?? ''])));
    $inner = '<div class="page">' . ws_doc_head($s, 'STATEMENT', 'كشف حساب', '')
        . '<div class="body">'
        . '<div class="parties"><div class="box"><div class="lbl">Account of · <span class="ar" style="letter-spacing:0">حساب</span></div><div class="name">' . wsh($c['name']) . '</div>'
        . ($sub !== '' ? '<div class="sub">' . wsh($sub) . '</div>' : '') . '</div>'
        . '<div class="state"><div><div class="lbl">Period</div><div class="val">' . wsh($period) . '</div></div><div class="due">Issued ' . ws_day(date('Y-m-d')) . ' · OMR</div></div></div>'
        . '<div class="sum"><div><div class="lbl">Opening</div><div class="val">' . ws_omr($st['opening']) . '</div></div>'
        . '<div><div class="lbl">Invoiced</div><div class="val">' . ws_omr($st['debit']) . '</div></div>'
        . '<div><div class="lbl">Paid</div><div class="val">' . ws_omr($st['credit']) . '</div></div>'
        . '<div class="hl"><div class="lbl">Balance due</div><div class="val">OMR ' . ws_omr($st['closing']) . '</div></div></div>'
        . '<table class="items st"><thead><tr><th>Date</th><th>Description</th><th class="n">Invoiced</th><th class="n">Paid</th><th class="n">Balance</th></tr></thead><tbody>' . $rows . '</tbody></table>'
        . ws_pay_options($s)
        . '</div>'
        . '<div class="foot"><span class="thanks">' . wsh($s['footer'] ?? '') . '</span><span>' . wsh($s['company'] ?? '') . '</span></div>'
        . '</div>';
    return ws_doc_wrap('Statement · ' . $c['name'], $inner);
}

/** A supplier's account: each month's bill (due the 1st of the next month) and each payment made to them. */
function ws_supplier_statement_html(array $st, array $s): string {
    $method = ['cash' => 'Cash', 'bank' => 'Bank transfer', 'cheque' => 'Cheque'];
    $rows = '';
    foreach ($st['rows'] as $r) {
        if ($r['kind'] === 'bill') {
            $desc = 'Bill ' . date('M Y', strtotime($r['month'] . '-01')) . '<div class="icode">' . (int)$r['count'] . ' shipments · ' . ws_qty($r['units']) . ' units · due ' . ws_day($r['due_date']) . '</div>';
            $rows .= '<tr><td class="num">' . ws_day($r['date']) . '</td><td><div class="iname">' . $desc . '</div></td><td class="n num">' . ws_omr($r['debit']) . '</td><td class="n"></td><td class="n num" style="font-weight:600">' . ws_omr($r['balance']) . '</td></tr>';
        } else {
            $desc = 'Payment · ' . ($method[$r['method']] ?? 'Bank transfer') . ' (' . date('M Y', strtotime($r['month'] . '-01')) . ')' . (($r['note'] ?? '') !== '' ? '<div class="icode">' . wsh($r['note']) . '</div>' : '');
            $rows .= '<tr><td class="num">' . ws_day($r['date']) . '</td><td><div class="iname">' . $desc . '</div></td><td class="n"></td><td class="n num">' . ws_omr($r['credit']) . '</td><td class="n num" style="font-weight:600">' . ws_omr($r['balance']) . '</td></tr>';
        }
    }
    $inner = '<div class="page">' . ws_doc_head($s, 'SUPPLIER', 'كشف حساب مورد', '')
        . '<div class="body">'
        . '<div class="parties"><div class="box"><div class="lbl">Supplier · <span class="ar" style="letter-spacing:0">المورد</span></div><div class="name">' . wsh($st['supplier'] !== '' ? $st['supplier'] : '—') . '</div></div>'
        . '<div class="state"><div><div class="lbl">Terms</div><div class="val">Each month due on the 1st of the next</div></div><div class="due">Issued ' . ws_day(date('Y-m-d')) . ' · OMR</div></div></div>'
        . '<div class="sum"><div><div class="lbl">Billed</div><div class="val">' . ws_omr($st['billed']) . '</div></div>'
        . '<div><div class="lbl">Paid</div><div class="val">' . ws_omr($st['paid']) . '</div></div>'
        . '<div></div><div class="hl"><div class="lbl">Still owed</div><div class="val">OMR ' . ws_omr($st['owed']) . '</div></div></div>'
        . '<table class="items st"><thead><tr><th>Date</th><th>Description</th><th class="n">Billed</th><th class="n">Paid</th><th class="n">Owed</th></tr></thead><tbody>' . $rows . '</tbody></table>'
        . '</div>'
        . '<div class="foot"><span class="thanks">' . wsh($s['company'] ?? '') . '</span><span>' . wsh($s['brand'] ?? '') . '</span></div>'
        . '</div>';
    return ws_doc_wrap('Supplier statement · ' . $st['supplier'], $inner);
}
