package pi.test {
    import pi.core.Audit;
    import pi.core.Clock;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.db.Database;
    import pi.db.Schema;
    import pi.security.Context;
    import pi.security.PasswordHasher;
    import pi.security.Session;

    /** Shared fixtures. Everything here uses an in-memory database that is discarded after the test. */
    public class TestSupport {
        public static const TEST_PASSWORD:String = "Test-Passw0rd-1";

        /** A fresh in-memory database with the real schema applied and a fixed clock (2012-03-15 12:00:00 UTC). */
        public static function newDb():Database {
            Clock.setFixedIso("2012-03-15", "12:00:00");
            var db:Database = new Database();
            db.openMemory();
            Schema.create(db);
            // cheap hashing keeps the suites fast; the real default is exercised in SecurityTest
            Config.set(db, Config.PW_ITERATIONS, "2");
            return db;
        }

        /** Inserts a user directly (bypassing AuthService) with TEST_PASSWORD and returns its id. */
        public static function addUser(db:Database, username:String, role:String):Number {
            var salt:String = PasswordHasher.newSalt();
            return db.insert("INSERT INTO app_user (username, display_name, role, salt, pw_hash, iterations, active, must_change, created_at) " +
                "VALUES (:u, :d, :r, :s, :h, 2, 1, 0, :t)",
                {u: username, d: "Test " + username, r: role, s: salt, h: PasswordHasher.derive(TEST_PASSWORD, salt, 2), t: DateUtil.stamp()});
        }

        /** A Context signed in as a new user with the given role. */
        public static function ctxFor(db:Database, role:String, username:String = null):Context {
            var name:String = username == null ? ("t_" + role.toLowerCase()) : username;
            var id:Number = Number(db.scalar("SELECT id FROM app_user WHERE username = :u", {u: name}));
            if (isNaN(id) || id == 0) {
                id = addUser(db, name, role);
            }
            return new Context(db, new Session(id, name, "Test " + name, role, 20));
        }

        public static function adminCtx(db:Database):Context {
            return ctxFor(db, Const.ROLE_ADMIN);
        }

        public static function count(db:Database, table:String):int {
            return int(db.scalar("SELECT COUNT(*) FROM " + table));
        }

        public static function auditCount(db:Database, action:String, outcome:String):int {
            return int(db.scalar("SELECT COUNT(*) FROM audit_log WHERE action = :a AND outcome = :o", {a: action, o: outcome}));
        }
    }
}
