package pi.app {
    import flash.filesystem.File;

    import pi.core.AppError;
    import pi.core.Config;
    import pi.db.Database;
    import pi.db.Schema;
    import pi.security.AuthService;
    import pi.security.Context;
    import pi.security.Permission;
    import pi.security.Session;

    /**
     * The one object the UI shares: the open database and the signed-in session. Views read model.ctx for every service call.
     * The database file lives in File.applicationStorageDirectory, which is local to the current Windows user.
     */
    public class AppModel {
        public static const DB_FILE_NAME:String = "pi-demo.db";
        public static const DOC_DIR_NAME:String = "documents";

        public var db:Database = null;
        public var session:Session = null;
        public var lastError:String = "";

        public function get dbFile():File {
            return File.applicationStorageDirectory.resolvePath(DB_FILE_NAME);
        }

        public function get documentDir():File {
            return File.applicationStorageDirectory.resolvePath(DOC_DIR_NAME);
        }

        public function get isConnected():Boolean {
            return db != null && db.isOpen;
        }

        public function get signedIn():Boolean {
            return session != null && !session.closed && !session.expired;
        }

        public function get ctx():Context {
            return new Context(db, session);
        }

        public function can(permission:String):Boolean {
            return signedIn && Permission.roleHas(session.role, permission);
        }

        /** Opens the local database file, creating the schema on first use. Returns true when the schema was just created (no users yet). */
        public function connect():Boolean {
            var d:Database = new Database();
            d.open(dbFile);
            var created:Boolean = false;
            if (!Schema.exists(d)) {
                Schema.create(d);
                created = true;
            }
            db = d;
            return created;
        }

        public function disconnect():void {
            if (session != null) {
                try {
                    AuthService.logout(db, session);
                } catch (e:Error) {
                }
                session = null;
            }
            if (db != null) {
                db.close();
                db = null;
            }
        }

        public function signIn(username:String, secret:String):void {
            if (!isConnected) {
                throw new AppError("The database is not open.", AppError.DB);
            }
            session = AuthService.login(db, username, secret);
        }

        public function signOut():void {
            if (db != null && session != null) {
                AuthService.logout(db, session);
            }
            session = null;
        }

        public function get needsFirstAdmin():Boolean {
            return isConnected && int(db.scalar("SELECT COUNT(*) FROM app_user")) == 0;
        }

        public function get searchLimit():int {
            return isConnected ? Config.searchLimit(db) : 200;
        }
    }
}
