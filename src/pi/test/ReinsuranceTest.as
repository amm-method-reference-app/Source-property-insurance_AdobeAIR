package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ReinsuranceService;

    /**
     * Treaty maintenance and cessions. Policies effective 2012-03-15 unless stated; default fixture TIV is 30,000,000
     * cents (300,000.00). Treaties cover 2012-01-01..2012-12-31.
     */
    public class ReinsuranceTest extends TestCase {
        private var db:Database;
        private var uw:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            uw = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function fields(name:String, kind:String):Object {
            return {name: name, kind: kind, cessionBp: 2500, retentionCents: 0, limitCents: 5000000,
                effectiveDate: "2012-01-01", expiryDate: "2012-12-31"};
        }

        private function quota(name:String = "QS-2012", bp:int = 2500):Number {
            return BillingFixture.treaty(db, name, "QuotaShare", bp, 0, 0, "2012-01-01", "2012-12-31");
        }

        private function surplus(name:String = "SP-2012"):Number {
            return BillingFixture.treaty(db, name, "Surplus", 0, 10000000, 15000000, "2012-01-01", "2012-12-31");
        }

        private function cession(policyId:Number):Object {
            return db.one("SELECT * FROM cession WHERE policy_id = :p", {p: policyId});
        }

        override public function register():void {
            add("QuotaShare cedes premium and TIV at the treaty percentage with half-up rounding", function():void {
                // premium: 100005 x 2500 = 250,012,500; + 5000 rounding term = 250,017,500; / 10000 = 25001.75, floor 25001
                // (exact share 25001.25 rounds down)
                // limit:   30,000,000 x 2500 = 75,000,000,000; + 5000; / 10000 = 7,500,000.5, floor 7,500,000 (exact share)
                var treaty:Number = quota();
                var policy:Number = BillingFixture.policy(db, 100005);
                ReinsuranceService.cede(uw, policy);
                var row:Object = cession(policy);
                assertEquals(treaty, Number(row.treaty_id));
                assertEquals(25001, Number(row.ceded_premium_cents));
                assertEquals(7500000, Number(row.ceded_limit_cents));
                assertEquals(1, TestSupport.auditCount(db, "cession.create", "OK"));
            });

            add("Surplus cedes the TIV slice between retention and retention plus limit", function():void {
                // retention 10,000,000, limit 15,000,000, TIV 30,000,000: slice = min(30M, 25M) - 10M = 15,000,000 (half the TIV)
                // premium 100005 x 15,000,000 / 30,000,000 = 50002.5 -> Money.round -> 50003
                surplus();
                var policy:Number = BillingFixture.policy(db, 100005);
                ReinsuranceService.cede(uw, policy);
                var row:Object = cession(policy);
                assertEquals(50003, Number(row.ceded_premium_cents));
                assertEquals(15000000, Number(row.ceded_limit_cents));
            });

            add("Surplus on a TIV below the treaty ceiling cedes only what is above retention", function():void {
                // TIV 12,000,000: slice = min(12M, 25M) - 10M = 2,000,000; premium 60001 x 2M / 12M = 10000.17 -> 10000
                surplus();
                var policy:Number = BillingFixture.policy(db, 60001, "2012-03-15", "AG07", "Active", 12000000);
                ReinsuranceService.cede(uw, policy);
                var row:Object = cession(policy);
                assertEquals(10000, Number(row.ceded_premium_cents));
                assertEquals(2000000, Number(row.ceded_limit_cents));
            });

            add("Surplus cedes nothing when the TIV does not exceed the retention", function():void {
                // TIV 8,000,000 < retention 10,000,000: slice = max(0, 8M - 10M) = 0
                surplus();
                var policy:Number = BillingFixture.policy(db, 60001, "2012-03-15", "AG07", "Active", 8000000);
                ReinsuranceService.cede(uw, policy);
                assertEquals(0, TestSupport.count(db, "cession"));
            });

            add("no covering treaty is not an error", function():void {
                var policy:Number = BillingFixture.policy(db, 100005);
                ReinsuranceService.cede(uw, policy);
                assertEquals(0, TestSupport.count(db, "cession"));
            });

            add("only an active treaty whose dates cover the effective date is used", function():void {
                BillingFixture.treaty(db, "OFF", "QuotaShare", 5000, 0, 0, "2012-01-01", "2012-12-31", 0);
                BillingFixture.treaty(db, "PAST", "QuotaShare", 5000, 0, 0, "2011-01-01", "2012-03-14");
                BillingFixture.treaty(db, "FUTURE", "QuotaShare", 5000, 0, 0, "2012-03-16", "2013-03-15");
                var edge:Number = BillingFixture.treaty(db, "EDGE", "QuotaShare", 1000, 0, 0, "2012-03-15", "2012-03-15");
                var policy:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, policy);
                // the last day of coverage is inclusive: 100000 x 1000 / 10000 = 10000
                assertEquals(edge, Number(cession(policy).treaty_id));
                assertEquals(10000, Number(cession(policy).ceded_premium_cents));
            });

            add("the first active treaty (lowest id) wins", function():void {
                var first:Number = quota("QS-A", 1000);
                quota("QS-B", 9000);
                var policy:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, policy);
                assertEquals(first, Number(cession(policy).treaty_id));
                assertEquals(1, TestSupport.count(db, "cession"));
            });

            add("ceding twice is idempotent, even if the treaty is switched off in between", function():void {
                var treaty:Number = quota();
                var policy:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, policy);
                ReinsuranceService.cede(uw, policy);
                ReinsuranceService.setTreatyActive(uw, treaty, false);
                quota("QS-NEXT", 5000);
                ReinsuranceService.cede(uw, policy);
                assertEquals(1, TestSupport.count(db, "cession"));
                assertEquals(1, TestSupport.auditCount(db, "cession.create", "OK"));
            });

            add("reverse deletes the policy's cessions only and is quiet when there are none", function():void {
                quota();
                var one:Number = BillingFixture.policy(db, 100000);
                var two:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, one);
                ReinsuranceService.cede(uw, two);
                ReinsuranceService.reverse(uw, one);
                ReinsuranceService.reverse(uw, one);
                assertNull(cession(one));
                assertNotNull(cession(two));
                assertEquals(1, TestSupport.auditCount(db, "cession.reverse", "OK"));
                ReinsuranceService.cede(uw, one);
                assertNotNull(cession(one));
            });

            add("cede for a missing policy is NOT_FOUND", function():void {
                assertThrows(function():void { ReinsuranceService.cede(uw, 4321); }, AppError.NOT_FOUND);
            });

            add("a failed cession leaves no row and no audit entry", function():void {
                quota();
                var policy:Number = BillingFixture.policy(db, 100000);
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { ReinsuranceService.cede(uw, policy); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "cession"));
                assertEquals(0, TestSupport.auditCount(db, "cession.create", "OK"));
            });

            add("a failed reversal keeps the cession", function():void {
                quota();
                var policy:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, policy);
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { ReinsuranceService.reverse(uw, policy); }, AppError.DB);
                assertNotNull(cession(policy));
            });

            add("createTreaty stores a valid treaty and audits it", function():void {
                var id:Number = ReinsuranceService.createTreaty(uw, fields("  QS Main  ", "QuotaShare"));
                var row:Object = db.one("SELECT * FROM treaty WHERE id = :id", {id: id});
                assertEquals("QS Main", String(row.name));
                assertEquals(2500, int(row.cession_bp));
                assertEquals(1, int(row.active));
                assertEquals(1, TestSupport.auditCount(db, "treaty.create", "OK"));
                assertEquals(1, ReinsuranceService.treaties(uw).length);
            });

            add("createTreaty refuses duplicate names, bad dates and bad numbers", function():void {
                ReinsuranceService.createTreaty(uw, fields("QS Main", "QuotaShare"));
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, fields("QS Main", "Surplus")); }, AppError.CONFLICT);
                var sameDay:Object = fields("A", "QuotaShare");
                sameDay.expiryDate = "2012-01-01";
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, sameDay); }, AppError.VALIDATION);
                var before:Object = fields("B", "QuotaShare");
                before.expiryDate = "2011-12-31";
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, before); }, AppError.VALIDATION);
                var badDate:Object = fields("C", "QuotaShare");
                badDate.effectiveDate = "2012-13-01";
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, badDate); }, AppError.VALIDATION);
                var overBp:Object = fields("D", "QuotaShare");
                overBp.cessionBp = 10001;
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, overBp); }, AppError.VALIDATION);
                var zeroBp:Object = fields("E", "QuotaShare");
                zeroBp.cessionBp = 0;
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, zeroBp); }, AppError.VALIDATION);
                var negative:Object = fields("F", "QuotaShare");
                negative.retentionCents = -1;
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, negative); }, AppError.VALIDATION);
                var noLimit:Object = fields("G", "Surplus");
                noLimit.limitCents = 0;
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, noLimit); }, AppError.VALIDATION);
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, fields("H", "Excess")); }, AppError.VALIDATION);
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, fields("", "QuotaShare")); }, AppError.VALIDATION);
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, {}); }, AppError.VALIDATION);
                assertEquals(1, TestSupport.count(db, "treaty"));
            });

            add("a failed createTreaty leaves no treaty", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { ReinsuranceService.createTreaty(uw, fields("QS Main", "QuotaShare")); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "treaty"));
            });

            add("setTreatyActive toggles, audits and reports unknown ids", function():void {
                var id:Number = quota();
                ReinsuranceService.setTreatyActive(uw, id, false);
                assertEquals(0, int(db.scalar("SELECT active FROM treaty WHERE id = :id", {id: id})));
                ReinsuranceService.setTreatyActive(uw, id, true);
                assertEquals(1, int(db.scalar("SELECT active FROM treaty WHERE id = :id", {id: id})));
                assertEquals(1, TestSupport.auditCount(db, "treaty.deactivate", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "treaty.activate", "OK"));
                assertThrows(function():void { ReinsuranceService.setTreatyActive(uw, 999, true); }, AppError.NOT_FOUND);
            });

            add("an inactive treaty is not used for new cessions", function():void {
                var id:Number = quota();
                ReinsuranceService.setTreatyActive(uw, id, false);
                var policy:Number = BillingFixture.policy(db, 100000);
                ReinsuranceService.cede(uw, policy);
                assertEquals(0, TestSupport.count(db, "cession"));
            });

            add("cessionsFor lists treaty names and treatySummary totals the policies", function():void {
                // two quota-share policies at 25%: premiums 100000 -> 25000 and 40000 -> 10000; TIV 30M -> 7.5M each
                var treaty:Number = quota();
                var one:Number = BillingFixture.policy(db, 100000);
                var two:Number = BillingFixture.policy(db, 40000);
                ReinsuranceService.cede(uw, one);
                ReinsuranceService.cede(uw, two);
                var list:Array = ReinsuranceService.cessionsFor(uw, one);
                assertEquals(1, list.length);
                assertEquals("QS-2012", String(list[0].treaty_name));
                var summary:Object = ReinsuranceService.treatySummary(uw, treaty);
                assertEquals(2, int(summary.policies));
                assertEquals(35000, Number(summary.cededPremiumCents));
                assertEquals(15000000, Number(summary.cededLimitCents));
                assertEquals(0, int(ReinsuranceService.treatySummary(uw, quota("QS-EMPTY")).policies));
                assertThrows(function():void { ReinsuranceService.treatySummary(uw, 777); }, AppError.NOT_FOUND);
            });

            add("authorization: writes need reinsurance.manage, reads need policy.read", function():void {
                var billing:Context = TestSupport.ctxFor(db, Const.ROLE_BILLING);
                var signedOut:Context = new Context(db, null);
                var id:Number = quota();
                assertThrows(function():void { ReinsuranceService.createTreaty(billing, fields("X", "QuotaShare")); }, AppError.DENIED);
                assertThrows(function():void { ReinsuranceService.setTreatyActive(billing, id, false); }, AppError.DENIED);
                // every role holds policy.read, so the read check is shown with a context that has no session
                assertEquals(1, ReinsuranceService.treaties(billing).length);
                assertEquals(0, ReinsuranceService.cessionsFor(billing, 1).length);
                assertThrows(function():void { ReinsuranceService.treaties(signedOut); }, AppError.SESSION);
                assertThrows(function():void { ReinsuranceService.treatySummary(signedOut, id); }, AppError.SESSION);
                assertEquals(1, int(db.scalar("SELECT active FROM treaty WHERE id = :id", {id: id})));
                assertEquals(1, TestSupport.count(db, "treaty"));
            });
        }
    }
}
