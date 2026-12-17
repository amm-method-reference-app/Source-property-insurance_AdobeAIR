package pi.test {
    /** Slice B (claims) suites. Status of every suite: Not run. */
    public class SuitesB {
        public static function all():Array {
            return [new FraudTest(), new ClaimTest(), new ClaimWorkflowTest(), new ClaimPaymentTest(), new ClaimRecoveryTest(), new ClaimJobTest()];
        }
    }
}
