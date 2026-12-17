package pi.test {
    import flash.utils.ByteArray;

    import pi.security.PasswordHasher;
    import pi.security.Sha256;

    /**
     * Known-answer tests for the hand-written SHA-256, HMAC-SHA-256 and PBKDF2. Every expected hex string below was printed by
     * `node tools/gen_crypto_vectors.js` (Node's built-in crypto module), not computed here. Status: Not run.
     */
    public class CryptoTest extends TestCase {
        private function repeat(unit:String, n:int):String {
            var out:String = "";
            for (var i:int = 0; i < n; i++) {
                out += unit;
            }
            return out;
        }

        private function hmacHex(keyHex:String, text:String):String {
            return Sha256.toHex(Sha256.hmac(Sha256.fromHex(keyHex), Sha256.utf8(text)));
        }

        override public function register():void {
            // SHA-256 padding: message + 0x80 + zeros + 8 length bytes must fill whole 64-byte blocks.
            // "" and "abc" need one block; the 56-char NIST string (56+1+8 = 65) and 64 'a' (64+1+8 = 73) need two.
            add("sha256 of the empty string", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Sha256.hexOf(""));
            });

            add("sha256 of abc", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Sha256.hexOf("abc"));
            });

            add("sha256 of the 56-character NIST string spills padding into a second block", function():void {
                var text:String = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
                assertEquals(56, text.length, "test input length");
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", Sha256.hexOf(text));
            });

            add("sha256 of a sentence", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592",
                    Sha256.hexOf("The quick brown fox jumps over the lazy dog"));
            });

            add("sha256 of exactly 64 bytes (one full block plus a padding block)", function():void {
                var text:String = repeat("a", 64);
                assertEquals(64, text.length, "test input length");
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb", Sha256.hexOf(text));
            });

            add("digest is 32 bytes and leaves the input position alone", function():void {
                var input:ByteArray = Sha256.utf8("abc");
                var out:ByteArray = Sha256.digest(input);
                assertEquals(32, out.length);
                assertEquals(0, input.position);
            });

            add("hex helpers round-trip", function():void {
                assertEquals("00ff10ab", Sha256.toHex(Sha256.fromHex("00ff10ab")));
                assertEquals(0, Sha256.fromHex("").length);
            });

            add("utf8 encodes non-ASCII text as multi-byte sequences", function():void {
                // p=70, a-umlaut=c3 a4, s=73, s=73, w=77, o-umlaut=c3 b6, r=72, d=64, '-'=2d, '1'=31: 10 characters, 12 bytes.
                // \u escapes keep the test independent of the source file encoding (U+00E4, U+00F6; euro sign U+20AC = e2 82 ac).
                var text:String = "p\u00E4ssw\u00F6rd-1";
                assertEquals(10, text.length);
                assertEquals(12, Sha256.utf8(text).length);
                assertEquals("70c3a4737377c3b672642d31", Sha256.toHex(Sha256.utf8(text)));
                assertEquals("e282ac", Sha256.toHex(Sha256.utf8("\u20AC")));
            });

            add("hmac RFC 4231 case 1 (20-byte key)", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7",
                    hmacHex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b", "Hi There"));
            });

            add("hmac RFC 4231 case 2 (key shorter than the block)", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js ("Jefe" = 4a656665)
                assertEquals("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843",
                    hmacHex("4a656665", "what do ya want for nothing?"));
            });

            add("hmac with a key longer than the 64-byte block is hashed first", function():void {
                // 131 bytes of 0xaa, from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
                    hmacHex(repeat("aa", 131), "Test Using Larger Than Block-Size Key - Hash Key First"));
            });

            add("hmac key length boundary: 65 bytes is hashed, 64 bytes is used as is", function():void {
                // No external vector here; this checks the rule from RFC 2104 (keys longer than the block are replaced by their hash).
                var msg:String = "boundary";
                var longKey:String = repeat("aa", 65);
                var exactKey:String = repeat("aa", 64);
                assertEquals(hmacHex(Sha256.toHex(Sha256.digest(Sha256.fromHex(longKey))), msg), hmacHex(longKey, msg));
                assertFalse(hmacHex(Sha256.toHex(Sha256.digest(Sha256.fromHex(exactKey))), msg) == hmacHex(exactKey, msg),
                    "a 64-byte key must not be hashed");
            });

            add("pbkdf2 password/salt with 1 iteration", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js (salt 73616c74 = "salt")
                assertEquals("120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
                    PasswordHasher.derive("password", "73616c74", 1));
            });

            add("pbkdf2 password/salt with 2 iterations", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
                    PasswordHasher.derive("password", "73616c74", 2));
            });

            add("pbkdf2 password/salt with 10 iterations", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js
                assertEquals("653cc888d937efe22810a5cbdb25a5bd82e2ebb27a800f85cfa360a6d925198e",
                    PasswordHasher.derive("password", "73616c74", 10));
            });

            add("pbkdf2 with a non-ASCII password uses UTF-8 bytes", function():void {
                // from Node's crypto via tools/gen_crypto_vectors.js; Node hashed the UTF-8 bytes 70c3a4737377c3b672642d31
                // (the password is written with \u escapes: p, a-umlaut, s, s, w, o-umlaut, r, d, -, 1)
                var pw:String = "p\u00E4ssw\u00F6rd-1";
                var salt:String = "00112233445566778899aabbccddeeff";
                assertEquals("30927f4a4f2388fd8f7f14f817fea873744562de2444c25cdcf153260206308e", PasswordHasher.derive(pw, salt, 3));
                assertTrue(PasswordHasher.verify(pw, salt, "30927f4a4f2388fd8f7f14f817fea873744562de2444c25cdcf153260206308e", 3));
                assertFalse(PasswordHasher.verify("passwoerd-1", salt, "30927f4a4f2388fd8f7f14f817fea873744562de2444c25cdcf153260206308e", 3));
            });

            add("derive returns 64 lowercase hex characters", function():void {
                assertTrue(/^[0-9a-f]{64}$/.test(PasswordHasher.derive("Abcdefghi1", "00ff", 2)));
            });

            add("constantTimeEquals compares whole strings", function():void {
                assertTrue(PasswordHasher.constantTimeEquals("abcdef", "abcdef"));
                assertTrue(PasswordHasher.constantTimeEquals("", ""));
                assertFalse(PasswordHasher.constantTimeEquals("abcdef", "abcdeg"), "last character differs");
                assertFalse(PasswordHasher.constantTimeEquals("abcdef", "Abcdef"), "case differs");
                assertFalse(PasswordHasher.constantTimeEquals("abc", "abcd"), "different length");
                assertFalse(PasswordHasher.constantTimeEquals(null, "abc"));
                assertFalse(PasswordHasher.constantTimeEquals("abc", null));
            });

            add("newSalt gives 32 hex characters and two calls differ", function():void {
                // Depends on flash.crypto.generateRandomBytes, which is unverified (no AIR runtime was available).
                // Two 16-byte random values collide with probability 2^-128, so a failure means the generator is broken.
                var first:String = PasswordHasher.newSalt();
                var second:String = PasswordHasher.newSalt();
                assertTrue(/^[0-9a-f]{32}$/.test(first), "first salt: " + first);
                assertTrue(/^[0-9a-f]{32}$/.test(second), "second salt: " + second);
                assertFalse(first == second, "two salts must differ");
            });

            add("verify accepts the right password and rejects wrong inputs", function():void {
                var salt:String = PasswordHasher.newSalt();
                var stored:String = PasswordHasher.derive(TestSupport.TEST_PASSWORD, salt, 2);
                assertTrue(PasswordHasher.verify(TestSupport.TEST_PASSWORD, salt, stored, 2));
                assertFalse(PasswordHasher.verify("Test-Passw0rd-2", salt, stored, 2), "wrong password");
                assertFalse(PasswordHasher.verify(TestSupport.TEST_PASSWORD, salt, stored, 3), "wrong iteration count");
                assertFalse(PasswordHasher.verify(TestSupport.TEST_PASSWORD, "00112233", stored, 2), "wrong salt");
                assertFalse(PasswordHasher.verify("", salt, stored, 2), "empty password");
            });
        }
    }
}
