'use strict';

const test = require('node:test');
const assert = require('node:assert');

const transcode = require('../src/services/transcode');

test('isBrowserUndecodable flags only the AMR / 3GPP family', () => {
  // Browser CANNOT decode these → worth transcoding to MP3.
  for (const mime of [
    'audio/amr',
    'audio/amr-wb',
    'audio/3gpp',
    'audio/3gpp2',
    'video/3gpp',
    'video/3gpp2',
    'AUDIO/AMR', // case-insensitive
    'audio/amr; codecs=samr', // ignores parameters
  ]) {
    assert.equal(transcode.isBrowserUndecodable(mime), true, `${mime} should be undecodable`);
  }
  // Browser CAN decode these → left untouched.
  for (const mime of [
    'audio/mpeg',
    'audio/mp4',
    'audio/aac',
    'audio/wav',
    'audio/ogg',
    '',
    null,
    undefined,
    'application/octet-stream',
  ]) {
    assert.equal(transcode.isBrowserUndecodable(mime), false, `${mime} should be decodable`);
  }
});

test('available() reflects whether the bundled ffmpeg binary is present', () => {
  // Boolean either way — true once `npm install` has pulled ffmpeg-static, false before that. The
  // confirm hook guards on this so a missing binary never breaks an upload.
  assert.equal(typeof transcode.available(), 'boolean');
});

test('toMp3 rejects cleanly when ffmpeg is unavailable', async () => {
  if (transcode.available()) return; // skip where the binary IS installed
  await assert.rejects(() => transcode.toMp3(Buffer.from('not audio')), /ffmpeg binary unavailable/);
});
