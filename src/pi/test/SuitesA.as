package pi.test {
    /** Slice A (customers, properties, rating) suites. Status of every suite: Not run. */
    public class SuitesA {
        public static function all():Array {
            return [new CustomerTest(), new PropertyTest(), new RatingTest()];
        }
    }
}
