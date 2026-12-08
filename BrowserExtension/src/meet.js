(function (root) {
  'use strict';

  const utf8 = new TextDecoder('utf-8', { fatal: true });

  function readVarint(buf, pos) {
    let result = 0;
    let shift = 0;
    for (;;) {
      if (pos >= buf.length) throw new Error('truncated varint');
      const b = buf[pos++];
      result += (b & 0x7f) * 2 ** shift;
      if (b < 0x80) return [result, pos];
      shift += 7;
      if (shift > 63) throw new Error('varint too long');
    }
  }

  function parse(buf) {
    const fields = new Map();
    let pos = 0;
    while (pos < buf.length) {
      let tag;
      [tag, pos] = readVarint(buf, pos);
      const field = Math.floor(tag / 8);
      const wire = tag & 7;
      if (field === 0) throw new Error('field 0');
      let value;
      if (wire === 0) [value, pos] = readVarint(buf, pos);
      else if (wire === 2) {
        let len;
        [len, pos] = readVarint(buf, pos);
        if (pos + len > buf.length) throw new Error('truncated bytes');
        value = buf.subarray(pos, pos + len);
        pos += len;
      } else if (wire === 1) {
        pos += 8;
        value = null;
      } else if (wire === 5) {
        pos += 4;
        value = null;
      } else throw new Error(`wire type ${wire}`);
      if (pos > buf.length) throw new Error('truncated fixed');
      if (!fields.has(field)) fields.set(field, []);
      fields.get(field).push(value);
    }
    return fields;
  }

  function text(v) {
    if (!(v instanceof Uint8Array) || !v.length) return null;
    try {
      const s = utf8.decode(v);
      return /^[^\u0000-\u0008\u000e-\u001f]+$/.test(s) ? s : null;
    } catch {
      return null;
    }
  }

  function first(fields, n) {
    const v = fields.get(n);
    return v ? v[0] : undefined;
  }

  function extract(bytes, depth = 0, out = { streams: [], users: [], pairs: [] }) {
    if (depth > 12) return out;
    let fields;
    try {
      fields = parse(bytes);
    } catch {
      return out;
    }
    const streamId = text(first(fields, 4));
    const deviceOf = text(first(fields, 6));
    if (streamId && /^\d{1,10}$/.test(streamId) && deviceOf) {
      out.streams.push({ streamId: Number(streamId), deviceId: deviceOf });
    }
    const deviceId = text(first(fields, 1));
    const fullName = text(first(fields, 2));
    if (deviceId && fullName && !fullName.includes('/devices/')) {
      const user = {
        deviceId,
        name: fullName,
        displayName: text(first(fields, 29)),
        self: fields.has(7),
      };
      if (deviceId.includes('/devices/')) out.users.push(user);
      else if (deviceId.length <= 200 && !/\s/.test(deviceId)) out.pairs.push(user);
    }
    for (const values of fields.values()) {
      for (const v of values) if (v instanceof Uint8Array && v.length > 1) extract(v, depth + 1, out);
    }
    return out;
  }

  async function inflate(bytes) {
    for (const format of ['gzip', 'deflate', 'deflate-raw']) {
      try {
        const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream(format));
        return new Uint8Array(await new Response(stream).arrayBuffer());
      } catch {
        continue;
      }
    }
    return null;
  }

  function base64Bytes(s) {
    const bin = atob(s.trim());
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  const api = { parse, extract, inflate, base64Bytes };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;

  const steno = root.__steno;
  if (!steno || steno.meet) return;
  const streams = new Map();
  const users = new Map();
  const pairs = new Map();
  function absorb(found) {
    for (const s of found.streams) streams.set(s.streamId, s);
    for (const u of found.users) users.set(u.deviceId, { ...users.get(u.deviceId), ...u });
    for (const u of found.pairs) if (pairs.size < 2000 || pairs.has(u.deviceId)) pairs.set(u.deviceId, u);
  }

  function toBytes(data) {
    if (data instanceof ArrayBuffer) return Promise.resolve(new Uint8Array(data));
    if (ArrayBuffer.isView(data)) return Promise.resolve(new Uint8Array(data.buffer, data.byteOffset, data.byteLength));
    if (data instanceof Blob) return data.arrayBuffer().then((b) => new Uint8Array(b));
    return Promise.resolve(null);
  }

  steno.onDataChannel((ch) => {
    if (ch.label !== 'collections') return;
    ch.addEventListener('message', async (e) => {
      const raw = await toBytes(e.data);
      if (!raw) return;
      absorb(extract((await inflate(raw)) || raw));
    });
  });

  const nativeFetch = root.fetch;
  root.fetch = function (input) {
    const response = nativeFetch.apply(this, arguments);
    const url = input && typeof input === 'object' && 'url' in input ? input.url : String(input);
    if (url.includes('SyncMeetingSpaceCollections')) {
      response
        .then((res) => res.clone().text())
        .then((body) => absorb(extract(base64Bytes(body))))
        .catch(() => {});
    }
    return response;
  };

  function tileName(deviceId) {
    const tile = document.querySelector(`[data-participant-id="${CSS.escape(deviceId)}"]`);
    const el = tile && tile.querySelector('span.notranslate');
    return el ? el.textContent.trim() || null : null;
  }

  steno.meet = {
    lookup(source) {
      const s = streams.get(source);
      if (!s) return null;
      const u = users.get(s.deviceId) || pairs.get(s.deviceId);
      return { name: (u && (u.name || u.displayName)) || tileName(s.deviceId) };
    },
    selfName() {
      const me = [...users.values()].find((u) => u.self);
      return me ? me.name || me.displayName : null;
    },
  };
})(globalThis);
