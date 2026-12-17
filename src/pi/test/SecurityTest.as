package pi.test {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Clock;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.AuthService;
    import pi.security.Context;
    import pi.security.Permission;
    import pi.security.Session;

    /**
     * Login, lockout, sessions, password rules, user administration, audit content and the role matrix.
     * Clock is 2012-03-15 12:00:00 (TestSupport.newDb). Defaults used in the arithmetic: LOCKOUT_THRESHOLD 5,
     * LOCKOUT_MINUTES 15, SESSION_IDLE_MINUTES 20, PW_MIN_LENGTH 10. Status: Not run.
     */
    public class SecurityTest extends TestCase {
        private var db:Database;

        override public function setUp():void {
            db = TestSupport.newDb();
        }

        override public function tearDown():void {
            db.close();
        }

        /** The AppError from a login attempt that must fail. */
        private function loginError(username:String, password:String):AppError {
            try {
                AuthService.login(db, username, password);
            } catch (e:AppError) {
                return e;
            }
            fail("login unexpectedly succeeded for " + username);
            return null;
        }

        private function failedCount(username:String):int {
            return int(db.scalar("SELECT failed_count FROM app_user WHERE username = :u", {u: username}));
        }

        override public function register():void {
            add("login succeeds with the right password and records last_login", function():void {
                var id:Number = TestSupport.addUser(db, "alice", Const.ROLE_CSR);
                var s:Session = AuthService.login(db, "alice", TestSupport.TEST_PASSWORD);
                assertEquals(id, s.userId);
                assertEquals("alice", s.username);
                assertEquals(Const.ROLE_CSR, s.role);
                assertEquals(20, s.idleMinutes, "SESSION_IDLE_MINUTES default");
                assertFalse(s.mustChangePassword);
                assertEquals("2012-03-15 12:00:00", String(db.scalar("SELECT last_login FROM app_user WHERE id = :id", {id: id})));
                assertEquals(1, TestSupport.auditCount(db, "login", Audit.OK));
            });

            add("a wrong password and an unknown user get the same message and code", function():void {
                TestSupport.addUser(db, "alice", Const.ROLE_CSR);
                var wrong:AppError = loginError("alice", "Wrong-Passw0rd-9");
                var unknown:AppError = loginError("nobody", "Wrong-Passw0rd-9");
                assertEquals(AuthService.BAD_LOGIN, wrong.message);
                assertEquals(AuthService.BAD_LOGIN, unknown.message);
                assertEquals(AppError.DENIED, wrong.code);
                assertEquals(AppError.DENIED, unknown.code);
                assertEquals(1, failedCount("alice"));
            });

            add("the account locks at LOCKOUT_THRESHOLD failures and then refuses the right password", function():void {
                TestSupport.addUser(db, "locky", Const.ROLE_CSR);
                var n:int = Config.getInt(db, Config.LOCKOUT_THRESHOLD);
                for (var i:int = 1; i < n; i++) {
                    assertEquals(AppError.DENIED, loginError("locky", "Wrong-Passw0rd-9").code, "failure " + i);
                }
                assertEquals(AppError.LOCKED, loginError("locky", "Wrong-Passw0rd-9").code, "failure " + n);
                // locked at 12:00:00 plus LOCKOUT_MINUTES (15)
                assertEquals("2012-03-15 12:15:00", String(db.scalar("SELECT locked_until FROM app_user WHERE username = 'locky'")));
                assertEquals(0, failedCount("locky"), "the counter restarts when the lock is applied");
                assertEquals(AppError.LOCKED, loginError("locky", TestSupport.TEST_PASSWORD).code, "right password while locked");
                assertEquals(1, TestSupport.auditCount(db, "login", Audit.DENIED));
            });

            add("the lock lifts exactly LOCKOUT_MINUTES (15) after it was applied", function():void {
                TestSupport.addUser(db, "locky", Const.ROLE_CSR);
                var n:int = Config.getInt(db, Config.LOCKOUT_THRESHOLD);
                for (var i:int = 0; i < n; i++) {
                    loginError("locky", "Wrong-Passw0rd-9");
                }
                Clock.setFixedIso("2012-03-15", "12:14:59");
                assertEquals(AppError.LOCKED, loginError("locky", TestSupport.TEST_PASSWORD).code, "one second early");
                Clock.setFixedIso("2012-03-15", "12:15:00");
                var s:Session = AuthService.login(db, "locky", TestSupport.TEST_PASSWORD);
                assertEquals("locky", s.username);
                assertNull(db.scalar("SELECT locked_until FROM app_user WHERE username = 'locky'"));
            });

            add("a session expires once idle time passes SESSION_IDLE_MINUTES (20)", function():void {
                TestSupport.addUser(db, "alice", Const.ROLE_CSR);
                var s:Session = AuthService.login(db, "alice", TestSupport.TEST_PASSWORD);
                // last activity 12:00:00; 20 minutes exactly is still inside the window, 20 min 1 s is not
                Clock.setFixedIso("2012-03-15", "12:20:00");
                assertFalse(s.expired, "exactly 20 minutes");
                Clock.setFixedIso("2012-03-15", "12:20:01");
                assertTrue(s.expired);
                assertFalse(s.touch(), "an expired session cannot be revived");
                assertThrows(function():void { new Context(db, s).require(Permission.CUSTOMER_READ); }, AppError.SESSION);
            });

            add("touch moves the idle window forward", function():void {
                TestSupport.addUser(db, "alice", Const.ROLE_CSR);
                var s:Session = AuthService.login(db, "alice", TestSupport.TEST_PASSWORD);
                Clock.setFixedIso("2012-03-15", "12:10:00");
                assertTrue(s.touch());
                Clock.setFixedIso("2012-03-15", "12:30:00");
                assertFalse(s.expired, "20 minutes after the 12:10 touch");
                Clock.setFixedIso("2012-03-15", "12:30:01");
                assertTrue(s.expired);
            });

            add("logout closes the session and is audited once", function():void {
                TestSupport.addUser(db, "alice", Const.ROLE_CSR);
                var s:Session = AuthService.login(db, "alice", TestSupport.TEST_PASSWORD);
                AuthService.logout(db, s);
                AuthService.logout(db, s);
                assertTrue(s.closed);
                assertEquals(1, TestSupport.auditCount(db, "logout", Audit.OK));
                assertThrows(function():void { new Context(db, s).require(Permission.CUSTOMER_READ); }, AppError.SESSION);
            });

            add("changePassword refuses a short, digit-less or user-name-containing password", function():void {
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                // minimum 10 characters
                assertThrows(function():void { AuthService.changePassword(csr, TestSupport.TEST_PASSWORD, "Short1"); }, AppError.VALIDATION);
                // letters and digits: "NoDigitsHere" is 12 characters with no digit
                assertThrows(function():void { AuthService.changePassword(csr, TestSupport.TEST_PASSWORD, "NoDigitsHere"); }, AppError.VALIDATION);
                // "t_csr" (the user name) appears inside a 14-character password
                assertThrows(function():void { AuthService.changePassword(csr, TestSupport.TEST_PASSWORD, "t_csr-Passw0rd"); }, AppError.VALIDATION);
            });

            add("changePassword needs the correct current password, is audited when wrong, and works when right", function():void {
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                assertThrows(function():void { AuthService.changePassword(csr, "Wrong-Passw0rd-9", "New-Passw0rd-2"); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "password.change", Audit.FAILED));
                AuthService.changePassword(csr, TestSupport.TEST_PASSWORD, "New-Passw0rd-2");
                assertEquals(1, TestSupport.auditCount(db, "password.change", Audit.OK));
                assertEquals("t_csr", AuthService.login(db, "t_csr", "New-Passw0rd-2").username);
                assertEquals(AppError.DENIED, loginError("t_csr", TestSupport.TEST_PASSWORD).code, "the old password no longer works");
            });

            add("createUser needs admin.manage and creates a user who must change the password", function():void {
                var admin:Context = TestSupport.adminCtx(db);
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                var before:int = TestSupport.count(db, "app_user");
                assertThrows(function():void { AuthService.createUser(csr, "newuser", "New User", Const.ROLE_CSR, "Temp-Passw0rd-1"); }, AppError.DENIED);
                assertEquals(before, TestSupport.count(db, "app_user"), "a denied call creates nothing");
                var id:Number = AuthService.createUser(admin, "newuser", "New User", Const.ROLE_CSR, "Temp-Passw0rd-1");
                assertTrue(id > 0);
                assertTrue(AuthService.login(db, "newuser", "Temp-Passw0rd-1").mustChangePassword);
                assertEquals(1, TestSupport.auditCount(db, "user.create", Audit.OK));
            });

            add("the last active administrator cannot be demoted or deactivated", function():void {
                var admin:Context = TestSupport.adminCtx(db);
                var adminId:Number = admin.userId;
                assertThrows(function():void { AuthService.setRole(admin, adminId, Const.ROLE_CSR); }, AppError.STATE);
                assertThrows(function():void { AuthService.setActive(admin, adminId, false); }, AppError.STATE);
                var second:Number = TestSupport.addUser(db, "admin2", Const.ROLE_ADMIN);
                AuthService.setActive(admin, second, false);
                assertThrows(function():void { AuthService.setActive(admin, adminId, false); }, AppError.STATE, "still the only active admin");
                AuthService.setActive(admin, second, true);
                AuthService.setRole(admin, second, Const.ROLE_CSR);
                assertThrows(function():void { AuthService.setRole(admin, adminId, Const.ROLE_CSR); }, AppError.STATE, "only admin left");
                assertEquals(1, AuthService.activeAdminCount(db));
            });

            add("listUsers needs admin.manage and never returns pw_hash or salt", function():void {
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                assertThrows(function():void { AuthService.listUsers(csr); }, AppError.DENIED);
                var rows:Array = AuthService.listUsers(TestSupport.adminCtx(db));
                assertEquals(2, rows.length);
                for each (var row:Object in rows) {
                    assertFalse(row.hasOwnProperty("pw_hash"), "pw_hash in row for " + row.username);
                    assertFalse(row.hasOwnProperty("salt"), "salt in row for " + row.username);
                }
            });

            add("no audit row detail contains a password that was typed", function():void {
                var admin:Context = TestSupport.adminCtx(db);
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                var typed:Array = [TestSupport.TEST_PASSWORD, "Wrong-Passw0rd-9", "New-Passw0rd-2", "Reset-Passw0rd-4"];
                AuthService.logout(db, AuthService.login(db, "t_admin", TestSupport.TEST_PASSWORD));
                loginError("t_admin", "Wrong-Passw0rd-9");
                loginError("nobody", TestSupport.TEST_PASSWORD);
                var newId:Number = AuthService.createUser(admin, "newuser", "New User", Const.ROLE_CSR, TestSupport.TEST_PASSWORD);
                assertThrows(function():void { AuthService.changePassword(csr, "Wrong-Passw0rd-9", "New-Passw0rd-2"); }, AppError.DENIED);
                AuthService.changePassword(csr, TestSupport.TEST_PASSWORD, "New-Passw0rd-2");
                AuthService.resetPassword(admin, newId, "Reset-Passw0rd-4");
                var rows:Array = db.query("SELECT * FROM audit_log");
                // login OK, logout OK, login FAILED x2, user.create, password.change FAILED and OK, password.reset
                assertEquals(8, rows.length, "audit rows written");
                for each (var row:Object in rows) {
                    for each (var pw:String in typed) {
                        assertFalse(String(row.detail).indexOf(pw) >= 0, "audit row " + row.id + " contains a password");
                    }
                }
            });

            add("Context.require denies a role without the permission and audits the denial", function():void {
                var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                assertThrows(function():void { csr.require(Permission.ADMIN); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", Audit.DENIED));
                var row:Object = db.one("SELECT entity, entity_id, detail FROM audit_log WHERE action = 'require'");
                assertEquals("permission", row.entity);
                assertEquals(Permission.ADMIN, row.entity_id);
                assertEquals("role CSR", row.detail);
                csr.require(Permission.CUSTOMER_READ);
                assertEquals(1, TestSupport.auditCount(db, "require", Audit.DENIED), "an allowed call is not audited as a denial");
            });

            add("role matrix spot checks", function():void {
                assertTrue(Permission.roleHas(Const.ROLE_CSR, Permission.CUSTOMER_WRITE));
                assertFalse(Permission.roleHas(Const.ROLE_CSR, Permission.POLICY_BIND), "CSRs do not bind policies");
                assertFalse(Permission.roleHas(Const.ROLE_READONLY, Permission.CUSTOMER_WRITE));
                assertTrue(Permission.roleHas(Const.ROLE_ADJUSTER, Permission.CLAIM_PAY));
                assertFalse(Permission.roleHas(Const.ROLE_ADJUSTER, Permission.CLAIM_PAY_APPROVE), "approval is a separate permission");
                assertTrue(Permission.roleHas(Const.ROLE_MANAGER, Permission.CLAIM_PAY_APPROVE));
                assertFalse(Permission.roleHas(Const.ROLE_MANAGER, Permission.ADMIN));
                assertTrue(Permission.roleHas(Const.ROLE_BILLING, Permission.BILLING_WRITE));
                assertFalse(Permission.roleHas(Const.ROLE_BILLING, Permission.REFUND_APPROVE));
                assertTrue(Permission.roleHas(Const.ROLE_UNDERWRITER, Permission.POLICY_BIND));
                assertEquals(Permission.ALL.length, Permission.permissionsFor(Const.ROLE_ADMIN).length, "Admin holds every permission");
                assertEquals(0, Permission.permissionsFor("Nobody").length, "an unknown role holds nothing");
                assertTrue(TestSupport.ctxFor(db, Const.ROLE_CSR).can(Permission.CUSTOMER_WRITE));
                assertFalse(TestSupport.ctxFor(db, Const.ROLE_CSR, "t_csr2").can(Permission.ADMIN));
            });

            add("the default PW_ITERATIONS (1000) is used for a new user and login verifies it", function():void {
                // deleting the override makes Config.get fall back to the default; this is the only test that pays for 1000 rounds
                db.exec("DELETE FROM app_config WHERE key = :k", {k: Config.PW_ITERATIONS});
                var admin:Context = TestSupport.adminCtx(db);
                assertEquals("1000", Config.get(db, Config.PW_ITERATIONS));
                var id:Number = AuthService.createUser(admin, "defaultiter", "Default Iterations", Const.ROLE_CSR, TestSupport.TEST_PASSWORD);
                assertEquals(1000, int(db.scalar("SELECT iterations FROM app_user WHERE id = :id", {id: id})));
                assertEquals("defaultiter", AuthService.login(db, "defaultiter", TestSupport.TEST_PASSWORD).username);
            });
        }
    }
}
