const test = require('node:test');
const assert = require('node:assert/strict');
const { pickSpeaker, SpeakerTimeline } = require('../src/timeline.js');

function feed(tl, events, step = 100, until) {
  const end = until ?? Math.max(...events.map((e) => e.to)) + 1000;
  for (let t = 0; t <= end; t += step) {
    for (const e of events) tl.observe(e.key, t >= e.from && t < e.to ? 0.3 : 0.001, t);
    tl.tick(t);
  }
  tl.flush();
  return tl.segments.map((s) => [s.key, s.startMs, s.endMs]);
}

test('one receiver per speaker gives one segment per turn, overlap allowed', () => {
  const tl = new SpeakerTimeline();
  const segs = feed(tl, [
    { key: 'a', from: 0, to: 2000 },
    { key: 'b', from: 2500, to: 4500 },
    { key: 'a', from: 4000, to: 5000 },
  ]);
  assert.deepEqual(segs, [
    ['a', 0, 1900],
    ['b', 2500, 4400],
    ['a', 4000, 4900],
  ]);
});

test('pause shorter than hangover keeps one segment; blip shorter than minimum is dropped', () => {
  const tl = new SpeakerTimeline({ hangoverMs: 400, minSegmentMs: 200 });
  const segs = feed(tl, [
    { key: 'a', from: 0, to: 1000 },
    { key: 'a', from: 1300, to: 2000 },
    { key: 'b', from: 3000, to: 3100 },
  ]);
  assert.deepEqual(segs, [['a', 0, 1900]]);
});

test('reused slot is attributed to the newest contributing source', () => {
  const csrcs = [
    { source: 11, timestamp: 1000 },
    { source: 22, timestamp: 5000 },
  ];
  assert.equal(pickSpeaker({ csrcs, ssrcTimestamp: 5000, receiverKey: 'r' }), 'csrc:22');
});

test('contributing source older than the slot audio is ignored', () => {
  const csrcs = [{ source: 11, timestamp: 1000 }];
  assert.equal(pickSpeaker({ csrcs, ssrcTimestamp: 5000, ownerId: 'p1', receiverKey: 'r' }), 'owner:p1');
  assert.equal(pickSpeaker({ csrcs, ssrcTimestamp: 5000, receiverKey: 'r' }), 'rx:r');
});

test('labels: page names win, others numbered by first speech', () => {
  const tl = new SpeakerTimeline();
  feed(tl, [
    { key: 'x', from: 0, to: 1000 },
    { key: 'y', from: 2000, to: 3000 },
  ]);
  tl.setName('y', 'Alice');
  const out = tl.export();
  assert.deepEqual(
    out.speakers.map((s) => s.label),
    ['Speaker 1', 'Alice'],
  );
  assert.equal(out.segments[1].speaker, 'Alice');
});

test('numbers follow who started first, even when the later starter finishes first', () => {
  const tl = new SpeakerTimeline();
  feed(tl, [
    { key: 'a', from: 0, to: 3000 },
    { key: 'b', from: 500, to: 1000 },
  ]);
  assert.equal(tl.label('a'), 'Speaker 1');
  assert.equal(tl.label('b'), 'Speaker 2');
});
