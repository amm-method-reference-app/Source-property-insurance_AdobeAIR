package pi.test {
    /** Slice D (admin, seed, jobs) suites, second half. Status of every suite: Not run. */
    public class SuitesD2 {
        public static function all():Array {
            return [new AdminTest(), new SeedTest(), new JobTest()];
        }
    }
}
