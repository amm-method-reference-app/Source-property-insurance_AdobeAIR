package pi.test {
    /** Thrown by assertions. Kept separate from AppError so a test cannot pass by accident when a service throws. */
    public class TestFailure extends Error {
        public function TestFailure(message:String) {
            super(message);
            this.name = "TestFailure";
        }
    }
}
