package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ClaimService;

    /** Claim intake (fnol), reads, assignment, notes and fraud review. Clock is 2012-03-15 12:00:00; the default policy runs 2011-06-01 to 2012-06-01. */
    public class ClaimTest extends TestCase {
        private var db:Database;
        private var adj:Context;
        private var csr:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            adj = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
        }

        override public function tearDown():void {
            db.close();
        }

        private function input(policyId:Number, lossDate:String, lossType:String = "Water", description:String = "Roof leak"):Object {
            return {policyId: policyId, lossDate: lossDate, lossType: lossType, description: description};
        }

        private function refuseFnol(f:Object, code:String, label:String):void {
            assertThrows(function():void { ClaimService.fnol(adj, f); }, code, label);
        }

        private function refuseOnPolicy(status:String, lossDate:String, code:String, expiration:String = "2012-06-01", cancelDate:String = null):void {
            var pid:Number = ClaimFixture.policy(db, status, "2011-06-01", expiration, ClaimFixture.TIV, 0, cancelDate);
            refuseFnol(input(pid, lossDate), code, status + " policy, loss " + lossDate);
        }

        override public function register():void {
            add("fnol creates an Open claim with a number, first activity row, fraud score and audit row", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var id:Number = ClaimFixture.openClaim(adj, pid, "2012-03-01", "Theft");
                var claim:Object = ClaimService.get(adj, id);
                assertEquals("CLM-000001", String(claim.claim_no));
                assertEquals(Const.CLM_OPEN, String(claim.status));
                assertEquals("2012-03-15", String(claim.reported_date));
                assertEquals("2012-03-01", String(claim.loss_date));
                assertNull(claim.assigned_to);
                assertEquals(15, int(claim.fraud_score), "Theft adds 15");
                assertEquals("Ann Tester1", String(claim.customer_name));
                assertEquals(1, ClaimService.activity(adj, id).length);
                assertEquals("Created", String(ClaimService.activity(adj, id)[0].kind));
                assertEquals(1, TestSupport.auditCount(db, "claim.fnol", "OK"));
                assertEquals(0, (ClaimService.reserves(adj, id) as Array).length);
                assertEquals(0, (ClaimService.payments(adj, id) as Array).length);
            });

            add("claim numbers are sequential", function():void {
                var pid:Number = ClaimFixture.policy(db);
                ClaimFixture.openClaim(adj, pid);
                var second:Number = ClaimFixture.openClaim(adj, pid);
                assertEquals("CLM-000002", String(ClaimService.get(adj, second).claim_no));
            });

            add("fnol raises the fraud flag and logs it when the score reaches the threshold", function():void {
                var pid:Number = ClaimFixture.policy(db, "Active", "2012-02-20", "2013-02-20");
                ClaimFixture.claimRow(db, pid, "2012-02-21");
                ClaimFixture.claimRow(db, pid, "2012-02-22");
                // early loss 25 + Theft 15 + two prior claims 25 = 65, at or above the default threshold 60
                var id:Number = ClaimFixture.openClaim(adj, pid, "2012-03-01", "Theft");
                var claim:Object = ClaimService.get(adj, id);
                assertEquals(65, int(claim.fraud_score));
                assertEquals(1, int(claim.fraud_flag));
                assertEquals(1, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Fraud'", {c: id})));
            });

            add("fnol input validation", function():void {
                var pid:Number = ClaimFixture.policy(db);
                refuseFnol(input(pid, "2012-03-16"), AppError.VALIDATION, "future loss date");
                refuseFnol(input(pid, "2011-05-31"), AppError.VALIDATION, "before the effective date");
                refuseFnol(input(pid, "2012-13-01"), AppError.VALIDATION, "bad date");
                refuseFnol(input(pid, "2012-03-01", "Meteor"), AppError.VALIDATION, "loss type");
                refuseFnol(input(pid, "2012-03-01", "Water", "   "), AppError.VALIDATION, "blank description");
                refuseFnol(input(pid, "2012-03-01", "Water", new Array(2002).join("x")), AppError.VALIDATION, "2001 characters");
                refuseFnol(input(0, "2012-03-01"), AppError.VALIDATION, "policy id 0");
                refuseFnol(input(9999, "2012-03-01"), AppError.NOT_FOUND, "unknown policy");
                assertEquals(0, TestSupport.count(db, "claim"));
                ClaimService.fnol(adj, input(pid, "2012-03-15"));
                ClaimService.fnol(adj, input(pid, "2011-06-01"));
                assertEquals(2, TestSupport.count(db, "claim"), "loss today and on the effective date are allowed");
            });

            add("fnol policy status and covered period rules", function():void {
                refuseOnPolicy(Const.POL_QUOTE, "2012-03-01", AppError.STATE);
                refuseOnPolicy(Const.POL_REFERRED, "2012-03-01", AppError.STATE);
                refuseOnPolicy(Const.POL_DECLINED, "2012-03-01", AppError.STATE);
                refuseOnPolicy(Const.POL_BOUND, "2012-03-01", AppError.STATE);
                refuseOnPolicy(Const.POL_ACTIVE, "2012-03-01", AppError.VALIDATION, "2012-02-01");
                refuseOnPolicy(Const.POL_EXPIRED, "2012-02-02", AppError.VALIDATION, "2012-02-01");
                refuseOnPolicy(Const.POL_CANCELLED, "2012-01-16", AppError.VALIDATION, "2012-06-01", "2012-01-15");
                assertEquals(0, TestSupport.count(db, "claim"));
                var expired:Number = ClaimFixture.policy(db, Const.POL_EXPIRED, "2011-06-01", "2012-02-01");
                var cancelled:Number = ClaimFixture.policy(db, Const.POL_CANCELLED, "2011-06-01", "2012-06-01", ClaimFixture.TIV, 0, "2012-01-15");
                var renewed:Number = ClaimFixture.policy(db, Const.POL_RENEWED);
                ClaimFixture.openClaim(adj, expired, "2012-02-01");
                ClaimFixture.openClaim(adj, cancelled, "2012-01-15");
                ClaimFixture.openClaim(adj, renewed, "2012-03-01");
                assertEquals(3, TestSupport.count(db, "claim"), "last covered day on Expired and Cancelled, and a Renewed policy still in force");
            });

            add("fnol needs claim.write", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var denied:Array = [Const.ROLE_BILLING, Const.ROLE_MANAGER, Const.ROLE_READONLY, Const.ROLE_UNDERWRITER];
                for (var i:int = 0; i < denied.length; i++) {
                    refuseFnol2(TestSupport.ctxFor(db, String(denied[i])), pid);
                }
                assertEquals(0, TestSupport.count(db, "claim"));
                assertTrue(ClaimFixture.openClaim(csr, pid) > 0, "CSR may file a claim");
            });

            add("fnol rolls back the claim, activity row and claim number when the activity insert fails", function():void {
                var pid:Number = ClaimFixture.policy(db);
                db.failOnSql = "INSERT INTO claim_activity";
                refuseFnol(input(pid, "2012-03-01"), AppError.DB, "activity insert");
                assertEquals(0, TestSupport.count(db, "claim"));
                assertEquals(0, TestSupport.count(db, "claim_activity"));
                assertEquals(0, TestSupport.auditCount(db, "claim.fnol", "OK"));
                assertEquals("CLM-000001", String(ClaimService.get(adj, ClaimFixture.openClaim(adj, pid)).claim_no), "the number was given back");
            });

            add("fnol rolls back when the fraud rescore fails", function():void {
                var pid:Number = ClaimFixture.policy(db);
                db.failOnSql = "UPDATE claim SET fraud_score";
                refuseFnol(input(pid, "2012-03-01", "Theft"), AppError.DB, "rescore update");
                assertEquals(0, TestSupport.count(db, "claim"));
                assertEquals(0, TestSupport.count(db, "claim_activity"));
            });

            add("reads: unknown claim, missing session, newest activity first", function():void {
                var pid:Number = ClaimFixture.policy(db);
                var id:Number = ClaimFixture.openClaim(adj, pid);
                assertThrows(function():void { ClaimService.get(adj, 9999); }, AppError.NOT_FOUND);
                assertThrows(function():void { ClaimService.activity(adj, 9999); }, AppError.NOT_FOUND);
                assertThrows(function():void { ClaimService.get(new Context(db, null), id); }, AppError.SESSION);
                ClaimService.addNote(adj, id, "second entry");
                assertEquals("Note", String(ClaimService.activity(TestSupport.ctxFor(db, Const.ROLE_READONLY), id)[0].kind));
            });

            add("search filters, ordering, limit and LIKE escaping", function():void {
                var p1:Number = ClaimFixture.policy(db);
                var p2:Number = ClaimFixture.policy(db);
                var c1:Number = ClaimFixture.openClaim(adj, p1);
                var c2:Number = ClaimFixture.openClaim(adj, p1);
                var c3:Number = ClaimFixture.openClaim(adj, p2);
                ClaimService.assign(adj, c1, "t_adjuster");
                ClaimService.review(adj, c2);
                assertEquals(3, ClaimService.search(adj, "", "", "").length);
                assertEquals(c3, Number(ClaimService.search(adj, "", "", "")[0].id), "newest first");
                assertEquals(c2, Number(ClaimService.search(adj, "CLM-000002", "", "")[0].id));
                assertEquals(1, ClaimService.search(adj, "tester2", "", "").length, "customer name, case-insensitive");
                assertEquals(3, ClaimService.search(adj, "roof", "", "").length, "description");
                assertEquals(1, ClaimService.search(adj, "", Const.CLM_REVIEW, "").length);
                assertEquals(c1, Number(ClaimService.search(adj, "", "", "t_adjuster")[0].id));
                assertEquals(2, ClaimService.search(adj, "", "", "", p1).length);
                assertEquals(2, ClaimService.search(adj, "", "", "", 0, 2).length);
                assertEquals(0, ClaimService.search(adj, "%", "", "").length, "a percent sign is literal text");
                assertEquals(0, ClaimService.search(adj, "_", "", "").length, "an underscore is literal text");
                assertEquals(0, ClaimService.search(adj, "' OR 1=1 --", "", "").length);
            });

            add("assign needs an existing active user and claim.write", function():void {
                var id:Number = ClaimFixture.openClaim(adj, ClaimFixture.policy(db));
                TestSupport.addUser(db, "gone", Const.ROLE_ADJUSTER);
                db.exec("UPDATE app_user SET active = 0 WHERE username = 'gone'");
                assertThrows(function():void { ClaimService.assign(adj, id, "nobody"); }, AppError.VALIDATION, "unknown user");
                assertThrows(function():void { ClaimService.assign(adj, id, "gone"); }, AppError.VALIDATION, "inactive user");
                assertThrows(function():void { ClaimService.assign(adj, id, "  "); }, AppError.VALIDATION, "blank");
                assertThrows(function():void { ClaimService.assign(TestSupport.ctxFor(db, Const.ROLE_MANAGER), id, "t_adjuster"); }, AppError.DENIED);
                assertNull(ClaimService.get(adj, id).assigned_to);
                ClaimService.assign(csr, id, "t_adjuster");
                assertEquals("t_adjuster", String(ClaimService.get(adj, id).assigned_to));
                assertEquals(1, TestSupport.auditCount(db, "claim.assign", "OK"));
                assertEquals("Assigned", String(ClaimService.activity(adj, id)[0].kind));
            });

            add("notes are validated, audited and count as handling the claim", function():void {
                var id:Number = ClaimFixture.openClaim(adj, ClaimFixture.policy(db));
                db.exec("UPDATE claim SET updated_at = '2011-01-01 00:00:00' WHERE id = :id", {id: id});
                assertThrows(function():void { ClaimService.addNote(adj, id, " "); }, AppError.VALIDATION);
                assertThrows(function():void { ClaimService.addNote(adj, id, new Array(2002).join("n")); }, AppError.VALIDATION);
                assertThrows(function():void { ClaimService.addNote(TestSupport.ctxFor(db, Const.ROLE_READONLY), id, "hello"); }, AppError.DENIED);
                assertThrows(function():void { ClaimService.addNote(adj, 9999, "hello"); }, AppError.NOT_FOUND);
                assertEquals("2011-01-01 00:00:00", String(ClaimFixture.field(db, id, "updated_at")), "refused notes change nothing");
                ClaimService.addNote(adj, id, "Called the insured.");
                assertEquals("Called the insured.", String(ClaimService.activity(adj, id)[0].note));
                assertEquals("2012-03-15 12:00:00", String(ClaimFixture.field(db, id, "updated_at")));
                assertEquals(1, TestSupport.auditCount(db, "claim.note", "OK"));
            });

            add("fraudReview sets and clears the flag, needs a note and claim.fraud", function():void {
                var id:Number = ClaimFixture.openClaim(adj, ClaimFixture.policy(db));
                var manager:Context = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
                assertThrows(function():void { ClaimService.fraudReview(adj, id, true, "  "); }, AppError.VALIDATION);
                assertThrows(function():void { ClaimService.fraudReview(csr, id, true, "suspicious"); }, AppError.DENIED);
                assertEquals(0, int(ClaimFixture.field(db, id, "fraud_flag")));
                ClaimService.fraudReview(adj, id, true, "Invoice looks altered");
                assertEquals(1, int(ClaimFixture.field(db, id, "fraud_flag")));
                ClaimService.fraudReview(manager, id, false, "Checked with the vendor");
                assertEquals(0, int(ClaimFixture.field(db, id, "fraud_flag")));
                assertEquals(2, TestSupport.auditCount(db, "claim.fraud.review", "OK"));
                assertEquals(2, int(db.scalar("SELECT COUNT(*) FROM claim_activity WHERE claim_id = :c AND kind = 'Fraud'", {c: id})));
            });
        }

        private function refuseFnol2(ctx:Context, policyId:Number):void {
            assertThrows(function():void { ClaimService.fnol(ctx, input(policyId, "2012-03-01")); }, AppError.DENIED, ctx.role);
        }
    }
}
