package pi.test {
    /** Slice C (billing and reinsurance) suites. Status: Not run. */
    public class SuitesC {
        public static function all():Array {
            return [
                new BillingTest(),
                new RefundTest(),
                new InstallmentTest(),
                new PremiumChangeTest(),
                new CommissionTest(),
                new OverdueTest(),
                new ReinsuranceTest()
            ];
        }
    }
}
