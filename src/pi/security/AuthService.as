package pi.security {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Validate;
    import pi.db.Database;

    /**
     * Login, logout, password change/reset and user maintenance. Authentication here is application-level only:
     * anyone who can read or write the local .db file can bypass it (recorded in docs/ARCHITECTURE.md).
     */
    public class AuthService {
        /** Generic message so a wrong user and a wrong password look the same. */
        public static const BAD_LOGIN:String = "Sign-in failed. Check the user name and password.";

        public static function checkPasswordRules(db:Database, password:String, username:String):void {
            var min:int = Config.getInt(db, Config.PW_MIN_LENGTH);
            if (password == null || password.length < min) {
                throw AppError.validation("The password must be at least " + min + " characters.");
            }
            if (password.length > 128) {
                throw AppError.validation("The password must be at most 128 characters.");
            }
            if (!/[A-Za-z]/.test(password) || !/[0-9]/.test(password)) {
                throw AppError.validation("The password must contain letters and digits.");
            }
            if (username != null && username.length > 0 && password.toLowerCase().indexOf(username.toLowerCase()) >= 0) {
                throw AppError.validation("The password must not contain the user name.");
            }
        }

        /** Returns a Session on success. Failed attempts are counted and the account locks after the configured threshold. */
        public static function login(db:Database, username:String, password:String):Session {
            var name:String = Validate.trim(username);
            var row:Object = (name.length == 0) ? null : db.one("SELECT * FROM app_user WHERE username = :u", {u: name});
            var now:String = DateUtil.stamp();
            if (row == null || password == null) {
                Audit.record(db, 0, name, "user", null, "login", Audit.FAILED, "unknown user");
                throw new AppError(BAD_LOGIN, AppError.DENIED);
            }
            if (int(row.active) != 1) {
                Audit.record(db, Number(row.id), name, "user", row.id, "login", Audit.DENIED, "inactive");
                throw new AppError(BAD_LOGIN, AppError.DENIED);
            }
            if (row.locked_until != null && String(row.locked_until) > now) {
                Audit.record(db, Number(row.id), name, "user", row.id, "login", Audit.DENIED, "locked");
                throw new AppError("This account is locked. Try again later or ask an administrator.", AppError.LOCKED);
            }
            var ok:Boolean = PasswordHasher.verify(password, String(row.salt), String(row.pw_hash), int(row.iterations));
            if (!ok) {
                var failed:int = int(row.failed_count) + 1;
                var threshold:int = Config.getInt(db, Config.LOCKOUT_THRESHOLD);
                var until:String = null;
                if (failed >= threshold) {
                    until = DateUtil.addMinutes(now, Config.getInt(db, Config.LOCKOUT_MINUTES));
                    failed = 0;
                }
                db.exec("UPDATE app_user SET failed_count = :f, locked_until = :l WHERE id = :id", {f: failed, l: until, id: row.id});
                Audit.record(db, Number(row.id), name, "user", row.id, "login", Audit.FAILED, until == null ? "bad password" : "account locked");
                throw new AppError(until == null ? BAD_LOGIN : "Too many failed attempts. The account is locked for a while.",
                    until == null ? AppError.DENIED : AppError.LOCKED);
            }
            db.exec("UPDATE app_user SET failed_count = 0, locked_until = NULL, last_login = :t WHERE id = :id", {t: now, id: row.id});
            var s:Session = new Session(Number(row.id), String(row.username), String(row.display_name), String(row.role),
                Config.getInt(db, Config.SESSION_IDLE_MINUTES));
            s.mustChangePassword = int(row.must_change) == 1;
            Audit.record(db, s.userId, s.username, "user", s.userId, "login", Audit.OK, null);
            return s;
        }

        public static function logout(db:Database, session:Session):void {
            if (session != null && !session.closed) {
                Audit.record(db, session.userId, session.username, "user", session.userId, "logout", Audit.OK, null);
                session.close();
            }
        }

        /** The signed-in user changes their own password; the current password must be supplied. */
        public static function changePassword(ctx:Context, current:String, next:String):void {
            if (ctx.session == null || ctx.session.userId <= 0) {
                throw new AppError("You are not signed in.", AppError.SESSION);
            }
            if (!ctx.session.touch()) {
                throw new AppError("Your session expired. Sign in again.", AppError.SESSION);
            }
            var row:Object = ctx.db.one("SELECT * FROM app_user WHERE id = :id", {id: ctx.session.userId});
            if (row == null || !PasswordHasher.verify(current == null ? "" : current, String(row.salt), String(row.pw_hash), int(row.iterations))) {
                ctx.audit("user", ctx.session.userId, "password.change", Audit.FAILED, "current password wrong");
                throw new AppError("The current password is not correct.", AppError.DENIED);
            }
            checkPasswordRules(ctx.db, next, ctx.session.username);
            setPassword(ctx.db, ctx.session.userId, next, false);
            ctx.session.mustChangePassword = false;
            ctx.audit("user", ctx.session.userId, "password.change", Audit.OK, null);
        }

        /** An administrator sets a temporary password; the user must change it at next login. */
        public static function resetPassword(ctx:Context, userId:Number, newSecret:String):void {
            ctx.require(Permission.ADMIN);
            var row:Object = ctx.db.one("SELECT username FROM app_user WHERE id = :id", {id: userId});
            if (row == null) {
                throw AppError.notFound("User");
            }
            checkPasswordRules(ctx.db, newSecret, String(row.username));
            ctx.db.tx(function():void {
                setPassword(ctx.db, userId, newSecret, true);
                ctx.db.exec("UPDATE app_user SET failed_count = 0, locked_until = NULL WHERE id = :id", {id: userId});
                ctx.audit("user", userId, "password.reset", Audit.OK, null);
            });
        }

        private static function setPassword(db:Database, userId:Number, password:String, mustChange:Boolean):void {
            var salt:String = PasswordHasher.newSalt();
            var iters:int = Config.getInt(db, Config.PW_ITERATIONS);
            db.exec("UPDATE app_user SET salt = :s, pw_hash = :h, iterations = :i, must_change = :m WHERE id = :id",
                {s: salt, h: PasswordHasher.derive(password, salt, iters), i: iters, m: mustChange ? 1 : 0, id: userId});
        }

        /** Creates a user. The audit row never contains the password. Returns the new id. */
        public static function createUser(ctx:Context, username:String, displayName:String, role:String, tempPassword:String):Number {
            ctx.require(Permission.ADMIN);
            var name:String = Validate.required(username, "User name");
            if (!/^[A-Za-z][A-Za-z0-9._-]{2,31}$/.test(name)) {
                throw AppError.validation("User name must be 3 to 32 characters: letters, digits, dot, dash or underscore, starting with a letter.");
            }
            var disp:String = Validate.required(displayName, "Display name");
            Validate.maxLen(disp, 80, "Display name");
            Validate.noControl(disp, "Display name");
            Validate.oneOf(role, Const.ROLES, "Role");
            checkPasswordRules(ctx.db, tempPassword, name);
            if (ctx.db.scalar("SELECT COUNT(*) FROM app_user WHERE username = :u", {u: name}) > 0) {
                throw new AppError("That user name is already taken.", AppError.CONFLICT);
            }
            return ctx.db.tx(function():Number {
                var salt:String = PasswordHasher.newSalt();
                var iters:int = Config.getInt(ctx.db, Config.PW_ITERATIONS);
                var id:Number = ctx.db.insert("INSERT INTO app_user (username, display_name, role, salt, pw_hash, iterations, active, must_change, created_at) " +
                    "VALUES (:u, :d, :r, :s, :h, :i, 1, 1, :t)",
                    {u: name, d: disp, r: role, s: salt, h: PasswordHasher.derive(tempPassword, salt, iters), i: iters, t: DateUtil.stamp()});
                ctx.audit("user", id, "user.create", Audit.OK, "role " + role);
                return id;
            });
        }

        public static function setRole(ctx:Context, userId:Number, role:String):void {
            ctx.require(Permission.ADMIN);
            Validate.oneOf(role, Const.ROLES, "Role");
            var row:Object = ctx.db.one("SELECT role FROM app_user WHERE id = :id", {id: userId});
            if (row == null) {
                throw AppError.notFound("User");
            }
            if (String(row.role) == Const.ROLE_ADMIN && role != Const.ROLE_ADMIN && activeAdminCount(ctx.db) <= 1) {
                throw AppError.state("The last active administrator cannot lose the Admin role.");
            }
            ctx.db.tx(function():void {
                ctx.db.exec("UPDATE app_user SET role = :r WHERE id = :id", {r: role, id: userId});
                ctx.audit("user", userId, "user.role", Audit.OK, String(row.role) + " to " + role);
            });
        }

        public static function setActive(ctx:Context, userId:Number, active:Boolean):void {
            ctx.require(Permission.ADMIN);
            var row:Object = ctx.db.one("SELECT role, active FROM app_user WHERE id = :id", {id: userId});
            if (row == null) {
                throw AppError.notFound("User");
            }
            if (!active && String(row.role) == Const.ROLE_ADMIN && int(row.active) == 1 && activeAdminCount(ctx.db) <= 1) {
                throw AppError.state("The last active administrator cannot be deactivated.");
            }
            ctx.db.tx(function():void {
                ctx.db.exec("UPDATE app_user SET active = :a WHERE id = :id", {a: active ? 1 : 0, id: userId});
                ctx.audit("user", userId, active ? "user.activate" : "user.deactivate", Audit.OK, null);
            });
        }

        public static function activeAdminCount(db:Database):int {
            return int(db.scalar("SELECT COUNT(*) FROM app_user WHERE role = 'Admin' AND active = 1"));
        }

        /** Users for the admin screen. Never returns salt or hash. */
        public static function listUsers(ctx:Context):Array {
            ctx.require(Permission.ADMIN);
            return ctx.db.query("SELECT id, username, display_name, role, active, failed_count, locked_until, must_change, created_at, last_login " +
                "FROM app_user ORDER BY username");
        }

        /** Creates the first administrator in an empty user table (used by first-run setup and the seed loader). */
        public static function createFirstAdmin(db:Database, username:String, displayName:String, password:String):Number {
            if (int(db.scalar("SELECT COUNT(*) FROM app_user")) > 0) {
                throw AppError.state("First-run setup is only available while there are no users.");
            }
            var name:String = Validate.required(username, "User name");
            checkPasswordRules(db, password, name);
            var salt:String = PasswordHasher.newSalt();
            var iters:int = Config.getInt(db, Config.PW_ITERATIONS);
            return db.tx(function():Number {
                var id:Number = db.insert("INSERT INTO app_user (username, display_name, role, salt, pw_hash, iterations, active, must_change, created_at) " +
                    "VALUES (:u, :d, 'Admin', :s, :h, :i, 1, 0, :t)",
                    {u: name, d: Validate.required(displayName, "Display name"), s: salt, h: PasswordHasher.derive(password, salt, iters), i: iters, t: DateUtil.stamp()});
                Audit.record(db, id, name, "user", id, "user.first_admin", Audit.OK, null);
                return id;
            });
        }
    }
}
