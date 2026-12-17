package pi.test {
    import flash.filesystem.File;
    import flash.filesystem.FileMode;
    import flash.filesystem.FileStream;

    import pi.core.AppError;
    import pi.core.Const;
    import pi.db.Database;
    import pi.security.Context;
    import pi.service.ReportService;
    import pi.service.TaskService;

    /**
     * ReportService. Rows are inserted directly through BillingFixture and ClaimFixture (clock 2012-03-15 12:00:00), so the
     * expected totals below do not depend on other services. Status: Not run.
     */
    public class ReportTest extends TestCase {
        private var db:Database;
        private var mgr:Context;

        override public function setUp():void {
            db = TestSupport.newDb();
            mgr = TestSupport.ctxFor(db, Const.ROLE_MANAGER);
        }

        override public function tearDown():void {
            db.close();
        }

        override public function register():void {
            add("policy report: rows, money formatting, totals and the plain CSV copy", function():void {
                BillingFixture.policy(db, 120000);
                BillingFixture.policy(db, 50000, "2012-04-01");
                var rep:Object = ReportService.policyReport(mgr, {});
                assertEquals(2, (rep.rows as Array).length);
                assertFalse(Boolean(rep.empty));
                assertEquals("2012-03-15 12:00:00", String(rep.generatedAt));
                var r0:Array = (rep.rows as Array)[0] as Array;
                assertEquals("Lovelace, Ada", String(r0[1]));
                assertEquals("1,200.00", String(r0[6]), "120000 cents on screen");
                assertEquals("1200.00", String(((rep.csvRows as Array)[0] as Array)[6]), "plain in the CSV copy");
                // premium 120000 + 50000 = 170000 -> 1,700.00; TIV 2 x 30,000,000 = 60,000,000 -> 600,000.00
                assertEquals("2 policies, premium 1,700.00, TIV 600,000.00.", String(rep.totalsText));
            });

            add("policy report filters: status, effective date range, and bad filters are refused", function():void {
                BillingFixture.policy(db, 120000, "2012-03-15", "AG07", "Active");
                BillingFixture.policy(db, 50000, "2012-04-01", "AG07", "Quote");
                assertEquals(1, (ReportService.policyReport(mgr, {status: "Quote"}).rows as Array).length);
                assertEquals(1, (ReportService.policyReport(mgr, {fromDate: "2012-03-20"}).rows as Array).length);
                assertEquals(1, (ReportService.policyReport(mgr, {toDate: "2012-03-31"}).rows as Array).length);
                assertEquals(2, (ReportService.policyReport(mgr, {state: "tx"}).rows as Array).length, "state is normalized to upper case");
                assertThrows(function():void { ReportService.policyReport(mgr, {status: "Bogus"}); }, AppError.VALIDATION);
                assertThrows(function():void { ReportService.policyReport(mgr, {fromDate: "2012-05-01", toDate: "2012-04-01"}); }, AppError.VALIDATION);
                assertThrows(function():void { ReportService.policyReport(mgr, {fromDate: "03/01/2012"}); }, AppError.VALIDATION);
            });

            add("an empty result sets empty = true and keeps the headers", function():void {
                var rep:Object = ReportService.claimsReport(mgr, {});
                assertTrue(Boolean(rep.empty));
                assertEquals(0, (rep.rows as Array).length);
                assertEquals(9, (rep.headers as Array).length);
                assertEquals("0 claims, reserve 0.00, paid 0.00, recovery 0.00.", String(rep.totalsText));
            });

            add("claims report filters by loss type and loss date and totals the reserve", function():void {
                var pol:Number = ClaimFixture.policy(db);
                ClaimFixture.claimRow(db, pol, "2012-03-01", "Water", "2012-03-15", "Open", 100000);
                ClaimFixture.claimRow(db, pol, "2012-02-01", "Fire", "2012-02-02", "Closed", 0);
                var all:Object = ReportService.claimsReport(mgr, {});
                assertEquals(2, (all.rows as Array).length);
                assertEquals("2 claims, reserve 1,000.00, paid 0.00, recovery 0.00.", String(all.totalsText));
                assertEquals(1, (ReportService.claimsReport(mgr, {lossType: "Fire"}).rows as Array).length);
                assertEquals(1, (ReportService.claimsReport(mgr, {fromDate: "2012-02-15"}).rows as Array).length);
                assertEquals(1, (ReportService.claimsReport(mgr, {status: "Closed"}).rows as Array).length);
                assertEquals(0, (ReportService.claimsReport(mgr, {assignedTo: "nobody"}).rows as Array).length);
                assertThrows(function():void { ReportService.claimsReport(mgr, {lossType: "Meteor"}); }, AppError.VALIDATION);
            });

            add("billing report: outstanding per invoice and totals that leave out void invoices", function():void {
                var pol:Number = BillingFixture.policy(db, 150000);
                BillingFixture.invoice(db, pol, 100000, "2012-03-01", 40000, "Partial");
                BillingFixture.invoice(db, pol, 50000, "2012-04-01");
                BillingFixture.invoice(db, pol, 70000, "2012-05-01", 0, "Void");
                var rep:Object = ReportService.billingReport(mgr, {});
                assertEquals(3, (rep.rows as Array).length);
                assertEquals("600.00", String(((rep.rows as Array)[0] as Array)[7]), "100000 - 40000 = 60000 outstanding");
                assertEquals("0.00", String(((rep.rows as Array)[2] as Array)[7]), "void invoice owes nothing");
                // billed 100000 + 50000 = 150000; paid 40000; outstanding 60000 + 50000 = 110000
                assertEquals("3 invoices; billed 1,500.00, paid 400.00, outstanding 1,100.00 (void invoices excluded).", String(rep.totalsText));
                assertEquals(1, (ReportService.billingReport(mgr, {status: "Void"}).rows as Array).length);
            });

            add("operational report counts open work and respects the assignee filter", function():void {
                var pol:Number = ClaimFixture.policy(db);
                ClaimFixture.claimRow(db, pol, "2012-03-01", "Water", "2012-03-15", "Open", 0);
                ClaimFixture.claimRow(db, pol, "2012-02-01", "Fire", "2012-02-02", "Closed", 0);
                TaskService.addSystem(db, Const.TASK_DIARY, "Late", null, "2012-03-01", null, "Claim", 1);
                var rep:Object = ReportService.operationalReport(mgr, {});
                var rows:Array = rep.rows as Array;
                assertEquals(9, rows.length);
                assertEquals(1, int((rows[0] as Array)[1]), "open tasks");
                assertEquals(1, int((rows[1] as Array)[1]), "due 2012-03-01 is before today");
                assertEquals(1, int((rows[2] as Array)[1]), "the Closed claim is not open");
                assertFalse(Boolean(rep.empty));
                assertEquals(0, int(((ReportService.operationalReport(mgr, {assignedTo: "nobody"}).rows as Array)[0] as Array)[1]));
            });

            add("toCsv escapes quotes and commas, neutralizes a formula cell and keeps money plain", function():void {
                var pol:Number = ClaimFixture.policy(db);
                var id:Number = ClaimFixture.claimRow(db, pol, "2012-03-01", "Water", "2012-03-15", "Open", 100000);
                db.exec("UPDATE claim SET assigned_to = '=SUM(1,2)' WHERE id = :id", {id: id});
                var csv:String = ReportService.toCsv(ReportService.claimsReport(mgr, {}));
                assertEquals("Claim,Policy,Loss date,Loss type,Status,Assigned to,Reserve,Paid,Recovery\r\n", csv.substr(0, csv.indexOf("\r\n") + 2));
                assertEquals("CLM-T1,POL-T1,2012-03-01,Water,Open,\"'=SUM(1,2)\",1000.00,0.00,0.00\r\n", csv.substr(csv.indexOf("\r\n") + 2));
                assertThrows(function():void { ReportService.toCsv(null); }, AppError.VALIDATION);
            });

            add("exportCsv writes the file and audits; a folder is refused; CSR without report.run is denied", function():void {
                BillingFixture.policy(db, 120000);
                var rep:Object = ReportService.policyReport(mgr, {});
                var dir:File = File.createTempDirectory();
                try {
                    var target:File = dir.resolvePath("policies.csv");
                    ReportService.exportCsv(mgr, rep, target);
                    var fs:FileStream = new FileStream();
                    fs.open(target, FileMode.READ);
                    var written:String = fs.readUTFBytes(int(target.size));
                    fs.close();
                    assertEquals(ReportService.toCsv(rep), written);
                    assertEquals(1, TestSupport.auditCount(db, "report.export", "OK"));
                    assertThrows(function():void { ReportService.exportCsv(mgr, rep, dir); }, AppError.VALIDATION);
                    var csr:Context = TestSupport.ctxFor(db, Const.ROLE_CSR);
                    assertThrows(function():void { ReportService.policyReport(csr, {}); }, AppError.DENIED);
                    assertThrows(function():void { ReportService.exportCsv(csr, rep, target); }, AppError.DENIED);
                } finally {
                    dir.deleteDirectory(true);
                }
            });
        }
    }
}
