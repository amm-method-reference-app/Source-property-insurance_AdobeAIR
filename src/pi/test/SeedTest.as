package pi.test {
    import pi.core.AppError;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.db.Schema;
    import pi.security.Context;
    import pi.service.SeedRandom;
    import pi.service.SeedService;

    /**
     * Demo data tools. Full loads are slow, so there are only two: one that checks the counts, and one that checks
     * reset. The demo password is a separate value from TEST_PASSWORD so the leak check cannot match by accident.
     */
    public class SeedTest extends TestCase {
        private static const DEMO_PASSWORD:String = "Seed-Passw0rd-9";

        private var db:Database;
        private var admin:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            admin = TestSupport.adminCtx(db);
        }

        override public function tearDown():void {
            db.close();
        }

        override public function register():void {
            add("pathAllowed accepts :memory: and pi-demo.db only as a whole file name", function():void {
                assertTrue(SeedService.pathAllowed(":memory:"));
                assertTrue(SeedService.pathAllowed("pi-demo.db"));
                assertTrue(SeedService.pathAllowed("C:\\data\\pi-demo.db"));
                assertTrue(SeedService.pathAllowed("/tmp/pi-demo.db"));
                assertFalse(SeedService.pathAllowed("pi-demo.db.bak"));
                assertFalse(SeedService.pathAllowed("xpi-demo.db"));
                assertFalse(SeedService.pathAllowed("C:\\data\\mypi-demo.db"));
                assertFalse(SeedService.pathAllowed("C:\\data\\pi.db"));
                assertFalse(SeedService.pathAllowed(""));
                assertFalse(SeedService.pathAllowed(null));
            });

            add("load refuses a phrase that is not typed exactly and writes nothing", function():void {
                assertThrows(function():void {
                    SeedService.load(admin, "load demo data", DEMO_PASSWORD);
                }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "customer"));
                assertEquals(1, TestSupport.count(db, "app_user"), "only the test admin exists");
            });

            add("SeedRandom gives the same sequence for the same seed and stays in range", function():void {
                var a:SeedRandom = new SeedRandom(20120315);
                var b:SeedRandom = new SeedRandom(20120315);
                for (var i:int = 0; i < 50; i++) {
                    assertEquals(a.nextInt(1000), b.nextInt(1000));
                }
                var c:SeedRandom = new SeedRandom(7);
                for (var j:int = 0; j < 200; j++) {
                    var v:int = c.range(3, 9);
                    assertTrue(v >= 3 && v <= 9, "range 3..9 gave " + v);
                }
                // Park-Miller: with seed 1 the first state is 16807, so next() is 16807 / 2147483647
                var d:SeedRandom = new SeedRandom(1);
                assertEquals(16807 / 2147483647, d.next());
            });

            add("load refuses a weak demo password before any record is written", function():void {
                assertThrows(function():void {
                    SeedService.load(admin, Const.PHRASE_LOAD, "short1");
                }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "customer"));
                assertNull(Config.get(db, Config.DEMO_MARKER_KEY), "no marker is written on refusal");
            });

            add("load refuses a database that already has customers", function():void {
                ClaimFixture.customer(db);
                assertThrows(function():void {
                    SeedService.load(admin, Const.PHRASE_LOAD, DEMO_PASSWORD);
                }, AppError.STATE);
                assertEquals(1, TestSupport.count(db, "customer"));
                assertEquals(1, TestSupport.auditCount(db, "seed.load", "DENIED"));
            });

            add("load refuses a database that carries a different demo marker", function():void {
                Config.set(db, Config.DEMO_MARKER_KEY, "OTHER-DEMO");
                assertThrows(function():void {
                    SeedService.load(admin, Const.PHRASE_LOAD, DEMO_PASSWORD);
                }, AppError.DENIED);
                assertEquals(0, TestSupport.count(db, "customer"));
            });

            add("load creates the demo users and records, sets the marker, and keeps the password out of the logs", function():void {
                var counts:Object = SeedService.load(admin, Const.PHRASE_LOAD, DEMO_PASSWORD);
                // the calling admin plus the nine demo users
                assertEquals(10, TestSupport.count(db, "app_user"));
                assertEquals("CSR", String(db.scalar("SELECT role FROM app_user WHERE username = 'demo.csr'")));
                // 100 customers are created one at a time with valid, non-duplicate data
                assertEquals(100, int(counts.customers));
                assertEquals(TestSupport.count(db, "customer"), int(counts.customers), "reported counts are real counts");
                assertEquals(TestSupport.count(db, "policy"), int(counts.policies));
                assertEquals(TestSupport.count(db, "claim"), int(counts.claims));
                assertTrue(int(counts.policies) > 0, "some policies were written");
                assertTrue(int(counts.policies) <= 150, "at most one per property");
                assertEquals(Const.DEMO_MARKER, Config.get(db, Config.DEMO_MARKER_KEY));
                assertEquals(1, TestSupport.auditCount(db, "seed.load", "OK"));
                // the password must never appear in any stored text
                var leaks:int = int(db.scalar("SELECT COUNT(*) FROM audit_log WHERE detail LIKE :p OR entity_id LIKE :p", {p: "%" + DEMO_PASSWORD + "%"}))
                    + int(db.scalar("SELECT COUNT(*) FROM error_log WHERE message LIKE :p", {p: "%" + DEMO_PASSWORD + "%"}));
                assertEquals(0, leaks);
            });

            add("reset refuses a wrong phrase and a database without the demo marker", function():void {
                assertThrows(function():void {
                    SeedService.reset(admin, "delete demo data");
                }, AppError.VALIDATION);
                // a fresh database has no marker, so reset must not run even with the right phrase
                assertThrows(function():void {
                    SeedService.reset(admin, Const.PHRASE_RESET);
                }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "seed.reset", "DENIED"));
            });

            add("reset deletes business rows and keeps the admin, the schema version and the marker", function():void {
                var counts:Object = SeedService.load(admin, Const.PHRASE_LOAD, DEMO_PASSWORD);
                var deleted:Object = SeedService.reset(admin, Const.PHRASE_RESET);
                assertEquals(int(counts.customers), int(deleted.customer), "reset counted the rows it removed");
                assertEquals(0, TestSupport.count(db, "customer"));
                assertEquals(0, TestSupport.count(db, "policy"));
                assertEquals(0, TestSupport.count(db, "claim"));
                assertEquals(0, TestSupport.count(db, "invoice"));
                assertEquals(0, TestSupport.count(db, "task"));
                assertEquals(1, TestSupport.count(db, "app_user"), "only the calling admin remains");
                assertEquals("t_admin", String(db.scalar("SELECT username FROM app_user")));
                assertEquals(Schema.VERSION, Schema.version(db));
                assertEquals(Const.DEMO_MARKER, Config.get(db, Config.DEMO_MARKER_KEY));
                assertEquals(1, TestSupport.auditCount(db, "seed.reset", "OK"));
            });
        }
    }
}
