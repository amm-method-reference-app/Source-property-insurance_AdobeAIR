package pi.test {
    /** Slice D (documents, tasks, reports) suites, first half. Status of every suite: Not run. */
    public class SuitesD1 {
        public static function all():Array {
            return [new DocumentTest(), new TaskTest(), new ReportTest()];
        }
    }
}
