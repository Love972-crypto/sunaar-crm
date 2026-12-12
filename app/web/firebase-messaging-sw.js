/* Anvatrix CRM — Firebase Cloud Messaging service worker (web background push).
 *
 * Flutter serves everything under web/ at the site root, so this file is reachable
 * at /firebase-messaging-sw.js — the path firebase_messaging registers on the web.
 * It shows a system notification when a push arrives while the tab is in the
 * BACKGROUND/closed (foreground messages are handled by the Dart side instead).
 *
 * The config below is the PUBLIC Firebase web config (same values shipped in
 * lib/firebase_options.dart and the compiled web bundle) — NOT a secret. The
 * private service-account key lives only on the backend and never here.
 */
importScripts('https://www.gstatic.com/firebasejs/10.12.0/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.12.0/firebase-messaging-compat.js');

firebase.initializeApp({
  apiKey: 'AIzaSyCuu2WbT8EDxgyFAv7aJaW2T5wi9IePuR8',
  appId: '1:428790526300:web:807b542208fdeb12e39199',
  messagingSenderId: '428790526300',
  projectId: 'anvatrix-crm',
  authDomain: 'anvatrix-crm.firebaseapp.com',
  storageBucket: 'anvatrix-crm.firebasestorage.app',
});

const messaging = firebase.messaging();

// Background/closed-tab push → show a system notification.
messaging.onBackgroundMessage((payload) => {
  const n = (payload && payload.notification) || {};
  const data = (payload && payload.data) || {};
  // Silent transport messages (native sync nudges) must NEVER render — the server
  // only targets Android tokens, but this guard keeps the contract even if one leaks.
  if (data.type === 'call_sync_nudge') return;
  self.registration.showNotification(n.title || 'Anvatrix', {
    body: n.body || '',
    icon: '/icons/Icon-192.png',
    badge: '/icons/Icon-192.png',
    data: data,
    tag: data.task_id || undefined, // collapse repeats for the same task
  });
});

// Click → focus an existing app tab (or open one). Deep-link routing happens on
// the Dart side once the app has focus; here we just bring it to the front.
self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil(
    clients.matchAll({ type: 'window', includeUncontrolled: true }).then((wins) => {
      for (const client of wins) {
        if ('focus' in client) return client.focus();
      }
      if (clients.openWindow) return clients.openWindow('/');
      return undefined;
    })
  );
});
