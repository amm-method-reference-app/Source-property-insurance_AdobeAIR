// Prints known-answer vectors for SHA-256, HMAC-SHA-256 and PBKDF2-HMAC-SHA-256 (dkLen 32) as JSON.
// Uses only Node's built-in crypto module. The values are pasted into src/pi/test/SecurityTest.as.
// Usage: node tools/gen_crypto_vectors.js
"use strict";
var crypto = require("crypto");

function sha256Hex(buf) {
  return crypto.createHash("sha256").update(buf).digest("hex");
}

function hmacHex(key, msg) {
  return crypto.createHmac("sha256", key).update(msg).digest("hex");
}

function pbkdf2Hex(password, saltHex, iterations) {
  return crypto.pbkdf2Sync(Buffer.from(password, "utf8"), Buffer.from(saltHex, "hex"), iterations, 32, "sha256").toString("hex");
}

var out = { sha256: [], hmac: [], pbkdf2: [] };

var shaInputs = [
  "",
  "abc",
  "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", // 56 bytes: padding spills into a second block
  "The quick brown fox jumps over the lazy dog",
  new Array(65).join("a") // exactly 64 bytes: one full block plus a padding block
];
shaInputs.forEach(function (text) {
  out.sha256.push({ text: text, hex: sha256Hex(Buffer.from(text, "utf8")) });
});

var hmacCases = [
  { keyHex: "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b", text: "Hi There" },
  { keyHex: Buffer.from("Jefe", "utf8").toString("hex"), text: "what do ya want for nothing?" },
  { keyHex: new Array(132).join("aa"), text: "Test Using Larger Than Block-Size Key - Hash Key First" }
];
hmacCases.forEach(function (c) {
  out.hmac.push({ keyHex: c.keyHex, text: c.text, hex: hmacHex(Buffer.from(c.keyHex, "hex"), Buffer.from(c.text, "utf8")) });
});

var saltHex = Buffer.from("salt", "utf8").toString("hex");
[1, 2, 10].forEach(function (n) {
  out.pbkdf2.push({ password: "password", saltHex: saltHex, iterations: n, hex: pbkdf2Hex("password", saltHex, n) });
});
out.pbkdf2.push({ password: "pässwörd-1", saltHex: "00112233445566778899aabbccddeeff", iterations: 3,
  hex: pbkdf2Hex("pässwörd-1", "00112233445566778899aabbccddeeff", 3) });

console.log(JSON.stringify(out, null, 2));
