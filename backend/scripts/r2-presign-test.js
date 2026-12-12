'use strict';

// Prints a short-lived presigned PUT URL for a throwaway diagnostics object, so the upload can be
// tried from ANOTHER network (like the phone does). Object key: diagnostics/phone-path-test.m4a
// Usage (server, from backend/): node scripts/r2-presign-test.js [put|head|delete]

const r2 = require('../src/services/r2');

const KEY = 'diagnostics/phone-path-test.m4a';

(async () => {
  const mode = process.argv[2] || 'put';
  if (!r2.isConfigured()) throw new Error('R2 not configured');
  if (mode === 'put') {
    const url = await r2.presignPut({ key: KEY, contentType: 'audio/mp4', expiresIn: 1800 });
    console.log(`PRESIGNED_PUT_URL=${url}`);
    // Same request from the SERVER for comparison.
    const res = await fetch(url, {
      method: 'PUT',
      headers: { 'Content-Type': 'audio/mp4' },
      body: Buffer.from('server-side-test'),
    });
    console.log(`SERVER_PUT_STATUS=${res.status}`);
    if (!res.ok) console.log(`SERVER_PUT_BODY=${(await res.text()).replace(/\s+/g, ' ').slice(0, 400)}`);
  } else if (mode === 'head') {
    try {
      const h = await r2.headObject(KEY);
      console.log(`HEAD size=${h.size} type=${h.contentType}`);
    } catch (e) {
      console.log(`HEAD failed: ${e.name} ${e.message}`);
    }
  } else if (mode === 'delete') {
    await r2.deleteObject(KEY);
    console.log('deleted');
  }
})().catch((e) => { console.error(`ERROR ${e.name}: ${e.message}`); process.exit(1); });
