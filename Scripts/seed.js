// Kalaki dev seed — reproducible e-commerce dataset mirroring the approved design.
// Run via Scripts/seed.sh (mongosh). Idempotent: drops the databases it owns.
//
// Env knobs (read from the shell wrapper):
//   SCALE   1 = full design-parity dataset (orders 1.2M). 0.05 = fast smoke dataset.
//
// Requirement source: tasks/T31-live-qa-performance.md step 1.

/* global db, print, ObjectId, NumberDecimal, ISODate, BinData, UUID, Timestamp, Code, MinKey, MaxKey */

const SCALE = parseFloat(process.env.SCALE || '1');
const t0 = Date.now();

function scaled(n) { return Math.max(1, Math.round(n * SCALE)); }

const N_ORDERS = scaled(1200000);
const N_CUSTOMERS = scaled(88000);
const N_CARTS = scaled(12000);
const N_INVENTORY = scaled(4000);
const N_EVENTS = scaled(150000);

// Deterministic PRNG so reruns produce identical data (mulberry32).
let _s = 0x9e3779b9;
function rnd() {
  _s |= 0; _s = (_s + 0x6D2B79F5) | 0;
  let t = Math.imul(_s ^ (_s >>> 15), 1 | _s);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
}
function pick(a) { return a[Math.floor(rnd() * a.length)]; }
function int(min, max) { return min + Math.floor(rnd() * (max - min + 1)); }
function money(min, max) { return (min + rnd() * (max - min)).toFixed(2); }

const FIRST = ['Ava', 'Noah', 'Mia', 'Liam', 'Zoe', 'Ethan', 'Aria', 'Kai', 'Nina', 'Omar', 'Priya', 'Sven', 'Lucia', 'Hiro', 'Fatima', 'Diego'];
const LAST = ['Chen', 'Patel', 'Okafor', 'Novak', 'Silva', 'Haddad', 'Kim', 'Rossi', 'Dubois', 'Larsen', 'Ahmed', 'Mensah', 'Costa', 'Ivanov'];
const CITY = [['Lisbon', 'PT'], ['Austin', 'US'], ['Berlin', 'DE'], ['Pune', 'IN'], ['Osaka', 'JP'], ['Nairobi', 'KE'], ['Toronto', 'CA'], ['Lyon', 'FR']];
const STATUS = ['delivered', 'delivered', 'delivered', 'shipped', 'shipped', 'processing', 'pending', 'cancelled', 'refunded'];
const TIER = ['bronze', 'bronze', 'silver', 'gold', 'platinum'];
const CATEGORY = ['coffee', 'grinders', 'brewers', 'accessories', 'subscriptions', 'beans'];
const PRODUCT = ['Ethiopia Yirgacheffe', 'Colombia Huila', 'Kenya AA', 'Sumatra Mandheling', 'Brazil Cerrado', 'Hand Grinder Pro', 'Pour-Over Kettle', 'AeroPress Kit', 'Filter Papers 200ct', 'Cold Brew Carafe', 'Espresso Tamper', 'Scale v2'];
const COUPON = [null, null, null, null, 'WELCOME10', 'FREESHIP', 'BLACKFRIDAY', 'LOYAL20'];

const START_MS = new Date('2023-01-01T00:00:00Z').getTime();
const END_MS = new Date('2025-12-31T00:00:00Z').getTime();

// `unique` must be a per-document integer when the email feeds a unique index —
// random suffixes collide well before 88k customers (birthday problem).
function person(unique) {
  const first = pick(FIRST), last = pick(LAST);
  const [city, country] = pick(CITY);
  const suffix = unique === undefined ? int(1, 9999) : unique;
  return {
    name: `${first} ${last}`,
    email: `${first.toLowerCase()}.${last.toLowerCase()}${suffix}@example.com`,
    tier: pick(TIER),
    address: {
      line1: `${int(1, 999)} ${pick(['Maple', 'Cedar', 'Rua Augusta', 'Kaiser', 'MG Road', 'Sakura'])} St`,
      city: city,
      region: pick(['North', 'South', 'Central', 'West']),
      postal: String(int(10000, 99999)),
      country: country,
    },
  };
}

function bulk(coll, total, batchSize, make, label) {
  let done = 0;
  while (done < total) {
    const n = Math.min(batchSize, total - done);
    const batch = new Array(n);
    for (let i = 0; i < n; i++) batch[i] = make(done + i);
    coll.insertMany(batch, { ordered: false });
    done += n;
    if (done % 100000 === 0 || done === total) {
      print(`   ${label}: ${done.toLocaleString()} / ${total.toLocaleString()} (${((Date.now() - t0) / 1000).toFixed(0)}s)`);
    }
  }
}

// ---------------------------------------------------------------- shop
print('==> dropping shop / analytics / logs / playground');
db.getSiblingDB('shop').dropDatabase();
db.getSiblingDB('analytics').dropDatabase();
db.getSiblingDB('logs').dropDatabase();
db.getSiblingDB('playground').dropDatabase();

const shop = db.getSiblingDB('shop');

print(`==> shop.customers (${N_CUSTOMERS.toLocaleString()})`);
bulk(shop.customers, N_CUSTOMERS, 5000, function (i) {
  const p = person(i);
  return {
    _id: new ObjectId(),
    name: p.name,
    email: p.email,
    tier: p.tier,
    address: p.address,
    lifetimeValue: NumberDecimal(money(0, 12000)),
    orderCount: int(0, 140),
    signedUpAt: new Date(START_MS + Math.floor(rnd() * (END_MS - START_MS))),
    marketingOptIn: rnd() > 0.4,
    tags: [pick(['newsletter', 'vip', 'churn-risk', 'wholesale'])],
  };
}, 'customers');

print(`==> shop.inventory (${N_INVENTORY.toLocaleString()})`);
bulk(shop.inventory, N_INVENTORY, 2000, function (i) {
  return {
    _id: new ObjectId(),
    sku: `SKU-${String(100000 + i)}`,
    product: pick(PRODUCT),
    category: pick(CATEGORY),
    price: NumberDecimal(money(6, 480)),
    onHand: int(0, 900),
    reorderAt: int(10, 100),
    warehouse: pick(['ams-1', 'lis-2', 'blr-1', 'yyz-3']),
    active: rnd() > 0.08,
    updatedAt: new Date(END_MS - Math.floor(rnd() * 90 * 86400000)),
  };
}, 'inventory');

print(`==> shop.carts (${N_CARTS.toLocaleString()})`);
bulk(shop.carts, N_CARTS, 3000, function (i) {
  const n = int(1, 5);
  const items = [];
  for (let k = 0; k < n; k++) items.push({ sku: `SKU-${int(100000, 100000 + N_INVENTORY)}`, qty: int(1, 4) });
  return {
    _id: new ObjectId(),
    sessionId: `sess_${int(100000000, 999999999)}`,
    items: items,
    abandoned: rnd() > 0.55,
    updatedAt: new Date(END_MS - Math.floor(rnd() * 30 * 86400000)),
    subtotal: NumberDecimal(money(8, 900)),
  };
}, 'carts');

print(`==> shop.orders (${N_ORDERS.toLocaleString()}) — this is the big one`);
bulk(shop.orders, N_ORDERS, 5000, function (i) {
  const nItems = int(1, 6);
  const items = new Array(nItems);
  let total = 0;
  for (let k = 0; k < nItems; k++) {
    const price = parseFloat(money(6, 240));
    const qty = int(1, 4);
    total += price * qty;
    items[k] = {
      sku: `SKU-${int(100000, 100000 + N_INVENTORY)}`,
      name: pick(PRODUCT),
      category: pick(CATEGORY),
      qty: qty,
      price: NumberDecimal(price.toFixed(2)),
    };
  }
  const status = pick(STATUS);
  return {
    _id: new ObjectId(),
    orderNumber: 100000 + i,
    status: status,
    total: NumberDecimal(total.toFixed(2)),
    items: items,
    customer: person(),
    placedAt: new Date(START_MS + Math.floor(rnd() * (END_MS - START_MS))),
    paid: status !== 'pending' && status !== 'cancelled',
    coupon: pick(COUPON),
    shipping: { method: pick(['standard', 'express', 'pickup']), cost: NumberDecimal(money(0, 24)) },
  };
}, 'orders');

print('==> shop indexes');
shop.orders.createIndex({ placedAt: -1 }, { name: 'placedAt_-1' });
shop.orders.createIndex({ status: 1, placedAt: -1 }, { name: 'status_1_placedAt_-1' });
shop.orders.createIndex({ 'customer.email': 1 }, { name: 'customer.email_1' });
shop.orders.createIndex({ orderNumber: 1 }, { name: 'orderNumber_1', unique: true });
// Deliberately never-used index so the design's "unused index" warning has a subject.
shop.orders.createIndex({ 'shipping.method': 1, coupon: 1 }, { name: 'unused_shipping_coupon' });
shop.customers.createIndex({ email: 1 }, { name: 'email_1', unique: true });
shop.customers.createIndex({ tier: 1, lifetimeValue: -1 }, { name: 'tier_1_lifetimeValue_-1' });
shop.inventory.createIndex({ sku: 1 }, { name: 'sku_1', unique: true });
shop.inventory.createIndex({ category: 1, onHand: -1 }, { name: 'category_1_onHand_-1' });
shop.inventory.createIndex({ product: 'text' }, { name: 'product_text' });
shop.carts.createIndex({ updatedAt: -1 }, { name: 'updatedAt_-1', expireAfterSeconds: 60 * 60 * 24 * 365 * 5 });

print('==> shop.daily_revenue (view)');
shop.createView('daily_revenue', 'orders', [
  { $match: { paid: true } },
  { $group: { _id: { $dateToString: { format: '%Y-%m-%d', date: '$placedAt' } }, revenue: { $sum: { $toDecimal: '$total' } }, orders: { $sum: 1 } } },
  { $sort: { _id: -1 } },
]);

print('==> shop.reviews (schema validation subject)');
shop.createCollection('reviews', {
  validator: {
    $jsonSchema: {
      bsonType: 'object',
      required: ['sku', 'rating', 'body'],
      properties: {
        sku: { bsonType: 'string', description: 'must be a string and is required' },
        rating: { bsonType: 'int', minimum: 1, maximum: 5 },
        body: { bsonType: 'string', maxLength: 4000 },
      },
    },
  },
  validationLevel: 'moderate',
  validationAction: 'error',
});
bulk(shop.reviews, scaled(5000), 1000, function (i) {
  return { _id: new ObjectId(), sku: `SKU-${int(100000, 100000 + N_INVENTORY)}`, rating: int(1, 5), body: pick(['Great grind consistency.', 'Arrived late but tasty.', 'Would buy again.', 'Too oily for my taste.']), createdAt: new Date(END_MS - Math.floor(rnd() * 200 * 86400000)) };
}, 'reviews');

// ---------------------------------------------------------------- analytics
print('==> analytics');
const analytics = db.getSiblingDB('analytics');
bulk(analytics.events, N_EVENTS, 5000, function (i) {
  return {
    _id: new ObjectId(),
    type: pick(['page_view', 'add_to_cart', 'checkout', 'search', 'signup']),
    path: pick(['/', '/beans', '/beans/ethiopia', '/cart', '/checkout', '/account']),
    sessionId: `sess_${int(100000000, 999999999)}`,
    ts: new Date(END_MS - Math.floor(rnd() * 120 * 86400000)),
    durationMs: int(20, 90000),
    device: pick(['desktop', 'mobile', 'tablet']),
    experiment: rnd() > 0.7 ? { name: 'checkout_v3', variant: pick(['a', 'b']) } : null,
  };
}, 'events');
analytics.events.createIndex({ ts: -1 }, { name: 'ts_-1' });
analytics.events.createIndex({ type: 1, ts: -1 }, { name: 'type_1_ts_-1' });

print('==> analytics.metrics (time series)');
analytics.createCollection('metrics', {
  timeseries: { timeField: 'ts', metaField: 'meta', granularity: 'minutes' },
});
bulk(analytics.metrics, scaled(20000), 2000, function (i) {
  return { ts: new Date(END_MS - i * 60000), meta: { host: pick(['web-1', 'web-2', 'api-1']), metric: pick(['rps', 'latency_p95', 'cpu']) }, value: rnd() * 100 };
}, 'metrics');

// ---------------------------------------------------------------- logs (capped)
print('==> logs.app (capped)');
const logs = db.getSiblingDB('logs');
logs.createCollection('app', { capped: true, size: 64 * 1024 * 1024, max: 200000 });
bulk(logs.app, scaled(50000), 5000, function (i) {
  return { _id: new ObjectId(), level: pick(['info', 'info', 'info', 'warn', 'error', 'debug']), msg: pick(['request completed', 'cache miss', 'payment declined', 'retrying upstream', 'slow query']), service: pick(['api', 'worker', 'scheduler']), ts: new Date(END_MS - i * 1000), ctx: { requestId: `req_${int(1000000, 9999999)}`, ms: int(1, 5000) } };
}, 'logs.app');

// ------------------------------------------------- playground (type torture)
print('==> playground.mixed_types + monster docs');
const pg = db.getSiblingDB('playground');

pg.mixed_types.insertMany([
  { _id: 'all-types', str: 'hello', int32: 42, int64: NumberLong('9007199254740993'), dbl: 3.14159, dec: NumberDecimal('1234.56789012345678901234'), decNeg: NumberDecimal('-0.000000000000001'), decBig: NumberDecimal('9.999999999999999999999999999999999E+6144'), bool: true, nil: null, date: ISODate('2024-06-01T12:34:56.789Z'), oid: new ObjectId(), arr: [1, 'two', { three: 3 }, [4]], obj: { nested: { deeper: { deepest: 'bottom' } } }, bin: BinData(0, 'aGVsbG8gc2FtcGxl'), uuid: UUID('3b241101-e2bb-4255-8caf-4136c566a962'), rex: /^sample.*$/i, ts: Timestamp(1700000000, 1), code: Code('function () { return 1; }'), minK: MinKey(), maxK: MaxKey() },
  { _id: 'sparse-1', str: 'only a string here' },
  { _id: 'sparse-2', int32: 7, extra: { a: 1 } },
  { _id: 'conflict-type', value: 'string here' },
  { _id: 'conflict-type-2', value: 12345 },
  { _id: 'conflict-type-3', value: ISODate('2025-01-01T00:00:00Z') },
]);

// 200-field document (column-explosion stress for the table view).
const wide = { _id: 'wide-200' };
for (let i = 1; i <= 200; i++) wide['field_' + String(i).padStart(3, '0')] = (i % 3 === 0) ? int(0, 1000) : (i % 3 === 1 ? `value ${i}` : new Date(END_MS - i * 86400000));
pg.wide_docs.insertOne(wide);

// ~5 MB monster document (single-doc rendering stress).
const chunk = 'x'.repeat(100000); // 100 KB
const monster = { _id: 'monster-5mb', note: 'single ~5MB document for JSON/tree rendering stress', blobs: [] };
for (let i = 0; i < 50; i++) monster.blobs.push({ i: i, data: chunk });
pg.monster.insertOne(monster);

// Deep nesting for the tree view.
let deep = { leaf: 'bottom' };
for (let i = 0; i < 40; i++) deep = { ['level_' + i]: deep };
pg.deep_nesting.insertOne(Object.assign({ _id: 'deep-40' }, deep));

pg.createCollection('empty_collection');

print('==> summary');
[['shop', shop], ['analytics', analytics], ['logs', logs], ['playground', pg]].forEach(function (pair) {
  const name = pair[0], d = pair[1];
  d.getCollectionNames().sort().forEach(function (c) {
    let count = '-';
    try { count = d.getCollection(c).countDocuments({}); } catch (e) { count = 'n/a'; }
    print(`   ${name}.${c}: ${count}`);
  });
});
print(`==> seed complete in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
