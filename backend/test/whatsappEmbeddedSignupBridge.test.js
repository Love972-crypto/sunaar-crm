'use strict';
// ============================================================================
// WhatsApp Embedded Signup browser bridge regression tests.
//
// The production symptom this protects: the CRM Connect button showed "ready",
// but no Meta/Facebook popup opened. Keep this test pure (no DB/server) so the
// bridge can be checked quickly alongside backend tests.
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const ROOT = path.resolve(__dirname, '..', '..');
const BRIDGE_JS = path.join(ROOT, 'app', 'web', 'whatsapp_embedded_signup.js');
const CALLBACK_HTML = path.join(ROOT, 'app', 'web', 'whatsapp_embedded_signup_callback.html');

function loadBridge({ popup = { closed: false, focus() {} } } = {}) {
  const listeners = new Map();
  const opened = [];
  const intervals = [];
  const timeouts = [];
  const storage = new Map();
  const context = {
    URL,
    URLSearchParams,
    console,
    Promise,
    Date,
    Math,
    JSON,
    Error,
    String,
    setTimeout,
    clearTimeout,
    document: {
      getElementById() { return null; },
      createElement() { return {}; },
      body: { appendChild() {} },
      head: { appendChild() {} },
    },
    window: {
      location: { origin: 'https://crm.anvatrix.org' },
      FB: { init() {}, login() {} },
      console,
      setTimeout(fn, ms) { timeouts.push({ fn, ms }); return timeouts.length; },
      clearTimeout(id) { if (id) timeouts[id - 1] = null; },
      // Capture the popup-close poller so tests can drive it deterministically instead of
      // waiting on real wall-clock time. The bridge only registers ONE interval (the poller).
      setInterval(fn) { intervals.push(fn); return intervals.length; },
      clearInterval(id) { if (id) intervals[id - 1] = null; },
      localStorage: {
        getItem(key) { return storage.has(key) ? storage.get(key) : null; },
        setItem(key, value) { storage.set(key, String(value)); },
        removeItem(key) { storage.delete(key); },
      },
      addEventListener(type, fn) { listeners.set(type, fn); },
      removeEventListener(type, fn) {
        if (listeners.get(type) === fn) listeners.delete(type);
      },
      open(url, name, features) {
        opened.push({ url, name, features });
        return popup;
      },
    },
  };
  context.window.window = context.window;
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(BRIDGE_JS, 'utf8'), context);
  return {
    context,
    opened,
    postMessage(origin, data) {
      const fn = listeners.get('message');
      assert.equal(typeof fn, 'function', 'message listener should be registered');
      fn({ origin, data });
    },
    // Fire every live popup-close poll tick (the bridge guards each tick with popup.closed).
    tickPoll() {
      for (const fn of intervals) {
        if (typeof fn === 'function') fn();
      }
    },
    // Fire pending timeouts that match the delay, without making the 15-minute timeout auto-run.
    runTimeout(ms) {
      for (const timeout of timeouts) {
        if (timeout && timeout.ms === ms) timeout.fn();
      }
    },
  };
}

describe('whatsapp embedded signup browser bridge', () => {
  it('opens Meta OAuth synchronously and resolves with code plus WhatsApp IDs', async () => {
    const env = loadBridge();
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    assert.equal(env.opened.length, 1);
    assert.equal(env.opened[0].name, 'anvatrix_whatsapp_embedded_signup');
    assert.match(env.opened[0].features, /popup=yes/);

    const url = new URL(env.opened[0].url);
    assert.equal(url.origin, 'https://www.facebook.com');
    assert.equal(url.pathname, '/v26.0/dialog/oauth');
    assert.equal(url.searchParams.get('client_id'), '1020276163723511');
    assert.equal(url.searchParams.get('config_id'), '1717802672672363');
    assert.equal(url.searchParams.get('response_type'), 'code');
    assert.equal(url.searchParams.get('override_default_response_type'), 'true');
    assert.equal(
      url.searchParams.get('redirect_uri'),
      'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
    );
    const state = url.searchParams.get('state');
    assert.ok(state && state.length >= 8);

    env.postMessage('https://crm.anvatrix.org', {
      type: 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK',
      code: 'AQtest-code',
      state,
      error: '',
    });
    env.postMessage('https://business.facebook.com', JSON.stringify({
      type: 'WA_EMBEDDED_SIGNUP',
      event: 'FINISH',
      data: {
        phone_number_id: '1104021499472536',
        waba_id: '1032338329803020',
        business_id: '9988776655',
      },
    }));

    assert.deepEqual(JSON.parse(JSON.stringify(await promise)), {
      code: 'AQtest-code',
      redirect_uri: 'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
      phone_number_id: '1104021499472536',
      waba_id: '1032338329803020',
      business_id: '9988776655',
    });
  });

  it('fails fast when the browser blocks the popup', async () => {
    const env = loadBridge({ popup: null });
    await assert.rejects(
      env.context.window.anvatrixWhatsAppEmbeddedSignup({
        appId: '1020276163723511',
        configId: '1717802672672363',
        graphApiVersion: 'v26.0',
      }),
      /embedded_signup_popup_not_opened/,
    );
  });

  it('resolves null (cancel) when the user closes the popup without finishing', async () => {
    const popup = { closed: false, focus() {} };
    const env = loadBridge({ popup });
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    // The popup opened; nothing has resolved yet. Simulate the user closing the Meta window.
    assert.equal(env.opened.length, 1);
    popup.closed = true;
    env.tickPoll();

    // Without the poller this promise would hang until the 15-minute timeout. It must now settle
    // to null so the CRM stops waiting and resets the Connect button.
    assert.equal(await promise, null);
  });

  it('allows near-complete signup to finish after popup closes during the grace window', async () => {
    const popup = { closed: false, focus() {} };
    const env = loadBridge({ popup });
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    const url = new URL(env.opened[0].url);
    env.postMessage('https://crm.anvatrix.org', {
      type: 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK',
      code: 'AQtest-code',
      state: url.searchParams.get('state'),
      error: '',
    });

    popup.closed = true;
    env.tickPoll();
    env.postMessage('https://business.facebook.com', JSON.stringify({
      type: 'WA_EMBEDDED_SIGNUP',
      event: 'FINISH',
      data: {
        phone_number_id: '1104021499472536',
        waba_id: '1032338329803020',
      },
    }));

    assert.deepEqual(JSON.parse(JSON.stringify(await promise)), {
      code: 'AQtest-code',
      redirect_uri: 'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
      phone_number_id: '1104021499472536',
      waba_id: '1032338329803020',
      business_id: null,
    });
  });

  it('does not fail if browser isolation makes popup.closed throw', async () => {
    const popup = { focus() {} };
    Object.defineProperty(popup, 'closed', {
      get() { throw new Error('cross_origin_closed_denied'); },
    });
    const env = loadBridge({ popup });
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    assert.equal(env.opened.length, 1);
    env.tickPoll();
    const url = new URL(env.opened[0].url);
    env.postMessage('https://crm.anvatrix.org', {
      type: 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK',
      code: 'AQtest-code',
      state: url.searchParams.get('state'),
      error: '',
    });
    env.postMessage('https://business.facebook.com', JSON.stringify({
      type: 'WA_EMBEDDED_SIGNUP',
      event: 'FINISH',
      data: {
        phone_number_id: '1104021499472536',
        waba_id: '1032338329803020',
      },
    }));

    assert.equal((await promise).code, 'AQtest-code');
  });

  it('fails immediately with an actionable error for FINISH_ONLY_WABA', async () => {
    const env = loadBridge();
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    env.postMessage('https://business.facebook.com', JSON.stringify({
      type: 'WA_EMBEDDED_SIGNUP',
      event: 'FINISH_ONLY_WABA',
      data: { waba_id: '1032338329803020' },
    }));

    await assert.rejects(promise, /embedded_signup_waba_only/);
  });

  it('bounds a code-only half-handshake instead of waiting fifteen minutes', async () => {
    const env = loadBridge();
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });
    const state = new URL(env.opened[0].url).searchParams.get('state');
    env.postMessage('https://crm.anvatrix.org', {
      type: 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK',
      code: 'AQtest-code',
      state,
      error: '',
    });

    env.runTimeout(12000);
    await assert.rejects(promise, /embedded_signup_missing_session_data/);
  });

  it('cancels the real browser attempt and closes its popup', async () => {
    let closed = false;
    const popup = {
      closed: false,
      focus() {},
      close() { closed = true; this.closed = true; },
    };
    const env = loadBridge({ popup });
    const promise = env.context.window.anvatrixWhatsAppEmbeddedSignup({
      appId: '1020276163723511',
      configId: '1717802672672363',
      graphApiVersion: 'v26.0',
    });

    assert.equal(env.context.window.anvatrixWhatsAppEmbeddedSignupCancel(), true);
    assert.equal(await promise, null);
    assert.equal(closed, true);
    assert.equal(env.context.window.anvatrixWhatsAppEmbeddedSignupCancel(), false);
  });

  it('callback page posts the OAuth code back to the opener', () => {
    const html = fs.readFileSync(CALLBACK_HTML, 'utf8');
    const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
    let posted = null;
    let closed = false;
    const context = {
      URLSearchParams,
      document: { body: { innerHTML: '' } },
      window: {
        location: {
          origin: 'https://crm.anvatrix.org',
          search: '?code=AQcallback&state=state123',
          hash: '',
        },
        opener: {
          closed: false,
          postMessage(message, origin) { posted = { message, origin }; },
        },
        setTimeout(fn) { fn(); },
        close() { closed = true; },
      },
    };
    context.window.window = context.window;
    vm.createContext(context);
    vm.runInContext(script, context);

    const normalized = JSON.parse(JSON.stringify(posted));
    assert.equal(typeof normalized.message.expires_at, 'number');
    delete normalized.message.expires_at;
    assert.deepEqual(normalized, {
      origin: 'https://crm.anvatrix.org',
      message: {
        type: 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK',
        code: 'AQcallback',
        state: 'state123',
        error: '',
        error_description: '',
      },
    });
    assert.equal(closed, true);
  });

  it('callback page falls back to BroadcastChannel and localStorage without opener', () => {
    const html = fs.readFileSync(CALLBACK_HTML, 'utf8');
    const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
    let broadcast = null;
    let stored = null;
    class FakeBroadcastChannel {
      postMessage(message) { broadcast = message; }
      close() {}
    }
    const context = {
      URLSearchParams,
      Date,
      JSON,
      document: { querySelector() { return { textContent: '' }; } },
      window: {
        location: {
          origin: 'https://crm.anvatrix.org',
          search: '?code=AQfallback&state=fallback123',
          hash: '',
        },
        opener: null,
        BroadcastChannel: FakeBroadcastChannel,
        localStorage: {
          setItem(key, value) { stored = { key, value }; },
        },
        setTimeout() {},
        close() {},
      },
    };
    context.window.window = context.window;
    vm.createContext(context);
    vm.runInContext(script, context);

    assert.equal(broadcast.code, 'AQfallback');
    assert.equal(stored.key, 'anvatrix.wa.embedded_signup.callback.fallback123');
    assert.equal(JSON.parse(stored.value).state, 'fallback123');
  });
});
