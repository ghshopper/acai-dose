<?php
declare(strict_types=1);
// Wholesale (Açaí Distribution): invoices to cafés and shops that buy açaí in bulk.
// Its own tables (ws_ prefix), its own accounts and sign-in tokens: nothing here touches
// Açaí Dose or Karak Dose sales, expenses or reports. Opened from the owner app with a separate account.
require __DIR__ . '/lib.php';
require __DIR__ . '/wholesale_doc.php';

header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');

/* ---------- schema ---------- */

function ws_schema(): void {
    static $done = false;
    if ($done) return;
    $done = true;
    try { db()->query("SELECT v FROM ws_settings WHERE k = 'schema_v'")->fetch(); if (ws_setting('schema_v') === '3') return; }
    catch (Throwable $e) { /* first run: create below */ }
    $my = is_mysql();
    $id = $my ? 'INT UNSIGNED AUTO_INCREMENT PRIMARY KEY' : 'INTEGER PRIMARY KEY AUTOINCREMENT';
    $eng = $my ? ' ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci' : '';
    foreach ([
        "CREATE TABLE IF NOT EXISTS ws_settings (k VARCHAR(40) PRIMARY KEY, v TEXT NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_users (id $id, username VARCHAR(60) NOT NULL UNIQUE, pass_hash VARCHAR(255) NOT NULL,
            role VARCHAR(10) NOT NULL DEFAULT 'staff', active TINYINT NOT NULL DEFAULT 1, created_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_tokens (id $id, user_id INT NOT NULL, token_hash CHAR(64) NOT NULL UNIQUE,
            label VARCHAR(40) NOT NULL DEFAULT '', created_at DATETIME NOT NULL, last_used DATETIME NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_customers (id $id, name VARCHAR(120) NOT NULL, phone VARCHAR(30) NOT NULL DEFAULT '',
            address VARCHAR(200) NOT NULL DEFAULT '', cr_no VARCHAR(40) NOT NULL DEFAULT '', notes VARCHAR(300) NOT NULL DEFAULT '',
            opening_balance DECIMAL(12,3) NOT NULL DEFAULT 0, active TINYINT NOT NULL DEFAULT 1, created_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_products (id $id, code VARCHAR(30) NOT NULL DEFAULT '', name VARCHAR(120) NOT NULL,
            unit VARCHAR(30) NOT NULL DEFAULT '', price DECIMAL(10,3) NOT NULL DEFAULT 0, cost DECIMAL(12,3) NOT NULL DEFAULT 0,
            start_stock DECIMAL(12,3) NOT NULL DEFAULT 0, reorder_point DECIMAL(12,3) NOT NULL DEFAULT 0, active TINYINT NOT NULL DEFAULT 1,
            sort INT NOT NULL DEFAULT 0)$eng",
        "CREATE TABLE IF NOT EXISTS ws_invoices (id $id, no INT NOT NULL UNIQUE, issue_date DATE NOT NULL, due_date DATE NULL,
            customer_id INT NOT NULL, subtotal DECIMAL(12,3) NOT NULL DEFAULT 0, discount DECIMAL(12,3) NOT NULL DEFAULT 0,
            total DECIMAL(12,3) NOT NULL DEFAULT 0, notes VARCHAR(500) NOT NULL DEFAULT '', status VARCHAR(10) NOT NULL DEFAULT 'issued',
            delivery_fee DECIMAL(12,3) NOT NULL DEFAULT 0, charge_delivery TINYINT NOT NULL DEFAULT 0, delivery_status VARCHAR(12) NOT NULL DEFAULT 'pending',
            affects_stock TINYINT NOT NULL DEFAULT 1, cost DECIMAL(12,3) NOT NULL DEFAULT 0, profit DECIMAL(12,3) NOT NULL DEFAULT 0,
            token CHAR(32) NOT NULL, ref VARCHAR(30) NOT NULL DEFAULT '', created_at DATETIME NOT NULL, updated_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_invoice_items (id $id, invoice_id INT NOT NULL, product_id INT NULL, code VARCHAR(30) NOT NULL DEFAULT '',
            name VARCHAR(160) NOT NULL, unit VARCHAR(30) NOT NULL DEFAULT '', qty DECIMAL(12,3) NOT NULL, price DECIMAL(12,3) NOT NULL,
            line_total DECIMAL(12,3) NOT NULL, unit_cost DECIMAL(12,3) NOT NULL DEFAULT 0, purchase_id INT NULL, sort INT NOT NULL DEFAULT 0)$eng",
        "CREATE TABLE IF NOT EXISTS ws_purchases (id $id, no INT NOT NULL, purchase_date DATE NOT NULL, product_id INT NOT NULL,
            supplier VARCHAR(120) NOT NULL DEFAULT '', batch_month VARCHAR(7) NOT NULL DEFAULT '', supplier_ref VARCHAR(80) NOT NULL DEFAULT '',
            qty DECIMAL(12,3) NOT NULL, unit_cost DECIMAL(12,3) NOT NULL DEFAULT 0, shipping DECIMAL(12,3) NOT NULL DEFAULT 0,
            total_cost DECIMAL(14,3) NOT NULL DEFAULT 0, status VARCHAR(10) NOT NULL DEFAULT 'pending', created_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_adjustments (id $id, product_id INT NOT NULL, qty_change DECIMAL(12,3) NOT NULL,
            reason VARCHAR(200) NOT NULL DEFAULT '', adj_date DATE NOT NULL, created_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_payments (id $id, customer_id INT NOT NULL, invoice_id INT NULL, pay_date DATE NOT NULL,
            amount DECIMAL(12,3) NOT NULL, method VARCHAR(10) NOT NULL DEFAULT 'cash', note VARCHAR(200) NOT NULL DEFAULT '',
            created_at DATETIME NOT NULL)$eng",
        "CREATE TABLE IF NOT EXISTS ws_supplier_payments (id $id, supplier VARCHAR(120) NOT NULL DEFAULT '', month VARCHAR(7) NOT NULL,
            pay_date DATE NOT NULL, amount DECIMAL(12,3) NOT NULL, method VARCHAR(10) NOT NULL DEFAULT 'bank', note VARCHAR(200) NOT NULL DEFAULT '',
            created_at DATETIME NOT NULL)$eng",
        "CREATE INDEX ws_inv_cust ON ws_invoices (customer_id)",
        "CREATE INDEX ws_items_inv ON ws_invoice_items (invoice_id)",
        "CREATE INDEX ws_pay_cust ON ws_payments (customer_id)",
        "CREATE INDEX ws_items_pur ON ws_invoice_items (purchase_id)",
    ] as $sql) {
        try { db()->exec($sql); } catch (Throwable $e) { if (!str_contains($sql, 'INDEX')) throw $e; }   // an index that exists already is fine
    }
    // Starting values taken from the company's current invoice; the owner changes them in Settings
    $defaults = [
        'brand' => 'AÇAÍ DISTRIBUTION', 'company' => 'Al Somhan Integrated', 'address' => 'Oman, Muscat, Al Rusayl',
        'cr_no' => '1368076', 'phone' => '+968 9800 3031', 'website' => 'acaiee.om',
        'bank_name' => 'AHLI BANK', 'bank_account' => '1202173495300', 'transfer_mobile' => '98003031',
        'prefix' => 'INV-', 'next_no' => '1', 'due_days' => '0',
        'footer' => 'Thank you for your business — freshly delivered, always frozen.',
    ];
    foreach ($defaults as $k => $v) if (!db()->query('SELECT 1 FROM ws_settings WHERE k = ' . db()->quote($k))->fetch()) ws_set($k, $v);
    if (!(int)db()->query('SELECT COUNT(*) c FROM ws_products')->fetch()['c'])
        q('INSERT INTO ws_products (code, name, unit, price, cost, reorder_point, active, sort) VALUES (?,?,?,?,?,?,1,1)', ['AC-001', 'Açaí Puree — 5L Tub (Frozen)', '5L Tub', 19, 0, 30]);
    // v2: wholesale accounts have a role (admin = the owner, staff = the wholesale employee)
    $cols = array_map(fn($c) => $c['Field'] ?? $c['name'], db()->query($my ? 'SHOW COLUMNS FROM ws_users' : 'PRAGMA table_info(ws_users)')->fetchAll());
    if (!in_array('role', $cols, true)) { db()->exec("ALTER TABLE ws_users ADD COLUMN role VARCHAR(10) NOT NULL DEFAULT 'staff'"); db()->exec("UPDATE ws_users SET role = 'admin'"); }
    ws_set('schema_v', '3');
}


/* ---------- suppliers: one bill per supplier per batch month, due on the 1st of the next month ---------- */
function ws_sup_key(string $s): string { return mb_strtolower(trim(preg_replace('/\s+/u', ' ', $s))); }
function ws_pur_month(array $p): string { return ($p['batch_month'] ?? '') !== '' ? (string)$p['batch_month'] : substr((string)$p['purchase_date'], 0, 7); }
function ws_due_of(string $month): string { return date('Y-m-01', strtotime("$month-01 +1 month")); }
/** Every supplier bill (supplier + month): its shipments, total, paid, what's left, when it's due. */
function ws_supplier_bills(): array {
    $names = []; $products = [];
    foreach (q('SELECT id, name, unit FROM ws_products')->fetchAll() as $r) $products[(int)$r['id']] = $r;
    $bills = [];
    foreach (q('SELECT * FROM ws_purchases ORDER BY purchase_date, no')->fetchAll() as $p) {
        $k = ws_sup_key($p['supplier']); $m = ws_pur_month($p); $id = "$k|$m";
        $names[$k][trim($p['supplier'])] = ($names[$k][trim($p['supplier'])] ?? 0) + 1;
        $bills[$id] ??= ['key' => $k, 'month' => $m, 'batches' => [], 'units' => 0.0, 'total' => 0.0, 'paid' => 0.0, 'payments' => []];
        $bills[$id]['batches'][] = ['id' => (int)$p['id'], 'number' => 'PO-' . str_pad((string)$p['no'], 3, '0', STR_PAD_LEFT), 'date' => $p['purchase_date'],
            'product' => $products[(int)$p['product_id']]['name'] ?? '', 'unit' => $products[(int)$p['product_id']]['unit'] ?? '', 'qty' => (float)$p['qty'],
            'total' => money($p['total_cost']), 'status' => $p['status']];
        $bills[$id]['units'] += (float)$p['qty']; $bills[$id]['total'] += (float)$p['total_cost'];
    }
    foreach (q('SELECT * FROM ws_supplier_payments ORDER BY pay_date, id')->fetchAll() as $r) {
        $k = ws_sup_key($r['supplier']); $id = "$k|{$r['month']}";
        $names[$k][trim($r['supplier'])] = ($names[$k][trim($r['supplier'])] ?? 0);
        $bills[$id] ??= ['key' => $k, 'month' => $r['month'], 'batches' => [], 'units' => 0.0, 'total' => 0.0, 'paid' => 0.0, 'payments' => []];
        $bills[$id]['paid'] += (float)$r['amount'];
        $bills[$id]['payments'][] = ['id' => (int)$r['id'], 'date' => $r['pay_date'], 'amount' => money($r['amount']), 'method' => $r['method'], 'note' => $r['note']];
    }
    $today = date('Y-m-d'); $out = [];
    foreach ($bills as $b) {
        arsort($names[$b['key']]); $name = (string)array_key_first($names[$b['key']]);
        $due = ws_due_of($b['month']); $left = money($b['total'] - $b['paid']);
        $out[] = ['supplier' => $name, 'key' => $b['key'], 'month' => $b['month'], 'batches' => $b['batches'], 'count' => count($b['batches']), 'units' => round($b['units'], 3),
                  'total' => money($b['total']), 'paid' => money($b['paid']), 'due' => $left, 'due_date' => $due,
                  'state' => $left <= 0.0005 ? 'paid' : ($due < $today ? 'overdue' : ($due <= date('Y-m-d', strtotime('+7 days')) ? 'soon' : 'open')),
                  'payments' => $b['payments']];
    }
    usort($out, fn($a, $b) => [$b['month'], $a['supplier']] <=> [$a['month'], $b['supplier']]);
    return $out;
}

function ws_setting(string $k, string $d = ''): string { $r = q('SELECT v FROM ws_settings WHERE k = ?', [$k])->fetch(); return $r ? (string)$r['v'] : $d; }
function ws_set(string $k, string $v): void {
    if (q('SELECT 1 FROM ws_settings WHERE k = ?', [$k])->fetch()) q('UPDATE ws_settings SET v = ? WHERE k = ?', [$v, $k]);
    else q('INSERT INTO ws_settings (k, v) VALUES (?, ?)', [$k, $v]);
}
const WS_SETTING_KEYS = ['brand', 'company', 'address', 'cr_no', 'phone', 'website', 'bank_name', 'bank_account', 'transfer_mobile', 'prefix', 'next_no', 'due_days', 'footer'];
function ws_settings_all(): array { $o = []; foreach (WS_SETTING_KEYS as $k) $o[$k] = ws_setting($k); return $o; }

/* ---------- sign-in (separate from the shops: X-WS-Token) ---------- */

function ws_token_in(): string {
    $t = $_SERVER['HTTP_X_WS_TOKEN'] ?? '';
    return preg_match('/^[A-Za-z0-9_-]{32,128}$/', $t) ? $t : '';
}
function ws_issue(int $uid, string $label): string {
    $t = rtrim(strtr(base64_encode(random_bytes(32)), '+/', '-_'), '=');
    q('INSERT INTO ws_tokens (user_id, token_hash, label, created_at, last_used) VALUES (?,?,?,?,?)', [$uid, hash('sha256', $t), mb_substr($label, 0, 40), now(), now()]);
    return $t;
}
function ws_user(): array {
    $t = ws_token_in();
    if ($t === '') fail('login_required', 401);
    $u = q('SELECT u.id, u.username, u.role, u.active, t.id tid, t.last_used FROM ws_tokens t JOIN ws_users u ON u.id = t.user_id WHERE t.token_hash = ?', [hash('sha256', $t)])->fetch();
    if (!$u || !(int)$u['active']) fail('login_required', 401);
    if (!$u['last_used'] || strtotime((string)$u['last_used']) < time() - 3600) q('UPDATE ws_tokens SET last_used = ? WHERE id = ?', [now(), (int)$u['tid']]);
    return ['id' => (int)$u['id'], 'username' => $u['username'], 'role' => $u['role'] === 'admin' ? 'admin' : 'staff'];
}
function ws_admin(): array { $u = ws_user(); if ($u['role'] !== 'admin') fail('forbidden', 403); return $u; }
function ws_user_row(array $u): array { return ['id' => (int)$u['id'], 'username' => $u['username'], 'role' => $u['role'] === 'admin' ? 'admin' : 'staff', 'active' => (int)$u['active'] === 1, 'created_at' => $u['created_at']]; }
/** The Açaí Dose owner (their own app token in X-Auth-Token): may create or reset the wholesale account. */
function shop_owner(): void {
    $u = user();
    if (!$u || $u['role'] !== 'owner') fail('forbidden', 403);
}

/* ---------- helpers ---------- */

function ws_date($d, bool $allowEmpty = false): ?string {
    $d = (string)$d;
    if ($d === '' && $allowEmpty) return null;
    if (!preg_match('/^\d{4}-\d{2}-\d{2}$/', $d) || !strtotime($d)) fail('bad_date');
    return $d;
}
function ws_invoice_no(int $no): string { return ws_setting('prefix', 'INV-') . $no; }
/** The number printed on an invoice: its own (imported from the old system, e.g. AD-202608-0238) or prefix + number. */
function ws_num(array $r): string { return ($r['ref'] ?? '') !== '' ? (string)$r['ref'] : ws_invoice_no((int)$r['no']); }

/** Paid so far on each invoice (payments tied to it). */
function ws_paid_map(array $ids): array {
    if (!$ids) return [];
    $ph = implode(',', array_fill(0, count($ids), '?'));
    $m = [];
    foreach (q("SELECT invoice_id, SUM(amount) s FROM ws_payments WHERE invoice_id IN ($ph) GROUP BY invoice_id", $ids)->fetchAll() as $r) $m[(int)$r['invoice_id']] = money($r['s']);
    return $m;
}
function ws_state(float $total, float $paid, string $status): string {
    if ($status === 'void') return 'void';
    if ($paid + 0.0005 >= $total) return 'paid';
    return $paid > 0 ? 'partial' : 'unpaid';
}
function ws_invoice_row(array $r, array $paid): array {
    $p = $paid[(int)$r['id']] ?? 0.0; $t = money($r['total']);
    return ['id' => (int)$r['id'], 'no' => (int)$r['no'], 'number' => ws_num($r), 'issue_date' => $r['issue_date'], 'due_date' => $r['due_date'],
            'customer_id' => (int)$r['customer_id'], 'customer' => $r['customer'] ?? '', 'subtotal' => money($r['subtotal']), 'discount' => money($r['discount']),
            'total' => $t, 'paid' => $p, 'due' => $r['status'] === 'void' ? 0 : money(max(0, $t - $p)), 'state' => ws_state($t, $p, (string)$r['status']),
            'notes' => $r['notes'], 'status' => $r['status'], 'delivery_fee' => money($r['delivery_fee'] ?? 0), 'charge_delivery' => (int)($r['charge_delivery'] ?? 0) === 1,
            'delivery_status' => $r['delivery_status'] ?? 'pending', 'affects_stock' => (int)($r['affects_stock'] ?? 1) === 1,
            'cost' => money($r['cost'] ?? 0), 'profit' => money($r['profit'] ?? 0)];
}
/** What a customer owes: opening balance + invoices (not void) − payments. */
function ws_balances(): array {
    $b = [];
    foreach (q('SELECT id, opening_balance FROM ws_customers')->fetchAll() as $c) $b[(int)$c['id']] = money($c['opening_balance']);
    foreach (q("SELECT customer_id, SUM(total) s FROM ws_invoices WHERE status <> 'void' GROUP BY customer_id")->fetchAll() as $r) $b[(int)$r['customer_id']] = money(($b[(int)$r['customer_id']] ?? 0) + $r['s']);
    foreach (q('SELECT customer_id, SUM(amount) s FROM ws_payments GROUP BY customer_id')->fetchAll() as $r) $b[(int)$r['customer_id']] = money(($b[(int)$r['customer_id']] ?? 0) - $r['s']);
    return $b;
}
function ws_load_invoice(int $id): array {
    $r = q('SELECT i.*, c.name customer FROM ws_invoices i JOIN ws_customers c ON c.id = i.customer_id WHERE i.id = ?', [$id])->fetch();
    if (!$r) fail('not_found', 404);
    $inv = ws_invoice_row($r, ws_paid_map([$id]));
    $inv['token'] = $r['token'];
    $inv['items'] = array_map(fn($x) => ['id' => (int)$x['id'], 'product_id' => $x['product_id'] === null ? null : (int)$x['product_id'], 'code' => $x['code'], 'name' => $x['name'],
        'unit' => $x['unit'], 'qty' => (float)$x['qty'], 'price' => money($x['price']), 'line_total' => money($x['line_total']),
        'unit_cost' => money($x['unit_cost']), 'purchase_id' => $x['purchase_id'] === null ? null : (int)$x['purchase_id']],
        q('SELECT * FROM ws_invoice_items WHERE invoice_id = ? ORDER BY sort, id', [$id])->fetchAll());
    $inv['payments'] = array_map('ws_payment_row', q('SELECT * FROM ws_payments WHERE invoice_id = ? ORDER BY pay_date, id', [$id])->fetchAll());
    $c = q('SELECT * FROM ws_customers WHERE id = ?', [(int)$r['customer_id']])->fetch();
    $inv['customer_info'] = ws_customer_row($c, ws_balances()[(int)$c['id']] ?? 0.0);
    return $inv;
}
function ws_payment_row(array $p): array {
    return ['id' => (int)$p['id'], 'customer_id' => (int)$p['customer_id'], 'invoice_id' => $p['invoice_id'] === null ? null : (int)$p['invoice_id'],
            'pay_date' => $p['pay_date'], 'amount' => money($p['amount']), 'method' => $p['method'], 'note' => $p['note']];
}
function ws_customer_row(array $c, float $balance): array {
    return ['id' => (int)$c['id'], 'name' => $c['name'], 'phone' => $c['phone'], 'address' => $c['address'], 'cr_no' => $c['cr_no'], 'notes' => $c['notes'],
            'opening_balance' => money($c['opening_balance']), 'active' => (int)$c['active'] === 1, 'balance' => money($balance)];
}
/** A customer's account in date order: opening balance, invoices (owed) and payments (paid), with a running balance. */
function ws_statement(int $cid, ?string $from, ?string $to): array {
    $c = q('SELECT * FROM ws_customers WHERE id = ?', [$cid])->fetch();
    if (!$c) fail('not_found', 404);
    $rows = [];
    foreach (q("SELECT id, no, ref, issue_date d, total FROM ws_invoices WHERE customer_id = ? AND status <> 'void'", [$cid])->fetchAll() as $i)
        $rows[] = ['date' => $i['d'], 'kind' => 'invoice', 'ref' => ws_num($i), 'invoice_id' => (int)$i['id'], 'debit' => money($i['total']), 'credit' => 0.0, 'k' => 0, 'id' => (int)$i['id']];
    foreach (q('SELECT p.*, i.no, i.ref FROM ws_payments p LEFT JOIN ws_invoices i ON i.id = p.invoice_id WHERE p.customer_id = ?', [$cid])->fetchAll() as $p)
        $rows[] = ['date' => $p['pay_date'], 'kind' => 'payment', 'ref' => $p['no'] !== null ? ws_num($p) : '', 'method' => $p['method'], 'note' => $p['note'],
                   'payment_id' => (int)$p['id'], 'debit' => 0.0, 'credit' => money($p['amount']), 'k' => 1, 'id' => (int)$p['id']];
    usort($rows, fn($a, $b) => [$a['date'], $a['k'], $a['id']] <=> [$b['date'], $b['k'], $b['id']]);
    $opening = money($c['opening_balance']); $bal = $opening; $out = [];
    foreach ($rows as $r) {
        if ($from && $r['date'] < $from) { $opening = money($opening + $r['debit'] - $r['credit']); $bal = $opening; continue; }
        if ($to && $r['date'] > $to) continue;
        $bal = money($bal + $r['debit'] - $r['credit']);
        unset($r['k'], $r['id']); $r['balance'] = $bal; $out[] = $r;
    }
    return ['customer' => ws_customer_row($c, ws_balances()[$cid] ?? 0.0), 'from' => $from, 'to' => $to, 'opening' => $opening,
            'debit' => money(array_sum(array_column($out, 'debit'))), 'credit' => money(array_sum(array_column($out, 'credit'))), 'closing' => $bal, 'rows' => $out];
}


/* ---------- stock and shipments ---------- */

/** On hand per product: opening stock + received shipments − sold on invoices that move stock (not void) + adjustments. */
function ws_stock_map(): array {
    $m = [];
    foreach (q('SELECT id, start_stock FROM ws_products')->fetchAll() as $p) $m[(int)$p['id']] = (float)$p['start_stock'];
    foreach (q("SELECT product_id, SUM(qty) s FROM ws_purchases WHERE status = 'received' GROUP BY product_id")->fetchAll() as $r) $m[(int)$r['product_id']] = ($m[(int)$r['product_id']] ?? 0) + (float)$r['s'];
    foreach (q("SELECT it.product_id, SUM(it.qty) s FROM ws_invoice_items it JOIN ws_invoices i ON i.id = it.invoice_id WHERE i.status <> 'void' AND i.affects_stock = 1 AND it.product_id IS NOT NULL GROUP BY it.product_id")->fetchAll() as $r) $m[(int)$r['product_id']] = ($m[(int)$r['product_id']] ?? 0) - (float)$r['s'];
    foreach (q('SELECT product_id, SUM(qty_change) s FROM ws_adjustments GROUP BY product_id')->fetchAll() as $r) $m[(int)$r['product_id']] = ($m[(int)$r['product_id']] ?? 0) + (float)$r['s'];
    return array_map(fn($v) => round($v, 3), $m);
}
function ws_product_row(array $p, array $stock): array {
    $st = $stock[(int)$p['id']] ?? 0.0;
    return ['id' => (int)$p['id'], 'code' => $p['code'], 'name' => $p['name'], 'unit' => $p['unit'], 'price' => money($p['price']), 'cost' => money($p['cost']),
            'start_stock' => (float)$p['start_stock'], 'reorder_point' => (float)$p['reorder_point'], 'active' => (int)$p['active'] === 1,
            'stock' => $st, 'low' => (int)$p['active'] === 1 && $st <= (float)$p['reorder_point']];
}
/** Sold from each shipment (lines tied to it, on invoices that aren't void), optionally leaving one invoice out (when it's being changed). */
function ws_batch_sold(?int $exceptInvoice = null): array {
    $m = [];
    $sql = "SELECT it.purchase_id, SUM(it.qty) s FROM ws_invoice_items it JOIN ws_invoices i ON i.id = it.invoice_id WHERE i.status <> 'void' AND it.purchase_id IS NOT NULL" . ($exceptInvoice ? ' AND i.id <> ?' : '') . ' GROUP BY it.purchase_id';
    foreach (q($sql, $exceptInvoice ? [$exceptInvoice] : [])->fetchAll() as $r) $m[(int)$r['purchase_id']] = (float)$r['s'];
    return $m;
}
const WS_PURCHASE_STATES = ['pending', 'transit', 'received'];
function ws_purchase_row(array $p, array $sold, array $names): array {
    $s = round($sold[(int)$p['id']] ?? 0, 3); $qty = (float)$p['qty'];
    return ['id' => (int)$p['id'], 'no' => (int)$p['no'], 'number' => 'PO-' . str_pad((string)$p['no'], 3, '0', STR_PAD_LEFT), 'purchase_date' => $p['purchase_date'],
            'product_id' => (int)$p['product_id'], 'product' => $names[(int)$p['product_id']] ?? '', 'supplier' => $p['supplier'], 'batch_month' => $p['batch_month'],
            'supplier_ref' => $p['supplier_ref'], 'qty' => $qty, 'unit_cost' => money($p['unit_cost']), 'shipping' => money($p['shipping']), 'total_cost' => money($p['total_cost']),
            'landed_cost' => $qty > 0 ? round((float)$p['total_cost'] / $qty, 3) : 0.0, 'status' => $p['status'], 'sold' => $s, 'remaining' => round($qty - $s, 3)];
}
function ws_pending_payments(): array {
    $rows = q("SELECT i.*, c.name customer FROM ws_invoices i JOIN ws_customers c ON c.id = i.customer_id WHERE i.status <> 'void' ORDER BY i.issue_date, i.id")->fetchAll();
    $paid = ws_paid_map(array_map(fn($r) => (int)$r['id'], $rows));
    $today = strtotime(date('Y-m-d')); $g = [];
    foreach ($rows as $r) {
        $due = money((float)$r['total'] - ($paid[(int)$r['id']] ?? 0));
        if ($due <= 0.0005) continue;
        $cid = (int)$r['customer_id'];
        $g[$cid] ??= ['customer_id' => $cid, 'name' => $r['customer'], 'due' => 0.0, 'count' => 0, 'oldest' => $r['issue_date']];
        $g[$cid]['due'] = money($g[$cid]['due'] + $due); $g[$cid]['count']++;
    }
    foreach ($g as &$x) $x['days'] = max(0, (int)floor(($today - strtotime($x['oldest'])) / 86400));
    unset($x);
    $g = array_values($g);
    usort($g, fn($a, $b) => [$b['days'], $b['due']] <=> [$a['days'], $a['due']]);
    return $g;
}

/* ---------- requests ---------- */

$a = $_GET['a'] ?? '';
$method = $_SERVER['REQUEST_METHOD'];
if ($method === 'POST' && stripos($_SERVER['CONTENT_TYPE'] ?? '', 'application/json') !== 0) fail('bad_request');
$in = $method === 'POST' ? body() : [];
$post = fn() => $method === 'POST' || fail('method', 405);

try { ws_schema(); } catch (Throwable $e) { error_log('ws schema: ' . $e->getMessage()); fail('server_error', 500); }

try {
switch ($a) {

case 'view':   // public: the invoice page by its secret link (what the customer opens)
    $r = preg_match('/^[a-f0-9]{32}$/', (string)($_GET['t'] ?? '')) ? q('SELECT id FROM ws_invoices WHERE token = ?', [$_GET['t']])->fetch() : null;
    header('Content-Type: text/html; charset=utf-8');
    if (!$r) { http_response_code(404); echo 'Not found'; exit; }
    echo ws_invoice_html(ws_load_invoice((int)$r['id']), ws_settings_all()); exit;

case 'status':   // public: is there a wholesale account yet (the app shows "create" or "sign in")
    out(['has_account' => (int)q('SELECT COUNT(*) c FROM ws_users')->fetch()['c'] > 0]);

case 'owner_enter':   // the Açaí Dose owner (signed in to the shop) opens wholesale without a second password, as its admin
    $post(); shop_owner();
    $a = q("SELECT * FROM ws_users WHERE role = 'admin' AND active = 1 ORDER BY id LIMIT 1")->fetch();
    if (!$a) {
        $name = q("SELECT 1 FROM ws_users WHERE username = 'owner'")->fetch() ? 'owner' . random_int(100, 999) : 'owner';
        q('INSERT INTO ws_users (username, pass_hash, role, active, created_at) VALUES (?,?,?,1,?)', [$name, password_hash(bin2hex(random_bytes(16)), PASSWORD_DEFAULT), 'admin', now()]);
        $a = q('SELECT * FROM ws_users WHERE id = ?', [(int)db()->lastInsertId()])->fetch();
    }
    out(['username' => $a['username'], 'role' => 'admin', 'token' => ws_issue((int)$a['id'], clean((string)($in['app'] ?? 'owner'), 40))]);

case 'users':   // admin: the wholesale accounts (the owner and the employees)
    $me = ws_admin();
    out(['me' => $me['id'], 'users' => array_map('ws_user_row', q('SELECT * FROM ws_users ORDER BY role, username')->fetchAll())]);

case 'user_save':   // admin: add an employee (username + password) or change one (new password optional, turn off/on)
    $post(); $me = ws_admin();
    $un = clean($in['username'] ?? '', 60); $pw = (string)($in['password'] ?? '');
    if (!preg_match('/^[A-Za-z0-9_.-]{3,60}$/', $un)) fail('bad_username');
    $role = ($in['role'] ?? '') === 'admin' ? 'admin' : 'staff';
    $active = !isset($in['active']) || !empty($in['active']) ? 1 : 0;
    $taken = q('SELECT id FROM ws_users WHERE username = ?', [$un])->fetch();
    if ($id = (int)($in['id'] ?? 0)) {
        if (!q('SELECT 1 FROM ws_users WHERE id = ?', [$id])->fetch()) fail('not_found', 404);
        if ($taken && (int)$taken['id'] !== $id) fail('username_taken');
        if ($id === $me['id'] && ($role !== 'admin' || !$active)) fail('cannot_change_self');
        if ($pw !== '' && strlen($pw) < 6) fail('short_password');
        q('UPDATE ws_users SET username = ?, role = ?, active = ? WHERE id = ?', [$un, $role, $active, $id]);
        if ($pw !== '') { q('UPDATE ws_users SET pass_hash = ? WHERE id = ?', [password_hash($pw, PASSWORD_DEFAULT), $id]); q('DELETE FROM ws_tokens WHERE user_id = ?', [$id]); }
        if (!$active) q('DELETE FROM ws_tokens WHERE user_id = ?', [$id]);
    } else {
        if ($taken) fail('username_taken');
        if (strlen($pw) < 6) fail('short_password');
        q('INSERT INTO ws_users (username, pass_hash, role, active, created_at) VALUES (?,?,?,?,?)', [$un, password_hash($pw, PASSWORD_DEFAULT), $role, $active, now()]);
        $id = (int)db()->lastInsertId();
    }
    out(['ok' => true, 'id' => $id]);

case 'user_delete':
    $post(); $me = ws_admin();
    $id = (int)($in['id'] ?? 0);
    if ($id === $me['id']) fail('cannot_change_self');
    q('DELETE FROM ws_tokens WHERE user_id = ?', [$id]); q('DELETE FROM ws_users WHERE id = ?', [$id]);
    out(['ok' => true]);

case 'login':
    $post();
    rate_limit('ws_login', 10, 900);
    $u = q('SELECT * FROM ws_users WHERE username = ? AND active = 1', [clean($in['username'] ?? '', 60)])->fetch();
    if (!$u || !password_verify((string)($in['password'] ?? ''), $u['pass_hash'])) fail('bad_login', 401);
    out(['username' => $u['username'], 'role' => $u['role'] === 'admin' ? 'admin' : 'staff', 'token' => ws_issue((int)$u['id'], clean((string)($in['app'] ?? 'app'), 40))]);

case 'logout':
    $post();
    if (($t = ws_token_in()) !== '') q('DELETE FROM ws_tokens WHERE token_hash = ?', [hash('sha256', $t)]);
    out(['ok' => true]);

case 'me':
    $u = ws_user(); out(['username' => $u['username'], 'role' => $u['role']]);

case 'dashboard':   // the home screen: what customers owe, this month, profit, stock, latest invoices
    $me = ws_user();
    $month = date('Y-m'); $first = "$month-01"; $last = date('Y-m-t');
    $bal = ws_balances();
    $inv = q("SELECT COUNT(*) n, COALESCE(SUM(total),0) s, COALESCE(SUM(profit),0) p FROM ws_invoices WHERE status <> 'void' AND issue_date BETWEEN ? AND ?", [$first, $last])->fetch();
    $col = q('SELECT COALESCE(SUM(amount),0) s FROM ws_payments WHERE pay_date BETWEEN ? AND ?', [$first, $last])->fetch();
    $recent = q("SELECT i.*, c.name customer FROM ws_invoices i JOIN ws_customers c ON c.id = i.customer_id ORDER BY i.issue_date DESC, i.no DESC LIMIT 8")->fetchAll();
    $paid = ws_paid_map(array_map(fn($r) => (int)$r['id'], $recent));
    $overdue = 0;
    $open = q("SELECT i.id, i.total, i.due_date FROM ws_invoices i WHERE status <> 'void' AND due_date IS NOT NULL AND due_date < ?", [date('Y-m-d')])->fetchAll();
    $pm = ws_paid_map(array_map(fn($r) => (int)$r['id'], $open));
    foreach ($open as $o) if (($pm[(int)$o['id']] ?? 0) + 0.0005 < (float)$o['total']) $overdue++;
    // Last 12 months: invoiced, profit, collected
    $from12 = date('Y-m-01', strtotime('-11 months', strtotime($first)));
    $months = [];
    for ($t = strtotime($from12); $t <= strtotime($first); $t = strtotime('+1 month', $t)) $months[date('Y-m', $t)] = ['month' => date('Y-m', $t), 'invoiced' => 0.0, 'profit' => 0.0, 'collected' => 0.0];
    foreach (q("SELECT issue_date d, total, profit FROM ws_invoices WHERE status <> 'void' AND issue_date >= ?", [$from12])->fetchAll() as $r) {
        $k = substr($r['d'], 0, 7); if (!isset($months[$k])) continue;
        $months[$k]['invoiced'] = money($months[$k]['invoiced'] + $r['total']); $months[$k]['profit'] = money($months[$k]['profit'] + $r['profit']);
    }
    foreach (q('SELECT pay_date d, amount FROM ws_payments WHERE pay_date >= ?', [$from12])->fetchAll() as $r) {
        $k = substr($r['d'], 0, 7); if (isset($months[$k])) $months[$k]['collected'] = money($months[$k]['collected'] + $r['amount']);
    }
    $stock = ws_stock_map();
    $low = [];
    foreach (q('SELECT * FROM ws_products WHERE active = 1 ORDER BY sort, id')->fetchAll() as $p) { $row = ws_product_row($p, $stock); if ($row['low']) $low[] = $row; }
    $pending = ws_pending_payments();
    $sb = array_values(array_filter(ws_supplier_bills(), fn($b) => $b['due'] > 0.0005 && in_array($b['state'], ['overdue', 'soon'], true)));
    $supplierDue = $sb ? ['amount' => money(array_sum(array_map(fn($b) => $b['due'], $sb))), 'date' => min(array_map(fn($b) => $b['due_date'], $sb)),
                          'overdue' => (bool)array_filter($sb, fn($b) => $b['state'] === 'overdue'), 'count' => count($sb)] : null;
    out(['me' => $me, 'supplier_due' => $supplierDue, 'receivable' => money(array_sum(array_filter($bal, fn($b) => $b > 0))), 'month_invoiced' => money($inv['s']), 'month_count' => (int)$inv['n'],
         'month_profit' => money($inv['p']), 'month_collected' => money($col['s']), 'overdue' => $overdue, 'pending' => array_slice($pending, 0, 8),
         'low_stock' => $low, 'months' => array_values($months),
         'recent' => array_map(fn($r) => ws_invoice_row($r, $paid), $recent), 'next_number' => ws_invoice_no((int)ws_setting('next_no', '1'))]);

case 'pending':   // every customer with money still owed, oldest first
    ws_user(); out(['pending' => ws_pending_payments()]);

/* customers */

case 'customers':
    ws_user();
    $bal = ws_balances();
    out(['customers' => array_map(fn($c) => ws_customer_row($c, $bal[(int)$c['id']] ?? 0.0), q('SELECT * FROM ws_customers ORDER BY active DESC, name')->fetchAll())]);

case 'customer_save':   // add (no id) or change a customer
    $post(); ws_user();
    $name = clean($in['name'] ?? '', 120);
    if ($name === '') fail('bad_name');
    $f = [$name, clean($in['phone'] ?? '', 30), clean($in['address'] ?? '', 200), clean($in['cr_no'] ?? '', 40), clean($in['notes'] ?? '', 300),
          money($in['opening_balance'] ?? 0), !isset($in['active']) || !empty($in['active']) ? 1 : 0];
    if ($id = (int)($in['id'] ?? 0)) {
        if (!q('SELECT 1 FROM ws_customers WHERE id = ?', [$id])->fetch()) fail('not_found', 404);
        q('UPDATE ws_customers SET name = ?, phone = ?, address = ?, cr_no = ?, notes = ?, opening_balance = ?, active = ? WHERE id = ?', [...$f, $id]);
    } else {
        q('INSERT INTO ws_customers (name, phone, address, cr_no, notes, opening_balance, active, created_at) VALUES (?,?,?,?,?,?,?,?)', [...$f, now()]);
        $id = (int)db()->lastInsertId();
    }
    out(['ok' => true, 'id' => $id]);

case 'customer_delete':   // only a customer with no invoices or payments; otherwise turn them off
    $post(); ws_user();
    $id = (int)($in['id'] ?? 0);
    if (q('SELECT 1 FROM ws_invoices WHERE customer_id = ? LIMIT 1', [$id])->fetch() || q('SELECT 1 FROM ws_payments WHERE customer_id = ? LIMIT 1', [$id])->fetch()) fail('customer_used');
    q('DELETE FROM ws_customers WHERE id = ?', [$id]); out(['ok' => true]);

case 'supplier_bills':   // a month's bill per supplier (default: the newest month), plus what's still owed overall
    ws_user();
    $all = ws_supplier_bills();
    $months = array_values(array_unique(array_map(fn($b) => $b['month'], $all)));
    $month = preg_match('/^\d{4}-\d{2}$/', (string)($_GET['month'] ?? '')) ? $_GET['month'] : ($months[0] ?? date('Y-m'));
    $bills = array_values(array_filter($all, fn($b) => $b['month'] === $month));
    $open = array_values(array_filter($all, fn($b) => $b['due'] > 0.0005));
    $sum = fn($l, $f) => money(array_sum(array_map(fn($b) => $b[$f], $l)));
    $sups = []; foreach ($all as $b) $sups[$b['key']] = $b['supplier'];
    out(['month' => $month, 'months' => $months, 'bills' => $bills, 'due_date' => ws_due_of($month),
         'month_total' => $sum($bills, 'total'), 'month_paid' => $sum($bills, 'paid'), 'month_due' => $sum($bills, 'due'),
         'month_units' => round(array_sum(array_map(fn($b) => $b['units'], $bills)), 3), 'month_count' => array_sum(array_map(fn($b) => $b['count'], $bills)),
         'owed' => $sum($open, 'due'), 'open' => array_map(fn($b) => ['supplier' => $b['supplier'], 'month' => $b['month'], 'due' => $b['due'], 'due_date' => $b['due_date'], 'state' => $b['state']], $open),
         'suppliers' => array_values(array_filter(array_unique(array_values($sups)), fn($n) => $n !== ''))]);

case 'supplier_pay':   // money paid to a supplier for one month's bill
    $post(); ws_user();
    $a = round((float)($in['amount'] ?? 0), 3); if ($a <= 0) fail('bad_amount');
    $m = (string)($in['month'] ?? ''); if (!preg_match('/^\d{4}-\d{2}$/', $m)) fail('bad_date');
    $method = in_array($in['method'] ?? '', ['cash', 'bank', 'cheque'], true) ? $in['method'] : 'bank';
    q('INSERT INTO ws_supplier_payments (supplier, month, pay_date, amount, method, note, created_at) VALUES (?,?,?,?,?,?,?)',
      [clean($in['supplier'] ?? '', 120), $m, ws_date($in['pay_date'] ?? date('Y-m-d')), $a, $method, clean($in['note'] ?? '', 200), now()]);
    out(['ok' => true]);

case 'supplier_pay_delete':
    $post(); ws_user();
    q('DELETE FROM ws_supplier_payments WHERE id = ?', [(int)($in['id'] ?? 0)]); out(['ok' => true]);

case 'supplier_rename':   // one name for a supplier written several ways (shipments and payments move with it)
    $post(); ws_admin();
    $from = ws_sup_key((string)($in['from'] ?? '')); $to = clean($in['to'] ?? '', 120);
    if ($to === '') fail('bad_name');
    foreach (q('SELECT id, supplier FROM ws_purchases')->fetchAll() as $r) if (ws_sup_key($r['supplier']) === $from) q('UPDATE ws_purchases SET supplier = ? WHERE id = ?', [$to, $r['id']]);
    foreach (q('SELECT id, supplier FROM ws_supplier_payments')->fetchAll() as $r) if (ws_sup_key($r['supplier']) === $from) q('UPDATE ws_supplier_payments SET supplier = ? WHERE id = ?', [$to, $r['id']]);
    out(['ok' => true]);

case 'supplier_statement':   // one supplier: each month's bill and each payment, with what's owed after each (format=html to print)
    ws_user();
    $k = ws_sup_key((string)($_GET['supplier'] ?? ''));
    $mine = array_reverse(array_values(array_filter(ws_supplier_bills(), fn($b) => $b['key'] === $k)));
    $rows = []; $bal = 0.0; $name = $mine[0]['supplier'] ?? (string)($_GET['supplier'] ?? '');
    foreach ($mine as $b) {
        if ($b['total'] > 0) { $bal += $b['total']; $rows[] = ['kind' => 'bill', 'date' => $b['month'] . '-01', 'month' => $b['month'], 'due_date' => $b['due_date'], 'count' => $b['count'], 'units' => $b['units'], 'debit' => $b['total'], 'credit' => 0, 'balance' => money($bal)]; }
        foreach ($b['payments'] as $p) { $bal -= $p['amount']; $rows[] = ['kind' => 'payment', 'date' => $p['date'], 'month' => $b['month'], 'method' => $p['method'], 'note' => $p['note'], 'debit' => 0, 'credit' => $p['amount'], 'balance' => money($bal)]; }
    }
    $st = ['supplier' => $name, 'rows' => $rows, 'billed' => money(array_sum(array_map(fn($b) => $b['total'], $mine))), 'paid' => money(array_sum(array_map(fn($b) => $b['paid'], $mine))), 'owed' => money($bal)];
    if (($_GET['format'] ?? '') === 'html') out(['html' => ws_supplier_statement_html($st, ws_settings_all())]);
    out($st);

case 'last_prices':   // what this customer paid last time for each product (the invoice editor fills it in)
    ws_user();
    $cid = (int)($_GET['customer_id'] ?? 0); $m = [];
    foreach (q("SELECT ii.product_id, ii.price, i.issue_date, i.no, i.ref FROM ws_invoice_items ii JOIN ws_invoices i ON i.id = ii.invoice_id
               WHERE i.customer_id = ? AND i.status <> 'void' AND ii.product_id IS NOT NULL ORDER BY i.issue_date DESC, i.id DESC, ii.id DESC", [$cid])->fetchAll() as $r) {
        $k = (string)(int)$r['product_id'];
        if (!isset($m[$k])) $m[$k] = ['price' => money($r['price']), 'date' => $r['issue_date'], 'number' => ws_num($r)];
    }
    out(['prices' => (object)$m]);

case 'report':   // a period (default this month): totals, each customer, each product; format=csv for Excel
    ws_user();
    $from = ws_date($_GET['from'] ?? date('Y-m-01')); $to = ws_date($_GET['to'] ?? date('Y-m-t'));
    if ($to < $from) [$from, $to] = [$to, $from];
    $invs = q("SELECT i.*, c.name customer FROM ws_invoices i JOIN ws_customers c ON c.id = i.customer_id WHERE i.status <> 'void' AND i.issue_date BETWEEN ? AND ?", [$from, $to])->fetchAll();
    $tot = ['count' => count($invs), 'invoiced' => 0.0, 'discount' => 0.0, 'cost' => 0.0, 'profit' => 0.0];
    $cust = [];
    foreach ($invs as $i) {
        $tot['invoiced'] += $i['total']; $tot['discount'] += $i['discount']; $tot['cost'] += $i['cost']; $tot['profit'] += $i['profit'];
        $c = (int)$i['customer_id'];
        $cust[$c] ??= ['id' => $c, 'name' => $i['customer'], 'count' => 0, 'qty' => 0.0, 'sales' => 0.0, 'profit' => 0.0];
        $cust[$c]['count']++; $cust[$c]['sales'] += $i['total']; $cust[$c]['profit'] += $i['profit'];
    }
    $prod = [];
    $ids = array_map(fn($i) => (int)$i['id'], $invs); $byInv = [];
    foreach ($invs as $i) $byInv[(int)$i['id']] = (int)$i['customer_id'];
    if ($ids) {
        $ph = implode(',', array_fill(0, count($ids), '?'));
        foreach (q("SELECT invoice_id, product_id, name, unit, qty, line_total, unit_cost FROM ws_invoice_items WHERE invoice_id IN ($ph)", $ids)->fetchAll() as $x) {
            $k = $x['product_id'] !== null ? 'p' . (int)$x['product_id'] : 'n' . mb_strtolower($x['name']);
            $prod[$k] ??= ['name' => $x['name'], 'unit' => $x['unit'], 'qty' => 0.0, 'sales' => 0.0, 'cost' => 0.0, 'profit' => 0.0];
            $q = (float)$x['qty']; $c = $q * (float)$x['unit_cost'];
            $prod[$k]['qty'] += $q; $prod[$k]['sales'] += $x['line_total']; $prod[$k]['cost'] += $c; $prod[$k]['profit'] += $x['line_total'] - $c;
            $cust[$byInv[(int)$x['invoice_id']]]['qty'] += $q;
        }
    }
    $col = q('SELECT COALESCE(SUM(amount),0) s FROM ws_payments WHERE pay_date BETWEEN ? AND ?', [$from, $to])->fetch();
    $bal = ws_balances();
    $cust = array_values($cust); usort($cust, fn($a, $b) => $b['sales'] <=> $a['sales']);
    foreach ($cust as &$c) { $c['sales'] = money($c['sales']); $c['profit'] = money($c['profit']); $c['qty'] = round($c['qty'], 3); $c['balance'] = money($bal[$c['id']] ?? 0); } unset($c);
    $prod = array_values($prod); usort($prod, fn($a, $b) => $b['sales'] <=> $a['sales']);
    foreach ($prod as &$x) { foreach (['sales', 'cost', 'profit'] as $f) $x[$f] = money($x[$f]); $x['qty'] = round($x['qty'], 3); } unset($x);
    foreach (['invoiced', 'discount', 'cost', 'profit'] as $f) $tot[$f] = money($tot[$f]);
    $tot['collected'] = money($col['s']);
    $tot['margin'] = $tot['invoiced'] > 0 ? round($tot['profit'] / $tot['invoiced'] * 100, 1) : 0;
    if (($_GET['format'] ?? '') === 'csv') {   // opens in Excel (UTF-8 with BOM so Arabic shows right)
        $rows = [['Wholesale report', "$from to $to"], [], ['Invoices', $tot['count']], ['Sales (OMR)', $tot['invoiced']], ['Cost (OMR)', $tot['cost']],
                 ['Profit (OMR)', $tot['profit']], ['Margin %', $tot['margin']], ['Collected (OMR)', $tot['collected']], [],
                 ['Customer', 'Invoices', 'Qty', 'Sales', 'Profit', 'Balance now']];
        foreach ($cust as $c) $rows[] = [$c['name'], $c['count'], $c['qty'], $c['sales'], $c['profit'], $c['balance']];
        $rows[] = []; $rows[] = ['Product', 'Unit', 'Qty', 'Sales', 'Cost', 'Profit'];
        foreach ($prod as $x) $rows[] = [$x['name'], $x['unit'], $x['qty'], $x['sales'], $x['cost'], $x['profit']];
        $rows[] = []; $rows[] = ['Invoice', 'Date', 'Customer', 'Total', 'Cost', 'Profit'];
        usort($invs, fn($a, $b) => [$a['issue_date'], $a['no']] <=> [$b['issue_date'], $b['no']]);
        foreach ($invs as $i) $rows[] = [ws_num($i), $i['issue_date'], $i['customer'], money($i['total']), money($i['cost']), money($i['profit'])];
        $f = fopen('php://temp', 'r+'); fwrite($f, "\xEF\xBB\xBF");
        foreach ($rows as $r) fputcsv($f, $r, ',', '"', '');
        rewind($f); $csv = stream_get_contents($f);
        out(['csv' => $csv, 'filename' => "wholesale-report-$from-to-$to.csv"]);
    }
    out(['from' => $from, 'to' => $to, 'totals' => $tot, 'customers' => $cust, 'products' => $prod]);

case 'statement':   // a customer's account (optionally for a period)
    ws_user();
    $from = isset($_GET['from']) && $_GET['from'] !== '' ? ws_date($_GET['from']) : null;
    $to = isset($_GET['to']) && $_GET['to'] !== '' ? ws_date($_GET['to']) : null;
    $st = ws_statement((int)($_GET['id'] ?? 0), $from, $to);
    if (($_GET['format'] ?? '') === 'html') out(['html' => ws_statement_html($st, ws_settings_all())]);
    out($st);

/* products */

case 'products':   // with what's on hand and whether it's time to reorder
    ws_user();
    $stock = ws_stock_map();
    out(['products' => array_map(fn($p) => ws_product_row($p, $stock), q('SELECT * FROM ws_products ORDER BY active DESC, sort, id')->fetchAll())]);

case 'product_save':
    $post(); ws_user();
    $name = clean($in['name'] ?? '', 120);
    if ($name === '') fail('bad_name');
    $price = money($in['price'] ?? 0); $cost = money($in['cost'] ?? 0);
    if ($price < 0 || $cost < 0) fail('bad_amount');
    $f = [clean($in['code'] ?? '', 30), $name, clean($in['unit'] ?? '', 30), $price, $cost, round((float)($in['start_stock'] ?? 0), 3), round(max(0, (float)($in['reorder_point'] ?? 0)), 3),
          !isset($in['active']) || !empty($in['active']) ? 1 : 0];
    if ($id = (int)($in['id'] ?? 0)) q('UPDATE ws_products SET code = ?, name = ?, unit = ?, price = ?, cost = ?, start_stock = ?, reorder_point = ?, active = ? WHERE id = ?', [...$f, $id]);
    else { q('INSERT INTO ws_products (code, name, unit, price, cost, start_stock, reorder_point, active, sort) VALUES (?,?,?,?,?,?,?,?,?)', [...$f, (int)q('SELECT COALESCE(MAX(sort),0) m FROM ws_products')->fetch()['m'] + 1]); $id = (int)db()->lastInsertId(); }
    out(['ok' => true, 'id' => $id]);

case 'product_delete':   // a product already on an invoice is only turned off (the invoice keeps its own copy of the line anyway)
    $post(); ws_user();
    $id = (int)($in['id'] ?? 0);
    if (q('SELECT 1 FROM ws_invoice_items WHERE product_id = ? LIMIT 1', [$id])->fetch()) q('UPDATE ws_products SET active = 0 WHERE id = ?', [$id]);
    else q('DELETE FROM ws_products WHERE id = ?', [$id]);
    out(['ok' => true]);

/* invoices */

case 'invoices':   // list; filters: customer, unpaid only, period
    ws_user();
    $w = ['1=1']; $p = [];
    if ($cid = (int)($_GET['customer_id'] ?? 0)) { $w[] = 'i.customer_id = ?'; $p[] = $cid; }
    if (!empty($_GET['from'])) { $w[] = 'i.issue_date >= ?'; $p[] = ws_date($_GET['from']); }
    if (!empty($_GET['to'])) { $w[] = 'i.issue_date <= ?'; $p[] = ws_date($_GET['to']); }
    $rows = q('SELECT i.*, c.name customer FROM ws_invoices i JOIN ws_customers c ON c.id = i.customer_id WHERE ' . implode(' AND ', $w) . ' ORDER BY i.issue_date DESC, i.no DESC LIMIT 1500', $p)->fetchAll();
    $paid = ws_paid_map(array_map(fn($r) => (int)$r['id'], $rows));
    $list = array_map(fn($r) => ws_invoice_row($r, $paid), $rows);
    if (($_GET['state'] ?? '') === 'open') $list = array_values(array_filter($list, fn($r) => in_array($r['state'], ['unpaid', 'partial'], true)));
    out(['invoices' => $list]);

case 'invoice':
    ws_user();
    $inv = ws_load_invoice((int)($_GET['id'] ?? 0));
    if (($_GET['format'] ?? '') === 'html') out(['html' => ws_invoice_html($inv, ws_settings_all()), 'number' => $inv['number']]);
    out($inv);

case 'invoice_save':   // new invoice (no id) or change one that isn't void; the lines are sent whole each time
    $post(); ws_user();
    $id = (int)($in['id'] ?? 0);
    $cid = (int)($in['customer_id'] ?? 0);
    if (!q('SELECT 1 FROM ws_customers WHERE id = ?', [$cid])->fetch()) fail('pick_customer');
    $issue = ws_date($in['issue_date'] ?? date('Y-m-d'));
    $due = ws_date($in['due_date'] ?? '', true);
    $products = [];
    foreach (q('SELECT * FROM ws_products')->fetchAll() as $p) $products[(int)$p['id']] = $p;
    $batches = [];
    foreach (q('SELECT * FROM ws_purchases')->fetchAll() as $b) $batches[(int)$b['id']] = $b;
    $sold = ws_batch_sold($id ?: null);
    $items = []; $want = [];
    foreach ((array)($in['items'] ?? []) as $x) {
        if (!is_array($x)) continue;
        $name = clean($x['name'] ?? '', 160); $qty = round((float)($x['qty'] ?? 0), 3); $price = money($x['price'] ?? 0);
        if ($name === '' || $qty <= 0 || $price < 0) fail('invalid_items');
        $pid = (int)($x['product_id'] ?? 0); if ($pid && !isset($products[$pid])) $pid = 0;
        $bid = (int)($x['purchase_id'] ?? 0) ?: null;
        if ($bid !== null) {
            // Sold from a particular shipment: its landed cost, and no more than it has left
            $b = $batches[$bid] ?? null;
            if (!$b || (int)$b['product_id'] !== $pid || $b['status'] !== 'received') fail('bad_batch');
            $want[$bid] = ($want[$bid] ?? 0) + $qty;
            if ($want[$bid] > (float)$b['qty'] - ($sold[$bid] ?? 0) + 0.0005) fail('batch_short');
            $unitCost = (float)$b['qty'] > 0 ? money((float)$b['total_cost'] / (float)$b['qty']) : 0.0;
        } else {
            $unitCost = isset($x['unit_cost']) && $x['unit_cost'] !== '' && $x['unit_cost'] !== null ? money($x['unit_cost']) : ($pid ? money($products[$pid]['cost']) : 0.0);
        }
        $items[] = [$pid ?: null, clean($x['code'] ?? '', 30), $name, clean($x['unit'] ?? '', 30), $qty, $price, money($qty * $price), max(0, $unitCost), $bid];
    }
    if (!$items || count($items) > 60) fail('invalid_items');
    $sub = money(array_sum(array_column($items, 6)));
    $disc = money($in['discount'] ?? 0);
    if ($disc < 0 || $disc > $sub) fail('bad_discount');
    $fee = money(max(0, (float)($in['delivery_fee'] ?? 0)));
    $charge = !empty($in['charge_delivery']) ? 1 : 0;
    $total = money($sub - $disc + ($charge ? $fee : 0));
    // Cost = what the goods cost us + the delivery we paid (charged to the customer or not)
    $cost = money(array_sum(array_map(fn($x) => $x[4] * $x[7], $items)) + $fee);
    $profit = money($total - $cost);
    $dstat = in_array($in['delivery_status'] ?? '', ['pending', 'out', 'delivered'], true) ? $in['delivery_status'] : 'pending';
    $moves = !isset($in['affects_stock']) || !empty($in['affects_stock']) ? 1 : 0;
    $notes = clean($in['notes'] ?? '', 500);
    db()->beginTransaction();
    try {
        if ($id) {
            $old = q('SELECT * FROM ws_invoices WHERE id = ?', [$id])->fetch();
            if (!$old) fail('not_found', 404);
            if ($old['status'] === 'void') fail('invoice_void');
            if ((int)$old['customer_id'] !== $cid && q('SELECT 1 FROM ws_payments WHERE invoice_id = ? LIMIT 1', [$id])->fetch()) fail('has_payments');
            q('UPDATE ws_invoices SET issue_date = ?, due_date = ?, customer_id = ?, subtotal = ?, discount = ?, total = ?, notes = ?, delivery_fee = ?, charge_delivery = ?,
               delivery_status = ?, affects_stock = ?, cost = ?, profit = ?, updated_at = ? WHERE id = ?',
              [$issue, $due, $cid, $sub, $disc, $total, $notes, $fee, $charge, $dstat, $moves, $cost, $profit, now(), $id]);
            q('DELETE FROM ws_invoice_items WHERE invoice_id = ?', [$id]);
        } else {
            // Numbers never repeat: the next one in Settings, or one past the highest used, whichever is bigger
            $no = max((int)ws_setting('next_no', '1'), (int)q('SELECT COALESCE(MAX(no),0) m FROM ws_invoices')->fetch()['m'] + 1);
            q('INSERT INTO ws_invoices (no, issue_date, due_date, customer_id, subtotal, discount, total, notes, status, token, delivery_fee, charge_delivery,
               delivery_status, affects_stock, cost, profit, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
              [$no, $issue, $due, $cid, $sub, $disc, $total, $notes, 'issued', bin2hex(random_bytes(16)), $fee, $charge, $dstat, $moves, $cost, $profit, now(), now()]);
            $id = (int)db()->lastInsertId();
            ws_set('next_no', (string)($no + 1));
        }
        foreach ($items as $i => $x) q('INSERT INTO ws_invoice_items (invoice_id, product_id, code, name, unit, qty, price, line_total, unit_cost, purchase_id, sort) VALUES (?,?,?,?,?,?,?,?,?,?,?)', [$id, ...$x, $i]);
        // Paid on the spot: record the payment with the invoice
        $pay = money($in['paid_now'] ?? 0);
        if ($pay > 0 && empty($in['id'])) {
            q('INSERT INTO ws_payments (customer_id, invoice_id, pay_date, amount, method, note, created_at) VALUES (?,?,?,?,?,?,?)',
              [$cid, $id, $issue, min($pay, $total), in_array($in['paid_method'] ?? '', ['cash', 'bank', 'cheque'], true) ? $in['paid_method'] : 'cash', '', now()]);
        }
        db()->commit();
    } catch (Throwable $e) { if (db()->inTransaction()) db()->rollBack(); throw $e; }
    out(ws_load_invoice($id));

case 'delivery_set':   // quick change of the delivery state from the invoice
    $post(); ws_user();
    $st = $in['delivery_status'] ?? '';
    if (!in_array($st, ['pending', 'out', 'delivered'], true)) fail('bad_request');
    q('UPDATE ws_invoices SET delivery_status = ?, updated_at = ? WHERE id = ?', [$st, now(), (int)($in['id'] ?? 0)]);
    out(ws_load_invoice((int)($in['id'] ?? 0)));

case 'invoice_void':   // cancel an invoice: keeps its number (shown as VOID), no longer owed; its payments must be removed first
    $post(); ws_user();
    $id = (int)($in['id'] ?? 0);
    if (q('SELECT 1 FROM ws_payments WHERE invoice_id = ? LIMIT 1', [$id])->fetch()) fail('has_payments');
    q("UPDATE ws_invoices SET status = 'void', updated_at = ? WHERE id = ?", [now(), $id]);
    out(ws_load_invoice($id));

/* payments */

case 'payment_add':   // money received: for one invoice, or on account
    $post(); ws_user();
    $amount = money($in['amount'] ?? 0);
    if ($amount <= 0) fail('bad_amount');
    $iid = (int)($in['invoice_id'] ?? 0) ?: null;
    $cid = (int)($in['customer_id'] ?? 0);
    if ($iid) {
        $inv = q('SELECT customer_id, status FROM ws_invoices WHERE id = ?', [$iid])->fetch();
        if (!$inv) fail('not_found', 404);
        if ($inv['status'] === 'void') fail('invoice_void');
        $cid = (int)$inv['customer_id'];
    }
    if (!q('SELECT 1 FROM ws_customers WHERE id = ?', [$cid])->fetch()) fail('pick_customer');
    q('INSERT INTO ws_payments (customer_id, invoice_id, pay_date, amount, method, note, created_at) VALUES (?,?,?,?,?,?,?)',
      [$cid, $iid, ws_date($in['pay_date'] ?? date('Y-m-d')), $amount, in_array($in['method'] ?? '', ['cash', 'bank', 'cheque'], true) ? $in['method'] : 'cash', clean($in['note'] ?? '', 200), now()]);
    out(['ok' => true, 'id' => (int)db()->lastInsertId()]);

case 'payment_delete':
    $post(); ws_user();
    q('DELETE FROM ws_payments WHERE id = ?', [(int)($in['id'] ?? 0)]); out(['ok' => true]);

/* stock: shipments and adjustments */

case 'purchases':   // shipments with how much of each is sold and left
    ws_user();
    $names = [];
    foreach (q('SELECT id, name FROM ws_products')->fetchAll() as $p) $names[(int)$p['id']] = $p['name'];
    $sold = ws_batch_sold();
    $w = ''; $p = [];
    if ($pid = (int)($_GET['product_id'] ?? 0)) { $w = 'WHERE product_id = ?'; $p[] = $pid; }
    out(['purchases' => array_map(fn($r) => ws_purchase_row($r, $sold, $names), q("SELECT * FROM ws_purchases $w ORDER BY purchase_date DESC, no DESC", $p)->fetchAll())]);

case 'purchase_save':   // a shipment bought (new, or fixed); once received its landed cost becomes the product's cost
    $post(); ws_user();
    $pid = (int)($in['product_id'] ?? 0);
    if (!q('SELECT 1 FROM ws_products WHERE id = ?', [$pid])->fetch()) fail('pick_product');
    $qty = round((float)($in['qty'] ?? 0), 3); $uc = money($in['unit_cost'] ?? 0); $ship = money($in['shipping'] ?? 0);
    if ($qty <= 0 || $uc < 0 || $ship < 0) fail('bad_amount');
    $date = ws_date($in['purchase_date'] ?? date('Y-m-d'));
    $status = in_array($in['status'] ?? '', WS_PURCHASE_STATES, true) ? $in['status'] : 'received';
    $total = money($qty * $uc + $ship);
    $f = [$date, $pid, clean($in['supplier'] ?? '', 120), preg_match('/^\d{4}-\d{2}$/', (string)($in['batch_month'] ?? '')) ? $in['batch_month'] : substr($date, 0, 7),
          clean($in['supplier_ref'] ?? '', 80), $qty, $uc, $ship, $total, $status];
    if ($id = (int)($in['id'] ?? 0)) {
        $old = q('SELECT * FROM ws_purchases WHERE id = ?', [$id])->fetch();
        if (!$old) fail('not_found', 404);
        $sold = ws_batch_sold()[$id] ?? 0;
        if ($sold > 0 && ((int)$old['product_id'] !== $pid || $qty + 0.0005 < $sold || $status !== 'received')) fail('batch_used');
        q('UPDATE ws_purchases SET purchase_date = ?, product_id = ?, supplier = ?, batch_month = ?, supplier_ref = ?, qty = ?, unit_cost = ?, shipping = ?, total_cost = ?, status = ? WHERE id = ?', [...$f, $id]);
    } else {
        $no = (int)q('SELECT COALESCE(MAX(no),0) m FROM ws_purchases')->fetch()['m'] + 1;
        q('INSERT INTO ws_purchases (no, purchase_date, product_id, supplier, batch_month, supplier_ref, qty, unit_cost, shipping, total_cost, status, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)', [$no, ...$f, now()]);
        $id = (int)db()->lastInsertId();
    }
    if ($status === 'received') q('UPDATE ws_products SET cost = ? WHERE id = ?', [money($uc + $ship / $qty), $pid]);
    out(['ok' => true, 'id' => $id]);

case 'purchase_delete':
    $post(); ws_user();
    $id = (int)($in['id'] ?? 0);
    if ((ws_batch_sold()[$id] ?? 0) > 0) fail('batch_used');
    q('DELETE FROM ws_purchases WHERE id = ?', [$id]); out(['ok' => true]);

case 'adjustments':   // stock corrections for one product (or all), newest first
    ws_user();
    $w = ''; $p = [];
    if ($pid = (int)($_GET['product_id'] ?? 0)) { $w = 'WHERE a.product_id = ?'; $p[] = $pid; }
    out(['adjustments' => array_map(fn($r) => ['id' => (int)$r['id'], 'product_id' => (int)$r['product_id'], 'product' => $r['name'], 'qty_change' => (float)$r['qty_change'], 'reason' => $r['reason'], 'adj_date' => $r['adj_date']],
         q("SELECT a.*, p.name FROM ws_adjustments a JOIN ws_products p ON p.id = a.product_id $w ORDER BY a.adj_date DESC, a.id DESC LIMIT 300", $p)->fetchAll())]);

case 'adjust_add':   // stock count was off, damaged, sample given…: + adds, − takes away
    $post(); ws_user();
    $pid = (int)($in['product_id'] ?? 0);
    if (!q('SELECT 1 FROM ws_products WHERE id = ?', [$pid])->fetch()) fail('pick_product');
    $d = round((float)($in['qty_change'] ?? 0), 3);
    if (abs($d) < 0.0005) fail('bad_amount');
    $reason = clean($in['reason'] ?? '', 200);
    if ($reason === '') fail('need_reason');
    q('INSERT INTO ws_adjustments (product_id, qty_change, reason, adj_date, created_at) VALUES (?,?,?,?,?)', [$pid, $d, $reason, ws_date($in['adj_date'] ?? date('Y-m-d')), now()]);
    out(['ok' => true]);

case 'adjust_delete':
    $post(); ws_user();
    q('DELETE FROM ws_adjustments WHERE id = ?', [(int)($in['id'] ?? 0)]); out(['ok' => true]);

/* old system: one-time import */

case 'import':   // the old wholesale system's data (its export shape): products, customers, purchases, invoices — only into an empty system
    $post(); ws_admin();
    // Safe to run again with a newer file: invoices and shipments already here (same number) are skipped
    @set_time_limit(300);
    $num = fn($v) => (int)preg_replace('/\D/', '', (string)$v);
    $key = fn($n) => mb_strtolower(preg_replace('/\s+/u', ' ', trim((string)$n)));
    $n = ['products' => 0, 'customers' => 0, 'purchases' => 0, 'invoices' => 0, 'payments' => 0];
    db()->beginTransaction();
    try {
        $prod = [];   // code → id
        foreach (q('SELECT id, code FROM ws_products')->fetchAll() as $p) $prod[$p['code']] = (int)$p['id'];
        foreach ((array)($in['products'] ?? []) as $i => $p) {
            $code = clean($p['productCode'] ?? '', 30); if ($code === '') continue;
            $f = [clean($p['name'] ?? $code, 120), clean($p['unitType'] ?? '', 30), money($p['price'] ?? 0), money($p['cost'] ?? 0), round((float)($p['startingStock'] ?? 0), 3), round((float)($p['reorderPoint'] ?? 0), 3), ($p['active'] ?? true) ? 1 : 0];
            if (isset($prod[$code])) q('UPDATE ws_products SET name = ?, unit = ?, price = ?, cost = ?, start_stock = ?, reorder_point = ?, active = ? WHERE id = ?', [...$f, $prod[$code]]);
            else { q('INSERT INTO ws_products (name, unit, price, cost, start_stock, reorder_point, active, code, sort) VALUES (?,?,?,?,?,?,?,?,?)', [...$f, $code, $i + 1]); $prod[$code] = (int)db()->lastInsertId(); }
            $n['products']++;
        }
        $cust = [];   // name key → id
        foreach (q('SELECT id, name FROM ws_customers')->fetchAll() as $c) $cust[$key($c['name'])] = (int)$c['id'];
        $addCustomer = function (string $name, $phone = '', $loc = '') use (&$cust, $key, &$n): int {
            $k = $key($name);
            if (isset($cust[$k])) return $cust[$k];
            q('INSERT INTO ws_customers (name, phone, address, created_at) VALUES (?,?,?,?)', [clean($name, 120), clean((string)$phone, 30), clean((string)$loc, 200), now()]);
            $n['customers']++;
            return $cust[$k] = (int)db()->lastInsertId();
        };
        foreach ((array)($in['customers'] ?? []) as $c) if (trim((string)($c['name'] ?? '')) !== '') $addCustomer((string)$c['name'], $c['phone'] ?? '', $c['location'] ?? '');
        $po = [];   // PO number → id
        $poNo = [];
        foreach (q('SELECT id, no FROM ws_purchases')->fetchAll() as $r) { $poNo[(int)$r['no']] = (int)$r['id']; $po['PO-' . str_pad((string)$r['no'], 3, '0', STR_PAD_LEFT)] = (int)$r['id']; }
        $haveNo = []; $haveRef = [];
        foreach (q('SELECT no, ref FROM ws_invoices')->fetchAll() as $r) { if ($r['ref'] !== '') $haveRef[mb_strtolower($r['ref'])] = 1; else $haveNo[(int)$r['no']] = 1; }
        $odd = -(int)(q('SELECT COALESCE(MIN(no),0) m FROM ws_invoices WHERE no < 0')->fetch()['m']);
        $n['skipped'] = 0;
        $pstate = ['received' => 'received', 'in transit' => 'transit', 'pending' => 'pending'];
        foreach ((array)($in['purchases'] ?? []) as $b) {
            $pid = $prod[$b['productCode'] ?? ''] ?? 0; if (!$pid) continue;
            $qty = round((float)($b['quantity'] ?? 0), 3); if ($qty <= 0) continue;
            $d = (string)($b['date'] ?? date('Y-m-d'));
            $bn = $num($b['number'] ?? 0);
            if ($bn && isset($poNo[$bn])) { $po[(string)($b['number'] ?? '')] = $poNo[$bn]; $n['skipped']++; continue; }
            q('INSERT INTO ws_purchases (no, purchase_date, product_id, supplier, batch_month, supplier_ref, qty, unit_cost, shipping, total_cost, status, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
              [$num($b['number'] ?? 0) ?: count($po) + 1, $d, $pid, clean($b['supplier'] ?? '', 120), clean($b['batchMonth'] ?? substr($d, 0, 7), 7), clean($b['supplierReference'] ?? '', 80),
               $qty, money($b['unitCost'] ?? 0), money($b['shippingCost'] ?? 0), money($b['totalCost'] ?? 0), $pstate[strtolower((string)($b['status'] ?? 'received'))] ?? 'received', now()]);
            $po[(string)($b['number'] ?? '')] = (int)db()->lastInsertId(); $n['purchases']++;
        }
        $dstate = ['delivered' => 'delivered', 'out for delivery' => 'out', 'pending' => 'pending'];
        $maxNo = 0;
        foreach ((array)($in['invoices'] ?? []) as $v) {
            $orig = trim((string)($v['number'] ?? ''));
            if ($orig === '') continue;
            // INV-123 keeps its number (and moves the sequence on); any other number (AD-202608-0238) is kept as printed
            if (preg_match('/^INV-(\d+)$/i', $orig, $mm)) {
                $no = (int)$mm[1]; $ref = ''; $maxNo = max($maxNo, $no);
                if (isset($haveNo[$no])) { $n['skipped']++; continue; }
                $haveNo[$no] = 1;
            } else {
                $ref = clean($orig, 30);
                if (isset($haveRef[mb_strtolower($ref)])) { $n['skipped']++; continue; }
                $haveRef[mb_strtolower($ref)] = 1; $no = -(++$odd);
            }
            $cid = $addCustomer((string)($v['customerName'] ?? 'Customer'), $v['customerPhone'] ?? '', $v['customerLocation'] ?? '');
            $d = (string)($v['date'] ?? date('Y-m-d'));
            $fee = money($v['deliveryFee'] ?? 0); $charge = !empty($v['chargeDelivery']) ? 1 : 0;
            $total = money($v['total'] ?? 0);
            $sub = money($total - ($charge ? $fee : 0));
            q('INSERT INTO ws_invoices (no, ref, issue_date, due_date, customer_id, subtotal, discount, total, notes, status, token, delivery_fee, charge_delivery, delivery_status, affects_stock, cost, profit, created_at, updated_at)
               VALUES (?,?,?,NULL,?,?,0,?,?,?,?,?,?,?,?,?,?,?,?)',
              [$no, $ref, $d, $cid, $sub, $total, clean($v['notes'] ?? '', 500), 'issued', bin2hex(random_bytes(16)), $fee, $charge, $dstate[strtolower((string)($v['deliveryStatus'] ?? 'delivered'))] ?? 'delivered',
               ($v['affectsStock'] ?? true) ? 1 : 0, money($v['cost'] ?? 0), money($v['profit'] ?? 0), now(), now()]);
            $iid = (int)db()->lastInsertId();
            foreach ((array)($v['items'] ?? []) as $k => $x) {
                q('INSERT INTO ws_invoice_items (invoice_id, product_id, code, name, unit, qty, price, line_total, unit_cost, purchase_id, sort) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
                  [$iid, $prod[$x['productCode'] ?? ''] ?? null, clean($x['productCode'] ?? '', 30), clean($x['productName'] ?? '', 160), clean($x['unitType'] ?? '', 30), round((float)($x['quantity'] ?? 0), 3),
                   money($x['unitPrice'] ?? 0), money($x['lineTotal'] ?? 0), money($x['unitCost'] ?? 0), isset($x['purchaseNumber']) ? ($po[$x['purchaseNumber']] ?? null) : null, $k]);
            }
            if (strcasecmp((string)($v['paymentStatus'] ?? ''), 'Paid') === 0 && $total > 0) {
                $m = stripos((string)($v['paymentMethod'] ?? ''), 'bank') !== false ? 'bank' : 'cash';
                q('INSERT INTO ws_payments (customer_id, invoice_id, pay_date, amount, method, note, created_at) VALUES (?,?,?,?,?,?,?)', [$cid, $iid, $d, $total, $m, 'Imported', now()]);
                $n['payments']++;
            }
            $n['invoices']++;
        }
        $n['adjustments'] = 0;
        foreach ((array)($in['adjustments'] ?? []) as $a) {   // stock corrections from the old system
            $pid = $prod[clean($a['productCode'] ?? '', 30)] ?? 0; $d = round((float)($a['quantityChange'] ?? 0), 3);
            if (!$pid || abs($d) < 0.0005) continue;
            $ad = ws_date($a['date'] ?? date('Y-m-d')); $ar = clean($a['reason'] ?? 'Imported', 120);
            if (q('SELECT 1 FROM ws_adjustments WHERE product_id = ? AND qty_change = ? AND adj_date = ? AND reason = ?', [$pid, $d, $ad, $ar])->fetch()) continue;
            q('INSERT INTO ws_adjustments (product_id, qty_change, reason, adj_date, created_at) VALUES (?,?,?,?,?)',
              [$pid, $d, clean($a['reason'] ?? 'Imported', 120), ws_date($a['date'] ?? date('Y-m-d')), now()]);
            $n['adjustments']++;
        }
        if ($maxNo >= (int)ws_setting('next_no', '1')) ws_set('next_no', (string)($maxNo + 1));
        db()->commit();
    } catch (Throwable $e) { if (db()->inTransaction()) db()->rollBack(); throw $e; }
    out(['ok' => true, 'imported' => $n, 'next_number' => ws_invoice_no((int)ws_setting('next_no', '1'))]);

/* settings */

case 'settings':
    ws_user(); out(ws_settings_all());

case 'settings_save':
    $post(); ws_admin();
    foreach (WS_SETTING_KEYS as $k) {
        if (!array_key_exists($k, $in)) continue;
        $v = clean((string)$in[$k], $k === 'footer' ? 200 : 120);
        if ($k === 'next_no') {
            $n = (int)$v; $max = (int)q('SELECT COALESCE(MAX(no),0) m FROM ws_invoices')->fetch()['m'];
            if ($n < 1) fail('bad_number');
            if ($n <= $max) fail('number_used');
            $v = (string)$n;
        }
        if ($k === 'due_days') $v = (string)max(0, min(365, (int)$v));
        ws_set($k, $v);
    }
    out(ws_settings_all());

default:
    fail('unknown_action', 404);
}
} catch (Throwable $e) {
    error_log('wholesale: ' . $e->getMessage());
    fail('server_error', 500);
}
