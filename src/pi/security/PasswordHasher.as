package pi.security {
    import flash.crypto.generateRandomBytes;
    import flash.utils.ByteArray;

    /**
     * Password storage: PBKDF2-HMAC-SHA-256 with a per-user random salt, written for this project on top of Sha256.
     * The iteration count is stored per user (app_user.iterations) so it can be raised later. The default of 1000 is a
     * sample setting chosen so ActionScript stays responsive; it is far below current guidance and is recorded as a
     * limitation in docs/ARCHITECTURE.md. Passwords are never logged or stored.
     */
    public class PasswordHasher {
        public static function newSalt():String {
            return Sha256.toHex(generateRandomBytes(16));
        }

        /** PBKDF2-HMAC-SHA-256, one 32-byte block (dkLen = 32). Returns lowercase hex. */
        public static function derive(password:String, saltHex:String, iterations:int):String {
            var key:ByteArray = Sha256.utf8(password);
            var salt:ByteArray = Sha256.fromHex(saltHex);
            var first:ByteArray = new ByteArray();
            first.writeBytes(salt);
            first.writeInt(1);
            first.position = 0;
            var u:ByteArray = Sha256.hmac(key, first);
            var t:Array = [];
            var i:int;
            for (i = 0; i < 32; i++) {
                t.push(u[i]);
            }
            for (var round:int = 1; round < iterations; round++) {
                u = Sha256.hmac(key, u);
                for (i = 0; i < 32; i++) {
                    t[i] = t[i] ^ u[i];
                }
            }
            var out:ByteArray = new ByteArray();
            for (i = 0; i < 32; i++) {
                out.writeByte(t[i]);
            }
            return Sha256.toHex(out);
        }

        /** Compares two hex strings without exiting early on the first difference. */
        public static function constantTimeEquals(a:String, b:String):Boolean {
            if (a == null || b == null || a.length != b.length) {
                return false;
            }
            var diff:int = 0;
            for (var i:int = 0; i < a.length; i++) {
                diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
            }
            return diff == 0;
        }

        /** Verifies against the STORED salt and hash. Never generates a new salt. */
        public static function verify(password:String, saltHex:String, storedHash:String, iterations:int):Boolean {
            return constantTimeEquals(derive(password, saltHex, iterations), storedHash);
        }
    }
}
