package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ClaimService;

    /**
     * Reserves and the payment lifecycle. Clock is 2012-03-15 12:00:00. Defaults: CLAIM_PAY_APPROVAL_CENTS 1,000,000 (an amount
     * ABOVE it is Pending, at or below it is Approved at once); the default policy TIV is 50,000,000, so half is 25,000,000.
     */
    public class ClaimPaymentTest extends TestCase {
        private var db:Database;
        private var adj:Context;
        private var mgr:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            adj = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
            mgr = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function openClaim():Number {
            return ClaimFixture.openClaim(adj, ClaimFixture.policy(db));
        }

        private function approvedClaim(indemnityCents:Number):Number {
            return ClaimFixture.approvedClaim(db, ClaimFixture.policy(db), indemnityCents);
        }

        private function request(claimId:Number, type:String, cents:Number):Number {
            return ClaimService.requestPayment(adj, claimId, "Acme Roofing", type, cents);
        }

        private function payStatus(paymentId:Number):String {
            return String(db.scalar("SELECT status FROM claim_payment WHERE id = :id", {id: paymentId}));
        }

        private function reserveOf(claimId:Number, type:String):Number {
            return Number(db.scalar("SELECT amount_cents FROM reserve WHERE claim_id = :c AND reserve_type = :t", {c: claimId, t: type}));
        }

        override public function register():void {
            add("setReserve upserts one row per type and keeps claim.reserve_cents equal to the sum", function():void {
                var id:Number = openClaim();
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 100000);
                assertEquals(100000, int(ClaimFixture.field(db, id, "reserve_cents")));
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 25000);
                assertEquals(125000, int(ClaimFixture.field(db, id, "reserve_cents")));
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 80000);
                assertEquals(2, ClaimService.reserves(adj, id).length, "still one row per type");
                assertEquals(80000, reserveOf(id, Const.RES_INDEMNITY));
                assertEquals(105000, int(ClaimFixture.field(db, id, "reserve_cents")), "80000 + 25000");
                assertEquals(3, TestSupport.auditCount(db, "claim.reserve", "OK"));
                assertEquals(3, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Reserve'", {c: id})));
            });

            add("setReserve accepts zero and refuses negative, fractional, NaN and unknown types", function():void {
                var id:Number = openClaim();
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 0);
                assertEquals(0, reserveOf(id, Const.RES_EXPENSE));
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, -1); }, AppError.VALIDATION, "negative");
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 10.5); }, AppError.VALIDATION, "fraction");
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, NaN); }, AppError.VALIDATION, "NaN");
                assertThrows(function():void { ClaimService.setReserve(adj, id, "Legal", 100); }, AppError.VALIDATION, "type");
                assertThrows(function():void { ClaimService.setReserve(adj, 9999, Const.RES_INDEMNITY, 100); }, AppError.NOT_FOUND, "claim");
            });

            add("setReserve is refused on Closed and Denied claims and for roles without claim.reserve", function():void {
                var closed:Number = ClaimFixture.claimRow(db, ClaimFixture.policy(db), "2012-03-01", "Water", "2012-03-15", Const.CLM_CLOSED);
                var denied:Number = ClaimFixture.claimRow(db, ClaimFixture.policy(db), "2012-03-01", "Water", "2012-03-15", Const.CLM_DENIED);
                assertThrows(function():void { ClaimService.setReserve(adj, closed, Const.RES_INDEMNITY, 100); }, AppError.STATE, "closed");
                assertThrows(function():void { ClaimService.setReserve(adj, denied, Const.RES_INDEMNITY, 100); }, AppError.STATE, "denied");
                var id:Number = openClaim();
                assertThrows(function():void { ClaimService.setReserve(TestSupport.ctxFor(db, Const.ROLE_CSR), id, Const.RES_INDEMNITY, 100); }, AppError.DENIED, "CSR");
                assertThrows(function():void { ClaimService.setReserve(TestSupport.ctxFor(db, Const.ROLE_BILLING), id, Const.RES_INDEMNITY, 100); }, AppError.DENIED, "Billing");
                assertEquals(0, TestSupport.count(db, "reserve"));
            });

            add("a reserve cannot drop below what is paid or pending, and a void releases the amount", function():void {
                var id:Number = approvedClaim(100000);
                var payId:Number = request(id, Const.PAY_INDEMNITY, 60000);
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 59999); }, AppError.LIMIT);
                assertEquals(100000, reserveOf(id, Const.RES_INDEMNITY));
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 60000);
                assertEquals(60000, int(ClaimFixture.field(db, id, "reserve_cents")));
                ClaimService.voidPayment(adj, payId, "Wrong payee");
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 0);
                assertEquals(0, int(ClaimFixture.field(db, id, "reserve_cents")));
            });

            add("raising a total reserve above half the TIV needs claim.pay.approve, lowering never does", function():void {
                var id:Number = openClaim();
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 25000000);
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 1); }, AppError.DENIED, "25,000,001 is above half of 50,000,000");
                assertEquals(25000000, int(ClaimFixture.field(db, id, "reserve_cents")));
                ClaimService.setReserve(mgr, id, Const.RES_EXPENSE, 1);
                assertEquals(25000001, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(15, int(ClaimFixture.field(db, id, "fraud_score")), "the big-reserve fraud rule is rescored");
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 1000000);
                assertEquals(1000001, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(0, int(ClaimFixture.field(db, id, "fraud_score")));
            });

            add("a failed claim total update rolls the reserve row, activity and audit row back", function():void {
                var id:Number = openClaim();
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 100000);
                var activityBefore:int = TestSupport.count(db, "claim_activity");
                db.failOnSql = "UPDATE claim SET reserve_cents";
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 70000); }, AppError.DB, "update path");
                assertEquals(100000, reserveOf(id, Const.RES_INDEMNITY));
                db.failOnSql = "INSERT INTO claim_activity";
                assertThrows(function():void { ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 5000); }, AppError.DB, "insert path");
                assertEquals(1, TestSupport.count(db, "reserve"), "the new Expense row did not survive");
                assertEquals(100000, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(activityBefore, TestSupport.count(db, "claim_activity"));
                assertEquals(1, TestSupport.auditCount(db, "claim.reserve", "OK"));
            });

            add("Indemnity payments need an Approved claim, Expense payments do not", function():void {
                var id:Number = openClaim();
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 100000);
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 50000);
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1000); }, AppError.STATE, "Open claim");
                var payId:Number = request(id, Const.PAY_EXPENSE, 1000);
                assertEquals(Const.PAY_APPROVED, payStatus(payId));
                ClaimService.review(adj, id);
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1000); }, AppError.STATE, "Under Review claim");
                ClaimService.issuePayment(adj, payId);
                ClaimService.close(adj, id);
                assertThrows(function():void { request(id, Const.PAY_EXPENSE, 1000); }, AppError.STATE, "Closed claim");
            });

            add("the approval threshold: an amount above it is Pending, at it is Approved", function():void {
                var id:Number = approvedClaim(5000000);
                var atLimit:Number = request(id, Const.PAY_INDEMNITY, 1000000);
                var above:Number = request(id, Const.PAY_INDEMNITY, 1000001);
                assertEquals(Const.PAY_APPROVED, payStatus(atLimit));
                assertEquals(Const.PAY_PENDING, payStatus(above));
                assertEquals("t_adjuster", String(db.scalar("SELECT requested_by FROM claim_payment WHERE id = :id", {id: above})));
                assertEquals(2, TestSupport.auditCount(db, "claim.payment.request", "OK"));
            });

            add("the amount may not exceed the remaining reserve for its type", function():void {
                var id:Number = approvedClaim(100000);
                request(id, Const.PAY_INDEMNITY, 60000);
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 40001); }, AppError.LIMIT, "40,001 of the remaining 40,000");
                request(id, Const.PAY_INDEMNITY, 40000);
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1); }, AppError.LIMIT, "nothing left");
                assertThrows(function():void { request(id, Const.PAY_EXPENSE, 1); }, AppError.LIMIT, "no Expense reserve at all");
                assertEquals(2, TestSupport.count(db, "claim_payment"));
            });

            add("requestPayment validation and permissions", function():void {
                var id:Number = approvedClaim(100000);
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 0); }, AppError.VALIDATION, "zero");
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, -5); }, AppError.VALIDATION, "negative");
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1.5); }, AppError.VALIDATION, "fraction");
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, NaN); }, AppError.VALIDATION, "NaN");
                assertThrows(function():void { request(id, Const.PAY_RECOVERY, 100); }, AppError.VALIDATION, "Recovery is not a payment type here");
                assertThrows(function():void { ClaimService.requestPayment(adj, id, "  ", Const.PAY_INDEMNITY, 100); }, AppError.VALIDATION, "payee");
                assertThrows(function():void { ClaimService.requestPayment(adj, id, new Array(102).join("p"), Const.PAY_INDEMNITY, 100); }, AppError.VALIDATION, "101 characters");
                assertThrows(function():void { ClaimService.requestPayment(mgr, id, "Acme", Const.PAY_INDEMNITY, 100); }, AppError.DENIED, "manager");
                assertThrows(function():void { ClaimService.requestPayment(TestSupport.ctxFor(db, Const.ROLE_CSR), id, "Acme", Const.PAY_INDEMNITY, 100); }, AppError.DENIED, "CSR");
                assertThrows(function():void { request(9999, Const.PAY_INDEMNITY, 100); }, AppError.NOT_FOUND, "claim");
                assertEquals(0, TestSupport.count(db, "claim_payment"));
            });

            add("a failed activity insert rolls the new payment row back", function():void {
                var id:Number = approvedClaim(100000);
                db.failOnSql = "INSERT INTO claim_activity";
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1000); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "claim_payment"));
                assertEquals(0, TestSupport.auditCount(db, "claim.payment.request", "OK"));
            });

            add("approvePayment: Pending only, approver must differ from the requester", function():void {
                var id:Number = approvedClaim(5000000);
                var payId:Number = request(id, Const.PAY_INDEMNITY, 2000000);
                assertThrows(function():void { ClaimService.approvePayment(adj, payId); }, AppError.DENIED, "adjuster has no claim.pay.approve");
                var boss:Context = TestSupport.ctxFor(db, Const.ROLE_ADMIN, "boss");
                var selfPaid:Number = ClaimService.requestPayment(boss, id, "Boss Co", Const.PAY_INDEMNITY, 1500000);
                assertThrows(function():void { ClaimService.approvePayment(boss, selfPaid); }, AppError.DENIED, "own request");
                assertEquals(Const.PAY_PENDING, payStatus(selfPaid));
                assertNull(db.scalar("SELECT approved_by FROM claim_payment WHERE id = :id", {id: selfPaid}));
                ClaimService.approvePayment(TestSupport.ctxFor(db, Const.ROLE_ADMIN, "boss2"), selfPaid);
                ClaimService.approvePayment(mgr, payId);
                assertEquals(Const.PAY_APPROVED, payStatus(payId));
                assertEquals("t_manager", String(db.scalar("SELECT approved_by FROM claim_payment WHERE id = :id", {id: payId})));
                assertThrows(function():void { ClaimService.approvePayment(mgr, payId); }, AppError.STATE, "already approved");
                assertThrows(function():void { ClaimService.approvePayment(mgr, 9999); }, AppError.NOT_FOUND);
                assertEquals(2, TestSupport.auditCount(db, "claim.payment.approve", "OK"));
            });

            add("a failed approval update leaves the payment Pending", function():void {
                var id:Number = approvedClaim(5000000);
                var payId:Number = request(id, Const.PAY_INDEMNITY, 2000000);
                db.failOnSql = "UPDATE claim_payment SET status";
                assertThrows(function():void { ClaimService.approvePayment(mgr, payId); }, AppError.DB);
                assertEquals(Const.PAY_PENDING, payStatus(payId));
                assertEquals(0, TestSupport.auditCount(db, "claim.payment.approve", "OK"));
            });

            add("voidPayment works on Pending and Approved, needs a reason, and refuses Issued and Void", function():void {
                var id:Number = approvedClaim(5000000);
                var pending:Number = request(id, Const.PAY_INDEMNITY, 2000000);
                var approved:Number = request(id, Const.PAY_INDEMNITY, 1000);
                var issued:Number = request(id, Const.PAY_INDEMNITY, 2000);
                ClaimService.issuePayment(adj, issued);
                assertThrows(function():void { ClaimService.voidPayment(adj, pending, "  "); }, AppError.VALIDATION, "reason");
                assertThrows(function():void { ClaimService.voidPayment(TestSupport.ctxFor(db, Const.ROLE_CSR), pending, "x"); }, AppError.DENIED, "CSR");
                ClaimService.voidPayment(mgr, pending, "Rejected by manager");
                ClaimService.voidPayment(adj, approved, "Wrong payee");
                assertEquals(Const.PAY_VOID, payStatus(pending));
                assertEquals(Const.PAY_VOID, payStatus(approved));
                assertThrows(function():void { ClaimService.voidPayment(adj, issued, "too late"); }, AppError.STATE, "Issued");
                assertThrows(function():void { ClaimService.voidPayment(adj, approved, "again"); }, AppError.STATE, "Void");
                assertThrows(function():void { ClaimService.voidPayment(adj, 9999, "x"); }, AppError.NOT_FOUND);
                assertEquals(2, TestSupport.auditCount(db, "claim.payment.void", "OK"));
                // voided amounts no longer count as committed: 5,000,000 reserve - 2,000 issued leaves exactly 4,998,000
                assertEquals(Const.PAY_PENDING, payStatus(request(id, Const.PAY_INDEMNITY, 4998000)));
                assertThrows(function():void { request(id, Const.PAY_INDEMNITY, 1); }, AppError.LIMIT);
            });

            add("issuePayment: Approved only, sets Issued, issued_date and claim.paid_cents", function():void {
                var id:Number = approvedClaim(100000);
                var pending:Number = request(id, Const.PAY_INDEMNITY, 100);
                db.exec("UPDATE claim_payment SET status = 'Pending' WHERE id = :id", {id: pending});
                assertThrows(function():void { ClaimService.issuePayment(adj, pending); }, AppError.STATE, "Pending");
                var a:Number = request(id, Const.PAY_INDEMNITY, 60000);
                var b:Number = request(id, Const.PAY_INDEMNITY, 39900);
                assertThrows(function():void { ClaimService.issuePayment(mgr, a); }, AppError.DENIED, "manager has no claim.pay");
                ClaimService.issuePayment(adj, a);
                assertEquals(Const.PAY_ISSUED, payStatus(a));
                assertEquals("2012-03-15", String(db.scalar("SELECT issued_date FROM claim_payment WHERE id = :id", {id: a})));
                assertEquals(60000, int(ClaimFixture.field(db, id, "paid_cents")));
                ClaimService.issuePayment(adj, b);
                assertEquals(99900, int(ClaimFixture.field(db, id, "paid_cents")), "60000 + 39900");
                assertThrows(function():void { ClaimService.issuePayment(adj, a); }, AppError.STATE, "twice");
                assertThrows(function():void { ClaimService.issuePayment(adj, 9999); }, AppError.NOT_FOUND);
                assertEquals(2, TestSupport.auditCount(db, "claim.payment.issue", "OK"));
            });

            add("issuePayment refuses to push paid above the reserve even if the data was changed behind the service", function():void {
                var id:Number = approvedClaim(100000);
                var payId:Number = request(id, Const.PAY_INDEMNITY, 60000);
                db.exec("UPDATE reserve SET amount_cents = 50000 WHERE claim_id = :c", {c: id});
                assertThrows(function():void { ClaimService.issuePayment(adj, payId); }, AppError.LIMIT);
                assertEquals(Const.PAY_APPROVED, payStatus(payId));
                assertEquals(0, int(ClaimFixture.field(db, id, "paid_cents")));
            });

            add("a failed paid_cents update rolls the Issued status back", function():void {
                var id:Number = approvedClaim(100000);
                var payId:Number = request(id, Const.PAY_INDEMNITY, 60000);
                db.failOnSql = "UPDATE claim SET paid_cents";
                assertThrows(function():void { ClaimService.issuePayment(adj, payId); }, AppError.DB);
                assertEquals(Const.PAY_APPROVED, payStatus(payId));
                assertNull(db.scalar("SELECT issued_date FROM claim_payment WHERE id = :id", {id: payId}));
                assertEquals(0, int(ClaimFixture.field(db, id, "paid_cents")));
                assertEquals(0, TestSupport.auditCount(db, "claim.payment.issue", "OK"));
            });
        }
    }
}
