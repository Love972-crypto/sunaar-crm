// ============================================================================
// Anvatrix - Meta WhatsApp Embedded Signup glue.
//
// Exposes one global:
//   window.anvatrixWhatsAppEmbeddedSignup({ appId, configId, graphApiVersion })
//     -> Promise<{ code, redirect_uri?, waba_id, phone_number_id, business_id? } | null>
//
// The popup is Meta-owned. We open Meta's OAuth dialog directly from the click
// path, collect the exchangeable code through our callback page, and collect the
// WABA/phone IDs from the WA_EMBEDDED_SIGNUP postMessage event.
// ============================================================================
(function () {
  'use strict';

  var sdkPromise = null;
  var initialized = {};
  var activeManualAttempt = null;
  var CALLBACK_CHANNEL = 'anvatrix_whatsapp_embedded_signup_callback';
  var CALLBACK_STORAGE_PREFIX = 'anvatrix.wa.embedded_signup.callback.';
  var HALF_HANDSHAKE_TIMEOUT_MS = 12000;
  var POPUP_CLOSE_GRACE_MS = 3000;

  function setDebugState(step, extra) {
    var state = {
      step: step,
      at: new Date().toISOString(),
    };
    if (extra) {
      Object.keys(extra).forEach(function (key) { state[key] = extra[key]; });
    }
    window.anvatrixWhatsAppEmbeddedSignupState = state;
    if (window.console && window.console.debug) {
      window.console.debug('[Anvatrix WhatsApp ES]', state);
    }
  }

  function isFacebookOrigin(origin) {
    try {
      var host = new URL(origin).hostname;
      return host === 'facebook.com' || host.endsWith('.facebook.com');
    } catch (_) {
      return false;
    }
  }

  function loadSdk() {
    if (sdkPromise) return sdkPromise;
    sdkPromise = new Promise(function (resolve, reject) {
      if (window.FB && window.FB.init) {
        setDebugState('facebook_sdk_ready_cached');
        return resolve(window.FB);
      }
      if (!document.getElementById('facebook-jssdk')) {
        setDebugState('facebook_sdk_loading');
        var root = document.getElementById('fb-root');
        if (!root) {
          root = document.createElement('div');
          root.id = 'fb-root';
          document.body.appendChild(root);
        }
        var js = document.createElement('script');
        js.id = 'facebook-jssdk';
        js.async = true;
        js.defer = true;
        js.crossOrigin = 'anonymous';
        js.src = 'https://connect.facebook.net/en_US/sdk.js';
        js.onerror = function () {
          setDebugState('facebook_sdk_load_failed');
          reject(new Error('facebook_sdk_load_failed'));
        };
        document.head.appendChild(js);
      }
      var started = Date.now();
      (function waitForSdk() {
        if (window.FB && window.FB.init) {
          setDebugState('facebook_sdk_ready');
          return resolve(window.FB);
        }
        if (Date.now() - started > 15000) {
          setDebugState('facebook_sdk_timeout');
          return reject(new Error('facebook_sdk_timeout'));
        }
        window.setTimeout(waitForSdk, 50);
      })();
    });
    return sdkPromise;
  }

  function initSdk(opts) {
    return loadSdk().then(function (FB) {
      var version = opts.graphApiVersion || 'v26.0';
      var key = opts.appId + ':' + version;
      if (!initialized[key]) {
        setDebugState('facebook_sdk_init', { appId: opts.appId, version: version });
        FB.init({
          appId: opts.appId,
          autoLogAppEvents: true,
          xfbml: false,
          version: version,
        });
        initialized[key] = true;
      }
      return FB;
    });
  }

  function isSdkReadyForClick(opts) {
    var version = opts.graphApiVersion || 'v26.0';
    var key = opts.appId + ':' + version;
    return !!(window.FB && window.FB.login && initialized[key]);
  }

  function parseMessageData(raw) {
    if (!raw) return null;
    if (typeof raw === 'object') return raw;
    if (typeof raw !== 'string') return null;
    try {
      return JSON.parse(raw);
    } catch (_) {
      return null;
    }
  }

  function callbackUri() {
    return window.location.origin + '/whatsapp_embedded_signup_callback.html';
  }

  function randomState() {
    if (window.crypto && window.crypto.getRandomValues) {
      var bytes = new Uint8Array(16);
      window.crypto.getRandomValues(bytes);
      return Array.prototype.map.call(bytes, function (b) {
        return b.toString(16).padStart(2, '0');
      }).join('');
    }
    return String(Date.now()) + Math.random().toString(16).slice(2);
  }

  function buildManualOAuthUrl(opts, state) {
    var version = opts.graphApiVersion || 'v26.0';
    var url = new URL('https://www.facebook.com/' + version + '/dialog/oauth');
    url.searchParams.set('client_id', opts.appId);
    url.searchParams.set('redirect_uri', callbackUri());
    url.searchParams.set('response_type', 'code');
    url.searchParams.set('config_id', opts.configId);
    url.searchParams.set('override_default_response_type', 'true');
    url.searchParams.set('state', state);
    url.searchParams.set('extras', JSON.stringify({
      setup: {},
      featureType: '',
      sessionInfoVersion: '3',
    }));
    return url.toString();
  }

  function startManualEmbeddedSignup(opts) {
    return new Promise(function (resolve, reject) {
      var authCode = null;
      var sessionData = null;
      var finished = false;
      var state = randomState();
      var redirectUri = callbackUri();
      var popup = null;
      var pollTimer = null;
      var graceTimer = null;
      var handshakeTimer = null;
      var storagePollTimer = null;
      var callbackChannel = null;
      var overallTimer = null;
      var storageKey = CALLBACK_STORAGE_PREFIX + state;
      var attempt = null;

      function closePopup() {
        try {
          if (popup && !popup.closed) popup.close();
        } catch (_) { /* COOP/cross-origin: the popup will close itself on callback. */ }
      }

      function removeStoredCallback() {
        try { window.localStorage.removeItem(storageKey); } catch (_) { /* storage unavailable */ }
      }

      function cleanup() {
        window.removeEventListener('message', onMessage);
        window.removeEventListener('storage', onStorage);
        if (overallTimer) { window.clearTimeout(overallTimer); overallTimer = null; }
        if (pollTimer) { window.clearInterval(pollTimer); pollTimer = null; }
        if (graceTimer) { window.clearTimeout(graceTimer); graceTimer = null; }
        if (handshakeTimer) { window.clearTimeout(handshakeTimer); handshakeTimer = null; }
        if (storagePollTimer) { window.clearInterval(storagePollTimer); storagePollTimer = null; }
        if (callbackChannel) {
          try { callbackChannel.close(); } catch (_) { /* no-op */ }
          callbackChannel = null;
        }
        removeStoredCallback();
        if (activeManualAttempt === attempt) activeManualAttempt = null;
      }

      function finish(value) {
        if (finished) return;
        finished = true;
        cleanup();
        resolve(value);
      }

      function fail(err) {
        if (finished) return;
        finished = true;
        setDebugState('embedded_signup_failed', { error: err && err.message ? err.message : String(err) });
        closePopup();
        cleanup();
        reject(err);
      }

      function cancel(reason) {
        if (finished) return;
        setDebugState('embedded_signup_cancelled', { reason: reason || 'user' });
        closePopup();
        finish(null);
      }

      function startHalfHandshakeDeadline() {
        if (finished || (authCode && sessionData) || (!authCode && !sessionData) || handshakeTimer) return;
        setDebugState('embedded_signup_half_complete', {
          hasCode: !!authCode,
          hasSessionData: !!sessionData,
        });
        handshakeTimer = window.setTimeout(function () {
          handshakeTimer = null;
          if (finished || (authCode && sessionData)) return;
          fail(new Error(authCode
            ? 'embedded_signup_missing_session_data'
            : 'embedded_signup_missing_code'));
        }, HALF_HANDSHAKE_TIMEOUT_MS);
      }

      function maybeResolve() {
        if (!authCode || !sessionData) {
          startHalfHandshakeDeadline();
          return;
        }
        var phoneNumberId = sessionData.phone_number_id || sessionData.phoneNumberId;
        var wabaId = sessionData.waba_id || sessionData.wabaId;
        if (!wabaId) return fail(new Error('embedded_signup_missing_waba_id'));
        if (!phoneNumberId) return fail(new Error('embedded_signup_missing_phone_number_id'));
        setDebugState('embedded_signup_complete', {
          mode: 'manual_oauth',
          hasCode: true,
          hasPhoneNumberId: true,
          hasWabaId: true,
        });
        finish({
          code: authCode,
          redirect_uri: redirectUri,
          phone_number_id: String(phoneNumberId),
          waba_id: String(wabaId),
          business_id: sessionData.business_id ? String(sessionData.business_id) : null,
        });
      }

      function handleCallback(callback) {
        if (!callback || callback.type !== 'ANVATRIX_FB_EMBEDDED_SIGNUP_CALLBACK') return;
        // A cancelled/superseded attempt may still deliver its callback. Ignore another
        // attempt's state instead of failing the active run.
        if (callback.state !== state) return;
        if (callback.expires_at && Number(callback.expires_at) < Date.now()) {
          removeStoredCallback();
          return;
        }
        removeStoredCallback();
        setDebugState('embedded_signup_callback', {
          hasCode: !!callback.code,
          hasError: !!callback.error,
        });
        if (callback.error) return fail(new Error(callback.error_description || callback.error));
        authCode = callback.code || null;
        if (!authCode) return fail(new Error('embedded_signup_missing_code'));
        maybeResolve();
      }

      function readStoredCallback() {
        var raw = null;
        try { raw = window.localStorage.getItem(storageKey); } catch (_) { return; }
        if (!raw) return;
        handleCallback(parseMessageData(raw));
      }

      function onStorage(event) {
        if (!event || event.key !== storageKey || !event.newValue) return;
        handleCallback(parseMessageData(event.newValue));
      }

      function popupClosed() {
        try {
          return !!(popup && popup.closed);
        } catch (_) {
          // COOP / cross-origin can make .closed throw — treat as "not closed" so we never
          // false-cancel a signup that is actually still going.
          return false;
        }
      }

      function onMessage(event) {
        if (event.origin === window.location.origin) {
          handleCallback(parseMessageData(event.data));
          return;
        }

        if (!isFacebookOrigin(event.origin)) return;
        var msg = parseMessageData(event.data);
        if (!msg || msg.type !== 'WA_EMBEDDED_SIGNUP') return;
        setDebugState('embedded_signup_message', { event: msg.event || '' });
        if (msg.event === 'FINISH_ONLY_WABA') {
          // This event deliberately has no usable phone-number asset. Treat it as an
          // actionable incomplete setup instead of waiting 15 minutes for an ID that
          // Meta has already told us will not arrive.
          return fail(new Error('embedded_signup_waba_only'));
        }
        if (msg.event === 'FINISH') {
          sessionData = msg.data || {};
          maybeResolve();
        } else if (msg.event === 'CANCEL') {
          finish(null);
        } else if (msg.event === 'ERROR') {
          fail(new Error((msg.data && (msg.data.error_message || msg.data.error)) || 'embedded_signup_error'));
        }
      }

      attempt = { cancel: cancel };
      if (activeManualAttempt) activeManualAttempt.cancel('superseded');
      activeManualAttempt = attempt;

      window.addEventListener('message', onMessage);
      window.addEventListener('storage', onStorage);
      if (typeof window.BroadcastChannel === 'function') {
        try {
          callbackChannel = new window.BroadcastChannel(CALLBACK_CHANNEL);
          callbackChannel.onmessage = function (event) {
            handleCallback(parseMessageData(event && event.data));
          };
        } catch (_) { callbackChannel = null; }
      }
      // Storage events are normally enough, but a short poll also covers browsers that
      // suppress them after a COOP browsing-context switch.
      storagePollTimer = window.setInterval(readStoredCallback, 250);
      overallTimer = window.setTimeout(function () {
        fail(new Error('embedded_signup_timeout'));
      }, 15 * 60 * 1000);

      var url = buildManualOAuthUrl(opts, state);
      setDebugState('manual_oauth_opening', { redirectUri: redirectUri });
      popup = window.open(url, 'anvatrix_whatsapp_embedded_signup', 'popup=yes,width=950,height=760');
      if (!popup || popupClosed()) {
        fail(new Error('embedded_signup_popup_not_opened'));
        return;
      }
      try { popup.focus(); } catch (_) { /* no-op */ }

      // Detect the user closing the Meta popup without finishing. Meta does NOT always send a
      // CANCEL postMessage in that case, so without this the promise would hang until the 15-min
      // timeout and the CRM would sit on "Opening Meta..." forever. We poll popup.closed and treat
      // a clean close as a cancel (resolve null → the page resets the button). If a handshake is
      // already in flight (code or WABA data captured), give it a short grace window so a
      // near-complete signup isn't killed by the window closing a beat early.
      pollTimer = window.setInterval(function () {
        if (finished || !popupClosed()) return;
        window.clearInterval(pollTimer);
        pollTimer = null;
        if (authCode || sessionData) {
          setDebugState('embedded_signup_popup_closed_pending');
          graceTimer = window.setTimeout(function () {
            if (!finished) {
              fail(new Error(authCode
                ? 'embedded_signup_missing_session_data'
                : 'embedded_signup_missing_code'));
            }
          }, POPUP_CLOSE_GRACE_MS);
        } else {
          setDebugState('embedded_signup_popup_closed');
          finish(null);
        }
      }, 500);
    });
  }

  function startEmbeddedSignup(FB, opts) {
    return new Promise(function (resolve, reject) {
        var authCode = null;
        var sessionData = null;
        var finished = false;
        var popupLikelyOpened = false;

        function cleanup() {
          window.removeEventListener('message', onMessage);
          window.removeEventListener('blur', onBlur);
          window.clearTimeout(timer);
          window.clearTimeout(popupTimer);
        }

        function finish(value) {
          if (finished) return;
          finished = true;
          cleanup();
          resolve(value);
        }

        function fail(err) {
          if (finished) return;
          finished = true;
          setDebugState('embedded_signup_failed', { error: err && err.message ? err.message : String(err) });
          cleanup();
          reject(err);
        }

        function maybeResolve() {
          if (!authCode || !sessionData) return;
          var phoneNumberId = sessionData.phone_number_id || sessionData.phoneNumberId;
          var wabaId = sessionData.waba_id || sessionData.wabaId;
          if (!phoneNumberId || !wabaId) return;
          setDebugState('embedded_signup_complete', {
            hasCode: true,
            hasPhoneNumberId: true,
            hasWabaId: true,
          });
          finish({
            code: authCode,
            phone_number_id: String(phoneNumberId),
            waba_id: String(wabaId),
            business_id: sessionData.business_id ? String(sessionData.business_id) : null,
          });
        }

        function onMessage(event) {
          if (!isFacebookOrigin(event.origin)) return;
          var msg = parseMessageData(event.data);
          if (!msg || msg.type !== 'WA_EMBEDDED_SIGNUP') return;
          setDebugState('embedded_signup_message', { event: msg.event || '' });
          if (msg.event === 'FINISH' || msg.event === 'FINISH_ONLY_WABA') {
            sessionData = msg.data || {};
            maybeResolve();
          } else if (msg.event === 'CANCEL') {
            finish(null);
          } else if (msg.event === 'ERROR') {
            fail(new Error((msg.data && (msg.data.error_message || msg.data.error)) || 'embedded_signup_error'));
          }
        }

        function onBlur() {
          popupLikelyOpened = true;
          setDebugState('embedded_signup_popup_focus');
        }

        window.addEventListener('message', onMessage);
        window.addEventListener('blur', onBlur);
        var timer = window.setTimeout(function () {
          fail(new Error('embedded_signup_timeout'));
        }, 15 * 60 * 1000);
        var popupTimer = window.setTimeout(function () {
          var stillFocused = !document.hasFocus || document.hasFocus();
          if (!authCode && !sessionData && !popupLikelyOpened && stillFocused) {
            fail(new Error('embedded_signup_popup_not_opened'));
          }
        }, 12000);

        try {
          setDebugState('facebook_login_opening', { configId: opts.configId });
          FB.login(function (response) {
            setDebugState('facebook_login_callback', {
              hasAuthResponse: !!(response && response.authResponse),
              status: response && response.status ? response.status : '',
            });
            if (!response || !response.authResponse) {
              return finish(null);
            }
            authCode = response.authResponse.code || null;
            if (!authCode) return fail(new Error('embedded_signup_missing_code'));
            maybeResolve();
          }, {
            auth_type: 'rerequest',
            config_id: opts.configId,
            display: 'popup',
            response_type: 'code',
            override_default_response_type: true,
            extras: {
              setup: {},
              featureType: '',
              sessionInfoVersion: '3',
            },
          });
        } catch (err) {
          fail(err);
        }
    });
  }

  window.anvatrixWhatsAppEmbeddedSignupPreload = function (opts) {
    opts = opts || {};
    if (!opts.appId) return Promise.reject(new Error('missing_app_id'));
    return initSdk(opts).then(function () {
      setDebugState('embedded_signup_preloaded', {
        appId: opts.appId,
        version: opts.graphApiVersion || 'v26.0',
      });
      return true;
    });
  };

  window.anvatrixWhatsAppEmbeddedSignup = function (opts) {
    opts = opts || {};
    if (!opts.appId) return Promise.reject(new Error('missing_app_id'));
    if (!opts.configId) return Promise.reject(new Error('missing_config_id'));

    // The manual OAuth dialog opens a real browser window directly from the
    // click handler. It avoids the strict popup timing problems some browsers
    // hit with FB.login while still returning the same code + WA asset IDs.
    return startManualEmbeddedSignup(opts);
  };

  window.anvatrixWhatsAppEmbeddedSignupCancel = function () {
    if (!activeManualAttempt) return false;
    activeManualAttempt.cancel('user');
    return true;
  };

  // Non-critical legacy warm-up. The launch path above no longer depends on
  // FB.login, but keeping this avoids surprises for older cached call sites.
  loadSdk().catch(function () { sdkPromise = null; });
})();
