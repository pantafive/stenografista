(function () {
  'use strict';
  if (window.__steno || !window.RTCPeerConnection || !window.StenoTimeline) return;

  const { DEFAULTS, pickSpeaker, SpeakerTimeline } = window.StenoTimeline;
  const POLL_MS = 100;
  const OWNER_REFRESH_MS = 1000;
  const STALE_MS = DEFAULTS.staleMs;

  const NativePC = window.RTCPeerConnection;
  const pcs = new Map();
  let pcSeq = 0;

  const channelListeners = [];
  function emitChannel(ch) {
    for (const cb of channelListeners) {
      try {
        cb(ch);
      } catch {
        continue;
      }
    }
  }

  class StenoPC extends NativePC {
    constructor(...args) {
      super(...args);
      pcs.set(this, ++pcSeq);
      this.addEventListener('datachannel', (e) => emitChannel(e.channel));
    }

    createDataChannel(...args) {
      const ch = super.createDataChannel(...args);
      emitChannel(ch);
      return ch;
    }
  }
  Object.defineProperty(StenoPC, 'name', { value: 'RTCPeerConnection' });

  const encoded = new WeakMap();
  const nativeEncodedStreams = window.RTCRtpReceiver && RTCRtpReceiver.prototype.createEncodedStreams;
  if (nativeEncodedStreams) {
    RTCRtpReceiver.prototype.createEncodedStreams = function (...args) {
      const streams = nativeEncodedStreams.apply(this, args);
      if (!this.track || this.track.kind !== 'audio') return streams;
      const info = { at: 0, ssrc: null, peak: 0, csrcs: new Map() };
      encoded.set(this, info);
      const peek = new TransformStream({
        transform(frame, out) {
          let meta = null;
          try {
            meta = frame.getMetadata();
          } catch {
            meta = null;
          }
          out.enqueue(frame);
          if (meta && typeof meta.audioLevel === 'number') recordFrame(info, meta);
        },
      });
      return { readable: streams.readable.pipeThrough(peek), writable: streams.writable };
    };
  }
  function recordFrame(info, meta) {
    const at = Date.now();
    info.at = at;
    info.ssrc = meta.synchronizationSource;
    info.peak = Math.max(info.peak, meta.audioLevel);
    for (const source of meta.contributingSources || []) {
      const c = info.csrcs.get(source) || { at, peak: 0 };
      info.csrcs.set(source, { at, peak: Math.max(c.peak, meta.audioLevel) });
    }
  }

  window.RTCPeerConnection = StenoPC;
  if (window.webkitRTCPeerConnection) window.webkitRTCPeerConnection = StenoPC;

  const perf0 = performance.now();
  const wall0 = Date.now();
  const epochNow = () => wall0 + (performance.now() - perf0);
  const timeline = new SpeakerTimeline();
  const startedAt = epochNow();
  const receivers = new Map();
  const levelSource = { csrc: 0, rtp: 0, analyser: 0, encoded: 0 };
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
    } catch {
      return;
    }
    owners = next;
  }

  let audioCtx = null;
  function analyserLevel(state) {
    if (!state.analyser) {
      audioCtx = audioCtx || new AudioContext();
      state.source = audioCtx.createMediaStreamSource(new MediaStream([state.track]));
      state.analyser = audioCtx.createAnalyser();
      state.analyser.fftSize = 1024;
      state.buf = new Float32Array(state.analyser.fftSize);
      state.source.connect(state.analyser);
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

  function resetPeaks(frames) {
    frames.peak = 0;
    for (const [source, c] of frames.csrcs) {
      if (Date.now() - c.at >= STALE_MS) frames.csrcs.delete(source);
      else c.peak = 0;
    }
  }

  function measure(state, ss, cs, fromFrames) {
    if (fromFrames) return ['encoded', ss.audioLevel];
    if (cs && cs.audioLevel != null) return ['csrc', cs.audioLevel];
    if (ss.audioLevel != null) return ['rtp', ss.audioLevel];
    return ['analyser', analyserLevel(state)];
  }

  function forgetEnded(states) {
    for (const [track, state] of states) {
      if (track.readyState !== 'ended') continue;
      if (state.source) state.source.disconnect();
      states.delete(track);
    }
  }

  function poll() {
    const now = epochNow();
    refreshOwners(now);
    forgetEnded(receivers);
    forgetEnded(senders);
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
        }
        const frames = encoded.get(receiver);
        let ss = newest(receiver.getSynchronizationSources());
        let csrcs = receiver.getContributingSources ? receiver.getContributingSources() : [];
        const fromFrames = !!frames && (!ss || ageMs(ss.timestamp) >= STALE_MS) && Date.now() - frames.at < STALE_MS;
        if (fromFrames) {
          ss = { source: frames.ssrc, timestamp: frames.at, audioLevel: frames.peak };
          csrcs = [...frames.csrcs].map(([source, c]) => ({ source, timestamp: c.at, audioLevel: c.peak }));
        }
        if (frames) resetPeaks(frames);
        const cs = newest(csrcs);
        const csFresh = cs && (!ss || cs.timestamp >= ss.timestamp - STALE_MS);
        let level = 0;
        if (ss && ageMs(ss.timestamp) < STALE_MS) {
          const [via, value] = measure(state, ss, csFresh ? cs : null, fromFrames);
          levelSource[via]++;
          level = value;
        }
        const owner = owners.get(track);
        const key = pickSpeaker({
          csrcs,
          ssrcTimestamp: ss && ss.timestamp,
          ownerId: owner && owner.id,
          receiverKey: state.key,
        });
        if (owner) timeline.setName(key, owner.name);
        const meet = steno.meet;
        const source = csFresh ? cs.source : ss && ss.source;
        const who = meet && source != null ? meet.lookup(source) : null;
        if (who && who.name) timeline.setName(key, who.name);
        timeline.observe(key, level, now);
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

  const steno = {
    late: document.readyState !== 'loading',
    epochNow,
    inCall: () => pcs.size > 0,
    remoteTracks: () => [...receivers.values()].filter((s) => s.track.readyState === 'live').length,
    onDataChannel(cb) {
      channelListeners.push(cb);
    },
    export() {
      timeline.tick(epochNow());
      const open = [...timeline.active].map(([key, seg]) => ({ key, startMs: Math.round(seg.start) }));
      selfTimeline.tick(epochNow());
      const self = {
        name: steno.meet ? steno.meet.selfName() : null,
        segments: selfTimeline.segments.map((x) => ({ startMs: Math.round(x.startMs), endMs: Math.round(x.endMs) })),
        speaking: selfTimeline.active.has('self'),
        mute: mute.slice(),
      };
      return { ...timeline.export({ host: location.host, startedAt: Math.round(startedAt), levelSource: { ...levelSource } }), open, self };
    },
  };
  window.__steno = steno;
  setInterval(poll, POLL_MS);
})();
