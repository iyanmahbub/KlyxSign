# Vendored browser libraries

Both files are unmodified upstream builds, copied from npm. They are vendored rather than
loaded from a CDN so the portal works offline and so the exact bytes are auditable.

| File | Package | Version | Licence | Source |
|---|---|---|---|---|
| `qrcode-generator-2.0.4.js` | [`qrcode-generator`](https://www.npmjs.com/package/qrcode-generator) | 2.0.4 | MIT (© 2009 Kazuhiko Arase) | `dist/qrcode.js` |
| `jszip-3.10.2.min.js` | [`jszip`](https://www.npmjs.com/package/jszip) | 3.10.2 | MIT **or** GPL-3.0-or-later (dual) | `dist/jszip.min.js` |

## Why these two

- **qrcode-generator** draws the `itms-services://` manifest URL as a QR code on the
  install page, so a desktop browser can hand the URL to the phone. A QR encoder is error
  prone (Reed–Solomon, masking, format bits); shipping a published implementation is safer
  than writing one.
- **JSZip** reads the IPA on `inspector.html` **entirely in the browser**. The inspector's
  promise is that no file is uploaded anywhere; JSZip makes that possible without a server.

## Licence compliance

Both are permissive and MIT-compatible, so no obligation flows to KlyxSign beyond keeping
the notices. The MIT text is embedded at the top of `qrcode-generator-2.0.4.js`. JSZip's
`LICENSE.markdown` is reproduced at the bottom of this file.

Note that choosing JSZip's MIT branch (rather than its GPL branch) keeps it compatible with
the rest of this project's GPL-3.0 obligations without adding constraints.

## Updating

```bash
npm pack qrcode-generator@2.0.4 jszip@3.10.2
tar -xzf qrcode-generator-2.0.4.tgz
tar -xzf jszip-3.10.2.tgz
cp package/dist/qrcode.js      docs/site/vendor/qrcode-generator-2.0.4.js
cp package/dist/jszip.min.js   docs/site/vendor/jszip-3.10.2.min.js
```

Then update the table above. Do not hand-edit the vendored files.

---

## JSZip licence

```
JSZip is dual licensed. At your choice you may use it under the MIT license *or* the GPLv3
license.

The MIT License
===============

Copyright (c) 2009-2016 Stuart Knightley, David Duponchel, Franz Buchinger, António Afonso

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
