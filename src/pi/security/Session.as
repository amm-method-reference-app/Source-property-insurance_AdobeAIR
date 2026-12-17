package pi.security {
    import pi.core.DateUtil;

    /** An authenticated user's session. Idle expiry is checked on every touch(); there is no server-side store. */
    public class Session {
        public var userId:Number;
        public var username:String;
        public var displayName:String;
        public var role:String;
        public var mustChangePassword:Boolean = false;
        public var startedAt:String;
        public var lastActivity:String;
        public var idleMinutes:int = 20;
        public var closed:Boolean = false;

        public function Session(userId:Number, username:String, displayName:String, role:String, idleMinutes:int) {
            this.userId = userId;
            this.username = username;
            this.displayName = displayName;
            this.role = role;
            this.idleMinutes = idleMinutes;
            this.startedAt = DateUtil.stamp();
            this.lastActivity = this.startedAt;
        }

        /** A non-interactive identity for scheduled jobs. It is not a login and has no password. */
        public static function system(idleMinutes:int = 1440):Session {
            return new Session(0, "scheduler", "Scheduler", "Admin", idleMinutes);
        }

        public function get expired():Boolean {
            return closed || DateUtil.minutesBetween(lastActivity, DateUtil.stamp()) > idleMinutes;
        }

        /** Marks activity. Returns false (and does not extend) when the session already expired or was closed. */
        public function touch():Boolean {
            if (expired) {
                return false;
            }
            lastActivity = DateUtil.stamp();
            return true;
        }

        public function close():void {
            closed = true;
        }
    }
}
