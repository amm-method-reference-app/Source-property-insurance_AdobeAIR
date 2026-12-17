package pi.test {
    import pi.core.AppError;
    import pi.core.Config;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /** createInstallments: exact splitting, monthly due dates, numbering, limits and rollback. Today is 2012-03-15. */
    public class InstallmentTest extends TestCase {
        private var db:Database;
        private var ctx:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            ctx = TestSupport.ctxFor(db, Const.ROLE_UNDERWRITER);
        }

        override public function tearDown():void {
            db.close();
        }

        private function amounts(policyId:Number):Array {
            var rows:Array = db.query("SELECT amount_cents FROM invoice WHERE policy_id = :p ORDER BY installment_no", {p: policyId});
            var out:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                out.push(Number(rows[i].amount_cents));
            }
            return out;
        }

        private function dueDates(policyId:Number):Array {
            var rows:Array = db.query("SELECT due_date FROM invoice WHERE policy_id = :p ORDER BY installment_no", {p: policyId});
            var out:Array = [];
            for (var i:int = 0; i < rows.length; i++) {
                out.push(String(rows[i].due_date));
            }
            return out;
        }

        override public function register():void {
            add("a premium not divisible by 3 gives the remainder to the last installment", function():void {
                // 100001 / 3 = 33333.67 -> base 33333; last = 100001 - 2 x 33333 = 33335; sum 33333 + 33333 + 33335 = 100001
                var policy:Number = BillingFixture.policy(db, 100001);
                var ids:Array = BillingService.createInstallments(ctx, policy, 3);
                assertEquals(3, ids.length);
                assertEquals("33333,33333,33335", amounts(policy).join(","));
                assertEquals(100001, Number(db.scalar("SELECT SUM(amount_cents) FROM invoice WHERE policy_id = :p", {p: policy})));
            });

            add("twelve installments of 100000: eleven of 8333 and a last of 8337", function():void {
                // 100000 / 12 = 8333.33 -> 8333; last = 100000 - 11 x 8333 = 100000 - 91663 = 8337
                var policy:Number = BillingFixture.policy(db, 100000);
                BillingService.createInstallments(ctx, policy, 12);
                var parts:Array = amounts(policy);
                assertEquals(12, parts.length);
                assertEquals(8333, parts[0]);
                assertEquals(8333, parts[10]);
                assertEquals(8337, parts[11]);
            });

            add("an exact division gives equal installments", function():void {
                // 120000 / 4 = 30000 each
                var policy:Number = BillingFixture.policy(db, 120000);
                BillingService.createInstallments(ctx, policy, 4);
                assertEquals("30000,30000,30000,30000", amounts(policy).join(","));
            });

            add("one installment is the whole premium due on the effective date", function():void {
                var policy:Number = BillingFixture.policy(db, 77777);
                BillingService.createInstallments(ctx, policy, 1);
                assertEquals("77777", amounts(policy).join(","));
                assertEquals("2012-03-15", dueDates(policy).join(","));
            });

            add("due dates are monthly from the effective date without day drift", function():void {
                // 2012-01-31 + 0, 1, 2 months = 01-31, 02-29 (leap year, clamped), 03-31 (not 03-29)
                var policy:Number = BillingFixture.policy(db, 100001, "2012-01-31");
                BillingService.createInstallments(ctx, policy, 3);
                assertEquals("2012-01-31,2012-02-29,2012-03-31", dueDates(policy).join(","));
            });

            add("invoices carry numbers, customer, sequence and open status", function():void {
                var policy:Number = BillingFixture.policy(db, 100001);
                var ids:Array = BillingService.createInstallments(ctx, policy, 3);
                var rows:Array = db.query("SELECT * FROM invoice WHERE policy_id = :p ORDER BY id", {p: policy});
                assertEquals("INV-000001", String(rows[0].invoice_no));
                assertEquals("INV-000003", String(rows[2].invoice_no));
                assertEquals(Number(ids[1]), Number(rows[1].id));
                assertEquals(2, int(rows[1].installment_no));
                assertEquals(3, int(rows[1].installments_total));
                assertEquals(BillingFixture.customerOf(db, policy), Number(rows[1].customer_id));
                assertEquals("Open", String(rows[1].status));
                assertEquals(0, Number(rows[1].paid_cents));
                assertEquals(1, TestSupport.auditCount(db, "billing.installments", "OK"));
            });

            add("the installment count is limited to 1..MAX_INSTALLMENTS", function():void {
                var policy:Number = BillingFixture.policy(db, 100000);
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, 0); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, -2); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, 13); }, AppError.VALIDATION);
                Config.set(db, Config.MAX_INSTALLMENTS, "4");
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, 5); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "invoice"));
                BillingService.createInstallments(ctx, policy, 4);
                assertEquals(4, TestSupport.count(db, "invoice"));
            });

            add("a policy that already has invoices is refused with CONFLICT", function():void {
                var policy:Number = BillingFixture.policy(db, 100000);
                BillingService.createInstallments(ctx, policy, 2);
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, 2); }, AppError.CONFLICT);
                assertEquals(2, TestSupport.count(db, "invoice"));
            });

            add("unknown policy is NOT_FOUND and a premium smaller than the count is refused", function():void {
                assertThrows(function():void { BillingService.createInstallments(ctx, 5555, 2); }, AppError.NOT_FOUND);
                var tiny:Number = BillingFixture.policy(db, 2);
                assertThrows(function():void { BillingService.createInstallments(ctx, tiny, 3); }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "invoice"));
            });

            add("a failure after the invoices are written leaves no invoices and gives the numbers back", function():void {
                var policy:Number = BillingFixture.policy(db, 100001);
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { BillingService.createInstallments(ctx, policy, 3); }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "invoice"));
                assertEquals(0, BillingFixture.countWhere(db, "counter", "name = 'INV'"));
                BillingService.createInstallments(ctx, policy, 3);
                assertEquals("INV-000001", String(db.scalar("SELECT MIN(invoice_no) FROM invoice")));
            });
        }
    }
}
