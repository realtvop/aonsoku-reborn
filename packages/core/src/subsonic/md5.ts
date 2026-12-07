// Subsonic token authentication requires MD5. This implementation runs in
// QuickJS as well as in browsers and Node, without a platform crypto API.
const shifts = [
  [7, 12, 17, 22],
  [5, 9, 14, 20],
  [4, 11, 16, 23],
  [6, 10, 15, 21],
];
const constants = Array.from({ length: 64 }, (_, index) =>
  Math.floor(Math.abs(Math.sin(index + 1)) * 0x100000000),
);

export function md5(input: Uint8Array): string {
  const blockSize = 64;
  const length = Math.ceil((input.length + 9) / blockSize) * blockSize;
  const bytes = new Uint8Array(length);
  const message = new DataView(bytes.buffer);
  bytes.set(input);
  bytes[input.length] = 0x80;
  message.setBigUint64(length - 8, BigInt(input.length) * 8n, true);

  let a = 0x67452301;
  let b = 0xefcdab89;
  let c = 0x98badcfe;
  let d = 0x10325476;
  for (let offset = 0; offset < length; offset += blockSize) {
    let aa = a;
    let bb = b;
    let cc = c;
    let dd = d;
    for (let i = 0; i < 64; i++) {
      const round = i >>> 4;
      let mixed: number;
      let word: number;
      switch (round) {
        case 0:
          mixed = (bb & cc) | (~bb & dd);
          word = i;
          break;
        case 1:
          mixed = (dd & bb) | (~dd & cc);
          word = (5 * i + 1) % 16;
          break;
        case 2:
          mixed = bb ^ cc ^ dd;
          word = (3 * i + 5) % 16;
          break;
        default:
          mixed = cc ^ (bb | ~dd);
          word = (7 * i) % 16;
      }
      const sum =
        aa + mixed + constants[i] + message.getUint32(offset + word * 4, true);
      const shift = shifts[round][i % 4];
      aa = dd;
      dd = cc;
      cc = bb;
      bb = (bb + ((sum << shift) | (sum >>> (32 - shift)))) | 0;
    }
    a = (a + aa) | 0;
    b = (b + bb) | 0;
    c = (c + cc) | 0;
    d = (d + dd) | 0;
  }

  const digest = new Uint8Array(16);
  const words = new DataView(digest.buffer);
  [a, b, c, d].forEach((word, index) => words.setInt32(index * 4, word, true));
  return hex(digest);
}

export function hex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join(
    "",
  );
}
