package pi.job {
    import flash.events.TimerEvent;
    import flash.utils.Timer;

    import pi.core.Const;
    import pi.core.Log;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Session;

    /**
     * Runs the due jobs once a minute while the application is open. It is not a system service: nothing runs when
     * the application is closed, and the next run happens at the first tick after start. The scheduler acts as the
     * built-in "Scheduler" user, so every job it runs is attributed to that name in the audit trail.
     */
    public class JobScheduler {
        private static const TICK_MS:int = 60000;

        private var _timer:Timer;
        private var _db:Database;

        public function JobScheduler() {
            _timer = new Timer(TICK_MS);
        }

        public function get running():Boolean {
            return _timer.running;
        }

        /** Starts ticking against db. Calling start() while it already runs changes nothing. */
        public function start(db:Database):void {
            if (_timer.running) {
                return;
            }
            _db = db;
            _timer.addEventListener(TimerEvent.TIMER, onTimer);
            _timer.start();
        }

        public function stop():void {
            if (!_timer.running) {
                return;
            }
            _timer.stop();
            _timer.removeEventListener(TimerEvent.TIMER, onTimer);
        }

        /**
         * Runs every job that is due and returns how many ran. The timer calls this; it is public so the tests can
         * drive a tick without waiting a minute. A job that throws is logged and the next one still runs.
         */
        public function tick():int {
            if (_db == null) {
                return 0;
            }
            var ctx:Context = new Context(_db, Session.system());
            var ran:int = 0;
            for (var i:int = 0; i < Const.JOB_NAMES.length; i++) {
                var name:String = String(Const.JOB_NAMES[i]);
                try {
                    if (JobRunner.isDue(_db, name)) {
                        JobRunner.run(ctx, name);
                        ran++;
                    }
                } catch (e:Error) {
                    Log.error(_db, "JobScheduler.tick", name + ": " + e.message);
                }
            }
            return ran;
        }

        private function onTimer(e:TimerEvent):void {
            tick();
        }
    }
}
