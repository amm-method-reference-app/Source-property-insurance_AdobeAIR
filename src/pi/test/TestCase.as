package pi.test {
    import pi.core.AppError;

    /**
     * Minimal xUnit-style base class (written for this project; FlexUnit is not assumed to be installed).
     * A suite overrides register() and calls add("name", function():void {...}) once per test; setUp()/tearDown() run around each.
     * Assertions throw TestFailure. Status of every suite in this project: Not run.
     */
    public class TestCase {
        public var tests:Array = [];

        public function register():void {
        }

        public function setUp():void {
        }

        public function tearDown():void {
        }

        protected function add(name:String, fn:Function):void {
            tests.push({name: name, fn: fn});
        }

        protected function fail(message:String):void {
            throw new TestFailure(message);
        }

        protected function assertTrue(value:Boolean, message:String = "expected true"):void {
            if (!value) {
                fail(message);
            }
        }

        protected function assertFalse(value:Boolean, message:String = "expected false"):void {
            if (value) {
                fail(message);
            }
        }

        protected function assertEquals(expected:*, actual:*, message:String = ""):void {
            if (expected !== actual) {
                fail((message.length > 0 ? message + ": " : "") + "expected <" + expected + "> but was <" + actual + ">");
            }
        }

        protected function assertNull(value:*, message:String = "expected null"):void {
            if (value != null) {
                fail(message);
            }
        }

        protected function assertNotNull(value:*, message:String = "expected a value"):void {
            if (value == null) {
                fail(message);
            }
        }

        /** Runs fn and requires it to throw an AppError with the given code (any code when code is empty). */
        protected function assertThrows(fn:Function, code:String = "", message:String = ""):void {
            var thrown:Error = null;
            try {
                fn();
            } catch (e:Error) {
                thrown = e;
            }
            if (thrown == null) {
                fail((message.length > 0 ? message + ": " : "") + "expected an error but none was thrown");
            }
            if (code.length > 0) {
                var ae:AppError = thrown as AppError;
                if (ae == null) {
                    fail("expected AppError " + code + " but got " + thrown.name + ": " + thrown.message);
                } else if (ae.code != code) {
                    fail("expected AppError " + code + " but got " + ae.code + ": " + ae.message);
                }
            }
        }
    }
}
