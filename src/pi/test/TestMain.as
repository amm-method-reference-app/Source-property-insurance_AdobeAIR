package pi.test {
    import flash.display.Sprite;

    /**
     * Compile target of "build.bat test". It extends Sprite only because a SWF needs a display-object root class; it
     * draws nothing. The report goes to trace(), so it appears in the debugger or in flashlog.txt.
     */
    public class TestMain extends Sprite {
        public function TestMain() {
            var runner:TestRunner = new TestRunner();
            runner.run(AllSuites.all());
            trace(runner.report());
        }
    }
}
