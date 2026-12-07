import { installRuntimeShim } from "./runtime-shim";

// Effect eagerly creates text codecs when loading its RPC dependencies.
// QuickJS-ng 0.18 supplies neither codec. These handle whole UTF-8 buffers.
class Utf8Encoder {
  readonly encoding = "utf-8";

  encode(input = ""): Uint8Array {
    const output = new Uint8Array(input.length * 3);
    const { written } = this.encodeInto(input, output);
    return output.subarray(0, written);
  }

  encodeInto(input: string, output: Uint8Array): TextEncoderEncodeIntoResult {
    let read = 0;
    let written = 0;
    for (const char of input) {
      const value = char.codePointAt(0) ?? 0;
      const code = value >= 0xd800 && value <= 0xdfff ? 0xfffd : value;
      const size = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
      if (written + size > output.length) break;
      if (size === 1) {
        output[written++] = code;
      } else {
        const prefix = size === 2 ? 0xc0 : size === 3 ? 0xe0 : 0xf0;
        output[written++] = prefix | (code >> (6 * (size - 1)));
        for (let shift = 6 * (size - 2); shift >= 0; shift -= 6) {
          output[written++] = 0x80 | ((code >> shift) & 0x3f);
        }
      }
      read += char.length;
    }
    return { read, written };
  }
}

class Utf8Decoder {
  readonly encoding = "utf-8";
  readonly fatal: boolean;
  readonly ignoreBOM: boolean;

  constructor(label = "utf-8", options: TextDecoderOptions = {}) {
    if (!/^(?:utf-8|utf8|unicode-1-1-utf-8)$/i.test(label.trim())) {
      throw new RangeError("Expected UTF-8");
    }
    this.fatal = options.fatal ?? false;
    this.ignoreBOM = options.ignoreBOM ?? false;
  }

  decode(input: BufferSource = new ArrayBuffer(0)): string {
    const bytes = ArrayBuffer.isView(input)
      ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength)
      : new Uint8Array(input);
    let output = "";
    let index = 0;
    while (index < bytes.length) {
      const first = bytes[index++];
      if (first < 0x80) {
        output += String.fromCharCode(first);
        continue;
      }
      let size = 0;
      if (first >= 0xc2 && first <= 0xdf) size = 2;
      if (first >= 0xe0 && first <= 0xef) size = 3;
      if (first >= 0xf0 && first <= 0xf4) size = 4;

      let count = 1;
      let code = first & (0x7f >> size);
      while (count < size && index < bytes.length) {
        const next = bytes[index];
        const min =
          count === 1 && first === 0xe0
            ? 0xa0
            : count === 1 && first === 0xf0
              ? 0x90
              : 0x80;
        const max =
          count === 1 && first === 0xed
            ? 0x9f
            : count === 1 && first === 0xf4
              ? 0x8f
              : 0xbf;
        if (next < min || next > max) break;
        code = (code << 6) | (next & 0x3f);
        index++;
        count++;
      }
      if (count !== size) {
        if (this.fatal) throw new TypeError("Invalid UTF-8");
        code = 0xfffd;
      }
      output += String.fromCodePoint(code);
    }
    return this.ignoreBOM ? output : output.replace(/^\uFEFF/, "");
  }
}

if (typeof globalThis.TextEncoder === "undefined") {
  Object.assign(globalThis, { TextEncoder: Utf8Encoder });
}
if (typeof globalThis.TextDecoder === "undefined") {
  Object.assign(globalThis, { TextDecoder: Utf8Decoder });
}
installRuntimeShim();
