package pi.test {
    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.Log;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.AdminService;
    import pi.service.CustomerService;

    /**
     * Admin screens. Expected counts are worked out from the rows each test inserts. The clock is 2012-03-15 12:00:00.
     */
    public class AdminTest extends TestCase {
        private var db:Database;
        private var admin:Context;
        private var manager:Context;
        private var readOnly:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            admin = TestSupport.adminCtx(db);
            manager = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
            readOnly = TestSupport.ctxFor(db, Const.ROLE_READONLY);
        }

        override public function tearDown():void {
            db.close();
        }

        private function valueOf(rows:Array, key:String):String {
            for (var i:int = 0; i < rows.length; i++) {
                if (String(rows[i].key) == key) {
                    return String(rows[i].value);
                }
            }
            return null;
        }

        /** Inserts a customer through the real service so the audit trail gets a real row. */
        private function addCustomer(email:String):void {
            CustomerService.create(admin, {custType: Const.CUST_BUSINESS, orgName: "Acme " + email, email: email,
                phone: "5550100000", address1: "1 Main St", city: "Columbus", state: "OH", zip: "43215"});
        }

        override public function register():void {
            add("configList returns every default sorted by key with its stored value", function():void {
                var rows:Array = AdminService.configList(admin);
                // Config.defaults() has 18 keys; DEMO_MARKER is not a default so it is not listed.
                assertEquals(18, rows.length);
                assertEquals("CLAIM_PAY_APPROVAL_CENTS", String(rows[0].key), "first key alphabetically");
                assertEquals("1000000", valueOf(rows, "CLAIM_PAY_APPROVAL_CENTS"));
                assertEquals("20", valueOf(rows, "SESSION_IDLE_MINUTES"));
            });

            add("configSet stores the value and audits old and new text", function():void {
                AdminService.configSet(admin, "FRAUD_THRESHOLD", "75");
                assertEquals("75", Config.get(db, Config.FRAUD_THRESHOLD));
                assertEquals(1, TestSupport.auditCount(db, "config.set", "OK"));
                // FRAUD_THRESHOLD defaults to 60, so the detail reads "60 -> 75"
                assertEquals("60 -> 75", String(db.scalar("SELECT detail FROM audit_log WHERE action = 'config.set'")));
            });

            add("configSet refuses unknown keys, the demo marker and non-numeric values", function():void {
                assertThrows(function():void {
                    AdminService.configSet(admin, "NOT_A_SETTING", "1");
                }, AppError.VALIDATION, "unknown key");
                assertThrows(function():void {
                    AdminService.configSet(admin, Config.DEMO_MARKER_KEY, "PI-DEMO-AIR");
                }, AppError.VALIDATION, "the marker belongs to the seed tool");
                assertThrows(function():void {
                    AdminService.configSet(admin, Config.FRAUD_THRESHOLD, "sixty");
                }, AppError.VALIDATION, "non-numeric");
                assertEquals(0, TestSupport.auditCount(db, "config.set", "OK"), "nothing was changed");
            });

            add("Manager is denied configuration and the denial is audited", function():void {
                assertThrows(function():void {
                    AdminService.configList(manager);
                }, AppError.DENIED);
                assertThrows(function():void {
                    AdminService.configSet(manager, Config.FRAUD_THRESHOLD, "70");
                }, AppError.DENIED);
                assertEquals(0, TestSupport.auditCount(db, "config.set", "OK"));
                // require() records the refusal under entity "permission", action "require"
                assertEquals(2, int(db.scalar("SELECT COUNT(*) FROM audit_log WHERE entity = 'permission' AND action = 'require' AND outcome = 'DENIED'")));
            });

            add("auditSearch filters by user and action and is newest first", function():void {
                addCustomer("one@example.test");
                addCustomer("two@example.test");
                AdminService.configSet(admin, "FRAUD_THRESHOLD", "70");
                var rows:Array = AdminService.auditSearch(admin, "", "scheduler", "", "", "", "", 0);
                assertEquals(0, rows.length, "nobody called scheduler wrote anything here");
                var mine:Array = AdminService.auditSearch(admin, "", admin.username, "customer.create", "", "", "", 0);
                assertEquals(2, mine.length);
                assertTrue(int(mine[0].id) > int(mine[1].id), "newest first");
                var config:Array = AdminService.auditSearch(admin, "config", "", "config.set", "OK", "", "", 0);
                assertEquals(1, config.length);
            });

            add("auditSearch is denied to a role without audit.read", function():void {
                assertThrows(function():void {
                    AdminService.auditSearch(readOnly, "", "", "", "", "", "", 0);
                }, AppError.DENIED);
            });

            add("errorLog returns the newest rows first and respects the limit", function():void {
                Log.error(db, "t", "first");
                Log.error(db, "t", "second");
                Log.warn(db, "t", "third");
                var all:Array = AdminService.errorLog(admin, 0);
                assertEquals(3, all.length);
                assertEquals("third", String(all[0].message));
                assertEquals("first", String(all[2].message));
                assertEquals(2, AdminService.errorLog(admin, 2).length, "limit 2 gives 2 rows");
            });

            add("jobRuns rejects an unknown job name and filters a known one", function():void {
                db.insert("INSERT INTO job_run (job_name, started_at, status, processed, failed, run_by) " +
                    "VALUES ('renewal', '2012-03-14 09:00:00', 'Succeeded', 2, 0, 'scheduler')");
                db.insert("INSERT INTO job_run (job_name, started_at, status, processed, failed, run_by) " +
                    "VALUES ('fraud', '2012-03-14 09:00:00', 'Succeeded', 5, 0, 'scheduler')");
                assertEquals(2, AdminService.jobRuns(admin, "", 0).length);
                assertEquals(1, AdminService.jobRuns(admin, "renewal", 0).length);
                assertThrows(function():void {
                    AdminService.jobRuns(admin, "nightly", 0);
                }, AppError.VALIDATION);
            });

            add("dashboard counts match the rows inserted", function():void {
                addCustomer("dash@example.test");
                addCustomer("dash2@example.test");
                // one Pending referral and no others, so the open count is exactly 1
                var customerId:Number = Number(db.scalar("SELECT MIN(id) FROM customer"));
                var propertyId:Number = db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, " +
                    "year_built, sq_ft, stories, flood_zone, protection_class, replacement_cents, risk_score, risk_tier, created_at, updated_at) " +
                    "VALUES (:c, '1 Main St', 'Austin', 'TX', '78701', 'Frame', 'Asphalt', 1990, 2000, 1, 'X', 5, 30000000, 10, 'Low', :t, :t)",
                    {c: customerId, t: "2012-03-01 00:00:00"});
                var policyId:Number = db.insert("INSERT INTO policy (policy_no, customer_id, property_id, status, effective_date, expiration_date, " +
                    "term_months, premium_cents, tiv_cents, deductible_cents, endorsement_no, created_at, updated_at) " +
                    "VALUES ('POL-D1', :c, :p, 'Active', '2011-06-01', '2012-06-01', 12, 100000, 50000000, 100000, 0, :t, :t)",
                    {c: customerId, p: propertyId, t: "2012-03-01 00:00:00"});
                db.insert("INSERT INTO referral (policy_id, reason, status, requested_by, created_at) VALUES (:p, 'test', 'Pending', 'x', :t)",
                    {p: policyId, t: "2012-03-01 00:00:00"});
                db.insert("INSERT INTO task (kind, title, status, priority, assigned_to, created_at) " +
                    "VALUES ('Task', 'Call', 'Open', 'Normal', :u, :t)", {u: admin.username, t: "2012-03-01 00:00:00"});
                db.insert("INSERT INTO task (kind, title, status, priority, assigned_to, created_at) " +
                    "VALUES ('Task', 'Done one', 'Done', 'Normal', :u, :t)", {u: admin.username, t: "2012-03-01 00:00:00"});

                var d:Object = AdminService.dashboard(admin);
                // 2 customers, 1 Active policy, 0 open claims, 1 Pending referral, 0 overdue invoices,
                // 1 open task for this admin (the Done one is excluded), and 3 users (admin, manager, readOnly from setUp)
                assertEquals(2, d.customers);
                assertEquals(1, d.activePolicies);
                assertEquals(0, d.openClaims);
                assertEquals(1, d.openReferrals);
                assertEquals(0, d.overdueInvoices);
                assertEquals(1, d.myOpenTasks);
                assertEquals(3, d.users);
                assertNull(d.lastRuns.renewal, "no job has run in this test");
                assertEquals(":memory:", String(d.dbPath));
            });

            add("dashboard is denied to ReadOnly", function():void {
                assertThrows(function():void {
                    AdminService.dashboard(readOnly);
                }, AppError.DENIED);
            });

            add("Audit.OK constant matches the outcome written by configSet", function():void {
                AdminService.configSet(admin, "FRAUD_THRESHOLD", "65");
                assertEquals(Audit.OK, String(db.scalar("SELECT outcome FROM audit_log WHERE action = 'config.set'")));
            });
        }
    }
}
