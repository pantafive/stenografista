(function () {
  'use strict';
  if (window.__steno || !window.RTCPeerConnection || !window.StenoTimeline) return;

  const { pickSpeaker, SpeakerTimeline } = window.StenoTimeline;
  const POLL_MS = 100;
  const OWNER_REFRESH_MS = 1000;
  const STALE_MS = 500;
  const TAG = '[Steno]';

  const NativePC = window.RTCPeerConnection;
  const pcs = new Map();
  let pcSeq = 0;

  const channels = [];
  const channelListeners = [];
  function emitChannel(ch, dir) {
    channels.push([ch, dir]);
    for (const cb of channelListeners) {
      try {
        cb(ch, dir);
      } catch (e) {
        console.debug(TAG, e);
      }
    }
  }

  class StenoPC extends NativePC {
    constructor(...args) {
      super(...args);
      pcs.set(this, ++pcSeq);
      this.addEventListener('datachannel', (e) => emitChannel(e.channel, 'remote'));
      console.debug(TAG, `peer connection #${pcSeq} created`);
    }

    createDataChannel(...args) {
      const ch = super.createDataChannel(...args);
      emitChannel(ch, 'local');
      return ch;
    }
  }
  Object.defineProperty(StenoPC, 'name', { value: 'RTCPeerConnection' });
  window.RTCPeerConnection = StenoPC;
  if (window.webkitRTCPeerConnection) window.webkitRTCPeerConnection = StenoPC;

  const perf0 = performance.now();
  const wall0 = Date.now();
  const epochNow = () => wall0 + (performance.now() - perf0);
  const timeline = new SpeakerTimeline();
  const startedAt = epochNow();
  const receivers = new Map();
  const levelSource = { csrc: 0, rtp: 0, analyser: 0 };
  const selfTimeline = new SpeakerTimeline();
  const senders = new Map();
  const mute = [];
  let sentAnyAudio = false;

  let owners = new Map();
  let ownersAt = 0;
  function refreshOwners(now) {
    if (now - ownersAt < OWNER_REFRESH_MS) return;
    ownersAt = now;
    const next = new Map();
    try {
      const room = window.APP && window.APP.conference && window.APP.conference._room;
      for (const p of (room && room.getParticipants()) || []) {
        for (const t of p.getTracks ? p.getTracks() : []) {
          if (t.getType && t.getType() === 'audio' && t.getTrack) {
            next.set(t.getTrack(), { id: p.getId(), name: p.getDisplayName && p.getDisplayName() });
          }
        }
      }
    } catch (e) {
      console.debug(TAG, 'jitsi owner lookup failed', e);
    }
    owners = next;
  }

  let audioCtx = null;
  function analyserLevel(state) {
    if (!state.analyser) {
      audioCtx = audioCtx || new AudioContext();
      const src = audioCtx.createMediaStreamSource(new MediaStream([state.track]));
      state.analyser = audioCtx.createAnalyser();
      state.analyser.fftSize = 1024;
      state.buf = new Float32Array(state.analyser.fftSize);
      src.connect(state.analyser);
    }
    if (audioCtx.state === 'suspended') audioCtx.resume().catch(() => {});
    state.analyser.getFloatTimeDomainData(state.buf);
    let sum = 0;
    for (const v of state.buf) sum += v * v;
    return Math.sqrt(sum / state.buf.length);
  }

  function shortId(id) {
    return id.replace(/[{}]/g, '').slice(0, 8);
  }

  function newest(list) {
    return list.reduce((a, b) => (!a || b.timestamp > a.timestamp ? b : a), null);
  }

  function ageMs(ts) {
    return Math.min(Math.abs(Date.now() - ts), Math.abs(performance.timeOrigin + performance.now() - ts), Math.abs(performance.now() - ts));
  }

  function poll() {
    const now = epochNow();
    refreshOwners(now);
    for (const [pc, pcId] of pcs) {
      if (pc.signalingState === 'closed') {
        pcs.delete(pc);
        continue;
      }
      for (const receiver of pc.getReceivers()) {
        const track = receiver.track;
        if (!track || track.kind !== 'audio' || track.readyState !== 'live') continue;
        let state = receivers.get(track);
        if (!state) {
          state = { track, pcId, key: `pc${pcId}/${shortId(track.id)}` };
          receivers.set(track, state);
          ownersAt = 0;
          console.log(TAG, `audio track found: ${state.key}`);
        }
        const ss = newest(receiver.getSynchronizationSources());
        const csrcs = receiver.getContributingSources ? receiver.getContributingSources() : [];
        const cs = newest(csrcs);
        const csFresh = cs && (!ss || cs.timestamp >= ss.timestamp - STALE_MS);
        let level = 0;
        if (ss && ageMs(ss.timestamp) < STALE_MS) {
          if (window.__stenoForceAnalyser) state.via = 'analyser';
          else if (csFresh && cs.audioLevel != null) state.via = 'csrc';
          else if (ss.audioLevel != null) state.via = 'rtp';
          else state.via = 'analyser';
          level = state.via === 'csrc' ? cs.audioLevel : state.via === 'rtp' ? ss.audioLevel : analyserLevel(state);
          levelSource[state.via]++;
        }
        const owner = owners.get(track);
        const key = pickSpeaker({
          csrcs,
          ssrcTimestamp: ss && ss.timestamp,
          ownerId: owner && owner.id,
          receiverKey: state.key,
        });
        if (owner) timeline.setName(key, owner.name);
        const meet = window.__steno && window.__steno.meet;
        const source = csFresh ? cs.source : ss && ss.source;
        const who = meet && source != null ? meet.lookup(source) : null;
        if (who && who.name) timeline.setName(key, who.name);
        state.speaker = key;
        state.level = level;
        state.csrcCount = csrcs.length;
        if (timeline.observe(key, level, now) === 'start') {
          console.log(TAG, `+${((now - startedAt) / 1000).toFixed(1)}s ▶ ${timeline.label(key)} (${key}, ${state.key})`);
        }
      }
    }
    timeline.tick(now);
    pollSelf(now);
  }

  function pollSelf(now) {
    let level = 0;
    let state = null;
    for (const [pc] of pcs) {
      for (const sender of pc.getSenders()) {
        const t = sender.track;
        if (sender.track === null && !state && sentAnyAudio) state = 'no-track';
        if (!t || t.kind !== 'audio' || t.readyState !== 'live') continue;
        sentAnyAudio = true;
        const st = senders.get(t) || { track: t };
        senders.set(t, st);
        const s = !t.enabled ? 'disabled' : t.muted ? 'muted' : 'sending';
        if (state !== 'sending') state = s;
        if (s === 'sending') level = Math.max(level, analyserLevel(st));
      }
    }
    if (state && (!mute.length || mute[mute.length - 1].state !== state)) mute.push({ t: Math.round(now), state });
    selfTimeline.observe('self', level, now);
    selfTimeline.tick(now);
  }

  setInterval(poll, POLL_MS);

  window.__steno = {
    _peerConnections: () => [...pcs],
    _onDataChannel(cb) {
      channelListeners.push(cb);
      for (const [ch, dir] of channels) cb(ch, dir);
    },
    _nativePrototype: NativePC.prototype,
    _startedAt: startedAt,
    _epochNow: epochNow,
    _late: document.readyState !== 'loading',
    rows() {
      return [...receivers.values()].map((s) => ({
        track: s.key,
        live: s.track.readyState,
        speaker: timeline.order.includes(s.speaker) || timeline.active.has(s.speaker) ? timeline.label(s.speaker) : null,
        key: s.speaker,
        level: s.level && +s.level.toFixed(3),
        levelVia: s.via,
        csrcs: s.csrcCount,
      }));
    },
    tracks() {
      const rows = this.rows();
      console.table(rows);
      return rows;
    },
    export() {
      timeline.tick(epochNow());
      const open = [...timeline.active].map(([key, seg]) => ({ key, startMs: Math.round(seg.start) }));
      selfTimeline.tick(epochNow());
      const me = this.meet ? this.meet.snapshot().users.find((u) => u.self) : null;
      const self = {
        name: me ? me.name || me.displayName : null,
        segments: selfTimeline.segments.map((x) => ({ startMs: Math.round(x.startMs), endMs: Math.round(x.endMs) })),
        speaking: selfTimeline.active.has('self'),
        mute: mute.slice(),
      };
      return { ...timeline.export({ host: location.host, startedAt: Math.round(startedAt), levelSource: { ...levelSource } }), open, self };
    }
  };
  console.log(TAG, 'speaker hook installed');
})();
