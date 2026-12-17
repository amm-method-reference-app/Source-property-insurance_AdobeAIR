package pi.security {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.db.Database;

    /**
     * What every service call receives: the database and the caller's session. Services call require() first, so the
     * check lives at the business boundary and not in the UI. require() also extends the idle timer.
     */
    public class Context {
        public var db:Database;
        public var session:Session;

        public function Context(db:Database, session:Session) {
            this.db = db;
            this.session = session;
        }

        public function get username():String {
            return session == null ? "anonymous" : session.username;
        }

        public function get userId():Number {
            return session == null ? 0 : session.userId;
        }

        public function get role():String {
            return session == null ? "" : session.role;
        }

        public function can(permission:String):Boolean {
            return session != null && !session.expired && Permission.roleHas(session.role, permission);
        }

        /** Throws SESSION when absent/expired, DENIED when the role lacks the permission (and audits the denial). */
        public function require(permission:String):void {
            if (session == null || session.closed) {
                throw new AppError("You are not signed in.", AppError.SESSION);
            }
            if (!session.touch()) {
                throw new AppError("Your session expired. Sign in again.", AppError.SESSION);
            }
            if (!Permission.roleHas(session.role, permission)) {
                if (!db.inTransaction) {
                    Audit.record(db, session.userId, session.username, "permission", permission, "require", Audit.DENIED, "role " + session.role);
                }
                throw new AppError("You do not have permission to do that.", AppError.DENIED);
            }
        }

        public function audit(entity:String, entityId:*, action:String, outcome:String = "OK", detail:String = null):void {
            Audit.record(db, userId, username, entity, entityId, action, outcome, detail);
        }
    }
}
