package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /**
     * markOverdue (runs through the real TaskService from slice D, so these tests depend on it) and the aging report.
     * Today is 2012-03-15. 2012 is a leap year, so February has 29 days.
     */
    public class OverdueTest extends TestCase {
        private var db:Database;
        private var billing:Context;
        private var hook:Context;
        private var pid:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            billing = TestSupport.ctxFor(db, Const.ROLE_BILLING);
            hook = TestSupport.ctxFor(db, Const.ROLE_ADMIN);
            pid = BillingFixture.policy(db, 100000);
        }

        override public function tearDown():void {
            db.close();
        }

        private function statusOf(id:Number):String {
            return String(BillingFixture.invoiceRow(db, id).status);
        }

        private function bucket(rows:Array, name:String):Object {
            for (var i:int = 0; i < rows.length; i++) {
                if (String(rows[i].bucket) == name) {
                    return rows[i];
                }
            }
            return null;
        }

        override public function register():void {
            add("only Open and Partial invoices strictly past due become Overdue", function():void {
                var yesterday:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-14");
                var partial:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-01", 4000, "Partial");
                var dueToday:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-15");
                var paid:Number = BillingFixture.invoice(db, pid, 10000, "2012-01-01", 10000, "Paid");
                var voided:Number = BillingFixture.invoice(db, pid, 10000, "2012-01-01", 0, "Void");
                var already:Number = BillingFixture.invoice(db, pid, 10000, "2012-01-01", 0, "Overdue");
                assertEquals(2, BillingService.markOverdue(hook));
                assertEquals("Overdue", statusOf(yesterday));
                assertEquals("Overdue", statusOf(partial));
                assertEquals("Open", statusOf(dueToday));
                assertEquals("Paid", statusOf(paid));
                assertEquals("Void", statusOf(voided));
                assertEquals("Overdue", statusOf(already));
                assertEquals(2, BillingFixture.countWhere(db, "task", "kind = 'Notification' AND related_type = 'Invoice'"));
                assertEquals(2, TestSupport.auditCount(db, "invoice.overdue", "OK"));
            });

            add("a second run on the same day marks nothing and adds no tasks", function():void {
                BillingFixture.invoice(db, pid, 10000, "2012-03-14");
                assertEquals(1, BillingService.markOverdue(hook));
                assertEquals(0, BillingService.markOverdue(hook));
                assertEquals(1, TestSupport.count(db, "task"));
            });

            add("an Overdue invoice is cleared by payment in full", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-14");
                BillingService.markOverdue(hook);
                BillingService.recordPayment(billing, inv, 10000, "Check", null, "2012-03-15");
                assertEquals("Paid", statusOf(inv));
            });

            add("a failed update marks nothing, adds no task and is logged", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-14");
                db.failOnSql = "UPDATE invoice SET status = 'Overdue'";
                assertEquals(0, BillingService.markOverdue(hook));
                assertEquals("Open", statusOf(inv));
                assertEquals(0, TestSupport.count(db, "task"));
                assertEquals(1, BillingFixture.countWhere(db, "error_log", "source = 'BillingService.markOverdue'"));
                assertEquals(1, BillingService.markOverdue(hook));
            });

            add("one bad invoice does not stop the others", function():void {
                var first:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-10");
                var second:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-11");
                db.failOnSql = "UPDATE invoice SET status = 'Overdue'";
                assertEquals(1, BillingService.markOverdue(hook));
                assertEquals("Open", statusOf(first));
                assertEquals("Overdue", statusOf(second));
            });

            add("inside a caller's transaction a failure propagates so the whole unit rolls back", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 10000, "2012-03-14");
                db.failOnSql = "UPDATE invoice SET status = 'Overdue'";
                assertThrows(function():void {
                    db.tx(function():void { BillingService.markOverdue(hook); });
                }, AppError.DB);
                assertEquals("Open", statusOf(inv));
            });

            add("aging buckets by days past due and outstanding cents", function():void {
                // days past due on 2012-03-15: 02-14 = 30, 02-13 = 31, 01-15 = 60, 01-14 = 61, 2011-12-16 = 90, 2011-12-15 = 91
                BillingFixture.invoice(db, pid, 10000, "2012-02-14");
                BillingFixture.invoice(db, pid, 20000, "2012-02-13", 5000, "Partial");
                BillingFixture.invoice(db, pid, 7000, "2012-01-15", 0, "Overdue");
                BillingFixture.invoice(db, pid, 4000, "2012-01-14");
                BillingFixture.invoice(db, pid, 6000, "2011-12-16");
                BillingFixture.invoice(db, pid, 9000, "2011-12-15");
                // none of these count: due today, paid, void, and not yet due
                BillingFixture.invoice(db, pid, 3000, "2012-03-15");
                BillingFixture.invoice(db, pid, 3000, "2012-01-01", 3000, "Paid");
                BillingFixture.invoice(db, pid, 3000, "2012-01-01", 0, "Void");
                BillingFixture.invoice(db, pid, 3000, "2012-04-15");
                var report:Array = BillingService.agingReport(billing);
                assertEquals(4, report.length);
                // 0-30: 10000 (30 days); 31-60: (20000 - 5000) + 7000 = 22000; 61-90: 4000 + 6000 = 10000; 90+: 9000
                assertEquals(10000, Number(bucket(report, "0-30").outstandingCents));
                assertEquals(1, int(bucket(report, "0-30").count));
                assertEquals(22000, Number(bucket(report, "31-60").outstandingCents));
                assertEquals(2, int(bucket(report, "31-60").count));
                assertEquals(10000, Number(bucket(report, "61-90").outstandingCents));
                assertEquals(2, int(bucket(report, "61-90").count));
                assertEquals(9000, Number(bucket(report, "90+").outstandingCents));
                assertEquals(1, int(bucket(report, "90+").count));
            });

            add("an empty aging report has four zero buckets and needs billing.read", function():void {
                var report:Array = BillingService.agingReport(billing);
                assertEquals(4, report.length);
                assertEquals(0, Number(bucket(report, "90+").outstandingCents));
                assertThrows(function():void {
                    BillingService.agingReport(TestSupport.ctxFor(db, Const.ROLE_ADJUSTER));
                }, AppError.DENIED);
            });
        }
    }
}
