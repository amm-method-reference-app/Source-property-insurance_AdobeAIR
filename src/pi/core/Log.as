package pi.core {
    import pi.db.Database;

    /** Operational log. Rows go to error_log; nothing secret may be passed in. Failures to log never throw. */
    public class Log {
        public static function write(db:Database, level:String, source:String, message:String):void {
            try {
                var msg:String = message == null ? "" : message;
                if (msg.length > 1000) {
                    msg = msg.substr(0, 1000);
                }
                db.exec("INSERT INTO error_log (ts, level, source, message) VALUES (:ts, :level, :source, :message)",
                    {ts: DateUtil.stamp(), level: level, source: source, message: msg});
            } catch (e:Error) {
                trace("Log failure: " + e.message);
            }
        }

        public static function info(db:Database, source:String, message:String):void {
            write(db, "INFO", source, message);
        }

        public static function warn(db:Database, source:String, message:String):void {
            write(db, "WARN", source, message);
        }

        public static function error(db:Database, source:String, message:String):void {
            write(db, "ERROR", source, message);
        }
    }
}
