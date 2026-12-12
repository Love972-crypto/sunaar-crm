'use strict';

// Recording transcode — browsers (HTML5 <audio> / just_audio_web) cannot decode the AMR / 3GPP
// formats that older OEM call recorders produce, so the web player fails on them. We transcode
// those (and only those) to MP3 once, at upload-confirm time, so the web player just works. Modern
// OEM formats (MP3 / AAC / M4A / WAV) are already web-playable and are left untouched.
//
// The ffmpeg binary ships with the `ffmpeg-static` npm package (downloaded on `npm install`, no
// system ffmpeg required). The require is GUARDED so the backend keeps booting even before that
// package is installed — transcoding simply no-ops (the original stays active; mobile plays it and
// web offers Download) until `npm install` adds ffmpeg-static and the next confirm activates it.

const { spawn } = require('child_process');
const os = require('os');
const fs = require('fs/promises');
const path = require('path');
const crypto = require('crypto');

let ffmpegPath = null;
try {
  // eslint-disable-next-line global-require
  ffmpegPath = require('ffmpeg-static');
} catch (_) {
  ffmpegPath = null; // not installed yet → transcoding disabled, recordings stay in their original format
}

// The audio container/codecs a browser cannot decode — the ONLY ones worth transcoding.
const UNDECODABLE = new Set([
  'audio/amr',
  'audio/amr-wb',
  'audio/3gpp',
  'audio/3gpp2',
  'video/3gpp',
  'video/3gpp2',
]);

/** True when the browser can't play this content-type and a transcode to MP3 is warranted. */
function isBrowserUndecodable(contentType) {
  const mime = String(contentType || '').toLowerCase().split(';')[0].trim();
  return UNDECODABLE.has(mime);
}

/** True when the bundled ffmpeg binary is present (so a transcode can actually run). */
function available() {
  return Boolean(ffmpegPath);
}

function _runFfmpeg(args) {
  return new Promise((resolve, reject) => {
    if (!ffmpegPath) return reject(new Error('ffmpeg binary unavailable'));
    const proc = spawn(ffmpegPath, args, { stdio: ['ignore', 'ignore', 'pipe'] });
    let stderr = '';
    proc.stderr.on('data', (d) => {
      stderr += d.toString();
    });
    proc.on('error', reject);
    proc.on('close', (code) => {
      if (code === 0) return resolve();
      reject(new Error(`ffmpeg exited ${code}: ${stderr.slice(-400)}`));
    });
  });
}

/**
 * Transcode an audio buffer to a 64 kbps mono MP3 (plenty for a phone-call recording). Uses temp
 * files because AMR/3GPP demuxers want a seekable input. Always cleans up its temp files.
 * @param {Buffer} input raw bytes of the source recording
 * @returns {Promise<Buffer>} the MP3 bytes
 */
async function toMp3(input) {
  if (!ffmpegPath) throw new Error('ffmpeg binary unavailable');
  const id = crypto.randomBytes(8).toString('hex');
  const inPath = path.join(os.tmpdir(), `anv-rec-${id}.src`);
  const outPath = path.join(os.tmpdir(), `anv-rec-${id}.mp3`);
  await fs.writeFile(inPath, input);
  try {
    await _runFfmpeg([
      '-y',
      '-hide_banner',
      '-loglevel', 'error',
      '-i', inPath,
      '-vn', // drop any video stream a .3gp container might carry
      '-ac', '1',
      '-codec:a', 'libmp3lame',
      '-b:a', '64k',
      outPath,
    ]);
    return await fs.readFile(outPath);
  } finally {
    await fs.rm(inPath, { force: true }).catch(() => {});
    await fs.rm(outPath, { force: true }).catch(() => {});
  }
}

module.exports = { isBrowserUndecodable, available, toMp3 };
