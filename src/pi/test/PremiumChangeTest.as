package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /**
     * applyPremiumChange. Base data: policy premium 100001 split in three (33333, 33333, 33335) due 2012-03-15,
     * 2012-04-15, 2012-05-15, created by the real createInstallments. Today is 2012-03-15.
     */
    public class PremiumChangeTest extends TestCase {
        private var db:Database;
        private var hook:Context;
        private var billing:Context;
        private var policy:Number;
        private var ids:Array;

        override public function setUp():void {
            db = TestSupport.newDb();
            hook = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
            billing = TestSupport.ctxFor(db, Const.ROLE_BILLING);
            policy = BillingFixture.policy(db, 100001);
            ids = BillingService.createInstallments(hook, policy, 3);
        }

        override public function tearDown():void {
            db.close();
        }

        private function row(i:int):Object {
            return BillingFixture.invoiceRow(db, Number(ids[i]));
        }

        private function billedNet():Number {
            return Number(BillingService.balance(billing, policy).billedCents);
        }

        override public function register():void {
            add("a positive change creates one new Open invoice due today", function():void {
                BillingService.applyPremiumChange(hook, policy, 5000);
                assertEquals(4, TestSupport.count(db, "invoice"));
                var added:Object = db.one("SELECT * FROM invoice WHERE policy_id = :p ORDER BY id DESC", {p: policy});
                assertEquals(5000, Number(added.amount_cents));
                assertEquals("2012-03-15", String(added.due_date));
                assertEquals("Open", String(added.status));
                assertEquals(100001 + 5000, billedNet());
                assertEquals(1, TestSupport.auditCount(db, "billing.premium_up", "OK"));
            });

            add("a negative change with nothing paid voids the last invoice and trims the one before", function():void {
                // -50000: invoice 3 (33335) is wiped out -> Void, 16665 left; invoice 2 33333 - 16665 = 16668
                BillingService.applyPremiumChange(hook, policy, -50000);
                assertEquals("Void", String(row(2).status));
                assertEquals(16668, Number(row(1).amount_cents));
                assertEquals("Open", String(row(1).status));
                assertEquals(33333, Number(row(0).amount_cents));
                // billed 33333 + 16668 = 50001 = 100001 - 50000
                assertEquals(50001, billedNet());
                assertEquals(0, TestSupport.count(db, "payment"));
            });

            add("a reduction inside the last invoice keeps it Open with a smaller amount", function():void {
                // 33335 - 30000 = 3335
                BillingService.applyPremiumChange(hook, policy, -30000);
                assertEquals(3335, Number(row(2).amount_cents));
                assertEquals("Open", String(row(2).status));
                assertEquals(33333, Number(row(1).amount_cents));
            });

            add("an invoice that falls to its paid amount becomes Paid", function():void {
                // invoice 3 has 10000 paid of 33335; reducing 23335 leaves amount 10000 = paid
                BillingService.recordPayment(billing, Number(ids[2]), 10000, "Check", null, "2012-03-15");
                BillingService.applyPremiumChange(hook, policy, -23335);
                assertEquals(10000, Number(row(2).amount_cents));
                assertEquals(10000, Number(row(2).paid_cents));
                assertEquals("Paid", String(row(2).status));
                assertEquals(1, BillingFixture.countWhere(db, "payment", "kind = 'Payment'"));
                assertEquals(0, BillingFixture.countWhere(db, "payment", "kind = 'Refund'"));
            });

            add("a customer who has overpaid gets a Posted return-premium refund row", function():void {
                // invoice 1 is paid in full (33333). -70000: invoice 3 (33335) and 2 (33333) are voided, 3332 remains;
                // invoice 1 has nothing unpaid, so 3332 comes back as a refund: amount 33333 - 3332 = 30001, paid 30001
                BillingService.recordPayment(billing, Number(ids[0]), 33333, "ACH", null, "2012-03-15");
                BillingService.applyPremiumChange(hook, policy, -70000);
                assertEquals("Void", String(row(2).status));
                assertEquals("Void", String(row(1).status));
                assertEquals(30001, Number(row(0).amount_cents));
                assertEquals(30001, Number(row(0).paid_cents));
                assertEquals("Paid", String(row(0).status));
                var refund:Object = db.one("SELECT * FROM payment WHERE kind = 'Refund'");
                assertEquals(3332, Number(refund.amount_cents));
                assertEquals("return premium", String(refund.reference));
                assertEquals("Posted", String(refund.status));
                assertEquals(Number(ids[0]), Number(refund.invoice_id));
                // billed 30001 = 100001 - 70000; net paid 30001; nothing outstanding
                var bal:Object = BillingService.balance(billing, policy);
                assertEquals(30001, Number(bal.billedCents));
                assertEquals(30001, Number(bal.paidCents));
                assertEquals(0, Number(bal.outstandingCents));
            });

            add("a paid-in-full policy cancelled for the whole premium voids everything and refunds all of it", function():void {
                BillingService.recordPayment(billing, Number(ids[0]), 33333, "ACH", null, "2012-03-15");
                BillingService.recordPayment(billing, Number(ids[1]), 33333, "ACH", null, "2012-03-15");
                BillingService.recordPayment(billing, Number(ids[2]), 33335, "ACH", null, "2012-03-15");
                BillingService.applyPremiumChange(hook, policy, -100001);
                assertEquals(0, BillingFixture.countWhere(db, "invoice", "status <> 'Void'"));
                assertEquals(1, BillingFixture.countWhere(db, "payment", "kind = 'Refund' AND amount_cents = 100001"));
                assertEquals(0, billedNet());
            });

            add("zero change is a no-op and invalid input is refused", function():void {
                BillingService.applyPremiumChange(hook, policy, 0);
                assertEquals(3, TestSupport.count(db, "invoice"));
                assertEquals(0, TestSupport.auditCount(db, "billing.premium_up", "OK"));
                assertThrows(function():void { BillingService.applyPremiumChange(hook, policy, 10.5); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.applyPremiumChange(hook, policy, NaN); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.applyPremiumChange(hook, 4444, 100); }, AppError.NOT_FOUND);
            });

            add("a failed reduction restores every invoice and writes no refund", function():void {
                BillingService.recordPayment(billing, Number(ids[0]), 33333, "ACH", null, "2012-03-15");
                // the invoice updates happen first, the refund insert fails last
                db.failOnSql = "INSERT INTO payment";
                assertThrows(function():void { BillingService.applyPremiumChange(hook, policy, -70000); }, AppError.DB);
                assertEquals("Open", String(row(2).status));
                assertEquals("Open", String(row(1).status));
                assertEquals(33335, Number(row(2).amount_cents));
                assertEquals(33333, Number(row(0).amount_cents));
                assertEquals(33333, Number(row(0).paid_cents));
                assertEquals(0, BillingFixture.countWhere(db, "payment", "kind = 'Refund'"));
                assertEquals(0, TestSupport.auditCount(db, "billing.premium_down", "OK"));
            });

            add("a failed increase leaves no extra invoice", function():void {
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { BillingService.applyPremiumChange(hook, policy, 700); }, AppError.DB);
                assertEquals(3, TestSupport.count(db, "invoice"));
            });
        }
    }
}
