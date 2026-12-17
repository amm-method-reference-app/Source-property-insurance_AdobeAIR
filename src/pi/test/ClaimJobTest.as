package pi.test {
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Session;
    import pi.service.ClaimService;
    import pi.service.FraudService;

    /**
     * The two job hooks. flagStaleReserves goes through the real TaskService.addSystem (Slice D); these tests need that class
     * to exist and to follow the contract: Open task with the same kind, title, related type and id means skip and return 0.
     * Clock is 2012-03-15 12:00:00, so with STALE_RESERVE_DAYS 90 the cutoff is 2011-12-16 00:00:00 and only an updated_at before it is stale.
     */
    public class ClaimJobTest extends TestCase {
        private var db:Database;
        private var adj:Context;
        private var sys:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            adj = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
            sys = new Context(db, Session.system());
        }

        override public function tearDown():void {
            db.close();
        }

        private function claimWithReserve(status:String = "Open", reserveCents:Number = 100000, updatedAt:String = "2011-12-15 23:59:59"):Number {
            var id:Number = ClaimFixture.claimRow(db, ClaimFixture.policy(db), "2011-11-01", "Water", "2011-11-02", status, reserveCents);
            db.exec("UPDATE claim SET updated_at = :u WHERE id = :id", {u: updatedAt, id: id});
            return id;
        }

        private function diaryCount(claimId:Number):int {
            return int(db.scalar("SELECT COUNT(*) FROM task WHERE kind = 'Diary' AND related_type = 'Claim' AND related_id = :id", {id: claimId}));
        }

        /** An Approved claim with n Approved payments of 1,000 each (below the approval limit), none issued yet. */
        private function claimWithApprovedPayments(n:int):Array {
            var id:Number = ClaimFixture.approvedClaim(db, ClaimFixture.policy(db), 100000);
            var ids:Array = [];
            for (var i:int = 0; i < n; i++) {
                ids.push(ClaimService.requestPayment(adj, id, "Acme Roofing", Const.PAY_INDEMNITY, 1000));
            }
            return [id, ids];
        }

        override public function register():void {
            add("issueApprovedPayments issues every Approved payment and a second run finds nothing", function():void {
                var made:Array = claimWithApprovedPayments(3);
                var id:Number = Number(made[0]);
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 5000000);
                // 1,000,001 is one cent above the default approval limit of 1,000,000, so it waits for a manager
                var pending:Number = ClaimService.requestPayment(adj, id, "Big Vendor", Const.PAY_INDEMNITY, 1000001);
                assertEquals(3, ClaimService.issueApprovedPayments(sys));
                assertEquals(3000, int(ClaimFixture.field(db, id, "paid_cents")));
                assertEquals(3, int(db.scalar("SELECT COUNT(*) FROM claim_payment WHERE status = 'Issued'")));
                assertEquals(Const.PAY_PENDING, String(db.scalar("SELECT status FROM claim_payment WHERE id = :id", {id: pending})), "Pending is left for a human");
                assertEquals(0, ClaimService.issueApprovedPayments(sys));
                assertEquals(3, TestSupport.auditCount(db, "claim.payment.issue", "OK"));
            });

            add("issueApprovedPayments logs a payment it cannot issue and carries on", function():void {
                var made:Array = claimWithApprovedPayments(2);
                var id:Number = Number(made[0]);
                var first:Number = Number((made[1] as Array)[0]);
                db.failOnSql = "UPDATE claim SET paid_cents";
                assertEquals(1, ClaimService.issueApprovedPayments(sys));
                assertEquals(Const.PAY_APPROVED, String(db.scalar("SELECT status FROM claim_payment WHERE id = :id", {id: first})), "rolled back");
                assertEquals(1000, int(ClaimFixture.field(db, id, "paid_cents")), "only the second payment counted");
                assertEquals(1, TestSupport.count(db, "error_log"));
                assertEquals(1, ClaimService.issueApprovedPayments(sys), "the skipped one is picked up on the next run");
                assertEquals(2000, int(ClaimFixture.field(db, id, "paid_cents")));
            });

            add("issueApprovedPayments will not let paid exceed the reserve", function():void {
                var made:Array = claimWithApprovedPayments(2);
                var id:Number = Number(made[0]);
                db.exec("UPDATE reserve SET amount_cents = 1500 WHERE claim_id = :c", {c: id});
                assertEquals(1, ClaimService.issueApprovedPayments(sys), "1,000 fits, the second 1,000 would make 2,000 > 1,500");
                assertEquals(1000, int(ClaimFixture.field(db, id, "paid_cents")));
                assertEquals(1, TestSupport.count(db, "error_log"));
            });

            add("flagStaleReserves creates one Diary task per stale claim and none on a second run", function():void {
                var stale:Number = claimWithReserve();
                assertEquals(1, ClaimService.flagStaleReserves(sys));
                assertEquals(1, diaryCount(stale));
                assertEquals(0, ClaimService.flagStaleReserves(sys), "the Open task blocks a duplicate");
                assertEquals(1, diaryCount(stale));
                assertEquals(1, TestSupport.auditCount(db, "claim.stale.reserve", "OK"));
            });

            add("flagStaleReserves boundary: updated_at at the cutoff is not stale, one second before is", function():void {
                var onCutoff:Number = claimWithReserve("Open", 100000, "2011-12-16 00:00:00");
                var before:Number = claimWithReserve("Open", 100000, "2011-12-15 23:59:59");
                assertEquals(1, ClaimService.flagStaleReserves(sys));
                assertEquals(0, diaryCount(onCutoff));
                assertEquals(1, diaryCount(before));
            });

            add("flagStaleReserves ignores zero reserves and Closed or Denied claims", function():void {
                var noReserve:Number = claimWithReserve("Open", 0);
                var closed:Number = claimWithReserve(Const.CLM_CLOSED);
                var denied:Number = claimWithReserve(Const.CLM_DENIED);
                var reopened:Number = claimWithReserve(Const.CLM_REOPENED);
                assertEquals(1, ClaimService.flagStaleReserves(sys));
                assertEquals(0, diaryCount(noReserve) + diaryCount(closed) + diaryCount(denied));
                assertEquals(1, diaryCount(reopened));
            });

            add("flagStaleReserves follows the STALE_RESERVE_DAYS setting", function():void {
                var id:Number = claimWithReserve("Open", 100000, "2012-03-01 08:00:00");
                assertEquals(0, ClaimService.flagStaleReserves(sys), "14 days old with the default 90");
                Config.set(db, Config.STALE_RESERVE_DAYS, "10");
                assertEquals(1, ClaimService.flagStaleReserves(sys), "cutoff is now 2012-03-05");
                assertEquals(1, diaryCount(id));
            });

            add("handling a claim after it went stale clears it from the job's view", function():void {
                var id:Number = claimWithReserve();
                ClaimService.addNote(adj, id, "Spoke with the insured");
                assertEquals(0, ClaimService.flagStaleReserves(sys), "the note moved updated_at to now");
                assertEquals(0, diaryCount(id));
            });

            add("a fraud rescore does not make a stale claim look handled", function():void {
                var id:Number = claimWithReserve();
                db.exec("UPDATE claim SET loss_type = 'Theft' WHERE id = :id", {id: id});
                assertEquals(15, int(FraudService.rescore(sys, id).score));
                assertEquals(15, int(ClaimFixture.field(db, id, "fraud_score")), "the rescore really wrote");
                assertEquals("2011-12-15 23:59:59", String(ClaimFixture.field(db, id, "updated_at")));
                assertEquals(1, ClaimService.flagStaleReserves(sys));
            });

            add("a failed audit insert for one claim is logged and the other claims are still flagged", function():void {
                var first:Number = claimWithReserve();
                var second:Number = claimWithReserve();
                db.failOnSql = "INSERT INTO audit_log";
                assertEquals(1, ClaimService.flagStaleReserves(sys));
                assertEquals(0, diaryCount(first), "the first claim's task was rolled back with its audit row");
                assertEquals(1, diaryCount(second));
                assertEquals(1, TestSupport.count(db, "error_log"));
            });
        }
    }
}
