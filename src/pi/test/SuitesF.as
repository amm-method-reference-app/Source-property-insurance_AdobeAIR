package pi.test {
    /** Foundation suites: crypto, security and core. Status of every suite: Not run. */
    public class SuitesF {
        public static function all():Array {
            return [new CryptoTest(), new SecurityTest(), new CoreTest()];
        }
    }
}
