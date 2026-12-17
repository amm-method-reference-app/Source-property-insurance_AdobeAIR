package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ClaimService;

    /** The claim status table, the service methods that move through it, and their side effects. Clock is 2012-03-15 12:00:00. */
    public class ClaimWorkflowTest extends TestCase {
        private static const STATUSES:Array = [Const.CLM_OPEN, Const.CLM_REVIEW, Const.CLM_APPROVED, Const.CLM_DENIED, Const.CLM_CLOSED, Const.CLM_REOPENED];
        // the 12 allowed moves out of 36 pairs, written out independently of the service table
        private static const ALLOWED:Array = [
            "Open>Under Review", "Open>Denied", "Open>Closed",
            "Reopened>Under Review", "Reopened>Denied", "Reopened>Closed",
            "Under Review>Approved", "Under Review>Denied", "Under Review>Closed",
            "Approved>Closed", "Denied>Reopened", "Closed>Reopened"
        ];

        private var db:Database;
        private var adj:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            adj = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function claimIn(status:String, reserveCents:Number = 100000):Number {
            return ClaimFixture.claimRow(db, ClaimFixture.policy(db), "2012-03-01", "Water", "2012-03-15", status, reserveCents);
        }

        private function statusOf(id:Number):String {
            return ClaimFixture.claimStatus(db, id);
        }

        /** Runs the one service method that targets toStatus. */
        private function moveBy(id:Number, toStatus:String):void {
            switch (toStatus) {
                case Const.CLM_REVIEW:
                    ClaimService.review(adj, id);
                    break;
                case Const.CLM_APPROVED:
                    ClaimService.approve(adj, id);
                    break;
                case Const.CLM_DENIED:
                    ClaimService.deny(adj, id, "Not covered");
                    break;
                case Const.CLM_CLOSED:
                    ClaimService.close(adj, id);
                    break;
                default:
                    ClaimService.reopen(adj, id, "New information");
            }
        }

        private function checkPair(fromStatus:String, toStatus:String):void {
            var label:String = fromStatus + " -> " + toStatus;
            var allowed:Boolean = ALLOWED.indexOf(fromStatus + ">" + toStatus) >= 0;
            assertEquals(allowed, ClaimService.canTransition(fromStatus, toStatus), "canTransition " + label);
            if (toStatus == Const.CLM_OPEN) {
                return; // no service method creates Open; only fnol does
            }
            var id:Number = claimIn(fromStatus);
            if (allowed) {
                moveBy(id, toStatus);
                assertEquals(toStatus, statusOf(id), label);
            } else {
                assertThrows(function():void { moveBy(id, toStatus); }, AppError.STATE, label);
                assertEquals(fromStatus, statusOf(id), "unchanged after refused " + label);
            }
        }

        override public function register():void {
            add("canTransition and the service methods agree on all 36 status pairs", function():void {
                var allowedCount:int = 0;
                for (var i:int = 0; i < STATUSES.length; i++) {
                    for (var j:int = 0; j < STATUSES.length; j++) {
                        checkPair(String(STATUSES[i]), String(STATUSES[j]));
                        if (ClaimService.canTransition(String(STATUSES[i]), String(STATUSES[j]))) {
                            allowedCount++;
                        }
                    }
                }
                assertEquals(ALLOWED.length, allowedCount);
            });

            add("canTransition refuses unknown statuses", function():void {
                assertFalse(ClaimService.canTransition("Bogus", Const.CLM_OPEN));
                assertFalse(ClaimService.canTransition(Const.CLM_OPEN, "Bogus"));
                assertFalse(ClaimService.canTransition("", ""));
            });

            add("approve needs an Indemnity reserve above zero", function():void {
                var id:Number = claimIn(Const.CLM_REVIEW, 0);
                assertThrows(function():void { ClaimService.approve(adj, id); }, AppError.VALIDATION, "no reserve");
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 50000);
                assertThrows(function():void { ClaimService.approve(adj, id); }, AppError.VALIDATION, "expense reserve only");
                assertEquals(Const.CLM_REVIEW, statusOf(id));
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 1);
                ClaimService.approve(adj, id);
                assertEquals(Const.CLM_APPROVED, statusOf(id));
            });

            add("each status change writes an activity row and an audit row", function():void {
                var id:Number = ClaimFixture.openClaim(adj, ClaimFixture.policy(db));
                ClaimService.setReserve(adj, id, Const.RES_INDEMNITY, 100000);
                ClaimService.review(adj, id);
                ClaimService.approve(adj, id);
                ClaimService.close(adj, id);
                ClaimService.reopen(adj, id, "Late invoice");
                assertEquals(1, TestSupport.auditCount(db, "claim.review", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "claim.approve", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "claim.close", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "claim.reopen", "OK"));
                assertEquals(4, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Status'", {c: id})));
                assertEquals("Closed to Reopened: Late invoice", String(ClaimService.activity(adj, id)[0].note));
            });

            add("deny and reopen need a reason", function():void {
                var open:Number = claimIn(Const.CLM_OPEN);
                var closed:Number = claimIn(Const.CLM_CLOSED);
                assertThrows(function():void { ClaimService.deny(adj, open, "  "); }, AppError.VALIDATION);
                assertThrows(function():void { ClaimService.reopen(adj, closed, ""); }, AppError.VALIDATION);
                assertEquals(Const.CLM_OPEN, statusOf(open));
                assertEquals(Const.CLM_CLOSED, statusOf(closed));
            });

            add("close sets closed_date and zeroes both reserves but keeps paid, reopen clears closed_date", function():void {
                var id:Number = claimIn(Const.CLM_APPROVED, 100000);
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 20000);
                db.exec("UPDATE claim SET paid_cents = 30000 WHERE id = :id", {id: id});
                ClaimService.close(adj, id);
                assertEquals("2012-03-15", String(ClaimFixture.field(db, id, "closed_date")));
                assertEquals(0, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(30000, int(ClaimFixture.field(db, id, "paid_cents")));
                assertEquals(0, int(db.scalar("SELECT COALESCE(SUM(amount_cents), 0) FROM reserve WHERE claim_id = :c", {c: id})));
                assertEquals(2, ClaimService.reserves(adj, id).length, "the reserve rows stay, at zero");
                ClaimService.reopen(adj, id, "Supplement filed");
                assertNull(ClaimFixture.field(db, id, "closed_date"));
                assertEquals(Const.CLM_REOPENED, statusOf(id));
            });

            add("deny releases the reserve", function():void {
                var id:Number = claimIn(Const.CLM_REVIEW, 100000);
                ClaimService.deny(adj, id, "Excluded peril");
                assertEquals(0, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(0, int(db.scalar("SELECT amount_cents FROM reserve WHERE claim_id = :c", {c: id})));
                assertEquals(1, TestSupport.auditCount(db, "claim.deny", "OK"));
            });

            add("deny is refused while an expense payment is open, close is refused too", function():void {
                var id:Number = claimIn(Const.CLM_REVIEW, 100000);
                ClaimService.setReserve(adj, id, Const.RES_EXPENSE, 50000);
                var payId:Number = ClaimService.requestPayment(adj, id, "Adjuster Co", Const.PAY_EXPENSE, 10000);
                assertThrows(function():void { ClaimService.deny(adj, id, "Excluded peril"); }, AppError.STATE, "deny");
                assertThrows(function():void { ClaimService.close(adj, id); }, AppError.STATE, "close");
                assertEquals(Const.CLM_REVIEW, statusOf(id));
                assertEquals(150000, int(ClaimFixture.field(db, id, "reserve_cents")), "refused calls leave the reserve alone");
                ClaimService.voidPayment(adj, payId, "Vendor withdrew");
                ClaimService.close(adj, id);
                assertEquals(Const.CLM_CLOSED, statusOf(id));
            });

            add("status methods need claim.write and a known claim", function():void {
                var id:Number = claimIn(Const.CLM_OPEN);
                var manager:Context = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
                var billing:Context = TestSupport.ctxFor(db, Const.ROLE_BILLING);
                assertThrows(function():void { ClaimService.review(manager, id); }, AppError.DENIED, "manager review");
                assertThrows(function():void { ClaimService.approve(billing, id); }, AppError.DENIED, "billing approve");
                assertThrows(function():void { ClaimService.deny(billing, id, "x"); }, AppError.DENIED, "billing deny");
                assertThrows(function():void { ClaimService.close(billing, id); }, AppError.DENIED, "billing close");
                assertThrows(function():void { ClaimService.reopen(billing, id, "x"); }, AppError.DENIED, "billing reopen");
                assertEquals(Const.CLM_OPEN, statusOf(id));
                assertEquals(5, TestSupport.auditCount(db, "require", "DENIED"));
                assertThrows(function():void { ClaimService.review(adj, 9999); }, AppError.NOT_FOUND);
            });

            add("a failed status update during close rolls back the zeroed reserves, the date and the activity row", function():void {
                var id:Number = claimIn(Const.CLM_APPROVED, 100000);
                var activityBefore:int = TestSupport.count(db, "claim_activity");
                db.failOnSql = "UPDATE claim SET status";
                assertThrows(function():void { ClaimService.close(adj, id); }, AppError.DB);
                assertEquals(Const.CLM_APPROVED, statusOf(id));
                assertEquals(100000, int(ClaimFixture.field(db, id, "reserve_cents")));
                assertEquals(100000, int(db.scalar("SELECT amount_cents FROM reserve WHERE claim_id = :c", {c: id})));
                assertNull(ClaimFixture.field(db, id, "closed_date"));
                assertEquals(activityBefore, TestSupport.count(db, "claim_activity"));
                assertEquals(0, TestSupport.auditCount(db, "claim.close", "OK"));
            });

            add("a failed activity insert during review leaves the claim Open", function():void {
                var id:Number = claimIn(Const.CLM_OPEN);
                db.failOnSql = "INSERT INTO claim_activity";
                assertThrows(function():void { ClaimService.review(adj, id); }, AppError.DB);
                assertEquals(Const.CLM_OPEN, statusOf(id));
                assertEquals(0, TestSupport.auditCount(db, "claim.review", "OK"));
            });
        }
    }
}
