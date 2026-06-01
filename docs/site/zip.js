/*
 * zip.js — KlyxSign first-party, dependency-free ZIP reader for the browser.
 *
 * Written for KlyxSign by Rayn Mahbub (@raynmahbub). No third-party code.
 *
 * Scope: enough of APPNOTE 6.3.10 to read an `.ipa` in the portal's inspector
 * without uploading it anywhere — stored and deflated entries, ZIP64 records,
 * the central directory, and CRC-32 verification of every extracted entry.
 *
 * Public API
 * ----------
 *   const archive = KlyxZip.open(buffer);   // ArrayBuffer or Uint8Array
 *   archive.names                            // string[] of entry paths
 *   archive.has('Payload/App.app/Info.plist')
 *   await archive.bytes(name)                // Uint8Array, verified
 *
 * Every read is bounded by `manifest.limits` so a hostile archive cannot make
 * the page allocate arbitrarily: per-entry bytes, total bytes and entry count.
 */
(function (global) {
  'use strict';

  const SIG_LOCAL = 0x04034b50;
  const SIG_CENTRAL = 0x02014b50;
  const SIG_EOCD = 0x06054b50;
  const SIG_ZIP64_EOCD = 0x06064b50;
  const SIG_ZIP64_LOCATOR = 0x07064b50;

  const DEFAULT_LIMITS = {
    maxEntries: 20000,
    maxEntryBytes: 256 * 1024 * 1024,
    maxTotalBytes: 512 * 1024 * 1024,
  };

  /* ------------------------------------------------------------------- CRC32
   * Standard reflected polynomial 0xEDB88320, table built once.
   */
  const CRC_TABLE = (function build() {
    const table = new Uint32Array(256);
    for (let i = 0; i < 256; i += 1) {
      let c = i;
      for (let k = 0; k < 8; k += 1) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      table[i] = c >>> 0;
    }
    return table;
  })();

  function crc32(bytes) {
    let crc = 0xffffffff;
    for (let i = 0; i < bytes.length; i += 1) {
      crc = CRC_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  /* --------------------------------------------------------------- helpers
   */
  function toBytes(input) {
    if (input instanceof Uint8Array) return input;
    if (input instanceof ArrayBuffer) return new Uint8Array(input);
    if (ArrayBuffer.isView(input)) return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
    throw new TypeError('KlyxZip.open expects an ArrayBuffer or Uint8Array');
  }

  function readU16(view, offset) {
    return view.getUint16(offset, true);
  }

  function readU32(view, offset) {
    return view.getUint32(offset, true);
  }

  function readU64(view, offset) {
    // Values here are byte sizes/offsets; 2^53 is far beyond any archive we accept.
    return view.getUint32(offset, true) + view.getUint32(offset + 4, true) * 0x100000000;
  }

  function decoder() {
    return new TextDecoder('utf-8');
  }

  /** Parses an extra field; returns {id: {offset, length}} for the ids we need. */
  function extraFields(view, start, length, fields) {
    let offset = start;
    const end = start + length;
    while (offset + 4 <= end) {
      const id = readU16(view, offset);
      const size = readU16(view, offset + 2);
      const body = offset + 4;
      if (body + size > end) break;
      fields[id] = { offset: body, length: size };
      offset = body + size;
    }
    return fields;
  }

  /* ------------------------------------------------------------ EOCD lookup
   * The end-of-central-directory record sits at the tail, after the comment
   * (max 65535 bytes). Scan backwards for a signature whose comment length
   * lands exactly on the end of the buffer.
   */
  function findEOCD(bytes, view) {
    const min = Math.max(0, bytes.length - (0xffff + 22));
    for (let offset = bytes.length - 22; offset >= min; offset -= 1) {
      if (readU32(view, offset) !== SIG_EOCD) continue;
      const commentLength = readU16(view, offset + 20);
      if (offset + 22 + commentLength === bytes.length) return offset;
    }
    return -1;
  }

  function open(input, options) {
    const bytes = toBytes(input);
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const limits = Object.assign({}, DEFAULT_LIMITS, (options || {}).limits || {});

    if (bytes.length < 22) throw new Error('Not a ZIP archive: too short');
    const eocd = findEOCD(bytes, view);
    if (eocd < 0) throw new Error('Not a ZIP archive: no end-of-central-directory record');

    let count = readU16(view, eocd + 10);
    let cdSize = readU32(view, eocd + 12);
    let cdOffset = readU32(view, eocd + 16);

    if (count === 0xffff || cdSize === 0xffffffff || cdOffset === 0xffffffff) {
      const locator = eocd - 20;
      if (locator < 0 || readU32(view, locator) !== SIG_ZIP64_LOCATOR) {
        throw new Error('ZIP64 locator missing');
      }
      const zip64 = readU64(view, locator + 8);
      if (zip64 + 56 > bytes.length || readU32(view, zip64) !== SIG_ZIP64_EOCD) {
        throw new Error('ZIP64 end-of-central-directory record missing');
      }
      count = readU64(view, zip64 + 32);
      cdSize = readU64(view, zip64 + 40);
      cdOffset = readU64(view, zip64 + 48);
    }

    if (count > limits.maxEntries) throw new Error('Archive has too many entries');
    if (cdOffset + cdSize > bytes.length) throw new Error('Central directory is out of bounds');

    const entries = new Map();
    let offset = cdOffset;
    for (let i = 0; i < count; i += 1) {
      if (offset + 46 > bytes.length || readU32(view, offset) !== SIG_CENTRAL) {
        throw new Error('Corrupt central directory entry');
      }
      const flags = readU16(view, offset + 8);
      const method = readU16(view, offset + 10);
      const crc = readU32(view, offset + 16);
      let compressedSize = readU32(view, offset + 20);
      let uncompressedSize = readU32(view, offset + 24);
      const nameLength = readU16(view, offset + 28);
      const extraLength = readU16(view, offset + 30);
      const commentLength = readU16(view, offset + 32);
      let localOffset = readU32(view, offset + 42);
      const name = decoder().decode(bytes.subarray(offset + 46, offset + 46 + nameLength));

      const fields = extraFields(view, offset + 46 + nameLength, extraLength, {});
      const zip64 = fields[0x0001];
      if (zip64) {
        // Present fields appear in this order, only when the 32-bit value is 0xffffffff.
        let at = zip64.offset;
        const take = (current) => {
          if (current !== 0xffffffff && current !== 0xffff) return current;
          const value = readU64(view, at);
          at += 8;
          return value;
        };
        uncompressedSize = take(uncompressedSize);
        compressedSize = take(compressedSize);
        localOffset = take(localOffset);
      }

      if (flags & 0x0001) throw new Error('Encrypted ZIP entries are not supported');
      if (method !== 0 && method !== 8) throw new Error(`Unsupported compression method ${method}`);
      if (uncompressedSize > limits.maxEntryBytes) throw new Error(`${name}: entry too large`);

      entries.set(name, {
        name,
        method,
        crc,
        compressedSize,
        uncompressedSize,
        localOffset,
        isDirectory: name.endsWith('/'),
      });

      offset += 46 + nameLength + extraLength + commentLength;
    }

    const source = bytes;
    let extracted = 0;

    function localDataRange(entry) {
      const head = entry.localOffset;
      if (head + 30 > source.length || readU32(view, head) !== SIG_LOCAL) {
        throw new Error(`${entry.name}: bad local header`);
      }
      const nameLength = readU16(view, head + 26);
      const extraLength = readU16(view, head + 28);
      const start = head + 30 + nameLength + extraLength;
      const end = start + entry.compressedSize;
      if (end > source.length) throw new Error(`${entry.name}: truncated entry data`);
      return { start, end };
    }

    async function inflateRaw(chunk) {
      // DecompressionStream('deflate-raw') is the platform's own inflater: no
      // bundled inflate implementation, no WebAssembly, no network.
      if (typeof DecompressionStream !== 'function') {
        throw new Error('This browser cannot decompress ZIP entries');
      }
      const stream = new Blob([chunk]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
      const buffer = await new Response(stream).arrayBuffer();
      return new Uint8Array(buffer);
    }

    async function bytesFor(name) {
      const entry = entries.get(name);
      if (!entry) throw new Error(`${name}: not in archive`);
      if (entry.isDirectory) return new Uint8Array(0);

      const { start, end } = localDataRange(entry);
      const chunk = source.subarray(start, end);
      let data;
      if (entry.method === 0) {
        data = chunk.slice();
      } else {
        data = await inflateRaw(chunk);
      }

      if (data.length !== entry.uncompressedSize) {
        throw new Error(`${name}: size mismatch after extraction`);
      }
      if (crc32(data) !== entry.crc) {
        throw new Error(`${name}: CRC mismatch`);
      }

      if (data.length > limits.maxEntryBytes) throw new Error(`${name}: entry too large`);
      extracted += data.length;
      if (extracted > limits.maxTotalBytes) throw new Error('Archive exceeds the extraction budget');
      return data;
    }

    return {
      names: Array.from(entries.keys()),
      has: (name) => entries.has(name),
      isDirectory: (name) => Boolean(entries.get(name) && entries.get(name).isDirectory),
      size: (name) => (entries.get(name) || {}).uncompressedSize,
      bytes: bytesFor,
      limits,
    };
  }

  const api = { open, crc32 };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  global.KlyxZip = api;
}(typeof globalThis !== 'undefined' ? globalThis : this));
