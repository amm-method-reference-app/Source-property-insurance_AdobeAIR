package pi.test {
    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.BillingService;

    /** Payments, invoice status transitions, voiding, searching and balances. Fixed clock: today is 2012-03-15. */
    public class BillingTest extends TestCase {
        private var db:Database;
        private var billing:Context;
        private var pid:Number;

        override public function setUp():void {
            db = TestSupport.newDb();
            billing = TestSupport.ctxFor(db, Const.ROLE_BILLING);
            pid = BillingFixture.policy(db, 100000);
        }

        override public function tearDown():void {
            db.close();
        }

        override public function register():void {
            add("payments move an invoice Open to Partial to Paid", function():void {
                // 100000 due. 30000 leaves 70000 (Partial); a further 70000 clears it (Paid).
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                BillingService.recordPayment(billing, inv, 30000, "Check", "CHK-1", "2012-03-15");
                var after1:Object = BillingFixture.invoiceRow(db, inv);
                assertEquals(30000, Number(after1.paid_cents));
                assertEquals("Partial", String(after1.status));
                BillingService.recordPayment(billing, inv, 70000, "ACH", "", "2012-03-14");
                var after2:Object = BillingFixture.invoiceRow(db, inv);
                assertEquals(100000, Number(after2.paid_cents));
                assertEquals("Paid", String(after2.status));
                assertEquals(2, BillingService.payments(billing, inv).length);
                assertEquals(2, TestSupport.auditCount(db, "payment.record", "OK"));
            });

            add("a payment on an Overdue invoice keeps it Overdue until it is paid in full", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-03-01", 0, "Overdue");
                BillingService.recordPayment(billing, inv, 40000, "Cash", null, "2012-03-15");
                assertEquals("Overdue", String(BillingFixture.invoiceRow(db, inv).status));
                BillingService.recordPayment(billing, inv, 60000, "Cash", null, "2012-03-15");
                assertEquals("Paid", String(BillingFixture.invoiceRow(db, inv).status));
            });

            add("overpayment by one cent is refused and nothing changes", function():void {
                // outstanding 100000 - 30000 = 70000, so 70001 is one cent too much
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15", 30000, "Partial");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 70001, "Check", null, "2012-03-15");
                }, AppError.VALIDATION);
                assertEquals(0, TestSupport.count(db, "payment"));
                assertEquals(30000, Number(BillingFixture.invoiceRow(db, inv).paid_cents));
                BillingService.recordPayment(billing, inv, 70000, "Check", null, "2012-03-15");
                assertEquals("Paid", String(BillingFixture.invoiceRow(db, inv).status));
            });

            add("an invoice that is already paid in full takes no more payments", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 5000, "2012-04-15", 5000, "Paid");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 1, "Check", null, "2012-03-15");
                }, AppError.STATE);
            });

            add("invalid amounts, methods and dates are refused", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                var bad:Array = [0, -5, NaN, 10.5];
                for (var i:int = 0; i < bad.length; i++) {
                    var amount:Number = bad[i];
                    assertThrows(function():void {
                        BillingService.recordPayment(billing, inv, amount, "Check", null, "2012-03-15");
                    }, AppError.VALIDATION, "amount " + amount);
                }
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 100, "Bitcoin", null, "2012-03-15");
                }, AppError.VALIDATION, "method");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 100, "Check", null, "2012-03-16");
                }, AppError.VALIDATION, "future date");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 100, "Check", null, "2012-02-30");
                }, AppError.VALIDATION, "impossible date");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 100, "Check", new Array(63).join("x"), "2012-03-15");
                }, AppError.VALIDATION, "reference too long");
                assertEquals(0, TestSupport.count(db, "payment"));
            });

            add("today is accepted as a received date and the reference is trimmed", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                var id:Number = BillingService.recordPayment(billing, inv, 100, "Card", "  REF 9  ", "2012-03-15");
                var row:Object = db.one("SELECT * FROM payment WHERE id = :id", {id: id});
                assertEquals("REF 9", String(row.reference));
                assertEquals("Payment", String(row.kind));
                assertEquals("Posted", String(row.status));
                assertEquals("t_billing", String(row.requested_by));
            });

            add("void and unknown invoices cannot take payments", function():void {
                var voided:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15", 0, "Void");
                assertThrows(function():void {
                    BillingService.recordPayment(billing, voided, 100, "Check", null, "2012-03-15");
                }, AppError.STATE);
                assertThrows(function():void {
                    BillingService.recordPayment(billing, 9999, 100, "Check", null, "2012-03-15");
                }, AppError.NOT_FOUND);
            });

            add("recordPayment is denied to ReadOnly and the denial is audited", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                var readOnly:Context = TestSupport.ctxFor(db, Const.ROLE_READONLY);
                assertThrows(function():void {
                    BillingService.recordPayment(readOnly, inv, 100, "Check", null, "2012-03-15");
                }, AppError.DENIED);
                assertEquals(1, TestSupport.auditCount(db, "require", "DENIED"));
                assertEquals(0, TestSupport.count(db, "payment"));
            });

            add("reads are denied to a role without billing.read", function():void {
                var adjuster:Context = TestSupport.ctxFor(db, Const.ROLE_ADJUSTER);
                assertThrows(function():void { BillingService.searchInvoices(adjuster, "", "", 0); }, AppError.DENIED);
                assertThrows(function():void { BillingService.balance(adjuster, pid); }, AppError.DENIED);
                assertThrows(function():void { BillingService.agingReport(adjuster); }, AppError.DENIED);
                assertThrows(function():void { BillingService.commissions(adjuster); }, AppError.DENIED);
            });

            add("a failed payment rolls back the payment row and the invoice totals", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                // the payment row is inserted first, then the invoice update fails
                db.failOnSql = "UPDATE invoice SET amount_cents";
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 25000, "Check", null, "2012-03-15");
                }, AppError.DB);
                assertEquals(0, TestSupport.count(db, "payment"));
                var row:Object = BillingFixture.invoiceRow(db, inv);
                assertEquals(0, Number(row.paid_cents));
                assertEquals("Open", String(row.status));
                assertEquals(0, TestSupport.auditCount(db, "payment.record", "OK"));
            });

            add("voidInvoice works for an unpaid invoice and then blocks payments", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                BillingService.voidInvoice(billing, inv, "Issued in error");
                assertEquals("Void", String(BillingFixture.invoiceRow(db, inv).status));
                assertEquals(1, TestSupport.auditCount(db, "invoice.void", "OK"));
                assertThrows(function():void { BillingService.voidInvoice(billing, inv, "again"); }, AppError.STATE);
                assertThrows(function():void {
                    BillingService.recordPayment(billing, inv, 100, "Check", null, "2012-03-15");
                }, AppError.STATE);
            });

            add("voidInvoice refuses paid invoices, a missing reason and weak roles", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15", 1, "Partial");
                assertThrows(function():void { BillingService.voidInvoice(billing, inv, "no"); }, AppError.STATE);
                var free:Number = BillingFixture.invoice(db, pid, 100000, "2012-05-15");
                assertThrows(function():void { BillingService.voidInvoice(billing, free, "  "); }, AppError.VALIDATION);
                assertThrows(function():void {
                    BillingService.voidInvoice(TestSupport.ctxFor(db, Const.ROLE_MANAGER), free, "no");
                }, AppError.DENIED);
                assertEquals("Open", String(BillingFixture.invoiceRow(db, free).status));
            });

            add("an Overdue invoice with nothing paid can be voided", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-02-01", 0, "Overdue");
                BillingService.voidInvoice(billing, inv, "Policy rewritten");
                assertEquals("Void", String(BillingFixture.invoiceRow(db, inv).status));
            });

            add("a failed void rolls back the status change", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                db.failOnSql = "INSERT INTO audit_log";
                assertThrows(function():void { BillingService.voidInvoice(billing, inv, "oops"); }, AppError.DB);
                assertEquals("Open", String(BillingFixture.invoiceRow(db, inv).status));
            });

            add("searchInvoices filters by text, status and policy and escapes wildcards", function():void {
                var other:Number = BillingFixture.policy(db, 50000);
                var a:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15");
                var b:Number = BillingFixture.invoice(db, pid, 20000, "2012-05-15", 20000, "Paid");
                BillingFixture.invoice(db, other, 30000, "2012-04-15");
                assertEquals(3, BillingService.searchInvoices(billing, "", "", 0).length);
                assertEquals(2, BillingService.searchInvoices(billing, "", "", pid).length);
                assertEquals(1, BillingService.searchInvoices(billing, "", "Paid", 0).length);
                assertEquals(3, BillingService.searchInvoices(billing, "lovelace", "", 0).length);
                assertEquals(1, BillingService.searchInvoices(billing, BillingFixture.policyNo(db, other), "", 0).length);
                assertEquals(1, BillingService.searchInvoices(billing, "INV-000001", "", 0).length);
                assertEquals(0, BillingService.searchInvoices(billing, "%", "", 0).length);
                assertEquals(0, BillingService.searchInvoices(billing, "_", "", 0).length);
                assertEquals(1, BillingService.searchInvoices(billing, "", "", 0, 1).length);
                assertEquals(b, Number(BillingService.searchInvoices(billing, "", "Paid", 0)[0].id));
                assertEquals(100000, Number(BillingService.getInvoice(billing, a).outstanding_cents));
                assertThrows(function():void { BillingService.searchInvoices(billing, "", "Bogus", 0); }, AppError.VALIDATION);
            });

            add("getInvoice returns names and outstanding, or NOT_FOUND", function():void {
                var inv:Number = BillingFixture.invoice(db, pid, 100000, "2012-04-15", 30000, "Partial");
                var row:Object = BillingService.getInvoice(billing, inv);
                assertEquals("Ada Lovelace", String(row.customer_name));
                assertEquals(BillingFixture.policyNo(db, pid), String(row.policy_no));
                assertEquals(70000, Number(row.outstanding_cents));
                assertThrows(function():void { BillingService.getInvoice(billing, 4242); }, AppError.NOT_FOUND);
            });

            add("balance sums billed and net paid and ignores void invoices", function():void {
                // billed 100000 + 50000 = 150000 (the void 70000 is ignored); paid 30000 + 50000 = 80000; outstanding 70000
                BillingFixture.invoice(db, pid, 100000, "2012-04-15", 30000, "Partial");
                BillingFixture.invoice(db, pid, 50000, "2012-05-15", 50000, "Paid");
                BillingFixture.invoice(db, pid, 70000, "2012-06-15", 0, "Void");
                var b:Object = BillingService.balance(billing, pid);
                assertEquals(150000, Number(b.billedCents));
                assertEquals(80000, Number(b.paidCents));
                assertEquals(70000, Number(b.outstandingCents));
                var empty:Object = BillingService.balance(billing, BillingFixture.policy(db, 1000));
                assertEquals(0, Number(empty.billedCents));
                assertEquals(0, Number(empty.outstandingCents));
                assertThrows(function():void { BillingService.balance(billing, 777); }, AppError.NOT_FOUND);
            });
        }
    }
}
