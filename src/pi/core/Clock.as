package pi.core {
    /** All time comes from here so tests and jobs can fix "now". Application code must not call new Date() directly. */
    public class Clock {
        private static var _fixed:Date = null;

        public static function now():Date {
            return _fixed != null ? new Date(_fixed.time) : new Date();
        }

        /** Freezes time. Pass a Date. Tests must call clear() in tearDown. */
        public static function setFixed(d:Date):void {
            _fixed = new Date(d.time);
        }

        /** Freezes time at 00:00:00 UTC of an ISO date such as "2012-03-15", plus optional "HH:mm:ss". */
        public static function setFixedIso(iso:String, hhmmss:String = "12:00:00"):void {
            var p:Array = iso.split("-");
            var t:Array = hhmmss.split(":");
            _fixed = new Date(Date.UTC(int(p[0]), int(p[1]) - 1, int(p[2]), int(t[0]), int(t[1]), int(t[2])));
        }

        public static function clear():void {
            _fixed = null;
        }

        public static function get isFixed():Boolean {
            return _fixed != null;
        }
    }
}
