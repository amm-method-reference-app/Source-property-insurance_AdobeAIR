package pi.service {
    import flash.filesystem.File;
    import flash.filesystem.FileMode;
    import flash.filesystem.FileStream;

    import pi.core.AppError;
    import pi.core.Audit;
    import pi.core.Config;
    import pi.core.Const;
    import pi.core.Csv;
    import pi.core.DateUtil;
    import pi.core.Money;
    import pi.core.Validate;
    import pi.db.Database;
    import pi.security.Context;
    import pi.security.Permission;

    /**
     * Read-only reports. Every report returns {title, generatedAt, headers, rows, csvRows, totalsText, empty}. `rows` is for
     * the screen (money through Money.fmt); `csvRows` has the same cells with money as Money.plain, so a file opened in a
     * spreadsheet shows 1234.50 and not 1,234.50. Money columns here are never negative, because Csv.field would prefix a
     * text cell that starts with "-" with an apostrophe.
     *
     * Filters (all optional): status, fromDate, toDate, state, lossType, assignedTo. Which ones each report honours:
     *   policy      status, fromDate/toDate (effective date), state (property state)
     *   claims      status, fromDate/toDate (loss date), state, lossType, assignedTo
     *   billing     status, fromDate/toDate (due date)
     *   operational assignedTo (open tasks and open claims only)
     * A filter a report does not honour is validated and then ignored. Reports stop at MAX_ROWS rows; the totals line says so
     * and totals then cover the rows shown.
     */
    public class ReportService {
        private static const MAX_ROWS:int = 5000;
        private static const CLAIM_STATUSES:Array = [Const.CLM_OPEN, Const.CLM_REVIEW, Const.CLM_APPROVED, Const.CLM_DENIED, Const.CLM_CLOSED, Const.CLM_REOPENED];
        private static const INVOICE_STATUSES:Array = [Const.INV_OPEN, Const.INV_PARTIAL, Const.INV_PAID, Const.INV_OVERDUE, Const.INV_VOID];
        private static const CUSTOMER_NAME:String = "CASE WHEN c.cust_type = 'Business' THEN c.org_name ELSE c.last_name || ', ' || c.first_name END";

        public static function policyReport(ctx:Context, f:Object):Object {
            ctx.require(Permission.REPORT_RUN);
            var q:Object = filters(f, Const.POLICY_STATUSES);
            var w:Object = where();
            addEq(w, "p.status", "status", q.status);
            addRange(w, "p.effective_date", q);
            addEq(w, "pr.state", "state", q.state);
            var data:Array = ctx.db.query("SELECT p.policy_no, " + CUSTOMER_NAME + " AS customer_name, p.status, pr.state, p.effective_date, " +
                "p.expiration_date, p.premium_cents, p.tiv_cents FROM policy p JOIN customer c ON c.id = p.customer_id " +
                "JOIN property pr ON pr.id = p.property_id" + w.sql + " ORDER BY p.id LIMIT " + (MAX_ROWS + 1), w.p);
            var rep:Object = start("Policy report", ["Policy", "Customer", "Status", "State", "Effective", "Expiration", "Premium", "TIV"]);
            var premium:Number = 0;
            var tiv:Number = 0;
            var shown:int = Math.min(data.length, MAX_ROWS);
            for (var i:int = 0; i < shown; i++) {
                var r:Object = data[i];
                premium += Number(r.premium_cents);
                tiv += Number(r.tiv_cents);
                addRow(rep, [r.policy_no, r.customer_name, r.status, r.state, r.effective_date, r.expiration_date,
                    Number(r.premium_cents), Number(r.tiv_cents)], [6, 7]);
            }
            return finish(rep, data.length, shown + " policies, premium " + Money.fmt(premium) + ", TIV " + Money.fmt(tiv) + ".");
        }

        public static function claimsReport(ctx:Context, f:Object):Object {
            ctx.require(Permission.REPORT_RUN);
            var q:Object = filters(f, CLAIM_STATUSES);
            var w:Object = where();
            addEq(w, "c.status", "status", q.status);
            addRange(w, "c.loss_date", q);
            addEq(w, "pr.state", "state", q.state);
            addEq(w, "c.loss_type", "lossType", q.lossType);
            addEq(w, "c.assigned_to", "assignedTo", q.assignedTo);
            var data:Array = ctx.db.query("SELECT c.claim_no, p.policy_no, c.loss_date, c.loss_type, c.status, c.assigned_to, " +
                "c.reserve_cents, c.paid_cents, c.recovery_cents FROM claim c JOIN policy p ON p.id = c.policy_id " +
                "JOIN property pr ON pr.id = p.property_id" + w.sql + " ORDER BY c.id LIMIT " + (MAX_ROWS + 1), w.p);
            var rep:Object = start("Claims report", ["Claim", "Policy", "Loss date", "Loss type", "Status", "Assigned to", "Reserve", "Paid", "Recovery"]);
            var reserve:Number = 0;
            var paid:Number = 0;
            var recovery:Number = 0;
            var shown:int = Math.min(data.length, MAX_ROWS);
            for (var i:int = 0; i < shown; i++) {
                var r:Object = data[i];
                reserve += Number(r.reserve_cents);
                paid += Number(r.paid_cents);
                recovery += Number(r.recovery_cents);
                addRow(rep, [r.claim_no, r.policy_no, r.loss_date, r.loss_type, r.status, r.assigned_to,
                    Number(r.reserve_cents), Number(r.paid_cents), Number(r.recovery_cents)], [6, 7, 8]);
            }
            return finish(rep, data.length, shown + " claims, reserve " + Money.fmt(reserve) + ", paid " + Money.fmt(paid) +
                ", recovery " + Money.fmt(recovery) + ".");
        }

        /** Void invoices are listed with outstanding 0 and are left out of the totals, because they are no longer owed. */
        public static function billingReport(ctx:Context, f:Object):Object {
            ctx.require(Permission.REPORT_RUN);
            var q:Object = filters(f, INVOICE_STATUSES);
            var w:Object = where();
            addEq(w, "i.status", "status", q.status);
            addRange(w, "i.due_date", q);
            var data:Array = ctx.db.query("SELECT i.invoice_no, p.policy_no, " + CUSTOMER_NAME + " AS customer_name, i.due_date, i.status, " +
                "i.amount_cents, i.paid_cents FROM invoice i JOIN policy p ON p.id = i.policy_id JOIN customer c ON c.id = i.customer_id" +
                w.sql + " ORDER BY i.due_date, i.id LIMIT " + (MAX_ROWS + 1), w.p);
            var rep:Object = start("Billing report", ["Invoice", "Policy", "Customer", "Due", "Status", "Billed", "Paid", "Outstanding"]);
            var billed:Number = 0;
            var paid:Number = 0;
            var owed:Number = 0;
            var shown:int = Math.min(data.length, MAX_ROWS);
            for (var i:int = 0; i < shown; i++) {
                var r:Object = data[i];
                var isVoid:Boolean = String(r.status) == Const.INV_VOID;
                var outstanding:Number = isVoid ? 0 : Math.max(Number(r.amount_cents) - Number(r.paid_cents), 0);
                if (!isVoid) {
                    billed += Number(r.amount_cents);
                    paid += Number(r.paid_cents);
                    owed += outstanding;
                }
                addRow(rep, [r.invoice_no, r.policy_no, r.customer_name, r.due_date, r.status,
                    Number(r.amount_cents), Number(r.paid_cents), outstanding], [5, 6, 7]);
            }
            return finish(rep, data.length, shown + " invoices; billed " + Money.fmt(billed) + ", paid " + Money.fmt(paid) +
                ", outstanding " + Money.fmt(owed) + " (void invoices excluded).");
        }

        /** Work waiting for a person today: one row per measure with its count. */
        public static function operationalReport(ctx:Context, f:Object):Object {
            ctx.require(Permission.REPORT_RUN);
            var q:Object = filters(f, null);
            var db:Database = ctx.db;
            var today:String = DateUtil.today();
            var byWho:String = q.assignedTo == "" ? "" : " AND assigned_to = :who";
            var who:Object = q.assignedTo == "" ? {} : {who: q.assignedTo};
            var leadEnd:String = DateUtil.addDays(today, Config.getInt(db, Config.RENEWAL_LEAD_DAYS));
            var rep:Object = start("Operational report", ["Measure", "Count"]);
            var total:Number = 0;
            var measures:Array = [
                ["Open tasks", "SELECT COUNT(*) FROM task WHERE status = 'Open'" + byWho, who],
                ["Open tasks past due", "SELECT COUNT(*) FROM task WHERE status = 'Open' AND due_date IS NOT NULL AND due_date < :today" + byWho,
                    merge(who, {today: today})],
                ["Open claims", "SELECT COUNT(*) FROM claim WHERE status NOT IN ('Closed', 'Denied')" + byWho, who],
                ["Open claims flagged for fraud review", "SELECT COUNT(*) FROM claim WHERE status NOT IN ('Closed', 'Denied') AND fraud_flag = 1" + byWho, who],
                ["Referrals awaiting a decision", "SELECT COUNT(*) FROM referral WHERE status = 'Pending'", {}],
                ["Claim payments awaiting approval", "SELECT COUNT(*) FROM claim_payment WHERE status = 'Pending'", {}],
                ["Refunds awaiting approval", "SELECT COUNT(*) FROM payment WHERE status = 'PendingApproval'", {}],
                ["Overdue invoices", "SELECT COUNT(*) FROM invoice WHERE status = 'Overdue'", {}],
                ["Active policies expiring within the renewal lead time",
                    "SELECT COUNT(*) FROM policy WHERE status = 'Active' AND expiration_date >= :today AND expiration_date <= :lead", {today: today, lead: leadEnd}]
            ];
            for (var i:int = 0; i < measures.length; i++) {
                var m:Array = measures[i] as Array;
                var n:Number = Number(db.scalar(String(m[1]), m[2]));
                total += n;
                addRow(rep, [m[0], n], []);
            }
            rep.totalsText = "Filtered by assignee: " + (q.assignedTo == "" ? "no" : q.assignedTo) + ". Referral, payment and invoice measures cover all staff.";
            rep.empty = total == 0;
            return rep;
        }

        public static function toCsv(report:Object):String {
            if (report == null || !(report.headers is Array) || !(report.csvRows is Array)) {
                throw AppError.validation("There is no report to export.");
            }
            return Csv.table(report.headers as Array, report.csvRows as Array);
        }

        /** UTF-8, no byte order mark. The audit row is written first so a failed write rolls it back. */
        public static function exportCsv(ctx:Context, report:Object, file:File):void {
            ctx.require(Permission.REPORT_RUN);
            var text:String = toCsv(report);
            if (file == null) {
                throw AppError.validation("Choose a file to export to.");
            }
            if (file.exists && file.isDirectory) {
                throw AppError.validation("The chosen name is a folder. Choose a file name.");
            }
            try {
                ctx.db.tx(function():void {
                    ctx.audit("report", String(report.title), "report.export", Audit.OK, (report.csvRows as Array).length + " rows");
                    var fs:FileStream = new FileStream();
                    try {
                        fs.open(file, FileMode.WRITE);
                        fs.writeUTFBytes(text);
                    } finally {
                        fs.close();
                    }
                });
            } catch (e:Error) {
                if (e is AppError) {
                    throw e;
                }
                throw AppError.validation("The report could not be written to that file. Check the name and folder permissions.");
            }
        }

        // ---------------------------------------------------------------- helpers

        /** Validates the optional filters and returns them as strings ("" when absent). statuses null means status is not used. */
        private static function filters(f:Object, statuses:Array):Object {
            var src:Object = f == null ? {} : f;
            var q:Object = {status: "", fromDate: "", toDate: "", state: "", lossType: "", assignedTo: ""};
            if (statuses != null && txt(src.status) != "") {
                q.status = Validate.oneOf(txt(src.status), statuses, "Status");
            }
            if (txt(src.fromDate) != "") {
                q.fromDate = Validate.date(txt(src.fromDate), "From date");
            }
            if (txt(src.toDate) != "") {
                q.toDate = Validate.date(txt(src.toDate), "To date");
            }
            if (q.fromDate != "" && q.toDate != "" && q.fromDate > q.toDate) {
                throw AppError.validation("The from date must not be after the to date.");
            }
            if (txt(src.state) != "") {
                q.state = Validate.state(txt(src.state));
            }
            if (txt(src.lossType) != "") {
                q.lossType = Validate.oneOf(txt(src.lossType), Const.LOSS_TYPES, "Loss type");
            }
            q.assignedTo = txt(src.assignedTo);
            Validate.maxLen(q.assignedTo, 60, "Assigned to");
            return q;
        }

        private static function txt(v:*):String {
            return v == null ? "" : Validate.trim(String(v));
        }

        private static function where():Object {
            return {parts: [], p: {}, sql: ""};
        }

        /** Adds "column = :param" when value is not empty, and keeps w.sql current. Column names come from this file only. */
        private static function addEq(w:Object, column:String, param:String, value:String):void {
            if (value != "") {
                (w.parts as Array).push(column + " = :" + param);
                w.p[param] = value;
                w.sql = " WHERE " + (w.parts as Array).join(" AND ");
            }
        }

        private static function addRange(w:Object, column:String, q:Object):void {
            if (q.fromDate != "") {
                (w.parts as Array).push(column + " >= :fromDate");
                w.p.fromDate = q.fromDate;
            }
            if (q.toDate != "") {
                (w.parts as Array).push(column + " <= :toDate");
                w.p.toDate = q.toDate;
            }
            if ((w.parts as Array).length > 0) {
                w.sql = " WHERE " + (w.parts as Array).join(" AND ");
            }
        }

        private static function merge(a:Object, b:Object):Object {
            var out:Object = {};
            var k:String;
            for (k in a) {
                out[k] = a[k];
            }
            for (k in b) {
                out[k] = b[k];
            }
            return out;
        }

        private static function start(title:String, headers:Array):Object {
            return {title: title, generatedAt: DateUtil.stamp(), headers: headers, rows: [], csvRows: [], totalsText: "", empty: true};
        }

        /** cells hold raw values; the listed indexes are money (cents) and are formatted differently for screen and CSV. */
        private static function addRow(rep:Object, cells:Array, moneyIdx:Array):void {
            var shown:Array = [];
            var plain:Array = [];
            for (var i:int = 0; i < cells.length; i++) {
                var v:* = cells[i];
                if (moneyIdx.indexOf(i) >= 0) {
                    shown.push(Money.fmt(Number(v)));
                    plain.push(Money.plain(Number(v)));
                } else {
                    shown.push(v == null ? "" : v);
                    plain.push(v == null ? "" : v);
                }
            }
            (rep.rows as Array).push(shown);
            (rep.csvRows as Array).push(plain);
        }

        private static function finish(rep:Object, fetched:int, totals:String):Object {
            rep.empty = (rep.rows as Array).length == 0;
            rep.totalsText = fetched > MAX_ROWS ? totals + " Only the first " + MAX_ROWS + " rows are shown; narrow the filters." : totals;
            return rep;
        }
    }
}
