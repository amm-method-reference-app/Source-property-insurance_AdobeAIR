package pi.test {
    import pi.core.AppError;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /** Commission accrual (Money.mulBp), idempotence, payment and reversal. Default COMMISSION_RATE_BP is 1200 (12%). */
    public class CommissionTest extends TestCase {
        private var db:Database;
        private var billing:Context;
        private var hook:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            billing = TestSupport.ctxFor(db, Const.ROLE_BILLING);
            hook = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function commissionOf(policyId:Number):Object {
            return db.one("SELECT * FROM commission WHERE policy_id = :p ORDER BY id DESC", {p: policyId});
        }

        override public function register():void {
            add("accrues premium x rate, rounded half-up, with the policy's agent", function():void {
                // 100005 x 1200 / 10000 = 12000.6 -> 12001
                var policy:Number = BillingFixture.policy(db, 100005, "2012-03-15", "AG07");
                BillingService.accrueCommission(hook, policy);
                var row:Object = commissionOf(policy);
                assertEquals(12001, Number(row.amount_cents));
                assertEquals(1200, int(row.rate_bp));
                assertEquals("AG07", String(row.agent_code));
                assertEquals("Earned", String(row.status));
                assertEquals(1, TestSupport.auditCount(db, "commission.accrue", "OK"));
            });

            add("a value exactly halfway rounds up", function():void {
                // rate 1250 bp: 10004 x 1250 / 10000 = 1250.5 exactly -> 1251
                Config.set(db, Config.COMMISSION_RATE_BP, "1250");
                var policy:Number = BillingFixture.policy(db, 10004);
                BillingService.accrueCommission(hook, policy);
                assertEquals(1251, Number(commissionOf(policy).amount_cents));
            });

            add("a value just below halfway rounds down", function():void {
                // 100001 x 1200 / 10000 = 12000.12 -> 12000
                var policy:Number = BillingFixture.policy(db, 100001);
                BillingService.accrueCommission(hook, policy);
                assertEquals(12000, Number(commissionOf(policy).amount_cents));
            });

            add("accrual is idempotent per policy", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                BillingService.accrueCommission(hook, policy);
                assertEquals(1, BillingFixture.countWhere(db, "commission", "policy_id = " + policy));
                assertEquals(1, TestSupport.auditCount(db, "commission.accrue", "OK"));
            });

            add("a policy without an agent code accrues nothing and a missing policy is NOT_FOUND", function():void {
                var policy:Number = BillingFixture.policy(db, 100005, "2012-03-15", "");
                BillingService.accrueCommission(hook, policy);
                assertEquals(0, TestSupport.count(db, "commission"));
                assertThrows(function():void { BillingService.accrueCommission(hook, 8888); }, AppError.NOT_FOUND);
            });

            add("a rate outside 0..10000 basis points is refused", function():void {
                Config.set(db, Config.COMMISSION_RATE_BP, "10001");
                var policy:Number = BillingFixture.policy(db, 100005);
                assertThrows(function():void { BillingService.accrueCommission(hook, policy); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "commission"));
            });

            add("payCommission moves Earned to Paid once", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                var id:Number = Number(commissionOf(policy).id);
                BillingService.payCommission(billing, id);
                assertEquals("Paid", String(commissionOf(policy).status));
                assertEquals(1, TestSupport.auditCount(db, "commission.pay", "OK"));
                assertThrows(function():void { BillingService.payCommission(billing, id); }, AppError.STATE);
                assertThrows(function():void { BillingService.payCommission(billing, 6666); }, AppError.NOT_FOUND);
            });

            add("a reversed commission cannot be paid", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                BillingService.reverseCommission(hook, policy);
                assertThrows(function():void {
                    BillingService.payCommission(billing, Number(commissionOf(policy).id));
                }, AppError.STATE);
            });

            add("reverseCommission turns Earned into Reversed and leaves Paid rows alone", function():void {
                var earned:Number = BillingFixture.policy(db, 100005);
                var paid:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, earned);
                BillingService.accrueCommission(hook, paid);
                BillingService.payCommission(billing, Number(commissionOf(paid).id));
                BillingService.reverseCommission(hook, earned);
                BillingService.reverseCommission(hook, paid);
                assertEquals("Reversed", String(commissionOf(earned).status));
                assertEquals("Paid", String(commissionOf(paid).status));
                assertEquals(1, TestSupport.auditCount(db, "commission.reverse", "OK"));
            });

            add("after a reversal (cancel) a reinstatement accrues a fresh Earned row", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                BillingService.reverseCommission(hook, policy);
                BillingService.accrueCommission(hook, policy);
                assertEquals(2, BillingFixture.countWhere(db, "commission", "policy_id = " + policy));
                assertEquals(1, BillingFixture.countWhere(db, "commission", "policy_id = " + policy + " AND status = 'Earned'"));
            });

            add("commissions filters by policy and agent", function():void {
                var one:Number = BillingFixture.policy(db, 100005, "2012-03-15", "AG07");
                var two:Number = BillingFixture.policy(db, 100005, "2012-03-15", "AG99");
                BillingService.accrueCommission(hook, one);
                BillingService.accrueCommission(hook, two);
                assertEquals(2, BillingService.commissions(billing).length);
                assertEquals(1, BillingService.commissions(billing, one).length);
                assertEquals(1, BillingService.commissions(billing, 0, "AG99").length);
                assertEquals(0, BillingService.commissions(billing, one, "AG99").length);
                assertEquals(BillingFixture.policyNo(db, two), String(BillingService.commissions(billing, 0, "AG99")[0].policy_no));
            });

            add("authorization: only billing.write pays, only billing.read lists", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                var id:Number = Number(commissionOf(policy).id);
                assertThrows(function():void {
                    BillingService.payCommission(TestSupport.ctxFor(db, Const.ROLE_MANAGER), id);
                }, AppError.DENIED);
                assertThrows(function():void {
                    BillingService.payCommission(TestSupport.ctxFor(db, Const.ROLE_READONLY), id);
                }, AppError.DENIED);
                assertThrows(function():void {
                    BillingService.commissions(TestSupport.ctxFor(db, Const.ROLE_ADJUSTER));
                }, AppError.DENIED);
                assertEquals("Earned", String(commissionOf(policy).status));
            });

            add("a failed accrual leaves no commission row and no audit row", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { BillingService.accrueCommission(hook, policy); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "commission"));
                assertEquals(0, TestSupport.auditCount(db, "commission.accrue", "OK"));
            });

            add("a failed payCommission rolls back the status change", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                BillingService.accrueCommission(hook, policy);
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void {
                    BillingService.payCommission(billing, Number(commissionOf(policy).id));
                }, AppError.DB);
                assertEquals("Earned", String(commissionOf(policy).status));
            });
        }
    }
}
