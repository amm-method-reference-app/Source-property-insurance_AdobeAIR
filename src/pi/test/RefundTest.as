package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /**
     * Refund request, four-eyes approval and rejection. The default REFUND_APPROVAL_CENTS is 100000 (1,000.00), so
     * 99999 is posted at once and exactly 100000 waits for approval. The base invoice is 300000 fully paid, due in the future.
     */
    public class RefundTest extends TestCase {
        private var db:Database;
        private var billing:Context;
        private var manager:Context;
        private var admin:Context;
        private var inv:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            billing = TestSupport.ctxFor(db, Const.ROLE_BILLING);
            manager = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
            admin = TestSupport.ctxFor(db, Const.ROLE_ADMIN);
            var policy:Number = BillingFixture.policy(db, 300000);
            inv = BillingFixture.invoice(db, policy, 300000, "2012-04-15", 300000, "Paid");
        }

        override public function tearDown():void {
            db.close();
        }

        private function paidOf(id:Number):Number {
            return Number(BillingFixture.invoiceRow(db, id).paid_cents);
        }

        private function statusOf(id:Number):String {
            return String(BillingFixture.invoiceRow(db, id).status);
        }

        override public function register():void {
            add("a refund one cent below the threshold is posted and applied at once", function():void {
                // 300000 paid - 99999 refunded = 200001 paid, which is less than the 300000 billed: Partial
                var id:Number = BillingService.requestRefund(billing, inv, 99999, "Check", "Duplicate payment");
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("Posted", String(row.status));
                assertEquals("Refund", String(row.kind));
                assertEquals("Duplicate payment", String(row.reference));
                assertEquals(200001, paidOf(inv));
                assertEquals("Partial", statusOf(inv));
                assertEquals(1, TestSupport.auditCount(db, "refund.post", "OK"));
            });

            add("a refund of exactly the threshold waits for approval and moves no money", function():void {
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "ACH", "Policy rewritten");
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("PendingApproval", String(row.status));
                assertEquals(300000, paidOf(inv));
                assertEquals("Paid", statusOf(inv));
                assertEquals(1, TestSupport.auditCount(db, "refund.request", "OK"));
            });

            add("approval by a different user applies the refund", function():void {
                // 300000 - 100000 = 200000 paid, Partial
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "ACH", "Policy rewritten");
                BillingService.approveRefund(manager, id);
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("Posted", String(row.status));
                assertEquals("t_manager", String(row.approved_by));
                assertEquals(200000, paidOf(inv));
                assertEquals("Partial", statusOf(inv));
                assertEquals(1, TestSupport.auditCount(db, "refund.approve", "OK"));
            });

            add("the requester cannot approve or reject their own refund (four-eyes)", function():void {
                var id:Number = BillingService.requestRefund(admin, inv, 150000, "Check", "Overbilled");
                assertThrows(function():void { BillingService.approveRefund(admin, id); }, AppError.DENIED);
                assertThrows(function():void { BillingService.rejectRefund(admin, id, "no"); }, AppError.DENIED);
                assertEquals("PendingApproval", String(db.scalar("SELECT status FROM payment WHERE id = :id", {id: id})));
                assertEquals(300000, paidOf(inv));
                assertEquals(1, TestSupport.auditCount(db, "refund.approve", "DENIED"));
                assertEquals(1, TestSupport.auditCount(db, "refund.reject", "DENIED"));
                var second:Context = TestSupport.ctxFor(db, Const.ROLE_ADMIN, "admin_two");
                BillingService.approveRefund(second, id);
                assertEquals(150000, paidOf(inv));
            });

            add("rejecting leaves the invoice alone and a decided refund cannot be decided again", function():void {
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "Check", "Customer asked");
                BillingService.rejectRefund(manager, id, "Not supported by documents");
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("Rejected", String(row.status));
                assertEquals(300000, paidOf(inv));
                assertEquals(1, TestSupport.auditCount(db, "refund.reject", "OK"));
                assertThrows(function():void { BillingService.approveRefund(manager, id); }, AppError.STATE);
                assertThrows(function():void { BillingService.rejectRefund(manager, id, "again"); }, AppError.STATE);
            });

            add("rejectRefund needs a reason", function():void {
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "Check", "Customer asked");
                assertThrows(function():void { BillingService.rejectRefund(manager, id, ""); }, AppError.VALIDATION);
                assertEquals("PendingApproval", String(db.scalar("SELECT status FROM payment WHERE id = :id", {id: id})));
            });

            add("a refund larger than the paid amount is refused", function():void {
                assertThrows(function():void {
                    BillingService.requestRefund(billing, inv, 300001, "Check", "Too much");
                }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "payment"));
                // the full paid amount is allowed (pending, since it is above the threshold)
                BillingService.requestRefund(billing, inv, 300000, "Check", "All of it");
                assertEquals(1, TestSupport.count(db, "payment"));
            });

            add("pending refunds count against what can still be refunded", function():void {
                // paid 300000; 100000 pending leaves 200000 refundable
                BillingService.requestRefund(billing, inv, 100000, "Check", "First");
                assertThrows(function():void {
                    BillingService.requestRefund(billing, inv, 200001, "Check", "Second");
                }, AppError.VALIDATION);
                var second:Number = BillingService.requestRefund(billing, inv, 200000, "Check", "Second");
                assertEquals(2, TestSupport.count(db, "payment"));
                // approving both brings paid to 300000 - 100000 - 200000 = 0, so the invoice is Open again
                BillingService.approveRefund(manager, second);
                assertEquals(100000, paidOf(inv));
                BillingService.approveRefund(manager, Number(db.scalar("SELECT id FROM payment WHERE reference = 'First'")));
                assertEquals(0, paidOf(inv));
                assertEquals("Open", statusOf(inv));
            });

            add("refunding a paid invoice after its due date makes it Overdue", function():void {
                var policy:Number = BillingFixture.policy(db, 100000);
                var late:Number = BillingFixture.invoice(db, policy, 100000, "2012-03-01", 100000, "Paid");
                BillingService.requestRefund(billing, late, 50000, "Check", "Partial credit");
                assertEquals(50000, paidOf(late));
                assertEquals("Overdue", statusOf(late));
            });

            add("refund input is validated", function():void {
                assertThrows(function():void { BillingService.requestRefund(billing, inv, 0, "Check", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.requestRefund(billing, inv, -1, "Check", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.requestRefund(billing, inv, 10.5, "Check", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.requestRefund(billing, inv, 100, "Barter", "x"); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.requestRefund(billing, inv, 100, "Check", "   "); }, AppError.VALIDATION);
                assertThrows(function():void { BillingService.requestRefund(billing, 9999, 100, "Check", "x"); }, AppError.NOT_FOUND);
                var voided:Number = BillingFixture.invoice(db, BillingFixture.policy(db, 1000), 1000, "2012-04-15", 0, "Void");
                assertThrows(function():void { BillingService.requestRefund(billing, voided, 100, "Check", "x"); }, AppError.STATE);
                assertEquals(0, TestSupport.count(db, "payment"));
            });

            add("only refund rows can be decided and unknown ids are NOT_FOUND", function():void {
                var invoiceTwo:Number = BillingFixture.invoice(db, BillingFixture.policy(db, 1000), 1000, "2012-04-15");
                var pay:Number = BillingService.recordPayment(billing, invoiceTwo, 500, "Cash", null, "2012-03-15");
                assertThrows(function():void { BillingService.approveRefund(manager, pay); }, AppError.NOT_FOUND);
                assertThrows(function():void { BillingService.approveRefund(manager, 31337); }, AppError.NOT_FOUND);
            });

            add("authorization: billing cannot approve, manager and read-only cannot request", function():void {
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "Check", "Customer asked");
                assertThrows(function():void { BillingService.approveRefund(billing, id); }, AppError.DENIED);
                assertThrows(function():void { BillingService.rejectRefund(billing, id, "x"); }, AppError.DENIED);
                assertThrows(function():void { BillingService.requestRefund(manager, inv, 100, "Check", "x"); }, AppError.DENIED);
                assertThrows(function():void {
                    BillingService.requestRefund(TestSupport.ctxFor(db, Const.ROLE_READONLY), inv, 100, "Check", "x");
                }, AppError.DENIED);
                assertEquals("PendingApproval", String(db.scalar("SELECT status FROM payment WHERE id = :id", {id: id})));
            });

            add("a failed posted refund leaves no payment row and no invoice change", function():void {
                db.failOnSql = "UPDATE invoice SET amount_cents";
                assertThrows(function():void {
                    BillingService.requestRefund(billing, inv, 500, "Check", "Goodwill");
                }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "payment"));
                assertEquals(300000, paidOf(inv));
                assertEquals(0, TestSupport.auditCount(db, "refund.post", "OK"));
            });

            add("a failed approval keeps the refund pending and the totals unchanged", function():void {
                var id:Number = BillingService.requestRefund(billing, inv, 100000, "Check", "Customer asked");
                db.failOnSql = "UPDATE invoice SET amount_cents";
                assertThrows(function():void { BillingService.approveRefund(manager, id); }, AppError.DB);
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("PendingApproval", String(row.status));
                assertNull(row.approved_by);
                assertEquals(300000, paidOf(inv));
                assertEquals(0, TestSupport.auditCount(db, "refund.approve", "OK"));
            });
        }
    }
}
