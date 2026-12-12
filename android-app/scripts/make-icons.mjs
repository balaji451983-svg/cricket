// Generates Android launcher PNGs (legacy, round, adaptive foreground) with
// the BATZILO mark: orange circle + white "B" on Midnight Purple #211832.
// Pure Node (zlib) — no native deps. Run after `cap add android`.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const appRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const resDir = path.join(appRoot, 'android', 'app', 'src', 'main', 'res');

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i++) crc = CRC_TABLE[(crc ^ buf[i]) & 0xff] ^ (crc >>> 8);
  return (crc ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeBuf = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
  return Buffer.concat([len, typeBuf, data, crc]);
}

function encodePng(size, pixels) {
  const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0);
  ihdr.writeUInt32BE(size, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  const rowBytes = size * 4 + 1;
  const raw = Buffer.alloc(rowBytes * size);
  for (let y = 0; y < size; y++) {
    raw[y * rowBytes] = 0; // filter: none
    pixels.copy(raw, y * rowBytes + 1, y * size * 4, (y + 1) * size * 4);
  }
  const idat = zlib.deflateSync(raw, { level: 9 });
  return Buffer.concat([signature, chunk('IHDR', ihdr), chunk('IDAT', idat), chunk('IEND', Buffer.alloc(0))]);
}

const BG = [0x21, 0x18, 0x32];
const ORANGE = [0xe8, 0x79, 0x35];
const WHITE = [0xff, 0xff, 0xff];
const B_LETTER = [
  '11110',
  '10001',
  '10001',
  '11110',
  '10001',
  '10001',
  '11110',
];

function drawIcon(size, mode) {
  const pixels = Buffer.alloc(size * size * 4, 0);
  const set = (x, y, rgb, a = 255) => {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    const i = (y * size + x) * 4;
    pixels[i] = rgb[0]; pixels[i + 1] = rgb[1]; pixels[i + 2] = rgb[2]; pixels[i + 3] = a;
  };
  const cx = size / 2;
  const cy = size / 2;
  const circleR = size * (mode === 'foreground' ? 0.30 : 0.34);
  const scale = Math.max(1, Math.floor(size * 0.052));
  const letterW = 5 * scale;
  const letterH = 7 * scale;
  const lx = Math.round(cx - letterW / 2);
  const ly = Math.round(cy - letterH / 2);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const dist = Math.hypot(x - cx + 0.5, y - cy + 0.5);
      if (mode === 'round' && dist > size / 2) continue; // transparent corners
      if (mode !== 'foreground') set(x, y, BG);
      if (dist <= circleR) set(x, y, ORANGE);
    }
  }
  for (let row = 0; row < 7; row++) {
    for (let col = 0; col < 5; col++) {
      if (B_LETTER[row][col] !== '1') continue;
      for (let dy = 0; dy < scale; dy++) {
        for (let dx = 0; dx < scale; dx++) set(lx + col * scale + dx, ly + row * scale + dy, WHITE);
      }
    }
  }
  return encodePng(size, pixels);
}

const densities = [
  ['mdpi', 48, 108],
  ['hdpi', 72, 162],
  ['xhdpi', 96, 216],
  ['xxhdpi', 144, 324],
  ['xxxhdpi', 192, 432],
];

for (const [density, legacySize, foregroundSize] of densities) {
  const dir = path.join(resDir, `mipmap-${density}`);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'ic_launcher.png'), drawIcon(legacySize, 'legacy'));
  fs.writeFileSync(path.join(dir, 'ic_launcher_round.png'), drawIcon(legacySize, 'round'));
  fs.writeFileSync(path.join(dir, 'ic_launcher_foreground.png'), drawIcon(foregroundSize, 'foreground'));
  console.log(`icons: ${density} (${legacySize}/${foregroundSize})`);
}
console.log('Launcher icons written to', resDir);
