package pi.test {
    import pi.core.AppError;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.FraudService;

    /** Fraud rules and the rescore hooks. Clock is 2012-03-15. Weights: early loss 25, late report 20, Theft/Fire 15, prior claims 25, big reserve 15. */
    public class FraudTest extends TestCase {
        private var db:Database;
        private var ctx:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            ctx = TestSupport.adminCtx(db);
        }

        override public function tearDown():void {
            db.close();
        }

        private function scoreOf(claimId:Number):int {
            var claim:Object = db.one("SELECT * FROM claim WHERE id = :id", {id: claimId});
            var policy:Object = db.one("SELECT * FROM policy WHERE id = :id", {id: claim.policy_id});
            return int(FraudService.evaluate(db, claim, policy).score);
        }

        /** The default Active policy (2011-06-01 to 2012-06-01) on a brand-new customer. */
        private function newPolicy():Number {
            return ClaimFixture.policy(db);
        }

        private function januaryPolicy():Number {
            return ClaimFixture.policy(db, "Active", "2012-01-01", "2013-01-01");
        }

        override public function register():void {
            add("a plain water claim scores 0", function():void {
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, newPolicy())));
            });

            add("loss within 30 days of the effective date adds 25, day 31 and a loss before the policy add nothing", function():void {
                // each claim gets its own policy and customer so the prior-claims rule cannot add to the score
                assertEquals(25, scoreOf(ClaimFixture.claimRow(db, januaryPolicy(), "2012-01-01", "Water", "2012-01-01")), "day 0");
                assertEquals(25, scoreOf(ClaimFixture.claimRow(db, januaryPolicy(), "2012-01-31", "Water", "2012-01-31")), "day 30");
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, januaryPolicy(), "2012-02-01", "Water", "2012-02-01")), "day 31");
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, januaryPolicy(), "2011-12-31", "Water", "2011-12-31")), "day -1");
            });

            add("a report more than 30 days after the loss adds 20", function():void {
                // 2012-01-01 to 2012-01-31 is 30 days (not late); to 2012-02-01 is 31 days (late)
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-01-01", "Water", "2012-01-31")), "30 days");
                assertEquals(20, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-01-01", "Water", "2012-02-01")), "31 days");
            });

            add("Theft and Fire add 15, other loss types add nothing", function():void {
                assertEquals(15, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-03-01", "Theft")));
                assertEquals(15, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-03-01", "Fire")));
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-03-01", "Hail")));
            });

            add("two other claims in the 12 months before the loss add 25, one does not", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var subject:Number = ClaimFixture.claimRow(db, pid, "2012-03-01");
                ClaimFixture.claimRow(db, pid, "2012-02-01");
                assertEquals(0, scoreOf(subject), "one prior claim");
                ClaimFixture.claimRow(db, pid, "2011-03-01");
                assertEquals(25, scoreOf(subject), "window start 2011-03-01 is included");
            });

            add("claims outside the window or after the loss are not prior claims", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var subject:Number = ClaimFixture.claimRow(db, pid, "2012-03-01");
                ClaimFixture.claimRow(db, pid, "2011-02-28");
                ClaimFixture.claimRow(db, pid, "2012-03-10");
                ClaimFixture.claimRow(db, pid, "2012-02-01");
                assertEquals(0, scoreOf(subject));
            });

            add("prior claims on another policy of the same customer count, other customers do not", function():void {
                var cust:Number = ClaimFixture.customer(db);
                var first:Number = ClaimFixture.policy(db, "Active", "2011-06-01", "2012-06-01", ClaimFixture.TIV, cust);
                var second:Number = ClaimFixture.policy(db, "Active", "2011-06-01", "2012-06-01", ClaimFixture.TIV, cust);
                var stranger:Number = ClaimFixture.policy(db);
                var subject:Number = ClaimFixture.claimRow(db, first, "2012-03-01");
                ClaimFixture.claimRow(db, second, "2012-01-10");
                ClaimFixture.claimRow(db, stranger, "2012-01-11");
                assertEquals(0, scoreOf(subject), "one same-customer claim plus one stranger");
                ClaimFixture.claimRow(db, second, "2012-01-12");
                assertEquals(25, scoreOf(subject), "two same-customer claims");
            });

            add("a reserve above half the TIV adds 15, exactly half does not", function():void {
                // TIV 50,000,000: half is 25,000,000; 2 x 25,000,000 is not above the TIV, 2 x 25,000,001 is
                assertEquals(0, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-03-01", "Water", "2012-03-15", "Open", 25000000)));
                assertEquals(15, scoreOf(ClaimFixture.claimRow(db, newPolicy(), "2012-03-01", "Water", "2012-03-15", "Open", 25000001)));
            });

            add("all five rules together score exactly 100", function():void {
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                ClaimFixture.claimRow(db, pid, "2012-02-21");
                ClaimFixture.claimRow(db, pid, "2012-02-22");
                // early 25 + late report 20 (03-01 to 04-15 is 45 days) + Theft 15 + two priors 25 + reserve 30,000,000 > half of 50,000,000 15
                var subject:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft", "2012-04-15", "Open", 30000000);
                var claim:Object = db.one("SELECT * FROM claim WHERE id = :id", {id: subject});
                var policy:Object = db.one("SELECT * FROM policy WHERE id = :id", {id: pid});
                var result:Object = FraudService.evaluate(db, claim, policy);
                assertEquals(100, int(result.score));
                assertEquals(5, (result.reasons as Array).length);
            });

            add("rescore flags at the threshold, records an activity row and audits", function():void {
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                // early 25 + Theft 15 + late report 20 = 60 = default FRAUD_THRESHOLD
                var cid:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft", "2012-04-15");
                var result:Object = FraudService.rescore(ctx, cid);
                assertEquals(60, int(result.score));
                assertEquals(60, int(ClaimFixture.field(db, cid, "fraud_score")));
                assertEquals(1, int(ClaimFixture.field(db, cid, "fraud_flag")));
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Fraud'", {c: cid})));
                assertEquals(1, TestSupport.auditCount(db, "fraud.flag", "OK"));
            });

            add("a score below the threshold is stored but not flagged", function():void {
                Config.set(db, Config.FRAUD_THRESHOLD, "61");
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                var cid:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft", "2012-04-15");
                FraudService.rescore(ctx, cid);
                assertEquals(60, int(ClaimFixture.field(db, cid, "fraud_score")));
                assertEquals(0, int(ClaimFixture.field(db, cid, "fraud_flag")));
                assertEquals(1, TestSupport.auditCount(db, "fraud.rescore", "OK"));
            });

            add("rescore never clears a flag and does not add a second flag row", function():void {
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                var cid:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft", "2012-04-15");
                FraudService.rescore(ctx, cid);
                db.exec("UPDATE claim SET loss_type = 'Water' WHERE id = :id", {id: cid});
                FraudService.rescore(ctx, cid);
                assertEquals(45, int(ClaimFixture.field(db, cid, "fraud_score")), "25 + 20 after the loss type changed");
                assertEquals(1, int(ClaimFixture.field(db, cid, "fraud_flag")));
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Fraud'", {c: cid})));
            });

            add("rescoring an unchanged claim writes nothing and leaves updated_at alone", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var cid:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft");
                db.exec("UPDATE claim SET updated_at = '2011-01-01 00:00:00' WHERE id = :id", {id: cid});
                FraudService.rescore(ctx, cid);
                var auditRows:int = TestSupport.count(db, "audit_log");
                FraudService.rescore(ctx, cid);
                assertEquals(auditRows, TestSupport.count(db, "audit_log"));
                assertEquals("2011-01-01 00:00:00", String(ClaimFixture.field(db, cid, "updated_at")));
            });

            add("rescore of an unknown claim is NOT_FOUND", function():void {
                assertThrows(function():void { FraudService.rescore(ctx, 9999); }, AppError.NOT_FOUND);
            });

            add("a failed flag insert rolls the score, flag and audit row back", function():void {
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                var cid:Number = ClaimFixture.claimRow(db, pid, "2012-03-01", "Theft", "2012-04-15");
                db.failOnSql = "INSERT INTO claim_activity";
                assertThrows(function():void { FraudService.rescore(ctx, cid); }, AppError.DB);
                assertEquals(0, int(ClaimFixture.field(db, cid, "fraud_score")));
                assertEquals(0, int(ClaimFixture.field(db, cid, "fraud_flag")));
                assertEquals(0, TestSupport.count(db, "claim_activity"));
                assertEquals(0, TestSupport.auditCount(db, "fraud.flag", "OK"));
            });

            add("rescoreOpen skips Closed and Denied claims and counts the rest", function():void {
                var pid:Number = ClaimFixture.policy(db);
                ClaimFixture.claimRow(db, pid, "2012-03-01", "Water", "2012-03-15", Const.CLM_OPEN);
                ClaimFixture.claimRow(db, pid, "2012-03-01", "Water", "2012-03-15", Const.CLM_REVIEW);
                ClaimFixture.claimRow(db, pid, "2012-03-01", "Water", "2012-03-15", Const.CLM_CLOSED);
                ClaimFixture.claimRow(db, pid, "2012-03-01", "Water", "2012-03-15", Const.CLM_DENIED);
                assertEquals(2, FraudService.rescoreOpen(ctx));
            });

            add("rescoreOpen logs a bad row and carries on", function():void {
                var pid:Number = ClaimFixture.policy(db);
                ClaimFixture.claimRow(db, pid);
                var bad:Number = ClaimFixture.claimRow(db, pid);
                db.exec("UPDATE claim SET loss_date = 'not-a-date' WHERE id = :id", {id: bad});
                assertEquals(1, FraudService.rescoreOpen(ctx));
                assertEquals(1, TestSupport.count(db, "error_log"));
            });
        }
    }
}
