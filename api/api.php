<?php
declare(strict_types=1);
require __DIR__ . '/lib.php';
require __DIR__ . '/loyalty.php';
require __DIR__ . '/ext.php';
require __DIR__ . '/receipt.php';
register_shutdown_function('ext_after_request');
register_shutdown_function('daily_jobs');
register_shutdown_function('invoice_after_request');

/** After the response: read invoices that are waiting (staff don't wait for it). */
function invoice_after_request(): void {
    try {
        if (empty($GLOBALS['invoice_new']) && mt_rand(1, 20) !== 1) return;
        if (ai_key() === '' || !q("SELECT 1 FROM invoices WHERE status = 'pending' LIMIT 1")->fetch()) return;
        // Let go of the login session first: else the same person's next upload waits for this reading to finish
        if (session_status() === PHP_SESSION_ACTIVE) session_write_close();
        if (function_exists('litespeed_finish_request')) litespeed_finish_request();
        elseif (function_exists('fastcgi_finish_request')) fastcgi_finish_request();
        // One reader at a time (20 photos at once must not start 20 slow readers on the hosting)
        if (!q("SELECT 1 FROM settings WHERE k = 'inv_lock'")->fetch()) q("INSERT INTO settings (k, v) VALUES ('inv_lock', '0')");
        if (q("UPDATE settings SET v = ? WHERE k = 'inv_lock' AND CAST(v AS " . (is_mysql() ? 'UNSIGNED' : 'INTEGER') . ') < ?', [(string)(time() + 400), time()])->rowCount() !== 1) return;
        ignore_user_abort(true); @set_time_limit(420);
        try {
            $until = time() + 330;
            while (time() < $until && q("SELECT 1 FROM invoices WHERE status = 'pending' LIMIT 1")->fetch()) invoice_jobs(1);
        } finally { q("UPDATE settings SET v = '0' WHERE k = 'inv_lock'"); }
    } catch (Throwable $e) { error_log('invoice jobs: ' . $e->getMessage()); }
}

/** Once a day (first request): add this month's repeating expenses whose day has come. */
function daily_jobs(): void {
    try {
        if (setting('jobs_day', '') === date('Y-m-d')) return;
        set_setting('jobs_day', date('Y-m-d'));
        $month = date('Y-m'); $dom = (int)date('j'); $last = (int)date('t');
        foreach (q("SELECT * FROM recurring_expenses WHERE active = 1 AND (last_month IS NULL OR last_month < ?)", [$month])->fetchAll() as $r) {
            // Added on the 1st so it shows as coming up, but dated the month's last day so it counts then
            q("INSERT INTO expenses (expense_date, category, amount, note, created_at, paid_from) VALUES (?,?,?,?,?,?)",
              [sprintf('%s-%02d', $month, $last), $r['category'], $r['amount'], clean('شهري' . ($r['note'] ? ' · ' . $r['note'] : ''), 120), now(), $r['paid_from']]);
            ext_emit('expense', (int)db()->lastInsertId(), 'created');
            q('UPDATE recurring_expenses SET last_month = ? WHERE id = ?', [$month, (int)$r['id']]);
        }
    } catch (Throwable $e) { error_log('daily jobs: ' . $e->getMessage()); }
}

header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');

$a = $_GET['a'] ?? '';
$method = $_SERVER['REQUEST_METHOD'];
// State-changing calls must be JSON POSTs (blocks cross-site form posts).
if ($method === 'POST' && stripos($_SERVER['CONTENT_TYPE'] ?? '', 'application/json') !== 0) fail('bad_request');
$in = $method === 'POST' ? body() : [];
$post = fn() => $method === 'POST' || fail('method', 405);

/** Delivery apps this shop sells through (rows in channel_commissions), in a fixed order. */
function channels(): array {
    static $c = null;
    if ($c === null) {
        $have = array_column(q('SELECT channel FROM channel_commissions')->fetchAll(), 'channel');
        $c = array_values(array_filter(array_keys(CHANNEL_NAMES), fn($k) => in_array($k, $have, true)));
    }
    return $c;
}
/** Hour the shop starts taking orders (Karak Dose opens earlier). */
function open_from(): int { return max(0, min(12, (int)setting('open_from', BIZ === 'karak' ? '6' : '7'))); }
function payments(): array { return array_merge(['cash', 'card'], channels()); }
const CHANNEL_NAMES = ['talabat' => ['Talabat', 'طلبات'], 'tmdone' => ['TM Done', 'تم دن'], 'snoonu' => ['Snoonu', 'سنونو'], 'khedmah' => ['Khedmah', 'خدمة']];
function channel_list(): array { return array_map(fn($k) => ['k' => $k, 'en' => CHANNEL_NAMES[$k][0], 'ar' => CHANNEL_NAMES[$k][1]], channels()); }
// Choices of one item: sizes, or flavours (Kinza, Top Fruit)
const SIZE_NAMES = ['small' => ['Small', 'صغير'], 'large' => ['Large', 'كبير'], 'meal' => ['Meal', 'وجبة'], 'regular' => ['Regular', 'عادي'],
    'cola' => ['Cola', 'كولا'], 'cola_diet' => ['Cola Diet', 'كولا دايت'], 'lemon' => ['Lemon', 'ليمون'], 'lemon_diet' => ['Lemon Diet', 'ليمون دايت'],
    'citrus' => ['Citrus', 'حمضيات'], 'berry' => ['Berry', 'توت'], 'orange' => ['Orange', 'برتقال'], 'mango' => ['Mango', 'مانجو'], 'mixed' => ['Mixed', 'مشكل']];
/** What each delivery app owes, the company account balance and recent money moves (all time). */
function accounts_data(): array {
    $ch = [];
    foreach (channels() as $k) $ch[$k] = ['k' => $k, 'en' => CHANNEL_NAMES[$k][0], 'ar' => CHANNEL_NAMES[$k][1], 'gross' => 0.0, 'commission' => 0.0, 'orders' => 0, 'paid' => 0.0, 'last_paid' => null];
    foreach (q("SELECT payment, SUM(total) g, SUM(COALESCE(commission, 0)) c, SUM(COALESCE(n_orders, 1)) n FROM orders WHERE source = 'pos' AND status <> 'cancelled' GROUP BY payment")->fetchAll() as $r)
        if (isset($ch[$r['payment']])) { $ch[$r['payment']]['gross'] += (float)$r['g']; $ch[$r['payment']]['commission'] += (float)$r['c']; $ch[$r['payment']]['orders'] += (int)$r['n']; }
    foreach (q('SELECT channel, SUM(gross) g, SUM(commission) c, SUM(COALESCE(orders_count, 0)) n FROM channel_sales GROUP BY channel')->fetchAll() as $r)
        if (isset($ch[$r['channel']])) { $ch[$r['channel']]['gross'] += (float)$r['g']; $ch[$r['channel']]['commission'] += (float)$r['c']; $ch[$r['channel']]['orders'] += (int)$r['n']; }
    foreach (q('SELECT channel, SUM(amount) a, MAX(paid_date) d FROM channel_payouts GROUP BY channel')->fetchAll() as $r)
        if (isset($ch[$r['channel']])) { $ch[$r['channel']]['paid'] = (float)$r['a']; $ch[$r['channel']]['last_paid'] = $r['d']; }
    foreach ($ch as &$c) { $c['net'] = money($c['gross'] - $c['commission']); $c['owed'] = money($c['net'] - $c['paid']); $c['gross'] = money($c['gross']); $c['commission'] = money($c['commission']); }
    unset($c);
    // Accounts: the company account ('main') gets card sales and pays the expenses; others only what is recorded into them
    $accts = bank_accounts(); $chAcct = channel_accounts();
    $bal = [];
    foreach ($accts as $x) $bal[$x['k']] = ['k' => $x['k'], 'name' => $x['name'], 'opening' => (float)$x['opening'], 'card' => 0.0, 'payouts' => 0.0, 'in' => 0.0, 'out' => 0.0, 'expenses' => 0.0];
    $bal['main']['card'] = (float)(q("SELECT COALESCE(SUM(total), 0) s FROM orders WHERE payment = 'card' AND status <> 'cancelled'")->fetch()['s'] ?? 0);
    $bal['main']['expenses'] = (float)(q("SELECT COALESCE(SUM(amount), 0) s FROM expenses WHERE paid_from = 'bank' AND expense_date <= ?", [date('Y-m-d')])->fetch()['s'] ?? 0);
    $acc = fn($k) => isset($bal[$k]) ? $k : 'main';
    foreach (q('SELECT acct, SUM(amount) s FROM channel_payouts GROUP BY acct')->fetchAll() as $r) $bal[$acc($r['acct'])]['payouts'] += (float)$r['s'];
    foreach (q('SELECT acct, kind, SUM(amount) s FROM bank_moves GROUP BY acct, kind')->fetchAll() as $r) $bal[$acc($r['acct'])][$r['kind'] === 'out' ? 'out' : 'in'] += (float)$r['s'];
    // Transfers to the buyer's float leave the company account (their invoices then don't, so nothing counts twice)
    $bal['main']['out'] += (float)(q('SELECT COALESCE(SUM(amount), 0) s FROM custody_moves')->fetch()['s'] ?? 0);
    foreach ($bal as &$x) {
        $x['balance'] = money($x['opening'] + $x['card'] + $x['payouts'] + $x['in'] - $x['out'] - $x['expenses']);
        foreach (['opening', 'card', 'payouts', 'in', 'out', 'expenses'] as $f) $x[$f] = money($x[$f]);
    }
    unset($x);
    foreach ($ch as &$c) $c['acct'] = $chAcct[$c['k']] ?? 'main';
    unset($c);
    $names = array_column($accts, 'name', 'k');
    $moves = [];
    foreach (q('SELECT id, channel, amount, paid_date, note, acct FROM channel_payouts ORDER BY paid_date DESC, id DESC LIMIT 60')->fetchAll() as $r)
        $moves[] = ['type' => 'payout', 'id' => (int)$r['id'], 'date' => $r['paid_date'], 'amount' => (float)$r['amount'], 'channel' => $r['channel'], 'note' => (string)($r['note'] ?? ''), 'acct' => $r['acct'], 'acct_name' => $names[$r['acct']] ?? ''];
    foreach (q('SELECT id, kind, amount, move_date, note, acct FROM bank_moves ORDER BY move_date DESC, id DESC LIMIT 60')->fetchAll() as $r)
        $moves[] = ['type' => $r['kind'], 'id' => (int)$r['id'], 'date' => $r['move_date'], 'amount' => (float)$r['amount'], 'note' => (string)($r['note'] ?? ''), 'acct' => $r['acct'], 'acct_name' => $names[$r['acct']] ?? ''];
    usort($moves, fn($a, $b) => strcmp($b['date'], $a['date']) ?: $b['id'] <=> $a['id']);
    $m = $bal['main'];
    return ['channels' => array_values($ch), 'owed_total' => money(array_sum(array_column($ch, 'owed'))),
         'accounts' => array_values($bal), 'total_balance' => money(array_sum(array_column($bal, 'balance'))),
         'bank' => $m, 'moves' => array_slice($moves, 0, 80)];
}
/** The shop's bank accounts; 'main' (the company account) always first. */
function bank_accounts(): array {
    $l = json_decode(setting('bank_accounts', ''), true);
    if (!is_array($l) || !$l) $l = [['k' => 'main', 'name' => 'حساب الشركة', 'opening' => (float)setting('bank_opening', '0')]];
    return $l;
}
/** Which account each delivery app transfers into. */
function channel_accounts(): array { return json_decode(setting('channel_accounts', '{}'), true) ?: []; }
function valid_acct($k): string {
    $k = (string)$k;
    foreach (bank_accounts() as $a) if ($a['k'] === $k) return $k;
    return 'main';
}
/** Expense types the staff can pick at the till (English), saved under the owner's Arabic categories. */
function pos_expense_cats(): array {
    return BIZ === 'karak'
        ? ['raw' => ['Ingredients (milk, tea, spices)', 'مواد خام'], 'bread' => ['Bread & pastries', 'خبز ومعجنات'], 'packaging' => ['Cups & packaging', 'أكواب وتغليف'],
           'gas' => ['Gas & water', 'كهرباء وماء وغاز'], 'cleaning' => ['Cleaning supplies', 'مواد تنظيف'], 'maintenance' => ['Repairs', 'صيانة'],
           'transport' => ['Taxi / delivery', 'مواصلات'], 'other' => ['Other', 'أخرى']]
        : ['raw' => ['Fruit & ingredients', 'مواد خام (آساي وفواكه)'], 'packaging' => ['Cups & packaging', 'أكواب وتغليف'], 'water' => ['Water & ice', 'كهرباء وماء'],
           'cleaning' => ['Cleaning supplies', 'مواد تنظيف'], 'maintenance' => ['Repairs', 'صيانة'], 'transport' => ['Taxi / delivery', 'مواصلات'], 'other' => ['Other', 'أخرى']];
}
/** A time sent by a till that was offline: accepted if it is within the last 7 days (else now). */
function offline_time($at): ?string {
    if (!is_string($at) || !preg_match('/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/', $at)) return null;
    $t = strtotime($at);
    return ($t && $t <= time() + 300 && $t >= time() - 7 * 86400) ? date('Y-m-d H:i:s', $t) : null;
}
/** How an expense was paid: cash, or bank transfer ('bank' — taken off the company account balance). */
function paid_from($v, string $default): string { return in_array($v, ['cash', 'bank', 'custody', 'unset'], true) ? $v : $default; }   // unset = an invoice photo the owner hasn't said how it was paid
/** The buyer's float: money the owner handed them minus invoices they paid from it. */
function float_of(int $uid): array {
    $given = (float)(q('SELECT COALESCE(SUM(amount), 0) s FROM custody_moves WHERE user_id = ?', [$uid])->fetch()['s'] ?? 0);
    $spent = (float)(q("SELECT COALESCE(SUM(amount), 0) s FROM expenses WHERE created_by = ? AND paid_from = 'custody'", [$uid])->fetch()['s'] ?? 0);
    return ['given' => money($given), 'spent' => money($spent), 'balance' => money($given - $spent)];
}
/** What a buyer account (expenses only) may call. */
const BUYER_ACTIONS = ['me', 'login', 'logout', 'pos_config', 'pos_expense', 'pos_expenses', 'pos_expense_void', 'pos_invoice_read', 'receipt', 'float_status', 'invoice_upload', 'my_invoices', 'invoice_photo'];
function clean_client_id($v): string { return preg_match('/^[a-zA-Z0-9-]{8,40}$/', (string)$v) ? (string)$v : ''; }
function shop_cats(): array { return json_decode(setting('categories', '[]'), true) ?: []; }
const STATUSES = ['new', 'preparing', 'ready', 'done', 'cancelled'];

function valid_date($d): string {
    if (!is_string($d) || !preg_match('/^\d{4}-\d{2}-\d{2}$/', $d) || !strtotime($d)) fail('bad_date');
    return $d;
}
/** Display number: day + month + daily sequence, e.g. 11 Oct order 7 -> 1110-07 */
function order_ref(string $day, int $no): string { return date('dm', strtotime($day)) . '-' . str_pad((string)$no, 2, '0', STR_PAD_LEFT); }
function order_row(array $o): array {
    $o['id'] = (int)$o['id']; $o['order_no'] = (int)$o['order_no'];
    $o['ref'] = order_ref($o['day'] ?? date('Y-m-d'), $o['order_no']);
    $o['total'] = (float)$o['total']; $o['items'] = json_decode($o['items'], true) ?: [];
    if (array_key_exists('commission', $o)) $o['commission'] = (float)($o['commission'] ?? 0);
    if (array_key_exists('free_cups', $o)) { $o['free_cups'] = (int)$o['free_cups']; $o['discount'] = (float)($o['discount'] ?? 0); }
    if (array_key_exists('n_orders', $o)) $o['n_orders'] = $o['n_orders'] === null ? null : (int)$o['n_orders'];
    unset($o['token']);
    return $o;
}
/** A day offer (Omani Women's Day: 17% off on 17 Oct). Stored in settings as JSON so it can change without code.
 *  Every price the menu, the till and the order page see is cut on those days only. */
function promo(): ?array {
    static $p = false;
    if ($p !== false) return $p;
    $v = json_decode(setting('promo', '{"pct":17,"from":"2026-10-17","to":"2026-10-17","ar":"خصم يوم المرأة العُمانية ١٧٪","en":"Omani Women\'s Day · 17% off"}'), true);
    $d = date('Y-m-d');
    $p = (is_array($v) && (float)($v['pct'] ?? 0) > 0 && $d >= ($v['from'] ?? '9') && $d <= ($v['to'] ?? '0')) ? $v : null;
    return $p;
}
/** Price after the day offer, rounded to 5 baisa so cash works. */
function promo_price(float $v, bool $offer = true): float {
    $p = $offer ? promo() : null;
    if (!$p || $v <= 0) return $v;
    return round(round($v * (100 - (float)$p['pct']) / 100 / 0.005) * 0.005, 3);
}

/** Validates [{product_id, qty, toppings?}] against the menu; returns [lines, total].
 *  "Build your bowl" lines carry the chosen toppings; their names list them so every screen and receipt shows them. */
function price_items($items, bool $offer = true, bool $staff = false, bool $offline = false): array {
    if (!is_array($items) || !count($items) || count($items) > 40) fail('invalid_items');
    $lines = []; $total = 0.0;
    foreach ($items as $it) {
        $pid = (int)($it['product_id'] ?? 0); $qty = (int)($it['qty'] ?? 0);
        if ($qty < 1 || $qty > 50) fail('invalid_qty');
        $p = q('SELECT id, name_ar, name_en, price, kind, size, soldout, secret FROM products WHERE id = ? AND active = 1', [$pid])->fetch();
        if (!$p) fail('invalid_product');
        if ((int)$p['soldout'] && !$offline) fail('sold_out');   // an offline sale already happened
        if ($p['kind'] === 'open') {
            // Custom item from the till: staff type the name and price
            if (!$staff) fail('invalid_product');
            $cp = round((float)($it['price'] ?? 0), 3); $cn = clean((string)($it['name'] ?? ''), 40);
            if ($cp <= 0 || $cp > 100) fail('bad_amount');
            if ($cn === '') $cn = $p['name_en'];
            $line = ['product_id' => (int)$p['id'], 'name_ar' => $cn, 'name_en' => $cn, 'price' => $cp, 'qty' => $qty, 'custom' => true];
            $lines[] = $line; $total += $cp * $qty;
            continue;
        }
        if (!empty($p['size']) && isset(SIZE_NAMES[$p['size']])) { $p['name_en'] .= ' (' . SIZE_NAMES[$p['size']][0] . ')'; $p['name_ar'] .= ' (' . SIZE_NAMES[$p['size']][1] . ')'; }
        $note = clean((string)($it['note'] ?? ''), 60);
        $line = ['product_id' => (int)$p['id'], 'name_ar' => $p['name_ar'], 'name_en' => $p['name_en'], 'price' => promo_price((float)$p['price'], $offer), 'qty' => $qty];
        if ($offer && promo()) $line['was'] = (float)$p['price'];
        if (($p['kind'] ?? 'cup') === 'build') {
            // Toppings as a list of ids; an id can repeat (double banana = the id twice), up to 3 times each
            $ids = array_map('intval', is_array($it['toppings'] ?? null) ? $it['toppings'] : []);
            if (count($ids) > 20) fail('invalid_items');
            $counts = array_count_values($ids); ksort($counts);
            $tops = []; $extra = 0.0; $namesAr = []; $namesEn = [];
            foreach ($counts as $tid => $n) {
                if ($n > 3) fail('invalid_items');
                $t = q('SELECT id, k, name_ar, name_en, price FROM toppings WHERE id = ? AND active = 1', [$tid])->fetch();
                if (!$t) fail('invalid_topping');
                $tp = promo_price((float)$t['price'], $offer);
                $tops[] = ['id' => (int)$t['id'], 'k' => $t['k'], 'name_ar' => $t['name_ar'], 'name_en' => $t['name_en'], 'price' => $tp, 'n' => $n];
                $extra += $tp * $n;
                $namesAr[] = $t['name_ar'] . ($n > 1 ? " ×$n" : '');
                $namesEn[] = $t['name_en'] . ($n > 1 ? " x$n" : '');
            }
            $line['base'] = $line['price'];
            $line['toppings'] = $tops;
            $line['price'] = money($line['price'] + $extra);
            if ($tops) {
                $line['name_ar'] .= ' (' . implode('، ', $namesAr) . ')';
                $line['name_en'] .= ' (' . implode(', ', $namesEn) . ')';
            }
        }
        if ($note !== '') { $line['note'] = $note; $line['name_en'] .= " · $note"; $line['name_ar'] .= " · $note"; }
        $lines[] = $line;
        $total += $line['price'] * $qty;
    }
    return [$lines, money($total)];
}
/** Stock per ingredient: last stocktake + bought since − used by sold cups since = expected on the shelf. */
function stock_now(): array {
    $rec = [];
    foreach (q('SELECT * FROM recipe_items')->fetchAll() as $r) $rec[(int)$r['product_id']][] = [(int)$r['ingredient_id'], (float)$r['qty']];
    $rows = [];
    foreach (q('SELECT * FROM ingredients WHERE active = 1 ORDER BY sort, id')->fetchAll() as $i) {
        $iid = (int)$i['id'];
        $last = q('SELECT counted_at, qty FROM stock_counts WHERE ingredient_id = ? ORDER BY counted_at DESC, id DESC LIMIT 1', [$iid])->fetch();
        $since = $last ? $last['counted_at'] : null;
        $bought = $since ? (float)q('SELECT COALESCE(SUM(qty), 0) s FROM purchases WHERE ingredient_id = ? AND created_at >= ?', [$iid, $since])->fetch()['s'] : 0.0;
        $rows[$iid] = ['id' => $iid, 'name_ar' => $i['name_ar'], 'unit' => $i['unit'], 'unit_cost' => (float)$i['unit_cost'],
            'last_at' => $since, 'last_qty' => $last ? (float)$last['qty'] : null, 'bought' => round($bought, 1), 'used' => 0.0, 'expected' => null];
    }
    // Cups sold since each ingredient's last count
    $oldest = null; foreach ($rows as $r) if ($r['last_at'] && (!$oldest || $r['last_at'] < $oldest)) $oldest = $r['last_at'];
    if ($oldest) {
        foreach (q("SELECT created_at, items FROM orders WHERE created_at >= ? AND status <> 'cancelled'", [$oldest])->fetchAll() as $o) {
            foreach (json_decode($o['items'], true) ?: [] as $it) {
                foreach ($rec[(int)($it['product_id'] ?? 0)] ?? [] as [$iid, $g]) {
                    if (isset($rows[$iid]) && $rows[$iid]['last_at'] && $o['created_at'] >= $rows[$iid]['last_at']) $rows[$iid]['used'] += $g * (int)($it['qty'] ?? 0);
                }
            }
        }
    }
    foreach ($rows as &$r) {
        $r['used'] = round($r['used'], 1);
        if ($r['last_at']) $r['expected'] = round($r['last_qty'] + $r['bought'] - $r['used'], 1);
    }
    $hist = q('SELECT counted_at, COUNT(*) n FROM stock_counts GROUP BY counted_at ORDER BY counted_at DESC LIMIT 10')->fetchAll();
    return ['ingredients' => array_values($rows), 'counts' => array_map(fn($h) => ['at' => $h['counted_at'], 'n' => (int)$h['n']], $hist)];
}

/** Inserts an order with the next daily number; returns that number. */
function insert_order(array $f, ?string $day = null): int {
    $day = $day ?: date('Y-m-d');
    $pdo = db(); $own = !$pdo->inTransaction(); if ($own) $pdo->beginTransaction();
    try {
        $row = q('SELECT last_no FROM day_counters WHERE day = ?' . (is_mysql() ? ' FOR UPDATE' : ''), [$day])->fetch();
        if ($row) { $no = (int)$row['last_no'] + 1; q('UPDATE day_counters SET last_no = ? WHERE day = ?', [$no, $day]); }
        else { $no = 1; q('INSERT INTO day_counters (day, last_no) VALUES (?, 1)', [$day]); }
        $f += ['order_no' => $no, 'day' => $day, 'created_at' => now(), 'updated_at' => now()];
        $cols = array_keys($f);
        q('INSERT INTO orders (' . implode(',', $cols) . ') VALUES (' . implode(',', array_fill(0, count($cols), '?')) . ')', array_values($f));
        ext_emit('order', (int)$pdo->lastInsertId(), 'created');
        if ($own) $pdo->commit();
    } catch (Throwable $e) { if ($own) $pdo->rollBack(); throw $e; }
    return $no;
}

try {
ensure_schema();
// A buyer account only enters expenses
if (($cu = user_if_any()) && $cu['role'] === 'buyer' && !in_array($a, BUYER_ACTIONS, true)) fail('forbidden', 403);
if (str_starts_with($a, 'ext_')) ext_handle($a, $in, $post);
switch ($a) {

// ---------------- public ----------------
case 'menu':
    // A secret product shows customers its name but no photo until launch, labelled as secret
    $staffView = (bool)user_if_any();
    $mask = fn($p) => (int)($p['secret'] ?? 0) && !$staffView
        ? ['img' => '', 'desc_ar' => 'منتج سري 🤫', 'desc_en' => 'Secret product 🤫']
        : [];
    // The best seller shows first on the order page with a badge (settings key best_seller, else the large Peanut Butter cup)
    $best = (int)setting('best_seller', '0') ?: (int)(q("SELECT id FROM products WHERE name_en = 'Açaí Smoothie with Peanut Butter'")->fetch()['id'] ?? 0);
    out(array_map(fn($p) => $mask($p) + ['id' => (int)$p['id'], 'best' => (int)$p['id'] === $best, 'name_ar' => $p['name_ar'], 'name_en' => $p['name_en'],
        'img' => $p['img'], 'price' => promo_price((float)$p['price']), 'was' => promo() ? (float)$p['price'] : null, 'kind' => $p['kind'] ?? 'cup',
        'desc_ar' => (string)($p['desc_ar'] ?? ''), 'desc_en' => (string)($p['desc_en'] ?? ''),
        'cat' => $p['cat'] ?? null, 'size' => $p['size'] ?? null, 'soldout' => (bool)(int)($p['soldout'] ?? 0), 'secret' => (bool)(int)($p['secret'] ?? 0) && !$staffView],
        // ?preview=1: the menu as it will look with the bowls switched on (no Mini), for the owner's check before launch
        !empty($_GET['preview'])
            ? q("SELECT * FROM products WHERE (active = 1 OR kind IN ('bowl','build')) AND name_en NOT LIKE 'Mini %' ORDER BY sort, id")->fetchAll()
            : q('SELECT * FROM products WHERE active = 1' . (user_if_any() ? '' : " AND kind <> 'open'") . ' ORDER BY sort, id')->fetchAll()));

case 'cats':       // public: menu sections (Karak Dose), in order
    out(shop_cats());

case 'popular':    // public: the most ordered items of the last 30 days (item names, sizes together)
    $n = [];
    foreach (q("SELECT items FROM orders WHERE day >= ? AND status <> 'cancelled'", [date('Y-m-d', strtotime('-30 days'))])->fetchAll() as $o)
        foreach (json_decode($o['items'], true) ?: [] as $it) if (empty($it['custom'])) $n[(int)($it['product_id'] ?? 0)] = ($n[(int)($it['product_id'] ?? 0)] ?? 0) + (int)($it['qty'] ?? 0);
    $by = [];
    foreach (q('SELECT id, name_en, cat FROM products WHERE active = 1')->fetchAll() as $p) {
        if (!isset($n[(int)$p['id']])) continue;
        $k = $p['cat'] . '|' . $p['name_en']; $by[$k] = ($by[$k] ?? 0) + $n[(int)$p['id']];
    }
    arsort($by);
    out(array_map(fn($k) => ['cat' => explode('|', $k, 2)[0], 'name_en' => explode('|', $k, 2)[1]], array_slice(array_keys($by), 0, 8)));

case 'toppings':   // public: what can go on a "build your bowl"
    out(array_map(fn($t) => ['id' => (int)$t['id'], 'k' => $t['k'], 'name_ar' => $t['name_ar'], 'name_en' => $t['name_en'], 'price' => promo_price((float)$t['price'])],
        q('SELECT * FROM toppings WHERE active = 1 ORDER BY sort, id')->fetchAll()));

case 'shop_info':    // public: how customers can reach the shop
    $pr = promo();
    out(['biz' => BIZ, 'open_from' => open_from(), 'whatsapp' => setting('shop_whatsapp', SHOP_PHONE), 'promo' => $pr ? ['pct' => (float)$pr['pct'], 'ar' => (string)($pr['ar'] ?? ''), 'en' => (string)($pr['en'] ?? '')] : null]);

case 'place_order':
    $post();
    rate_limit('order', 15, 600);
    $name = clean($in['name'] ?? '', 60);
    $phone = preg_replace('/[^0-9+]/', '', (string)($in['phone'] ?? ''));
    $car = clean($in['car_plate'] ?? '', 20);
    $carDesc = clean($in['car_desc'] ?? '', 40);
    $pickup = clean($in['pickup'] ?? '', 10);
    $notes = clean($in['notes'] ?? '', 300);
    if (mb_strlen($name) < 2) fail('invalid_name');
    if (!preg_match('/^\+968[279]\d{7}$/', $phone)) fail('invalid_phone');
    if (mb_strlen($car) < 1) fail('invalid_car');
    if ($pickup !== 'ASAP' && !preg_match('/^([01]\d|2[0-3]):[0-5]\d$/', $pickup)) fail('invalid_pickup');
    if ((int)date('G') < open_from()) fail('closed');
    [$lines, $total] = price_items($in['items'] ?? null);
    // Loyalty: a free cup waiting on this phone is taken off the dearest cup in the order
    $free = 0; $discount = 0.0;
    $ls = loyalty_state($phone);
    if ($ls['on'] && $ls['free'] > 0) {
        $free = 1; $discount = max(array_map(fn($l) => $l['base'] ?? $l['price'], $lines)); $total = money($total - $discount);
    }
    $token = bin2hex(random_bytes(16));
    $no = insert_order([
        'source' => 'web', 'customer_name' => $name, 'phone' => $phone, 'car_plate' => $car, 'car_desc' => $carDesc ?: null,
        'pickup_time' => $pickup, 'notes' => $notes ?: null, 'items' => json_encode($lines, JSON_UNESCAPED_UNICODE),
        'total' => $total, 'status' => 'new', 'token' => $token, 'free_cups' => $free, 'discount' => money($discount),
    ]);
    save_customer($phone, $name, $car, $carDesc, isset($in['offers']) ? !empty($in['offers']) : null);
    if ($free) loyalty_changed($phone);
    $card = q('SELECT card_token FROM customers WHERE phone = ?', [$phone])->fetch();
    out(['order_no' => $no, 'ref' => order_ref(date('Y-m-d'), $no), 'total' => $total, 'token' => $token,
         'free_cups' => $free, 'discount' => money($discount), 'card' => $card['card_token'] ?? null]);

case 'track':     // customer polls their own order by secret token
    $t = (string)($_GET['t'] ?? '');
    if (!preg_match('/^[a-f0-9]{32}$/', $t)) fail('not_found', 404);
    $o = q('SELECT order_no, status, total, pickup_time, car_plate, arrived_at, day, phone, free_cups, discount FROM orders WHERE token = ?', [$t])->fetch();
    if (!$o) fail('not_found', 404);
    $c = q('SELECT * FROM customers WHERE phone = ?', [$o['phone']])->fetch();
    require_once __DIR__ . '/gwallet_lib.php';
    out(['order_no' => (int)$o['order_no'], 'ref' => order_ref($o['day'], (int)$o['order_no']), 'status' => $o['status'], 'total' => (float)$o['total'], 'pickup_time' => $o['pickup_time'],
         'car_plate' => $o['car_plate'], 'arrived' => (bool)$o['arrived_at'], 'today' => $o['day'] === date('Y-m-d'),
         'free_cups' => (int)$o['free_cups'], 'discount' => (float)$o['discount'], 'loyalty' => $c ? card_info($c) + ['wallet' => wallet_ready(), 'gwallet' => gw_ready()] : null]);

case 'card':      // customer's loyalty card, by its secret link
    $c = (string)($_GET['c'] ?? '');
    if (!preg_match('/^[a-f0-9]{32}$/', $c)) fail('not_found', 404);
    $row = q('SELECT * FROM customers WHERE card_token = ?', [$c])->fetch();
    if (!$row) fail('not_found', 404);
    require_once __DIR__ . '/gwallet_lib.php';
    out(card_info($row) + ['wallet' => wallet_ready(), 'gwallet' => gw_ready()]);

case 'arrived':   // customer taps "I've arrived"
    $post();
    rate_limit('arrived', 20, 600);
    $t = (string)($in['t'] ?? '');
    if (!preg_match('/^[a-f0-9]{32}$/', $t)) fail('not_found', 404);
    q("UPDATE orders SET arrived_at = ?, updated_at = ? WHERE token = ? AND arrived_at IS NULL AND status IN ('new','preparing','ready')", [now(), now(), $t]);
    out(['ok' => true]);

// ---------------- auth ----------------
case 'login':
    $post();
    rate_limit('login', 10, 900);
    $u = q('SELECT * FROM users WHERE username = ? AND active = 1', [clean($in['username'] ?? '', 60)])->fetch();
    if (!$u || !password_verify((string)($in['password'] ?? ''), $u['pass_hash'])) fail('bad_login', 401);
    // The phone apps ask for a token (stays signed in until they log out); the web pages keep the session cookie
    if (!empty($in['app'])) out(['username' => $u['username'], 'role' => $u['role'], 'token' => issue_token((int)$u['id'], clean((string)$in['app'], 40))]);
    start_session(); session_regenerate_id(true); $_SESSION['uid'] = (int)$u['id'];
    out(['username' => $u['username'], 'role' => $u['role']]);

case 'app_token':   // an app still signed in by cookie swaps it for a token, so the update doesn't log anyone out
    $post(); $u = need('staff_any');
    out(['token' => issue_token((int)$u['id'], clean((string)($in['app'] ?? 'app'), 40))]);

case 'logout':
    $post();
    if (($t = auth_token()) !== '') q('DELETE FROM api_tokens WHERE token_hash = ?', [hash('sha256', $t)]);
    start_session(); $_SESSION = []; session_destroy(); out(['ok' => true]);

case 'me':
    $u = user(); out($u ? ['username' => $u['username'], 'role' => $u['role'], 'biz' => BIZ] : null);

case 'pos_config':   // staff devices: which shop this is, its delivery apps and menu sections
    need('staff');
    out(['biz' => BIZ, 'name_en' => BIZ === 'karak' ? 'Karak Dose' : 'Açaí Dose', 'name_ar' => BIZ === 'karak' ? 'كرك دوز' : 'أساي دوز',
         'channels' => channel_list(), 'cats' => shop_cats(), 'sizes' => array_map(fn($v) => ['en' => $v[0], 'ar' => $v[1]], SIZE_NAMES),
         'expense_cats' => array_map(fn($k, $v) => ['k' => $k, 'en' => $v[0]], array_keys(pos_expense_cats()), pos_expense_cats())]);

case 'soldout':      // staff: an item ran out (hidden from the order page, greyed on the till) or is back
    $post(); need('staff');
    q('UPDATE products SET soldout = ? WHERE id = ?', [!empty($in['soldout']) ? 1 : 0, (int)($in['id'] ?? 0)]);
    out(['ok' => true]);

// ---------------- staff: orders screen ----------------
case 'active_orders':
    need('staff');
    $since = date('Y-m-d H:i:s', time() - 36 * 3600);
    $rows = q("SELECT * FROM orders WHERE source IN ('web','curb') AND status IN ('new','preparing','ready') AND created_at >= ? ORDER BY id", [$since])->fetchAll();
    out(array_map(fn($o) => order_row($o) + ['track' => $o['token']], $rows));   // staff can send the customer their tracking link

case 'web_today':   // staff phones: today's website orders that are finished (handed over or cancelled)
    need('staff');
    $rows = q("SELECT * FROM orders WHERE source IN ('web','curb') AND day = ? AND status IN ('done','cancelled') ORDER BY updated_at DESC, id DESC", [date('Y-m-d')])->fetchAll();
    out(array_map(fn($o) => order_row($o) + ['track' => $o['token']], $rows));

case 'order_status':
    $post(); need('staff');
    $st = $in['status'] ?? '';
    if (!in_array($st, STATUSES, true)) fail('bad_status');
    $pay = in_array($in['payment'] ?? null, ['cash', 'card'], true) ? $in['payment'] : null;
    $oid = (int)($in['id'] ?? 0);
    if ($st === 'done' && $pay) q('UPDATE orders SET status = ?, payment = ?, updated_at = ? WHERE id = ?', [$st, $pay, now(), $oid]);
    else q('UPDATE orders SET status = ?, updated_at = ? WHERE id = ?', [$st, now(), $oid]);
    ext_emit('order', $oid, 'updated');
    // Paid or cancelled website orders change the customer's stamps
    if ($st === 'done' || $st === 'cancelled') {
        $o = q("SELECT phone FROM orders WHERE id = ?", [$oid])->fetch();
        if ($o) loyalty_changed((string)$o['phone']);
    }
    out(['ok' => true]);

// ---------------- staff: POS ----------------
case 'pos_sale':
    $post(); $u = need('staff');
    $pay = $in['payment'] ?? '';
    if (!in_array($pay, payments(), true)) fail('bad_payment');
    // A sale made while the till was offline comes with the device's id (sent again until it gets through: saved once) and its time
    $cid = clean_client_id($in['client_id'] ?? '');
    if ($cid !== '' && ($dup = q('SELECT order_no, day, total, free_cups FROM orders WHERE client_id = ?', [$cid])->fetch()))
        out(['order_no' => (int)$dup['order_no'], 'ref' => order_ref($dup['day'], (int)$dup['order_no']), 'total' => (float)$dup['total'], 'free_cups' => (int)$dup['free_cups'], 'loyalty' => null, 'duplicate' => true]);
    $at = offline_time($in['at'] ?? null);
    // Delivery-app orders (Talabat, Snoonu, Khedmah) always go in at full price: the day offer is for our own customers
    [$lines, $total] = price_items($in['items'] ?? null, !in_array($pay, channels(), true), true, $at !== null);
    // App orders: snapshot today's commission so later rate changes don't rewrite history
    $commission = 0.0;
    if (in_array($pay, channels(), true)) {
        $pct = (float)(q('SELECT pct FROM channel_commissions WHERE channel = ?', [$pay])->fetch()['pct'] ?? 0);
        $commission = money($total * $pct / 100);
    }
    // Optional customer mobile (shop sales only): earns loyalty stamps and can use a free cup
    $cphone = ''; $free = 0; $discount = 0.0;
    if (!empty($in['phone']) && in_array($pay, ['cash', 'card'], true)) {
        $cphone = norm_phone($in['phone']); if ($cphone === '') fail('invalid_phone');
        if (!empty($in['use_free'])) {
            $ls = loyalty_state($cphone);
            if (!$ls['on'] || $ls['free'] < 1) fail('no_free_cup');
            $free = 1; $discount = max(array_map(fn($l) => $l['base'] ?? $l['price'], $lines)); $total = money($total - $discount);
        }
    }
    $no = insert_order([
        'source' => 'pos', 'customer_name' => in_array($pay, channels(), true) ? CHANNEL_NAMES[$pay][0] : 'Walk-in', 'phone' => $cphone,
        'items' => json_encode($lines, JSON_UNESCAPED_UNICODE), 'total' => $total, 'status' => 'done', 'payment' => $pay,
        'commission' => $commission, 'created_by' => (int)$u['id'], 'free_cups' => $free, 'discount' => money($discount),
    ] + ($cid !== '' ? ['client_id' => $cid] : []) + ($at ? ['created_at' => $at] : []), $at ? substr($at, 0, 10) : null);
    $loy = null;
    if ($cphone !== '') { save_customer($cphone, clean((string)($in['name'] ?? ''), 60)); loyalty_changed($cphone); $loy = loyalty_state($cphone); }
    out(['order_no' => $no, 'ref' => order_ref($at ? substr($at, 0, 10) : date('Y-m-d'), $no), 'total' => $total, 'free_cups' => $free, 'loyalty' => $loy]);

case 'pos_expense':   // staff: money paid from the till's cash (milk, gas, taxi…); can come later from an offline till
    $post(); $u = need('staff');
    $cid = clean_client_id($in['client_id'] ?? '');
    if ($cid !== '' && ($dup = q('SELECT id FROM expenses WHERE client_id = ?', [$cid])->fetch())) out(['ok' => true, 'id' => (int)$dup['id'], 'duplicate' => true]);
    $cats = pos_expense_cats();
    $k = (string)($in['cat'] ?? ''); if (!isset($cats[$k])) fail('bad_category');
    $amt = round((float)($in['amount'] ?? 0), 3); if ($amt <= 0 || $amt > 500) fail('bad_amount');
    $note = clean((string)($in['note'] ?? ''), 80);
    if ($k === 'other' && $note === '') fail('need_note');
    $at = offline_time($in['at'] ?? null) ?? now();
    // The invoice's own date (from its photo) when it is within the last 60 days
    $day = substr($at, 0, 10);
    if (is_string($in['date'] ?? null) && preg_match('/^\d{4}-\d{2}-\d{2}$/', $in['date']) && $in['date'] <= date('Y-m-d') && $in['date'] >= date('Y-m-d', strtotime('-60 days'))) $day = $in['date'];
    $rec = receipt_name_ok($in['receipt'] ?? null) && is_file(receipt_path($in['receipt'])) ? $in['receipt'] : null;
    q('INSERT INTO expenses (expense_date, category, amount, note, created_at, created_by, client_id, paid_from, receipt) VALUES (?,?,?,?,?,?,?,?,?)',
      [$day, $cats[$k][1], money($amt), clean('POS · ' . $u['username'] . ($note !== '' ? ' · ' . $note : ''), 120), $at, (int)$u['id'], $cid ?: null, paid_from($in['paid_from'] ?? null, 'cash'), $rec]);
    $id = (int)db()->lastInsertId();
    ext_emit('expense', $id, 'created');
    out(['ok' => true, 'id' => $id]);

case 'pos_expenses':  // staff: expenses entered at the till today (an invoice may carry an earlier date)
    need('staff');
    $rows = q("SELECT e.id, e.created_at, e.expense_date, e.category, e.amount, e.note, e.created_by, e.paid_from, e.receipt, e.invoice_id, u.username AS by_user FROM expenses e LEFT JOIN users u ON u.id = e.created_by
               WHERE (e.expense_date = ? OR e.created_at >= ?) AND e.created_by IS NOT NULL ORDER BY e.id DESC", [date('Y-m-d'), date('Y-m-d') . ' 00:00:00'])->fetchAll();
    $en = []; foreach (pos_expense_cats() as $v) $en[$v[1]] = $v[0];
    out(array_map(fn($r) => ['id' => (int)$r['id'], 'at' => $r['created_at'], 'date' => $r['expense_date'], 'receipt' => $r['receipt'] !== null, 'from_invoice' => $r['invoice_id'] !== null, 'paid_from' => $r['paid_from'], 'cat' => $en[$r['category']] ?? $r['category'], 'amount' => (float)$r['amount'],
        'note' => trim((string)preg_replace('/^POS · [^·]*(· )?/u', '', (string)$r['note'])), 'by_user' => (string)($r['by_user'] ?? ''), 'mine' => (int)$r['created_by']], $rows));

case 'recurring':  // owner: the monthly expenses
    need('owner');
    out(array_map(fn($r) => ['id' => (int)$r['id'], 'category' => $r['category'], 'amount' => (float)$r['amount'], 'day' => (int)$r['day_of_month'],
        'note' => (string)($r['note'] ?? ''), 'paid_from' => $r['paid_from'], 'active' => (bool)(int)$r['active'], 'last_month' => $r['last_month']],
        q('SELECT * FROM recurring_expenses ORDER BY day_of_month, id')->fetchAll()));

case 'recurring_save':  // owner: add or change one (id given = change)
    $post(); need('owner');
    $cat = clean($in['category'] ?? '', 60); if ($cat === '') fail('bad_category');
    $amt = round((float)($in['amount'] ?? 0), 3); if ($amt <= 0 || $amt > 100000) fail('bad_amount');
    $day = max(1, min(31, (int)($in['day'] ?? 1)));
    $vals = [$cat, money($amt), $day, clean($in['note'] ?? '', 120) ?: null, paid_from($in['paid_from'] ?? null, 'bank'), empty($in['active']) && isset($in['active']) ? 0 : 1];
    if (!empty($in['id'])) q('UPDATE recurring_expenses SET category = ?, amount = ?, day_of_month = ?, note = ?, paid_from = ?, active = ? WHERE id = ?', [...$vals, (int)$in['id']]);
    else {
        // Starting this month only if its day is still ahead (no surprise entry for a day already gone)
        $start = (int)date('j') >= min($day, (int)date('t')) && empty($in['this_month']) ? date('Y-m') : null;
        q('INSERT INTO recurring_expenses (category, amount, day_of_month, note, paid_from, active, last_month, created_at) VALUES (?,?,?,?,?,?,?,?)', [...$vals, $start, now()]);
    }
    set_setting('jobs_day', '');   // run the check again on the next request
    out(['ok' => true]);

case 'recurring_delete':
    $post(); need('owner');
    q('DELETE FROM recurring_expenses WHERE id = ?', [(int)($in['id'] ?? 0)]);
    out(['ok' => true]);

case 'day_report':  // owner: one business day in numbers, for the end-of-day notification
    need('owner');
    $day = valid_date($_GET['day'] ?? date('Y-m-d'));
    $d = ext_day($day);
    $bp = (array)$d['by_payment']; $cashIn = (float)($bp['cash'] ?? 0);
    $cashOut = (float)(q("SELECT COALESCE(SUM(amount), 0) s FROM expenses WHERE expense_date = ? AND paid_from = 'cash'", [$day])->fetch()['s'] ?? 0);
    $top = [];
    foreach (q("SELECT items FROM orders WHERE day = ? AND status <> 'cancelled'", [$day])->fetchAll() as $o)
        foreach (json_decode($o['items'], true) ?: [] as $it) { $n = preg_replace('/ · .*$/', '', (string)($it['name_ar'] ?? '')); $top[$n] = ($top[$n] ?? 0) + (int)($it['qty'] ?? 0); }
    arsort($top);
    out(['biz' => BIZ, 'day' => $day, 'orders' => $d['orders'], 'sales' => $d['sales'], 'commission' => $d['commission'], 'expenses' => $d['expenses_total'],
         'net' => $d['net'], 'cash_expected' => money($cashIn - $cashOut), 'by_payment' => $d['by_payment'],
         'top' => array_map(fn($k, $v) => ['name' => $k, 'qty' => $v], array_slice(array_keys($top), 0, 3), array_slice(array_values($top), 0, 3))]);

case 'float_status':  // staff / buyer: the money the owner handed me and what is left
    $u = need('staff');
    out(float_of((int)$u['id']) + ['role' => $u['role']]);

case 'custody':  // owner: each buyer's float and the recent hand-overs
    need('owner');
    $people = [];
    foreach (q("SELECT id, username, active FROM users WHERE role = 'buyer' ORDER BY id")->fetchAll() as $b) $people[] = ['id' => (int)$b['id'], 'username' => $b['username'], 'active' => (int)$b['active']] + float_of((int)$b['id']);
    $moves = q('SELECT m.id, m.user_id, m.amount, m.move_date, m.note, u.username FROM custody_moves m LEFT JOIN users u ON u.id = m.user_id ORDER BY m.move_date DESC, m.id DESC LIMIT 40')->fetchAll();
    out(['people' => $people, 'moves' => array_map(fn($m) => ['id' => (int)$m['id'], 'user_id' => (int)$m['user_id'], 'username' => (string)$m['username'], 'amount' => (float)$m['amount'], 'date' => $m['move_date'], 'note' => (string)($m['note'] ?? '')], $moves)]);

case 'custody_add':  // owner: handed / transferred money to a buyer
    $post(); need('owner');
    $b = q("SELECT id FROM users WHERE id = ? AND role = 'buyer'", [(int)($in['user_id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    $amt = round((float)($in['amount'] ?? 0), 3); if ($amt <= 0 || $amt > 5000) fail('bad_amount');
    q('INSERT INTO custody_moves (user_id, amount, move_date, note, created_at) VALUES (?,?,?,?,?)', [(int)$b['id'], money($amt), valid_date($in['date'] ?? date('Y-m-d')), clean($in['note'] ?? '', 120) ?: null, now()]);
    out(['ok' => true] + float_of((int)$b['id']));

case 'custody_delete':
    $post(); need('owner');
    q('DELETE FROM custody_moves WHERE id = ?', [(int)($in['id'] ?? 0)]);
    out(['ok' => true]);

case 'ai_key_status':  // owner: is invoice reading on (never returns the key itself)
    need('owner');
    $k = ai_key();
    out(['on' => $k !== '', 'hint' => $k !== '' ? '…' . substr($k, -4) : '']);

case 'ai_key_save':  // owner: paste the Anthropic API key ('' turns invoice reading off)
    $post(); need('owner');
    $k = trim((string)($in['key'] ?? ''));
    if ($k !== '' && (!preg_match('/^sk-ant-[A-Za-z0-9_\-]{20,200}$/', $k) || !ai_key_works($k))) fail('bad_key');
    ai_key_set($k);
    out(['ok' => true, 'on' => $k !== '']);

case 'invoice_upload':  // staff / buyer: just the photo (and how it was paid); the lines are read and split on the server
    $post(); $u = need('staff');
    $cid = clean_client_id($in['client_id'] ?? '');
    if ($cid !== '' && ($dup = q('SELECT id FROM invoices WHERE client_id = ?', [$cid])->fetch())) out(['ok' => true, 'id' => (int)$dup['id']]);
    rate_limit('invoice', 80, 3600);
    $name = receipt_save((string)($in['image'] ?? ''));
    // The very same photo sent again: keep the first one
    $hash = hash_file('sha256', receipt_path($name));
    if ($dup = q('SELECT id FROM invoices WHERE img_hash = ?', [$hash])->fetch()) { @unlink(receipt_path($name)); out(['ok' => true, 'id' => (int)$dup['id'], 'duplicate' => true]); }
    // How it was paid is the owner's choice in the dashboard (staff only send the photo)
    q('INSERT INTO invoices (receipt, uploaded_by, paid_from, note, status, client_id, img_hash, created_at) VALUES (?,?,?,?,?,?,?,?)',
      [$name, (int)$u['id'], paid_from($in['paid_from'] ?? null, 'unset'), clean($in['note'] ?? '', 120) ?: null, 'pending', $cid ?: null, $hash, now()]);
    $GLOBALS['invoice_new'] = true;
    out(['ok' => true, 'id' => (int)db()->lastInsertId(), 'ai_on' => ai_key() !== '']);

case 'my_invoices':  // staff / buyer: invoices uploaded in the last 3 days (theirs; the owner sees all)
    $u = need('staff');
    $rows = q("SELECT i.*, u.username AS by_user FROM invoices i LEFT JOIN users u ON u.id = i.uploaded_by WHERE i.created_at >= ?" . ($u['role'] === 'owner' ? '' : ' AND i.uploaded_by = ' . (int)$u['id']) . ' ORDER BY i.id DESC LIMIT 50',
              [date('Y-m-d', strtotime('-3 days')) . ' 00:00:00'])->fetchAll();
    out(array_map(fn($r) => invoice_out($r, $r['status'] === 'done'), $rows));

case 'invoices':  // owner: invoices in a period, with their lines and how they were split
    need('owner');
    $f = valid_date($_GET['from'] ?? date('Y-m-d', strtotime('-30 days'))); $t = valid_date($_GET['to'] ?? date('Y-m-d'));
    $rows = q("SELECT i.*, u.username AS by_user FROM invoices i LEFT JOIN users u ON u.id = i.uploaded_by
               WHERE COALESCE(i.invoice_date, DATE(i.created_at)) BETWEEN ? AND ? OR i.status IN ('pending','reading','review','dup') OR i.paid_from = 'unset' ORDER BY i.id DESC LIMIT 300", [$f, $t])->fetchAll();
    out(['ai_on' => ai_key() !== '', 'groups' => array_map(fn($k, $v) => ['k' => $k, 'ar' => $v[0]], array_keys(item_groups()), item_groups()),
         'invoices' => array_map(fn($r) => invoice_out($r, true), $rows)]);

case 'invoice_item_group':  // owner: a line was put in the wrong kind → move it and split the invoice again
    $post(); need('owner');
    $g = (string)($in['group'] ?? ''); if (!isset(item_groups()[$g])) fail('bad_category');
    $it = q('SELECT invoice_id FROM invoice_items WHERE id = ?', [(int)($in['id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    q('UPDATE invoice_items SET grp = ? WHERE id = ?', [$g, (int)$in['id']]);
    invoice_rebuild((int)$it['invoice_id']);
    out(['ok' => true]);

case 'invoice_save':  // owner: fix the header (total, date, shop, how it was paid) and split again
    $post(); need('owner');
    $id = (int)($in['id'] ?? 0); q('SELECT id FROM invoices WHERE id = ?', [$id])->fetch() ?: fail('not_found', 404);
    $tot = round((float)($in['total'] ?? 0), 3);
    q('UPDATE invoices SET vendor = ?, invoice_date = ?, total = ?, paid_from = ? WHERE id = ?',
      [clean($in['vendor'] ?? '', 60) ?: null, valid_date($in['date'] ?? date('Y-m-d')), $tot > 0 ? money($tot) : null, paid_from($in['paid_from'] ?? null, 'cash'), $id]);
    invoice_rebuild($id);
    out(['ok' => true]);

case 'invoice_pay':  // owner: how these invoices were paid (one or many at once): cash from the till, from me (transfer), or the buyer's float
    $post(); need('owner');
    $pf = paid_from($in['paid_from'] ?? null, ''); if ($pf === '' || $pf === 'unset') fail('bad_payment');
    $ids = array_values(array_filter(array_map('intval', (array)($in['ids'] ?? [])))); if (!$ids || count($ids) > 200) fail('bad_request');
    $ph = implode(',', array_fill(0, count($ids), '?'));
    q("UPDATE invoices SET paid_from = ? WHERE id IN ($ph)", [$pf, ...$ids]);
    foreach (q("SELECT id FROM expenses WHERE invoice_id IN ($ph)", $ids)->fetchAll() as $e) {
        q('UPDATE expenses SET paid_from = ? WHERE id = ?', [$pf, (int)$e['id']]);
        ext_emit('expense', (int)$e['id'], 'updated');
    }
    out(['ok' => true, 'count' => count($ids)]);

case 'invoice_not_dup':  // owner: it only looked like a repeat: count it
    $post(); need('owner');
    q("UPDATE invoices SET status = 'done', dup_of = NULL WHERE id = ? AND status = 'dup'", [(int)($in['id'] ?? 0)]);
    invoice_rebuild((int)($in['id'] ?? 0));
    out(['ok' => true]);

case 'invoice_retry':  // owner: read it again (e.g. after adding the key)
    $post(); need('owner');
    q("UPDATE invoices SET status = 'pending', tries = 0, error = NULL WHERE id = ?", [(int)($in['id'] ?? 0)]);
    $GLOBALS['invoice_new'] = true;
    out(['ok' => true]);

case 'invoice_delete':  // owner: the invoice, its lines and its expenses
    $post(); need('owner');
    $id = (int)($in['id'] ?? 0);
    q('DELETE FROM invoice_items WHERE invoice_id = ?', [$id]);
    invoice_rebuild($id);   // no lines left: removes its expenses
    q('DELETE FROM invoices WHERE id = ?', [$id]);
    out(['ok' => true]);

case 'invoice_photo':  // the photo of an invoice (owner, or the person who uploaded it)
    $u = need('staff');
    $i = q('SELECT receipt, uploaded_by FROM invoices WHERE id = ?', [(int)($_GET['id'] ?? 0)])->fetch();
    if (!$i || ($u['role'] !== 'owner' && (int)$i['uploaded_by'] !== (int)$u['id']) || !receipt_name_ok($i['receipt']) || !is_file($p = receipt_path($i['receipt']))) fail('not_found', 404);
    header('Content-Type: ' . ['jpg' => 'image/jpeg', 'png' => 'image/png', 'webp' => 'image/webp'][pathinfo($p, PATHINFO_EXTENSION)]);
    header('Cache-Control: private, max-age=86400'); header('X-Content-Type-Options: nosniff');
    readfile($p);
    exit;

case 'pos_invoice_read':  // staff: photo of an invoice → saved, and read by Claude to fill the expense form
    $post(); need('staff');
    rate_limit('invoice', 60, 3600);
    $name = receipt_save((string)($in['image'] ?? ''));
    out(['receipt' => $name, 'ai_on' => ai_key() !== '', 'ai' => ai_read_receipt($name)]);

case 'receipt':  // the invoice photo of an expense (staff and owner)
    need('staff');
    $e = q('SELECT receipt FROM expenses WHERE id = ?', [(int)($_GET['id'] ?? 0)])->fetch();
    if (!$e || !receipt_name_ok($e['receipt']) || !is_file($p = receipt_path($e['receipt']))) fail('not_found', 404);
    header('Content-Type: ' . ['jpg' => 'image/jpeg', 'png' => 'image/png', 'webp' => 'image/webp'][pathinfo($p, PATHINFO_EXTENSION)]);
    header('Cache-Control: private, max-age=86400');
    header('X-Content-Type-Options: nosniff');
    readfile($p);
    exit;

case 'pos_expense_void':  // staff: remove a till expense they entered in the last 15 minutes (owner: any time)
    $post(); $u = need('staff');
    $e = q('SELECT * FROM expenses WHERE id = ? AND created_by IS NOT NULL', [(int)($in['id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    if ($u['role'] !== 'owner' && ((int)$e['created_by'] !== (int)$u['id'] || strtotime($e['created_at']) < time() - 15 * 60)) fail('void_window');
    $old = ext_on() ? ext_row('expense', (int)$e['id']) : null;
    q('DELETE FROM expenses WHERE id = ?', [(int)$e['id']]);
    if ($old) ext_emit('expense', (int)$e['id'], 'deleted', $old);
    out(['ok' => true]);

case 'curb_order':  // staff outside takes an order at the car; it goes to the orders screen inside, paid on hand-over
    $post(); $u = need('staff');
    $car = clean($in['car_plate'] ?? '', 20);
    if (mb_strlen($car) < 1) fail('invalid_car');
    $carDesc = clean($in['car_desc'] ?? '', 40);
    $name = clean($in['name'] ?? '', 60);
    $cphone = '';
    if (!empty($in['phone'])) { $cphone = norm_phone($in['phone']); if ($cphone === '') fail('invalid_phone'); }
    [$lines, $total] = price_items($in['items'] ?? null, true, true);
    $no = insert_order([
        'source' => 'curb', 'customer_name' => $name !== '' ? $name : 'Car order', 'phone' => $cphone, 'car_plate' => $car, 'car_desc' => $carDesc ?: null,
        'pickup_time' => 'ASAP', 'notes' => clean($in['notes'] ?? '', 300) ?: null, 'items' => json_encode($lines, JSON_UNESCAPED_UNICODE),
        'total' => $total, 'status' => 'new', 'arrived_at' => now(), 'created_by' => (int)$u['id'],
    ]);
    if ($cphone !== '') save_customer($cphone, $name, $car, $carDesc, null);
    out(['order_no' => $no, 'ref' => order_ref(date('Y-m-d'), $no), 'total' => $total]);

case 'pos_customer':  // staff: loyalty status for a mobile typed at the till
    need('staff');
    $ph = norm_phone($_GET['phone'] ?? ''); if ($ph === '') fail('invalid_phone');
    $c = q('SELECT name FROM customers WHERE phone = ?', [$ph])->fetch();
    out(['found' => (bool)$c, 'name' => $c['name'] ?? ''] + loyalty_state($ph));

case 'pos_today':
    need('staff');
    $rows = q("SELECT o.id, o.order_no, o.day, o.created_at, o.items, o.total, o.status, o.payment, o.commission, o.source, o.phone, o.free_cups, o.discount, u.username AS by_user
               FROM orders o LEFT JOIN users u ON u.id = o.created_by
               WHERE o.day = ? AND o.source = 'pos' ORDER BY o.id DESC", [date('Y-m-d')])->fetchAll();
    out(array_map('order_row', $rows));

case 'pos_void':
    $post(); $u = need('staff');
    $o = q("SELECT id, created_at, created_by FROM orders WHERE id = ? AND source = 'pos' AND status = 'done'", [(int)($in['id'] ?? 0)])->fetch();
    if (!$o) fail('not_found', 404);
    if ($u['role'] !== 'owner' && ((int)$o['created_by'] !== (int)$u['id'] || strtotime($o['created_at']) < time() - 15 * 60)) fail('void_window');
    q("UPDATE orders SET status = 'cancelled', updated_at = ? WHERE id = ?", [now(), (int)$o['id']]);
    ext_emit('order', (int)$o['id'], 'updated');
    $ph = q('SELECT phone FROM orders WHERE id = ?', [(int)$o['id']])->fetch()['phone'] ?? '';
    if ($ph !== '') loyalty_changed((string)$ph);
    out(['ok' => true]);

// ---------------- owner: dashboard ----------------
case 'range':
    need('owner');
    $from = valid_date($_GET['from'] ?? ''); $to = valid_date($_GET['to'] ?? '');
    $orders = q('SELECT id, order_no, day, created_at, customer_name, phone, car_plate, items, total, status, source, payment, commission, n_orders, free_cups, discount FROM orders WHERE day BETWEEN ? AND ? ORDER BY id DESC', [$from, $to])->fetchAll();
    $apps = q('SELECT * FROM channel_sales WHERE sale_date BETWEEN ? AND ? ORDER BY sale_date DESC, id DESC', [$from, $to])->fetchAll();
    $exps = q('SELECT * FROM expenses WHERE expense_date BETWEEN ? AND ? ORDER BY expense_date DESC, id DESC', [$from, $to])->fetchAll();
    foreach ($apps as &$r) { foreach (['gross', 'commission', 'commission_pct'] as $k) $r[$k] = (float)$r[$k]; $r['id'] = (int)$r['id']; $r['orders_count'] = $r['orders_count'] === null ? null : (int)$r['orders_count']; }
    foreach ($exps as &$r) { $r['amount'] = (float)$r['amount']; $r['id'] = (int)$r['id']; }
    unset($r);
    // Fixed monthly costs still to come this month (dated the last day): shown, not yet counted
    $upcoming = q("SELECT * FROM expenses WHERE expense_date > ? AND expense_date <= ? AND note LIKE 'شهري%' ORDER BY amount DESC", [$to, date('Y-m-t', strtotime($to))])->fetchAll();
    foreach ($upcoming as &$r) { $r['amount'] = (float)$r['amount']; $r['id'] = (int)$r['id']; }
    unset($r);
    out(['orders' => array_map('order_row', $orders), 'apps' => $apps, 'exps' => $exps, 'upcoming' => $upcoming, 'channels' => channel_list()]);

case 'add_sale':
    $post(); need('owner');
    $ch = $in['channel'] ?? ''; if (!in_array($ch, channels(), true)) fail('bad_channel');
    $gross = (float)($in['gross'] ?? -1); if ($gross < 0) fail('bad_amount');
    $pct = (float)($in['commission_pct'] ?? 0); if ($pct < 0 || $pct > 100) fail('bad_pct');
    $cnt = isset($in['orders_count']) && $in['orders_count'] !== null && $in['orders_count'] !== '' ? max(0, (int)$in['orders_count']) : null;
    q('INSERT INTO channel_sales (sale_date, channel, gross, commission_pct, commission, orders_count, note, created_at) VALUES (?,?,?,?,?,?,?,?)',
      [valid_date($in['sale_date'] ?? ''), $ch, money($gross), $pct, money($gross * $pct / 100), $cnt, clean($in['note'] ?? '', 120) ?: null, now()]);
    ext_emit('app_sale', (int)db()->lastInsertId(), 'created');
    out(['ok' => true]);

case 'add_expense':
    $post(); need('owner');
    $amt = (float)($in['amount'] ?? -1); if ($amt < 0) fail('bad_amount');
    $cat = clean($in['category'] ?? '', 60); if ($cat === '') fail('bad_category');
    q('INSERT INTO expenses (expense_date, category, amount, note, created_at, paid_from) VALUES (?,?,?,?,?,?)',
      [valid_date($in['expense_date'] ?? ''), $cat, money($amt), clean($in['note'] ?? '', 120) ?: null, now(), paid_from($in['paid_from'] ?? null, 'bank')]);
    ext_emit('expense', (int)db()->lastInsertId(), 'created');
    out(['ok' => true]);

// ---------------- owner: delivery app money and the company account ----------------
case 'accounts':   // what each app owes (sales after commission minus transfers) and the bank balance
    need('owner');
    out(accounts_data());

case 'report':   // owner: one shop's period in numbers, for the partners' report
    need('owner');
    $from = valid_date($_GET['from'] ?? ''); $to = valid_date($_GET['to'] ?? '');
    $pay = ['cash' => 0.0, 'card' => 0.0, 'apps' => 0.0, 'open' => 0.0]; $apps = []; $comm = 0.0; $sales = 0.0; $n = 0;
    foreach (q("SELECT total, payment, commission, n_orders FROM orders WHERE day BETWEEN ? AND ? AND status <> 'cancelled'", [$from, $to])->fetchAll() as $o) {
        $t = (float)$o['total']; $sales += $t; $n += $o['n_orders'] === null ? 1 : (int)$o['n_orders']; $comm += (float)($o['commission'] ?? 0);
        $p = (string)($o['payment'] ?? '');
        if ($p === 'cash' || $p === 'card') $pay[$p] += $t;
        elseif (in_array($p, channels(), true)) { $pay['apps'] += $t; $apps[$p] = ($apps[$p] ?? 0) + $t; }
        else $pay['open'] += $t;   // website orders not handed over yet
    }
    foreach (q('SELECT channel, gross, commission, orders_count FROM channel_sales WHERE sale_date BETWEEN ? AND ?', [$from, $to])->fetchAll() as $r) {
        $g = (float)$r['gross']; $sales += $g; $pay['apps'] += $g; $comm += (float)$r['commission']; $n += (int)($r['orders_count'] ?? 0);
        $apps[$r['channel']] = ($apps[$r['channel']] ?? 0) + $g;
    }
    // Equipment and fit-out are one-off; everything else is running cost
    $run = []; $once = [];
    foreach (q('SELECT category, SUM(amount) s FROM expenses WHERE expense_date BETWEEN ? AND ? GROUP BY category', [$from, $to])->fetchAll() as $r) {
        if (preg_match('/معدات|أجهزة|تأسيس|ديكور/u', $r['category'])) $once[$r['category']] = money($r['s']); else $run[$r['category']] = money($r['s']);
    }
    arsort($run); arsort($once);
    $mv = ['cap' => 0.0, 'out' => 0.0, 'in' => 0.0];
    foreach (q('SELECT kind, SUM(amount) s FROM bank_moves WHERE move_date BETWEEN ? AND ? GROUP BY kind', [$from, $to])->fetchAll() as $r) $mv[$r['kind']] = money($r['s']);
    $acc = accounts_data();
    $runT = array_sum($run); $onceT = array_sum($once);
    out(['biz' => BIZ, 'from' => $from, 'to' => $to, 'orders' => $n, 'sales' => money($sales), 'pay' => array_map('money', $pay),
         'apps' => array_map(fn($k, $v) => ['k' => $k, 'ar' => CHANNEL_NAMES[$k][1] ?? $k, 'gross' => money($v)], array_keys($apps), $apps),
         'commission' => money($comm), 'running' => $run, 'running_total' => money($runT), 'one_off' => $once, 'one_off_total' => money($onceT),
         'net_running' => money($sales - $comm - $runT), 'net' => money($sales - $comm - $runT - $onceT),
         'owner_in' => $mv['cap'], 'withdrawn' => $mv['out'],
         'bank' => $acc['total_balance'], 'accounts' => array_map(fn($x) => ['name' => $x['name'], 'balance' => $x['balance']], $acc['accounts']), 'owed' => array_values(array_filter(array_map(fn($c) => ['ar' => $c['ar'], 'owed' => $c['owed']], $acc['channels']), fn($c) => abs($c['owed']) > 0.0005)),
         'owed_total' => $acc['owed_total']]);

case 'months':   // owner: the last 12 months side by side (sales, app commission, expenses, net, orders), for the business page
    need('owner');
    $start = date('Y-m-01', strtotime(date('Y-m-01') . ' -11 months'));
    $m = [];
    for ($i = 0; $i < 12; $i++) { $k = date('Y-m', strtotime("$start +$i months")); $m[$k] = ['month' => $k, 'sales' => 0.0, 'commission' => 0.0, 'expenses' => 0.0, 'orders' => 0, 'days' => 0]; }
    foreach (q("SELECT SUBSTR(day, 1, 7) k, SUM(total) s, SUM(COALESCE(commission, 0)) c, SUM(COALESCE(n_orders, 1)) n, COUNT(DISTINCT day) d FROM orders WHERE day >= ? AND status <> 'cancelled' GROUP BY SUBSTR(day, 1, 7)", [$start])->fetchAll() as $r)
        if (isset($m[$r['k']])) { $m[$r['k']]['sales'] += (float)$r['s']; $m[$r['k']]['commission'] += (float)$r['c']; $m[$r['k']]['orders'] += (int)$r['n']; $m[$r['k']]['days'] = (int)$r['d']; }
    foreach (q('SELECT SUBSTR(sale_date, 1, 7) k, SUM(gross) s, SUM(commission) c, SUM(COALESCE(orders_count, 0)) n FROM channel_sales WHERE sale_date >= ? GROUP BY SUBSTR(sale_date, 1, 7)', [$start])->fetchAll() as $r)
        if (isset($m[$r['k']])) { $m[$r['k']]['sales'] += (float)$r['s']; $m[$r['k']]['commission'] += (float)$r['c']; $m[$r['k']]['orders'] += (int)$r['n']; }
    foreach (q('SELECT SUBSTR(expense_date, 1, 7) k, SUM(amount) s FROM expenses WHERE expense_date >= ? GROUP BY SUBSTR(expense_date, 1, 7)', [$start])->fetchAll() as $r)
        if (isset($m[$r['k']])) $m[$r['k']]['expenses'] += (float)$r['s'];
    out(array_values(array_map(fn($x) => $x + ['net' => money($x['sales'] - $x['commission'] - $x['expenses'])] , array_map(fn($x) => array_merge($x, ['sales' => money($x['sales']), 'commission' => money($x['commission']), 'expenses' => money($x['expenses'])]), $m))));

case 'payout_add':   // owner: an app transferred money
    $post(); need('owner');
    $c = (string)($in['channel'] ?? ''); if (!in_array($c, channels(), true)) fail('bad_channel');
    $amt = (float)($in['amount'] ?? 0); if ($amt <= 0) fail('bad_amount');
    $ac = valid_acct($in['acct'] ?? (channel_accounts()[$c] ?? 'main'));
    q('INSERT INTO channel_payouts (channel, amount, paid_date, note, created_at, acct) VALUES (?,?,?,?,?,?)',
      [$c, money($amt), valid_date($in['date'] ?? date('Y-m-d')), clean($in['note'] ?? '', 120) ?: null, now(), $ac]);
    out(['ok' => true]);

case 'bank_move_add':   // owner: other money in (cash deposited…) or out (rent paid, withdrawal…) of the company account
    $post(); need('owner');
    $k = in_array($in['kind'] ?? '', ['out', 'cap'], true) ? $in['kind'] : 'in';   // cap = the owner paid in from his own pocket
    $amt = (float)($in['amount'] ?? 0); if ($amt <= 0) fail('bad_amount');
    q('INSERT INTO bank_moves (move_date, kind, amount, note, created_at, acct) VALUES (?,?,?,?,?,?)',
      [valid_date($in['date'] ?? date('Y-m-d')), $k, money($amt), clean($in['note'] ?? '', 120) ?: null, now(), valid_acct($in['acct'] ?? 'main')]);
    out(['ok' => true]);

case 'bank_opening':   // owner: what was in an account before the app started counting
    $post(); need('owner');
    $l = bank_accounts(); $k = valid_acct($in['acct'] ?? 'main');
    foreach ($l as &$a) if ($a['k'] === $k) $a['opening'] = money((float)($in['amount'] ?? 0));
    unset($a);
    set_setting('bank_accounts', json_encode($l, JSON_UNESCAPED_UNICODE));
    out(['ok' => true]);

case 'bank_account_save':   // owner: add an account (no k) or rename one
    $post(); need('owner');
    $name = clean((string)($in['name'] ?? ''), 40); if ($name === '') fail('bad_name');
    $l = bank_accounts(); $k = (string)($in['k'] ?? '');
    if ($k === '') { $l[] = ['k' => 'a' . bin2hex(random_bytes(3)), 'name' => $name, 'opening' => money((float)($in['opening'] ?? 0))]; }
    else { foreach ($l as &$a) if ($a['k'] === $k) $a['name'] = $name; unset($a); }
    set_setting('bank_accounts', json_encode($l, JSON_UNESCAPED_UNICODE));
    out(['ok' => true]);

case 'bank_account_delete':   // owner: remove an account with nothing recorded in it
    $post(); need('owner');
    $k = (string)($in['k'] ?? ''); if ($k === 'main') fail('bad_request');
    if (q('SELECT 1 FROM channel_payouts WHERE acct = ? LIMIT 1', [$k])->fetch() || q('SELECT 1 FROM bank_moves WHERE acct = ? LIMIT 1', [$k])->fetch()) fail('account_used');
    set_setting('bank_accounts', json_encode(array_values(array_filter(bank_accounts(), fn($a) => $a['k'] !== $k)), JSON_UNESCAPED_UNICODE));
    $m = channel_accounts(); foreach ($m as $c => $v) if ($v === $k) unset($m[$c]); set_setting('channel_accounts', json_encode($m));
    out(['ok' => true]);

case 'channel_account':   // owner: which account a delivery app transfers into
    $post(); need('owner');
    $c = (string)($in['channel'] ?? ''); if (!in_array($c, channels(), true)) fail('bad_channel');
    $m = channel_accounts(); $m[$c] = valid_acct($in['acct'] ?? 'main'); set_setting('channel_accounts', json_encode($m));
    out(['ok' => true]);

case 'move_update':   // owner fixes a transfer, deposit or withdrawal (amount, date, note, app)
    $post(); need('owner');
    $id = (int)($in['id'] ?? 0);
    $amt = (float)($in['amount'] ?? 0); if ($amt <= 0) fail('bad_amount');
    $d = valid_date($in['date'] ?? ''); $note = clean($in['note'] ?? '', 120) ?: null;
    $type = (string)($in['type'] ?? '');
    if ($type === 'payout') {
        $c = (string)($in['channel'] ?? ''); if (!in_array($c, channels(), true)) fail('bad_channel');
        q('UPDATE channel_payouts SET channel = ?, amount = ?, paid_date = ?, note = ?, acct = ? WHERE id = ?', [$c, money($amt), $d, $note, valid_acct($in['acct'] ?? 'main'), $id]);
    } elseif (in_array($type, ['in', 'out', 'cap'], true)) {
        $k = in_array($in['kind'] ?? $type, ['out', 'cap'], true) ? ($in['kind'] ?? $type) : 'in';
        q('UPDATE bank_moves SET kind = ?, amount = ?, move_date = ?, note = ?, acct = ? WHERE id = ?', [$k, money($amt), $d, $note, valid_acct($in['acct'] ?? 'main'), $id]);
    } else fail('bad_type');
    out(['ok' => true]);

case 'move_delete':
    $post(); need('owner');
    $t = ['payout' => 'channel_payouts', 'in' => 'bank_moves', 'out' => 'bank_moves', 'cap' => 'bank_moves'][$in['type'] ?? ''] ?? fail('bad_type');
    q("DELETE FROM $t WHERE id = ?", [(int)($in['id'] ?? 0)]);
    out(['ok' => true]);

case 'expense_update':  // owner fixes an expense (date, type, amount, note)
    $post(); need('owner');
    $amt = (float)($in['amount'] ?? -1); if ($amt < 0) fail('bad_amount');
    $cat = clean($in['category'] ?? '', 60); if ($cat === '') fail('bad_category');
    q('UPDATE expenses SET expense_date = ?, category = ?, amount = ?, note = ? WHERE id = ?',
      [valid_date($in['expense_date'] ?? ''), $cat, money($amt), clean($in['note'] ?? '', 120) ?: null, (int)($in['id'] ?? 0)]);
    if (isset($in['paid_from'])) q('UPDATE expenses SET paid_from = ? WHERE id = ?', [paid_from($in['paid_from'], 'bank'), (int)($in['id'] ?? 0)]);
    ext_emit('expense', (int)($in['id'] ?? 0), 'updated');
    out(['ok' => true]);

case 'delete':
    $post(); need('owner');
    $t = ['sale' => 'channel_sales', 'expense' => 'expenses'][$in['type'] ?? ''] ?? fail('bad_type');
    $did = (int)($in['id'] ?? 0); $kind = $t === 'expenses' ? 'expense' : 'app_sale';
    $old = ext_on() ? ext_row($kind, $did) : null;
    q("DELETE FROM $t WHERE id = ?", [$did]);
    if ($old) ext_emit($kind, $did, 'deleted', $old);
    out(['ok' => true]);

case 'reset_sales':   // owner wipes sales to start fresh (menu, prices, staff and settings stay)
    $post(); $u = need('owner');
    rate_limit('login', 10, 900);
    $row = q('SELECT pass_hash FROM users WHERE id = ?', [(int)$u['id']])->fetch();
    if (!$row || !password_verify((string)($in['password'] ?? ''), $row['pass_hash'])) fail('bad_password');
    if (($in['confirm'] ?? '') !== 'RESET') fail('bad_confirm');
    $pdo = db(); $pdo->beginTransaction();
    try {
        if (!empty($in['all'])) {
            foreach (['orders', 'day_counters', 'channel_sales'] as $t) q("DELETE FROM $t");
            if (!empty($in['expenses'])) q('DELETE FROM expenses');
            ext_emit('sales', 0, 'reset', ['all' => true, 'from' => null, 'to' => null, 'expenses' => !empty($in['expenses'])]);
        } else {
            $f = valid_date($in['from'] ?? ''); $t2 = valid_date($in['to'] ?? '');
            if ($f > $t2) [$f, $t2] = [$t2, $f];
            q('DELETE FROM orders WHERE day BETWEEN ? AND ?', [$f, $t2]);
            q('DELETE FROM day_counters WHERE day BETWEEN ? AND ?', [$f, $t2]);
            q('DELETE FROM channel_sales WHERE sale_date BETWEEN ? AND ?', [$f, $t2]);
            if (!empty($in['expenses'])) q('DELETE FROM expenses WHERE expense_date BETWEEN ? AND ?', [$f, $t2]);
            ext_emit('sales', 0, 'reset', ['all' => false, 'from' => $f, 'to' => $t2, 'expenses' => !empty($in['expenses'])]);
        }
        $pdo->commit();
    } catch (Throwable $e) { $pdo->rollBack(); throw $e; }
    out(['ok' => true]);

case 'import_sales':  // owner loads old sales from the Excel template, all rows or none
    $post(); need('owner');
    $rows = $in['rows'] ?? null;
    if (!is_array($rows) || !count($rows) || count($rows) > 3000) fail('bad_rows');
    $pct = []; foreach (q('SELECT channel, pct FROM channel_commissions')->fetchAll() as $r) $pct[$r['channel']] = (float)$r['pct'];
    $prods = q('SELECT id, name_ar, name_en, price FROM products')->fetchAll();
    $today = date('Y-m-d'); $prepared = [];
    foreach (array_values($rows) as $i => $r) {
        $line = $i + 1;
        $d = $r['date'] ?? '';
        if (!is_string($d) || !preg_match('/^\d{4}-\d{2}-\d{2}$/', $d) || !strtotime($d) || $d > $today || $d < '2020-01-01') fail("row_$line:bad_date");
        $pay = $r['payment'] ?? ''; if (!in_array($pay, payments(), true)) fail("row_$line:bad_payment");
        $amt = (float)($r['amount'] ?? 0); if ($amt <= 0 || $amt > 100000) fail("row_$line:bad_amount");
        $n = isset($r['orders']) && $r['orders'] !== '' && $r['orders'] !== null ? (int)$r['orders'] : 1;
        if ($n < 1 || $n > 10000) fail("row_$line:bad_orders");
        $items = [];
        if (!empty($r['product_id'])) {
            $p = null; foreach ($prods as $x) if ((int)$x['id'] === (int)$r['product_id']) $p = $x;
            if (!$p) fail("row_$line:bad_product");
            $qty = (int)($r['qty'] ?? 0); if ($qty < 1 || $qty > 100000) fail("row_$line:bad_qty");
            $items[] = ['product_id' => (int)$p['id'], 'name_ar' => $p['name_ar'], 'name_en' => $p['name_en'], 'price' => (float)$p['price'], 'qty' => $qty];
        }
        $c = isset($r['commission_pct']) && $r['commission_pct'] !== '' && $r['commission_pct'] !== null ? (float)$r['commission_pct'] : ($pct[$pay] ?? 0);
        if ($c < 0 || $c > 100) fail("row_$line:bad_pct");
        $prepared[] = [$d, [
            'source' => 'pos', 'customer_name' => 'Imported', 'phone' => '', 'notes' => clean($r['note'] ?? '', 300) ?: null,
            'items' => json_encode($items, JSON_UNESCAPED_UNICODE), 'total' => money($amt), 'status' => 'done', 'payment' => $pay,
            'commission' => in_array($pay, channels(), true) ? money($amt * $c / 100) : 0, 'n_orders' => $n,
            'created_at' => $d . ' 12:00:00', 'updated_at' => now(),
        ]];
    }
    $pdo = db(); $pdo->beginTransaction();
    try { foreach ($prepared as [$d, $f]) insert_order($f, $d); $pdo->commit(); }
    catch (Throwable $e) { $pdo->rollBack(); throw $e; }
    out(['ok' => true, 'count' => count($prepared)]);

case 'customers':     // owner: everyone who ordered with a phone number, with their totals
    need('owner');
    $rows = q("SELECT c.id, c.phone, c.name, c.car_plate, c.car_desc, c.offers, c.note, c.created_at, c.card_token,
                      COUNT(o.id) AS orders, COALESCE(SUM(o.total), 0) AS spent, MAX(o.created_at) AS last_at, MIN(o.created_at) AS first_at
               FROM customers c LEFT JOIN orders o ON o.phone = c.phone AND o.status <> 'cancelled'
               GROUP BY c.id, c.phone, c.name, c.car_plate, c.car_desc, c.offers, c.note, c.created_at, c.card_token
               ORDER BY last_at DESC")->fetchAll();
    foreach ($rows as &$r) {
        $r['id'] = (int)$r['id']; $r['orders'] = (int)$r['orders']; $r['spent'] = (float)$r['spent']; $r['offers'] = (int)$r['offers'];
        $ls = loyalty_state($r['phone']); $r['stamps'] = $ls['stamps']; $r['free'] = $ls['free']; $r['free_used'] = $ls['used']; $r['need'] = $ls['need'];
    }
    out($rows);

case 'customer_update':
    $post(); need('owner');
    $id = (int)($in['id'] ?? 0);
    if (array_key_exists('name', $in)) q('UPDATE customers SET name = ? WHERE id = ?', [clean((string)$in['name'], 60), $id]);
    if (array_key_exists('note', $in)) q('UPDATE customers SET note = ? WHERE id = ?', [clean((string)$in['note'], 200) ?: null, $id]);
    if (array_key_exists('offers', $in)) q('UPDATE customers SET offers = ? WHERE id = ?', [$in['offers'] ? 1 : 0, $id]);
    out(['ok' => true]);

case 'customer_stamps':  // owner adds or takes away stamps by hand (e.g. a cup bought before the card existed)
    $post(); need('owner');
    $c = q('SELECT id, phone, stamp_adj FROM customers WHERE id = ?', [(int)($in['id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    $delta = (int)($in['delta'] ?? 0); if ($delta === 0 || abs($delta) > 30) fail('bad_delta');
    $ls = loyalty_state($c['phone']);
    if ($ls['earned'] + $delta < $ls['used'] * $ls['need']) fail('no_stamps');   // never below what free cups already used
    q('UPDATE customers SET stamp_adj = stamp_adj + ? WHERE id = ?', [$delta, (int)$c['id']]);
    loyalty_changed($c['phone']);
    out(loyalty_state($c['phone']));

case 'customer_add':    // owner adds a customer by mobile (gets a loyalty card straight away)
    $post(); need('owner');
    $ph = norm_phone($in['phone'] ?? ''); if ($ph === '') fail('invalid_phone');
    if (q('SELECT 1 FROM customers WHERE phone = ?', [$ph])->fetch()) fail('customer_exists');
    save_customer($ph, clean((string)($in['name'] ?? ''), 60), null, null, !empty($in['offers']));
    out(['ok' => true]);

case 'widget_token':  // owner app: a read-only key for the iPhone widget and Live Activity (no session needed)
    $post(); need('owner');
    $tok = bin2hex(random_bytes(20));
    $list = json_decode(setting('widget_keys', '[]'), true) ?: [];
    $list[] = hash('sha256', $tok);
    set_setting('widget_keys', json_encode(array_slice($list, -6)));
    out(['token' => $tok]);

case 'glance':  // today's numbers for the widget, by its key
    $k = (string)($_GET['k'] ?? '');
    if (!preg_match('/^[a-f0-9]{40}$/', $k) || !in_array(hash('sha256', $k), json_decode(setting('widget_keys', '[]'), true) ?: [], true)) fail('forbidden', 403);
    $d = date('Y-m-d');
    $rows = q("SELECT status, source, total, n_orders, created_at, order_no FROM orders WHERE day = ? AND status <> 'cancelled' ORDER BY id DESC", [$d])->fetchAll();
    $sales = 0.0; $n = 0; $pending = 0; $new = 0;
    foreach ($rows as $r) {
        $sales += (float)$r['total']; $n += $r['n_orders'] === null ? 1 : (int)$r['n_orders'];
        if ($r['source'] !== 'pos' && in_array($r['status'], ['new', 'preparing', 'ready'], true)) $pending++;
        if ($r['status'] === 'new') $new++;
    }
    foreach (q('SELECT gross, orders_count FROM channel_sales WHERE sale_date = ?', [$d])->fetchAll() as $r) { $sales += (float)$r['gross']; $n += (int)($r['orders_count'] ?? 0); }
    $exp = (float)(q('SELECT COALESCE(SUM(amount), 0) s FROM expenses WHERE expense_date = ?', [$d])->fetch()['s'] ?? 0);
    $last = $rows[0] ?? null;
    out(['day' => $d, 'sales' => money($sales), 'orders' => $n, 'pending' => $pending, 'new' => $new, 'expenses' => money($exp),
         'last_ref' => $last ? order_ref($d, (int)$last['order_no']) : null, 'last_at' => $last['created_at'] ?? null, 'at' => date('H:i')]);

case 'customer_orders':  // owner: one customer's order history
    need('owner');
    $ph = norm_phone($_GET['phone'] ?? ''); if ($ph === '') fail('invalid_phone');
    $rows = q('SELECT id, order_no, day, created_at, items, total, status, source, payment, free_cups, discount FROM orders WHERE phone = ? ORDER BY id DESC LIMIT 60', [$ph])->fetchAll();
    out(array_map('order_row', $rows));

case 'settings':
    need('owner');
    $c = []; foreach (q('SELECT * FROM channel_commissions')->fetchAll() as $r) $c[$r['channel']] = (float)$r['pct'];
    $p = array_map(fn($r) => ['id' => (int)$r['id'], 'name_ar' => $r['name_ar'], 'name_en' => $r['name_en'], 'price' => (float)$r['price'], 'active' => (int)$r['active'],
        'kind' => $r['kind'] ?? 'cup', 'desc_ar' => (string)($r['desc_ar'] ?? ''), 'desc_en' => (string)($r['desc_en'] ?? ''),
        'cat' => $r['cat'] ?? null, 'size' => $r['size'] ?? null, 'soldout' => (int)($r['soldout'] ?? 0)],
        q('SELECT * FROM products ORDER BY sort, id')->fetchAll());
    $tp = array_map(fn($r) => ['id' => (int)$r['id'], 'k' => $r['k'], 'name_ar' => $r['name_ar'], 'name_en' => $r['name_en'], 'price' => (float)$r['price'], 'active' => (int)$r['active']],
        q('SELECT * FROM toppings ORDER BY sort, id')->fetchAll());
    $u = array_map(fn($r) => ['id' => (int)$r['id'], 'username' => $r['username'], 'role' => $r['role'], 'active' => (int)$r['active']],
        q('SELECT id, username, role, active FROM users ORDER BY id')->fetchAll());
    require_once __DIR__ . '/gwallet_lib.php';
    out(['biz' => BIZ, 'channels' => channel_list(), 'cats' => shop_cats(), 'commissions' => $c, 'products' => $p, 'toppings' => $tp, 'users' => $u, 'loyalty' => loyalty_cfg(), 'wallet' => wallet_status(), 'gwallet' => gw_status(),
         'whatsapp' => setting('shop_whatsapp', SHOP_PHONE), 'design' => setting('site_design', 'old') === 'new' ? 'new' : 'old',
         'location' => ['coords' => setting('shop_lat') !== '' ? setting('shop_lat') . ', ' . setting('shop_lng') : '', 'text' => setting('nearby_text')]]);

case 'gw_setup':      // owner: Google Wallet service-account key + Issuer ID
    $post(); need('owner');
    require_once __DIR__ . '/gwallet_lib.php';
    out(gw_install((string)($in['key'] ?? ''), trim((string)($in['issuer'] ?? ''))));

case 'wallet_setup':  // owner uploads the Apple Pass Type ID certificate once
    $post(); need('owner');
    require_once __DIR__ . '/wallet_lib.php';
    $p12 = base64_decode((string)($in['p12'] ?? ''), true); $wwdr = base64_decode((string)($in['wwdr'] ?? ''), true);
    if (!$p12 || !$wwdr) fail('missing_files');
    out(wallet_install($p12, (string)($in['password'] ?? ''), $wwdr));

case 'wallet_csr':    // owner: request file to upload to Apple (no Mac needed)
    $post(); need('owner');
    require_once __DIR__ . '/wallet_lib.php';
    out(['csr' => wallet_csr()]);

case 'wallet_cer':    // owner: the certificate Apple issued for that request
    $post(); need('owner');
    require_once __DIR__ . '/wallet_lib.php';
    $cer = base64_decode((string)($in['cer'] ?? ''), true); $wwdr = base64_decode((string)($in['wwdr'] ?? ''), true);
    if (!$cer || !$wwdr) fail('missing_files');
    out(wallet_install_cer($cer, $wwdr));

case 'save_design':  // owner: which order page the site root shows (old or new design)
    $post(); need('owner');
    $d = (string)($in['design'] ?? '');
    if (!in_array($d, ['old', 'new'], true)) fail('bad_request');
    set_setting('site_design', $d);
    out(['ok' => true, 'design' => $d]);

case 'save_contact':  // owner: WhatsApp number shown to customers on the order page
    $post(); need('owner');
    $raw = trim((string)($in['whatsapp'] ?? ''));
    $ph = $raw === '' ? '' : norm_phone($raw);
    if ($raw !== '' && $ph === '') fail('invalid_phone');
    set_setting('shop_whatsapp', $ph);
    out(['ok' => true, 'whatsapp' => $ph]);

case 'save_location':  // owner: shop coordinates for the "you're nearby" lock-screen card
    $post(); need('owner');
    require_once __DIR__ . '/gwallet_lib.php';
    $raw = trim((string)($in['coords'] ?? ''));
    if ($raw === '') { set_setting('shop_lat', ''); set_setting('shop_lng', ''); }
    else {
        if (!preg_match('/^\s*(-?\d{1,2}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*$/', $raw, $m) || abs((float)$m[1]) > 90 || abs((float)$m[2]) > 180) fail('bad_coords');
        set_setting('shop_lat', $m[1]); set_setting('shop_lng', $m[2]);
    }
    set_setting('nearby_text', clean((string)($in['text'] ?? ''), 120));
    refresh_all_cards();   // cards already in wallets pick up the location
    out(['ok' => true]);

case 'save_loyalty':
    $post(); need('owner');
    $need = (int)($in['need'] ?? 5); if ($need < 2 || $need > 30) fail('bad_need');
    set_setting('loyalty_on', !empty($in['on']) ? '1' : '0');
    set_setting('loyalty_need', (string)$need);
    set_setting('loyalty_unit', ($in['unit'] ?? '') === 'order' ? 'order' : 'cup');
    require_once __DIR__ . '/gwallet_lib.php';
    refresh_all_cards();   // cards already in wallets show the new rule
    out(['ok' => true]);

case 'save_commissions':
    $post(); need('owner');
    foreach (channels() as $ch) {
        $v = (float)($in[$ch] ?? 0); if ($v < 0 || $v > 100) fail('bad_pct');
        q('UPDATE channel_commissions SET pct = ? WHERE channel = ?', [$v, $ch]);
    }
    out(['ok' => true]);

case 'save_product':
    $post(); need('owner');
    $price = (float)($in['price'] ?? -1); if ($price < 0) fail('bad_amount');
    if (!empty($in['active']) && $price <= 0) fail('need_price');   // never sell a cup for 0
    q('UPDATE products SET price = ?, active = ? WHERE id = ?', [money($price), !empty($in['active']) ? 1 : 0, (int)($in['id'] ?? 0)]);
    if (array_key_exists('desc_ar', $in) || array_key_exists('desc_en', $in))
        q('UPDATE products SET desc_ar = ?, desc_en = ? WHERE id = ?', [clean((string)($in['desc_ar'] ?? ''), 300) ?: null, clean((string)($in['desc_en'] ?? ''), 300) ?: null, (int)($in['id'] ?? 0)]);
    out(['ok' => true]);

case 'product_add':   // owner: a new menu item (Karak Dose: in a section, optionally one row per size)
    $post(); need('owner');
    $ar = clean((string)($in['name_ar'] ?? ''), 120); $en = clean((string)($in['name_en'] ?? ''), 120) ?: $ar;
    if ($ar === '') fail('bad_name');
    $cat = clean((string)($in['cat'] ?? ''), 20) ?: null;
    $prices = is_array($in['prices'] ?? null) ? $in['prices'] : ['' => $in['price'] ?? 0];
    $sort = (int)(q('SELECT MAX(sort) m FROM products' . ($cat ? ' WHERE cat = ?' : ''), $cat ? [$cat] : [])->fetch()['m'] ?? 0) + 10;
    foreach ($prices as $size => $pr) {
        $size = (string)$size; if ($size !== '' && !isset(SIZE_NAMES[$size])) fail('bad_size');
        $pr = (float)$pr; if ($pr < 0) fail('bad_amount');
        q("INSERT INTO products (name_ar, name_en, img, price, sort, active, kind, cat, size) VALUES (?,?,'',?,?,?,?,?,?)",
          [$ar, $en, money($pr), $sort++, $pr > 0 ? 1 : 0, BIZ === 'karak' ? 'item' : 'cup', $cat, $size === '' ? null : $size]);
    }
    out(['ok' => true]);

case 'costing':   // owner: ingredients with their price per gram, and every product's recipe and cost
    need('owner');
    $ings = array_map(fn($r) => ['id' => (int)$r['id'], 'name_ar' => $r['name_ar'], 'name_en' => $r['name_en'], 'unit' => $r['unit'],
        'pack_price' => (float)$r['pack_price'], 'pack_qty' => (float)$r['pack_qty'], 'unit_cost' => (float)$r['unit_cost'], 'active' => (int)$r['active']],
        q('SELECT * FROM ingredients ORDER BY sort, id')->fetchAll());
    $cost = []; foreach ($ings as $i) $cost[$i['id']] = $i['unit_cost'];
    $rec = [];
    foreach (q('SELECT * FROM recipe_items ORDER BY id')->fetchAll() as $r) $rec[(int)$r['product_id']][] = ['ingredient_id' => (int)$r['ingredient_id'], 'qty' => (float)$r['qty']];
    $prods = [];
    foreach (q('SELECT * FROM products ORDER BY sort, id')->fetchAll() as $p) {
        $lines = $rec[(int)$p['id']] ?? [];
        $c = 0.0; foreach ($lines as $l) $c += $l['qty'] * ($cost[$l['ingredient_id']] ?? 0);
        $prods[] = ['id' => (int)$p['id'], 'name_ar' => $p['name_ar'], 'name_en' => $p['name_en'], 'price' => (float)$p['price'],
            'active' => (int)$p['active'], 'kind' => $p['kind'] ?? 'cup', 'recipe' => $lines, 'cost' => round($c, 3)];
    }
    $pur = array_map(fn($r) => ['id' => (int)$r['id'], 'date' => $r['purchase_date'], 'ingredient_id' => (int)$r['ingredient_id'], 'qty' => (float)$r['qty'],
        'price' => (float)$r['price'], 'note' => (string)($r['note'] ?? ''), 'expense' => $r['expense_id'] !== null],
        q('SELECT * FROM purchases ORDER BY purchase_date DESC, id DESC LIMIT 60')->fetchAll());
    out(['ingredients' => $ings, 'products' => $prods, 'purchases' => $pur]);

case 'ingredient_save':   // owner: add an ingredient, or change its name or what a pack costs
    $post(); need('owner');
    $id = (int)($in['id'] ?? 0);
    $nameAr = clean((string)($in['name_ar'] ?? ''), 60); $nameEn = clean((string)($in['name_en'] ?? ''), 60) ?: $nameAr;
    if ($nameAr === '') fail('bad_name');
    $unit = in_array($in['unit'] ?? 'g', ['g', 'pc'], true) ? $in['unit'] : 'g';
    $pp = (float)($in['pack_price'] ?? 0); $pq = (float)($in['pack_qty'] ?? 0);
    if ($pp < 0 || $pq < 0) fail('bad_amount');
    $uc = $pq > 0 ? $pp / $pq : 0;
    if ($id) q('UPDATE ingredients SET name_ar = ?, name_en = ?, unit = ?, pack_price = ?, pack_qty = ?, unit_cost = ?, active = ? WHERE id = ?',
        [$nameAr, $nameEn, $unit, money($pp), $pq, $uc, isset($in['active']) && !$in['active'] ? 0 : 1, $id]);
    else q('INSERT INTO ingredients (name_ar, name_en, unit, pack_price, pack_qty, unit_cost, sort) VALUES (?,?,?,?,?,?,?)',
        [$nameAr, $nameEn, $unit, money($pp), $pq, $uc, 100]);
    out(['ok' => true]);

case 'recipe_save':   // owner: grams of each ingredient in one product
    $post(); need('owner');
    $pid = (int)($in['product_id'] ?? 0);
    if (!q('SELECT 1 FROM products WHERE id = ?', [$pid])->fetch()) fail('not_found', 404);
    $items = is_array($in['items'] ?? null) ? $in['items'] : [];
    if (count($items) > 30) fail('invalid_items');
    $pdo = db(); $pdo->beginTransaction();
    try {
        q('DELETE FROM recipe_items WHERE product_id = ?', [$pid]);
        foreach ($items as $it) {
            $iid = (int)($it['ingredient_id'] ?? 0); $qty = (float)($it['qty'] ?? 0);
            if ($qty <= 0) continue;
            if (!q('SELECT 1 FROM ingredients WHERE id = ?', [$iid])->fetch()) fail('invalid_items');
            q('INSERT INTO recipe_items (product_id, ingredient_id, qty) VALUES (?,?,?)', [$pid, $iid, $qty]);
        }
        $pdo->commit();
    } catch (Throwable $e) { $pdo->rollBack(); throw $e; }
    out(['ok' => true]);

case 'purchase_add':   // owner: bought stock; updates the ingredient's price and (optionally) adds it to expenses
    $post(); need('owner');
    $ing = q('SELECT * FROM ingredients WHERE id = ?', [(int)($in['ingredient_id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    $qty = (float)($in['qty'] ?? 0); $price = (float)($in['price'] ?? -1);
    if ($qty <= 0 || $price < 0) fail('bad_amount');
    $date = valid_date($in['date'] ?? date('Y-m-d'));
    $note = clean((string)($in['note'] ?? ''), 120);
    $expId = null;
    if (!empty($in['as_expense'])) {
        $cat = $ing['unit'] === 'pc' ? 'أكواب وتغليف' : 'مواد خام (آساي وفواكه)';
        q('INSERT INTO expenses (expense_date, category, amount, note, created_at) VALUES (?,?,?,?,?)',
          [$date, $cat, money($price), clean($ing['name_ar'] . ' ' . rtrim(rtrim(number_format($qty, 3, '.', ''), '0'), '.') . ($ing['unit'] === 'pc' ? ' حبة' : ' غ') . ($note ? ' · ' . $note : ''), 120), now()]);
        $expId = (int)db()->lastInsertId();
        ext_emit('expense', $expId, 'created');
    }
    q('INSERT INTO purchases (purchase_date, ingredient_id, qty, price, note, expense_id, created_at) VALUES (?,?,?,?,?,?,?)',
      [$date, (int)$ing['id'], $qty, money($price), $note ?: null, $expId, now()]);
    q('UPDATE ingredients SET pack_price = ?, pack_qty = ?, unit_cost = ? WHERE id = ?', [money($price), $qty, $price / $qty, (int)$ing['id']]);
    out(['ok' => true]);

case 'purchase_delete':
    $post(); need('owner');
    $pr = q('SELECT * FROM purchases WHERE id = ?', [(int)($in['id'] ?? 0)])->fetch() ?: fail('not_found', 404);
    if ($pr['expense_id'] !== null) {
        $old = ext_on() ? ext_row('expense', (int)$pr['expense_id']) : null;
        q('DELETE FROM expenses WHERE id = ?', [(int)$pr['expense_id']]);
        if ($old) ext_emit('expense', (int)$pr['expense_id'], 'deleted', $old);
    }
    q('DELETE FROM purchases WHERE id = ?', [(int)$pr['id']]);
    out(['ok' => true]);

case 'usage':   // owner: for a period, what the sold cups used of each ingredient vs what was bought
    need('owner');
    $from = valid_date($_GET['from'] ?? ''); $to = valid_date($_GET['to'] ?? '');
    $rec = [];
    foreach (q('SELECT * FROM recipe_items')->fetchAll() as $r) $rec[(int)$r['product_id']][] = [(int)$r['ingredient_id'], (float)$r['qty']];
    $used = []; $sold = []; $revenue = 0.0; $noRecipe = [];
    foreach (q("SELECT items, total FROM orders WHERE day BETWEEN ? AND ? AND status <> 'cancelled'", [$from, $to])->fetchAll() as $o) {
        $revenue += (float)$o['total'];
        foreach (json_decode($o['items'], true) ?: [] as $it) {
            $pid = (int)($it['product_id'] ?? 0); $n = (int)($it['qty'] ?? 0);
            $sold[$pid] = ($sold[$pid] ?? 0) + $n;
            if (empty($rec[$pid])) { $noRecipe[$pid] = ($noRecipe[$pid] ?? 0) + $n; continue; }
            foreach ($rec[$pid] as [$iid, $g]) $used[$iid] = ($used[$iid] ?? 0) + $g * $n;
        }
    }
    $bought = [];
    foreach (q('SELECT ingredient_id, SUM(qty) q, SUM(price) p FROM purchases WHERE purchase_date BETWEEN ? AND ? GROUP BY ingredient_id', [$from, $to])->fetchAll() as $r)
        $bought[(int)$r['ingredient_id']] = [(float)$r['q'], (float)$r['p']];
    $rows = []; $cogs = 0.0;
    foreach (q('SELECT * FROM ingredients ORDER BY sort, id')->fetchAll() as $i) {
        $iid = (int)$i['id']; $u = $used[$iid] ?? 0; $b = $bought[$iid] ?? [0, 0];
        if (!$u && !$b[0]) continue;
        $cogs += $u * (float)$i['unit_cost'];
        $rows[] = ['id' => $iid, 'name_ar' => $i['name_ar'], 'unit' => $i['unit'], 'used' => round($u, 1), 'used_cost' => round($u * (float)$i['unit_cost'], 3),
                   'bought' => round($b[0], 1), 'bought_cost' => round($b[1], 3)];
    }
    $names = []; foreach (q('SELECT id, name_ar FROM products')->fetchAll() as $p) $names[(int)$p['id']] = $p['name_ar'];
    out(['ingredients' => $rows, 'revenue' => round($revenue, 3), 'cogs' => round($cogs, 3),
         'sold' => array_map(fn($pid, $n) => ['product_id' => $pid, 'name_ar' => $names[$pid] ?? '?', 'qty' => $n], array_keys($sold), $sold),
         'no_recipe' => array_map(fn($pid, $n) => ['name_ar' => $names[$pid] ?? '?', 'qty' => $n], array_keys($noRecipe), $noRecipe)]);

case 'stock':   // owner: for each ingredient, the last count, what was bought and used since, and what should be on the shelf now
    need('owner');
    out(stock_now());

case 'stock_count':   // owner: a stocktake; returns how far each count is from what the system expected
    $post(); need('owner');
    $items = is_array($in['items'] ?? null) ? $in['items'] : [];
    if (!$items) fail('invalid_items');
    $now = stock_now(); $exp = []; foreach ($now['ingredients'] as $r) $exp[$r['id']] = $r;
    $at = now(); $diff = [];
    foreach ($items as $it) {
        $iid = (int)($it['ingredient_id'] ?? 0); if (!isset($exp[$iid])) continue;
        if (!isset($it['qty']) || $it['qty'] === '' || $it['qty'] === null) continue;
        $qty = (float)$it['qty']; if ($qty < 0) fail('bad_amount');
        $e = $exp[$iid]['last_at'] ? $exp[$iid]['expected'] : null;   // nothing to compare on the first count
        q('INSERT INTO stock_counts (counted_at, ingredient_id, qty, expected) VALUES (?,?,?,?)', [$at, $iid, $qty, $e]);
        if ($e !== null) $diff[] = ['name_ar' => $exp[$iid]['name_ar'], 'unit' => $exp[$iid]['unit'], 'counted' => $qty, 'expected' => $e,
            'diff' => round($qty - $e, 1), 'value' => round(($qty - $e) * $exp[$iid]['unit_cost'], 3)];
    }
    out(['ok' => true, 'diff' => $diff, 'at' => $at]);

case 'save_topping':
    $post(); need('owner');
    $price = (float)($in['price'] ?? -1); if ($price < 0) fail('bad_amount');
    q('UPDATE toppings SET price = ?, active = ? WHERE id = ?', [money($price), !empty($in['active']) ? 1 : 0, (int)($in['id'] ?? 0)]);
    out(['ok' => true]);

case 'add_user':
    $post(); need('owner');
    $un = clean($in['username'] ?? '', 60); $pw = (string)($in['password'] ?? '');
    if (!preg_match('/^[A-Za-z0-9_.-]{3,60}$/', $un)) fail('bad_username');
    if (strlen($pw) < 6) fail('short_password');
    if (q('SELECT 1 FROM users WHERE username = ?', [$un])->fetch()) fail('username_taken');
    $role = ($in['role'] ?? '') === 'buyer' ? 'buyer' : 'staff';   // buyer = enters expenses only (has a float)
    q('INSERT INTO users (username, pass_hash, role, active, created_at) VALUES (?,?,?,1,?)', [$un, password_hash($pw, PASSWORD_DEFAULT), $role, now()]);
    out(['ok' => true]);

case 'user_update':
    $post(); $me = need('owner');
    $id = (int)($in['id'] ?? 0);
    if ($id === (int)$me['id']) fail('cannot_change_self');
    if (isset($in['password'])) {
        if (strlen((string)$in['password']) < 6) fail('short_password');
        q('UPDATE users SET pass_hash = ? WHERE id = ?', [password_hash((string)$in['password'], PASSWORD_DEFAULT), $id]);
    }
    if (isset($in['active'])) q('UPDATE users SET active = ? WHERE id = ?', [$in['active'] ? 1 : 0, $id]);
    out(['ok' => true]);

default:
    fail('unknown_action', 404);
}
} catch (PDOException $e) {
    error_log('acai api: ' . $e->getMessage());
    fail('server_error', 500);
}
