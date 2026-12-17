package pi.test {
    import pi.core.AppError;
    import pi.core.Clock;
    import pi.core.Const;
    import pi.core.DateUtil;
    import pi.core.Ref;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;
    import pi.service.PolicyService;
    import pi.service.RatingService;
    import pi.service.UnderwritingService;

    /**
     * Bind, endorse, cancel, reinstate, renew and the three scheduled HOOKs. Today is 2012-03-15 (a leap year).
     * The house is Frame/Asphalt/1990/X/5, so DWELLING premium at term 12 = limit x 4/1000 x 1.1:
     * 30,000,000 gives 132,000; 40,000,000 gives 176,000; 20,000,000 gives 88,000; 150,000,000 gives 660,000.
     * A term from 2012-03-15 to 2013-03-15 has 365 days; one from 2012-01-01 to 2013-01-01 has 366.
     */
    public class PolicyLifecycleTest extends TestCase {
        private var db:Database;
        private var admin:Context;
        private var csr:Context;
        private var manager:Context;
        private var reader:Context;
        private var prop:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            RatingService.seedDefaults(db);
            admin = TestSupport.adminCtx(db);
            csr = TestSupport.ctxFor(db, Const.ROLE_CSR);
            manager = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
            reader = TestSupport.ctxFor(db, Const.ROLE_READONLY);
            var now:String = DateUtil.stamp();
            var cid:Number = db.insert("INSERT INTO customer (ref, cust_type, first_name, last_name, address1, city, state, zip, created_at, updated_at) " +
                "VALUES (:ref, 'Individual', 'Ada', 'Lovelace', '1 Test Way', 'Austin', 'TX', '73301', :t, :t2)",
                {ref: Ref.next(db, Ref.CUSTOMER), t: now, t2: now});
            prop = db.insert("INSERT INTO property (customer_id, address1, city, state, zip, construction, roof_type, year_built, sq_ft, replacement_cents, created_at, updated_at) " +
                "VALUES (:cid, '1 Test Way', 'Austin', 'TX', '73301', 'Frame', 'Asphalt', 1990, 1800, 30000000, :t, :t2)",
                {cid: cid, t: now, t2: now});
        }

        override public function tearDown():void {
            db.close();
            Clock.clear();
        }

        private function dwelling(limitCents:Number):Array {
            return [{code: Const.COV_DWELLING, limitCents: limitCents, deductibleCents: 100000}];
        }

        private function quote(effective:String, limitCents:Number = 30000000):Number {
            return PolicyService.createQuote(admin, prop, effective, 12, dwelling(limitCents), "AG07");
        }

        private function bound(effective:String, installments:int):Number {
            var id:Number = quote(effective);
            PolicyService.bind(admin, id, installments);
            return id;
        }

        private function statusOf(id:Number):String {
            return String(db.scalar("SELECT status FROM policy WHERE id = :id", {id: id}));
        }

        private function field(id:Number, column:String):* {
            return db.scalar("SELECT " + column + " FROM policy WHERE id = :id", {id: id});
        }

        private function billed(id:Number):Number {
            return Number(BillingService.balance(admin, id).billedCents);
        }

        private function rows(table:String, id:Number):int {
            return BillingFixture.countWhere(db, table, "policy_id = " + id);
        }

        /** Direct-SQL Active policy expiring on the given date, with its coverage row, for renewal tests. */
        private function expiring(effective:String, status:String = "Active"):Number {
            var id:Number = BillingFixture.policy(db, 132000, effective, "AG07", status);
            db.exec("INSERT INTO coverage (policy_id, code, limit_cents, deductible_cents, premium_cents) VALUES (:id, 'DWELLING', 30000000, 100000, 132000)", {id: id});
            return id;
        }

        override public function register():void {
            add("bind on the effective date makes the policy Active and creates installments, commission and cession", function():void {
                BillingFixture.treaty(db, "QS1", "QuotaShare", 2500, 0, 0, "2012-01-01", "2012-12-31");
                var id:Number = quote("2012-03-15");
                PolicyService.bind(admin, id, 4);
                assertEquals("Active", statusOf(id));
                // 132,000 / 4 = 33,000 each, due at effective date + 0, 1, 2, 3 months
                assertEquals(4, rows("invoice", id));
                assertEquals("2012-06-15", String(db.scalar("SELECT due_date FROM invoice WHERE policy_id = :id AND installment_no = 4", {id: id})));
                assertEquals(132000, billed(id));
                // commission = round(132,000 x 1200 / 10,000) = 15,840
                assertEquals(15840, Number(db.scalar("SELECT amount_cents FROM commission WHERE policy_id = :id", {id: id})));
                // quota share 2500 bp of 132,000 = 33,000 ceded premium
                assertEquals(33000, Number(db.scalar("SELECT ceded_premium_cents FROM cession WHERE policy_id = :id", {id: id})));
                assertEquals("Active, 4 installments", String(db.scalar("SELECT detail FROM audit_log WHERE action = 'policy.bind'")));
            });

            add("bind with a later effective date leaves the policy Bound until activateDue runs", function():void {
                var id:Number = bound("2012-04-01", 1);
                assertEquals("Bound", statusOf(id));
                assertEquals(0, PolicyService.activateDue(admin));
                assertEquals("Bound", statusOf(id));
                Clock.setFixedIso("2012-04-01", "12:00:00");
                assertEquals(1, PolicyService.activateDue(admin));
                assertEquals("Active", statusOf(id));
            });

            add("installments split with the remainder on the last invoice, and 1 and 12 are both accepted", function():void {
                // 132,000 / 7 = 18,857.14: six invoices of 18,857 (113,142) and a last one of 18,858
                var seven:Number = bound("2012-03-15", 7);
                assertEquals(18858, Number(db.scalar("SELECT amount_cents FROM invoice WHERE policy_id = :id AND installment_no = 7", {id: seven})));
                assertEquals(132000, billed(seven));
                assertEquals(12, rows("invoice", bound("2012-03-15", 12)));
                assertEquals(1, rows("invoice", bound("2012-03-15", 1)));
            });

            add("bind refuses 0 and 13 installments, a missing policy, and a policy that is not a Quote", function():void {
                var id:Number = quote("2012-03-15");
                assertThrows(function():void { PolicyService.bind(admin, id, 0); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.bind(admin, id, 13); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.bind(admin, 999, 1); }, AppError.NOT_FOUND);
                PolicyService.bind(admin, id, 1);
                assertThrows(function():void { PolicyService.bind(admin, id, 1); }, AppError.STATE);
                assertEquals(1, rows("invoice", id));
            });

            add("bind is denied to a CSR and the denial is audited", function():void {
                var id:Number = quote("2012-03-15");
                assertThrows(function():void { PolicyService.bind(csr, id, 1); }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals("Quote", statusOf(id));
            });

            add("a failure in the commission step rolls bind back completely and a retry succeeds", function():void {
                var id:Number = quote("2012-03-15");
                db.failOnSql = "INSERT INTO commission";
                assertThrows(function():void { PolicyService.bind(admin, id, 4); }, AppError.DB);
                assertEquals("Quote", statusOf(id));
                assertEquals(0, rows("invoice", id));
                assertEquals(0, TestSupport.auditCount(db, "policy.bind", "OK"));
                assertEquals(0, TestSupport.auditCount(db, "billing.installments", "OK"));
                PolicyService.bind(admin, id, 4);
                assertEquals(4, rows("invoice", id));
            });

            add("a high-TIV quote is referred, cannot bind while Referred, and binds after another user approves", function():void {
                // 150,000,000 TIV is above the 100,000,000 limit; premium 660,000, commission 79,200
                var id:Number = quote("2012-03-15", 150000000);
                assertThrows(function():void { PolicyService.bind(admin, id, 1); }, AppError.STATE);
                assertEquals("Referred", PolicyService.submit(csr, id));
                assertThrows(function():void { PolicyService.bind(admin, id, 1); }, AppError.STATE);
                UnderwritingService.decide(manager, Number(db.scalar("SELECT id FROM referral WHERE policy_id = :id", {id: id})), true, "Reviewed");
                assertEquals("Quote", statusOf(id));
                PolicyService.bind(admin, id, 1);
                assertEquals("Active", statusOf(id));
                assertEquals(79200, Number(db.scalar("SELECT amount_cents FROM commission WHERE policy_id = :id", {id: id})));
            });

            add("a declined referral leaves a Declined policy that cannot be bound", function():void {
                var id:Number = quote("2012-03-15", 150000000);
                PolicyService.submit(csr, id);
                UnderwritingService.decide(manager, Number(db.scalar("SELECT id FROM referral WHERE policy_id = :id", {id: id})), false, "Too large");
                assertEquals("Declined", statusOf(id));
                assertThrows(function():void { PolicyService.bind(admin, id, 1); }, AppError.STATE);
            });

            add("an active moratorium blocks bind until it is switched off", function():void {
                var id:Number = quote("2012-03-15");
                var mid:Number = db.insert("INSERT INTO moratorium (state, zip_prefix, peril, start_date, end_date, active) VALUES ('TX', '733', 'Wind', '2012-01-01', '2012-12-31', 1)");
                assertThrows(function():void { PolicyService.bind(admin, id, 1); }, AppError.STATE);
                assertEquals(0, rows("invoice", id));
                UnderwritingService.setMoratoriumActive(admin, mid, false);
                PolicyService.bind(admin, id, 1);
                assertEquals("Active", statusOf(id));
            });

            add("endorse up bills the pro-rata difference as a new invoice and keeps premium equal to the billed total", function():void {
                var id:Number = bound("2012-03-15", 4);
                // 2012-09-15 to 2013-03-15 is 181 of 365 days; (176,000 - 132,000) x 181 / 365 = 21,819.18 -> 21,819
                PolicyService.endorse(csr, id, dwelling(40000000), "2012-09-15");
                assertEquals(153819, Number(field(id, "premium_cents")));
                assertEquals(1, Number(field(id, "endorsement_no")));
                assertEquals(5, rows("invoice", id));
                assertEquals(153819, billed(id));
                assertEquals(176000, Number(PolicyService.coverages(csr, id)[0].premium_cents));
                assertEquals(40000000, Number(field(id, "tiv_cents")));
                assertEquals(1, TestSupport.auditCount(db, "policy.endorse", "OK"));
                assertEquals(1, TestSupport.auditCount(db, "billing.premium_up", "OK"));
            });

            add("endorse down reduces the billed total by the pro-rata amount", function():void {
                var id:Number = bound("2012-03-15", 4);
                // (88,000 - 132,000) x 181 / 365 = -21,819.18, which rounds to -21,819
                PolicyService.endorse(csr, id, dwelling(20000000), "2012-09-15");
                assertEquals(110181, Number(field(id, "premium_cents")));
                assertEquals(110181, billed(id));
            });

            add("endorse on the first day charges the whole difference and on the last day one day of it", function():void {
                var first:Number = bound("2012-03-15", 1);
                PolicyService.endorse(csr, first, dwelling(40000000), "2012-03-15");
                assertEquals(176000, Number(field(first, "premium_cents")));
                // 44,000 x 1 / 365 = 120.55 -> 121
                var last:Number = bound("2012-03-15", 1);
                PolicyService.endorse(csr, last, dwelling(40000000), "2013-03-14");
                assertEquals(132121, Number(field(last, "premium_cents")));
            });

            add("endorse with identical coverages changes nothing billed but still counts as an endorsement", function():void {
                var id:Number = bound("2012-03-15", 2);
                PolicyService.endorse(csr, id, dwelling(30000000), "2012-06-01");
                assertEquals(132000, Number(field(id, "premium_cents")));
                assertEquals(2, rows("invoice", id));
                assertEquals(1, Number(field(id, "endorsement_no")));
            });

            add("endorse refuses dates outside the term, bad coverages, a Quote, and a read-only role", function():void {
                var id:Number = bound("2012-03-15", 1);
                assertThrows(function():void { PolicyService.endorse(csr, id, dwelling(40000000), "2012-03-14"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.endorse(csr, id, dwelling(40000000), "2013-03-15"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.endorse(csr, id, dwelling(40000000), "not-a-date"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.endorse(csr, id, [], "2012-06-01"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.endorse(reader, id, dwelling(40000000), "2012-06-01"); }, AppError.DENIED);
                assertThrows(function():void { PolicyService.endorse(csr, quote("2012-03-15"), dwelling(40000000), "2012-06-01"); }, AppError.STATE);
                assertEquals(0, Number(field(id, "endorsement_no")));
            });

            add("a failure after the coverages were rewritten rolls the endorsement back", function():void {
                var id:Number = bound("2012-03-15", 1);
                db.failOnSql = "UPDATE policy SET endorsement_no";
                assertThrows(function():void { PolicyService.endorse(csr, id, dwelling(40000000), "2012-09-15"); }, AppError.DB);
                assertEquals(132000, Number(PolicyService.coverages(csr, id)[0].premium_cents));
                assertEquals(30000000, Number(PolicyService.coverages(csr, id)[0].limit_cents));
                assertEquals(132000, Number(field(id, "premium_cents")));
                assertEquals(1, rows("invoice", id));
                assertEquals(0, TestSupport.auditCount(db, "policy.endorse", "OK"));
            });

            add("cancel refunds pro rata, voids billing, reverses commission and removes the cession", function():void {
                BillingFixture.treaty(db, "QS1", "QuotaShare", 2500, 0, 0, "2012-01-01", "2012-12-31");
                var id:Number = bound("2012-03-15", 4);
                // 132,000 x 181 / 365 = 65,457.53 -> 65,458 refunded: the latest 33,000 invoice is voided and the one
                // before it is reduced to 33,000 - 32,458 = 542, so billed = 33,000 + 33,000 + 542 = 66,542
                PolicyService.cancel(csr, id, "2012-09-15", "Insured request");
                assertEquals("Cancelled", statusOf(id));
                assertEquals("2012-09-15", String(field(id, "cancel_date")));
                assertEquals("Insured request", String(field(id, "cancel_reason")));
                assertEquals(66542, billed(id));
                assertEquals("Reversed", String(db.scalar("SELECT status FROM commission WHERE policy_id = :id", {id: id})));
                assertEquals(0, rows("cession", id));
                assertEquals(1, TestSupport.auditCount(db, "policy.cancel", "OK"));
            });

            add("cancel on the effective date is a flat cancellation that refunds the whole premium", function():void {
                var id:Number = bound("2012-03-15", 4);
                PolicyService.cancel(csr, id, "2012-03-15", "Sold the house");
                assertEquals(0, billed(id));
            });

            add("cancel refuses a missing reason, dates outside the term, and a policy that is not Active or Bound", function():void {
                var id:Number = bound("2012-03-15", 1);
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-06-01", "  "); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-06-01", "bad\u0007reason"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-03-14", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.cancel(csr, id, "2013-03-15", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-13-01", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { PolicyService.cancel(reader, id, "2012-06-01", "x"); }, AppError.DENIED);
                assertThrows(function():void { PolicyService.cancel(csr, quote("2012-03-15"), "2012-06-01", "x"); }, AppError.STATE);
                PolicyService.cancel(csr, id, "2012-06-01", "x");
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-06-01", "x"); }, AppError.STATE);
            });

            add("a failure while reversing the commission rolls the cancellation back", function():void {
                var id:Number = bound("2012-03-15", 4);
                db.failOnSql = "UPDATE commission SET status = 'Reversed'";
                assertThrows(function():void { PolicyService.cancel(csr, id, "2012-09-15", "Insured request"); }, AppError.DB);
                assertEquals("Active", statusOf(id));
                assertNull(field(id, "cancel_date"));
                assertEquals(0, BillingFixture.countWhere(db, "invoice", "policy_id = " + id + " AND status = 'Void'"));
                assertEquals(132000, billed(id));
                assertEquals(0, TestSupport.auditCount(db, "policy.cancel", "OK"));
            });

            add("reinstate re-bills the refunded amount, restores Active and accrues a new commission", function():void {
                // term 2012-01-01 to 2013-01-01 is 366 days; cancel on 2012-02-14 leaves 322; 132,000 x 322 / 366 = 116,131.15 -> 116,131
                var id:Number = bound("2012-01-01", 1);
                PolicyService.cancel(csr, id, "2012-02-14", "Insured request");
                assertEquals(15869, billed(id));
                // 2012-02-14 to 2012-03-15 is exactly 30 days, the last day inside the window
                PolicyService.reinstate(admin, id);
                assertEquals("Active", statusOf(id));
                assertNull(field(id, "cancel_date"));
                assertEquals(132000, billed(id));
                assertEquals(2, rows("commission", id));
                assertEquals(1, BillingFixture.countWhere(db, "commission", "policy_id = " + id + " AND status = 'Earned'"));
                assertEquals(1, TestSupport.auditCount(db, "policy.reinstate", "OK"));
            });

            add("reinstate is refused after 31 days, after expiration, for a policy that is not Cancelled, and for a CSR", function():void {
                var late:Number = bound("2012-01-01", 1);
                PolicyService.cancel(csr, late, "2012-02-13", "x");
                assertThrows(function():void { PolicyService.reinstate(admin, late); }, AppError.STATE);
                assertEquals("Cancelled", statusOf(late));
                var ended:Number = bound("2012-01-01", 1);
                PolicyService.cancel(csr, ended, "2012-02-14", "x");
                db.exec("UPDATE policy SET expiration_date = '2012-03-01' WHERE id = :id", {id: ended});
                assertThrows(function():void { PolicyService.reinstate(admin, ended); }, AppError.STATE);
                assertThrows(function():void { PolicyService.reinstate(csr, ended); }, AppError.DENIED);
                assertThrows(function():void { PolicyService.reinstate(admin, bound("2012-03-15", 1)); }, AppError.STATE);
            });

            add("a failure while re-accruing commission rolls the reinstatement back", function():void {
                var id:Number = bound("2012-01-01", 1);
                PolicyService.cancel(csr, id, "2012-02-14", "x");
                db.failOnSql = "INSERT INTO commission";
                assertThrows(function():void { PolicyService.reinstate(admin, id); }, AppError.DB);
                assertEquals("Cancelled", statusOf(id));
                assertEquals(15869, billed(id));
                assertEquals(1, rows("commission", id));
                assertEquals(0, TestSupport.auditCount(db, "policy.reinstate", "OK"));
            });

            add("renew creates a linked renewal Quote with the same coverages, once only", function():void {
                var id:Number = expiring("2011-04-01");
                var renewal:Number = PolicyService.renew(csr, id);
                var row:Object = PolicyService.get(csr, renewal);
                assertEquals("Quote", String(row.status));
                assertEquals(id, Number(row.renewal_of));
                assertEquals("2012-04-01", String(row.effective_date));
                assertEquals("2013-04-01", String(row.expiration_date));
                assertEquals(132000, Number(row.premium_cents));
                assertEquals(1, TestSupport.auditCount(db, "policy.renew", "OK"));
                assertThrows(function():void { PolicyService.renew(csr, id); }, AppError.CONFLICT);
            });

            add("renew allows exactly 60 days before expiration and refuses 61, a Quote, and a read-only role", function():void {
                // 2012-03-15 + 60 days = 2012-05-14
                PolicyService.renew(csr, expiring("2011-05-14"));
                var tooEarly:Number = expiring("2011-05-15");
                assertThrows(function():void { PolicyService.renew(csr, tooEarly); }, AppError.STATE);
                assertThrows(function():void { PolicyService.renew(reader, tooEarly); }, AppError.DENIED);
                assertThrows(function():void { PolicyService.renew(csr, quote("2012-03-15")); }, AppError.STATE);
            });

            add("binding the renewal marks the original Renewed", function():void {
                var id:Number = expiring("2011-04-01");
                var renewal:Number = PolicyService.renew(csr, id);
                PolicyService.bind(admin, renewal, 1);
                assertEquals("Bound", statusOf(renewal));
                assertEquals("Renewed", statusOf(id));
            });

            add("a failure while writing the renewal's coverages leaves no renewal behind", function():void {
                var id:Number = expiring("2011-04-01");
                db.failOnSql = "INSERT INTO coverage";
                assertThrows(function():void { PolicyService.renew(csr, id); }, AppError.DB);
                assertEquals(1, TestSupport.count(db, "policy"));
                assertEquals(0, TestSupport.auditCount(db, "policy.renew", "OK"));
            });

            add("renewDue renews only policies inside the window, once, and logs a policy it must skip", function():void {
                var inside:Number = expiring("2011-04-01");
                expiring("2012-03-15");
                var broken:Number = BillingFixture.policy(db, 132000, "2011-04-02");
                assertEquals(1, PolicyService.renewDue(admin));
                assertEquals(1, BillingFixture.countWhere(db, "policy", "renewal_of = " + inside));
                assertEquals(0, BillingFixture.countWhere(db, "policy", "renewal_of = " + broken));
                assertEquals(1, BillingFixture.countWhere(db, "error_log", "source = 'PolicyService.renewDue'"));
                assertEquals(0, PolicyService.renewDue(admin));
            });

            add("a HOOK called inside a caller's transaction lets the failure propagate instead of logging it", function():void {
                BillingFixture.policy(db, 132000, "2011-04-02");
                assertThrows(function():void {
                    db.tx(function():void { PolicyService.renewDue(admin); });
                }, AppError.VALIDATION);
                assertEquals(0, BillingFixture.countWhere(db, "error_log", "source = 'PolicyService.renewDue'"));
            });

            add("expireDue expires only Active policies whose expiration date is before today", function():void {
                var past:Number = BillingFixture.policy(db, 100, "2011-03-14");
                var endsToday:Number = BillingFixture.policy(db, 100, "2011-03-15");
                var cancelled:Number = BillingFixture.policy(db, 100, "2011-03-14", "AG07", "Cancelled");
                assertEquals(1, PolicyService.expireDue(admin));
                assertEquals("Expired", statusOf(past));
                assertEquals("Active", statusOf(endsToday));
                assertEquals("Cancelled", statusOf(cancelled));
                assertEquals(1, TestSupport.auditCount(db, "policy.expire", "OK"));
            });

            add("activateDue activates Bound policies whose effective date has arrived", function():void {
                var due:Number = BillingFixture.policy(db, 100, "2012-03-15", "AG07", "Bound");
                var later:Number = BillingFixture.policy(db, 100, "2012-03-16", "AG07", "Bound");
                assertEquals(1, PolicyService.activateDue(admin));
                assertEquals("Active", statusOf(due));
                assertEquals("Bound", statusOf(later));
                assertEquals(1, TestSupport.auditCount(db, "policy.activate", "OK"));
            });
        }
    }
}
