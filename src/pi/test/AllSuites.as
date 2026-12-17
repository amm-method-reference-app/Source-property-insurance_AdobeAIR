package pi.test {
    /** Every suite in run order. Each SuitesX.all() returns the test cases of one slice. */
    public class AllSuites {
        public static function all():Array {
            return SuitesF.all().concat(SuitesA.all(), SuitesA2.all(), SuitesB.all(), SuitesC.all(), SuitesD1.all(), SuitesD2.all());
        }
    }
}
