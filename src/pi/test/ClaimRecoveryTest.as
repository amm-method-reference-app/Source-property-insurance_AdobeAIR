package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ClaimService;

    /** Recoveries (subrogation) and netIncurred. Clock is 2012-03-15 12:00:00. */
    public class ClaimRecoveryTest extends TestCase {
        private var db:Database;
        private var adj:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            adj = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
        }

        override public function tearDown():void {
            db.close();
        }

        /** Approved claim with a 100,000 Indemnity reserve and one Issued payment of 60,000. */
        private function paidClaim():Number {
            var id:Number = ClaimFixture.approvedClaim(db, ClaimFixture.policy(db), 100000);
            ClaimService.issuePayment(adj, ClaimService.requestPayment(adj, id, "Acme Roofing", Const.PAY_INDEMNITY, 60000));
            return id;
        }

        override public function register():void {
            add("recordRecovery inserts an Issued Recovery row and adds to recovery_cents", function():void {
                var id:Number = paidClaim();
                var recId:Number = ClaimService.recordRecovery(adj, id, "Other Insurer", 20000);
                var row:Object = db.one("SELECT * FROM claim_payment WHERE id = :id", {id: recId});
                assertEquals(Const.PAY_RECOVERY, String(row.payment_type));
                assertEquals(Const.PAY_ISSUED, String(row.status));
                assertEquals("Other Insurer", String(row.payee));
                assertEquals("2012-03-15", String(row.issued_date));
                assertEquals(20000, int(ClaimFixture.field(db, id, "recovery_cents")));
                assertEquals(60000, int(ClaimFixture.field(db, id, "paid_cents")), "a recovery does not change paid");
                assertEquals(1, TestSupport.auditCount(db, "claim.recovery", "OK"));
            });

            add("total recoveries may not exceed total paid, the last cent is allowed", function():void {
                var id:Number = paidClaim();
                ClaimService.recordRecovery(adj, id, "Other Insurer", 59999);
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 2); }, AppError.LIMIT, "60,001 over 60,000");
                ClaimService.recordRecovery(adj, id, "Other Insurer", 1);
                assertEquals(60000, int(ClaimFixture.field(db, id, "recovery_cents")));
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 1); }, AppError.LIMIT, "nothing left");
                assertEquals(2, int(db.scalar("SELECT COUNT(*) FROM claim_payment WHERE payment_type = 'Recovery'")));
            });

            add("a claim with nothing paid cannot have a recovery", function():void {
                var id:Number = ClaimFixture.approvedClaim(db, ClaimFixture.policy(db), 100000);
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 1); }, AppError.LIMIT);
                assertEquals(0, TestSupport.count(db, "claim_payment"));
            });

            add("recordRecovery validation and permissions", function():void {
                var id:Number = paidClaim();
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 0); }, AppError.VALIDATION, "zero");
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", -1); }, AppError.VALIDATION, "negative");
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 0.5); }, AppError.VALIDATION, "fraction");
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, " ", 100); }, AppError.VALIDATION, "source");
                assertThrows(function():void { ClaimService.recordRecovery(adj, 9999, "Other Insurer", 100); }, AppError.NOT_FOUND);
                assertThrows(function():void { ClaimService.recordRecovery(TestSupport.ctxFor(db, Const.ROLE_MANAGER), id, "Other Insurer", 100); }, AppError.DENIED);
                assertThrows(function():void { ClaimService.recordRecovery(TestSupport.ctxFor(db, Const.ROLE_CSR), id, "Other Insurer", 100); }, AppError.DENIED);
                assertEquals(0, int(ClaimFixture.field(db, id, "recovery_cents")));
            });

            add("a failed recovery_cents update rolls the Recovery row back", function():void {
                var id:Number = paidClaim();
                var rowsBefore:int = TestSupport.count(db, "claim_payment");
                db.failOnSql = "UPDATE claim SET recovery_cents";
                assertThrows(function():void { ClaimService.recordRecovery(adj, id, "Other Insurer", 100); }, AppError.DB);
                assertEquals(rowsBefore, TestSupport.count(db, "claim_payment"));
                assertEquals(0, int(ClaimFixture.field(db, id, "recovery_cents")));
                assertEquals(0, TestSupport.auditCount(db, "claim.recovery", "OK"));
            });

            add("netIncurred is paid plus outstanding reserve minus recoveries", function():void {
                var id:Number = paidClaim();
                // reserve 100,000, paid 60,000: outstanding 40,000, so 60,000 + 40,000 - 0
                assertEquals(100000, ClaimService.netIncurred(adj, id));
                ClaimService.recordRecovery(adj, id, "Other Insurer", 20000);
                assertEquals(80000, ClaimService.netIncurred(adj, id), "60,000 + 40,000 - 20,000");
                ClaimService.close(adj, id);
                assertEquals(40000, ClaimService.netIncurred(adj, id), "closed: reserve released, 60,000 - 20,000");
            });

            add("netIncurred never goes below zero and ignores an overpaid reserve", function():void {
                var id:Number = ClaimFixture.claimRow(db, ClaimFixture.policy(db), "2012-03-01", "Water", "2012-03-15", Const.CLM_REOPENED, 0);
                assertEquals(0, ClaimService.netIncurred(adj, id), "nothing at all");
                db.exec("UPDATE claim SET paid_cents = 60000, recovery_cents = 0 WHERE id = :id", {id: id});
                assertEquals(60000, ClaimService.netIncurred(adj, id), "paid above the zero reserve counts once");
                db.exec("UPDATE claim SET recovery_cents = 90000 WHERE id = :id", {id: id});
                assertEquals(0, ClaimService.netIncurred(adj, id), "60,000 - 90,000 is clamped");
            });

            add("netIncurred needs claim.read and a known claim", function():void {
                var id:Number = paidClaim();
                assertEquals(100000, ClaimService.netIncurred(TestSupport.ctxFor(db, Const.ROLE_READONLY), id));
                assertThrows(function():void { ClaimService.netIncurred(new Context(db, null), id); }, AppError.SESSION);
                assertThrows(function():void { ClaimService.netIncurred(adj, 9999); }, AppError.NOT_FOUND);
            });

            add("a reopened claim cannot get a reserve below what was paid", function():void {
                var id:Number = paidClaim();
                ClaimService.close(adj, id);
                ClaimService.reopen(adj, id, "Supplement filed");
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 59999); }, AppError.LIMIT);
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 60000);
                assertEquals(60000, int(ClaimFixture.field(db, id, "reserve_cents")));
            });
        }
    }
}
