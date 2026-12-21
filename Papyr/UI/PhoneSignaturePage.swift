/// The page the iPhone loads: self-contained, draws with a finger and sends the strokes back encrypted.
/// Plain http on a LAN address has no WebCrypto, so ChaCha20-Poly1305 is done in script. The encryption hides the
/// signature from listeners; it cannot protect the page itself against someone who can change traffic on the network.
enum PhoneSignaturePage {
    static func html(nonce: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
        <meta name="color-scheme" content="light dark">
        <meta name="format-detection" content="telephone=no">
        <link rel="icon" href="data:,">
        <title>Sign</title>
        <style nonce="\(nonce)">
        * { box-sizing: border-box; margin: 0; padding: 0; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; -webkit-tap-highlight-color: transparent; }
        html, body { position: fixed; inset: 0; overflow: hidden; overscroll-behavior: none; }
        body { background: #f2f2f7; color: #1c1c1e; font: 17px -apple-system, system-ui, sans-serif; }
        main { position: absolute; inset: 0; display: flex; flex-direction: column; gap: 12px;
          padding: max(12px, env(safe-area-inset-top)) max(12px, env(safe-area-inset-right)) max(12px, env(safe-area-inset-bottom)) max(12px, env(safe-area-inset-left)); }
        #pad { flex: 1; min-height: 0; position: relative; background: #fff; border-radius: 16px; overflow: hidden; }
        canvas { position: absolute; inset: 0; width: 100%; height: 100%; touch-action: none; }
        nav { display: flex; align-items: center; gap: 12px; }
        #status { flex: 1; text-align: center; font-size: 14px; opacity: .7; }
        button { font: 600 17px -apple-system, system-ui, sans-serif; border: 0; border-radius: 12px; padding: 13px 26px; background: #e3e3e8; color: inherit; touch-action: manipulation; }
        #done { background: #007aff; color: #fff; }
        button:disabled { opacity: .4; }
        #message { position: absolute; inset: 0; display: flex; align-items: center; justify-content: center; text-align: center; padding: 32px; font-size: 20px; }
        [hidden] { display: none !important; }
        @media (prefers-color-scheme: dark) { body { background: #000; color: #f2f2f7; } button { background: #2c2c2e; } #done { background: #0a84ff; } }
        </style>
        </head>
        <body>
        <main id="sign">
          <div id="pad"><canvas id="canvas" aria-label="Signature field"></canvas></div>
          <nav><button id="clear">Clear</button><div id="status">Sign with your finger</div><button id="done" disabled>Done</button></nav>
        </main>
        <div id="message" hidden></div>
        <script nonce="\(nonce)">
        \(script)
        </script>
        </body>
        </html>
        """
    }

    private static let script = #"""
    'use strict';
    function chachaBlock(key, counter, nonce) {
      const k = new DataView(key.buffer, key.byteOffset), n = new DataView(nonce.buffer, nonce.byteOffset);
      const s = new Uint32Array(16);
      s.set([0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]);
      for (let i = 0; i < 8; i++) s[4 + i] = k.getUint32(4 * i, true);
      s[12] = counter;
      for (let i = 0; i < 3; i++) s[13 + i] = n.getUint32(4 * i, true);
      const x = s.slice();
      const rot = (v, c) => (v << c) | (v >>> (32 - c));
      const quarter = (a, b, c, d) => {
        x[a] += x[b]; x[d] = rot(x[d] ^ x[a], 16); x[c] += x[d]; x[b] = rot(x[b] ^ x[c], 12);
        x[a] += x[b]; x[d] = rot(x[d] ^ x[a], 8); x[c] += x[d]; x[b] = rot(x[b] ^ x[c], 7);
      };
      for (let i = 0; i < 10; i++) {
        quarter(0, 4, 8, 12); quarter(1, 5, 9, 13); quarter(2, 6, 10, 14); quarter(3, 7, 11, 15);
        quarter(0, 5, 10, 15); quarter(1, 6, 11, 12); quarter(2, 7, 8, 13); quarter(3, 4, 9, 14);
      }
      const out = new DataView(new ArrayBuffer(64));
      for (let i = 0; i < 16; i++) out.setUint32(4 * i, (x[i] + s[i]) >>> 0, true);
      return new Uint8Array(out.buffer);
    }
    function littleEndian(bytes) {
      let v = 0n;
      for (let i = bytes.length - 1; i >= 0; i--) v = (v << 8n) | BigInt(bytes[i]);
      return v;
    }
    function poly1305(key, data) {
      const r = littleEndian(key.subarray(0, 16)) & 0x0ffffffc0ffffffc0ffffffc0fffffffn;
      const p = (1n << 130n) - 5n;
      let a = 0n;
      for (let i = 0; i < data.length; i += 16) {
        const block = data.subarray(i, i + 16);
        a = ((a + littleEndian(block) + (1n << BigInt(8 * block.length))) * r) % p;
      }
      a += littleEndian(key.subarray(16, 32));
      const tag = new Uint8Array(16);
      for (let i = 0; i < 16; i++) { tag[i] = Number(a & 255n); a >>= 8n; }
      return tag;
    }
    // ChaCha20-Poly1305 (RFC 8439, no extra data): nonce, ciphertext, tag.
    function seal(key, nonce, plain) {
      const size = plain.length, padded = Math.ceil(size / 16) * 16;
      const out = new Uint8Array(12 + size + 16);
      out.set(nonce);
      for (let i = 0; i < size; i += 64) {
        const stream = chachaBlock(key, 1 + i / 64, nonce);
        for (let j = 0; j < 64 && i + j < size; j++) out[12 + i + j] = plain[i + j] ^ stream[j];
      }
      const mac = new Uint8Array(padded + 16);
      mac.set(out.subarray(12, 12 + size));
      new DataView(mac.buffer).setUint32(padded + 8, size, true);
      out.set(poly1305(chachaBlock(key, 0, nonce).subarray(0, 32), mac), 12 + size);
      return out;
    }
    function readKey() {
      try {
        const bytes = atob(location.hash.slice(1).replace(/-/g, '+').replace(/_/g, '/'));
        return bytes.length === 32 ? Uint8Array.from(bytes, c => c.charCodeAt(0)) : null;
      } catch (e) { return null; }
    }

    const $ = id => document.getElementById(id);
    const canvas = $('canvas'), context = canvas.getContext('2d');
    const limit = 50000;
    // Strokes stay as drawn; `shown` only maps them onto the screen: screen = point * k + (x, y).
    let strokes = [], count = 0, active = null, width = 0, height = 0, sending = false;
    let shown = { k: 1, x: 0, y: 0 };

    function redraw() {
      const ratio = window.devicePixelRatio || 1;
      context.setTransform(ratio, 0, 0, ratio, 0, 0);
      context.clearRect(0, 0, width, height);
      context.fillStyle = '#d1d1d6';
      context.fillRect(24, Math.round(height * 0.7), width - 48, 1);
      context.setTransform(ratio * shown.k, 0, 0, ratio * shown.k, ratio * shown.x, ratio * shown.y);
      context.strokeStyle = context.fillStyle = '#0f1f73';
      context.lineWidth = 3 / shown.k; context.lineCap = context.lineJoin = 'round';
      for (const s of strokes) {
        context.beginPath();
        context.moveTo(s[0], s[1]);
        for (let i = 2; i + 3 < s.length; i += 2) context.quadraticCurveTo(s[i], s[i + 1], (s[i] + s[i + 2]) / 2, (s[i + 1] + s[i + 3]) / 2);
        context.lineTo(s[s.length - 2], s[s.length - 1]);
        context.stroke();
      }
    }
    // Turning the phone keeps the drawing: as drawn while it fits, else scaled down and centred.
    function fit() {
      let left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity;
      for (const s of strokes) for (let i = 0; i < s.length; i += 2) {
        left = Math.min(left, s[i]); right = Math.max(right, s[i]);
        top = Math.min(top, s[i + 1]); bottom = Math.max(bottom, s[i + 1]);
      }
      if (!strokes.length || (left >= 0 && top >= 0 && right <= width && bottom <= height)) return { k: 1, x: 0, y: 0 };
      const k = Math.min(1, (width - 32) / Math.max(right - left, 1), (height - 32) / Math.max(bottom - top, 1));
      return { k: k, x: width / 2 - k * (left + right) / 2, y: height / 2 - k * (top + bottom) / 2 };
    }
    function resize() {
      const w = canvas.clientWidth, h = canvas.clientHeight, ratio = window.devicePixelRatio || 1;
      if (!w || !h) return;
      const turned = w !== width || h !== height;
      width = w; height = h;
      if (turned) shown = fit();
      canvas.width = Math.round(w * ratio); canvas.height = Math.round(h * ratio);
      redraw();
    }
    function add(stroke, event) {
      if (count >= limit) return;
      const box = canvas.getBoundingClientRect();
      stroke.push((event.clientX - box.left - shown.x) / shown.k, (event.clientY - box.top - shown.y) / shown.k);
      count++;
    }
    // Rounded to a tenth: even `limit` points stay far below what the Mac accepts.
    function payload() {
      return new TextEncoder().encode(JSON.stringify({ s: strokes.map(s => s.map(v => Math.round(v * 10) / 10)) }));
    }
    function update() { $('done').disabled = sending || count <= 3; }

    canvas.addEventListener('pointerdown', e => {
      e.preventDefault();
      if (active !== null || sending) return;
      if (count > limit - 2) { $('status').textContent = 'The drawing is full. Clear it to start again.'; return; }  // a tap takes two
      active = e.pointerId;
      try { canvas.setPointerCapture(e.pointerId); } catch (error) {}
      strokes.push([]);
      add(strokes[strokes.length - 1], e);
      redraw();
    });
    canvas.addEventListener('pointermove', e => {
      if (e.pointerId !== active) return;
      e.preventDefault();
      const events = e.getCoalescedEvents ? e.getCoalescedEvents() : [];
      for (const each of events.length ? events : [e]) add(strokes[strokes.length - 1], each);
      redraw();
    });
    function end(e) {
      if (e.pointerId !== active) return;
      active = null;
      const s = strokes[strokes.length - 1];
      if (s.length === 2) { s.push(s[0] + 0.5, s[1]); count++; }  // a tap is a dot
      redraw(); update();
    }
    canvas.addEventListener('pointerup', end);
    canvas.addEventListener('pointercancel', end);
    document.addEventListener('touchmove', e => e.preventDefault(), { passive: false });
    document.addEventListener('gesturestart', e => e.preventDefault());

    function finish(text) {
      $('sign').hidden = true;
      $('message').textContent = text;
      $('message').hidden = false;
    }
    $('clear').addEventListener('click', () => {
      strokes = []; count = 0; active = null; shown = { k: 1, x: 0, y: 0 };
      $('status').textContent = 'Sign with your finger';
      redraw(); update();
    });
    $('done').addEventListener('click', async () => {
      const key = readKey();
      if (!key || sending) return;
      sending = true; update();
      $('status').textContent = 'Sending…';
      try {
        const body = seal(key, crypto.getRandomValues(new Uint8Array(12)), payload());
        const response = await fetch(location.pathname, { method: 'POST', body: body, cache: 'no-store', headers: { 'Content-Type': 'application/octet-stream' } });
        if (!response.ok) throw new Error('refused');
        strokes = [];
        finish('Sent. You can close this page.');
      } catch (error) {
        sending = false; update();
        $('status').textContent = 'Not sent. Is the code still shown on the Mac?';
      }
    });

    new ResizeObserver(resize).observe(canvas);
    resize();
    if (!readKey()) finish('This link is incomplete. Scan the code on the Mac again.');
    """#
}
