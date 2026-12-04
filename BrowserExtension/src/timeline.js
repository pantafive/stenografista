(function (root) {
  'use strict';

  const DEFAULTS = { threshold: 0.02, hangoverMs: 400, minSegmentMs: 200, staleMs: 500 };

  function pickSpeaker({ csrcs, ssrcTimestamp, ownerId, receiverKey }, staleMs = DEFAULTS.staleMs) {
    if (csrcs && csrcs.length) {
      const newest = csrcs.reduce((a, b) => (b.timestamp > a.timestamp ? b : a));
      if (ssrcTimestamp == null || newest.timestamp >= ssrcTimestamp - staleMs) {
        return `csrc:${newest.source}`;
      }
    }
    if (ownerId) return `owner:${ownerId}`;
    return `rx:${receiverKey}`;
  }

  class SpeakerTimeline {
    constructor(options = {}) {
      this.opts = { ...DEFAULTS, ...options };
      this.active = new Map();
      this.segments = [];
      this.names = new Map();
      this.order = [];
    }

    setName(key, name) {
      if (name) this.names.set(key, name);
    }

    observe(key, level, now) {
      if (!(level >= this.opts.threshold)) return null;
      const seg = this.active.get(key);
      if (seg) {
        seg.lastLoud = now;
        return null;
      }
      this.active.set(key, { start: now, lastLoud: now });
      if (!this.order.includes(key)) this.order.push(key);
      return 'start';
    }

    tick(now) {
      const closed = [];
      for (const [key, seg] of this.active) {
        if (now - seg.lastLoud > this.opts.hangoverMs) closed.push(this._close(key, seg));
      }
      return closed.filter(Boolean);
    }

    flush() {
      const closed = [];
      for (const [key, seg] of this.active) closed.push(this._close(key, seg));
      return closed.filter(Boolean);
    }

    _close(key, seg) {
      this.active.delete(key);
      if (seg.lastLoud - seg.start < this.opts.minSegmentMs) {
        const spoke = this.segments.some((s) => s.key === key);
        if (!spoke && this.order[this.order.length - 1] === key) this.order.pop();
        return null;
      }
      const out = { key, startMs: seg.start, endMs: seg.lastLoud };
      this.segments.push(out);
      return out;
    }

    label(key) {
      const name = this.names.get(key);
      if (name) return name;
      let n = this.order.indexOf(key);
      if (n < 0) n = this.order.length;
      return `Speaker ${n + 1}`;
    }

    export(meta = {}) {
      const segments = [...this.segments].sort((a, b) => a.startMs - b.startMs);
      return {
        ...meta,
        clock: 'epoch-ms',
        speakers: this.order
          .filter((key) => segments.some((s) => s.key === key))
          .map((key) => ({ key, label: this.label(key), name: this.names.get(key) || null })),
        segments: segments.map((s) => ({ speaker: this.label(s.key), key: s.key, startMs: Math.round(s.startMs), endMs: Math.round(s.endMs) })),
      };
    }
  }

  const api = { DEFAULTS, pickSpeaker, SpeakerTimeline };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else root.StenoTimeline = api;
})(typeof globalThis !== 'undefined' ? globalThis : this);
