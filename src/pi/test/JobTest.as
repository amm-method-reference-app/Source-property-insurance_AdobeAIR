package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.db.Database;
    import pi.job.JobRunner;
    import pi.job.JobScheduler;
    import pi.security.Context;
    import pi.security.Session;

    /**
     * Job runner and scheduler. The clock is 2012-03-15 12:00:00 and JOB_INTERVAL_MINUTES is the default 1440 (one day).
     */
    public class JobTest extends TestCase {
        private var db:Database;
        private var sys:Context;
        private var admin:Context;
        private var manager:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            sys = new Context(db, Session.system());
            admin = TestSupport.adminCtx(db);
            manager = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function runCount():int {
            return TestSupport.count(db, "job_run");
        }

        /** Inserts a finished run whose start is the given stamp, so isDue can be tested without running a job. */
        private function insertRun(jobName:String, startedAt:String, status:String):void {
            db.insert("INSERT INTO job_run (job_name, started_at, finished_at, status, processed, failed, run_by) " +
                "VALUES (:j, :s, :s, :st, 0, 0, 'scheduler')", {j: jobName, s: startedAt, st: status});
        }

        override public function register():void {
            add("run inserts a Succeeded row with the processed count and returns it", function():void {
                // nothing is due for renewal in an empty database, so processed is 0
                var result:Object = JobRunner.run(admin, Const.JOB_RENEWAL);
                assertEquals(Const.JOB_RENEWAL, String(result.jobName));
                assertEquals(Const.JOB_SUCCEEDED, String(result.status));
                assertEquals(0, int(result.processed));
                assertEquals(0, int(result.failed));
                assertEquals(1, runCount());
                var row:Object = JobRunner.lastRun(db, Const.JOB_RENEWAL);
                assertEquals(Const.JOB_SUCCEEDED, String(row.status));
                assertNotNull(row.finished_at, "finished time is written");
                assertEquals(1, TestSupport.auditCount(db, "job.run", "OK"));
            });

            add("run with an unknown name is a VALIDATION error and writes nothing", function():void {
                assertThrows(function():void {
                    JobRunner.run(admin, "nightly");
                }, AppError.VALIDATION);
                assertEquals(0, runCount());
            });

            add("Manager is denied running a job because Manager lacks job.run", function():void {
                assertThrows(function():void {
                    JobRunner.run(manager, Const.JOB_FRAUD);
                }, AppError.DENIED);
                assertEquals(0, runCount());
            });

            add("a job that throws ends as Failed with its message and no Running row is left", function():void {
                // The first statement of renewDue fails before any per-row handler is reached, so the whole job throws.
                db.failOnSql = "FROM policy p WHERE p.status = 'Active'";
                var result:Object = JobRunner.run(sys, Const.JOB_RENEWAL);
                assertEquals(Const.JOB_FAILED, String(result.status));
                assertEquals(1, int(result.failed), "the thrown error counts as one failure");
                assertEquals(0, int(result.processed));
                assertTrue(String(result.message).length > 0, "the message is kept");
                assertEquals(0, int(db.scalar("SELECT COUNT(*) FROM job_run WHERE status = 'Running'")), "no run is left Running");
                assertEquals(1, TestSupport.count(db, "error_log"), "the failure is logged");
                assertEquals(1, TestSupport.auditCount(db, "job.run", "FAILED"));
            });

            add("a per-row failure inside a job is counted and the job still Succeeds", function():void {
                // a Bound policy with an effective date of today is due to activate; the failure hits its status update
                db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, status, created_at, updated_at) " +
                    "VALUES ('CUS-J1', 'Individual', 'Ann', 'Jobs', '1 Main St', 'Austin', 'TX', '78701', 'Active', '2012-01-01 00:00:00', '2012-01-01 00:00:00')");
                var customerId:Number = Number(db.scalar("SELECT MAX(id) FROM customer"));
                var propertyId:Number = db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, " +
                    "year_built, sq_ft, stories, flood_zone, protection_class, replacement_cents, risk_score, risk_tier, created_at, updated_at) " +
                    "VALUES (:c, '1 Main St', 'Austin', 'TX', '78701', 'Frame', 'Asphalt', 1990, 2000, 1, 'X', 5, 30000000, 10, 'Low', :t, :t)",
                    {c: customerId, t: "2012-01-01 00:00:00"});
                db.insert("INSERT INTO policy (policy_no, customer_id, property_id, status, effective_date, expiration_date, term_months, " +
                    "premium_cents, tiv_cents, deductible_cents, endorsement_no, created_at, updated_at) " +
                    "VALUES ('POL-J1', :c, :p, 'Bound', '2012-03-15', '2013-03-15', 12, 100000, 50000000, 100000, 0, :t, :t)",
                    {c: customerId, p: propertyId, t: "2012-01-01 00:00:00"});
                db.failOnSql = "UPDATE policy SET status";
                var result:Object = JobRunner.run(sys, Const.JOB_EXPIRATION);
                assertEquals(Const.JOB_SUCCEEDED, String(result.status), "per-row failures do not fail the whole job");
                assertEquals(1, int(result.failed), "one row was logged as an error");
                assertEquals(0, int(result.processed), "the failing row was not counted as processed");
                assertEquals(Const.POL_BOUND, String(db.scalar("SELECT status FROM policy WHERE policy_no = 'POL-J1'")), "rolled back");
            });

            add("isDue is true when a job never ran and false straight after a run", function():void {
                assertTrue(JobRunner.isDue(db, Const.JOB_FRAUD));
                JobRunner.run(sys, Const.JOB_FRAUD);
                assertFalse(JobRunner.isDue(db, Const.JOB_FRAUD));
            });

            add("isDue turns true once JOB_INTERVAL_MINUTES have passed", function():void {
                insertRun(Const.JOB_RESERVE, "2012-03-14 11:00:00", Const.JOB_SUCCEEDED);
                // 1440 minutes is one day; 2012-03-14 11:00 to 2012-03-15 12:00 is 25 hours, so due
                assertTrue(JobRunner.isDue(db, Const.JOB_RESERVE));
                insertRun(Const.JOB_PAYMENT, "2012-03-15 00:00:00", Const.JOB_SUCCEEDED);
                // only 12 hours (720 minutes) have passed, so not due
                assertFalse(JobRunner.isDue(db, Const.JOB_PAYMENT));
            });

            add("lastRun returns null for a job that never ran and the newest row otherwise", function():void {
                assertNull(JobRunner.lastRun(db, Const.JOB_RENEWAL));
                insertRun(Const.JOB_RENEWAL, "2012-03-10 09:00:00", Const.JOB_SUCCEEDED);
                insertRun(Const.JOB_RENEWAL, "2012-03-12 09:00:00", Const.JOB_FAILED);
                assertEquals("2012-03-12 09:00:00", String(JobRunner.lastRun(db, Const.JOB_RENEWAL).started_at));
            });

            add("runAll runs the five jobs in order and returns five results", function():void {
                var results:Array = JobRunner.runAll(sys);
                assertEquals(5, results.length);
                assertEquals(Const.JOB_RENEWAL, String(results[0].jobName));
                assertEquals(Const.JOB_RESERVE, String(results[4].jobName));
                assertEquals(5, runCount());
            });

            add("a second run of an idempotent job processes nothing", function():void {
                JobRunner.run(sys, Const.JOB_RESERVE);
                var second:Object = JobRunner.run(sys, Const.JOB_RESERVE);
                assertEquals(0, int(second.processed));
                assertEquals(Const.JOB_SUCCEEDED, String(second.status));
            });

            add("scheduler toggles running on start and stop and start twice changes nothing", function():void {
                var scheduler:JobScheduler = new JobScheduler();
                assertFalse(scheduler.running);
                scheduler.start(db);
                assertTrue(scheduler.running);
                scheduler.start(db);
                assertTrue(scheduler.running);
                scheduler.stop();
                assertFalse(scheduler.running);
            });

            add("tick runs every due job once and skips jobs that ran recently", function():void {
                var scheduler:JobScheduler = new JobScheduler();
                scheduler.start(db);
                // all five jobs are due on a new database
                assertEquals(5, scheduler.tick());
                assertEquals(5, runCount());
                // no time has passed, so nothing is due
                assertEquals(0, scheduler.tick());
                scheduler.stop();
            });

            add("tick does nothing before start", function():void {
                var scheduler:JobScheduler = new JobScheduler();
                assertEquals(0, scheduler.tick());
                assertEquals(0, runCount());
            });

            add("tick runs the jobs again once a day has passed on the clock", function():void {
                var scheduler:JobScheduler = new JobScheduler();
                scheduler.start(db);
                scheduler.tick();
                // move the clock to 2012-03-16 12:00:00, exactly 1440 minutes later
                Clock.setFixedIso("2012-03-16", "12:00:00");
                assertEquals(5, scheduler.tick());
                scheduler.stop();
            });
        }
    }
}
