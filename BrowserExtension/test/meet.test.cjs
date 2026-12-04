const test = require('node:test');
const assert = require('node:assert/strict');
const zlib = require('node:zlib');
const { extract, inflate, base64Bytes } = require('../src/meet.js');
const { SpeakerTimeline } = require('../src/timeline.js');

function varint(n) {
  const out = [];
  while (n > 0x7f) {
    out.push((n & 0x7f) | 0x80);
    n = Math.floor(n / 128);
  }
  out.push(n);
  return out;
}
function encode(msg) {
  const out = [];
  for (const [field, raw] of Object.entries(msg)) {
    for (const v of Array.isArray(raw) ? raw : [raw]) {
      if (typeof v === 'number') out.push(...varint(field * 8), ...varint(v));
      else {
        const bytes = typeof v === 'string' ? [...Buffer.from(v)] : encode(v);
        out.push(...varint(field * 8 + 2), ...varint(bytes.length), ...bytes);
      }
    }
  }
  return out;
}

const DEV = 'spaces/abc/devices/7';
const collectionEvent = Uint8Array.from(
  encode({
    1: {
      2: {
        3: { 2: [{ 2: 1, 4: '3405691582', 6: DEV, 10: { 1: 0 } }, { 2: 2, 4: '999', 6: DEV }] },
        13: { 1: { 1: { 1: 4 }, 2: [{ 1: DEV, 2: 'Alice Example', 4: 1, 29: 'Alice' }] } },
      },
    },
  }),
);

test('collections event yields audio and video outputs and the user record', () => {
  const out = extract(collectionEvent);
  assert.deepEqual(out.streams, [
    { streamId: 3405691582, deviceId: DEV, type: 1 },
    { streamId: 999, deviceId: DEV, type: 2 },
  ]);
  assert.deepEqual(out.users, [{ deviceId: DEV, name: 'Alice Example', displayName: 'Alice', self: false, avatar: null, accountKey: null }]);
});

test('gzip and zlib channel payloads and base64 roster both decode', async () => {
  const inflated = await inflate(Uint8Array.from(zlib.deflateSync(collectionEvent)));
  assert.deepEqual(inflated, collectionEvent);
  assert.deepEqual(await inflate(Uint8Array.from(zlib.gzipSync(collectionEvent))), collectionEvent);
  const roster = Uint8Array.from(encode({ 2: { 2: { 2: [{ 1: DEV, 2: 'Alice Example', 7: 'uuid-self' }] } } }));
  const users = extract(base64Bytes(Buffer.from(roster).toString('base64'))).users;
  assert.deepEqual(users, [{ deviceId: DEV, name: 'Alice Example', displayName: null, self: true, avatar: null, accountKey: null }]);
});

test('garbage and truncated input give nothing, without throwing', () => {
  assert.deepEqual(extract(Uint8Array.from([0xff, 0xff, 0xff])), { streams: [], users: [], pairs: [] });
  assert.deepEqual(extract(collectionEvent.subarray(0, 20)).streams, []);
});

test('a name announced mid-speech attaches to the whole speaker without splitting it', () => {
  const tl = new SpeakerTimeline();
  for (let t = 0; t <= 3000; t += 100) {
    tl.observe('csrc:42', t < 2000 ? 0.3 : 0.001, t);
    if (t === 1000) tl.setName('csrc:42', 'Alice Example');
    tl.tick(t);
  }
  const out = tl.export();
  assert.deepEqual(out.speakers.map((s) => s.label), ['Alice Example']);
  assert.deepEqual(out.segments.map((s) => [s.speaker, s.startMs, s.endMs]), [['Alice Example', 0, 1900]]);
});
