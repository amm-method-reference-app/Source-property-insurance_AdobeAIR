package pi.test {
    import pi.core.Clock;

    /** Runs suites in order and returns a plain-text report. Each test is isolated: setUp, test, tearDown, with the clock reset after. */
    public class TestRunner {
        public var passed:int = 0;
        public var failed:int = 0;
        public var lines:Array = [];

        public function run(suites:Array):void {
            for each (var suite:TestCase in suites) {
                suite.tests = [];
                suite.register();
                var suiteName:String = String(suite).replace("[object ", "").replace("]", "");
                for each (var t:Object in suite.tests) {
                    runOne(suite, suiteName, t);
                }
            }
        }

        private function runOne(suite:TestCase, suiteName:String, t:Object):void {
            var label:String = suiteName + "." + t.name;
            try {
                suite.setUp();
                try {
                    t.fn();
                } finally {
                    try {
                        suite.tearDown();
                    } catch (e2:Error) {
                        lines.push("  (tearDown error in " + label + ": " + e2.message + ")");
                    }
                    Clock.clear();
                }
                passed++;
                lines.push("PASS " + label);
            } catch (e:Error) {
                failed++;
                lines.push("FAIL " + label + " -- " + e.name + ": " + e.message);
            }
        }

        public function get total():int {
            return passed + failed;
        }

        public function report():String {
            var s:String = lines.join("\n");
            s += "\n\n" + total + " tests, " + passed + " passed, " + failed + " failed";
            return s;
        }
    }
}
