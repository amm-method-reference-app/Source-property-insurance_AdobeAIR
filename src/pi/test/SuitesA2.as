package pi.test {
    /**
     * Policy and underwriting suites. Add SuitesA2.all() to the runner's list.
     * Status of every suite: Not run.
     */
    public class SuitesA2 {
        public static function all():Array {
            return [new PolicyTest(), new PolicyLifecycleTest(), new UnderwritingTest()];
        }
    }
}
